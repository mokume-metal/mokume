// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeCore
import MokumeMac

/// 状態欄に描く中身。**端末に触らない** — 行を組むだけで、幅と色と時刻は描く側が渡す。
///
/// 行は上から「状態の行」「速さのグラフ」(``RateChart``)。グラフを描けない端末 (幅か高さが足りない・UTF-8 でない) では、
/// グラフの代わりに `Rate: … (構成)` の 1 行を置く。どちらも、数と構成を同じ行に置く (ADR-0029 決定 3)。
///
/// ## 版の番号 (`watch`)
///
/// 組み立てを始めるたびに番号を 1 つ進め、その組み立てから起こした子の番号にする。
/// **表示中の版は、絵が出たことを確かめた子の番号だけで名乗る** — 起こしただけの子を表示中と言わない。
nonisolated struct StatusBoard: Sendable {
    /// どの口の状態欄か。
    enum Verb: String, Sendable {
        case run, watch, render
    }

    /// 進行中の出来事。無ければ、表示中の版 (``shown``) が走っているだけ。
    enum Activity: Equatable, Sendable {
        /// 組み立て中。段数が読めれば添える。
        case building(number: Int, progress: BuildProgress?)
        /// 組み立てが通らなかった。
        case buildFailed(number: Int)
        /// 起こせなかった・1 枚目の前に落ちた。
        case startFailed(number: Int)
        /// 起こした。1 枚目を待っている。
        case starting(number: Int)
        /// 表示していた子が消えた (`watch`)。
        case exited(number: Int)
        /// 終わりの手続きに入った。
        case stopping
    }

    /// 描き方。
    struct Style: Equatable, Sendable {
        /// 色を付けるか (`NO_COLOR` で消す)。
        var color: Bool
        /// 記号に Unicode を使うか (UTF-8 でない環境は ASCII)。
        var unicode: Bool
    }

    /// 描く 1 行と、そのセル幅 (色の制御列を数えない)。
    struct Line: Equatable, Sendable {
        let text: String
        let cells: Int
    }

    /// 子ごとに覚えること。
    struct Child: Sendable {
        let number: Int
        var history: FrameRateNotice.History?
        var last: TerminalStatusRecord?
        /// 最後に答えが届いた時刻 (単調な時計の秒)。
        var answeredAt: Double?
        /// 推移に最後に積んだ時刻 (単調な時計の秒)。
        var sampledAt: Double?
    }

    /// 推移に積む間隔 (秒)。答えはこれより細かく届くが、推移の 1 文字は 1 秒を表す。
    static let sampleInterval = 1.0

    let verb: Verb
    /// 速さの行に添える構成。`nil` なら速さの行を出さない (`render`)。
    let configuration: String?
    /// 書き出すフレームの数 (`render`)。
    var renderTotal: Int?

    /// いちばん新しく始めた組み立ての番号。
    private(set) var latestBuild = 0
    var activity: Activity?
    /// 表示中の版の番号。何も走っていなければ `nil`。
    var shown: Int?
    /// 試聴中の版の番号 (`watch`)。
    var auditioning: Int?
    /// 速さを見せる子。
    var ratePID: Int32?
    /// 生きている子が居るか (`watch`)。表示中の版を確かめられない子 (番号を名乗らない古いライブラリ) でも立つ。
    private(set) var somethingRunning = false
    private(set) var children: [Int32: Child] = [:]

    /// 答えが途切れたとみなすまでの秒数。古い値を今の値として見せない。
    static let staleAfter = 3.0

    init(verb: Verb, configuration: String?) {
        self.verb = verb
        self.configuration = configuration
    }

    /// 起こした子が 1 枚目の前に落ちた組み立ての番号 (`watch`)。次の組み立てを始めるまで残す。
    private(set) var startFailure: Int?

    /// 組み立てを始めた。番号を進めて返す。
    @discardableResult
    mutating func beginBuild() -> Int {
        latestBuild += 1
        startFailure = nil
        activity = .building(number: latestBuild, progress: nil)
        return latestBuild
    }

    /// いまの組み立てから起こした子が、1 枚目の前に落ちた (`watch`)。
    mutating func startFailed() { startFailure = max(1, latestBuild) }

    /// 見張りの 1 拍で読んだ様子 (`watch`)。
    struct WatchGlance: Equatable, Sendable {
        /// 生きている子 (退役待ち・いまの世代・試聴)。
        var running: Set<Int32> = []
        /// いまの世代の子。
        var child: Int32?
        /// 試聴の子。
        var audition: Int32?
        /// 乗り換えを待っている世代。
        var waiting: Int32?
        /// 道具のウィンドウがあるか。
        var hasViewer = false
        /// 作品のウィンドウが映している世代の子。
        var windowPID: Int32?
        var rebuilding = false
        /// 最後の組み立てが通らなかったか。
        var lastBuildFailed = false
        var stopping = false
    }

    /// 見張りの様子から、表示中の版と進行中の出来事を決める (`watch`)。
    ///
    /// **表示中と名乗るのは、絵が出たことを確かめた生きている子だけ。** ウィンドウがあればウィンドウが映す世代、
    /// 無ければ (子が自分のウィンドウを開いた) 1 枚目を描いたと答えた子である。
    mutating func observe(_ glance: WatchGlance) {
        for pid in [glance.child, glance.audition].compactMap({ $0 }) { launched(pid: pid) }
        let candidate =
            glance.hasViewer ? glance.windowPID : glance.child.flatMap { hasDrawn(pid: $0) ? $0 : nil }
        let shownPID = candidate.flatMap { glance.running.contains($0) ? $0 : nil }
        shown = shownPID.flatMap(number(of:))
        ratePID = shown == nil ? nil : shownPID
        auditioning = glance.audition.flatMap { glance.running.contains($0) ? number(of: $0) : nil }
        somethingRunning = !glance.running.isEmpty
        if glance.stopping {
            activity = .stopping
        } else if glance.rebuilding {
            if case .building = activity { return }
            activity = .building(number: max(1, latestBuild), progress: nil)
        } else if glance.lastBuildFailed {
            activity = .buildFailed(number: max(1, latestBuild))
        } else if let waiting = glance.waiting, glance.running.contains(waiting) {
            activity = .starting(number: number(of: waiting) ?? max(1, latestBuild))
        } else if !glance.hasViewer, let child = glance.child, glance.running.contains(child), !hasDrawn(pid: child) {
            activity = .starting(number: number(of: child) ?? max(1, latestBuild))
        } else if let startFailure {
            activity = .startFailed(number: startFailure)
        } else if shown == nil, latestBuild > 0, glance.running.isEmpty {
            activity = .exited(number: latestBuild)
        } else {
            activity = nil
        }
    }

    /// 組み立ての段数。組み立て中でなければ捨てる。
    mutating func buildProgressed(_ progress: BuildProgress?) {
        guard case .building(let number, _) = activity else { return }
        activity = .building(number: number, progress: progress)
    }

    /// 子を起こした。いまの組み立ての番号と結ぶ (既に結んでいれば何もしない)。
    ///
    /// `run`・`render` は子が 1 つだけなので、ここで速さを見せる子にし、1 枚目を待つ。`watch` の表示中の版と
    /// 待ちは見張りが決める (``WatchCommand``)。
    mutating func launched(pid: Int32) {
        guard children[pid] == nil else { return }
        children[pid] = Child(number: max(1, latestBuild))
        guard verb != .watch else { return }
        ratePID = pid
        activity = .starting(number: max(1, latestBuild))
    }

    /// 子の番号。結んでいなければ `nil`。
    func number(of pid: Int32) -> Int? { children[pid]?.number }

    /// 子が消えた。覚えていたことを捨てる。
    mutating func departed(pid: Int32) {
        children[pid] = nil
        if ratePID == pid { ratePID = nil }
    }

    /// 子の答えを受けた。
    mutating func answered(_ record: TerminalStatusRecord, from pid: Int32, at time: Double) {
        var child = children[pid] ?? Child(number: max(1, latestBuild))
        if child.history == nil { child.history = FrameRateNotice.History(declaredFrameRate: record.declaredFrameRate) }
        // 1 枚目より前の答えは速さを持たない (まだ回っていない) ので、推移に欠測として積まない
        if record.frames > 0, child.sampledAt.map({ time - $0 >= Self.sampleInterval * 0.9 }) ?? true {
            child.history?.record(rate: record.frameRate, at: time)
            child.sampledAt = time
        }
        child.last = record
        child.answeredAt = time
        children[pid] = child
        // `run`・`render` は、子が 1 枚目を描いたと答えたら走っている
        if verb != .watch, record.frames > 0, case .starting = activity, ratePID == pid {
            activity = nil
            shown = child.number
        }
    }

    /// 子が 1 枚目を出したと答えているか。
    func hasDrawn(pid: Int32) -> Bool { (children[pid]?.last?.frames ?? 0) > 0 }

    /// 子が答えたことがあるか (新しいライブラリか)。
    func answers(pid: Int32) -> Bool { children[pid]?.last != nil }

    // MARK: - 行

    /// 描く行。
    ///
    /// - Parameters:
    ///   - columns: 端末の桁数。行は `columns - 1` セルに収める。
    ///   - rows: 端末の行数。読めなければ `nil` で、グラフを描かない。
    ///   - now: 単調な時計の秒 (答えが途切れたかを決める)。
    ///   - tick: 動く印のコマ。組み立て中だけ使う。
    func lines(columns: Int, rows: Int? = nil, now: Double, tick: Int, style: Style) -> [Line] {
        let room = max(1, columns - 1)
        let headline = headline(room: room, tick: tick, style: style)
        if let chart = chart(now: now),
            let form = chart.form(room: room, rows: rows, linesAbove: 1, unicode: style.unicode)
        {
            return [headline] + chart.lines(form: form, room: room, color: style.color)
        }
        return [headline] + (rateLine(room: room, now: now).map { [$0] } ?? [])
    }

    private enum Tone { case plain, good, busy, bad, quiet }

    private func headline(room: Int, tick: Int, style: Style) -> Line {
        let (glyph, phrase, tone, detail) = parts(tick: tick, unicode: style.unicode)
        let head = glyph + " " + phrase
        let full = detail.isEmpty ? head : head + " · " + detail
        let fitted = TerminalCells.fit(full, columns: room)
        let cells = TerminalCells.width(of: fitted)
        guard style.color, tone != .plain else { return Line(text: fitted, cells: cells) }
        // 色は印と語だけに付ける。切った行では切れた所まで
        let colored = fitted.prefix(head.count)
        let rest = fitted.dropFirst(head.count)
        return Line(text: Self.sgr(tone) + colored + "\u{1B}[0m" + rest, cells: cells)
    }

    private static func sgr(_ tone: Tone) -> String {
        switch tone {
        case .plain: ""
        case .good: "\u{1B}[32m"
        case .busy: "\u{1B}[33m"
        case .bad: "\u{1B}[1;31m"
        case .quiet: "\u{1B}[2m"
        }
    }

    /// 組み立て中に年輪が育つ 4 コマ。
    static let growing = ["·", "∘", "○", "◎"]
    static let growingASCII = [".", "o", "O", "@"]

    private func parts(tick: Int, unicode: Bool) -> (String, String, Tone, String) {
        let numbered = verb == .watch
        func tag(_ number: Int) -> String { numbered ? " #\(number)" : "" }
        let showing = shown.map { "showing #\($0)" }
        let glyphs =
            unicode
            ? (running: "●", starting: "◌", failed: "✖", stopped: "■")
            : (running: "*", starting: "~", failed: "x", stopped: "-")
        switch activity {
        case .building(let number, let progress):
            let frames = unicode ? Self.growing : Self.growingASCII
            let glyph = frames[((tick % frames.count) + frames.count) % frames.count]
            let verbPhrase = verb == .watch && number > 1 ? "Rebuilding" : "Building"
            let steps = progress.map { " \($0.done)/\($0.total)" } ?? ""
            let detail = verb == .watch ? (showing ?? "nothing running yet") : ""
            return (glyph, verbPhrase + tag(number) + "…" + steps, .busy, detail)
        case .buildFailed(let number):
            let detail = (shown.map { "still showing #\($0)" } ?? "nothing running") + " — fix and save"
            return (glyphs.failed, "Build failed" + (numbered ? " (#\(number))" : ""), .bad, detail)
        case .startFailed(let number):
            let detail = shown.map { "still showing #\($0)" } ?? "nothing running"
            let phrase = numbered ? "#\(number) failed to start" : "The sketch failed to start"
            return (glyphs.failed, phrase, .bad, verb == .watch ? detail + " — fix and save" : "")
        case .starting(let number):
            if verb == .render { return (glyphs.starting, "Starting the render…", .busy, "") }
            let phrase = "Starting" + tag(number) + " — waiting for its first frame"
            return (glyphs.starting, phrase, .busy, numbered ? (showing ?? "") : "")
        case .exited(let number):
            return (glyphs.stopped, "Not running", .quiet, numbered ? "#\(number) ended — change and save, or ask for rebuild" : "")
        case .stopping:
            return (glyphs.stopped, "Stopping…", .quiet, "")
        case nil:
            if verb == .render { return renderParts(glyph: glyphs.running) }
            guard let shown else {
                if somethingRunning { return (glyphs.running, "Running", .good, "") }
                if verb == .watch, latestBuild == 0 { return (glyphs.starting, "Preparing…", .busy, "") }
                return (glyphs.stopped, "Not running", .quiet, verb == .watch ? "change and save, or ask for rebuild" : "")
            }
            let audition = auditioning.map { "auditioning #\($0)" } ?? ""
            return (glyphs.running, "Running" + tag(shown), .good, audition)
        }
    }

    private func renderParts(glyph: String) -> (String, String, Tone, String) {
        let frames = ratePID.flatMap { children[$0]?.last?.frames } ?? 0
        let total = renderTotal.map { " / \($0)" } ?? ""
        return (glyph, "Rendering — frame \(frames)\(total)", .good, "")
    }

    /// 速さを見せる子のグラフ。速さの行を出さないとき (`render`・1 枚目の前) は `nil`。
    private func chart(now: Double) -> RateChart? {
        guard let configuration, let ratePID, let child = children[ratePID], let last = child.last,
            last.frames > 0, let history = child.history
        else { return nil }
        let answering = child.answeredAt.map { now - $0 <= Self.staleAfter } ?? true
        var samples = history.samples
        if !answering, let sampledAt = child.sampledAt {
            // 答えが途切れている間の秒は測れていない。右端の列に古い値を残さない
            let silent = min(Int(max(0, now - sampledAt)), RateChart.seconds)
            samples += Array(repeating: nil, count: silent)
        }
        return RateChart(
            configuration: configuration, declared: last.declaredFrameRate, samples: samples,
            now: last.frameRate, answering: answering)
    }

    private func rateLine(room: Int, now: Double) -> Line? {
        guard let configuration, let ratePID, let child = children[ratePID], let last = child.last,
            last.frames > 0
        else { return nil }
        let text: String
        if let answeredAt = child.answeredAt, now - answeredAt > Self.staleAfter {
            text = "Rate: no answer from the sketch (\(configuration))"
        } else if let history = child.history {
            text = FrameRateNotice.line(
                rate: last.frameRate, configuration: configuration, history: history, columns: room + 1)
        } else {
            text = FrameRateNotice.line(rate: last.frameRate, configuration: configuration)
        }
        let fitted = TerminalCells.fit(text, columns: room)
        return Line(text: fitted, cells: TerminalCells.width(of: fitted))
    }
}
