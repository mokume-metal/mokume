// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 作業空間の色。
///
/// 色に対する計算はすべて**線形**の値で行う。色域は extended Display P3 で、
/// その範囲外の値 (負値および 1.0 超) を切り捨てない ([ADR-0011] 決定 1)。
/// ここに入っている値は「表示できる色」ではなく「計算のための値」であり、
/// 表示できる範囲へ収める変換は出力段でしか起きない (同 決定 3)。
///
/// **成分はアルファを乗算済み** (premultiplied)。乗算するのは色が作業空間へ入る
/// 境界の 1 箇所だけで、以降の経路では乗算済みであることを不変条件として扱う
/// ([ADR-0011] 決定 4)。利用者が指定する色は乗算していない (straight) 表現なので、
/// 境界を越えるときは ``init(straightRed:green:blue:alpha:)`` を通す。
///
/// **成分は読むだけで、書き換えられない** ([#2756])。成分はアルファを掛けた値なので、``alpha`` だけを
/// 書き換えると乗算済みの約束が壊れる (半透明にしたつもりの色が下地を越えて光る)。値を変えるには
/// 作り直す — 不透明度を**掛けて**薄めるなら ``color(_:_:)-(Color,_)``、**置き換える**なら乗算していない
/// 値を ``red(_:)`` などで読んで ``color(_:_:_:_:)`` で作り直す、成分から作るなら
/// ``init(premultipliedRed:green:blue:alpha:)``。
///
/// **比べる・符号化する適合と、成分から直接作る API は隔離の外に置く** ([#2600])。値型の見た目
/// (``Rect/fill``・``Circle/fill``) として、隔離の外で作られ・比べられ・符号化される。
/// `Codable` の形は格納している 4 成分 (線形・アルファ乗算済み) のままで、キーは `red`・`green`・`blue`・
/// `alpha` である。**JSON から入る値は、どんな 4 つの数でも乗算済みとして受ける** — キーが `red` でも
/// 乗算していない値とは読まないので、書く側が乗算する。原色の移し替えを
/// 通る API (``display(red:green:blue:alpha:)``・``color(_:_:_:_:)`` など) も隔離の外から呼べる
/// ([#2389])。持ち主の無い、出した注意の記録は `Mutex` で守り、並べて呼んでも注意は 1 度だけ出る
/// (`SharedWarningLog`)。
///
/// [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
/// [#2389]: https://github.com/mokume-metal/mokume/issues/2389
/// [#2600]: https://github.com/mokume-metal/mokume/issues/2600
/// [#2756]: https://github.com/mokume-metal/mokume/issues/2756
public nonisolated struct Color: Sendable {
    /// 赤成分 (線形・アルファ乗算済み・作業空間の原色)。**読むだけで、書き換えられない。**
    ///
    /// 見た目の数として読む ``red(_:)`` は sRGB の 0–255 で、乗算していない値を返す。こちらは作業空間の
    /// 「計算のための値」で、目盛りが違う。`color(255, 0, 0, 128)` の `premultipliedRed` は 0.41 あまり
    /// (作業空間の赤 0.82 あまりに不透明度 128 / 255 を掛けた値) で、`red(_:)` は 255 を返す。
    public private(set) var premultipliedRed: Float
    /// 緑成分 (線形・アルファ乗算済み・作業空間の原色)。読むだけで、書き換えられない。目盛りは
    /// ``premultipliedRed`` と同じ。
    public private(set) var premultipliedGreen: Float
    /// 青成分 (線形・アルファ乗算済み・作業空間の原色)。読むだけで、書き換えられない。目盛りは
    /// ``premultipliedRed`` と同じ。
    public private(set) var premultipliedBlue: Float
    /// 不透明度。**0…1 の割合**で、1 が不透明。**読むだけで、書き換えられない。**
    ///
    /// 色の成分と違って乗算されない。`color(255, 0, 0, 128)` の `alpha` は 128 / 255 (0.502 あまり) である。
    ///
    /// 乗算していない成分から作った色 (``init(straightRed:green:blue:alpha:)`` と、それを通る
    /// ``display(red:green:blue:alpha:)``・``color(_:_:_:_:)`` など) では **0…1 に締まっている**。
    /// ``init(premultipliedRed:green:blue:alpha:)`` は作業空間の「計算のための値」なので締めない —
    /// 渡した値がそのまま残る。
    public private(set) var alpha: Float

    /// 不透明度を **255 が不透明の尺度**で読む。読むだけ。
    ///
    /// 0–255 で書いた不透明度は、ここで書いたとおりに読める。割合の ``alpha`` を 255 倍した値で、
    /// **丸めない** — 255 は尺度で、バイトへの量子化ではない。割合が 0.5 の色なら 127.5 を返す。
    ///
    /// ```swift
    /// let veil = color(255, 0, 0, 128)
    /// let fraction = veil.alpha    // 128 / 255 (0.502 あまり)
    /// let opacity = veil.alpha255  // 128
    /// ```
    ///
    /// 範囲の外も丸めない。0–255 の口 (``color(_:_:_:_:)`` など) は書いた不透明度を 0–255 に締めるが、
    /// ``init(premultipliedRed:green:blue:alpha:)`` で 0…1 の外の不透明度を持たせた色は、その 255 倍を返す。
    /// **数でない値・無限なら 0 を返す** (``red(_:)`` などの読み出しと同じ契約)。
    public var alpha255: Float {
        guard alpha.isFinite else { return 0 }
        return alpha * DisplayScale.maximum
    }

    /// アルファを乗算済みの成分から作る (作業空間の内側で使う形)。
    ///
    /// **どの値も締めない。** 渡した不透明度が 0…1 の外でもそのまま持つ。
    nonisolated public init(premultipliedRed red: Float, green: Float, blue: Float, alpha: Float) {
        self.premultipliedRed = red
        self.premultipliedGreen = green
        self.premultipliedBlue = blue
        self.alpha = alpha
    }

    /// アルファを乗算していない成分から作る (作業空間へ入る境界で使う形)。
    ///
    /// ここが [ADR-0011] 決定 4 の言う変換点。ここ以外で掛け戻しを書かない。
    ///
    /// **不透明度は 0…1 に締める。色の成分は締めない。** 成分は範囲の外の明るさとして
    /// 意味を持つ ([ADR-0011] 決定 1) が、不透明度は「どれだけ効かせるか」なので、0 より
    /// 透明にも 1 より不透明にもならない。締めずに掛けると、`alpha: -0.5` は下地を負の値へ
    /// 落とし、`alpha: 1.5` は塗りの色を越える ([ADR-0033] 決定 3 の改訂)。数でない不透明度は
    /// 締めずにそのまま残す (不透明に化けない)。
    ///
    /// [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
    /// [ADR-0033]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0033-color-specification-surface.md
    nonisolated public init(straightRed red: Float, green: Float, blue: Float, alpha: Float = 1) {
        // **この書き順を保つ。** Swift の `min` / `max` は第 1 引数の NaN を返すので、
        // `max(0, min(1, alpha))` と書くと NaN が 1 (不透明) に化ける
        let alpha = min(max(alpha, 0), 1)
        self.premultipliedRed = red * alpha
        self.premultipliedGreen = green * alpha
        self.premultipliedBlue = blue * alpha
        self.alpha = alpha
    }

    /// 利用者が見た目で指定する成分から作る (作業空間へ入る**入力側**の境界)。
    ///
    /// 成分は 0…1 の **sRGB のエンコードされた値** — 画面で見える明るさの
    /// 尺度で、線形の光の量ではない。0.5 と書けば「中くらいの灰色」であって、
    /// 光の量が半分という意味ではない。
    ///
    /// **原色は sRGB である** (Processing のリファレンスの色見本と同じ)。同じ 3 つの数を持つ
    /// sRGB の画像を読み込んだ色と、同じ作業空間の値になる。書き出した絵は作業空間の
    /// Display P3 を刻むので、彩度のある色のバイト列は書いた数と一致しない
    /// (`(0.8, 0.6, 0)` は `196, 155, 51` として書かれる)。灰色は一致する。
    ///
    /// [ADR-0011] 決定 3 の「入力側は作業空間へ入る時点で作業空間へ移す」を担う。
    /// 線形へ戻し、原色を作業空間へ移したうえでアルファを乗算する。
    ///
    /// **不透明度は 0…1 に締める。色の成分は締めない** — `alpha: 1.5` は 1 と同じ色になり、
    /// `red: 2` は白を越える明るさのまま残る (``init(straightRed:green:blue:alpha:)`` と同じ)。
    ///
    /// [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
    public static func display(
        red: Float, green: Float, blue: Float, alpha: Float = 1
    ) -> Color {
        let working = ColorPrimaries.working(
            fromSRGB: SIMD3(decodeComponent(red), decodeComponent(green), decodeComponent(blue)))
        return Color(
            straightRed: working.x, green: working.y, blue: working.z, alpha: alpha)
    }

    /// エンコードされた 1 成分を線形へ戻す。返す値は ``TransferFunction/decode(_:)`` と
    /// **ビット単位で同じ**で、速さだけが違う ([#2377])。
    ///
    /// ``color(_:_:_:_:)`` が整数 `k` (0…255) を渡すと、ここへ来る値は `Float(k) / 255` になる。
    /// その形の入力だけは `pow` を呼ばず、出口が使う 256 段の表 (``OutputStage/decodeLinear``) で
    /// 引く。表は同じ `decode` から作ってあるので、引いた値は呼び直した値と一致する。
    ///
    /// **表へ通す条件は「`Float(k) / 255` とビットまで等しい」である。** 値の近さで決めない —
    /// 近い値を表に丸めると、整数でない入力 (`color(map(noise(…)))` など) の結果が変わる。
    /// ビットで比べるので、符号も効く。`-0` は `Float(0) / 255` (+0) とビットが違うため表を通らず、
    /// `decode` の `-0` がそのまま原色の行列へ渡る。範囲の外・数でない値・無限は `k` の範囲か
    /// ビットの比較で落ち、`decode` へ回る (`NaN` は比較が偽になるので `Int` への変換に届かない)。
    ///
    /// [#2377]: https://github.com/mokume-metal/mokume/issues/2377
    private static func decodeComponent(_ encoded: Float) -> Float {
        let step = (encoded * 255).rounded()
        guard step >= 0, step <= 255 else { return TransferFunction.decode(encoded) }
        let index = Int(step)
        guard (Float(index) / 255).bitPattern == encoded.bitPattern else {
            return TransferFunction.decode(encoded)
        }
        return OutputStage.decodeLinear[index]
    }

    /// **線形の値**から作る不透明な色 (アルファ 1)。
    ///
    /// 成分は光の量そのもので、伝達関数を通さない — `0.5` は「光の量が半分」であって、
    /// 画面で見える中くらいの灰色ではない (それは ``display(red:green:blue:alpha:)``)。
    /// **1 を超えられる**ので、光の強さを表すのに使える (`linear(red: 2, green: 2, blue: 2)`
    /// は白の 2 倍の明るさ)。
    ///
    /// 名前が示すのは**目盛り**である ([ADR-0033] 決定 2)。同じ `red` という語で
    /// 3 つの目盛りが並ぶので、どれなのかは関数の名前だけが区別できる:
    ///
    /// | 関数 | `red` の意味 | 原色 |
    /// | --- | --- | --- |
    /// | ``linear(red:green:blue:)`` | 線形の 0–1 (1 を超えてよい) | 作業空間 (Display P3) |
    /// | ``display(red:green:blue:alpha:)`` | エンコード値の 0–1 | sRGB |
    /// | ``color(_:_:_:_:)`` | エンコード値の 0–255 | sRGB |
    ///
    /// この関数だけは**作業空間の値そのもの**を受けるので、原色を移さない
    /// ([ADR-0011] 決定 3 の改訂)。sRGB の外にある色はここで書ける。
    ///
    /// アルファが 1 なので、乗算済みと乗算前が一致し変換は起きない。
    ///
    /// [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
    /// [ADR-0033]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0033-color-specification-surface.md
    nonisolated public static func linear(red: Float, green: Float, blue: Float) -> Color {
        Color(premultipliedRed: red, green: green, blue: blue, alpha: 1)
    }

    /// 4 成分 (赤・緑・青・不透明度) がどれも有限か。
    ///
    /// 色の値を受ける口は、これが偽の色を断る ([#1706])。成分ごとに見る — SIMD の `min` /
    /// `max` でまとめて見ると、数でない成分が飛ばされて通ってしまう。
    ///
    /// [#1706]: https://github.com/mokume-metal/mokume/issues/1706
    var isFinite: Bool {
        hasFiniteRGB && alpha.isFinite
    }

    /// 赤・緑・青がどれも有限か。**不透明度は見ない。**
    ///
    /// 不透明度を使わない受け口 (光・材質・周囲) はこちらで見る ([#1706] の反証 3)。どれも乗算済みの
    /// 3 成分だけを読むので、不透明度で断ると絵に効かない成分のために置かなくなる。
    ///
    /// [#1706]: https://github.com/mokume-metal/mokume/issues/1706
    var hasFiniteRGB: Bool {
        premultipliedRed.isFinite && premultipliedGreen.isFinite && premultipliedBlue.isFinite
    }

    /// 完全に透明な色。
    public nonisolated static let transparent = Color(
        premultipliedRed: 0, green: 0, blue: 0, alpha: 0)

    /// 4 成分を GPU へ渡す並びのまま (乗算済み・線形)。
    var components: SIMD4<Float> { SIMD4(premultipliedRed, premultipliedGreen, premultipliedBlue, alpha) }
}

// 比べる・符号化する適合だけを隔離の外に置く (上の型の説明)。格納している 4 成分を
// そのまま比べ・書くので、合成に任せる
nonisolated extension Color: Equatable, Hashable {}

// 符号化のキーは格納の名前ではなく `red`・`green`・`blue`・`alpha` に据え置く。保存した値
// (`Rect`・`Circle` の `fill`・つまみの JSON) と `Schemas/` の `color` の形がこのキーで決まっている
nonisolated extension Color: Codable {
    private enum CodingKeys: String, CodingKey {
        case premultipliedRed = "red"
        case premultipliedGreen = "green"
        case premultipliedBlue = "blue"
        case alpha
    }
}
