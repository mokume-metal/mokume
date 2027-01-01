<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

API リファレンスの例を、作り直さないリソースを `let` で宣言して `init() throws` で作る書き方に揃えました ([#4184](https://github.com/mokume-metal/mokume/issues/4184))。画像・オフスクリーンバッファ・シェーダ・数の並び・計算・効果・パーティクル・モデル・表・JSON・XML の例が対象です。`var tile: Image!` と `setup()` の書き方は、これまでどおり使えます。

`createShape { }` で作る図形は `Self.` で呼べないので、`var` と `setup()` のままです。作る前に `blendMode(_:)` や `shader(_:)` を決めておくパーティクルと、読み込みを待たない `request…` の例、値が無いことを扱う例、音・カメラ・MIDI・ゲームパッドの例も、これまでの書き方です。

`mokume new --from` で写せる例から、`data/` の下のファイルを読む例 (JSON・表・XML の例と、表の値を使う `map` の例) を外しました。写したスケッチは、読むファイルが無いので動きませんでした。
