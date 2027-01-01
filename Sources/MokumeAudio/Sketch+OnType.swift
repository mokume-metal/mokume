// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore

// 音を、型の側からも作れるようにする (#4417・ADR-0051 決定 2)。**説明文の正本はインスタンスの側。**
extension Sketch {
    /// マイクを開く (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createAudioIn(device:)`` と同じ。
    public static func createAudioIn(device: AudioDevice? = nil) -> AudioIn {
        typeReceiver.createAudioIn(device: device)
    }

    /// 音声ファイルを、マイクの代わりに解析する (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createAudioIn(file:)`` と同じ。
    public static func createAudioIn(file: String) throws(AudioFailure) -> AudioIn {
        try typeReceiver.createAudioIn(file: file)
    }

    /// 用意したサンプル列を、マイクの代わりに解析する (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createAudioIn(samples:sampleRate:)`` と同じ。
    public static func createAudioIn(samples: [Float], sampleRate: Float) throws(AudioFailure) -> AudioIn {
        try typeReceiver.createAudioIn(samples: samples, sampleRate: sampleRate)
    }

    /// 接続されている音声入力デバイスの一覧 (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``audioInputDevices()`` と同じ。
    public static func audioInputDevices() -> [AudioDevice] {
        typeReceiver.audioInputDevices()
    }

    /// 音声ファイルを読み込む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadSound(_:)`` と同じ。
    public static func loadSound(_ file: String) throws(AudioFailure) -> SoundFile {
        try typeReceiver.loadSound(file)
    }

    /// 正弦波のオシレータを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createSinOsc()`` と同じ。
    public static func createSinOsc() -> SinOsc {
        typeReceiver.createSinOsc()
    }

    /// 矩形波のオシレータを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createSqrOsc()`` と同じ。
    public static func createSqrOsc() -> SqrOsc {
        typeReceiver.createSqrOsc()
    }

    /// 三角波のオシレータを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createTriOsc()`` と同じ。
    public static func createTriOsc() -> TriOsc {
        typeReceiver.createTriOsc()
    }

    /// のこぎり波のオシレータを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createSawOsc()`` と同じ。
    public static func createSawOsc() -> SawOsc {
        typeReceiver.createSawOsc()
    }

    /// ホワイトノイズを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createWhiteNoise()`` と同じ。
    public static func createWhiteNoise() -> WhiteNoise {
        typeReceiver.createWhiteNoise()
    }

    /// ピンクノイズを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createPinkNoise()`` と同じ。
    public static func createPinkNoise() -> PinkNoise {
        typeReceiver.createPinkNoise()
    }

    /// ブラウンノイズを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createBrownNoise()`` と同じ。
    public static func createBrownNoise() -> BrownNoise {
        typeReceiver.createBrownNoise()
    }

    /// エンベロープを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createEnv()`` と同じ。
    public static func createEnv() -> Env {
        typeReceiver.createEnv()
    }

    /// ローパスフィルタを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createLowPass()`` と同じ。
    public static func createLowPass() -> LowPass {
        typeReceiver.createLowPass()
    }

    /// ハイパスフィルタを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createHighPass()`` と同じ。
    public static func createHighPass() -> HighPass {
        typeReceiver.createHighPass()
    }

    /// バンドパスフィルタを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createBandPass()`` と同じ。
    public static func createBandPass() -> BandPass {
        typeReceiver.createBandPass()
    }

    /// リバーブを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createReverb()`` と同じ。
    public static func createReverb() -> Reverb {
        typeReceiver.createReverb()
    }

    /// ディレイを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createDelay()`` と同じ。
    public static func createDelay() -> Delay {
        typeReceiver.createDelay()
    }
}
