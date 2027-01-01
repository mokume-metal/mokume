// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CoreGraphics
import CoreText
import Foundation
import simd
import Testing

@testable import MokumeCore

/// 値としての道 (``Path``) の問いと、円からの作り方 (#3561)。GPU は要らない。
@Suite("道の問い (値)")
nonisolated struct PathValueTests {
    private func square(closed: Bool = true) -> Path {
        Path(subpaths: [
            Path.Subpath(
                points: [[0, 0], [100, 0], [100, 100], [0, 100]], isClosed: closed,
                isCurveStep: [false, false, false, false])
        ])
    }

    @Test("円から作った道の長さは 2πr に近く、刻みの細かさで決まる隔たりに収まる。中心は内側で、外は外側")
    func aCircleBecomesAPath() {
        for radius: Float in [10, 0.5, 300] {
            let path = Path(Circle(center: [0, 0], radius: radius))
            let exact = 2 * Float.pi * radius
            #expect(path.length <= exact, "折れ線は円周より短い")
            #expect(path.length > exact * 0.9995, "r=\(radius): \(path.length) / \(exact)")
            #expect(path.contains([0, 0]))
            #expect(!path.contains([radius * 1.1, 0]))
            #expect(path.contains([radius * 0.9, 0]))
        }
        let ten = Path(Circle(center: [0, 0], radius: 10))
        #expect(ten.contains([0, 0]) && !ten.contains([11, 0]))
        #expect(abs(ten.length - 2 * .pi * 10) < 0.02, "半径 10: \(ten.length)")
    }

    @Test("半径が 0 以下か数でない円は、空の道になる")
    func degenerateCirclesAreEmpty() {
        for radius: Float in [0, -5, .nan, .infinity] {
            let path = Path(Circle(center: [3, 4], radius: radius))
            #expect(path.length == 0 && !path.contains([3, 4]), "r=\(radius)")
        }
        #expect(Path(Circle(center: [.nan, 0], radius: 5)).length == 0)
    }

    @Test("空の道は、長さが 0・内側は常に偽・point(at:) は原点")
    func theEmptyPath() {
        let path = Path()
        #expect(path.length == 0)
        #expect(!path.contains([0, 0]) && !path.contains([1e9, -1e9]))
        for t: Float in [0, 0.5, 1, -3, .nan, .infinity] {
            #expect(path.point(at: t) == Vector2(0, 0), "t=\(t)")
        }
    }

    @Test("正方形の長さ・弧長の点・内側。開いていれば閉じる辺を数えない")
    func aSquare() {
        let closed = square()
        #expect(closed.length == 400)
        #expect(closed.point(at: 0) == [0, 0])
        #expect(closed.point(at: 0.25) == [100, 0])
        #expect(closed.point(at: 0.5) == [100, 100])
        #expect(closed.point(at: 0.75) == [0, 100])
        #expect(closed.point(at: 1) == [0, 0], "閉じた道の終点は始点に戻る")
        #expect(closed.point(at: 0.125) == [50, 0])
        #expect(closed.contains([50, 50]) && !closed.contains([150, 50]) && !closed.contains([50, -1]))

        let open = square(closed: false)
        #expect(open.length == 300, "閉じる辺 (0,100)→(0,0) を数えない")
        #expect(open.point(at: 1) == [0, 100])
        #expect(open.contains([50, 50]), "塗りと contains では閉じた形として扱う")
    }

    @Test("t は 0…1 に締め、数でない t は 0 として扱う")
    func tIsClamped() {
        let path = square()
        #expect(path.point(at: -1) == path.point(at: 0))
        #expect(path.point(at: 7) == path.point(at: 1))
        #expect(path.point(at: Float.infinity) == path.point(at: 1))
        #expect(path.point(at: -Float.infinity) == path.point(at: 0))
        #expect(path.point(at: Float.nan) == path.point(at: 0), "数でない t は始点")
    }

    @Test("長さ 0 の道 (点が 1 つ・全部同じ所) は、最初の点を返し、落ちない")
    func zeroLengthPaths() {
        let dot = Path(subpaths: [Path.Subpath(points: [[7, 8]], isClosed: false, isCurveStep: [false])])
        #expect(dot.length == 0)
        #expect(dot.point(at: 0.5) == [7, 8])
        #expect(!dot.contains([7, 8]))
        let stacked = Path(subpaths: [
            Path.Subpath(points: [[3, 3], [3, 3], [3, 3]], isClosed: true, isCurveStep: [false, false, false])
        ])
        #expect(stacked.point(at: 1) == [3, 3])
    }

    @Test("部分道が複数あるとき、辿る順は並べた順で、継ぎ目の間の辺は数えない")
    func severalSubpaths() {
        let path = Path(subpaths: [
            Path.Subpath(points: [[0, 0], [10, 0]], isClosed: false, isCurveStep: [false, false]),
            Path.Subpath(points: [[100, 100], [100, 120]], isClosed: false, isCurveStep: [false, false]),
        ])
        #expect(path.length == 30)
        #expect(path.point(at: 0.5) == [100, 105], "15 進んだ所: 1 本目の 10 の後、2 本目の始点から 5")
        #expect(path.point(at: 1) == [100, 120])
        #expect(path.point(at: 0) == [0, 0])
    }

    @Test("内側は回り数で決める: 逆向きの穴は抜け、同じ向きの周は内側のまま")
    func windingRule() {
        func ring(_ low: Float, _ high: Float, clockwise: Bool) -> Path.Subpath {
            let corners: [SIMD2<Float>] = [[low, low], [high, low], [high, high], [low, high]]
            return Path.Subpath(
                points: clockwise ? corners : corners.reversed(), isClosed: true,
                isCurveStep: [false, false, false, false])
        }
        let hole = Path(subpaths: [ring(0, 100, clockwise: true), ring(25, 75, clockwise: false)])
        #expect(!hole.contains([50, 50]), "逆回りの穴")
        #expect(hole.contains([10, 10]))
        let same = Path(subpaths: [ring(0, 100, clockwise: true), ring(25, 75, clockwise: true)])
        #expect(same.contains([50, 50]), "同じ向きの周は回り数 2 で内側 (画面の塗りと同じ)")
        #expect(same.contains([10, 10]))
        #expect(!same.contains([150, 50]))
    }

    @Test("座標が ±3e38 級でも、弧長の歩みは Double で行い、point(at:) は端を取り違えない")
    func hugeCoordinates() {
        let path = Path(subpaths: [
            Path.Subpath(points: [[-3e38, 0], [3e38, 0]], isClosed: false, isCurveStep: [false, false])
        ])
        #expect(path.length.isInfinite, "Float に収まらない長さは無限になる (length は Float)")
        #expect(path.point(at: 0) == [-3e38, 0], "始点を返す (終点ではない)")
        #expect(path.point(at: 1) == [3e38, 0])
        let middle = path.point(at: 0.5)
        #expect(abs(middle.x) < 1e32 && middle.y == 0, "真ん中: \(middle)")
        let quarter = path.point(at: 0.25)
        #expect(abs(quarter.x - -1.5e38) < 1e32, "\(quarter)")
    }

    @Test("大きな半径の円も、刻みの上限 2048 本まで細かく刻む (Float で作ると 8 角形に退化していた)")
    func largeCirclesAreNotOctagons() {
        for radius: Float in [1e5, 7e5, 1e6, 1e9, 1e14, 1e15, 1e30] {
            let count = Path(Circle(center: [0, 0], radius: radius)).subpaths[0].points.count
            #expect(count > 100, "r=\(radius): \(count) 本")
        }
        #expect(Path(Circle(center: [0, 0], radius: 1e9)).subpaths[0].points.count == 2048)
        for radius: Float in [1e15, 1e30] {
            #expect(Path(Circle(center: [0, 0], radius: radius)).subpaths[0].points.count == 2048, "r=\(radius): 精度が尽きたら上限に倒す")
        }
        #expect(Path(Circle(center: [0, 0], radius: 1e6)).subpaths[0].points.count == 2048)
        // 刻みは半径が上がるほど増える (単調)
        let counts = [10, 100, 1000, 10000].map { Path(Circle(center: [0, 0], radius: Float($0))).subpaths[0].points.count }
        #expect(counts == counts.sorted())
    }

    @Test("座標が 1e19 を越える道でも、contains は辺を数え落とさない (差と積は Double)")
    func containsWithHugeCoordinates() {
        let huge = Path(Circle(center: [0, 0], radius: 1e20))
        #expect(huge.contains([0, 0]), "中心は内側")
        #expect(huge.contains([5e19, 0]) && !huge.contains([3e20, 0]))
        let box = Path(subpaths: [
            Path.Subpath(
                points: [[-1e30, -1e30], [1e30, -1e30], [1e30, 1e30], [-1e30, 1e30]], isClosed: true,
                isCurveStep: [false, false, false, false])
        ])
        #expect(box.contains([0, 0]) && !box.contains([2e30, 0]))
        // 斜めの辺で、差と積が両方 Float を越える (inf - inf で辺を数え落とす)
        let triangle = Path(subpaths: [
            Path.Subpath(
                points: [[-1e20, -1e20], [1e20, 1e20], [-1e20, 1e20]], isClosed: true,
                isCurveStep: [false, false, false])
        ])
        #expect(triangle.contains([-1e19, 1e19]), "内側")
        #expect(!triangle.contains([1e19, -1e19]), "外側")
    }

    @Test("数でない点は内側ではない")
    func nonFiniteProbe() {
        let path = square()
        #expect(!path.contains([.nan, 50]) && !path.contains([50, .infinity]))
    }

    // MARK: - 最寄りの点 (#4270)

    /// `createPath` の (0, 0)→(100, 0)→(100, 100) と同じ部分道。
    private func ell(closed: Bool) -> Path {
        Path(subpaths: [
            Path.Subpath(
                points: [[0, 0], [100, 0], [100, 100]], isClosed: closed, isCurveStep: [false, false, false])
        ])
    }

    @Test("円の最寄りの点: 外からも内側からも輪郭の上の点を返す")
    func nearestPointOnACircle() throws {
        let circle = Path(Circle(center: [100, 100], radius: 50))
        let outside = try #require(circle.nearestPoint(to: [200, 100]))
        #expect(outside.distance(to: [150, 100]) <= 0.05, "\(outside)")
        // 内側から問うと、(100, 150) の頂点を挟む 2 本の弦への垂線の足が最寄りになる。足は輪郭の上 (中心から
        // 50±0.02) で問うた点から 20±0.05 にあり、頂点からは弦に沿って 20 × sin(刻みの角 / 2) ずれる (半径 50 は
        // 112 本で 0.56)
        let inside = try #require(circle.nearestPoint(to: [100, 130]))
        let steps = Float(circle.subpaths[0].points.count)
        #expect(abs(inside.distance(to: [100, 100]) - 50) <= 0.02, "塗りの内外ではなく輪郭への最寄り: \(inside)")
        #expect(abs(inside.distance(to: [100, 130]) - 20) <= 0.05, "\(inside)")
        #expect(inside.distance(to: [100, 150]) <= 20 * sin(.pi / steps) + 0.01, "\(inside)")
        #expect(inside.y > 149, "上の縁 (下の縁や塗りの中ではない): \(inside)")
    }

    @Test("開いた L 字は閉じる辺を数えず、閉じた L 字は閉じる辺の上の点を返す")
    func nearestPointHonoursTheClosingEdge() throws {
        let open = try #require(ell(closed: false).nearestPoint(to: [20, 100]))
        #expect(open == [100, 100], "開いたまま: 端の点 (距離 80)")
        #expect(abs(open.distance(to: [20, 100]) - 80) < 1e-4)
        let closed = try #require(ell(closed: true).nearestPoint(to: [20, 100]))
        #expect(closed.distance(to: [60, 60]) < 1e-4, "閉じる辺 (100,100)→(0,0) の上: \(closed)")
        #expect(abs(closed.distance(to: [20, 100]) - 40 * Float(2).squareRoot()) < 1e-3, "距離 約 56.6")
    }

    @Test("辺の外へは出さず、端に締める")
    func nearestPointIsClampedToTheEdge() {
        let segment = Path(subpaths: [
            Path.Subpath(points: [[0, 0], [100, 0]], isClosed: false, isCurveStep: [false, false])
        ])
        #expect(segment.nearestPoint(to: [-30, 40]) == [0, 0])
        #expect(segment.nearestPoint(to: [130, -40]) == [100, 0])
        #expect(segment.nearestPoint(to: [40, 25]) == [40, 0])
    }

    @Test("空のパスは nil。点が 1 つだけの部分道はその点。数でない点は nil で落ちない")
    func nearestPointBoundaries() {
        #expect(Path().nearestPoint(to: [0, 0]) == nil)
        #expect(Path(subpaths: [Path.Subpath(points: [], isClosed: false, isCurveStep: [])]).nearestPoint(to: [1, 1]) == nil)
        let dot = Path(subpaths: [Path.Subpath(points: [[7, 8]], isClosed: false, isCurveStep: [false])])
        #expect(dot.nearestPoint(to: [100, 100]) == [7, 8])
        for probe: Vector2 in [[.nan, 0], [0, .nan], [.infinity, 0], [0, -.infinity]] {
            #expect(square().nearestPoint(to: probe) == nil, "\(probe)")
        }
    }

    @Test("数でない座標を端に持つ辺は数えず、残りの辺から答える")
    func nearestPointSkipsNonFiniteEdges() {
        let broken = Path(subpaths: [
            Path.Subpath(
                points: [[0, 0], [.nan, 50], [100, 0], [200, 0]], isClosed: false,
                isCurveStep: [false, false, false, false])
        ])
        // (0,0)→NaN と NaN→(100,0) は数えず、(100,0)→(200,0) だけが残る
        #expect(broken.nearestPoint(to: [50, 10]) == [100, 0])
        let allBroken = Path(subpaths: [
            Path.Subpath(points: [[.nan, 0], [.infinity, 1]], isClosed: false, isCurveStep: [false, false])
        ])
        #expect(allBroken.nearestPoint(to: [0, 0]) == nil, "数えられる辺が無ければ答えは無い")
    }

    @Test("距離が等しい点が複数あれば、弧長の順で最初のものを返し、同じ入力に同じ答えを返す")
    func nearestPointTiesFollowArcLength() throws {
        // 正方形の中心からは 4 辺の中点が等距離。最初の辺 (0,0)→(100,0) の中点を返す
        #expect(square().nearestPoint(to: [50, 50]) == [50, 0])
        // 部分道の並び: 後の部分道に同じ距離の点があっても、先の部分道の点
        let twins = Path(subpaths: [
            Path.Subpath(points: [[0, 10], [10, 10]], isClosed: false, isCurveStep: [false, false]),
            Path.Subpath(points: [[0, -10], [10, -10]], isClosed: false, isCurveStep: [false, false]),
        ])
        #expect(twins.nearestPoint(to: [5, 0]) == [5, 10])
        // 円の中心からは、刻んだ辺の中点がどれも (丸めの差を除いて) 等距離。最初の辺の中点を返す
        let circle = Path(Circle(center: [100, 100], radius: 50))
        let points = circle.subpaths[0].points
        let firstMidpoint = Vector2((points[0] + points[1]) / 2)
        let fromCentre = try #require(circle.nearestPoint(to: [100, 100]))
        #expect(fromCentre.distance(to: firstMidpoint) < 1e-3, "\(fromCentre) / \(firstMidpoint)")
        #expect(circle.nearestPoint(to: [100, 100]) == fromCentre)
    }

    @Test("Float の引き算で打ち消した頂点か問う点では、説明文のとおり最初の辺でない点を返しうる。どちらも 1 度だけ丸めれば最初の辺")
    func nearestPointTieAfterCancellation() throws {
        /// `centre` を中心に作った半径 1 の正 64 角形。座標は Double で求めて 1 度だけ丸める
        func ring(_ x: Double, _ y: Double) -> [SIMD2<Float>] {
            (0..<64).map { index in
                let turn = 2 * Double.pi * Double(index) / 64
                return SIMD2(Float(x + cos(turn)), Float(y + sin(turn)))
            }
        }
        func nearestEdge(_ points: [SIMD2<Float>], from centre: Vector2) throws -> Int? {
            let near = try #require(polyline(points, closed: true).nearestPoint(to: centre))
            return points.indices.first { index in
                polyline([points[index], points[(index + 1) % points.count]]).nearestPoint(to: centre) == near
            }
        }
        #expect(try nearestEdge(ring(1000, 1000), from: [1000, 1000]) == 0, "その場で問えば最初の辺")
        #expect(try nearestEdge(ring(1000, 1000).map { $0 - SIMD2(1000, 1000) }, from: [0, 0]) == 5, "頂点を引き算で動かす")
        // いちど Float に丸めた頂点は、引き算だけを Double にしても外れたまま
        let movedInDouble = ring(1000, 1000).map { SIMD2(Float(Double($0.x) - 1000), Float(Double($0.y) - 1000)) }
        #expect(try nearestEdge(movedInDouble, from: [0, 0]) == 5, "引き算だけを Double にする")
        #expect(try nearestEdge(ring(0, 0), from: [0, 0]) == 0, "初めから原点に作る")
        // 問う点だけを引き算で作る (マウスの座標から置き場を引く形)
        #expect(try nearestEdge(ring(0.3, 0.7), from: Vector2(Float(0.3), Float(0.7))) == 0)
        #expect(try nearestEdge(ring(0.3, 0.7), from: Vector2(Float(1000.3) - 1000, Float(1000.7) - 1000)) != 0)
        #expect(try nearestEdge(ring(1000.3, 1000.7), from: Vector2(1000.3, 1000.7)) == 0, "引き算をせず、置いた場所のまま問う")
    }

    @Test("同点とみなす幅は Float の刻みの数個ぶんで、座標が大きくても本当に近いほうを返す", arguments: [Float(0), 1e3, 1e6])
    func nearestPointTieMarginFollowsFloatSpacing(offset: Float) throws {
        // 0.5 上と 0.3 下に平行な 2 本。下の線のほうが 0.2 近い (1e6 では Float の刻みが 0.0625 なので、
        // 0.2 は刻みの 3 つぶんを越える本物の差)
        let lines = Path(subpaths: [
            Path.Subpath(points: [[offset, offset + 0.5], [offset + 10, offset + 0.5]], isClosed: false, isCurveStep: [false, false]),
            Path.Subpath(points: [[offset, offset - 0.3], [offset + 10, offset - 0.3]], isClosed: false, isCurveStep: [false, false]),
        ])
        let near = try #require(lines.nearestPoint(to: [offset + 5, offset]))
        #expect(near == Vector2(offset + 5, offset - 0.3), "off=\(offset): \(near)")
    }

    @Test("円の中心から問うと、中心と半径によらず最初の辺の中点を返す (頂点の丸めは半径の大きさで効く)")
    func nearestPointTieAtCircleCentreForAnyCircle() throws {
        func firstEdgeIsNearest(_ centre: Vector2, _ radius: Float) throws -> Bool {
            let circle = Path(Circle(center: centre, radius: radius))
            let points = circle.subpaths[0].points
            // 最初の辺だけの道で問うた答え (その辺の上の最寄り) と同じ点か
            let firstEdge = Path(subpaths: [
                Path.Subpath(points: [points[0], points[1]], isClosed: false, isCurveStep: [true, true])
            ])
            return try circle.nearestPoint(to: centre) == #require(firstEdge.nearestPoint(to: centre))
        }
        // 中心の座標が 0 に近い頂点を作る円: 頂点の座標は小さくても、丸めは中心と半径の大きさで効く
        for centre in [Vector2(-50, 0), Vector2(-100, 0), Vector2(-200, 0)] {
            #expect(try firstEdgeIsNearest(centre, abs(centre.x)), "中心 \(centre)")
        }
        // 中心と半径を振る (決め打ちの種の線形合同法)
        var state: UInt64 = 4286
        func next(_ range: ClosedRange<Double>) -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + (range.upperBound - range.lowerBound) * Double(state >> 11) / Double(UInt64(1) << 53)
        }
        // 半径が中心の座標より大きい円 (頂点と中心の差が座標より大きい) を後半に厚く
        var missed: [String] = []
        for (count, exponents) in [(1000, -1.0...4.0), (2000, 2.0...4.0)] {
            for _ in 0..<count {
                let centre = Vector2(Float(next(-1000...1000)), Float(next(-1000...1000)))
                let radius = Float(pow(10, next(exponents)))
                if try !firstEdgeIsNearest(centre, radius) { missed.append("中心 \(centre) 半径 \(radius)") }
            }
        }
        #expect(missed.isEmpty, "\(missed.count) 回: \(missed.prefix(3))")
    }

    @Test("片方の軸だけ座標が大きくても、もう一方の軸の向きで本当に近いほうを返す")
    func nearestPointTieMarginIsPerAxis() throws {
        func lines(_ x: Float, _ above: Float, _ below: Float) -> Path {
            Path(subpaths: [
                Path.Subpath(points: [[x, above], [x + 10, above]], isClosed: false, isCurveStep: [false, false]),
                Path.Subpath(points: [[x, below], [x + 10, below]], isClosed: false, isCurveStep: [false, false]),
            ])
        }
        // x は 1e6 (刻み 0.0625) でも、y の差 0.05 は y の刻みより十分大きい本物の差
        #expect(lines(1e6, 0.1, -0.05).nearestPoint(to: [1e6 + 5, 0]) == Vector2(1e6 + 5, -0.05))
        #expect(lines(1e4, 1e-3, -5e-4).nearestPoint(to: [1e4 + 5, 0]) == Vector2(1e4 + 5, -5e-4))
    }

    // MARK: - 交点 (#4269)

    private func polyline(_ points: [SIMD2<Float>], closed: Bool = false) -> Path {
        Path(subpaths: [
            Path.Subpath(points: points, isClosed: closed, isCurveStep: Array(repeating: false, count: points.count))
        ])
    }

    /// `createPath` の中で `vertex(start)` と `bezierVertex(c1, c2, end)` を並べたのと同じ部分道 (既定の刻み 20 本)。
    private func bezier(_ start: SIMD2<Float>, _ c1: SIMD2<Float>, _ c2: SIMD2<Float>, _ end: SIMD2<Float>) -> Path {
        polyline([start] + (1...20).map { Canvas.cubicPoint(start, c1, c2, end, Float($0) / 20) })
    }

    @Test("円と円の交点は 2 つで、どちらも真の交点から 0.1 以内")
    func intersectionsOfTwoCircles() {
        let a = Path(Circle(center: [100, 100], radius: 50))
        let b = Path(Circle(center: [160, 100], radius: 50))
        let crossings = a.intersections(with: b)
        #expect(crossings.count == 2, "\(crossings)")
        #expect(crossings.contains { $0.distance(to: [130, 60]) <= 0.1 }, "\(crossings)")
        #expect(crossings.contains { $0.distance(to: [130, 140]) <= 0.1 }, "\(crossings)")
    }

    @Test("開いた線同士は閉じる辺を数えない。交点は 1 つ")
    func intersectionsOfOpenLines() {
        let rising = polyline([[0, 0], [100, 100]])
        let falling = polyline([[0, 100], [100, 0]])
        #expect(rising.intersections(with: falling) == [[50, 50]])
        // 開いた L 字は、閉じる辺 (100,100)→(0,0) を数えない。閉じれば閉じる辺の上でも交わる
        let ell: [SIMD2<Float>] = [[0, 0], [100, 0], [100, 100]]
        let cut = polyline([[0, 50], [60, 50]])
        #expect(polyline(ell).intersections(with: cut).isEmpty)
        #expect(polyline(ell, closed: true).intersections(with: cut) == [[50, 50]])
        // other の側の開いたパスも同じ
        #expect(cut.intersections(with: polyline(ell)).isEmpty)
        #expect(cut.intersections(with: polyline(ell, closed: true)) == [[50, 50]])
    }

    @Test("作例の 2 本のベジェ (刻み 20 本) は 3 点で交わり、点はどちらの線の上にもある")
    func intersectionsOfTheExampleBeziers() throws {
        let p = bezier([40, 230], [120, -40], [260, 340], [360, 60])
        let q = bezier([40, 90], [160, 300], [250, -60], [360, 200])
        let crossings = p.intersections(with: q)
        #expect(crossings.count == 3, "\(crossings)")
        for crossing in crossings {
            let onP = try #require(p.nearestPoint(to: crossing))
            let onQ = try #require(q.nearestPoint(to: crossing))
            #expect(onP.distance(to: crossing) < 1e-3 && onQ.distance(to: crossing) < 1e-3, "\(crossing)")
        }
    }

    @Test("離れた 2 円・空のパス・数でない座標の辺は、交点を返さず落ちない")
    func intersectionsBoundaries() {
        let left = Path(Circle(center: [0, 0], radius: 50))
        #expect(left.intersections(with: Path(Circle(center: [300, 0], radius: 50))).isEmpty)
        #expect(left.intersections(with: Path()).isEmpty)
        #expect(Path().intersections(with: left).isEmpty)
        // 数でない座標を端に持つ辺は数えず、残りの辺の交点だけを返す
        let broken = polyline([[0, 0], [.nan, 50], [0, 100], [100, 0]])
        let horizontal = polyline([[-10, 50], [110, 50]])
        #expect(broken.intersections(with: horizontal) == [[50, 50]], "(0,100)→(100,0) だけが残る")
        #expect(horizontal.intersections(with: broken) == [[50, 50]])
        #expect(polyline([[.infinity, 0], [0, .nan]]).intersections(with: horizontal).isEmpty)
    }

    @Test("返す点は self の弧長の順。同じ入力に同じ答えを返す")
    func intersectionsFollowArcLength() {
        // 横に走る self を、other が右から左へ 3 回横切る。other の順ではなく self の順に並ぶ
        let along = polyline([[0, 0], [300, 0]])
        let zigzag = polyline([[250, -10], [250, 10], [150, 10], [150, -10], [50, -10], [50, 10]])
        let crossings = along.intersections(with: zigzag)
        #expect(crossings == [[50, 0], [150, 0], [250, 0]])
        #expect(zigzag.intersections(with: along) == [[250, 0], [150, 0], [50, 0]], "other と入れ替えれば逆順")
        // 部分道を並べた順に辿る
        let twoParts = Path(subpaths: [
            Path.Subpath(points: [[0, 20], [300, 20]], isClosed: false, isCurveStep: [false, false]),
            Path.Subpath(points: [[0, -20], [300, -20]], isClosed: false, isCurveStep: [false, false]),
        ])
        let vertical = polyline([[100, -50], [100, 50]])
        #expect(twoParts.intersections(with: vertical) == [[100, 20], [100, -20]])
        #expect(along.intersections(with: zigzag) == crossings)
    }

    @Test("辺の端で交わる点は 1 つに畳み、線の端に触れる点も返す")
    func intersectionsAtVertices() {
        let vertical = polyline([[50, 0], [50, 100]])
        // self の頂点で交わる: 隣り合う 2 本の辺が同じ点を返す
        let bent = polyline([[0, 50], [50, 50], [100, 60]])
        #expect(bent.intersections(with: vertical) == [[50, 50]])
        // other の頂点で交わる
        let otherBent = polyline([[50, 0], [50, 50], [60, 100]])
        #expect(polyline([[0, 50], [100, 50]]).intersections(with: otherBent) == [[50, 50]])
        // 両方の頂点で交わる (4 本の組が同じ点を返す)
        #expect(bent.intersections(with: otherBent) == [[50, 50]])
        // 開いた線の終点が other の上に乗る (端の t = 1)
        #expect(polyline([[0, 50], [50, 50]]).intersections(with: vertical) == [[50, 50]])
        // 開いた線の始点が other の上に乗る (端の t = 0)
        #expect(polyline([[50, 50], [100, 50]]).intersections(with: vertical) == [[50, 50]])
        // 閉じた部分道の始点で交わる: 最初の辺と閉じる辺が、離れた弧長で同じ点を返す
        let diamond = polyline([[50, 40], [60, 50], [50, 60], [40, 50]], closed: true)
        let across = polyline([[0, 40], [100, 40]])
        #expect(diamond.intersections(with: across) == [[50, 40]])
        // 畳むのは辺の端の交点だけ。辺の途中の 2 点は、座標の刻みほどに近くても畳まない
        let straight = polyline([[0, 0], [100, 0]])
        let hairpin = polyline([[50, -10], [50, 10], [50.00005, 10], [50.00005, -10]])
        #expect(straight.intersections(with: hairpin) == [[50, 0], [50.00005, 0]])
    }

    @Test("同じ直線の上で重なる辺は交点を返さない")
    func overlappingEdgesHaveNoCrossings() {
        let a = polyline([[0, 0], [100, 0]])
        let b = polyline([[50, 0], [150, 0]])
        #expect(a.intersections(with: b).isEmpty)
        let diagonal = polyline([[0, 0], [10, 10]])
        #expect(diagonal.intersections(with: polyline([[5, 5], [20, 20]])).isEmpty)
        #expect(a.intersections(with: a).isEmpty, "自分自身とも、重なる辺は返さない")
    }

    /// 検査の入力を決まった順に作る (線形合同法)。同じ種なら同じ並び。
    private struct Sequence {
        var state: UInt64
        mutating func next(in range: ClosedRange<Double>) -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let unit = Double(state >> 11) / Double(UInt64(1) << 53)
            return range.lowerBound + (range.upperBound - range.lowerBound) * unit
        }
    }

    @Test("Float に丸めて直線からわずかに外れた重なる辺も、交点を返さない。浅い角度の本物の交わりは返す")
    func roundedOverlapsHaveNoCrossings() {
        var sequence = Sequence(state: 4269)
        var spurious: [String] = []
        for _ in 0..<500 {
            let direction = SIMD2(sequence.next(in: -1...1), sequence.next(in: -1...1))
            let origin = SIMD2(sequence.next(in: -500...500), sequence.next(in: -500...500))
            func at(_ along: Double) -> SIMD2<Float> {
                let point = origin + direction * along
                return SIMD2(Float(point.x), Float(point.y))
            }
            // 同じ直線の上の 0…100 と 30…150 を、それぞれ Float に丸める
            let found = polyline([at(0), at(100)]).intersections(with: polyline([at(30), at(150)]))
            if !found.isEmpty { spurious.append("\(origin) \(direction): \(found)") }
        }
        #expect(spurious.isEmpty, "\(spurious.count) 件: \(spurious.prefix(3))")
        // 重なりが小さい同じ長さの 2 辺: 一方の端は他方の辺を延ばした先にあり、端の丸めのずれが延ばした比で広がる
        var stretched: [String] = []
        for _ in 0..<500 {
            let direction = SIMD2(sequence.next(in: -1...1), sequence.next(in: -1...1))
            let origin = SIMD2(sequence.next(in: -500...500), sequence.next(in: -500...500))
            let shift = sequence.next(in: 50...95)
            func at(_ along: Double) -> SIMD2<Float> {
                let point = origin + direction * along
                return SIMD2(Float(point.x), Float(point.y))
            }
            let found = polyline([at(0), at(100)]).intersections(with: polyline([at(shift), at(shift + 100)]))
            if !found.isEmpty { stretched.append("\(origin) \(direction) +\(shift): \(found)") }
            // 同じ直線の上で頂点を挟んで続く 2 辺も、どちらの辺も重なりなので交点を返さない
            let chained = polyline([at(0), at(shift / 2), at(100)]).intersections(with: polyline([at(shift), at(shift + 100)]))
            if !chained.isEmpty { stretched.append("\(origin) \(direction) +\(shift) 2 辺: \(chained)") }
        }
        #expect(stretched.isEmpty, "\(stretched.count) 件: \(stretched.prefix(3))")
        // 浅い角度で交わる別の直線の辺は、ほぼ平行でも交点を返す
        #expect(polyline([[0, 0], [100, 0]]).intersections(with: polyline([[0, -0.01], [100, 0.01]])) == [[50, 0]])
        // 端が直線から 6e-5 しか離れない浅い交わりも返す (直線は y = 0 で、丸めの幅に効くのは y の細かい刻みだけ)
        #expect(polyline([[0, 0], [100, 0]]).intersections(with: polyline([[0, -6e-5], [100, 6e-5]])) == [[50, 0]])
        #expect(polyline([[0, 0], [100, 0]]).intersections(with: polyline([[0, 0.001], [100, 0.002]])).isEmpty, "交わらない平行に近い辺")
    }

    @Test("重なりの端で別の向きの辺と交わる角は返す。同じ正方形どうしは 4 隅、辺を共有する 2 つの四角は共有する辺の両端")
    func cornersOfOverlappingPathsAreCrossings() {
        #expect(square().intersections(with: square()) == [[0, 0], [100, 0], [100, 100], [0, 100]])
        let right = polyline([[100, 0], [200, 0], [200, 100], [100, 100]], closed: true)
        #expect(square().intersections(with: right) == [[100, 0], [100, 100]])
    }

    @Test("重なりの端の角は、回して座標が丸まっても 4 点とも残る (重なる辺に沿って 50 ずらした正方形を 1° 刻みで 360 通り)")
    func overlapCornersSurviveRotation() {
        // 2 つの正方形は下の辺と上の辺が同じ直線の上で重なり、角は一方の頂点が他方の辺の途中に乗る所
        let a: [SIMD2<Double>] = [[0, 0], [100, 0], [100, 100], [0, 100]]
        let b: [SIMD2<Double>] = [[50, 0], [150, 0], [150, 100], [50, 100]]
        func rotated(_ points: [SIMD2<Double>], _ degrees: Int) -> Path {
            let angle = Double(degrees) * .pi / 180
            let (sine, cosine) = (sin(angle), cos(angle))
            return polyline(
                points.map { SIMD2(Float($0.x * cosine - $0.y * sine + 300), Float($0.x * sine + $0.y * cosine + 200)) },
                closed: true)
        }
        var wrong: [String] = []
        for degrees in 0..<360 {
            let found = rotated(a, degrees).intersections(with: rotated(b, degrees))
            if found.count != 4 { wrong.append("\(degrees)°: \(found.count) 点") }
        }
        #expect(wrong.isEmpty, "\(wrong.count) 通り: \(wrong.prefix(5))")
    }

    @Test("辺を共有する 2 つの四角を回しても、共有する辺の両端の 2 点を返す (Float で足した座標で、角どうしがずれても。どちらから問うても)")
    func sharedEdgeEndsSurviveRotation() {
        var sequence = Sequence(state: 4287)
        var wrong: [String] = []
        for _ in 0..<20000 {
            let angle = sequence.next(in: 0...(2 * .pi))
            let size = pow(10, sequence.next(in: -2...2)) / 100
            let origin = SIMD2(sequence.next(in: -300...300), sequence.next(in: -300...300))
            let found = Self.floatAddedTiles(angle: angle, size: size, origin: origin)
            if found.forward.count != 2 || found.backward.count != 2 { wrong.append("\(angle) \(size) \(origin): \(found)") }
        }
        #expect(wrong.isEmpty, "\(wrong.count) 通り: \(wrong.prefix(3))")
        // 座標が 1e3 を越えると刻み (1.2e-4) が 1e-4 より粗い。共有する辺の端は、隣り合う辺が刻みほど離れた所で数えても
        // 1 つに畳む
        let corners = Self.floatAddedTiles(
            angle: 0.6063500917826765, size: 4.6282805083580126, origin: [798.5105486485281, 849.5361213154881])
        #expect(corners.forward.count == 2 && corners.backward.count == 2, "\(corners)")
        var far: [String] = []
        for _ in 0..<5000 {
            let angle = sequence.next(in: 0...(2 * .pi))
            let size = pow(10, sequence.next(in: 0...1)) / 100 * 50
            let origin = SIMD2(sequence.next(in: 1000...3000), sequence.next(in: 1000...3000))
            let found = Self.floatAddedTiles(angle: angle, size: size, origin: origin)
            if found.forward.count != 2 || found.backward.count != 2 { far.append("\(angle) \(size) \(origin): \(found)") }
        }
        #expect(far.isEmpty, "\(far.count) 通り: \(far.prefix(3))")
        // 角が浅い平行四辺形 (共有する辺が隣の辺と 5.7°・26.6° で交わる): 交点が動きうる量は角の sin で割れて広がる。
        // 共有する辺の端では、両方の形の上の辺が同じ直線に乗り、どちらの角の頂点も相手の辺のわずかに外にありうる
        var leaning: [String] = []
        for lean in [100.0, 20] {
            for _ in 0..<2000 {
                let angle = sequence.next(in: 0...(2 * .pi))
                let size = pow(10, sequence.next(in: -2...2)) / 100
                let origin = SIMD2(sequence.next(in: -300...300), sequence.next(in: -300...300))
                let found = Self.floatAddedTiles(angle: angle, size: size, origin: origin, lean: lean)
                if found.forward.count != 2 || found.backward.count != 2 {
                    leaning.append("\(lean): \(angle) \(size) \(origin): \(found)")
                }
            }
        }
        #expect(leaning.isEmpty, "\(leaning.count) 通り: \(leaning.prefix(3))")
    }

    @Test("半分ずらして重ねた 2 つの四角を回しても、角の 4 点を返す (座標 1e3〜3e3 に置き、Float で足した座標が打ち消さない所で)")
    func halfOverlapCornersSurviveRotation() {
        var sequence = Sequence(state: 4290)
        var wrong: [String] = []
        for _ in 0..<5000 {
            let angle = sequence.next(in: 0...(2 * .pi))
            let size = pow(10, sequence.next(in: 0...1)) / 100 * 50
            let origin = SIMD2(sequence.next(in: 1000...3000), sequence.next(in: 1000...3000))
            let found = Self.floatAddedTiles(angle: angle, size: size, origin: origin, place: [50, 0])
            if found.forward.count != 4 || found.backward.count != 4 { wrong.append("\(angle) \(size) \(origin): \(found)") }
        }
        #expect(wrong.isEmpty, "\(wrong.count) 通り: \(wrong.prefix(3))")
    }

    @Test("重なりの端の角は、どちらのパスから問うても拾う。Float の和が打ち消した座標では、説明文のとおり角を落としうる")
    func cornersFromBothSides() {
        // 説明文で名乗る崩れ: 下の辺どうしが同じ直線に乗るはずだが、right[2].y は Float(-100.05) + Float(88.95) の和で、
        // y ≈ 89 の刻み (7.6e-6) ぶん外れうる。幅は座標自身の刻み (9.5e-7) から取るので、下の辺どうしを同じ直線と
        // みなせず、left の角 left[2] (right の下の辺の途中にある) が抜けて 3 点になる (期待なら 4 点)
        let left = polyline(
            [[-9.299163, 90.087364], [-107.088394, 87.8223], [-104.823326, -9.966923], [-7.0341015, -7.701861]],
            closed: true)
        let right = polyline(
            [[-58.19378, 88.954834], [-155.983, 86.68977], [-153.71796, -11.099457], [-55.92872, -8.834396]],
            closed: true)
        #expect(left.intersections(with: right).count == 3, "\(left.intersections(with: right))")
        #expect(right.intersections(with: left).count == 3, "\(right.intersections(with: left))")
        // 辺を共有する平行四辺形。上の端では left[2] と right[3] が x で 1 刻み違い、どちらも相手の辺のわずかに外にある。
        // どちらから問うても、角は外れた頂点を相手の辺へ下ろした所で拾う
        let leaning = polyline(
            [[-64.2582015991211, -81.65199279785156], [-3.3975517749786377, -51.67557144165039],
             [5.77693510055542, -39.59422302246094], [-55.08371353149414, -69.57064819335938]],
            closed: true)
        let neighbour = polyline(
            [[-3.3975517749786377, -51.67557144165039], [57.46309280395508, -21.699148178100586],
             [66.63758087158203, -9.6177978515625], [5.776935577392578, -39.59422302246094]],
            closed: true)
        #expect(leaning.intersections(with: neighbour).count == 2, "\(leaning.intersections(with: neighbour))")
        #expect(neighbour.intersections(with: leaning).count == 2, "\(neighbour.intersections(with: leaning))")
        // 傾き 20 の平行四辺形の上の端。right[3] を left の上の辺へ下ろした足は、right[3] の y の 1 刻み (3e-5) が辺に
        // 沿って x へ 1.2e-5 動かす。left の斜めの辺と right の上の辺が交わる同じ角と 1 点に畳む
        let steep = polyline(
            [[7.755799770355225, 274.5325012207031], [7.041693210601807, 273.0904846191406],
             [7.0430755615234375, 272.73065185546875], [7.757181644439697, 274.1726989746094]],
            closed: true)
        let beside = polyline(
            [[7.041693210601807, 273.0904846191406], [6.327587127685547, 271.6484375],
             [6.3289690017700195, 271.28863525390625], [7.043075084686279, 272.7306823730469]],
            closed: true)
        #expect(steep.intersections(with: beside).count == 2, "\(steep.intersections(with: beside))")
        #expect(beside.intersections(with: steep).count == 2, "\(beside.intersections(with: steep))")
    }

    @Test("ごく浅い平行四辺形を小さく作って半分ずらして重ねると、説明文のとおり角を落としうる。大きく作るか原点の近くに作れば 4 点とも返す", arguments: [false, true])
    func shallowTinyOverlapMayMissCorners(roundedOnce: Bool) {
        // 高さ 10 に対し上の辺を 1000 ずらした形 (下の辺と隣の辺の隔たりが 0.6°)。Double で求めて 1 度だけ丸めても抜ける
        func corners(size: Double, scale: Double = 1) -> [Int] {
            let found = Self.floatAddedTiles(
                angle: 0.5686568203574077, size: size, origin: SIMD2(-133.974848867513, -276.5806823818808) * scale,
                place: [50, 0], lean: 1000, roundedOnce: roundedOnce)
            return [found.forward.count, found.backward.count]
        }
        #expect(corners(size: 0.0002676156825605613) == [3, 3], "一辺 0.027")
        #expect(corners(size: 0.01) == [4, 4], "一辺 1")
        #expect(corners(size: 0.0002676156825605613, scale: 0.1) == [4, 4], "一辺 0.027 を原点の近くに")
    }

    /// 辺を共有する 2 つの四角 (一辺 100 × `size` を `angle` 回して `origin` に置く) の交点を、両方の向きから問う。右の
    /// 四角は、回した形と回した置き場 (`place`。既定は辺を共有する `[100, 0]`) を別々に Float に丸めて Float で足す
    /// (スケッチで Float の座標をずらすのと同じ) ので、共有する辺の端は 1 度丸めたより大きくずれる。`lean` を与えると、
    /// 高さ 10 で上の辺を `lean` ずらした平行四辺形にする (角が浅い)。`roundedOnce` なら、右の四角も Double で求めて
    /// 1 度だけ丸める。
    private static func floatAddedTiles(
        angle: Double, size: Double, origin: SIMD2<Double>, place offset: SIMD2<Double> = [100, 0], lean: Double? = nil,
        roundedOnce: Bool = false
    ) -> (forward: [Vector2], backward: [Vector2]) {
        let local: [SIMD2<Double>] = lean.map { [[0, 0], [100, 0], [100 + $0, 10], [$0, 10]] } ?? [[0, 0], [100, 0], [100, 100], [0, 100]]
        let (sine, cosine) = (sin(angle), cos(angle))
        func turn(_ point: SIMD2<Double>) -> SIMD2<Double> {
            SIMD2(point.x * cosine - point.y * sine, point.x * sine + point.y * cosine) * size
        }
        let left = Path(
            subpaths: [
                Path.Subpath(
                    points: local.map { SIMD2(Float(turn($0).x + origin.x), Float(turn($0).y + origin.y)) },
                    isClosed: true, isCurveStep: [Bool](repeating: false, count: 4))
            ])
        let place = turn(offset) + origin
        let right = Path(
            subpaths: [
                Path.Subpath(
                    points: local.map {
                        roundedOnce
                            ? SIMD2(Float(turn($0).x + place.x), Float(turn($0).y + place.y))
                            : SIMD2(Float(turn($0).x) + Float(place.x), Float(turn($0).y) + Float(place.y))
                    },
                    isClosed: true, isCurveStep: [Bool](repeating: false, count: 4))
            ])
        return (left.intersections(with: right), right.intersections(with: left))
    }

    @Test("同じ直線とみなす幅は部分道の座標の丸めから軸ごとに取り、長い辺や大きな座標の軸で、交わる短い辺を飛ばさない")
    func collinearWidthIsPerEdgeAndAxis() {
        // ±1e6 の水平線 (x の刻みは 0.0625) と、長さ 0.4 の縦の辺。y の丸めは細かいので、縦の辺は直線に乗らない
        let long = polyline([[-1e6, 0], [1e6, 0]])
        let upright = polyline([[0, -0.2], [0, 0.2]])
        #expect(long.intersections(with: upright) == [[0, 0]])
        #expect(upright.intersections(with: long) == [[0, 0]])
        // 同じ水平線を 5.7° で横切る長さ 1 の辺。端は直線から 0.05 で、x の刻みの 0.0625 より近いが、水平線の丸めに
        // 効くのは y の刻みだけなので、同じ直線とはみなさない
        #expect(long.intersections(with: polyline([[-0.5, -0.05], [0.5, 0.05]])) == [[0, 0]])
        // 長さ 1e-4 の縦の辺の両端は、座標 300 の刻み (3e-5) の 1.6 倍しか水平線から離れず、丸めの幅に収まる。
        // 向きが直交するので、同じ直線とはみなさない
        let tick = polyline([[400, 299.99995], [400, 300.00005]])
        let rule = polyline([[0, 300], [800, 300]])
        #expect(rule.intersections(with: tick) == [[400, 300]])
        // 端が座標 300 の刻みの 3 つぶん (9e-5) 離れる浅い交わりは、丸めの幅 (両端と点の刻みを足した 2 つぶん) の外なので返す
        #expect(rule.intersections(with: polyline([[0, 299.99991], [800, 300.00009]])) == [[400, 300]])
        // 端が直線の上にあり、浅い角度で離れていく辺 (片方の端だけが直線に乗る) は、同じ直線ではない
        let floor = polyline([[0, 0], [100, 0]])
        #expect(floor.intersections(with: polyline([[50, 0], [100, 20]])) == [[50, 0]])
        #expect(floor.intersections(with: polyline([[0, 20], [50, 0]])) == [[50, 0]])
        // ±1e6 の水平線と、その線の近くの半径 2 の円
        let line = polyline([[-1e6, 200], [1e6, 200]])
        #expect(line.intersections(with: Path(Circle(center: [0, 200.5], radius: 2))).count == 2)
        #expect(line.intersections(with: Path(Circle(center: [0, 200], radius: 2))).count == 2)
    }

    @Test("相手の辺が頂点の近くの短い辺でも、その辺の中ほどで隣り合う辺が数えた同じ交わりは 1 つに畳む")
    func shortEdgeCrossingAtAVertexCountsOnce() {
        let bent = polyline([[-0.3606981, -0.8480513], [0, 0], [0.59880996, -0.5614588]])
        let short = polyline([[2.0648768e-5, 4.984741e-5], [-2.0648768e-5, -4.984741e-5]])
        #expect(bent.intersections(with: short) == [[0, 0]])
        #expect(short.intersections(with: bent) == [[0, 0]])
    }

    @Test("頂点の番号: 閉じたサブパスの最後の点が始点と同じなら始点の頂点、同じ座標が続く点は同じ頂点として畳む")
    func repeatedPointsShareAVertex() {
        // 最後の点が始点と同じ閉じた正方形を、始点 (0, 0) を通って内へ入る線が横切る
        let closedTwice = polyline([[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]], closed: true)
        #expect(closedTwice.intersections(with: polyline([[-5, -5], [5, 5]])) == [[0, 0]])
        // (0, 0) が 2 度続く線を、縦の線が (0, 0) で横切る
        let doubled = polyline([[-5, 0], [0, 0], [0, 0], [5, 1]])
        #expect(doubled.intersections(with: polyline([[0, -5], [0, 5]])) == [[0, 0]])
    }

    @Test("畳むのは隣り合う辺が同じ頂点で数えた同じ交わりだけ。同じ所を 2 度通る交わりと、頂点の近くの別々の交わりは残す")
    func onlyNeighbouringEdgesFoldAtAVertex() {
        let straight = polyline([[50, -100], [50, 100]])
        let throughVertex = polyline([[50, -100], [50, 0], [50, 100]])
        // self は (50, 0) を 2 度通る (行きと帰り)。other に (50, 0) の頂点があっても無くても 2 点
        let twice = polyline([[0, 0], [100, 0], [100, 5], [0, -5]])
        #expect(twice.intersections(with: straight) == [[50, 0], [50, 0]])
        #expect(twice.intersections(with: throughVertex) == [[50, 0], [50, 0]])
        // self の別々の 2 つの頂点が同じ座標 (50, 0) にある
        let twoVertices = polyline([[0, 0], [50, 0], [100, 0], [100, 5], [50, 0], [0, -5]])
        #expect(twoVertices.intersections(with: straight) == [[50, 0], [50, 0]])
        // self の頂点 (50, 0) の両側 3e-5 (座標 50 の刻みの 8 つぶん) を、other の別々の辺が横切る。別の交わり
        let pin = polyline([[0, 0], [50, 0], [100, 0]])
        let hairpin = polyline([[49.99997, -1], [49.99997, 1], [50.00003, 1], [50.00003, -1]])
        #expect(pin.intersections(with: hairpin).count == 2)
        // 半径 3e-5 の円 2 つ (辺はどれも 1e-4 より短い) も 2 点
        let tiny = Path(Circle(center: [0, 0], radius: 3e-5))
        #expect(tiny.intersections(with: Path(Circle(center: [3e-5, 0], radius: 3e-5))).count == 2)
        // 頂点の両側で、同じ other の辺が隣り合う 2 本の辺を横切る (接しかけた所)。両側 3e-4・1e-4・5e-5 のどれも、
        // 座標 50 の刻み (3.8e-6) の 2 つぶんより離れるので畳まない
        let vee = polyline([[0, 1], [50, 0], [100, 1]])
        for height: Float in [6e-6, 2e-6, 1e-6] {
            let grazing = polyline([[0, height], [100, height]])
            #expect(vee.intersections(with: grazing).count == 2, "y = \(height)")
            #expect(grazing.intersections(with: vee).count == 2, "y = \(height)、other の側の頂点")
        }
    }

    @Test("頂点で交わる同じ点とみなす幅は、辺の端の座標の刻みから軸ごとに取る")
    func sameCrossingWidthIsPerAxis() {
        // 座標 0…1 の小さな形: 隣り合う辺が頂点 (0.25, 0.75) で数えた同じ交わりは、計算の丸めで隔たっても 1 点
        let small = polyline([[-0.25, 0.5], [0.25, 0.75], [0.75, 0.25]])
        let through = polyline([[0.125, 0.25], [0.375, 1.25]])
        #expect(small.intersections(with: through) == [[0.25, 0.75]])
        #expect(through.intersections(with: small) == [[0.25, 0.75]])
        // 頂点がどちらも原点にあり、そこで交わる: 端の刻みは 0 の近くで細かくなりすぎるので、計算の丸めの幅で畳む
        var sequence = Sequence(state: 4288)
        var doubled: [String] = []
        for _ in 0..<2000 {
            func random() -> Float { Float(sequence.next(in: -1...1)) }
            let a = SIMD2(random(), -abs(random()) - 0.01)
            let b = SIMD2(random(), -abs(random()) - 0.01)
            let c = SIMD2(random(), abs(random()) + 0.01)
            let d = -c * Float(sequence.next(in: 0.1...2))
            let found = polyline([a, [0, 0], b]).intersections(with: polyline([c, [0, 0], d]))
            if found.count != 1 { doubled.append("\([a, b, c, d]): \(found)") }
        }
        #expect(doubled.isEmpty, "\(doubled.count) 件: \(doubled.prefix(3))")
        // x が 1e4 で y が 0 の近くの頂点から、傾き 1e-6 のほぼ水平な辺が両側へ出る。x の刻み (9.8e-4) は粗いが、ほぼ水平な
        // 辺の向きと直交に効くのは y の細かい刻みなので、交点が丸めで動くのは x に 2e-3 ほど。y = 5e-9 の水平線を両脚が
        // 頂点の ±5e-3 で横切る 2 点は別の交わり (辺の端の刻みを軸の大きいほうで揃えると、x の刻みが傾きで割られて広がり、
        // 1 点に畳む)
        let flat = polyline([[9000, 0.001], [10000, 0], [11000, 0.001]])
        let level = polyline([[9000, 5e-9], [11000, 5e-9]])
        #expect(flat.intersections(with: level).count == 2)
        #expect(level.intersections(with: flat).count == 2)
    }

    @Test("頂点を通る交わりは、頂点が座標の丸めで相手の辺からわずかに外れても、ちょうど 1 点に数える")
    func roundedVertexCrossingsCountOnce() {
        var sequence = Sequence(state: 4270)
        var wrong: [String] = []
        // 座標 ±1000 と、刻みの細かい ±1 の 2 通り
        for round in 0..<1000 {
            let scale = round < 500 ? 1000.0 : 1.0
            func random() -> Float { Float(sequence.next(in: -scale...scale)) }
            // other の辺の上 (を Float に丸めた所) に self の頂点を置き、self はそこで other を横切る
            let c = SIMD2(random(), random())
            let d = SIMD2(random(), random())
            let vertex = c + (d - c) * Float(sequence.next(in: 0.2...0.8))
            let normal = SIMD2(-(d - c).y, (d - c).x)
            let a = vertex + normal * Float(sequence.next(in: 0.1...1)) + (d - c) * Float(sequence.next(in: -0.3...0.3))
            let b = vertex - normal * Float(sequence.next(in: 0.1...1)) + (d - c) * Float(sequence.next(in: -0.3...0.3))
            let onEdge = polyline([a, vertex, b]).intersections(with: polyline([c, d])).count
            // 両方の頂点が同じ所にある
            let e = SIMD2(random(), random())
            let f = 2 * vertex - e + SIMD2(Float(sequence.next(in: -50...50)), Float(sequence.next(in: -50...50))) * Float(scale / 1000)
            let g = SIMD2(random(), random())
            let bothVertices = polyline([e, vertex, f]).intersections(with: polyline([g, vertex, 2 * vertex - g])).count
            if onEdge != 1 || bothVertices != 1 { wrong.append("\(vertex): \(onEdge) / \(bothVertices)") }
        }
        #expect(wrong.isEmpty, "\(wrong.count) 件: \(wrong.prefix(3))")
        // 頂点が丸めで相手の辺からわずかに外れ、一方の辺は浅い角度で頂点から刻みより離れた所で交わる。もう一方の辺の
        // t のわずかな外れを、頂点で交わったとして拾わない (隣り合う辺が相手と重ならないので、交わりはその辺が数えた 1 つ)
        let shallow = polyline([[140.97073, -27.835144], [340.4474, -379.11893], [301.53995, -679.85095]])
        let across = polyline([[-816.7831, 296.11783], [785.44794, -638.77386]])
        #expect(shallow.intersections(with: across).count == 1)
        #expect(across.intersections(with: shallow).count == 1, "頂点が other の側にあっても同じ")
    }

    /// 調べる辺の組の数。
    private func examinedPairs(_ a: Path, _ b: Path) -> Int {
        Path.nearbyRanges(Path.crossingEdges(of: a.subpaths), Path.crossingEdges(of: b.subpaths))
            .reduce(0) { sum, range in sum + range.mine.count * range.theirs.reduce(0) { $0 + $1.count } }
    }

    /// 辺の組を 1 つも除かずに求めた交点。
    private func exhaustive(_ a: Path, _ b: Path) -> [Vector2] {
        let (mine, theirs) = (Path.crossingEdges(of: a.subpaths).edges, Path.crossingEdges(of: b.subpaths).edges)
        return Path.crossings(of: mine, with: theirs, among: [(mine.indices, [theirs.indices])])
    }

    @Test("外接矩形の離れたサブパスの組は調べない。離れた円どうしは 0 組、円の並びどうしは重なる円の組だけ")
    func distantSubpathsAreNotExamined() {
        let big = Path(Circle(center: [0, 0], radius: 20000))
        let away = Path(Circle(center: [50000, 0], radius: 20000))
        #expect(big.subpaths[0].points.count == 2048)
        #expect(examinedPairs(big, away) == 0 && big.intersections(with: away).isEmpty)
        // 矩形は重なるが、対角に離れていて交わらない: 調べて空を返す
        #expect(examinedPairs(big, Path(Circle(center: [35000, 35000], radius: 20000))) == 2048 * 2048)

        // 100 おきの円 6 つを 2 組。b は a の 5 つ目・6 つ目にだけ重なる
        func row(from x: Float) -> Path {
            Path(subpaths: (0..<6).map { Path(Circle(center: [x + Float($0) * 100, 0], radius: 30)).subpaths[0] })
        }
        let (a, b) = (row(from: 0), row(from: 420))
        let edges = a.subpaths[0].points.count
        #expect(examinedPairs(a, b) == 2 * edges * edges)
        #expect(a.intersections(with: b).count == 4)
        #expect(a.intersections(with: b) == exhaustive(a, b))
        #expect(b.intersections(with: a) == exhaustive(b, a))
    }

    @Test("離れた組を除いても、交点の座標と並びは、全部の組を調べた結果と同じになる (接する・刻みぶん離れる置き方を含む)")
    func skippingDistantSubpathsKeepsEveryCrossing() {
        var sequence = Sequence(state: 4288)
        var wrong: [String] = []
        var skipped = 0
        var crossed = 0
        for trial in 0..<1500 {
            // 3 × 2 に並べた四角 (並びの間隔は一辺と同じか広い)。b は a を一辺か半分ずらし、置き場を Float で足す
            let angle = trial % 4 == 0 ? 0 : sequence.next(in: 0...(2 * .pi))
            let size = pow(10, sequence.next(in: -1...2))
            let far = pow(10, sequence.next(in: 0...4))
            let origin = SIMD2(sequence.next(in: -far...far), sequence.next(in: -far...far))
            let pitch = size * [1, 1.5][trial % 2]
            let shift = SIMD2(size * [0.5, 1, 3][trial % 3], size * [0, 0.5, 1][trial / 3 % 3])
            func tiles(_ offset: SIMD2<Double>, open: Bool) -> Path {
                let (sine, cosine) = (sin(angle), cos(angle))
                return Path(
                    subpaths: (0..<6).map { index in
                        let corner = SIMD2(Double(index % 3), Double(index / 3)) * pitch + offset
                        let points = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)].map { unit -> SIMD2<Float> in
                            let point = corner + unit * size
                            return SIMD2(Float(point.x * cosine - point.y * sine), Float(point.x * sine + point.y * cosine))
                                + SIMD2(Float(origin.x), Float(origin.y))
                        }
                        return Path.Subpath(
                            points: points, isClosed: !open || index % 2 == 0, isCurveStep: Array(repeating: false, count: 4))
                    })
            }
            let (a, b) = (tiles(.zero, open: trial % 5 == 0), tiles(shift, open: trial % 7 == 0))
            for (from, to) in [(a, b), (b, a)] {
                let found = from.intersections(with: to)
                let expected = exhaustive(from, to)
                crossed += found.count
                skipped += 24 * 24 - examinedPairs(from, to)
                if found.map({ [$0.x.bitPattern, $0.y.bitPattern] }) != expected.map({ [$0.x.bitPattern, $0.y.bitPattern] }) {
                    wrong.append("\(trial): \(found) / \(expected)")
                }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) 通り: \(wrong.prefix(3))")
        #expect(skipped > 250_000 && crossed > 2500, "除いた組 \(skipped)・交点 \(crossed) — 見たい置き方になっていない")
    }

    @Test("矩形が刻みぶん離れていても、重なりの端の角は落とさない")
    func cornersJustOutsideTheBoundsAreKept() {
        // 右の四角の左の辺が、左の四角の右の辺から座標の刻み 1 つだけ離れている
        let edge: Float = 1000
        let left = polyline([[900, 0], [edge, 0], [edge, 100], [900, 100]], closed: true)
        let right = polyline([[edge.nextUp, 0], [1100, 0], [1100, 100], [edge.nextUp, 100]], closed: true)
        #expect(left.intersections(with: right).count == 2)
        #expect(right.intersections(with: left).count == 2)
        #expect(left.intersections(with: right) == exhaustive(left, right))
        // 刻み 10 個ぶん離れれば、もう交わらず、調べもしない
        let apart = edge + 10 * edge.ulp
        let away = polyline([[apart, 0], [1100, 0], [1100, 100], [apart, 100]], closed: true)
        #expect(left.intersections(with: away).isEmpty && examinedPairs(left, away) == 0)
    }

    @Test("数でない座標 (無限大を含む) の辺は弧長にも数えず、その後の交点も self の弧長の順に並ぶ")
    func nonFiniteEdgesDoNotBreakTheOrder() {
        let posts = Path(subpaths: [
            Path.Subpath(points: [[50, -10], [50, 30]], isClosed: false, isCurveStep: [false, false]),
            Path.Subpath(points: [[250, -10], [250, 30]], isClosed: false, isCurveStep: [false, false]),
        ])
        // 右へ進み、無限大の点を挟んで、上の段を左へ戻る
        let there = polyline([[0, 0], [300, 0], [.infinity, 0], [300, 20], [0, 20]])
        #expect(there.intersections(with: posts) == [[50, 0], [250, 0], [250, 20], [50, 20]])
        let nan = polyline([[0, 0], [300, 0], [.nan, 0], [300, 20], [0, 20]])
        #expect(nan.intersections(with: posts) == [[50, 0], [250, 0], [250, 20], [50, 20]])
    }
}

/// `createPath { }` で道を記録し、`shape(_:)` で描く (#3561)。
@Suite(
    "createPath と shape(path)",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct PathRecordingTests {
    private let black = Color.linear(red: 0, green: 0, blue: 0)
    private let red = Color.linear(red: 1, green: 0, blue: 0)
    private let blue = Color.linear(red: 0, green: 0, blue: 1)

    private func makeCanvas(width: Int = 120, height: Int = 120) throws -> Canvas {
        try CanvasFixture.make(gpu: RenderDevice(), width: width, height: height)
    }

    /// `draw()` の中で道を作って返す。
    private func record(_ canvas: Canvas, _ body: @escaping (Canvas) -> Void) throws -> Path {
        var made = Path()
        try canvas.draw { made = canvas.createPath { body(canvas) } }
        return made
    }

    private func picture(_ canvas: Canvas, _ body: (Canvas) -> Void) throws -> DisplayImage {
        try canvas.draw {
            canvas.background(black)
            body(canvas)
        }
        return try canvas.target.encodeForDisplay()
    }

    private func squareOutline(_ canvas: Canvas) {
        canvas.beginShape()
        canvas.vertex(0, 0)
        canvas.vertex(100, 0)
        canvas.vertex(100, 100)
        canvas.vertex(0, 100)
        canvas.endShape(.close)
    }

    // MARK: - 記録して問う

    @Test("折れ線から作って、長さ・弧長の点・内側を問える")
    func recordsAPolyline() throws {
        let path = try record(try makeCanvas()) { squareOutline($0) }
        #expect(path.length == 400)
        #expect(path.point(at: 0) == [0, 0])
        #expect(path.point(at: 0.25) == [100, 0])
        #expect(path.point(at: 0.5) == [100, 100])
        #expect(path.contains([50, 50]))
        #expect(!path.contains([150, 50]))
    }

    @Test("開いた部分道は、長さと point(at:) に閉じる辺を数えない。contains では閉じた形として扱う")
    func anOpenSubpathHasNoClosingEdge() throws {
        let path = try record(try makeCanvas()) { canvas in
            canvas.beginShape()
            canvas.vertex(0, 50)
            canvas.vertex(100, 50)
            canvas.endShape()
        }
        #expect(path.length == 100)
        #expect(path.point(at: 1) == [100, 50])
        let triangle = try record(try makeCanvas()) { canvas in
            canvas.beginShape()
            canvas.vertex(0, 0)
            canvas.vertex(100, 0)
            canvas.vertex(0, 100)
            canvas.endShape()
        }
        #expect(triangle.contains([10, 10]), "開いたままでも、内側は閉じた形で数える")
    }

    @Test("beginContour の穴: 逆向きは抜け、同じ向きは内側のまま。beginShape を重ねた部分道も同じ規則")
    func holesFollowTheWindingRule() throws {
        func holed(_ canvas: Canvas, reversed: Bool) {
            canvas.beginShape()
            canvas.vertex(0, 0)
            canvas.vertex(100, 0)
            canvas.vertex(100, 100)
            canvas.vertex(0, 100)
            canvas.beginContour()
            let hole: [(Float, Float)] = [(25, 25), (25, 75), (75, 75), (75, 25)]
            for point in reversed ? hole : hole.reversed() { canvas.vertex(point.0, point.1) }
            canvas.endContour()
            canvas.endShape(.close)
        }
        // 外周 (0,0)→(100,0)→(100,100)→(0,100) は画面で時計回り。穴 (25,25)→(25,75)→(75,75)→(75,25) は逆向き
        let hole = try record(try makeCanvas()) { holed($0, reversed: true) }
        #expect(!hole.contains([50, 50]))
        #expect(hole.contains([10, 10]))
        let same = try record(try makeCanvas()) { holed($0, reversed: false) }
        #expect(same.contains([50, 50]), "外周と同じ向きの周の中は内側")
        // 同じ 2 つを、beginShape を 2 回に分けて置いても同じ
        let apart = try record(try makeCanvas()) { canvas in
            squareOutline(canvas)
            canvas.beginShape()
            canvas.vertex(25, 25)
            canvas.vertex(25, 75)
            canvas.vertex(75, 75)
            canvas.vertex(75, 25)
            canvas.endShape(.close)
        }
        #expect(!apart.contains([50, 50]) && apart.contains([10, 10]))
        #expect(apart.length == 400 + 200)
    }

    @Test("曲線は刻んだ折れ線で持ち、入口の変換は単位に戻り、中の変換は焼き込まれる")
    func curvesAndTransforms() throws {
        let canvas = try makeCanvas()
        var outer = Path()
        var inner = Path()
        try canvas.draw {
            canvas.translate(50, 50)
            outer = canvas.createPath { squareOutline(canvas) }
            inner = canvas.createPath {
                canvas.translate(10, 20)
                canvas.scale(2, 2)
                canvas.beginShape()
                canvas.vertex(0, 0)
                canvas.vertex(5, 0)
                canvas.endShape()
            }
        }
        #expect(outer.point(at: 0) == [0, 0], "外の translate は道に入らない")
        #expect(inner.point(at: 0) == [10, 20] && inner.point(at: 1) == [20, 20], "中の変換は焼き込む")

        let curved = try record(try makeCanvas()) { canvas in
            canvas.beginShape()
            canvas.vertex(0, 0)
            canvas.bezierVertex(0, 60, 100, 60, 100, 0)
            canvas.endShape()
        }
        #expect(curved.length > 100 * 1.1, "弦より長い曲線の長さ: \(curved.length)")
        #expect(simd_distance(curved.point(at: 1).simd, SIMD2<Float>(100, 0)) < 1e-3)
        #expect(curved.subpaths[0].points.count > 4)
        #expect(curved.subpaths[0].isCurveStep.contains(true), "刻みの印を持つ")
        #expect(curved.subpaths[0].isCurveStep.first == false && curved.subpaths[0].isCurveStep.last == false)
    }

    @Test("空の createPath は空の道。落ちない")
    func anEmptyRecording() throws {
        let path = try record(try makeCanvas()) { _ in }
        #expect(path.length == 0 && !path.contains([0, 0]) && path.point(at: 0.5) == [0, 0])
    }

    @Test("入れ子: createPath の中の createShape の輪郭は外の道へ漏れず、createShape の中の createPath も外の形へ漏れない")
    func nestingDoesNotLeak() throws {
        let canvas = try makeCanvas()
        var inner = Shape.empty
        var outer = Path()
        try canvas.draw {
            outer = canvas.createPath {
                inner = canvas.createShape { squareOutline(canvas) }
            }
        }
        #expect(outer.length == 0, "中の形の輪郭が外の道へ漏れている")
        #expect(inner.bounds != nil, "中の形が空になっている")

        var innerPath = Path()
        var shape = Shape.empty
        try canvas.draw {
            shape = canvas.createShape {
                innerPath = canvas.createPath { squareOutline(canvas) }
            }
        }
        #expect(innerPath.length == 400)
        #expect(shape.isEmpty, "中の道の輪郭が外の形に描かれている")
        // 入れ子を抜けた後も、外の記録は続く
        let both = try record(canvas) { canvas in
            _ = canvas.createShape { canvas.rect(0, 0, 5, 5) }
            squareOutline(canvas)
        }
        #expect(both.length == 400)
    }

    @Test("bezier() は道に入る (開いた部分道)。基本図形のように断らない")
    func bezierIsRecorded() throws {
        let canvas = try makeCanvas()
        let path = try record(canvas) { $0.bezier(0, 0, 0, 60, 100, 60, 100, 0) }
        #expect(path.subpaths.count == 1 && !path.subpaths[0].isClosed)
        #expect(path.length > 110)
        #expect(simd_distance(path.point(at: 1).simd, SIMD2<Float>(100, 0)) < 1e-3)
        #expect(canvas.warnings.message(for: .insidePath(.primitive)) == nil, "bezier() は基本図形の断りを出さない")
    }

    @Test("createPath の中の shape(path) は、描き方に依らず、変換を掛けた部分道を 1 回ずつ足す")
    func shapeInsideCreatePathAddsSubpaths() throws {
        let canvas = try makeCanvas()
        let source = try record(canvas) { squareOutline($0) }
        func length(fill: Bool, stroke: Bool, subpaths: Int = 1) throws -> Path {
            try record(canvas) { canvas in
                fill ? canvas.fill(red) : canvas.noFill()
                stroke ? canvas.stroke(blue) : canvas.noStroke()
                canvas.translate(10, 20)
                for _ in 0..<subpaths { canvas.shape(source, 5, 0) }
            }
        }
        for (fill, stroke) in [(true, true), (false, false), (true, false), (false, true)] {
            let path = try length(fill: fill, stroke: stroke)
            #expect(path.length == 400, "fill=\(fill) stroke=\(stroke): \(path.length)")
            #expect(path.point(at: 0) == [15, 20], "変換 (10,20) と位置 (5,0) を掛けて足す")
        }
        let twice = try length(fill: true, stroke: true, subpaths: 2)
        #expect(twice.subpaths.count == 2 && twice.length == 800)
        // 複数の部分道の道も、描き方に依らず部分道の数のまま
        let two = try record(canvas) { canvas in
            squareOutline(canvas)
            canvas.beginShape()
            canvas.vertex(25, 25); canvas.vertex(25, 75); canvas.vertex(75, 75)
            canvas.endShape(.close)
        }
        for (fill, stroke) in [(true, true), (false, false)] {
            let nested = try record(canvas) { canvas in
                fill ? canvas.fill(red) : canvas.noFill()
                stroke ? canvas.stroke(blue) : canvas.noStroke()
                canvas.shape(two)
            }
            #expect(nested.subpaths.count == 2 && nested.length == two.length, "fill=\(fill) stroke=\(stroke)")
        }
    }

    @Test("非有限になる位置で足す shape(path) は、部分道を飛ばして、1 度知らせる")
    func nonFinitePlacementIsNamed() throws {
        let canvas = try makeCanvas()
        let far = Path(subpaths: [
            Path.Subpath(
                points: [[3e38, 0], [0, 0], [0, 1]], isClosed: true, isCurveStep: [false, false, false])
        ])
        let made = try record(canvas) { canvas in
            canvas.shape(far, 3e38, 0)
        }
        #expect(made.subpaths.isEmpty)
        #expect(canvas.warnings.hasWarned(.badVertex), "黙って捨てている")
    }

    @Test("createPath の中の部分道の並び順: shape(path) は即座に足し、開いた beginShape は endShape で足す")
    func subpathOrder() throws {
        let canvas = try makeCanvas()
        let source = try record(canvas) { squareOutline($0) }
        let made = try record(canvas) { canvas in
            canvas.beginShape()
            canvas.vertex(0, 0)
            canvas.vertex(10, 0)
            canvas.shape(source)
            canvas.vertex(10, 10)
            canvas.endShape(.close)
        }
        try #require(made.subpaths.count == 2)
        #expect(made.subpaths[0].points.count == 4, "先に足された shape(path)")
        #expect(made.subpaths[1].points.count == 3, "endShape で足された外の形")
        #expect(made.point(at: 0) == [0, 0])
        // 辿る順は [source (400), 外の三角形]: 400 進んだ所は source の終点 (0,0)、そこから三角形の 10 先は (10, 0)
        let total = made.length
        #expect(simd_distance(made.point(at: 410 / total).simd, SIMD2<Float>(10, 0)) < 1e-3)
    }

    @Test("開いた beginShape の途中で shape(path) を呼んでも、外の形を黙って捨てない")
    func shapePathKeepsTheOpenShape() throws {
        let canvas = try makeCanvas()
        let source = try record(canvas) { squareOutline($0) }
        // 道の記録の中
        let inPath = try record(canvas) { canvas in
            canvas.beginShape()
            canvas.vertex(0, 0)
            canvas.vertex(10, 0)
            canvas.shape(source)
            canvas.vertex(10, 10)
            canvas.endShape(.close)
        }
        #expect(inPath.subpaths.count == 2)
        let expected: Float = 400 + 10 + 10 + 10 * Float(2).squareRoot()
        #expect(abs(inPath.length - expected) < 1e-3, "\(inPath.length)")
        // 形の組み立ての中 (描く側)
        var shape = Shape.empty
        try canvas.draw {
            shape = canvas.createShape {
                canvas.beginShape()
                canvas.vertex(0, 0)
                canvas.vertex(10, 0)
                canvas.shape(source)
                canvas.vertex(10, 10)
                canvas.endShape(.close)
            }
        }
        #expect(!canvas.warnings.hasWarned(.shapeBegunWhileOpen), "外の形を捨てた")
        #expect(shape.bounds != nil)
    }

    @Test("先頭の部分道が 3 点に満たなくても (線・点)、残りの部分道は塗られ、contains とずれない")
    func fillSkipsSubpathsWithoutArea() throws {
        let line = Path.Subpath(points: [[0, 0], [5, 5]], isClosed: false, isCurveStep: [false, false])
        let box = Path.Subpath(
            points: [[20, 20], [100, 20], [100, 100], [20, 100]], isClosed: true,
            isCurveStep: [false, false, false, false])
        let path = Path(subpaths: [line, box])
        #expect(path.contains([60, 60]))
        let canvas = try makeCanvas()
        let image = try picture(canvas) { canvas in
            canvas.noStroke()
            canvas.fill(Color.linear(red: 1, green: 1, blue: 1))
            canvas.shape(path)
        }
        let at = (60 * image.width + 60) * 4
        #expect(image.bytes[at] > 235, "先頭が線だと全体が塗られなかった: \(image.bytes[at])")
        // 線は線として引く: 線だけの道でも、線を引く側は落ちない
        let stroked = try picture(canvas) { canvas in
            canvas.noFill()
            canvas.stroke(Color.linear(red: 1, green: 1, blue: 1))
            canvas.strokeWeight(3)
            canvas.shape(Path(subpaths: [line, box]))
        }
        #expect(stroked.bytes != (try picture(canvas) { _ in }).bytes)
    }

    @Test("残らない値 (頂点ごとの色・読み取り位置・面の向き) は、輪郭を残したまま、種類ごとに 1 度知らせる")
    func droppedVertexAttributesAreNamed() throws {
        let canvas = try makeCanvas()
        let path = try record(canvas) { canvas in
            canvas.beginShape()
            canvas.fill(red)
            canvas.vertex(0, 0)
            canvas.fill(blue)
            canvas.vertex(100, 0)
            canvas.vertex(100, 100, 3, 4)
            canvas.normal(0, 0, 1)
            canvas.vertex(0, 100)
            canvas.endShape(.close)
        }
        #expect(path.length == 400, "輪郭は残る")
        #expect(canvas.warnings.message(for: .insidePath(.vertexColour)) != nil)
        #expect(canvas.warnings.message(for: .insidePath(.textureCoordinate)) != nil)
        #expect(canvas.warnings.message(for: .insidePath(.normal)) != nil)
        // 同じ色・座標だけの形は黙っている
        let quiet = try makeCanvas()
        _ = try record(quiet) { squareOutline($0) }
        #expect(quiet.warnings.count { key in if case .insidePath = key { true } else { false } } == 0)
    }

    @Test("断りの文面は、呼んだ口の名前で言う: createPath の中は createPath、createShape の中は createShape")
    func noticesNameTheCaller() throws {
        let canvas = try makeCanvas()
        _ = try record(canvas) { canvas in
            canvas.background(red)
            canvas.push()
        }
        let background = try #require(canvas.warnings.message(for: .backgroundInsideShape))
        #expect(background.contains("createPath { }") && !background.contains("createShape"), "\(background)")
        let stacks = try #require(canvas.warnings.message(for: .pushLeftOpen))
        #expect(stacks.contains("createPath { … }") && !stacks.contains("createShape"), "\(stacks)")

        let other = try makeCanvas()
        try other.draw {
            _ = other.createShape {
                other.background(red)
                other.push()
            }
        }
        let shapeBackground = try #require(other.warnings.message(for: .backgroundInsideShape))
        #expect(shapeBackground.contains("createShape { }") && !shapeBackground.contains("createPath"))
        let shapeStacks = try #require(other.warnings.message(for: .pushLeftOpen))
        #expect(shapeStacks.contains("createShape { … }"))
    }

    // MARK: - 閉包の中で断るもの

    @Test("rect() などの基本図形は、描かれず、道に入らず、種類ごとに 1 度だけ知らせる")
    func primitivesAreRefused() throws {
        let canvas = try makeCanvas()
        let blank = try picture(canvas) { _ in }
        var made = Path()
        let image = try picture(canvas) { canvas in
            canvas.fill(red)
            canvas.stroke(blue)
            made = canvas.createPath {
                canvas.rect(10, 10, 50, 50)
                canvas.circle(60, 60, 40)
                canvas.line(0, 0, 100, 100)
                canvas.rect(20, 20, 30, 30)
            }
        }
        #expect(made.length == 0, "道に入っていない")
        #expect(image.bytes == blank.bytes, "画面へ流れている")
        let notice = try #require(canvas.warnings.message(for: .insidePath(.primitive)))
        #expect(notice.contains("createPath"), "\(notice)")
        // 鍵は種類ごとに 1 つ (何度呼んでも 1 度)。基本図形のほかの種類は言っていない
        #expect(canvas.warnings.count { key in if case .insidePath = key { true } else { false } } == 1)
    }

    @Test("立体と奥行きのある頂点も断る。断ったものは道に入らない")
    func solidsAndDepthAreRefused() throws {
        let canvas = try makeCanvas()
        let made = try record(canvas) { canvas in
            canvas.box(30)
            canvas.beginShape()
            canvas.vertex(0, 0, 0)
            canvas.vertex(100, 0, 10)
            canvas.vertex(100, 100, 0)
            canvas.endShape(.close)
        }
        #expect(made.length == 0)
        #expect(canvas.warnings.message(for: .insidePath(.solid)) != nil)
        #expect(canvas.warnings.message(for: .insidePath(.depth)) != nil)
    }

    @Test("閉包の中で変えた塗りなどの設定は、出口で戻り、shape(path) は描くときの設定で描く")
    func settingsAreRestored() throws {
        let canvas = try makeCanvas()
        var before: Color?
        var after: Color?
        var path = Path()
        try canvas.draw {
            canvas.fill(red)
            before = canvas.style.fill
            path = canvas.createPath {
                canvas.fill(blue)
                canvas.strokeWeight(9)
                squareOutline(canvas)
            }
            after = canvas.style.fill
        }
        #expect(before == after)
        #expect(canvas.style.strokeWeight != 9)
        // 描くときの設定で描く: 赤で描くと赤、青で描くと青になる (道は色を持たない)
        let asRed = try picture(canvas) { canvas in
            canvas.noStroke()
            canvas.fill(red)
            canvas.shape(path, 10, 10)
        }
        let asBlue = try picture(canvas) { canvas in
            canvas.noStroke()
            canvas.fill(blue)
            canvas.shape(path, 10, 10)
        }
        #expect(asRed.bytes != asBlue.bytes)
    }

    // MARK: - 描く

    @Test("部分道が 1 つの道は、同じ beginShape をその場で描いたときと同じ画素になる (塗りも線も)")
    func drawsLikeTheImmediateShape() throws {
        func scene(_ canvas: Canvas) {
            canvas.beginShape()
            canvas.vertex(10, 20)
            canvas.bezierVertex(10, 90, 60, 90, 60, 20)
            canvas.vertex(35, 5)
            canvas.endShape(.close)
        }
        func drawn(through path: Bool) throws -> DisplayImage {
            let canvas = try makeCanvas()
            var made = Path()
            if path { made = try record(canvas) { scene($0) } }
            return try picture(canvas) { canvas in
                canvas.fill(red)
                canvas.stroke(blue)
                canvas.strokeWeight(14)
                canvas.strokeJoin(.bevel)
                if path { canvas.shape(made) } else { scene(canvas) }
            }
        }
        let immediate = try drawn(through: false)
        let retained = try drawn(through: true)
        #expect(immediate.bytes != (try picture(try makeCanvas()) { _ in }).bytes, "何かが描かれている")
        #expect(retained.bytes == immediate.bytes)
    }

    @Test("穴のある 1 本の beginShape も、その場で描いたときと同じ画素になる。位置を渡した描き方は translate と同じ")
    func drawsHolesAndOffsetsLikeTheImmediateShape() throws {
        func scene(_ canvas: Canvas) {
            canvas.beginShape()
            canvas.vertex(10, 10)
            canvas.vertex(100, 10)
            canvas.vertex(100, 100)
            canvas.vertex(10, 100)
            canvas.beginContour()
            canvas.vertex(30, 30)
            canvas.vertex(30, 80)
            canvas.vertex(80, 80)
            canvas.vertex(80, 30)
            canvas.endContour()
            canvas.endShape(.close)
        }
        func draw(_ canvas: Canvas, through path: Path?, offset: Bool) throws -> DisplayImage {
            try picture(canvas) { canvas in
                canvas.fill(red)
                canvas.stroke(blue)
                canvas.strokeWeight(4)
                if offset { canvas.translate(7, 5) }
                if let path { canvas.shape(path, 0, 0) } else { scene(canvas) }
            }
        }
        let canvas = try makeCanvas(width: 140, height: 140)
        let made = try record(canvas) { scene($0) }
        let immediate = try draw(try makeCanvas(width: 140, height: 140), through: nil, offset: false)
        let retained = try draw(try makeCanvas(width: 140, height: 140), through: made, offset: false)
        #expect(retained.bytes == immediate.bytes, "穴の輪郭まで同じ")

        let moved = try picture(try makeCanvas(width: 140, height: 140)) { canvas in
            canvas.fill(red)
            canvas.stroke(blue)
            canvas.strokeWeight(4)
            canvas.shape(made, 7, 5)
        }
        let translated = try draw(try makeCanvas(width: 140, height: 140), through: made, offset: true)
        #expect(moved.bytes == translated.bytes, "shape(path, x, y) は translate(x, y) と同じ")
    }

    @Test("複数の部分道は、全部を 1 つの形として回り数で塗る。逆向きの穴は抜け、同じ向きの周は塗られる")
    func severalSubpathsFillByWindingNumber() throws {
        func ring(_ canvas: Canvas, _ low: Float, _ high: Float, clockwise: Bool) {
            canvas.beginShape()
            let corners: [(Float, Float)] = [(low, low), (high, low), (high, high), (low, high)]
            for corner in clockwise ? corners : corners.reversed() { canvas.vertex(corner.0, corner.1) }
            canvas.endShape(.close)
        }
        func centre(clockwiseInner: Bool) throws -> UInt8 {
            let canvas = try makeCanvas()
            let path = try record(canvas) { canvas in
                ring(canvas, 10, 110, clockwise: true)
                ring(canvas, 35, 85, clockwise: clockwiseInner)
            }
            let image = try picture(canvas) { canvas in
                canvas.noStroke()
                canvas.fill(Color.linear(red: 1, green: 1, blue: 1))
                canvas.shape(path)
            }
            let at = (60 * image.width + 60) * 4
            return image.bytes[at]
        }
        let ring = try centre(clockwiseInner: false)
        let same = try centre(clockwiseInner: true)
        #expect(ring < 20, "逆向きの周は抜ける: \(ring)")
        #expect(same > 235, "同じ向きの周は塗られる: \(same)")
    }
}

/// 字の輪郭から道を作る (`Path(textOutline(…))`・#3562)。周を値で渡す検査は GPU が要らない。
@Suite("字の輪郭からの道 (値)")
nonisolated struct PathFromContoursValueTests {
    /// 時計回り (面の座標で外側が正) の 100 四方と、その中の逆回りの穴 (30〜70)。字 `O` と同じ並び。
    private let ring: [TextContour] = [
        TextContour(points: [[0, 0], [100, 0], [100, 100], [0, 100]], isHole: false),
        TextContour(points: [[30, 30], [30, 70], [70, 70], [70, 30]], isHole: true),
    ]

    @Test("穴は外になり、輪の上は内側。周の外は外側")
    func theHoleIsOutside() {
        let path = Path(ring)
        #expect(path.contains([10, 50]) && path.contains([90, 50]) && path.contains([50, 15]), "輪の上")
        #expect(!path.contains([50, 50]), "穴の中")
        #expect(!path.contains([120, 50]) && !path.contains([-5, -5]), "周の外")
    }

    @Test("重なった外周は和になる。重なりの中も、重ならない所も内側で、どれにも入らない所は外側")
    func overlappingOutersAreAUnion() {
        let path = Path([
            TextContour(points: [[0, 0], [60, 0], [60, 60], [0, 60]], isHole: false),
            TextContour(points: [[40, 40], [100, 40], [100, 100], [40, 100]], isHole: false),
        ])
        #expect(path.contains([10, 10]) && path.contains([90, 90]), "重ならない所")
        #expect(path.contains([50, 50]), "重なりの中 (回り数 2) も内側のまま")
        #expect(!path.contains([90, 10]) && !path.contains([10, 90]), "どちらにも入らない角")
    }

    @Test("point(at:) は周を並んだ順に繋いだ全体の弧長で読む。外周が先、穴が後")
    func pointAtWalksTheContoursInOrder() {
        let path = Path(ring)
        #expect(path.length == 400 + 160)
        // t は Float の割り算なので、端の丸めの分だけ許す
        func near(_ t: Float, _ expected: Vector2, _ message: Comment) {
            #expect(simd_length(path.point(at: t).simd - expected.simd) < 1e-3, message)
        }
        near(0, [0, 0], "外周の始点")
        // 継ぎ目では、外周の終わり (= 始点) から穴の始点へ飛ぶ。継ぎ目そのものは丸めでどちらにも倒れるので、前後で見る
        near(399.0 / 560.0, [0, 1], "外周の最後の辺の終わりぎわ")
        near(401.0 / 560.0, [30, 31], "穴の最初の辺の始まりぎわ")
        near(1, [30, 30], "穴も閉じた周なので、終点は穴の始点へ戻る")
        // 外周の途中と、穴の途中
        near(100.0 / 560.0, [100, 0], "外周の 2 つ目の角")
        near(440.0 / 560.0, [30, 70], "穴の 2 つ目の角")
    }

    @Test("空の並びと、道にならない周 (点が 3 つに満たない・非有限の座標) は飛ばし、残りは並びを保つ")
    func unusableContoursAreSkipped() {
        #expect(Path([]) == Path())
        let hollow = Path([TextContour(points: [], isHole: false)])
        #expect(hollow == Path() && hollow.length == 0 && !hollow.contains([0, 0]))
        let unusable: [TextContour] = [
            TextContour(points: [], isHole: true),
            TextContour(points: [[1, 1]], isHole: false),
            TextContour(points: [[0, 0], [10, 0]], isHole: false),  // 往復の線で、面が無い
            TextContour(points: [[0, 0], [.nan, 0], [0, 10]], isHole: false),
            TextContour(points: [[0, 0], [.infinity, 0], [0, 10]], isHole: false),
        ]
        #expect(Path(unusable) == Path(), "全部飛ばすと空の道")
        let withRing = Path(unusable + ring)
        #expect(withRing == Path(ring), "飛ばした残りは並びを保つ")
        #expect(withRing.length == 560 && withRing.point(at: 0.5).simd.x.isFinite)
        for t: Float in [0, 0.3, 1] { #expect(withRing.point(at: t).simd.x.isFinite && withRing.point(at: t).simd.y.isFinite) }
    }

    // MARK: - rings(of:) が字ごとに向きをそろえる

    /// 字の座標 (y が上向き) の周の並びから CGPath を作る。`returnToStart` は、曲線の字 (`o` など) のように
    /// 最後の点が最初の点と重なって終わる周にする。
    private func glyphPath(_ rings: [[CGPoint]], reversed: Bool, returnToStart: Bool = false) -> CGPath {
        let path = CGMutablePath()
        for ring in rings {
            let points = reversed ? Array(ring.reversed()) : ring
            path.move(to: points[0])
            for point in points.dropFirst() { path.addLine(to: point) }
            if returnToStart { path.addLine(to: points[0]) }
            path.closeSubpath()
        }
        return path
    }

    private func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> [CGPoint] {
        [CGPoint(x: x, y: y), CGPoint(x: x, y: y + height), CGPoint(x: x + width, y: y + height), CGPoint(x: x + width, y: y)]
    }

    /// 書体の巻きは書体ごとに逆になる (CFF は外周が逆回り)。字ごとに全周の符号つき面積の和が正になるようそろえる。
    @Test("巻きが逆の字 (CFF 系) も、外周が先・穴が後の正の向きへそろえる。字ごとに独立")
    func rings_alignTheWinding() {
        let rings = [box(0, 0, 100, 100), box(30, 30, 40, 40).reversed() as [CGPoint]]
        let normal = Canvas.rings(of: glyphPath(rings, reversed: false), originX: 0, baseline: 100)
        let flipped = Canvas.rings(of: glyphPath(rings, reversed: true), originX: 0, baseline: 100)
        for result in [normal, flipped] {
            #expect(result.count == 2)
            #expect(result.map(\.isHole) == [false, true], "外周が先・穴が後 (isHole)")
            let areas = result.map { Canvas.signedArea(of: $0.outline) }
            #expect(areas[0] > 0 && areas[1] < 0, "外周は正・穴は負の向き: \(areas)")
        }
        // 反転しても、始点と点の集合は保たれる (並びだけが逆)
        for (before, after) in zip(normal, flipped) {
            #expect(Set(before.outline) == Set(after.outline), "点の集合が同じ")
        }
        let reversedInput = glyphPath(rings, reversed: true)
        let firstPoints = Canvas.rings(of: reversedInput, originX: 0, baseline: 100).map { $0.outline[0] }
        let expectedStarts = rings.map { ring in
            let start = Array(ring.reversed())[0]
            return SIMD2<Float>(Float(start.x), 100 - Float(start.y))
        }
        #expect(firstPoints == expectedStarts, "始点は入力の最初の点のまま")

        // 字ごとに独立: 逆な字と普通の字を並べても、回り数が打ち消し合わない
        let mixed = Path(
            Canvas.rings(of: glyphPath(rings, reversed: true), originX: 0, baseline: 100)
                + Canvas.rings(of: glyphPath([box(50, 0, 100, 100)], reversed: false), originX: 0, baseline: 100))
        #expect(mixed.contains([40, 90]) && mixed.contains([140, 90]), "2 字が重ならない所の外周は内側")
        #expect(mixed.contains([75, 90]), "重なりの中 (回り数 2) も内側のまま")
    }

    @Test("曲線の字のように最後の点が最初の点と重なる周も、反転後に始点と末尾の重なりを保つ")
    func rings_keepTheClosingOverlap() {
        let rings = [box(0, 0, 100, 100), box(30, 30, 40, 40).reversed() as [CGPoint]]
        for reversed in [false, true] {
            let result = Canvas.rings(of: glyphPath(rings, reversed: reversed, returnToStart: true), originX: 0, baseline: 100)
            #expect(result.map(\.isHole) == [false, true])
            for contour in result {
                #expect(contour.outline.first == contour.outline.last, "最後が最初と重なる (reversed=\(reversed))")
                #expect(contour.outline.count == 5, "点が増えも減りもしない")
            }
        }
        // 反転した入力の出力の並びが、普通の入力のそれを逆順にしたもの (始点は入力の最初の点)
        let normal = Canvas.rings(of: glyphPath(rings, reversed: false, returnToStart: true), originX: 0, baseline: 100)
        let flipped = Canvas.rings(of: glyphPath(rings, reversed: true, returnToStart: true), originX: 0, baseline: 100)
        for (before, after) in zip(normal, flipped) {
            #expect(Set(before.outline) == Set(after.outline) && before.outline.count == after.outline.count)
        }
    }

    @Test("重なった部品の外周で作る字は、単独の外周が穴より小さくても向きを反転しない。逆巻きなら反転する")
    func rings_decideTheDirectionByTheSumOfAreas() {
        // 4 本の棒 (各 100×20 = 2000) が四角い枠をなし、枠の穴 (80×80 = 6400) は単独の外周のどれよりも大きい。
        // 面積の和は 4 × 2000 - 6400 > 0 で、TrueType の向きのまま
        let bars = [box(0, 0, 100, 20), box(0, 80, 100, 20), box(0, 0, 20, 100), box(80, 0, 20, 100)]
        let frame = bars + [box(10, 10, 80, 80).reversed() as [CGPoint]]
        let normal = Canvas.rings(of: glyphPath(frame, reversed: false), originX: 0, baseline: 100)
        #expect(normal.map(\.isHole) == [false, false, false, false, true], "反転しない: 棒は外周のまま・穴は穴のまま")
        #expect(normal.map { Canvas.signedArea(of: $0.outline) > 0 } == [true, true, true, true, false])
        let flipped = Canvas.rings(of: glyphPath(frame, reversed: true), originX: 0, baseline: 100)
        #expect(flipped.map(\.isHole) == [false, false, false, false, true], "逆巻きの字は反転して同じになる")
        #expect(flipped.map { Canvas.signedArea(of: $0.outline) > 0 } == [true, true, true, true, false])
        #expect(Set(flipped.map { Set($0.outline) }) == Set(normal.map { Set($0.outline) }))
    }

    @Test("点は置いた点として持ち、曲線の刻みの印は付けない。周は閉じた部分道")
    func contoursKeepPlacedPoints() {
        let path = Path(ring)
        #expect(path.subpaths.count == 2)
        #expect(path.subpaths.allSatisfy { $0.isClosed && !$0.isCurveStep.contains(true) })
        #expect(path.subpaths[0].points == [[0, 0], [100, 0], [100, 100], [0, 100]])
    }
}

/// 実物の字の輪郭から作った道 (#3562)。`textOutline` は描き場所を要るので GPU の条件に置く。
@Suite(
    "字の輪郭からの道 (実物の字)",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct PathFromTextOutlineTests {
    private let white = Color.linear(red: 1, green: 1, blue: 1)
    private let black = Color.linear(red: 0, green: 0, blue: 0)

    private func makeCanvas(width: Int = 240, height: Int = 110, size: Float = 64) throws -> Canvas {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: width, height: height)
        canvas.textFont("Helvetica")
        canvas.textSize(size)
        return canvas
    }

    private func bounds(_ points: [Vector2]) -> (minX: Float, maxX: Float, minY: Float, maxY: Float) {
        (
            points.map(\.x).min()!, points.map(\.x).max()!,
            points.map(\.y).min()!, points.map(\.y).max()!
        )
    }

    @Test("字 O: 穴の中は外側、輪の上は内側。穴は外周と逆回りで返る")
    func theHoleOfAnO() throws {
        let canvas = try makeCanvas(size: 90)
        let contours = canvas.textOutline("O", 20, 90)
        let outer = try #require(contours.first { !$0.isHole })
        let hole = try #require(contours.first { $0.isHole })
        let path = Path(contours)

        let box = bounds(outer.points)
        let inner = bounds(hole.points)
        let middle = (box.minY + box.maxY) / 2
        // 輪の左の帯 (外周の左端と穴の左端の間) の真ん中
        #expect(path.contains([(box.minX + inner.minX) / 2, middle]), "輪の左の帯")
        #expect(path.contains([(inner.maxX + box.maxX) / 2, middle]), "輪の右の帯")
        #expect(path.contains([(inner.minX + inner.maxX) / 2, (box.minY + inner.minY) / 2]), "輪の上の帯")
        #expect(!path.contains([(inner.minX + inner.maxX) / 2, (inner.minY + inner.maxY) / 2]), "穴の中")
        #expect(!path.contains([box.minX - 5, middle]) && !path.contains([box.maxX + 5, middle]), "字の外")
        // 穴は外周と逆回り (符号つきの面積の符号が逆)
        func area(_ points: [Vector2]) -> Float {
            var sum: Float = 0
            for index in points.indices {
                let a = points[index]
                let b = points[(index + 1) % points.count]
                sum += a.x * b.y - b.x * a.y
            }
            return sum / 2
        }
        #expect(area(outer.points) * area(hole.points) < 0, "外周 \(area(outer.points)) / 穴 \(area(hole.points))")
    }

    @Test("既定の書体の A は重なった外周で返るが、和として読める。重なりの中も、どれかの周の中なら内側")
    func theDefaultTypefaceAIsAUnion() throws {
        let canvas = try makeCanvas(size: 90)
        canvas.noTextFont()
        let contours = canvas.textOutline("A", 20, 90)
        #expect(contours.count > 1 && contours.allSatisfy { !$0.isHole }, "重なった外周で返る")
        let path = Path(contours)
        let each = contours.map { Path([$0]) }
        let box = bounds(contours.flatMap(\.points))
        // 外接の中を細かく見て、「どれかの周の中」と「道の中」が一致することを見る。見る点は周の点から
        // 導かずに格子で取る (書体の版で字形が動いても、重なる所が 1 つも無くならない限り同じ約束を見る)
        var overlapped = 0
        var single = 0
        var outside = 0
        var wrong: [String] = []
        var y = box.minY + 0.37
        while y < box.maxY {
            var x = box.minX + 0.37
            while x < box.maxX {
                let count = each.filter { $0.contains([x, y]) }.count
                if count >= 2 { overlapped += 1 } else if count == 1 { single += 1 } else { outside += 1 }
                if path.contains([x, y]) != (count >= 1) { wrong.append("(\(x), \(y)) ×\(count)") }
                x += 1
            }
            y += 1
        }
        #expect(overlapped > 0 && single > 0 && outside > 0, "重なり \(overlapped)・1 つだけ \(single)・外 \(outside)")
        #expect(wrong.isEmpty, "和と食い違う点 \(wrong.count): \(wrong.prefix(5))")
    }

    /// 字を `text` で描いた墨と、道の問い・道の塗りが、字の縁から離れた画素の全部で一致する。
    private func inkMismatches(
        _ string: String, font: String?, throughShape: Bool
    ) throws -> (inkCount: Int, checked: Int, mismatches: [String]) {
        let canvas = try makeCanvas(width: 240, height: 110, size: 64)
        if let font { canvas.textFont(font) } else { canvas.noTextFont() }
        let contours = canvas.textOutline(string, 10, 80)
        let path = Path(contours)
        let reference = try makeCanvas(width: 240, height: 110, size: 64)
        if let font { reference.textFont(font) } else { reference.noTextFont() }
        try reference.draw {
            reference.background(black)
            reference.noStroke()
            reference.fill(white)
            reference.text(string, 10, 80)
        }
        let ink = try reference.target.encodeForDisplay()
        var filled: DisplayImage?
        if throughShape {
            try canvas.draw {
                canvas.background(black)
                canvas.noStroke()
                canvas.fill(white)
                canvas.shape(path)
            }
            filled = try canvas.target.encodeForDisplay()
        }

        let edges = contours.flatMap { contour in
            contour.outline.indices.map { (contour.outline[$0], contour.outline[($0 + 1) % contour.outline.count]) }
        }
        func nearEdge(_ x: Float, _ y: Float) -> Bool {
            let p = SIMD2<Float>(x, y)
            for (a, b) in edges {
                let ab = b - a
                let t = max(0, min(1, simd_dot(p - a, ab) / max(simd_dot(ab, ab), 1e-9)))
                if simd_length(p - (a + t * ab)) < 1.5 { return true }
            }
            return false
        }
        var checked = 0
        var inkCount = 0
        var mismatches: [String] = []
        for y in 0..<ink.height {
            for x in 0..<ink.width {
                let px = Float(x) + 0.5
                let py = Float(y) + 0.5
                if nearEdge(px, py) { continue }
                let isInk = ink.bytes[(y * ink.width + x) * 4] > 127
                checked += 1
                if isInk { inkCount += 1 }
                let answered: Bool
                if let filled { answered = filled.bytes[(y * filled.width + x) * 4] > 127 } else { answered = path.contains([px, py]) }
                if answered != isInk { mismatches.append("(\(x), \(y)) ink=\(isInk)") }
            }
        }
        return (inkCount, checked, mismatches)
    }

    @Test("contains は、text が描いた墨の載る所と、縁から離れた画素の全部で一致する (穴も重なりも)")
    func containsMatchesTheInk() throws {
        for (string, font) in [("mokume", "Helvetica"), ("O8", "Helvetica"), ("AB", nil)] as [(String, String?)] {
            let result = try inkMismatches(string, font: font, throughShape: false)
            #expect(result.inkCount > 300, "\(string): 墨が載った画素が少なすぎる (\(result.inkCount))")
            #expect(result.mismatches.isEmpty, "\(string): \(result.checked) 画素のうち \(result.mismatches.count) 画素が不一致 \(result.mismatches.prefix(5))")
        }
    }

    @Test("shape(Path(textOutline)) の塗りは、複数の字でも text が描いた墨と、縁から離れた画素の全部で一致する")
    func shapeFillMatchesTheInkAcrossGlyphs() throws {
        for (string, font) in [("mokume", "Helvetica"), ("O8", "Helvetica"), ("AB", nil)] as [(String, String?)] {
            let result = try inkMismatches(string, font: font, throughShape: true)
            #expect(result.inkCount > 300, "\(string): 墨が載った画素が少なすぎる (\(result.inkCount))")
            #expect(result.mismatches.isEmpty, "\(string): \(result.checked) 画素のうち \(result.mismatches.count) 画素が不一致 \(result.mismatches.prefix(5))")
        }
    }

    /// PostScript 系 (CFF) の書体は、外周を逆回りで持つ。巻きをそろえないと、`isHole` が逆になり、外周が穴・穴が外周で返る。
    nonisolated static let cff = "AppleSDGothicNeo-Regular"
    /// 名前で引いた書体が実際にある (既定の書体へ落ちていない) うえで、輪郭が CFF 表 (PostScript 系) を持つか。
    nonisolated static let hasCFF: Bool = {
        let font = CTFontCreateWithName(cff as CFString, 12, nil)
        guard CTFontCopyPostScriptName(font) as String == cff else { return false }
        return CTFontCopyTable(font, CTFontTableTag(kCTFontTableCFF), []) != nil
    }()

    @Test(
        "CFF の書体でも、外周が先・穴が後で、穴は外周と逆回り。道は穴を外と読む",
        .enabled(if: PathFromTextOutlineTests.hasCFF, "この環境には CFF の輪郭を持つ書体 (AppleSDGothicNeo) が無い"))
    func aCFFTypefaceKeepsTheOuterRingFirst() throws {
        let canvas = try makeCanvas(size: 90)
        canvas.textFont(Self.cff)
        let contours = canvas.textOutline("O", 20, 90)
        #expect(contours.count == 2)
        let outer = try #require(contours.first)
        let hole = try #require(contours.last)
        #expect(!outer.isHole && hole.isHole, "外周が先・穴が後")
        let outerArea = Canvas.signedArea(of: outer.outline)
        let holeArea = Canvas.signedArea(of: hole.outline)
        #expect(outerArea > 0 && holeArea < 0 && abs(outerArea) > abs(holeArea), "外周 \(outerArea) / 穴 \(holeArea)")
        let path = Path(contours)
        let box = bounds(outer.points)
        let inner = bounds(hole.points)
        #expect(path.contains([(box.minX + inner.minX) / 2, (box.minY + box.maxY) / 2]), "輪の上")
        #expect(!path.contains([(inner.minX + inner.maxX) / 2, (inner.minY + inner.maxY) / 2]), "穴の中")
        // text が描いた墨とも合う
        let result = try inkMismatches("O8", font: Self.cff, throughShape: true)
        #expect(result.inkCount > 300 && result.mismatches.isEmpty, "不一致 \(result.mismatches.count): \(result.mismatches.prefix(5))")
    }

    @Test("周が複数の字で、point(at:) は外周を辿った後に穴へ渡る。全体の弧長で読む")
    func pointAtCrossesFromTheOuterRingToTheHole() throws {
        let canvas = try makeCanvas(size: 90)
        let contours = canvas.textOutline("O", 20, 90)
        let outer = try #require(contours.first { !$0.isHole })
        let hole = try #require(contours.first { $0.isHole })
        let path = Path(contours)
        #expect(contours.first == outer, "外周が先")
        let outerLength = Path([outer]).length
        let holeLength = Path([hole]).length
        #expect(abs(path.length - (outerLength + holeLength)) < 1e-2)
        func near(_ a: Vector2, _ b: Vector2, _ message: Comment) {
            // 継ぎ目の前後 0.25 の点は、始点から最大 0.25 離れる
            #expect(simd_length(a.simd - b.simd) < 0.3, message)
        }
        near(path.point(at: 0), outer.points[0], "外周の始点")
        // 継ぎ目では外周の終わり (= 始点) から穴の始点へ飛ぶ。継ぎ目そのものは丸めでどちらにも倒れるので、前後 0.25 で見る
        near(path.point(at: (outerLength - 0.25) / path.length), outer.points[0], "外周を辿り終える手前は外周の始点の近く")
        near(path.point(at: (outerLength + 0.25) / path.length), hole.points[0], "辿り終えた直後は穴の始点の近く")
        near(path.point(at: (outerLength + holeLength * 0.5) / path.length), Path([hole]).point(at: 0.5), "穴の半周")
        near(path.point(at: 1), hole.points[0], "終点は穴の始点へ戻る")
    }

    @Test("shape(path) は、同じ周を beginShape と beginContour で並べて描いたときと同じ画素になる")
    func drawsLikeTheContoursByHand() throws {
        func fresh() throws -> Canvas { try makeCanvas(width: 120, height: 110, size: 90) }
        func paint(_ canvas: Canvas, _ body: () -> Void) throws -> DisplayImage {
            try canvas.draw {
                canvas.background(black)
                canvas.fill(Color.linear(red: 1, green: 0.3, blue: 0))
                canvas.stroke(Color.linear(red: 0, green: 0.3, blue: 1))
                canvas.strokeWeight(3)
                body()
            }
            return try canvas.target.encodeForDisplay()
        }
        let probe = try fresh()
        let contours = probe.textOutline("O", 15, 90)
        let outer = try #require(contours.first { !$0.isHole })
        let hole = try #require(contours.first { $0.isHole })

        let byHand = try fresh()
        let manual = try paint(byHand) {
            byHand.beginShape()
            for point in outer.points { byHand.vertex(point.x, point.y) }
            byHand.beginContour()
            for point in hole.points { byHand.vertex(point.x, point.y) }
            byHand.endContour()
            byHand.endShape(.close)
        }
        let throughPath = try fresh()
        let drawn = try paint(throughPath) { throughPath.shape(Path(contours)) }
        #expect(drawn.bytes.contains { $0 != 0 }, "何も描かれていない")
        // 1 本の beginShape と同じ読み (外周 + 穴) なので、塗りは同じ。輪郭の継ぎ目も刻みの印が無いので同じ
        #expect(drawn.bytes == manual.bytes)
    }
}
