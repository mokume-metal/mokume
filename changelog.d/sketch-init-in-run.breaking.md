<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

スケッチの `init` が、`setup()` と同じくスケッチの実行の中で呼ばれるようになり、`init` の中でも `width`・`height` が設定の大きさを返し、`loadStrings`・`loadImage`・`createGraphics` などが働くようになりました ([#4183](https://github.com/mokume-metal/mokume/issues/4183))。`init` は `throws` で書け、投げたら `setup()` が投げたときと同じく、`setup()` も `draw()` も呼ばずに起動の失敗として止まります (`init() threw, so the sketch did not start: …`)。

```swift
final class Words: Sketch {
    static var settings: SketchSettings { .size(800, 600) }
    var radius: Float = 0
    var words: [String] = []

    init() throws {
        radius = min(width, height) / 2              // 300
        words = try loadStrings("assets/words.txt")
    }

    func draw() { circle(width / 2, height / 2, radius * 2) }
}
```

実行の中で作られるのは、`Game.main()`・`SketchView(Game())`・`HeadlessRun(Game())` のように実体を作る式をそのまま渡したときです (書き方はこれまでと同じです)。先に作った実体 (`@State private var game = Game()` を `SketchView(game)` に渡すなど) の `init` は、これまでどおり実行の外で走ります。語彙はスケッチ自身のメンバなので、`let` のプロパティを全部埋める前には呼べません。`init` で決める値は、初期値を持つプロパティに書いてください。

移行: 投げない `init()` だけを書いたスケッチは、そのまま動きます。`RenderFailure` を `switch` で網羅している場合は、新しい `initFailed(reason:)` の case が足りないとコンパイル時に指摘されるので、case を足してください (文面は `\(failure)` で人向けに出せます)。`Sketch` の型から `S()` で実体を作る総称的なコードは、要件が `init() throws` になったので `try S()` と書いてください。
