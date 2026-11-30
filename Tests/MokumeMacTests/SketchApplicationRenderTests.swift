// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AVFoundation
import AppKit
import Foundation
import Testing

@testable import MokumeCore
@testable import MokumeMac
@testable import MokumeCoreTestSupport

/// ウィンドウを開かずに、固定の fps で決めた枚数を書き出す経路 (`mokume render`・[#1282])。
///
/// **本番と同じ経路を、run loop を回さずに辿る。** 駆動源の代わりに ``SketchApplication/displayLinkFired()``
/// を叩き、`terminate(_:)` の代わりに AppKit が同じ呼び出しの中で問う ``SketchApplication/shouldTerminate()``
/// を呼ぶ。返事を待たせたら ``SketchApplication/pollTermination()`` で見に来て、最後に
/// ``SketchApplication/willTerminate()`` で畳む — AppKit が踏む順そのものである。**本番の駆動
/// (画面を持たない全速の駆動・#3474) そのものを見る検査だけは、main の run loop を回して駆動に叩かせる。**
///
/// 見るのは読み戻した `.mov` (符号化を通った実物) と、スケッチから見えた時刻である。
///
/// [#1282]: https://github.com/mokume-metal/mokume/issues/1282
@Suite(
    "ウィンドウを開かずに書き出す経路",
    .signalStateKept,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする"),
    .enabled(
        if: MovieFile.isAvailable,
        "この機械には ProRes 4444 の符号化器が無い")
)
@MainActor
struct SketchApplicationRenderTests {
    /// 時刻で右へ進む四角を描き、見えた時刻を憶えるスケッチ。**作品の宣言は 60 fps。**
    final class Sweep: Sketch {
        /// 見えた 1 枚。
        struct Moment: Equatable {
            let frame: Int
            let time: Float
            let deltaTime: Float
        }

        /// このフレームで `noLoop()` を呼ぶ。`nil` なら呼ばない。
        var stopsAtFrame: Int?
        /// このフレームで `pauseTime()` を呼ぶ。`nil` なら呼ばない。
        var pausesTimeAtFrame: Int?
        /// このフレームで `jumpTime(_:)` を呼ぶ (フレーム, 秒)。`nil` なら呼ばない。
        var jumpsTimeAt: (frame: Int, seconds: Float)?
        /// このフレームを描けなかったことにする (検査の穴 `failureForTesting`)。
        var failsAtFrame: Int?
        /// このフレームの描き切りの投入を、GPU が打ち切ったことにする (検査の穴
        /// `dropsNextSubmissionForTesting`・#2743)。
        var dropsAtFrame: Int?
        /// `if !focused { noLoop() }` を書いた作品にする (#3709)。
        var stopsWhenUnfocused = false
        /// 毎フレーム `windowTitle(_:)` を呼ぶ作品にする (#3709)。
        var retitles = false
        /// 見えた `focused`。
        private(set) var focusedSeen: [Bool] = []
        private(set) var seen: [Moment] = []
        /// 作品から見えた大きさ: 座標 (`width`/`height`) と、実際に刻む画素 (`pixelWidth`/`pixelHeight`)。
        /// **倍率が組み立てから描く面まで渡っているかは、PNG の大きさだけでなく作品の側からも見る** (#2441 の反証)。
        private(set) var sizes: [[Float]] = []
        /// 作品が宣言する速さ。書き出しの速さがこれに縛られないことを見る検査だけが下げる。
        /// 設定は型に書くので、どちらの `init` も型へ入れる (作った直後に組み立てる)。
        static var declaredFrameRate = 60

        init() { Self.declaredFrameRate = 60 }
        init(declaredFrameRate: Int) { Self.declaredFrameRate = declaredFrameRate }
        static var settings: SketchSettings {
            SketchSettings(width: 48, height: 24, frameRate: declaredFrameRate)
        }

        func draw() {
            canvas.failureForTesting = frameCount == failsAtFrame ? .timedOut(seconds: 5) : nil
            if frameCount == dropsAtFrame {
                canvas.gpu.dropsNextSubmissionForTesting = DroppedWorkFixture.victim
            }
            seen.append(Moment(frame: frameCount, time: time, deltaTime: deltaTime))
            sizes.append([width, height, Float(pixelWidth), Float(pixelHeight)])
            background(15)
            noStroke()
            fill(240, 120, 50)
            // 時刻の純関数。フレームごとに絵が変わるので、2 回の一致が中身の一致を意味する
            rect(time * 60, 8, 6, 8)
            if frameCount == stopsAtFrame { noLoop() }
            focusedSeen.append(focused)
            if stopsWhenUnfocused, !focused { noLoop() }
            if retitles { windowTitle("frame \(frameCount)") }
            if frameCount == pausesTimeAtFrame { pauseTime() }
            if let jump = jumpsTimeAt, frameCount == jump.frame { jumpTime(jump.seconds) }
        }
    }

    /// AppKit が呼ぶ終わりの経路の受け手。
    final class Ending {
        var finishedCalls = 0
        var stopCalls = 0
        var reply: NSApplication.TerminateReply?
        var replied = false
        /// ``SketchApplication/exitProcess`` へ渡った終了コード。**呼ばれなければ `nil`** (0 で終わる)。
        var exitStatus: Int32?
        /// 起こした道具が居なくなったことにする (``SketchApplication/driverDeparted``)。
        var toolGone = false
    }

    /// 書き出す経路で組み、終わりの経路の口を検査の側へ差し替える。
    ///
    /// **終了の口は必ず差し替える** — 揃わなかった回は ``SketchApplication/exitProcess`` を
    /// 呼ぶので、既定のままだと検査のプロセスが終わる。
    private func makeApplication(
        _ sketch: Sweep, _ request: RenderRequest, _ ending: Ending
    ) throws -> SketchApplication {
        let application = try SketchApplication(sketch: sketch, gpu: RenderDevice(), render: request)
        application.onRenderFinished = { [weak application] in
            ending.finishedCalls += 1
            ending.reply = application?.shouldTerminate()
        }
        application.onStopSignal = { [weak application] in
            ending.stopCalls += 1
            ending.reply = application?.shouldTerminate()
        }
        application.replyToTermination = { ending.replied = true }
        application.exitProcess = { ending.exitStatus = $0 }
        return application
    }

    /// 返事を待たせていれば決着まで見に来て、畳む。**待つ側が期限を持つ。**
    private func finishTerminating(_ application: SketchApplication, _ ending: Ending) throws {
        if ending.reply == .terminateLater {
            let deadline = DispatchTime.now() + 60
            while !ending.replied, DispatchTime.now() < deadline {
                application.pollTermination()
                if !ending.replied { Thread.sleep(forTimeInterval: 0.005) }
            }
            try #require(ending.replied, "60 秒待っても後始末が済まない")
        }
        application.willTerminate()
    }

    /// 駆動源の代わりに叩く。
    private func fire(_ application: SketchApplication, times: Int) {
        for _ in 0..<times { application.displayLinkFired() }
    }

    /// 頭から終わりまで書き出す。**決めた枚数より多く叩く** — 余計に描かないことも一緒に見る。
    private func render(
        _ sketch: Sweep, frameRate: Int, frames: Int, to path: String
    ) throws -> Ending {
        let request = try #require(
            RenderRequest(frameRate: frameRate, frameCount: frames, destination: path))
        let ending = Ending()
        let application = try makeApplication(sketch, request, ending)
        application.didFinishLaunching()
        fire(application, times: frames + 3)
        try finishTerminating(application, ending)
        return ending
    }

    // MARK: - 時刻と枚数 (完了条件 3・6)

    /// **`--fps` が作品の宣言 (60) と違う組で見る。** 時計だけを替えると、最後の 1 枚の長さ
    /// (= 動画の長さ) が宣言から採られて半コマ短くなる。
    @Test("書き出した動画の枚数・各枚の時刻・長さは --fps から決まり、作品の宣言に左右されない")
    func theMovieTakesItsTimingFromTheRequest() async throws {
        try await withTemporaryDirectory("mokume-render-timing") { directory in
            let path = directory.appendingPathComponent("timing.mov").path
            let sketch = Sweep()
            let ending = try render(sketch, frameRate: 30, frames: 6, to: path)

            #expect(ending.finishedCalls == 1, "決めた枚数を描いても、終わりを 1 度だけ頼んでいない")
            #expect(ending.exitStatus == nil, "揃ったのに 0 以外で終わった")

            // スケッチから見た時刻は (frameCount - 1) / fps、経過は 1 / fps
            #expect(sketch.seen.map(\.frame) == Array(1...6), "枚数 + 1 枚目を描いた")
            for moment in sketch.seen {
                #expect(moment.time == Float(Double(moment.frame - 1) / 30), "\(moment.frame) 枚目")
                #expect(moment.deltaTime == Float(1.0 / 30), "\(moment.frame) 枚目")
            }

            let movie = try await decodeMovie(path)
            #expect(movie.times.count == 6)
            for (index, time) in movie.times.enumerated() {
                #expect(abs(time - Double(index) / 30) < 1e-4, "\(index) 枚目の時刻が \(time)")
            }
            #expect(abs(movie.duration - 6.0 / 30) < 1e-4, "動画の長さが \(movie.duration) 秒")
        }
    }

    /// **終わりを頼んでから終わるまでの間も、駆動源は呼んでくる。** AppKit が終わりをその場で
    /// 受け付けない間 (ここでは受け付けたことにしない) に描けば、枚数 + 1 枚目が撮る係へ届く。
    @Test("終わりを頼んだ後に駆動源が呼んでも、枚数 + 1 枚目を描かず、頼み直しもしない")
    func nothingIsDrawnPastTheCountWhileTheEndIsPending() async throws {
        try await withTemporaryDirectory("mokume-render-pending") { directory in
            let path = directory.appendingPathComponent("pending.mov").path
            let sketch = Sweep()
            let request = try #require(
                RenderRequest(frameRate: 30, frameCount: 4, destination: path))
            let ending = Ending()
            let application = try makeApplication(sketch, request, ending)
            application.onRenderFinished = { ending.finishedCalls += 1 }
            application.didFinishLaunching()
            fire(application, times: 8)

            #expect(sketch.seen.count == 4, "終わりを待っている間に描いた")
            #expect(ending.finishedCalls == 1, "終わりを重ねて頼んだ")
            ending.reply = application.shouldTerminate()
            try finishTerminating(application, ending)
            #expect(ending.exitStatus == nil)
            #expect(try await decodeMovie(path).times.count == 4)
        }
    }

    /// 倍率 ([#2441]): 座標 (`width` / `height`) は 48×24 のまま、書く PNG は 96×48 になる。同じ引数で 2 度書くと、
    /// 倍率の絵も同じバイトになる (決定論は倍率ごと)。専用機の `render` の段が走らせる 1 シーン。
    ///
    /// [#2441]: https://github.com/mokume-metal/mokume/issues/2441
    @Test("--scale 2 の書き出しは、座標を変えずに画素が倍の PNG になり、2 度書いて同じバイトになる")
    func aScaledSeriesKeepsTheCoordinatesAndDoublesThePixels() async throws {
        try await withTemporaryDirectory("mokume-render-scale") { directory in
            var runs: [[Data]] = []
            for run in 1...2 {
                let pattern = directory.appendingPathComponent("run\(run)/f-###.png").path
                let sketch = Sweep()
                let request = try #require(
                    RenderRequest(frameRate: 30, frameCount: 3, scale: 2, destination: pattern))
                let ending = Ending()
                let application = try makeApplication(sketch, request, ending)
                application.didFinishLaunching()
                fire(application, times: 6)
                try finishTerminating(application, ending)
                #expect(ending.exitStatus == nil)
                // 作品から見た座標は倍率の前のまま、画素の口は実際の画素
                #expect(sketch.seen.count == 3)
                #expect(
                    sketch.sizes == Array(repeating: [48, 24, 96, 48], count: 3),
                    "作品から見た座標 48×24 と実際の画素 96×48: \(sketch.sizes)")
                let written = try FileManager.default.contentsOfDirectory(
                    atPath: directory.appendingPathComponent("run\(run)").path
                ).sorted()
                #expect(written == ["f-000.png", "f-001.png", "f-002.png"])
                runs.append(
                    try written.map {
                        try Data(contentsOf: directory.appendingPathComponent("run\(run)/\($0)"))
                    })
            }
            let first = try #require(NSBitmapImageRep(data: runs[0][0]))
            #expect(first.pixelsWide == 96 && first.pixelsHigh == 48, "\(first.pixelsWide)×\(first.pixelsHigh)")
            #expect(runs[0] == runs[1], "同じ倍率・同じ引数で、画素が一致しない")
            #expect(runs[0][0] != runs[0][2], "枚ごとに絵が動いていない")
        }
    }

    @Test("連番へ書き出すと、決めた枚数のファイルが 0 番から並ぶ")
    func aNumberedSeriesGetsEveryFrame() async throws {
        try await withTemporaryDirectory("mokume-render-series") { directory in
            let pattern = directory.appendingPathComponent("out/frame-###.png").path
            let ending = try render(Sweep(), frameRate: 24, frames: 4, to: pattern)
            #expect(ending.exitStatus == nil)

            let written = try FileManager.default.contentsOfDirectory(
                atPath: directory.appendingPathComponent("out").path
            ).sorted()
            #expect(written == ["frame-000.png", "frame-001.png", "frame-002.png", "frame-003.png"])
        }
    }

    // MARK: - 2 回書いて同じ (完了条件 4)

    @Test("同じ頼みで 2 回書き出すと、全フレームの画素と時刻が一致する")
    func twoRendersOfTheSameRequestMatch() async throws {
        try await withTemporaryDirectory("mokume-render-twice") { directory in
            let first = directory.appendingPathComponent("first.mov").path
            let second = directory.appendingPathComponent("second.mov").path
            _ = try render(Sweep(), frameRate: 24, frames: 8, to: first)
            _ = try render(Sweep(), frameRate: 24, frames: 8, to: second)

            let a = try await decodeMovie(first)
            let b = try await decodeMovie(second)
            #expect(a.frames.count == 8)
            #expect(a.times == b.times)
            #expect(a.frames == b.frames, "同じ引数から違う絵が出た")
            // **動いていることも見る。** 全部同じ絵なら、一致は何も言っていない
            #expect(Set(a.frames).count == a.frames.count, "絵がフレームごとに変わっていない")
        }
    }

    // MARK: - ウィンドウを開かない (完了条件 5)

    /// 区画 `viewport` は見張りが畳めずに終わると残る。残っていても、書き出す経路は共有面へ
    /// 差し出さない — 面の番号の名乗り (manifest) も置かない。**ウィンドウを持つ道具の合図が来ていても
    /// 同じである** — 書き出す経路は区画と合図より先に決まっている (#2025)。区画を本番と同じ
    /// 場所へ置く形は `LaunchedByToolTests` が見る。
    @Test("書き出す経路はウィンドウを開かず、区画 viewport が残っていても共有面へ差し出さない")
    func renderingOpensNoWindowEvenWithAViewportFacet() async throws {
        try await withTemporaryDirectory("mokume-render-headless") { directory in
            let facet = directory.appendingPathComponent("viewport", isDirectory: true)
            try FileManager.default.createDirectory(at: facet, withIntermediateDirectories: true)
            let path = directory.appendingPathComponent("headless.mov").path
            let request = try #require(
                RenderRequest(frameRate: 30, frameCount: 3, destination: path))
            let ending = Ending()
            let windowsBefore = NSApplication.shared.windows.count

            let application = try makeApplication(Sweep(), request, ending)
            application.resolveOutlet(at: facet, owner: "mokume watch")
            application.didFinishLaunching()
            fire(application, times: 5)

            #expect(application.window == nil)
            #expect(NSApplication.shared.windows.count == windowsBefore, "ウィンドウが建った")
            #expect(application.activationPolicy == .accessory, "Dock に並ぶ")
            #expect(!application.endsAfterLastWindowClosed)
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: facet.path).isEmpty,
                "共有面の名乗りを区画へ置いた")
            try finishTerminating(application, ending)
            #expect(ending.exitStatus == nil)
        }
    }

    // MARK: - 画面を持たない全速の駆動 (#3474)

    /// 本番の駆動に回させる: 条件が揃うまで main の run loop を回す。**待つ側が期限を持つ。**
    private func runMainLoop(until done: () -> Bool, deadline seconds: Double) {
        let end = Date(timeIntervalSinceNow: seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    /// 書き出す経路は画面のリフレッシュ (``ScreenDisplayLink``) に繋がない ([#3474])。ウィンドウを持たないだけでなく、
    /// 画面の刻みにも、画面のスリープを断ることにも頼らない。描き終えたら駆動を畳み、書き切りを待つ間に空回りしない。
    ///
    /// **畳むところで見ているのは、終わりが駆動の外から頼まれた順である** (メニューの「終了」など)。検査の
    /// ``SketchApplication/onRenderFinished`` は `terminate(_:)` を呼ばずに返事だけを控えるので、描き終えた後も
    /// 駆動は次の回を叩く。本番の駆動の中から `terminate(_:)` を呼ぶ順では、後始末の待ちが入れ子の run loop で
    /// 回っても発火中のタイマーは入れ子では再発火しない (CFRunLoop の振る舞いによる) ので、この回は来ない。
    ///
    /// [#3474]: https://github.com/mokume-metal/mokume/issues/3474
    @Test("書き出す経路は画面の駆動源に繋がず、画面のスリープも断らず、全速の駆動は描き終えたら畳む")
    func renderingIsDrivenWithoutTheScreen() async throws {
        try await withTemporaryDirectory("mokume-render-driver") { directory in
            let path = directory.appendingPathComponent("driver.mov").path
            let request = try #require(RenderRequest(frameRate: 30, frameCount: 3, destination: path))
            let ending = Ending()
            let application = try makeApplication(Sweep(), request, ending)
            #expect(!application.holdsDisplayAwake, "書き出すだけの実行が画面のスリープを断る")
            application.didFinishLaunching()
            #expect(!application.screenLink.isAttached, "書き出す経路が画面の駆動源に繋いだ")
            #expect(application.fullSpeedDriver.isAttached, "書き出す経路が全速の駆動に繋いでいない")

            fire(application, times: 3)
            #expect(ending.finishedCalls == 1)
            // 描き終えた後の最初の回で畳む (駆動の外から終わりを頼まれた順。上の説明)
            fire(application, times: 1)
            #expect(!application.fullSpeedDriver.isAttached, "描き終えた後も全速の駆動が回っている")
            try finishTerminating(application, ending)
            #expect(ending.exitStatus == nil)
        }
    }

    /// **作品の宣言 (ここでは 1 fps) にも画面のリフレッシュにも縛られない** ([#3474])。画面の駆動源で回して
    /// いた頃は、1 枚の速さの上限が宣言だったので、20 枚に 19 秒以上かかった。run loop の上で本番の駆動に
    /// 回させ、手で入口を叩いた書き出し (画面の駆動源が叩いていたのと同じ入口・同じ順) と、作品から見えた
    /// `frameCount`・`time`・`deltaTime`、読み戻した画素と時刻が一致することも見る — 同じ固定の時計なら同じ絵。
    ///
    /// [#3474]: https://github.com/mokume-metal/mokume/issues/3474
    @Test("宣言が 1 fps の作品も宣言に縛られずに書き出し、手で入口を叩いた書き出しと時刻・画素が一致する")
    func renderingRunsAtFullSpeedAndMatchesTheSteppedRender() async throws {
        try await withTemporaryDirectory("mokume-render-full-speed") { directory in
            let frames = 20
            let driven = directory.appendingPathComponent("driven.mov").path
            let stepped = directory.appendingPathComponent("stepped.mov").path

            let sketch = Sweep(declaredFrameRate: 1)
            let request = try #require(
                RenderRequest(frameRate: 30, frameCount: frames, destination: driven))
            let ending = Ending()
            let application = try makeApplication(sketch, request, ending)
            application.didFinishLaunching()
            // 宣言の 1 fps に縛られていれば 19 秒以上かかる。期限はその手前に置く
            runMainLoop(until: { ending.finishedCalls > 0 }, deadline: 15)
            try #require(
                ending.finishedCalls == 1,
                "宣言の 1 fps なら 19 秒かかる \(frames) 枚を、15 秒で描き終えていない (\(sketch.seen.count) 枚)")
            runMainLoop(until: { !application.fullSpeedDriver.isAttached }, deadline: 5)
            #expect(!application.fullSpeedDriver.isAttached, "描き終えた後も全速の駆動が回っている")
            try finishTerminating(application, ending)
            #expect(ending.exitStatus == nil, "揃ったのに 0 以外で終わった")

            let reference = Sweep(declaredFrameRate: 1)
            _ = try render(reference, frameRate: 30, frames: frames, to: stepped)

            #expect(sketch.seen.map(\.frame) == Array(1...frames), "枚数 + 1 枚目を描いた・欠けた")
            #expect(sketch.seen == reference.seen, "作品から見えた時刻が、手で入口を叩いた書き出しと違う")
            let a = try await decodeMovie(driven)
            let b = try await decodeMovie(stepped)
            #expect(a.frames.count == frames)
            #expect(a.times == b.times)
            #expect(a.frames == b.frames, "同じ固定の時計から違う絵が出た")
            // **動いていることも見る。** 全部同じ絵なら、一致は何も言っていない
            #expect(Set(a.frames).count == a.frames.count, "絵がフレームごとに変わっていない")
        }
    }

    /// **全速でも 1 枚ごとに run loop へ戻る** ([#3474])。終わりの頼みは駆動の回の頭でしか見ない
    /// (``SketchApplication/pollStopSignal()``) ので、run loop へ戻らない密なループで回すと、決めた枚数を
    /// 描き終えるまで止められない (Control + C が効かない)。
    ///
    /// 頼みは、起こした道具が居なくなったこと (Control + C と同じ 1 本に入る・#1427) で送る — 終わりの旗
    /// (`sketchStopRequested`) はプロセスに 1 つで、立てたまま run loop を回すと、その間に走るほかの検査が
    /// 拾いうる (``SignalState``)。
    ///
    /// [#3474]: https://github.com/mokume-metal/mokume/issues/3474
    @Test("全速で回している最中に終わりを頼まれたら、次の枚の前で止め、それまでの枚の入った開ける動画を残して 0 以外で終わる")
    func aStopWhileRunningAtFullSpeedIsTakenBetweenFrames() async throws {
        try await withTemporaryDirectory("mokume-render-full-speed-stop") { directory in
            let path = directory.appendingPathComponent("stopped.mov").path
            let frames = 900
            let sketch = Sweep()
            let request = try #require(
                RenderRequest(frameRate: 30, frameCount: frames, destination: path))
            let ending = Ending()
            let application = try makeApplication(sketch, request, ending)
            application.driverDeparted = { ending.toolGone }
            application.didFinishLaunching()
            runMainLoop(until: { sketch.seen.count >= 5 }, deadline: 30)
            try #require(sketch.seen.count >= 5, "期限までに 5 枚描いていない (\(sketch.seen.count) 枚)")

            ending.toolGone = true
            runMainLoop(until: { ending.stopCalls > 0 || ending.finishedCalls > 0 }, deadline: 30)
            #expect(ending.stopCalls == 1, "終わりの頼みを拾っていない")
            #expect(
                ending.finishedCalls == 0,
                "止める前に \(frames) 枚を描き終えた — 1 枚ごとに run loop へ戻っていない")
            let drawn = sketch.seen.count
            #expect(drawn < frames)
            try finishTerminating(application, ending)
            #expect(ending.exitStatus == 1, "揃っていないのに 0 で終わる")
            #expect(try await decodeMovie(path).times.count == drawn, "止めるまでに描いた枚が動画に揃っていない")
        }
    }

    // MARK: - 書けなかったら 0 以外 (完了条件 6)

    /// 読み取り専用のディレクトリ。撮る係が理由を名乗り (書き損じ)、締めくくりが 0 以外で終わる。
    @Test(
        "書き出し先に書けなければ、0 以外で終わる",
        arguments: ["motion.mov", "frame-###.png"])
    func anUnwritableDestinationEndsNonZero(name: String) async throws {
        try await withTemporaryDirectory("mokume-render-locked") { directory in
            let locked = directory.appendingPathComponent("locked", isDirectory: true)
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o555], ofItemAtPath: locked.path)
            defer {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o755], ofItemAtPath: locked.path)
            }
            let path = locked.appendingPathComponent(name).path

            let ending = try render(Sweep(), frameRate: 30, frames: 3, to: path)
            #expect(ending.finishedCalls == 1, "枚数は描いている")
            #expect(ending.exitStatus == 1, "書けなかったのに 0 で終わる")
            #expect(try FileManager.default.contentsOfDirectory(atPath: locked.path).isEmpty)
        }
    }

    /// **連番は描けなかった枚を黙って詰める** — 番号は書いた枚ごとに進むので、穴は名前に
    /// 残らない。動画のように落ちた数を名乗る係も居ないので、ここで数えないと 0 で終わる。
    @Test("描けなかったフレームがあれば、枚数は進めても揃わなかったと 0 以外で言う")
    func aFrameThatCouldNotBeDrawnEndsNonZero() async throws {
        try await withTemporaryDirectory("mokume-render-failed-frame") { directory in
            let pattern = directory.appendingPathComponent("frame-###.png").path
            let sketch = Sweep()
            sketch.failsAtFrame = 3
            let ending = try render(sketch, frameRate: 30, frames: 5, to: pattern)

            #expect(ending.finishedCalls == 1, "描けなかった枚も枚数に数える")
            #expect(ending.exitStatus == 1, "穴があるのに 0 で終わる")
            let written = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(written.count == 4)
        }
    }

    /// **GPU が打ち切ったフレームも、描けなかったフレームと同じく穴として数える** (#2743)。打ち切った
    /// フレームは出口へ配らないので、書き出しには入らない。描けなかった枚と同じく 0 以外で終わり、
    /// 欠けた枚数を名乗る — `renderFrame(to:)` が打ち切りで投げるのとも揃う。
    @Test("GPU が打ち切ったフレームがあれば、その枚を入れず、揃わなかったと 0 以外で言う")
    func aFrameWhoseWorkWasDroppedEndsNonZero() async throws {
        try await withTemporaryDirectory("mokume-render-dropped-frame") { directory in
            let pattern = directory.appendingPathComponent("frame-###.png").path
            let sketch = Sweep()
            sketch.dropsAtFrame = 3
            let ending = try render(sketch, frameRate: 30, frames: 5, to: pattern)

            #expect(ending.finishedCalls == 1)
            #expect(ending.exitStatus == 1, "打ち切りで欠けたのに 0 で終わる")
            let written = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(written.count == 4)
        }
    }

    // MARK: - 途中で止めても壊れない (完了条件 7)

    /// 道具からの `SIGTERM`・端末の Control + C は、どちらも旗を立てて終わりの経路へ入る
    /// (``StopSignals``)。その 1 本で撮る係が閉じるので、それまでの枚が入った開ける動画が残る。
    @Test("途中で終わりの合図を受けても、それまでの枚が入った開ける動画が残り、0 以外で終わる")
    func aStopMidwayLeavesAPlayableMovie() async throws {
        try await withTemporaryDirectory("mokume-render-stopped") { directory in
            let path = directory.appendingPathComponent("stopped.mov").path
            let sketch = Sweep()
            let request = try #require(
                RenderRequest(frameRate: 30, frameCount: 10, destination: path))
            let ending = Ending()
            let application = try makeApplication(sketch, request, ending)
            application.didFinishLaunching()
            fire(application, times: 4)

            // **旗は立てた区間の中で閉じる** (#1937)。下の `await` を跨いで残すと、その間に
            // 走るほかの検査が拾いうる
            do {
                let kept = SignalState.current()
                defer { kept.restore() }
                sketchStopRequested = 1
                fire(application, times: 3)
            }
            #expect(ending.stopCalls == 1)
            #expect(ending.finishedCalls == 0)
            #expect(sketch.seen.count == 4, "終わりに向かっている間にも描いた")
            try finishTerminating(application, ending)
            #expect(ending.exitStatus == 1, "揃っていないのに 0 で終わる")

            let movie = try await decodeMovie(path)
            #expect(movie.times.count == 4)
        }
    }

    /// **待てば永久に届かない。** 止まったスケッチは入力が来なければ動き直さず、書き出す経路には
    /// ウィンドウも入力も無い — 終わらせないと、道具は子を待ち続ける。
    @Test("作者が noLoop() で止めたら、そこで書き出しを終え、揃わなかったと 0 以外で言う")
    func aSketchThatStopsItsLoopEndsTheRender() async throws {
        try await withTemporaryDirectory("mokume-render-noloop") { directory in
            let path = directory.appendingPathComponent("noloop.mov").path
            let sketch = Sweep()
            sketch.stopsAtFrame = 3
            let ending = try render(sketch, frameRate: 30, frames: 10, to: path)

            #expect(ending.finishedCalls == 1)
            #expect(sketch.seen.count == 3)
            #expect(ending.exitStatus == 1)
            let movie = try await decodeMovie(path)
            #expect(movie.times.count == 3)
        }
    }

    /// **ウィンドウの無い書き出しでは `focused` は `true`** ([#3709](https://github.com/mokume-metal/mokume/issues/3709) の決定)。
    /// `if !focused { noLoop() }` を書いた作品も、決めた枚数をすべて書き出す。`windowTitle(_:)` は読むウィンドウが無いので
    /// 何もせず、止まらない。
    @Test("書き出しでは focused が true で、if !focused { noLoop() } と windowTitle を書いた作品も枚数ぶん書き出す")
    func renderingStaysFocused() async throws {
        try await withTemporaryDirectory("mokume-render-focused") { directory in
            let path = directory.appendingPathComponent("focused.mov").path
            let sketch = Sweep()
            sketch.stopsWhenUnfocused = true
            sketch.retitles = true
            let ending = try render(sketch, frameRate: 30, frames: 6, to: path)

            #expect(ending.finishedCalls == 1)
            #expect(ending.exitStatus == nil, "揃ったのに 0 以外で終わった")
            #expect(sketch.seen.map(\.frame) == Array(1...6))
            #expect(sketch.focusedSeen == Array(repeating: true, count: 6), "\(sketch.focusedSeen)")
            let movie = try await decodeMovie(path)
            #expect(movie.times.count == 6)
        }
    }

    /// **時刻だけを止めても、書き出しは枚数を数えて終わる** ([#1286])。止めた後の枚は、
    /// 止めた秒の同じ絵になる。
    ///
    /// [#1286]: https://github.com/mokume-metal/mokume/issues/1286
    @Test("書き出しの最中に pauseTime() で時刻を止めても、枚数と終わり方は変わらず、止めた後の枚は同じ時刻")
    func pausingTimeKeepsTheRenderCount() async throws {
        try await withTemporaryDirectory("mokume-render-pausetime") { directory in
            let path = directory.appendingPathComponent("pausetime.mov").path
            let sketch = Sweep()
            sketch.pausesTimeAtFrame = 3
            let ending = try render(sketch, frameRate: 30, frames: 6, to: path)

            #expect(ending.finishedCalls == 1)
            #expect(ending.exitStatus == nil, "揃ったのに 0 以外で終わった")
            #expect(sketch.seen.map(\.frame) == Array(1...6))
            let held = Float(2.0 / 30)
            #expect(sketch.seen.map(\.time) == [0, Float(1.0 / 30), held, held, held, held])
            #expect(sketch.seen.suffix(3).map(\.deltaTime) == [0, 0, 0])
            // 動画の並びの時刻は作品の time ではなく枚の位置から決まる
            let movie = try await decodeMovie(path)
            #expect(movie.times.count == 6)
            for (index, time) in movie.times.enumerated() {
                #expect(abs(time - Double(index) / 30) < 1e-4, "\(index) 枚目の時刻が \(time)")
            }
        }
    }

    @Test("書き出しの最中に jumpTime(_:) で後ろへ飛んでも、開ける動画が枚数ぶん残る")
    func jumpingBackKeepsTheMovieOrdered() async throws {
        try await withTemporaryDirectory("mokume-render-jumptime") { directory in
            let path = directory.appendingPathComponent("jumptime.mov").path
            let sketch = Sweep()
            sketch.jumpsTimeAt = (frame: 4, seconds: 0)
            let ending = try render(sketch, frameRate: 30, frames: 6, to: path)

            #expect(ending.exitStatus == nil, "揃ったのに 0 以外で終わった")
            #expect(sketch.seen.map(\.time)[4] == 0, "飛んだ先の秒で描いていない")
            let movie = try await decodeMovie(path)
            #expect(movie.times.count == 6)
            for (index, time) in movie.times.enumerated() {
                #expect(abs(time - Double(index) / 30) < 1e-4, "\(index) 枚目の時刻が \(time)")
            }
        }
    }

    // MARK: - 他の経路は変わらない (完了条件 8)

    /// 検査のプロセスには合図が渡っていないので、公開の入口はいつものウィンドウの経路を組む。
    @Test("書き出しの合図が無ければ、時計は実時間のままウィンドウの経路を組む")
    func withoutTheSignalTheWindowPathIsUnchanged() throws {
        try #require(
            ProcessInfo.processInfo.environment[StartupReads.render.key] == nil,
            "検査のプロセスに書き出しの合図が渡っている")
        let application = try SketchApplication(sketch: Sweep(), gpu: RenderDevice())
        defer { application.willTerminate() }
        #expect(application.clock == .wallClock)
        // ウィンドウの経路は、利用者の断片の保存を裏で組む (#2365)
        #expect(application.gpu.rebuildsShadersInBackground)
        #expect(application.activationPolicy == .regular)
        #expect(application.endsAfterLastWindowClosed)
        // 画面に出す経路は、画面のスリープを断る (#874)
        #expect(application.holdsDisplayAwake)
    }

    @Test("書き出しの頼みがあれば、時計はその刻みのフレーム番号になる")
    func theRequestSetsAFrameIndexClock() throws {
        let request = try #require(
            RenderRequest(frameRate: 24, frameCount: 2, destination: "/tmp/unused.mov"))
        let ending = Ending()
        let application = try makeApplication(Sweep(), request, ending)
        #expect(application.clock == .frameIndex(frameRate: 24))
        // 書き出しは、保存の次のフレームの頭でその場で組む (#2365)
        #expect(!application.gpu.rebuildsShadersInBackground)
        // 1 枚も描かずに畳む — 揃っていないので 0 以外になる (プロセスは終わらない)
        application.willTerminate()
        #expect(ending.exitStatus == 1)
    }
}

// MARK: - 共通の道具

/// 読み戻した動画。
private struct DecodedMovie {
    /// 各枚の画素 (符号化器が返す BGRA の並び、行の詰めものを除く)。
    let frames: [[UInt8]]
    /// 各枚の表示時刻 (秒)。
    let times: [Double]
    /// 動画の長さ (秒)。
    let duration: Double
}

/// 書き出した動画を読み戻す。**符号化を通った実物を見る。**
private func decodeMovie(_ path: String) async throws -> DecodedMovie {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let duration = try await asset.load(.duration)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(output)
    reader.startReading()

    var frames: [[UInt8]] = []
    var times: [Double] = []
    while let sample = output.copyNextSampleBuffer() {
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
        times.append(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)))
        frames.append(pixels(of: buffer))
    }
    return DecodedMovie(frames: frames, times: times, duration: CMTimeGetSeconds(duration))
}

/// 画素の並びを、行の詰めものを除いて取り出す。
private func pixels(of buffer: CVPixelBuffer) -> [UInt8] {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    var bytes: [UInt8] = []
    bytes.reserveCapacity(width * height * 4)
    for y in 0..<height {
        bytes.append(contentsOf: UnsafeBufferPointer(start: base + y * stride, count: width * 4))
    }
    return bytes
}

/// 検査のあいだだけ使う一時ディレクトリ。**引数つきの検査が並んで走っても重ならない名前にする。**
private func withTemporaryDirectory(
    _ name: String, _ body: (URL) async throws -> Void
) async throws {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(directory)
}
