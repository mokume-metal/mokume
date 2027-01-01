// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore

// カメラと動画を、型の側からも作れるようにする (#4417・ADR-0051 決定 2)。**説明文の正本はインスタンスの側。**
extension Sketch {
    /// カメラを開く (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createCapture(_:_:device:mirrored:)`` と同じ。
    public static func createCapture(
        _ width: Int = 640, _ height: Int = 480, device: CaptureDevice? = nil, mirrored: Bool = false
    ) throws(ImageFailure) -> Capture {
        try typeReceiver.createCapture(width, height, device: device, mirrored: mirrored)
    }

    /// 記録した画像の列を、カメラの代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createCapture(frames:mirrored:)`` と同じ。
    public static func createCapture(frames: [DisplayImage], mirrored: Bool = false) throws(ImageFailure) -> Capture {
        try typeReceiver.createCapture(frames: frames, mirrored: mirrored)
    }

    /// 接続されているカメラの一覧 (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``captureDevices()`` と同じ。
    public static func captureDevices() -> [CaptureDevice] {
        typeReceiver.captureDevices()
    }

    /// 動画ファイルを開く (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createVideo(_:)`` と同じ。
    public static func createVideo(_ file: String) throws(MovieFailure) -> Movie {
        try typeReceiver.createVideo(file)
    }
}
