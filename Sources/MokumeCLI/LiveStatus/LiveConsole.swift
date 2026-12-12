// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
import MokumeCore
import MokumeMac
import Synchronization

/// 端末の持ち主 (#3423)。道具の行・子の出力・状態欄を、標準出力への 1 本の書き込みの列にまとめる。
///
/// 書き込みはすべて鍵の中で行う。ログを書くたびに状態欄を消して描き直すので、別々の書き手が
/// 割り込むと状態欄の行がログに混ざる — 鍵がそれを防ぐ。
///
/// **付け足しは本体を妨げない** (ADR-0029 決定 5)。投げる経路を持たず、端末へ書けなければ黙って
/// 捨てる。開けなかった (``start(verb:configuration:plain:)`` が `nil`) なら、呼び手は今までどおり
/// 子に端末を継がせる。
nonisolated final class LiveConsole: Sendable {
    private struct State {
        var region = LiveRegion()
        var board: StatusBoard
        var columns: Int
        var tick = 0
        var lastLines: [StatusBoard.Line] = []
        var closed = false
        /// 開いている子の擬似端末 (大きさを合わせる先)。
        var terminals: [Int32: ChildTerminal] = [:]
        /// 答えずに自分の速さの行を書き換えている子 (道具より古いライブラリ)。居る間は状態欄を描かない。
        var legacy: Set<Int32> = []
    }

    private let state: Mutex<State>
    private let output: Int32
    private let style: StatusBoard.Style
    private let queue = DispatchQueue(label: "mokume.live-console")
    private let sources: Mutex<[any DispatchSourceProtocol]> = Mutex([])

    /// いま端末を持っている持ち主。道具の行 (``WatchCommand/say(_:isTerminal:)``) はここを通る。
    private static let active = Mutex<LiveConsole?>(nil)

    /// いま端末を持っている持ち主。描いていなければ `nil`。
    static var current: LiveConsole? { active.withLock { $0 } }

    /// 描き直す間隔 (秒)。動く印と、答えが途切れたことはこの間隔で見る。
    static let interval = 0.25

    init(board: StatusBoard, output: Int32, columns: Int, style: StatusBoard.Style) {
        self.state = Mutex(State(board: board, columns: columns))
        self.output = output
        self.style = style
    }

    // MARK: - 使うか

    /// 状態欄を出すか。**どれか 1 つでも外れたら出さない** — 出力は今と 1 バイトも変わらない。
    ///
    /// 標準出力と標準エラーが端末である・`TERM` が空でも `dumb` でもない・`--plain` が無い・桁数が読める。
    static func enabled(
        plain: Bool, outputIsTerminal: Bool, errorIsTerminal: Bool, environment: [String: String],
        columns: Int?
    ) -> Bool {
        guard !plain, outputIsTerminal, errorIsTerminal, let columns, columns > 0 else { return false }
        guard let term = environment["TERM"], !term.isEmpty, term != "dumb" else { return false }
        return true
    }

    /// 描き方を環境から決める。`NO_COLOR` (値が空でなければ) は色だけを消す。
    static func style(environment: [String: String]) -> StatusBoard.Style {
        let noColor = !(environment["NO_COLOR"] ?? "").isEmpty
        let locale = environment["LC_ALL"].flatMap { $0.isEmpty ? nil : $0 }
            ?? environment["LC_CTYPE"].flatMap { $0.isEmpty ? nil : $0 } ?? environment["LANG"] ?? ""
        let unicode = locale.uppercased().contains("UTF-8") || locale.uppercased().contains("UTF8")
        return StatusBoard.Style(color: !noColor, unicode: unicode)
    }

    /// 端末の桁数。読めなければ `nil`。
    static func columns(of descriptor: Int32) -> Int? {
        var size = winsize()
        guard ioctl(descriptor, TIOCGWINSZ, &size) == 0, size.ws_col > 0 else { return nil }
        return Int(size.ws_col)
    }

    /// 使える端末なら持ち主になって返す。使えなければ `nil`。
    static func start(verb: StatusBoard.Verb, configuration: String?, plain: Bool) -> LiveConsole? {
        let environment = ProcessInfo.processInfo.environment
        let columns = columns(of: STDOUT_FILENO)
        guard
            enabled(
                plain: plain, outputIsTerminal: isatty(STDOUT_FILENO) != 0,
                errorIsTerminal: isatty(STDERR_FILENO) != 0, environment: environment, columns: columns),
            let columns
        else { return nil }
        let console = LiveConsole(
            board: StatusBoard(verb: verb, configuration: configuration), output: STDOUT_FILENO,
            columns: columns, style: style(environment: environment))
        // 先に書いた行が標準出力の緩衝に残っていると、状態欄より後に出る
        fflush(stdout)
        console.startTimers()
        active.withLock { $0 = console }
        return console
    }

    private func startTimers() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval)
        timer.setEventHandler { [weak self] in self?.advance() }
        timer.resume()
        let resize = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: queue)
        resize.setEventHandler { [weak self] in self?.resized() }
        resize.resume()
        sources.withLock { $0 = [timer, resize] }
    }

    // MARK: - 書く

    /// 道具の行を書く。複数行でもよい。
    func say(_ text: String) {
        state.withLock { state in
            guard !state.closed else { return }
            var out = state.region.write(text + "\n", from: .tool, columns: state.columns)
            out += redraw(&state, force: true)
            emit(out)
        }
    }

    /// 子の出力を書く。
    ///
    /// 答える前に書き換えの行 (`\r`) を書いた子は、自分で速さの行を書く古いライブラリとみなし、その子が
    /// 居る間は状態欄を描かない — 子の表示は今までどおりになる。
    func child(_ text: String, from pid: Int32) {
        state.withLock { state in
            guard !state.closed else { return }
            if text.contains("\r"), !state.board.answers(pid: pid) { state.legacy.insert(pid) }
            var out = state.region.write(text, from: .child(pid), columns: state.columns)
            out += redraw(&state, force: true)
            emit(out)
        }
    }

    /// 状態欄の中身を変える。変わっていれば描き直す。
    func update(_ change: (inout StatusBoard) -> Void) {
        state.withLock { state in
            change(&state.board)
            guard !state.closed else { return }
            emit(redraw(&state, force: false))
        }
    }

    /// 子の答えを受ける。
    func answered(_ record: TerminalStatusRecord, from pid: Int32) {
        let now = FrameRateNotice.monotonicSeconds
        update { $0.answered(record, from: pid, at: now) }
    }

    /// 状態欄を消して、端末を手放す。2 度呼んでもよい。
    func close() {
        let cancelled = sources.withLock { sources in
            defer { sources = [] }
            return sources
        }
        for source in cancelled { source.cancel() }
        state.withLock { state in
            guard !state.closed else { return }
            state.closed = true
            emit(state.region.close(columns: state.columns))
        }
        Self.active.withLock { if $0 === self { $0 = nil } }
    }

    // MARK: - 子の擬似端末

    /// 子の標準出力・標準エラーにつなぐ擬似端末を開く。開けなければ `nil` (子に端末を継がせる)。
    func openTerminal() -> ChildTerminal? {
        let columns = state.withLock { $0.columns }
        guard let terminal = ChildTerminal.open(columns: columns, console: self) else { return nil }
        state.withLock { $0.terminals[terminal.master] = terminal }
        return terminal
    }

    /// 擬似端末が閉じた。
    func terminalClosed(_ terminal: ChildTerminal, pid: Int32) {
        state.withLock { state in
            state.terminals.removeValue(forKey: terminal.master)
            state.legacy.remove(pid)
        }
    }

    // MARK: - 内側

    private func advance() {
        state.withLock { state in
            guard !state.closed else { return }
            state.tick += 1
            emit(redraw(&state, force: false))
        }
    }

    private func resized() {
        guard let columns = Self.columns(of: output) else { return }
        state.withLock { state in
            guard !state.closed else { return }
            // 前に描いた行は新しい幅で消す (端末が詰め直した後の行数で数える)
            var out = state.region.erase(columns: columns)
            state.columns = columns
            for terminal in state.terminals.values { terminal.resize(columns: columns) }
            out += redraw(&state, force: true)
            emit(out)
        }
    }

    /// 描き直す列。`force` でなければ、行が変わったときだけ描く。
    private func redraw(_ state: inout State, force: Bool) -> String {
        guard state.legacy.isEmpty else { return state.region.erase(columns: state.columns) }
        let lines = state.board.lines(
            columns: state.columns, now: FrameRateNotice.monotonicSeconds, tick: state.tick, style: style)
        guard force || lines != state.lastLines || !state.region.isDrawn else { return "" }
        state.lastLines = lines
        return state.region.draw(lines.map { ($0.text, $0.cells) }, columns: state.columns)
    }

    /// 書く。書けない (端末が閉じた) なら捨てる。
    private func emit(_ text: String) {
        guard !text.isEmpty else { return }
        var bytes = Array(text.utf8)[...]
        while !bytes.isEmpty {
            let written = bytes.withUnsafeBytes { Darwin.write(output, $0.baseAddress, $0.count) }
            if written < 0 {
                if errno == EINTR { continue }
                return
            }
            bytes = bytes.dropFirst(written)
        }
    }
}
