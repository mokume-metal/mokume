// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 平面の点や向き・速さを表す、2 つの数の組。Processing の `PVector` に当たる。
///
/// 位置と速さを 1 つの値で持ち歩き、足し引きできる。数は `Float`・`Double`・`Int` の
/// どれでも渡せる ([ADR-0035])。
///
/// @Row {
///   @Column(size: 3) {
///     ```swift
///     background(23, 26, 31)
///     fill(242, 115, 64)
///     var position = Vector2(40, 250)
///     let velocity = Vector2(36, -22)
///     for _ in 0..<10 {
///         circle(position.x, position.y, 18)
///         position += velocity
///     }
///     ```
///   }
///   @Column {
///     <!-- shot: 左下から右上へ、等しい間隔で斜めに並ぶ 10 個の橙色の円 -->
///     ![左下から右上へ、等しい間隔で斜めに並ぶ 10 個の橙色の円](https://i.gyazo.com/863b7e5f9b0d17d6265254476397512c.png)
///     <!-- /shot -->
///   }
/// }
///
/// メンバーの名前は Swift の慣行に従う。Processing での名前とは次のように対応する。
///
/// | Processing | mokume |
/// | --- | --- |
/// | `new PVector(x, y)` | ``init(_:_:)`` |
/// | `v.add(w)` / `PVector.add(v, w)` | `v += w` / `v + w` |
/// | `v.sub(w)` | `v -= w` / `v - w` |
/// | `v.mult(n)` / `v.div(n)` | `v *= n` / `v / n` |
/// | `v.mag()` | ``length`` |
/// | `v.normalize()` | ``normalized()`` |
/// | `v.limit(max)` | ``limited(to:)`` |
/// | `v.heading()` | ``angle`` |
/// | `v.rotate(theta)` | ``rotated(by:)`` |
/// | `v.dot(w)` | ``dot(_:)`` |
/// | `PVector.dist(v, w)` | ``distance(to:)`` |
/// | `PVector.angleBetween(v, w)` | ``angle(to:)`` |
/// | `v.lerp(w, amount)` | ``interpolated(to:amount:)`` |
/// | `p5.Vector.fromAngle(angle, length)` | ``init(angle:length:)`` |
///
/// **隔離の外に置く** ([ADR-0010] 決定 1 の改訂)。通信の完了ハンドラのような main actor の
/// 外からも作れ、比べ、符号化できる。符号化の形は `{"x": …, "y": …}` である。
///
/// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
/// [ADR-0035]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0035-numeric-reception.md
// shot: 1 snippet=c3124a0b image=566bd756f94e685b
public nonisolated struct Vector2: Sendable, Hashable {
    /// SIMD の値としての表現。Metal のシェーダへ渡すときなどに使う。
    ///
    /// 中身はこの SIMD の値で、``x``・``y`` はその成分を読み書きする。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     let corner = Vector2(60, 50)
    ///     let doubled = Vector2(corner.simd * 2)
    ///     circle(corner.x, corner.y, 40)
    ///     circle(doubled.x, doubled.y, 80)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左上に小さな円、その 2 倍の位置に 2 倍の大きさの円 -->
    ///     ![左上に小さな円、その 2 倍の位置に 2 倍の大きさの円](https://i.gyazo.com/c47e67664a9fb826d1926ff25f676e0b.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=b804ff9a image=fabe5014424ce8fc
    public var simd: SIMD2<Float>

    /// 横の成分。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     var point = Vector2(60, 150)
    ///     for _ in 0..<5 {
    ///         circle(point.x, point.y, 40)
    ///         point.x += 70
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 中ほどの高さに、横一列に並ぶ 5 個の円 | symmetric=xy -->
    ///     ![中ほどの高さに、横一列に並ぶ 5 個の円](https://i.gyazo.com/abdbd0683686eb18ba8350272c5d5ad9.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=73089cbf image=36c3d2ad0286b7b2
    public var x: Float {
        get { simd.x }
        set { simd.x = newValue }
    }

    /// 縦の成分。下向きが正である。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     var point = Vector2(200, 40)
    ///     for _ in 0..<4 {
    ///         circle(point.x, point.y, 40)
    ///         point.y += 70
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 中央の列に、上から縦一列に並ぶ 4 個の円 | symmetric=x -->
    ///     ![中央の列に、上から縦一列に並ぶ 4 個の円](https://i.gyazo.com/171136571f7d4d3d604230eff4584f77.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=25ae9188 image=1aca2edec0efd60d
    public var y: Float {
        get { simd.y }
        set { simd.y = newValue }
    }

    /// 2 つの数から作る。
    ///
    /// 数は `Float`・`Double`・`Int` のどれでもよい。`Int` の変数もそのまま渡せる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     for col in 0..<6 {
    ///         let point = Vector2(col * 60 + 50, 150)
    ///         circle(point.x, point.y, 40)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 60 ずつ離れて横一列に並ぶ 6 個の円 | symmetric=xy -->
    ///     ![60 ずつ離れて横一列に並ぶ 6 個の円](https://i.gyazo.com/5dd8a2064ebeee3baca4904f11ad574b.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=7a48090c image=846e71b77a387582
    public init(_ x: some ScalarConvertible, _ y: some ScalarConvertible) {
        simd = SIMD2(x.asFloat, y.asFloat)
    }

    /// SIMD の値から作る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     let center = Vector2(SIMD2<Float>(200, 150))
    ///     circle(center.x, center.y, 120)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 画面の中央に、直径 120 の円 | symmetric=xy -->
    ///     ![画面の中央に、直径 120 の円](https://i.gyazo.com/3b0f7caf84f3e28157bc527677eea942.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=5af85501 image=d67d2730ad952f64
    public init(_ simd: SIMD2<Float>) {
        self.simd = simd
    }

    /// 長さ。Processing の `mag()` に当たる。
    ///
    /// 2 乗が溢れるほど大きい値も、潰れるほど小さい値 (`Vector2(1e-30, 1e-30)` は約 1.414e-30) も
    /// 有限の長さで返り、**0 になるのは 0 ベクトルだけ**。関数の `mag(_:_:)`・`dist(_:_:_:_:)` と
    /// 同じ答えになる。Processing (`float`) はこの小ささでは 0 を返す。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     let arm = Vector2(120, 60)
    ///     stroke(242, 115, 64)
    ///     strokeWeight(3)
    ///     line(200, 150, 200 + arm.x, 150 + arm.y)
    ///     noFill()
    ///     stroke(89, 191, 242)
    ///     circle(200, 150, arm.length * 2)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     circle(200 + arm.x, 150 + arm.y, 24)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 中心から右下へ伸びる橙色の線と先端の点、その先端を通る水色の円 -->
    ///     ![中心から右下へ伸びる橙色の線と先端の点、その先端を通る水色の円](https://i.gyazo.com/eb9f99d45c53b847da415eff3280598b.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=26b58a86 image=23cf927036a4508f
    public var length: Float {
        Vector2.measuredLength(of: simd)
    }
}

// MARK: - 配列リテラル

nonisolated extension Vector2: ExpressibleByArrayLiteral {
    /// 2 つの数の配列リテラルから作る (`[300, 300]`)。
    ///
    /// 要素は数のリテラルに限る。`Int` の変数を混ぜるときは ``init(_:_:)`` で書く。
    /// **要素が 2 つでなければ止まる** — 書いた場所で必ず起きる誤りなので、その行で報告する
    /// (`SIMD2` の配列リテラルと同じ)。`Vector2` と `Vector3` を同じラベルで受ける API (曲線のラベル付きの形など) に
    /// `Vector2` の変数とリテラルを混ぜて渡すと、リテラルも `Vector2` として読まれ、`[1, 2, 3]` は要素の数が合わずに
    /// 実行時に止まる。リテラルにも `Vector2(…)`・`Vector3(…)` と型を書けば避けられる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     let corners: [Vector2] = [[100, 90], [300, 90], [200, 230]]
    ///     for corner in corners {
    ///         circle(corner.x, corner.y, 60)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 三角形の頂点の位置に置いた 3 個の円 | symmetric=x -->
    ///     ![三角形の頂点の位置に置いた 3 個の円](https://i.gyazo.com/b51f644508d9f34547afde1d0480a9ba.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=2f2591aa image=36a7c8f9ec9cb0c1
    public init(arrayLiteral elements: Float...) {
        precondition(
            elements.count == 2,
            "A Vector2 literal needs exactly two numbers, like [300, 300]. It had \(elements.count).")
        simd = SIMD2(elements[0], elements[1])
    }
}

// MARK: - 符号化

nonisolated extension Vector2: Codable {
    private enum CodingKeys: String, CodingKey {
        case x
        case y
    }

    /// `{"x": …, "y": …}` の形から読む。
    // shot: 撮れない 符号化した値を読む口で、描くものが無い
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        simd = SIMD2(
            try container.decode(Float.self, forKey: .x),
            try container.decode(Float.self, forKey: .y))
    }

    /// `{"x": …, "y": …}` の形へ書く。
    // shot: 撮れない 値を符号化する口で、描くものが無い
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(x, forKey: .x)
        try container.encode(y, forKey: .y)
    }
}

// MARK: - 四則演算

nonisolated extension Vector2 {
    /// 成分ごとに足す。位置に速さを足して次の位置を得る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     let start = Vector2(80, 80)
    ///     let step = Vector2(60, 35)
    ///     circle(start.x, start.y, 50)
    ///     let next = start + step
    ///     circle(next.x, next.y, 50)
    ///     let after = next + step
    ///     circle(after.x, after.y, 50)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左上から右下へ、同じ歩幅で並ぶ 3 個の円 -->
    ///     ![左上から右下へ、同じ歩幅で並ぶ 3 個の円](https://i.gyazo.com/4a48f82b11fd069d960b1fb30eeba992.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=77dfc474 image=b9db69588d41dc45
    public static func + (lhs: Vector2, rhs: Vector2) -> Vector2 {
        Vector2(lhs.simd + rhs.simd)
    }

    /// 成分ごとに引く。2 点の差は、片方からもう片方への向きと距離になる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     let from = Vector2(90, 220)
    ///     let to = Vector2(310, 80)
    ///     let gap = to - from
    ///     stroke(242, 115, 64)
    ///     strokeWeight(3)
    ///     line(from.x, from.y, from.x + gap.x, from.y + gap.y)
    ///     noStroke()
    ///     fill(89, 191, 242)
    ///     circle(from.x, from.y, 30)
    ///     circle(to.x, to.y, 30)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左下と右上の 2 つの水色の円を、橙色の線が結ぶ -->
    ///     ![左下と右上の 2 つの水色の円を、橙色の線が結ぶ](https://i.gyazo.com/87944ddb3fb6eb8748c78620212df814.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=a14408e1 image=09de954ff1538eb2
    public static func - (lhs: Vector2, rhs: Vector2) -> Vector2 {
        Vector2(lhs.simd - rhs.simd)
    }

    /// 向きを逆にする。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     let arm = Vector2(130, -70)
    ///     let back = -arm
    ///     strokeWeight(3)
    ///     stroke(242, 115, 64)
    ///     line(200, 150, 200 + arm.x, 150 + arm.y)
    ///     stroke(89, 191, 242)
    ///     line(200, 150, 200 + back.x, 150 + back.y)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 中心から右上へ伸びる橙色の線と、反対の左下へ伸びる水色の線 -->
    ///     ![中心から右上へ伸びる橙色の線と、反対の左下へ伸びる水色の線](https://i.gyazo.com/ab2d4d0956d1278285d63c1388615709.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=5fc04afd image=3a305322241fd3d5
    public static prefix func - (vector: Vector2) -> Vector2 {
        Vector2(-vector.simd)
    }

    /// 数を掛けて、向きを保ったまま長さを変える。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     let step = Vector2(40, 22)
    ///     for i in 1...4 {
    ///         let point = step * i
    ///         circle(point.x + 20, point.y + 30, 12 * i)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左上から右下へ、離れるほど大きくなる 4 個の円 -->
    ///     ![左上から右下へ、離れるほど大きくなる 4 個の円](https://i.gyazo.com/6d53d78b6dcffbdc752b2dd263485fa7.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=4df2ce9e image=140bccbac76d1e8a
    public static func * (lhs: Vector2, rhs: some ScalarConvertible) -> Vector2 {
        Vector2(lhs.simd * rhs.asFloat)
    }

    /// 数を前に置いて掛ける。`vector * scale` と同じ。
    // shot: 参照 Vector2.*(_:_:) (Vector2, some ScalarConvertible)
    public static func * (lhs: some ScalarConvertible, rhs: Vector2) -> Vector2 {
        Vector2(lhs.asFloat * rhs.simd)
    }

    /// 数で割る。2 点の和を 2 で割ると、真ん中の点になる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     let a = Vector2(70, 230)
    ///     let b = Vector2(330, 70)
    ///     let middle = (a + b) / 2
    ///     fill(89, 191, 242)
    ///     circle(a.x, a.y, 30)
    ///     circle(b.x, b.y, 30)
    ///     fill(242, 115, 64)
    ///     circle(middle.x, middle.y, 50)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左下と右上の水色の円の、ちょうど真ん中に橙色の円 -->
    ///     ![左下と右上の水色の円の、ちょうど真ん中に橙色の円](https://i.gyazo.com/6d888618facd9e1c78f53e7255215415.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=dd132798 image=0400821740221571
    public static func / (lhs: Vector2, rhs: some ScalarConvertible) -> Vector2 {
        Vector2(lhs.simd / rhs.asFloat)
    }

    /// 加算して代入する。`position += velocity` で位置を進める。
    // shot: 参照 Vector2.+(_:_:)
    public static func += (lhs: inout Vector2, rhs: Vector2) {
        lhs.simd += rhs.simd
    }

    /// 引いて入れる。
    // shot: 参照 Vector2.-(_:_:)
    public static func -= (lhs: inout Vector2, rhs: Vector2) {
        lhs.simd -= rhs.simd
    }

    /// 掛けて入れる。`velocity *= 0.98` で少しずつ遅くする。
    // shot: 参照 Vector2.*(_:_:) (Vector2, some ScalarConvertible)
    public static func *= (lhs: inout Vector2, rhs: some ScalarConvertible) {
        lhs.simd *= rhs.asFloat
    }

    /// 割って入れる。
    // shot: 参照 Vector2./(_:_:)
    public static func /= (lhs: inout Vector2, rhs: some ScalarConvertible) {
        lhs.simd /= rhs.asFloat
    }
}

// MARK: - 向きと上限

nonisolated extension Vector2 {
    /// 向きを保ったまま、長さを 1 にした値。Processing の `normalize()` に当たる。
    ///
    /// 位置の差から「向かう向き」だけを取り出し、好きな大きさを掛けて歩幅にする。
    /// 元の値は変わらない (新しい値を返す。Processing の `normalize()` は自分を書き換える)。
    ///
    /// **長さが 0 の値 (0 ベクトルだけ) は、変えずに返す** (`Vector2(0, 0).normalized()` は
    /// `Vector2(0, 0)`)。向きが無いので 0 で割らず、数でない値を絵に流さない。Processing の
    /// `normalize()` も、長さ 0 では変えない。成分が小さいだけの値は 0 ベクトルではないので、
    /// 2 乗が 0 に潰れるほど小さくても (`Vector2(1e-30, 1e-30)`)、長さ 1 の向きを返す。
    /// Processing (`float`) は、その小ささでは変えずに返す。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     let center = Vector2(110, 220)
    ///     let target = Vector2(330, 90)
    ///     let heading = (target - center).normalized()
    ///     stroke(242, 115, 64)
    ///     strokeWeight(3)
    ///     line(center.x, center.y, center.x + heading.x * 100, center.y + heading.y * 100)
    ///     noStroke()
    ///     fill(89, 191, 242)
    ///     circle(target.x, target.y, 30)
    ///     circle(center.x, center.y, 20)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左下の小さな円から右上の水色の円へ向かう、長さ 100 の橙色の線。線は右上の円まで届かない -->
    ///     ![左下の小さな円から右上の水色の円へ向かう、長さ 100 の橙色の線。線は右上の円まで届かない](https://i.gyazo.com/9b6da28e03b24ee14c97761a87d40c62.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=d4ed6bb5 image=5dd3fbeee937aa1e
    public func normalized() -> Vector2 {
        let magnitude = length
        guard magnitude > 0 else { return self }
        // 長さそのものが Float に収まらない (∞) か、非正規数に丸められる (約 1.2e-38 未満) だけの有限な値は、
        // 向きだけを寄せた成分から求める (#2885・#2935)。非正規数の長さは 1.4e-45 の刻みに丸められる
        // ので、それで割ると長さ 1 にならない (`Vector2(1.4e-45, 1.4e-45)` は 1.41 になる)
        if magnitude == .infinity || magnitude < Float.leastNormalMagnitude, simd.x.isFinite, simd.y.isFinite {
            return Vector2(Vector2.scaledDirection(of: simd))
        }
        return Vector2(simd / magnitude)
    }

    /// 長さが `maximum` を越えないように縮めた値。Processing の `limit()` に当たる。
    ///
    /// 向きは保つ。長さが `maximum` 以下の値は変えずに返し、越えるときだけ長さを `maximum` にする。
    /// 加速を重ねた速さに上限を掛けるのに使う。元の値は変わらない (新しい値を返す)。
    ///
    /// **`maximum` が 0 以下なら `Vector2(0, 0)` を返す** (数でない値も同じ)。速さの上限として
    /// 負の数に意味は無いので、向きを反転させず止める。**Processing の `limit()` とはここが違う** —
    /// あちらは上限が負だと向きが反転する (`(6, 8)` に `limit(-5)` で `(-3, -4)`)。mokume では
    /// `Vector2(6, 8).limited(to: -5)` は `Vector2(0, 0)` になる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     let target = Vector2(340, 80)
    ///     var position = Vector2(50, 240)
    ///     var velocity = Vector2(0, 0)
    ///     fill(242, 115, 64)
    ///     for _ in 0..<20 {
    ///         velocity = (velocity + (target - position).normalized() * 2).limited(to: 12)
    ///         position += velocity
    ///         circle(position.x, position.y, 8)
    ///     }
    ///     fill(89, 191, 242)
    ///     circle(target.x, target.y, 24)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左下から右上の水色の円へ向かって、はじめは詰まり、やがて等しい間隔で並ぶ橙色の点の列 -->
    ///     ![左下から右上の水色の円へ向かって、はじめは詰まり、やがて等しい間隔で並ぶ橙色の点の列](https://i.gyazo.com/fc90b5a93c96049efb14fa09af41a6a7.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=91efd0d7 image=a6afde56a06728f1
    public func limited(to maximum: some ScalarConvertible) -> Vector2 {
        let limit = maximum.asFloat
        guard limit > 0 else { return Vector2(0, 0) }
        // `length` は 2 乗が溢れる・潰れる値も測れる (0 になるのは 0 ベクトルだけ・#2935)
        let magnitude = length
        guard magnitude > limit else { return self }
        let limited = simd * limit / magnitude
        // 成分が有限なのに、長さが Float に収まらない・`simd * limit` が溢れる・潰れる (0 や非正規数に
        // なる) ときは、結果ではなく中間の都合。向きに上限を掛け直す (#2885)。
        // どれでもない値は上の式のまま通るので、結果のビットは変わらない
        let product = simd * limit
        func holds(_ result: Float, _ component: Float) -> Bool {
            component == 0 ? result == 0 : abs(result) >= Float.leastNormalMagnitude && result.isFinite
        }
        let componentsAreFinite = simd.x.isFinite && simd.y.isFinite
        let intermediateHolds = holds(product.x, simd.x) && holds(product.y, simd.y)
        if componentsAreFinite && (magnitude == .infinity || !intermediateHolds) {
            return Vector2(Vector2.scaledDirection(of: simd) * limit)
        }
        return Vector2(limited)
    }
}

// MARK: - 中間の 2 乗が溢れる・潰れる値の逃げ道

nonisolated extension Vector2 {
    /// 2 乗の和を従来の式で開いてよい範囲 (`2^-100` 以上 `2^100` 未満)。範囲の外は 2 の冪で寄せる。
    ///
    /// 寄せる計算は 2 の冪を掛けるだけで丸めを足さないので、範囲の中でも外でも、同じ値の 2 の冪倍は
    /// 同じ結果の 2 の冪倍になる (範囲の境目をまたいでも、接するかどうかが変わらない)。
    static let safeSquaredLow: Float = 0x1p-100
    static let safeSquaredHigh: Float = 0x1p100

    /// `value` の成分のうち大きいほうの指数。成分は有限で、少なくとも 1 つは 0 でないこと。
    private static func peakExponent(_ value: SIMD2<Float>) -> Int {
        Int(max(abs(value.x), abs(value.y)).exponent)
    }

    /// `value` の長さ。`length` と、関数の層の `mag`・`dist` が共有する、長さを開く唯一の口 (#2935)。
    ///
    /// 2 乗の和が `2^-100` 以上 `2^100` 未満なら従来の式のまま通るので、結果のビットは変わらない
    /// (#2885)。外 (溢れる・非正規数になる・0 に潰れる) は `scaledLength(of:)` で測るので、
    /// **0 になるのは 0 ベクトルだけ**。数でない値・無限の値が混じるときは 2 乗の和をそのまま開く
    /// (扱いは呼ぶ側が決める)。
    static func measuredLength(of value: SIMD2<Float>) -> Float {
        let squared = (value * value).sum()
        if squared >= safeSquaredLow && squared < safeSquaredHigh {
            return squared.squareRoot()
        }
        return scaledLength(of: value)
    }

    /// 2 乗を作らずに測った長さ。大きいほうの成分の指数の分だけ 2 の冪で寄せてから 2 乗するので、
    /// 成分が有限なら溢れも潰れもしない。寄せるのも戻すのも丸めを足さない。
    ///
    /// 0 になるのは 0 ベクトルだけ。成分が有限でなければ 2 乗の和をそのまま開く。
    static func scaledLength(of value: SIMD2<Float>) -> Float {
        guard value.x.isFinite, value.y.isFinite else { return (value * value).sum().squareRoot() }
        guard value != .zero else { return 0 }
        let exponent = peakExponent(value)
        let unit = SIMD2(scalbn(value.x, -exponent), scalbn(value.y, -exponent))
        return scalbn((unit * unit).sum().squareRoot(), exponent)
    }

    /// 長さ 1 の向きを、2 乗を作らずに求める。成分が有限で、少なくとも 1 つは 0 でないこと。
    static func scaledDirection(of value: SIMD2<Float>) -> SIMD2<Float> {
        let exponent = peakExponent(value)
        let unit = SIMD2(scalbn(value.x, -exponent), scalbn(value.y, -exponent))
        return unit / (unit * unit).sum().squareRoot()
    }

    /// 中心の差 `gap` の長さが `reach` 以下か。円・矩形と円・円と点の判定が共通で使う。
    ///
    /// `reach` の 2 乗が `2^-64` 以上 `2^64` 未満なら `gap` と `reach` の 2 乗を比べる。外では 2 乗が
    /// 溢れて `infinity <= infinity`、潰れて `0 <= 0` になり必ず真になるので、`gap` と `reach` を同じ
    /// 2 の冪で寄せてから、同じ式で比べる (#2885)。寄せるのは丸めを足さないので、普通の大きさで
    /// 厳密に接する配置は、2 の冪倍しても接する。`reach` は 0 より大きいこと。
    static func isWithin(gap: SIMD2<Float>, reach: Float) -> Bool {
        let reachSquared = reach * reach
        if reachSquared >= 0x1p-64 && reachSquared < 0x1p64 {
            return (gap * gap).sum() <= reachSquared
        }
        guard !reach.isNaN else { return false }
        // 届く距離が無限なら、数であれば届く
        guard reach.isFinite else { return !gap.x.isNaN && !gap.y.isNaN }
        // 差が無限か数でないなら、有限の距離には届かない
        guard gap.x.isFinite, gap.y.isFinite else { return false }
        let exponent = Int(max(abs(gap.x), abs(gap.y), reach).exponent)
        let near = SIMD2(scalbn(gap.x, -exponent), scalbn(gap.y, -exponent))
        let range = scalbn(reach, -exponent)
        return (near * near).sum() <= range * range
    }
}

// MARK: - 幾何演算 (距離・内積・角度・回転・補間)

nonisolated extension Vector2 {
    /// 長さ `length`・向き `angle` (ラジアン) のベクトルを作る。p5 の `p5.Vector.fromAngle` に当たる。
    ///
    /// 角度は ``angle`` と同じ向きで、0 は右 (横の正の向き)、**正の角度は画面の上で時計回り**
    /// (縦軸が下向きなので、`rotate()` と同じ)。長さの既定は 1。負の長さは反対向きになる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     for i in 0..<12 {
    ///         let spoke = Vector2(angle: Float(i) * TWO_PI / 12, length: 110)
    ///         circle(200 + spoke.x, 150 + spoke.y, 20)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 中心から等しい距離に、等しい間隔で円状に並ぶ 12 個の橙色の円 -->
    ///     ![中心から等しい距離に、等しい間隔で円状に並ぶ 12 個の橙色の円](https://i.gyazo.com/ad16c41f54e9d945640a582b891fffa7.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=eade7c59 image=41c7f7b9b26c91b6
    public init(angle: some ScalarConvertible, length: some ScalarConvertible = 1) {
        let (angle, length) = (angle.asFloat, length.asFloat)
        self.init(SIMD2(RuntimeMath.cos(angle), RuntimeMath.sin(angle)) * length)
    }

    /// 向いている角度 (ラジアン)。Processing の `heading()` に当たる。
    ///
    /// 右 (横の正の向き) が 0 で、**正の角度は画面の上で時計回り** (縦軸が下向きなので、`rotate()` と同じ)。
    /// 値は `-π`…`π`。長さの無い値 (`Vector2(0, 0)`) は向きが無いので 0 を返す。
    /// ``init(angle:length:)`` と逆の関係になる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     let center = Vector2(200, 150)
    ///     let toTarget = Vector2(330, 60) - center
    ///     stroke(242, 115, 64)
    ///     strokeWeight(3)
    ///     line(center.x, center.y, center.x + toTarget.x, center.y + toTarget.y)
    ///     noFill()
    ///     stroke(89, 191, 242)
    ///     arc(center.x, center.y, 120, 120, toTarget.angle, 0)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 中心から右上へ伸びる橙色の線と、その線から右向きの水平までを結ぶ水色の弧 -->
    ///     ![中心から右上へ伸びる橙色の線と、その線から右向きの水平までを結ぶ水色の弧](https://i.gyazo.com/5b777d11b5d6b9b1ae7444f181063ede.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=bdf11bb3 image=5317ee438e5d4981
    public var angle: Float {
        RuntimeMath.atan2(simd.y, simd.x)
    }

    /// 長さを保ったまま、`angle` (ラジアン) だけ回した値。Processing の `rotate(theta)` に当たる。
    ///
    /// **正の角度は画面の上で時計回り** (縦軸が下向きなので、`rotate()` と同じ)。原点が中心で、
    /// 元の値は変わらない (新しい値を返す。Processing の `rotate()` は自分を書き換える)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     var arm = Vector2(110, 0)
    ///     for _ in 0..<8 {
    ///         circle(200 + arm.x, 150 + arm.y, 24)
    ///         arm = arm.rotated(by: QUARTER_PI)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 中心から等しい距離に、45 度ずつ回して置いた 8 個の橙色の円 -->
    ///     ![中心から等しい距離に、45 度ずつ回して置いた 8 個の橙色の円](https://i.gyazo.com/b572c47f9c99348e4da17505a5dea779.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=5d1ac7b7 image=b2628b08114843a1
    public func rotated(by angle: some ScalarConvertible) -> Vector2 {
        let angle = angle.asFloat
        let (cosine, sine) = (RuntimeMath.cos(angle), RuntimeMath.sin(angle))
        return Vector2(SIMD2(simd.x * cosine - simd.y * sine, simd.x * sine + simd.y * cosine))
    }

    /// 2 つの点の間の距離。Processing の `PVector.dist(v, w)` に当たる。
    ///
    /// ``length`` と同じ規則で測るので、2 乗が溢れる・潰れる大きさでも有限の距離が返る。関数の層の
    /// ``dist(_:_:_:_:)`` と同じ値になる (`dist()` と `a.distance(to:)` は、
    /// `circle()` と `Circle` と同じ使い分け)。**数でない値が混じれば数でない値のまま返る**
    /// (関数の `dist()` は 0 を返して注意する)。
    // shot: 撮れない 値を返すだけで、描く結果が無い
    public func distance(to other: Vector2) -> Float {
        (other - self).length
    }

    /// 内積。Processing の `dot()` に当たる。
    ///
    /// 2 つの値の向きの近さを測る。同じ向きなら正、直角なら 0、反対向きなら負になり、
    /// 長さを掛けた値になる。
    // shot: 撮れない 値を返すだけで、描く結果が無い
    public func dot(_ other: Vector2) -> Float {
        (simd * other.simd).sum()
    }

    /// `other` とのあいだの角度 (ラジアン、0…π)。Processing の `PVector.angleBetween()` に当たる。
    ///
    /// ```swift
    /// let nose = Vector2(angle: 0)               // 右を向いている
    /// let toMouse = Vector2(mouseX, mouseY) - Vector2(200, 150)
    /// if nose.angle(to: toMouse) < PI / 6 {      // 正面から左右 30 度の中
    ///     circle(200, 150, 60)
    /// }
    /// ```
    ///
    /// 同じ向きなら 0、直角なら `π / 2`、反対向きなら `π`。長さは答えに効かない。**どちら回りかは区別しない** —
    /// `a.angle(to: b)` と `b.angle(to: a)` は同じ値で、負にならない (p5.js の `angleBetween()` は符号を付ける)。
    /// 1 つの値の向きは ``angle`` で得る。
    ///
    /// **長さ 0 の値は向きが無いので、どちらかが長さ 0 なら 0 を返す。** 長さが `Float` の範囲で溢れる値や、
    /// ほとんど同じ向きの値でも、0…π の答えになる。長さのある 2 つの値に数でない成分・無限の成分が混じれば、
    /// 数でない値を返す。
    // shot: 撮れない 値を返すだけで、描く結果が無い
    public func angle(to other: Vector2) -> Float {
        guard length != 0, other.length != 0 else { return 0 }
        // 長さ 1 の 2 つの差と和は直交し、差の長さ / 和の長さ = tan(角度 / 2)。acos(内積) と違い、同じ向きや
        // 反対向きの近くで桁が落ちず、入力が 1 を越えることも無い
        let (a, b) = (normalized(), other.normalized())
        return min(2 * RuntimeMath.atan2((a - b).length, (a + b).length), .pi)
    }

    /// `target` へ向かう途中の値。`amount` が 0 なら自分、1 なら `target` がちょうど返る。
    /// Processing の `lerp()` に当たる。
    ///
    /// 成分ごとに、関数の層の ``lerp(_:_:_:)`` と同じ式で間を取る。**0…1 の外は締めない** —
    /// `amount` が 2 なら `target` の先へ、-1 なら自分の手前へ伸びる。元の値は変わらない
    /// (新しい値を返す。Processing の `lerp()` は自分を書き換える)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(242, 115, 64)
    ///     let start = Vector2(50, 240)
    ///     let end = Vector2(350, 60)
    ///     for i in 0...5 {
    ///         let point = start.interpolated(to: end, amount: Float(i) / 5)
    ///         circle(point.x, point.y, 22)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左下から右上へ、等しい間隔で斜めに並ぶ 6 個の橙色の円 -->
    ///     ![左下から右上へ、等しい間隔で斜めに並ぶ 6 個の橙色の円](https://i.gyazo.com/bb71c3b505dd092ca063ce2687fd2bb8.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=56e2c36f image=695d0af296050c79
    public func interpolated(to target: Vector2, amount: some ScalarConvertible) -> Vector2 {
        let amount = amount.asFloat
        return Vector2(SIMD2(interpolate(simd.x, target.simd.x, amount), interpolate(simd.y, target.simd.y, amount)))
    }
}
