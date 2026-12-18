<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

色の値 (`Color`) の成分が `premultipliedRed`・`premultipliedGreen`・`premultipliedBlue` という名前の**読むだけ**のプロパティになり、不透明度は割合の `alpha` と 255 尺度の `alpha255` で読むようになりました ([#2756](https://github.com/mokume-metal/mokume/issues/2756))。`alpha` も読むだけで、外から書き換えられません。成分はアルファを掛けた線形の値で、`alpha` だけを書き換えると乗算済みの約束が壊れ、半透明にしたつもりの色が下地を越えて光っていました (`var veil = color(255, 255, 255); veil.alpha = 0.3` の後の `fill(veil)` など)。この書き換えはコンパイルエラーになり、成分の名前も、sRGB の 0–255 を返す `red(_:)` と取り違えないものになりました。

成分の移行は、使い方ごとに次のとおりです。

| これまで | これから |
| --- | --- |
| `c.red`・`c.green`・`c.blue` で作業空間の値を読む (`Sketches/NoiseAndSeed.swift` の `lerp(early.red, late.red, lateness)` など) | `c.premultipliedRed`・`c.premultipliedGreen`・`c.premultipliedBlue`。値は同じ (アルファを掛けた線形の値) |
| 見た目の数 (sRGB の 0–255) として読むつもりで `c.red` と書いた | `red(c)`・`green(c)`・`blue(c)`。乗算していない sRGB の値が返る |
| 不透明な色の不透明度を置く (`var veil = color(255, 255, 255); veil.alpha = 0.3`) | `color(veil, 0.3 * 255)` (0–255)。不透明な色なら、掛けても置き換えと同じ値になる |
| **半透明**の色の不透明度を**置き換える** (`veil.alpha = 0.3`) | `color(red(veil), green(veil), blue(veil), 0.3 * 255)` — 乗算していない値を読んで作り直す。`color(veil, 0.3 * 255)` は**掛ける**口なので、半透明の色では別の値になる (割合 0.5 の色なら 0.15) |
| 薄める (作品の `fade` のように、成分と不透明度を同じ率で手で縮めていた) | `color(c, rate * 255)` — 色が持つ不透明度に掛ける。置き換えではない |
| 成分を書き換えて作り直す (`c.red = 0.2`) | `Color(premultipliedRed: …, green: …, blue: …, alpha: …)` で作り直す |

**`c.red` で出る修正候補は当てないでください。** 同じ版で名前の付いた色 `Color.red` が入ったので、`c.red` は「static member 'red' cannot be used on instance of type 'Color'」になり、コンパイラが `c` を `Color` に置き換える修正候補を出します。当てると、成分を読むつもりの式が名前の付いた赤を指します。上の表のとおり `c.premultipliedRed` (作業空間の値のまま) か `red(c)` (sRGB の 0–255) へ直してください。`c.green`・`c.blue` も同じです。

作り直す口 (`color(_:_:_:_:)`) は、不透明度 0 の色から色みを取り戻せません (乗算済みの値は成分が 0 に潰れる)。そういう色の不透明度を置き換えても、黒の色が返ります。

**不透明度の読み出し。** `let c = color(255, 0, 0, 128)` なら、`c.alpha` は割合の 128 / 255 (0.502 あまり)、新しい `c.alpha255` は 255 尺度の 128 です。`alpha255` は丸めません (割合 0.5 の色なら 127.5)。**トップレベルの `alpha(c)` は非推奨になりました。** 呼び出しはこれまでどおり組み上がり、同じ値を返しますが、警告が出ます。`alpha(c)` は `c.alpha255` に置き換えてください — 範囲の外の値・数でない値も含めて、どの色でも同じ値が返ります (`alpha(get(10, 10))` → `get(10, 10).alpha255`)。**`alpha(_:)` は、次の破壊的変更の版で削除します。** `red(c)`・`green(c)`・`blue(c)` と HSB の読み出しは残ります。

**JSON の形は変わりません。** キーは今までどおり `red`・`green`・`blue`・`alpha` で、`Rect`・`Circle` の `fill` に入れて保存した値も、つまみの JSON (`params.json` と `Schemas/` の `color`) も、そのまま読み書きできます。**ただし、この入口は乗算済みの値として受けます。** JSON から入る口 (`Color` の `Codable` とつまみの JSON) は、どんな 4 つの数でも乗算済みとして受けるので、キーが `red` でも、乗算していない色を書くと半透明の色が明るくなります (書く側が乗算します)。これは変わらず、成分の名前だけが読む側で改まりました。描く結果は変わりません。
