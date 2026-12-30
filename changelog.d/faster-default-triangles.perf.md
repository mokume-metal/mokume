<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

三角形で描く図形 (`triangle`・`quad`・`beginShape`・SVG の `path` など) の GPU の仕事を、絵を変えずに減らした。コードの変更は要らない。

小さな三角形 40,000 枚と画面を覆う半透明 40 枚を重ねる絵は、Apple M4 の 1920×1080 で 1 フレーム 6.9 ms から 4.1 ms に、曲線の葉 20,000 枚は 5.8 ms から 3.5 ms になった。効き方は絵で違い、頂点ごとに色を変えた図形と、絵を貼った図形・字は、縮み方が小さい。`circle`・`rect`・立体の速さは変わらない。`SketchSettings(smooth: false)` でも、図形だけの絵は速くなる。
