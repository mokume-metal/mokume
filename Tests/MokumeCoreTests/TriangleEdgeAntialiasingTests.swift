// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore

/// 三角形の経路の縁の AA ([#2427]・ADR-0039 決定 3)。GPU を要する。
///
/// 三角形の経路 (`triangle`・`beginShape`・絵を貼った `rect`・SVG の `path`・立体) を含む描き切りは、4x の
/// memoryless の面に描いて描く先へ resolve する。縁の画素は、下地と塗りの間の値になる。数式の図形
/// (`circle`・`rect`・線) だけの描き切りは今までどおり 1 標本で描き、4x の面を作らない。
///
/// [#2427]: https://github.com/mokume-metal/mokume/issues/2427
@Suite(
    "三角形の経路の縁の AA",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct TriangleEdgeAntialiasingTests {
    /// 黒地に描いて、出力段を通した画素を返す。
    private func picture(
        width: Int, height: Int, _ body: (Canvas) throws -> Void
    ) throws -> (image: DisplayImage, canvas: Canvas) {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: width, height: height)
        var failure: (any Error)?
        try canvas.draw {
            do { try body(canvas) } catch { failure = error }
        }
        if let failure { throw failure }
        return (try canvas.target.encodeForDisplay(), canvas)
    }

    /// 間の値か (下地にも塗りにも丸まっていない)。
    private func isBetween(_ value: UInt8, _ low: UInt8, _ high: UInt8) -> Bool {
        value > low + 4 && value < high - 4
    }

    /// 完了条件 1。左の辺は y = 200.5 で x = 429.75 を通るので、画素 (429, 200) は中心が辺の外でも、
    /// 4 つの標本のうち辺の内に入るものがある。変更前は中心だけで決まり、下地の 20 のままだった。
    @Test("triangle の斜めの辺の画素は、下地と塗りの間の値になる。辺から離れた内と外は変わらない")
    func slantedEdgeIsBetween() throws {
        let (image, _) = try picture(width: 640, height: 360) { canvas in
            canvas.background(20)
            canvas.noStroke()
            canvas.fill(240)
            canvas.triangle(380, 300, 480, 100, 580, 300)
        }
        let edge = image[429, 200].red
        #expect(isBetween(edge, 20, 240), "辺の上の画素が \(edge) で、下地か塗りに丸まっている")
        #expect(image[480, 250].red == 240, "辺から離れた内側が塗りの 240 でない")
        #expect(image[400, 150].red == 20, "辺から離れた外側が下地の 20 でない")
    }

    /// 完了条件 2。絵を貼った `rect` は三角形の経路へ移る。半画素の位置に置いた縁は、数式の図形の `rect` の
    /// 縁と同じく間の値になる (4 つの標本のうち 2 つ・被覆 0.5 で、数式の図形の被覆と一致する)。
    @Test("絵を貼った rect の縁は、数式の図形の rect の縁と同じく間の値になる")
    func texturedRectEdgeMatchesFormEdge() throws {
        let (image, _) = try picture(width: 128, height: 64) { canvas in
            let white = try canvas.createImage(2, 2)
            for y in 0..<2 {
                for x in 0..<2 { white.set(x, y, .linear(red: 1, green: 1, blue: 1)) }
            }
            canvas.background(20)
            canvas.noStroke()
            canvas.fill(240)
            canvas.rect(10.5, 10, 30, 40)
            canvas.texture(white)
            canvas.rect(70.5, 10, 30, 40)
        }
        let form = image[10, 30].red
        let textured = image[70, 30].red
        #expect(isBetween(form, 20, 240), "数式の図形の rect の縁が \(form)")
        #expect(isBetween(textured, 20, 240), "絵を貼った rect の縁が \(textured) で、下地か塗りに丸まっている")
        #expect(abs(Int(form) - Int(textured)) <= 2, "縁の値が経路で割れる: 数式の図形 \(form)・絵を貼った \(textured)")
    }

    /// 完了条件 2。SVG の `path` は `beginShape` で描かれる。斜めの辺の画素は、同じ SVG の `circle` の縁と同じく
    /// 間の値になる。
    @Test("SVG の path の斜めの辺は、同じ SVG の circle の縁と同じく間の値になる")
    func svgPathEdgeIsBetween() throws {
        let svg = """
            <svg xmlns='http://www.w3.org/2000/svg' width='128' height='64'>
            <path d='M10 60 L40 4 L70 60 Z' fill='white'/>
            <circle cx='100.5' cy='32' r='20' fill='white'/>
            </svg>
            """
        let (image, _) = try picture(width: 128, height: 64) { canvas in
            let drawing = try SVGFile.parse(svg, path: "edge.svg")
            let shape = canvas.shape(of: drawing, readFrom: "edge.svg")
            canvas.background(0)
            canvas.shape(shape)
        }
        // 左の辺は (10, 60)〜(40, 4)。y = 32.5 で x = 10 + 30 × 27.5 / 56 ≈ 24.73
        let path = (0..<128).map { image[$0, 32].red }
        let pathEdge = path[18...30].filter { $0 > 0 && $0 < 255 }
        #expect(!pathEdge.isEmpty, "path の左の辺に間の値の画素が無い: \(Array(path[18...30]))")
        // 円の左の縁は x = 80.5 (画素の中心を通る)
        let circleEdge = path[76...84].filter { $0 > 0 && $0 < 255 }
        #expect(!circleEdge.isEmpty, "circle の左の縁に間の値の画素が無い: \(Array(path[76...84]))")
    }

    /// 切り抜かれるのは数式の図形 (`rect`) なので、縁を滑らかにするのは型板の標本だけである。
    @Test("clip { } の円の縁は間の値になり、縁から離れた内と外は変わらない")
    func shapeClipEdgeIsBetween() throws {
        let (image, _) = try picture(width: 160, height: 120) { canvas in
            canvas.background(20)
            canvas.noStroke()
            canvas.fill(240)
            canvas.clip { canvas.circle(80, 60, 90) }
            canvas.rect(0, 0, 160, 120)
        }
        let edge = image[51, 25].red
        #expect(isBetween(edge, 20, 240), "切り抜きの縁の画素が \(edge)")
        #expect(image[80, 60].red == 240, "切り抜きの内側が塗りの 240 でない")
        #expect(image[20, 20].red == 20, "切り抜きの外側が下地の 20 でない")
    }

    /// 完了条件 4。数式の図形だけの描き切りは 4x の面を作らず、パスも 1 標本で組む。三角形を 1 つ足した
    /// フレームから 4x で描く。
    @Test("数式の図形だけの描き切りは 4x の面を作らず、三角形を含む描き切りだけが 4x で描く")
    func multisamplesOnlyWithTriangles() throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 64, height: 64)
        try canvas.draw {
            canvas.background(0)
            canvas.circle(20, 20, 16)
            canvas.rect(30, 30, 20, 10)
            canvas.stroke(255)
            canvas.line(4, 60, 60, 4)
        }
        #expect(canvas.target.multisampleSurfacesMade == 0, "数式の図形だけのフレームが 4x の面を作った")
        #expect(canvas.target.multisampledPassesMade == 0, "数式の図形だけのフレームが 4x のパスを組んだ")

        try canvas.draw {
            canvas.background(0)
            canvas.circle(20, 20, 16)
            canvas.triangle(10, 60, 30, 40, 50, 60)
        }
        #expect(canvas.target.multisampleSurfacesMade == 1)
        #expect(canvas.target.multisampledPassesMade == 1, "三角形を含むフレームが 4x で描いていない")

        try canvas.draw {
            canvas.background(0)
            canvas.circle(20, 20, 16)
        }
        #expect(canvas.target.multisampleSurfacesMade == 1, "4x の面を作り直した")
        #expect(canvas.target.multisampledPassesMade == 1, "数式の図形だけのフレームが 4x のパスを組んだ")
    }

    /// 描き足す (塗り直さない) 4x の描き切りは、前の絵を全標本へ描き戻してから描く。縁の無い所の前の絵は
    /// 1 ビットも動かない。
    @Test("塗り直さずに描き足す 4x の描き切りは、前の絵を変えずに残す")
    func drawingOnKeepsThePicture() throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 64, height: 64)
        try canvas.draw {
            canvas.background(30)
            canvas.noStroke()
            canvas.fill(200, 0, 0)
            canvas.circle(20, 20, 24)
        }
        let before = try canvas.target.encodeForDisplay()
        try canvas.draw {
            canvas.noStroke()
            canvas.fill(0, 0, 255)
            canvas.triangle(40, 60, 50, 40, 60, 60)
        }
        let after = try canvas.target.encodeForDisplay()
        #expect(canvas.drawBacksEncoded == 1, "描き足す 4x の描き切りが前の絵を描き戻していない")
        var moved = 0
        for y in 0..<64 {
            for x in 0..<36 where before[x, y] != after[x, y] { moved += 1 }
        }
        #expect(moved == 0, "三角形から離れた前の絵が \(moved) 画素動いた")
        #expect(after[50, 55].blue > 200, "描き足した三角形が無い")
    }

    /// 描く先への resolve は、数でない値を 0 にする。描き切りの全画素を通るので、三角形から離れた画素でも 0 になる
    /// (公開の説明 `set(_:_:_:)`)。無限の値と有限の値は変わらない。
    @Test("set で書いた数でない成分は、三角形の無いフレームではそのまま残り、三角形のあるフレームでは 0 になる")
    func notANumberBecomesZeroWithTriangles() throws {
        for (name, hasTriangle) in [("円だけ", false), ("離れた所に三角形", true)] {
            let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 64, height: 64)
            try canvas.draw {
                canvas.background(0)
                canvas.set(4, 4, Color(premultipliedRed: .nan, green: 0.25, blue: .infinity, alpha: 1))
                if hasTriangle { canvas.triangle(40, 60, 50, 40, 60, 60) } else { canvas.circle(50, 50, 16) }
            }
            #expect((canvas.target.multisampledPassesMade > 0) == hasTriangle, "\(name): 4x で描いたかが前提と違う")
            let written = try canvas.target.readPixels()[4, 4]
            #expect(hasTriangle ? written.premultipliedRed == 0 : written.premultipliedRed.isNaN, "\(name): 数でない成分")
            #expect(written.premultipliedGreen == 0.25, "\(name): 有限の成分")
            #expect(written.premultipliedBlue == .infinity, "\(name): 無限の成分")
            #expect(written.alpha == 1, "\(name): 不透明度")
        }
    }

    // MARK: - 分けて描き切る

    /// 斜めの辺を共有する 2 つの三角形の間に挟む、描き切りの区切り方。
    enum Cut: String, CaseIterable, Sendable {
        /// 画素を読む。
        case get
        /// 離れた画素へ書く。書いた画素は、次の描き切りの頭で書き戻す。
        case set
        /// 離れた画素へ書いて書き出す。書き戻すのは描き切りではなく出力段である。
        case setAndExport
        /// 数式の図形だけを描き切る。
        case formOnly
        /// 写した絵を挟まず、2 回続けて読む。
        case getTwice
    }

    /// 三角形を置く時点。
    enum Moment: CaseIterable, Sendable {
        /// 1 つのフレームの中。
        case frame
        /// 止まっている間。2 枚目のフレームが塗り直さずに続ける。
        case stopped
        /// 効果を通したフレームの後の、止まっている間。効果を通す前の絵の控えへも同じ列で描く。
        case stoppedAfterEffects
    }

    /// 分けて描き切っても、縁の標本ごとの色は次の描き切りへ渡る (ADR-0039 決定 3)。2 つの三角形は斜めの辺を
    /// 共有するので、分けずに描けば共有する辺は塗りの色になる。標本ごとの色を平均した 1 値で引き継ぐと、そこに
    /// 下地の透けた継ぎ目が出る。
    @Test("斜めの辺を共有する三角形の間で描き切っても、分けずに描いた絵と一致する", arguments: Cut.allCases, Moment.allCases)
    func splitFlushKeepsTheSamples(_ cut: Cut, _ moment: Moment) throws {
        let written = Color.linear(red: 0, green: 1, blue: 0)
        func draw(cutting: Bool) throws -> PixelBuffer {
            let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 96, height: 96)
            var failure: (any Error)?
            func place() {
                canvas.noStroke()
                canvas.fill(255)
                canvas.triangle(10, 80, 13, 11, 71, 80)
                if cut == .formOnly { canvas.circle(85, 85, 9) }
                if cutting {
                    switch cut {
                    case .get, .formOnly: _ = canvas.get(0, 0)
                    case .getTwice:
                        _ = canvas.get(0, 0)
                        _ = canvas.get(1, 1)
                    case .set: canvas.set(90, 4, written)
                    case .setAndExport:
                        canvas.set(90, 4, written)
                        do { _ = try canvas.target.encodeForDisplay() } catch { failure = error }
                    }
                }
                canvas.triangle(13, 11, 71, 80, 74, 13)
            }
            switch moment {
            case .frame:
                try canvas.draw {
                    canvas.background(0)
                    place()
                }
            case .stopped, .stoppedAfterEffects:
                // 効果を通す前と後で下地の値が違うように、黒でない下地を塗る
                try canvas.draw {
                    canvas.background(120)
                    if moment == .stoppedAfterEffects { canvas.effects([.vignette(amount: 0.6)]) }
                }
                canvas.carriesOver = true
                place()
                if cutting { _ = canvas.get(0, 0) }
                canvas.carriesOver = false
                try canvas.draw { canvas.triangle(10, 80, 71, 80, 40, 94) }
            }
            if let failure { throw failure }
            return try canvas.target.readPixels()
        }
        let whole = try draw(cutting: false)
        let split = try draw(cutting: true)
        // 検査の前提: 共有する辺は、分けずに描けば塗りの色で埋まる
        try #require(whole[42, 45].premultipliedRed == 1, "共有する辺が塗りの色でない: \(whole[42, 45])")
        var differing: [(x: Int, y: Int)] = []
        for y in 0..<96 {
            for x in 0..<96 where whole[x, y] != split[x, y] { differing.append((x, y)) }
        }
        if cut == .set || cut == .setAndExport {
            #expect(split[90, 4] == written, "書いた画素が \(split[90, 4])")
            differing.removeAll { $0 == (90, 4) }
        }
        #expect(differing.isEmpty, "\(differing.count) 画素が違う (最初は \(differing.prefix(3)))")
    }

    /// 描く先の画素が座標の画素と違う面でも、縁は間の値になり、分けて描き切っても・描き足しても絵は変わらない。
    @Test(
        "細かさを変えた面でも、縁は滑らかで、分けて描き切っても描き足しても絵は変わらない",
        arguments: [(Float(0.5), Upscale.spatial, 1), (0.5, .temporal, 1), (1, .spatial, 2)])
    func scaledSurfacesKeepTheEdges(_ density: Float, _ upscale: Upscale, _ outputScale: Int) throws {
        func draw(cutting: Bool) throws -> (first: PixelBuffer, second: PixelBuffer) {
            let gpu = try RenderDevice()
            let output = try RenderTarget(gpu: gpu, width: 96 * outputScale, height: 96 * outputScale)
            let canvas = try Canvas(
                output: output, gpu: gpu, pixelDensity: density, upscale: upscale, outputScale: outputScale)
            try canvas.draw {
                canvas.background(0)
                canvas.noStroke()
                canvas.fill(255)
                canvas.triangle(10, 80, 13, 11, 71, 80)
                if cutting { _ = canvas.get(0, 0) }
                canvas.triangle(13, 11, 71, 80, 74, 13)
            }
            let first = try canvas.target.readPixels()
            #expect(canvas.target.width != 96, "描く先の細かさが座標と同じ")
            try canvas.draw { canvas.triangle(80, 90, 90, 90, 85, 84) }
            return (first, try canvas.target.readPixels())
        }
        let whole = try draw(cutting: false)
        let split = try draw(cutting: true)
        let (width, height) = (whole.first.width, whole.first.height)
        var (differing, between, moved) = (0, 0, 0)
        for y in 0..<height {
            for x in 0..<width {
                let value = whole.first[x, y]
                if value != split.first[x, y] || whole.second[x, y] != split.second[x, y] { differing += 1 }
                if value.premultipliedRed > 0.05, value.premultipliedRed < 0.95 { between += 1 }
                if x < width * 3 / 4, value != whole.second[x, y] { moved += 1 }
            }
        }
        #expect(differing == 0, "分けて描き切ると \(differing) 画素が違う")
        #expect(between > height / 4, "間の値の画素が \(between) しか無い")
        #expect(moved == 0, "描き足した三角形から離れた前の絵が \(moved) 画素動いた")
    }

    /// 描く先は 1 標本のままなので、出す側はどれも resolve した絵を受け取る。ウィンドウの大きさは途中で変わりうる。
    @Test("ウィンドウの大きさが変わっても、別のプロセスへ渡す IOSurface でも、受け取る絵は描いた絵と一致する")
    func handedOverPicturesAreResolved() throws {
        let gpu = try RenderDevice()
        let canvas = try CanvasFixture.make(gpu: gpu, width: 64, height: 32)
        let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
        let directory = try TestScratch.directory("mokume-triangle-edge")
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = try SharedFrameSurface(gpu: gpu, width: 64, height: 32, at: directory)
        try shared.publishManifest()
        for (frame, scale) in [1, 3, 2, 1].enumerated() {
            try canvas.draw {
                // 1 枚おきに描き足す
                if frame.isMultiple(of: 2) { canvas.background(0) }
                canvas.noStroke()
                canvas.triangle(5, 30, 22 + Float(frame), 2, 40, 30)
            }
            let window = try RenderTarget(gpu: gpu, width: 64 * scale, height: 32 * scale)
            try presenter.draw(canvas.target, into: window.texture)
            SharedFrameSurfaceTests.awaitOutcomes(gpu)
            try shared.write(canvas.target, using: presenter, numbers: SharedFrameSurfaceTests.numbers(frame: frame + 1))
            SharedFrameSurfaceTests.awaitOutcomes(gpu)
            try shared.publishPending()
            let drawn = try canvas.target.readPixels()
            let shown = try window.readPixels()
            let newest = try #require(SharedFrameSurface.newest(among: shared.ids))
            #expect(newest.frame == frame + 1)
            var (between, wrong, unlike) = (0, 0, 0)
            for y in 0..<32 {
                for x in 0..<64 {
                    let value = drawn[x, y].premultipliedRed
                    if value > 0.05, value < 0.95 { between += 1 }
                    if scale == 1, shown[x, y] != drawn[x, y] { wrong += 1 }
                    if SharedSurfaceReader.pixel(id: newest.id, x: x, y: y)?.red != Float(value) { unlike += 1 }
                }
            }
            #expect(between > 10, "\(frame) 枚目の縁に間の値の画素が \(between) しか無い")
            #expect(wrong == 0, "\(frame) 枚目: ウィンドウの \(wrong) 画素が違う")
            #expect(unlike == 0, "\(frame) 枚目: IOSurface の \(unlike) 画素が違う")
        }
    }

    // MARK: - 利用者の断片

    /// 断片へ渡す位置は画素の中心で補間する。覆われた標本の重心で補間すると、1 枚の面を分けた三角形の境目で隣の画素との
    /// 差が揃わず、`fwidth` で太さを決める格子の線が面の中で乱れる。
    @Test("面の中の三角形の境目でも、断片の fwidth(in.shapePosition) は揃っている", arguments: ["shapePosition", "worldPosition"])
    func derivativesAreSmoothInsideAFace(_ field: String) throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 128, height: 128)
        let shader = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return float4(fwidth(in.\(field).x) * 0.5, 0, 0, 1); }")
        try canvas.draw {
            canvas.background(0)
            canvas.noStroke()
            canvas.ortho()
            canvas.translate(64, 64, 0)
            canvas.rotateZ(0.2)
            canvas.shader(shader)
            canvas.box(90)
        }
        let pixels = try canvas.target.readPixels()
        // 手前の面の中心の周り。面を分ける対角線が通る。平行投影なので、値は面の中で一定である
        var values: [Float] = []
        for y in 48..<80 { for x in 48..<80 { values.append(pixels[x, y].premultipliedRed) } }
        let (low, high) = (values.min() ?? 0, values.max() ?? 0)
        try #require(low > 0.1, "手前の面が写っていない (\(low))")
        #expect(high - low < 0.02, "面の中で \(low) から \(high) まで揺れている")
    }
}
