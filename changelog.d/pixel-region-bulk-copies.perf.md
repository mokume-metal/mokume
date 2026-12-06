<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`get(x, y, w, h)` での画面の領域の読み出し・`Image.cropped`・`Image.filtered`・`Image.fill`・`Canvas.read(numbers)`・書き出しの読み戻しで、1 画素ずつ回していた写しを行ごと・まとめての写しにした。100 万画素に満たない絵へカメラや動画のコマを書くときも、8 bit の中間の並びを作らず 1 回の走査で作業空間の値にする。返す画素の値はビットまで変わらないので、絵は変わらない。
