<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

三角形で描く図形 (`triangle`・`quad`・`beginShape`・SVG の `path`・絵や `shader()` を付けた `rect` など・立体) の縁が、`circle` や `rect` と同じく滑らかに出るようになった。これまでは縁が画素の階段になり、1 つの SVG の中で円は滑らかなのに葉の形はギザギザ、`texture()` を足しただけで `rect` の縁が粗くなる、と質が割れていた。

三角形の経路を含む描き切りだけを 4x の多標本で描き、`circle`・`rect`・線だけの絵は今までどおり 1 標本で、絵も速さも変わらない。三角形の経路を含む絵は縁の画素の値が変わる (位置・大きさは変わらない)。
