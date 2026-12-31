// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// `run` / `watch` / `render` の `--plain`: 端末の下に状態欄を置かず、行を足していくだけの表示にする旗
/// (値を取らない・#3423)。
///
/// 状態欄は、標準出力と標準エラーが端末で `TERM` が `dumb` でないときにだけ出る。この旗はそれを
/// 端末でも止める — 画面を読み上げる道具や、端末の記録を後から読む人のための静かな表示である。
enum PlainOption {
    static let flag = "--plain"

    /// 選択肢の宣言。
    @MainActor static var options: [Arguments.Option] {
        [Arguments.Option([flag], isSwitch: true) { "\($0) takes no value" }]
    }

    /// 旗が付いているか。
    static func requested(in values: [String: String]) -> Bool { values[flag] != nil }

    /// `run`・`watch`・`render` のヘルプに載せる説明。3 つの口で同じ約束なので 1 か所に置く。
    static let help = """
        In a terminal, a status area under the output shows what is happening (building, waiting for \
        the first frame, running, a failed build and which version is still showing) with a graph of the \
        frame rate over the last 60 seconds (one line in a small terminal), \
        and the sketch's own output scrolls above it. Pass --plain to print plain lines only; NO_COLOR \
        turns off only the colors. Piped output, TERM=dumb and the MCP server never get the status area.
        """
}
