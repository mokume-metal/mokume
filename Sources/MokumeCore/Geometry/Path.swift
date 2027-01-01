// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 線のパスを値として持ち歩き、長さを測り、パスの上の点を引き、内側かと、線にいちばん近い点と、別のパスとの交点を問う。
///
/// ``SketchPart/createPath(_:)`` の中で ``SketchPart/beginShape(_:)`` から ``SketchPart/endShape(_:)`` まで
/// 並べた頂点を記録して作る。**記録するのはパスの形だけ**で、色や線の太さなどの見た目は持たない。描くのは
/// ``SketchPart/shape(_:_:_:)-(Path,_,_)`` で、そのときの ``SketchPart/fill(_:)-(Color)`` と
/// ``SketchPart/stroke(_:)-(Color)`` に従う。値から作るなら ``init(_:)-(Circle)`` が円を、``init(_:)-([TextContour])`` が字の輪郭をパスにする。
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
/// **問いに答えるのはパス自身の座標で、描いたときの変換も視点も知らない。** 平行移動・回転・拡大だけで描いたなら、
/// 問う点を逆に変換すれば当たる。``SketchPart/rotateX(_:)`` のような奥行きのある変換や
/// ``SketchPart/camera(_:_:_:_:_:_:_:_:_:)`` の視点の下で描いたパスは、画面の座標とは食い違うので、マウスの座標を
/// そのまま渡すと見た目と違う答えが返る。見た目どおりに当てるには、描いたときと同じ変換の中で角を
/// ``SketchPart/screenX(_:_:)`` と ``SketchPart/screenY(_:_:)`` に通し、画面へ写した点でパスを作り直して問う。
///
/// 下は、奥へ倒した正方形に、画面の 2 点で問うたもの。上の点は見た目では外にあるのに、元のパス (`tile`) は `true` を
/// 返す。画面へ写したパス (`onScreen`) は `false` を返す。
///
/// @Row {
///   @Column(size: 3) {
///     ```swift
///     background(23, 26, 31)
///     let corners: [Vector2] = [[140, 90], [260, 90], [260, 210], [140, 210]]
///     let tile = createPath {
///         beginShape()
///         for corner in corners { vertex(corner.x, corner.y) }
///         endShape(.close)
///     }
///     var projected: [Vector2] = []
///     push {
///         translate(200, 150)
///         rotateX(1.1)  // 奥へ倒す
///         translate(-200, -150)
///         noStroke()
///         fill(89, 97, 115)
///         shape(tile)
///         // 描いたときと同じ変換の中で、角を画面へ写す
///         for corner in corners {
///             projected.append(
///                 Vector2(screenX(corner.x, corner.y), screenY(corner.x, corner.y)))
///         }
///     }
///     let onScreen = createPath {
///         beginShape()
///         for corner in projected { vertex(corner.x, corner.y) }
///         endShape(.close)
///     }
///     noStroke()
///     textSize(13)
///     for probe in [Vector2(200, 105), Vector2(200, 150)] {
///         fill(242, 115, 64)
///         circle(probe.x, probe.y, 10)
///         fill(235)
///         let answers = "tile: \(tile.contains(probe))  onScreen: \(onScreen.contains(probe))"
///         text(answers, probe.x + 12, probe.y + 4)
///     }
///     ```
///   }
///   @Column {
///     <!-- shot: 奥へ倒れて台形に見える灰色の正方形と、橙色の点が 2 つ。台形の上に外れた点には tile: true と onScreen: false、台形の中の点にはどちらも true と添えてある -->
///     ![奥へ倒れて台形に見える灰色の正方形と、橙色の点が 2 つ。台形の上に外れた点には tile: true と onScreen: false、台形の中の点にはどちらも true と添えてある](https://i.gyazo.com/00f7aa650102db8d76290d1ca75781e2.png)
///     <!-- /shot -->
///   }
/// }
///
/// **曲線を含むパスは、近似でしか画面へ写せない。** 刻んだ点は読めないので、``point(at:)`` に等間隔の `t` を渡して
/// 引いた点で作り直す (間隔より細かい形は落ち、角は丸まる)。``point(at:)`` は全部のサブパスを続けて辿るので、
/// 穴や離れた形を持つパスでは、1 つずつ別のパスにして写す。
///
/// 近似を避けるなら、パスはそのままにして、問う点のほうをパスの座標へ戻す。描いたときと同じ変換の中で、画面の点を
/// ``SketchPart/spacePosition(screenX:screenY:depth:)`` で手前 (`depth: 0`) と奥 (`depth: 1`) の 2 点に戻し、結んだ線が
/// パスを描いた平面 (z = 0) と交わる所を取る。
///
/// ```swift
/// let disc = Path(Circle(x: 200, y: 150, radius: 60))
/// push {
///     translate(200, 150)
///     rotateX(1.1)
///     translate(-200, -150)
///     let near = spacePosition(screenX: mouseX, screenY: mouseY, depth: 0)
///     let far = spacePosition(screenX: mouseX, screenY: mouseY, depth: 1)
///     let t = near.z / (near.z - far.z)
///     // 平面が視線と平行なときや、見えている奥行きの外で交わるときは、当たりとしない
///     if t >= 0 && t <= 1 {
///         let hit = near + (far - near) * t
///         fill(disc.contains(Vector2(hit.x, hit.y)) ? 255 : 120)
///     }
///     shape(disc)
/// }
/// ```
///
/// この点は ``nearestPoint(to:)`` にも渡せる。返る点も、そこまでの距離も、画面の画素ではなくパスの座標で測ったものになる。
///
/// **SwiftUI の `Path` と名前が重なる。** SwiftUI を import したファイルでは、`Path` だけでは曖昧になる。
/// そのファイルでは `mokume.Path` と書く。
///
/// **隔離の外に置く** ([ADR-0010] 決定 1 の改訂)。長さを測り、点を引き、内側かや最寄りの点・交点を問うのは、どこからでもできる。
///
/// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
// shot: 1 snippet=20a22e7e image=038fbdfae1c5125b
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
    ///
    /// **答えるのはパス自身の座標。** 奥行きのある変換や視点の下で描いたパスは、画面の座標とは食い違うので、マウスの座標を
    /// そのまま渡すと、見た目では外の点に `true` が返ることがある。見た目どおりに当てる方法は ``Path`` の説明にある。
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
    /// **答えるのはパス自身の座標。** 奥行きのある変換や視点の下で描いたパスは、画面の座標とは食い違う。マウスの座標を
    /// そのまま渡すと見た目と違う所が選ばれ、返った点に印を描いても、見た目の線から外れた所に出る。見た目どおりに当てる
    /// 方法は ``Path`` の説明にある。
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
    /// **Float の足し算・引き算で打ち消した座標では、`t` の小さいほうを返さないことがある。** 遠くで作った形を Float の
    /// 計算で原点の近くへ動かすと (``SketchPart/createPath(_:)`` の中の `translate()` も含む)、頂点は元の座標の刻みぶん外れたままで、
    /// 動かした後の座標の刻みよりずっと粗い。同じ距離のはずの点を等しいとみなせず、後の辺の点を返しうる。(1000, 1000) を
    /// 中心に作った半径 1 の正 64 角形を中心から問うと最初の辺の点を返すが、頂点から (1000, 1000) を引いて原点から問うと
    /// 6 番目の辺の点を返す。問う点のほうを引き算で作ったとき (マウスの座標から形の置き場を引くなど) も、
    /// 遠くに作った形をその中心のまわりに回したとき (`translate()`・`rotate()`・逆の `translate()` と重ね、途中で打ち消す) も
    /// 同じである。選ばれる点の距離の違いは、元の座標の刻みの 3 倍ほどまでに留まる (座標 1000 なら 2e-4)。
    ///
    /// 避けるには、引き算をせず、形を置いた場所のまま問う (マウスの座標もそのまま渡す)。原点の近くで問うなら、頂点も問う
    /// 点も、Float に丸める前の値から Double で求めて 1 度だけ丸める。**いちど Float に丸めた座標は、引き算だけを Double に
    /// しても外れたまま**である。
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
    /// **答えるのはパス自身の座標。** 奥行きのある変換や視点の下で描いたパスは、画面の座標とは食い違う。2 本を同じ変換と
    /// 視点で描いたなら、交点は正しく求まる (返った点も同じ変換の中で描けば、見た目の交わりに重なる)。別々の変換で
    /// 描いた 2 本では、画面で交わって見える所と返る交点が一致しない。画面での交わりは、2 本とも画面へ写してから問う
    /// (写し方は ``Path`` の説明にある)。
    ///
    /// 返す点は `self` の弧長の順 (``point(at:)`` の `t` の小さい順) に並ぶ。辿るのは ``length`` と同じ辺で、
    /// **開いたサブパスは閉じる辺を数えない** (``contains(_:)`` のように閉じた形とはみなさない)。`self` 自身の交差は
    /// 数えず、`other` との交点だけを返す。点が 1 つだけのサブパスと長さ 0 の辺は、線を持たないので数えない
    /// (``nearestPoint(to:)`` は点 1 つのサブパスもその点として数える)。
    ///
    /// - **曲線は刻んだ折れ線どうしで交わりを求める。** 交点は折れ線の上の点で、元の曲線からは刻みの隔たりぶんずれうる。
    ///   接する所 (かすめるだけの所) は、刻み方次第で 0・1・2 点のどれにもなる
    /// - 交わる所が辺の端 (頂点) にあると、その頂点を共有する隣り合う辺が同じ交わりを 2 度以上数える。そのときだけ、
    ///   隔たりが軸ごとに丸めの幅に収まる点を 1 つに畳む。幅は、交わる 2 本の辺の端の座標を軸ごとに Float の刻み (ulp)
    ///   ずつずらしたときに交点が動きうる量の 2 倍で、浅い角度で交わるほど広い。辺の端を相手の辺へ下ろして拾った角
    ///   (下に書く) では、下ろした点が刻みぶんずれたときに相手の辺に沿って動きうる量の 2 倍も幅に含める。同じ所を 2 度
    ///   通る線の交わりや、頂点の近くでも丸めの幅より離れた別々の交わりは畳まない
    /// - **同じ直線の上で重なる辺どうしは、交点を返さない** (重なりは点にならない)。座標を Float に丸めて直線から
    ///   わずかに外れた辺も、同じ直線の上とみなす。みなす幅は、その 2 本の辺の端の座標の刻みから軸ごとに取るので、
    ///   長い辺や大きな座標の軸があっても、それと交わる短い辺は飛ばさない。向きが 45° より隔たる辺は同じ直線とみなさない。
    ///   重なりの端で別の向きの辺と交わる所 (角) は返す (丸めで角の頂点が相手の辺の外側へわずかに外れても、その頂点を
    ///   相手の辺へ下ろした所で交わる) ので、同じパスどうしでは角が並び (正方形どうしなら 4 隅)、辺を 1 本共有する
    ///   2 つの四角では共有する辺の両端が返る
    /// - **Float の足し算で打ち消した座標では、重なりの端の角を落とすことがある。** 置き場と形の中の座標を Float で
    ///   足して 0 の近くへ来た座標 (遠くで作った形を Float の和で原点の近くへ動かした頂点など) は、足した値の刻みぶん
    ///   外れる。座標自身の刻みよりずっと粗いので、重なる辺を同じ直線とみなせず、角が抜ける (辺を 1 本共有する 2 つの
    ///   四角で共有する辺の端が抜ける、半分ずらして重ねた 2 つの四角で角が 3 つになる)。座標 ±300 に置いた一辺 1〜100 の
    ///   四角を回し、置き場を Float で足すと、半分ずらした四角で 1 万通りに 7 通りほど、辺を共有する四角で 1 万通りに
    ///   1 通りに満たない。遠くで作って動かした形ほど多い。避けるには、頂点の座標を Double で求めてから 1 度だけ Float
    ///   に丸める
    /// - **座標の刻みに比べてごく薄い形が重なる所では、角を落とすことも、余分な点を返すこともある。** 薄さは、平行四辺形なら一辺 × sin(隣の辺との
    ///   角度) で、これが座標の刻みの 12 倍ほどを下回ると起きうる。小さい形ほど、角が浅い形ほど、座標が大きいほど多い。
    ///   隣り合う辺の向きが 0.6〜1.1° しか違わない平行四辺形を一辺 0.01〜0.1 に作り、座標 ±300 (刻み 3e-5) に置いて半分
    ///   ずらして重ねると、隔たりが 1.1° の形で 100 通りに 2 通りほど、0.6° の形で 100 通りに 14 通りほど、4 つの角の
    ///   どれかが抜ける。同じ形どうしをぴったり重ねても抜けることがある。上の打ち消しとは違い、頂点を Double で求めて
    ///   1 度だけ丸めても減らない。余分な点は、ごく小さく細かく刻んだ形で出る (半径 0.003〜0.01 の円どうしを座標 ±300 で
    ///   交わらせると、100 通りに 1 通りほど、2 点のはずが 4 点になる)。避けるには、形を大きく作るか
    ///   原点の近くに作って、薄さを刻みの 20 倍より大きくする (座標 ±300 なら 6e-4 で、0.6° の形なら一辺 0.06、
    ///   0.1° の形なら一辺 0.35)
    ///
    /// 塗りの形どうしが重なる所を形として得るのは ``intersection(_:)`` で、こちらは線どうしが交わる点を返す。
    ///
    /// どちらかが空のパスなら空の配列を返す。数でない座標を端に持つ辺は数えない (弧長の順にも数えない)。
    ///
    /// 1 回の問いは、外接する矩形が重なるサブパスの組ごとに、辺の数の積に比例する。矩形が離れたサブパスの組は調べない
    /// ので、離れた 2 つのパスや、一部だけ重なる字の輪郭どうしは、その分だけ速い。
    // shot: 撮れない 値を返すだけで、描く結果が無い
    public func intersections(with other: Path) -> [Vector2] {
        let theirs = Self.crossingEdges(of: other.subpaths)
        guard !theirs.edges.isEmpty else { return [] }
        let mine = Self.crossingEdges(of: subpaths)
        return Self.crossings(of: mine.edges, with: theirs.edges, among: Self.nearbyRanges(mine, theirs))
    }

    /// 調べる辺の範囲の組。`mine` の範囲ごとに、矩形の離れていない `theirs` の範囲を並びの順に持つ (相手が無い範囲は
    /// 入れない)。
    static func nearbyRanges(_ mine: CrossingEdges, _ theirs: CrossingEdges) -> [(mine: Range<Int>, theirs: [Range<Int>])] {
        guard !mine.bounds.isApart(from: theirs.bounds) else { return [] }
        var ranges: [(mine: Range<Int>, theirs: [Range<Int>])] = []
        for part in mine.parts where !part.bounds.isApart(from: theirs.bounds) {
            let near = theirs.parts.compactMap { part.bounds.isApart(from: $0.bounds) ? nil : $0.edges }
            if !near.isEmpty { ranges.append((part.edges, near)) }
        }
        return ranges
    }

    /// 辺の並び `mine` と `theirs` の交点。`ranges` の組だけを調べる (``nearbyRanges(_:_:)``)。
    static func crossings(
        of mine: [CrossingEdge], with theirs: [CrossingEdge], among ranges: [(mine: Range<Int>, theirs: [Range<Int>])]
    ) -> [Vector2] {
        guard !ranges.isEmpty else { return [] }
        // 辺の組を回す繰り返しでは、交わった組の番号と位置だけを集める (幅と鍵はその後で求める。繰り返しの中で
        // 求めると、交わらない組ごとの仕事まで重くなる)
        var meetings: [(mine: Int, their: Int, meeting: Meeting, arc: Double)] = []
        meetings.reserveCapacity(16)
        // 弧長は、調べない辺の長さも足して数える (丸めが変わると、ごく近い交点の並びが入れ替わりうる)
        var walked: Double = 0
        var next = 0
        for (mineIndex, edge) in mine.enumerated() {
            defer { walked += edge.length }
            while next < ranges.count, ranges[next].mine.upperBound <= mineIndex { next += 1 }
            guard next < ranges.count, ranges[next].mine.contains(mineIndex) else { continue }
            for theirRange in ranges[next].theirs {
                for theirIndex in theirRange {
                    guard let meeting = Self.meeting(edge, theirs[theirIndex], mine: mine, theirs: theirs) else { continue }
                    meetings.append((mineIndex, theirIndex, meeting, walked + meeting.t * edge.length))
                }
            }
        }
        var found: [Crossing] = []
        found.reserveCapacity(meetings.count)
        for meeting in meetings {
            let (edge, their) = (mine[meeting.mine], theirs[meeting.their])
            let (t, u) = (meeting.meeting.t, meeting.meeting.u)
            let width = pointwiseMax(
                Self.sameCrossingWidth(edge, at: t, their, at: u), Self.sameCrossingSpacings * meeting.meeting.slide)
            found.append(
                Crossing(
                    arc: meeting.arc, order: found.count, point: edge.start + edge.delta * t,
                    widthX: width.x, widthY: width.y,
                    keys: CrossingKey.all(
                        mine: edge.ends(at: t, within: width), of: edge, theirs: their.ends(at: u, within: width), of: their)))
        }
        found.sort { $0.arc != $1.arc ? $0.arc < $1.arc : $0.order < $1.order }
        // 同じ頂点 (と相手の同じ頂点か辺) で数えた交わりは、隣り合う辺から数えた同じ交わり。弧長の順で先のものを残す
        var kept: [Crossing] = []
        // 2 つの交点は、隔たりが軸ごとに両方の幅の和に収まれば同じ点
        var firstAt: [CrossingKey: Crossing] = [:]
        for crossing in found {
            let counted = crossing.keys.contains { key in
                firstAt[key].map { $0.isSame(as: crossing) } ?? false
            }
            if counted { continue }
            for key in crossing.keys where firstAt[key] == nil { firstAt[key] = crossing }
            kept.append(crossing)
        }
        return kept.map { Vector2(Float($0.point.x), Float($0.point.y)) }
    }

    /// 2 本の辺が交わる所 (``Meeting``)。交わらないか、同じ直線の上にあるなら `nil`。`mine`・`theirs` は、端で隣り合う辺を
    /// 引くための、それぞれの側の辺の並び。
    private static func meeting(
        _ edge: CrossingEdge, _ their: CrossingEdge, mine: [CrossingEdge], theirs: [CrossingEdge]
    ) -> Meeting? {
        // edge.start + edge.delta × t = their.start + their.delta × u を解く
        let denominator = edge.delta.x * their.delta.y - edge.delta.y * their.delta.x
        guard denominator != 0 else { return nil }
        let gap = their.start - edge.start
        let t = (gap.x * their.delta.y - gap.y * their.delta.x) / denominator
        let u = (gap.x * edge.delta.y - gap.y * edge.delta.x) / denominator
        // 端を含む
        if t >= 0, t <= 1, u >= 0, u <= 1 { return onSameLine(edge, their) ? nil : Meeting(t: t, u: u, slide: .zero) }
        // 重なりの端の角は、重なる辺を飛ばすので、続く辺の端でしか見つからない。丸めでその端の t や u がわずかに外れても、
        // 端の点が相手の辺に丸めの幅で乗り、端で隣り合う辺が相手と同じ直線の上にある (飛ばした辺) なら、その端で交わる。
        // 隣り合う辺が重ならないなら、丸めで外れた交わりはその辺が数える
        // 端の点の相手の直線からの隔たり (外れ × |分母| / 相手の長さ) が丸めの幅に届かない組 (ほとんどの組) は、幅を
        // 求める前に除く。辺の上へ下りる点の幅は、相手の両端と点の刻みの最大の和の 2 倍を越えない
        let reach = crossingReach(edge.coarseSpacing, their.coarseSpacing)
        if t < 0 || t > 1 {
            let atStart = t < 0
            if (atStart ? -t : t - 1) * abs(denominator) <= reach * their.length,
                let neighbour = atStart ? edge.previous : edge.next,
                let along = snap(
                    atStart ? edge.start : edge.end, spacing: atStart ? edge.startSpacing : edge.endSpacing,
                    onto: their, besides: mine[neighbour], of: edge)
            {
                return Meeting(
                    t: atStart ? 0 : 1, u: along, slide: their.slide(of: atStart ? edge.startSpacing : edge.endSpacing))
            }
            // u も外れていれば、角は相手の側の端で拾えることがある (どちらの側の端で拾えるかは、問う向きで入れ替わる)
            guard u < 0 || u > 1 else { return nil }
        }
        let atStart = u < 0
        guard (atStart ? -u : u - 1) * abs(denominator) <= reach * edge.length,
            let neighbour = atStart ? their.previous : their.next,
            let along = snap(
                atStart ? their.start : their.end, spacing: atStart ? their.startSpacing : their.endSpacing,
                onto: edge, besides: theirs[neighbour], of: their)
        else { return nil }
        return Meeting(
            t: along, u: atStart ? 0 : 1, slide: edge.slide(of: atStart ? their.startSpacing : their.endSpacing))
    }

    /// 2 本の辺が交わる所。`t` は `mine` の辺、`u` は `their` の辺の上の位置 (どちらも 0…1)。`slide` は、辺の端を相手の
    /// 辺へ下ろして拾った角で、下ろした点が丸めで動いたときに足が相手の辺に沿って動きうる量 (軸ごと)。直線どうしの
    /// 交わりでは 0。
    private struct Meeting {
        var t: Double
        var u: Double
        var slide: SIMD2<Double>
    }

    /// 辺 `owner` の端の点 `point` が `line` の辺に丸めの幅で乗り、`point` で隣り合う辺 `neighbour` が `line` と同じ直線の
    /// 上にあれば (`owner` 自身は同じ直線の上にない)、`line` の上の位置。
    private static func snap(
        _ point: SIMD2<Double>, spacing: SIMD2<Double>, onto line: CrossingEdge, besides neighbour: CrossingEdge,
        of owner: CrossingEdge
    ) -> Double? {
        guard let along = line.foot(of: point), line.carries(point, spacing: spacing),
            onSameLine(neighbour, line), !onSameLine(owner, line)
        else { return nil }
        return along
    }

    /// 2 本の辺が同じ直線の上にあるか: 向きの隔たりが 45° 以内で、短いほうの辺の両端が長いほうの辺の直線に丸めの幅で
    /// 乗っている。向きを見るのは、丸めの幅ほどの長さしかない辺 (直線を横切る短い縦の辺など) を、両端が幅に収まるだけで
    /// 同じ直線とみなさないため。
    private static func onSameLine(_ a: CrossingEdge, _ b: CrossingEdge) -> Bool {
        let cross = a.delta.x * b.delta.y - a.delta.y * b.delta.x
        guard abs(cross) <= abs(a.delta.x * b.delta.x + a.delta.y * b.delta.y) else { return false }
        let (short, long) = a.length <= b.length ? (a, b) : (b, a)
        return long.carries(short.start, spacing: short.startSpacing) && long.carries(short.end, spacing: short.endSpacing)
    }

    /// ``intersections(with:)`` の交点 1 つ。`arc` は `self` の弧長、`order` は見つけた順 (弧長が同じときの並び)。
    /// `widthX`・`widthY` は同じ点とみなす軸ごとの幅 (``sameCrossingWidth(_:at:_:at:)``)。
    private struct Crossing {
        var arc: Double
        var order: Int
        var point: SIMD2<Double>
        var widthX: Double
        var widthY: Double
        var keys: [CrossingKey]

        /// 隔たりが軸ごとに両方の幅の和に収まるか。
        func isSame(as other: Crossing) -> Bool {
            abs(point.x - other.point.x) <= widthX + other.widthX && abs(point.y - other.point.y) <= widthY + other.widthY
        }
    }

    /// 交点がどこで交わったか。両方の側について、頂点の番号か、辺の中の番号を持つ。隣り合う辺が同じ頂点で同じ交わりを
    /// 数えると、同じ鍵を持つ。
    private struct CrossingKey: Hashable {
        var mine: CrossingPlace
        var theirs: CrossingPlace

        /// 両方の側の候補の組。`mine`・`theirs` は辺 `edge`・`their` の、交点と同じ所とみなす端 (``CrossingEdge/ends(at:within:)``)
        /// で、無い側は辺の中とする。どちらの側も辺の中なら空 (同じ組の辺は 1 度しか交わらない)。
        static func all(
            mine: [CrossingPlace], of edge: CrossingEdge, theirs: [CrossingPlace], of their: CrossingEdge
        ) -> [CrossingKey] {
            if mine.isEmpty, theirs.isEmpty { return [] }
            let mine = mine.isEmpty ? [.inside(edge: edge.index)] : mine
            let theirs = theirs.isEmpty ? [.inside(edge: their.index)] : theirs
            return mine.flatMap { place in theirs.map { CrossingKey(mine: place, theirs: $0) } }
        }
    }

    enum CrossingPlace: Hashable {
        case vertex(Int)
        case inside(edge: Int)
    }

    /// 交わりを求める辺の並びと、サブパスごとの範囲。
    struct CrossingEdges {
        var edges: [CrossingEdge] = []
        /// サブパスごとの辺の範囲 (辺を持たないサブパスは入れない) と、その外接矩形。
        var parts: [(edges: Range<Int>, bounds: CrossingBounds)] = []
        /// 全部の辺の外接矩形。
        var bounds = CrossingBounds()
    }

    /// 辺の集まりの外接矩形。
    struct CrossingBounds {
        var low = SIMD2<Double>(repeating: .infinity)
        var high = SIMD2<Double>(repeating: -.infinity)
        /// 辺の端の座標の、Float の刻み (ulp) の最大。
        var coarseSpacing: Double = 0

        mutating func include(_ edge: CrossingEdge) {
            low = pointwiseMin(low, pointwiseMin(edge.start, edge.end))
            high = pointwiseMax(high, pointwiseMax(edge.start, edge.end))
            coarseSpacing = max(coarseSpacing, edge.coarseSpacing)
        }

        mutating func include(_ other: CrossingBounds) {
            low = pointwiseMin(low, other.low)
            high = pointwiseMax(high, other.high)
            coarseSpacing = max(coarseSpacing, other.coarseSpacing)
        }

        /// 2 つの集まりの辺が、どの組でも ``Path/meeting(_:_:mine:theirs:)`` で交わらないと言えるほど離れているか。
        /// 端の点を相手の辺へ下ろして拾う角は、点と辺の隔たりが刻みの最大の和の √2 倍まで離れうるので、その 2 倍までを
        /// 離れていないとみなす。
        func isApart(from other: CrossingBounds) -> Bool {
            let margin = Path.crossingReach(coarseSpacing, other.coarseSpacing)
            return low.x - other.high.x > margin || other.low.x - high.x > margin || low.y - other.high.y > margin
                || other.low.y - high.y > margin
        }
    }

    /// 交わりうる 2 本の辺 (両端の刻みの最大が `a` と `b`) の隔たりの上限。
    private static func crossingReach(_ a: Double, _ b: Double) -> Double { 2 * (a + b) }

    /// 交わりを求める辺 1 本。頂点の番号は、同じ座標が続く点と、閉じたサブパスの閉じる辺の終点 (始点へ戻る) で同じになる。
    struct CrossingEdge {
        var start: SIMD2<Double>
        var end: SIMD2<Double>
        var delta: SIMD2<Double>
        var length: Double
        var index: Int
        var startVertex: Int
        var endVertex: Int
        /// 両端の座標の、軸ごとの Float の刻み (ulp)。
        var startSpacing: SIMD2<Double>
        var endSpacing: SIMD2<Double>
        /// 両端の刻みの最大。
        var coarseSpacing: Double
        /// 始点・終点で隣り合う辺 (同じ並びの中の番号)。端が同じ頂点の辺がなければ `nil`。
        var previous: Int? = nil
        var next: Int? = nil

        /// 辺の上の `t` の所からの隔たりが、軸ごとに `width` 以内の端の頂点 (辺が短ければ両端とも)。無ければ空。
        func ends(at t: Double, within width: SIMD2<Double>) -> [CrossingPlace] {
            var places: [CrossingPlace] = []
            if abs(delta.x * t) <= width.x, abs(delta.y * t) <= width.y { places.append(.vertex(startVertex)) }
            if abs(delta.x * (1 - t)) <= width.x, abs(delta.y * (1 - t)) <= width.y, endVertex != startVertex {
                places.append(.vertex(endVertex))
            }
            return places
        }

        /// `point` (座標の軸ごとの刻み `spacing`) が、この辺を延ばした直線に丸めの幅で乗っているか。幅は、両端と `point` の
        /// 座標がそれぞれ軸ごとに Float の刻み 1 つぶんずれたときに、直線からの隔たりが動きうる量で、直線の向きに効く軸の
        /// 成分だけを取る。延ばした先では、端のずれが辺の長さとの比で広がる。刻み 1 つぶん (1 度丸めた半分の 2 倍) に
        /// するのは、Float どうしを足した座標のように 2 度丸まった点も収めるため。
        func carries(_ point: SIMD2<Double>, spacing: SIMD2<Double>) -> Bool {
            let relative = point - start
            let along = (relative.x * delta.x + relative.y * delta.y) / (length * length)
            let across = abs(delta.x * relative.y - delta.y * relative.x) / length
            let shift = abs(1 - along) * startSpacing + abs(along) * endSpacing + spacing
            // 直線から離れる向きの成分: x のずれは向きの y 成分の割合で、y のずれは x 成分の割合で効く
            return across <= (abs(delta.y) * shift.x + abs(delta.x) * shift.y) / length
        }

        /// 両端の座標が軸ごとに Float の刻み 1 つぶんずれたときに、辺の上の `t` の所で直線が向きと直交に動きうる量。
        func offset(at t: Double) -> Double {
            let shiftX = abs(1 - t) * startSpacing.x + abs(t) * endSpacing.x
            let shiftY = abs(1 - t) * startSpacing.y + abs(t) * endSpacing.y
            return (abs(delta.y) * shiftX + abs(delta.x) * shiftY) / length
        }

        /// 点が軸ごとに `spacing` ずれたときに、この辺の上へ下ろした足が辺に沿って動きうる量 (軸ごと)。
        func slide(of spacing: SIMD2<Double>) -> SIMD2<Double> {
            let along = (abs(delta.x) * spacing.x + abs(delta.y) * spacing.y) / length
            return along * SIMD2(abs(delta.x), abs(delta.y)) / length
        }

        /// `point` を辺の上へ下ろした位置 (始点 0・終点 1)。辺の外へ下りるなら `nil`。
        func foot(of point: SIMD2<Double>) -> Double? {
            let relative = point - start
            let along = (relative.x * delta.x + relative.y * delta.y) / (length * length)
            return along >= 0 && along <= 1 ? along : nil
        }
    }

    /// 交わる 2 本の辺 (`edge` の `t` と `their` の `u` の所) の交点を、頂点で交わった同じ点とみなす軸ごとの幅。2 本の辺の
    /// 端の座標が軸ごとに Float の刻み 1 つぶんずれたときに交点が動きうる量の ``sameCrossingSpacings`` 倍。隣り合う辺が
    /// 同じ頂点の交わりを求めると、頂点が丸めで相手の辺からずれたぶん、それぞれの辺の上で求めた点が、この量ほど隔たる
    /// (浅い角度で交わるほど広がる)。端が 0 にあると刻みが計算の丸めより細かくなるので、2 本の辺の座標の大きさに
    /// ``roundoffRatio`` を掛けた幅を下限にする。
    private static func sameCrossingWidth(
        _ edge: CrossingEdge, at t: Double, _ their: CrossingEdge, at u: Double
    ) -> SIMD2<Double> {
        // 向きの単位ベクトルどうしの外積 (交わる角の sin)
        let sine = abs(edge.delta.x * their.delta.y - edge.delta.y * their.delta.x) / (edge.length * their.length)
        // 一方の直線が向きと直交に動くと、交点は他方の直線に沿って (動いた量 / sin) 動く
        let mineShift = edge.offset(at: t) / (their.length * sine)
        let theirShift = their.offset(at: u) / (edge.length * sine)
        let movedX = mineShift * abs(their.delta.x) + theirShift * abs(edge.delta.x)
        let movedY = mineShift * abs(their.delta.y) + theirShift * abs(edge.delta.y)
        let magnitude = max(
            abs(edge.start.x), abs(edge.start.y), abs(edge.end.x), abs(edge.end.y),
            abs(their.start.x), abs(their.start.y), abs(their.end.x), abs(their.end.y))
        let floor = magnitude * roundoffRatio
        return SIMD2(sameCrossingSpacings * max(movedX, floor), sameCrossingSpacings * max(movedY, floor))
    }

    /// 同じ交わりとみなす幅の、辺の端の座標が刻み 1 つぶんずれたときに交点が動きうる量に対する倍率。Float どうしを
    /// 足した座標のように 2 度丸まった頂点も収める。
    private static let sameCrossingSpacings: Double = 2

    /// 交点を Double で求める計算の丸めの、座標の大きさに対する比の上限。Double の刻み (2^-52) に、浅い角度で交わる
    /// 辺の悪条件のための余裕 2^12 を掛ける。Float の刻み (2^-23) よりずっと小さく、0 から離れた点の幅には効かない。
    private static let roundoffRatio: Double = 0x1p-40

    /// 交わりを求める辺を、サブパスを並べた順・辺の順に並べる。開いたサブパスは閉じる辺を持たない。数でない座標を端に
    /// 持つ辺と長さ 0 の辺は入れない (弧長にも数えない)。
    static func crossingEdges(of subpaths: [Subpath]) -> CrossingEdges {
        var all = CrossingEdges()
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
            let first = result.count
            var bounds = CrossingBounds()
            // 端で隣り合う辺を繋ぐ (飛ばした辺を挟むと頂点の番号が違うので繋がない)
            defer {
                for index in first..<result.count {
                    let following = index + 1 < result.count ? index + 1 : (subpath.isClosed ? first : nil)
                    if let following, following != index, result[index].endVertex == result[following].startVertex {
                        result[index].next = following
                        result[following].previous = index
                    }
                }
            }
            for index in 0..<edgeCount {
                let next = index + 1 == points.count ? 0 : index + 1
                let from = points[index]
                let to = points[next]
                guard from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite, from != to else { continue }
                let start = SIMD2<Double>(Double(from.x), Double(from.y))
                let end = SIMD2<Double>(Double(to.x), Double(to.y))
                let delta = end - start
                let startSpacing = SIMD2(Double(abs(from.x).ulp), Double(abs(from.y).ulp))
                let endSpacing = SIMD2(Double(abs(to.x).ulp), Double(abs(to.y).ulp))
                result.append(
                    CrossingEdge(
                        start: start, end: end, delta: delta,
                        length: (delta.x * delta.x + delta.y * delta.y).squareRoot(),
                        index: result.count, startVertex: vertices[index], endVertex: vertices[next],
                        startSpacing: startSpacing, endSpacing: endSpacing,
                        coarseSpacing: max(startSpacing.max(), endSpacing.max())))
                bounds.include(result[result.count - 1])
            }
            if first < result.count {
                all.parts.append((first..<result.count, bounds))
                all.bounds.include(bounds)
            }
        }
        all.edges = result
        return all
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
