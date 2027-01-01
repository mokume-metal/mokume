// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AVFAudio
import CoreAudio
import Foundation
import Testing

@testable import MokumeAudio

/// 音の側の 1 標本ごとの処理 (読み出し・環への書き込み・合成とエフェクトの状態・マイクの畳み込み) を書き換えても、
/// **同じ設定から同じ標本の列が出る** ([ADR-0025] の水準 2・#4254)。
///
/// 期待の指紋 (``fingerprint(_:)``) は、書き換える前の木 (63ce6745) で同じ列を回して出た値を写した。足す順・掛ける順が
/// 1 か所でも変われば、丸めが変わって指紋が変わる。機材も GPU も要らない (ラック・``FileVoice``・環を直に回す)。
///
/// [ADR-0025]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0025-determinism-levels.md
@Suite("実時間の処理は直す前と同じ標本", .serialized)
struct RealtimeBaselineTests {
    /// 位置ごとに違う値の標本列 (端も 0 でない)。
    private static func steps(_ count: Int, seed: Int) -> [Float] {
        (0..<count).map { Float((($0 &* 7919 &+ seed) % 2003) - 1001) / 1200 }
    }

    /// 節の出口の写し (``SampleRing``) の、いま持っている全部。
    private static func meter(_ node: RackNode) -> [Float] {
        node.meter.latest(node.meter.capacity)
    }

    // MARK: - ラックの節 (``FileNode``)

    @Test(
        "ループするファイルをラックの節で速さ 0.5・1.5・8 で鳴らした標本 (始め直しで消えていく区切りを含む) が、直す前の木と同じ",
        arguments: [0.5, 1.5, 8])
    func fileNodeAtRates(rate: Double) throws {
        var cache: [UInt64: RateKernel] = [:]
        let rack = SynthRack(sampleRate: 48_000)
        let samples = Self.steps(7000, seed: 29)
        let node = try #require(
            rack.addFile(
                samples: samples, fileRate: 48_000, amplitude: 0.9, rate: rate,
                kernel: { RateKernel.make(ratio: $0, cache: &cache) }))
        var seen: [Float] = []
        func begin(_ start: Int, generation: Int) {
            rack.post(
                SynthCommand(
                    op: .segment, node: UInt8(node.id),
                    bits: FileNode.segment(start: start, looping: true, generation: generation)))
        }
        func take(_ pieces: [Int], generation: Int) {
            let heard = render(rack, pieces: pieces)
            seen += heard.left
            seen += heard.right
            seen.append(Float(node.played(generation: generation)))
        }
        // 終わりの手前から始め、窓が頭へ折り返す所を通る
        begin(6900, generation: 1)
        take([700, 1, 4096, 2203], generation: 1)
        // 鳴っている最中に始め直す (前の区切りは消えていく)
        begin(10, generation: 2)
        take([333, 2000], generation: 2)
        // 途中で速さを替える (錨を置き直す)
        let next = rate == 8 ? 1.5 : rate * 2
        node.link.request(next, kernel: RateKernel.make(ratio: next, cache: &cache))
        take([1500, 977], generation: 2)
        _ = node.link.absorb()
        rack.post(SynthCommand(op: .stop, node: UInt8(node.id)))
        take([1200], generation: 2)
        seen += Self.meter(node)
        let expected: [Double: UInt64] = [
            0.5: 17_329_937_155_815_984_641, 1.5: 3_449_358_334_963_328_476, 8: 17_912_575_534_935_198_800,
        ]
        #expect(fingerprint(seen) == expected[rate], "指紋 \(fingerprint(seen))")
    }

    @Test(
        "96 kHz のファイルを 48 kHz のラックで鳴らした標本 (ループの折り返し・1 度だけの両端・速さ 0.5 と 1.5) が、直す前の木と同じ",
        arguments: [false, true])
    func fileNodeDownsampling(looping: Bool) throws {
        var cache: [UInt64: RateKernel] = [:]
        let rack = SynthRack(sampleRate: 48_000)
        let samples = Self.steps(9000, seed: 41)
        let node = try #require(rack.addFile(samples: samples, fileRate: 96_000, amplitude: 1))
        var seen: [Float] = []
        func begin(_ start: Int, generation: Int) {
            rack.post(
                SynthCommand(
                    op: .segment, node: UInt8(node.id),
                    bits: FileNode.segment(start: start, looping: looping, generation: generation)))
        }
        func take(_ pieces: [Int], generation: Int) {
            let heard = render(rack, pieces: pieces)
            seen += heard.left
            seen += heard.right
            seen.append(Float(node.played(generation: generation)))
            seen.append(node.ended(generation: generation) ? 1 : 0)
        }
        // 頭から (窓の左が器の外)
        begin(0, generation: 1)
        take([900, 1100], generation: 1)
        // 終わりの手前から (窓の右が器の外。ループなら頭へ折り返す)
        begin(8800, generation: 2)
        take([512, 2048], generation: 2)
        // 速さ 1.5 (読む比 3) と 0.5 (読む比 1 — 三次補間)
        for rate in [1.5, 0.5] {
            node.link.request(rate, kernel: RateKernel.make(ratio: rate * 2, cache: &cache))
            begin(4000, generation: 3)
            take([3000], generation: 3)
            _ = node.link.absorb()
        }
        seen += Self.meter(node)
        let expected: UInt64 = looping ? 11_132_763_863_789_462_943 : 16_505_230_869_607_131_029
        #expect(fingerprint(seen) == expected, "指紋 \(fingerprint(seen))")
    }

    // MARK: - 直に鳴らす経路 (``FileVoice``)

    /// `voice` に `frames` 標本を `chunk` ずつ描かせ、左右の標本を返す。
    private static func renderVoice(_ voice: FileVoice, _ frames: Int, chunk: Int) -> [Float] {
        let left = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer {
            left.deallocate()
            right.deallocate()
            free(list.unsafeMutablePointer)
        }
        var heard: [Float] = []
        var remaining = frames
        while remaining > 0 {
            let count = min(chunk, remaining)
            let bytes = UInt32(count * MemoryLayout<Float>.size)
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: left)
            list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: right)
            voice.render(frames: count, into: list)
            heard += UnsafeBufferPointer(start: left, count: count)
            heard += UnsafeBufferPointer(start: right, count: count)
            remaining -= count
        }
        return heard
    }

    @Test(
        "直に鳴らす経路でループを速さ 0.5・1.5・8 で鳴らした左右の標本 (モノラル・ステレオ・包絡・定位) が、直す前の木と同じ",
        arguments: [0.5, 1.5, 8])
    func fileVoiceAtRates(rate: Double) throws {
        var cache: [UInt64: RateKernel] = [:]
        var seen: [Float] = []
        let mono = try monoBuffer(Self.steps(6000, seed: 7))
        let stereo = try stereoBuffer(left: Self.steps(6000, seed: 19), right: Self.steps(6000, seed: 23))
        for buffer in [mono, stereo] {
            let voice = try #require(
                FileVoice(buffer: buffer, rate: rate, kernel: RateKernel.make(ratio: rate, cache: &cache)))
            voice.send(.play(start: 5900, looping: true), generation: 1)
            seen += Self.renderVoice(voice, 3000, chunk: 512)
            seen.append(Float(voice.played(generation: 1)))
            voice.pan(-0.4)
            seen += Self.renderVoice(voice, 1500, chunk: 333)
            // 包絡を掛けて、1 度だけで終わりまで鳴らす
            var shape = EnvelopeShape()
            shape.attack = 300
            shape.sustain = 700
            shape.release = 500
            shape.level = 0.6
            voice.send(FileEnvelope(shape: shape, offset: 0), generation: 2)
            voice.send(.play(start: 2000, looping: false), generation: 2)
            seen += Self.renderVoice(voice, 9000, chunk: 1024)
            seen.append(Float(voice.played(generation: 2)))
        }
        let expected: [Double: UInt64] = [
            0.5: 10_069_650_527_252_307_071, 1.5: 3_547_038_330_350_064_549, 8: 8_908_884_551_488_502_555,
        ]
        #expect(fingerprint(seen) == expected[rate], "指紋 \(fingerprint(seen))")
    }

    // MARK: - 合成の音

    @Test("音源・フィルタ (低域・高域・帯域)・リバーブ・ディレイを組んだラックの標本と各節の出口の写しが、直す前の木と同じ")
    func synthPatch() throws {
        let rack = SynthRack(sampleRate: 48_000)
        let sine = try addSource(rack, .wave(.sine), [.frequency: 440, .amplitude: 0.4, .panning: 0.5])
        let saw = try addSource(rack, .wave(.saw), [.frequency: 110, .amplitude: 0.3, .panning: -0.5])
        let pink = try addSource(rack, .noise(.pink), [.amplitude: 0.2])
        let square = try addSource(rack, .wave(.square), [.frequency: 220, .amplitude: 0.2])
        let white = try addSource(rack, .noise(.white), [.amplitude: 0.3, .panning: 0.2])
        let brown = try addSource(rack, .noise(.brown), [.amplitude: 0.5])
        let triangle = try addSource(
            rack, .wave(.triangle), [.frequency: 330, .amplitude: 0.6, .offset: 0.05, .panning: -0.8],
            playing: false)
        for (param, value) in [(SynthParam.attack, Float(0.02)), (.sustain, 0.05), (.level, 0.7), (.release, 0.04)] {
            rack.set(triangle.id, param, value)
        }
        rack.post(SynthCommand(op: .play, node: UInt8(triangle.id)))
        rack.post(SynthCommand(op: .trigger, node: UInt8(triangle.id)))
        let band = try #require(rack.addFilter(.bandPass))
        rack.set(band.id, .cutoff, 800)
        rack.set(band.id, .bandwidth, 300)
        connect(rack, band, to: [pink])
        let low = try #require(rack.addFilter(.lowPass))
        rack.set(low.id, .cutoff, 1500)
        connect(rack, low, to: [square])
        let high = try #require(rack.addFilter(.highPass))
        rack.set(high.id, .cutoff, 2000)
        rack.set(high.id, .resonance, 2)
        connect(rack, high, to: [white, brown])
        let reverb = try #require(rack.addReverb())
        rack.set(reverb.id, .room, 0.9)
        rack.set(reverb.id, .damping, 0.1)
        rack.set(reverb.id, .wetness, 0.8)
        connect(rack, reverb, to: [band, saw, high, triangle])
        let delay = try #require(rack.addDelay())
        rack.set(delay.id, .time, 0.1)
        rack.set(delay.id, .feedback, 0.4)
        connect(rack, delay, to: [low, sine])
        let nodes = [sine, saw, pink, square, white, brown, triangle, band, low, high, reverb, delay]
        var seen: [Float] = []
        let heard = render(rack, pieces: [1, 300, 4096, 511, 513, 7, 5000, 12_000, 2, 9000])
        seen += heard.left
        seen += heard.right
        // 途中で値を変え、止めてから尾を描く
        rack.set(high.id, .cutoff, 500)
        rack.set(reverb.id, .room, 0.3)
        rack.post(SynthCommand(op: .stop, node: UInt8(white.id)))
        let tail = render(rack, pieces: [2048, 6000])
        seen += tail.left
        seen += tail.right
        for node in nodes { seen += Self.meter(node) }
        #expect(fingerprint(seen) == 7_163_144_702_565_642_923, "指紋 \(fingerprint(seen))")
    }

    @Test(
        "ディレイを遅れ 1 標本・整数・小数・上限で、環を何周もさせ、途中で遅れと戻す割合を変えた標本が、直す前の木と同じ",
        arguments: [0, 0.25, 0.123_457, 5])
    func delayTimes(time: Float) throws {
        let rack = SynthRack(sampleRate: 8000)
        let source = try addSource(rack, .noise(.white), [.amplitude: 0.7])
        let delay = try #require(rack.addDelay())
        rack.set(delay.id, .time, time)
        rack.set(delay.id, .feedback, 0.7)
        connect(rack, delay, to: [source])
        var seen: [Float] = []
        func take(_ pieces: [Int]) {
            let heard = render(rack, pieces: pieces)
            seen += heard.left
            seen += heard.right
        }
        // 環の長さは 5 秒 (40002 標本)
        take([1, 7, 512, 4096, 40_002, 40_001, 3000])
        rack.set(delay.id, .time, 0.031)
        rack.set(delay.id, .feedback, 0.99)
        take([333, 9000])
        rack.post(SynthCommand(op: .stop, node: UInt8(source.id)))
        take([5000])
        let expected: [Float: UInt64] = [
            0: 12_319_911_122_990_639_925, 0.25: 5_725_676_981_088_563_049,
            0.123_457: 5_741_080_630_277_064_201, 5: 3_244_274_599_539_878_341,
        ]
        #expect(fingerprint(seen) == expected[time], "指紋 \(fingerprint(seen))")
    }

    // MARK: - マイクの畳み込みと環

    @Test("マイクの畳み込み (交互・分離・モノラル・3 チャンネル・-0) を小さな環へ何周も書いた標本が、直す前の木と同じ")
    func microphoneMix() {
        let ring = SampleRing(capacity: 97)
        var seen: [Float] = []
        let frames = 64
        // チャンネルごとの値。-0 だけの所 (どのチャンネルも -0) を混ぜる
        func value(_ frame: Int, _ channel: Int, _ round: Int) -> Float {
            if frame % 9 == 4 { return -0.0 }
            return Float(((frame &* 31 &+ channel &* 17 &+ round &* 5) % 41) - 20) / 7
        }
        // (置き場の数, 置き場ごとのチャンネルの数)
        let layouts: [[Int]] = [[2], [1, 1], [1], [3], [1, 2]]
        for round in 0..<12 {
            let layout = layouts[round % layouts.count]
            let list = AudioBufferList.allocate(maximumBuffers: layout.count)
            var storages: [UnsafeMutablePointer<Float>] = []
            var base = 0
            for (index, stride) in layout.enumerated() {
                let storage = UnsafeMutablePointer<Float>.allocate(capacity: frames * stride)
                for frame in 0..<frames {
                    for channel in 0..<stride { storage[frame * stride + channel] = value(frame, base + channel, round) }
                }
                storages.append(storage)
                list[index] = AudioBuffer(
                    mNumberChannels: UInt32(stride), mDataByteSize: UInt32(frames * stride * 4), mData: storage)
                base += stride
            }
            var stamp = AudioTimeStamp()
            stamp.mHostTime = UInt64(round)
            stamp.mFlags = .hostTimeValid
            MicrophoneSource.mix(list.unsafePointer, frames: frames - round, timestamp: &stamp, into: ring)
            seen += ring.latest(ring.capacity)
            seen.append(Float(ring.total))
            for storage in storages { storage.deallocate() }
            free(list.unsafeMutablePointer)
        }
        #expect(fingerprint(seen) == 9_295_043_041_854_519_529, "指紋 \(fingerprint(seen))")
    }

    @Test("環へ容量より長い・短い・0 個の書き込みを繰り返し、読み手が前の総数から写した区間が、直す前の木と同じ")
    func sampleRingWrites() {
        let ring = SampleRing(capacity: 50)
        var seen: [Float] = []
        var written = 0
        var read = 0
        for (round, count) in [0, 3, 49, 50, 51, 7, 120, 1, 0, 33, 64, 2].enumerated() {
            let offset = written
            ring.write(count: count, hostTime: UInt64(round)) { Float(offset + $0) / 3 }
            written += count
            if round % 2 == 1 {
                let (span, hostTime) = ring.snapshot(since: read)
                read = span.to
                seen.append(Float(span.base))
                seen.append(Float(span.from))
                seen += span.samples
                seen.append(Float(hostTime))
            }
            seen += ring.latest(ring.capacity)
        }
        #expect(fingerprint(seen) == 2_790_447_723_424_952_241, "指紋 \(fingerprint(seen))")
    }
}
