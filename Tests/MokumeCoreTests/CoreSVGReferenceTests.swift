// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing
import simd

/// **SVG の参照 (`CoreSVGReference`) そのものの検査** (#3494 の条件 1)。GPU を要しない。
///
/// 参照は CoreSVG (`NSImage(contentsOf:)`) が CPU で描いた絵なので、**OS の版で値が動けば、mokume の SVG を
/// 比べる検査 (`SVGCoverageTests`) が正しい絵を赤にも、狂った絵を緑にもする**。ここは GPU が要らないので、
/// 下限の macOS (ADR-0009・GitHub ホストの `ci-check`) でも手元の版でも毎回走り、同じ値を返すことを見る。
/// 値が動けば、比べる検査より先にここが赤になる。
///
/// 見るのは、参照を使う側が頼る 4 つ: (1) 縁の中間値の誤差が小さい (解析的な面積との差が 0.1 以内 — 比べる検査が
/// 見るのは 50% の白黒と重心で、中間値ではない) (2) 塗り規則 `evenodd` が効く (#2880 の型) (3) 群の
/// `opacity` が子ごとではなく群として 1 度だけ掛かる (#2878 の型) (4) 直線の辺の、被覆 0.5 のそばの誤差が、
/// 白黒を決めない幅 (``CoreSVGReference/tieMargin``) に収まる (#4366)。
@Suite("SVG の参照 (CoreSVG) は、手で解ける形の被覆を返す")
struct CoreSVGReferenceTests {
    private static func svg(_ body: String, width: Int = 128, height: Int = 128) -> String {
        "<svg xmlns='http://www.w3.org/2000/svg' width='\(width)' height='\(height)'>\(body)</svg>"
    }

    private static func total(_ values: [Double]) -> Double { values.reduce(0, +) }

    @Test("rect(10.5, 10.25, 20, 30) は、画素ごとに解析的な面積と 0.1 以内で、総和が 600 に近い")
    func axisAlignedRect() throws {
        let raster = try CoreSVGReference.render(
            svg: Self.svg("<rect x='10.5' y='10.25' width='20' height='30' fill='white'/>"), width: 128, height: 128)
        let polygon: [SIMD2<Double>] = [
            SIMD2(10.5, 10.25), SIMD2(30.5, 10.25), SIMD2(30.5, 40.25), SIMD2(10.5, 40.25),
        ]
        let analytic = CoverageReference.polygonCoverage(polygon, width: 128, height: 128)
        let worst = zip(raster.coverage, analytic).map { abs($0 - $1) }.max() ?? 0
        #expect(worst < 0.1, "画素ごとの最大の差 \(worst)")
        #expect(abs(Self.total(raster.coverage) - 600) < 2, "総和 \(Self.total(raster.coverage))")
        // 画素の向きは mokume の readPixels と同じ (左上が原点・y は下向き)
        #expect(raster[20, 20] > 0.99)
        #expect(raster[20, 60] < 0.01)
    }

    @Test("半径 12 の円は、画素ごとに解析的な面積と 0.1 以内で、総和が πr² に近い")
    func circle() throws {
        let raster = try CoreSVGReference.render(
            svg: Self.svg("<circle cx='64.3' cy='63.8' r='12' fill='white'/>"), width: 128, height: 128)
        let analytic = CoverageReference.circleCoverage(
            center: SIMD2(64.3, 63.8), radius: 12, width: 128, height: 128)
        let worst = zip(raster.coverage, analytic).map { abs($0 - $1) }.max() ?? 0
        #expect(worst < 0.1, "画素ごとの最大の差 \(worst)")
        #expect(abs(Self.total(raster.coverage) - .pi * 144) < 2, "総和 \(Self.total(raster.coverage))")
    }

    /// #2880 の最小の再現と同じ一筆書きの五芒星。中央の五角形は回り数が 2 で、evenodd では抜け、nonzero では塗られる。
    private static func star(_ rule: String) -> String {
        svg(
            "<path d='M64 8 L84 72 L30 34 L98 34 L44 72 Z' fill='white' fill-rule='\(rule)'/>",
            width: 128, height: 128)
    }

    @Test("evenodd の五芒星は中央が抜け、nonzero は中央も塗られる (どちらも先端は塗られる)")
    func fillRule() throws {
        let evenOdd = try CoreSVGReference.render(svg: Self.star("evenodd"), width: 128, height: 128)
        let nonzero = try CoreSVGReference.render(svg: Self.star("nonzero"), width: 128, height: 128)
        #expect(evenOdd[64, 22] > 0.99 && nonzero[64, 22] > 0.99, "上の先端")
        #expect(evenOdd[64, 40] < 0.01, "evenodd の中央が塗られている: \(evenOdd[64, 40])")
        #expect(nonzero[64, 40] > 0.99, "nonzero の中央が塗られていない: \(nonzero[64, 40])")
    }

    @Test("群の opacity は群として 1 度だけ掛かる (重なった所も opacity のまま・子ごとに掛けると 1−(1−o)² で濃くなる)")
    func groupOpacity() throws {
        let raster = try CoreSVGReference.render(
            svg: Self.svg(
                "<g opacity='0.8'><circle cx='50' cy='64' r='25' fill='white'/>"
                    + "<circle cx='78' cy='64' r='25' fill='white'/></g>"),
            width: 128, height: 128)
        #expect(abs(raster[64, 64] - 0.8) < 0.01, "重なった所 (両方の円の中) \(raster[64, 64])")
        #expect(abs(raster[40, 64] - 0.8) < 0.01, "片方だけの所 \(raster[40, 64])")
        // 子ごとに掛けるなら 0.96
        #expect(raster[64, 64] < 0.9)
    }

    // MARK: - 白黒と重心の道具

    @Test("halfTone は 0.5 以上を真にし、境目の 0.5 は真")
    func halfTone() {
        #expect(CoreSVGReference.halfTone([0, 0.49, 0.5, 0.51, 1]) == [false, false, true, true, true])
    }

    @Test("centroid は被覆で重みを付ける。画素の中心は +0.5・被覆が 0 なら nil")
    func centroid() throws {
        // 4×1: 左から 1・0・0・1 → 重心は x = 2 (中心の 0.5 と 3.5 の平均)
        let even = try #require(CoreSVGReference.centroid([1, 0, 0, 1], width: 4))
        #expect(even == SIMD2(2, 0.5))
        // 重みで寄る: 左の 1 と右の 0.5 → (0.5·1 + 3.5·0.5) / 1.5
        let weighted = try #require(CoreSVGReference.centroid([1, 0, 0, 0.5], width: 4))
        #expect(abs(weighted.x - (0.5 + 1.75) / 1.5) < 1e-12)
        #expect(CoreSVGReference.centroid([0, 0], width: 2) == nil)
    }

    @Test("edgePixels は縁の画素の数 (面の端も縁)")
    func counts() {
        // 3×3 の面で中央の 1 画素だけ真 → 縁 1。全部真 → 面の端の 8 画素が縁で中央は縁でない
        var one = [Bool](repeating: false, count: 9)
        one[4] = true
        #expect(CoreSVGReference.edgePixels(one, width: 3) == 1)
        #expect(CoreSVGReference.edgePixels([Bool](repeating: true, count: 9), width: 3) == 8)
    }

    @Test("被覆の mismatches は、白黒が食い違い差が margin を越える画素だけを数える。差がちょうど margin なら数えない")
    func coverageMismatches() {
        // 0.5 と 0.25 (差 0.25 = margin) は数えず、0.5 と 0.125 は数える。白黒が同じ 0.75 と 0.5 は差が大きくても数えない
        #expect(CoreSVGReference.mismatches([0.5, 0.5, 0.75, 0.25], [0.25, 0.125, 0.5, 0.75], margin: 0.25) == 2)
        // margin が 0 なら、白黒の食い違いをすべて数える
        #expect(CoreSVGReference.mismatches([0.5, 0.5, 0.75], [0.25, 0.125, 0.5], margin: 0) == 2)
    }

    /// 正方形の 1 辺を、画素の中心から 0.018 画素以内へ通し、参照の被覆を辺の座標から計算した被覆と比べる。**赤なら参照の
    /// 誤差が幅を越えた** — OS の版で参照が変わったので、`SVGCoverageTests` の赤を描画の誤りと読む前に、ここの値から
    /// 幅を見直す。見るのはこの 8 つの傾きと 3 つの拡大率だけで、起こりうる最大の誤差は出ない (緑でも、幅を狭めてよい
    /// 根拠にはならない)。
    @Test("8 つの傾きの直線の辺が画素の中心のそばを通るとき、参照の被覆の誤差は、白黒を決めない幅に収まる (#4366)")
    func straightEdgeErrorStaysWithinTheTieMargin() throws {
        let slopes: [(Double, Double)] = [(0, 1), (1, 1), (1, 2), (2, 1), (1, 3), (3, 1), (2, 3), (1, 4)]
        var worst = 0.0, compared = 0
        for (rise, run) in slopes {
            for scale in [0.83, 1.0, 1.17] {
                for step in -6...6 {
                    let angle = atan2(rise, run) + 0.0002, half = 25 * scale
                    // 上の辺の中点を、面の中央の画素の中心から法線の向きに 0.003 画素刻みでずらす
                    let normal = SIMD2(-sin(angle), cos(angle))
                    let center = SIMD2(64.5, 64.5) + normal * (half + Double(step) * 0.003)
                    let polygon = CoverageReference.rotatedRect(
                        center: center, half: SIMD2(half, half), angle: angle)
                    let raster = try CoreSVGReference.render(
                        svg: Self.svg(
                            "<g transform='translate(\(center.x) \(center.y)) rotate(\(angle * 180 / .pi)) scale(\(scale))'>"
                                + "<path d='M-25 -25 H25 V25 H-25 Z' fill='white'/></g>"),
                        width: 128, height: 128)
                    // 面積を計算するのは縁の画素だけ (全画素で計算すると、所要のほとんどを占める)
                    for (index, drawn) in raster.coverage.enumerated() where drawn > 0 && drawn < 1 {
                        let exact = CoverageReference.polygonArea(polygon, pixel: index % 128, index / 128)
                        guard abs(exact - 0.5) < 0.03 else { continue }
                        worst = max(worst, abs(drawn - exact))
                        compared += 1
                    }
                }
            }
        }
        #expect(compared > 1000, "比べた画素が少なすぎる: \(compared)")
        #expect(
            worst <= CoreSVGReference.tieMargin,
            "参照の誤差の最大 \(worst * 255)/255 が、幅 \(CoreSVGReference.tieMargin * 255)/255 を越えた (比べた画素 \(compared))")
    }

    @Test("ties は参照の被覆が 0.5 から 5/255 以内の画素だけ。123/255 と 132/255 は入り、0.5 から離れた画素 (本当の塗り欠け) は入らない (#3868・#4366)")
    func tiesCoverTheMarginOnly() {
        let reference = [127.0 / 255, 128.0 / 255, 0.5, 123.0 / 255, 132.0 / 255, 122.0 / 255, 133.0 / 255, 0.4, 0.6, 0, 1]
        #expect(
            CoreSVGReference.ties(reference)
                == [true, true, true, true, true, false, false, false, false, false, false])
    }

    @Test("ties の画素は mismatches の数と centroid から外れ、外れない画素の食い違いは今までどおり数える (#3868)")
    func tiesAreExcludedButRealMismatchesAreNot() {
        // 画素 0 は参照 127/255 で mokume が 1 (タイ)・画素 1 は参照 0.4 で mokume が 1 (0.5 から離れた本当の食い違い)
        let measured = [1.0, 1.0, 0.0, 0.0]
        let reference = [127.0 / 255, 0.4, 0.0, 0.0]
        #expect(CoreSVGReference.mismatches(measured, reference, margin: 0) == 2)
        let ties = CoreSVGReference.ties(reference)
        #expect(CoreSVGReference.mismatches(measured, reference, margin: 0, ties: ties) == 1)
        // 重心: 画素 0 を外すと、画素 1 だけの (1.5, 0.5)
        let centroid = CoreSVGReference.centroid(measured, width: 4, excluding: ties)
        #expect(centroid == SIMD2(1.5, 0.5))
    }
}
