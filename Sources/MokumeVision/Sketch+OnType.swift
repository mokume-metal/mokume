// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore

// 手の追跡を、型の側からも作れるようにする (#4417・ADR-0051 決定 2)。**説明文の正本はインスタンスの側。**
extension Sketch {
    /// 画像から手の関節点を読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createHandPose(_:arrival:)`` と同じ。
    public static func createHandPose(_ image: Image, arrival: (() -> Arrival?)? = nil) -> HandPose {
        typeReceiver.createHandPose(image, arrival: arrival)
    }

    /// 記録した結果の列を、推論の代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createHandPose(results:)`` と同じ。
    public static func createHandPose(results: [HandPoseResult?]) -> HandPose {
        typeReceiver.createHandPose(results: results)
    }
}
