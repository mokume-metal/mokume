<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

音・カメラ・動画・手の関節点・通信・MIDI・シリアル・ゲームパッドも、`let` で宣言して `init` で埋められるようになりました ([#4417](https://github.com/mokume-metal/mokume/issues/4417))。`loadSound`・`createSinOsc`・`createReverb`・`createAudioIn`・`createCapture`・`createVideo`・`createHandPose`・`createOSC`・`createTCPServer`・`createMIDI`・`createSerial`・`createGamepad` など、`setup()` で呼んでいた作る API を、`init` の中では `Self.` を付けて呼びます。名前・引数・投げるエラーは、付けない形と同じです。デバイスを選ぶ一覧 (`captureDevices()`・`audioInputDevices()`・`serialPorts()`・`midiDevices()`・`midiOutputs()`) も同じに呼べます。

```swift
final class Mirror: Sketch {
    let camera: Capture
    let osc: SinOsc

    init() throws {
        camera = try Self.createCapture()
        osc = Self.createSinOsc()
    }

    func setup() { osc.play() }
    func draw() { image(camera.image, 0, 0, width, height) }
}
```

`init` で作ったものは、`setup()` で作ったものと同じに実行へ加わり、実行の終わりに止まります。`var camera: Capture!` と `setup()` の書き方は、これまでどおり使えます。部品 (`SketchPart` を名乗った型) からは、これまでどおり呼べません。
