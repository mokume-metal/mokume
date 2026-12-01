// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

/// 周の点列を三角形へ分ける。
///
/// 図形の塗りは「周の最初の点から扇状に分ける」形で出しているが、これは**凸な形でしか
/// 正しくない** — 凹んだ形では扇が形の外へはみ出す。矩形や三角形や扇は凸なので扇のままで
/// よく、**凹みうる経路 (利用者が頂点を並べた形) だけがここを通る**。
///
/// `quad` も利用者が 4 点を並べるので凸とは限らないが、ここは通らない。4 点で閉じた割り方
/// (凹んだ点からの扇・交差した辺の砂時計) を自分で持つ (`Canvas.quadTriangles`・[#1534])。
/// 耳切りは自己交差した周を砂時計に割れない。`beginShape(.quads)` の四角も同じ判定
/// (`Canvas.quadShape`) で割り、凸と凹みはここを通らない — 耳切りは周の向きで対角線が変わる
/// うえ、四角の数だけ配列を作ることになる ([#1551])。
///
/// 耳を切る方式を使う。頂点が 3 つになるまで「切り落としてよい角」を探して外していく。
/// **費用が頂点の数の二乗にならないよう、3 つの手間を省く** ([#1595]):
///
/// - **切ったら頭へ戻らない。** 切り口の次の角を飛ばした所から探し続け (earcut と同じ)、
///   1 周まわって 1 つも切れなければ止める。頭から探し直すと、周の前のほうの切れない角を
///   切るたびに見直すことになる。次の角を飛ばすのは、同じ点から扇状に細い三角形を並べない
///   ためである
/// - **探すのは凸な角だけ。** 凹んだ角は耳にならないので、凸な角だけを周の順につないで
///   たどる。凹んだ入り江を埋めるときは 1 周に 1 つずつしか切れないので、凹んだ角まで
///   たどると 1 つ切るたびに周の全部を舐め直す
/// - **耳の判定で、凸でない角の点だけを比べる。** しかも位置の索引から、三角形に掛かりうる
///   所だけを引く。それで足りる理由は `isEar` が、索引の形は ``ConcaveCorners`` が持つ
///
/// どの耳をどの順に切るかは割り方として絵に出うる (頂点ごとの色・光・読み取り位置) が、
/// 割り方は公開の説明で約束していない。不透明の一様な塗りは、割り方に依らず同じ画素を覆う。
///
/// **座標の大きさは、原点から 1e5 までを保証する** ([#2725])。穴の向きと位置を読み違えず、
/// 穴を抜いた塗りは、形を平行移動しても同じ領域を覆う (`CoordinateMagnitudeHolesTests` の
/// 1133 場面で確かめた)。向きは面積の符号で決めるので、面積は最初の点からの差で足す
/// (``signedArea(_:)``)。交わった周を組み直すときの許容は、座標の大きさに比例させてある
/// (`nonzeroSplit`) ので、細い形や交わった形では、平行移動で点の束ね方が変わりうる。**1e6 は保証の外**で、`Float` の刻みが 0.06 になり、辺と点の位置関係が
/// 丸めで入れ替わりうる。辺ごとの外積は差を取ってから掛けるので、座標の大きさに
/// 左右されにくい。
///
/// [#2725]: https://github.com/mokume-metal/mokume/issues/2725
/// **字形の輪郭が普通に持つ 3 つの形を、正しい入力として扱う** ([#1148]・[#1211])。
/// どれも利用者が作った不正な形ではなく、`textOutline` で取った字をそのまま塗ると必ず現れる:
///
/// - **辺の上に別の点が載る** — T の横棒の下辺に、縦棒の角が載る
/// - **同じ位置の点が続く** — 曲線で閉じる周は、最後の点が最初の点と重なる
/// - **周が同じ点を 2 度通る** — 穴を畳んだ橋の継ぎ目や、腕と脚が 1 点で幹に触れる k
///
/// [#1148]: https://github.com/mokume-metal/mokume/issues/1148
/// [#1211]: https://github.com/mokume-metal/mokume/issues/1211
/// [#1534]: https://github.com/mokume-metal/mokume/issues/1534
/// [#1551]: https://github.com/mokume-metal/mokume/issues/1551
/// [#1595]: https://github.com/mokume-metal/mokume/issues/1595
nonisolated enum Triangulation {
    /// 単純な多角形を三角形へ分ける。返すのは点の番号の 3 つ組。
    ///
    /// **自己交差した周は、ここへ来る前に分ける** (``splitForNonzero(rings:points:evenOdd:)``・
    /// [#1538])。頂点を並べた形の塗りは、周が交わるとそこで回り数が 0 でない所を囲む周へ
    /// 組み直してから、ここへ通す。
    ///
    /// それでも、自己交差した周を渡されたときに落ちず、無限に回らないことは約束として残す。
    /// 切れるところまで切って返す — 利用者が描いた形を拒むより、何かを描く。
    ///
    /// [#1538]: https://github.com/mokume-metal/mokume/issues/1538
    static func triangulate(_ points: [SIMD2<Float>]) -> [(Int, Int, Int)] {
        var comparisons = 0
        return triangulate(points, comparisons: &comparisons)
    }

    /// 単純な多角形を三角形へ分け、耳の判定で点を三角形と比べた回数を `comparisons` へ積む。
    ///
    /// 回数は**費用が二乗に戻っていないことを数で確かめる**ためにある (``Canvas`` の
    /// `pointScansInLastFrame`)。凸な形では 0 になる。
    ///
    /// `slack` は耳を塞ぐ点を数える許容 (距離)。**既定の 0 から変えるのは、交わった周を
    /// 組み直した周だけである** (``splitForNonzero(rings:points:evenOdd:)``・[#1538])。組み直した周は、
    /// 元の 1 本の辺の上に交点を幾つも並べる。数の上ではその辺の上に載る凹んだ角が、丸めで
    /// 辺のわずかに外へ出ると、その辺を 1 辺に持つ三角形を耳と取り違え、形の外まで塗る。
    /// 渡された形そのものには許容を持たせない (下の ``isInside(_:_:_:_:)`` の注記)。
    ///
    /// **耳切りが切り終えられなかったときは、もう一方の許容で切り直す** ([#2997])。`slack` が 0 の形は
    /// 許容つきで、`slack` のある形 (組み直した周) は許容なしで。どちらも通常の形は 1 回で済む。
    ///
    /// [#2997]: https://github.com/mokume-metal/mokume/issues/2997
    static func triangulate(
        _ points: [SIMD2<Float>], comparisons: inout Int, slack: Float = 0
    ) -> [(Int, Int, Int)] {
        triangulateChecked(points, comparisons: &comparisons, slack: slack).triangles
    }

    /// ``triangulate(_:comparisons:slack:)`` に、**耳を切り終えられたか**を添えて返す。切り直しても
    /// 終えられなかったときは `false` (返す三角形は最初の結果)。橋の遮りを丸めの幅で見直すかの
    /// 判断に使う (``foldHoles(outer:holes:points:comparisons:)``)。
    static func triangulateChecked(
        _ points: [SIMD2<Float>], comparisons: inout Int, slack: Float = 0
    ) -> (triangles: [(Int, Int, Int)], isComplete: Bool) {
        guard points.count >= 3 else { return ([], true) }
        if points.count == 3 { return ([(0, 1, 2)], true) }

        // 回る向きを揃える。以降の凸判定はこの向きを前提にする
        var order = Array(points.indices)
        if signedArea(points) < 0 { order.reverse() }
        // 最初は、渡された許容で切る。**切り終えられなかった形は、もう一方の許容で切り直す** ([#2997])。
        // 許容を持たずに切ると、回した・傾けた座標では、耳の辺の上に載るはずの点が丸めでわずかに外へ出て、
        // その辺を持つ三角形を耳と取り違える。取り違えた耳は周を自分に重ね、最後に裏返った三角形が残る
        // (または耳が見つからず止まる)。許容を持って切ると逆に、許容の中まで近い別の角が耳を塞いで止まる
        // (組み直した周は、点を束ねた許容で切るので、束ねきれない近さの角があると止まる)。
        // どちらも通常の形は 1 回で済み、払うのは切り終えられなかった形だけである。
        // 切り直しても終えられなければ、最初の結果を返す (これまでと同じ)。
        let first =
            slack > 0
            ? cut(order: order, points: points, comparisons: &comparisons, margin: Tolerant(slack: slack))
            : cut(order: order, points: points, comparisons: &comparisons, margin: Exact())
        if first.isComplete { return (first.triangles, true) }
        var retried = 0
        let retry: Cut
        if slack > 0 {
            retry = cut(order: order, points: points, comparisons: &retried, margin: Exact())
        } else {
            guard let retrySlack = Self.mergeTolerance(of: points) else { return (first.triangles, false) }
            retry = cut(
                order: order, points: points, comparisons: &retried, margin: Tolerant(slack: retrySlack))
        }
        comparisons += retried
        return retry.isComplete ? (retry.triangles, true) : (first.triangles, false)
    }

    /// 座標の丸めで生じるずれの、座標の大きさに対する比 (2^-23・`Float` の刻みの 1〜2 個ぶん)。
    ///
    /// 回した・傾けた・計算で求めた座標は、厳密には一致するはずの点が、丸めでこの幅だけずれる
    /// ([#2997])。**触れ方を組み直しへ送る判定は、このずれだけを拾う** — 形の大きさから出した幅
    /// (``TouchScale/tolerance``) で見ると、遠い頂点が 1 つあるだけ・外周が大きいだけで幅が広がり、
    /// 触れも交わりもしない細部 (隙間・針・壁) が組み直しへ送られて束ねられる。座標の刻みの 1〜2 個
    /// ぶんより狭い隙間や針は、座標が表せる限界で、触れていると区別できない。
    ///
    /// [#2997]: https://github.com/mokume-metal/mokume/issues/2997
    static let roundingScale: Float = 0x1p-23

    /// 橋の遮りを丸めの幅で見直すときの比 (2^-21)。回した座標では、橋の線から頂点がずれる幅が
    /// 触れ方の判定より大きいので (橋の線の向きの丸めが重なる)、広めに取る。厳密に畳んで切り終えられな
    /// かった形だけが使う (``foldHoles(outer:holes:points:comparisons:)``)。
    static let bridgeRoundingScale: Float = 0x1p-21

    /// 関わる点の座標の大きさ `magnitude` (原点からの距離の最大) から出す、丸めのずれの上限 (距離)。
    @inline(__always)
    static func rounding(of magnitude: Float) -> Float { magnitude * roundingScale }

    /// 形の点を集めて、**点を束ねる許容**を出す。形の大きさ × 2^-16 と、座標の大きさ × 2^-20
    /// (その位置での `Float` の刻み) の大きいほう (#1538 の許容)。
    ///
    /// 次の 2 か所が、同じ値を使う。組み直しの道に入った形にだけ効き、触れていない形を組み直しへ
    /// 送らない。
    ///
    /// - 組み直しが点を束ねる許容 (``splitForNonzero(rings:points:comparisons:evenOdd:)``・`Split.slack`)
    /// - 耳切りの切り直し (``triangulate(_:comparisons:slack:)``)
    ///
    /// 全体の座標の大きさから、丸めのずれの上限 (`roundingTolerance`) も出す。
    nonisolated struct TouchScale {
        private var low = SIMD2<Float>(repeating: .infinity)
        private var high = SIMD2<Float>(repeating: -.infinity)
        private var magnitude: Float = 0

        init() {}

        mutating func include(_ point: SIMD2<Float>) {
            low = simd_min(low, point)
            high = simd_max(high, point)
            magnitude = max(magnitude, abs(point).max())
        }

        /// 許容 (距離)。点が 1 つも無い・許容が 0 か有限でないときは `nil`。
        var tolerance: Float? {
            guard low.x <= high.x else { return nil }
            let value = max(max(high.x - low.x, high.y - low.y) * 0x1p-16, magnitude * 0x1p-20)
            return value > 0 && value.isFinite ? value : nil
        }

        /// 全体の座標の大きさから出した、丸めのずれの上限 (距離)。組ごとの幅 (``Triangulation/rounding(of:)``)
        /// の上限で、囲みを広げる幅や位置をまとめる升目の大きさに使う。
        var roundingTolerance: Float? {
            let value = Triangulation.rounding(of: magnitude)
            return value > 0 && value.isFinite ? value : nil
        }
    }

    /// ``TouchScale`` の許容を、点の並びから出す。
    static func mergeTolerance(of points: [SIMD2<Float>]) -> Float? {
        var scale = TouchScale()
        for point in points { scale.include(point) }
        return scale.tolerance
    }

    /// 耳を切っていく本体。耳を塞ぐ点の数え方 (`margin`) で特殊化する — 許容を持たない
    /// ふつうの形の耳切りに、許容の分岐も値も持ち込まない。
    private static func cut<Margin: EarMargin>(
        order: [Int], points: [SIMD2<Float>], comparisons: inout Int, margin: Margin
    ) -> Cut {
        var ring = EarRing(order: order, points: points, margin: margin)
        ring.dropFlatCorners(from: 0, untilClean: ring.count)

        var triangles: [(Int, Int, Int)] = []
        triangles.reserveCapacity(points.count - 2)
        // 1 周まわって 1 つも切れなければ打ち切るので、ふつうは届かない。
        // 自己交差した形でも止まることの、最後の保証として残す
        var attemptsLeft = points.count * points.count
        // 耳になりうるのは凸な角だけなので、凸な角だけを周の順にたどる
        var ear = ring.firstConvex(from: ring.entry)
        // ここへ戻るまでに 1 つも切れなければ、切れる角が無い
        var lapStart = ear

        while ring.count > 3, ear >= 0, attemptsLeft > 0 {
            let previous = ring.nodes[ear].previous
            let next = ring.nodes[ear].next
            attemptsLeft -= 1
            guard ring.isEar(previous, ear, next, comparisons: &comparisons) else {
                ear = ring.nodes[ear].nextConvex
                // 切れる角が 1 つも無い = 単純な多角形ではない。そこで止める
                if ear == lapStart { break }
                continue
            }
            triangles.append((ring.vertex[previous], ring.vertex[ear], ring.vertex[next]))
            ear = ring.cut(ear)
            lapStart = ear
        }

        var isComplete = ring.count <= 3
        if ring.count == 3 {
            let last = ring.entry
            let tip = (ring.vertex[ring.nodes[last].previous], ring.vertex[last], ring.vertex[ring.nodes[last].next])
            triangles.append(tip)
            // 最後に残った 3 点が裏返っているのは、途中で耳を取り違えた跡 (面積 0 に近いものは、
            // 一直線に潰れた残りで、そのまま返してよい)
            let a = points[tip.0]
            let b = points[tip.1]
            let c = points[tip.2]
            let scale = simd_length(b - a) + simd_length(c - b) + simd_length(a - c)
            isComplete = cross(b - a, c - b) >= -0x1p-16 * scale * scale
        }
        return Cut(triangles: triangles, isComplete: isComplete)
    }

    /// 耳切りの結果。`isComplete` は、耳を切り尽くして、最後に裏返っていない 3 点が残ったか。
    private struct Cut {
        var triangles: [(Int, Int, Int)]
        var isComplete: Bool
    }

    /// 穴を持つ形を、**穴のない 1 つの周**へ畳む。
    ///
    /// 三角形化そのものを穴に対応させるのではなく、橋を架けて 1 周にしてから同じ道具へ
    /// 通す。道具が 1 つで済み、穴が「一部の経路でだけ効く」状態を作らない。
    ///
    /// 橋は、穴のいちばん右の点 (畳んだ周の点と重なる点があれば、そこ) から外周の点へ架ける。
    /// 架ける先には、近い点のうち **架けた線がどの辺にも遮られない点**を選ぶ — 跨ぐと、
    /// 畳んだ周が自己交差して三角形化が途中で止まる。辺の端点が橋の途中に載る (別の穴の角を
    /// 串刺しにする) 辺も遮る ([#2508])。見る辺は 3 つある:
    ///
    /// - **外周の辺** (先に畳んだ穴の辺も、畳んだ時点で外周に入っている)
    /// - **いま畳んでいる穴自身の辺** — 穴の右端から外周の近い点が左にあると、橋が穴の
    ///   中を通り抜ける ([#1530])
    /// - **まだ畳んでいない穴の辺** — 右の穴から架けた橋が、左の穴を横切りうる
    ///
    /// 橋の端点に接する辺は遮らない。橋が 1 本の辺に丸ごと収まる (辺に沿って、その端点か
    /// 触れた点へ架ける) のも、幅のない連結なので遮らない。
    ///
    /// 受け渡すのは**点そのものではなく番号**である。畳んだ周から元の頂点を引ける
    /// ようにするためで、立体の頂点が持つ色や面の向きは点の座標には載っていない。
    ///
    /// - Parameters:
    ///   - outer: 外周をなす点の番号。
    ///   - holes: 穴をなす点の番号。
    ///   - points: 番号で引ける点の位置。
    ///
    /// [#1530]: https://github.com/mokume-metal/mokume/issues/1530
    /// [#2508]: https://github.com/mokume-metal/mokume/issues/2508
    ///
    /// `slack` は、橋の線のすぐそばにある点を「橋に載る」と数える許容 (距離)。**既定の 0 から
    /// 変えるのは、交わった周を組み直した周だけである** (``triangulate(_:comparisons:slack:)``
    /// と同じ理由・[#1538])。組み直した周は元の 1 本の辺の上に点を幾つも並べ、橋がその辺に
    /// 沿って架かると、丸めで跨がないと出たまま途中の点を通り抜ける。
    ///
    /// `bridgeRoundingScale` が 0 でなければ (`slack` が 0 の渡された形そのものだけ)、橋の遮りを座標の
    /// 丸めの幅まで「線の上」と数える ([#2997])。回した・傾けた座標では、橋がちょうど通るはずの頂点が
    /// 丸めで線のどちらかの側へ出て、橋が頂点を通り抜けて耳切りが止まる。既定の 0 は厳密な比べで、
    /// 回さない座標の形はこれまでと同じ橋を選ぶ。丸めの幅で見直すのは、厳密に畳んで切り終えられなかった
    /// 形だけである (``foldHoles(outer:holes:points:comparisons:)``)。
    ///
    /// [#2997]: https://github.com/mokume-metal/mokume/issues/2997
    static func mergeHoles(
        outer: [Int], holes: [[Int]], points: [SIMD2<Float>], slack: Float = 0,
        bridgeRoundingScale: Float = 0
    ) -> [Int] {
        var comparisons = 0
        return mergeHoles(
            outer: outer, holes: holes, points: points, comparisons: &comparisons, slack: slack,
            bridgeRoundingScale: bridgeRoundingScale)
    }

    /// ``mergeHoles(outer:holes:points:slack:)`` で、橋の相手の候補と遮りの辺を調べた回数を
    /// `comparisons` へ積む。
    ///
    /// 回数は**費用が二乗を越えて増えていないことを数で確かめる**ためにある (``Canvas`` の
    /// `pointScansInLastFrame`・``triangulate(_:comparisons:slack:)`` と同じ)。数えるのは、橋の相手を
    /// 探すために周の点と距離を比べた数と、橋を遮るかを調べた辺の数である。
    ///
    /// **橋の相手は、近い順に候補を並べて、橋を架けられる最初の点を選ぶ** ([#2370])。周を順に回り、
    /// 「いまの最良より近い」点のたびに 3 つの判定を掛ける数え方と、選ぶ点は同じである — 選ばれるのは
    /// 判定を通った点のうち、距離が最小で、同じ距離なら周の添字が小さいもの。判定を掛ける回数だけが、
    /// 最良を更新した数から、橋を架けられる点が見つかるまでに断られた数に減る。遮りを引く辺は
    /// 箱の木で絞る (``BridgeObstacles``)。
    ///
    /// [#2370]: https://github.com/mokume-metal/mokume/issues/2370
    static func mergeHoles(
        outer: [Int], holes: [[Int]], points: [SIMD2<Float>], comparisons: inout Int,
        slack: Float = 0, bridgeRoundingScale: Float = 0
    ) -> [Int] {
        var ring = outer
        // 右にある穴から順に畳む。左から畳むと、後の橋が前の橋を跨ぎやすい。ただし、畳んだ
        // 周に触れる穴があれば、それを先に畳む (``touchingFirst(_:outer:points:)``・[#2647])
        let ordered = touchingFirst(
            holes
                .filter { $0.count >= 3 }
                .sorted {
                    (rightmost($0, points)?.x ?? 0) > (rightmost($1, points)?.x ?? 0)
                },
            outer: outer, points: points)

        // 橋を遮りうる辺。外周と全ての穴の辺と、架けた橋
        // 橋の遮りは、`bridgeRoundingScale` が 0 でなければ、橋の線のそばの点を丸めの幅まで「線の上」と
        // 数える ([#2997])。幅は橋と辺の点の座標の大きさから、橋ごとに出す (``bridgeIsBlocked(by:_:from:to:span:length:roundingScale:)``)。
        // 組み直した周は点を束ねてあり、橋のそばの点は `slack` で見るので、厳密なまま
        var obstacles = BridgeObstacles(
            outer: outer, holes: ordered, points: points,
            roundingScale: slack == 0 ? bridgeRoundingScale : 0)
        // 橋の相手の候補 (距離と周の添字)。穴ごとに使い回す
        var candidates: [(distance: Float, index: Int)] = []
        // 畳んだ周の点の位置。穴の点が重なるかを引く
        var placed = Set(outer.map { points[$0] })
        for (order, hole) in ordered.enumerated() {
            // この穴と、まだ畳んでいない穴。先に畳んだ穴は `ring` に入っている
            let unmerged = ordered[order...]
            let holeTurn = signedArea(hole.map { points[$0] })
            // 畳んだ周の向き。入口を替えても周は同じなので、穴ごとに 1 度だけ出す
            let ringTurn = signedArea(indexed: ring, points: points)
            var connection: (entry: Int, target: Int)?
            for entryIndex in entryOrder(of: hole, touching: placed, points: points) {
                if let target = bridgeTarget(
                    ring: ring, turn: ringTurn, holes: unmerged, points: points,
                    from: points[hole[entryIndex]],
                    leaving: neighbors(of: entryIndex, in: hole, points: points),
                    holeTurn: holeTurn, slack: slack, obstacles: &obstacles,
                    candidates: &candidates, comparisons: &comparisons)
                {
                    connection = (entryIndex, target)
                    break
                }
            }
            // 架けられる先が無ければ、その穴は諦める (塗りが埋まるだけ)
            guard let (entryIndex, bridgeIndex) = connection else {
                obstacles.retire(hole: order)
                continue
            }
            obstacles.addBridge(from: points[ring[bridgeIndex]], to: points[hole[entryIndex]])
            // 外周を橋の点で開き、穴を 1 周ぶん通してから戻る
            var inserted: [Int] = []
            inserted.reserveCapacity(hole.count + 2)
            for step in 0...hole.count {
                inserted.append(hole[(entryIndex + step) % hole.count])
            }
            inserted.append(ring[bridgeIndex])
            ring.insert(contentsOf: inserted, at: bridgeIndex + 1)
            for index in hole { placed.insert(points[index]) }
        }
        return ring
    }

    /// 穴を畳んで三角形に分ける (渡された形そのもの・組み直さない形)。返す三角形の番号は、畳んだ周
    /// (`ring`) の何番目か。
    ///
    /// **まず橋の遮りを厳密に見て畳む。耳切りが切り終えられなかったときだけ、橋の遮りを丸めの幅で
    /// 見て畳み直す** ([#2997])。回した・傾けた座標では、橋が頂点をちょうど通る形で、厳密な遮りの判定が
    /// 橋を通してしまい、耳切りが止まる。丸めの幅で見ると、その橋を断って別の点へ架けられる。一方、
    /// 回さない座標の形は厳密に畳んで切り終えられるので、これまでと同じ橋・同じ三角形になる (丸めの幅の
    /// 中をたまたま通る橋を、勝手に断らない)。畳み直しても終えられなければ、最初の結果を返す。
    ///
    /// [#2997]: https://github.com/mokume-metal/mokume/issues/2997
    static func foldHoles(
        outer: [Int], holes: [[Int]], points: [SIMD2<Float>], comparisons: inout Int
    ) -> (ring: [Int], triangles: [(Int, Int, Int)]) {
        func attempt(_ scale: Float) -> (ring: [Int], triangles: [(Int, Int, Int)], isComplete: Bool) {
            let ring = mergeHoles(
                outer: outer, holes: holes, points: points, comparisons: &comparisons,
                bridgeRoundingScale: scale)
            comparisons += ring.count
            let flat = ring.map { points[$0] }
            let result = triangulateChecked(flat, comparisons: &comparisons)
            return (ring, result.triangles, result.isComplete)
        }
        let exact = attempt(0)
        if exact.isComplete { return (exact.ring, exact.triangles) }
        let rounded = attempt(bridgeRoundingScale)
        return rounded.isComplete ? (rounded.ring, rounded.triangles) : (exact.ring, exact.triangles)
    }

    /// 穴を畳む順を、**畳んだ周に頂点で触れる穴を先にする**形へ並べ替える ([#2647])。
    ///
    /// `holes` は右にある穴から順に並んでいる。そのまま畳むと、触れ合う穴の鎖 (A が B に触れ、B が
    /// C に触れる) で、A から橋で架けた C を先に畳み、後から畳む B が A と C の両方に触れることが
    /// ある。入口の点で長さ 0 の橋を架けて対にできるのは 1 点だけなので、もう 1 点は対にならず、
    /// 畳んだ周が自分の角と重なる。耳切りはそこで耳を取り違え、穴の中まで塗る。
    ///
    /// 触れる穴は、触れる点ごとに長さ 0 の橋で順に対にできる。そこで、畳み終えた穴 (と外周) に
    /// 触れる穴があれば、その中でいちばん右の穴を次に畳み、無ければ残りのうちいちばん右の穴を
    /// 畳む。触れる穴が無い形は、並びが変わらない。
    ///
    /// [#2647]: https://github.com/mokume-metal/mokume/issues/2647
    private static func touchingFirst(
        _ holes: [[Int]], outer: [Int], points: [SIMD2<Float>]
    ) -> [[Int]] {
        // 位置ごとの、その位置に頂点を持つ穴 (右から数えた順位)。外周は -1
        var owners: [SIMD2<Float>: [Int]] = [:]
        for index in outer { owners[points[index], default: []].append(-1) }
        for (rank, hole) in holes.enumerated() {
            for index in hole where owners[points[index]]?.last != rank {
                owners[points[index], default: []].append(rank)
            }
        }
        guard owners.values.contains(where: { $0.count >= 2 }) else { return holes }

        var placed = Array(repeating: false, count: holes.count)
        var ready = Set<Int>()
        // 外周に触れる穴から始める
        for index in outer {
            for rank in owners[points[index]] ?? [] where rank >= 0 { ready.insert(rank) }
        }
        var order: [[Int]] = []
        order.reserveCapacity(holes.count)
        var next = 0
        while order.count < holes.count {
            var pick: Int
            if let rank = ready.min() {
                pick = rank
            } else {
                while placed[next] { next += 1 }
                pick = next
            }
            placed[pick] = true
            ready.remove(pick)
            order.append(holes[pick])
            for index in holes[pick] {
                for rank in owners[points[index]] ?? [] where rank >= 0 && !placed[rank] {
                    ready.insert(rank)
                }
            }
        }
        return order
    }

    /// 穴の点を、橋の入口として試す順に並べる。
    ///
    /// 1. **畳んだ周の点と重なる点** (別の穴や外周に頂点で触れる点)。そこへは長さ 0 の橋で
    ///    つなぐのが、触れた点で周を正しく対にする ([#1886])。いちばん右の点から触れた点へ
    ///    穴自身の辺に沿って架けると、触れた点が周に 2 度現れて互いの角が重なりうる
    /// 2. **いちばん右の点**。ふつうの穴はここから架ける
    ///
    /// 前の点で架けられなかったときだけ、後ろの点を試す。
    ///
    /// [#1886]: https://github.com/mokume-metal/mokume/issues/1886
    private static func entryOrder(
        of hole: [Int], touching placed: Set<SIMD2<Float>>, points: [SIMD2<Float>]
    ) -> [Int] {
        guard let rightmost = rightmostIndex(hole, points) else { return [] }
        let touching = hole.indices
            .filter { placed.contains(points[hole[$0]]) }
            .sorted { points[hole[$0]].x > points[hole[$1]].x }
        return touching.contains(rightmost) ? touching : touching + [rightmost]
    }

    // MARK: - 部品

    /// 符号付きの面積。向きの判定に使う (大きさは見ない)。
    ///
    /// **最初の点からの差で足す。** 絶対座標のまま `a.x * b.y - b.x * a.y` を足すと、原点から
    /// 1e5 離れた形では項が 1e10 になり、`Float` の刻み (1024) が小さな穴の面積を越えて、向きの
    /// 符号が丸めで反転する ([#2725])。差を取れば項の大きさは形の大きさで決まり、平行移動に
    /// 依らない。原点から 1e5 までを保証し、1e6 は保証の外である (座標そのものが `Float` の
    /// 刻みに近づき、差を取る前に点の位置が丸まる)。
    ///
    /// [#2725]: https://github.com/mokume-metal/mokume/issues/2725
    static func signedArea(_ points: [SIMD2<Float>]) -> Float {
        guard let origin = points.first else { return 0 }
        var sum: Float = 0
        for index in points.indices {
            sum += cross(points[index] - origin, points[(index + 1) % points.count] - origin)
        }
        return sum / 2
    }

    /// 点の番号で並べた周の符号付きの面積。``signedArea(_:)`` と同じ演算の順で足すので、同じ点列なら
    /// ビットまで同じ値になる (点を写した配列を作らずに済む)。
    static func signedArea(indexed ring: [Int], points: [SIMD2<Float>]) -> Float {
        guard let first = ring.first else { return 0 }
        let origin = points[first]
        var sum: Float = 0
        for index in ring.indices {
            sum += cross(points[ring[index]] - origin, points[ring[(index + 1) % ring.count]] - origin)
        }
        return sum / 2
    }

    static func cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        a.x * b.y - a.y * b.x
    }

    /// 三角形の中か。**辺の上も「中」とする。**
    ///
    /// 含まないと数えると、切り口の辺の上に別の角が載っている三角形が耳として通り、形の外を
    /// 覆う ([#1148])。判定に許容幅は持たせない — 座標の大きさに比例した幅を試すと、
    /// 形の外にある点まで耳を塞いで分け方が止まり、壊れる字がかえって増えた。
    ///
    /// [#1148]: https://github.com/mokume-metal/mokume/issues/1148
    ///
    private static func isInside(
        _ point: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>
    ) -> Bool {
        let d1 = cross(b - a, point - a)
        let d2 = cross(c - b, point - b)
        let d3 = cross(a - c, point - c)
        return d1 >= 0 && d2 >= 0 && d3 >= 0
    }

    /// 辺のすぐ外 (辺ごとに外積で測った `margins` の内) も「中」とする ``isInside(_:_:_:_:)``。
    /// 組み直した周を分けるときだけ使う (``triangulate(_:comparisons:slack:)``)。
    private static func isInside(
        _ point: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>,
        margins: SIMD3<Float>
    ) -> Bool {
        let d1 = cross(b - a, point - a)
        let d2 = cross(c - b, point - b)
        let d3 = cross(a - c, point - c)
        return d1 >= -margins.x && d2 >= -margins.y && d3 >= -margins.z
    }

    private static func rightmost(_ ring: [Int], _ points: [SIMD2<Float>]) -> SIMD2<Float>? {
        rightmostIndex(ring, points).map { points[ring[$0]] }
    }

    private static func rightmostIndex(_ ring: [Int], _ points: [SIMD2<Float>]) -> Int? {
        ring.indices.max { points[ring[$0]].x < points[ring[$1]].x }
    }

    /// 橋を架ける先を、外周の点から選ぶ。
    ///
    /// 辺に遮られないかを見るほかに、**橋の両端で、橋が塗る側を通るか**を角の向きで確かめる
    /// ([#1538])。どちらも、点が辺や別の点にちょうど重なる形でだけ効く — 辺の判定は
    /// 橋の両端に触れる辺を遮りと数えないので、両端ではどちらの側へ向かうかを向きでしか
    /// 見分けられない。
    ///
    /// - **外周の側:** 橋は、架ける先の角の内側から入る。先に畳んだ穴の入口と橋の点は、
    ///   畳んだ周に 2 度ずつ現れる。角の外側を向く写しで周を開くと、畳んだ周が自分と重なり、
    ///   耳切りが途中で止まるか形の外まで塗る
    /// - **穴の側:** 橋は、入口の角で穴の中へ向かわない。穴の辺に載る点 (別の穴が触れる点)
    ///   へ架けると、跨ぐ辺が無いまま穴の中を通る
    ///
    /// - Parameters:
    ///   - holes: 橋のすぐそばの点を数える穴 (`slack` があるときだけ引く)。いま畳んでいる穴と、まだ畳んでいない穴。
    ///   - leaving: 入口の点の、穴の上での前と後の点。
    ///   - holeTurn: 穴の符号付きの面積 (向きだけを見る)。
    ///
    /// [#1538]: https://github.com/mokume-metal/mokume/issues/1538
    private static func bridgeTarget(
        ring: [Int], turn: Float, holes: ArraySlice<[Int]>, points: [SIMD2<Float>],
        from entry: SIMD2<Float>, leaving: (SIMD2<Float>, SIMD2<Float>), holeTurn: Float,
        slack: Float = 0, obstacles: inout BridgeObstacles,
        candidates: inout [(distance: Float, index: Int)], comparisons: inout Int
    ) -> Int? {
        // 橋を架けられるか。3 つの判定は、安い順に掛ける
        func accepts(_ index: Int, _ obstacles: inout BridgeObstacles, _ comparisons: inout Int) -> Bool {
            let candidate = points[ring[index]]
            return
                arrivesInside(
                    ring: ring, at: index, turn: turn, points: points, from: entry, leaving: leaving)
                && !entersHole(toward: candidate - entry, at: entry, leaving: leaving, turn: holeTurn)
                && !obstacles.obstructs(from: entry, to: candidate, comparisons: &comparisons)
                && (slack == 0
                    || !passesNearAPoint(
                        ring: ring, holes: holes, points: points, from: entry, to: candidate,
                        slack: slack))
        }

        candidates.removeAll(keepingCapacity: true)
        var nearest = -1
        var hasUnorderedDistance = false
        for index in ring.indices {
            let delta = points[ring[index]] - entry
            let distance = delta.x * delta.x + delta.y * delta.y
            if distance.isNaN { hasUnorderedDistance = true }
            candidates.append((distance, index))
            if nearest < 0 || distance < candidates[nearest].distance { nearest = index }
        }
        comparisons += ring.count

        if hasUnorderedDistance {
            // 距離が数でない点があると、近い順が決まらない。周を順に回して「いまの最良より
            // 近くない」点を飛ばす従来の数え方で選ぶ
            var best: (index: Int, distance: Float)?
            for (distance, index) in candidates {
                if let current = best, current.distance <= distance { continue }
                if accepts(index, &obstacles, &comparisons) { best = (index, distance) }
            }
            return best?.index
        }

        // いちばん近い点がそのまま通ることが多いので、並べるのは断られてから
        guard !candidates.isEmpty else { return nil }
        if accepts(nearest, &obstacles, &comparisons) { return nearest }
        candidates.swapAt(nearest, candidates.count - 1)
        candidates.removeLast()
        Self.heapify(&candidates)
        while !candidates.isEmpty {
            let index = Self.popNearest(&candidates)
            if accepts(index, &obstacles, &comparisons) { return index }
        }
        return nil
    }

    /// 距離の小さい順 (同じなら添字の小さい順) に取り出せる山にする。
    private static func heapify(_ heap: inout [(distance: Float, index: Int)]) {
        var start = heap.count / 2 - 1
        while start >= 0 {
            siftDown(&heap, from: start)
            start -= 1
        }
    }

    private static func popNearest(_ heap: inout [(distance: Float, index: Int)]) -> Int {
        let top = heap[0].index
        heap.swapAt(0, heap.count - 1)
        heap.removeLast()
        if !heap.isEmpty { siftDown(&heap, from: 0) }
        return top
    }

    private static func siftDown(_ heap: inout [(distance: Float, index: Int)], from start: Int) {
        func before(_ a: (distance: Float, index: Int), _ b: (distance: Float, index: Int)) -> Bool {
            a.distance != b.distance ? a.distance < b.distance : a.index < b.index
        }
        var parent = start
        while true {
            let left = 2 * parent + 1
            guard left < heap.count else { return }
            let right = left + 1
            let child = right < heap.count && before(heap[right], heap[left]) ? right : left
            guard before(heap[child], heap[parent]) else { return }
            heap.swapAt(parent, child)
            parent = child
        }
    }

    /// `from` から周の `index` 番目の点へ架けた線が、その角の内側 (両端の辺を含む) から入るか。
    ///
    /// 線の長さが 0 (穴の入口が外周の点に重なる) なら、代わりに**入口から出る穴の 2 辺が
    /// その角の内側にあるか**を見る。重なる点が畳んだ周に幾つも現れるとき、穴を収める角は
    /// 1 つだけである。
    private static func arrivesInside(
        ring: [Int], at index: Int, turn: Float, points: [SIMD2<Float>], from entry: SIMD2<Float>,
        leaving: (SIMD2<Float>, SIMD2<Float>)
    ) -> Bool {
        let corner = points[ring[index]]
        let around = neighbors(of: index, in: ring, points: points)
        let previous = around.0 - corner
        let next = around.1 - corner
        // 左回りの周なら、角の内側は `next` から `previous` へ左回りに回る側
        func inside(_ direction: SIMD2<Float>) -> Bool {
            turn >= 0
                ? isWithin(direction, from: next, to: previous)
                : isWithin(direction, from: previous, to: next)
        }
        let back = entry - corner
        guard back == .zero else { return inside(back) }
        return inside(leaving.0 - corner) && inside(leaving.1 - corner)
    }

    /// 入口 `entry` から `direction` へ向かう線が、入口の角で穴の中へ入るか (両端の辺は含まない)。
    private static func entersHole(
        toward direction: SIMD2<Float>, at entry: SIMD2<Float>,
        leaving: (SIMD2<Float>, SIMD2<Float>), turn: Float
    ) -> Bool {
        guard direction != .zero else { return false }
        let previous = leaving.0 - entry
        let next = leaving.1 - entry
        func along(_ edge: SIMD2<Float>) -> Bool { cross(edge, direction) == 0 && dot(edge, direction) > 0 }
        if along(previous) || along(next) { return false }
        return turn >= 0
            ? isWithin(direction, from: next, to: previous)
            : isWithin(direction, from: previous, to: next)
    }

    /// 周の `index` 番目の点の前と後で、その点と違う位置にある最初の点。同じ位置の点が
    /// 続く (曲線で閉じる周の重なった最後の点・橋の継ぎ目) なら、その先まで遡る。
    private static func neighbors(
        of index: Int, in ring: [Int], points: [SIMD2<Float>]
    ) -> (SIMD2<Float>, SIMD2<Float>) {
        let here = points[ring[index]]
        let count = ring.count
        var previous = here
        var next = here
        var step = 1
        while previous == here, step < count {
            previous = points[ring[(index + count - step) % count]]
            step += 1
        }
        step = 1
        while next == here, step < count {
            next = points[ring[(index + step) % count]]
            step += 1
        }
        return (previous, next)
    }

    /// `direction` が、`from` から `to` へ左回りに回る間 (両端を含む) にあるか。
    private static func isWithin(
        _ direction: SIMD2<Float>, from start: SIMD2<Float>, to end: SIMD2<Float>
    ) -> Bool {
        let wedge = cross(start, end)
        let fromStart = cross(start, direction)
        let toEnd = cross(direction, end)
        // 180° より狭い角は両方の側に、広い角はどちらかの側にあればよい
        return wedge > 0 ? fromStart >= 0 && toEnd >= 0 : fromStart >= 0 || toEnd >= 0
    }

    /// 架けた線の途中 (両端と同じ位置の点を除く) から `slack` 以内に、外周か穴の点があるか。
    private static func passesNearAPoint(
        ring: [Int], holes: ArraySlice<[Int]>, points: [SIMD2<Float>], from: SIMD2<Float>,
        to: SIMD2<Float>, slack: Float
    ) -> Bool {
        let span = to - from
        let length = dot(span, span)
        guard length > 0 else { return false }
        func near(_ index: Int) -> Bool {
            let point = points[index]
            if point == from || point == to { return false }
            let at = simd_clamp(dot(point - from, span) / length, 0, 1)
            return simd_distance(point, from + at * span) <= slack
        }
        for index in ring where near(index) { return true }
        for hole in holes {
            for index in hole where near(index) { return true }
        }
        return false
    }

    /// 辺 `a`–`b` が、橋 (`from` から `to` への線分・`span` は `to - from`) を遮るか。
    ///
    /// 「線の上」かは、橋の線 (と辺の線) から丸めの幅 (4 点の座標の大きさ × `roundingScale`)
    /// の中にあるかで見る。**厳密に 0 で見ると、回した・傾けた座標で橋が頂点のすぐそばを通るとき、丸めで
    /// 頂点が線のどちらかの側に出て、辺が橋を跨ぐのか触れるだけなのかが決まらず、橋が頂点を通り抜けて
    /// 耳切りが止まる** ([#2997])。`roundingScale` が 0 なら厳密な比べで、以前と同じである。橋の両端の
    /// 幅の中の点は、橋の途中とは数えない (橋の端に重なる点を、辺の端点が載る串刺しと取り違えない)。
    ///
    /// [#2997]: https://github.com/mokume-metal/mokume/issues/2997
    static func bridgeIsBlocked(
        by a: SIMD2<Float>, _ b: SIMD2<Float>, from: SIMD2<Float>, to: SIMD2<Float>,
        span: SIMD2<Float>, length: Float, roundingScale: Float = 0
    ) -> Bool {
        // 幅 (距離)。`cross(span, p - from)` は、橋の線から点までの距離 × 橋の長さ。内積も同じ尺度
        let size = max(max(abs(a).max(), abs(b).max()), max(abs(from).max(), abs(to).max()))
        let tolerance = size * roundingScale
        let reach = tolerance * length.squareRoot()
        let sideA = cross(span, a - from)
        let sideB = cross(span, b - from)
        // 橋の線の上の点が、橋の両端を除いた途中にあるか
        func within(_ point: SIMD2<Float>) -> Bool {
            let along = dot(point - from, span)
            return along > reach && along < length - reach
        }
        switch (abs(sideA) <= reach, abs(sideB) <= reach) {
        case (true, true):
            // 同じ直線: 辺の端点が橋の途中に載るなら遮る。橋が辺に丸ごと収まる (辺に沿って
            // 端点か触れる点へ架ける) なら、幅のない連結なので遮らない
            return within(a) || within(b)
        case (true, false):
            return within(a)
        case (false, true):
            return within(b)
        case (false, false):
            guard (sideA > 0) != (sideB > 0) else { return false }
            // 辺の線が橋の両端を隔てるか。端点が辺の上に載る (T 字に触れる) のは跨ぎではない
            let edge = b - a
            let sideFrom = cross(edge, from - a)
            let sideTo = cross(edge, to - a)
            let edgeReach = tolerance * dot(edge, edge).squareRoot()
            return abs(sideFrom) > edgeReach && abs(sideTo) > edgeReach
                && (sideFrom > 0) != (sideTo > 0)
        }
    }
}

// MARK: - 切っていく途中の周

extension Triangulation {
    /// 耳を切っていく途中の周。**位置ごとに前後の位置を持つ連結リスト**で、切った角を
    /// 詰め直さずに外す。
    ///
    /// 位置は、向きを揃えた後の周の何番目か。点の番号でつながないのは、穴を畳んだ橋の
    /// 継ぎ目で同じ点が周に 2 度現れるためである。
    ///
    /// 残っている角は、凸かどうかで 2 つに分けて持つ。**凸な角は周の順の連結リスト**
    /// (耳の候補をたどる)、**凸でない角は位置で引く索引** (耳を塞ぐ点を探す)。
    /// 角を外すたびに前後の角を見直して、入れ先を移す。
    /// 耳を塞ぐ点の数え方。
    nonisolated fileprivate protocol EarMargin {
        /// 耳を塞ぐ点を数える許容 (距離)。
        var slack: Float { get }
    }

    /// 許容を持たない (渡された形そのもの)。
    nonisolated fileprivate struct Exact: EarMargin {
        var slack: Float { 0 }
    }

    /// 許容を持つ (組み直した周・``triangulate(_:comparisons:slack:)``)。
    nonisolated fileprivate struct Tolerant: EarMargin {
        var slack: Float
    }

    nonisolated fileprivate struct EarRing<Margin: EarMargin> {
        /// 角 1 つのつながり。凸な角のリストに居ないときの前後は -1。
        struct Node {
            var previous: Int
            var next: Int
            var isConvex: Bool
            var nextConvex: Int
            var previousConvex: Int
        }

        let points: [SIMD2<Float>]
        /// 位置ごとの点の番号。
        let vertex: [Int]
        /// 位置ごとのつながり。前後の角と、凸な角のリストでの前後を 1 つの要素にまとめて持つ (#4253)。
        private(set) var nodes: [Node]
        /// 残っている角の数。
        private(set) var count: Int
        /// 残っている角のどれか。
        private(set) var entry = 0

        private var concave: ConcaveCorners
        /// 耳を塞ぐ点の数え方。
        private let margin: Margin

        init(order: [Int], points: [SIMD2<Float>], margin: Margin) {
            let total = order.count
            self.points = points
            self.margin = margin
            vertex = order
            nodes = (0..<total).map {
                Node(
                    previous: ($0 + total - 1) % total, next: ($0 + 1) % total, isConvex: false,
                    nextConvex: -1, previousConvex: -1)
            }
            count = total
            concave = ConcaveCorners()

            var corners: [Int] = []
            var lastConvex = -1
            var firstConvex = -1
            for node in 0..<total {
                guard turnsLeft(node) else {
                    corners.append(node)
                    continue
                }
                nodes[node].isConvex = true
                if lastConvex >= 0 {
                    nodes[lastConvex].nextConvex = node
                    nodes[node].previousConvex = lastConvex
                } else {
                    firstConvex = node
                }
                lastConvex = node
            }
            if firstConvex >= 0 {
                nodes[lastConvex].nextConvex = firstConvex
                nodes[firstConvex].previousConvex = lastConvex
            }
            concave = ConcaveCorners(corners: corners, total: total, vertex: vertex, points: points)
        }

        /// 出っ張った角か。**一直線の角と、数でない座標の角は凸と数えない。**
        private func turnsLeft(_ node: Int) -> Bool {
            let a = points[vertex[nodes[node].previous]]
            let b = points[vertex[node]]
            let c = points[vertex[nodes[node].next]]
            return Triangulation.cross(b - a, c - b) > 0
        }

        /// `start` から周の順に見て、最初の凸な角。無ければ -1。
        func firstConvex(from start: Int) -> Int {
            var node = start
            for _ in 0..<count {
                if nodes[node].isConvex { return node }
                node = nodes[node].next
            }
            return -1
        }

        /// 耳の先 `tip` を切り、次に耳かを見る凸な角を返す。凸な角が残っていなければ -1。
        ///
        /// 見るのは**切り口の次の角を飛ばした先**である (earcut と同じ)。すぐ次の角を見ると、
        /// 同じ点から扇状に細い三角形を並べていく。
        mutating func cut(_ tip: Int) -> Int {
            let before = nodes[tip].previous
            let after = nodes[tip].next
            let following = nodes[tip].nextConvex
            remove(tip)
            // 切った跡で面積を持たない角が生まれうるのは、切り口の前後だけ
            let (resume, dropped) = dropFlatCorners(from: before, untilClean: 2)
            if !dropped {
                // 切り口の次の角 `after` より先で、いちばん近い凸な角
                let candidate =
                    nodes[after].isConvex
                    ? nodes[after].nextConvex
                    : nodes[before].isConvex ? nodes[before].nextConvex : following
                if nodes[candidate].isConvex { return candidate }
                // 凸な角が `tip` しか無かったか、`before` が凸でなくなった (自己交差した形)
            }
            return firstConvex(from: resume)
        }

        /// 角を周から外す。前後の角は形が変わるので、凸かどうかを見直す。
        private mutating func remove(_ node: Int) {
            let before = nodes[node].previous
            let after = nodes[node].next
            nodes[before].next = after
            nodes[after].previous = before
            count -= 1
            if entry == node { entry = after }
            // 外す角がまだ凸な角のリストにいるうちに見直す。凸になった前後の角は、
            // 外す角のすぐ前とすぐ後ろに入る
            reclassify(before, beside: node, ahead: true)
            reclassify(after, beside: node, ahead: false)
            if nodes[node].isConvex {
                unlinkConvex(node)
                nodes[node].isConvex = false
            } else {
                concave.remove(node)
            }
        }

        /// 前後の角が外れた角の、凸かどうかを見直して入れ先を移す。
        ///
        /// - Parameters:
        ///   - removed: 外れる角。
        ///   - ahead: この角が `removed` の前にあるか。
        private mutating func reclassify(_ node: Int, beside removed: Int, ahead: Bool) {
            let convex = turnsLeft(node)
            guard convex != nodes[node].isConvex else { return }
            nodes[node].isConvex = convex
            guard convex else {
                unlinkConvex(node)
                concave.insert(node)
                return
            }
            concave.remove(node)
            if nodes[removed].isConvex {
                linkConvex(node, after: ahead ? nodes[removed].previousConvex : removed)
                return
            }
            // 外れる角が凸でなければ、周を遡って凸な角を探す。面積を持たない角を
            // 外したときにしか起きない
            var search = nodes[node].previous
            while search != node, !nodes[search].isConvex { search = nodes[search].previous }
            linkConvex(node, after: search)
        }

        private mutating func linkConvex(_ node: Int, after anchor: Int) {
            guard anchor != node else {
                nodes[node].nextConvex = node
                nodes[node].previousConvex = node
                return
            }
            let successor = nodes[anchor].nextConvex
            nodes[anchor].nextConvex = node
            nodes[node].previousConvex = anchor
            nodes[node].nextConvex = successor
            nodes[successor].previousConvex = node
        }

        private mutating func unlinkConvex(_ node: Int) {
            let before = nodes[node].previousConvex
            let after = nodes[node].nextConvex
            nodes[before].nextConvex = after
            nodes[after].previousConvex = before
        }

        /// 面積を持たない角を、三角形を出さずに周から外す。返すのは見終えた次の位置と、
        /// 1 つでも外したか。
        ///
        /// 外すのは**前後の点と一直線に並び、進む向きが折り返す角**で、同じ位置に続く点もこれに
        /// 含まれる。凸とも凹とも言えないので耳の候補にならず、残りの周がこの角でしか切れなく
        /// なると分け方が止まる。周が同じ点を 2 度通る形では、最後に「行って戻るだけ」の周が
        /// 残り、そこから実在しない三角形を切り出してしまう。
        ///
        /// **一直線でも折り返さない角は外さない。** 外すと、別の周がその点に触れていたとき、
        /// その点が辺の上に載った点になって耳を塞ぐ。
        ///
        /// - Parameters:
        ///   - start: 見始める位置。
        ///   - run: 外すものが無い角がこれだけ続いたら終える。周全体を見るなら周の長さを渡す。
        @discardableResult
        mutating func dropFlatCorners(from start: Int, untilClean run: Int) -> (Int, Bool) {
            var node = start
            var clean = 0
            var dropped = false
            while count > 3, clean < run {
                let a = points[vertex[nodes[node].previous]]
                let b = points[vertex[node]]
                let c = points[vertex[nodes[node].next]]
                if Triangulation.cross(b - a, c - b) == 0, dot(b - a, c - b) <= 0 {
                    let before = nodes[node].previous
                    remove(node)
                    dropped = true
                    // 外した跡で、1 つ前の角が新たに潰れていないかを見直す
                    node = before
                    clean = 0
                } else {
                    node = nodes[node].next
                    clean += 1
                }
            }
            return (node, dropped)
        }

        /// 切り落としてよい角か。比べた点の数を `comparisons` へ積む。
        ///
        /// 条件は 2 つ — その角が出っ張っていること、そして**残りの点をひとつも含まないこと**。
        /// 2 つ目を見ないと、凹んだ形で「形の外を通る三角形」を作ってしまう。
        ///
        /// **比べるのは凸でない角の点だけでよい。** 三角形の 2 辺 (`a`–`b`・`b`–`c`) は周の辺
        /// なので、単純な多角形の周が三角形へ入り込むなら、残りの 1 辺 (`a`–`c`) から入って
        /// 同じ辺から出るしかない。入り込んだ部分のいちばん `b` 寄りの点で周は向きを返し、
        /// その角は凸にならない。凸な角の点しか中に無いなら、そもそも何も入り込んでいない。
        /// 自己交差した形ではこの理屈が崩れるが、そうした形は先に分けてから渡される
        /// (ここでは止まることだけを約束している)。凸でない角は索引 (``ConcaveCorners``) から、
        /// 三角形に掛かりうる所だけを引く。
        ///
        /// **角と同じ位置にある点は数えない。** 周が同じ点を 2 度通る形では、その点が三角形の
        /// 角に重なる。数えると耳が永久に見つからない。位置を比べるのは中と判定された点だけで
        /// よい (角に重なる点は必ず中と判定される) ので、比べる手間は大半の点で掛からない。
        func isEar(_ a: Int, _ b: Int, _ c: Int, comparisons: inout Int) -> Bool {
            let triangle = EarTriangle(
                indices: (vertex[a], vertex[b], vertex[c]),
                a: points[vertex[a]], b: points[vertex[b]], c: points[vertex[c]], margin: margin)
            guard Triangulation.cross(triangle.b - triangle.a, triangle.c - triangle.b) > 0 else {
                return false
            }
            return !concave.anyBlocks(
                triangle, vertex: vertex, points: points, comparisons: &comparisons)
        }
    }

    /// 耳の候補の三角形。
    nonisolated fileprivate struct EarTriangle<Margin: EarMargin> {
        var indices: (Int, Int, Int)
        var a: SIMD2<Float>
        var b: SIMD2<Float>
        var c: SIMD2<Float>
        /// 耳を塞ぐ点の数え方。**`Exact` なら許容を持たない式をそのまま使う** — 許容を
        /// 持つのは組み直した周だけで、ふつうの形の耳切りに手間を足さない。
        var margin: Margin

        private var slack: Float { margin.slack }

        /// 辺ごとの、外積で測った許容 (許容の距離 × 辺の長さ)。
        private var margins: SIMD3<Float> {
            slack * SIMD3(simd_length(b - a), simd_length(c - b), simd_length(a - c))
        }

        /// その点が、三角形を耳でなくするか。比べた回数を `comparisons` へ積む。
        func isBlocked(
            by index: Int, points: [SIMD2<Float>], comparisons: inout Int
        ) -> Bool {
            if index == indices.0 || index == indices.1 || index == indices.2 { return false }
            let point = points[index]
            comparisons += 1
            let inside =
                slack > 0
                ? Triangulation.isInside(point, a, b, c, margins: margins)
                : Triangulation.isInside(point, a, b, c)
            guard inside else { return false }
            return point != a && point != b && point != c
        }

        /// 箱 (`minX, minY, maxX, maxY`) の中の点が、三角形の中と判定されうるか。
        ///
        /// 見るのは 2 つ — 箱が三角形の囲みに掛かるか、と、どれかの辺の外に箱が丸ごと
        /// 出ていないか。
        ///
        /// **辺の外かは、`isInside` と同じ式を、箱の中で値が最も大きくなる隅で計算する。**
        /// 丸めは値の大小を入れ替えないので、その隅で辺の外と出れば、箱の中のどの点も同じ式で
        /// 外と出る。許容幅を持たずに、全部の点と比べたときと同じ点を拾う。
        ///
        /// **囲みのほうは、この一致を保たない。** 丸めのせいで囲みの外の点が中と出ることは、
        /// ほとんど一直線の角のすぐそばで起こりうる。そこを見落として耳を通しても、三角形が
        /// 形の外へ出るのは丸めの幅に収まる。囲みを見ないと、細い耳の辺を延ばした線に
        /// 跨がる遠くの箱がどれも残り、比べる数が点の数に見合わなくなる。
        func mayContainPoints(in box: SIMD4<Float>) -> Bool {
            guard slack == 0 else { return mayContainPointsWithSlack(in: box) }
            let low = simd_min(a, simd_min(b, c))
            let high = simd_max(a, simd_max(b, c))
            if box.x > high.x || box.z < low.x || box.y > high.y || box.w < low.y { return false }
            return !(Self.highest(from: a, to: b, in: box) < 0
                || Self.highest(from: b, to: c, in: box) < 0
                || Self.highest(from: c, to: a, in: box) < 0)
        }

        /// 許容を持つときの ``mayContainPoints(in:)``。囲みと辺を許容の分だけ広げる。
        private func mayContainPointsWithSlack(in box: SIMD4<Float>) -> Bool {
            let margins = margins
            let low = simd_min(a, simd_min(b, c)) - slack
            let high = simd_max(a, simd_max(b, c)) + slack
            if box.x > high.x || box.z < low.x || box.y > high.y || box.w < low.y { return false }
            return !(Self.highest(from: a, to: b, in: box) < -margins.x
                || Self.highest(from: b, to: c, in: box) < -margins.y
                || Self.highest(from: c, to: a, in: box) < -margins.z)
        }

        private static func highest(
            from start: SIMD2<Float>, to end: SIMD2<Float>, in box: SIMD4<Float>
        ) -> Float {
            let edge = end - start
            let corner = SIMD2(edge.y <= 0 ? box.z : box.x, edge.x >= 0 ? box.w : box.y)
            return Triangulation.cross(edge, corner - start)
        }
    }

    /// 凸でない角を、位置で引く索引。
    ///
    /// **点を Z 順 (座標の桁を交互に並べた順) に並べ、4 つずつ箱に束ねた木**である。
    /// 耳の三角形に掛かりえない箱は中を見ない。箱は点の込み具合に合わせて小さくなる。
    /// 形の囲みを一様な升目に割る形も試したが、点が曲線の上に並ぶ (輪郭の点はたいてい
    /// そうである) と点の在る升に点が偏り、比べる数が点の数より速く増えた ([#1595])。
    ///
    /// 木は作るときに 1 度だけ組み、外した角は印を付けて数を減らすだけにする。後から
    /// 凸でなくなった角と、座標が数でない角は、木に入れずに毎回見る列に置く。前者は
    /// 面積を持たない角を外したときか自己交差した形でしか起きない。後者は箱に収まらず、
    /// 三角形の中と判定されることも無いはずだが、全部の点と比べていた頃の判定を
    /// 理屈に頼って削らない。
    ///
    /// [#1595]: https://github.com/mokume-metal/mokume/issues/1595
    nonisolated fileprivate struct ConcaveCorners {
        /// 1 つの箱に束ねる数。
        private static let fanOut = 4

        /// Z 順に並べた角の位置。
        private var items: [Int] = []
        private var itemAlive: [Bool] = []
        /// 位置ごとの、`items` の何番目か。木に入っていなければ -1。
        private var slot: [Int] = []
        /// 木の箱 (`minX, minY, maxX, maxY`)。葉の段から根の段へ並べる。
        private var boxes: [SIMD4<Float>] = []
        /// 箱の中に残っている角の数。
        private var alive: [Int] = []
        /// 段ごとの、`boxes` の何番目から始まるか。最後は `boxes.count`。
        private var levelStart: [Int] = [0, 0]
        /// 毎回見る角。
        private var loose: [Int] = []
        /// 位置ごとの、`loose` の何番目か。入っていなければ -1。
        private var looseSlot: [Int] = []

        init() {}

        init(corners: [Int], total: Int, vertex: [Int], points: [SIMD2<Float>]) {
            slot = Array(repeating: -1, count: total)
            looseSlot = Array(repeating: -1, count: total)

            var placed: [Int] = []
            placed.reserveCapacity(corners.count)
            var low = SIMD2<Float>(repeating: .infinity)
            var high = SIMD2<Float>(repeating: -.infinity)
            for node in corners {
                let point = points[vertex[node]]
                guard point.x.isFinite, point.y.isFinite else {
                    looseSlot[node] = loose.count
                    loose.append(node)
                    continue
                }
                placed.append(node)
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
            guard !placed.isEmpty else { return }

            // Z 順に並べる。上位 32 ビットが Z 順、下位が位置
            let size = high - low
            let scale = SIMD2<Float>(
                size.x > 0 ? 65535 / size.x : 0, size.y > 0 ? 65535 / size.y : 0)
            var keys: [UInt64] = []
            keys.reserveCapacity(placed.count)
            for node in placed {
                let offset = (points[vertex[node]] - low) * scale
                let code = Self.spread(Self.quantize(offset.x))
                    | Self.spread(Self.quantize(offset.y)) << 1
                keys.append(UInt64(code) << 32 | UInt64(node))
            }
            keys.sort()
            items.reserveCapacity(keys.count)
            for key in keys { items.append(Int(key & 0xFFFF_FFFF)) }
            itemAlive = Array(repeating: true, count: items.count)
            for (index, node) in items.enumerated() { slot[node] = index }

            // 葉の段: 角を 4 つずつ箱に束ねる
            var levelCount = (items.count + Self.fanOut - 1) / Self.fanOut
            boxes.reserveCapacity(levelCount * 4 / 3 + 1)
            for leaf in 0..<levelCount {
                var box = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
                let range = (leaf * Self.fanOut)..<min((leaf + 1) * Self.fanOut, items.count)
                for index in range {
                    let point = points[vertex[items[index]]]
                    box = Self.enclosing(box, SIMD4(lowHalf: point, highHalf: point))
                }
                boxes.append(box)
                alive.append(range.count)
            }
            // 上の段: 箱を 4 つずつ束ねる
            levelStart = [0]
            while levelCount > 1 {
                let childStart = levelStart[levelStart.count - 1]
                let childCount = levelCount
                levelStart.append(boxes.count)
                levelCount = (childCount + Self.fanOut - 1) / Self.fanOut
                for parent in 0..<levelCount {
                    var box = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
                    var inside = 0
                    let range = (parent * Self.fanOut)..<min((parent + 1) * Self.fanOut, childCount)
                    for child in range {
                        box = Self.enclosing(box, boxes[childStart + child])
                        inside += alive[childStart + child]
                    }
                    boxes.append(box)
                    alive.append(inside)
                }
            }
            levelStart.append(boxes.count)
        }

        /// 0…65535 へ丸める。数でない値は 0 にする。
        private static func quantize(_ value: Float) -> UInt32 {
            guard value > 0 else { return 0 }
            return value < 65535 ? UInt32(value) : 65535
        }

        /// 下位 16 ビットを、1 ビットおきに広げる。
        private static func spread(_ value: UInt32) -> UInt32 {
            var bits = value & 0xFFFF
            bits = (bits | (bits << 8)) & 0x00FF_00FF
            bits = (bits | (bits << 4)) & 0x0F0F_0F0F
            bits = (bits | (bits << 2)) & 0x3333_3333
            bits = (bits | (bits << 1)) & 0x5555_5555
            return bits
        }

        private static func enclosing(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
            SIMD4(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
        }

        /// 後から凸でなくなった角を入れる。木は組み直さず、毎回見る列に置く。
        mutating func insert(_ node: Int) {
            looseSlot[node] = loose.count
            loose.append(node)
        }

        /// 角を外す。入っていなければ何もしない。
        mutating func remove(_ node: Int) {
            let looseIndex = looseSlot[node]
            if looseIndex >= 0 {
                let last = loose.removeLast()
                if last != node {
                    loose[looseIndex] = last
                    looseSlot[last] = looseIndex
                }
                looseSlot[node] = -1
                return
            }
            let index = slot[node]
            guard index >= 0, itemAlive[index] else { return }
            itemAlive[index] = false
            var position = index / Self.fanOut
            for level in 0..<(levelStart.count - 1) {
                alive[levelStart[level] + position] -= 1
                position /= Self.fanOut
            }
        }

        /// 三角形を耳でなくする角があるか。比べた回数を `comparisons` へ積む。
        func anyBlocks<Margin: EarMargin>(
            _ triangle: EarTriangle<Margin>, vertex: [Int], points: [SIMD2<Float>],
            comparisons: inout Int
        ) -> Bool {
            for node in loose
            where triangle.isBlocked(by: vertex[node], points: points, comparisons: &comparisons) {
                return true
            }
            guard !items.isEmpty else { return false }
            return anyBlocks(
                triangle, level: levelStart.count - 2, box: 0, vertex: vertex, points: points,
                comparisons: &comparisons)
        }

        private func anyBlocks<Margin: EarMargin>(
            _ triangle: EarTriangle<Margin>, level: Int, box: Int, vertex: [Int], points: [SIMD2<Float>],
            comparisons: inout Int
        ) -> Bool {
            let flat = levelStart[level] + box
            guard alive[flat] > 0, triangle.mayContainPoints(in: boxes[flat]) else { return false }
            let first = box * Self.fanOut
            if level == 0 {
                for index in first..<min(first + Self.fanOut, items.count) where itemAlive[index] {
                    if triangle.isBlocked(
                        by: vertex[items[index]], points: points, comparisons: &comparisons)
                    {
                        return true
                    }
                }
                return false
            }
            let childCount = levelStart[level] - levelStart[level - 1]
            for child in first..<min(first + Self.fanOut, childCount)
            where anyBlocks(
                triangle, level: level - 1, box: child, vertex: vertex, points: points,
                comparisons: &comparisons)
            {
                return true
            }
            return false
        }
    }
}
