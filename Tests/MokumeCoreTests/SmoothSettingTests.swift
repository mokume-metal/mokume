// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import Testing

@testable import MokumeCore

/// 三角形の経路の縁を滑らかにするかの設定 (`SketchSettings.smooth`・[#4394]・ADR-0039 決定 3)。GPU を要する。
///
/// 既定 (`true`) の縁は `TriangleEdgeAntialiasingTests` が見る。ここで見るのは `false` のときで、三角形の経路も
/// 描く先へ 1 標本で直に描き、奥行きと型板だけを自分の面に持つ。
///
/// [#4394]: https://github.com/mokume-metal/mokume/issues/4394
@Suite(
    "縁を滑らかにするかの設定",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct SmoothSettingTests {
    private func makeCanvas(
        gpu: RenderDevice, width: Int = 96, height: Int = 96, density: Float = 1, smooth: Bool
    ) throws -> Canvas {
        try Canvas(
            output: RenderTarget(gpu: gpu, width: width, height: height), gpu: gpu, pixelDensity: density,
            upscale: .spatial, outputScale: 1, smooth: smooth)
    }

    /// 描く先が、標本を増やした面を 1 枚も持たず、4x のパスも組んでいないこと。
    private func expectSingleSample(_ canvas: Canvas, _ name: String) {
        #expect(canvas.target.multisampledPassesMade == 0, "\(name): 4x のパスを組んだ")
        #expect(canvas.drawBacksEncoded == 0, "\(name): 描き戻しを積んだ")
        guard let surfaces = canvas.target.multisample else { return }
        #expect(surfaces.color == nil, "\(name): 標本ごとの色の面を作った")
        #expect(surfaces.heldColor == nil && surfaces.carryColor == nil, "\(name): 標本ごとの色を保存する面を作った")
        for texture in [surfaces.depth.object, surfaces.stencil.object] + surfaces.held {
            #expect(texture.sampleCount == 1, "\(name): \(texture.label ?? "") の標本が \(texture.sampleCount)")
        }
    }

    private func differing(_ a: PixelBuffer, _ b: PixelBuffer) -> Int {
        var count = 0
        for y in 0..<a.height { for x in 0..<a.width where a[x, y] != b[x, y] { count += 1 } }
        return count
    }

    // MARK: - スケッチの設定

    /// 完了条件 1 の例。左の辺は y = 200.5 で x = 429.75 を通る。
    private class Edge: Sketch {
        class var settings: SketchSettings { SketchSettings(width: 640, height: 360) }
        required init() {}
        var layer: Canvas?
        var photo: Image?
        func draw() {
            background(20)
            noStroke()
            fill(240)
            triangle(380, 300, 480, 100, 580, 300)
            // スケッチが作る別の面と、効果を通す作業の面でも三角形の経路を使う
            if layer == nil { layer = try? createGraphics(64, 64) }
            try? layer?.draw { layer?.triangle(4, 60, 30, 4, 60, 60) }
            if photo == nil { photo = try? createImage(8, 8) }
            _ = photo?.filtered([.threshold(level: 0.5)])
        }
    }
    private final class RoughEdge: Edge {
        override class var settings: SketchSettings { SketchSettings(width: 640, height: 360, smooth: false) }
    }

    @Test("SketchSettings(smooth: false) の三角形の縁は下地か塗りのどちらかになり、既定では間の値になる")
    func settingReachesTheSketch() throws {
        #expect(SketchSettings().smooth, "既定が滑らかでない")
        for (sketch, smooth) in [(Edge(), true), (RoughEdge(), false)] {
            let runtime = try SketchRuntime(sketch: sketch, gpu: try RenderDevice())
            try runtime.advance()
            let image = try runtime.target.encodeForDisplay()
            let edge = image[429, 200].red
            #expect((edge == 20 || edge == 240) != smooth, "smooth: \(smooth) の縁が \(edge)")
            #expect(image[480, 250].red == 240 && image[400, 150].red == 20, "縁から離れた所が変わった")
            let layer = try #require(sketch.layer)
            #expect(layer.isSmooth == smooth, "createGraphics が設定を引き継いでいない")
            let workspace = try #require(sketch.photo?.filterWorkspace)
            #expect(workspace.isSmooth == smooth, "filtered の作業の面が設定に従っていない")
            if !smooth {
                expectSingleSample(runtime.canvas, "スケッチの面")
                expectSingleSample(layer, "createGraphics の面")
                expectSingleSample(workspace, "filtered の作業の面")
            }
        }
    }

    // MARK: - 縁

    enum Subject: CaseIterable, Sendable {
        case triangle, path, texturedRect, solid, clip
    }

    private func place(_ subject: Subject, on canvas: Canvas) throws {
        canvas.background(0)
        canvas.noStroke()
        canvas.fill(255)
        switch subject {
        case .triangle: canvas.triangle(10, 80, 41, 11, 77, 80)
        case .path:
            let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='96' height='96'>"
                + "<path d='M10 80 L41 11 L77 80 Z' fill='white'/></svg>"
            canvas.shape(canvas.shape(of: try SVGFile.parse(svg, path: "edge.svg"), readFrom: "edge.svg"))
        case .texturedRect:
            let white = try canvas.createImage(2, 2)
            for y in 0..<2 { for x in 0..<2 { white.set(x, y, .linear(red: 1, green: 1, blue: 1)) } }
            canvas.texture(white)
            canvas.translate(48, 48)
            canvas.rotate(0.3)
            canvas.rect(-25, -20, 50, 40)
        case .solid:
            canvas.ortho()
            canvas.translate(48, 48, 0)
            canvas.rotateZ(0.3)
            canvas.box(50)
        case .clip:
            canvas.clip { canvas.circle(48, 48, 60) }
            canvas.rect(0, 0, 96, 96)
        }
    }

    @Test("三角形の経路の縁は、滑らかにしなければ下地か塗りのどちらかだけになる", arguments: Subject.allCases)
    func edgesFollowTheSetting(_ subject: Subject) throws {
        for smooth in [true, false] {
            let canvas = try makeCanvas(gpu: RenderDevice(), smooth: smooth)
            var failure: (any Error)?
            try canvas.draw {
                do { try place(subject, on: canvas) } catch { failure = error }
            }
            if let failure { throw failure }
            let pixels = try canvas.target.readPixels()
            var (between, filled) = (0, 0)
            for y in 0..<96 {
                for x in 0..<96 {
                    let value = pixels[x, y].premultipliedRed
                    if value > 0.02, value < 0.98 { between += 1 }
                    if value >= 0.98 { filled += 1 }
                }
            }
            #expect(filled > 500, "smooth: \(smooth) で図形が写っていない (\(filled) 画素)")
            #expect(smooth ? between > 20 : between == 0, "smooth: \(smooth) で間の値が \(between) 画素")
            if !smooth { expectSingleSample(canvas, "\(subject)") }
        }
    }

    @Test("数式の図形だけの絵は、設定によらず 1 ビットも変わらない")
    func formsDoNotDependOnTheSetting() throws {
        func draw(smooth: Bool) throws -> PixelBuffer {
            let canvas = try makeCanvas(gpu: RenderDevice(), smooth: smooth)
            try canvas.draw {
                canvas.background(30)
                canvas.fill(200, 80, 40)
                canvas.circle(30.3, 30.7, 40)
                canvas.rect(50.5, 40.25, 30, 20)
                canvas.stroke(255, 128)
                canvas.strokeWeight(3)
                canvas.line(5, 90, 90, 7)
            }
            return try canvas.target.readPixels()
        }
        #expect(differing(try draw(smooth: true), try draw(smooth: false)) == 0)
    }

    // MARK: - 分けて描き切る

    enum Cut: CaseIterable, Sendable {
        /// 画素を読む。
        case get
        /// 離れた画素へ書く。
        case set
        /// 数式の図形だけを描き切ってから、もう 1 度描き切る。
        case formOnly
    }

    enum Moment: CaseIterable, Sendable {
        /// 1 つのフレームの中。
        case frame
        /// 止まっている間。2 枚目のフレームが塗り直さずに続ける。
        case stopped
        /// 効果を通したフレームの後の、止まっている間。効果を通す前の絵の控えへも同じ列で描く。
        case stoppedAfterEffects
    }

    /// 1 標本では、標本ごとの色の代わりに描く先そのものが絵を持ち越し、奥行きだけを自分の面で引き継ぐ (#1888)。
    /// 奥の箱を後から置くので、奥行きが途切れれば手前の箱を塗りつぶす。
    @Test("滑らかにしなくても、途中で描き切ったかどうかで絵は変わらない", arguments: Cut.allCases, Moment.allCases)
    func splitFlushKeepsThePicture(_ cut: Cut, _ moment: Moment) throws {
        let written = Color.linear(red: 0, green: 1, blue: 0)
        func box(_ canvas: Canvas, _ x: Float, _ z: Float, _ color: Color) {
            canvas.push()
            canvas.noStroke()
            canvas.fill(color)
            canvas.translate(x, 48, z)
            canvas.rotateZ(0.2)
            canvas.box(30)
            canvas.pop()
        }
        func draw(cutting: Bool) throws -> PixelBuffer {
            let canvas = try makeCanvas(gpu: RenderDevice(), smooth: false)
            func place() {
                box(canvas, 40, 20, .linear(red: 1, green: 0, blue: 0))
                canvas.fill(255)
                canvas.triangle(5, 90, 12, 60, 30, 90)
                if cutting {
                    switch cut {
                    case .get: _ = canvas.get(0, 0)
                    case .set: canvas.set(90, 4, written)
                    case .formOnly:
                        _ = canvas.get(0, 0)
                        canvas.circle(85, 85, 9)
                        _ = canvas.get(0, 0)
                    }
                } else if cut == .formOnly {
                    canvas.circle(85, 85, 9)
                }
                box(canvas, 55, -20, .linear(red: 0, green: 0, blue: 1))
            }
            switch moment {
            case .frame:
                try canvas.draw {
                    canvas.background(0)
                    place()
                }
            case .stopped, .stoppedAfterEffects:
                try canvas.draw {
                    canvas.background(120)
                    if moment == .stoppedAfterEffects { canvas.effects([.vignette(amount: 0.6)]) }
                }
                canvas.carriesOver = true
                place()
                if cutting { _ = canvas.get(0, 0) }
                canvas.carriesOver = false
                try canvas.draw { box(canvas, 48, 0, .linear(red: 0, green: 0.5, blue: 0)) }
            }
            expectSingleSample(canvas, "\(cut)・\(moment)・描き切り \(cutting)")
            return try canvas.target.readPixels()
        }
        let whole = try draw(cutting: false)
        let split = try draw(cutting: true)
        // 検査の前提: 手前の赤い箱が、重なる所で奥の青い箱を隠す
        try #require(whole[48, 48].premultipliedRed == 1 && whole[48, 48].premultipliedBlue == 0, "\(whole[48, 48])")
        try #require(whole[66, 48].premultipliedBlue == 1, "奥の箱が写っていない: \(whole[66, 48])")
        #expect(differing(whole, split) == (cut == .set ? 1 : 0))
        if cut == .set { #expect(split[90, 4] == written, "書いた画素が \(split[90, 4])") }
    }

    @Test("描く画素を減らした面でも、滑らかにしなければ標本を増やさない")
    func lowerDensityStaysSingleSample() throws {
        let canvas = try makeCanvas(gpu: RenderDevice(), density: 0.5, smooth: false)
        try canvas.draw {
            canvas.background(0)
            canvas.triangle(10, 80, 41, 11, 77, 80)
        }
        #expect(canvas.target.width == 48)
        expectSingleSample(canvas, "細かさ 0.5")
        #expect(try canvas.target.readPixels()[20, 32].premultipliedRed == 1, "三角形が写っていない")
    }

    // MARK: - 利用者の断片

    /// 塗りは面をまたいで使える。作った面と標本の数が違っても、描く面の数で組んだパイプラインで描く。
    @Test("滑らかさの違う面で作った塗りでも、その面で作った塗りと同じ絵になる", arguments: [true, false])
    func shadersCrossTheSetting(_ smooth: Bool) throws {
        let body = "float4 paint(Fragment in, Values values) { return float4(in.shapePosition.xy * 0.02 + 0.5, 0.2, 1); }"
        func draw(madeOnTheSameSurface: Bool) throws -> PixelBuffer {
            let gpu = try RenderDevice()
            let canvas = try makeCanvas(gpu: gpu, smooth: smooth)
            let maker = madeOnTheSameSurface ? canvas : try makeCanvas(gpu: gpu, smooth: !smooth)
            let shader = try maker.makeShader(body)
            try canvas.draw {
                canvas.background(0)
                canvas.shader(shader)
                canvas.noStroke()
                canvas.triangle(4, 30, 20, 4, 40, 30)
                canvas.stroke(255, 100)
                canvas.strokeWeight(4)
                canvas.translate(48, 60, 0)
                canvas.rotateY(0.6)
                canvas.box(34)
            }
            return try canvas.target.readPixels()
        }
        #expect(differing(try draw(madeOnTheSameSurface: true), try draw(madeOnTheSameSurface: false)) == 0)
    }
}
