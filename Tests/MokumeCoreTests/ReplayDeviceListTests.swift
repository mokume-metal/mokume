// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore

/// 一覧の 1 項目。
private nonisolated struct Port: Codable, Sendable, Equatable {
    var id: String
}

/// 機材の一覧 (`serialPorts()` など) の、記録の書き方と流し方 (#3572)。記録する係と流す係を直に呼ぶ。GPU を要さない。
@Suite("機材の一覧を記録に書き、実物を引かずに返す")
@MainActor
struct ReplayDeviceListTests {
    private final class Empty: Sketch {
        func draw() {}
    }

    private func scratch() throws -> URL { try TestScratch.directory("mokume-replay-devices") }

    private func object(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func reasons(of record: [String: Any]) -> [String] {
        (record["unreproducible"] as? [[String: Any]])?.compactMap { $0["reason"] as? String } ?? []
    }

    private func ports(_ ids: String...) -> [Port] { ids.map { Port(id: $0) } }

    /// 一覧の変化を `{list, take, ids}` の形に読み直す。
    private func changes(_ entries: Any?) -> [String] {
        ((entries as? [[String: Any]]) ?? []).map { entry in
            let ids = ((entry["value"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
            return "\(entry["list"] as? String ?? "?")#\(entry["take"] as? Int ?? 0)=\(ids.joined(separator: ","))"
        }
    }

    /// 一覧を呼ぶ順と、記録の実行でそれぞれが返した一覧。`nil` の段は回の区切り (`beginStep` / `endStep`)。
    private enum Call {
        case list([Port])
        case beginStep
        case endStep(frame: Int)
    }

    /// 開始で 2 回 (空 → A)、回 0 で 2 回 (A → A, B)、回 1 で 1 回 (変わらない)、回と回の間で 1 回 (C)、回 2 で 1 回 (C)。
    private var script: [Call] {
        [
            .list([]), .list(ports("A")),
            .beginStep, .list(ports("A")), .list(ports("A", "B")), .endStep(frame: 1),
            .beginStep, .list(ports("A", "B")), .endStep(frame: 2),
            .list(ports("C")),
            .beginStep, .list(ports("C")), .endStep(frame: 3),
        ]
    }

    /// 記録する係で `script` を回し、記録を書く。
    private func record(to destination: URL) throws {
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        for call in script {
            switch call {
            case .list(let live):
                // 記録する係は実物を引き、そのまま返す
                #expect(recorder.takeDeviceList("serialPorts") { live } == live)
            case .beginStep: recorder.beginStep()
            case .endStep(let frame): recorder.endStep(frame: frame, drew: true) { nil }
            }
        }
        recorder.finish(last: nil)
    }

    @Test("値が変わった呼び出しだけが、開始と回の devices に何回目の呼び出しかつきで載り、回と回の間の変化は名乗る")
    func onlyChangesAreWritten() throws {
        let destination = try scratch().appendingPathComponent("take.json")
        try record(to: destination)
        let written = try object(at: destination)
        #expect(written["schemaVersion"] as? Int == 3)
        let start = try #require(written["start"] as? [String: Any])
        // 空の一覧から空の一覧は変化ではない。2 回目の A だけが載る
        #expect(changes(start["devices"]) == ["serialPorts#1=A"])
        let steps = try #require(written["steps"] as? [[String: Any]])
        #expect(steps.map { changes($0["devices"]) } == [["serialPorts#1=A,B"], [], ["serialPorts#0=C"]])
        // 回と回の間で変わった C は載らず、返す呼び出しを決められないと名乗る。次の回の C は、控えた A, B と比べて載る
        #expect(reasons(of: written) == [ReplayRecorder.Reason.takenOutsideStep("serialPorts")])
    }

    @Test("流す係は実物を引かず、同じ呼び出しに記録の一覧を、ほかの呼び出しに直前の一覧を返して照合が一致する")
    func theReplayNeverLooksAtTheDevices() throws {
        let destination = try scratch().appendingPathComponent("take.json")
        try record(to: destination)
        let player = ReplayPlayer(
            record: try ReplayRecord.read(from: destination), source: destination.path, reportURL: nil)
        var looked = 0
        var returned: [[Port]] = []
        for call in script {
            switch call {
            case .list:
                returned.append(
                    player.takeDeviceList("serialPorts") { () -> [Port] in
                        looked += 1
                        return ports("live")
                    })
            case .beginStep: player.beginStep(input: InputState(), registry: ParamRegistry(of: Empty()))
            case .endStep(let frame): player.endStep(frame: frame, drew: true, drawFailed: false) { nil }
            }
        }
        #expect(looked == 0, "再生で実物の一覧を \(looked) 回引いた")
        // 回と回の間の呼び出しは、記録が C を持たないので直前の A, B を返す
        #expect(
            returned == [
                [], ports("A"), ports("A"), ports("A", "B"), ports("A", "B"), ports("A", "B"), ports("C"),
            ])
        let report = player.finish(frame: 3, lastHash: { nil }, now: 0)
        #expect(report.matched, "\(String(describing: report.firstMismatch)) \(report.problem ?? "")")
    }

    @Test("記録で変わった一覧を流す側が呼ばなければ、その回の食い違いとして一覧の名前で名乗る")
    func aChangeThatIsNotCalledForDiffers() throws {
        let destination = try scratch().appendingPathComponent("take.json")
        try record(to: destination)
        let player = ReplayPlayer(
            record: try ReplayRecord.read(from: destination), source: destination.path, reportURL: nil)
        let registry = ParamRegistry(of: Empty())
        // 開始では記録と同じく 2 回呼び、回 0 では 1 回しか呼ばない (A, B への変化を呼ばない)
        _ = player.takeDeviceList("serialPorts") { [Port]() }
        _ = player.takeDeviceList("serialPorts") { [Port]() }
        player.beginStep(input: InputState(), registry: registry)
        #expect(player.takeDeviceList("serialPorts") { [Port]() } == ports("A"))
        player.endStep(frame: 1, drew: true, drawFailed: false) { nil }
        let mismatch = try #require(player.firstMismatch)
        #expect(mismatch.step == 0 && mismatch.what == "external" && mismatch.name == "serialPorts", "\(mismatch)")
    }

    @Test("開始で変わった一覧を流す側が呼ばなければ、開始の食い違いとして名乗る")
    func aChangeAtTheStartThatIsNotCalledForDiffers() throws {
        let destination = try scratch().appendingPathComponent("take.json")
        try record(to: destination)
        let player = ReplayPlayer(
            record: try ReplayRecord.read(from: destination), source: destination.path, reportURL: nil)
        player.beginStep(input: InputState(), registry: ParamRegistry(of: Empty()))
        let mismatch = try #require(player.firstMismatch)
        #expect(mismatch.step == nil && mismatch.what == "external" && mismatch.name == "serialPorts", "\(mismatch)")
    }

    @Test("記録の一覧をその一覧の型として読めなければ、流せないと名乗って止める")
    func aListOfAnotherShapeStopsTheReplay() throws {
        let destination = try scratch().appendingPathComponent("take.json")
        try record(to: destination)
        let player = ReplayPlayer(
            record: try ReplayRecord.read(from: destination), source: destination.path, reportURL: nil)
        _ = player.takeDeviceList("serialPorts") { [Int]() }
        #expect(player.takeDeviceList("serialPorts") { [Int]() } == [])
        #expect(player.problem?.contains("serialPorts") == true, "\(player.problem ?? "nil")")
    }
}
