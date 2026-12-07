// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeDiagnostics
import Testing

@testable import MokumeCore
@testable import MokumeMac

/// スケッチの実体はランタイムの文脈の中で作る ([#4183]・ADR-0051 決定 2)。
///
/// 約束は 3 つ。**`init` と、プロパティの初期値で作る部品の `init` の中で、`width`・`height` は設定の大きさを返し、資源の API
/// は `setup()` の中と同じに働く** / **`init` が投げたら、`setup()` が投げたときと同じ形の文面で止まり、`setup()` も `draw()` も
/// 呼ばない** / **呼ぶ順は `init` → `setup()` → `draw()`**。経路はランタイムを直に組む口・ウィンドウの経路・``Sketch/main()``
/// の組み立て (`SketchView` は `SketchViewTests`、ウィンドウなしの実行は `MokumeHostTests` が見る)。
///
/// [#4183]: https://github.com/mokume-metal/mokume/issues/4183
@Suite(
    "init はランタイムの文脈の中で走る", .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
@MainActor
struct InitInRunTests {
    /// プロパティの初期値で作る部品。`init` の中で幅を読む。
    ///
    /// 語彙は `self` のメンバなので、格納するプロパティを全部埋めた後でしか呼べない (Swift の初期化の規則)。初期値を
    /// 持たせて、`init` の後半で代入する。
    struct HalfWidth: SketchPart {
        private(set) var value: Float = 0
        init() { value = width / 2 }
    }

    /// `init` の中で大きさを読み、描き場所を作り、呼ばれた順を控えるスケッチ。
    final class ReadsSize: Sketch {
        static var settings: SketchSettings { .size(800, 600) }
        /// 最後に作られた実体。``Sketch/main()`` の組み立ては実体を返さないので、ここから読む。
        nonisolated(unsafe) static var latest: ReadsSize?

        let part = HalfWidth()
        private(set) var half: Float = 0
        private(set) var seenHeight: Float = 0
        private(set) var graphicsWidth: Float = 0
        private(set) var order: [String] = []

        init() throws {
            half = width / 2
            seenHeight = height
            graphicsWidth = try createGraphics(8, 8).width
            order.append("init")
            Self.latest = self
        }

        func setup() { order.append("setup") }

        func draw() {
            if order.last != "draw" { order.append("draw") }
        }
    }

    /// `init` で読み込みの失敗を投げるスケッチ。`setup()`・`draw()` が呼ばれた回数を型に控える。
    final class ThrowsInInit: Sketch {
        static var settings: SketchSettings { .size(32, 32) }
        /// 投げる前に、読み込みの失敗そのものから取った文面。運ばれた文面と突き合わせる。
        nonisolated(unsafe) static var original: String?
        nonisolated(unsafe) static var setups = 0
        nonisolated(unsafe) static var draws = 0

        static func reset() {
            original = nil
            setups = 0
            draws = 0
        }

        init() throws {
            do {
                _ = try loadImage("assets/does-not-exist.png")
            } catch {
                Self.original = "\(error)"
                throw error
            }
        }

        func setup() { Self.setups += 1 }
        func draw() { Self.draws += 1 }
    }

    /// 1 枚進めて、投げた失敗を返す。
    private func failure(of runtime: SketchRuntime) -> RenderFailure? {
        do {
            try runtime.advance()
            return nil
        } catch {
            return error
        }
    }

    // MARK: - init の中で働く

    @Test("init とプロパティの初期値の部品で、width は 800・height は 600 になり、描き場所を作れ、警告は出ない")
    func theInitReadsTheSettingsSize() throws {
        try Diagnostics.$digest.withValue(WarningDigest()) {
            let runtime = try SketchRuntime(
                sketchType: ReadsSize.self, making: { try ReadsSize() }, gpu: RenderDevice())
            let sketch = try #require(runtime.sketch as? ReadsSize, "実体が作られていない: \(runtime.sketch)")
            #expect(sketch.half == 400, "init の中の width が設定の大きさでない: \(sketch.half)")
            #expect(sketch.seenHeight == 600)
            #expect(sketch.part.value == 400, "プロパティの初期値の部品の width が設定の大きさでない: \(sketch.part.value)")
            #expect(sketch.graphicsWidth == 8, "init の中で描き場所を作れていない")
            #expect(runtime.setupFailure == nil)
            let said = Diagnostics.takeUnreported()
            #expect(said.isEmpty, "init の中の読み取りを、走っていない場所の呼び出しとして警告した: \(said)")
        }
    }

    @Test("呼ぶ順は init → setup() → draw()")
    func theOrderIsInitSetupDraw() throws {
        let runtime = try SketchRuntime(
            sketchType: ReadsSize.self, making: { try ReadsSize() }, gpu: RenderDevice())
        try runtime.advance()
        try runtime.advance()
        let sketch = try #require(runtime.sketch as? ReadsSize)
        #expect(sketch.order == ["init", "setup", "draw"], "\(sketch.order)")
    }

    @Test("対照: 実行の外で作った実体の init は、いまどおり走っていない時点で走り、資源の API は投げる")
    func anInstanceMadeOutsideARunStillCannotMakeResources() {
        #expect(throws: RenderFailure.self) { try ReadsSize() }
    }

    // MARK: - init が投げたら

    @Test("init が loadImage の失敗を投げたら、setup() も draw() も呼ばずに止まり、失敗の全文を運ぶ")
    func aThrowingInitStopsTheSketch() throws {
        ThrowsInInit.reset()
        let runtime = try SketchRuntime(
            sketchType: ThrowsInInit.self, making: { try ThrowsInInit() }, gpu: RenderDevice())
        let first = try #require(failure(of: runtime), "init が投げたのに、フレームが進んだ")
        let original = try #require(ThrowsInInit.original, "loadImage が失敗していない")
        // 実行の外なら「走っていない」の失敗になる。読み込みまで進んだことを、ファイルの名で見る
        #expect(original.contains("does-not-exist.png"), "loadImage が実行の中で走っていない: \(original)")
        #expect(first == .initFailed(reason: original), "投げた失敗の全文が運ばれていない: \(first)")
        #expect(ThrowsInInit.setups == 0, "init が投げたのに setup() を呼んだ")
        #expect(ThrowsInInit.draws == 0, "draw() が呼ばれた")
        #expect(runtime.frameCount == 0, "時計が進んだ")
        #expect(runtime.sketch is UnmadeSketch)

        // 呼び直しても同じ失敗が返る
        #expect(failure(of: runtime) == first)
        #expect(ThrowsInInit.draws == 0)
    }

    @Test("init の失敗の文面は、setup() の失敗と同じ形で、名乗りだけが違う")
    func theInitFailureTextHasTheSetupShape() {
        let reason = "could not read assets/cat.png\ncheck the path"
        let initFailure = RenderFailure.initFailed(reason: reason)
        let setupFailure = RenderFailure.setupFailed(reason: reason)
        #expect(initFailure.headline == "init() threw, so the sketch did not start: could not read assets/cat.png")
        #expect(
            "\(initFailure)" == "\(setupFailure)".replacingOccurrences(of: "setup()", with: "init()"),
            "文面の形が setup() の失敗と違う: \(initFailure)")
        #expect(startupFailureText(initFailure).contains("check the path"), "全文は起動の失敗の文面に残る")
        #expect(initFailure.isStartFailure && setupFailure.isStartFailure)
    }

    @Test("名乗りのメニューが進めた回に init の失敗を見つけたら、捨てずにウィンドウの経路へ知らせる")
    func presenceReportsTheInitFailure() throws {
        ThrowsInInit.reset()
        let runtime = try SketchRuntime(
            sketchType: ThrowsInInit.self, making: { try ThrowsInInit() }, gpu: RenderDevice(),
            clock: nil, now: { 100 })
        var told: [RenderFailure] = []
        runtime.setupFailureHandler = { told.append($0) }
        runtime.advanceForPresence()
        #expect(told.count == 1, "\(told)")
        #expect(told.first?.isStartFailure == true)
    }

    // MARK: - ウィンドウの経路と main()

    @Test("ウィンドウの経路は、init が投げたら、setup() の失敗と同じく 1 を終了コードに終わる")
    func theApplicationStopsWithStatusOne() throws {
        ThrowsInInit.reset()
        let application = try SketchApplication(
            sketchType: ThrowsInInit.self, making: { try ThrowsInInit() }, gpu: RenderDevice())
        var statuses: [Int32] = []
        var notes: [String] = []
        application.exitProcess = { statuses.append($0) }
        application.noteStartFailure = { notes.append($0) }
        application.didFinishLaunching()
        defer { application.willTerminate() }
        defer { application.closeTestWindow() }
        for _ in 0..<3 { application.displayLinkFired() }
        #expect(statuses == [1], "終了コードが 1 を 1 度だけ渡していない: \(statuses)")
        #expect(notes.count == 1 && notes.first?.hasPrefix("init() threw") == true, "見張りへ渡した理由: \(notes)")
        #expect(ThrowsInInit.setups == 0 && ThrowsInInit.draws == 0)
    }

    @Test("Sketch.main() の組み立ては、実体をランタイムの文脈の中で作る")
    func mainMakesTheSketchInsideTheRun() throws {
        ReadsSize.latest = nil
        _ = try ReadsSize.makeApplication()
        let sketch = try #require(ReadsSize.latest, "実体が作られていない")
        #expect(sketch.half == 400, "init の中の width が設定の大きさでない: \(sketch.half)")
        #expect(sketch.part.value == 400)
    }
}
