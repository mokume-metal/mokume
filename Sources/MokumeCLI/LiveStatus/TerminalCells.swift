// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 端末のセル幅で文字列を数え、幅に収める。
///
/// 東アジアの全角 (East Asian Wide / Fullwidth) と絵文字の表示形は 2 セル、結合文字は先頭の
/// 文字に含めて数える (`Character` が書記素クラスタを 1 つにまとめる)。曖昧幅 (Ambiguous) は
/// 1 セルとみなす — 全角で描く設定の端末では越えうるので、描く側が書く間だけ自動折り返しを
/// 切る (``LiveRegion``)。
nonisolated enum TerminalCells {
    /// 文字列のセル幅。制御文字は 0 と数える。
    static func width(of text: some StringProtocol) -> Int {
        text.reduce(0) { $0 + width(of: $1) }
    }

    /// 1 文字のセル幅。
    static func width(of character: Character) -> Int {
        guard let first = character.unicodeScalars.first else { return 0 }
        if first.value < 0x20 || (0x7F..<0xA0).contains(first.value) { return 0 }
        if character.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { return 2 }
        return isWide(first.value) ? 2 : 1
    }

    /// 東アジアの全角として描かれる範囲 (Unicode の EastAsianWidth.txt の W と F の主な塊)。
    private static func isWide(_ value: UInt32) -> Bool {
        switch value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
            0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
            0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x3FFFD:
            return true
        default:
            return false
        }
    }

    /// 幅 `columns` に収める。収まらなければ末尾を `…` で切る。`columns` が 0 以下なら空。
    static func fit(_ text: String, columns: Int) -> String {
        guard columns > 0 else { return "" }
        guard width(of: text) > columns else { return text }
        var kept = ""
        var used = 0
        // 末尾の `…` の 1 セルを先に取っておく
        for character in text {
            let cell = width(of: character)
            if used + cell > columns - 1 { break }
            kept.append(character)
            used += cell
        }
        return kept + "…"
    }
}
