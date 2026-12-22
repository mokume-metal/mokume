// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import ObjectiveC
import Testing

@testable import MokumeCore
@testable import MokumeMac

/// 名乗りの**判断と文言**だけを見る検査。
///
/// メニューバーへ実際に物を出す部分はここでは触らない。出すと検査を走らせるたびに
/// メニューバーへ印が増えるうえ、出たかどうかは画面を見なければ分からない —
/// 名乗りが**実機の状態を正しく写しているか**は手元でしか確かめられないという意味で、
/// 描画が CI で回せないのと同じ性質である ([ADR-0019] 決定 7)。
///
/// だから境目の判断と文言の組み立ては純関数に切り出してあり、ここが見るのはそれである。実際に名乗らせる
/// 検査は、子のプロセスで走らせる ``SketchPresencePolicyTests`` だけである (印は子が終われば消える)。
///
/// [ADR-0019]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0019-drawing-verification.md
@Suite("走っているスケッチの名乗り")
@MainActor
struct SketchPresenceTests {
    // MARK: - いつ名乗るか

    @Test("境目に届くまでは名乗らない")
    func staysQuietBeforeGrace() {
        #expect(!SketchPresence.shouldAnnounce(runningFor: 0))
        #expect(!SketchPresence.shouldAnnounce(runningFor: SketchPresence.grace - 0.001))
    }

    @Test("境目に届いたら名乗る")
    func announcesAtGrace() {
        #expect(SketchPresence.shouldAnnounce(runningFor: SketchPresence.grace))
        #expect(SketchPresence.shouldAnnounce(runningFor: SketchPresence.grace * 100))
    }

    /// **絵を渡している間は猶予を待たない** (ADR-0049 決定 6・[#3921](https://github.com/mokume-metal/mokume/issues/3921))。
    /// 起動から 5 秒で受け手が繋げば、その時点で名乗る。繋がっていない間は、これまでどおり猶予を待つ。
    @Test("絵を渡している間は猶予を待たずに名乗り、渡していなければ猶予を待つ")
    func announcesAtOnceWhileConnected() {
        #expect(SketchPresence.shouldAnnounce(runningFor: 5, connected: true))
        #expect(SketchPresence.shouldAnnounce(runningFor: 0, connected: true))
        #expect(!SketchPresence.shouldAnnounce(runningFor: 5, connected: false))
    }

    @Test("渡している相手の行は、相手が居るときだけ組み、名前を繋いだ順に並べる")
    func receiversLineNamesTheReceivers() {
        #expect(SketchPresence.receiversLine([]) == nil)
        #expect(SketchPresence.receiversLine(["mokumesh"]) == "Frames to mokumesh")
        #expect(SketchPresence.receiversLine(["mokumesh", "recorder"]) == "Frames to mokumesh, recorder")
    }

    // 「既に名乗っていたら二度と名乗らない」の検査はここに**無い**。
    //
    // かつては `shouldAnnounce` に `announced` を渡して確かめていたが、本番からそこへ渡る
    // のは常に `false` で (直前の `guard isAnnounced` が同じ判定を済ませている)、**検査は
    // 二度名乗らないことではなくその引数を確かめていた** (#960 の 7)。引数を落としたので
    // 検査も落とした。
    //
    // 守っているのは `SketchPresence.advanced(runningFor:)` の `guard isAnnounced` 1 つで、
    // 破れると印が毎フレーム増える。ここで覆えないのは、覆うには実際に名乗らせるしか
    // なく、**走らせるたびにメニューバーへ物が増える**ためである。

    /// 境目は「待っている実行」と「離れた実行」の間に**桁で**空いている必要がある
    /// (実測: 一括処理は 10 秒弱・#454 の孤児は 1.5 時間以上)。
    @Test("境目は一括処理より十分に長く、孤児より十分に短い")
    func graceSitsBetweenTheTwoScales() {
        #expect(SketchPresence.grace > 10)
        #expect(SketchPresence.grace < 600)
    }

    // MARK: - 活動の方針を上げてよいか (#4310)

    /// 方針を誰かが決めたと分かっていれば、読みが `.prohibited` でも据え直さない。
    @Test(
        "活動の方針を上げるのは、NSApp が走っておらず、run() も据えておらず、読みが .prohibited のときだけ",
        arguments: [
            // (NSApp が走っている, run() が据えた, 読んだ方針, 上げるか)
            (false, false, NSApplication.ActivationPolicy.prohibited, true),
            (false, false, .accessory, false),
            (false, false, .regular, false),
            (true, false, .prohibited, false),
            (false, true, .prohibited, false),
            (true, true, .prohibited, false),
        ])
    func raisesThePolicyOnlyWhenNobodyDecidedIt(
        appIsRunning: Bool, setByRun: Bool, policy: NSApplication.ActivationPolicy, expected: Bool
    ) {
        #expect(
            SketchPresence.raisesPolicy(appIsRunning: appIsRunning, setByRun: setByRun, policy: policy)
                == expected)
    }

    // MARK: - run loop を誰が回すか (#3120)

    /// 自分で回すのは、`NSApp.run()` の中でも main の run loop を別の誰かが回しているのでもないときだけ。
    /// 判定を落とすと、async main の上で回すプロセスが名乗りの汲み出しで `exit(0)` になる。
    @Test(
        "run loop を回す人が誰も居ないときだけ、自分で回す",
        arguments: [
            // (NSApp が走っている, main の run loop が走っている, 自分で回すか)
            (false, false, true),
            (true, false, false),
            (false, true, false),
            (true, true, false),
        ])
    func drivesTheRunLoopOnlyWhenNobodyElseDoes(
        appIsRunning: Bool, mainRunLoopIsRunning: Bool, expected: Bool
    ) {
        #expect(
            SketchPresence.shouldDriveRunLoop(
                appIsRunning: appIsRunning, mainRunLoopIsRunning: mainRunLoopIsRunning) == expected)
    }

    /// 検査のプロセスは async main の上で走るので、main の run loop は別の誰かが回している。
    /// 見分けが本物の run loop の状態を読むこと (常に `false` を返す実装でないこと) を、ここで固定する。
    @Test("async の上では、main の run loop が走っていると読める")
    func readsAForeignMainRunLoopAsRunning() async {
        await Task.yield()
        #expect(SketchPresence.mainRunLoopIsRunning)
    }

    /// 回す人が別に居るかは、毎フレームその場で読む。**名乗った時点の答えを覚えない** — 覚えると、
    /// 名乗った後で main の run loop を別の誰かが回し始めたとき、古い答えで汲み出して `exit(0)` になる。
    /// 名乗りそのものは起こせない (#473) ので、毎フレームの汲み出しの前が読む `drivesRunLoopNow` が、
    /// 本物の状態 (`NSApp` と main の run loop) から答えることを、async の上 (別の誰かが回している) で固定する。
    @Test("毎フレームの判定は、本物の run loop の状態から答える (async の上では回さない)")
    func drivesRunLoopNowReadsTheLiveState() async {
        await Task.yield()
        #expect(SketchPresence.mainRunLoopIsRunning)
        #expect(!SketchPresence.drivesRunLoopNow, "main の run loop を別の誰かが回しているのに、自分で回すと答えた")
    }

    // MARK: - 経過の表記

    @Test("経過は分と秒で出る")
    func elapsedShowsMinutesAndSeconds() {
        #expect(SketchPresence.elapsedText(0) == "0:00")
        #expect(SketchPresence.elapsedText(9) == "0:09")
        #expect(SketchPresence.elapsedText(65) == "1:05")
        #expect(SketchPresence.elapsedText(599) == "9:59")
    }

    /// #454 で残っていたのは 1.5〜2.5 時間ぶんだった。**分だけで表すと 3 桁になって読めない。**
    @Test("1 時間を越えたら時間まで出る")
    func elapsedShowsHours() {
        #expect(SketchPresence.elapsedText(3600) == "1:00:00")
        #expect(SketchPresence.elapsedText(3661) == "1:01:01")
        #expect(SketchPresence.elapsedText(9000) == "2:30:00")
    }

    /// 時計が巻き戻る形の値を渡されても、負の経過という読めない行を出さない。
    @Test("負の経過は 0 として出る")
    func elapsedClampsBelowZero() {
        #expect(SketchPresence.elapsedText(-5) == "0:00")
    }

    // MARK: - 出所の畳み方

    @Test("ホームディレクトリは ~ に畳む")
    func shortenFoldsHome() {
        #expect(SketchPresence.shorten("/Users/x/work", home: "/Users/x") == "~/work")
        #expect(SketchPresence.shorten("/Users/x", home: "/Users/x") == "~")
    }

    /// **前方一致だけで畳むと、隣の名前まで巻き込む。**
    @Test("ホームと似た名前のディレクトリは畳まない")
    func shortenKeepsSiblingsOfHome() {
        #expect(SketchPresence.shorten("/Users/xy/work", home: "/Users/x") == "/Users/xy/work")
    }

    /// メニューの幅は一番長い行が決めるので、深い worktree を素で出すと
    /// プレビューが押しやられる。
    @Test("長すぎる出所は末尾を残して畳む")
    func shortenKeepsTail() {
        let path = "/Users/x/" + String(repeating: "deep/", count: 20) + "worktrees/issue-473"
        let shortened = SketchPresence.shorten(path, home: "/Users/x", limit: 30)
        #expect(shortened.count == 30)
        #expect(shortened.hasPrefix("…"))
        // **どの worktree かは末尾に出る。**頭から削るのはそれを残すためである
        #expect(shortened.hasSuffix("worktrees/issue-473"))
    }

    @Test("収まる出所はそのまま出る")
    func shortenLeavesShortPathsAlone() {
        #expect(SketchPresence.shorten("~/a/b", home: "", limit: 30) == "~/a/b")
    }

    // MARK: - 名乗りの中身

    @Test("題名・素性・出所が揃う")
    func describesTitleIdentityAndOrigin() {
        let description = SketchPresence.describe(
            title: "夜の海", executable: "evidence", pid: 4321,
            directory: "/Users/x/mokume", home: "/Users/x", elapsed: 5432)
        #expect(description.title == "夜の海")
        // 実行バイナリ名と PID を添えるのは、**題名だけでは見分けが付かない**ため。
        // 既定の題名は全スケッチ共通で、#454 で並んでいたのは同じ evidence が 4 本だった
        #expect(description.identity == "evidence · PID 4321 · up 1:30:32")
        #expect(description.origin == "~/mokume")
    }

    /// 題名を空にしたスケッチでも、名前の無い行を出さない。
    @Test("題名が空なら実行バイナリ名で名乗る")
    func fallsBackToExecutableName() {
        let description = SketchPresence.describe(
            title: "", executable: "evidence", pid: 1, directory: "/tmp", home: "/Users/x",
            elapsed: 0)
        #expect(description.title == "evidence")
    }

    // MARK: - プレビューの絵 (#3683)

    /// ``DisplayImage`` の画素は Display P3 の原色である (ADR-0011 決定 6)。DeviceRGB と名乗ると、
    /// P3 ではない画面で彩度がずれる。名乗りだけを変え、画素は 1 バイトも動かさない。
    @Test("プレビューの絵は Display P3 と名乗り、画素はそのまま渡す")
    func previewDeclaresDisplayP3() throws {
        let bytes: [UInt8] = [255, 0, 0, 255, 128, 128, 128, 255, 0, 200, 40, 128, 0, 0, 0, 0]
        let cgImage = try #require(SketchPresence.makeCGImage(DisplayImage(width: 2, height: 2, bytes: bytes)))
        #expect(cgImage.colorSpace?.name == CGColorSpace.displayP3)
        #expect(cgImage.alphaInfo == .last)
        let data = try #require(cgImage.dataProvider?.data) as Data
        #expect([UInt8](data) == bytes)
    }
}

/// 名乗りの**時計の出どころ**を、`SketchRuntime` を通して見る検査 (#3119)。
///
/// 名乗りの経過は「作者の時計 (`now`) での経過」と「実時間での経過」の**小さいほう**で数える。
/// 検査が差し替えた `now` だけが進んでも、実時間だけが進んでも (`now` を止めた検査が混んだ機械で
/// 待たされる)、名乗ってはならない。名乗るとプロセス全体の状態が変わり、同じプロセスでウィンドウを開閉する
/// 検査の run loop を止め、`exit(0)` で要約を残さず終わらせる (#1527)。
///
/// **名乗りそのものは起こさない。** 最初のフレームで起点を作ったあと、時計を進めて `advance()` を
/// **呼ばずに**、経過 (``SketchRuntime/presenceElapsed``) と判定 (``SketchPresence/shouldAnnounce(runningFor:)``)
/// だけを読む。退行しても、この検査が名乗って同じ実行のウィンドウの検査を巻き込むことはない。
@Suite("名乗りの経過は実時間でも数える", .enabled(if: RenderDevice.isAvailable, "対応する GPU が必要"))
@MainActor
struct SketchPresenceClockTests {
    private final class Blank: Sketch {
        init() {}
        static let settings = SketchSettings(width: 16, height: 16)
    }

    /// 検査が進める 2 つの時計。参照で共有する。
    private final class Clockwork {
        var author = 0.0
        var real = 0.0
    }

    /// 最初のフレームだけ進めて起点を立てたランタイム。
    private func started(_ clockwork: Clockwork) throws -> SketchRuntime {
        // 名乗りの係はウィンドウの外枠が差し込む (#3804)。差し込まないと名乗りの係が建たず、下の「名乗っていない」が空振りする
        MacPlatform.install()
        let runtime = try SketchRuntime(
            sketch: Blank(), gpu: RenderDevice(), clock: .wallClock, now: { clockwork.author },
            presenceClock: { clockwork.real })
        try runtime.advance()
        return runtime
    }

    @Test(
        "作者の時計と実時間の両方が猶予を越えたときだけ、名乗るべきになる",
        arguments: [
            // (作者の時計の進み, 実時間の進み, 名乗るべきか)。進みは猶予の何倍か
            (100.0, 0.0, false),
            (0.0, 100.0, false),
            (100.0, 100.0, true),
            (0.0, 0.0, false),
            // 境界: 猶予ちょうどで名乗り、手前では名乗らない。小さいほうが決める
            (1.0, 1.0, true),
            (100.0, 0.99, false),
        ])
    func announcesOnlyWhenBothClocksPassTheGrace(author: Double, real: Double, expected: Bool) throws {
        let clockwork = Clockwork()
        let runtime = try started(clockwork)
        clockwork.author += author * SketchPresence.grace
        clockwork.real += real * SketchPresence.grace
        #expect(SketchPresence.shouldAnnounce(runningFor: runtime.presenceElapsed) == expected)
        // `advance()` は呼んでいない。名乗りそのものは起こさない
        #expect(!runtime.isPresenceAnnounced)
    }

    @Test("最初のフレームの前は 0 で、どちらの時計が戻っても経過は負にならない")
    func elapsedStartsAtZeroAndNeverGoesNegative() throws {
        let clockwork = Clockwork()
        clockwork.author = 1000
        clockwork.real = 1000
        let runtime = try SketchRuntime(
            sketch: Blank(), gpu: RenderDevice(), clock: .wallClock, now: { clockwork.author },
            presenceClock: { clockwork.real })
        clockwork.author = 5000
        #expect(runtime.presenceElapsed == 0)
        try runtime.advance()
        clockwork.author = -1000
        clockwork.real = -1000
        #expect(runtime.presenceElapsed == 0)
    }

    /// 描いた回数を数えるスケッチ。
    private final class Counting: Sketch {
        init() {}
        static let settings = SketchSettings(width: 16, height: 16)
        var draws = 0
        func draw() { draws += 1 }
    }

    /// 名乗りのメニューが開いている間、誰かが進めているかは**実時間**で測る (#3120)。作者の時計 (`now`) は
    /// 検査が差し替えて進められるが、誰かが進めているかは壁の時間の話で、名乗りの経過と同じ時計で揃える。
    @Test("誰も進めていないかは、作者の時計ではなく実時間で測る")
    func advanceForPresenceMeasuresTheStallInRealTime() throws {
        let clockwork = Clockwork()
        let sketch = Counting()
        let runtime = try SketchRuntime(
            sketch: sketch, gpu: RenderDevice(), clock: .wallClock, now: { clockwork.author },
            presenceClock: { clockwork.real })
        try runtime.advance()
        let first = sketch.draws
        try #require(first >= 1, "最初のフレームが描かれていない")

        // 作者の時計だけが進んでも、実時間は進んでいないので、誰かが進めているとみなす
        clockwork.author += 100
        runtime.advanceForPresence()
        #expect(sketch.draws == first, "作者の時計が進んだだけで、名乗りが進めた")

        // 実時間が、誰も進めていないとみなす長さ (0.066 秒) を越えたら進める
        clockwork.real += 1
        runtime.advanceForPresence()
        #expect(sketch.draws == first + 1, "実時間で止まっているのに、名乗りが進めなかった")
    }
}

/// 実際に名乗らせ、名乗りが活動の方針を据えたか (`setActivationPolicy:` の呼び出し) を数える検査 (#4310)。
///
/// 読みの揺れは待たない。子の `activationPolicy` を `.prohibited` に固定して作る。方針はプロセス全体に効き、名乗ると
/// メニューバーに印が出るので、子のプロセスで走らせる。
@Suite("名乗りは、決まっている活動の方針を据え直さない", .enabled(if: RenderDevice.isAvailable, "対応する GPU が必要"))
struct SketchPresencePolicyTests {
    static let exitCodes: Comment = """
        終了コードの意味 (2: setActivationPolicy: が見つからず数えられない (SecondRunChild)・\
        10: 誰も方針を決めていないのに .accessory へ上げなかった・11: 決まっている方針を据え直した・12: 期限切れ・\
        13: activationPolicy が見つからず固定できない・14: スケッチを組めない・15: 名乗らなかった)
        """

    @Test("誰も方針を決めていなければ .accessory へ上げ、ホストが走らせている NSApp の方針は据え直さない")
    func keepsThePolicyOfARunningApp() async {
        await #expect(processExitsWith: .success, Self.exitCodes) {
            await Child.announceInsideARunningApp()
        }
    }

    @Test("SketchApplication.run() が止まって戻った後の名乗りも、run() が据えた方針を据え直さない")
    func keepsThePolicyAfterRunReturned() async {
        await #expect(processExitsWith: .success, Self.exitCodes) {
            await Child.announceAfterRunReturned()
        }
    }

    /// 子で走らせる中身。戻らず、終了コード (``exitCodes``) で答える。
    nonisolated enum Child {
        @MainActor final class Blank: Sketch {
            static let settings = SketchSettings(width: 16, height: 16)
        }

        static func announceInsideARunningApp() async {
            await MainActor.run {
                prepare()
                // 走らせる前。ここで 1 度数えられることが、下の「数えて 0 回」が空の緑でないことも示す
                guard policiesSetByAnnouncing() == [NSApplication.ActivationPolicy.accessory.rawValue]
                else { _exit(10) }
                Timer.scheduledTimer(withTimeInterval: 0, repeats: false) { _ in
                    let policies = MainActor.assumeIsolated { policiesSetByAnnouncing() }
                    _exit(policies.isEmpty ? 0 : 11)
                }
                NSApplication.shared.run()
            }
        }

        static func announceAfterRunReturned() async {
            await MainActor.run {
                prepare()
                Timer.scheduledTimer(withTimeInterval: 0, repeats: false) { _ in
                    MainActor.assumeIsolated { stopTheApp() }
                }
                do {
                    try SketchApplication(sketch: Blank(), gpu: RenderDevice()).run()
                } catch { _exit(14) }
                _exit(policiesSetByAnnouncing().isEmpty ? 0 : 11)
            }
        }

        /// 期限を掛け、`activationPolicy` の読みを `.prohibited` に固定する。
        @MainActor private static func prepare() {
            // main の実行ループが固まっても鳴るよう、別の糸で数える
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { _exit(12) }
            guard
                let read = class_getInstanceMethod(
                    NSApplication.self, #selector(NSApplication.activationPolicy))
            else { _exit(13) }
            let wavering: @convention(block) (AnyObject) -> Int = { _ in
                NSApplication.ActivationPolicy.prohibited.rawValue
            }
            method_setImplementation(read, imp_implementationWithBlock(wavering))
        }

        /// 猶予を越えたフレームを名乗りへ伝え、その間に `setActivationPolicy:` へ渡った値を返す。
        @MainActor private static func policiesSetByAnnouncing() -> [Int] {
            guard let runtime = try? SketchRuntime(sketch: Blank(), gpu: RenderDevice()) else { _exit(14) }
            let presence = SketchPresence(source: runtime)
            let policies = SecondRunTests.SecondRunChild.policiesSet {
                presence.advanced(runningFor: SketchPresence.grace)
            }
            guard presence.isAnnounced else { _exit(15) }
            return policies
        }

        @MainActor private static func stopTheApp() {
            let app = NSApplication.shared
            app.stop(nil)
            // `stop` は次の出来事を処理した後に効く。タイマーは出来事ではないので、1 つ積む
            if let wake = NSEvent.otherEvent(
                with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)
            {
                app.postEvent(wake, atStart: true)
            }
        }
    }
}
