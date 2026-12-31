<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`mokume run --record` の記録に、ポートや機材の状態 (`state`・`report`) とサーバにつないでいる相手の数 (`clientCount`) が載るようになり、`mokume replay` は同じフレームに同じ値を返す。記録の形式は版 4 (`"schemaVersion": 4`) になり、前の版で録った記録は流せなくなった。

これまでは、TCP・UDP・WebSocket・OSC・シリアル・MIDI・ゲームパッドの `state` などを読むスケッチの記録は「再現を保証しない」と名乗り、再生ではいつも `running` と 0 が返っていた。いまは「相手がつながったら描く」「ゲームパッドが抜けたら文字を出す」スケッチも、記録した実行と同じフレームで同じように動き、照合が一致する。

```swift
func draw() {
    background(0)
    if pad.state != .running { text("コントローラをつないでください", 40, 40) }   // 再生でも同じフレームに出る
}
```

記録か再生をしている実行では、`state`・`report` の状態・`clientCount` が変わるのはフレームの頭だけになる (外で起きた変化が見えるのは最大 1 フレーム遅れ、`noLoop()` で止めている間は次に描くフレームまで変わらない)。`stop()` した結果はすぐ見える。記録も再生もしていない実行は、これまでと変わらない。自分で書いた `Inlet` の `ExternalQueue` の `state` は、いままでどおり載らない。

移行: 版 3 の記録は `<記録> has version 3, and this mokume reads records of version 4` と理由を言って断られるので、同じスケッチを `mokume run --record <行き先>` で録り直す。記録を読む道具を自分で書いているなら、`Schemas/replay-record.schema.json` の `schemaVersion`・`start.states`・`steps[].states` を見る。
