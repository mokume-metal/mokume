<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`Path` の `contains(_:)`・`nearestPoint(to:)`・`intersections(with:)` の説明文に、答えるのはパス自身の座標で、`rotateX()` や `camera()` の下で描いたパスでは画面の座標と食い違うことを書いた。返す値は変わらない。

見た目どおりに当てる方法も 2 つ載せた。角を `screenX()`・`screenY()` で画面へ写してパスを作り直す例と、`spacePosition(screenX:screenY:depth:)` で画面の点をパスの座標へ戻す例で、後のほうは曲線のパスにもそのまま問える。
