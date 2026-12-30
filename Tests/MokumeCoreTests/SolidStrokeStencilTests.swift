// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import Testing
import simd

@testable import MokumeCore

/// その場で組む立体の半透明の線は、1 つの図形の線全体を型板で 1 回だけ混ぜる ([#1561]・[#3574])。
/// GPU を要する。
///
/// 立体の線は帯・折れ目の形・端の形・曲線の刻みの円板を、世界の座標で別々の三角形として積む。
/// 重ねたまま混ぜると、折れ目・端・稜の集まる点と、奥行きの違う稜が画面で交わる所が 2〜3 回
/// 混ざって濃くなる。型板の印 (区間の 1 回目) は型板が 0 の画素だけを通して印を付け、消し描きが
/// 同じ区間の印を消す (``ShapePipeline``)。
///
/// ## 読み方
///
/// 面は 160×160 の黒地で、線は `stroke(255, 0, 0, 128)`。1 回混ぜると線形の赤が 0.413、
/// 2 回で 0.618 になる。「重ね塗りの画素」は赤が 0.5 を超える画素とする。期待値は混ぜ方の式と、
/// 同じ図形を別の経路 (平面・不透明の線) で描いた絵から導く ([ADR-0019] 決定 4)。
///
/// [#1561]: https://github.com/mokume-metal/mokume/issues/1561
/// [#3574]: https://github.com/mokume-metal/mokume/issues/3574
/// [ADR-0019]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0019-drawing-verification.md
@Suite(
    "立体の半透明の線の型板",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct SolidStrokeStencilTests {
    private let black = Color.linear(red: 0, green: 0, blue: 0)

    /// 1 回だけ混ぜたときの赤 (線形)。`stroke(255, 0, 0, 128)` を黒地に 1 回 `blend` した値。
    private static let once: Float = 0.413
    /// 2 回混ぜたときの赤。
    private static let twice: Float = 0.618

    /// 黒地に描いて、線形の画素を読む。塗りは止めておく (使う検査が自分で戻す)。
    private func render(_ body: (Canvas) -> Void) throws -> PixelBuffer {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            body(canvas)
        }
        return try canvas.target.readPixels()
    }

    /// 半透明の赤の線で描く。
    private func translucent(_ body: (Canvas) -> Void) throws -> PixelBuffer {
        try render { canvas in
            canvas.stroke(255, 0, 0, 128)
            body(canvas)
        }
    }

    /// 赤が 0.5 を超える画素 (2 回以上混ぜた画素) の位置。
    private func overpainted(_ pixels: PixelBuffer) -> [SIMD2<Int>] {
        var found: [SIMD2<Int>] = []
        for y in 0..<pixels.height {
            for x in 0..<pixels.width where pixels[x, y].premultipliedRed > 0.5 { found.append(SIMD2(x, y)) }
        }
        return found
    }

    /// 赤の線が塗った画素 (赤 > 0.05) の位置。
    private func painted(_ pixels: PixelBuffer) -> Set<SIMD2<Int>> {
        var found: Set<SIMD2<Int>> = []
        for y in 0..<pixels.height {
            for x in 0..<pixels.width where pixels[x, y].premultipliedRed > 0.05 { found.insert(SIMD2(x, y)) }
        }
        return found
    }

    /// 画面の点 `p` を含む画素の赤。
    private func red(_ pixels: PixelBuffer, at p: SIMD2<Float>) -> Float {
        pixels[Int(p.x.rounded(.down)), Int(p.y.rounded(.down))].premultipliedRed
    }

    // MARK: - 形

    /// 起票時の閉じた 4 点。`depth` が偽なら平面の `vertex(x, y)` で置く。
    private static func closedSquare(_ canvas: Canvas, depth: Bool = true) {
        canvas.beginShape()
        for (x, y) in [(40, 40), (120, 40), (120, 120), (40, 120)] as [(Float, Float)] {
            if depth { canvas.vertex(x, y, 0) } else { canvas.vertex(x, y) }
        }
        canvas.endShape(.close)
    }

    /// 奥行きを持つ 2 点の線。
    private static func segment(
        _ canvas: Canvas, _ a: SIMD2<Float>, _ b: SIMD2<Float>
    ) {
        canvas.beginShape()
        canvas.vertex(a.x, a.y, 0)
        canvas.vertex(b.x, b.y, 0)
        canvas.endShape()
    }

    /// 回した `box(70)` の置き方。`flipped` なら半周回した向き (奥の稜を先に積む交点が出る)。
    private static func placeRotatedBox(_ canvas: Canvas, flipped: Bool) {
        canvas.translate(80, 80, 0)
        canvas.rotateX(0.5)
        canvas.rotateY(0.6 + (flipped ? Float.pi : 0))
    }

    /// 稜線の網の、端を共有しない 2 本の稜が画面で交わる所。いまの変換で `box(size)` の稜を
    /// 画面へ写して求める。`near`・`far` は、その画素へ向かう視線の上にある 2 本の稜の点 (形自身の座標)。
    private struct Crossing {
        var screen: SIMD2<Float>
        var near: SIMD3<Float>
        var far: SIMD3<Float>
    }

    private static func boxCrossings(_ canvas: Canvas, size: Float) -> [Crossing] {
        let h = size / 2
        var corners: [SIMD3<Float>] = []
        for x in [-h, h] { for y in [-h, h] { for z in [-h, h] { corners.append(SIMD3(x, y, z)) } } }
        // 1 つの成分だけが違う角どうしが稜
        var edges: [(Int, Int)] = []
        for i in corners.indices {
            for j in corners.indices where j > i {
                let differing = (0..<3).filter { corners[i][$0] != corners[j][$0] }.count
                if differing == 1 { edges.append((i, j)) }
            }
        }
        func screen(_ p: SIMD3<Float>) -> SIMD2<Float> {
            SIMD2(canvas.screenX(p.x, p.y, p.z), canvas.screenY(p.x, p.y, p.z))
        }
        func depth(_ p: SIMD3<Float>) -> Float { canvas.screenZ(p.x, p.y, p.z) }
        /// 稜の上で、画面の点 `target` に写る点を二分で探す (透視では画面の割合と空間の割合が違う)。
        func point(on edge: (Int, Int), at target: SIMD2<Float>) -> SIMD3<Float> {
            let (a, b) = (corners[edge.0], corners[edge.1])
            let (sa, sb) = (screen(a), screen(b))
            let along = sb - sa
            var (low, high): (Float, Float) = (0, 1)
            for _ in 0..<60 {
                let middle = (low + high) / 2
                let s = screen(a + (b - a) * middle)
                if simd_dot(s - sa, along) < simd_dot(target - sa, along) {
                    low = middle
                } else {
                    high = middle
                }
            }
            return a + (b - a) * ((low + high) / 2)
        }
        var found: [Crossing] = []
        for (m, e) in edges.enumerated() {
            for f in edges[(m + 1)...] {
                let shared = Set([e.0, e.1]).intersection([f.0, f.1])
                guard shared.isEmpty else { continue }
                let (p, p2) = (screen(corners[e.0]), screen(corners[e.1]))
                let (q, q2) = (screen(corners[f.0]), screen(corners[f.1]))
                let r = p2 - p
                let s = q2 - q
                let denominator = r.x * s.y - r.y * s.x
                guard abs(denominator) > 1e-4 else { continue }
                let t = ((q - p).x * s.y - (q - p).y * s.x) / denominator
                let u = ((q - p).x * r.y - (q - p).y * r.x) / denominator
                // 稜の端の近く (角の形と重なる所) は数えない
                guard t > 0.1, t < 0.9, u > 0.1, u < 0.9 else { continue }
                let crossing = p + r * t
                let onE = point(on: e, at: crossing)
                let onF = point(on: f, at: crossing)
                let (near, far) = depth(onE) < depth(onF) ? (onE, onF) : (onF, onE)
                found.append(Crossing(screen: crossing, near: near, far: far))
            }
        }
        return found
    }

    // MARK: - 面

    /// 描き切りのパスの記述は、色の面と同じ標本の数の `stencil8` の型板を、パスごとに 0 から
    /// 始めて捨てる (memoryless)。
    @Test("描き切りのパスは、色の面と同じ標本の数の memoryless な stencil8 の型板を持つ")
    func passCarriesAMemorylessStencil() throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        // 型板を読み書きするのは三角形の経路だけで、それを含む描き切りは 4x で描く
        try canvas.target.prepareMultisample(holding: true)
        for pass in [
            canvas.target.makeRenderPass(clearColor: black, multisampling: .init()),
            canvas.target.makeRenderPass(
                clearColor: nil,
                multisampling: .init(continuingDepth: true, continuingColor: true, keeping: true)),
        ] {
            let color = try #require(pass.colorAttachments[0].texture)
            let stencil = try #require(pass.stencilAttachment)
            let texture = try #require(stencil.texture)
            #expect(texture.pixelFormat == .stencil8)
            #expect(texture.storageMode == .memoryless)
            #expect(texture.sampleCount == color.sampleCount)
            #expect(texture.sampleCount == ShapePipeline.multisampleCount)
            #expect(texture.width == canvas.target.texture.width)
            #expect(texture.height == canvas.target.texture.height)
            #expect(stencil.loadAction == .clear)
            #expect(stencil.clearStencil == 0)
            #expect(stencil.storeAction == .dontCare)
        }
    }

    // MARK: - 折れ目・端・稜の集まる点 (#1561 の条件 1〜3・9)

    @Test("奥行きを持つ閉じた 4 点は、角も 1 回だけ混ぜ、平面の同じ 4 点と同じになる")
    func closedSquareMixesOnce() throws {
        let solid = try translucent { canvas in
            canvas.strokeWeight(20)
            Self.closedSquare(canvas)
        }
        let flat = try translucent { canvas in
            canvas.strokeWeight(20)
            Self.closedSquare(canvas, depth: false)
        }
        #expect(overpainted(solid).count == 0, "重ね塗り \(overpainted(solid).count) 画素")
        #expect(abs(solid[45, 45].premultipliedRed - Self.once) < 0.01, "角 (45, 45) は \(solid[45, 45].premultipliedRed)")
        #expect(overpainted(solid).count == overpainted(flat).count)
        #expect(solid[45, 45].premultipliedRed == flat[45, 45].premultipliedRed)
    }

    @Test("奥行きを持つ開いた 2 点は、丸い端でも 1 回だけ混ぜる")
    func openSegmentMixesOnce() throws {
        let pixels = try translucent { canvas in
            canvas.strokeWeight(20)
            Self.segment(canvas, SIMD2(40, 80), SIMD2(120, 80))
        }
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
        #expect(abs(pixels[44, 80].premultipliedRed - Self.once) < 0.01, "(44, 80) は \(pixels[44, 80].premultipliedRed)")
    }

    @Test("box(80) の稜線は、稜の集まる角も 1 回だけ混ぜ、CPU の帯で組む")
    func boxEdgesMixOnce() throws {
        var gpuBones = 0
        let pixels = try translucent { canvas in
            canvas.strokeWeight(8)
            canvas.translate(80, 80, 0)
            canvas.box(80)
            // 半透明の稜線は GPU の骨を作らない (#1561 の条件 10)
            gpuBones = canvas.batches.filter { $0.strokeGeometry != nil }.count
                + (canvas.openSolid?.strokeGeometry != nil ? 1 : 0)
        }
        #expect(gpuBones == 0)
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    @Test("奥行きを持つ曲線は、刻みの円板どうしを 1 回だけ混ぜる")
    func curveMixesOnce() throws {
        let pixels = try translucent { canvas in
            canvas.strokeWeight(20)
            canvas.beginShape()
            canvas.vertex(20, 120, 0)
            canvas.bezierVertex(40, 20, 120, 20, 140, 120)
            canvas.endShape()
        }
        #expect(overpainted(pixels).count <= 5, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    // MARK: - 稜が画面で交わる所 (#1561 の条件 4・#2183)

    @Test("回した box(70) の稜が画面で交わる所は、どちらの向きでも 1 回だけ混ぜる", arguments: [false, true])
    func crossingEdgesMixOnce(flipped: Bool) throws {
        var crossings: [Crossing] = []
        var gpuBones = 0
        let pixels = try translucent { canvas in
            canvas.strokeWeight(4)
            Self.placeRotatedBox(canvas, flipped: flipped)
            crossings = Self.boxCrossings(canvas, size: 70)
            canvas.box(70)
            gpuBones = canvas.batches.filter { $0.strokeGeometry != nil }.count
                + (canvas.openSolid?.strokeGeometry != nil ? 1 : 0)
        }
        #expect(gpuBones == 0)
        // 起票時の投影の交点 (65.6, 67.3)・(87.0, 98.8) が、求めた交点に入っている
        for expected in [SIMD2<Float>(65.6, 67.3), SIMD2<Float>(87.0, 98.8)] {
            #expect(crossings.contains { simd_distance($0.screen, expected) < 0.2 }, "\(crossings)")
        }
        for crossing in crossings {
            let value = red(pixels, at: crossing.screen)
            #expect(abs(value - Self.once) < 0.01, "交点 \(crossing.screen) は \(value)")
        }
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    /// 交点で、手前と奥の稜の間の奥行きに不透明の小さな形を置いても、交点は手前の稜に隠れる
    /// (#2183 の条件 4)。消し描きが奥行きを書かないと、奥の稜を先に積む向きで交点に奥の稜の奥行きが
    /// 残り、後に置いた形がそこだけ手前の稜を突き抜ける。
    @Test("稜の交点は手前の稜の奥行きを持ち、間に置いた形を隠す", arguments: [false, true])
    func crossingKeepsTheNearerDepth(flipped: Bool) throws {
        var crossings: [Crossing] = []
        let boxOnly = try translucent { canvas in
            canvas.strokeWeight(4)
            Self.placeRotatedBox(canvas, flipped: flipped)
            crossings = Self.boxCrossings(canvas, size: 70)
            canvas.box(70)
        }
        #expect(!crossings.isEmpty)
        for crossing in crossings {
            let withShape = try translucent { canvas in
                canvas.strokeWeight(4)
                Self.placeRotatedBox(canvas, flipped: flipped)
                canvas.box(70)
                let middle = (crossing.near + crossing.far) / 2
                canvas.noStroke()
                canvas.fill(0, 255, 0)
                canvas.translate(middle.x, middle.y, middle.z)
                canvas.box(1.5)
            }
            let x = Int(crossing.screen.x.rounded(.down))
            let y = Int(crossing.screen.y.rounded(.down))
            #expect(withShape[x, y] == boxOnly[x, y], "交点 \(crossing.screen)")
        }
    }

    @Test("ortho で縮んで写る辺の両側も 1 回だけ混ぜる")
    func foreshortenedSidesMixOnce() throws {
        let pixels = try translucent { canvas in
            canvas.ortho()
            canvas.strokeWeight(20)
            canvas.translate(80, 80, 0)
            canvas.rotateX(1.35)
            canvas.beginShape()
            for (x, y) in [(-40, -40), (40, -40), (40, 40), (-40, 40)] as [(Float, Float)] {
                canvas.vertex(x, y, 0)
            }
            canvas.endShape(.close)
        }
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    // MARK: - 図形どうし・塗り

    /// 別々の図形の線どうしは、これまでどおり 2 回混ぜる。探針の 1 点ではなく交わりの全画素を見て、
    /// 消し描きの消し残し (後の図形の印が通らない画素) を拾う。
    @Test("別々の図形の線が交わる所は、全画素で 2 回混ぜる")
    func separateShapesMixTwice() throws {
        let pixels = try translucent { canvas in
            canvas.strokeWeight(10)
            canvas.strokeCap(.square)
            Self.segment(canvas, SIMD2(40, 80), SIMD2(120, 80))
            Self.segment(canvas, SIMD2(80, 40), SIMD2(80, 120))
        }
        #expect(abs(pixels[80, 80].premultipliedRed - Self.twice) < 0.01)
        var wrong: [SIMD2<Int>] = []
        for y in 76..<84 {
            for x in 76..<84 where abs(pixels[x, y].premultipliedRed - Self.twice) >= 0.01 { wrong.append(SIMD2(x, y)) }
        }
        #expect(wrong.isEmpty, "2 回でない交わりの画素: \(wrong)")
        // 交わりの外は 1 回
        #expect(abs(pixels[50, 80].premultipliedRed - Self.once) < 0.01)
        #expect(abs(pixels[80, 50].premultipliedRed - Self.once) < 0.01)
    }

    /// 半透明の線の後に、線を持つ保持した形を透けた色で置くと、同じ列に裏 → 表で描く部品が足される。
    /// 部品を持つ列は区間を割って描く口を通らないので、先に積んだ線が重ねて混ざっていた (反証の指摘)。
    /// 形は前のフレームで作っておく — 同じフレームで記録すると、記録が列を閉じてこの経路を外れる。
    @Test("線の後に、透けた色の保持した形を置いても、先の線は 1 回だけ混ぜる")
    func strokeBeforeTintedRetainedShapeMixesOnce() throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        var made: Shape?
        try canvas.draw {
            made = canvas.createShape {
                // 半透明の線は GPU の骨にならず、置くときに CPU の帯で組み直して同じ列へ差し込む
                canvas.fill(255)
                canvas.stroke(255, 255, 255, 200)
                canvas.strokeWeight(1)
                canvas.box(8)
            }
        }
        let crate = try #require(made)
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            canvas.stroke(255, 0, 0, 128)
            canvas.strokeWeight(20)
            Self.closedSquare(canvas)
            let veil: Float = 0.5
            canvas.shape(
                crate,
                at: [
                    Placement(
                        x: 150, y: 150,
                        fill: Color(premultipliedRed: 0, green: 0, blue: veil, alpha: veil))
                ])
        }
        let pixels = try canvas.target.readPixels()
        #expect(abs(pixels[45, 45].premultipliedRed - Self.once) < 0.01, "角 (45, 45) は \(pixels[45, 45].premultipliedRed)")
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    // MARK: - 保持した形 (#3577・#2183 の条件 2)

    /// 前のフレームで形を記録し、描くフレームでいまの変換のうえに置く。記録と置く描き切りを分けるのは、
    /// 同じフレームで記録すると記録が列を閉じて、置くときの経路の一部を外れるため。
    private func placingRetained(
        sweep: SolidSweepPolicy = .automatic, record: (Canvas) -> Void, place: (Canvas, Shape) -> Void
    ) throws -> (pixels: PixelBuffer, batches: [Canvas.Batch]) {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        canvas.sweepPolicy = sweep
        var made: Shape?
        try canvas.draw { made = canvas.createShape { record(canvas) } }
        let shape = try #require(made)
        var batches: [Canvas.Batch] = []
        try canvas.draw {
            canvas.background(black)
            place(canvas, shape)
            canvas.closeBatch()
            batches = canvas.batches
        }
        return (try canvas.target.readPixels(), batches)
    }

    /// 前の対角 (奥行き 40) と後ろの対角 (奥行き -40) が画面の (80, 80) で交わる、閉じた周
    /// (#2183 の条件 2 の例)。`flipped` なら `rotateY(π)` を前に置き、奥の対角を先に積む。`indexed` なら
    /// 同じ周を `index()` で読む順に並べ、添字の列に積む。
    private static func crossedRing(_ canvas: Canvas, indexed: Bool = false) {
        canvas.beginShape()
        for (x, y, z) in [(-40, -40, 40), (40, 40, 40), (40, -40, -40), (-40, 40, -40)]
            as [(Float, Float, Float)]
        {
            canvas.vertex(x, y, z)
        }
        if indexed { for number in 0..<4 { canvas.index(number) } }
        canvas.endShape(.close)
    }

    @Test("保持した box(70) を置いても、稜が画面で交わる所はどちらの向きでも 1 回だけ混ぜる", arguments: [false, true])
    func retainedBoxCrossingsMixOnce(flipped: Bool) throws {
        var crossings: [Crossing] = []
        let (pixels, _) = try placingRetained(
            record: { canvas in
                canvas.noFill()
                canvas.stroke(255, 0, 0, 128)
                canvas.strokeWeight(4)
                canvas.box(70)
            },
            place: { canvas, crate in
                Self.placeRotatedBox(canvas, flipped: flipped)
                crossings = Self.boxCrossings(canvas, size: 70)
                canvas.shape(crate)
            })
        for expected in [SIMD2<Float>(65.6, 67.3), SIMD2<Float>(87.0, 98.8)] {
            #expect(crossings.contains { simd_distance($0.screen, expected) < 0.2 }, "\(crossings)")
        }
        for crossing in crossings {
            let value = red(pixels, at: crossing.screen)
            #expect(abs(value - Self.once) < 0.01, "交点 \(crossing.screen) は \(value)")
        }
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    /// 奥行きのある `beginShape` の周は、その場でも保持した形でも、前と後ろの対角の交点 (80, 80) を
    /// 向きによらず 1 回だけ混ぜる。保持した形の周は `index()` で添字の列に積み、組み直した線の区間を
    /// 読む順の並びへ写す口も通す。
    @Test(
        "奥行きのある周の対角が画面で交わる所は、その場でも保持した形でも 1 回だけ混ぜる",
        arguments: [false, true], [false, true])
    func crossedRingMixesOnce(retained: Bool, flipped: Bool) throws {
        func orient(_ canvas: Canvas) {
            canvas.translate(80, 80, 0)
            if flipped { canvas.rotateY(Float.pi) }
        }
        let pixels: PixelBuffer
        if retained {
            let placed = try placingRetained(
                record: { canvas in
                    canvas.noFill()
                    canvas.stroke(255, 0, 0, 128)
                    canvas.strokeWeight(10)
                    Self.crossedRing(canvas, indexed: true)
                },
                place: { canvas, ring in
                    orient(canvas)
                    canvas.shape(ring)
                })
            pixels = placed.pixels
            // 保持した周は添字の列に積まれ、区間を読む順の並びで持つ
            #expect(placed.batches.contains { $0.run.isIndexed && !$0.strokeStencilSections.isEmpty })
        } else {
            pixels = try translucent { canvas in
                canvas.strokeWeight(10)
                orient(canvas)
                Self.crossedRing(canvas)
            }
        }
        #expect(abs(pixels[80, 80].premultipliedRed - Self.once) < 0.01, "交点 (80, 80) は \(pixels[80, 80].premultipliedRed)")
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    @Test("読み込んだモデルの稜線も、その場でも保持した形でも 1 回だけ混ぜる", arguments: [false, true])
    func modelEdgesMixOnce(retained: Bool) throws {
        func orient(_ canvas: Canvas) {
            // 整えたモデルはいちばん長い辺が面の半分 (80) になる (`loadModel` の `normalize`)
            canvas.translate(80, 80, 0)
            canvas.rotateX(0.4)
            canvas.rotateY(0.7)
        }
        let pixels: PixelBuffer
        if retained {
            pixels = try placingRetained(
                record: { canvas in
                    canvas.noFill()
                    canvas.stroke(255, 0, 0, 128)
                    canvas.strokeWeight(8)
                    if let pyramid = try? canvas.loadModel(ModelFixture.pyramid) { canvas.model(pyramid) }
                },
                place: { canvas, made in
                    orient(canvas)
                    canvas.shape(made)
                }
            ).pixels
        } else {
            let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
            let pyramid = try canvas.loadModel(ModelFixture.pyramid)
            try canvas.draw {
                canvas.background(black)
                canvas.noFill()
                canvas.stroke(255, 0, 0, 128)
                canvas.strokeWeight(8)
                orient(canvas)
                canvas.model(pyramid)
            }
            pixels = try canvas.target.readPixels()
        }
        #expect(!painted(pixels).isEmpty)
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    /// 鏡映した置き場所では、焼いた三角形の巻き方を戻す (``Canvas/reverseTriangles(in:from:)``)。
    /// 区間は三角形の並びの中で動かないので、そのまま 1 回だけ混ぜる。
    @Test("鏡映して置いた保持した形の線も 1 回だけ混ぜる")
    func mirroredRetainedBoxMixesOnce() throws {
        let (pixels, _) = try placingRetained(
            record: { canvas in
                canvas.noFill()
                canvas.stroke(255, 0, 0, 128)
                canvas.strokeWeight(8)
                canvas.box(80)
            },
            place: { canvas, crate in
                canvas.translate(80, 80, 0)
                canvas.scale(-1, 1, 1)
                canvas.shape(crate)
            })
        #expect(!painted(pixels).isEmpty)
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    /// 半透明の塗りと半透明の線を持つ保持した箱を 2 か所に置く (#3577 の条件 4)。塗りの裏 → 表は
    /// 部品の描き方 (``Canvas/Batch/backFaceParts``) で、線の区間は同じ列の部品の外で 1 回だけ混ぜる。
    /// 塗りは青だけ・線は赤だけなので、赤で線の回数を、青で塗りの順を読める。`.always` は、裏 → 表の描き方を
    /// 1 回のインスタンス描画に畳む口 (``SolidSweep``) を費用によらず使う方針で、区間を持つ列は畳まずに描く。
    @Test(
        "半透明の塗りと線を持つ保持した箱を 2 か所に置いても、線は 1 回・塗りは裏 → 表のまま",
        arguments: [SolidSweepPolicy.automatic, .always])
    func retainedTranslucentBoxesKeepFillOrder(sweep: SolidSweepPolicy) throws {
        func picture(stroked: Bool) throws -> (pixels: PixelBuffer, batches: [Canvas.Batch]) {
            try placingRetained(
                sweep: sweep,
                record: { canvas in
                    canvas.fill(0, 0, 255, 128)
                    if stroked {
                        canvas.stroke(255, 0, 0, 128)
                        canvas.strokeWeight(6)
                    } else {
                        canvas.noStroke()
                    }
                    canvas.box(44)
                },
                place: { canvas, crate in
                    canvas.rotateX(0.5)
                    canvas.rotateY(0.6)
                    canvas.shape(crate, at: [Placement(x: 45, y: 70), Placement(x: 115, y: 70)])
                })
        }
        let stroked = try picture(stroked: true)
        let bare = try picture(stroked: false)
        #expect(stroked.batches.contains { $0.drawsBackThenFront && !$0.strokeStencilSections.isEmpty })
        #expect(!painted(stroked.pixels).isEmpty)
        #expect(overpainted(stroked.pixels).count == 0, "重ね塗り \(overpainted(stroked.pixels).count) 画素")
        // 線の無い所の塗りは、線を持たない同じ箱と画素で一致する (裏 → 表の順が崩れていない)
        let strokePixels = painted(stroked.pixels)
        var differing = 0
        var compared = 0
        for y in 0..<160 {
            for x in 0..<160 where !strokePixels.contains(SIMD2(x, y)) && bare.pixels[x, y].premultipliedBlue > 0.05 {
                compared += 1
                if abs(stroked.pixels[x, y].premultipliedBlue - bare.pixels[x, y].premultipliedBlue) > 1e-4 { differing += 1 }
            }
        }
        #expect(compared > 500)
        #expect(differing == 0, "塗りの違う画素 \(differing) / \(compared)")
    }

    // MARK: - shader() を付けた線 (#2184)

    /// 断片が `in.color * 0.5` を返す線。色は不透明の赤で、混ぜる量は `stroke(255, 0, 0, 128)` と同じ。
    private func halved(_ body: (Canvas) -> Void) throws -> PixelBuffer {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        let shader = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return in.color * 0.5; }")
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            canvas.stroke(255, 0, 0)
            canvas.shader(shader)
            body(canvas)
        }
        return try canvas.target.readPixels()
    }

    @Test("半透明を返す断片の閉じた 4 点は、角も 1 回だけ混ぜ、平面の同じ 4 点と同じになる")
    func shadedSquareMixesOnce() throws {
        let solid = try halved { canvas in
            canvas.strokeWeight(20)
            Self.closedSquare(canvas)
        }
        let flat = try halved { canvas in
            canvas.strokeWeight(20)
            Self.closedSquare(canvas, depth: false)
        }
        #expect(overpainted(solid).count == 0, "重ね塗り \(overpainted(solid).count) 画素")
        for (x, y) in [(45, 45), (115, 115), (80, 45)] {
            #expect(abs(solid[x, y].premultipliedRed - Self.once) < 0.01, "(\(x), \(y)) は \(solid[x, y].premultipliedRed)")
            #expect(solid[x, y].premultipliedRed == flat[x, y].premultipliedRed, "(\(x), \(y)) が平面と違う")
        }
        #expect(overpainted(flat).count == 0)
    }

    @Test("半透明を返す断片の box(80) の稜線も、稜の集まる角を 1 回だけ混ぜる")
    func shadedBoxMixesOnce() throws {
        let pixels = try halved { canvas in
            canvas.strokeWeight(8)
            canvas.translate(80, 80, 0)
            canvas.box(80)
        }
        #expect(!painted(pixels).isEmpty)
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    @Test("半透明を返す断片でも、別々の図形の線が交わる所は 2 回混ぜる")
    func shadedSeparateShapesMixTwice() throws {
        let pixels = try halved { canvas in
            canvas.strokeWeight(10)
            canvas.strokeCap(.square)
            Self.segment(canvas, SIMD2(40, 80), SIMD2(120, 80))
            Self.segment(canvas, SIMD2(80, 40), SIMD2(80, 120))
        }
        #expect(abs(pixels[80, 80].premultipliedRed - 0.617) < 0.01, "交点 (80, 80) は \(pixels[80, 80].premultipliedRed)")
    }

    /// 断片が `discard_fragment()` で捨てた画素には、線は奥行きも書かない (反証 #2)。消し描きを組み込みの断片で
    /// 描くと、捨てた画素にも線の奥行きが残り、後に奥へ置いた形がそこだけ隠れる。消し描きは列と同じ断片で組む
    /// (``ShapePipeline/makeStrokeEraseState(fragmentLibrary:label:vertexFunctionName:sampleCount:)``)。
    @Test("断片が捨てた画素には、線の奥行きも残らない")
    func discardedStrokeLeavesNoDepth() throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        // 左半分を捨てる。残る右半分は 1 回だけ混ぜる
        let shader = try canvas.makeShader(
            """
            float4 paint(Fragment in, Values values) {
                if (in.place.x < 0.5) { discard_fragment(); }
                return in.color * 0.5;
            }
            """)
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            canvas.stroke(255, 0, 0)
            canvas.strokeWeight(20)
            canvas.shader(shader)
            Self.closedSquare(canvas)
            canvas.resetShader()
            // 線より奥に、不透明の緑の板を全面に置く
            canvas.noStroke()
            canvas.fill(0, 255, 0)
            canvas.translate(80, 80, -10)
            canvas.box(160, 160, 1)
        }
        let pixels = try canvas.target.readPixels()
        // 捨てた左の辺は、奥の板が見える
        #expect(pixels[40, 80].premultipliedGreen > 0.9, "左の辺 (40, 80) は \(pixels[40, 80])")
        // 残した右の辺は、線が板を隠す (奥行きを書いている)
        #expect(pixels[120, 80].premultipliedGreen < 0.1, "右の辺 (120, 80) は \(pixels[120, 80])")
        #expect(abs(pixels[120, 80].premultipliedRed - Self.once) < 0.01, "右の辺 (120, 80) は \(pixels[120, 80].premultipliedRed)")
    }

    // MARK: - 細い線 (#3578・#2185)

    /// 描く画素で 1 画素より細い不透明の赤の線 (`strokeWeight(0.5)`・被覆 0.5) で描き、絵と閉じた列を返す。
    /// 1 回混ぜると線形の赤が 0.411 前後、2 回で 0.5 を超える。
    ///
    /// **形は平行投影の正面から見て、画面の稜をどれも軸に沿わせる。** 細い線の帯は画面の向きで広げ、斜めの帯は
    /// 被覆が 0.5 より大きい (45° で約 0.71・#3734) ので、斜めの稜があると 1 回でも 0.5 を超える。
    private func thin(_ body: (Canvas) -> Void) throws -> (pixels: PixelBuffer, batches: [Canvas.Batch]) {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        var batches: [Canvas.Batch] = []
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            canvas.stroke(255, 0, 0)
            canvas.strokeWeight(0.5)
            body(canvas)
            canvas.closeBatch()
            batches = canvas.batches
        }
        return (try canvas.target.readPixels(), batches)
    }

    /// 細い線が塗った画素がどれも 1 回だけ混ぜた値 (0.411 ± 0.01) か。外れた画素を返す。
    private func notOnce(_ pixels: PixelBuffer) -> [SIMD2<Int>] {
        painted(pixels).filter { abs(pixels[$0.x, $0.y].premultipliedRed - 0.411) >= 0.01 }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }

    @Test("細い不透明の線の box(80) は、GPU で広げる骨のまま、稜の集まる角も 1 回だけ混ぜる")
    func thinBoxMixesOnceOnTheBone() throws {
        let (pixels, batches) = try thin { canvas in
            canvas.ortho()
            canvas.translate(80, 80, 0)
            canvas.box(80)
        }
        #expect(batches.compactMap(\.strokeGeometry).count == 1)
        #expect(!painted(pixels).isEmpty)
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
        #expect(notOnce(pixels).isEmpty, "1 回でない画素 \(notOnce(pixels).prefix(8))")
    }

    @Test("保持した形の細い線も、骨の経路で 1 回だけ混ぜる")
    func thinRetainedBoxMixesOnceOnTheBone() throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        var made: Shape?
        try canvas.draw {
            made = canvas.createShape {
                canvas.noFill()
                canvas.stroke(255, 0, 0)
                canvas.strokeWeight(0.5)
                canvas.box(80)
            }
        }
        let crate = try #require(made)
        var bones = 0
        try canvas.draw {
            canvas.background(black)
            canvas.ortho()
            canvas.translate(80, 80, 0)
            canvas.shape(crate)
            canvas.closeBatch()
            bones = canvas.batches.compactMap(\.strokeGeometry).count
        }
        let pixels = try canvas.target.readPixels()
        #expect(bones == 1)
        #expect(!painted(pixels).isEmpty)
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    @Test("細い線の CPU の帯 (奥行きを持つ閉じた 4 点・丸い折れ目の箱) も、角を 1 回だけ混ぜる", arguments: [false, true])
    func thinCPUBandsMixOnce(roundBox: Bool) throws {
        let (pixels, batches) = try thin { canvas in
            if roundBox {
                // 丸い折れ目の稜線は GPU に乗らず、CPU の帯で組む
                canvas.strokeJoin(.round)
                canvas.ortho()
                canvas.translate(80, 80, 0)
                canvas.box(80)
            } else {
                Self.closedSquare(canvas)
            }
        }
        #expect(batches.compactMap(\.strokeGeometry).isEmpty)
        #expect(!painted(pixels).isEmpty)
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    /// 保持した形の CPU の帯 (骨に乗らない丸い折れ目の稜線) も、置くときに組み直して 1 回だけ混ぜる (段 3 の反証 #4)。
    @Test("保持した形の細い CPU の帯も、組み直して 1 回だけ混ぜる")
    func thinRetainedCPUBandMixesOnce() throws {
        let (pixels, batches) = try placingRetained(
            record: { canvas in
                canvas.noFill()
                canvas.stroke(255, 0, 0)
                canvas.strokeWeight(0.5)
                canvas.strokeJoin(.round)
                canvas.box(80)
            },
            place: { canvas, crate in
                canvas.ortho()
                canvas.translate(80, 80, 0)
                canvas.shape(crate)
            })
        #expect(batches.compactMap(\.strokeGeometry).isEmpty)
        #expect(!painted(pixels).isEmpty)
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    /// 斜めの稜でも 1 回だけ混ぜる (#3734 の反証 #5)。細い線の帯は画面の向きで広げ、被覆は 45° でいちばん大きい
    /// (約 0.71)。1 回だけ混ぜた画素は、重なりの無い 45° の細い線 1 本の値を越えない。2 回混ぜた画素 (被覆 0.5 以上を
    /// 2 回) はそれを越える。透視の箱は稜の向きがまちまちで、稜の集まる角で片が重なる。丸い折れ目の箱は CPU の帯で組む。
    @Test("斜めの細い稜も、稜の集まる角を 1 回だけ混ぜる", arguments: [false, true], [false, true])
    func thinObliqueBoxMixesOnce(roundJoin: Bool, turned: Bool) throws {
        let single = try thin { canvas in
            canvas.strokeCap(.square)
            canvas.translate(80, 80, 0)
            canvas.rotate(Float.pi / 4)
            canvas.beginShape()
            canvas.vertex(-40, 0, 0)
            canvas.vertex(40, 0, 0)
            canvas.endShape()
        }.pixels
        // 1 回だけ混ぜた値: 45° の帯の被覆 (太さ 0.5 / cos 45°) × 線形の赤 0.8225。45° の帯は画素を斜めに切るので、
        // 描いた線の画素が帯に丸ごと入るとは限らず、いちばん明るい画素からは読まない
        let ceiling = 0.8225 * 0.5 * Float(2).squareRoot()
        let drawn = painted(single).map { single[$0.x, $0.y].premultipliedRed }.max() ?? 0
        let (pixels, batches) = try thin { canvas in
            if roundJoin { canvas.strokeJoin(.round) }
            canvas.translate(80, 80, 0)
            if turned {
                canvas.rotateX(0.5)
                canvas.rotateY(0.6)
            }
            canvas.box(80)
        }
        #expect(batches.compactMap(\.strokeGeometry).count == (roundJoin ? 0 : 1))
        let brighter = painted(pixels).filter { pixels[$0.x, $0.y].premultipliedRed > ceiling + 0.005 }
        #expect(drawn > 0.4 && drawn <= ceiling + 0.005, "45° の線 1 本の画素の最大 \(drawn) が式 \(ceiling) と合わない")
        #expect(brighter.isEmpty, "45° の線 1 本の値 \(ceiling) を越える画素 \(brighter.count)")
    }

    /// 曲線の刻みの継ぎ目に置く円板は、帯からはみ出さない (#3734 の反証 #1)。まっすぐな 3 次の曲線は、刻みの
    /// 継ぎ目に円板を置くだけで、同じ 2 点の線と同じ画素を塗る。置く位置を 1/8 画素ずつ 8 通りにずらして見る。円板を線に垂直に 1 へ広げたままだと、
    /// 斜めの細い帯 (半幅 0.35) から円板 (半径 0.5) がはみ出して画素が増える。
    @Test("斜めのまっすぐな細い曲線は、同じ 2 点の線と同じ画素を塗る", arguments: [Float(0.5), 1])
    func thinDiagonalCurveMatchesItsLine(density: Float) throws {
        for step in 0..<8 {
            let shift = Float(step) / 8
            let line = try picture(curve: false, shift: shift)
            let curve = try picture(curve: true, shift: shift)
            #expect(!painted(line).isEmpty)
            // 線の端は、列の境目で切る 2 点の線と切らない曲線とで形が違う。円板を見るのは端から 2 画素より内側
            let extra = painted(curve).subtracting(painted(line)).filter { pixel in
                let along = (Float(pixel.x + pixel.y) + 1 - (160 + shift) * density) / Float(2).squareRoot()
                return abs(along) < 40 * density - 2
            }
            #expect(extra.isEmpty, "ずらし \(shift): 曲線だけが塗った画素 \(extra.count)")
        }
        func picture(curve: Bool, shift: Float) throws -> PixelBuffer {
            let gpu = try RenderDevice()
            let output = try RenderTarget(gpu: gpu, width: 160, height: 160)
            let canvas = try Canvas(output: output, gpu: gpu, pixelDensity: density, upscale: .spatial)
            let body: () -> Void = {
                canvas.background(black)
                canvas.noFill()
                canvas.stroke(255, 0, 0)
                canvas.strokeWeight(0.5 / density)
                canvas.strokeCap(.square)
                canvas.curveDetail(64)
                canvas.translate(80, 80 + shift, 0)
                canvas.rotate(Float.pi / 4)
                canvas.beginShape()
                canvas.vertex(-40, 0, 0)
                if curve {
                    canvas.bezierVertex(-15, 0, 15, 0, 40, 0)
                } else {
                    canvas.vertex(40, 0, 0)
                }
                canvas.endShape()
            }
            try canvas.draw(body)
            return try canvas.target.readPixels()
        }
    }

    /// 細い点 1 つは画面の軸に沿った正方形 1 枚で、片が重ならない。区間にすると描く呼び出しが増えるだけなので
    /// 入れない (段 3 の反証 #2)。
    @Test("細い不透明の点 1 つは、区間を持たない")
    func thinLonePointHasNoSection() throws {
        let (pixels, batches) = try thin { canvas in
            canvas.point(80, 80, 0)
        }
        #expect(!painted(pixels).isEmpty)
        #expect(batches.allSatisfy { $0.strokeStencilSections.isEmpty })
    }

    @Test("読み込んだモデルの細い稜線も、骨の経路で 1 回だけ混ぜる")
    func thinModelMixesOnceOnTheBone() throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        let cube = try canvas.loadModel(ModelFixture.cube)
        var bones = 0
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            canvas.stroke(255, 0, 0)
            canvas.strokeWeight(0.5)
            canvas.ortho()
            canvas.translate(80, 80, 0)
            canvas.model(cube)
            canvas.closeBatch()
            bones = canvas.batches.compactMap(\.strokeGeometry).count
        }
        let pixels = try canvas.target.readPixels()
        #expect(bones == 1)
        #expect(!painted(pixels).isEmpty)
        #expect(overpainted(pixels).count == 0, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    /// 別々の図形の細い線どうしは 2 回混ぜる (#2185 の条件 3)。同じ骨の線が続いても、区間は図形ごとに切る。
    /// 2 回混ぜた画素は、それぞれの箱だけを描いたときに両方が塗った画素の中にだけあり、そこに確かにある
    /// (両方が塗った画素のうち、後の箱の稜が奥で奥行きに落ちる所は 1 回のまま)。区間を図形をまたいで
    /// まとめると、両方が塗った画素も 1 回になる。
    @Test("細い線の別々の箱どうしが交わる所は、2 回混ぜる")
    func thinSeparateBoxesMixTwice() throws {
        func boxes(_ which: Set<Int>) throws -> PixelBuffer {
            try thin { canvas in
                canvas.ortho()
                for (index, offset) in [(0, Float(70)), (1, Float(90))] where which.contains(index) {
                    canvas.push()
                    canvas.translate(offset, offset, 0)
                    canvas.box(80)
                    canvas.pop()
                }
            }.pixels
        }
        let both = try boxes([0, 1])
        let shared = painted(try boxes([0])).intersection(painted(try boxes([1])))
        let twice = Set(overpainted(both))
        #expect(!shared.isEmpty)
        #expect(!twice.isEmpty, "両方が塗った \(shared.count) 画素のどれも 2 回混ぜていない")
        #expect(twice.isSubset(of: shared), "片方だけが塗った画素の 2 回 \(twice.subtracting(shared).count)")
    }

    // MARK: - 範囲の外

    /// 勾配の塗りは面が持つ断片で塗るが、線は色のまま出すので、不透明の線は型板を通さない (反証 #1)。
    @Test("勾配で塗った立体の不透明の線は、区間を持たない")
    func gradientFillOpaqueStrokeHasNoSection() throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        var sections = -1
        try canvas.draw {
            canvas.background(black)
            canvas.fill(
                .linearGradient(
                    (.linear(red: 1, green: 0, blue: 0), 0), (.linear(red: 0, green: 0, blue: 1), 1),
                    from: [0, 0], to: [160, 0]))
            canvas.stroke(255, 255, 255)
            canvas.strokeWeight(8)
            canvas.translate(80, 80, 0)
            canvas.rotateX(0.4)
            canvas.box(60)
            canvas.closeBatch()
            sections = canvas.batches.reduce(0) { $0 + $1.strokeStencilSections.count }
        }
        #expect(sections == 0)
    }

    /// `replace` の太い線 (被覆 1) は下地を読まず、重ねても同じ色に置き換わるので型板を通さない
    /// (#3577 の完了条件 6 の差し替え・2026-11-03)。下地を読む細い線は段 3 (#3578) で入る。
    @Test("replace の太い立体の線は、区間を持たない")
    func replacedStrokeHasNoSection() throws {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        var sections = -1
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            canvas.blendMode(.replace)
            canvas.stroke(255, 0, 0, 128)
            canvas.strokeWeight(8)
            canvas.translate(80, 80, 0)
            canvas.box(80)
            canvas.closeBatch()
            sections = canvas.batches.reduce(0) { $0 + $1.strokeStencilSections.count }
        }
        #expect(sections == 0)
    }

    @Test("不透明の塗りの箱でも、線は 1 回だけ混ぜて、手前の線が欠けない", arguments: [false, true])
    func filledBoxKeepsItsStroke(flipped: Bool) throws {
        func picture(alpha: Float) throws -> PixelBuffer {
            try render { canvas in
                canvas.fill(0, 0, 255)
                canvas.stroke(255, 0, 0, alpha)
                canvas.strokeWeight(12)
                Self.placeRotatedBox(canvas, flipped: flipped)
                canvas.box(70)
            }
        }
        let translucent = try picture(alpha: 128)
        let opaque = try picture(alpha: 255)
        #expect(overpainted(translucent).count == 0, "重ね塗り \(overpainted(translucent).count) 画素")
        // 半透明の線が塗る画素は、不透明の線が塗る画素と同じ (欠けもはみ出しも無い)
        let missing = painted(opaque).subtracting(painted(translucent))
        let extra = painted(translucent).subtracting(painted(opaque))
        #expect(missing.isEmpty, "欠けた画素 \(missing.count)")
        #expect(extra.isEmpty, "はみ出た画素 \(extra.count)")
    }
}
