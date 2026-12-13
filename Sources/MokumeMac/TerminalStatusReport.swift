// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeCore

/// 道具の端末の状態欄へ答える (#3423)。
///
/// 道具が ``StartupReads/terminalStatus`` を渡したときだけ働き、そのときは速さの行
/// (``FrameRateNotice``) を書かない — 速さは道具が状態欄に構成と同じ行で描く (ADR-0029 決定 3)。
/// 答えは標準出力へ ``TerminalStatusRecord/encoded()`` の 1 回分を書くだけで、投げる経路を
/// 持たず、フレームの進行にも触れない (ADR-0029 決定 5 の 1 番目)。
nonisolated package enum TerminalStatusReport {
    /// 答えるか。**値が `1` のときだけ。**
    static func requested(environment: [String: String]) -> Bool {
        environment[StartupReads.terminalStatus.key] == "1"
    }

    /// このプロセスが答えるか。**環境を読むのはここだけ。**
    static var requested: Bool { requested(environment: ProcessInfo.processInfo.environment) }

    /// 答える間隔 (秒)。速さの推移は道具が 1 秒ごとに積むので、ここが細かいのは `render` の
    /// フレームの数と、状態の移り (1 枚目を描いた) を早く届けるためだけ。
    static let interval: TimeInterval = 0.25

    /// 1 回分の答え。
    static func record(frames: Int, frameRate: Double?, declaredFrameRate: Int) -> String {
        TerminalStatusRecord(
            pid: getpid(), frames: frames, frameRate: frameRate, declaredFrameRate: declaredFrameRate
        ).encoded()
    }
}
