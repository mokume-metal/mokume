<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`mokume watch` を作り直しの途中で終えたとき、`Package.swift` の評価やコンパイルのプロセスが残って動き続けることがあったのを直した。終わりに `swift` を止めた後、`swift` が残した配下のプロセスも止めてから終わる。`Package.swift` を書き換えた直後の、宣言を読み直している間に終えたときも同じ。
