// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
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
}
