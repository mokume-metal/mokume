// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore

// MIDI の入力と出力を、型の側からも作れるようにする (#4417・ADR-0051 決定 2)。**説明文の正本はインスタンスの側。**
extension Sketch {
    /// 接続されている MIDI デバイスの一覧 (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``midiDevices()`` と同じ。
    public static func midiDevices() -> [MIDIDevice] {
        typeReceiver.midiDevices()
    }

    /// MIDI デバイスの入力を受け取る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createMIDI(_:)`` と同じ。
    public static func createMIDI(_ device: MIDIDevice) -> MIDIPort {
        typeReceiver.createMIDI(device)
    }

    /// 記録したメッセージの列を、MIDI デバイスの代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createMIDI(messages:)`` と同じ。
    public static func createMIDI(messages: [[MIDIMessage]?]) -> MIDIPort {
        typeReceiver.createMIDI(messages: messages)
    }

    /// 接続されている MIDI の出力先の一覧 (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``midiOutputs()`` と同じ。
    public static func midiOutputs() -> [MIDIDevice] {
        typeReceiver.midiOutputs()
    }

    /// MIDI の出力先へ送る口を作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createMIDIOutput(_:)`` と同じ。
    public static func createMIDIOutput(_ device: MIDIDevice) -> MIDIOutput {
        typeReceiver.createMIDIOutput(device)
    }
}
