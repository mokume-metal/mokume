<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

**Command Line Tools や Xcode が使えない・古いとき、`mokume` が理由と直し方を名乗るようになった。** これまでは「The toolchain did not answer (exit code 1)」や `Toolchain: cannot tell — swift --version exited with code 1` と言うだけだった。いまは `swift` が答えなかったときに xcrun に聞き直し、xcrun が言った理由 (`xcrun: error: missing DEVELOPER_DIR path: …` など) を引いたうえで、理由に合った直し方を名乗る。道具が入っていなければ `xcode-select --install`、xcode-select の向き先が壊れていれば `sudo xcode-select --reset` か `--switch`、`DEVELOPER_DIR` や残った古い `SDKROOT` が立っていればそれを直すか外すこと、Xcode のライセンスに同意していなければ `sudo xcodebuild -license`、macOS の SDK が欠けていれば入れ直すこと。理由が分からないときは、`xcode-select -p` で使われている場所を確かめるよう言う。Swift が 6.2 より古く、スケッチの `swift-tools-version` が断られたときは、Command Line Tools 26 以降への更新を名乗る (`TOOLCHAINS` が古い toolchain を選んでいれば、それを先に言う)。

対象は、スケッチを組む `run`・`watch`・`render`・`replay`・`bundle` の失敗、`doctor` の Toolchain の行、`doctor` と MCP サーバが依存の版を名乗るときに `Package.swift` を読めなかった理由。

`mokume doctor` の Toolchain の行は、Swift の版が下限 (Swift 6.2 = Command Line Tools 26) を満たすかを、macOS の行と同じ形で名乗るようにもなった。
