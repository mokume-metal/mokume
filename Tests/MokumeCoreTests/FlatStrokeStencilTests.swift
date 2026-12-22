// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import simd
import Testing

@testable import MokumeCore

/// 平面の半透明の線は、1 つの図形 (原始形 1 つ = 外周 + 穴 + 破線の片) の線全体を型板で 1 回だけ混ぜる
/// ([#3579]・[ADR-0046])。GPU を要する。
///
/// 面は 160×160 の黒地で、線は `stroke(255, 0, 0, 128)`。1 回混ぜると線形の赤が 0.413、2 回で 0.618 に
/// なる。「重ね塗りの画素」は赤が 0.5 を超える画素とする。
///
/// [#3579]: https://github.com/mokume-metal/mokume/issues/3579
/// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
@Suite(
    "平面の線の型板",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct FlatStrokeStencilTests {
    private let black = Color.linear(red: 0, green: 0, blue: 0)

    /// 平面の列ごとの区間の数を持ち出す箱。
    final class Box { var counts: [Int] = [] }

    private static let once: Float = 0.413
    private static let twice: Float = 0.618

    /// 素通しの断片。組み込みの断片と同じ色を出すが、`shader()` が効くので三角形の経路へ落ちる。
    private static let passThrough = "float4 paint(Fragment in, Values values) { return in.color; }"

    /// 黒地に `noFill()` で描いて、線形の画素を読む。`sections` には、描き終えた時点の平面の列が持つ
    /// 区間の数を列ごとに入れる。
    private func render(
        shaded: Bool = false, sections: Box? = nil, _ body: (Canvas) -> Void
    ) throws -> PixelBuffer {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        var failure: (any Error)?
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            if shaded {
                do { canvas.shader(try canvas.makeShader(Self.passThrough)) } catch { failure = error }
            }
            body(canvas)
            canvas.closeBatch()
            sections?.counts = canvas.batches.filter { $0.source == .flat }.map(\.strokeStencilSections.count)
        }
        if let failure { throw failure }
        return try canvas.target.readPixels()
    }

    private func translucent(
        shaded: Bool = false, sections: Box? = nil, _ body: (Canvas) -> Void
    ) throws -> PixelBuffer {
        try render(shaded: shaded, sections: sections) { canvas in
            canvas.stroke(255, 0, 0, 128)
            body(canvas)
        }
    }

    private func overpainted(_ pixels: PixelBuffer) -> [SIMD2<Int>] {
        var found: [SIMD2<Int>] = []
        for y in 0..<pixels.height {
            for x in 0..<pixels.width where pixels[x, y].premultipliedRed > 0.5 { found.append(SIMD2(x, y)) }
        }
        return found
    }

    private func painted(_ pixels: PixelBuffer) -> Set<SIMD2<Int>> {
        var found: Set<SIMD2<Int>> = []
        for y in 0..<pixels.height {
            for x in 0..<pixels.width where pixels[x, y].premultipliedRed > 0.05 { found.insert(SIMD2(x, y)) }
        }
        return found
    }

    /// #2209 の完了条件 1 の開いた折れ線。(80, 80) で自分と交わる。
    private static func crossingPolyline(_ canvas: Canvas) {
        canvas.strokeWeight(10)
        canvas.strokeCap(.round)
        canvas.beginShape()
        canvas.vertex(20, 20)
        canvas.vertex(140, 140)
        canvas.vertex(140, 20)
        canvas.vertex(20, 140)
        canvas.endShape()
    }

    // MARK: - 条件 1: 自己交差

    @Test("自分と交わる開いた折れ線は、交点も 1 回だけ混ぜる", arguments: [false, true])
    func selfCrossingMixesOnce(shaded: Bool) throws {
        let pixels = try translucent(shaded: shaded, Self.crossingPolyline)
        #expect(abs(pixels[80, 80].premultipliedRed - Self.once) <= 0.01, "交点: \(pixels[80, 80].premultipliedRed)")
        #expect(overpainted(pixels).isEmpty, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    // MARK: - 条件 2: 別々の図形

    /// 探針の 1 点ではなく交わりの全画素を見て、消し描きの消し残しを拾う。
    @Test("別々の図形の線が交わる所は、全画素で 2 回混ぜる")
    func separateFiguresMixTwice() throws {
        let pixels = try translucent { canvas in
            canvas.strokeWeight(10)
            canvas.strokeCap(.square)
            for (a, b) in [(SIMD2<Float>(40, 80), SIMD2<Float>(120, 80)), (SIMD2(80, 40), SIMD2(80, 120))] {
                canvas.beginShape()
                canvas.vertex(a.x, a.y)
                canvas.vertex(b.x, b.y)
                canvas.endShape()
            }
        }
        var wrong: [SIMD2<Int>] = []
        for y in 76..<84 {
            for x in 76..<84 where abs(pixels[x, y].premultipliedRed - Self.twice) >= 0.01 { wrong.append(SIMD2(x, y)) }
        }
        #expect(wrong.isEmpty, "2 回でない交わりの画素: \(wrong)")
        #expect(abs(pixels[50, 80].premultipliedRed - Self.once) <= 0.01)
        #expect(abs(pixels[80, 50].premultipliedRed - Self.once) <= 0.01)
    }

    // MARK: - 条件 3: 原始形 1 つ

    /// 丸い端は破線の両側へ太さの半分ずつはみ出す。間隔 (4) が太さ (10) より狭いので、隣の片に食い込む。
    @Test("破線の点どうしの食い込みは 1 回だけ混ぜる", arguments: [false, true])
    func bitingDashesMixOnce(rect: Bool) throws {
        let pixels = try translucent { canvas in
            canvas.strokeWeight(10)
            canvas.strokeCap(.round)
            canvas.strokeDash(12, 4)
            if rect {
                canvas.rect(30, 30, 100, 100)
            } else {
                canvas.beginShape()
                canvas.vertex(20, 80)
                canvas.vertex(140, 80)
                canvas.endShape()
            }
        }
        #expect(!painted(pixels).isEmpty)
        #expect(overpainted(pixels).isEmpty, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    /// 穴の周が外周の線に太さより近いので、2 本の線の帯が重なる。
    @Test("外周と穴の線が接する所は 1 回だけ混ぜる")
    func outerAndHoleMixOnce() throws {
        let pixels = try translucent { canvas in
            canvas.strokeWeight(10)
            canvas.beginShape()
            canvas.vertex(30, 30)
            canvas.vertex(130, 30)
            canvas.vertex(130, 130)
            canvas.vertex(30, 130)
            canvas.beginContour()
            canvas.vertex(36, 36)
            canvas.vertex(36, 124)
            canvas.vertex(124, 124)
            canvas.vertex(124, 36)
            canvas.endContour()
            canvas.endShape(.close)
        }
        #expect(abs(pixels[33, 80].premultipliedRed - Self.once) <= 0.01, "外周と穴の間: \(pixels[33, 80].premultipliedRed)")
        #expect(overpainted(pixels).isEmpty, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    /// 1 つの `beginShape(.quads)` の四角は 1 枚ずつ別の図形。辺の交わる 4 点 (砂時計) 2 枚を横にずらして
    /// 重ね、1 枚目の右の辺と 2 枚目の斜めの辺が交わる (100, 70) を見る。どちらの枚の交点からも太さより離れている。
    @Test("1 つの beginShape(.quads) の四角 2 枚は別々の図形で、重なりを 2 回混ぜる")
    func quadsOfOneShapeStaySeparate() throws {
        let sections = Box()
        let pixels = try translucent(sections: sections) { canvas in
            canvas.strokeWeight(6)
            canvas.beginShape(.quads)
            for shift in [Float(0), 30] {
                canvas.vertex(20 + shift, 20)
                canvas.vertex(100 + shift, 100)
                canvas.vertex(100 + shift, 20)
                canvas.vertex(20 + shift, 100)
            }
            canvas.endShape()
        }
        #expect(abs(pixels[100, 70].premultipliedRed - Self.twice) <= 0.01, "2 枚の重なり: \(pixels[100, 70].premultipliedRed)")
        #expect(abs(pixels[60, 60].premultipliedRed - Self.once) <= 0.01, "1 枚目の交点: \(pixels[60, 60].premultipliedRed)")
        #expect(abs(pixels[90, 60].premultipliedRed - Self.once) <= 0.01, "2 枚目の交点: \(pixels[90, 60].premultipliedRed)")
        #expect(sections.counts == [2], "区間: \(sections.counts)")
    }

    // MARK: - 条件 4・5: 型板に載せる線と載せない線

    /// 不透明の線は重ねても同じ色なので型板を通さない (描く呼び出しを増やさない)。
    @Test("不透明の線は区間を持たない")
    func opaqueStrokesTakeNoSection() throws {
        let sections = Box()
        _ = try render(sections: sections) { canvas in
            canvas.stroke(255, 0, 0)
            Self.crossingPolyline(canvas)
        }
        #expect(sections.counts == [0], "区間: \(sections.counts)")
    }

    /// 被覆 1 の `.replace` の線は、片を重ねても同じ値を書くので型板に載せない (#3579 の条件 5 の差し替え・
    /// 2026-11-03)。塗る画素は不透明の線と同じ集合で、色は一様。
    @Test("置き換えの線は区間を持たず、塗る画素は不透明の線と同じ")
    func replaceStrokesTakeNoSection() throws {
        let sections = Box()
        let replaced = try translucent(sections: sections) { canvas in
            canvas.blendMode(.replace)
            Self.crossingPolyline(canvas)
        }
        let opaque = try render { canvas in
            canvas.stroke(255, 0, 0)
            Self.crossingPolyline(canvas)
        }
        #expect(sections.counts == [0], "区間: \(sections.counts)")
        #expect(painted(replaced) == painted(opaque))
        #expect(abs(replaced[80, 80].premultipliedRed - replaced[30, 30].premultipliedRed) < 0.002)
    }

    // MARK: - 1 つの領域として引ける輪郭

    /// 矩形・楕円・弧は引き算で既に線全体が 1 回になるので、型板に載せずに引き算のまま積む。畳める形は
    /// 雛形が引き算で積むので、1 つ目を直に描くときも同じ積み方でないと、畳むかどうかで頂点の数と縁の
    /// 画素が変わる (`FlatInstancingTests`)。
    @Test("断片の効いた矩形と円は区間を持たず、角も刻みの継ぎ目も 1 回だけ混ぜる")
    func oneRegionOutlinesStayCarved() throws {
        let sections = Box()
        let pixels = try translucent(shaded: true, sections: sections) { canvas in
            canvas.strokeWeight(10)
            canvas.rect(20, 20, 40, 40)
            canvas.circle(110, 110, 50)
        }
        #expect(sections.counts.allSatisfy { $0 == 0 }, "区間: \(sections.counts)")
        #expect(abs(pixels[20, 40].premultipliedRed - Self.once) <= 0.01)
        #expect(overpainted(pixels).isEmpty, "重ね塗り \(overpainted(pixels).count) 画素")
    }

    /// 1 つの領域の輪郭も、破線なら片どうしが食い込むので型板に載る。
    @Test("破線の矩形は区間を持つ")
    func dashedRectTakesASection() throws {
        let sections = Box()
        _ = try translucent(shaded: true, sections: sections) { canvas in
            canvas.strokeWeight(10)
            canvas.strokeDash(12, 4)
            canvas.rect(20, 20, 100, 100)
        }
        #expect(sections.counts == [1], "区間: \(sections.counts)")
    }

    // MARK: - 細い線 (#1948)

    /// 細かさ 0.5 の面に描いて、描く画素 (80×80) を読む。既定の `strokeWeight(1)` は描く画素で 0.5 の細い線に
    /// なり、描く画素 1 つの太さへ広げて被覆を掛ける (#1637)。
    private func renderThin(
        shaded: Bool = false, sections: Box, _ body: (Canvas) -> Void
    ) throws -> PixelBuffer {
        let gpu = try RenderDevice()
        let output = try RenderTarget(gpu: gpu, width: 160, height: 160)
        let canvas = try Canvas(output: output, gpu: gpu, pixelDensity: 0.5, upscale: .spatial)
        let shader = shaded ? try canvas.makeShader(Self.passThrough) : nil
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            canvas.strokeWeight(1)
            if let shader { canvas.shader(shader) }
            body(canvas)
            canvas.closeBatch()
            sections.counts = canvas.batches.filter { $0.source == .flat }.map(\.strokeStencilSections.count)
        }
        return try canvas.target.readPixels()
    }

    /// 赤の値の種類 (0.002 刻みに丸める)。塗られていない画素は数えない。
    private func redLevels(_ pixels: PixelBuffer) -> Set<Int> {
        var levels: Set<Int> = []
        for y in 0..<pixels.height {
            for x in 0..<pixels.width where pixels[x, y].premultipliedRed > 0.02 {
                levels.insert(Int((pixels[x, y].premultipliedRed / 0.002).rounded()))
            }
        }
        return levels
    }

    /// 描く画素で太さ 0.5 の線を `stroke(255, 0, 0, alpha)` で 1 回だけ混ぜた、線形の赤 (帯に丸ごと入る標本の値)。
    /// 向き `direction` の細い帯の被覆は、列 (行) が元の帯を切る長さ = 0.5 / cos (近いほうの軸との角) である (#2172)。
    private static func thinInk(alpha: Float, along direction: SIMD2<Float>) -> Float {
        let ink: Float = alpha == 255 ? 0.8225 : once
        return ink * 0.5 * simd_length(direction) / simd_reduce_max(simd_abs(direction))
    }

    /// 細い片は被覆 1 未満なので、不透明の色でも重なると濃くなる。交点 (80.5, 80.5) は描く画素 (40, 40) の中心に
    /// 置く (画素の境目に置くと、どちらの帯にも入る標本が無く、2 回混ざっても見えない)。交わる 2 本はどちらも 45° の
    /// 帯で同じ被覆を持つので、1 回だけ混ぜれば交点も帯 1 本ぶんの値を越えない。2 回混ざると、そこだけ
    /// 値が上がる。縦の帯は被覆が違う (帯ごとの被覆は向きで決まる・#2172) ので、比べるのは 45° の帯の値。
    /// 帯 1 本ぶんは、描いた絵の画素ではなく被覆の式から出す: 45° の帯は画素を斜めに切るので、帯だけの所の画素が
    /// 帯に丸ごと入るとは限らない。
    @Test("細い線は色によらず区間に入り、自己交差も 1 回だけ混ぜる", arguments: [Float(255), 128])
    func thinSelfCrossingMixesOnce(alpha: Float) throws {
        let sections = Box()
        let pixels = try renderThin(sections: sections) { canvas in
            canvas.stroke(255, 0, 0, alpha)
            canvas.beginShape()
            canvas.vertex(20.5, 20.5)
            canvas.vertex(140.5, 140.5)
            canvas.vertex(140.5, 20.5)
            canvas.vertex(20.5, 140.5)
            canvas.endShape()
        }
        #expect(sections.counts == [1], "区間: \(sections.counts)")
        let once = Self.thinInk(alpha: alpha, along: SIMD2(1, 1))
        // 交点と縦の帯から離れた所 (描く画素の x < 30) の明るさの最大
        var band: Float = 0
        var brightest: Float = 0
        for y in 0..<pixels.height {
            for x in 0..<pixels.width {
                brightest = max(brightest, pixels[x, y].premultipliedRed)
                if x < 30 { band = max(band, pixels[x, y].premultipliedRed) }
            }
        }
        #expect(band > 0.02)
        #expect(brightest <= once + 0.004, "45° の帯 1 本ぶん \(once)・帯 \(band)・いちばん明るい画素 \(brightest)")
    }

    /// 細い線でも、1 つの領域として引ける輪郭は引き算のまま (畳む雛形と揃える)。
    @Test("細い線の rect は区間を持たない")
    func thinRectStaysCarved() throws {
        let sections = Box()
        let pixels = try renderThin(shaded: true, sections: sections) { canvas in
            canvas.stroke(255, 0, 0)
            canvas.rect(20, 20, 100, 100)
        }
        #expect(sections.counts.allSatisfy { $0 == 0 }, "区間: \(sections.counts)")
        #expect(redLevels(pixels).count >= 1)
    }

    /// 細い帯の被覆は向きで変わる (#2172): 描く画素で太さ 0.5 の横の帯は 0.5、45° の帯は 0.5 / cos 45°。被覆の
    /// 違う細い片どうしは積んだ順のままなので、交わる所には先に書いた帯の被覆が残る (#4157・ADR-0046 決定 1)。
    /// 横の帯 (y = 80.5) と最後の斜めの帯 (傾き 4/5) が、描く画素 (40, 40) の中心で交わる。どちらの帯も読む画素の中心を
    /// 通る。広げた帯は列をちょうど画素 1 つぶん切り、傾き 4/5 なら画素の中のどの標本 (中心・4x の標本) も帯の縁から
    /// 0.07 以上内側に入るので、読む値は帯の被覆そのものになる (45° では、画素の隅の標本が帯の縁に乗る)。
    @Test("被覆の違う細い帯が交わる所は、先に書いた帯の濃さが残る", arguments: [true, false])
    func thinCrossingKeepsTheFirstWrittenCoverage(horizontalFirst: Bool) throws {
        let points: [SIMD2<Float>] = [SIMD2(20.5, 80.5), SIMD2(140.5, 80.5), SIMD2(140.5, 128.5), SIMD2(30.5, 40.5)]
        let sections = Box()
        let pixels = try renderThin(sections: sections) { canvas in
            canvas.stroke(255, 0, 0)
            canvas.beginShape()
            for point in horizontalFirst ? points : points.reversed() { canvas.vertex(point.x, point.y) }
            canvas.endShape()
        }
        #expect(sections.counts == [1], "区間: \(sections.counts)")
        let horizontal = pixels[20, 40].premultipliedRed
        let diagonal = pixels[30, 32].premultipliedRed
        let crossing = pixels[40, 40].premultipliedRed
        // 2 本の帯の値が違わなければ、順を見ていない
        #expect(diagonal - horizontal > 0.1, "横の帯 \(horizontal)・斜めの帯 \(diagonal)")
        #expect(abs(crossing - (horizontalFirst ? horizontal : diagonal)) <= 0.004, "交わる所: \(crossing)")
        // 被覆の式の目安 (横 0.5・傾き 4/5 で 0.64 に、線形の赤 0.822 を掛けた値)
        #expect(abs(horizontal - Self.thinInk(alpha: 255, along: SIMD2(1, 0))) <= 0.02, "横の帯だけの所: \(horizontal)")
        #expect(abs(diagonal - Self.thinInk(alpha: 255, along: SIMD2(5, 4))) <= 0.02, "斜めの帯だけの所: \(diagonal)")
    }

    /// 開いた細い線の端の列の片は、帯の被覆に列の割合を掛けた被覆で、ほかの細い片より先に積む (#3745)。端の列が
    /// 同じ図形の後の細い帯に重なると、交わる所には端の列の片の被覆が残り、どちらの帯だけの所より薄くなる (#4157)。
    /// 縦の帯の始点 (60.6, 80.6) = 描く画素の (30.3, 40.3) が、最後の横の帯 (y = 80.6) の上にある。
    @Test("細い線の端の列が同じ図形の後の細い帯に重なる所は、端の列の濃さが残る")
    func thinEndColumnOverABandKeepsTheEndCoverage() throws {
        let sections = Box()
        let pixels = try renderThin(sections: sections) { canvas in
            canvas.stroke(255, 0, 0)
            canvas.beginShape()
            for point in [
                SIMD2<Float>(60.6, 80.6), SIMD2(60.6, 140.6), SIMD2(140.6, 140.6), SIMD2(140.6, 80.6), SIMD2(20.6, 80.6),
            ] {
                canvas.vertex(point.x, point.y)
            }
            canvas.endShape()
        }
        #expect(sections.counts == [1], "区間: \(sections.counts)")
        let vertical = pixels[30, 55].premultipliedRed
        let horizontal = pixels[50, 40].premultipliedRed
        let crossing = pixels[30, 40].premultipliedRed
        #expect(vertical > 0.3 && horizontal > 0.3, "縦の帯 \(vertical)・横の帯 \(horizontal)")
        // 端の列の片の被覆は、帯の被覆 0.5 に列の割合を掛けたもの (この置き方で線形の赤 0.266)
        #expect(crossing < min(vertical, horizontal) - 0.05, "交わる所: \(crossing)")
        #expect(abs(crossing - 0.266) <= 0.02, "交わる所: \(crossing)")
    }

    // MARK: - 畳んだ雛形の細い輪郭 (#3733)

    /// 細い輪郭の矩形を、回さずに 1 つと 45° に回して 1 つ置く。雛形は回さない 1 つ目の向きで組まれ、2 つ目は
    /// 雛形から置かれて頂点段で広げ直す。
    private static func rotatedRects(
        _ canvas: Canvas, quads: Bool, turns: (Float, Float) = (0, Float.pi / 4)
    ) {
        for (center, turn) in [(SIMD2<Float>(40, 40), turns.0), (SIMD2<Float>(110, 100), turns.1)] {
            canvas.pushMatrix()
            canvas.translate(center.x, center.y)
            canvas.rotate(turn)
            if quads {
                canvas.quad(-20, -10, 20, -10, 20, 10, -20, 10)
            } else {
                canvas.rect(-20, -10, 40, 20)
            }
            canvas.popMatrix()
        }
    }

    /// `columns` の塗られた画素のうち、`turn` だけ回した矩形の細い帯を 1 回だけ混ぜた値 (``thinInk(alpha:along:)``・
    /// 不透明度 128) から出ない値。画素の値は、画素の中の標本 (1 つか 4 つ) の平均で、標本ごとには 1 回ぶんか地の 0
    /// なので、1 回ぶんの 1/4・1/2・3/4・1 倍のどれかになる (標本 1 つなら 1 倍だけ)。どれか 1 つの標本でも 2 回
    /// 混ざると、その標本が 1 回ぶんの 1.7 倍ほどになり、どの倍数にも乗らない。何も塗られていなければ `painted` が 0 になる。
    private func valuesNotMixedOnce(
        _ pixels: PixelBuffer, columns: Range<Int>, turn: Float
    ) -> (off: [Float], painted: Int) {
        let once = Self.thinInk(alpha: 128, along: SIMD2(cos(turn), sin(turn)))
        var off: [Float] = []
        var painted = 0
        for y in 0..<pixels.height {
            for x in columns {
                let value = pixels[x, y].premultipliedRed
                if value > 0.02 { painted += 1 }
                let samples = (value / once * 4).rounded()
                if samples > 4 || abs(value - once * samples / 4) > 0.004 { off.append(value) }
            }
        }
        return (off, painted)
    }

    /// 雛形の片は、置き場所ごとに広げ直しても重ならない (額縁の片は h について線形に動く)。半透明の色で
    /// 描いて、矩形ごとに、塗られた標本がどれも 1 回ぶんの値になる (回さない矩形と 45° の矩形は被覆が違う
    /// — 帯の被覆は向きで決まる・#2172)。描く画素 (80×80) の x < 38 が 1 つ目、それより右が 2 つ目。
    @Test("畳んだ回した細い rect の輪郭は、半透明の色でも角を重ねて混ぜない")
    func foldedRotatedThinRectMixesOnce() throws {
        let sections = Box()
        let pixels = try renderThin(shaded: true, sections: sections) { canvas in
            canvas.stroke(255, 0, 0, 128)
            Self.rotatedRects(canvas, quads: false)
        }
        for (name, columns, turn) in [("回さない 1 つ目", 0..<38, Float(0)), ("45° の 2 つ目 (雛形)", 38..<pixels.width, .pi / 4)] {
            let (off, painted) = valuesNotMixedOnce(pixels, columns: columns, turn: turn)
            #expect(painted > 0, "\(name) が何も塗っていない")
            #expect(off.isEmpty, "\(name) の 1 回ぶんでない画素の値: \(off)")
        }
    }

    /// `.temporal` の拡大は、フレームごとに描く位置を描く画素 1 個弱まで揺らす (``UpscaleStage``)。額縁の片は重ならない
    /// 分割 (留め継ぎ: 角の正方形まで通した帯 / 面取り: 帯・外側の半分・角の三角形・#3733) なので、揺らしは頂点をまとめて動かすだけで、
    /// どの揺らしでも塗られた画素は 1 回ぶんの値になる。揺らしの周期の 8 フレームを描いて、フレームごとに見る。
    @Test("畳んだ回した細い rect の輪郭は、.temporal の揺らしの下でも角を重ねて混ぜない", arguments: [StrokeJoin.miter, .bevel])
    func foldedRotatedThinRectMixesOnceUnderJitter(join: StrokeJoin) throws {
        let gpu = try RenderDevice()
        let output = try RenderTarget(gpu: gpu, width: 160, height: 160)
        let canvas = try Canvas(output: output, gpu: gpu, pixelDensity: 0.5, upscale: .temporal)
        let shader = try canvas.makeShader(Self.passThrough)
        // 揺らしが効いていること (フレームごとに塗られる画素が動く) も見る
        var pictures: Set<[Int]> = []
        for frame in 0..<8 {
            try canvas.draw {
                canvas.background(black)
                canvas.noFill()
                canvas.strokeWeight(1)
                canvas.strokeJoin(join)
                canvas.shader(shader)
                canvas.stroke(255, 0, 0, 128)
                Self.rotatedRects(canvas, quads: false, turns: (0.3, Float.pi / 4))
            }
            let pixels = try canvas.target.readPixels()
            pictures.insert(
                (0..<(pixels.width * pixels.height)).filter { pixels[$0 % pixels.width, $0 / pixels.width].premultipliedRed > 0.02 })
            for (name, columns, turn) in [("0.3 回した 1 つ目", 0..<38, Float(0.3)), ("45° の 2 つ目 (雛形)", 38..<pixels.width, .pi / 4)] {
                let (off, painted) = valuesNotMixedOnce(pixels, columns: columns, turn: turn)
                #expect(painted > 0, "\(join) のフレーム \(frame) の \(name) が何も塗っていない")
                #expect(off.isEmpty, "\(join) のフレーム \(frame) の \(name) の 1 回ぶんでない画素の値: \(off)")
            }
        }
        #expect(pictures.count > 1, "\(join): 8 フレームで塗られた画素が動かない (揺らしが効いていない)")
    }

    /// 幾何の等しい図形は、呼び方 (畳む `rect` / 畳まない `quad`) によらず同じ光の量で出る。雛形は 1 つ目の向きで
    /// 組まれるので、1 つ目を回さない組 (2 つ目で n = 2 側へ広げ直す) と、1 つ目を回した組 (2 つ目で回さない向き・
    /// 別の角度へ広げ直す) の両方を見る。
    @Test(
        "畳んだ回した細い rect の輪郭と、同じ 4 点の quad の輪郭は同じ光の量で出る",
        arguments: [(Float(0), Float.pi / 4), (Float.pi / 4, Float(0)), (Float.pi / 4, Float(0.3))] as [(Float, Float)])
    func foldedRotatedThinRectMatchesQuad(first: Float, second: Float) throws {
        func light(_ quads: Bool) throws -> Float {
            let pixels = try renderThin(shaded: true, sections: Box()) { canvas in
                canvas.stroke(255, 0, 0)
                Self.rotatedRects(canvas, quads: quads, turns: (first, second))
            }
            var sum: Float = 0
            for y in 0..<pixels.height { for x in 0..<pixels.width { sum += pixels[x, y].premultipliedRed } }
            return sum
        }
        let (rects, quads) = (try light(false), try light(true))
        #expect(quads > 0)
        #expect(abs(rects - quads) <= quads * 0.01, "rect \(rects)・quad \(quads)")
    }

    /// 細い輪郭の丸い周の検査 (#3863) の面: 出す画素 160×160・細かさ 0.5 の黒地に、`shader()` を当てて太さ 1 の赤い線で
    /// `body` を描き、描く画素の赤の和 (光の量) と、描き終えた時点の平面の置き場所の数を返す。
    private func thinRingLight(_ body: (Canvas) -> Void) throws -> (light: Float, instances: Int, pixels: PixelBuffer) {
        let gpu = try RenderDevice()
        let output = try RenderTarget(gpu: gpu, width: 160, height: 160)
        let canvas = try Canvas(output: output, gpu: gpu, pixelDensity: 0.5, upscale: .spatial)
        let shader = try canvas.makeShader(Self.passThrough)
        var instances = 0
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            canvas.strokeWeight(1)
            canvas.stroke(255, 0, 0)
            canvas.shader(shader)
            body(canvas)
            instances = canvas.flatInstances.count
        }
        let pixels = try canvas.target.readPixels()
        var sum: Float = 0
        for y in 0..<pixels.height { for x in 0..<pixels.width { sum += pixels[x, y].premultipliedRed } }
        return (sum, instances, pixels)
    }

    /// 出す画素の幅 `width`・高さ `height` の楕円を太さ 1 で引いた輪郭の、細かさ 0.5 の面での光の量の期待 (#3863)。
    /// 細い帯の面積は周 (Ramanujan の近似) × 太さで、描く画素で数えると細かさの 2 乗 (1/4) 倍になる。
    private static func expectedRingLight(width: Float, height: Float) -> Float {
        let (a, b) = (width / 2, height / 2)
        return Float.pi * (3 * (a + b) - ((3 * a + b) * (a + 3 * b)).squareRoot()) / 4
    }

    /// `turn` だけ回した楕円 (出す画素で 50 × `height`) を (`x`, 80) に置く。
    private static func turnedEllipse(_ canvas: Canvas, _ x: Float, _ turn: Float, height: Float) {
        canvas.pushMatrix()
        canvas.translate(x, 80)
        canvas.rotate(turn)
        canvas.ellipse(0, 0, 50, height)
        canvas.popMatrix()
    }

    /// 丸い周 (描く画素で短い径 8 以上・縦横比 0.5 以上の楕円) は、回転だけが違う置き場所も 1 つの雛形に畳む (#3863)。
    /// 同じ向きの 2 つ目は直に置いた同じ楕円と同じ光の量で出て、違う向きの 2 つ目も同じ雛形から置かれる。境目の外の
    /// 楕円 (短い径が描く画素で 4) は、これまでどおり向きごとに畳む (#3733)。
    @Test("回した細い輪郭の丸い楕円は、違う向きでも 1 つの雛形に畳み、境目の外の細長い楕円は向きごとに畳む")
    func foldedRotatedThinCircleMatchesDirect() throws {
        // 描く画素で 25×15 (境目の内側) と 25×4 (短い径が境目の外)
        for (height, folds) in [(Float(30), true), (8, false)] {
            func ellipse(_ canvas: Canvas, _ x: Float, _ turn: Float) { Self.turnedEllipse(canvas, x, turn, height: height) }
            // 置き場所の並びは、何も動かさない置き場所 (添字 0) から始まる。直に置いた回の数を基準にする
            let direct = try thinRingLight { ellipse($0, 110, 0.7) }
            let folded = try thinRingLight { canvas in
                ellipse(canvas, 400, 0.7)  // 面の外の 1 つ目
                ellipse(canvas, 110, 0.7)
            }
            let turned = try thinRingLight { canvas in
                ellipse(canvas, 400, 0.7)  // 面の外の 1 つ目 (雛形はこの向きで組む)
                ellipse(canvas, 110, 0.3)
            }
            #expect(folded.instances == direct.instances + 2, "高さ \(height): 同じ向きの 2 つ目が畳まれていない: \(folded.instances)")
            #expect(direct.light > 0)
            #expect(abs(folded.light - direct.light) <= direct.light * 0.01, "高さ \(height): 畳んだ \(folded.light)・直に置いた \(direct.light)")
            if folds {
                #expect(turned.instances == direct.instances + 2, "違う向きの 2 つ目が同じ雛形に畳まれていない: \(turned.instances)")
            } else {
                #expect(turned.instances == direct.instances, "境目の外の楕円が違う向きの雛形に畳まれた: \(turned.instances)")
            }
        }
    }

    /// 雛形は線に垂直に広げるので、回して畳んだ 2 つ目の絵は、1 つ目 (雛形を組む置き場所) の向きによらず、同じ向きで直に
    /// 置いた楕円と同じである (#3863)。雛形を 1 つ目の向きの整数 n の広げ方のまま使い回すと、1 つ目の向きで 2 つ目の絵が
    /// 変わる (反証 5)。光の量は、期待 (周 × 太さ) と直に置いた楕円のどちらにも ±25% (#3859) で収まる (反証 6)。
    @Test(
        "回して畳んだ細い輪郭の丸い楕円は、1 つ目の向きによらず直に置いた楕円と同じ絵で、光の量は周 × 太さの ±25%",
        arguments: [Float(0.3), Float.pi / 4, 1.2, 0] as [Float])
    func foldedRotatedThinCircleIgnoresTheFirstTurn(second: Float) throws {
        let height: Float = 30
        let direct = try thinRingLight { Self.turnedEllipse($0, 110, second, height: height) }
        let expected = Self.expectedRingLight(width: 50, height: height)
        #expect(
            abs(direct.light - expected) <= expected * 0.25,
            "直に置いた \(direct.light)・期待 \(expected) (×\(direct.light / expected))")
        for first in [Float(0), 0.7, Float.pi / 4, 1.2, 1.5] where first != second {
            let turned = try thinRingLight { canvas in
                Self.turnedEllipse(canvas, 400, first, height: height)  // 面の外の 1 つ目 (雛形はこの向きで組む)
                Self.turnedEllipse(canvas, 110, second, height: height)
            }
            #expect(turned.instances == direct.instances + 2, "1 つ目 \(first): 2 つ目が同じ雛形に畳まれていない: \(turned.instances)")
            #expect(
                turned.pixels == direct.pixels,
                "1 つ目 \(first): 畳んだ 2 つ目 \(turned.light) が直に置いた \(direct.light) と違う絵")
            #expect(
                abs(turned.light - expected) <= expected * 0.25,
                "1 つ目 \(first): 畳んだ \(turned.light)・期待 \(expected) (×\(turned.light / expected))")
        }
    }

    /// 一周の弧 (`arc(…, 0, 2π)`) も楕円と同じ丸い周で、回した置き場所を 1 つの雛形に畳む (#3863 の反証 7)。光の量は
    /// 周 × 太さの ±25% (#3859) に収まり、同じ置き方の楕円と同じ絵になる (一周の弧は楕円と同じ周)。
    @Test("回して置いた一周の弧の細い輪郭は、1 つの雛形に畳まれ、光の量は周 × 太さの ±25% で、同じ置き方の楕円と同じ絵")
    func foldedRotatedFullTurnArcKeepsItsLight() throws {
        func fullTurn(_ canvas: Canvas, _ x: Float, _ turn: Float) {
            canvas.pushMatrix()
            canvas.translate(x, 80)
            canvas.rotate(turn)
            canvas.arc(0, 0, 50, 30, 0, 2 * Float.pi)
            canvas.popMatrix()
        }
        let single = try thinRingLight { fullTurn($0, 110, 0.3) }
        let expected = Self.expectedRingLight(width: 50, height: 30)
        for first in [Float(0.7), 1.2] {
            let turned = try thinRingLight { canvas in
                fullTurn(canvas, 400, first)  // 面の外の 1 つ目 (雛形はこの向きで組む)
                fullTurn(canvas, 110, 0.3)
            }
            #expect(turned.instances == single.instances + 2, "1 つ目 \(first): 2 つ目の弧が同じ雛形に畳まれていない: \(turned.instances)")
            #expect(
                abs(turned.light - expected) <= expected * 0.25,
                "1 つ目 \(first): 畳んだ弧 \(turned.light)・期待 \(expected) (×\(turned.light / expected))")
            let ellipses = try thinRingLight { canvas in
                Self.turnedEllipse(canvas, 400, first, height: 30)
                Self.turnedEllipse(canvas, 110, 0.3, height: 30)
            }
            #expect(turned.pixels == ellipses.pixels, "1 つ目 \(first): 弧 \(turned.light)・楕円 \(ellipses.light)")
        }
    }

    /// 保持した形の細い輪郭の丸い周も、直に描いた同じ周と同じく線に垂直に広げる (#3863 の反証 1)。記録した楕円を
    /// 回して置いた絵は、同じ置き方で直に描いた楕円の絵と同じになる。保持した形だけ整数 n の広げ方のままだと、
    /// 同じ円が描き方で違う絵になる。
    @Test("保持した形の細い輪郭の丸い楕円は、回して置いても、同じ置き方で直に描いた楕円と同じ絵になる", arguments: [Float(0), 0.3, Float.pi / 4, 1.2] as [Float])
    func retainedRoundRingMatchesDirect(turn: Float) throws {
        let direct = try thinRingLight { Self.turnedEllipse($0, 80, turn, height: 30) }
        let retained = try thinRingLight { canvas in
            let shape = canvas.createShape { canvas.ellipse(0, 0, 50, 30) }
            canvas.pushMatrix()
            canvas.translate(80, 80)
            canvas.rotate(turn)
            canvas.shape(shape)
            canvas.popMatrix()
        }
        #expect(direct.light > 0)
        #expect(retained.pixels == direct.pixels, "保持した形 \(retained.light)・直に描いた \(direct.light)")
    }

    /// 回転をまたいで畳む丸い周の境目 (#3863)。描く画素で短い径 (直径) 8・縦横比 0.5 の両側を踏む。境目は
    /// ``Canvas/ringFoldMinimumDiameter``・``Canvas/ringFoldMinimumAspect`` の注釈の実測から決めた。
    @Test("回転をまたいで畳む丸い周は、描く画素で短い径 8 以上・縦横比 0.5 以上の楕円と一周の弧だけ")
    func ringFoldBoundary() {
        func folds(_ form: Canvas.FlatForm, scale: SIMD2<Float> = SIMD2(1, 1), turn: Float = 0.6) -> Bool {
            let rotation = simd_float2x2(SIMD2(cos(turn), sin(turn)), SIMD2(-sin(turn), cos(turn)))
            return Canvas.foldsThinRingAcrossTurns(form, drawn: rotation * simd_float2x2(diagonal: scale))
        }
        // 径は半径で渡す。直径 8 と 7.9
        #expect(folds(.ellipse(radiusX: 4, radiusY: 4)))
        #expect(!folds(.ellipse(radiusX: 3.95, radiusY: 3.95)))
        // 縦横比 0.5 と 0.49 (短い径はどちらも 10)
        #expect(folds(.ellipse(radiusX: 10, radiusY: 5)))
        #expect(!folds(.ellipse(radiusX: 10.2, radiusY: 5)))
        // 置き場所の倍率も径に効く: 半径 10 の円を縦に 0.45 倍すると縦横比 0.45
        #expect(folds(.ellipse(radiusX: 10, radiusY: 10), scale: SIMD2(1, 0.5)))
        #expect(!folds(.ellipse(radiusX: 10, radiusY: 10), scale: SIMD2(1, 0.45)))
        // 一周の弧は畳む。扇・弦 (半径や弦の直線を持つ) と矩形・角丸は畳まない
        #expect(folds(.arc(radiusX: 10, radiusY: 10, start: 0, sweep: 2 * .pi, closure: .pie)))
        #expect(!folds(.arc(radiusX: 10, radiusY: 10, start: 0, sweep: .pi, closure: .pie)))
        #expect(!folds(.arc(radiusX: 10, radiusY: 10, start: 0, sweep: 1.5 * .pi, closure: .chord)))
        #expect(!folds(.rect(width: 20, height: 20)))
        #expect(!folds(.roundedRect(width: 20, height: 20, radius: 9)))
    }

    // MARK: - 保持した形と道 (#3580)

    /// 置き場所で掛ける半透明の白。不透明度は `stroke(255, 0, 0, 128)` と同じ 128/255。
    private static let veil: Color = {
        let alpha = Float(128) / 255
        return Color(premultipliedRed: alpha, green: alpha, blue: alpha, alpha: alpha)
    }()

    /// 形を前のフレームで組み (`build`)、黒地へ置き場所を渡して置く。
    private func placed(
        sections: Box? = nil, _ build: (Canvas) -> Shape, at placements: [Placement]
    ) throws -> PixelBuffer {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        var shape = Shape.empty
        try canvas.draw { shape = build(canvas) }
        try canvas.draw {
            canvas.background(black)
            canvas.shape(shape, at: placements)
            canvas.closeBatch()
            sections?.counts = canvas.batches.filter { $0.source == .flat }.map(\.strokeStencilSections.count)
        }
        return try canvas.target.readPixels()
    }

    /// 自分と交わる折れ線を記録した形。`translucent` なら半透明の赤、そうでなければ不透明の赤で記録する。
    private static func crossingShape(_ canvas: Canvas, translucent: Bool) -> Shape {
        canvas.createShape {
            canvas.noFill()
            if translucent { canvas.stroke(255, 0, 0, 128) } else { canvas.stroke(255, 0, 0) }
            crossingPolyline(canvas)
        }
    }

    /// 半透明で記録した形を置くときも、不透明で記録して置き場所で半透明の色を掛けるときも、自己交差は 1 回。
    @Test("保持した形の自分と交わる折れ線は、交点も 1 回だけ混ぜる", arguments: [false, true])
    func retainedSelfCrossingMixesOnce(tinted: Bool) throws {
        let sections = Box()
        let pixels = try placed(
            sections: sections, { Self.crossingShape($0, translucent: !tinted) },
            at: [Placement(fill: tinted ? Self.veil : nil)])
        #expect(abs(pixels[80, 80].premultipliedRed - Self.once) <= 0.01, "交点: \(pixels[80, 80].premultipliedRed)")
        #expect(overpainted(pixels).isEmpty, "重ね塗り \(overpainted(pixels).count) 画素")
        #expect(sections.counts == [1], "区間: \(sections.counts)")
    }

    /// 同じ形を 2 か所に置くと別々の図形で、2 つ目の 3 本目の辺が 1 つ目の 1 本目の辺と (95, 95) で交わる所は
    /// 2 回混ぜる。入れ子に記録した形 (外側の記録へ置き直した線) も、置くときに 1 回になる。
    @Test("保持した形を 2 か所に置くと重なりは 2 回、入れ子に記録しても交点は 1 回")
    func retainedPlacementsStaySeparateFigures() throws {
        let twice = try placed(
            { Self.crossingShape($0, translucent: true) }, at: [Placement(), Placement(x: 30)])
        #expect(abs(twice[95, 95].premultipliedRed - Self.twice) <= 0.01, "2 つの置き場所の重なり: \(twice[95, 95].premultipliedRed)")
        #expect(abs(twice[80, 80].premultipliedRed - Self.once) <= 0.01, "1 つ目の交点: \(twice[80, 80].premultipliedRed)")
        let nested = try placed(
            { canvas in
                let inner = Self.crossingShape(canvas, translucent: true)
                return canvas.createShape { canvas.shape(inner) }
            }, at: [Placement()])
        #expect(abs(nested[80, 80].premultipliedRed - Self.once) <= 0.01, "入れ子の交点: \(nested[80, 80].premultipliedRed)")
        #expect(overpainted(nested).isEmpty, "入れ子の重ね塗り \(overpainted(nested).count) 画素")
    }

    /// 置いた後に細くなる保持した形も、細い片の重なりを型板で 1 回にする (段 5 と同じ)。
    @Test("縮めて置いて細くなった保持した形の自己交差も 1 回だけ混ぜる")
    func retainedThinSelfCrossingMixesOnce() throws {
        let sections = Box()
        let pixels = try placed(
            sections: sections,
            { canvas in
                canvas.createShape {
                    canvas.noFill()
                    canvas.stroke(255, 0, 0)
                    canvas.strokeWeight(1)
                    canvas.beginShape()
                    canvas.vertex(20, 20)
                    canvas.vertex(140, 140)
                    canvas.vertex(140, 20)
                    canvas.vertex(20, 140)
                    canvas.endShape()
                }
            }, at: [Placement(scale: 0.5)])
        #expect(sections.counts == [1], "区間: \(sections.counts)")
        // 45° の帯 1 本ぶんの値と比べる (``thinSelfCrossingMixesOnce`` と同じ見方。縮めた交点は (40, 40))
        let once = Self.thinInk(alpha: 255, along: SIMD2(1, 1))
        var band: Float = 0
        var brightest: Float = 0
        for y in 0..<pixels.height {
            for x in 0..<pixels.width {
                brightest = max(brightest, pixels[x, y].premultipliedRed)
                if x < 30 { band = max(band, pixels[x, y].premultipliedRed) }
            }
        }
        #expect(band > 0.02)
        #expect(brightest <= once + 0.004, "45° の帯 1 本ぶん \(once)・帯 \(band)・いちばん明るい画素 \(brightest)")
    }

    /// 道 (`Path`) の線は、部分道をまとめて 1 つの図形 (2026-11-04 の決定)。2 つの部分道が交わる所は 1 回、別々の
    /// 道どうしは 2 回。
    @Test("道の部分道どうしの交わりは 1 回、別々の道どうしは 2 回")
    func pathSubpathsFormOneFigure() throws {
        func cross(_ canvas: Canvas) -> Path {
            canvas.createPath {
                canvas.beginShape()
                canvas.vertex(40, 80)
                canvas.vertex(120, 80)
                canvas.endShape()
                canvas.beginShape()
                canvas.vertex(80, 40)
                canvas.vertex(80, 120)
                canvas.endShape()
            }
        }
        let one = try translucent { canvas in
            canvas.strokeWeight(10)
            canvas.strokeCap(.square)
            canvas.shape(cross(canvas))
        }
        #expect(abs(one[80, 80].premultipliedRed - Self.once) <= 0.01, "部分道の交わり: \(one[80, 80].premultipliedRed)")
        #expect(overpainted(one).isEmpty, "重ね塗り \(overpainted(one).count) 画素")
        let two = try translucent { canvas in
            canvas.strokeWeight(10)
            canvas.strokeCap(.square)
            canvas.shape(cross(canvas))
            canvas.shape(cross(canvas), 30, 0)
        }
        // 2 つ目の縦の線 (x = 110) が 1 つ目の横の線 (y = 80) と交わる所
        #expect(abs(two[110, 80].premultipliedRed - Self.twice) <= 0.01, "別々の道の交わり: \(two[110, 80].premultipliedRed)")
    }

    /// 一様でない拡大で一部の輪郭だけが細くなっても、図形を割らない (その場で描くときと同じく、輪郭が 1 つでも
    /// 型板に入るなら図形全体を 1 つの区間にする・#3580 の反証)。縦に 1/20 へ潰して置くと、横の部分道は細く
    /// (被覆を持つ片に組み直され)、縦の部分道は太いまま。横の部分道を 2 本重ねても、間に縦の部分道が挟まって
    /// いても 1 回だけ混ぜる。
    @Test("一部の輪郭だけが細くなる置き方でも、図形全体を 1 つの区間に入れる")
    func partlyThinFigureStaysOneSection() throws {
        func recorded(repeats: Bool) -> (Canvas) -> Shape {
            { canvas in
                let path = canvas.createPath {
                    canvas.beginShape()
                    canvas.vertex(20, 80)
                    canvas.vertex(140, 80)
                    canvas.endShape()
                    canvas.beginShape()
                    canvas.vertex(100, 20)
                    canvas.vertex(100, 140)
                    canvas.endShape()
                    if repeats {
                        canvas.beginShape()
                        canvas.vertex(20, 80)
                        canvas.vertex(140, 80)
                        canvas.endShape()
                    }
                }
                return canvas.createShape {
                    canvas.noFill()
                    canvas.stroke(255, 0, 0)
                    canvas.strokeWeight(10)
                    canvas.strokeCap(.square)
                    canvas.shape(path)
                }
            }
        }
        let squash = [Placement(y: 76, scale: Vector3(1, 0.05, 1))]
        let single = try placed(recorded(repeats: false), at: squash)
        let sections = Box()
        let doubled = try placed(sections: sections, recorded(repeats: true), at: squash)
        #expect(sections.counts.reduce(0, +) == 1, "区間: \(sections.counts)")
        var lit = 0
        for y in 77...83 {
            for x in 30..<80 {
                if single[x, y].premultipliedRed > 0.01 { lit += 1 }
                #expect(
                    abs(doubled[x, y].premultipliedRed - single[x, y].premultipliedRed) <= 0.002,
                    "(\(x), \(y)): 重ねた \(doubled[x, y].premultipliedRed)・1 本 \(single[x, y].premultipliedRed)")
            }
        }
        #expect(lit > 0, "細い横の部分道が描かれていない")
    }

    // MARK: - 被覆の違う片が混ざる図形 (#4034)

    /// #4034 の道: 横 (20,40)→(140,40) と縦 (80,10)→(80,120) の部分道。`horizontalFirst` なら横を先に書く。
    private static func crossingSubpaths(_ canvas: Canvas, horizontalFirst: Bool) -> Path {
        let horizontal: [SIMD2<Float>] = [SIMD2(20, 40), SIMD2(140, 40)]
        let vertical: [SIMD2<Float>] = [SIMD2(80, 10), SIMD2(80, 120)]
        let subpaths = horizontalFirst ? [horizontal, vertical] : [vertical, horizontal]
        return canvas.createPath {
            for points in subpaths {
                canvas.beginShape()
                for point in points { canvas.vertex(point.x, point.y) }
                canvas.endShape()
            }
        }
    }

    /// 透明地に `body` を描いて、出す画素の不透明度 (0〜255) を読む。`shaded` なら素通しの断片を効かせる
    /// (基本図形が距離関数の経路でなく輪郭の周を描く)。
    private func alphas(shaded: Bool = false, _ body: (Canvas) -> Void) throws -> DisplayImage {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 160, height: 160)
        let shader = shaded ? try canvas.makeShader(Self.passThrough) : nil
        try canvas.draw {
            canvas.noFill()
            if let shader { canvas.shader(shader) }
            body(canvas)
        }
        return try canvas.output.encodeForDisplay()
    }

    /// 縦に 0.04 倍へ潰す置き方 (#4034)。y = 40 の横の線の中心が描く画素の 2.45 (画素の行の中心のすぐ上) に落ちるように、
    /// ``squashedRowShift`` だけ下げる。太さ 0.8 の帯は太さ 1 に広がって 1.95〜2.95 を覆うので、行 2 の値は画素の中の
    /// どこを標本に取るか (中心・4x の標本) によらず被覆 0.8 そのものになる。
    private static func squash(_ canvas: Canvas) {
        canvas.translate(0, squashedRowShift)
        canvas.scale(1.5, 0.04)
    }

    /// 潰した座標 40 × 0.04 = 1.6 と線の半画素の寄せ 0.5 を足した 2.1 から、2.45 までの差。
    private static let squashedRowShift: Float = 0.35

    /// 縦に 0.04 倍へ潰すと、横の部分道は描く画素で 0.8 画素の太さ (被覆 0.8 = alpha 204)、縦の部分道は太いまま
    /// (被覆 1)。1 つの図形の型板は同じ画素に先に積んだ片を残すので、被覆 1 の片を先に積まないと、細い横の線が
    /// 先に書かれた順で交わる所 (120, 2) が細い線の被覆になる。交わる所は、書いた順によらず太い縦の線が残る。
    @Test(
        "一部の部分道だけが細くなる道の線は、交わる所に太い線が残り、部分道を書いた順に依らない",
        arguments: [(Float(255), true), (255, false), (128, true), (128, false)])
    func mixedCoverageCrossingKeepsTheFullPiece(alpha: Float, horizontalFirst: Bool) throws {
        let image = try alphas { canvas in
            canvas.stroke(255, alpha)
            canvas.strokeWeight(20)
            Self.squash(canvas)
            canvas.shape(Self.crossingSubpaths(canvas, horizontalFirst: horizontalFirst))
        }
        let full = Int(alpha.rounded())
        let thin = Int((alpha * 0.8).rounded())
        #expect(abs(Int(image[120, 2].alpha) - full) <= 1, "交わる所: \(image[120, 2])")
        #expect(abs(Int(image[60, 2].alpha) - thin) <= 1, "横の線だけの所: \(image[60, 2])")
        #expect(abs(Int(image[120, 4].alpha) - full) <= 1, "縦の線だけの所: \(image[120, 4])")
    }

    /// 細さは帯ごとに向きで測るので、折れ線 1 本の中でも被覆 1 の帯と被覆 < 1 の帯が混ざる。横の帯を先に書き、
    /// 最後の縦の帯が (80, 40) で横の帯と交わる。
    @Test("1 本の折れ線の中で一部の帯だけが細くなっても、交わる所に太い帯が残る")
    func mixedCoverageInOneOutlineKeepsTheFullPiece() throws {
        let image = try alphas { canvas in
            canvas.stroke(255)
            canvas.strokeWeight(20)
            Self.squash(canvas)
            canvas.beginShape()
            canvas.vertex(20, 40)
            canvas.vertex(140, 40)
            canvas.vertex(140, 10)
            canvas.vertex(80, 10)
            canvas.vertex(80, 120)
            canvas.endShape()
        }
        #expect(image[120, 2].alpha == 255, "交わる所: \(image[120, 2])")
        #expect(abs(Int(image[60, 2].alpha) - 204) <= 1, "横の帯だけの所: \(image[60, 2])")
    }

    /// 保持した形を潰して置いても同じ (区間は置くときに入れる・``Canvas/place(_:of:at:carved:)``)。直前に細い線
    /// だけの道を置くと、その被覆の区間が次の図形の細い片の区間と続いて 1 つにまとまる。並べ替えは区間の境目で
    /// 割り、前の図形の細い線は動かさない。
    @Test("潰して置いた保持した形でも、交わる所に太い線が残り、直前の細い線の図形は変わらない")
    func retainedMixedCoverageCrossingKeepsTheFullPiece() throws {
        let image = try alphas { canvas in
            let shape = canvas.createShape {
                canvas.noFill()
                canvas.stroke(255)
                canvas.strokeWeight(20)
                canvas.shape(
                    canvas.createPath {
                        canvas.beginShape()
                        canvas.vertex(20, 140)
                        canvas.vertex(60, 140)
                        canvas.endShape()
                        canvas.beginShape()
                        canvas.vertex(80, 140)
                        canvas.vertex(100, 140)
                        canvas.endShape()
                    })
                canvas.shape(Self.crossingSubpaths(canvas, horizontalFirst: true))
            }
            canvas.shape(shape, at: [Placement(y: Self.squashedRowShift, scale: Vector3(1.5, 0.04, 1))])
        }
        #expect(image[120, 2].alpha == 255, "交わる所: \(image[120, 2])")
        #expect(abs(Int(image[60, 2].alpha) - 204) <= 1, "横の線だけの所: \(image[60, 2])")
        #expect(abs(Int(image[60, 6].alpha) - 204) <= 1, "前の図形の細い線: \(image[60, 6])")
        #expect(abs(Int(image[135, 6].alpha) - 204) <= 1, "前の図形の細い線: \(image[135, 6])")
    }

    /// 上の辺 (y = 40) が細く、右の辺か縦の半径 (x = 80) が太い輪郭。太い辺は描く画素の x 105〜135 で、細い辺と
    /// 重なる所は (110, 2)、細い辺だけの所は (60, 2)、太い辺だけの所は (110, 3)。`beginShape` は型板、ほかは
    /// 1 つの領域として引き算で積む (断片を効かせたとき。効かせなければ矩形・扇は距離関数の経路で描く)。
    private static func cornerOutline(_ canvas: Canvas, _ kind: String) {
        switch kind {
        case "rect":
            canvas.rect(20, 40, 60, 80)
        case "quad":
            canvas.quad(20, 40, 80, 40, 80, 120, 20, 120)
        case "pie":
            // 中心 (80, 40) から下へ縦の半径、(20, 40) から中心へ横の半径。太い縦の半径が最初の帯なので、並べ替える
            // 前から 255 (兄弟の口として見る。細い片が先に来る扇は ``thinFirstPieKeepsTheFullPiece``)
            canvas.arc(80, 40, 120, 160, Float.pi / 2, Float.pi, .pie)
        default:
            canvas.beginShape()
            canvas.vertex(20, 40)
            canvas.vertex(80, 40)
            canvas.vertex(80, 120)
            canvas.vertex(20, 120)
            canvas.endShape(.close)
        }
    }

    /// 細い辺と太い辺が重なる所・細い辺だけの所・太い辺だけの所を見る。
    private func expectFullPieceKept(_ image: DisplayImage, row: Int = 2) {
        // 太い縦の辺は横の辺の中心 (行の中心のすぐ上) から下を覆うので、行の下半分の標本 (標本が中心の 1 つなら
        // その 1 つ) が 255 になる。細い片が残ると 204 のままなので、半分が 255 の値を境にする
        #expect(image[110, row].alpha >= (255 + 204) / 2, "重なる所: \(image[110, row])")
        #expect(abs(Int(image[60, row].alpha) - 204) <= 1, "細い辺だけの所: \(image[60, row])")
        #expect(image[110, row + 1].alpha == 255, "太い辺だけの所: \(image[110, row + 1])")
    }

    /// 1 つの領域として引ける輪郭は、型板でなく引き算で積む。引き算も同じ画素には先に置いた片を残すので、
    /// 被覆 1 の片を先に引かないと、細い上の辺が先に置かれた所で太い辺が負ける (矩形・四角は 204)。同じ形を
    /// `beginShape` で描いた絵と同じく、重なる所には太い辺が残る。
    @Test(
        "1 つの領域として引ける輪郭も、一部の辺だけが細くなると、細い辺と重なる所に太い辺が残る",
        arguments: ["rect", "quad", "pie", "beginShape"])
    func oneRegionMixedCoverageKeepsTheFullPiece(kind: String) throws {
        let image = try alphas(shaded: true) { canvas in
            canvas.stroke(255)
            canvas.strokeWeight(20)
            Self.squash(canvas)
            Self.cornerOutline(canvas, kind)
        }
        expectFullPieceKept(image)
    }

    /// 上の扇は太い縦の半径が最初の帯で、並べ替える前から太い辺が残る。π から 3π/2 の扇 (中心 (80, 120)) は、細い横の
    /// 半径が最初の帯で、弧の終わり (80, 40) の細い帯が最後の太い縦の半径と (110, 2) で重なる。並べ替える前は 205。
    @Test("細い片が先に来る扇も、細い弧と重なる所に太い半径が残る")
    func thinFirstPieKeepsTheFullPiece() throws {
        let image = try alphas(shaded: true) { canvas in
            canvas.stroke(255)
            canvas.strokeWeight(20)
            Self.squash(canvas)
            canvas.arc(80, 120, 120, 160, Float.pi, 3 * Float.pi / 2, .pie)
        }
        // 太い半径は行 2 の中心のすぐ上から下を覆う (``expectFullPieceKept(_:row:)`` と同じ見方)
        #expect(image[110, 2].alpha >= (255 + 204) / 2, "重なる所: \(image[110, 2])")
        #expect(image[110, 3].alpha == 255, "太い半径だけの所: \(image[110, 3])")
        #expect(image[100, 2].alpha < 255, "細い弧だけの所: \(image[100, 2])")
    }

    /// `quad` は断片を効かせなくても輪郭の周を描く。
    @Test("断片の無い quad も、細い辺と重なる所に太い辺が残る")
    func unshadedQuadKeepsTheFullPiece() throws {
        let image = try alphas { canvas in
            canvas.stroke(255)
            canvas.strokeWeight(20)
            Self.squash(canvas)
            Self.cornerOutline(canvas, "quad")
        }
        expectFullPieceKept(image)
    }

    /// 保持した形の矩形を潰して置くと、置くときに細い片を組み直して引き算で積む (``Canvas/thinVertices(_:placedBy:cache:stroke:)``)。
    @Test("潰して置いた保持した形の矩形も、細い辺と重なる所に太い辺が残る")
    func retainedOneRegionMixedCoverageKeepsTheFullPiece() throws {
        let image = try alphas { canvas in
            let shader = try? canvas.makeShader(Self.passThrough)
            let shape = canvas.createShape {
                canvas.noFill()
                if let shader { canvas.shader(shader) }
                canvas.stroke(255)
                canvas.strokeWeight(20)
                canvas.rect(20, 40, 60, 80)
            }
            canvas.shape(shape, at: [Placement(y: Self.squashedRowShift, scale: Vector3(1.5, 0.04, 1))])
        }
        expectFullPieceKept(image)
    }

    /// 同じ矩形を続けて置くと、2 つ目から雛形に畳みうる (雛形も引き算で積む)。どれも同じ絵。
    @Test("続けて置いた矩形の細い輪郭も、細い辺と重なる所に太い辺が残る")
    func repeatedOneRegionMixedCoverageKeepsTheFullPiece() throws {
        let image = try alphas(shaded: true) { canvas in
            canvas.stroke(255)
            canvas.strokeWeight(20)
            Self.squash(canvas)
            canvas.rect(20, 40, 60, 80)
            canvas.rect(20, 1040, 60, 80)
            canvas.rect(20, 2040, 60, 80)
        }
        for row in [2, 42, 82] { expectFullPieceKept(image, row: row) }
    }

    /// 開いた細い輪郭の端の列の片は、ほかの細い片より先に積む (#3745)。後から来る被覆 1 の片 (最後の縦の帯は
    /// x = 20 で太いまま、描く画素の x 15〜45) が端の列 (始点 (25, 40) は描く画素の x 37.5) に入ると、太い片が残る。
    /// 並べ替える前は、端の列が端の割合の濃さ (64) に、細い帯が太い帯の上で細い帯の濃さ (204) になっていた。
    @Test("開いた細い線の端の列に後から太い帯が入ると、太い帯が残る")
    func endColumnUnderAFullBandKeepsTheFullPiece() throws {
        let image = try alphas { canvas in
            canvas.stroke(255)
            canvas.strokeWeight(20)
            Self.squash(canvas)
            canvas.beginShape()
            canvas.vertex(25, 40)
            canvas.vertex(80, 40)
            canvas.vertex(80, 120)
            canvas.vertex(20, 120)
            canvas.vertex(20, 20)
            canvas.endShape()
        }
        #expect(image[37, 2].alpha == 255, "端の列: \(image[37, 2])")
        #expect(image[40, 2].alpha == 255, "太い帯の上の細い帯: \(image[40, 2])")
        #expect(abs(Int(image[46, 2].alpha) - 204) <= 1, "細い帯だけの所: \(image[46, 2])")
    }

    /// 畳んだ雛形は引き算のまま (型板の外)。1 つの図形の中は 1 回、重なる 2 つの図形どうしは 2 回。
    @Test("畳んだ雛形の半透明の線は、1 つの中は 1 回、重なる 2 つは 2 回")
    func foldedTemplateMixesOncePerFigure() throws {
        let sections = Box()
        let pixels = try translucent(shaded: true, sections: sections) { canvas in
            canvas.strokeWeight(10)
            canvas.rect(30, 30, 60, 60)
            canvas.rect(60, 60, 60, 60)
        }
        #expect(sections.counts.allSatisfy { $0 == 0 }, "区間: \(sections.counts)")
        #expect(abs(pixels[30, 30].premultipliedRed - Self.once) <= 0.01, "角: \(pixels[30, 30].premultipliedRed)")
        // 1 つ目の右の辺 (x = 90) と 2 つ目の上の辺 (y = 60) の交わり
        #expect(abs(pixels[90, 60].premultipliedRed - Self.twice) <= 0.01, "2 つの重なり: \(pixels[90, 60].premultipliedRed)")
    }
}
