<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

API リファレンスに「数の型」の節を足しました。渡すときは `Float`・`Double`・`Int` のどれでも構わないこと、mokume の API が返す数は `Float` であること、変換が要るのはAPI から受け取った数と自分の数を混ぜて計算するときだけであること、個数や添字が `Int` のままであることを 1 箇所にまとめています。

参照スケッチの明示変換も 69 個から 59 個に減らしました。整数どうしの計算で済む場所 (`Float(index) * 80` のような形) を、そのまま整数で書いています。
