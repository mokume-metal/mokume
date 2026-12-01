// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

// 周を太さのある帯でなぞる。**端と折れ目の規則は 1 つで、平面と立体が共有する** — 違うのは
// 点を帯や円板に変えるところだけである。骨が持つのは端と折れ目の規則、すなわち
// 「どこに帯を置き、どこを角として埋め、どこを端として仕上げるか」だけ。
//
// 平面の周は周の骨 (`strokeRing`) を、立体の周と稜線は網の骨 (`strokeNet`) を通る。立体では
// 画面で重なる点 (視線に沿う辺の両端) を何段でも 1 つの群にまとめて、群に 1 度だけ形を置く
// 必要があり (#1893)、それを持つのは網の骨だけにする。周は隣り合う点を辺で結んだ網で、網の骨は
// 周の骨と同じ端と折れ目の形を置く。
//
// 骨が 2 本あったころは、`strokeCap` / `strokeJoin` の扱いを平面だけ直しても
// `vertex(x, y, z)` を並べた形には届かなかった。**利用者からは同じ設定に見えるのに
// 絵だけが食い違う**うえ、台帳もその食い違いを写さない (立体の輪郭を通るシーンが
// 端も折れ目も既定のままだったため。覆いを足したのが [#890]、畳んだのが [#891])。
//
// [#890]: https://github.com/mokume-metal/mokume/issues/890
// [#891]: https://github.com/mokume-metal/mokume/issues/891
extension Canvas {

    /// 点の並びを輪郭としてなぞる骨。
    ///
    /// **点は添字で受け取る。** 立体は世界の座標と形自身の座標を対で連れ回すので、
    /// 座標そのものを骨へ渡せない。骨が決めるのは「どの添字を、帯・円板・正方形・折れ目の
    /// 形のどれにするか」だけで、点を形に変えるのは呼び出し側の閉包である。
    ///
    /// **曲線の刻みの継ぎ目は角ではない** ([#1409])。折れ目の形 (`strokeJoin`) を置かず、
    /// 形によらず円板で埋める。円板は両側の帯の縁に接するので、どれだけ急に曲がっても
    /// 隙間を残さず、帯の外へも出ない — 線は刻みの折れ線から太さの半分の内側を
    /// ちょうど塗る。角の形のほうの正方形は軸に沿っているので、斜めに走る曲線の継ぎ目に
    /// 置くと角が帯の外へ最大 (√2 − 1) × 太さ / 2 出て、縁が鋸の歯のように太っていた。
    /// 円板は正方形より三角形が多い (`strokeJoin(.round)` が払うのと同じ量) が、隣の刻みの
    /// 向きを要さないので、骨は点ごとの判断のまま保てる。
    ///
    /// 円板は両側の帯と重なり、刻みが太さの半分より細かければ 2 つ先の帯にも届く。骨は形を
    /// 重ねたまま渡し、平面の呼び出し側が、線に沿って太さ以内の先に置いた片との重なりを
    /// 引いて積む (`strokeOutline`・[#1536])。
    ///
    /// 利用者が置いた点 (`vertex`・曲線の終点・通過点) は刻みではなく、折れ目の形に従う。
    /// 扇の 3 つの角 (中心と弧の両端) は置いた点ではないので、刻みと同じく円板で埋める
    /// ([#1486] — 距離関数の経路が真の距離で丸く出すのに揃える)。
    ///
    /// [#1409]: https://github.com/mokume-metal/mokume/issues/1409
    /// [#1486]: https://github.com/mokume-metal/mokume/issues/1486
    /// [#1536]: https://github.com/mokume-metal/mokume/issues/1536
    /// [#1644]: https://github.com/mokume-metal/mokume/issues/1644
    ///
    /// - Parameters:
    ///   - count: 点の数
    ///   - isClosed: 周が閉じているか (閉じていれば最後の点から最初の点へも帯が要る)
    ///   - curveSteps: 点ごとに、折れ目の形によらず円板で埋めるか (曲線の刻みの点と扇の角)。
    ///     空ならどの点も角
    ///   - samePlace: 添字 2 つの点が同じ位置か。折れ目と端の向きを取る隣は、同じ位置の点を
    ///     飛ばして探す (長さ 0 の帯は向きを持たない)
    ///   - endSquare: 1 つ目の添字の点に、2 つ目の添字の点から離れる向き (線の向き) に
    ///     沿った正方形を置く (出っ張らせる端 — #1535)
    ///   - band: 添字 2 つを結ぶ帯を置く
    ///   - disc: 添字の点に円板を置く (丸い端点と丸い角・曲線の刻みの継ぎ目)
    ///   - square: 添字の点に正方形を置く (向きの無い点の四角い端点)
    ///   - corner: 1 つ目の添字の点に、2 つ目の添字の点から来て 3 つ目の添字の点へ出る
    ///     折れ目の形を置く (丸めない角・``joinRim(toward:_:half:join:)``)。矩形の削いだ角は、
    ///     平面の呼び出し側がここで削いだ形に差し替える (`strokeOutline`)
    func strokeRing(
        count: Int, isClosed: Bool, curveSteps: [Bool] = [],
        samePlace: (Int, Int) -> Bool = { _, _ in false },
        endSquare: (Int, Int) -> Void,
        band: (Int, Int) -> Void, disc: (Int) -> Void, square: (Int) -> Void,
        corner: (Int, Int, Int) -> Void
    ) {
        /// `index` から `step` (±1) の向きへたどって、`index` と同じ位置でない最初の点。
        /// 開いた周で端を越えるか、1 周しても見つからなければ `nil`。
        func distinct(from index: Int, step: Int) -> Int? {
            var probe = index
            for _ in 1..<max(count, 2) {
                probe += step
                if isClosed {
                    probe = (probe + count) % count
                } else if probe < 0 || probe >= count {
                    return nil
                }
                if !samePlace(probe, index) { return probe }
            }
            return nil
        }
        func join(at index: Int) {
            if index < curveSteps.count, curveSteps[index] { return disc(index) }
            // **向きは、同じ位置の点を飛ばした両隣から取る** ([#1644])。曲線で閉じる周の
            // 最後の点のように、隣が同じ位置だと帯の向きが決まらない。飛ばさないと、
            // 折れ目の形が軸に沿った正方形へ倒れて帯の外へ出る
            guard let previous = distinct(from: index, step: -1),
                let next = distinct(from: index, step: 1)
            else {
                // 開いた周の端と同じ位置の点は、端の形が埋める。閉じた周で全部の点が
                // 重なるときだけ、これまでどおり隣の点で置く
                guard isClosed else { return }
                return strokeJoinShape(
                    at: index, from: (index + count - 1) % count, to: (index + 1) % count,
                    disc: disc, corner: corner)
            }
            strokeJoinShape(at: index, from: previous, to: next, disc: disc, corner: corner)
        }
        func cap(at index: Int, awayFrom neighbor: Int?) {
            // 端の向きも、同じ位置の点を飛ばした隣から取る (出っ張らせる端の正方形・#1535)。
            // 全部の点が重なるときは、これまでどおり隣の点を渡す
            // **`Optional.map` に閉包を渡さない** (#2376)。main actor の閉包は、呼ぶたびに実行時の隔離の検査が入る
            let away: Int?
            if let neighbor {
                away = distinct(from: index, step: neighbor > index ? 1 : -1) ?? neighbor
            } else {
                away = nil
            }
            strokeCapShape(
                at: index, awayFrom: away, disc: disc, square: square, endSquare: endSquare)
        }

        // 点が 1 つだけなら、端点の形そのものを置く
        if count == 1 {
            cap(at: 0, awayFrom: nil)
            return
        }
        guard count >= 2 else { return }

        let segmentCount = isClosed ? count : count - 1
        for index in 0..<segmentCount {
            band(index, (index + 1) % count)
        }

        if isClosed {
            for index in 0..<count {
                join(at: index)
            }
        } else {
            for index in 1..<(count - 1) {
                join(at: index)
            }
            cap(at: 0, awayFrom: 1)
            cap(at: count - 1, awayFrom: count - 2)
        }
    }

    /// 辺の網を輪郭としてなぞる骨。立体の稜線と、立体の周 (隣り合う点を辺で結んだ網) がこれを
    /// 通る。保持した形を置くときの組み直しも同じくここを通る (``SolidStrokePiece``)。
    ///
    /// 周と同じ規則を網へ広げただけである — **点に 2 本以上の辺が来ればそこは折れ目、
    /// 1 本しか来なければ端**。周は全ての点に 2 本が来る網 (閉じた周) か、両端だけ
    /// 1 本の網 (開いた周) にあたる。
    ///
    /// 辺ごとに端を 2 つずつ置かないのは、同じ点へ集まる辺の数だけ円板が重なるから
    /// である。球の極には一周ぶんの経線が集まるが、置く円板は 1 枚で済む。
    ///
    /// **画面で重なる点は 1 点として形を置く** ([#1893])。画面で潰れた (長さがちょうど 0 の)
    /// 辺で結ばれた点を、何段続いても 1 つの群にまとめ、群の外へ出る辺だけを腕として数える。周の
    /// 骨が同じ位置の点を飛ばすのと同じ扱いを、画面での同じ位置へ延ばしたものである (世界で同じ
    /// 位置の点を結ぶ長さ 0 の辺も、画面での長さが 0 なので同じ群に入る)。形は腕の画面での向きの
    /// 数で決まり (``screenCorner(arms:origins:isEnd:join:cap:)``)、辺が 3 本以上集まる点も、
    /// 180° を越える間を挟む 2 本の折れ目になる ([#1889])。群には、いちばん手前の点 (奥行きが
    /// 等しければ小さい番号) の位置で 1 度だけ置く — 奥の点に置くと、透視で群の点の間にある
    /// 不透明な面に隠れる。
    ///
    /// **骨は片の重なりを引かない。** 帯と折れ目・端の形は重ねたまま積む。立体の線 (``Canvas/strokeSolidRing``・
    /// ``Canvas/strokeSolidEdges(of:mesh:)``) の重なりは、1 つの図形の線全体を型板で 1 回だけ混ぜることで
    /// 絵に出さない ([ADR-0046])。
    ///
    /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
    /// [#1889]: https://github.com/mokume-metal/mokume/issues/1889
    /// [#1893]: https://github.com/mokume-metal/mokume/issues/1893
    ///
    /// - Parameters:
    ///   - count: 点の数
    ///   - edges: 点の添字の対。同じ辺が 2 度現れないこと
    ///   - curveSteps: 点ごとに、折れ目の形によらず円板で埋めるか (曲線の刻みの点・``strokeRing(count:isClosed:curveSteps:samePlace:endSquare:band:disc:square:corner:)``
    ///     と同じ)。空ならどの点も角。群の点がすべて刻みの点のときだけ円板で、端の点や利用者の角が
    ///     重なればそちらの規則に従う
    ///   - samePoint: 添字 2 つの点が世界で同じ位置か。同じ位置の点から出た腕は、同じ点から出た
    ///     腕として数える (``screenCorner(arms:origins:isEnd:join:cap:)``)。周で同じ位置の点を
    ///     続けて置いたときに当たる
    ///   - depth: 添字の点の奥行き (視点からの、視線に沿った距離)。群の形を置く点を選ぶ
    ///   - toward: 1 つ目の添字の点から 2 つ目の添字の点へ、画面で進む向き (長さ 1)。画面での
    ///     長さがちょうど 0 なら `nil` (潰れた辺)
    ///   - endSquare: 1 つ目の添字の点に、2 つ目の添字の点から離れる向きに沿った正方形を置く
    ///   - band: 添字 2 つを結ぶ帯を置く
    ///   - disc: 添字の点に円板を置く
    ///   - square: 添字の点に画面の軸に沿った正方形を置く (向きの無い点の四角い端点)
    ///   - corner: 1 つ目の添字の点に、2 本の腕の折れ目の形を置く。腕は (出る点, 向こうの点) の
    ///     添字の対で、出る点は 1 つ目の添字の点と画面で重なる
    func strokeNet(
        count: Int, edges: [(Int, Int)], curveSteps: [Bool] = [],
        samePoint: (Int, Int) -> Bool = { _, _ in false },
        depth: (Int) -> Float = { _ in 0 },
        toward: (Int, Int) -> SIMD2<Float>?,
        endSquare: (Int, Int) -> Void,
        band: (Int, Int) -> Void, disc: (Int) -> Void, square: (Int) -> Void,
        corner: (Int, (Int, Int), (Int, Int)) -> Void
    ) {
        // 点ごとの隣 (辺の順・`SolidStrokeNet` と同じ並べ方)。辺ごとの画面での向きは 1 度だけ
        // 求め、逆向きの腕は符号を返して使う — 向きの式は 2 点を入れ替えるとちょうど符号が反る
        // (`screenNormal` の外積と差)。画面で潰れた辺で結ばれた点は 1 つの群へまとめる
        var starts = [Int](repeating: 0, count: count + 1)
        for (a, b) in edges {
            starts[a + 1] += 1
            starts[b + 1] += 1
        }
        for index in 0..<count { starts[index + 1] += starts[index] }
        var cursor = Array(starts.dropLast())
        var links = [(far: Int, edge: Int, sign: Float)](repeating: (0, 0, 1), count: starts[count])
        var directions: [SIMD2<Float>?] = []
        directions.reserveCapacity(edges.count)
        var parents = Array(0..<count)
        func root(_ index: Int) -> Int {
            var index = index
            while parents[index] != index {
                parents[index] = parents[parents[index]]
                index = parents[index]
            }
            return index
        }
        for (edge, (a, b)) in edges.enumerated() {
            band(a, b)
            links[cursor[a]] = (b, edge, 1)
            cursor[a] += 1
            links[cursor[b]] = (a, edge, -1)
            cursor[b] += 1
            let direction = toward(a, b)
            directions.append(direction)
            if direction == nil {
                let (rootA, rootB) = (root(a), root(b))
                // 群の根は小さい番号の点 (形を置く点は、下で手前の点を選ぶ)
                if rootA != rootB { parents[max(rootA, rootB)] = min(rootA, rootB) }
            }
        }
        // 群の点 (番号の順)。1 点だけの群がほとんどなので、2 点以上の群だけを並べる
        var members: [Int: [Int]] = [:]
        for index in 0..<count where starts[index + 1] > starts[index] {
            let center = root(index)
            if center != index || members[center] != nil { members[center, default: [center]].append(index) }
        }
        var arms: [(origin: Int, far: Int)] = []
        var towards: [SIMD2<Float>] = []
        var origins: [Int] = []
        // 群の点 (形を置く点が先頭)。点ごとに配列を作らず、使い回す (#2376)
        var group: [Int] = []
        for groupRoot in 0..<count where starts[groupRoot + 1] > starts[groupRoot] && root(groupRoot) == groupRoot {
            // 群の外へ出る辺が腕。群の代表、続けて残りの点を番号の順に、その中は辺の順に並べる
            // (GPU の骨の `solidStrokeCornerShape` と同じ並べ方)
            arms.removeAll(keepingCapacity: true)
            towards.removeAll(keepingCapacity: true)
            origins.removeAll(keepingCapacity: true)
            // 群の点を `group` に並べる。形を置く点が先頭で、残りは番号の順
            group.removeAll(keepingCapacity: true)
            var center = groupRoot
            if let list = members[groupRoot] {
                // **形は群のいちばん手前の点に置く** (奥行きが等しければ小さい番号)。奥の点に置くと、
                // 透視で群の点の間にある不透明な面に隠れる
                center = list[0]
                for member in list.dropFirst() where depth(member) < depth(center) { center = member }
                group.append(center)
                for member in list where member != center { group.append(member) }
            } else {
                group.append(groupRoot)
            }
            // 曲線の刻みの継ぎ目は角ではない。折れ目の形によらず円板で埋める (#1409)。群の点が
            // **すべて**刻みの点のときだけで、端の点や利用者の角が重なれば、そちらの規則に従う
            var onlyCurveSteps = true
            for point in group where !(point < curveSteps.count && curveSteps[point]) {
                onlyCurveSteps = false
                break
            }
            if onlyCurveSteps {
                disc(center)
                continue
            }
            var isEnd = false
            for origin in group {
                if starts[origin + 1] - starts[origin] == 1 { isEnd = true }
                // 世界で同じ位置の点は同じ点として数える。群の中で最初に出てくる同じ位置の点の番号
                var same = origin
                for candidate in group where samePoint(candidate, origin) {
                    same = candidate
                    break
                }
                for link in links[starts[origin]..<starts[origin + 1]] where root(link.far) != groupRoot {
                    guard let direction = directions[link.edge] else { continue }
                    arms.append((origin, link.far))
                    towards.append(direction * link.sign)
                    origins.append(same)
                }
            }
            let shape = Self.screenCorner(
                arms: towards, origins: origins, isEnd: isEnd, join: style.strokeJoin, cap: style.strokeCap)
            switch shape {
            case .nothing: continue
            case .disc: disc(center)
            case .square: square(center)
            case .endSquare(let arm): endSquare(center, arms[arm].far)
            case .rim(let first, let second): corner(center, arms[first], arms[second])
            }
        }
    }

    /// 折れ目を埋める。
    ///
    /// 帯は線分ごとに独立して置くので、曲がったところに楔形の隙間が空く。そこを
    /// 埋める形が角の形である。丸める角は円板で、丸めない角 (`miter` / `bevel`) は
    /// **そこで出会う 2 本の帯の向きと太さだけで決まる形** (``joinRim(toward:_:half:join:)``)
    /// で埋める ([#1644])。形自身の座標軸にも画面の軸にも依らないので、回して描いても
    /// 形が変わらず、一直線に並べた点では何も置かない。かつては軸に沿った正方形で埋めて
    /// いて、斜めに一直線に並べた点で角が帯の外へ出ていた。
    ///
    /// 矩形の直角の角は、`bevel` なら呼び出し側 (`strokeOutline`) が同じ形の削いだ角に
    /// 差し替える (#1506)。重なる所は平面の呼び出し側が引いて積む (`strokeOutline`・#1536)
    /// ので、半透明の線でも角だけ濃くはならない。
    ///
    /// [#1644]: https://github.com/mokume-metal/mokume/issues/1644
    private func strokeJoinShape(
        at index: Int, from previous: Int, to next: Int, disc: (Int) -> Void,
        corner: (Int, Int, Int) -> Void
    ) {
        switch style.strokeJoin {
        case .round:
            disc(index)
        case .bevel, .miter:
            corner(index, previous, next)
        }
    }

    /// 丸めない折れ目の形の周。**角からのずれ**を、角のすぐ内側の点・1 本目の帯の外側の縁の
    /// 角・(尖りか 2 つの切り口)・2 本目の帯の外側の縁の角の順に並べる ([#1644])。凸多角形で、
    /// 角は周の内にある。
    ///
    /// 形は、2 本の帯の外側の縁を延ばして交わる点 (尖り) までの凧形を、角から
    /// k × 太さの半分の所で**二等分線に垂直に切った**ものである。`bevel` は k = 1、
    /// `miter` は k = √2 で、どちらも鋭い角で伸びすぎない。k = √2 は直角の尖りの長さで、
    /// 直角の `miter` は切られずに尖り、矩形の尖った角と一致する。`bevel` は矩形の削いだ角
    /// (#1506・`kFormJoinBevel`) と同じ削ぎ方を、任意の角度へ延ばしたものである。
    ///
    /// - 尖りが切る線より角の側にあるときは、切らずに尖りを置く (周は 3 点)。尖りは
    ///   `(外 1 + 外 2) × half / (1 + cos)` で求める。`miter` なら曲がる角が 90° 以下で
    ///   そうなる。直角では cos がちょうど 0 なので、軸に沿った矩形の角は、以前の正方形の
    ///   角と同じ値になる
    /// - そうでなければ、2 本の外側の縁を切る線に届く所まで延ばした 2 点を置く (周は 4 点)
    /// - 一直線 (2 つの向きが真反対) なら隙間は無いので、空を返す
    /// - **同じ向きへ折り返す角 (180°・`vertex(A); vertex(B); vertex(A)`) は、帯の先に
    ///   k × 太さの半分だけ延ばした長方形になる。** 尖りは無限に遠いので、両方の外側の縁
    ///   (帯の両側) を切る線まで延ばした形で、折り返しに近づく角の形の極限と一致する
    ///   (どちら回りに近づいても同じ)。出っ張りを出さない形を選ぶと、179° と 180° で形が
    ///   飛ぶ。向きの丸め方で出っ張りが出たり消えたりしないよう、cos は −1…1 に締める
    ///   (ADR-0039 決定 1・回しても形が変わらない)
    ///
    /// 外側の縁の角 (周の 2 つ目と最後) は、帯の縁の角と同じ値になる。帯と同じく
    /// `(-向き.y, 向き.x) × half` の形で求めるので、平面では帯の角と 1 ビットも違わない。
    ///
    /// - Parameters:
    ///   - first: 角から 1 本目の帯の向こうの点へ向かう、長さ 1 の向き
    ///   - second: 角から 2 本目の帯の向こうの点へ向かう、長さ 1 の向き
    ///   - half: 太さの半分
    nonisolated static func joinRim(
        toward first: SIMD2<Float>, _ second: SIMD2<Float>, half: Float, join: StrokeJoin
    ) -> JoinRim {
        let inward = first + second
        guard inward != .zero else { return JoinRim() }
        // 外側の縁の法線は、二等分線の外向き (−inward) の側を向く。同じ向きへ折り返す
        // (法線が inward と直交する) ときは、1 本目が左・2 本目が右へ分かれる
        var outer1 = SIMD2(-first.y, first.x)
        if dot(outer1, inward) > 0 { outer1 = -outer1 }
        var outer2 = SIMD2(second.y, -second.x)
        if dot(outer2, inward) > 0 { outer2 = -outer2 }
        // 長さ 1 の向きどうしでも、丸めで 1 を僅かに越えうる。越えたまま使うと、同じ向きへ
        // 折り返す角 (cos = −1) で平方根が数でなくなる
        let cosine = min(max(dot(outer1, outer2), -1), 1)
        let edge1 = outer1 * half
        let edge2 = outer2 * half
        // 切る線は角から k × half。尖りまでの距離は half × √(2 / (1 + cos)) なので、尖りが
        // 切る線より手前なのは cos ≥ 2 / k² − 1 のとき (`miter` で 0・`bevel` で 1)
        let reach: Float = join == .bevel ? 1 : Float(2).squareRoot()
        let sharpest: Float = join == .bevel ? 1 : 0
        // 角のすぐ内側の点。角そのものを周に入れると、角の点は帯の端と折れ目の形の境に
        // しか乗らず、角がちょうど画素の中心に来たとき、どの三角形にも入らないことがある
        // (帯の端の辺の途中に乗る T 字の継ぎ目になる)。内へ half / 64 だけ引いた点を
        // 周に入れれば角は形の内に入る。引いた所は両側の帯の重なりの中なので、塗る所は変わらない
        let inner = inward * (half / 64 / (inward.x * inward.x + inward.y * inward.y).squareRoot())
        if cosine >= sharpest {
            let tip = (outer1 + outer2) * (half / (1 + cosine))
            return JoinRim(inner, edge1, tip, edge2)
        }
        let halfCosine = ((1 + cosine) / 2).squareRoot()
        let halfSine = ((1 - cosine) / 2).squareRoot()
        let extent = half * (reach - halfCosine) / halfSine
        return JoinRim(inner, edge1, edge1 - first * extent, edge2 - second * extent, edge2)
    }

    /// 折れ目の形の周 (``joinRim(toward:_:half:join:)``)。高々 5 点を固定長で持ち、角ごとに配列を確保しない (#4253)。
    nonisolated struct JoinRim: RandomAccessCollection {
        private var points = InlineArray<5, SIMD2<Float>>(repeating: .zero)
        private(set) var count = 0

        /// 空の周 (一直線の角)。
        init() {}

        /// 尖りを置く周 (角のすぐ内側・1 本目の縁の角・尖り・2 本目の縁の角)。
        init(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>) {
            points[0] = a
            points[1] = b
            points[2] = c
            points[3] = d
            count = 4
        }

        /// 切り口を置く周 (尖りの代わりに 2 つの切り口)。
        init(
            _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>, _ e: SIMD2<Float>
        ) {
            self.init(a, b, c, d)
            points[4] = e
            count = 5
        }

        var startIndex: Int { 0 }
        var endIndex: Int { count }

        subscript(position: Int) -> SIMD2<Float> {
            precondition(position >= 0 && position < count, "a join rim has \(count) points: \(position)")
            return points[position]
        }
    }

    /// 端を仕上げる。
    ///
    /// **出っ張らせる端の正方形は、線の向きに沿って置く** ([#1535])。帯と合わせて、線を
    /// 太さの半分だけ延ばした長方形になる — 距離関数の経路 (`line`) と同じ形である。
    /// 軸に沿って置いていた頃は、斜めの線で端が菱形に張り出していた。
    /// 向きの無い点 (`neighbor` が `nil`) の四角い端は、軸に沿った正方形のまま。
    ///
    /// [#1535]: https://github.com/mokume-metal/mokume/issues/1535
    ///
    /// - Parameter neighbor: 端の隣の点の添字。孤立した点なら `nil`
    private func strokeCapShape(
        at index: Int, awayFrom neighbor: Int?, disc: (Int) -> Void, square: (Int) -> Void,
        endSquare: (Int, Int) -> Void
    ) {
        switch (style.strokeCap, neighbor) {
        case (.square, .some):
            return  // 線の長さちょうどで切る
        case (.round, _):
            disc(index)
        case (.project, .some(let neighbor)):
            endSquare(index, neighbor)
        case (.square, .none), (.project, .none):
            square(index)
        }
    }
}

// 平面の輪郭。骨に差し込むのは「点 → 帯の 4 隅」「点 → 円板の周」「点 → 正方形の 4 隅」
// 「角と両隣 → 折れ目の形の周」だけで、太さは形自身の座標のまま足して、変換は置くときに
// 1 度だけ掛ける。
extension Canvas {

    /// 周を太さのある帯でなぞる。
    ///
    /// **矩形の直角の角は、`bevel` なら削いだ角で埋める** (#1506)。距離関数の経路と同じ
    /// 線で削ぐので、`shader()` や `texture()` を足して三角形の経路へ落ちても角の形が
    /// 変わらない。閉じた周の `square` は折れ目からしか呼ばれないので、端の形には及ばない。
    ///
    /// **片どうしの重なりは、型板で 1 回だけ混ぜるか、引いて積む** ([#1536]・[#1562]・[#3579])。帯・折れ目の
    /// 形・端の形・刻みの円板は互いに重なるので、そのまま混ぜると半透明の線や下地を読む混ぜ方で、重なった所
    /// だけが 2〜3 回混ざって濃くなる。その場で引く線は片を重ねたまま積み、1 つの図形
    /// (``strokingOneFigure(_:)``) の線全体を型板で 1 回だけ混ぜる (``stencilsFlatStroke``)。自己交差も
    /// 1 回になる。保持する形の記録も引かずに積み、置くときに図形ごとに型板の区間へ入れる (#3580)。
    /// 型板に載せない線 (畳む雛形・1 つの領域として引ける輪郭・図形の外で引く線) は、先に置いた片との差を
    /// 積んで、形も塗る領域も変えずに 1 回だけ混ぜる (``StrokeCarving``)。重ねても絵が変わらない線
    /// (``strokeOverlapsShow`` が偽) は、引かずにこれまでどおり積む。
    ///
    /// **保持する形の記録の間は、1 つの領域として引ける輪郭を重ねて積んだ線に、引く素材 (``CarvedStroke``)
    /// を添える** ([#1829]・[#1920]・``StrokeRange``)。保持した形は置くときに半透明の色を掛けられ、
    /// そのとき重ねて積んだ片は角と継ぎ目で濃くなるからである。**引くのは、半透明の色を
    /// 掛けて置くとき最初の 1 度だけ** — 記録のときは素材を組んだところで止める。掛けない形は、
    /// 今までどおり重ねて積んだ頂点を置き、引く費用を払わない。
    ///
    /// **描く画素で 1 画素より細い片は、列 (行) が帯を切る長さが整数になる太さへ広げ、太さの割合を
    /// 被覆として断片の後で掛ける** (#2172) ([#1637]・``ThinStroke``・``thinOutline(_:weight:placedBy:)``)。細さは
    /// 片ごとに、線の向きに垂直に測る。保持する形の記録では置くときに判断し、畳みの雛形は
    /// 鍵が持つ置き場所の変換で判断する。
    ///
    /// **円板 (丸い端・丸い折れ目・曲線の刻み) の周は、画面に出る半径で刻む** ([#1645])。
    /// 拡大した線の丸い端が三角形に近くなっていた。分割数は、いまの変換の拡大率
    /// (``splitScale(of:)``) から決める。変換を掛けずに積む雛形 (``FlatKey/discSegments``) は、
    /// 鍵が持つ数を `discSegments` で受け取る。
    ///
    /// [#1536]: https://github.com/mokume-metal/mokume/issues/1536
    /// [#1562]: https://github.com/mokume-metal/mokume/issues/1562
    /// [#1637]: https://github.com/mokume-metal/mokume/issues/1637
    /// [#1645]: https://github.com/mokume-metal/mokume/issues/1645
    /// [#1829]: https://github.com/mokume-metal/mokume/issues/1829
    /// [#1920]: https://github.com/mokume-metal/mokume/issues/1920
    /// [#3579]: https://github.com/mokume-metal/mokume/issues/3579
    func strokeOutline(_ outline: Outline, discSegments: Int? = nil) {
        // 輪郭 1 つ (破線なら片のすべて) が 1 つの図形。原始形の外周と穴を引くときは、呼ぶ側が
        // 外側で包む (``strokingOneFigure(_:)``)
        strokingOneFigure {
            // 破線なら、輪郭を片に刻んで 1 つずつ引く ([#2835])。閉じた輪郭は一周して始点へ戻る
            if let dash = style.strokeDash, let pieces = dashedPieces(of: outline, by: dash)
            {
                return strokeDashedPieces(pieces, discSegments: discSegments)
            }
            strokeSolidOutline(outline, discSegments: discSegments)
        }
    }

    /// `build` が積む平面の線を、**1 つの図形**として型板で 1 回だけ混ぜる ([ADR-0046]・[#3579])。
    ///
    /// 図形の単位は原始形 1 つ — `beginShape` の外周と穴とそれぞれの破線の片、基本図形なら輪郭 1 つ
    /// (破線の片のすべて) である。**入れ子は外側が勝つ** — 原始形を包む ``emitStroke`` の中で呼ばれる
    /// ``strokeOutline(_:discSegments:)`` は、新しい図形を始めない。
    ///
    /// 型板に載せる片 (``stencilsFlatStroke``) を積んだ図形だけが、終わりに区間を残す
    /// (``noteFlatStrokeSection(from:)``)。
    ///
    /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
    /// [#3579]: https://github.com/mokume-metal/mokume/issues/3579
    func strokingOneFigure(_ build: () -> Void) {
        guard flatStrokeFigure == nil else { return build() }
        // 図形の番号は始まりの頂点の番号 (記録の中で一意・``StrokeRange/figure``)。列の切れ目で `start` が
        // 動いても番号は動かさない
        flatStrokeFigure = (start: vertices.count, stenciled: false, id: vertices.count)
        build()
        guard let figure = flatStrokeFigure else { return }
        flatStrokeFigure = nil
        if figure.stenciled { noteFlatStrokeSection(from: figure.start) }
    }

    /// 図形の頂点を、開いている平面の列の区間として覚える (``flatStrokeStencilSections``)。列の頭より前の
    /// 頂点 (図形の途中で閉じた列の分) は数えない。
    func noteFlatStrokeSection(from start: Int) {
        noteFlatStrokeSection(start..<vertices.count)
    }

    /// 頂点の区間 `range` を、開いている平面の列の区間として覚える (保持した形を置く口も使う・#3580)。
    ///
    /// 覚える前に、区間の片を被覆 1 の片が先になるよう並べ替える (``putFullCoverageFirst(in:)``)。
    func noteFlatStrokeSection(_ range: Range<Int>) {
        guard openSource == .flat, openFlat == nil else { return }
        let section = max(range.lowerBound, openFlatRunStart)..<range.upperBound
        guard !section.isEmpty else { return }
        putFullCoverageFirst(in: section)
        flatStrokeStencilSections.append(section)
    }

    /// 型板の区間 `section` の頂点を、**被覆 1 の片を先に、被覆 < 1 の片を後に、それぞれ元の順のまま**並べ替える
    /// (#4034)。被覆の区間 (``coverageSpans``) も付け直す。
    ///
    /// 型板は同じ画素に先に積んだ片を残す。被覆の違う片が混ざる図形 (一様でない拡大で一部の帯だけが細い) で
    /// 細い片が先に印を付けると、後から来る被覆 1 の片が落ち、交わる所の濃さが片を書いた順で変わる。被覆 1 の片が
    /// 先なら、交わる所には太い片が残る。細い片の被覆は持ち上げない。
    ///
    /// 分けるのは被覆の値 (``coverageSpans`` に載るか) である。広げた細い帯でも、被覆がちょうど 1 になるもの
    /// (``widenedBand(_:along:)`` で太さが帯を切る長さと一致する向き) は、被覆 1 の片として先に積む。
    ///
    /// 被覆 1 の頂点が被覆 < 1 の頂点の後に無ければ (被覆が全部同じ図形を含む) 何も動かさない。被覆は片ごとに
    /// 付けてあり、片の三角形は続いて積むので、被覆の区間の境目で割っても三角形は割れない。
    func putFullCoverageFirst(in section: Range<Int>) {
        Self.putFullCoverageFirst(in: section, vertices: &vertices, coverageSpans: &coverageSpans)
    }

    /// ``putFullCoverageFirst(in:)`` の本体。頂点の並び `vertices` と、その被覆の区間 `coverageSpans` (番号の順に
    /// 並び、重ならない) を書き換える。
    static func putFullCoverageFirst(
        in section: Range<Int>, vertices: inout [ShapeVertex], coverageSpans: inout [CoverageSpan]
    ) {
        // 区間に掛かる最初の被覆の区間 (被覆の区間は番号の順に並び、重ならない)
        var low = 0
        var high = coverageSpans.count
        while low < high {
            let middle = (low + high) / 2
            if coverageSpans[middle].range.upperBound <= section.lowerBound { low = middle + 1 } else { high = middle }
        }
        var end = low
        while end < coverageSpans.count, coverageSpans[end].range.lowerBound < section.upperBound { end += 1 }
        guard low < end else { return }
        func clipped(_ index: Int) -> Range<Int> {
            coverageSpans[index].range.clamped(to: section)
        }
        // 最初の細い頂点から区間の終わりまでが細い頂点で埋まっていれば、被覆 1 の頂点は全部その前にある
        var cursor = clipped(low).lowerBound
        var fullAfterThin = false
        for index in low..<end {
            let span = clipped(index)
            if span.lowerBound > cursor {
                fullAfterThin = true
                break
            }
            cursor = span.upperBound
        }
        guard fullAfterThin || cursor < section.upperBound else { return }

        // 被覆 1 の頂点 (被覆の区間の間) を先に、被覆の区間の頂点を後に、1 つの並びへ詰める
        var reordered: [ShapeVertex] = []
        reordered.reserveCapacity(section.count)
        cursor = section.lowerBound
        for index in low..<end {
            let span = clipped(index)
            reordered.append(contentsOf: vertices[cursor..<span.lowerBound])
            cursor = span.upperBound
        }
        reordered.append(contentsOf: vertices[cursor..<section.upperBound])
        let fullCount = reordered.count
        for index in low..<end { reordered.append(contentsOf: vertices[clipped(index)]) }
        vertices.replaceSubrange(section, with: reordered)

        // 区間の外へはみ出す被覆の区間 (前後の図形の細い片と続いてまとまったもの) は、境目で割って外の分を残す。
        // 後ろへはみ出す区間は、区間の終わりへ移した同じ被覆の頂点と続くので、また 1 つにまとまる
        var spans: [CoverageSpan] = []
        spans.reserveCapacity(end - low + 1)
        let head = coverageSpans[low]
        if head.range.lowerBound < section.lowerBound {
            spans.append(CoverageSpan(range: head.range.lowerBound..<section.lowerBound, value: head.value))
        }
        var at = section.lowerBound + fullCount
        for index in low..<end {
            let count = clipped(index).count
            CoverageSpan.note(coverageSpans[index].value, in: at..<(at + count), to: &spans)
            at += count
        }
        let tail = coverageSpans[end - 1]
        if tail.range.upperBound > section.upperBound {
            CoverageSpan.note(tail.value, in: section.upperBound..<tail.range.upperBound, to: &spans)
        }
        coverageSpans.replaceSubrange(low..<end, with: spans)
    }

    /// 平面の線を型板に載せるか — 載せるなら、片を引かずに重ねて積み、図形の線全体を 1 回だけ混ぜる
    /// ([ADR-0046]・[#3579])。
    ///
    /// 載せるのは、図形の中で (``strokingOneFigure(_:)``) その場で引く線 (``takesFlatStrokeSection``) のうち、
    /// 重なりが絵に出るもの (``strokeOverlapsShow``) である。置き換える線 (`replace`) は、被覆 1 の片を重ねても
    /// 同じ値を書くので載せない (立体の線と同じ・#3577 の条件 6 と #3579 の条件 5 の差し替え)。描く画素で
    /// 1 画素より細い片を持つ輪郭は、被覆 1 未満の片が重なると濃くなるので、**色と混ぜ方によらず**載せる
    /// (``strokeSolidOutline(_:discSegments:)``・[#1948]。#2185 の決定 D を平面へ延ばした)。
    ///
    /// 次は載せず、これまでどおり片の重なりを引いて積む (``StrokeCarving``):
    ///
    /// - 畳む雛形 (`buildingFlatTemplate`)。置き場所ごとに色と変換が掛かり、区間を置き場所ごとに切れない
    ///   ([#3580])。保持する形の記録 (`recordingShape`) もここでは載せないが、1 つの領域として引けない輪郭は
    ///   引かずに積み、置くときに区間へ入れる (``Canvas/place(_:of:at:carved:)``)
    /// - 1 つの領域として引ける輪郭 (``Outline/strokesAsOneRegion`` — 矩形・楕円・弧・辺の交差しない
    ///   四角)。引き算で既に線全体が 1 回になるので、約束は同じ。被覆の違う片が混ざる輪郭も、型板と同じく被覆 1 の
    ///   片を先に引く (``StrokeCarving`` の `carvingOrder`・#4034)。畳める形の雛形と同じ積み方に揃う
    ///   (``strokeOutlineAsStyled(_:discSegments:)``)。破線の片はこの印を持たないので型板に載る
    ///
    /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
    /// [#1948]: https://github.com/mokume-metal/mokume/issues/1948
    /// [#3579]: https://github.com/mokume-metal/mokume/issues/3579
    /// [#3580]: https://github.com/mokume-metal/mokume/issues/3580
    var stencilsFlatStroke: Bool {
        takesFlatStrokeSection && strokeOverlapsShow
    }

    /// いま引く平面の線が、型板の区間に入りうるか — 図形の中で (``strokingOneFigure(_:)``)、その場で引く
    /// (畳む雛形でも保持する形の記録でもない) 線である。入れるかは、太い線は ``stencilsFlatStroke``、細い
    /// 線は色によらずここだけで決める。
    var takesFlatStrokeSection: Bool {
        flatStrokeFigure != nil && !buildingFlatTemplate && !recordingShape
    }

    /// 輪郭を実線で引く。破線の片 1 つも、ここで引く (``strokeDashedPieces(_:discSegments:)``)。
    func strokeSolidOutline(_ outline: Outline, discSegments: Int? = nil) {
        // 丸い周は線に垂直に広げる (``widensAcrossTheLine(_:placedBy:)``・#3863)
        guard let matrix = thinStrokeMatrix,
            let thin = thinOutline(
                outline, weight: style.strokeWeight, placedBy: matrix, snapped: !buildingFlatTemplate,
                acrossTheLine: widensAcrossTheLine(outline, placedBy: matrix))
        else { return strokeOutlineAsStyled(outline, discSegments: discSegments) }
        // 相似な置き場所の矩形は、重ならない額縁の片で組む。畳んだ雛形 (頂点段で広げ直す) と同じ積み方に
        // 揃え、畳むかどうかで頂点の数も絵も変えない (#3733・``thinRectFrame(_:placedBy:)``)
        if let frame = thinRectFrame(outline, placedBy: matrix) { return appendThinRectFrame(frame) }
        // 細い片を持つ輪郭は、被覆が 1 未満の片が重なるので、色によらず型板に載せて重ねて積むか、
        // 引いて積む (#1948)。1 つの領域として引ける輪郭は、太い線と同じく引き算のまま (畳む雛形と揃える)。
        // 片は描く画素の空間で組み (``thinCarving(_:thin:)``)、円板の周もその空間の半径で刻む。
        // この分割数は使わない
        let stenciled = takesFlatStrokeSection && !outline.strokesAsOneRegion
        if stenciled { flatStrokeFigure?.stenciled = true }
        strokeCarved(
            outline, half: style.strokeWeight / 2, chamfers: [], thin: thin, discSegments: 0,
            stacked: stenciled)
    }

    /// いまの線の設定のまま、周を帯でなぞる (細い線の補いは ``strokeOutline(_:)`` が当てる)。
    private func strokeOutlineAsStyled(_ outline: Outline, discSegments given: Int?) {
        let half = style.strokeWeight / 2
        let points = outline.points
        let chamfers = style.strokeJoin == .bevel ? outline.cornerDiagonals : []
        let start = vertices.count
        let overlaps = strokeOverlapsShow
        // 円板の分割数は、輪郭ごとに 1 度だけ決める。保持する形の記録の間も、いまの変換 (記録の
        // 中で書いた拡大) で決める — 置くときの拡大は、置くときに刻み直す (``ThinStrokeRecipe``)
        //
        // **畳みの鍵が持つ数が 0 なのは、鍵が「円板を置かない」と言った印である。** 円板を置く輪郭が
        // 来たら、鍵の規則 (``strokePlacesDiscs(pointCount:isClosed:hasJoinCurveSteps:cap:join:)``) が
        // 骨とずれている。円板が黙って消えないよう、いまの変換から決める数へ倒す
        let discSegments: Int
        if let given, given >= 3 {
            discSegments = given
        } else {
            assert(
                given == nil || !outline.placesDiscs(cap: style.strokeCap, join: style.strokeJoin),
                "the key said this outline places no discs, but it does")
            discSegments = discSplitMemo.count(
                forRadius: half, scale: Self.splitScale(of: flatTransform.matrix))
        }
        // 型板に載せる線は、片を引かずに重ねて積む。重なりは型板が落とす (``stencilsFlatStroke``)。
        // **1 つの領域として引ける輪郭は、引き算のまま型板に載せない** — 引き算で既に 1 回になる。
        // 畳める形 (矩形・楕円・弧) は雛形が引き算で積むので、1 つ目を直に描くときも同じ積み方にして、
        // 畳むかどうかで頂点の数も絵も変えない (``draw(folding:at:outline:)``)。描く呼び出しも増やさない
        let stenciled = stencilsFlatStroke && !outline.strokesAsOneRegion
        if stenciled { flatStrokeFigure?.stenciled = true }
        // **保持する形の記録も、1 つの領域として引けない輪郭は引かずに積む** (#3580)。置く側が、重なりが
        // 絵に出る置き方のときに型板の区間へ入れる (``Canvas/place(_:of:at:carved:)``)
        let stacks = stenciled || (recordingShape && !outline.strokesAsOneRegion)
        if overlaps, !stacks {
            strokeCarved(
                outline, half: half, chamfers: chamfers, thin: nil, discSegments: discSegments)
        } else {
            strokeRing(
                count: points.count, isClosed: outline.isClosed, curveSteps: outline.curveSteps,
                samePlace: { points[$0] == points[$1] },
                endSquare: { appendSquare(at: points[$0], awayFrom: points[$1], half: half) },
                band: { appendBand(points[$0], points[$1], half: half) },
                disc: { appendDisc(at: points[$0], half: half, segments: discSegments) },
                square: { appendSquare(at: points[$0], half: half) },
                corner: { index, previous, next in
                    guard index < chamfers.count else {
                        return appendJoin(
                            at: points[index], from: points[previous], to: points[next], half: half)
                    }
                    appendChamferedCorner(at: points[index], outward: chamfers[index], half: half)
                })
        }
        // 記録の間は寄せられないので、積んだ区間を覚える (`recordedStrokeRanges`)
        if recordingShape, vertices.count > start {
            // 引かずに積んだ線のうち、`replace` は三角形の経路 (被覆 1) では下地を読まないので、重ねても
            // 半透明のまま同じ色になる (縁に被覆を持つ細い線の帯は下地を残すが、重ねた分は 2 回目も同じ式・#3111)。残りの `blend` / `lightest` / `darkest` は、半透明の色を掛けて
            // 置かれると 2 回目で寄っていくので、引く素材を持っておく。点 1 つの輪郭は
            // 端の形が 1 枚だけで、重なる相手が無いので持たない
            //
            // **引く素材を持つのは、1 つの領域として引ける輪郭だけ** (#3580)。ほかの輪郭は、半透明の色を
            // 掛けて置かれると型板で 1 回だけ混ぜる
            let carved: CarvedStroke? =
                !overlaps && style.blendMode != .replace && points.count > 1 && outline.strokesAsOneRegion
                ? CarvedStroke(
                    recipe: carveRecipe(
                        outline, half: half, thin: nil, transform: flatTransform, color: style.stroke,
                        uv: whiteUV, discSegments: discSegments))
                : nil
            // 描く画素での細さと、置いた後の大きさでの刻みは、置くときに決める。組み直す素材を
            // 添える (#1637・#1645)。円板を置く輪郭だけが、円板の分割数を覚える。**積み方も覚える**
            // — 刻み直すときも、記録のときの積み方に合わせる (``ThinStrokeRecipe/recordedCarved``)
            let thin = ThinStrokeRecipe(
                outline: outline, weight: style.strokeWeight, cap: style.strokeCap,
                join: style.strokeJoin, color: style.stroke, transform: flatTransform, uv: whiteUV,
                discSegments: outline.placesDiscs(cap: style.strokeCap, join: style.strokeJoin)
                    ? discSegments : 0,
                recordedCarved: overlaps && !stacks, carvesWhenTinted: carved != nil)
            recordedStrokeRanges.append(
                StrokeRange(
                    start..<vertices.count, carved: carved, thin: thin, figure: flatStrokeFigure?.id,
                    stacked: !outline.strokesAsOneRegion))
        }
    }

    /// 保持した形の輪郭を、記録のときと同じ積み方 (片を重ねたまま) で組み直した頂点。
    ///
    /// 片の形は、引いて積むときと同じ式の組み立て (`appendBand` ほかの静的な口) で作り、三角形へ
    /// 割る (``strokeOutlineAsStyled(_:discSegments:)`` が溜め場へ積む割り方と同じ: 凸多角形は最初の
    /// 点からの扇、円板は中心からの扇)。**溜め場へ積む口を通さない** — 三角形 1 つごとの口に
    /// 分岐を足すと、直に描く線がすべて遅くなる。割り方が積む口とずれていないことは、拡大しない
    /// とき記録した頂点と 1 ビットも違わないこと (`ScaledDiscTests`) が見る。
    ///
    /// 変換は記録のときのもの (入れ子なら外側の置き場所の行列も合成したもの) で、半画素寄せは
    /// 記録のときと同じく掛けない (置くときに掛かる)。
    func stackedVertices(
        _ outline: Outline, recipe: ThinStrokeRecipe, discSegments: Int
    ) -> [ShapeVertex] {
        let half = recipe.weight / 2
        let points = outline.points
        let chamfers = recipe.join == .bevel ? outline.cornerDiagonals : []
        let placing = recipe.transform
        var built: [ShapeVertex] = []
        func put(_ point: SIMD2<Float>) {
            built.append(
                ShapeVertex(
                    position: placing.placed(x: point.x, y: point.y), uv: recipe.uv,
                    color: recipe.color))
        }
        /// 凸多角形を、最初の点からの扇に割る
        func fan(_ polygon: [SIMD2<Float>]) {
            guard polygon.count >= 3 else { return }
            for index in 2..<polygon.count {
                put(polygon[0])
                put(polygon[index - 1])
                put(polygon[index])
            }
        }
        // 端と折れ目の形は、いまの設定から読む。記録のときの形へ入れ替えて、戻す
        let saved = (style.strokeCap, style.strokeJoin)
        style.strokeCap = recipe.cap
        style.strokeJoin = recipe.join
        strokeRing(
            count: points.count, isClosed: outline.isClosed, curveSteps: outline.curveSteps,
            samePlace: { points[$0] == points[$1] },
            endSquare: { index, neighbor in
                var polygon: [SIMD2<Float>] = []
                Self.appendSquare(at: points[index], awayFrom: points[neighbor], half: half, to: &polygon)
                fan(polygon)
            },
            band: { a, b in
                var polygon: [SIMD2<Float>] = []
                Self.appendBand(points[a], points[b], half: half, to: &polygon)
                fan(polygon)
            },
            disc: { index in
                // 円板は中心からの扇 (周の最後の点から最初の点へ閉じる)
                let center = points[index]
                let rim = discRim(half: half, segments: discSegments)
                for offset in rim.indices {
                    put(center)
                    put(center + rim[offset])
                    put(center + rim[(offset + 1) % rim.count])
                }
            },
            square: { index in
                var polygon: [SIMD2<Float>] = []
                Self.appendSquare(at: points[index], half: half, to: &polygon)
                fan(polygon)
            },
            corner: { index, previous, next in
                var polygon: [SIMD2<Float>] = []
                if index < chamfers.count {
                    Self.appendChamferedCorner(
                        at: points[index], outward: chamfers[index], half: half, to: &polygon)
                } else {
                    Self.appendJoin(
                        at: points[index], from: points[previous], to: points[next], half: half,
                        join: recipe.join, to: &polygon)
                }
                fan(polygon)
            })
        (style.strokeCap, style.strokeJoin) = saved
        return built
    }

    /// 引く素材だけを組む。**引くのは、頂点を読むとき** (``CarveRecipe/vertices()``)。保持した
    /// 形を半透明の色で最初に置くとき (``CarvedStroke``) と、置いた後に細くなる輪郭を組み直す
    /// とき (``thinVertices(_:placedBy:cache:stroke:)``) に使う。端と折れ目の形はいまの設定から読む。
    ///
    /// 円板の分割数 `discSegments` は、画面に出る半径で決めた数 (#1645)。**既定値を置かない** —
    /// 渡し忘れが、拡大を見ない分割へ黙って倒れる。細い線を補う片は描く画素の空間で組むので、
    /// この数を使わない (0 を渡す)。
    func carveRecipe(
        _ outline: Outline, half: Float, thin: ThinOutline?, transform: Transform,
        color: LinearRGBA, uv: SIMD2<Float>, discSegments: Int
    ) -> CarveRecipe {
        if let thin {
            let (carving, offset) = thinCarving(outline, thin: thin)
            return CarveRecipe(
                carving: carving, offset: offset, transform: transform, color: color, uv: uv,
                inverse: thin.inverse)
        }
        let chamfers = style.strokeJoin == .bevel ? outline.cornerDiagonals : []
        let (carving, offset) = makeCarving(
            outline, half: half, chamfers: chamfers, discSegments: discSegments)
        return CarveRecipe(
            carving: carving, offset: offset, transform: transform, color: color, uv: uv)
    }

    /// 線の片の重なりが絵に出るか — 出るなら、その場で引く線は型板で 1 回だけ混ぜ (``stencilsFlatStroke``)、
    /// 型板に載せない線は片の重なりを引いて積む。**出ないのは、重ねて混ぜても同じ色になる線だけ** —
    /// 組み込みの断片で、不透明の色を `blend` / `lightest` / `darkest` で置くか、`replace` で
    /// 置き換える線である。
    ///
    /// 次のときは、いまの色によらず出るものとして扱う:
    ///
    /// - `shader()` が効いている。断片が出す不透明度は分からない
    /// - 畳みの雛形を積んでいる。雛形は白で積み、色は置き場所ごとに掛かる
    ///
    /// **引いて積むと、不透明の絵も縁の画素が動きうる。** 切り口の頂点は単精度で求めるので、
    /// 縁から 1/1000 画素ほどの所に中心が乗る画素は、塗られるかが入れ替わりうる。重ねても
    /// 絵が変わらない線は引かないので、この揺れは引いた線にしか出ない。
    ///
    /// 保持する形の記録は、**積み方を記録したときの色で決める**。記録の間も引いて積むと、
    /// 不透明のまま置く (いちばんよくある) 形の縁が動く。1 つの領域として引ける輪郭は、置くときに
    /// 半透明の色を掛ける (``Placement/fill``) 形のために引く素材も持ち、置くときに引く
    /// (``StrokeRange``・#1829)。ほかの輪郭は記録のときに引かずに積み、置くときに同じ分け方
    /// (``overlapsShow(blendMode:shaded:alpha:)``) で型板の区間に入れる (#3580)。
    var strokeOverlapsShow: Bool {
        buildingFlatTemplate
            || Self.overlapsShow(
                blendMode: style.blendMode, shaded: currentShader != nil, alpha: style.stroke.alpha)
    }

    /// 線の片の重なりが絵に出るか (``strokeOverlapsShow`` の分け方)。保持した形を置くときも、記録の色と
    /// 置き場所の色を掛けた不透明度 (`alpha`) で同じ分け方をする (#3580)。
    static func overlapsShow(blendMode: BlendMode, shaded: Bool, alpha: Float) -> Bool {
        if shaded { return true }
        switch blendMode {
        case .replace: return false
        // 不透明なら、明るいほう・暗いほうを採る混ぜ方も 2 回目で値が変わらない
        // (`mokume_composite` の `max(s, d)` / `min(s, d)`)。半透明なら 2 回目で寄っていく
        case .blend, .lightest, .darkest: return alpha < 1
        case .add, .subtract, .difference, .exclusion, .multiply, .screen: return true
        }
    }

    /// 片を集め、先に置いた片との重なりを引いて積む (``StrokeCarving``)。
    ///
    /// 片の形は重ねて積むとき (`appendBand` ほか) と同じ式で組む。残りは扇に割る (要の選び方は
    /// ``StrokeCarving/carved(_:)``)。
    ///
    /// 置き場所ぶんずらした周は、ずらす前の周で引いてから置き場所を足す (``Outline/unmoved``)。
    /// 畳んだ雛形と同じ座標で引くので、畳むかどうかで頂点の数が変わらない。
    ///
    /// 細い片を補うとき (`thin`) は、片を描く画素の空間で組んで形自身の座標へ戻し
    /// (``thinCarving(_:thin:)``)、片の被覆を積んだ頂点に付ける (``noteCoverage(_:in:)``・#1637)。
    ///
    /// `stacked` なら引かずに積む (``StrokeCarving/stacked(_:)``)。型板に載せた細い片が使う — 重なりは
    /// 型板が落とす (#1948)。
    private func strokeCarved(
        _ outline: Outline, half: Float, chamfers: [SIMD2<Float>], thin: ThinOutline?,
        discSegments: Int, stacked: Bool = false
    ) {
        // `Optional.map` に閉包を渡さない — 点ごとに隔離の実行時検査を払う (#1779)
        let carving: StrokeCarving
        let offset: SIMD2<Float>
        if let thin {
            (carving, offset) = thinCarving(outline, thin: thin)
        } else {
            (carving, offset) = makeCarving(
                outline, half: half, chamfers: chamfers, discSegments: discSegments)
        }
        let place = PiecePlacer(
            inverse: thin?.inverse ?? matrix_identity_float2x2, mapsBack: thin != nil, offset: offset,
            stroke: strokePlacer)
        func emit(
            _ polygon: [SIMD2<Float>], _ range: Range<Int>, _ hub: SIMD2<Float>?, _ coverage: Float
        ) {
            let start = vertices.count
            defer { noteCoverage(coverage, in: start..<vertices.count) }
            // 要の無い扇は 3 点から三角形になる。積むものが無ければ下準備も通さない
            guard hub != nil || range.count >= 3, beginFlatTriangles(readsUV: false) else { return }
            Self.pushPieceFan(
                into: &vertices, polygon, range, hub: hub, place: place, color: style.stroke,
                uv: whiteUV)
        }
        if stacked { carving.stacked(emit) } else { carving.carved(emit) }
    }

    /// 片を描画先へ写す置き方 (細い片なら形自身の座標へ戻し、置き場所ぶんずらして ``StrokePlacer`` で写す)。
    private struct PiecePlacer {
        let inverse: simd_float2x2
        let mapsBack: Bool
        let offset: SIMD2<Float>
        let stroke: StrokePlacer

        func callAsFunction(_ point: SIMD2<Float>) -> SIMD2<Float> {
            let moved = (mapsBack ? inverse * point : point) + offset
            return stroke(x: moved.x, y: moved.y)
        }
    }

    /// 片 1 つを扇に割って積む。`hub` が無ければ最初の点を要にする。
    private static func pushPieceFan(
        into vertices: inout [ShapeVertex], _ polygon: [SIMD2<Float>], _ range: Range<Int>,
        hub: SIMD2<Float>?, place: PiecePlacer, color: LinearRGBA, uv: SIMD2<Float>
    ) {
        guard let hub else {
            let first = place(polygon[range.lowerBound])
            var previous = place(polygon[range.lowerBound + 1])
            for index in (range.lowerBound + 2)..<range.upperBound {
                let current = place(polygon[index])
                pushTriangle(into: &vertices, first, previous, current, color: color, uv: uv)
                previous = current
            }
            return
        }
        let center = place(hub)
        let first = place(polygon[range.lowerBound])
        var previous = first
        for index in (range.lowerBound + 1)..<range.upperBound {
            let current = place(polygon[index])
            pushTriangle(into: &vertices, center, previous, current, color: color, uv: uv)
            previous = current
        }
        pushTriangle(into: &vertices, center, previous, first, color: color, uv: uv)
    }

    /// 片を集める。引くのは ``StrokeCarving/carved(_:)`` が行い、集めた値は Canvas の状態を
    /// 読まないので、直ちに引いても (``strokeCarved(_:half:chamfers:)``) 後で引いても
    /// (``CarveRecipe``) 結果は同じである。
    private func makeCarving(
        _ outline: Outline, half: Float, chamfers: [SIMD2<Float>], discSegments: Int
    ) -> (carving: StrokeCarving, offset: SIMD2<Float>) {
        let (points, offset) = outline.unmoved ?? (outline.points, SIMD2<Float>(0, 0))
        var carving = StrokeCarving(
            points: points, isClosed: outline.isClosed, weight: half * 2,
            wholeOutline: outline.strokesAsOneRegion)
        let join = style.strokeJoin
        strokeRing(
            count: points.count, isClosed: outline.isClosed, curveSteps: outline.curveSteps,
            samePlace: { points[$0] == points[$1] },
            endSquare: { index, neighbor in
                carving.addPoint(index) {
                    Self.appendSquare(at: points[index], awayFrom: points[neighbor], half: half, to: &$0)
                }
            },
            band: { a, b in
                carving.addBand(segment: a) { Self.appendBand(points[a], points[b], half: half, to: &$0) }
            },
            disc: { index in
                let center = points[index]
                // 円板の周は、置く円板があるときだけ引く (控えが効く・``discRim(half:segments:)``)
                let rim = discRim(half: half, segments: discSegments)
                carving.addPoint(index) { polygon in
                    for offset in rim { polygon.append(center + offset) }
                }
            },
            square: { index in
                carving.addPoint(index) { Self.appendSquare(at: points[index], half: half, to: &$0) }
            },
            corner: { index, previous, next in
                carving.addPoint(index) { polygon in
                    guard index < chamfers.count else {
                        return Self.appendJoin(
                            at: points[index], from: points[previous], to: points[next],
                            half: half, join: join, to: &polygon)
                    }
                    Self.appendChamferedCorner(
                        at: points[index], outward: chamfers[index], half: half, to: &polygon)
                }
            })
        return (carving, offset)
    }

    // 片の周 (形自身の座標) を積む。式は重ねて積むとき (`appendBand` ほか) と 1 つずつ同じで、
    // ずらしていない周なら、引かれなかった頂点は変換の後も 1 ビットも変わらない

    /// 帯の 4 隅。長さ 0 の線分は帯を持たない。
    private static func appendBand(
        _ a: SIMD2<Float>, _ b: SIMD2<Float>, half: Float, to polygon: inout [SIMD2<Float>]
    ) {
        let delta = b - a
        let length = (delta.x * delta.x + delta.y * delta.y).squareRoot()
        guard length > 0 else { return }
        let normal = SIMD2(-delta.y / length * half, delta.x / length * half)
        polygon.append(SIMD2(a.x + normal.x, a.y + normal.y))
        polygon.append(SIMD2(b.x + normal.x, b.y + normal.y))
        polygon.append(SIMD2(b.x - normal.x, b.y - normal.y))
        polygon.append(SIMD2(a.x - normal.x, a.y - normal.y))
    }

    /// 線の向きに沿った正方形の 4 隅。向きが決まらなければ軸に沿った正方形。
    private static func appendSquare(
        at center: SIMD2<Float>, awayFrom from: SIMD2<Float>, half: Float,
        to polygon: inout [SIMD2<Float>]
    ) {
        let delta = center - from
        let length = (delta.x * delta.x + delta.y * delta.y).squareRoot()
        guard length > 0 else { return appendSquare(at: center, half: half, to: &polygon) }
        let along = delta / length * half
        let across = SIMD2(-along.y, along.x)
        polygon.append(SIMD2(center.x - along.x - across.x, center.y - along.y - across.y))
        polygon.append(SIMD2(center.x + along.x - across.x, center.y + along.y - across.y))
        polygon.append(SIMD2(center.x + along.x + across.x, center.y + along.y + across.y))
        polygon.append(SIMD2(center.x - along.x + across.x, center.y - along.y + across.y))
    }

    /// 軸に沿った正方形の 4 隅。
    private static func appendSquare(
        at center: SIMD2<Float>, half: Float, to polygon: inout [SIMD2<Float>]
    ) {
        polygon.append(SIMD2(center.x - half, center.y - half))
        polygon.append(SIMD2(center.x + half, center.y - half))
        polygon.append(SIMD2(center.x + half, center.y + half))
        polygon.append(SIMD2(center.x - half, center.y + half))
    }

    /// 折れ目の形の周 (``joinRim(toward:_:half:join:)``)。一直線なら何も積まない。帯の向きが
    /// 決まらない (隣が同じ位置) ときは、軸に沿った正方形へ倒す。
    private static func appendJoin(
        at corner: SIMD2<Float>, from previous: SIMD2<Float>, to next: SIMD2<Float>,
        half: Float, join: StrokeJoin, to polygon: inout [SIMD2<Float>]
    ) {
        guard let rim = joinOffsets(at: corner, from: previous, to: next, half: half, join: join)
        else { return appendSquare(at: corner, half: half, to: &polygon) }
        for offset in rim { polygon.append(corner + offset) }
    }

    /// 角から両隣への向きを求めて、折れ目の形の周のずれを返す。向きが決まらなければ `nil`。
    ///
    /// 向きは帯 (`appendBand`) と同じく、差を長さで割って求める。帯の法線は
    /// `(-差.y / 長さ × half, 差.x / 長さ × half)` で、ここから出る外側の縁の角は、その
    /// 符号を変えたものか、そのものになる。
    fileprivate static func joinOffsets(
        at corner: SIMD2<Float>, from previous: SIMD2<Float>, to next: SIMD2<Float>,
        half: Float, join: StrokeJoin
    ) -> JoinRim? {
        let back = previous - corner
        let ahead = next - corner
        let backLength = (back.x * back.x + back.y * back.y).squareRoot()
        let aheadLength = (ahead.x * ahead.x + ahead.y * ahead.y).squareRoot()
        guard backLength > 0, aheadLength > 0, backLength.isFinite, aheadLength.isFinite else {
            return nil
        }
        return joinRim(
            toward: SIMD2(back.x / backLength, back.y / backLength),
            SIMD2(ahead.x / aheadLength, ahead.y / aheadLength), half: half, join: join)
    }

    /// 削いだ角の五角形 (角と、外側の 4 分の 1 の縁)。
    private static func appendChamferedCorner(
        at corner: SIMD2<Float>, outward: SIMD2<Float>, half: Float, to polygon: inout [SIMD2<Float>]
    ) {
        let cut = (Float(2).squareRoot() - 1) * half
        polygon.append(corner)
        polygon.append(SIMD2(corner.x + outward.x * half, corner.y + 0))
        polygon.append(SIMD2(corner.x + outward.x * half, corner.y + outward.y * cut))
        polygon.append(SIMD2(corner.x + outward.x * cut, corner.y + outward.y * half))
        polygon.append(SIMD2(corner.x + 0, corner.y + outward.y * half))
    }

    /// 輪郭の頂点を描画先へ写す。**画面で (+0.5, +0.5) 画素寄せる** ([ADR-0039] 決定 2)。
    ///
    /// 塗りの縁は整数の座標で画素の境目に乗り、線の中心は画素の中心に乗る約束で、
    /// 寄せるのは「線である」ことだけを理由にする。寄せは**最後の変換が決まる場所で
    /// 1 回だけ**行う — ここで決まらない 2 つは寄せない:
    ///
    /// - 畳む雛形を積んでいる間 (`buildingFlatTemplate`): 置き場所ごとに変換が違うので、
    ///   頂点関数が置いた後に寄せる (`shapeVertexMain`)
    /// - 保持する形を記録している間 (`recordingShape`): 置くときに行列を掛けた直後に寄せる
    ///   (`Canvas.place(_:of:at:)`)
    ///
    /// [ADR-0039]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0039-pixel-grid-and-edge-antialiasing.md
    func strokePoint(x: Float, y: Float) -> SIMD2<Float> { strokePlacer(x: x, y: y) }

    /// いまの ``strokePoint(x:y:)`` の写し方。**変換と寄せるかを 1 度だけ読む** — 頂点ごとに読むと、
    /// 置き方の控え (``currentFlatView``) を頂点ごとに写す。三角形を積む間、変換も 2 つの旗も変わらない。
    var strokePlacer: StrokePlacer {
        StrokePlacer(transform: flatTransform, shifts: !(buildingFlatTemplate || recordingShape))
    }

    /// 輪郭の頂点を描画先へ写す (``strokePoint(x:y:)``)。`shifts` なら画面で (+0.5, +0.5) 画素寄せる。
    struct StrokePlacer {
        let transform: Transform
        let shifts: Bool

        func callAsFunction(x: Float, y: Float) -> SIMD2<Float> {
            let placed = transform.placed(x: x, y: y)
            return shifts ? placed + 0.5 : placed
        }
    }

    /// 線分 1 本を帯にする。
    private func appendBand(_ a: SIMD2<Float>, _ b: SIMD2<Float>, half: Float) {
        let delta = b - a
        let length = (delta.x * delta.x + delta.y * delta.y).squareRoot()
        guard length > 0 else { return }
        let normal = SIMD2(-delta.y / length * half, delta.x / length * half)
        let place = strokePlacer
        let p1 = place(x: a.x + normal.x, y: a.y + normal.y)
        let p2 = place(x: b.x + normal.x, y: b.y + normal.y)
        let p3 = place(x: b.x - normal.x, y: b.y - normal.y)
        let p4 = place(x: a.x - normal.x, y: a.y - normal.y)
        appendStrokeQuad(p1, p2, p3, p4)
    }

    /// 4 隅を 2 つの三角形 (1-2-3・1-3-4) として、線の色で積む。下準備は 1 度だけ通す。
    private func appendStrokeQuad(
        _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>
    ) {
        guard beginFlatTriangles(readsUV: false) else { return }
        Self.pushQuad(into: &vertices, a, b, c, d, color: style.stroke, uv: whiteUV)
    }

    private static func pushQuad(
        into vertices: inout [ShapeVertex], _ a: SIMD2<Float>, _ b: SIMD2<Float>,
        _ c: SIMD2<Float>, _ d: SIMD2<Float>, color: LinearRGBA, uv: SIMD2<Float>
    ) {
        pushTriangle(into: &vertices, a, b, c, color: color, uv: uv)
        pushTriangle(into: &vertices, a, c, d, color: color, uv: uv)
    }

    /// 線の向きに沿った正方形を置く (出っ張らせる端 — #1535)。
    ///
    /// **正方形は 2 通りある。** 線の端 (`strokeCap(.project)`) はこちらで、線の向きに沿って
    /// 置く — 帯と合わせて線を太さの半分だけ延ばした形になり、距離関数の経路の `line` と
    /// 揃う。向きの無い点の四角い端は、形の座標の軸に沿った `appendSquare(at:half:)` の
    /// ままである。丸めない折れ目は、2 本の帯の向きから決まる `appendJoin` で埋める (#1644)。
    ///
    /// 向きは形自身の座標で `from` から `center` へ向かう向きで、帯の向きと同じ座標で
    /// 取るので、変換を掛けた後も帯と揃う。長さ 0 (隣が同じ位置) で向きが決まらない
    /// ときは、軸に沿った正方形へ倒す。
    private func appendSquare(
        at center: SIMD2<Float>, awayFrom from: SIMD2<Float>, half: Float
    ) {
        let delta = center - from
        let length = (delta.x * delta.x + delta.y * delta.y).squareRoot()
        guard length > 0 else { return appendSquare(at: center, half: half) }
        let along = delta / length * half
        let across = SIMD2(-along.y, along.x)
        let place = strokePlacer
        let a = place(x: center.x - along.x - across.x, y: center.y - along.y - across.y)
        let b = place(x: center.x + along.x - across.x, y: center.y + along.y - across.y)
        let c = place(x: center.x + along.x + across.x, y: center.y + along.y + across.y)
        let d = place(x: center.x - along.x + across.x, y: center.y - along.y + across.y)
        appendStrokeQuad(a, b, c, d)
    }

    /// 円板の周のずれ。半径 `half` の円を、一周で `segments` 個に刻む。
    ///
    /// **周のずれは太さと分割数ごとに 1 度だけ求める** (#1785)。曲線 (`curveVertex` /
    /// `bezierVertex`) の点はどれも円板で継ぐので、1 区間で分割数ぶん置かれる。1 本の線を描く間は
    /// 太さも分割数も変わらないので、直前の 1 件を控えておけば、三角関数と配列の確保を円板ごとに
    /// 払わずに済む。点は中心にずれを足すだけなので、値は変わらない
    /// (``arcOffsets(radiusX:radiusY:from:sweep:fullTurn:)``)。
    ///
    /// **3 未満は多角形にならない。** 円板を置かない印 (0) を持つ鍵へ、円板を置く輪郭が来る
    /// (規則がずれた) と、円板が 1 点に潰れて黙って消える。開発のビルドでは止め、製品では拡大を
    /// 見ない分割数 (拡大率 1) へ倒す。
    private func discRim(half: Float, segments requested: Int) -> [SIMD2<Float>] {
        assert(requested >= 3, "a disc needs at least 3 segments: \(requested)")
        let segments =
            requested >= 3 ? requested : Self.segmentCount(forRadius: half, scale: 1)
        if let cached = discOffsets, cached.half == half, cached.segments == segments {
            return cached.offsets
        }
        let offsets = Self.arcOffsets(
            radiusX: half, radiusY: half, from: 0, sweep: 2 * .pi, fullTurn: segments)
        discOffsets = (half, segments, offsets)
        return offsets
    }

    /// 円板を置く (丸い端点と丸い角)。周の分割数は、呼ぶ側が画面に出る半径で決めて渡す
    /// ([#1645]・``strokeOutline(_:discSegments:)``)。
    ///
    /// [#1645]: https://github.com/mokume-metal/mokume/issues/1645
    private func appendDisc(at center: SIMD2<Float>, half: Float, segments: Int) {
        let offsets = discRim(half: half, segments: segments)
        guard !offsets.isEmpty, beginFlatTriangles(readsUV: false) else { return }
        Self.pushDisc(
            into: &vertices, at: center, offsets: offsets, place: strokePlacer, color: style.stroke,
            uv: whiteUV)
    }

    /// 円板を中心を要にした扇として積む。`offsets` は空でない。
    private static func pushDisc(
        into vertices: inout [ShapeVertex], at center: SIMD2<Float>, offsets: [SIMD2<Float>],
        place: StrokePlacer, color: LinearRGBA, uv: SIMD2<Float>
    ) {
        let hub = place(x: center.x, y: center.y)
        let firstPoint = center + offsets[0]
        var previous = place(x: firstPoint.x, y: firstPoint.y)
        for offset in offsets.dropFirst() {
            let point = center + offset
            let current = place(x: point.x, y: point.y)
            pushTriangle(into: &vertices, hub, previous, current, color: color, uv: uv)
            previous = current
        }
        let first = place(x: firstPoint.x, y: firstPoint.y)
        pushTriangle(into: &vertices, hub, previous, first, color: color, uv: uv)
    }

    /// 丸めない折れ目の形を置く (``joinRim(toward:_:half:join:)``・#1644)。周の最初の点
    /// (角のすぐ内側) を要にした扇に割る。一直線なら何も置かない。帯の向きが決まらない (隣が同じ位置) ときは、
    /// 軸に沿った正方形へ倒す。
    private func appendJoin(
        at corner: SIMD2<Float>, from previous: SIMD2<Float>, to next: SIMD2<Float>, half: Float
    ) {
        guard
            let rim = Self.joinOffsets(
                at: corner, from: previous, to: next, half: half, join: style.strokeJoin)
        else { return appendSquare(at: corner, half: half) }
        guard rim.count >= 3, beginFlatTriangles(readsUV: false) else { return }
        Self.pushJoin(
            into: &vertices, at: corner, rim: rim, place: strokePlacer, color: style.stroke,
            uv: whiteUV)
    }

    /// 折れ目の形を、周の最初の点を要にした扇として積む。`rim` は 3 点以上。
    private static func pushJoin(
        into vertices: inout [ShapeVertex], at corner: SIMD2<Float>, rim: JoinRim,
        place: StrokePlacer, color: LinearRGBA, uv: SIMD2<Float>
    ) {
        let hub = place(x: corner.x + rim[0].x, y: corner.y + rim[0].y)
        var previousPoint = place(x: corner.x + rim[1].x, y: corner.y + rim[1].y)
        for index in 2..<rim.count {
            let offset = rim[index]
            let current = place(x: corner.x + offset.x, y: corner.y + offset.y)
            pushTriangle(into: &vertices, hub, previousPoint, current, color: color, uv: uv)
            previousPoint = current
        }
    }

    /// 正方形を置く (向きの無い点の四角い端点)。
    private func appendSquare(at center: SIMD2<Float>, half: Float) {
        let place = strokePlacer
        let a = place(x: center.x - half, y: center.y - half)
        let b = place(x: center.x + half, y: center.y - half)
        let c = place(x: center.x + half, y: center.y + half)
        let d = place(x: center.x - half, y: center.y + half)
        appendStrokeQuad(a, b, c, d)
    }

    /// 矩形の直角の角を、45° で削いで埋める (#1506)。
    ///
    /// 削ぐ線は角から太さの半分だけ離れた所を通り、`outward · (p − corner) = √2 · half`
    /// で表せる。距離関数の経路 (`Shapes.metal` の `kFormJoinBevel`) と同じ線である。
    ///
    /// **埋めるのは角の外側の 4 分の 1 だけ** — 角から外向きに `half` の正方形を、削ぐ線で
    /// 落とした五角形。残りは両側の帯が覆うので、帯と合わせた和は距離関数の経路の
    /// 八角形にちょうど一致する。正方形全体を削ぐと、辺が太さの (2 − √2) / 2 倍より短い
    /// 矩形で、内側の半分が向かいの角の削ぐ線の外へはみ出す。
    ///
    /// - Parameter outward: 角の外向きの対角 (各成分 ±1)
    private func appendChamferedCorner(
        at corner: SIMD2<Float>, outward: SIMD2<Float>, half: Float
    ) {
        let cut = (Float(2).squareRoot() - 1) * half
        let place = strokePlacer
        let hub = place(x: corner.x, y: corner.y)
        let offsets: InlineArray<4, SIMD2<Float>> = [
            SIMD2(outward.x * half, 0),
            SIMD2(outward.x * half, outward.y * cut),
            SIMD2(outward.x * cut, outward.y * half),
            SIMD2(0, outward.y * half),
        ]
        var rim = InlineArray<4, SIMD2<Float>>(repeating: .zero)
        for index in offsets.indices {
            rim[index] = place(x: corner.x + offsets[index].x, y: corner.y + offsets[index].y)
        }
        guard beginFlatTriangles(readsUV: false) else { return }
        Self.pushFan(into: &vertices, hub: hub, rim: rim, color: style.stroke, uv: whiteUV)
    }

    /// 要 `hub` から周 `rim` の隣り合う 2 点へ三角形を張る (閉じない扇)。
    private static func pushFan(
        into vertices: inout [ShapeVertex], hub: SIMD2<Float>, rim: InlineArray<4, SIMD2<Float>>,
        color: LinearRGBA, uv: SIMD2<Float>
    ) {
        for index in 0..<(rim.count - 1) {
            pushTriangle(into: &vertices, hub, rim[index], rim[index + 1], color: color, uv: uv)
        }
    }
}
