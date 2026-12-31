// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import ImageIO
import MokumeDiagnostics
import MokumeTestSupport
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

    /// `let` の資源を、`init` で型の側の API から埋める部品 ([#4292])。
    ///
    /// [#4292]: https://github.com/mokume-metal/mokume/issues/4292
    struct Player: SketchPart {
        let sprite: Image
        let half: Float
        init(_ path: String) throws {
            sprite = try Self.loadImage(path)
            half = Self.width / 2
        }
    }

    /// `let` の資源と値を、`init` で型の側の API から埋めるスケッチ ([#4292])。
    ///
    /// [#4292]: https://github.com/mokume-metal/mokume/issues/4292
    final class HoldsByLet: Sketch {
        static var settings: SketchSettings { .size(800, 600) }
        nonisolated(unsafe) static var path = ""

        let picture: Image
        let half: Float
        let tall: Float
        let player: Player

        init() throws {
            picture = try Self.loadImage(Self.path)
            half = Self.width / 2
            tall = Self.height
            player = try Player(Self.path)
        }

        func draw() {
            background(0)
            image(picture, half, 0)
            image(player.sprite, player.half, 300)
        }
    }

    /// ``HoldsByLet`` と同じ絵を、`var` と `setup()` で描くスケッチ。`final` でない class でも組めることも見る。
    class HoldsByVar: Sketch {
        static var settings: SketchSettings { .size(800, 600) }
        var picture: Image!
        required init() {}
        func setup() throws { picture = try loadImage(HoldsByLet.path) }
        func draw() {
            background(0)
            image(picture, 400, 0)
            image(picture, 400, 300)
        }
    }

    /// `final` でない class の `init` で `let` を埋めるスケッチ。
    class OpenHolds: Sketch {
        static var settings: SketchSettings { .size(64, 32) }
        let half: Float
        let graphics: Canvas
        required init() throws {
            half = Self.width / 2
            graphics = try Self.createGraphics(Int(Self.width) / 4, 8)
        }
        func draw() {}
    }

    /// 型の側の API を全部、既定でない引数も付けて呼ぶスケッチ。
    final class MakesEverything: Sketch {
        static var settings: SketchSettings { .size(64, 64) }
        nonisolated(unsafe) static var directory = URL(fileURLWithPath: "/")
        static func file(_ name: String) -> String { directory.appendingPathComponent(name).path }

        let named: Image
        let blank: Image
        let shape: Shape
        let raw: Model
        let fitted: Model
        let paint: Shader
        let paintFile: Shader
        let effect: EffectShader
        let effectFile: EffectShader
        let numbers: Numbers
        let step: Computation
        let stepFile: Computation
        let particles: Particles
        let strings: [String]
        let bytes: [UInt8]
        let table: Table
        let object: JSONObject
        let array: JSONArray
        let xml: XML

        init() throws {
            named = try Self.loadImage(Self.file("picture"), extension: "png")
            blank = try Self.createImage(3, 5)
            shape = try Self.loadShape(Self.file("dot.svg"))
            raw = try Self.loadModel(Self.file("wide.obj"), normalize: false)
            fitted = try Self.loadModel(Self.file("wide.obj"))
            numbers = try Self.makeNumbers(count: 7)
            paint = try Self.createShader(
                InitInRunTests.paint, name: "tint", values: ["amount": .number(1)],
                surfaces: ["tone": .image(blank)], numbers: ["gain": numbers])
            paintFile = try Self.loadShader(
                Self.file("paint.metal"), values: ["amount": .number(1)], surfaces: ["tone": .image(blank)],
                numbers: ["gain": numbers])
            effect = try Self.makeEffect(InitInRunTests.effect, name: "wash", values: ["amount": .number(1)])
            effectFile = try Self.loadEffect(Self.file("effect.metal"), values: ["amount": .number(1)])
            step = try Self.makeComputation(InitInRunTests.step, name: "add", values: ["amount": .number(1)])
            stepFile = try Self.loadComputation(Self.file("step.metal"), values: ["amount": .number(1)])
            particles = try Self.makeParticles(count: 9)
            strings = try Self.loadStrings(Self.file("table.csv"))
            bytes = try Self.loadBytes(Self.file("table.csv"))
            table = try Self.loadTable(Self.file("table.csv"), header: true)
            object = try Self.loadJSONObject(Self.file("object.json"))
            array = try Self.loadJSONArray(Self.file("array.json"))
            xml = try Self.loadXML(Self.file("tree.xml"))
        }
        func draw() {}
    }

    /// `init` で、型の側の読み込みの失敗を投げるスケッチ。
    final class ThrowsOnType: Sketch {
        static var settings: SketchSettings { .size(32, 32) }
        let picture: Image
        init() throws { picture = try Self.loadImage("assets/does-not-exist.png") }
        func draw() {}
    }

    /// `setup()` で、同じ読み込みの失敗を投げるスケッチ。
    final class ThrowsInSetup: Sketch {
        static var settings: SketchSettings { .size(32, 32) }
        var picture: Image!
        init() {}
        func setup() throws { picture = try loadImage("assets/does-not-exist.png") }
        func draw() {}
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

    // 値・面・数の並びを名前で読む本体。渡し漏れれば、その名前が見つからずに組めない。
    static let paint = """
        float4 paint(Fragment in, Values values, Surfaces surfaces, Numbers numbers) {
            return float4(values.amount, numbers.gain[0], mokume_sample(surfaces.tone, in.place).g, 1.0);
        }
        """
    static let effect = "float4 effect(Pixel in, Values values) { return in.color * values.amount; }"
    static let step = """
        kernel void add(device float *out [[buffer(0)]], constant Values &values [[buffer(MOKUME_VALUES)]],
                        uint id [[thread_position_in_grid]]) { out[id] = values.amount; }
        """

    /// 検査が読むファイルを置いた、使い捨ての場所。
    private func assets() throws -> URL {
        let directory = TestScratch.path("mokume-init-on-type", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let texts = [
            "dot.svg": #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><circle cx="5" cy="5" r="4"/></svg>"#,
            "wide.obj": "v 0 0 0\nv 4 0 0\nv 0 2 0\nf 1 2 3\n",
            "paint.metal": Self.paint, "effect.metal": Self.effect,
            "step.metal": Self.step.replacingOccurrences(of: "void add(", with: "void step("),
            "table.csv": "x,y\n1,2\n", "object.json": #"{"a": 1}"#, "array.json": "[1, 2]", "tree.xml": "<a><b/></a>",
        ]
        for (name, text) in texts { try Data(text.utf8).write(to: directory.appendingPathComponent(name)) }
        // 40×20 の、左が赤・右が緑の絵。左右と上下の向きの違いも絵に出る
        let (width, height) = (40, 20)
        var bytes = [UInt8]()
        for y in 0..<height { for x in 0..<width { bytes += [x < 20 ? 255 : 0, x < 20 ? 0 : 255, UInt8(y * 10), 255] } }
        let context = try #require(
            CGContext(
                data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let picture = try #require(context.makeImage())
        for name in ["picture", "picture.png"] {
            let destination = try #require(
                CGImageDestinationCreateWithURL(
                    directory.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, picture, nil)
            #expect(CGImageDestinationFinalize(destination))
        }
        return directory
    }

    // MARK: - 型の側の API で let を埋める (#4292)

    @Test("init で Self.loadImage・Self.width から let を埋め、var と setup() で書いたスケッチと同じ絵を描く (部品も)")
    func constantsAreFilledFromTheType() throws {
        let directory = try assets()
        defer { try? FileManager.default.removeItem(at: directory) }
        HoldsByLet.path = directory.appendingPathComponent("picture.png").path
        try Diagnostics.$digest.withValue(WarningDigest()) {
            let runtime = try SketchRuntime(sketchType: HoldsByLet.self, making: { try HoldsByLet() }, gpu: RenderDevice())
            let sketch = try #require(runtime.sketch as? HoldsByLet, "\(String(describing: runtime.setupFailure))")
            #expect(sketch.half == 400)
            #expect(sketch.tall == 600)
            #expect(sketch.player.half == 400)
            #expect(sketch.picture.width == 40 && sketch.picture.height == 20)
            #expect(failure(of: runtime) == nil)
            let said = Diagnostics.takeUnreported()
            #expect(said.isEmpty, "init の中の呼び出しを、走っていない場所の呼び出しとして警告した: \(said)")

            let reference = try SketchRuntime(sketchType: HoldsByVar.self, making: { HoldsByVar() }, gpu: RenderDevice())
            #expect(failure(of: reference) == nil)
            let pixels = try runtime.target.readPixels()
            let expected = try reference.target.readPixels()
            #expect(pixels.components == expected.components, "var と setup() で書いた絵と違う")
            // 空振りしていないこと: 絵の左上は赤く、何も描いていない左の端は黒い
            #expect(pixels[405, 5].premultipliedRed > 0.5, "絵が描かれていない: \(pixels[405, 5])")
            #expect(pixels[405, 305].premultipliedRed > 0.5, "部品の絵が描かれていない: \(pixels[405, 305])")
            #expect(pixels[5, 5].premultipliedRed == 0)
        }
    }

    @Test("final でない class の init でも、型の側の API から let を埋められる")
    func anOpenClassFillsItsConstants() throws {
        let runtime = try SketchRuntime(sketchType: OpenHolds.self, making: { try OpenHolds() }, gpu: RenderDevice())
        let sketch = try #require(runtime.sketch as? OpenHolds, "\(String(describing: runtime.setupFailure))")
        #expect(sketch.half == 32)
        #expect(sketch.graphics.width == 16)
    }

    @Test("型の側の作る・読む API は、どれも init の中で働き、渡した引数が届く")
    func everyTypeSideCallWorksInTheInit() throws {
        let directory = try assets()
        defer { try? FileManager.default.removeItem(at: directory) }
        MakesEverything.directory = directory
        let runtime = try SketchRuntime(
            sketchType: MakesEverything.self, making: { try MakesEverything() }, gpu: RenderDevice())
        let sketch = try #require(runtime.sketch as? MakesEverything, "\(String(describing: runtime.setupFailure))")
        #expect(sketch.named.width == 40 && sketch.named.height == 20)
        #expect(sketch.blank.width == 3 && sketch.blank.height == 5)
        #expect(!sketch.shape.isEmpty)
        #expect(sketch.raw.size.x == 4, "normalize: false が届いていない: \(sketch.raw.size)")
        #expect(sketch.fitted.size.x != 4, "normalize の既定値が違う: \(sketch.fitted.size)")
        #expect(sketch.numbers.count == 7)
        #expect(sketch.particles.capacity == 9)
        for failure in [
            sketch.paint.failure, sketch.paintFile.failure, sketch.effect.failure, sketch.effectFile.failure,
            sketch.step.failure, sketch.stepFile.failure,
        ] { #expect(failure == nil) }
        #expect(sketch.effect.name == "wash")
        #expect(sketch.step.name == "add")
        #expect(sketch.strings == ["x,y", "1,2"])
        #expect(sketch.bytes == Array("x,y\n1,2\n".utf8))
        #expect(sketch.table.columnTitles.joined(separator: ",") == "x,y", "header: true が届いていない")
        #expect(sketch.table.rowCount == 1)
        #expect(sketch.object.getInt("a") == 1)
        #expect(sketch.array.count == 2)
        #expect(sketch.xml.getName() == "a")
    }

    @Test("Self.loadImage の失敗は、setup() の loadImage と同じ全文で止まり、名乗りだけが init になる")
    func aFailureOnTheTypeSideReadsLikeSetup() throws {
        let onType = try SketchRuntime(sketchType: ThrowsOnType.self, making: { try ThrowsOnType() }, gpu: RenderDevice())
        let inSetup = try SketchRuntime(sketchType: ThrowsInSetup.self, making: { ThrowsInSetup() }, gpu: RenderDevice())
        let first = try #require(failure(of: onType), "init が投げたのに、フレームが進んだ")
        let second = try #require(failure(of: inSetup), "setup() が投げたのに、フレームが進んだ")
        #expect("\(first)".contains("does-not-exist.png"), "\(first)")
        #expect("\(first)" == "\(second)".replacingOccurrences(of: "setup() threw", with: "init() threw"))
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
