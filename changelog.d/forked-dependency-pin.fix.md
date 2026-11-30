<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

fork や社内のミラーなど、別の名前のリポジトリから mokume を引いたスケッチでも、道具が依存している mokume の版を読めるようになりました。`.package(url: "https://github.com/alice/mokume-fork.git", …)` と `.product(name: "mokume", package: "mokume-fork")` で引いたスケッチの `mokume doctor` は、これまで `mokume dependency: cannot tell — no pin in Package.resolved (pointing at a path does this)` と言っていたところを、`mokume dependency: 0.47.0` (道具と食い違えばその旨) と名乗ります。スケッチを組む口の版の食い違いの行・共有のビルドの置き場・MCP の API の一覧も同じ版を読みます。どの依存を mokume と見るかは、宣言で product `mokume` を引いている依存で決めます (2 つの別の依存が引いていれば、どちらの版とも言いません)。identity が `mokume` の依存 (`mokume new` の雛形) の読み方は変わりません。そのため `Package.resolved` に `mokume` という名前の固定が無いときは、`mokume doctor`・MCP サーバ・起動時の名乗りもスケッチの `Package.swift` を評価します (`swift package dump-package`。SwiftPM のサンドボックスの中で動きます)。版が読めないとき、`mokume doctor` はその理由 (宣言を読めなかった・product `mokume` を引く依存が無い・パッケージを名指さずに引いている・パスで指した依存・2 つの依存が引いている) を分けて言います。
