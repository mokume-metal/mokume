// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeCore
import Testing

@testable import MokumeCLI

/// 端末の画面の写し。状態欄が使う制御列だけを解き、消し残りと重なりを見る。
private nonisolated struct Screen {
    let columns: Int
    let height: Int
    private(set) var scrollback: [String] = []
    private var grid: [[Character]]
    private var row = 0
    private var column = 0
    private var wraps = true

    init(columns: Int, height: Int) {
        self.columns = columns
        self.height = height
        grid = Array(repeating: Array(repeating: " ", count: columns), count: height)
    }

    /// 画面とスクロールバックを合わせた、空でない行。
    var text: [String] { scrollback + grid.map(Self.trimmed) }

    private static func trimmed(_ row: [Character]) -> String {
        String(row[..<((row.lastIndex { $0 != " " } ?? -1) + 1)])
    }

    private mutating func lineFeed() {
        column = 0
        if row + 1 < height {
            row += 1
        } else {
            scrollback.append(Self.trimmed(grid.removeFirst()))
            grid.append(Array(repeating: " ", count: columns))
        }
    }

    mutating func feed(_ text: String) {
        var rest = Array(text.unicodeScalars)[...]
        while let scalar = rest.popFirst() {
            switch scalar {
            case "\n": lineFeed()
            case "\r": column = 0
            case "\u{1B}":
                rest = rest.dropFirst()
                let end = rest.firstIndex { (0x40...0x7E).contains($0.value) } ?? rest.endIndex - 1
                let body = String(String.UnicodeScalarView(rest[..<end]))
                let final = rest[end]
                rest = rest[(end + 1)...]
                switch (body, final) {
                case (_, "A"): row = max(0, row - (Int(body) ?? 1))
                case ("", "J"):
                    for index in column..<columns where column < columns { grid[row][index] = " " }
                    for below in (row + 1)..<max(row + 1, height) {
                        grid[below] = Array(repeating: " ", count: columns)
                    }
                case ("?7", "l"): wraps = false
                case ("?7", "h"): wraps = true
                case (_, "m"): break
                default: Issue.record("解けない制御列: \(body)\(final)")
                }
            default:
                if column >= columns {
                    if wraps { lineFeed() } else { column = columns - 1 }
                }
                grid[row][column] = Character(scalar)
                column += 1
            }
        }
    }
}

@Suite("速さのグラフ")
nonisolated struct RateChartTests {
    /// 完了条件の作例。60・52・45・31 が高さで分かれ、欠測が 0 と違う形になる。
    static let example: [Double?] = [60, 60, 52, 45, 31, nil, nil, 60]

    static func chart(
        _ samples: [Double?], declared: Int = 60, now: Double? = 60, answering: Bool = true
    ) -> RateChart {
        RateChart(configuration: "debug", declared: declared, samples: samples, now: now, answering: answering)
    }

    static func text(_ chart: RateChart, _ form: RateChart.Form, room: Int = 79) -> [String] {
        chart.lines(form: form, room: room, color: false).map(\.text)
    }

    @Test("作例: 値の並びが高さで見分けられ、欠測は 0 と別の形になる")
    func exampleAsBars() {
        let gap = String(repeating: " ", count: 52)
        #expect(
            Self.text(Self.chart(Self.example), .bars) == [
                "debug · target 60 fps   now 60.0  avg 51.3  min 31  stalled 2s",
                " 60 ┤" + gap + "██▃    █",
                " 48 ┤" + gap + "███▆   █",
                " 36 ┤" + gap + "████▅  █",
                " 24 ┤" + gap + "█████  █",
                " 12 ┤" + gap + "█████··█",
                "    └" + String(repeating: "─", count: 60),
                "     -60s" + String(repeating: " ", count: 25) + "-30s" + String(repeating: " ", count: 24) + "now",
            ])
    }

    @Test("測った 0 は最も低い棒、欠測は点、起動より前は空白")
    func zeroIsNotMissing() {
        let bottom = Self.text(Self.chart([0, nil, 0.01]), .bars)[5]
        #expect(bottom.hasSuffix("  ▁·▁"))
        // 折れ線でも、測った 0 は点を打ち、欠測は何も打たない
        #expect(Self.text(Self.chart([0, 0]), .braille)[5].hasSuffix("⣀"))
        #expect(Self.text(Self.chart([nil, nil]), .braille)[5] == " 12 ┤")
    }

    @Test("宣言値を越えた速さは上端で止まり、縦軸は動かない")
    func axisIsFixed() {
        let over = Self.text(Self.chart([240]), .bars)
        let exact = Self.text(Self.chart([60]), .bars)
        #expect(over[1...] == exact[1...])
        #expect(Self.text(Self.chart([10]), .bars)[1].hasPrefix(" 60 ┤"))
        #expect(Self.text(Self.chart([10], declared: 120), .bars)[1].hasPrefix("120 ┤"))
    }

    @Test("折れ線は欠測で切れ、離れた値の間はつながる")
    func brailleBreaksAtMissing() {
        let lines = Self.text(Self.chart(Self.example), .braille, room: 39)
        #expect(lines[0] == "debug · target 60 fps   now 60.0")
        #expect(lines[1] == "avg 51.3  min 31  stalled 2s")
        let plot = lines[2...5].map { String($0.dropFirst(5)).padding(toLength: 30, withPad: " ", startingAt: 0) }
        // 8 秒は右の 4 文字。3 文字目は [31, 欠測]、4 文字目は [欠測, 60]
        let last = plot.map { Array($0.suffix(4)) }
        #expect(last.map { String($0) } == ["⠉⢆ ⠈", " ⠈⡆ ", "    ", "    "])
        // 途切れずに落ちた値は、間の行も点で埋まる
        let fall = Self.text(Self.chart([60, 0]), .braille)[2...5].map { $0.last }
        #expect(fall == ["⢱", "⢸", "⢸", "⢸"])
    }

    @Test("平均と最小は測れた秒だけで数え、1 つも無ければ数を書かない")
    func figuresIgnoreMissing() {
        #expect(Self.text(Self.chart([nil, 30, 60, nil]), .bars)[0].hasSuffix("avg 45.0  min 30  stalled 2s"))
        #expect(Self.text(Self.chart([nil], now: nil), .bars)[0].hasSuffix("now —  avg —  min —  stalled 1s"))
        #expect(Self.text(Self.chart([60], answering: false), .bars)[0].contains("  no answer  "))
    }

    @Test("端末に合う形を選ぶ。描けない端末では選ばない")
    func forms() {
        let chart = Self.chart([60])
        func form(columns: Int, rows: Int?, unicode: Bool = true) -> RateChart.Form? {
            chart.form(room: columns - 1, rows: rows, linesAbove: 1, unicode: unicode)
        }
        #expect(form(columns: 80, rows: 24) == .bars)
        #expect(form(columns: 70, rows: 24) == .bars)
        #expect(form(columns: 69, rows: 24) == .braille)
        #expect(form(columns: 40, rows: 24) == .braille)
        #expect(form(columns: 37, rows: 24) == .braille)
        #expect(form(columns: 36, rows: 24) == nil)
        #expect(form(columns: 80, rows: 15) == .bars)
        #expect(form(columns: 80, rows: 14) == nil)
        #expect(form(columns: 80, rows: nil) == nil)
        #expect(form(columns: 80, rows: 24, unicode: false) == nil)
    }

    @Test("どの形の行も、いちばん長い見出しまで切れずに幅へ収まる", arguments: [RateChart.Form.bars, .braille])
    func fits(form: RateChart.Form) {
        let samples: [Double?] = Array(repeating: nil, count: 30) + Array(repeating: 119.96, count: 30)
        let chart = RateChart(configuration: "release", declared: 120, samples: samples, now: 119.96, answering: true)
        let room = form == .bars ? 69 : 36
        for line in chart.lines(form: form, room: room, color: false) {
            #expect(line.cells <= room)
            #expect(TerminalCells.width(of: line.text) == line.cells)
            #expect(!line.text.contains("…"))
        }
    }

    @Test("色は速さの段階で変わり、色を消しても文字は同じ", arguments: [RateChart.Form.bars, .braille])
    func colourOnlyAddsColour(form: RateChart.Form) throws {
        let chart = Self.chart([60, 57, 56, 45, 44, nil])
        let colored = chart.lines(form: form, room: 79, color: true)
        let plain = chart.lines(form: form, room: 79, color: false)
        let stripped = try colored.map { try $0.text.replacing(Regex("\u{1B}\\[[0-9]*m"), with: "") }
        #expect(stripped == plain.map(\.text))
        #expect(colored.map(\.cells) == plain.map(\.cells))
        #expect(plain.allSatisfy { !$0.text.contains("\u{1B}") })
        guard form == .bars else { return }
        // 95 % 以上・75 % 以上・それ未満・欠測
        #expect(
            colored[5].text.hasSuffix(
                "\u{1B}[32m██\u{1B}[0m\u{1B}[33m██\u{1B}[0m\u{1B}[31m█\u{1B}[0m\u{1B}[2m·\u{1B}[0m"))
    }

    // MARK: - 状態欄の中で

    static func record(_ rate: Double?, frames: Int = 60) -> TerminalStatusRecord {
        TerminalStatusRecord(pid: 5, frames: frames, frameRate: rate, declaredFrameRate: 60)
    }

    static func board(_ rates: [Double?]) -> StatusBoard {
        var board = StatusBoard(verb: .run, configuration: "release")
        board.launched(pid: 5)
        for (second, rate) in rates.enumerated() { board.answered(record(rate), from: 5, at: Double(second)) }
        return board
    }

    @Test("状態欄は端末の大きさで、縦棒・折れ線・1 行を選ぶ")
    func boardChoosesForm() {
        let board = Self.board([60, 30])
        func lines(_ columns: Int, _ rows: Int?) -> [String] {
            board.lines(columns: columns, rows: rows, now: 1, tick: 0, style: StatusBoardTests.plain).map(\.text)
        }
        #expect(lines(80, 24).count == 9)
        #expect(lines(80, 24)[1].hasPrefix("release · target 60 fps   now 30.0"))
        #expect(lines(40, 24).count == 9)
        #expect(lines(80, 14) == ["● Running", "Rate: 30.0 fps █▄ (release)"])
        #expect(lines(80, nil) == lines(80, 14))
    }

    @Test("答えが途切れたら、古い値を「いま」と言わず、途切れた秒を欠測として並べる")
    func silenceIsMissing() {
        let lines = Self.board([60, 60]).lines(
            columns: 80, rows: 24, now: 6, tick: 0, style: StatusBoardTests.plain
        ).map(\.text)
        #expect(lines[1].contains("  no answer  "))
        #expect(lines[1].hasSuffix("stalled 5s"))
        #expect(lines[6].hasSuffix("██·····"))
    }

    @Test("グラフは 60 秒を並べ、1 行の推移は今までどおり 30 秒だけ")
    func historyLengths() {
        let board = Self.board(Array(repeating: 60, count: 90))
        func lines(rows: Int?) -> [String] {
            board.lines(columns: 120, rows: rows, now: 89, tick: 0, style: StatusBoardTests.plain).map(\.text)
        }
        #expect(lines(rows: 24)[2].filter { $0 == "█" }.count == 60)
        #expect(lines(rows: nil)[1].filter { $0 == "█" }.count == 30)
    }

    @Test("書き出しと、1 枚目より前は、グラフを出さない")
    func noChartWithoutRate() {
        var render = StatusBoard(verb: .render, configuration: nil)
        render.launched(pid: 5)
        render.answered(Self.record(60), from: 5, at: 0)
        #expect(render.lines(columns: 80, rows: 24, now: 0, tick: 0, style: StatusBoardTests.plain).count == 1)
        var waiting = StatusBoard(verb: .run, configuration: "release")
        waiting.launched(pid: 5)
        waiting.answered(Self.record(nil, frames: 0), from: 5, at: 0)
        #expect(waiting.lines(columns: 80, rows: 24, now: 0, tick: 0, style: StatusBoardTests.plain).count == 1)
    }

    @Test("毎フレーム print しても消し残りが無く、ログはスクロールバックに残る", arguments: [80, 40])
    func noLeftovers(columns: Int) {
        var screen = Screen(columns: columns, height: 24)
        var region = LiveRegion()
        var board = StatusBoard(verb: .run, configuration: "release")
        board.launched(pid: 5)
        var expected: [String] = []
        var last: [String] = []
        for frame in 0..<300 {
            if frame % 10 == 0 {
                let rate: Double? = frame % 70 == 0 ? nil : Double(60 - frame % 50)
                board.answered(Self.record(rate, frames: frame + 1), from: 5, at: Double(frame / 10))
            }
            let lines = board.lines(
                columns: columns, rows: 24, now: Double(frame) / 10, tick: frame, style: .init(color: true, unicode: true))
            screen.feed(region.write("frame \(frame)\n", from: .child(5), columns: columns))
            screen.feed(region.draw(lines.map { ($0.text, $0.cells) }, columns: columns))
            expected.append("frame \(frame)")
            last = board.lines(
                columns: columns, rows: 24, now: Double(frame) / 10, tick: frame, style: StatusBoardTests.plain
            ).map(\.text)
        }
        #expect(last.count == 9)
        #expect(screen.text == expected + last)
        // 終えたら状態欄は消え、ログだけが残る
        screen.feed(region.close(columns: columns))
        #expect(screen.text.filter { !$0.isEmpty } == expected)
    }
}
