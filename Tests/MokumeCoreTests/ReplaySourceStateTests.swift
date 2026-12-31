// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore

/// 入り口の状態と相手の数の、記録の書き方と流し方 (#4230)。記録する係と流す係を直に呼ぶ。GPU を要さない。
@Suite("入り口の状態を記録に書き、同じ控えへ返す")
@MainActor
struct ReplaySourceStateTests {
    private final class Empty: Sketch {
        func draw() {}
    }

    private func object(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// 状態の変化を `名前/見分け#控え=状態+相手` の形に読み直す。
    private func changes(_ entries: Any?) -> [String] {
        ((entries as? [[String: Any]]) ?? []).map { entry in
            "\(entry["name"] as? String ?? "?")/\(entry["instance"] as? Int ?? 0)#\(entry["take"] as? Int ?? 0)"
                + "=\(entry["state"] as? String ?? "?")+\(entry["clients"] as? Int ?? 0)"
        }
    }

    /// 同じ名前の入り口 2 つを、開始で控え、回 0〜2 で控える。流す側では `live` に別の値を渡す。
    private func run(
        on taker: any ExternalTaker, replaying: Bool, begin: () -> Void, end: (Int) -> Void
    ) -> [SourceStatus] {
        let first = RecordedSourceState(name: "tcp :1")
        let second = RecordedSourceState(name: "tcp :1")
        var seen: [SourceStatus] = []
        func latch(_ state: RecordedSourceState, _ live: SourceStatus) {
            state.latch(replaying ? SourceStatus(state: .denied, clients: 9) : live)
            seen.append(state.status(live: SourceStatus(state: .preparing)))
        }
        let running = SourceStatus(state: .running)
        // 開始: 1 つ目は開く前のまま (変化ではない)、2 つ目は開いた
        first.attached(to: taker)
        latch(first, SourceStatus(state: .unavailable))
        second.attached(to: taker)
        latch(second, running)
        // 回 0: 1 つ目が開く。2 つ目は変わらない
        begin()
        latch(first, running)
        latch(second, running)
        end(1)
        // 回 1: 何も変わらない
        begin()
        latch(first, running)
        latch(second, running)
        end(2)
        // 回 2: 1 つ目に相手が 2 人。同じ回の中で外して足し直す (外した結果は控えない)
        begin()
        latch(first, SourceStatus(state: .running, clients: 2))
        first.closed()
        seen.append(first.status(live: running))
        first.attached(to: taker)
        latch(first, SourceStatus(state: .unavailable))
        end(3)
        return seen
    }

    private func record(to destination: URL) throws -> [SourceStatus] {
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        let seen = run(
            on: recorder, replaying: false, begin: recorder.beginStep,
            end: { recorder.endStep(frame: $0, drew: true) { nil } })
        recorder.finish(last: nil)
        return seen
    }

    @Test("変わった控えだけが、開始と回の states に何回目の控えかつきで載り、外した結果は載らない")
    func onlyChangesAreWritten() throws {
        let destination = try TestScratch.directory("mokume-replay-states").appendingPathComponent("take.json")
        _ = try record(to: destination)
        let written = try object(at: destination)
        #expect(written["schemaVersion"] as? Int == 4)
        #expect(written["unreproducible"] == nil)
        let start = try #require(written["start"] as? [String: Any])
        #expect(changes(start["states"]) == ["tcp :1/1#0=running+0"])
        let steps = try #require(written["steps"] as? [[String: Any]])
        #expect(
            steps.map { changes($0["states"]) } == [
                ["tcp :1/0#0=running+0"], [], ["tcp :1/0#0=running+2", "tcp :1/0#1=unavailable+0"],
            ])
    }

    @Test("流す係は出どころの状態を見ず、同じ控えに記録の状態を、ほかの控えに見せている状態を返して照合が一致する")
    func theReplayReturnsTheSameStates() throws {
        let destination = try TestScratch.directory("mokume-replay-states").appendingPathComponent("take.json")
        let recorded = try record(to: destination)
        let player = ReplayPlayer(
            record: try ReplayRecord.read(from: destination), source: destination.path, reportURL: nil)
        let registry = ParamRegistry(of: Empty())
        let replayed = run(
            on: player, replaying: true, begin: { player.beginStep(input: InputState(), registry: registry) },
            end: { player.endStep(frame: $0, drew: true, drawFailed: false) { nil } })
        #expect(replayed == recorded, "\(replayed)")
        #expect(recorded.contains(SourceStatus(state: .stopped)) && !recorded.contains { $0.state == .denied })
        let report = player.finish(frame: 3, lastHash: { nil }, now: 0)
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("記録で変わった状態を流す側の入り口が控えなければ、その局面の食い違いとして入り口の名前で名乗る")
    func aChangeNoInputTakesDiffers() throws {
        let destination = try TestScratch.directory("mokume-replay-states").appendingPathComponent("take.json")
        _ = try record(to: destination)
        let read = try ReplayRecord.read(from: destination)
        let registry = ParamRegistry(of: Empty())

        // 入り口を 1 つも作らない: 開始の食い違い
        let none = ReplayPlayer(record: read, source: destination.path, reportURL: nil)
        none.beginStep(input: InputState(), registry: registry)
        let atStart = try #require(none.firstMismatch)
        #expect(atStart.step == nil && atStart.what == "external" && atStart.name == "tcp :1", "\(atStart)")

        // 開始では 2 つ作り、回 0 では控えない: その回の食い違い
        let later = ReplayPlayer(record: read, source: destination.path, reportURL: nil)
        for _ in 0..<2 {
            let state = RecordedSourceState(name: "tcp :1")
            state.attached(to: later)
            state.latch(SourceStatus(state: .unavailable))
        }
        later.beginStep(input: InputState(), registry: registry)
        #expect(later.firstMismatch == nil)
        later.endStep(frame: 1, drew: true, drawFailed: false) { nil }
        let atStep = try #require(later.firstMismatch)
        #expect(atStep.step == 0 && atStep.what == "external" && atStep.name == "tcp :1", "\(atStep)")
        #expect(atStep.recorded == "the input became running" && atStep.replayed == "no such input", "\(atStep)")
    }

    @Test("記録も再生もしていない実行では、控えを待たずに出どころの状態を見せる")
    func withoutARecordTheLiveStateIsShown() {
        let state = RecordedSourceState(name: "tcp :1")
        state.attached(to: nil)
        state.latch(SourceStatus(state: .running))
        #expect(state.status(live: SourceStatus(state: .disconnected, clients: 3)) == .init(state: .disconnected, clients: 3))
        state.closed()
        #expect(state.status(live: SourceStatus(state: .waitingForPermission)) == .init(state: .waitingForPermission))
    }

    @Test("この mokume が知らない状態を持つ記録は、流さずに断る")
    func anUnknownStateIsRefused() throws {
        let destination = try TestScratch.directory("mokume-replay-states").appendingPathComponent("take.json")
        _ = try record(to: destination)
        let text = try String(contentsOf: destination, encoding: .utf8)
        let broken = text.replacingOccurrences(of: #""state":"running""#, with: #""state":"asleep""#)
        #expect(broken != text)
        #expect(throws: ReplayRecord.Unreadable.self) { try ReplayRecord.decode(Data(broken.utf8), from: "take.json") }
    }
}
