// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeDiagnostics
import MokumeTestSupport
import Testing
import mokume

@testable import MokumeCore

/// 音・カメラ・手の関節点・通信・MIDI・シリアル・ゲームパッドを作る API を、スケッチの型の側から呼ぶ (#4417)。
///
/// 実行の外では、同じ所から呼んだインスタンスの側と、投げるエラーの型と全文・警告の全文を比べる。デバイスにもポートにも
/// 触れる前に断ることを見るので、GPU は要らない。
@MainActor
@Suite("走っている実行の外から呼んだ、型の側の音・カメラ・通信の API")
struct SeamsOnTypeOutsideRunTests {
    final class Plain: Sketch {
        init() {}
        func draw() {}
    }

    /// 1 つの API の、2 つの側の呼び方。
    struct Call {
        let name: String
        let instance: (any Sketch) throws -> Void
        let type: (any Sketch.Type) throws -> Void
    }

    /// デバイスの値を渡さずに呼べる作る API の全部。
    static let calls: [Call] = [
        Call(name: "loadSound(_:)", instance: { _ = try $0.loadSound("a.wav") }, type: { _ = try $0.loadSound("a.wav") }),
        Call(name: "createSinOsc()", instance: { _ = $0.createSinOsc() }, type: { _ = $0.createSinOsc() }),
        Call(name: "createSqrOsc()", instance: { _ = $0.createSqrOsc() }, type: { _ = $0.createSqrOsc() }),
        Call(name: "createTriOsc()", instance: { _ = $0.createTriOsc() }, type: { _ = $0.createTriOsc() }),
        Call(name: "createSawOsc()", instance: { _ = $0.createSawOsc() }, type: { _ = $0.createSawOsc() }),
        Call(name: "createWhiteNoise()", instance: { _ = $0.createWhiteNoise() }, type: { _ = $0.createWhiteNoise() }),
        Call(name: "createPinkNoise()", instance: { _ = $0.createPinkNoise() }, type: { _ = $0.createPinkNoise() }),
        Call(name: "createBrownNoise()", instance: { _ = $0.createBrownNoise() }, type: { _ = $0.createBrownNoise() }),
        Call(name: "createLowPass()", instance: { _ = $0.createLowPass() }, type: { _ = $0.createLowPass() }),
        Call(name: "createHighPass()", instance: { _ = $0.createHighPass() }, type: { _ = $0.createHighPass() }),
        Call(name: "createBandPass()", instance: { _ = $0.createBandPass() }, type: { _ = $0.createBandPass() }),
        Call(name: "createReverb()", instance: { _ = $0.createReverb() }, type: { _ = $0.createReverb() }),
        Call(name: "createDelay()", instance: { _ = $0.createDelay() }, type: { _ = $0.createDelay() }),
        Call(name: "createAudioIn(device:)", instance: { _ = $0.createAudioIn() }, type: { _ = $0.createAudioIn() }),
        Call(
            name: "createAudioIn(file:)", instance: { _ = try $0.createAudioIn(file: "a.wav") },
            type: { _ = try $0.createAudioIn(file: "a.wav") }),
        Call(
            name: "createAudioIn(samples:sampleRate:)",
            instance: { _ = try $0.createAudioIn(samples: [0.1], sampleRate: 48_000) },
            type: { _ = try $0.createAudioIn(samples: [0.1], sampleRate: 48_000) }),
        Call(
            name: "createCapture(_:_:device:mirrored:)", instance: { _ = try $0.createCapture() },
            type: { _ = try $0.createCapture() }),
        Call(
            name: "createCapture(frames:mirrored:)", instance: { _ = try $0.createCapture(frames: [red]) },
            type: { _ = try $0.createCapture(frames: [red]) }),
        Call(
            name: "createVideo(_:)", instance: { _ = try $0.createVideo("a.mov") },
            type: { _ = try $0.createVideo("a.mov") }),
        Call(
            name: "createHandPose(results:)", instance: { _ = $0.createHandPose(results: [nil]) },
            type: { _ = $0.createHandPose(results: [nil]) }),
        Call(
            name: "createTCPServer(_:)", instance: { _ = try $0.createTCPServer(65_531) },
            type: { _ = try $0.createTCPServer(65_531) }),
        Call(
            name: "createTCPServer(messages:)", instance: { _ = $0.createTCPServer(messages: [["a"]]) },
            type: { _ = $0.createTCPServer(messages: [["a"]]) }),
        Call(
            name: "createWebSocketServer(_:)", instance: { _ = try $0.createWebSocketServer(65_530) },
            type: { _ = try $0.createWebSocketServer(65_530) }),
        Call(
            name: "createWebSocketServer(messages:)", instance: { _ = $0.createWebSocketServer(messages: [["a"]]) },
            type: { _ = $0.createWebSocketServer(messages: [["a"]]) }),
        Call(
            name: "createTCPClient(_:_:)", instance: { _ = try $0.createTCPClient("127.0.0.1", 65_529) },
            type: { _ = try $0.createTCPClient("127.0.0.1", 65_529) }),
        Call(
            name: "createTCPClient(messages:)", instance: { _ = $0.createTCPClient(messages: [["a"]]) },
            type: { _ = $0.createTCPClient(messages: [["a"]]) }),
        Call(
            name: "createWebSocketClient(_:)",
            instance: { _ = try $0.createWebSocketClient("ws://127.0.0.1:65528/") },
            type: { _ = try $0.createWebSocketClient("ws://127.0.0.1:65528/") }),
        Call(
            name: "createWebSocketClient(messages:)", instance: { _ = $0.createWebSocketClient(messages: [["a"]]) },
            type: { _ = $0.createWebSocketClient(messages: [["a"]]) }),
        Call(
            name: "createUDP(listen:send:)", instance: { _ = try $0.createUDP(listen: 65_527) },
            type: { _ = try $0.createUDP(listen: 65_527) }),
        Call(
            name: "createUDP(messages:)", instance: { _ = $0.createUDP(messages: [["a"]]) },
            type: { _ = $0.createUDP(messages: [["a"]]) }),
        Call(
            name: "createOSC(listen:send:)", instance: { _ = try $0.createOSC(listen: 65_525) },
            type: { _ = try $0.createOSC(listen: 65_525) }),
        Call(
            name: "createOSC(send:)", instance: { _ = try $0.createOSC(send: (host: "127.0.0.1", port: 65_524)) },
            type: { _ = try $0.createOSC(send: (host: "127.0.0.1", port: 65_524)) }),
        Call(
            name: "createOSC(messages:)", instance: { _ = $0.createOSC(messages: [[OSCMessage("/a")]]) },
            type: { _ = $0.createOSC(messages: [[OSCMessage("/a")]]) }),
        Call(
            name: "createSerial(lines:)", instance: { _ = $0.createSerial(lines: [["a"]]) },
            type: { _ = $0.createSerial(lines: [["a"]]) }),
        Call(
            name: "createMIDI(messages:)", instance: { _ = $0.createMIDI(messages: [nil]) },
            type: { _ = $0.createMIDI(messages: [nil]) }),
        Call(
            name: "createGamepad(inputs:)", instance: { _ = $0.createGamepad(inputs: [nil]) },
            type: { _ = $0.createGamepad(inputs: [nil]) }),
    ]

    static let red = DisplayImage(
        width: 4, height: 4, bytes: Array(repeating: [255, 0, 0, 255], count: 16).flatMap { $0 })

    /// 呼んで残ったもの。投げたエラーの型と全文、出た警告の全文。
    struct Outcome: Equatable {
        var failure: String?
        var warnings: [String]
    }

    private func outcome(_ body: () throws -> Void) -> Outcome {
        let log = OutsideRun()
        var failure: String?
        Diagnostics.$digest.withValue(WarningDigest()) {
            OutsideRun.$current.withValue(log) {
                do { try body() } catch { failure = "\(type(of: error)): \(error)" }
            }
        }
        return Outcome(failure: failure, warnings: log.messages)
    }

    @Test("型の側から呼んでも、インスタンスの側と同じエラーと警告になり、2 度呼んでも警告は増えない")
    func theTypeSideAnswersAsTheInstanceSide() {
        let sketch = Plain()
        for call in Self.calls {
            let expected = outcome { try call.instance(sketch) }
            #expect(
                expected.warnings.count == 1 && expected.warnings[0].hasPrefix("\(call.name) only works inside setup()"),
                "比べる相手が断っていない: \(call.name): \(expected)")
            let actual = outcome { try call.type(Plain.self) }
            #expect(actual == expected, "\(call.name): \(actual) / インスタンスの側: \(expected)")
            let twice = outcome {
                try? call.type(Plain.self)
                try call.type(Plain.self)
            }
            #expect(twice == expected, "\(call.name) を 2 度: \(twice)")
        }
    }
}

/// `init` で型の側から作ったものは、`setup()` で作ったものと同じに実行へ加わり、同じに片付く (#4417)。GPU を要する。
///
/// 列を流す形だけで作るので、デバイスにもポートにも触れない。
@MainActor
@Suite(
    "init で作った音・カメラ・通信は、setup() で作ったものと同じに働く", .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct SeamsInInitTests {
    /// 2 つのスケッチが持つもの。作る側だけが違う。
    struct Seams {
        let camera: Capture
        let hands: HandPose
        let pad: Gamepad
        let midi: MIDIPort
        let osc: OSCPort
        let tcp: TCPServer
        let serial: Serial
        let audio: AudioIn

        /// 1 フレームで見えるもの。
        var seen: String {
            [
                "\(camera.image.get(0, 0).premultipliedRed) \(camera.isNewFrame)",
                "\(String(describing: hands.hostTime))", "\(pad.isPressed(.a))", "\(midi.messages)", "\(osc.messages)",
                "\(tcp.messages)", "\(serial.lines)", "\(audio.rms) \(audio.isNewFrame)",
            ].joined(separator: " | ")
        }

        var states: [SourceState] {
            [camera.state, hands.state, pad.state, midi.state, osc.state, tcp.state, serial.state, audio.state]
        }
    }

    static func solid(_ red: UInt8) -> DisplayImage {
        DisplayImage(width: 4, height: 4, bytes: Array(repeating: [red, 0, 0, 255], count: 16).flatMap { $0 })
    }

    static let frames = [solid(255), solid(0), solid(0)]
    static let results: [HandPoseResult?] = (1...3).map { HandPoseResult(hostTime: $0, hands: []) }
    static let inputs: [GamepadInput?] = [GamepadInput(pressed: [.a]), GamepadInput(), nil]
    static let notes: [[MIDIMessage]?] = [[.noteOn(channel: 1, note: 60, velocity: 90)], [], [.start]]
    static let samples: [Float] = (0..<48_000).map { Float($0 % 100) / 100 * Float($0) / 48_000 }

    /// `let` を `init` で埋めるスケッチ。
    final class InInit: Sketch {
        static var settings: SketchSettings { .size(8, 8) }
        let seams: Seams
        private(set) var seen: [String] = []

        init() throws {
            seams = Seams(
                camera: try Self.createCapture(frames: SeamsInInitTests.frames),
                hands: Self.createHandPose(results: results), pad: Self.createGamepad(inputs: inputs),
                midi: Self.createMIDI(messages: notes),
                osc: Self.createOSC(messages: [[OSCMessage("/a", 1)], [], [OSCMessage("/b", 2)]]),
                tcp: Self.createTCPServer(messages: [["a"], [], ["b"]]),
                serial: Self.createSerial(lines: [["1"], ["2"], []]),
                audio: try Self.createAudioIn(samples: samples, sampleRate: 48_000))
        }

        func draw() { seen.append(seams.seen) }
    }

    /// 同じものを `setup()` で作るスケッチ。
    final class InSetup: Sketch {
        static var settings: SketchSettings { .size(8, 8) }
        private(set) var seams: Seams?
        private(set) var seen: [String] = []

        init() {}

        func setup() throws {
            seams = Seams(
                camera: try createCapture(frames: SeamsInInitTests.frames), hands: createHandPose(results: results),
                pad: createGamepad(inputs: inputs), midi: createMIDI(messages: notes),
                osc: createOSC(messages: [[OSCMessage("/a", 1)], [], [OSCMessage("/b", 2)]]),
                tcp: createTCPServer(messages: [["a"], [], ["b"]]), serial: createSerial(lines: [["1"], ["2"], []]),
                audio: try createAudioIn(samples: samples, sampleRate: 48_000))
        }

        func draw() { if let seams { seen.append(seams.seen) } }
    }

    private func run<S: Sketch>(_ make: @autoclosure () throws -> S) throws -> (sketch: S, runtime: SketchRuntime) {
        let runtime = try SketchRuntime(
            sketchType: S.self, making: make, gpu: RenderDevice(), clock: .frameIndex(frameRate: 60),
            persistsParams: false)
        for _ in 0..<5 { try runtime.advance() }
        return (try #require(runtime.sketch as? S), runtime)
    }

    @Test("同じ列からは、同じフレームに同じものが届き、実行の終わりに同じ状態で止まる")
    func whatIsMadeInInitRunsLikeWhatIsMadeInSetup() throws {
        let log = OutsideRun()
        try OutsideRun.$current.withValue(log) {
            let early = try run(InInit())
            let late = try run(InSetup())
            let lateSeams = try #require(late.sketch.seams)
            #expect(early.sketch.seen.count == 5)
            #expect(Set(early.sketch.seen).count > 1, "列が 1 つも進んでいない: \(early.sketch.seen)")
            #expect(early.sketch.seen == late.sketch.seen)
            #expect(early.sketch.seams.states == lateSeams.states)
            early.runtime.closePlugins()
            late.runtime.closePlugins()
            #expect(early.sketch.seams.states == lateSeams.states)
            #expect(early.sketch.seams.states.allSatisfy { $0 == .stopped }, "\(early.sketch.seams.states)")
        }
        #expect(log.messages.isEmpty, "\(log.messages)")
    }

    /// 前の実行が立っている間に、別の実行を作るスケッチ。
    final class Outer: Sketch {
        static var settings: SketchSettings { .size(8, 8) }
        nonisolated(unsafe) static var inner: SketchRuntime?
        let port: TCPServer

        init() throws {
            let inner = try SketchRuntime(
                sketchType: InInit.self, making: { try InInit() }, gpu: RenderDevice(),
                clock: .frameIndex(frameRate: 60), persistsParams: false)
            Self.inner = inner
            port = Self.createTCPServer(messages: [["outer"]])
        }

        func draw() {}
    }

    @Test("init の中で別の実行を組んでも、作ったものは自分の実行へ加わる")
    func nestedRunsKeepTheirOwnSeams() throws {
        defer { Outer.inner = nil }
        let outer = try run(Outer())
        let inner = try #require(Outer.inner)
        try inner.advance()
        let seen = try #require((inner.sketch as? InInit)?.seams)
        #expect(seen.tcp.messages == ["a"])
        outer.runtime.closePlugins()
        #expect(outer.sketch.port.state == .stopped)
        #expect(seen.tcp.state != .stopped, "別の実行の終わりでは止まらない")
        inner.closePlugins()
        #expect(seen.tcp.state == .stopped)
    }
}
