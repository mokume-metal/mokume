<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`mokume run --record` の記録が、TCP・UDP・WebSocket で届いた文字列を、届いたフレームの番号と時刻つきで持つようになり、`mokume replay` はポートを開かずに同じフレームへ届けるようになった。

`createTCPServer(_:)`・`createWebSocketServer(_:)`・`createTCPClient(_:_:)`・`createWebSocketClient(_:)`・`createUDP(listen:send:)` で受けるスケッチの記録は、これまで「再現を保証しない (スケッチの外から届く入力)」と名乗っていた。これからは届いた文字列が記録の回ごとの `external` に載り、再生では同じフレームの `messages` に入るので、照合が一致する。再生は受け口も繋ぎも作らず、送っても何も出ない。記録した列を流す `createTCPServer(messages:)` などの 5 つも名乗らなくなった。

外のパッケージの入力ソースも同じ仕組みに乗る。`ExternalQueue`・`ExternalInput` から取り出した `Codable` な値は記録に載り、再生では同じフレームの `take()` が記録の値を返す (再生中に届いた値は捨てる)。実物のポートやデバイスを開く前に、新しい `isReplaying` を読んで、`true` なら開かない。

```swift
extension Sketch {
    func createDoorbell() -> Doorbell {
        let bell = Doorbell()
        if !isReplaying { bell.listen() }   // 記録の再生ではポートを開かない
        attach(bell)
        return bell
    }
}
```

束 (`plugins`) で足す入力ソースは、`open()` の中で `isReplaying` を読める (持ち主のスケッチから、または入力ソース自身が `SketchPart` を名乗って)。外から届く値は、すべて入れ物を通して渡す。`supply()` で入れ物から `take()` せずに終わった入力ソースは、記録が値を持てないので「再現を保証しない」と名乗る。

記録に載るのは届いた値だけである。入力ソースの `state`・`clientCount`・`report` は載らないので、記録か再生をしている実行でこれらを読むと「再現を保証しない」と理由つきで名乗る。`setup()` の中や `Task` の続きで `take()` した値も載らず、そう名乗る。ゲームパッド・MIDI・OSC・シリアル・カメラ・マイク・手の姿勢は、いまどおり名乗り、再生でも実物を開く (OSC は実際に送る)。

再生は、記録の値を同じ名前の入れ物へ、最初に取り出した順で返す。記録は入れ物ごとに最初に取り出したフレームと値の型を持ち、再生で合わなければその回の食い違い (`external`) と名乗る。同じフレームで最初に取り出す同じ型の 2 つの入れ物 (同じ宛先の `createTCPClient(_:_:)` 2 本など) を、記録の後に入れ替えたスケッチは見分けられない。

記録には届いた文字列と、ポートの名前 (`createTCPClient(_:_:)` の宛先・`createWebSocketClient(_:)` の URL) がそのまま載る。人に渡す前に中を見る。
