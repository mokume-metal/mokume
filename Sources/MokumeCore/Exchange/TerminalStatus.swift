// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 道具の端末の状態欄へ、走っているスケッチが 0.25 秒ごとに渡す答え (`Schemas/terminal-status.schema.json`)。
///
/// **運ぶ経路は子の標準出力そのもの**で、道具が子ごとに開いた擬似端末を通る。答えは端末の制御列
/// (OSC: `ESC ] 5113 ; <JSON> BEL`) に包む。経路が子ごとなので、届いた答えがどの子のものかを照合する
/// 必要が無く、ログと同じ順序で届く。道具が抜き取らずに端末へ流れても、端末は知らない OSC を
/// 捨てるので画面は崩れない。
///
/// **答えるのは、道具が ``StartupReads/terminalStatus`` を渡したときだけ。** 渡されない子 (直に走らせた・
/// 管へ出した・MCP サーバの経路) の出力は 1 バイトも変わらない (ADR-0029 決定 5)。
nonisolated package struct TerminalStatusRecord: Codable, Equatable, Sendable {
    /// この形式の版。
    package static let currentVersion = 1

    package let schemaVersion: Int
    /// 答えたプロセスの番号。
    package let pid: Int32
    /// これまでに描いたフレームの数。0 なら 1 枚目はまだ出ていない。
    package let frames: Int
    /// 直近 1 秒の速さ。**進んでいなければ `nil`** (0 と書かない — 測れていない)。
    package let frameRate: Double?
    /// 起動のときに検めた宣言の速さ。速さの推移の縦軸の上端に使う。
    package let declaredFrameRate: Int

    package init(pid: Int32, frames: Int, frameRate: Double?, declaredFrameRate: Int) {
        self.schemaVersion = Self.currentVersion
        self.pid = pid
        self.frames = frames
        self.frameRate = frameRate.flatMap { $0.isFinite ? $0 : nil }
        self.declaredFrameRate = declaredFrameRate
    }

    /// OSC の番号。端末が使う番号 (0〜52・133・1337 など) と重ならないものを選んである。
    package static let oscNumber = "5113"

    /// 答えの頭 (`ESC ] 5113 ;`)。
    package static let introducer: [UInt8] = Array("\u{1B}]\(oscNumber);".utf8)

    /// 答えの終わり (BEL)。
    package static let terminator: UInt8 = 0x07

    /// 端末へ書く 1 回分 (OSC で包んだもの)。
    package func encoded() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // 入れるのは数と null だけなので、符号化は失敗しない
        let json = (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "\u{1B}]\(Self.oscNumber);\(json)\u{07}"
    }

    /// OSC の中身 (JSON) を読む。読めない・版が違うなら `nil` (捨てる)。
    package static func decode(_ payload: some Collection<UInt8>) -> TerminalStatusRecord? {
        guard let record = try? JSONDecoder().decode(TerminalStatusRecord.self, from: Data(payload)),
            record.schemaVersion == currentVersion, record.frames >= 0
        else { return nil }
        return record
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, pid, frames, frameRate, declaredFrameRate
    }

    /// `frameRate` の `nil` を、キーを落とさず `null` と書く (形式は null を名乗る)。
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(pid, forKey: .pid)
        try container.encode(frames, forKey: .frames)
        try container.encode(frameRate, forKey: .frameRate)
        try container.encode(declaredFrameRate, forKey: .declaredFrameRate)
    }
}
