<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`SketchSettings(smooth: false)` で、三角形で描く図形と立体の縁を滑らかにする処理を切り、描画を速くできるようになった。既定は `true` で、何も書かなければ縁は滑らかなままである。

小さな三角形を何万枚も重ねる絵で、フレーム時間に収まらないときに使う。`triangle`・`quad`・`beginShape`・SVG の `path`・絵を貼った `rect`・立体・`clip { }` の縁が階段状になる代わりに、滑らかにする前の速さに戻る (Apple M4 の 1920×1080 で、曲線の葉 20,000 枚が 5.8 ms から 2.5 ms)。`circle`・`rect`・線の縁は、`false` でも滑らかなまま変わらない。

起動のときに読む設定で、スケッチ全体と `createGraphics` の描き場所、`mokume render` の書き出しに同じく効く。
