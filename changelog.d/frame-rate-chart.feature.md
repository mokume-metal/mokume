<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`mokume run` / `mokume watch` の端末の状態欄で、フレームレートが直近 60 秒のグラフになった。1 列が 1 秒の縦棒で、縦軸は 0 からスケッチが宣言した `frameRate` まで。見出しの行に `release · target 60 fps   now 57.8  avg 58.2  min 31  stalled 2s` のように、構成・いまの速さ・平均・最小・止まっていた秒数を並べる。測れなかった秒は `·` で示し、0 fps と区別する。棒の色は、宣言した速さの 95 % 以上・75 % 以上・それ未満で変わる (`NO_COLOR` では色だけが消える)。

幅が 70 桁に満たない端末では点字の折れ線になり、もっと狭い・低い端末ではこれまでの 1 行のままになる。`--plain`・パイプやファイルへの出力・MCP サーバの経路の出力は変わらない。
