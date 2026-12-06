<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

**Command Line Tools が無い・向き先が壊れているとき、`mokume run` / `watch` / `doctor` が直し方を名乗るようになった。** これまでは「The toolchain did not answer (exit code 1)」や `Toolchain: cannot tell — swift --version exited with code 1` と言うだけだった。いまは xcrun が言った理由 (`xcrun: error: missing DEVELOPER_DIR path: …` など) を引いたうえで、`xcode-select --install` で入れられること・`xcode-select -p` で使われている場所を確かめられることを名乗る。`DEVELOPER_DIR` が立っているときは、それが xcode-select の選択より先に効くことも言う。

`mokume doctor` の Toolchain の行は、Swift の版が下限 (Swift 6.2 = Command Line Tools 26) を満たすかを、macOS の行と同じ形で名乗るようになった。古い Command Line Tools のままだと、組み立てがひな形の `swift-tools-version` を断る誤りしか出さないため。
