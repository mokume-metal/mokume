<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

色の値の型 `LinearRGBA` が `Color` に改名され、`fill(.red)` や `Rect(…, fill: .orange)` のように CSS 2.1 の 17 色を名前で書けるようになりました ([#2595](https://github.com/mokume-metal/mokume/issues/2595))。入門で最初に触る型の名前としては難しかったので、手本 (p5.js・SwiftUI) の呼び方に近い普通の英単語に合わせました。別名 (`typealias LinearRGBA = Color`) は置かないので、綴りを直してください。型の意味は変わりません — 作業空間の値 (線形・乗算済み) を持ち、作り方の `.linear(…)`・`.display(…)` が目盛りを名乗ります。

**移行は、`LinearRGBA` を `Color` に置き換えるだけです。** ファイル全体を置換するなら `\bLinearRGBA\b` → `Color` で足ります。引数・戻り値・`@Param var ink: LinearRGBA`・`Rect(…, fill: LinearRGBA)` など、型を書いていた所すべてが対象です。`LinearRGBA.linear(red:green:blue:)`・`LinearRGBA.display(…)`・`LinearRGBA.transparent` は `Color.linear(…)` などになります。JSON の形は変わりません (キーは `red`・`green`・`blue`・`alpha` のまま)。`print(c)` などの既定の表示は `LinearRGBA(red: …)` から `Color(premultipliedRed: …)` に変わります (成分の名前が改まった分は、同じ版の成分の断片を見てください)。

SwiftUI を取り込んだファイルで使うときは、`Color` が SwiftUI の `Color` と同名になります。`'Color' is ambiguous for type lookup` と出たら、`mokume.Color` と `SwiftUI.Color` と書き分けてください。

**名前の付いた色** は 17 色で、名前も値も CSS と同じです: `.black`・`.silver`・`.gray`・`.white`・`.maroon`・`.red`・`.purple`・`.fuchsia`・`.green`・`.lime`・`.olive`・`.yellow`・`.navy`・`.blue`・`.teal`・`.aqua`・`.orange`。

```swift
fill(.red)
circle(100, 100, 40)

var brick = Rect(left: 24, top: 48, width: 40, height: 14, fill: .orange)
brick.fill = .navy
```

`.orange` は `color(255, 165, 0)` と同じ色です。`.green` は CSS の暗い緑 (`#008000`) で、SwiftUI の `.green` とは違います。明るい緑は `.lime` です。ほかの色は `color(hex:)` か `color(r, g, b)` で作ってください。

同じ版で、色の値の成分の名前も改まりました (`c.red` → `c.premultipliedRed`・書き換えは不可。[#2756](https://github.com/mokume-metal/mokume/issues/2756))。**`c.red` と書いた所は、`Color.red` (名前の付いた赤) と同じ綴りなので、コンパイラが `c` を `Color` に置き換える修正候補を出します。この候補は当てないでください** — 直し方は成分の断片の対応表にあります。
