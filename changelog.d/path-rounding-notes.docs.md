<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`Path` の `nearestPoint(to:)` と `intersections(with:)` の説明文に、座標の丸めで約束から外れる形を書き足した。遠くで作った形や問う点を `Float` の計算で原点の近くへ動かすと、`nearestPoint(to:)` は同じ距離の点のうち最初でない点を返すことがある。座標の刻みに比べてごく薄い形 (ごく小さい形や、角がごく浅い形) を重ねると、`intersections(with:)` は角を落としたり、余分な点を返したりすることがある。どちらも避け方を添えた。返す値は変わらない。
