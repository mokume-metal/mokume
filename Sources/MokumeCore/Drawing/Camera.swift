// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

/// どこから、どう見るか。**視点 (どこから・どこを見て・どちらが上か) と投影の組**。
///
/// 値なので、作って持ち回して、あとから当て直せる。視点はシーンの記述なので
/// フレームを越えない ([ADR-0021] 決定 4) — つまり**状態としてしか持てないと、
/// 複数の視点を切り替える書き方ができない**。値で持てる形にしてあるのはそのためで、
/// 初期化のときに作っておいて毎フレーム当てる、という書き方が成り立つ。
///
/// [ADR-0021]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0021-solid-space-and-frame-assembly.md
public nonisolated struct Camera: Equatable, Sendable {

    /// どう写すか。
    public enum Projection: Equatable, Sendable {
        /// 遠くのものほど小さく写す。
        ///
        /// - Parameters:
        ///   - fieldOfView: 縦方向の画角 (ラジアン)。
        ///   - aspect: 横 ÷ 縦の比。キャンバスの縦横比と違えると、立体は伸びて写る。**立体の線の太さは
        ///     伸びず、画面の画素のまま**である。
        ///   - near: 手前の面までの距離。これより手前は写らない。
        ///   - far: 奥の面までの距離。これより奥は写らない。
        case perspective(fieldOfView: Float, aspect: Float, near: Float, far: Float)

        /// 距離によらず同じ大きさで写す。
        ///
        /// 範囲は**視点から見た座標**で与える。`top` と `bottom` は画面の上端・下端を
        /// 指す — 縦軸が下向きなので `top` のほうが数として小さくなる
        /// ([ADR-0021] 決定 1 の「画面の側を正とする」)。範囲の横 ÷ 縦をキャンバスの縦横比と違えると、
        /// 立体は伸びて写る。**立体の線の太さは伸びず、画面の画素のまま**である。
        case orthographic(
            left: Float, right: Float, bottom: Float, top: Float, near: Float, far: Float)

        /// 遠くのものほど小さく写す。写す範囲を、**手前の面 (`near`) の上の 4 つの端**で与える。
        ///
        /// 範囲の真ん中が視線の上に無くてもよく、画面の一部だけを大きく写したり、横に並べた複数の画面へ 1 つの
        /// 場面を分けて写したりできる。範囲が視線の上下・左右で対称なら
        /// ``perspective(fieldOfView:aspect:near:far:)`` と同じ写り方になる。`top` と `bottom` は
        /// ``orthographic(left:right:bottom:top:near:far:)`` と同じく画面の上端・下端を指し、縦軸が下向きなので
        /// `top` のほうが数として小さくなる。範囲の横 ÷ 縦をキャンバスの縦横比と違えると、立体は伸びて写る。
        /// **立体の線の太さは伸びず、画面の画素のまま**である。
        case frustum(
            left: Float, right: Float, bottom: Float, top: Float, near: Float, far: Float)
    }

    /// 見る位置 (世界の座標)。
    public var eye: Vector3
    /// 見ている先 (世界の座標)。
    public var center: Vector3
    /// どちらを上とするか。
    public var up: Vector3
    /// どう写すか。
    public var projection: Projection

    public init(
        eye: Vector3, center: Vector3, up: Vector3, projection: Projection
    ) {
        self.eye = eye
        self.center = center
        self.up = up
        self.projection = projection
    }

    // MARK: - 既定

    /// 既定の画角 (縦方向・ラジアン)。
    static let defaultFieldOfView: Float = .pi / 3

    /// 面がちょうど収まる距離。
    ///
    /// 既定の視点はここに置く。だから何も指定せずに置いた立体は**画素の大きさで
    /// 見える** — `box(120)` は 120 画素の箱として出る ([ADR-0021] 決定 1)。
    static func fittingDistance(height: Float) -> Float {
        (height / 2) / RuntimeMath.tan(defaultFieldOfView / 2)
    }

    /// 面がちょうど収まる位置から、面の正面を見る視点。
    ///
    /// **投影の既定値もここから導く。** 「よくある固定値」で決めると既定の視点と
    /// 噛み合わず、何も指定せずに置いた被写体が隅へ寄る・奥が切れる。
    static func fitting(width: Float, height: Float) -> Camera {
        let distance = fittingDistance(height: height)
        return Camera(
            eye: Vector3(SIMD3(width / 2, height / 2, distance)),
            center: Vector3(SIMD3(width / 2, height / 2, 0)),
            up: Vector3(SIMD3(0, 1, 0)),
            projection: defaultPerspective(width: width, height: height))
    }

    /// 既定の透視投影。手前と奥の面は、面がちょうど収まる距離から導く。
    static func defaultPerspective(width: Float, height: Float) -> Projection {
        let distance = fittingDistance(height: height)
        return .perspective(
            fieldOfView: defaultFieldOfView, aspect: width / height,
            near: distance / 10, far: distance * 10)
    }

    /// 既定の平行投影。範囲は視点を中心に面 1 枚ぶん。
    ///
    /// この選び方だと、**奥行き 0 に置いたものが平面の図形とぴったり重なる** —
    /// 透視投影の既定と同じ性質で、既定どうしが噛み合っていることの現れである。
    static func defaultOrthographic(width: Float, height: Float) -> Projection {
        let distance = fittingDistance(height: height)
        // 縦軸は下向きなので、画面の上端が -height/2、下端が +height/2 になる
        return .orthographic(
            left: -width / 2, right: width / 2,
            bottom: height / 2, top: -height / 2,
            near: distance / 10, far: distance * 10)
    }

    // MARK: - 視点の枠

    /// 視線が進む向き。**奥行きの正の側が手前** ([ADR-0021] 決定 1)。
    var forward: SIMD3<Float> {
        let toward = center.simd - eye.simd
        return length_squared(toward) > 0 ? normalize(toward) : SIMD3(0, 0, -1)
    }

    /// 画面の横方向 (世界の向き)。
    var right: SIMD3<Float> {
        let back = -forward
        let side = cross(up.simd, back)
        if length_squared(side) > 0 { return normalize(side) }
        // 上方向と視線が重なっていると横が決まらない。視線と重ならない軸へ倒す
        let axis: SIMD3<Float> = abs(back.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
        return normalize(cross(axis, back))
    }

    /// 画面の縦方向 (世界の向き)。**画面の下へ向かう** — 縦軸が下向きだから。
    var down: SIMD3<Float> { cross(-forward, right) }

    /// 見ている場所を、断片が使える形で表したもの。
    ///
    /// 透視は**視点の位置** (`w` = 1)、平行は**見ている側へ向かう一定の向き**
    /// (`w` = 0)。平行では面から目までの向きが場所によらないので、位置を渡すと
    /// 艶だけが透視のように歪む。
    var viewer: SIMD4<Float> {
        switch projection {
        case .perspective, .frustum: SIMD4(eye.simd, 1)
        case .orthographic: SIMD4(-forward, 0)
        }
    }

    /// その位置での、画面 1 画素ぶんの世界での長さ。**横 (`right` の向き) と縦 (`down` の向き) で
    /// 別々に測る** ([#2176])。
    ///
    /// 線の太さは画面の画素で測る約束なので、遠いものほど世界では広く作る。投影の縦横比が面と
    /// 違うとき (`perspective(_:_:_:_:)` の `aspect` や `ortho(_:_:_:_:_:_:)` の横幅が面と合わない
    /// とき) は、立体が伸びて写るので、画素の横と縦の長さが世界で食い違う。縦だけで測ると、横の向きの
    /// 太さが画面で `strokeWeight` にならない。
    ///
    /// 戻り値の縦 `y` が従来の式 (視点の縦の倍率と `height`) で、横 `x` はそれに ``pixelAspect(width:height:)``
    /// を掛けたものである。**縦横比が面と同じなら 2 つは等しい** (比がちょうど 1 になる)。
    ///
    /// **視点の情報はここ 1 箇所から取る** — 視点が変わっても式が散らばらない。
    ///
    /// [#2176]: https://github.com/mokume-metal/mokume/issues/2176
    func worldPerPixel(at position: SIMD3<Float>, width: Float, height: Float) -> (x: Float, y: Float) {
        // 平行は距離によらず同じ大きさで写るので、奥行きを見ない
        let depth = max(dot(position - eye.simd, forward), near)
        let y = isPerspective ? verticalExtent * depth / height : verticalExtent / height
        return (y * pixelAspect(width: width, height: height), y)
    }

    /// 遠くのものほど小さく写すか (平行でないか)。
    var isPerspective: Bool {
        switch projection {
        case .perspective, .frustum: true
        case .orthographic: false
        }
    }

    /// 画面の縦いっぱいに写る世界での長さ。遠いものほど小さく写す投影では、視点からの距離 1 あたり。
    var verticalExtent: Float {
        switch projection {
        case let .perspective(fieldOfView, _, _, _): 2 * RuntimeMath.tan(fieldOfView / 2)
        case let .orthographic(_, _, bottom, top, _, _): abs(bottom - top)
        case let .frustum(_, _, bottom, top, near, _): abs(bottom - top) / near
        }
    }

    /// 画面の横 1 画素の世界での長さを、縦 1 画素のそれで割った比 ([#2176])。位置によらない。
    ///
    /// 透視は `aspect` を面の縦横比 (`width / height`) で割ったもの、範囲を端で与える投影 (平行と、端で
    /// 決める透視) は 1 画素あたりの範囲の横 ÷ 縦。**面の縦横比で作った投影 (既定の投影と、`width / height` を渡した `perspective`) は、
    /// 割る相手が `aspect` を作った式と同じなので、ちょうど 1 になる** — 線を組む式は比が 1 のとき
    /// 1 ビットも変わらない。
    ///
    /// [#2176]: https://github.com/mokume-metal/mokume/issues/2176
    func pixelAspect(width: Float, height: Float) -> Float {
        let ratio: Float
        switch projection {
        case let .perspective(_, aspect, _, _):
            ratio = aspect / (width / height)
        case let .orthographic(left, right, bottom, top, _, _), let .frustum(left, right, bottom, top, _, _):
            ratio = (abs(right - left) / width) / (abs(bottom - top) / height)
        }
        // 範囲があふれる・潰れる投影 (`abs(right - left)` が有限でも差が溢れるなど) は、投影の横も潰れて
        // 絵に写らない。比が数でなくなって頂点を壊さないよう、比を持たない 1 へ倒す
        return ratio.isFinite && ratio > 0 ? ratio : 1
    }

    /// 面を置き換える板 (`background()` の置き換える列) の 4 隅 (世界の座標・左上から時計回り)。
    ///
    /// **手前と奥の面のちょうど真ん中に置く** ([#1685])。板の奥行きは絵に効かない — 置き換える
    /// 列は見るウィンドウの奥行きの幅を 1…1 に絞って描くので、どこに置いても書く奥行きはいちばん奥 (1)
    /// になる。効くのは**手前と奥の面の間に入っていること**だけで、外へ出ると板が GPU の切り取りで
    /// 消え、何も置き換えない。真ん中なら、受け口が通すどの投影 (透視の `far > near`、平行の
    /// `near != far`。平行は `far` が負でも、`near > far` でもよい) でも間に入る。以前は奥の面の
    /// 98% に置いていたので、手前と奥が近い透視や `far` が負の平行で板が消えていた。
    ///
    /// 大きさは**この視点が写す範囲**から求めるので、視野や投影を変えても隙間が
    /// できない。透視では奥ほど広がり、平行では一定になる。
    ///
    /// [#1685]: https://github.com/mokume-metal/mokume/issues/1685
    func replacementCorners() -> [SIMD3<Float>] {
        let distance = (near + far) / 2
        let center: SIMD3<Float>
        let halfWidth: Float
        let halfHeight: Float
        switch projection {
        case let .perspective(fieldOfView, aspect, _, _):
            center = eye.simd + forward * distance
            halfHeight = distance * RuntimeMath.tan(fieldOfView / 2)
            halfWidth = halfHeight * aspect
        case let .orthographic(left, rightEdge, bottom, top, _, _):
            // 縦は下向き (bottom のほうが大きい数)。中心がずれた投影でも合うように、
            // 範囲の真ん中を取る
            center =
                eye.simd + forward * distance + right * ((left + rightEdge) / 2)
                + down * ((bottom + top) / 2)
            halfWidth = abs(rightEdge - left) / 2
            halfHeight = abs(bottom - top) / 2
        case let .frustum(left, rightEdge, bottom, top, near, _):
            // 端は手前の面の上の値なので、板を置く距離まで広げる
            let spread = distance / near
            center =
                eye.simd + forward * distance + right * ((left + rightEdge) / 2 * spread)
                + down * ((bottom + top) / 2 * spread)
            halfWidth = abs(rightEdge - left) / 2 * spread
            halfHeight = abs(bottom - top) / 2 * spread
        }
        let across = right * halfWidth
        let downward = down * halfHeight
        return [
            center - across - downward, center + across - downward,
            center + across + downward, center - across + downward,
        ]
    }

    /// いちばん手前の距離。
    var near: Float {
        switch projection {
        case let .perspective(_, _, near, _): near
        case let .orthographic(_, _, _, _, near, _), let .frustum(_, _, _, _, near, _): near
        }
    }

    /// いちばん奥の距離。
    var far: Float {
        switch projection {
        case let .perspective(_, _, _, far): far
        case let .orthographic(_, _, _, _, _, far), let .frustum(_, _, _, _, _, far): far
        }
    }

    // MARK: - 行列

    /// 立体を落とす行列。
    ///
    /// **奥行き 0 の面は、平面の図形とぴったり重なる。** 既定の距離をそう選び、
    /// 平面と同じく整数の座標を画素の角へ落としているためで、そのことは検査で固定して
    /// ある (`SolidTests.planeAtZeroDepthMatchesRect` と `PixelGridTests`)。立体の輪郭だけは
    /// 頂点関数が画面で半画素寄せる (`Canvas.solidStrokeShift`)。
    func viewProjection(width: Float, height: Float) -> simd_float4x4 {
        Self.clipAdjustment(width: width, height: height) * projectionMatrix * viewMatrix
    }

    /// 視点の枠を世界の向きで並べたもの。列は**横・上・手前** (`viewMatrix` の回転の転置)。
    ///
    /// 粒の板はこの 3 本に沿って置くと、どこから見ても画面に正対する (#1043)。
    var basis: simd_float3x3 {
        let back = -forward
        let side = right
        return simd_float3x3(side, cross(back, side), back)
    }

    /// 世界をカメラの側へ移す行列。
    var viewMatrix: simd_float4x4 {
        let frame = basis
        let (side, above, back) = (frame.columns.0, frame.columns.1, frame.columns.2)
        return simd_float4x4(
            SIMD4(side.x, above.x, back.x, 0),
            SIMD4(side.y, above.y, back.y, 0),
            SIMD4(side.z, above.z, back.z, 0),
            SIMD4(-dot(side, eye.simd), -dot(above, eye.simd), -dot(back, eye.simd), 1))
    }

    /// この投影が画面の縦横を裏返すか。**裏返すなら、画面での巻き方も裏返る**
    /// ([#1446](https://github.com/mokume-metal/mokume/issues/1446))。
    ///
    /// 見るのは、実際に使う投影行列の横と縦の倍率の符号である。描く列で当たるのは、上下か
    /// 左右の一方を入れ替えた `ortho` と `frustum` だけである。横 ÷ 縦の比が負の透視も値としては当たる
    /// が、受け口 (``Canvas/perspective(_:_:_:_:)`` と ``Canvas/setCamera(_:)``) が断るので、
    /// 描く列には届かない ([#1495](https://github.com/mokume-metal/mokume/issues/1495))。
    ///
    /// **4x4 の行列式は物差しにしない。** 手前と奥を入れ替えただけでも負になるが、そのとき
    /// 裏返るのは奥行きの向きで、画面での巻き方は変わらない。視点の行列は回すだけ
    /// (行列式が +1) で、縦を下向きへ戻す補正 (``clipAdjustment(width:height:)``) は
    /// 常に掛かって表の既定の巻き方が吸収しているので、どちらも見ない。
    var flipsScreen: Bool {
        let matrix = projectionMatrix
        return matrix.columns.0.x * matrix.columns.1.y < 0
    }

    /// 見えている範囲を、切り取りの立方体へ落とす行列。
    var projectionMatrix: simd_float4x4 {
        switch projection {
        case let .perspective(fieldOfView, aspect, near, far):
            let y = 1 / RuntimeMath.tan(fieldOfView / 2)
            let x = y / aspect
            let z = far / (near - far)
            return simd_float4x4(
                SIMD4(x, 0, 0, 0),
                SIMD4(0, y, 0, 0),
                SIMD4(0, 0, z, -1),
                SIMD4(0, 0, z * near, 0))
        case let .orthographic(left, right, bottom, top, near, far):
            // 縦は ``clipAdjustment`` が反転させるので、**画面の下端**を正の側に入れる。
            // ここを行列の慣行 (上端が正) のまま書くと、絵が黙って上下逆になる
            return simd_float4x4(
                SIMD4(2 / (right - left), 0, 0, 0),
                SIMD4(0, 2 / (bottom - top), 0, 0),
                SIMD4(0, 0, 1 / (near - far), 0),
                SIMD4(
                    -(right + left) / (right - left), -(bottom + top) / (bottom - top),
                    near / (near - far), 1))
        case let .frustum(left, right, bottom, top, near, far):
            // 縦は平行と同じく、画面の下端を正の側に入れる。範囲の真ん中が視線から外れたぶんは、奥行きに
            // 比例してずらす (3 列目)
            let z = far / (near - far)
            return simd_float4x4(
                SIMD4(2 * near / (right - left), 0, 0, 0),
                SIMD4(0, 2 * near / (bottom - top), 0, 0),
                SIMD4((right + left) / (right - left), (bottom + top) / (bottom - top), z, -1),
                SIMD4(0, 0, z * near, 0))
        }
    }

    /// 縦軸を下向きに保つ。**ずらしは持たない** — 平面の `Canvas.makeProjection` と同じく、
    /// 整数の座標を画素の角へ落とす ([ADR-0039] 決定 2)。2 つは揃っている必要がある。
    ///
    /// 縦軸は 2 度反転する — 投影が持つ「上が +y」と、この行列の反転で、世界の +y が
    /// 画面の下になる。平面の約束をそのまま延長するための補正である ([ADR-0021] 決定 1)。
    ///
    /// 大きさを受け取るのは、画面の約束を持つ補正がここに集まるため (いまは使わない)。
    ///
    /// [ADR-0039]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0039-pixel-grid-and-edge-antialiasing.md
    static func clipAdjustment(width: Float, height: Float) -> simd_float4x4 {
        simd_float4x4(
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, -1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(0, 0, 0, 1))
    }

    // MARK: - 置けるか

    /// 数として置けるか。**数でない値・無限は絵を丸ごと消す**ので、受け口で弾く。
    static func isDrawable(_ values: Float...) -> Bool {
        values.allSatisfy { $0.isFinite }
    }

    /// 視点として成り立つか。
    ///
    /// 見る位置と見ている先が同じだと視線の向きが決まらず、上方向が視線と重なると
    /// 横が決まらない。どちらも行列が壊れて絵が丸ごと消えるので、当てる前に見る。
    var isUsable: Bool {
        guard Self.isDrawable(eye.x, eye.y, eye.z, center.x, center.y, center.z),
            Self.isDrawable(up.x, up.y, up.z)
        else { return false }
        guard length_squared(center.simd - eye.simd) > 0, length_squared(up.simd) > 0 else { return false }
        return length_squared(cross(up.simd, eye.simd - center.simd)) > 0
    }
}
