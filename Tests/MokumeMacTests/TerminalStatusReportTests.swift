// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import MokumeCore
@testable import MokumeMac

/// 道具の状態欄への答え (#3423)。
@Suite("状態欄への答え")
nonisolated struct TerminalStatusReportTests {
    @Test("値が 1 のときだけ答える。無ければ出力は変わらない")
    func answersOnlyWhenAsked() {
        #expect(!TerminalStatusReport.requested(environment: [:]))
        #expect(!TerminalStatusReport.requested(environment: [StartupReads.terminalStatus.key: "0"]))
        #expect(TerminalStatusReport.requested(environment: [StartupReads.terminalStatus.key: "1"]))
    }

    @Test("答えは自分の番号を名乗る OSC で、改行を含まない")
    func recordIsOneEscape() {
        let record = TerminalStatusReport.record(frames: 3, frameRate: 59.5, declaredFrameRate: 60)
        #expect(record.hasPrefix("\u{1B}]5113;"))
        #expect(record.hasSuffix("\u{07}"))
        #expect(!record.contains("\n"))
        #expect(record.contains("\"pid\":\(getpid())"))
    }
}
