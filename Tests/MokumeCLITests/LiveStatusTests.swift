// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeCore
import MokumeDiagnostics
import Testing

@testable import MokumeCLI

/// 端末の状態欄 (#3423)。端末を持たずに、書く列と行の組み立てを見る。
@Suite("状態欄の幅")
nonisolated struct TerminalCellsTests {
    @Test("全角は 2 セル、結合文字は前の文字に含め、制御文字は 0")
    func countsCells() {
        #expect(TerminalCells.width(of: "Running #3") == 10)
        #expect(TerminalCells.width(of: "粒子") == 4)
        #expect(TerminalCells.width(of: "ｱ") == 1)
        #expect(TerminalCells.width(of: "e\u{301}") == 1)
        #expect(TerminalCells.width(of: "\u{1B}") == 0)
        #expect(TerminalCells.width(of: "✖ ●") == 3)
    }

    @Test("収まらなければ末尾を … で切り、幅を越えない", arguments: [40, 20, 7, 2, 1])
    func fitsWithin(columns: Int) {
        let text = "✖ Build failed (#4) · still showing #3 — 保存して直す /long/path/Sources/Particles.swift"
        let fitted = TerminalCells.fit(text, columns: columns)
        #expect(TerminalCells.width(of: fitted) <= columns)
        #expect(fitted.hasSuffix("…"))
    }

    @Test("収まる行は変えない・幅 0 は空")
    func keepsWhatFits() {
        #expect(TerminalCells.fit("● Running #1", columns: 12) == "● Running #1")
        #expect(TerminalCells.fit("● Running #1", columns: 0) == "")
    }
}

@Suite("子の答えを抜き取る")
nonisolated struct StatusStreamTests {
    static let record = TerminalStatusRecord(pid: 42, frames: 120, frameRate: 59.5, declaredFrameRate: 60)

    @Test("答えは抜き取り、前後の出力はそのまま順に流す")
    func splitsRecordFromText() {
        var stream = StatusStream()
        let pieces = stream.feed(Data(("before\n" + Self.record.encoded() + "after").utf8))
        #expect(pieces == [.text(Data("before\n".utf8)), .record(Self.record), .text(Data("after".utf8))])
    }

    @Test("どの位置で断片が割れても、同じ答えと出力になる")
    func survivesEverySplit() {
        let whole = Data(("粒子 1\n" + Self.record.encoded() + "粒子 2\n").utf8)
        for cut in 0...whole.count {
            var stream = StatusStream()
            let pieces = stream.feed(whole.prefix(cut)) + stream.feed(whole.dropFirst(cut))
            var text = Data()
            var records: [TerminalStatusRecord] = []
            for piece in pieces {
                switch piece {
                case .text(let data): text.append(data)
                case .record(let record): records.append(record)
                }
            }
            #expect(String(decoding: text, as: UTF8.self) == "粒子 1\n粒子 2\n", "割れ目 \(cut)")
            #expect(records == [Self.record], "割れ目 \(cut)")
        }
    }

    @Test("答えでない制御列 (色・別の OSC) は通す")
    func passesOtherEscapes() {
        var stream = StatusStream()
        let text = "\u{1B}[31mred\u{1B}[0m \u{1B}]0;title\u{07} \u{1B}]51130;x\u{07}"
        #expect(stream.feed(Data(text.utf8)) == [.text(Data(text.utf8))])
    }

    @Test("読めない答え・版の違う答えは捨てる")
    func dropsUnreadable() {
        var stream = StatusStream()
        let broken = "\u{1B}]5113;{not json}\u{07}ok\n"
        #expect(stream.feed(Data(broken.utf8)) == [.text(Data("ok\n".utf8))])
        let future = "\u{1B}]5113;{\"schemaVersion\":2,\"pid\":1,\"frames\":0,\"frameRate\":null,\"declaredFrameRate\":60}\u{07}"
        #expect(stream.feed(Data(future.utf8)).isEmpty)
    }

    @Test("終わらない答えは上限で捨て、以後の出力を止めない")
    func boundsUnterminated() {
        var stream = StatusStream()
        let head = "\u{1B}]5113;" + String(repeating: "x", count: StatusStream.limit)
        _ = stream.feed(Data(head.utf8))
        #expect(stream.feed(Data("y\n".utf8)) == [.text(Data("y\n".utf8))])
    }
}

@Suite("状態欄を書く列")
nonisolated struct LiveRegionTests {
    static let lines: [(text: String, cells: Int)] = [("● Running #1", 12), ("Rate: 60.0 fps (release)", 24)]

    @Test("ログは状態欄を消してから書き、描き直す。カーソルは最後の行に残る")
    func logsAboveTheRegion() {
        var region = LiveRegion()
        let first = region.draw(Self.lines, columns: 80)
        #expect(first == LiveRegion.wrapOff + "● Running #1\nRate: 60.0 fps (release)" + LiveRegion.wrapOn)
        var out = region.write("粒子 30\n", from: .child(7), columns: 80)
        out += region.draw(Self.lines, columns: 80)
        // 2 行の状態欄なので 1 行上がって消す
        #expect(out.hasPrefix("\r\u{1B}[1A" + LiveRegion.eraseBelow + "粒子 30\n"))
        #expect(region.isDrawn)
    }

    @Test("幅が狭まると、前に描いた行が詰め直された行数で消す")
    func erasesReflowedRows() {
        var region = LiveRegion()
        _ = region.draw([("x", 70), ("y", 70)], columns: 80)
        // 70 セルの行は 40 桁で 2 行ずつ、計 4 行になる
        #expect(region.erase(columns: 40) == "\r\u{1B}[3A" + LiveRegion.eraseBelow)
        #expect(!region.isDrawn)
    }

    @Test("改行の無い断片が出ている間は描かず、改行で戻る")
    func waitsForNewline() {
        var region = LiveRegion()
        _ = region.draw(Self.lines, columns: 80)
        _ = region.write("Name? ", from: .child(7), columns: 80)
        #expect(region.draw(Self.lines, columns: 80) == "")
        #expect(!region.isDrawn)
        _ = region.write("mokume\n", from: .child(7), columns: 80)
        #expect(region.draw(Self.lines, columns: 80) != "")
    }

    @Test("別の書き手は、促しの断片を改行で閉じ、書き換えの行は消してから書く")
    func closesOthersPartial() {
        var prompt = LiveRegion()
        _ = prompt.write("Name? ", from: .child(7), columns: 80)
        #expect(prompt.write("Rebuilt\n", from: .tool, columns: 80) == "\nRebuilt\n")
        var legacy = LiveRegion()
        _ = legacy.write("\r\u{1B}[2KRate: 60.0 fps (release)", from: .child(7), columns: 80)
        #expect(legacy.write("Rebuilt\n", from: .tool, columns: 80) == LiveRegion.eraseLine + "Rebuilt\n")
    }

    @Test("終わるときは状態欄を消し、断片を閉じる")
    func closes() {
        var region = LiveRegion()
        _ = region.draw(Self.lines, columns: 80)
        #expect(region.close(columns: 80) == "\r\u{1B}[1A" + LiveRegion.eraseBelow)
        _ = region.write("Name? ", from: .child(7), columns: 80)
        #expect(region.close(columns: 80) == "\n")
    }
}

@Suite("状態欄の中身")
nonisolated struct StatusBoardTests {
    static let plain = StatusBoard.Style(color: false, unicode: true)

    static func headline(_ board: StatusBoard, columns: Int = 120) -> String {
        board.lines(columns: columns, now: 0, tick: 3, style: plain)[0].text
    }

    static func record(pid: Int32, frames: Int, rate: Double? = 60) -> TerminalStatusRecord {
        TerminalStatusRecord(pid: pid, frames: frames, frameRate: rate, declaredFrameRate: 60)
    }

    @Test("作例: 表示中の版を残したまま作り直し、失敗し、直して乗り換える")
    func watchStory() {
        var board = StatusBoard(verb: .watch, configuration: "release")
        #expect(Self.headline(board) == "◌ Preparing…")
        board.beginBuild()
        #expect(Self.headline(board) == "◎ Building #1… · nothing running yet")
        board.buildProgressed(BuildProgress(done: 42, total: 44))
        #expect(Self.headline(board) == "◎ Building #1… 42/44 · nothing running yet")

        // 起こした。ウィンドウが乗り換えるまでは表示中と言わない
        board.observe(.init(running: [10], child: 10, waiting: 10, hasViewer: true))
        #expect(Self.headline(board) == "◌ Starting #1 — waiting for its first frame")
        board.observe(.init(running: [10], child: 10, hasViewer: true, windowPID: 10))
        #expect(Self.headline(board) == "● Running #1")

        board.beginBuild()
        board.observe(.init(running: [10], child: 10, hasViewer: true, windowPID: 10, rebuilding: true))
        #expect(Self.headline(board) == "◎ Rebuilding #2… · showing #1")
        board.observe(.init(running: [10], child: 10, hasViewer: true, windowPID: 10, lastBuildFailed: true))
        #expect(Self.headline(board) == "✖ Build failed (#2) · still showing #1 — fix and save")

        board.beginBuild()
        board.observe(.init(running: [10, 11], child: 11, waiting: 11, hasViewer: true, windowPID: 10))
        #expect(Self.headline(board) == "◌ Starting #3 — waiting for its first frame · showing #1")
        board.observe(.init(running: [11], child: 11, hasViewer: true, windowPID: 11))
        #expect(Self.headline(board) == "● Running #3")

        board.observe(.init(hasViewer: true, windowPID: 11))
        #expect(Self.headline(board) == "■ Not running · #3 ended — change and save, or ask for rebuild")
        board.observe(.init(hasViewer: true, stopping: true))
        #expect(Self.headline(board) == "■ Stopping…")
    }

    @Test("失敗した組み立てで、前の版が無ければそう言う")
    func failedWithNothingRunning() {
        var board = StatusBoard(verb: .watch, configuration: "release")
        board.beginBuild()
        board.observe(.init(hasViewer: true, lastBuildFailed: true))
        #expect(Self.headline(board) == "✖ Build failed (#1) · nothing running — fix and save")
    }

    @Test("1 枚目の前に落ちた子は、次の組み立てまで起動の失敗と言う")
    func startFailure() {
        var board = StatusBoard(verb: .watch, configuration: "release")
        board.beginBuild()
        board.observe(.init(running: [10], child: 10, hasViewer: true, windowPID: 10))
        board.beginBuild()
        board.observe(.init(running: [10, 11], child: 11, waiting: 11, hasViewer: true, windowPID: 10))
        board.startFailed()
        board.observe(.init(running: [10], hasViewer: true, windowPID: 10))
        #expect(Self.headline(board) == "✖ #2 failed to start · still showing #1 — fix and save")
        board.beginBuild()
        #expect(Self.headline(board).hasPrefix("◎ Rebuilding #3…"))
    }

    @Test("ウィンドウの無い見張りは、1 枚目を描いたと答えた子を表示中にする")
    func fallbackWindow() {
        var board = StatusBoard(verb: .watch, configuration: "debug")
        board.beginBuild()
        board.observe(.init(running: [10], child: 10))
        #expect(Self.headline(board) == "◌ Starting #1 — waiting for its first frame")
        board.answered(Self.record(pid: 10, frames: 3), from: 10, at: 1)
        board.observe(.init(running: [10], child: 10))
        #expect(Self.headline(board) == "● Running #1")
    }

    @Test("run は 1 枚目を描いたと答えたら走っている。番号は名乗らない")
    func runStory() {
        var board = StatusBoard(verb: .run, configuration: "release")
        board.launched(pid: 5)
        #expect(Self.headline(board) == "◌ Starting — waiting for its first frame")
        board.answered(Self.record(pid: 5, frames: 0, rate: nil), from: 5, at: 0)
        #expect(Self.headline(board) == "◌ Starting — waiting for its first frame")
        board.answered(Self.record(pid: 5, frames: 61, rate: 60), from: 5, at: 1)
        #expect(Self.headline(board) == "● Running")
    }

    @Test("render は書いたフレームの数を出し、速さの行を出さない")
    func renderStory() {
        var board = StatusBoard(verb: .render, configuration: nil)
        board.renderTotal = 240
        board.launched(pid: 5)
        board.answered(Self.record(pid: 5, frames: 120), from: 5, at: 1)
        let lines = board.lines(columns: 80, now: 1, tick: 0, style: Self.plain)
        #expect(lines.map(\.text) == ["● Rendering — frame 120 / 240"])
    }

    @Test("速さの行は構成と同じ行に置き、答えが途切れたら古い値を見せない")
    func rateLine() {
        var board = StatusBoard(verb: .run, configuration: "release")
        board.launched(pid: 5)
        #expect(board.lines(columns: 80, now: 0, tick: 0, style: Self.plain).count == 1)
        board.answered(Self.record(pid: 5, frames: 60, rate: 59.9), from: 5, at: 10)
        let live = board.lines(columns: 80, now: 11, tick: 0, style: Self.plain)
        #expect(live[1].text.hasPrefix("Rate: 59.9 fps"))
        #expect(live[1].text.hasSuffix("(release)"))
        let stale = board.lines(columns: 80, now: 10 + StatusBoard.staleAfter + 0.5, tick: 0, style: Self.plain)
        #expect(stale[1].text == "Rate: no answer from the sketch (release)")
    }

    @Test("答えが 1 秒より細かく届いても、推移の 1 文字は 1 秒を表す")
    func historySamplesOncePerSecond() {
        var board = StatusBoard(verb: .run, configuration: "release")
        board.launched(pid: 5)
        for quarter in 0..<8 {
            board.answered(Self.record(pid: 5, frames: 60 + quarter, rate: 60), from: 5, at: 10 + Double(quarter) * 0.25)
        }
        let rate = board.lines(columns: 80, now: 12, tick: 0, style: Self.plain)[1].text
        #expect(rate.filter { "▁▂▃▄▅▆▇█".contains($0) }.count == 2)
    }

    @Test("どの行も幅に収まる", arguments: [120, 80, 40, 12])
    func fitsColumns(columns: Int) {
        var board = StatusBoard(verb: .watch, configuration: "release")
        board.beginBuild()
        board.observe(.init(running: [10], child: 10, hasViewer: true, windowPID: 10, lastBuildFailed: true))
        board.answered(Self.record(pid: 10, frames: 600), from: 10, at: 1)
        for line in board.lines(columns: columns, now: 1, tick: 0, style: Self.plain) {
            #expect(line.cells <= columns - 1)
            #expect(TerminalCells.width(of: line.text) == line.cells)
        }
    }

    @Test("色は印と語だけに付け、色を消しても語と記号は同じ")
    func colourKeepsWords() {
        var board = StatusBoard(verb: .watch, configuration: "release")
        board.beginBuild()
        board.observe(.init(hasViewer: true, lastBuildFailed: true))
        let colored = board.lines(columns: 80, now: 0, tick: 0, style: .init(color: true, unicode: true))[0]
        let plain = board.lines(columns: 80, now: 0, tick: 0, style: Self.plain)[0]
        #expect(colored.text.hasPrefix("\u{1B}[1;31m✖ Build failed (#1)\u{1B}[0m"))
        #expect(colored.text.replacingOccurrences(of: "\u{1B}[1;31m", with: "")
            .replacingOccurrences(of: "\u{1B}[0m", with: "") == plain.text)
        #expect(colored.cells == plain.cells)
        let ascii = board.lines(columns: 80, now: 0, tick: 0, style: .init(color: false, unicode: false))[0]
        #expect(ascii.text.hasPrefix("x Build failed"))
    }
}

@Suite("状態欄を出すか")
nonisolated struct LiveConsoleGateTests {
    @Test("端末・TERM・--plain・桁数のどれかが外れたら出さない")
    func gate() {
        let term = ["TERM": "xterm-256color"]
        #expect(
            LiveConsole.enabled(
                plain: false, outputIsTerminal: true, errorIsTerminal: true, environment: term, columns: 80))
        #expect(
            !LiveConsole.enabled(
                plain: true, outputIsTerminal: true, errorIsTerminal: true, environment: term, columns: 80))
        #expect(
            !LiveConsole.enabled(
                plain: false, outputIsTerminal: false, errorIsTerminal: true, environment: term, columns: 80))
        #expect(
            !LiveConsole.enabled(
                plain: false, outputIsTerminal: true, errorIsTerminal: false, environment: term, columns: 80))
        #expect(
            !LiveConsole.enabled(
                plain: false, outputIsTerminal: true, errorIsTerminal: true, environment: ["TERM": "dumb"],
                columns: 80))
        #expect(
            !LiveConsole.enabled(
                plain: false, outputIsTerminal: true, errorIsTerminal: true, environment: [:], columns: 80))
        #expect(
            !LiveConsole.enabled(
                plain: false, outputIsTerminal: true, errorIsTerminal: true, environment: term, columns: nil))
    }

    @Test("NO_COLOR は色だけを消し、UTF-8 でなければ記号を ASCII にする")
    func style() {
        #expect(
            LiveConsole.style(environment: ["NO_COLOR": "1", "LANG": "ja_JP.UTF-8"])
                == .init(color: false, unicode: true))
        #expect(LiveConsole.style(environment: ["NO_COLOR": "", "LANG": "C"]) == .init(color: true, unicode: false))
        #expect(
            LiveConsole.style(environment: ["LC_ALL": "en_US.UTF-8", "LANG": "C"])
                == .init(color: true, unicode: true))
    }

    @Test("子への頼みは、擬似端末で受けるときだけ渡し、親の環境に在っても落とす")
    @MainActor func childEnvironment() {
        let inherited = [StartupReads.terminalStatus.key: "1"]
        #expect(
            RunCommand.childEnvironment(inherited, assetBundles: nil)[StartupReads.terminalStatus.key] == nil)
        #expect(
            RunCommand.childEnvironment([:], assetBundles: nil, terminalStatus: true)[
                StartupReads.terminalStatus.key] == "1")
    }

    @Test("UTF-8 の途中で割れた末尾は持ち越す")
    func utf8Carry() {
        let bytes = Data("粒子".utf8)
        for cut in 0...bytes.count {
            let prefix = bytes.prefix(cut)
            let complete = ChildTerminal.completeUTF8Prefix(prefix)
            #expect(String(data: prefix.prefix(complete), encoding: .utf8) != nil, "割れ目 \(cut)")
            #expect(cut - complete < 3, "割れ目 \(cut)")
        }
        #expect(ChildTerminal.completeUTF8Prefix(Data("ab".utf8)) == 2)
    }
}

@Suite("子の答えの形")
nonisolated struct TerminalStatusRecordTests {
    @Test("OSC に包んだ JSON を読み戻せ、進んでいない速さは null と書く")
    func roundTrip() throws {
        let record = TerminalStatusRecord(pid: 9, frames: 0, frameRate: nil, declaredFrameRate: 30)
        let encoded = record.encoded()
        #expect(encoded.hasPrefix("\u{1B}]5113;{"))
        #expect(encoded.hasSuffix("}\u{07}"))
        #expect(encoded.contains("\"frameRate\":null"))
        let payload = encoded.dropFirst(TerminalStatusRecord.introducer.count).dropLast()
        #expect(TerminalStatusRecord.decode(Array(payload.utf8)) == record)
    }

    @Test("有限でない速さは測れていないものとして null にする")
    func nonFinite() {
        #expect(TerminalStatusRecord(pid: 1, frames: 1, frameRate: .infinity, declaredFrameRate: 60).frameRate == nil)
    }
}

@Suite("端末の持ち主")
nonisolated struct LiveConsoleTests {
    /// 管へ書く持ち主を作り、`body` の後に書かれたものを返す。時計も合図も仕掛けない。
    static func written(_ body: (LiveConsole) -> Void) -> String {
        let pipe = Pipe()
        let console = LiveConsole(
            board: StatusBoard(verb: .run, configuration: "release"),
            output: pipe.fileHandleForWriting.fileDescriptor, columns: 80,
            style: .init(color: false, unicode: true))
        body(console)
        console.close()
        try? pipe.fileHandleForWriting.close()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    static let starting = "◌ Starting — waiting for its first frame"

    @Test("答える子の行は状態欄の上に流れ、終わりに状態欄を消す")
    func answeringChild() {
        let out = Self.written { console in
            console.update { $0.launched(pid: 7) }
            console.answered(TerminalStatusRecord(pid: 7, frames: 0, frameRate: nil, declaredFrameRate: 60), from: 7)
            console.child("粒子 1\n", from: 7)
        }
        #expect(out.contains(Self.starting))
        #expect(out.contains("粒子 1\n" + LiveRegion.wrapOff + Self.starting))
        #expect(out.hasSuffix(LiveRegion.eraseBelow))
    }

    @Test("答える前に速さの行を書き換える古い子の間は、状態欄を描かない")
    func legacyChild() {
        let out = Self.written { console in
            console.update { $0.launched(pid: 7) }
            console.child("\r\u{1B}[2KRate: 60.0 fps (release)", from: 7)
            console.child("粒子 1\n", from: 7)
            console.say("Rebuilt")
        }
        let afterLegacy = out.components(separatedBy: "Rate: 60.0 fps").last ?? ""
        #expect(!afterLegacy.contains(Self.starting))
        #expect(afterLegacy.contains("粒子 1\nRebuilt\n"))
    }
}

@Suite("状態欄を書く列 — バイトと再開")
nonisolated struct LiveRegionBytesTests {
    @Test("\\r\\n で終わる出力は行が閉じたとみなし、状態欄を描き直せる")
    func crlfClosesTheLine() {
        var region = LiveRegion()
        _ = region.write("粒子 1\r\n", from: .child(7), columns: 80)
        #expect(region.partialOwner == nil)
        #expect(region.draw(LiveRegionTests.lines, columns: 80) != "")
    }

    @Test("UTF-8 として正しくないバイトも、そのまま流す")
    func passesInvalidUTF8() {
        var region = LiveRegion()
        let out = region.write([0xFF, 0x6F, 0x6B, 0x0A], from: .child(7), columns: 80)
        #expect(out == [0xFF, 0x6F, 0x6B, 0x0A])
    }

    @Test("忘れた状態欄は消さない")
    func forgetDoesNotErase() {
        var region = LiveRegion()
        _ = region.draw(LiveRegionTests.lines, columns: 80)
        region.forget()
        #expect(region.erase(columns: 80) == "")
        #expect(region.draw(LiveRegionTests.lines, columns: 80).hasPrefix(LiveRegion.wrapOff))
    }
}

@Suite("端末の持ち主 — 崩れ方")
nonisolated struct LiveConsoleFallbackTests {
    static let starting = LiveConsoleTests.starting
    static func record(pid: Int32, frames: Int = 0) -> TerminalStatusRecord {
        TerminalStatusRecord(pid: pid, frames: frames, frameRate: frames > 0 ? 60 : nil, declaredFrameRate: 60)
    }

    @Test("子の擬似端末を開けなければ、持ち主ごと畳み、以後は描かずに行をそのまま書く")
    func closesWhenTheChildTerminalCannotOpen() {
        let out = LiveConsoleTests.written { console in
            console.update { $0.launched(pid: 7) }
            #expect(console.openTerminal(using: { _, _ in nil }) == nil)
            console.advance(now: 100)
            console.say("Done")
            #expect(console.openTerminal() == nil)
        }
        #expect(out.hasSuffix(LiveRegion.eraseBelow + "Done\n"))
        #expect(out.components(separatedBy: Self.starting).count == 2)
    }

    @Test("書き換えの行を書いた子も、答えたら状態欄に戻す")
    func answerLiftsLegacy() {
        let out = LiveConsoleTests.written { console in
            console.update { $0.launched(pid: 7) }
            console.child("\r\u{1B}[2Kloading…", from: 7)
            console.child("\n", from: 7)
            console.answered(Self.record(pid: 7), from: 7)
        }
        let afterAnswer = out.components(separatedBy: "loading…").last ?? ""
        #expect(afterAnswer.contains(Self.starting))
    }

    @Test("\\r\\n は書き換えではない")
    func crlfIsNotARewrite() {
        #expect(!LiveConsole.rewritesLine(Array("粒子\r\n".utf8)))
        #expect(LiveConsole.rewritesLine(Array("\rRate".utf8)))
        #expect(LiveConsole.rewritesLine(Array("a\r".utf8)))
        let out = LiveConsoleTests.written { console in
            console.update { $0.launched(pid: 7) }
            console.child("粒子 1\r\n", from: 7)
        }
        #expect(out.contains("粒子 1\r\n" + LiveRegion.wrapOff + Self.starting))
    }

    @Test("起こしてから答えない子は、待つ秒数を過ぎたら描かず、遅れて答えれば戻す")
    func silentChildHidesTheRegion() {
        let out = LiveConsoleTests.written { console in
            console.update { $0.launched(pid: 7) }
            console.terminalLaunched(pid: 7, at: 0)
            console.advance(now: LiveConsole.answerGrace - 0.5)
            console.child("before\n", from: 7)
            console.advance(now: LiveConsole.answerGrace)
            console.child("silent\n", from: 7)
            console.child("still\n", from: 7)
            console.answered(Self.record(pid: 7), from: 7)
        }
        #expect(out.contains("before\n" + LiveRegion.wrapOff + Self.starting))
        // 待つ秒数を過ぎた後は、子の行の間に状態欄を挟まない
        #expect(out.contains("silent\nstill\n"))
        #expect(out.hasSuffix("still\n" + LiveRegion.wrapOff + Self.starting + LiveRegion.wrapOn + LiveRegion.eraseBelow))
    }

    @Test("止められて戻ったら、前の状態欄を消さずに描き直す")
    func resumeDoesNotEraseAbove() {
        let out = LiveConsoleTests.written { console in
            console.update { $0.launched(pid: 7) }
            console.child("marker\n", from: 7)
            console.resumed()
        }
        let afterResume = out.components(separatedBy: "marker\n").last ?? ""
        // 戻った後の描き直しは、前の状態欄を消さずに今の位置から描く。消すのは閉じるときだけ
        let drawn = LiveRegion.wrapOff + Self.starting + LiveRegion.wrapOn
        #expect(afterResume == drawn + drawn + LiveRegion.eraseBelow)
    }

    @Test("書き込みが詰まったら待って書き切り、書けなければ折り返しだけ戻す")
    func writeAllRecovers() {
        var calls: [String] = []
        var results: [LiveConsole.WriteResult] = [.failure(EAGAIN), .success(3), .failure(EINTR), .success(2)]
        LiveConsole.writeAll(
            Array("hello".utf8),
            write: { chunk in
                calls.append(String(decoding: chunk, as: UTF8.self))
                return results.removeFirst()
            }, waitWritable: { true })
        #expect(calls == ["hello", "hello", "lo", "lo"])

        var written: [String] = []
        LiveConsole.writeAll(
            Array((LiveRegion.wrapOff + "row" + LiveRegion.wrapOn).utf8),
            write: { chunk in
                let text = String(decoding: chunk, as: UTF8.self)
                written.append(text)
                return text == LiveRegion.wrapOn ? .success(chunk.count) : .failure(EIO)
            }, waitWritable: { false })
        #expect(written.last == LiveRegion.wrapOn)
    }

    @Test("道具の中のライブラリの注意は、状態欄の上へ流れ、閉じたら戻る")
    func routesDiagnostics() {
        let out = LiveConsoleTests.written { console in
            console.update { $0.launched(pid: 7) }
            console.routeDiagnostics()
            Diagnostics.warn("状態欄の検査")
        }
        #expect(out.contains("mokume: 状態欄の検査\n" + LiveRegion.wrapOff + Self.starting))
    }
}

@Suite("子の擬似端末")
nonisolated struct ChildTerminalTests {
    @Test("両端を exec で閉じ、孫の答えは捨て、子の出力はバイトのまま流す")
    func readsAChild() throws {
        let pipe = Pipe()
        let console = LiveConsole(
            board: StatusBoard(verb: .run, configuration: "release"),
            output: pipe.fileHandleForWriting.fileDescriptor, columns: 80,
            style: .init(color: false, unicode: true))
        let terminal = try #require(console.openTerminal())
        #expect(fcntl(terminal.master, F_GETFD) & FD_CLOEXEC != 0)
        let slave = try #require(terminal.slaveDescriptor)
        #expect(fcntl(slave, F_GETFD) & FD_CLOEXEC != 0)

        let own = #"{"declaredFrameRate":60,"frameRate":60,"frames":3,"pid":%d,"schemaVersion":1}"#
        let foreign = #"{"declaredFrameRate":60,"frameRate":60,"frames":99,"pid":1,"schemaVersion":1}"#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "printf '\\033]5113;\(own)\\007' $$; printf '\\033]5113;\(foreign)\\007'; printf '\\377ok\\n'",
        ]
        terminal.attach(to: process)
        try process.run()
        terminal.launched(pid: process.processIdentifier)
        console.update { $0.launched(pid: process.processIdentifier) }
        process.waitUntilExit()
        #expect(terminal.waitUntilDrained(timeout: 10))
        let board = console.board
        console.close()
        try? pipe.fileHandleForWriting.close()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()

        #expect(board.children[process.processIdentifier]?.last?.frames == 3)
        #expect(out.range(of: Data([0xFF, 0x6F, 0x6B, 0x0A])) != nil)
        #expect(out.range(of: Data("5113".utf8)) == nil)
    }
}
