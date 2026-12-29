<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

途中が壊れた動画を流すと、読めた最後のコマまで `Movie.image` に映るようになった。以前は、次のコマが読めないと分かった時点で止まり、1 つ前のコマが残っていた ([#4363](https://github.com/mokume-metal/mokume/issues/4363))。

`state` が `.disconnected` になるのは、読めないコマの位置へ着いたときで、以前より 1 コマ遅い。2 コマ目から読めない動画も、`createVideo(_:)` で作れて 1 コマ目が映る。以前は `MovieFailure.unreadable` を投げていた。
