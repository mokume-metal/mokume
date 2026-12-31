// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 入り口 1 つの、ある時点の状態と、繋いでいる相手の数 (#4230)。
package nonisolated struct SourceStatus: Sendable, Equatable {
    /// 出どころの状態。
    package var state: SourceState
    /// 繋いでいる相手の数。相手を数えない入り口は 0。
    package var clients: Int

    package init(state: SourceState, clients: Int = 0) {
        self.state = state
        self.clients = clients
    }
}

/// 状態を実行の記録に載せる入り口 (#4230)。
///
/// 実行は、記録か再生をしている間、この入り口を足した直後と ``Inlet/supply()`` の直後に
/// ``RecordedSourceState/latch(_:)`` を呼ぶ。
package protocol StatefulInlet: Inlet {
    /// スケッチへ見せる状態。状態が外から変わらない入り口 (記録した列を流すもの・送信専用のもの) は `nil`。
    var recordedState: RecordedSourceState? { get }
    /// 出どころの、いまの状態。
    var liveStatus: SourceStatus { get }
}

/// 入り口 1 つの、スケッチへ見せる状態 (#4230)。
///
/// 出どころの状態は OS のスレッドから、フレームの途中でも変わる。記録に載せるには「どのフレームのスケッチが、どの値を
/// 読んだか」が決まっていなければならないので、**記録か再生をしている実行では、実行が控えた値 (``latch(_:)``) だけを
/// 見せる**。控える点の間に出どころが変わっても、見えるのは次に控えたときである。どちらもしていない実行では何も控えず、
/// 出どころの状態をそのまま見せる。
///
/// スケッチが自分で止めた・外した結果 (``closed()``) は、控える点を待たずに見せ、記録にも書かない — 流す側でも同じ所で
/// 呼ばれる。
package final class RecordedSourceState {
    private let name: String
    /// 状態を受ける係 (記録する係か流す係)。係の寿命は実行が決めるので弱く持つ。
    private weak var taker: (any ExternalTaker)?
    /// 記録の中の、この入り口の見分け。係ごとに、最初に控えるときに決まる。
    private var key: ExternalChannels.Key?
    /// 見せる値。記録も再生もしていない実行では `nil`。
    private var shown: SourceStatus?

    /// - Parameter name: 入り口の名前 (記録の `name`)。
    package init(name: String) {
        self.name = name
    }

    /// スケッチへ見せる状態。`live` は、記録も再生もしていない実行でだけ読む。
    package func status(live: @autoclosure () -> SourceStatus) -> SourceStatus { shown ?? live() }

    /// スケッチへ見せる報告。状態だけを差し替える。
    package func report(_ live: SourceReport) -> SourceReport {
        guard let shown else { return live }
        return SourceReport(name: live.name, state: shown.state, lastArrival: live.lastArrival)
    }

    /// 実行に足された。`taker` は、記録も再生もしていない実行では `nil`。
    func attached(to taker: (any ExternalTaker)?) {
        guard let taker else {
            self.taker = nil
            key = nil
            shown = nil
            return
        }
        guard self.taker !== taker else { return }
        self.taker = taker
        key = nil
        // 足されたことの無い入り口の状態。記録する係も流す係も、ここからの変化を扱う
        shown = SourceStatus(state: .unavailable)
    }

    /// 見せる値を控え直す。記録する係は `live` を、流す係は記録の値を返す。
    func latch(_ live: SourceStatus) {
        guard let taker, let shown else { return }
        let key = key ?? taker.externalChannels.stateKey(named: name)
        self.key = key
        self.shown = taker.takeSourceState(live, shown: shown, of: key)
    }

    /// 入り口が閉じた。
    package func closed() {
        if shown != nil { shown = SourceStatus(state: .stopped) }
    }
}
