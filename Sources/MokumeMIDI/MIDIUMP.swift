// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// UMP (Universal MIDI Packet) の語の並びを、メッセージへ読む (送るときは ``encode(_:)`` で書く)。**CoreMIDI にも機材にも触れない**
/// 純粋な関数で、検査が語を直に渡して回す。
///
/// CoreMIDI を `MIDIInputPortCreateWithProtocol` の MIDI 1.0 の写像で開くと、機材が MIDI 2.0 でも
/// 1.0 のチャンネルボイス (7 ビット) に落ちて届く。読むのはその形である。
///
/// **UMP の group は読まない。** MIDI 1.0 の口は端点ごとに受けるので、1 つの端点には group 0 の 1 本だけが届く
/// (届いたら group を問わず同じに読み、クロックは合算で数える)。システムリセット (0xFF) は拍を戻さず読み飛ばす。
///
/// | UMP の種別 | 扱い |
/// | --- | --- |
/// | 0 (ユーティリティ) | 読み飛ばす (数えない) |
/// | 1 (クロック・開始・停止などのシステム) | クロック (0xF8)・開始 (0xFA)・再開 (0xFB)・停止 (0xFC)・曲の位置 (0xF2) を読む。ほか (アクティブセンシング・リセット・MIDI タイムコード・曲の選択など) は読み飛ばす (数えない) |
/// | 2 (MIDI 1.0 チャンネルボイス) | ノートオン・ノートオフ・コントロールチェンジを読む。ほかは「読めない」 |
/// | それ以外 (SysEx など) | 「読めない」 |
nonisolated enum MIDIUMP {
    /// 語の並びから読み出したもの 1 つ。
    enum Item: Equatable {
        case message(MIDIMessage)
        /// 読めずに捨てたもの 1 件。
        case unreadable
    }

    /// 語の並びを、前から 1 つずつ読む。受けるスレッドで使うので、結果を配列に溜めない (確保しない)。
    ///
    /// 語の並びは写さない。`words` が有効な間だけ使う。
    struct Reader {
        private let words: UnsafeBufferPointer<UInt32>
        private var index = 0

        init(_ words: UnsafeBufferPointer<UInt32>) { self.words = words }

        /// 次の 1 つ。数えずに読み飛ばすものは飛ばし、終わりなら `nil`。途中で切れた末尾は「読めない」1 件と数える。
        mutating func next() -> Item? {
            while index < words.count {
                let word = words[index]
                let size = MIDIUMP.wordCount(ofType: Int(word >> 28))
                guard index + size <= words.count else {
                    index = words.count
                    return .unreadable
                }
                index += size
                switch word >> 28 {
                case 0:
                    continue
                case 1:
                    if let message = MIDIUMP.system(word) { return .message(message) }
                case 2:
                    return MIDIUMP.channelVoice(word).map(Item.message) ?? .unreadable
                default:
                    return .unreadable
                }
            }
            return nil
        }
    }

    /// メッセージ 1 つを、MIDI 1.0 の写像の UMP 1 語 (group 0) へ書く。``Reader`` の逆。
    ///
    /// 範囲に収まらないメッセージ (``MIDIMessage/isValid`` が `false`) は `nil`。
    static func encode(_ message: MIDIMessage) -> UInt32? {
        guard message.isValid else { return nil }
        switch message {
        case .noteOn(let channel, let note, let velocity):
            return channelVoice(0x90, channel, note, velocity)
        case .noteOff(let channel, let note, let velocity):
            return channelVoice(0x80, channel, note, velocity)
        case .controlChange(let channel, let controller, let value):
            return channelVoice(0xB0, channel, controller, value)
        case .clock: return 0x10F8_0000
        case .start: return 0x10FA_0000
        case .continue: return 0x10FB_0000
        case .stop: return 0x10FC_0000
        case .songPosition(let sixteenths):
            return 0x10F2_0000 | UInt32(sixteenths & 0x7F) << 8 | UInt32((sixteenths >> 7) & 0x7F)
        }
    }

    private static func channelVoice(_ status: UInt32, _ channel: Int, _ first: Int, _ second: Int) -> UInt32 {
        0x2000_0000 | (status | UInt32(channel - 1)) << 16 | UInt32(first) << 8 | UInt32(second)
    }

    /// メッセージ種別ごとの語の数 (UMP の仕様の表)。
    static func wordCount(ofType type: Int) -> Int {
        switch type {
        case 0x0, 0x1, 0x2, 0x6, 0x7: 1
        case 0x3, 0x4, 0x8, 0x9, 0xA: 2
        case 0xB, 0xC: 3
        default: 4
        }
    }

    /// システムの 1 語。拍を数える 5 種だけを読み、ほかは `nil` (読み飛ばす)。
    ///
    /// 曲の位置は 14 ビットで、データ 1 が下位 7 ビット・データ 2 が上位 7 ビット。
    private static func system(_ word: UInt32) -> MIDIMessage? {
        switch (word >> 16) & 0xFF {
        case 0xF8: .clock
        case 0xFA: .start
        case 0xFB: .continue
        case 0xFC: .stop
        case 0xF2: .songPosition(sixteenths: Int((word >> 8) & 0x7F) | Int(word & 0x7F) << 7)
        default: nil
        }
    }

    /// MIDI 1.0 チャンネルボイスの 1 語。読めない種類は `nil`。
    private static func channelVoice(_ word: UInt32) -> MIDIMessage? {
        let status = Int((word >> 16) & 0xF0)
        let channel = Int((word >> 16) & 0x0F) + 1
        let first = Int((word >> 8) & 0x7F)
        let second = Int(word & 0x7F)
        switch status {
        case 0x80: return .noteOff(channel: channel, note: first, velocity: second)
        // 速度 0 のノートオンは、そのまま返す。ノートオフにするのは入れ物 (``MIDIInbox/receive(_:hostTime:)``)
        // で、機材から届いたものも注入した列も同じ 1 か所を通す
        case 0x90: return .noteOn(channel: channel, note: first, velocity: second)
        case 0xB0: return .controlChange(channel: channel, controller: first, value: second)
        default: return nil
        }
    }
}
