<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

**`mokume` が期限で打ち切った `swift` の問いが、`Package.swift` の評価やコンパイルを裏に残さなくなった。** `doctor` や MCP が宣言を読む問い (期限 15 秒)、`run`・`bundle` などが依存の木を引く問い (期限 30 秒)、道具立ての聞き直しは、期限を越えると直接の子だけを止めていたので、評価に時間のかかる `Package.swift` では宣言の評価が親の居ないプロセスとして動き続けていた。打ち切るときは、子が起こした孫・曾孫まで止めてから終わらせ、全員が消えてから戻る。期限の内に答えた問いの振る舞いは変わらない。
