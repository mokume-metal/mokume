// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore

/// 外の入れ物の値を記録に載せ、流す実行で同じ回の `supply()` へ返す (#3572)。記録も再生も ``SketchRuntime`` を直に回す。
/// 値は合成した `send` で入れ、実物のポートもデバイスも使わない。GPU を要する。
@Suite(
    "外から届く値を記録して流す",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
@MainActor
struct ReplayExternalRunTests {
    /// 文字列が届く入り口 (取りこぼさないキュー)。
    final class Bell: Inlet {
        let input: ExternalQueue<String>
        private(set) var rings: [String] = []
        init(name: String = "bell") { input = ExternalQueue(name: name, state: .running) }
        func supply() { rings = input.take() }
        var report: SourceReport? { input.report }
    }

    /// 数が届く入り口 (最新の 1 つ)。
    final class Dial: Inlet {
        let input = ExternalInput<Double>(name: "dial", state: .running)
        private(set) var value = 0.0
        func supply() {
            if let taken = input.take() { value = taken }
        }
        var report: SourceReport? { input.report }
    }

    /// `Codable` でない値が届く入り口。
    final class Lens: Inlet {
        struct Picture: Sendable { var shade: Float }
        let input = ExternalInput<Picture>(name: "lens", state: .running)
        private(set) var shade: Float = 0
        func supply() {
            if let taken = input.take() { shade = taken.shade }
        }
        var report: SourceReport? { input.report }
    }

    /// `Codable` な値が届くが、記録に載せない入り口。
    final class Kept: Inlet, UnrecordedSource {
        let input = ExternalQueue<String>(name: "kept", state: .running)
        private(set) var lines: [String] = []
        func supply() { lines = input.take() }
        var report: SourceReport? { input.report }
    }

    /// 入り口を `setup()` で足し、届いた値で絵と差し出す値が変わるスケッチ。
    final class Hall: Sketch {
        let bell = Bell()
        let dial = Dial()
        /// 足すか。記録の後にスケッチが変わった形を作る。
        var attachesBell = true
        /// 値が届いたフレームの番号と、そのフレームに届いた値。
        private(set) var heard: [Int: [String]] = [:]
        private(set) var sawReplaying: Bool?
        var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
        func setup() {
            sawReplaying = isReplaying
            if attachesBell { attach(bell) }
            attach(dial)
        }
        func draw() {
            background(Float(dial.value))
            if !bell.rings.isEmpty { heard[frameCount] = bell.rings }
            expose("rings", bell.rings.joined(separator: ","))
            expose("dial", dial.value)
        }
    }

    /// 任意の入り口を `setup()` で足すスケッチ。
    final class Wired: Sketch {
        var inlets: [any Inlet] = []
        var onDraw: (Wired) -> Void = { _ in }
        var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
        init() {}
        convenience init(_ inlets: [any Inlet]) {
            self.init()
            self.inlets = inlets
        }
        func setup() {
            for inlet in inlets { attach(inlet) }
        }
        func draw() {
            background(0.1)
            onDraw(self)
        }
    }

    /// 公開 API だけで書いた入力ソース (``OutsideUDP``) を、作る API で足すスケッチ。
    final class Guest: Sketch {
        var opened = 0
        private(set) var port: OutsideUDP?
        private(set) var heard: [Int: [String]] = [:]
        var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
        func setup() {
            port = createOutsideUDP { [unowned self] in self.opened += 1 }
        }
        func draw() {
            background(0.1)
            let messages = port?.messages ?? []
            if !messages.isEmpty { heard[frameCount] = messages }
            expose("messages", messages.joined(separator: ","))
        }
    }

    private func scratch() throws -> URL { try TestScratch.directory("mokume-replay-external-run") }

    private func runtime(_ sketch: any Sketch) throws -> SketchRuntime {
        try SketchRuntime(
            sketch: sketch, gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), persistsParams: false)
    }

    /// 記録する。`body` はフレームの番号ごとに、`advance()` の前に呼ぶ。
    private func record(
        _ sketch: any Sketch, frames: Int, to url: URL, _ body: (Int) throws -> Void = { _ in }
    ) throws {
        let runtime = try runtime(sketch)
        try #require(runtime.startRecording(try #require(ReplayRequest(destination: url.path, generation: false))))
        for frame in 1...frames {
            try body(frame)
            try runtime.advance()
        }
        runtime.closePlugins()
    }

    /// 流す。`SketchApplication` が流す子を組むのと同じ引数でランタイムを組み、終わるまで回す (期限は回数で持つ)。
    private func replay(
        _ sketch: any Sketch, _ url: URL, _ during: (Int) -> Void = { _ in }
    ) throws -> ReplayPlayer.Report {
        let written = try ReplayRecord.read(from: url)
        let player = ReplayPlayer(record: written, source: url.path, reportURL: nil)
        let runtime = try SketchRuntime(
            sketch: sketch, gpu: RenderDevice(), clock: .frameIndex(frameRate: written.frameRate), now: { 0 },
            onScreen: false, persistsParams: false, opensFacets: false, handover: player.clockStart)
        runtime.startReplaying(player)
        var advances = 0
        while !player.isFinished, advances < written.steps.count * 2 + 10 {
            player.beginAdvance(at: Double(advances))
            during(advances + 1)
            try runtime.advance()
            advances += 1
        }
        try #require(player.isFinished, "記録の終わりまで流せなかった: step \(player.nextOrdinal) / \(written.steps.count)")
        let result = try #require(runtime.finishReplaying())
        runtime.closePlugins()
        return result
    }

    private func object(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func reasons(of written: [String: Any]) -> [String] {
        (written["unreproducible"] as? [[String: Any]])?.compactMap { $0["reason"] as? String } ?? []
    }

    /// 記録の外の値を、回のフレーム番号ごとに並べる。
    private func externals(of written: [String: Any]) throws -> [Int: [[String: Any]]] {
        let steps = try #require(written["steps"] as? [[String: Any]])
        var byFrame: [Int: [[String: Any]]] = [:]
        for step in steps {
            guard let taken = step["external"] as? [[String: Any]], let frame = step["frame"] as? Int else { continue }
            byFrame[frame, default: []] += taken
        }
        return byFrame
    }

    @Test("届いた値は、取り出したフレームの番号と時刻つきで記録に載り、流すと同じフレームの supply() へ届いて照合が一致する")
    func arrivedValuesAreRecordedAndReplayedIntoTheSameFrame() throws {
        let url = try scratch().appendingPathComponent("take.json")
        let recorded = Hall()
        try record(recorded, frames: 6, to: url) { frame in
            if frame == 3 {
                recorded.bell.input.send("a")
                recorded.bell.input.send("b")
                recorded.dial.input.send(0.25)
                recorded.dial.input.send(0.5)
            }
            if frame == 5 { recorded.bell.input.send("c") }
        }
        #expect(recorded.heard == [3: ["a", "b"], 5: ["c"]])
        #expect(recorded.sawReplaying == false, "記録している実行は再生ではない")

        let written = try object(at: url)
        #expect(written["schemaVersion"] as? Int == 2)
        #expect(written["unreproducible"] == nil, "記録に載る入り口は名乗らない: \(reasons(of: written))")
        let taken = try externals(of: written)
        #expect(Set(taken.keys) == [3, 5])
        let third = try #require(taken[3])
        #expect(third.map { $0["name"] as? String } == ["bell", "bell", "dial"])
        #expect(third.map { $0["frame"] as? Int } == [3, 3, 3])
        // 時刻は取り出したフレームの作者の時計の秒 (フレームの時計の 3 枚目は 2 / 60 秒)
        let seconds = try #require(third[0]["time"] as? Double)
        #expect(Float(seconds) == Float(2) / 60, "\(seconds)")
        #expect(third[0]["value"] as? String == "a" && third[1]["value"] as? String == "b")
        // 最新の 1 つだけが渡ったので、載るのも 1 件
        #expect(third[2]["value"] as? Double == 0.5)

        let replayed = Hall()
        let report = try replay(replayed, url)
        #expect(report.matched, "\(String(describing: report.firstMismatch)) \(report.problem ?? "")")
        #expect(report.unreproducible.isEmpty, "\(report.unreproducible)")
        #expect(replayed.heard == [3: ["a", "b"], 5: ["c"]], "同じフレームの supply() へ届く")
        #expect(replayed.dial.value == 0.5)
        #expect(replayed.sawReplaying == true)
        // 届いたフレームの割り当ても同じ (届いた瞬間の host time は機械と実行ごとの値)
        #expect(replayed.bell.input.lastArrival?.frame == 5)
        #expect(replayed.bell.input.lastArrival?.time == recorded.bell.input.lastArrival?.time)
    }

    @Test("流している間に届いた値は捨てる")
    func liveValuesAreDroppedWhileReplaying() throws {
        let url = try scratch().appendingPathComponent("take.json")
        let recorded = Hall()
        try record(recorded, frames: 4, to: url) { frame in
            if frame == 2 { recorded.bell.input.send("a") }
        }
        let replayed = Hall()
        let report = try replay(replayed, url) { _ in
            replayed.bell.input.send("live")
            replayed.dial.input.send(0.9)
        }
        #expect(report.matched, "\(String(describing: report.firstMismatch))")
        #expect(replayed.heard == [2: ["a"]])
        #expect(replayed.dial.value == 0)
    }

    @Test("記録の後に入り口を足さなくなったスケッチでは、取り出されなかった値をその回の食い違いと名乗る")
    func aSketchThatStoppedTakingDiffers() throws {
        let url = try scratch().appendingPathComponent("take.json")
        let recorded = Hall()
        try record(recorded, frames: 4, to: url) { frame in
            if frame == 2 { recorded.bell.input.send("a") }
        }
        let changed = Hall()
        changed.attachesBell = false
        let report = try replay(changed, url)
        #expect(!report.matched)
        #expect(report.firstMismatch?.what == "external" && report.firstMismatch?.name == "bell")
        #expect(report.firstMismatch?.frame == 2)
    }

    @Test("記録に載せない入り口は、いまどおり名乗り、値を載せない: Codable でない値・載せない印・入れ物を通さない入り口")
    func sourcesTheRecordDoesNotHoldAreStillNamed() throws {
        /// `report` を名乗るが、入れ物から取り出さない入り口。
        final class Silent: Inlet {
            let input = ExternalInput<Float>(name: "silent", state: .running)
            func supply() {}
            var report: SourceReport? { input.report }
        }
        /// `Codable` でない値を受けるが、`report` を名乗らない入り口 (送るだけのポートに当たる)。
        final class Unlisted: Inlet {
            let input = ExternalInput<Lens.Picture>(name: "unlisted", state: .running)
            func supply() { _ = input.take() }
        }
        let url = try scratch().appendingPathComponent("take.json")
        let lens = Lens()
        let kept = Kept()
        let bell = Bell()
        try record(Wired([lens, kept, Silent(), Unlisted(), bell]), frames: 3, to: url) { frame in
            if frame == 2 {
                lens.input.send(Lens.Picture(shade: 0.5))
                kept.input.send("line")
                bell.input.send("a")
            }
        }
        #expect(lens.shade == 0.5 && kept.lines.isEmpty, "記録している実行にも値は届く")
        let written = try object(at: url)
        // 載せない印は足した時点で、ほかは最初の供給で名乗る (どれも最初の回)
        #expect(
            reasons(of: written) == [
                ReplayRecorder.Reason.outsideInput("kept"), ReplayRecorder.Reason.outsideInput("lens"),
                ReplayRecorder.Reason.outsideInput("silent"),
            ], "\(reasons(of: written))")
        let taken = try externals(of: written)
        #expect(taken[2]?.map { $0["name"] as? String } == ["bell"], "載るのは載せる入り口の値だけ")

        // 流す側も同じ理由を自分で見つけ、載せない入り口には届いた値をそのまま通す
        var document = written
        document["unreproducible"] = nil
        let stripped = url.deletingLastPathComponent().appendingPathComponent("stripped.json")
        try JSONSerialization.data(withJSONObject: document).write(to: stripped)
        let again = (lens: Lens(), kept: Kept(), bell: Bell())
        let report = try replay(Wired([again.lens, again.kept, Silent(), Unlisted(), again.bell]), stripped) { frame in
            if frame == 2 {
                again.lens.input.send(Lens.Picture(shade: 0.75))
                again.bell.input.send("live")
            }
        }
        #expect(Set(report.unreproducible) == Set(reasons(of: written)), "\(report.unreproducible)")
        #expect(again.lens.shade == 0.75, "載せない入り口の値は差し替えない")
        #expect(report.matched)
    }

    @Test("回の外 (setup() の中) で取り出した値は記録に載せず、そう名乗る")
    func aValueTakenInSetupIsNamed() throws {
        final class Eager: Sketch {
            let input = ExternalQueue<String>(name: "eager", state: .running)
            private(set) var early: [String] = []
            var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
            func setup() { early = input.take() }
            func draw() { background(0.1) }
        }
        let url = try scratch().appendingPathComponent("take.json")
        let sketch = Eager()
        sketch.input.send("early")
        try record(sketch, frames: 2, to: url)
        #expect(sketch.early == ["early"])
        let written = try object(at: url)
        #expect(reasons(of: written) == [ReplayRecorder.Reason.takenOutsideStep("eager")], "\(reasons(of: written))")
        #expect(try externals(of: written).isEmpty)
    }

    @Test("draw() の中で入れ物から直に取り出した値も、同じ決まりで載り、流すと同じフレームに返る")
    func aContainerTakenInDrawIsRecordedToo() throws {
        final class Direct: Sketch {
            let input = ExternalQueue<Int>(name: "direct", state: .running)
            private(set) var seen: [Int: [Int]] = [:]
            var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
            func draw() {
                background(0.1)
                let taken = input.take()
                if !taken.isEmpty { seen[frameCount] = taken }
                expose("sum", taken.reduce(0, +))
            }
        }
        let url = try scratch().appendingPathComponent("take.json")
        let recorded = Direct()
        try record(recorded, frames: 3, to: url) { frame in
            if frame == 2 { recorded.input.send(7) }
        }
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        let replayed = Direct()
        let report = try replay(replayed, url)
        #expect(report.matched && replayed.seen == [2: [7]], "\(replayed.seen)")
    }

    // MARK: - 再生の判定 (公開 API)

    @Test("公開 API だけで書いた入力ソースの同じ作る API が、ふつうの実行と記録では実物を 1 回開き、記録の再生では開かない")
    func anOutsidePackageSkipsOpeningWhenReplaying() throws {
        // ふつうの実行
        let plain = Guest()
        let plainRuntime = try runtime(plain)
        try plainRuntime.advance()
        plainRuntime.closePlugins()
        #expect(plain.opened == 1)

        // 記録している実行
        let url = try scratch().appendingPathComponent("take.json")
        let recorded = Guest()
        try record(recorded, frames: 4, to: url) { frame in
            if frame == 3 { recorded.port?.input.send("0.3") }
        }
        #expect(recorded.opened == 1 && recorded.heard == [3: ["0.3"]])
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")

        // 記録の再生: 開く呼び出しは 0 回で、値は記録から同じフレームへ届く
        let replayed = Guest()
        let report = try replay(replayed, url)
        #expect(replayed.opened == 0, "再生で実物を開いた (\(replayed.opened) 回)")
        #expect(replayed.heard == [3: ["0.3"]])
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("isReplaying は、走っていない所では false を返して 1 度警告する")
    func isReplayingOutsideARunIsFalse() {
        let log = OutsideRun()
        let value = OutsideRun.$current.withValue(log) { Hall().isReplaying }
        #expect(value == false)
        #expect(log.messages.count == 1 && log.messages[0].contains("isReplaying"), "\(log.messages)")
    }
}
