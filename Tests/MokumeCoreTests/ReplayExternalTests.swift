// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore

/// 外の入れ物の値の、記録の書き方と読み方 (#3572)。記録する係と流す係を直に呼ぶ。GPU を要さない。
@Suite("外の入れ物の値を記録に書き、読んで返す")
@MainActor
struct ReplayExternalFormatTests {
    private final class Empty: Sketch {
        func draw() {}
    }

    /// `Codable` でない値。
    struct Opaque: Sendable, Equatable {
        var value: Int
    }

    /// 入れ子と有限でない数を持つ `Codable` な値。
    struct Reading: Codable, Sendable, Equatable {
        var label: String
        var level: Float
        var samples: [Double]
    }

    private func scratch() throws -> URL { try TestScratch.directory("mokume-replay-external") }

    private func object(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func openRecorder(at destination: URL) throws -> ReplayRecorder {
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        return recorder
    }

    private func externals(of record: [String: Any], step: Int) throws -> [[String: Any]] {
        let steps = try #require(record["steps"] as? [[String: Any]])
        let entry = try #require(steps.first { $0["step"] as? Int == step })
        return entry["external"] as? [[String: Any]] ?? []
    }

    private func reasons(of record: [String: Any]) -> [String] {
        (record["unreproducible"] as? [[String: Any]])?.compactMap { $0["reason"] as? String } ?? []
    }

    /// 記録の頭 (版 3)。
    private static let head =
        #""schemaVersion":3,"id":"r","clock":{"kind":"frames","frameRate":60},"size":{"width":16,"height":16},"#
        + #""window":false,"start":{"seed":0,"seconds":0,"paused":false,"params":[]}"#

    /// 記録の `steps` だけを差し替えた記録を流す係。
    private func makePlayer(steps: String) throws -> ReplayPlayer {
        let text = "{" + Self.head + #","steps":["# + steps + #"],"complete":true}"#
        return ReplayPlayer(
            record: try ReplayRecord.decode(Data(text.utf8), from: "take.json"), source: "take.json", reportURL: nil)
    }

    private func begin(_ player: ReplayPlayer) {
        player.beginStep(input: InputState(), registry: ParamRegistry(of: Empty()))
    }

    // MARK: - 記録する係

    @Test("取り出した値は、開いている回に、入れ物の名前・フレーム・時刻つきで 1 件ずつ載る。空の取り出しは載らない")
    func takenValuesAreWrittenIntoTheOpenStep() throws {
        let destination = try scratch().appendingPathComponent("take.json")
        let recorder = try openRecorder(at: destination)
        let bell = ExternalQueue<String>(name: "bell", state: .running)
        let dial = ExternalInput<Double>(name: "dial", state: .running)

        recorder.beginStep()
        #expect(recorder.takeExternal([String](), from: bell, named: "bell", frame: 1, time: 0) == nil)
        recorder.endStep(frame: 1, drew: true) { nil }
        recorder.beginStep()
        // 記録する係は値を差し替えない (`nil`)
        #expect(recorder.takeExternal(["a", "b"], from: bell, named: "bell", frame: 2, time: 0.25) == nil)
        #expect(recorder.takeExternal([0.5], from: dial, named: "dial", frame: 2, time: 0.25) == nil)
        recorder.endStep(frame: 2, drew: true) { nil }
        recorder.finish(last: nil)

        let record = try object(at: destination)
        #expect(record["schemaVersion"] as? Int == 3)
        #expect(try externals(of: record, step: 0).isEmpty, "空の取り出しは載らない")
        let taken = try externals(of: record, step: 1)
        #expect(taken.map { $0["name"] as? String } == ["bell", "bell", "dial"])
        #expect(taken.map { $0["frame"] as? Int } == [2, 2, 2])
        #expect(taken.map { $0["time"] as? Double } == [0.25, 0.25, 0.25])
        #expect(taken[0]["value"] as? String == "a" && taken[1]["value"] as? String == "b")
        #expect(taken[2]["value"] as? Double == 0.5)
        // 見分けの 0 は省く
        #expect(taken.allSatisfy { $0["instance"] == nil && $0["take"] == nil })
        #expect(record["unreproducible"] == nil)
    }

    @Test("同じ名前の入れ物は最初に取り出した順で見分け、同じ回の 2 度目の取り出しは take で分ける")
    func sameNamesAndRepeatedTakesAreToldApart() throws {
        let destination = try scratch().appendingPathComponent("take.json")
        let recorder = try openRecorder(at: destination)
        let first = ExternalQueue<String>(name: "pad", state: .running)
        let second = ExternalQueue<String>(name: "pad", state: .running)

        recorder.beginStep()
        _ = recorder.takeExternal(["x"], from: first, named: "pad", frame: 1, time: 0)
        _ = recorder.takeExternal(["y"], from: second, named: "pad", frame: 1, time: 0)
        _ = recorder.takeExternal(["late"], from: second, named: "pad", frame: 1, time: 0)
        recorder.endStep(frame: 1, drew: true) { nil }
        recorder.beginStep()
        // 次の回では、取り出しの回数を数え直す
        _ = recorder.takeExternal(["z"], from: second, named: "pad", frame: 2, time: 0)
        recorder.endStep(frame: 2, drew: true) { nil }
        recorder.finish(last: nil)

        let record = try object(at: destination)
        let one = try externals(of: record, step: 0)
        #expect(one.map { $0["value"] as? String } == ["x", "y", "late"])
        #expect(one.map { $0["instance"] as? Int } == [nil, 1, 1])
        #expect(one.map { $0["take"] as? Int } == [nil, nil, 1])
        let two = try externals(of: record, step: 1)
        #expect(two.map { $0["instance"] as? Int } == [1] && two[0]["take"] == nil)
    }

    @Test("Codable でない値の入れ物は載せずに名乗り、回の外で取り出した値も載せずに名乗る")
    func whatCannotBePlacedIsNamed() throws {
        let destination = try scratch().appendingPathComponent("take.json")
        let recorder = try openRecorder(at: destination)
        let opaque = ExternalQueue<Opaque>(name: "opaque", state: .running)
        let bell = ExternalQueue<String>(name: "bell", state: .running)

        let quiet = ExternalQueue<String>(name: "quiet", state: .running)

        // 回の外 (`setup()` の中・`Task` の続き): 返す回を決められない。空の取り出しは名乗らない
        _ = recorder.takeExternal([String](), from: quiet, named: "quiet", frame: 0, time: 0)
        _ = recorder.takeExternal(["early"], from: bell, named: "bell", frame: 0, time: 0)
        recorder.beginStep()
        _ = recorder.takeExternal([Opaque(value: 1)], from: opaque, named: "opaque", frame: 1, time: 0)
        _ = recorder.takeExternal([Opaque(value: 2)], from: opaque, named: "opaque", frame: 1, time: 0)
        recorder.endStep(frame: 1, drew: true) { nil }
        recorder.finish(last: nil)

        let record = try object(at: destination)
        #expect(try externals(of: record, step: 0).isEmpty)
        #expect(
            reasons(of: record) == [
                ReplayRecorder.Reason.takenOutsideStep("bell"), ReplayRecorder.Reason.outsideInput("opaque"),
            ], "\(reasons(of: record))")
    }

    @Test("値は書いたとおりの型で読み直せる: 入れ子・有限でない数・64 bit の整数")
    func valuesRoundTripThroughTheRecord() throws {
        let destination = try scratch().appendingPathComponent("take.json")
        let recorder = try openRecorder(at: destination)
        let readings = ExternalQueue<Reading>(name: "readings", state: .running)
        let counts = ExternalQueue<UInt64>(name: "counts", state: .running)
        let levels = ExternalInput<Float>(name: "levels", state: .running)
        let written = [
            Reading(label: "a", level: .infinity, samples: [0.1, -0.0]),
            Reading(label: "b/c \"d\"", level: 1 / 3, samples: []),
        ]
        recorder.beginStep()
        _ = recorder.takeExternal(written, from: readings, named: "readings", frame: 1, time: 0)
        _ = recorder.takeExternal([UInt64.max, 0], from: counts, named: "counts", frame: 1, time: 0)
        _ = recorder.takeExternal([Float.nan], from: levels, named: "levels", frame: 1, time: 0)
        recorder.endStep(frame: 1, drew: true) { nil }
        recorder.finish(last: nil)

        let player = ReplayPlayer(record: try ReplayRecord.read(from: destination), source: "take.json", reportURL: nil)
        begin(player)
        #expect(player.takeExternal([Reading](), from: readings, named: "readings", frame: 1, time: 0) == written)
        #expect(player.takeExternal([UInt64](), from: counts, named: "counts", frame: 1, time: 0) == [UInt64.max, 0])
        let level = try #require(player.takeExternal([Float](), from: levels, named: "levels", frame: 1, time: 0))
        #expect(level.count == 1 && level[0].isNaN)
        player.endStep(frame: 1, drew: true, drawFailed: false) { nil }
        #expect(player.finish(frame: 1, lastHash: { nil }, now: 0).matched)
    }

    // MARK: - 流す係

    @Test("流す係は、届いていた値を捨てて、記録の同じ回・同じ入れ物・同じ取り出しの値を返す")
    func theRecordedValuesReplaceTheLiveOnes() throws {
        let player = try makePlayer(
            steps: #"{"step":0,"frame":1,"drew":true},"#
                + #"{"step":1,"frame":2,"drew":true,"external":["#
                + #"{"name":"pad","frame":2,"time":0,"value":"x"},"#
                + #"{"name":"pad","instance":1,"frame":2,"time":0,"value":"y"},"#
                + #"{"name":"pad","instance":1,"take":1,"frame":2,"time":0,"value":"late"}]}"#)
        let first = ExternalQueue<String>(name: "pad", state: .running)
        let second = ExternalQueue<String>(name: "pad", state: .running)

        begin(player)
        // 記録がこの回に持たない入れ物には、届いていた値を捨てて空を返す
        #expect(player.takeExternal(["live"], from: first, named: "pad", frame: 1, time: 0) == [])
        #expect(player.takeExternal(["live"], from: second, named: "pad", frame: 1, time: 0) == [])
        player.endStep(frame: 1, drew: true, drawFailed: false) { nil }
        begin(player)
        #expect(player.takeExternal(["live"], from: first, named: "pad", frame: 2, time: 0) == ["x"])
        #expect(player.takeExternal([String](), from: second, named: "pad", frame: 2, time: 0) == ["y"])
        #expect(player.takeExternal([String](), from: second, named: "pad", frame: 2, time: 0) == ["late"])
        #expect(player.takeExternal([String](), from: second, named: "pad", frame: 2, time: 0) == [])
        player.endStep(frame: 2, drew: true, drawFailed: false) { nil }
        let report = player.finish(frame: 2, lastHash: { nil }, now: 0)
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("記録にあるのに取り出されなかった値は、その回の食い違いとして、入れ物の名前つきで名乗る")
    func untakenValuesAreAMismatch() throws {
        let player = try makePlayer(
            steps: #"{"step":0,"frame":1,"drew":true,"expose":{"v":{"type":"int","value":1}},"external":["#
                + #"{"name":"bell","frame":1,"time":0,"value":"a"},{"name":"bell","frame":1,"time":0,"value":"b"}]},"#
                + #"{"step":1,"frame":2,"drew":true}"#)
        begin(player)
        // 流した側は入れ物から取り出さず、差し出した値も違う。先に名乗るのは原因の側 (取り出さなかった値)
        player.noteExposed("v", .int(2))
        player.endStep(frame: 1, drew: true, drawFailed: false) { nil }
        begin(player)
        // 取り出されなかった値を、次の回へ持ち越さない
        let bell = ExternalQueue<String>(name: "bell", state: .running)
        #expect(player.takeExternal([String](), from: bell, named: "bell", frame: 2, time: 0) == [])
        player.endStep(frame: 2, drew: true, drawFailed: false) { nil }
        let report = player.finish(frame: 2, lastHash: { nil }, now: 0)
        #expect(!report.matched && report.mismatches == 1)
        #expect(
            report.firstMismatch
                == ReplayPlayer.Mismatch(
                    step: 0, frame: 1, what: "external", name: "bell", recorded: "2 values taken",
                    replayed: "not taken"))
    }

    @Test("記録の値を入れ物の型として読めなければ、流せない理由を名乗って止める")
    func aValueOfAnotherTypeStopsTheReplay() throws {
        let player = try makePlayer(
            steps: #"{"step":0,"frame":1,"drew":true,"external":[{"name":"bell","frame":1,"time":0,"value":"a"}]}"#)
        let bell = ExternalQueue<Int>(name: "bell", state: .running)
        begin(player)
        #expect(player.takeExternal([Int](), from: bell, named: "bell", frame: 1, time: 0) == [])
        #expect(player.isFinished)
        let report = player.finish(frame: 1, lastHash: { nil }, now: 0)
        #expect(!report.matched)
        #expect(
            report.problem
                == "The record holds a value for bell at step 0 that this sketch does not read as Int, so it cannot be replayed",
            "\(report.problem ?? "nil")")
    }

    @Test("流す係も、Codable でない値の入れ物と回の外の取り出しを名乗り、Codable でない値はそのまま通す")
    func thePlayerNamesWhatTheRecordCannotHold() throws {
        let player = try makePlayer(steps: #"{"step":0,"frame":1,"drew":true}"#)
        let opaque = ExternalQueue<Opaque>(name: "opaque", state: .running)
        let bell = ExternalQueue<String>(name: "bell", state: .running)
        // 回の外: 返す値は無い。届いていた値があれば名乗る
        #expect(player.takeExternal(["early"], from: bell, named: "bell", frame: 0, time: 0) == [])
        begin(player)
        #expect(player.takeExternal([Opaque(value: 1)], from: opaque, named: "opaque", frame: 1, time: 0) == nil)
        player.endStep(frame: 1, drew: true, drawFailed: false) { nil }
        let report = player.finish(frame: 1, lastHash: { nil }, now: 0)
        #expect(
            report.unreproducible == [
                ReplayRecorder.Reason.takenOutsideStep("bell"), ReplayRecorder.Reason.outsideInput("opaque"),
            ], "\(report.unreproducible)")
        #expect(report.matched, "名乗りは照合の一致を変えない")
    }

    @Test("値の木は、JSON の型を取り違えずに読む")
    func fragmentsKeepTheirJSONTypes() throws {
        typealias Fragment = ReplayRecord.Fragment
        let text = #"[null,true,-3,18446744073709551615,0.5,"nan",[1],{"k":"v"}]"#
        let fragments = try JSONDecoder().decode([Fragment].self, from: Data(text.utf8))
        #expect(
            fragments == [
                .null, .bool(true), .integer(-3), .unsigned(.max), .number(0.5), .string("nan"),
                .array([.integer(1)]), .object(["k": .string("v")]),
            ])
        #expect(try fragments[5].decoded(as: Double.self).isNaN)
        #expect(try fragments[2].decoded(as: Float.self) == -3)
        #expect(throws: (any Error).self) { try fragments[5].decoded(as: Int.self) }
    }

    @Test("負の 0 は符号を保ったまま読み直す。整数の 0 は整数のまま")
    func negativeZeroKeepsItsSign() throws {
        typealias Fragment = ReplayRecord.Fragment
        // 止まっているゲームパッドの縦軸は、下向きに読み替えた -0 で届く。符号が落ちると、文字列にした値が記録と食い違う
        let fragments = try JSONDecoder().decode([Fragment].self, from: Data("[-0,0,-0.0]".utf8))
        #expect(try fragments[0].decoded(as: Float.self).sign == .minus)
        #expect(try fragments[2].decoded(as: Double.self).sign == .minus)
        #expect(fragments[1] == .integer(0))
        #expect(try fragments[1].decoded(as: Float.self).sign == .plus)
    }

    // MARK: - 差し出された値の置き場

    @Test("記録する係は、回を閉じても差し出された値の置き場を確保し直さない。書く値は回ごとのまま")
    func recorderReusesTheExposedStorage() throws {
        let destination = try scratch().appendingPathComponent("take.json")
        let recorder = try openRecorder(at: destination)
        recorder.beginStep()
        recorder.noteExposed("v", .int(1))
        let storage = recorder.exposedStorageAddress
        recorder.endStep(frame: 1, drew: true) { nil }
        #expect(recorder.exposedStorageAddress == storage)
        recorder.beginStep()
        recorder.noteExposed("v", .int(2))
        #expect(recorder.exposedStorageAddress == storage)
        recorder.endStep(frame: 2, drew: true) { nil }
        #expect(recorder.exposedStorageAddress == storage)
        recorder.finish(last: nil)

        let steps = try #require(try object(at: destination)["steps"] as? [[String: Any]])
        let exposed = steps.map { ($0["expose"] as? [String: [String: Any]])?["v"]?["value"] as? Int }
        #expect(exposed == [1, 2])
    }

    @Test("流す係は、回を閉じても差し出された値の置き場を確保し直さない。照らす値は回ごとのまま")
    func playerReusesTheExposedStorage() throws {
        let player = try makePlayer(
            steps: #"{"step":0,"frame":1,"drew":true,"expose":{"v":{"type":"int","value":1}}},"#
                + #"{"step":1,"frame":2,"drew":true,"expose":{"v":{"type":"int","value":2}}}"#)
        begin(player)
        player.noteExposed("v", .int(1))
        let storage = player.exposedStorageAddress
        player.endStep(frame: 1, drew: true, drawFailed: false) { nil }
        #expect(player.exposedStorageAddress == storage)
        begin(player)
        player.noteExposed("v", .int(2))
        #expect(player.exposedStorageAddress == storage)
        player.endStep(frame: 2, drew: true, drawFailed: false) { nil }
        #expect(player.exposedStorageAddress == storage)
        let report = player.finish(frame: 2, lastHash: { nil }, now: 0)
        #expect(report.matched && report.mismatches == 0)
    }
}
