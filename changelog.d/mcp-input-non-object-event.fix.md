<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

MCP の道具 `input` に渡した `events` の配列に、オブジェクトでない要素 (数・文字列・`null` など) が 1 つ混じっても、残りの出来事がスケッチに届くようになった ([#4336](https://github.com/mokume-metal/mokume/issues/4336))。これまでは `{"events": [5, {"type": "mouseMoved", "x": 5, "y": 6}]}` の呼び出し全体を `events needs an array of events` と断り、正しい `mouseMoved` も届かなかった。いまは読めない 1 件だけを `ignored` に数え、`accepted` 1・`ignored` 1 を返す。

中身を誤った呼び出しが、断りではなく成功で返るようになるので、送った出来事がすべて読まれたかは応答の `ignored` で確かめる。`events` が無い・`null`・配列でないときは、これまでどおり断る。

残りの出来事が届くのは、スケッチが依存する mokume が 0.9.0 以降のときである。それより前の版は、読めない 1 件があると要求ごと読めず、応答を返さない。そのときの `input` は、すぐに断る代わりに、期限まで待ってから応答が無いと伝える。
