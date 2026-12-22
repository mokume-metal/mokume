// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import MokumeCore

/// 三角形の経路の縁の画素で、頂点から補間した値が形の外へ延びないこと (ADR-0039 決定 3)。GPU を要する。
///
/// 4x で描く縁の画素は、画素の中心が三角形の外にあっても断片が走る。中心で補間した値をそのまま使うと、頂点の値の
/// 範囲を越えた色が出て、絵は切り出した範囲の外を読む。
@Suite(
    "三角形の経路の縁の画素の値",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct TriangleEdgeValueTests {
    private func picture(
        _ width: Int, _ height: Int, _ body: (Canvas) throws -> Void
    ) throws -> PixelBuffer {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: width, height: height)
        var failure: (any Error)?
        try canvas.draw {
            do { try body(canvas) } catch { failure = error }
        }
        if let failure { throw failure }
        return try canvas.target.readPixels()
    }

    private func reds(_ pixels: PixelBuffer) -> [Float] {
        (0..<pixels.height).flatMap { y in (0..<pixels.width).map { x in pixels[x, y].premultipliedRed } }
    }

    // MARK: - 色

    @Test("頂点の色は、細い形の縁でも頂点の値の範囲を出ない")
    func vertexColoursStayInRangeOnASliver() throws {
        let pixels = try picture(96, 96) { canvas in
            canvas.background(0)
            canvas.noStroke()
            canvas.beginShape()
            canvas.fill(Color.linear(red: 0, green: 0, blue: 0))
            canvas.vertex(10, 10.2)
            canvas.vertex(80, 60.2)
            canvas.fill(Color.linear(red: 1, green: 1, blue: 1))
            canvas.vertex(80, 60.5)
            canvas.vertex(10, 10.5)
            canvas.endShape(.close)
        }
        let values = reds(pixels)
        try #require((values.max() ?? 0) > 0.02, "細い形が描けていない")
        #expect((values.min() ?? 0) >= 0, "色が下の端を越えた: \(values.min() ?? 0)")
        #expect((values.max() ?? 0) <= 1, "色が上の端を越えた: \(values.max() ?? 0)")
    }

    @Test("寝かせた立体の格子でも、頂点の色は頂点の値の範囲を出ない")
    func vertexColoursStayInRangeOnAGrazingGrid() throws {
        let pixels = try picture(160, 120) { canvas in
            canvas.background(0)
            canvas.noStroke()
            canvas.translate(80, 60, 0)
            canvas.rotateX(1.5)
            for row in 0..<16 {
                canvas.beginShape(.triangleStrip)
                for column in 0...16 {
                    for step in 0...1 {
                        let (i, j) = (column, row + step)
                        canvas.fill((i + j).isMultiple(of: 2) ? Color.linear(red: 0, green: 0, blue: 0) : Color.linear(red: 1, green: 1, blue: 1))
                        canvas.vertex(Float(i) * 8 - 64, Float(j) * 8 - 64, (i * 7 + j * 5).isMultiple(of: 3) ? 6 : 0)
                    }
                }
                canvas.endShape()
            }
        }
        let values = reds(pixels)
        try #require((values.max() ?? 0) > 0.5, "格子が描けていない")
        #expect((values.min() ?? 0) >= 0, "色が下の端を越えた: \(values.min() ?? 0)")
        #expect((values.max() ?? 0) <= 1, "色が上の端を越えた: \(values.max() ?? 0)")
    }

    @Test("頂点のアルファが 0 から 1 へ変わる黒い帯は、縁でも下地を明るくしない")
    func vertexAlphaNeverBrightens() throws {
        let ground = Color.linear(red: 0.5, green: 0.5, blue: 0.5)
        let pixels = try picture(96, 96) { canvas in
            canvas.background(ground)
            canvas.noStroke()
            canvas.beginShape()
            canvas.fill(Color(straightRed: 0, green: 0, blue: 0, alpha: 0))
            canvas.vertex(10, 20)
            canvas.vertex(80, 60)
            canvas.fill(Color(straightRed: 0, green: 0, blue: 0, alpha: 1))
            canvas.vertex(79, 61.7)
            canvas.vertex(9, 21.7)
            canvas.endShape(.close)
        }
        let values = reds(pixels)
        try #require((values.min() ?? 1) < 0.3, "帯が描けていない")
        #expect((values.max() ?? 0) <= 0.5005, "下地 0.5 より明るい画素がある: \(values.max() ?? 0)")
    }

    // MARK: - 読み取り位置

    /// `in.uv` が 0…1 を出た量を赤で返す断片。
    private static let overshoot = """
        float4 paint(Fragment in, Values values) {
            float2 over = max(max(-in.uv, in.uv - 1.0), 0.0);
            return float4(max(over.x, over.y) * 100.0, 1.0, 0.0, 1.0);
        }
        """

    enum Placed: String, CaseIterable, Sendable {
        case rect, circle, polygon, box, sphere, writtenQuad
    }

    @Test("断片へ渡す in.uv は、縁の画素でも 0…1 を出ない", arguments: Placed.allCases)
    func shaderCoordinatesStayInTheUnitRange(_ placed: Placed) throws {
        let pixels = try picture(128, 128) { canvas in
            let shader = try canvas.makeShader(Self.overshoot)
            canvas.background(0)
            canvas.noStroke()
            canvas.translate(64, 64)
            switch placed {
            case .box, .sphere: canvas.rotateY(1.2)
            default: canvas.rotate(0.2)
            }
            canvas.shader(shader)
            switch placed {
            case .rect: canvas.rect(-40, -30, 80, 60)
            case .circle: canvas.circle(0, 0, 90)
            case .polygon:
                canvas.beginShape()
                for corner in 0..<5 {
                    let angle = Float(corner) * 2 * .pi / 5
                    canvas.vertex(cos(angle) * 45, sin(angle) * 45)
                }
                canvas.endShape(.close)
            case .box: canvas.box(60)
            case .sphere: canvas.sphere(40)
            case .writtenQuad:
                canvas.beginShape()
                canvas.vertex(-40, -30, 0, 0)
                canvas.vertex(40, -30, 1, 0)
                canvas.vertex(40, 30, 1, 1)
                canvas.vertex(-40, 30, 0, 1)
                canvas.endShape(.close)
            }
        }
        var (drawn, out, most): (Int, Int, Float) = (0, 0, 0)
        for y in 0..<128 {
            for x in 0..<128 {
                if pixels[x, y].premultipliedGreen > 0 { drawn += 1 }
                if pixels[x, y].premultipliedRed > 0 { out += 1 }
                most = max(most, pixels[x, y].premultipliedRed)
            }
        }
        try #require(drawn > 1000, "形が写っていない")
        #expect(out == 0, "0…1 を出た画素が \(out) (最大 \(most / 100))")
    }

    @Test("面の中の三角形の境目でも、fwidth(in.uv) は揃っている", arguments: [Placed.rect, .circle, .polygon, .box])
    func coordinateDerivativesAreSmoothInsideAFace(_ placed: Placed) throws {
        let pixels = try picture(128, 128) { canvas in
            let shader = try canvas.makeShader(
                "float4 paint(Fragment in, Values values) { return float4(fwidth(in.uv.x) * 20.0, 0.0, 0.0, 1.0); }")
            canvas.background(0)
            canvas.noStroke()
            canvas.ortho()
            canvas.translate(64, 64)
            canvas.rotate(0.2)
            canvas.shader(shader)
            switch placed {
            case .circle: canvas.circle(0, 0, 90)
            case .polygon:
                canvas.beginShape()
                for corner in 0..<7 {
                    let angle = Float(corner) * 2 * .pi / 7
                    canvas.vertex(cos(angle) * 45, sin(angle) * 45)
                }
                canvas.endShape(.close)
            case .box: canvas.box(90)
            default: canvas.rect(-45, -45, 90, 90)
            }
        }
        var values: [Float] = []
        for y in 44..<84 { for x in 44..<84 { values.append(pixels[x, y].premultipliedRed) } }
        let (low, high) = (values.min() ?? 0, values.max() ?? 0)
        try #require(low > 0.1, "面が写っていない (\(low))")
        #expect(high - low < 0.02, "面の中で \(low) から \(high) まで揺れている")
    }

    /// 0…1 に収めると、縁の画素と隣の画素の差は縮む。縮んでも半分は残り、`fwidth` で割る断片が 0 で割らない。
    @Test("縁の画素でも、fwidth(in.uv) は面の内側の半分より小さくならない")
    func coordinateDerivativesSurviveAtTheEdge() throws {
        let pixels = try picture(128, 128) { canvas in
            let shader = try canvas.makeShader(
                "float4 paint(Fragment in, Values values) { return float4(fwidth(in.uv.x) * 20.0, 1.0, 0.0, 1.0); }")
            canvas.background(0)
            canvas.noStroke()
            canvas.translate(64, 64)
            canvas.rotate(0.2)
            canvas.shader(shader)
            canvas.rect(-45, -45, 90, 90)
        }
        let inside = pixels[64, 64].premultipliedRed
        var least = Float.infinity
        for y in 0..<128 {
            for x in 0..<128 where pixels[x, y].premultipliedGreen > 0 {
                least = min(least, pixels[x, y].premultipliedRed / pixels[x, y].premultipliedGreen)
            }
        }
        #expect(least > inside * 0.5, "内側 \(inside)・縁の最小 \(least)")
    }

    // MARK: - 絵の読み取り

    /// 赤い絵の外 (緑) が、縮めて置いた絵の縁からどれだけ入り込むか。1 行の緑の和を、置く位置を 0.1 ずつずらした
    /// 10 通りで平均する。
    private func bleed(width: Float, place: (_ canvas: Canvas, _ sheet: Canvas, _ x: Float) -> Void) throws -> Float {
        let gpu = try RenderDevice()
        let sheet = try CanvasFixture.make(gpu: gpu, width: 96, height: 32)
        try sheet.draw {
            sheet.background(Color.linear(red: 0, green: 1, blue: 0))
            sheet.noStroke()
            sheet.fill(Color.linear(red: 1, green: 0, blue: 0))
            sheet.rect(32, 0, 32, 32)
        }
        var total: Float = 0
        for step in 0..<10 {
            let canvas = try CanvasFixture.make(gpu: gpu, width: 64, height: 48)
            try canvas.draw {
                canvas.background(0)
                canvas.noStroke()
                place(canvas, sheet, 8 + Float(step) / 10)
            }
            let pixels = try canvas.target.readPixels()
            try #require(pixels[8 + Int(width / 2), 24].premultipliedRed > 0.99, "切り出した絵が写っていない")
            total += (0..<64).reduce(0) { $0 + pixels[$1, 24].premultipliedGreen }
        }
        return total / 10
    }

    /// 上限は、1 標本で描いた値 (0.069・0.130・0.250)。隣は線形の読み取りが半画素分だけ混ぜる。
    /// 中心の補間のまま読むと 0.25・0.26・0.32 になる。
    @Test(
        "切り出した絵を縮めて置いても、隣のコマが縁から余分に入り込まない",
        arguments: [(Float(8), Float(0.07)), (16, 0.13), (32, 0.25)])
    func neighbouringFramesDoNotBleed(_ width: Float, _ limit: Float) throws {
        let total = try bleed(width: width) { canvas, sheet, x in
            canvas.image(sheet, x, 8, width, 32, 32, 0, 32, 32)
        }
        #expect(total < limit, "隣のコマが 1 行あたり \(total)")
    }

    /// 上限は 1 標本で描いた値で、``neighbouringFramesDoNotBleed(_:_:)`` と同じ場面である。
    @Test(
        "立体の頂点で切り出した範囲を縮めて置いても、隣のコマが縁から余分に入り込まない",
        arguments: [(Float(8), Float(0.07)), (16, 0.13), (32, 0.25)])
    func neighbouringFramesDoNotBleedOnSolids(_ width: Float, _ limit: Float) throws {
        let total = try bleed(width: width) { canvas, sheet, x in
            canvas.ortho()
            canvas.texture(sheet)
            canvas.beginShape(.quads)
            canvas.vertex(x, 8, 1, 32, 0)
            canvas.vertex(x + width, 8, 1, 64, 0)
            canvas.vertex(x + width, 40, 1, 64, 32)
            canvas.vertex(x, 40, 1, 32, 32)
            canvas.endShape()
        }
        #expect(total < limit, "隣のコマが 1 行あたり \(total)")
    }

    /// 組み込みの立体は頂点を添字で共用する。面の中の三角形の境目では、画素の中心の値を読む。
    @Test("絵を貼った立体の面の中では、三角形の境目でも隣のテクセルを混ぜない")
    func texturedSolidFacesStayExact() throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 64, height: 64)
        let checker = try canvas.createImage(32, 32)
        var bytes = [UInt8](repeating: 255, count: 32 * 32 * 4)
        for y in 0..<32 {
            for x in 0..<32 where !(x + y).isMultiple(of: 2) {
                let at = (y * 32 + x) * 4
                (bytes[at], bytes[at + 1], bytes[at + 2]) = (0, 0, 0)
            }
        }
        checker.write(DisplayImage(width: 32, height: 32, bytes: bytes))
        try canvas.draw {
            canvas.background(0)
            canvas.noStroke()
            canvas.ortho()
            canvas.texture(checker)
            canvas.translate(32, 32, 0)
            canvas.box(32)
        }
        let pixels = try canvas.target.readPixels()
        var (mixed, white) = (0, 0)
        for y in 16..<48 {
            for x in 16..<48 {
                let value = pixels[x, y].premultipliedRed
                if value > 0.98 { white += 1 } else if value > 0.02 { mixed += 1 }
            }
        }
        #expect(white == 512, "白い画素が \(white)")
        #expect(mixed == 0, "\(mixed) 画素に隣のテクセルが混ざっている")
    }

    /// 四角を分ける対角線の上の画素でも、読む位置をテクセルの中心から外さない。正方形は対角線が画素の中心を通る。
    @Test(
        "等倍で置いた絵は、対角線の上でも隣のテクセルを混ぜない",
        arguments: [BlendMode.blend, .replace, .multiply, .screen], [(2, 2), (31, 31), (800, 800), (800, 450)])
    func picturesPlacedAtFullSizeStayExact(_ mode: BlendMode, _ size: (width: Int, height: Int)) throws {
        let gpu = try RenderDevice()
        let canvas = try CanvasFixture.make(gpu: gpu, width: size.width + 16, height: size.height + 16)
        // 1 画素ごとに 0 と 1 が替わる絵。隣が少しでも混ざれば 0 か 1 から外れる
        let checker = try canvas.createImage(size.width, size.height)
        var bytes = [UInt8](repeating: 255, count: size.width * size.height * 4)
        for y in 0..<size.height {
            for x in 0..<size.width where !(x + y).isMultiple(of: 2) {
                let at = (y * size.width + x) * 4
                (bytes[at], bytes[at + 1], bytes[at + 2]) = (0, 0, 0)
            }
        }
        checker.write(DisplayImage(width: size.width, height: size.height, bytes: bytes))
        try canvas.draw {
            // どの混ぜ方でも絵の値がそのまま出る下地
            canvas.background(mode == .multiply ? 255 : 0)
            canvas.blendMode(mode)
            canvas.image(checker, 7, 9)
        }
        let pixels = try canvas.target.readPixels()
        var worst: Float = 0
        for y in 0..<size.height {
            for x in 0..<size.width {
                let expected: Float = (x + y).isMultiple(of: 2) ? 1 : 0
                worst = max(worst, abs(Float(pixels[7 + x, 9 + y].premultipliedRed) - expected))
            }
        }
        #expect(worst < 1.0 / 512, "隣のテクセルが \(worst) 混ざっている")
    }

    @Test("textureWrap(.repeat) で 1 周分を縮めて置いても、縁で反対側の端を余分に読まない")
    func repeatedTextureDoesNotReadTheFarSide() throws {
        // 左半分が赤・右半分が緑の絵を 1 周分だけ置き、左の縁の画素の緑を見る
        let gpu = try RenderDevice()
        let sheet = try CanvasFixture.make(gpu: gpu, width: 64, height: 32)
        try sheet.draw {
            sheet.background(Color.linear(red: 1, green: 0, blue: 0))
            sheet.noStroke()
            sheet.fill(Color.linear(red: 0, green: 1, blue: 0))
            sheet.rect(32, 0, 32, 32)
        }
        var total: Float = 0
        for step in 0..<10 {
            let canvas = try CanvasFixture.make(gpu: gpu, width: 48, height: 48)
            try canvas.draw {
                canvas.background(0)
                canvas.noStroke()
                canvas.textureWrap(.repeat)
                canvas.texture(sheet)
                canvas.rect(8 + Float(step) / 10, 8, 16, 32)
            }
            let pixels = try canvas.target.readPixels()
            total += (0..<14).reduce(0) { $0 + pixels[$1, 24].premultipliedGreen }
        }
        // 1 標本で描いた値は 0.059、中心の補間のまま読むと 0.125
        #expect(total / 10 < 0.06, "反対側の端が 1 行あたり \(total / 10)")
    }
}
