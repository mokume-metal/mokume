// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
import MokumeCore
import MokumeDiagnostics
import MokumeMac
import Synchronization

/// 端末の持ち主 (#3423)。道具の行・子の出力・状態欄を、標準出力への 1 本の書き込みの列にまとめる。
///
/// 書き込みはすべて鍵の中で行う。ログを書くたびに状態欄を消して描き直すので、別々の書き手が
/// 割り込むと状態欄の行がログに混ざる — 鍵がそれを防ぐ。
///
/// **付け足しは本体を妨げない** (ADR-0029 決定 5)。投げる経路を持たず、端末へ書けなければ黙って
/// 捨てる。開けなかった (``start(verb:configuration:plain:)`` が `nil`) なら、呼び手は今までどおり
/// 子に端末を継がせる。子の擬似端末を開けなかったときは、その子が端末へ直に書くので、持ち主ごと
/// 畳む (``openTerminal(using:)``)。
nonisolated final class LiveConsole: Sendable {
    private struct State {
        var region = LiveRegion()
        var board: StatusBoard
        var columns: Int
        /// 端末の行数。読めなければ `nil` (グラフを描かない)。
        var rows: Int?
        var tick = 0
        var lastLines: [StatusBoard.Line] = []
        var closed = false
        /// 開いている子の擬似端末 (大きさを合わせる先)。
        var terminals: [Int32: ChildTerminal] = [:]
        /// 答えない子 (道具より古いライブラリ)。居る間は状態欄を描かない — 子は自分の速さの行を
        /// 書き続けるので、表示は今までどおりになる。答えが届いたら外す。
        var legacy: Set<Int32> = []
        /// 答えを頼んだが、まだ 1 度も答えていない子と、起こした時刻 (単調な時計の秒)。
        var unanswered: [Int32: Double] = [:]
    }

    private let state: Mutex<State>
    private let output: Int32
    private let style: StatusBoard.Style
    private let queue = DispatchQueue(label: "mokume.live-console")
    private let sources: Mutex<[any DispatchSourceProtocol]> = Mutex([])
    /// ライブラリの注意を回したか。回した持ち主だけが ``close()`` で戻す。
    private let routesDiagnostics = Mutex(false)

    /// いま端末を持っている持ち主。道具の行 (``WatchCommand/say(_:isTerminal:)``) はここを通る。
    private static let active = Mutex<LiveConsole?>(nil)

    /// いま端末を持っている持ち主。描いていなければ `nil`。
    static var current: LiveConsole? { active.withLock { $0 } }

    /// 描き直す間隔 (秒)。動く印と、答えが途切れたことはこの間隔で見る。
    static let interval = 0.25

    /// 起こしてから最初の答えを待つ秒数。過ぎても答えない子は答えない子 (古いライブラリ) とみなす。
    /// 遅れて答えれば戻すので、越えても表示が一時的に今までどおりになるだけ。
    static let answerGrace = 3.0

    init(board: StatusBoard, output: Int32, columns: Int, rows: Int? = nil, style: StatusBoard.Style) {
        self.state = Mutex(State(board: board, columns: columns, rows: rows))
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

    /// 端末の桁数と行数。桁数を読めなければ `nil`。行数だけを答えない端末では、行数が `nil` になる。
    static func size(of descriptor: Int32) -> (columns: Int, rows: Int?)? {
        var size = winsize()
        guard ioctl(descriptor, TIOCGWINSZ, &size) == 0, size.ws_col > 0 else { return nil }
        return (Int(size.ws_col), size.ws_row > 0 ? Int(size.ws_row) : nil)
    }

    /// 使える端末なら持ち主になって返す。使えなければ `nil`。
    static func start(verb: StatusBoard.Verb, configuration: String?, plain: Bool) -> LiveConsole? {
        let environment = ProcessInfo.processInfo.environment
        let size = size(of: STDOUT_FILENO)
        guard
            enabled(
                plain: plain, outputIsTerminal: isatty(STDOUT_FILENO) != 0,
                errorIsTerminal: isatty(STDERR_FILENO) != 0, environment: environment, columns: size?.columns),
            let size
        else { return nil }
        let console = LiveConsole(
            board: StatusBoard(verb: verb, configuration: configuration), output: STDOUT_FILENO,
            columns: size.columns, rows: size.rows, style: style(environment: environment))
        // 先に書いた行が標準出力の緩衝に残っていると、状態欄より後に出る
        fflush(stdout)
        console.startTimers()
        active.withLock { $0 = console }
        console.routeDiagnostics()
        return console
    }

    /// 道具の中で言われたライブラリの注意 (``Diagnostics/warn(_:)``) を、状態欄の上へ流す。
    /// ``close()`` で戻す。
    func routeDiagnostics() {
        routesDiagnostics.withLock { $0 = true }
        Diagnostics.routeStandardError { [weak self] line in self?.say(line) }
    }

    private func startTimers() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval)
        timer.setEventHandler { [weak self] in self?.advance() }
        timer.resume()
        let resize = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: queue)
        resize.setEventHandler { [weak self] in self?.resized() }
        resize.resume()
        // Control + Z で止められて `fg` で戻った。止まっている間にシェルが行を書いている
        let resume = DispatchSource.makeSignalSource(signal: SIGCONT, queue: queue)
        resume.setEventHandler { [weak self] in self?.resumed() }
        resume.resume()
        sources.withLock { $0 = [timer, resize, resume] }
    }

    // MARK: - 書く

    /// 道具の行を書く。複数行でもよい。畳んだ後は、そのまま書く (行を落とさない)。
    func say(_ text: String) {
        state.withLock { state in
            guard !state.closed else {
                emit(Array((text + "\n").utf8))
                return
            }
            var out = state.region.write(Array((text + "\n").utf8), from: .tool, columns: state.columns)
            out += redraw(&state, force: true)
            emit(out)
        }
    }

    /// 子の出力を書く。バイトのまま端末へ流す。
    ///
    /// 答える前に行の書き換え (改行の続かない `\r`) を書いた子は、自分で速さの行を書く古いライブラリと
    /// みなし、答えるまで状態欄を描かない — 子の表示は今までどおりになる。
    func child(_ bytes: [UInt8], from pid: Int32) {
        state.withLock { state in
            guard !state.closed else { return }
            if Self.rewritesLine(bytes), !state.board.answers(pid: pid) { state.legacy.insert(pid) }
            var out = state.region.write(bytes, from: .child(pid), columns: state.columns)
            out += redraw(&state, force: true)
            emit(out)
        }
    }

    /// ``child(_:from:)`` を文字列で (検査)。
    func child(_ text: String, from pid: Int32) { child(Array(text.utf8), from: pid) }

    /// 行を書き換えるか — 改行が続かない `\r` を含むか。`\r\n` は書き換えではない。
    static func rewritesLine(_ bytes: [UInt8]) -> Bool {
        for index in bytes.indices where bytes[index] == LiveRegion.carriageReturn {
            if index + 1 == bytes.endIndex || bytes[index + 1] != LiveRegion.lineFeed { return true }
        }
        return false
    }

    /// いまの状態欄の中身 (検査)。
    var board: StatusBoard { state.withLock { $0.board } }

    /// 状態欄の中身を変える。変わっていれば描き直す。
    func update(_ change: (inout StatusBoard) -> Void) {
        state.withLock { state in
            change(&state.board)
            guard !state.closed else { return }
            emit(redraw(&state, force: false))
        }
    }

    /// 子の答えを受ける。答えた子は、答えない子の扱いから外す。
    func answered(_ record: TerminalStatusRecord, from pid: Int32) {
        let now = FrameRateNotice.monotonicSeconds
        state.withLock { state in
            state.board.answered(record, from: pid, at: now)
            state.legacy.remove(pid)
            state.unanswered[pid] = nil
            guard !state.closed else { return }
            emit(redraw(&state, force: false))
        }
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
            emit(Array(state.region.close(columns: state.columns).utf8))
        }
        Self.active.withLock { if $0 === self { $0 = nil } }
        if routesDiagnostics.withLock({ $0 }) { Diagnostics.routeStandardError(nil) }
    }

    // MARK: - 子の擬似端末

    /// 子の標準出力・標準エラーにつなぐ擬似端末を開く。開けなければ `nil` (子に端末を継がせる)。
    ///
    /// **開けなかったら、持ち主ごと畳む。** その子は端末へ直に書くので、状態欄を描き続けると子の出力と
    /// 混ざる。以後の子にも擬似端末を開かず、表示は状態欄の無い今までどおりになる。
    func openTerminal(
        using open: (Int, LiveConsole) -> ChildTerminal? = { ChildTerminal.open(columns: $0, console: $1) }
    ) -> ChildTerminal? {
        let (closed, columns) = state.withLock { ($0.closed, $0.columns) }
        guard !closed else { return nil }
        guard let terminal = open(columns, self) else {
            close()
            return nil
        }
        state.withLock { $0.terminals[terminal.master] = terminal }
        return terminal
    }

    /// 擬似端末につないだ子を起こした。答えを待ち始める。
    func terminalLaunched(pid: Int32, at time: Double = FrameRateNotice.monotonicSeconds) {
        state.withLock { state in
            if !state.board.answers(pid: pid) { state.unanswered[pid] = time }
        }
    }

    /// 擬似端末が閉じた。
    func terminalClosed(_ terminal: ChildTerminal, pid: Int32) {
        state.withLock { state in
            state.terminals.removeValue(forKey: terminal.master)
            state.legacy.remove(pid)
            state.unanswered[pid] = nil
        }
    }

    // MARK: - 内側

    /// 拍。`now` は単調な時計の秒 (検査が渡す)。
    func advance(now: Double = FrameRateNotice.monotonicSeconds) {
        state.withLock { state in
            guard !state.closed else { return }
            state.tick += 1
            for (pid, launchedAt) in state.unanswered where now - launchedAt >= Self.answerGrace {
                state.unanswered[pid] = nil
                state.legacy.insert(pid)
            }
            emit(redraw(&state, force: false))
        }
    }

    /// 止められて (SIGTSTP) 戻った (SIGCONT)。止まっている間にシェルが行を書いたので、前に描いた状態欄を
    /// 消さずに忘れ、いまのカーソルの位置から描き直す — 消すと、上へ戻ってシェルの行を消してしまう。
    func resumed() {
        state.withLock { state in
            guard !state.closed else { return }
            state.region.forget()
            emit(redraw(&state, force: true))
        }
    }

    private func resized() {
        guard let (columns, rows) = Self.size(of: output) else { return }
        state.withLock { state in
            guard !state.closed else { return }
            // 前に描いた行は新しい幅で消す (端末が詰め直した後の行数で数える)
            var out = Array(state.region.erase(columns: columns).utf8)
            state.columns = columns
            state.rows = rows
            for terminal in state.terminals.values { terminal.resize(columns: columns) }
            out += redraw(&state, force: true)
            emit(out)
        }
    }

    /// 描き直す列。`force` でなければ、行が変わったときだけ描く。
    private func redraw(_ state: inout State, force: Bool) -> [UInt8] {
        guard state.legacy.isEmpty else { return Array(state.region.erase(columns: state.columns).utf8) }
        let lines = state.board.lines(
            columns: state.columns, rows: state.rows, now: FrameRateNotice.monotonicSeconds, tick: state.tick,
            style: style)
        guard force || lines != state.lastLines || !state.region.isDrawn else { return [] }
        state.lastLines = lines
        return Array(state.region.draw(lines.map { ($0.text, $0.cells) }, columns: state.columns).utf8)
    }

    /// 書く。書けない (端末が閉じた) なら捨てる。
    private func emit(_ bytes: [UInt8]) {
        let output = output
        Self.writeAll(
            bytes,
            write: { chunk in
                let written = chunk.withUnsafeBytes { Darwin.write(output, $0.baseAddress, $0.count) }
                return written < 0 ? .failure(errno) : .success(written)
            },
            waitWritable: {
                var descriptor = pollfd(fd: output, events: Int16(POLLOUT), revents: 0)
                return poll(&descriptor, 1, Int32(Self.writeWait * 1000)) > 0
            })
    }

    /// 書き込みが詰まった (`EAGAIN`) ときに、書けるようになるのを待つ秒数。
    static let writeWait = 1.0

    /// 1 回の書き込みの結果。書けたバイト数か、`errno`。
    enum WriteResult {
        case success(Int)
        case failure(Int32)
    }

    /// `bytes` を書き切る。`EINTR` は書き直し、`EAGAIN` は書けるようになるまで待つ。
    ///
    /// **書き切れなかったら、自動折り返しだけは戻す。** 状態欄は折り返しを切って書くので、途中で
    /// 捨てると端末が折り返さないまま残る。戻す列も書けなければ、端末が閉じているので諦める。
    static func writeAll(
        _ bytes: [UInt8], write: (ArraySlice<UInt8>) -> WriteResult, waitWritable: () -> Bool
    ) {
        var rest = bytes[...]
        while !rest.isEmpty {
            switch write(rest) {
            case .success(let written):
                rest = rest.dropFirst(written)
            case .failure(EINTR):
                continue
            case .failure(EAGAIN) where waitWritable():
                continue
            case .failure:
                for _ in 0..<3 {
                    if case .success = write(Array(LiveRegion.wrapOn.utf8)[...]) { return }
                    guard waitWritable() else { return }
                }
                return
            }
        }
    }
}
