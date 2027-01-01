// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeCore

// 合成の音を処理する素 (#1980)。``SynthKernels`` と同じく、機材にも時計にも触れず、1 標本ずつ
// 進む状態機械である。状態の置き場は作るときに 1 度だけ確保し、標本を処理する間は確保しない
// ([ADR-0042] 決定 7)。
//
// [ADR-0042]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0042-camera-and-audio-standard.md

/// 濾波器の形。
nonisolated enum FilterShape: UInt8, Sendable {
    /// 切れ目より低い音を通す。
    case lowPass
    /// 切れ目より高い音を通す。
    case highPass
    /// 中心の周りの帯域を通す。
    case bandPass
}

/// 2 次の濾波器 (biquad)。係数は RBJ の Audio EQ Cookbook の式で、転置直接形 II で進める。
///
/// 係数と状態は倍精度で持つ。低い切れ目 (数十 Hz) で単精度だと状態が荒れるため。
nonisolated struct Biquad {
    private var b0 = 1.0
    private var b1 = 0.0
    private var b2 = 0.0
    private var a1 = 0.0
    private var a2 = 0.0
    private var z1 = 0.0
    private var z2 = 0.0

    /// 係数を決める。状態は残す (動かしている最中に切れ目を変えても途切れない)。
    ///
    /// - Parameters:
    ///   - frequency: 切れ目 (低域・高域) か中心 (帯域) の周波数 (Hz)。
    ///   - quality: 切れ目での山の高さ (Q)。0.7071 で山が出ない。
    mutating func configure(
        _ shape: FilterShape, frequency: Double, quality: Double, sampleRate: Double
    ) {
        let omega = 2 * Double.pi * frequency / sampleRate
        let cosine = RuntimeMath.cos(omega)
        let alpha = RuntimeMath.sin(omega) / (2 * quality)
        let a0 = 1 + alpha
        switch shape {
        case .lowPass:
            b0 = (1 - cosine) / 2
            b1 = 1 - cosine
            b2 = (1 - cosine) / 2
        case .highPass:
            b0 = (1 + cosine) / 2
            b1 = -(1 + cosine)
            b2 = (1 + cosine) / 2
        case .bandPass:
            // 中心で利得が 1 になる形
            b0 = alpha
            b1 = 0
            b2 = -alpha
        }
        a1 = -2 * cosine / a0
        a2 = (1 - alpha) / a0
        b0 /= a0
        b1 /= a0
        b2 /= a0
    }

    mutating func process(_ input: Float) -> Float {
        let x = Double(input)
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return Float(y)
    }

    /// 状態を 0 に戻す。
    mutating func reset() {
        z1 = 0
        z2 = 0
    }
}

/// 遅れを持つ環。置き場は作るときに 1 度だけ確保する。
nonisolated final class DelayLine {
    let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private var write = 0

    init(capacity: Int) {
        self.capacity = max(2, capacity)
        storage = .allocate(capacity: self.capacity)
        storage.initialize(repeating: 0, count: self.capacity)
    }

    deinit {
        storage.deallocate()
    }

    /// `samples` 標本前の値 (小数は前後の線形補間)。`samples` は 1 以上 `capacity - 1` 以下。
    func read(_ samples: Double) -> Float {
        let delay = min(max(samples, 1), Double(capacity - 1))
        var position = Double(write) - delay
        if position < 0 { position += Double(capacity) }
        let index = Int(position)
        let fraction = Float(position - Double(index))
        let next = index + 1 == capacity ? 0 : index + 1
        return storage[index] * (1 - fraction) + storage[next] * fraction
    }

    /// 値を置いて 1 標本進める。
    func push(_ value: Float) {
        storage[write] = value
        write = write + 1 == capacity ? 0 : write + 1
    }

    /// `frames` 標本の反響を重ねる。1 標本ごとに ``read(_:)`` → ``push(_:)`` を呼ぶのと同じ式・同じ順で、
    /// 書く位置を局所に写して回す。`input` と `output` は同じ置き場でもよい。
    func echo(
        _ input: UnsafePointer<Float>, into output: UnsafeMutablePointer<Float>, frames: Int,
        delay samples: Double, feedback: Float
    ) {
        let storage = self.storage
        let capacity = self.capacity
        let length = Double(capacity)
        let delay = min(max(samples, 1), Double(capacity - 1))
        var write = self.write
        for offset in 0..<frames {
            var position = Double(write) - delay
            if position < 0 { position += length }
            let index = Int(position)
            let fraction = Float(position - Double(index))
            let next = index + 1 == capacity ? 0 : index + 1
            let echo = storage[index] * (1 - fraction) + storage[next] * fraction
            let value = input[offset]
            storage[write] = value + feedback * echo
            write = write + 1 == capacity ? 0 : write + 1
            output[offset] = value + echo
        }
        self.write = write
    }

    func reset() {
        storage.update(repeating: 0, count: capacity)
        write = 0
    }
}

/// 反響を繰り返すディレイ。**元の音に、`time` 秒遅れた同じ大きさの音を重ね、その音を
/// `feedback` の割合で小さくしながら繰り返す。**
///
/// 入力 `x` に対し、`e[n] = line[n - D]`、`line[n] = x[n] + feedback × e[n]`、出力は `x[n] + e[n]`。
/// インパルスを入れると、`D` 標本ごとに 1、`feedback`、`feedback²`、… の反響が並ぶ。
nonisolated final class EchoKernel {
    /// 作れる最大の遅れ (秒)。置き場を作るときに決める。
    static let maximumSeconds = 5.0
    /// 既定の遅れ (秒)。
    static let defaultSeconds: Float = 0.25
    /// 戻す割合の上限。1 に届くと減らずに溜まり続けるので、手前で止める。
    static let maximumFeedback: Float = 0.99

    private let sampleRate: Double
    private let line: DelayLine
    private(set) var delay: Double = 0
    private(set) var feedback: Float = 0.5

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        line = DelayLine(capacity: Int(Self.maximumSeconds * sampleRate) + 2)
        configure(time: Self.defaultSeconds, feedback: 0.5)
    }

    /// `time` 秒の遅れと戻す割合を決める。範囲の外は端へ丸める。
    func configure(time: Float, feedback: Float) {
        let seconds = min(max(Double(time), 0), Self.maximumSeconds)
        delay = max(1, seconds * sampleRate)
        self.feedback = min(max(feedback, 0), Self.maximumFeedback)
    }

    func process(_ input: Float) -> Float {
        let echo = line.read(delay)
        line.push(input + feedback * echo)
        return input + echo
    }

    /// `frames` 標本を処理する。``process(_:)`` を 1 標本ずつ呼ぶのと同じ値になる。
    func process(_ input: UnsafePointer<Float>, into output: UnsafeMutablePointer<Float>, frames: Int) {
        line.echo(input, into: output, frames: frames, delay: delay, feedback: feedback)
    }

    func reset() {
        line.reset()
    }
}

/// リバーブ。Freeverb (Jezar at Dreampoint) の並べ方 — 並列の 8 本の櫛形濾波器の後に、直列の
/// 4 本の全域通過濾波器 — の 1 チャンネル版。
///
/// 長さは 44.1 kHz で決められたものを、標本化率に比例して直す。置き場は作るときに 1 度だけ
/// 確保する。
nonisolated final class ReverbKernel {
    private static let combLengths: InlineArray<8, Int> = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
    private static let allpassLengths: InlineArray<4, Int> = [556, 441, 341, 225]
    /// 入力を絞る (櫛形を 8 本足すと大きくなりすぎるため)。
    private static let inputGain: Float = 0.015
    /// 残響の音を、入力と同じくらいの大きさへ戻す。
    private static let wetGain: Float = 3
    /// まとめて処理する標本の数の上限 (``tank`` の長さ)。
    private static let block = 512

    private var combs: InlineArray<8, Comb>
    private var allpasses: InlineArray<4, Allpass>
    private var wet: Float = 0.5
    /// まとめて処理するときの、櫛形の和 (と全域通過を通した値) の置き場。
    private let tank: UnsafeMutablePointer<Float>

    init(sampleRate: Double) {
        let scale = sampleRate / 44_100
        combs = InlineArray { Comb(length: Int((Double(Self.combLengths[$0]) * scale).rounded())) }
        allpasses = InlineArray { Allpass(length: Int((Double(Self.allpassLengths[$0]) * scale).rounded())) }
        tank = .allocate(capacity: Self.block)
        tank.initialize(repeating: 0, count: Self.block)
        configure(room: 0.5, damp: 0.5, wet: 0.5)
    }

    deinit {
        tank.deallocate()
    }

    /// 部屋の大きさ・高い音の吸われ方・残響の割合 (どれも 0〜1。範囲の外は端へ丸める)。
    func configure(room: Float, damp: Float, wet: Float) {
        let size = min(max(room, 0), 1)
        let damping = min(max(damp, 0), 1) * 0.4
        for index in combs.indices {
            combs[index].feedback = size * 0.28 + 0.7
            combs[index].damping = damping
        }
        self.wet = min(max(wet, 0), 1)
    }

    func process(_ input: Float) -> Float {
        let scaled = input * Self.inputGain
        var tank: Float = 0
        for index in combs.indices { tank += combs[index].process(scaled) }
        for index in allpasses.indices { tank = allpasses[index].process(tank) }
        return input * (1 - wet) + tank * Self.wetGain * wet
    }

    /// `frames` 標本を処理する。``process(_:)`` を 1 標本ずつ呼ぶのと同じ値になる — 各濾波器の状態は互いに
    /// 独立なので、濾波器ごとにまとめて進めても、1 標本の中で足す順 (櫛形 0→7、全域通過 0→3) は変わらない。
    func process(_ input: UnsafePointer<Float>, into output: UnsafeMutablePointer<Float>, frames: Int) {
        var done = 0
        while done < frames {
            let count = min(Self.block, frames - done)
            let source = input + done
            tank.update(repeating: 0, count: count)
            for index in combs.indices {
                combs[index].accumulate(source, gain: Self.inputGain, into: tank, count: count)
            }
            for index in allpasses.indices { allpasses[index].process(tank, count: count) }
            let wet = self.wet
            for offset in 0..<count {
                output[done + offset] = source[offset] * (1 - wet) + tank[offset] * Self.wetGain * wet
            }
            done += count
        }
    }

    func reset() {
        for index in combs.indices { combs[index].reset() }
        for index in allpasses.indices { allpasses[index].reset() }
    }

    /// 高い音を吸いながら戻る櫛形濾波器。置き場は自分だけが持ち、捨てるときに解放する。
    private struct Comb: ~Copyable {
        private let storage: UnsafeMutablePointer<Float>
        private let length: Int
        private var index = 0
        private var store: Float = 0
        var feedback: Float = 0.84
        var damping: Float = 0.2

        init(length: Int) {
            self.length = max(1, length)
            storage = .allocate(capacity: self.length)
            storage.initialize(repeating: 0, count: self.length)
        }

        deinit {
            storage.deallocate()
        }

        @inline(__always)
        mutating func process(_ input: Float) -> Float {
            let output = storage[index]
            store = output * (1 - damping) + store * damping
            storage[index] = input + store * feedback
            index = index + 1 == length ? 0 : index + 1
            return output
        }

        /// `count` 標本の `input × gain` を通し、出口を `sum` へ足す。
        mutating func accumulate(
            _ input: UnsafePointer<Float>, gain: Float, into sum: UnsafeMutablePointer<Float>, count: Int
        ) {
            for offset in 0..<count { sum[offset] += process(input[offset] * gain) }
        }

        mutating func reset() {
            storage.update(repeating: 0, count: length)
            index = 0
            store = 0
        }
    }

    /// 全域通過濾波器。残響の粒を滑らかにする。置き場は自分だけが持ち、捨てるときに解放する。
    private struct Allpass: ~Copyable {
        private let storage: UnsafeMutablePointer<Float>
        private let length: Int
        private var index = 0

        init(length: Int) {
            self.length = max(1, length)
            storage = .allocate(capacity: self.length)
            storage.initialize(repeating: 0, count: self.length)
        }

        deinit {
            storage.deallocate()
        }

        @inline(__always)
        mutating func process(_ input: Float) -> Float {
            let buffered = storage[index]
            let output = buffered - input
            storage[index] = input + buffered * 0.5
            index = index + 1 == length ? 0 : index + 1
            return output
        }

        /// `count` 標本を、置き場の中で通す。
        mutating func process(_ values: UnsafeMutablePointer<Float>, count: Int) {
            for offset in 0..<count { values[offset] = process(values[offset]) }
        }

        mutating func reset() {
            storage.update(repeating: 0, count: length)
            index = 0
        }
    }
}
