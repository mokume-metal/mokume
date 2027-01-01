// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore

// 記録を流すゲームパッドを、型の側からも作れるようにする (#4417・ADR-0051 決定 2)。**説明文の正本はインスタンスの側。**
extension Sketch {
    /// 記録した入力の列を、ゲームパッドの代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createGamepad(inputs:)`` と同じ。
    public static func createGamepad(inputs: [GamepadInput?]) -> Gamepad {
        typeReceiver.createGamepad(inputs: inputs)
    }
}
