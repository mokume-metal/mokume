<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

写す範囲を手前の面の 4 つの端で決める透視投影 `frustum(left, right, bottom, top, near, far)` を追加した (Processing の `frustum()` に当たる)。ラベル付きの形 `frustum(left:right:bottom:top:near:far:)` と、`Camera.Projection` の `.frustum(…)` もある。範囲を片寄せできるので、画面の一部だけを大きく写したり、横に並べた複数の画面へ 1 つの場面を分けて写したりできる。`ortho()` と同じく、`top` のほうが `bottom` より小さい数になる。 `Camera.Projection` を `switch` で網羅しているスケッチは、`.frustum` の case を足す。
