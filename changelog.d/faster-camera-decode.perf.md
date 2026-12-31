<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

カメラや動画の 100 万画素に満たないコマを絵へ取り込む時間が、約 3 分の 2 になった (M3 Max で、640×480 は 0.94 ms から 0.62 ms、1280×720 は 2.85 ms から 1.88 ms)。大きいコマの画素を `get()` などで CPU から読むときも、同じ変換を通るので速くなる。取り込んだ色は変わらない。
