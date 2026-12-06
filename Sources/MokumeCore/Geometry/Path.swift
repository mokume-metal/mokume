// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 線のパスを値として持ち歩き、長さを測り、パスの上の点を引き、内側かと、線にいちばん近い点と、別のパスとの交点を問う。
///
/// ``SketchPart/createPath(_:)`` の中で ``SketchPart/beginShape(_:)`` から ``SketchPart/endShape(_:)`` まで
/// 並べた頂点を記録して作る。**記録するのはパスの形だけ**で、色や線の太さなどの見た目は持たない。描くのは
/// ``SketchPart/shape(_:_:_:)-(Path,_,_)`` で、そのときの ``SketchPart/fill(_:)-(LinearRGBA)`` と
/// ``SketchPart/stroke(_:)-(LinearRGBA)`` に従う。値から作るなら ``init(_:)-(Circle)`` が円を、``init(_:)-([TextContour])`` が字の輪郭をパスにする。
///
/// パスは**サブパス**の並びである。`beginShape()` から `endShape()` までが 1 つ、`beginContour()` で置いた穴が
/// 1 つ、`createPath { }` の中で `beginShape()` を何度か呼べば、その数だけサブパスが増える。曲線は刻んだ折れ線で
/// 持つ。
///
/// - ``length`` と ``point(at:)`` は、サブパスを並べた順に弧長で辿る。**開いたサブパスは閉じる辺を数えない**
///   (`endShape(.close)` で閉じたものだけが、最後の点から最初の点へ戻る辺を数える)
/// - ``nearestPoint(to:)`` と ``intersections(with:)`` も同じ辺を辿る (開いたサブパスの閉じる辺は数えない)
/// - ``contains(_:)`` は、全部のサブパスを**1 つの形**とみなし、回り数が 0 でない所を内側とする (画面で
///   `beginShape()` が塗る規則と同じ)。開いたサブパスも閉じた形として扱う。穴を外周と逆回りに並べると
///   穴になり、同じ向きに並べると、そこは回り数 2 の所になって内側のままになる
///
/// 空のパス (頂点を置かなかった `createPath { }`) は、``length`` が 0、``contains(_:)`` は常に `false`、
/// ``point(at:)`` は原点、``nearestPoint(to:)`` は `nil`、``intersections(with:)`` は空の配列を返す。読み取りで落ちることはない。
///
/// **SwiftUI の `Path` と名前が重なる。** SwiftUI を import したファイルでは、`Path` だけでは曖昧になる。
/// そのファイルでは `mokume.Path` と書く。
///
/// **隔離の外に置く** ([ADR-0010] 決定 1 の改訂)。長さを測り、点を引き、内側かや最寄りの点・交点を問うのは、どこからでもできる。
///
/// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
public nonisolated struct Path: Sendable, Hashable {
    /// 部分道 1 つ。折れ線として持つ。
    struct Subpath: Sendable, Hashable {
        /// 頂点。形自身の座標 (``SketchPart/createPath(_:)`` の中の変換は焼き込み済み)。
        var points: [SIMD2<Float>]
        /// 最後の点から最初の点へ戻る辺を持つか。
        var isClosed: Bool
        /// 点ごとに、曲線が刻んだ点か (利用者が置いた点でなければ真)。描き直すとき、輪郭は刻みの継ぎ目に折れ目の形を
        /// 置かない。
        var isCurveStep: [Bool]

        /// 辺の始まりと終わりの点。閉じていれば最後の辺は最初の点へ戻る。
        func edges() -> [(SIMD2<Float>, SIMD2<Float>)] {
            guard points.count >= 2 else { return [] }
            var result: [(SIMD2<Float>, SIMD2<Float>)] = []
            result.reserveCapacity(points.count)
            for index in 1..<points.count { result.append((points[index - 1], points[index])) }
            if isClosed { result.append((points[points.count - 1], points[0])) }
            return result
        }
    }

    /// 部分道。記録した順。
    var subpaths: [Subpath]

    /// 空の道。
    init() { subpaths = [] }

    init(subpaths: [Subpath]) { self.subpaths = subpaths }

    /// 円をパスにする。
    ///
    /// 中心から右の点を始点に、1 周する閉じたサブパス 1 つになる。**円は折れ線に刻んで持つ**ので、
    /// ``length`` は円周より少し短い。分割は、折れ線と円の隔たりが 0.02 と半径の 2000 分の 1 の小さいほう以下になる
    /// 精度で、``length`` は円周より 0.02% (1.7×10⁻⁴) ほどしか短くならない (半径 10 なら 100 本で、
    /// 2π × 10 との差は 0.011 ほど)。半径が極端に大きく、分割数が上限の 2048 本に当たる円 (半径が 17000 ほどから先) では、
    /// 隔たりが 0.02 を越えうる。
    /// 半径が 0 以下か数でない円は、空のパスになる。
    // shot: 撮れない 道を作る口で、描く結果が無い (描くのは shape(path))
    public init(_ circle: Circle) {
        let radius = circle.radius
        let center = circle.center.simd
        guard radius > 0, radius.isFinite, center.x.isFinite, center.y.isFinite else {
            self.init()
            return
        }
        // 刻みは Double で求める。Float で `1 - 隔たり / 半径` を作ると、半径が 6.7e5 を越えたあたりで 1 に丸まり、
        // 8 角形に退化する
        let tolerance = min(0.02, Double(radius) / 2000)
        let ratio = max(-1, min(1, 1 - tolerance / Double(radius)))
        // `ratio` が 1 に丸まるのは、半径が 3.6e14 を越えて精度が尽きたとき (極めて細かく刻むべきとき) なので、
        // 倒す先は上限である
        let steps = ratio >= 1 ? 2048 : max(8, min(2048, Int((Double.pi / RuntimeMath.acos(ratio)).rounded(.up))))
        var points: [SIMD2<Float>] = []
        points.reserveCapacity(steps)
        for step in 0..<steps {
            let angle = Float(step) / Float(steps) * 2 * Float.pi
            points.append(center + radius * SIMD2(RuntimeMath.cos(angle), RuntimeMath.sin(angle)))
        }
        self.init(subpaths: [
            Subpath(points: points, isClosed: true, isCurveStep: Array(repeating: true, count: steps))
        ])
    }

    /// 字の輪郭をパスにする。
    ///
    /// ``SketchPart/textOutline(_:_:_:)`` が返す周を、返る順のまま 1 つずつ閉じたサブパスにする。``point(at:)`` は
    /// その順に、全部の周を繋いだ全体の弧長で辿る。``SketchPart/textOutline(_:_:_:)`` は字ごとに外周を先・穴を後に並べるので、
    /// 複数の字では「1 字目の外周・1 字目の穴・2 字目の外周…」の順になる。
    ///
    /// ``contains(_:)`` は、穴を外として答える (`o` の輪の上の点だけが内側で、穴の中の点は外側)。**穴かどうかは
    /// 周の向きで決まり、``TextContour/isHole`` は読まない** — ``SketchPart/textOutline(_:_:_:)`` は外周を正の向き・穴を逆回りで
    /// 返すので、``TextContour/isHole`` と向きは揃っている。向きを揃えずに作った周を渡すと、``TextContour/isHole`` が
    /// `true` でも、外周と同じ向きなら穴にならない。既定の書体の `A` のように、重なった外周で返る字は、回り数が 2 になる
    /// 重なりも内側のまま、和として読める。
    ///
    /// **パスに入らない周がある。** 点が 3 つに満たない周 (面を持たない) と、非有限の座標を持つ周は、飛ばす
    /// (``init(_:)-(Circle)`` が半径の合わない円を空のパスにするのと同じ向きで、クラッシュさせない)。色や絵を持つ字
    /// (絵文字など) は、``SketchPart/textOutline(_:_:_:)`` が周を返さないので、パスにも入らない。
    ///
    /// 点の間隔を揃えて辿りたいなら、``point(at:)`` に等間隔の `t` を渡す。
    ///
    /// ```swift
    /// textFont("Helvetica")
    /// textSize(180)
    /// let word = Path(textOutline("mokume", 60, 320))
    /// word.contains([mouseX, mouseY])  // 字の墨の上か
    /// word.point(at: 0.25)             // 輪郭を辿って 4 分の 1 の所
    /// ```
    ///
    /// 点は置いた点として持ち、**曲線を分割した点であることを示すフラグは付けない** (``init(_:)-(Circle)`` はそのフラグを付ける)。
    /// 点が 3 つ以上の周について、``SketchPart/shape(_:_:_:)-(Path,_,_)`` は、同じ周を ``SketchPart/vertex(_:_:)`` で並べて描いたときと
    /// 同じ輪郭になるので、太い線の `strokeJoin(.bevel)` では、曲線を割った点ごとに継ぎ目の形が出る。
    // shot: 撮れない 道を作る口で、描く結果が無い (絵は参照スケッチ type-and-path の字を回る粒が持つ)
    public init(_ contours: [TextContour]) {
        self.init(
            subpaths: contours.compactMap { contour in
                let points = contour.outline
                guard points.count >= 3, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
                return Subpath(
                    points: points, isClosed: true,
                    isCurveStep: Array(repeating: false, count: points.count))
            })
    }

    /// パスの長さ。サブパスの長さの和で、開いたサブパスは閉じる辺を数えない。
    ///
    /// 空のパスは 0。曲線は刻んだ折れ線の長さで測る。座標が Float に収まらないほど大きく、長さが Float を越えるときは無限に
    /// なる (``point(at:)`` は弧長を Double で辿るので、無限にならない)。
    // shot: 撮れない 値を返すだけで、描く結果が無い
    public var length: Float {
        var total: Double = 0
        for subpath in subpaths {
            for (from, to) in subpath.edges() { total += Self.distance(from, to) }
        }
        return Float(total)
    }

    /// 弧長で `t` (0…1) の所にある点。`0` が始点、`1` が終点で、サブパスを並べた順に辿る。
    ///
    /// `t` が 0…1 の外なら端に締める。**数でない `t` は 0 として扱う** (始点を返す。クラッシュさせない)。空のパスは原点を
    /// 返し、長さが 0 のパス (点が 1 つだけ・全部同じ所) は最初の点を返す。サブパスの継ぎ目では、閉じていないサブパスの
    /// 終点から次のサブパスの始点へ飛ぶ — その間の辺は数えない。
    // shot: 撮れない 値を返すだけで、描く結果が無い
    public func point(at t: some ScalarConvertible) -> Vector2 {
        guard let first = subpaths.first(where: { !$0.points.isEmpty })?.points.first else { return Vector2(0, 0) }
        let given = t.asFloat
        let amount = given.isNaN ? 0 : min(max(given, 0), 1)
        // 弧長の歩みは Double のまま行う。`length` は Float に丸めるので、座標が ±3e38 級だと無限になり、
        // それで割ると始点を返してしまう
        var total: Double = 0
        for subpath in subpaths {
            for (from, to) in subpath.edges() { total += Self.distance(from, to) }
        }
        guard total > 0, total.isFinite else { return Vector2(first) }
        let target = Double(amount) * total
        var walked: Double = 0
        var last = first
        for subpath in subpaths {
            for (from, to) in subpath.edges() {
                let edge = Self.distance(from, to)
                last = to
                if edge > 0, walked + edge >= target {
                    let along = (target - walked) / edge
                    // 差も Double で取る (±3e38 の両端の差は Float に収まらない)
                    let x = Double(from.x) + (Double(to.x) - Double(from.x)) * along
                    let y = Double(from.y) + (Double(to.y) - Double(from.y)) * along
                    return Vector2(Float(x), Float(y))
                }
                walked += edge
            }
        }
        return Vector2(last)
    }

    /// `point` がパスの内側にあるか。
    ///
    /// 全部のサブパスを 1 つの形とみなし、回り数が 0 でない所を内側とする。開いたサブパスは閉じた形として扱う。
    /// 辺の上は、どちらとも決めない。数でない点は `false`。
    // shot: 撮れない 値を返すだけで、描く結果が無い
    public func contains(_ point: Vector2) -> Bool {
        let probe = point.simd
        guard probe.x.isFinite, probe.y.isFinite else { return false }
        return Self.winding(at: SIMD2<Double>(Double(probe.x), Double(probe.y)), in: subpaths) != 0
    }

    /// 線の上で `point` にいちばん近い点。
    ///
    /// 塗りの内外ではなく**輪郭への**最寄りを返す — 閉じた形の内側から問うても、近い縁の点が返る。線に当たったかは、
    /// 返った点までの距離を呼ぶ側の許容幅と比べて決める (パスは線の太さを持たないので)。
    ///
    /// ```swift
    /// let wave = createPath {
    ///     beginShape()
    ///     vertex(40, 200)
    ///     bezierVertex(130, 20, 270, 300, 360, 100)
    ///     endShape()
    /// }
    /// let mouse = Vector2(mouseX, mouseY)
    /// if let near = wave.nearestPoint(to: mouse), mouse.distance(to: near) <= 10 {
    ///     circle(near.x, near.y, 9)  // 線に当たった所に印
    /// }
    /// ```
    ///
    /// 辿るのは ``length`` と同じ辺で、**開いたサブパスは閉じる辺を数えない** (`endShape()` で開いたままの L 字は、
    /// 閉じる辺の側から問うても端の点を返す)。点が 1 つだけのサブパスは、その点を候補にする。曲線は刻んだ折れ線の上の
    /// 点を返すので、元の曲線からは刻みの隔たりぶんずれうる (円なら ``init(_:)-(Circle)`` の刻みの隔たりで、ふつう 0.02 以下)。
    ///
    /// 距離が等しい点が複数あるとき (円の中心から問う など) は、``point(at:)`` の `t` の小さいほう (サブパスを並べた順・
    /// 辺の順で先のもの) を返す。2 つの距離の差が、点の座標を軸ごとに Float の刻み (ulp) の 2 つぶんずらしたときに
    /// 距離が動く幅に収まれば、等しいとみなす — 曲線を刻んだ点は座標が Float に丸まっていて、同じ距離のはずの点が丸めの差で
    /// 入れ替わらないように。刻みは軸ごとに取るので、片方の軸だけ座標が大きくても、もう一方の軸の向きの本当の差は見分ける。
    ///
    /// **空のパスは `nil`** を返す (原点を返すと「原点の近くなら当たる」と読めてしまうので、``point(at:)`` とは
    /// 揃えない)。数でない点 (NaN・無限) を渡したときも `nil` で、数でない座標を端に持つ辺は数えない。
    /// 1 回の問いは辺の数に比例する。
    // shot: 撮れない 値を返すだけで、描く結果が無い
    public func nearestPoint(to point: Vector2) -> Vector2? {
        let probe = SIMD2<Double>(Double(point.x), Double(point.y))
        guard probe.x.isFinite, probe.y.isFinite else { return nil }
        var best: SIMD2<Double>?
        var bestDistance = Double.infinity
        var bestSpread: Double = 0
        // 点の座標が軸ごとに Float の刻み (ulp) 1 つぶんずれたとき、`probe` からの距離が動く幅。軸の刻みは、その軸の
        // 点・`probe`・差の大きいほうで取る (点を作った計算の丸めはその大きさで効き、距離に効くのは差の向きの成分だけ)
        func spread(of candidate: SIMD2<Double>, distance: Double) -> Double {
            guard distance > 0 else { return 0 }
            let gap = candidate - probe
            func spacing(_ value: Double, _ origin: Double, _ difference: Double) -> Double {
                let size = max(abs(value), abs(origin), abs(difference))
                return Double(Float(min(size, Double(Float.greatestFiniteMagnitude))).ulp)
            }
            return (abs(gap.x) * spacing(candidate.x, probe.x, gap.x)
                + abs(gap.y) * spacing(candidate.y, probe.y, gap.y)) / distance
        }
        // 候補が先の答えより近いと認めるのは、2 つの距離の丸めの幅の大きいほうの 2 倍を越えて近いときだけ。等しければ先を残す
        func consider(_ candidate: SIMD2<Double>) {
            let distance = ((candidate.x - probe.x) * (candidate.x - probe.x)
                + (candidate.y - probe.y) * (candidate.y - probe.y)).squareRoot()
            let candidateSpread = spread(of: candidate, distance: distance)
            guard best != nil else {
                best = candidate
                bestDistance = distance
                bestSpread = candidateSpread
                return
            }
            if distance < bestDistance - 2 * max(candidateSpread, bestSpread) {
                best = candidate
                bestDistance = distance
                bestSpread = candidateSpread
            }
        }
        for subpath in subpaths {
            let points = subpath.points
            if points.count == 1 {
                let only = SIMD2<Double>(Double(points[0].x), Double(points[0].y))
                if only.x.isFinite, only.y.isFinite { consider(only) }
                continue
            }
            guard points.count >= 2 else { continue }
            let edgeCount = subpath.isClosed ? points.count : points.count - 1
            for index in 0..<edgeCount {
                let from = points[index]
                let to = points[index + 1 == points.count ? 0 : index + 1]
                guard from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite else { continue }
                consider(Self.closest(on: from, to, to: probe))
            }
        }
        return best.map { Vector2(Float($0.x), Float($0.y)) }
    }

    /// 辺 `from`→`to` の上で `probe` に最も近い点。辺の外へは出さず、端に締める。長さ 0 の辺は `from`。
    private static func closest(on from: SIMD2<Float>, _ to: SIMD2<Float>, to probe: SIMD2<Double>) -> SIMD2<Double> {
        let start = SIMD2<Double>(Double(from.x), Double(from.y))
        let edge = SIMD2<Double>(Double(to.x), Double(to.y)) - start
        let squared = edge.x * edge.x + edge.y * edge.y
        guard squared > 0 else { return start }
        let along = ((probe.x - start.x) * edge.x + (probe.y - start.y) * edge.y) / squared
        return start + edge * min(max(along, 0), 1)
    }

    /// `other` の線と交わる点。
    ///
    /// 2 本の線が交わる所に印を打つ、といった用途に使う。
    ///
    /// ```swift
    /// let p = createPath {
    ///     beginShape()
    ///     vertex(40, 230)
    ///     bezierVertex(120, -40, 260, 340, 360, 60)
    ///     endShape()
    /// }
    /// let q = createPath {
    ///     beginShape()
    ///     vertex(40, 90)
    ///     bezierVertex(160, 300, 250, -60, 360, 200)
    ///     endShape()
    /// }
    /// for x in p.intersections(with: q) {
    ///     circle(x.x, x.y, 10)
    /// }
    /// ```
    ///
    /// 返す点は `self` の弧長の順 (``point(at:)`` の `t` の小さい順) に並ぶ。辿るのは ``length`` と同じ辺で、
    /// **開いたサブパスは閉じる辺を数えない** (``contains(_:)`` のように閉じた形とはみなさない)。`self` 自身の交差は
    /// 数えず、`other` との交点だけを返す。点が 1 つだけのサブパスと長さ 0 の辺は、線を持たないので数えない
    /// (``nearestPoint(to:)`` は点 1 つのサブパスもその点として数える)。
    ///
    /// - **曲線は刻んだ折れ線どうしで交わりを求める。** 交点は折れ線の上の点で、元の曲線からは刻みの隔たりぶんずれうる。
    ///   接する所 (かすめるだけの所) は、刻み方次第で 0・1・2 点のどれにもなる
    /// - 交わる所が辺の端 (頂点) にあると、その頂点を共有する隣り合う辺が同じ交わりを 2 度以上数える。そのときだけ、
    ///   隔たりが 1e-4 以内の点を 1 つに畳む。同じ所を 2 度通る線の交わりや、頂点の近くの別々の交わりは畳まない
    /// - **同じ直線の上で重なる辺どうしは、交点を返さない** (重なりは点にならない)。座標を Float に丸めて直線から
    ///   わずかに外れた辺も、同じ直線の上とみなす。重なりの端で別の向きの辺と交わる所 (角) は返すので、同じパスどうし
    ///   では角が並び (正方形どうしなら 4 隅)、辺を 1 本共有する 2 つの四角では共有する辺の両端が返る
    ///
    /// 塗りの形どうしが重なる所を形として得るのは ``intersection(_:)`` で、こちらは線どうしが交わる点を返す。
    ///
    /// どちらかが空のパスなら空の配列を返す。数でない座標を端に持つ辺は数えない (弧長の順にも数えない)。1 回の問いは、
    /// 2 つのパスの辺の数の積に比例する。
    // shot: 撮れない 値を返すだけで、描く結果が無い
    public func intersections(with other: Path) -> [Vector2] {
        let theirs = Self.crossingEdges(of: other.subpaths)
        guard !theirs.isEmpty else { return [] }
        var found: [Crossing] = []
        var walked: Double = 0
        for mine in Self.crossingEdges(of: subpaths) {
            defer { walked += mine.length }
            let edge = mine.delta
            for their in theirs {
                // start + edge × t = their.start + their.delta × u を解く
                let theirEdge = their.delta
                let denominator = edge.x * theirEdge.y - edge.y * theirEdge.x
                guard denominator != 0 else { continue }
                let gap = their.start - mine.start
                // ほぼ平行なら、一方の辺の両端が他方の直線から Float の丸めの幅に収まるか (同じ直線の上か) を見る
                let reach = max(mine.reach, their.reach)
                if abs(denominator) <= 2 * reach * max(mine.length, their.length),
                    Self.liesAlong(their.start, theirEdge, line: mine, within: reach)
                        || Self.liesAlong(mine.start, edge, line: their, within: reach)
                {
                    continue
                }
                let t = (gap.x * theirEdge.y - gap.y * theirEdge.x) / denominator
                let u = (gap.x * edge.y - gap.y * edge.x) / denominator
                // 端を含む。頂点を通る交わりは、隣り合う辺の端 (t か u が 0 と 1) で 2 度見つかり、後で畳む
                guard t >= 0, t <= 1, u >= 0, u <= 1 else { continue }
                found.append(
                    Crossing(
                        arc: walked + t * mine.length, order: found.count, point: mine.start + edge * t,
                        key: CrossingKey(mine: mine.place(at: t), theirs: their.place(at: u))))
            }
        }
        found.sort { $0.arc != $1.arc ? $0.arc < $1.arc : $0.order < $1.order }
        // 同じ頂点 (と相手の同じ頂点か辺) で数えた交わりは、隣り合う辺から数えた同じ交わり。弧長の順で先のものを残す
        var kept: [Crossing] = []
        var firstAt: [CrossingKey: SIMD2<Double>] = [:]
        for crossing in found {
            if crossing.key.touchesVertex {
                if let earlier = firstAt[crossing.key],
                    Self.separation(earlier, crossing.point) <= Self.vertexTolerance
                {
                    continue
                }
                if firstAt[crossing.key] == nil { firstAt[crossing.key] = crossing.point }
            }
            kept.append(crossing)
        }
        return kept.map { Vector2(Float($0.point.x), Float($0.point.y)) }
    }

    /// ``intersections(with:)`` の交点 1 つ。`arc` は `self` の弧長、`order` は見つけた順 (弧長が同じときの並び)。
    private struct Crossing {
        var arc: Double
        var order: Int
        var point: SIMD2<Double>
        var key: CrossingKey
    }

    /// 交点がどこで交わったか。両方の側について、頂点の番号か、辺の中の番号を持つ。隣り合う辺が同じ頂点で同じ交わりを
    /// 数えると、同じ鍵になる。
    private struct CrossingKey: Hashable {
        var mine: CrossingPlace
        var theirs: CrossingPlace

        var touchesVertex: Bool {
            if case .vertex = mine { return true }
            if case .vertex = theirs { return true }
            return false
        }
    }

    private enum CrossingPlace: Hashable {
        case vertex(Int)
        case inside(edge: Int)
    }

    /// 交わりを求める辺 1 本。頂点の番号は、同じ座標が続く点と、閉じたサブパスの閉じる辺の終点 (始点へ戻る) で同じになる。
    private struct CrossingEdge {
        var start: SIMD2<Double>
        var delta: SIMD2<Double>
        var length: Double
        var index: Int
        var startVertex: Int
        var endVertex: Int
        /// 端の座標を Float に丸めたことで、辺が直線から外れうる幅 (端の座標の大きさでの ulp の 4 つぶん)。
        var reach: Double

        /// 辺の上の `t` の所。端から ``vertexTolerance`` 以内なら近いほうの頂点、そうでなければ辺の中。
        func place(at t: Double) -> CrossingPlace {
            if t <= 0.5, t * length <= Path.vertexTolerance { return .vertex(startVertex) }
            if t > 0.5, (1 - t) * length <= Path.vertexTolerance { return .vertex(endVertex) }
            return .inside(edge: index)
        }
    }

    /// 辺の端で交わった同じ点とみなす隔たり。
    private static let vertexTolerance: Double = 1e-4

    private static func separation(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let difference = a - b
        return (difference.x * difference.x + difference.y * difference.y).squareRoot()
    }

    /// `start` から `delta` の辺の両端が、`line` の辺を延ばした直線から `within` 以内にあるか。
    private static func liesAlong(
        _ start: SIMD2<Double>, _ delta: SIMD2<Double>, line: CrossingEdge, within: Double
    ) -> Bool {
        let from = start - line.start
        let to = from + delta
        let limit = within * line.length
        return abs(line.delta.x * from.y - line.delta.y * from.x) <= limit
            && abs(line.delta.x * to.y - line.delta.y * to.x) <= limit
    }

    /// 交わりを求める辺を、サブパスを並べた順・辺の順に並べる。開いたサブパスは閉じる辺を持たない。数でない座標を端に
    /// 持つ辺と長さ 0 の辺は入れない (弧長にも数えない)。
    private static func crossingEdges(of subpaths: [Subpath]) -> [CrossingEdge] {
        var result: [CrossingEdge] = []
        var nextVertex = 0
        for subpath in subpaths {
            let points = subpath.points
            guard points.count >= 2 else {
                nextVertex += points.count
                continue
            }
            // 頂点の番号。同じ座標が続く点は同じ番号にする (長さ 0 の辺を挟んだ頂点で、同じ交わりを 2 度数えないように)
            var vertices: [Int] = []
            vertices.reserveCapacity(points.count)
            for index in points.indices {
                if index > 0, points[index] == points[index - 1] {
                    vertices.append(vertices[index - 1])
                } else {
                    vertices.append(nextVertex)
                    nextVertex += 1
                }
            }
            if subpath.isClosed, points.count > 1, points[points.count - 1] == points[0] {
                let last = vertices[points.count - 1]
                for index in vertices.indices where vertices[index] == last { vertices[index] = vertices[0] }
            }
            let edgeCount = subpath.isClosed ? points.count : points.count - 1
            result.reserveCapacity(result.count + edgeCount)
            for index in 0..<edgeCount {
                let next = index + 1 == points.count ? 0 : index + 1
                let from = points[index]
                let to = points[next]
                guard from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite, from != to else { continue }
                let start = SIMD2<Double>(Double(from.x), Double(from.y))
                let delta = SIMD2<Double>(Double(to.x), Double(to.y)) - start
                let extent = max(abs(from.x), abs(from.y), abs(to.x), abs(to.y))
                result.append(
                    CrossingEdge(
                        start: start, delta: delta, length: (delta.x * delta.x + delta.y * delta.y).squareRoot(),
                        index: result.count, startVertex: vertices[index], endVertex: vertices[next],
                        reach: 4 * Double(extent.ulp)))
            }
        }
        return result
    }

    /// `point` の回り数。``contains(_:)`` と ``clipped(to:)`` が共有する数え方。
    ///
    /// 点が 3 つに満たない部分道は数えない。点は Double のまま問う (``contains(_:)`` は Float の点を Double にして渡し、
    /// ``clipped(to:)`` は区間の中点を Float に丸めずに渡す)。
    static func winding(at point: SIMD2<Double>, in subpaths: [Subpath]) -> Int {
        var winding = 0
        for subpath in subpaths {
            let points = subpath.points
            guard points.count >= 3 else { continue }
            var previous = SIMD2<Double>(Double(points[points.count - 1].x), Double(points[points.count - 1].y))
            for item in points {
                let current = SIMD2<Double>(Double(item.x), Double(item.y))
                // 点から右へ伸ばした半直線が、辺を上向き・下向きに横切る数で回り数を数える
                // 差と積は Double で取る (Float では座標が 1e19 級で inf - inf になり、辺を数え落とす)
                if previous.y <= point.y {
                    if current.y > point.y, Self.side(previous, current, point) > 0 { winding += 1 }
                } else if current.y <= point.y, Self.side(previous, current, point) < 0 {
                    winding -= 1
                }
                previous = current
            }
        }
        return winding
    }

    private static func distance(_ from: SIMD2<Float>, _ to: SIMD2<Float>) -> Double {
        let dx = Double(to.x) - Double(from.x)
        let dy = Double(to.y) - Double(from.y)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// 辺 `a`→`b` の左にあれば正、右にあれば負。
    private static func side(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) -> Double {
        (b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)
    }
}
