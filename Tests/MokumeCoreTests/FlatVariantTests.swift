// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing
import simd

@testable import MokumeCore

/// 平面の塗りを、列の中身に合わせて特化したパイプラインで描く検査 (#4405)。GPU を要する。
///
/// - **絵も字も読まない列は、面を読まない断片で描く**
/// - **どの三角形も 1 色の列は、色を補間しない断片で描く**
///
/// **この特化は速さだけを変え、画素は 1 ビットも変えない。** 絵が崩れるのは、絵を読む列・頂点ごとに色の違う列に外した断片を
/// 使ったときなので、特化あり / なしの画素をビットで比べ、列が持つ事実 (``Shape/FlatContent``) を実際の頂点とも突き合わせる。
/// 逆向き (特化できる列に特化しない) は絵に出ないので、判定と組んだ本数を見る。
@Suite(
    "特化した平面の塗り",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct FlatVariantTests {
    private func makeCanvas(smooth: Bool = true) throws -> Canvas {
        let gpu = try RenderDevice()
        return try Canvas(
            output: RenderTarget(gpu: gpu, width: 96, height: 96), gpu: gpu, pixelDensity: 1,
            upscale: .spatial, outputScale: 1, smooth: smooth)
    }

    private func render(
        white: Bool, uniform: Bool, smooth: Bool, scene: (Canvas) throws -> Void
    ) throws -> PixelBuffer {
        let canvas = try makeCanvas(smooth: smooth)
        canvas.specializesWhiteFlats = white
        canvas.specializesUniformFlats = uniform
        var failure: (any Error)?
        try canvas.draw {
            canvas.background(.display(red: 0.1, green: 0.13, blue: 0.2))
            do { try scene(canvas) } catch { failure = error }
        }
        if let failure { throw failure }
        return try canvas.target.readPixels()
    }

    /// 乗算前の成分から作る色。
    private func color(_ red: Float, _ green: Float, _ blue: Float, _ alpha: Float = 1) -> Color {
        Color(straightRed: red, green: green, blue: blue, alpha: alpha)
    }

    /// 特化あり / なしで、画素が 1 ビットも違わないこと。2 つの特化は別々にも見る。
    private func expectSamePicture(
        _ name: String, smooth: Bool = true, scene: (Canvas) throws -> Void
    ) throws {
        let plain = try render(white: false, uniform: false, smooth: smooth, scene: scene)
        // 何も描いていない絵で一致しても何も言えない
        var drawn = false
        for y in 0..<plain.height where !drawn {
            for x in 0..<plain.width where plain[x, y] != plain[0, 0] {
                drawn = true
                break
            }
        }
        #expect(drawn, "\(name): 絵が空")
        for (white, uniform) in [(true, true), (true, false), (false, true)] {
            let specialized = try render(white: white, uniform: uniform, smooth: smooth, scene: scene)
            // 半精度の成分をビットのまま比べる (数でない値どうしも等しいと数える)
            var differing = 0
            for (left, right) in zip(plain.components, specialized.components)
            where left.bitPattern != right.bitPattern { differing += 1 }
            #expect(differing == 0, "\(name): 成分が \(differing) 個変わった (白 \(white)・1 色 \(uniform))")
        }
    }

    // MARK: - 場面

    /// 大きさ・色・向きを振った三角形。画面の外へ大きくはみ出すものも混ぜる。
    private func scattered(_ canvas: Canvas) {
        canvas.noStroke()
        var random = Randomness(seed: 4405)
        for index in 0..<240 {
            let (red, green, blue) = (random.unitValue(), random.unitValue(), random.unitValue())
            canvas.fill(color(red, green, blue, random.value(from: 0.05, to: 1)))
            let size: Float = index % 24 == 0 ? 9000 : random.value(from: 0.3, to: 40)
            let x = random.value(from: -10, to: 106)
            let y = random.value(from: -10, to: 106)
            let (x2, y2) = (x + random.value(from: -size, to: size), y + random.value(from: -size, to: size))
            let (x3, y3) = (x + random.value(from: -size, to: size), y + random.value(from: -size, to: size))
            canvas.triangle(x, y, x2, y2, x3, y3)
        }
    }

    /// 頂点ごとに色の違う三角形。
    private func shaded(_ canvas: Canvas) {
        canvas.noStroke()
        canvas.beginShape(.triangles)
        canvas.fill(color(1, 0.1, 0.1))
        canvas.vertex(6, 80)
        canvas.fill(color(0.1, 1, 0.1, 0.5))
        canvas.vertex(48, 7)
        canvas.fill(color(0.1, 0.1, 1))
        canvas.vertex(88, 83)
        canvas.endShape()
    }

    private func picture(_ canvas: Canvas) throws -> Image {
        let image = try canvas.createImage(8, 8)
        for y in 0..<8 {
            for x in 0..<8 {
                image.pixels[x, y] = color(Float(x) / 7, Float(y) / 7, 0.4, (x + y) % 3 == 0 ? 0.5 : 1)
            }
        }
        return image
    }

    private func mixed(_ canvas: Canvas) throws {
        scattered(canvas)
        shaded(canvas)
        canvas.image(try picture(canvas), 10, 12, 30, 25)
        canvas.fill(color(1, 0.8, 0.2))
        canvas.textSize(20)
        canvas.text("mokume", 12, 60)
        canvas.stroke(color(0.2, 0.9, 0.9, 0.6))
        canvas.strokeWeight(3)
        canvas.triangle(50, 50, 90, 60, 60, 90)
    }

    // MARK: - 画素が変わらない

    @Test("1 色の三角形は、特化しても画素が全部同じ")
    func trianglesKeepTheirPixels() throws {
        try expectSamePicture("三角形") { scattered($0) }
        try expectSamePicture("三角形 (1 標本)", smooth: false) { scattered($0) }
    }

    @Test("頂点ごとの色・絵・字・輪郭が混ざっても、画素が全部同じ")
    func mixedColumnsKeepTheirPixels() throws {
        try expectSamePicture("頂点ごとの色") { shaded($0) }
        try expectSamePicture("混在") { try mixed($0) }
        try expectSamePicture("混在 (1 標本)", smooth: false) { try mixed($0) }
    }

    @Test("どの混ぜ方の列も、画素が全部同じ")
    func everyBlendModeKeepsThePixels() throws {
        for mode in [BlendMode.add, .multiply, .screen, .replace] {
            try expectSamePicture("混ぜ方 \(mode)") { canvas in
                canvas.blendMode(mode)
                try mixed(canvas)
                // 細い線の帯は被覆が 1 未満で、置き換える列は下地を読む断片で描く
                canvas.strokeWeight(0.4)
                canvas.noFill()
                canvas.quad(8, 9, 80, 20, 70, 88, 14, 70)
            }
        }
    }

    @Test("絵を貼った塗り・読み取り位置を書いただけの塗りも、画素が全部同じ")
    func texturedFillsKeepTheirPixels() throws {
        try expectSamePicture("絵を貼った三角形") { canvas in
            canvas.noStroke()
            canvas.texture(try picture(canvas))
            scattered(canvas)
        }
        try expectSamePicture("読み取り位置だけ") { canvas in
            canvas.noStroke()
            canvas.fill(color(0.9, 0.4, 0.2, 0.7))
            canvas.beginShape(.triangles)
            canvas.vertex(5, 5, -3, 0.2)
            canvas.vertex(90, 20, 4, 0.1)
            canvas.vertex(30, 90, 0.3, 7)
            canvas.endShape()
        }
    }

    @Test("畳んだ図形 (塗りと輪郭の色が違う・細い) も、画素が全部同じ")
    func foldedShapesKeepTheirPixels() throws {
        try expectSamePicture("畳んだ図形") { canvas in
            canvas.texture(try picture(canvas))
            canvas.noStroke()
            for index in 0..<12 { canvas.rect(Float(index) * 7 + 0.3, 5, 6, 20) }
            for index in 0..<12 { canvas.ellipse(Float(index) * 7 + 5, 40, 0.4, 20) }
            canvas.noTexture()
            for index in 0..<6 {
                let x = Float(index) * 14
                canvas.fill(color(0.8, Float(index) / 6, 0.1, 0.5))
                canvas.stroke(color(0.1, 0.3, Float(index) / 6))
                canvas.triangle(x, 60, x + 12, 62, x + 5, 90)
            }
        }
    }

    @Test("保持した形を色を掛けて置いても、画素が全部同じ")
    func retainedShapesKeepTheirPixels() throws {
        try expectSamePicture("保持した形") { canvas in
            let plain = canvas.createShape { scattered(canvas) }
            let shaded = canvas.createShape { self.shaded(canvas) }
            let image = try picture(canvas)
            let textured = canvas.createShape {
                canvas.noStroke()
                canvas.texture(image)
                canvas.triangle(10, 80, 80, 90, 50, 20)
            }
            canvas.shape(plain)
            canvas.shape(shaded)
            canvas.scale(0.5)
            canvas.shape(textured)
            canvas.rotate(0.3)
            canvas.shape(plain + shaded)
        }
    }

    @Test("視点を決めた平面 (透視) も、画素が全部同じ")
    func placedInPerspectiveKeepsThePixels() throws {
        try expectSamePicture("透視") { canvas in
            canvas.camera(130, 10, 60, 48, 48, 0, 0, 1, 0)
            try mixed(canvas)
        }
    }

    @Test("範囲を大きく越えた色・無限・数でない値の色も、画素が全部同じ")
    func extremeColorsKeepTheirPixels() throws {
        let extremes: [Float] = [-3, 1e-38, 7, 70_000, 1e30, .greatestFiniteMagnitude, .infinity, .nan]
        for value in extremes {
            try expectSamePicture("色 \(value)") { canvas in
                canvas.noStroke()
                canvas.blendMode(.replace)
                canvas.fill(Color(premultipliedRed: value, green: 0.5, blue: 0.2, alpha: 1))
                canvas.triangle(7, 9, 83, 20.5, 30, 88)
            }
        }
    }

    // MARK: - 列が持つ事実

    /// 描いた場面の平面の列を、描き切る前に取り出す。
    private func flatBatches(
        smooth: Bool = true, _ scene: (Canvas) throws -> Void, checking: (Canvas, [Canvas.Batch]) -> Void
    ) throws {
        let canvas = try makeCanvas(smooth: smooth)
        var failure: (any Error)?
        try canvas.draw {
            do { try scene(canvas) } catch { failure = error }
            canvas.closeBatch()
            checking(canvas, canvas.batches.filter { $0.source == .flat })
        }
        if let failure { throw failure }
    }

    /// **印の立て忘れは、絵を白く・色を 1 色に変える。** 積んだ頂点を全部見て、印が無いのに面の白い区画の外を読む頂点・
    /// 色の違う三角形が無いことを確かめる。
    @Test("列の印は、積んだ頂点の事実を落とさない")
    func contentCoversTheVertices() throws {
        let scenes: [(String, (Canvas) throws -> Void)] = [
            ("混在", { try mixed($0) }),
            ("絵を貼って畳んだ形", { canvas in
                canvas.noStroke()
                canvas.texture(try picture(canvas))
                for index in 0..<8 { canvas.rect(Float(index) * 9, 5, 6, 20) }
                for index in 0..<8 { canvas.ellipse(Float(index) * 9 + 5, 40, 0.4, 20) }
                canvas.triangle(10, 50, 60, 55, 30, 90)
            }),
            ("保持した形", { canvas in
                let image = try picture(canvas)
                let parts = canvas.createShape { shaded(canvas) }
                let textured = canvas.createShape {
                    canvas.texture(image)
                    canvas.triangle(10, 80, 80, 90, 50, 20)
                }
                canvas.triangle(1, 2, 30, 4, 9, 40)
                canvas.shape(parts)
                canvas.shape(textured)
                canvas.shape(parts + textured)
            }),
        ]
        for (name, scene) in scenes {
            var (reading, varying) = (0, 0)
            try flatBatches(scene) { canvas, batches in
                for batch in batches {
                    let run = batch.run
                    // 細い塗り・細い輪郭の雛形は、頂点関数が白い区画か箱から読み取り位置を作る
                    if batch.thinFillExpands || batch.thinStrokeParams != nil { continue }
                    for start in stride(from: run.start, to: run.start + run.count, by: 3) {
                        let corners = canvas.vertices[start..<start + 3]
                        if corners.contains(where: { $0.uv != canvas.whiteUV }) {
                            reading += 1
                            #expect(run.flatContent.contains(.readsPicture), "\(name): 面を読む印が無い")
                        }
                        if corners.contains(where: { $0.color != corners[start].color }) {
                            varying += 1
                            #expect(run.flatContent.contains(.variesColor), "\(name): 色が変わる印が無い")
                        }
                    }
                }
            }
            #expect(reading > 0, "前提: \(name) に面を読む三角形が無い")
            if name != "絵を貼って畳んだ形" { #expect(varying > 0, "前提: \(name) に色の変わる三角形が無い") }
        }
    }

    /// 描いた場面の、最後の平面の列の鍵。
    private func lastKey(
        smooth: Bool = true, _ scene: (Canvas) throws -> Void
    ) throws -> ShapePipeline.FlatVariantKey? {
        var key: ShapePipeline.FlatVariantKey?
        var found = false
        try flatBatches(smooth: smooth, scene) { _, batches in
            found = !batches.isEmpty
            key = batches.last?.flatVariant
        }
        #expect(found, "前提: 平面の列が無い")
        return key
    }

    @Test("列の中身に合わせて、外せる処理だけを外す")
    func decidesFromTheContent() throws {
        typealias Key = ShapePipeline.FlatVariantKey
        let triangle: (Canvas) -> Void = { $0.triangle(5, 5, 80, 10, 20, 70) }
        #expect(try lastKey { triangle($0) } == Key(readsWhite: true, uniformColor: true, column: .blend))
        #expect(try lastKey { shaded($0) } == Key(readsWhite: true, uniformColor: false, column: .blend))
        #expect(
            try lastKey { $0.image(try picture($0), 0, 0) }
                == Key(readsWhite: false, uniformColor: true, column: .blend))
        #expect(try lastKey { $0.text("a", 20, 40) } == Key(readsWhite: false, uniformColor: true, column: .blend))
        // 同じ色を頂点ごとに書いた形は、1 色である
        #expect(
            try lastKey { canvas in
                canvas.noStroke()
                canvas.beginShape()
                for point in [(5, 5), (80, 10), (20, 70)] {
                    canvas.fill(200, 30, 10)
                    canvas.vertex(Float(point.0), Float(point.1))
                }
                canvas.endShape()
            }?.uniformColor == true)
        // 同じ列に積んだ中に 1 つでもあれば外さない
        #expect(
            try lastKey {
                $0.noStroke()
                triangle($0)
                $0.text("a", 20, 40)
            }?.readsWhite == false)
        // 絵の列の次に開いた列は、前の列の印を引き継がない
        #expect(
            try lastKey {
                $0.image(try picture($0), 0, 0)
                triangle($0)
            }?.readsWhite == true)
        // 読み取り位置を書いても、絵が無ければ白しか読まない
        #expect(
            try lastKey { canvas in
                canvas.noStroke()
                canvas.beginShape()
                canvas.vertex(5, 5, 0, 0)
                canvas.vertex(80, 10, 1, 0)
                canvas.vertex(20, 70, 0, 1)
                canvas.endShape()
            }?.readsWhite == true)
        // 組み込みの塗りだけが対象
        #expect(
            try lastKey { canvas in
                canvas.shader(try canvas.makeShader("float4 paint(Fragment in, Values values) { return in.color; }"))
                triangle(canvas)
            } == nil)
        // 1 標本では、色の補間を外すとかえって遅い。外すのは面の読み取りだけ
        #expect(
            try lastKey(smooth: false) { triangle($0) } == Key(readsWhite: true, uniformColor: false, column: .blend))
        #expect(try lastKey(smooth: false) { $0.image(try picture($0), 0, 0) } == nil)
        // 置き換える列のうち細い線の帯は、下地を読む列で描く
        #expect(
            try lastKey { canvas in
                canvas.blendMode(.replace)
                canvas.noFill()
                canvas.strokeWeight(0.4)
                triangle(canvas)
            }?.column == .composite)
    }

    @Test("印が違うだけの区間は畳み、畳んだ区間が両方の印を持つ")
    func contentDoesNotSplitRuns() throws {
        let canvas = try makeCanvas()
        var combined: Shape?
        try canvas.draw {
            canvas.noStroke()
            let plain = canvas.createShape { canvas.triangle(5, 5, 80, 10, 20, 70) }
            let varied = canvas.createShape { shaded(canvas) }
            #expect(plain.runs[0].flatContent == [])
            #expect(varied.runs[0].flatContent == .variesColor)
            combined = plain + varied
        }
        let runs = try #require(combined).runs
        #expect(combined?.drawCallCount == 1)
        #expect(runs[0].flatContent == .variesColor)
    }

    // MARK: - 組む本数と、組めなかったとき

    @Test("組むのは使うときだけで、同じ組を組み直さない")
    func buildsOnlyWhatTheFrameUses() throws {
        let canvas = try makeCanvas()
        #expect(canvas.pipeline.builtFlatVariantCount == 0, "起動で組んでいる")
        for _ in 0..<2 {
            try canvas.draw {
                canvas.background(0)
                scattered(canvas)
            }
            #expect(canvas.pipeline.builtFlatVariantCount == 1)
        }
        #expect(canvas.pipeline.builtSolidVariantCount == 0)
    }

    @Test("特化の組を組めなくても、1 度だけ言って既定の組で描き、画素は変わらない")
    func fallsBackToTheGeneralPipelineWhenABuildFails() throws {
        let reference = try render(white: false, uniform: false, smooth: true) { scattered($0) }
        let canvas = try makeCanvas()
        canvas.pipeline.failBuildingVariantsForTesting(.pipelineUnavailable(reason: "injected"))
        for _ in 0..<2 {
            try canvas.draw {
                canvas.background(.display(red: 0.1, green: 0.13, blue: 0.2))
                scattered(canvas)
            }
        }
        #expect(canvas.warnings.hasWarned(.variantUnavailable))
        #expect(canvas.pipeline.builtFlatVariantCount == 0)
        #expect(try canvas.target.readPixels() == reference)
    }
}
