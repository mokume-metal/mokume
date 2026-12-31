// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore
@testable import MokumeMIDI

/// MIDI の機材から届いた値と機材の一覧を記録に載せ、記録の再生では CoreMIDI に触れずに同じフレームへ返す (#3572)。
///
/// 機材は偽の CoreMIDI (``FakeMIDIBackend``) で、値は入れ物へ直に入れる。GPU を要する。
@Suite(
    "MIDI の記録と再生",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct ReplayMIDITests {
    private func scratch() throws -> URL { try TestScratch.directory("mokume-replay-midi") }

    private func object(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func reasons(of written: [String: Any]) -> [String] {
        (written["unreproducible"] as? [[String: Any]])?.compactMap { $0["reason"] as? String } ?? []
    }

    /// ``MIDISketch`` を記録しながら回す。`body` はフレームの番号ごとに、`advance()` の前に呼ぶ。
    private func record(
        frames: Int, to url: URL, setup: @escaping (MIDISketch) -> Void, draw: @escaping (MIDISketch) -> Void,
        _ body: (Int) throws -> Void = { _ in }
    ) throws {
        MIDISketch.onSetup = setup
        MIDISketch.onDraw = draw
        defer { MIDISketch.onSetup = { _ in }; MIDISketch.onDraw = { _ in } }
        let runtime = try SketchRuntime(
            sketch: MIDISketch(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), persistsParams: false)
        try #require(runtime.startRecording(try #require(ReplayRequest(destination: url.path, generation: false))))
        for frame in 1...frames {
            try body(frame)
            try runtime.advance()
        }
        runtime.closePlugins()
    }

    /// 記録を ``MIDISketch`` で流す (期限は回数で持つ)。
    private func replay(
        _ url: URL, setup: @escaping (MIDISketch) -> Void, draw: @escaping (MIDISketch) -> Void
    ) throws -> ReplayPlayer.Report {
        MIDISketch.onSetup = setup
        MIDISketch.onDraw = draw
        defer { MIDISketch.onSetup = { _ in }; MIDISketch.onDraw = { _ in } }
        let written = try ReplayRecord.read(from: url)
        let player = ReplayPlayer(record: written, source: url.path, reportURL: nil)
        let runtime = try SketchRuntime(
            sketch: MIDISketch(), gpu: RenderDevice(), clock: .frameIndex(frameRate: written.frameRate), now: { 0 },
            onScreen: false, persistsParams: false, opensFacets: false, handover: player.clockStart)
        runtime.startReplaying(player)
        var advances = 0
        while !player.isFinished, advances < written.steps.count * 2 + 10 {
            player.beginAdvance(at: Double(advances))
            try runtime.advance()
            advances += 1
        }
        try #require(player.isFinished, "記録の終わりまで流せなかった: step \(player.nextOrdinal) / \(written.steps.count)")
        let result = try #require(runtime.finishReplaying())
        runtime.closePlugins()
        return result
    }

    /// 入力の機材 1 台と出力の機材 1 台が見える、偽の CoreMIDI。
    private func backend() -> FakeMIDIBackend {
        let backend = FakeMIDIBackend()
        backend.current = [FakeMIDIBackend.source(1, "Pad")]
        backend.currentDestinations = [FakeMIDIBackend.source(2, "Synth", endpoint: 2)]
        return backend
    }

    @Test("届いたメッセージ・つまみ・クロックと一覧は記録に載り、再生では CoreMIDI に触れず送りもせずに、同じフレームへ届く")
    func midiIsRecordedAndReplayedWithoutCoreMIDI() throws {
        let url = try scratch().appendingPathComponent("take.json")
        var hub = MIDIHub(backend: backend())
        var port: MIDIPort?
        var output: MIDIOutput?
        var listed: [[String]] = []
        var heard: [Int: String] = [:]
        let setup: (MIDISketch) -> Void = { sketch in
            let devices = sketch.midiDevices(from: hub)
            let outputs = sketch.midiOutputs(from: hub)
            listed.append(devices.map(\.name) + outputs.map(\.name))
            if let device = devices.first { port = sketch.createMIDI(device, hub: hub, calledAs: "createMIDI(_:)") }
            if let device = outputs.first {
                output = sketch.createMIDIOutput(device, hub: hub, calledAs: "createMIDIOutput(_:)")
            }
        }
        let draw: (MIDISketch) -> Void = { sketch in
            guard let port else { return }
            let seen = "\(port.messages) \(String(describing: port.controlChange(1))) \(port.beat)"
            if !port.messages.isEmpty || port.beat > 0 { heard[sketch.frameCount] = seen }
            sketch.expose("seen", seen)
            if sketch.frameCount == 4 { output?.send(.noteOn(channel: 1, note: 60, velocity: 100)) }
        }

        let recording = backend()
        hub = MIDIHub(backend: recording)
        try record(frames: 5, to: url, setup: setup, draw: draw) { frame in
            guard frame == 3, let inbox = port?.inbox else { return }
            inbox.receive(.controlChange(channel: 1, controller: 1, value: 127))
            inbox.receive(.noteOn(channel: 1, note: 64, velocity: 90))
            inbox.receive(.start)
            for _ in 0..<24 { inbox.receive(.clock) }
        }
        #expect(recording.started == 1 && recording.connectAttempts == 1)
        #expect(listed == [["Pad", "Synth"]])
        let recorded = heard
        #expect(recorded.keys.sorted() == [3, 4, 5], "\(recorded)")
        #expect(recorded[3]?.hasSuffix("Optional(1.0) 1") == true, "\(recorded)")
        #expect(!recording.sent.isEmpty, "記録している実行は送る")
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        let start = try #require(written["start"] as? [String: Any])
        let devices = try #require(start["devices"] as? [[String: Any]])
        #expect(devices.map { $0["list"] as? String } == ["midiDevices", "midiOutputs"])

        // 再生: 見える機材の無い係を渡しても、記録した実行が見た一覧が返る
        let replaying = FakeMIDIBackend()
        hub = MIDIHub(backend: replaying)
        port = nil
        output = nil
        listed = []
        heard = [:]
        let report = try replay(url, setup: setup, draw: draw)
        #expect(replaying.started == 0, "再生で CoreMIDI の見張りを始めた")
        #expect(replaying.connectAttempts == 0, "再生で機材に繋いだ")
        #expect(replaying.sent.isEmpty, "再生で送った")
        #expect(listed == [["Pad", "Synth"]], "記録した実行が見た一覧を返す")
        #expect(heard == recorded)
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("MIDI の入り口と出力の状態は再生の同じフレームに返り、記録した列を流す入り口も同じになる")
    func theStateOfMIDIIsReplayed() throws {
        let directory = try scratch()
        let devices = backend()
        var hub = MIDIHub(backend: devices)
        var port: MIDIPort?
        var output: MIDIOutput?
        var states: [String] = []
        func line() -> String {
            "\(port?.state.rawValue ?? "") \(port?.report?.state.rawValue ?? "") \(output?.state.rawValue ?? "")"
        }
        let setup: (MIDISketch) -> Void = { sketch in
            port = sketch.midiDevices(from: hub).first.map { sketch.createMIDI($0, hub: hub, calledAs: "createMIDI(_:)") }
            output = sketch.midiOutputs(from: hub).first.map {
                sketch.createMIDIOutput($0, hub: hub, calledAs: "createMIDIOutput(_:)")
            }
            // 作った直後の状態で分ける作品が、記録しているときだけ別の側へ進まない
            states.append(line())
        }
        let readState: (MIDISketch) -> Void = { sketch in
            states.append(line())
            sketch.expose("states", line())
        }
        let state = directory.appendingPathComponent("state.json")
        try record(frames: 5, to: state, setup: setup, draw: readState) { frame in
            if frame == 2 { devices.currentDestinations = [] }
            if frame == 3 { devices.current = [] }
            if frame == 5 { devices.currentDestinations = [FakeMIDIBackend.source(2, "Synth", endpoint: 2)] }
            hub.refresh()
        }
        let recorded = states
        #expect(
            recorded == [
                "running running running", "running running running", "running running disconnected",
                "disconnected disconnected disconnected", "disconnected disconnected disconnected",
                "disconnected disconnected running",
            ])
        let holding = try object(at: state)
        #expect(holding["unreproducible"] == nil, "\(reasons(of: holding))")
        let start = try #require(holding["start"] as? [String: Any])
        #expect((start["states"] as? [[String: Any]])?.count == 2)
        let steps = try #require(holding["steps"] as? [[String: Any]])
        #expect(steps.map { ($0["states"] as? [[String: Any]])?.count ?? 0 } == [0, 1, 1, 0, 1])
        hub = MIDIHub(backend: FakeMIDIBackend())
        states = []
        let replayed = try replay(state, setup: setup, draw: readState)
        #expect(states == recorded, "\(states)")
        #expect(replayed.matched && replayed.unreproducible.isEmpty, "\(String(describing: replayed.firstMismatch))")

        // 記録した列を流す入り口は、状態がフレームの数え方だけで決まる。値は記録に載り、流しても同じ
        let sequence = directory.appendingPathComponent("sequence.json")
        var seen: [String] = []
        let recordedSetup: (MIDISketch) -> Void = { sketch in
            port = sketch.createMIDI(messages: [[.controlChange(channel: 1, controller: 1, value: 64)], nil])
        }
        let recordedDraw: (MIDISketch) -> Void = { sketch in
            let line = "\(port?.messages ?? []) \(String(describing: port?.controlChange(1))) \(port?.state.rawValue ?? "")"
            seen.append(line)
            sketch.expose("seen", line)
        }
        try record(frames: 3, to: sequence, setup: recordedSetup, draw: recordedDraw)
        let first = seen
        #expect(try object(at: sequence)["unreproducible"] == nil)
        seen = []
        let report = try replay(sequence, setup: recordedSetup, draw: recordedDraw)
        #expect(seen == first)
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }
}

@Suite("MIDI の値の記録の形")
struct MIDIRecordCodingTests {
    @Test("つまみの現在値は、チャンネルごとと最新の値を持ったまま JSON を往復する")
    func controllersRoundTrip() throws {
        let inbox = MIDIInbox(name: "midi", state: .running)
        inbox.receive(.controlChange(channel: 1, controller: 1, value: 127))
        inbox.receive(.controlChange(channel: 2, controller: 1, value: 0))
        inbox.receive(.controlChange(channel: 2, controller: 7, value: 64))
        let controllers = try #require(inbox.controllers.take())
        let data = try JSONEncoder().encode(controllers)
        let decoded = try JSONDecoder().decode(MIDIControllers.self, from: data)
        #expect(decoded == controllers)
        #expect(decoded.value(controller: 7, channel: 2) == 64 && decoded.value(controller: 1, channel: 1) == 127)
        #expect(decoded.value(controller: 1, channel: nil) == 0)
    }

    @Test("チャンネルか番号が範囲の外のつまみは読まずに断る")
    func controllersOutOfRangeAreRefused() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(MIDIControllers.self, from: Data(#"{"channels":[[17,1,0]],"latest":[]}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(MIDIControllers.self, from: Data(#"{"channels":[],"latest":[[128,0]]}"#.utf8))
        }
    }

    @Test("クロックは数と走っているかを持って往復する")
    func clockRoundTrip() throws {
        let clock = try JSONDecoder().decode(MIDIClock.self, from: Data(#"{"count":48,"isRunning":false}"#.utf8))
        #expect(clock.beat == 2 && !clock.isRunning)
        #expect(try JSONDecoder().decode(MIDIClock.self, from: JSONEncoder().encode(clock)) == clock)
    }
}
