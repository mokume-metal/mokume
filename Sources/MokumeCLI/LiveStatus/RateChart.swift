// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 状態欄の下段に描く、速さの直近 60 秒のグラフ (#4128)。**端末に触らない** — 行を組むだけである。
///
/// 縦軸は 0〜宣言値に固定する。自動の目盛りにすると、軸が動いただけの差が速さの変化に見える (ADR-0029 決定 3)。
/// 速さと構成は同じ見出しの行に置く。
///
/// ## 欠測と 0 を分ける
///
/// 測れなかった秒 (進んでいない・答えが途切れた) は、縦棒ではいちばん下の行の `·`、折れ線では線の切れ目にする。
/// 測って 0 だった秒は、縦棒では最も低い棒、折れ線では 0 の高さの点になる。起動より前の秒は空白にする。
nonisolated struct RateChart: Sendable {
    /// 描く形。
    enum Form: Equatable, Sendable {
        /// 縦棒。1 列が 1 秒。
        case bars
        /// 点字の折れ線。1 文字が 2 秒。幅の狭い端末で使う。
        case braille
    }

    /// 横に並べる秒数。
    static let seconds = 60
    /// 縦棒の行の数。1 行を 8 段に分ける。
    static let barRows = 5
    /// 点字の行の数。1 文字は縦 4 点。
    static let brailleRows = 4
    /// ログのために残す行の数。これを残せない低い端末では、グラフを描かない。
    static let rowsForLog = 6

    /// 構成の名前 (`release`・`debug`)。
    let configuration: String
    /// 宣言した速さ。縦軸の上端。
    let declared: Int
    /// 1 秒ごとの値。古いほうが先頭で、最後が「いま」。`nil` は測れなかった秒。
    let samples: [Double?]
    /// いまの速さ。進んでいなければ `nil`。
    let now: Double?
    /// 子の答えが届いているか。
    let answering: Bool

    init(configuration: String, declared: Int, samples: [Double?], now: Double?, answering: Bool) {
        self.configuration = configuration
        self.declared = max(1, declared)
        self.samples = samples.suffix(Self.seconds)
        self.now = now
        self.answering = answering
    }

    // MARK: - 形を選ぶ

    /// 端末に合う形。グラフを描けない端末なら `nil`。
    ///
    /// - Parameters:
    ///   - room: 1 行に使えるセルの数。
    ///   - rows: 端末の行数。読めなければ `nil`。
    ///   - linesAbove: グラフの上に描く状態欄の行の数。
    func form(room: Int, rows: Int?, linesAbove: Int, unicode: Bool) -> Form? {
        guard unicode, let rows else { return nil }
        for form in [Form.bars, .braille]
        where room >= max(width(of: form), Self.headingRoom(of: form)) && rows >= linesAbove + Self.height(of: form) + Self.rowsForLog {
            return form
        }
        return nil
    }

    /// 縦軸の目盛りの桁数。
    private var labelWidth: Int { max(3, String(declared).count) }
    /// 縦軸の線までのセルの数。
    private var margin: Int { labelWidth + 2 }

    private func width(of form: Form) -> Int {
        margin + (form == .bars ? Self.seconds : Self.seconds / 2)
    }

    /// 3 桁の速さと 2 桁の秒数でも、見出しが切れない幅。
    private static func headingRoom(of form: Form) -> Int { form == .bars ? 69 : 36 }

    /// 見出し・グラフ・横軸・横の目盛りの行の数。
    private static func height(of form: Form) -> Int {
        switch form {
        case .bars: 1 + barRows + 2
        case .braille: 2 + brailleRows + 2
        }
    }

    // MARK: - 行

    func lines(form: Form, room: Int, color: Bool) -> [StatusBoard.Line] {
        let plot: [[Cell]]
        let heading: [String]
        let scale: String
        switch form {
        case .bars:
            plot = bars()
            heading = [([title] + figures).joined(separator: "  ")]
            // 「-30s」は、30 秒前の列の上に真ん中を置く
            scale = "-60s" + Self.blank(25) + "-30s" + Self.blank(24) + "now"
        case .braille:
            plot = braille()
            heading = [title + "  " + figures[0], figures.dropFirst().joined(separator: "  ")]
            scale = "-60s" + Self.blank(Self.seconds / 2 - 7) + "now"
        }
        let axis = Self.blank(labelWidth + 1) + "└" + String(repeating: "─", count: width(of: form) - margin)
        let body = plot.enumerated().map { row, plotted in
            // 行末の空白は書かない。幅を狭めた端末が行を詰め直すときに、空白を行の長さに数えるとは限らない
            let cells = plotted.prefix((plotted.lastIndex { $0.grade != nil } ?? -1) + 1)
            let label = String(gridValue(row: row, form: form))
            let head = Self.blank(labelWidth - label.count) + label + " ┤"
            return StatusBoard.Line(text: head + Self.paint(cells, color: color), cells: margin + cells.count)
        }
        return heading.map { line($0, room: room) } + body
            + [axis, Self.blank(margin) + scale].map { line($0, room: room) }
    }

    private func line(_ text: String, room: Int) -> StatusBoard.Line {
        let fitted = TerminalCells.fit(text, columns: room)
        return StatusBoard.Line(text: fitted, cells: TerminalCells.width(of: fitted))
    }

    private var title: String { "\(configuration) · target \(declared) fps " }

    /// 見出しに並べる数。先頭が「いま」。測れていない値を 0 と書かない。
    private var figures: [String] {
        let known = samples.compactMap { $0 }
        func fps(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "—" }
        let average = known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
        return [
            answering ? "now \(fps(now))" : "no answer",
            "avg \(fps(average))", "min " + (known.min().map { String(format: "%.0f", $0) } ?? "—"), "stalled \(samples.count - known.count)s",
        ]
    }

    /// 縦軸の、上から `row` 行目の目盛り。行の上端の値である。
    private func gridValue(row: Int, form: Form) -> Int {
        let ratio =
            switch form {
            case .bars: 1 - Double(row) / Double(Self.barRows)
            case .braille: 1 - Double(row * 4) / Double(Self.brailleRows * 4 - 1)
            }
        return Int((Double(declared) * ratio).rounded())
    }

    // MARK: - 点と色

    /// 速さの段階。色だけを決め、形には使わない。
    enum Grade: Int, Comparable, Sendable {
        case missing, low, middling, full

        static func < (lhs: Grade, rhs: Grade) -> Bool { lhs.rawValue < rhs.rawValue }

        var sgr: String {
            switch self {
            case .full: "\u{1B}[32m"
            case .middling: "\u{1B}[33m"
            case .low: "\u{1B}[31m"
            case .missing: "\u{1B}[2m"
            }
        }
    }

    private struct Cell {
        var glyph: Character = " "
        /// 空白なら `nil`。
        var grade: Grade?
    }

    private func ratio(_ rate: Double) -> Double { min(max(rate / Double(declared), 0), 1) }

    private func grade(_ rate: Double?) -> Grade {
        guard let rate else { return .missing }
        let ratio = ratio(rate)
        return ratio >= 0.95 ? .full : ratio >= 0.75 ? .middling : .low
    }

    /// 60 秒ぶんの並び。右端が「いま」で、起動より前は外側の `nil`。
    private var slots: [Double??] {
        Array(repeating: nil, count: Self.seconds - samples.count) + samples.map { .some($0) }
    }

    private static let eighths: [Character] = ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]

    private func bars() -> [[Cell]] {
        let steps = Self.barRows * 8
        return (0..<Self.barRows).map { row in
            let below = (Self.barRows - 1 - row) * 8
            return slots.map { slot in
                guard let sample = slot else { return Cell() }
                guard let rate = sample else {
                    return below == 0 ? Cell(glyph: "·", grade: .missing) : Cell()
                }
                // 測って 0 でも 1 段は描く。描かなければ、測れなかった秒と見分けられない
                let level = max(1, Int((ratio(rate) * Double(steps)).rounded()))
                let filled = min(level - below, 8)
                return filled > 0 ? Cell(glyph: Self.eighths[filled - 1], grade: grade(rate)) : Cell()
            }
        }
    }

    /// 点字の 1 文字の中の点のビット。列ごとに上から。
    private static let dots: [[UInt32]] = [[0x01, 0x02, 0x04, 0x40], [0x08, 0x10, 0x20, 0x80]]

    private func braille() -> [[Cell]] {
        let top = Self.brailleRows * 4 - 1
        var bits = Array(repeating: Array(repeating: UInt32(0), count: Self.seconds / 2), count: Self.brailleRows)
        var previous: Int?
        let slots = slots
        for (second, slot) in slots.enumerated() {
            guard let sample = slot, let rate = sample else {
                previous = nil
                continue
            }
            let level = Int((ratio(rate) * Double(top)).rounded())
            // 1 つ前の秒と 2 段以上離れていたら、間をこの秒の列で埋めて線をつなぐ
            let from = previous.map { $0 < level ? min($0 + 1, level) : max($0 - 1, level) } ?? level
            for height in min(from, level)...max(from, level) {
                let down = top - height
                bits[down / 4][second / 2] |= Self.dots[second % 2][down % 4]
            }
            previous = level
        }
        return bits.map { row in
            row.enumerated().map { index, pattern in
                guard pattern != 0, let scalar = Unicode.Scalar(0x2800 + pattern) else { return Cell() }
                // 1 文字が 2 秒を持つ。測れた秒のうち遅いほうの色にする
                let known = [slots[index * 2], slots[index * 2 + 1]].compactMap { $0 ?? nil }
                return Cell(glyph: Character(scalar), grade: known.map { grade($0) }.min())
            }
        }
    }

    /// 1 行ぶんの文字。同じ色が続く間は制御列を 1 度だけ書く。色を付けなければ文字だけになる。
    private static func paint(_ cells: ArraySlice<Cell>, color: Bool) -> String {
        guard color else { return String(cells.map(\.glyph)) }
        var out = ""
        var current: Grade?
        for cell in cells {
            if cell.grade != current {
                if current != nil { out += "\u{1B}[0m" }
                if let grade = cell.grade { out += grade.sgr }
                current = cell.grade
            }
            out.append(cell.glyph)
        }
        return current == nil ? out : out + "\u{1B}[0m"
    }

    private static func blank(_ count: Int) -> String { String(repeating: " ", count: max(0, count)) }
}
