// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCore

/// 外から機能を足す差込口 (#448)。GPU を要する。
///
/// [ADR-0024] が置いた骨格が、実際にその形で動いていることを見る。
///
/// [ADR-0024]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0024-extension-seams.md
@Suite(
    "差込口",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct PluginSeamTests {

    // MARK: - 検査用の差込口

    /// 受け取った回数と中身を覚える出口。
    final class RecordingOutlet: Outlet {
        let label: String
        private(set) var opened = 0
        private(set) var closed = 0
        private(set) var received: [(frame: Int, first: (UInt8, UInt8, UInt8, UInt8))] = []
        /// `receive` が呼ばれた回数。**転んだ回も数える** — 受け取れた枚数だけでは
        /// 「外れた」と「呼ばれているが毎回転んでいる」が見分けられない
        private(set) var calls = 0
        /// 何回目の `receive` から転ぶか。`nil` なら転ばない。
        var failsFrom: Int?
        private(set) var failure: String?

        init(label: String = "out") { self.label = label }

        func open() throws { opened += 1 }

        func receive(_ frame: OutputFrame) {
            calls += 1
            if let failsFrom, received.count >= failsFrom {
                failure = "わざと転ぶ"
                return
            }
            failure = nil
            let bytes = frame.bytes()
            received.append((frame.frame, bytes[0, 0]))
        }

        func close() { closed += 1 }
    }

    /// 開くのに失敗する出口。
    final class BrokenOutlet: Outlet {
        struct Failure: Error {}
        func open() throws { throw Failure() }
        func receive(_ frame: OutputFrame) {}
    }

    /// 呼ばれた回数を数える入り口。
    final class CountingInlet: Inlet {
        private(set) var supplied = 0
        private(set) var closed = 0
        func supply() { supplied += 1 }
        func close() { closed += 1 }
    }

    /// 呼ばれた順を 1 本の並びへ書き込む差込口。
    final class OrderedOutlet: Outlet {
        let name: String
        let log: Log
        init(_ name: String, _ log: Log) {
            self.name = name
            self.log = log
        }
        func receive(_ frame: OutputFrame) { log.names.append(name) }
    }

    final class Log {
        var names: [String] = []
        /// 開く・閉じるの順 (``LifecycleOutlet`` が書く)。
        var lifecycle: [String] = []
    }

    /// 出口と入り口の**両方**を足す束 ([#438](https://github.com/mokume-metal/mokume/issues/438) が最初にそうする形)。
    struct BothPlugin: Plugin {
        let outlet: any Outlet
        let inlet: any Inlet
        func register(into registry: PluginRegistry) {
            registry.add(outlet: outlet)
            registry.add(inlet: inlet)
        }
    }

    struct OutletOnlyPlugin: Plugin {
        let outlet: any Outlet
        func register(into registry: PluginRegistry) { registry.add(outlet: outlet) }
    }

    struct InletOnlyPlugin: Plugin {
        let inlet: any Inlet
        func register(into registry: PluginRegistry) { registry.add(inlet: inlet) }
    }

    /// 開く・閉じるの順を 1 本の並びへ書き込む出口。`failsOnOpen` なら開くのに失敗する。
    ///
    /// **転んだ側も書く。** そうすると「開いていない差込口が閉じられていない」ことを、
    /// 同じ並びの中で見られる ([#926](https://github.com/mokume-metal/mokume/issues/926))。
    final class LifecycleOutlet: Outlet {
        struct Failure: Error {}
        let name: String
        let log: Log
        let failsOnOpen: Bool

        init(_ name: String, _ log: Log, failsOnOpen: Bool = false) {
            self.name = name
            self.log = log
            self.failsOnOpen = failsOnOpen
        }

        func open() throws {
            if failsOnOpen {
                log.lifecycle.append("fail:\(name)")
                throw Failure()
            }
            log.lifecycle.append("open:\(name)")
        }

        func receive(_ frame: OutputFrame) {}
        func close() { log.lifecycle.append("close:\(name)") }
    }

    /// 開くのに失敗する入り口。
    final class BrokenInlet: Inlet {
        struct Failure: Error {}
        func open() throws { throw Failure() }
        func supply() {}
    }

    /// 出口を**複数**足す束。
    struct OutletsPlugin: Plugin {
        let outlets: [any Outlet]
        func register(into registry: PluginRegistry) {
            for outlet in outlets { registry.add(outlet: outlet) }
        }
    }

    // MARK: - 検査用のスケッチ

    final class SeamSketch: Sketch {
        /// 走らせる前に差し込む。`Sketch` は引数なしで作れる必要があるため。
        nonisolated(unsafe) static var declared: [any Plugin] = []

        static var settings: SketchSettings { SketchSettings(width: 32, height: 32) }
        var plugins: [any Plugin] { Self.declared }

        func draw() {
            background(.display(red: 1, green: 0.5, blue: 0))
        }
    }

    /// **並びは `start()` まで読まれない**ので、組み立て後に消してはいけない。
    /// `Sketch` は引数なしで作れる必要があり、束を持ち込む道が静的な置き場しかない。
    private func makeRuntime(_ plugins: [any Plugin]) throws -> SketchRuntime {
        SeamSketch.declared = plugins
        return try SketchRuntime(sketch: SeamSketch(), gpu: try RenderDevice())
    }

    /// 1 フレーム進め、積んだ投入の結末が届くまで待つ。**配りがちょうど 1 枚遅れになる間合いを作る**
    /// ([#2743])。出口へ配るのは絵を組んだ投入の結末を確かめてからで、間を空けずに回すと、配る時点で
    /// 結末がまだ届いていない絵はもう 1 フレーム持ち越される。ここの検査が見るのは並びと配り方で、
    /// 持ち越すかどうかではない (持ち越しは `DroppedOutletFrameTests` が見る)。
    ///
    /// [#2743]: https://github.com/mokume-metal/mokume/issues/2743
    private func advanceAndSettle(_ runtime: SketchRuntime) throws {
        try runtime.advance()
        SharedFrameSurfaceTests.awaitOutcomes(runtime.target.gpu)
    }

    // MARK: - 並びと束

    @Test("1 つの束が、出口と入り口の両方へ入れる")
    func onePluginFillsBothSeams() throws {
        let outlet = RecordingOutlet()
        let inlet = CountingInlet()
        let runtime = try makeRuntime([BothPlugin(outlet: outlet, inlet: inlet)])

        try advanceAndSettle(runtime)
        try runtime.advance()

        #expect(outlet.opened == 1)
        // 配られるのは 1 枚遅れなので、2 フレームで 1 枚 (#927。遅れそのものは
        // 「出口が受け取る絵は 1 枚遅れる」が見る)
        #expect(outlet.received.count == 1)
        #expect(inlet.supplied == 2)
    }

    @Test("出口だけの束と両方の束が、同じ 1 本の並びに置ける")
    func oneListHoldsEveryKind() throws {
        let first = RecordingOutlet(label: "first")
        let second = RecordingOutlet(label: "second")
        let inlet = CountingInlet()
        let runtime = try makeRuntime([
            OutletOnlyPlugin(outlet: first),
            BothPlugin(outlet: second, inlet: inlet),
        ])

        // 配りは 1 枚遅れるので、1 枚届かせるには 2 フレーム要る (#927)
        try advanceAndSettle(runtime)
        try runtime.advance()

        #expect(first.received.count == 1)
        #expect(second.received.count == 1)
        #expect(inlet.supplied == 2)
    }

    @Test("呼ばれる順は宣言順")
    func orderFollowsDeclaration() throws {
        let log = Log()
        let runtime = try makeRuntime([
            OutletOnlyPlugin(outlet: OrderedOutlet("a", log)),
            OutletOnlyPlugin(outlet: OrderedOutlet("b", log)),
            OutletOnlyPlugin(outlet: OrderedOutlet("c", log)),
        ])

        // 配りは 1 枚遅れる (#927)
        try advanceAndSettle(runtime)
        try runtime.advance()

        #expect(log.names == ["a", "b", "c"])
    }

    @Test("入り口は draw() の直前に呼ばれる")
    func inletsSupplyBeforeDraw() throws {
        final class ObservingInlet: Inlet {
            var suppliedAtDraw: Bool?
            let sketchDrew: Log
            init(_ log: Log) { sketchDrew = log }
            func supply() { suppliedAtDraw = sketchDrew.names.isEmpty }
        }
        let log = Log()
        let inlet = ObservingInlet(log)

        final class DrawLoggingSketch: Sketch {
            nonisolated(unsafe) static var log = Log()
            nonisolated(unsafe) static var declared: [any Plugin] = []
            static var settings: SketchSettings { SketchSettings(width: 16, height: 16) }
            var plugins: [any Plugin] { Self.declared }
            func draw() { Self.log.names.append("draw") }
        }
        struct InletPlugin: Plugin {
            let inlet: any Inlet
            func register(into registry: PluginRegistry) { registry.add(inlet: inlet) }
        }
        DrawLoggingSketch.log = log
        DrawLoggingSketch.declared = [InletPlugin(inlet: inlet)]

        let runtime = try SketchRuntime(sketch: DrawLoggingSketch(), gpu: try RenderDevice())
        try runtime.advance()

        // 供給した時点でまだ 1 度も描かれていない = 同じフレームの draw() から見える
        #expect(inlet.suppliedAtDraw == true)
        #expect(log.names == ["draw"])
    }

    // MARK: - 受け取る絵

    @Test("出口が受け取る絵は、道から取り出したものと同じ")
    func outletsSeeTheSamePixelsAsTheRoad() throws {
        let outlet = RecordingOutlet()
        let runtime = try makeRuntime([OutletOnlyPlugin(outlet: outlet)])

        // 配りは 1 枚遅れる (#927)。毎フレーム同じ絵なので、比べる相手は変わらない
        try advanceAndSettle(runtime)
        try runtime.advance()
        let fromRoad = try runtime.encodePictureForReading().read()[0, 0]

        #expect(outlet.received.count == 1)
        #expect(outlet.received[0].first == fromRoad)
    }

    @Test("出口が 2 つあっても、道を通るのは 1 フレームに 1 回")
    func theRoadRunsOncePerFrame() throws {
        let runtime = try makeRuntime([
            OutletOnlyPlugin(outlet: RecordingOutlet(label: "a")),
            OutletOnlyPlugin(outlet: RecordingOutlet(label: "b")),
        ])

        for _ in 0..<8 { try runtime.advance() }

        #expect(runtime.target.encodePassCount == 8)
        // 置き場を作り直していない = フレームごとに確保していない (ADR-0023 決定 5)。2 枚目は、配るのを
        // 持ち越したときに 1 度だけ作る (#2743)。間を空けずに回すと持ち越しうるので、2 までは許す
        #expect(runtime.target.encodedImagesMade <= 2)
    }

    @Test("出口が 1 つも無ければ、道を 1 回も通らない")
    func noOutletsMeansNoRoad() throws {
        let runtime = try makeRuntime([])

        for _ in 0..<8 { try runtime.advance() }

        // 使わない機能の費用を、使っていないスケッチが払わない
        #expect(runtime.target.encodedImagesMade == 0)
    }

    // MARK: - 転んだとき (ADR-0024 決定 7)

    @Test("開くのに失敗した束だけが外れ、他の束は動き続ける")
    func onlyTheBrokenPluginIsDetached() throws {
        let healthy = RecordingOutlet()
        let runtime = try makeRuntime([
            OutletOnlyPlugin(outlet: BrokenOutlet()),
            OutletOnlyPlugin(outlet: healthy),
        ])

        // 配りは 1 枚遅れる (#927)
        try advanceAndSettle(runtime)
        try runtime.advance()

        #expect(healthy.received.count == 1)
    }

    @Test("出口と入り口の両方を持つ束は、片方が開けなければ束ごと外れる")
    func aPluginIsDetachedAsAWhole() throws {
        let inlet = CountingInlet()
        let runtime = try makeRuntime([BothPlugin(outlet: BrokenOutlet(), inlet: inlet)])

        try runtime.advance()

        // 半分だけ生きた束は、書いた人の想定にない状態である
        #expect(inlet.supplied == 0)
    }

    @Test("出口が開いた後で入り口が転ぶと、開いた出口が閉じられる")
    func openedSeamsAreClosedWhenALaterSeamFails() throws {
        let log = Log()
        let runtime = try makeRuntime([
            BothPlugin(outlet: LifecycleOutlet("a", log), inlet: BrokenInlet())
        ])

        try runtime.advance()

        // 外すのを登録簿からだけにすると、先に開けた出口が掴んだ外の資源
        // (映像の口・音の装置) が誰にも閉じられないまま残る
        #expect(log.lifecycle == ["open:a", "close:a"])
    }

    /// **入り口も巻き戻しの並びに載る。**
    ///
    /// 開いた側ごとに別の並びを持っていたころは、差込口の種類が増えた日に巻き戻しの
    /// 手当てだけが抜ける形だった — 抜けてもコンパイルは通り、症状は「掴んだ外の資源が
    /// 誰にも閉じられない」だけになる ([#926](https://github.com/mokume-metal/mokume/issues/926)
    /// が踏んだ形)。出口の側は上の検査が留めているので、入り口の側も留める。
    @Test("先に開いた入り口も、後の差込口が転べば閉じられる")
    func openedInletsAreRolledBackToo() throws {
        final class LifecycleInlet: Inlet {
            let name: String
            let log: Log
            init(_ name: String, _ log: Log) {
                self.name = name
                self.log = log
            }
            func open() throws { log.lifecycle.append("open:\(name)") }
            func supply() {}
            func close() { log.lifecycle.append("close:\(name)") }
        }
        struct InletsPlugin: Plugin {
            let inlets: [any Inlet]
            func register(into registry: PluginRegistry) {
                for inlet in inlets { registry.add(inlet: inlet) }
            }
        }

        let log = Log()
        let runtime = try makeRuntime([
            InletsPlugin(inlets: [LifecycleInlet("a", log), BrokenInlet()])
        ])

        try runtime.advance()

        #expect(log.lifecycle == ["open:a", "close:a"])
    }

    @Test("開いた逆順に閉じる。開いていない差込口は閉じない")
    func openedSeamsAreClosedInReverseOrder() throws {
        let log = Log()
        let runtime = try makeRuntime([
            OutletsPlugin(outlets: [
                LifecycleOutlet("a", log),
                LifecycleOutlet("b", log),
                LifecycleOutlet("c", log, failsOnOpen: true),
            ])
        ])

        try runtime.advance()

        // c は開いていないので閉じない。b → a と戻すのは、後から開いたものが先に
        // 開いたものに依っていても順序が壊れないため
        #expect(log.lifecycle == ["open:a", "open:b", "fail:c", "close:b", "close:a"])
    }

    @Test("続けて転んだ出口は外れる。フレームは止まらない")
    func aRepeatedlyFailingOutletIsDetached() throws {
        let failing = RecordingOutlet(label: "failing")
        failing.failsFrom = 2
        let healthy = RecordingOutlet(label: "healthy")
        let runtime = try makeRuntime([
            OutletOnlyPlugin(outlet: failing),
            OutletOnlyPlugin(outlet: healthy),
        ])

        for _ in 0..<8 { try advanceAndSettle(runtime) }

        // 2 枚受け取ったあと limit 回転んで外れる。**外れたら呼ばれなくなる**ので、
        // 呼ばれた回数がそこで止まる (受け取れた枚数だけを見ると、外さない実装でも
        // 同じ数になってしまい、検査として成立しない)
        #expect(failing.received.count == 2)
        #expect(failing.calls == 2 + SeamHealth.limit)
        // 他の出口とフレームは動き続ける (配りは 1 枚遅れるので 8 フレームで 7 枚・#927)
        #expect(healthy.received.count == 7)
    }

    /// **入り口にも同じ規律が効く。**
    ///
    /// 「続けて転んだら外す」は入り口と出口の対で守るもので、片方だけ手当てが抜けると
    /// **転び続ける差込口が外れないまま毎フレーム費用を払い続ける** — 落ちも警告も
    /// 出ず、症状は「触っても効かない」だけになる
    /// ([#994](https://github.com/mokume-metal/mokume/issues/994) の 14)。出口の側
    /// (上) だけを留めていたので、こちらも留める。
    @Test("続けて転んだ入り口も外れる。フレームは止まらない")
    func aRepeatedlyFailingInletIsDetached() throws {
        final class FailingInlet: Inlet {
            private(set) var calls = 0
            private(set) var failure: String?
            let failsFrom: Int
            init(failsFrom: Int) { self.failsFrom = failsFrom }
            func supply() {
                calls += 1
                failure = calls > failsFrom ? "わざと転ぶ" : nil
            }
        }
        let failing = FailingInlet(failsFrom: 2)
        let healthy = CountingInlet()
        let runtime = try makeRuntime([
            InletOnlyPlugin(inlet: failing), InletOnlyPlugin(inlet: healthy),
        ])

        for _ in 0..<8 { try runtime.advance() }

        // 2 回まで順調に呼ばれ、そこから limit 回転んで外れる。**外れたら呼ばれなく
        // なる**ので、呼ばれた回数がそこで止まる
        #expect(failing.calls == 2 + SeamHealth.limit)
        // 他の入り口とフレームは動き続ける
        #expect(healthy.supplied == 8)
    }

    @Test("1 回転んだだけでは外れない")
    func oneFailureDoesNotDetach() throws {
        final class FlakyOutlet: Outlet {
            private(set) var received = 0
            private(set) var failure: String?
            func receive(_ frame: OutputFrame) {
                received += 1
                // 2 枚目だけ転ぶ。たまたまの失敗で機能が消えてはいけない
                failure = received == 2 ? "たまたま" : nil
            }
        }
        let flaky = FlakyOutlet()
        let runtime = try makeRuntime([OutletOnlyPlugin(outlet: flaky)])

        for _ in 0..<6 { try runtime.advance() }
        // 最後の 1 枚は閉じるときに配られる (#927)
        runtime.closePlugins()

        #expect(flaky.received == 6)
    }

    // MARK: - 閉じる

    @Test("閉じると、開いた差込口がすべて閉じられる")
    func closingReachesEverySeam() throws {
        let outlet = RecordingOutlet()
        let inlet = CountingInlet()
        let runtime = try makeRuntime([BothPlugin(outlet: outlet, inlet: inlet)])

        try runtime.advance()
        runtime.closePlugins()

        #expect(outlet.closed == 1)
        #expect(inlet.closed == 1)
        // 閉じた後はもう呼ばれない
        try runtime.advance()
        #expect(outlet.received.count == 1)
        #expect(inlet.supplied == 1)
    }

    /// **塞がずに見に来る閉じ方は何度も呼ばれるが、差込口を閉じるのは 1 回だけ** ([#978])。
    ///
    /// 終わりの経路は撮る係が書き終えるまで同じ口を見に来る。差込口の `close()` は
    /// 「終わるときに一度だけ呼ばれる」約束なので、見に来るたびに閉じると、送り先の
    /// 機材やアプリへ終わりを何度も告げることになる。
    ///
    /// [#978]: https://github.com/mokume-metal/mokume/issues/978
    @Test("塞がずに見に来る閉じ方を重ねても、差込口は 1 回しか閉じない")
    func peekingAgainClosesEachSeamOnce() throws {
        let outlet = RecordingOutlet()
        let inlet = CountingInlet()
        let runtime = try makeRuntime([BothPlugin(outlet: outlet, inlet: inlet)])

        try runtime.advance()
        for _ in 0..<3 { runtime.closePlugins(.peek) }
        runtime.closePlugins()

        #expect(outlet.closed == 1)
        #expect(inlet.closed == 1)
    }
}

/// 続けて転んだ差込口を外したときの文面 ([#1442])。GPU は要らない。
///
/// 見るのは**外した差込口の具体的な型を名乗るか**。差込口を幾つも付けたスケッチでは、
/// 型の名前が無いとどれが外れたのかが分からない。1 巡 (``SketchRuntime/visit(_:calling:failure:warn:)``)
/// を直に回し、言った行を受け取って読む — 標準エラーへ実際に出た行は検査から読めない。
///
/// **並びはランタイムが持つのと同じ形で作る** (`[(seam: any Outlet, health: SeamHealth)]`)。
/// 型引数に存在型が入るのはこの形のときで、存在型の値を総称の関数へ直に渡すと中身の型へ
/// 開かれてしまい (SE-0352)、直す前の姿でも正しい名前が出て検査として成立しない。
///
/// [#1442]: https://github.com/mokume-metal/mokume/issues/1442
@Suite("差込口を外したときの文面")
struct SeamDetachNoticeTests {
    /// 転ばない出口。並びの中で、外れたほうと見分けるために置く。
    final class QuietOutlet: Outlet {
        func receive(_ frame: OutputFrame) {}
    }

    final class StuckInlet: Inlet {
        func supply() {}
    }

    /// 並びを `rounds` 巡回して、言った行を集める。`failing` が `true` を返す差込口だけが
    /// 毎巡 `reason` で転ぶ。
    private func notices<Seam>(
        _ seams: inout [(seam: Seam, health: SeamHealth)], rounds: Int,
        failing: (Seam) -> Bool, reason: String
    ) -> [String] {
        var said: [String] = []
        for _ in 0..<rounds {
            SketchRuntime.visit(&seams) { _ in } failure: {
                failing($0) ? reason : nil
            } warn: { said.append($0) }
        }
        return said
    }

    @Test("組み込みの撮る係が外れると、並びの中で FrameRecorder を名乗る")
    func theDetachedRecorderNamesItsType() {
        var outlets: [(seam: any Outlet, health: SeamHealth)] = [
            (QuietOutlet(), SeamHealth()), (FrameRecorder(), SeamHealth()),
        ]

        let said = notices(
            &outlets, rounds: SeamHealth.limit, failing: { $0 is FrameRecorder },
            reason: "bufferUnavailable")

        // 文面の残りは変えない (#1442 の範囲外) ので、全文で見る
        #expect(
            said == [
                "FrameRecorder failed again and again, so it was detached"
                    + " (the last reason: bufferUnavailable)"
            ])
        #expect(!outlets[1].health.isAttached)
        #expect(outlets[0].health.isAttached)
    }

    /// 入り口も同じ 1 巡を通るので、同じ直しで名乗る。
    @Test("入り口が外れると、その入り口の型を名乗る")
    func theDetachedInletNamesItsType() {
        var inlets: [(seam: any Inlet, health: SeamHealth)] = [(StuckInlet(), SeamHealth())]

        let said = notices(
            &inlets, rounds: SeamHealth.limit, failing: { _ in true }, reason: "stuck")

        #expect(
            said == [
                "StuckInlet failed again and again, so it was detached (the last reason: stuck)"
            ])
    }

    /// 外れる手前では言わず、外れた後は呼ばれないので 2 度と言わない。
    @Test("外れる 1 巡手前までは何も言わず、外れた後も言い直さない")
    func saysItOnceAtTheLimit() {
        var outlets: [(seam: any Outlet, health: SeamHealth)] = [(FrameRecorder(), SeamHealth())]

        let before = notices(
            &outlets, rounds: SeamHealth.limit - 1, failing: { _ in true }, reason: "full")
        #expect(before.isEmpty)
        #expect(outlets[0].health.isAttached)

        let after = notices(&outlets, rounds: 3, failing: { _ in true }, reason: "full")
        #expect(after.count == 1)
        #expect(after.first?.hasPrefix("FrameRecorder ") == true)
    }
}
