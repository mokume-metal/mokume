// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import GameController
import Testing

@testable import MokumeCore
@testable import MokumeGamepad

/// パッドのボタン・スティックと一覧を記録に載せ、記録の再生では GameController に触れずに同じフレームへ返す (#3572)。
///
/// 機材は仮の `GCController` を係 (``GamepadHub``) へ直に渡し、値は入れ物へ直に入れる。GPU を要する。
@Suite(
    "ゲームパッドの記録と再生",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct ReplayGamepadTests {
    private func scratch() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mokume-replay-gamepad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func object(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func reasons(of written: [String: Any]) -> [String] {
        (written["unreproducible"] as? [[String: Any]])?.compactMap { $0["reason"] as? String } ?? []
    }

    /// ``GamepadSketch`` を記録しながら回す。`body` はフレームの番号ごとに、`advance()` の前に呼ぶ。
    private func record(
        frames: Int, to url: URL, setup: @escaping (GamepadSketch) -> Void,
        draw: @escaping (GamepadSketch) -> Void, _ body: (Int) throws -> Void = { _ in }
    ) throws {
        GamepadSketch.onSetup = setup
        GamepadSketch.onDraw = draw
        defer { GamepadSketch.onSetup = { _ in }; GamepadSketch.onDraw = { _ in } }
        let runtime = try SketchRuntime(
            sketch: GamepadSketch(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), persistsParams: false)
        try #require(runtime.startRecording(try #require(ReplayRequest(destination: url.path, generation: false))))
        for frame in 1...frames {
            try body(frame)
            try runtime.advance()
        }
        runtime.closePlugins()
    }

    /// 記録を ``GamepadSketch`` で流す (期限は回数で持つ)。
    private func replay(
        _ url: URL, setup: @escaping (GamepadSketch) -> Void, draw: @escaping (GamepadSketch) -> Void
    ) throws -> ReplayPlayer.Report {
        GamepadSketch.onSetup = setup
        GamepadSketch.onDraw = draw
        defer { GamepadSketch.onSetup = { _ in }; GamepadSketch.onDraw = { _ in } }
        let written = try ReplayRecord.read(from: url)
        let player = ReplayPlayer(record: written, source: url.path, reportURL: nil)
        let runtime = try SketchRuntime(
            sketch: GamepadSketch(), gpu: RenderDevice(), clock: .frameIndex(frameRate: written.frameRate), now: { 0 },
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

    @Test("ボタン・スティックと一覧は記録に載り、再生では GameController に触れずに、同じパッドの同じフレームへ届く")
    func padsAreRecordedAndReplayedWithoutGameController() throws {
        let url = try scratch().appendingPathComponent("take.json")
        var hub = GamepadHub(watches: false)
        var ids: [[String]] = []
        var pads: [Gamepad] = []
        var heard: [Int: String] = [:]
        let draw: (GamepadSketch) -> Void = { sketch in
            pads = GamepadRoster.roster(for: sketch).gamepads(for: sketch, from: hub, calledAs: "gamepads()")
            ids.append(pads.map(\.id))
            guard let pad = pads.first else { return }
            let seen = "\(pad.isPressed(.a)) \(pad.leftStick.x) \(pad.leftStick.y)"
            heard[sketch.frameCount] = seen
            sketch.expose("seen", seen)
        }

        let controller = GCController.withExtendedGamepad()
        hub.connected(controller)
        try record(frames: 5, to: url, setup: { _ in }, draw: draw) { frame in
            guard frame == 3, let inbox = pads.first?.inbox else { return }
            inbox.changes.send(.pressed(.a))
            inbox.stick.send(SIMD2(0.5, -0.25))
        }
        #expect(hub.started)
        let recordedIDs = ids
        #expect(recordedIDs.count == 5 && recordedIDs.allSatisfy { $0.count == 1 && $0 == recordedIDs[0] }, "\(ids)")
        let recorded = heard
        // 繋いだときに届く止まったスティックの縦軸は、下向きに読み替えた -0。再生でも符号まで同じに届く
        #expect(recorded[2] == "false 0.0 -0.0" && recorded[3] == "true 0.5 -0.25", "\(recorded)")
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        // 一覧は、最初の回で空から 1 台に変わった分だけ載る
        let steps = try #require(written["steps"] as? [[String: Any]])
        #expect(steps.map { ($0["devices"] as? [[String: Any]])?.count ?? 0 } == [1, 0, 0, 0, 0])

        // 再生: 何も繋がっていない係を渡しても、記録した実行が見たパッドが同じ識別子で返る
        hub = GamepadHub(watches: false)
        ids = []
        pads = []
        heard = [:]
        let report = try replay(url, setup: { _ in }, draw: draw)
        #expect(!hub.started, "再生で GameController の見張りを始めた")
        #expect(hub.feeds.isEmpty, "再生でパッドが機材の中継を受けた: \(hub.feeds.keys.sorted())")
        #expect(ids == recordedIDs)
        #expect(heard == recorded)
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("途中で抜いて挿し直したパッドの状態は、再生の同じフレームに返り、記録した入力を流すパッドも同じになる")
    func theStateOfAPadIsReplayed() throws {
        let directory = try scratch()
        var hub = GamepadHub(watches: false)
        let controller = GCController.withExtendedGamepad()
        hub.connected(controller)
        var states: [String] = []
        let readState: (GamepadSketch) -> Void = { sketch in
            let pads = GamepadRoster.roster(for: sketch).gamepads(for: sketch, from: hub, calledAs: "gamepads()")
            let line = "\(pads.first?.state.rawValue ?? "") \(pads.first?.report?.state.rawValue ?? "")"
            states.append(line)
            sketch.expose("state", line)
            // 抜けている間だけ、絵も変わる
            sketch.background(pads.first?.state == .running ? 0 : 255)
        }
        let state = directory.appendingPathComponent("state.json")
        try record(frames: 5, to: state, setup: { _ in }, draw: readState) { frame in
            if frame == 3 { hub.disconnected(controller) }
            if frame == 5 { hub.connected(controller) }
        }
        let recorded = states
        // 一覧から足したそのフレームで、もう繋がっていると見える
        #expect(
            recorded == ["running", "running", "disconnected", "disconnected", "running"].map { "\($0) \($0)" })
        let holding = try object(at: state)
        #expect(holding["unreproducible"] == nil, "\(reasons(of: holding))")
        let steps = try #require(holding["steps"] as? [[String: Any]])
        #expect(steps.map { ($0["states"] as? [[String: Any]])?.count ?? 0 } == [1, 0, 1, 0, 1])
        hub = GamepadHub(watches: false)
        states = []
        let replayed = try replay(state, setup: { _ in }, draw: readState)
        #expect(states == recorded, "\(states)")
        #expect(replayed.matched && replayed.unreproducible.isEmpty, "\(String(describing: replayed.firstMismatch))")

        // 記録した入力を流すパッドの値は記録に載り、流しても同じ
        let sequence = directory.appendingPathComponent("sequence.json")
        var pad: Gamepad?
        var seen: [String] = []
        let recordedSetup: (GamepadSketch) -> Void = { sketch in
            pad = sketch.createGamepad(inputs: [GamepadInput(pressed: [.a]), nil, GamepadInput()])
        }
        let recordedDraw: (GamepadSketch) -> Void = { sketch in
            let line = "\(pad?.isPressed(.a) ?? false) \(pad?.state.rawValue ?? "")"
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

    @Test("ボタンの押し離しは 1 つの鍵の形で JSON を往復し、鍵が 1 つでない形は読まずに断る")
    func changesRoundTrip() throws {
        let changes: [GamepadChange] = [.pressed(.a), .released(.b), .releasedAll]
        let data = try JSONEncoder().encode(changes)
        #expect(try JSONDecoder().decode([GamepadChange].self, from: data) == changes)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(GamepadChange.self, from: Data(#"{"pressed":"Button A","released":"Button B"}"#.utf8))
        }
    }
}
