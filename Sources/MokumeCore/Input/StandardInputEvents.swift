// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 道具のウィンドウが拾った出来事を、標準入力から受け取る。
///
/// ## なぜ標準入力なのか
///
/// 道具のウィンドウは**内側**にある。`.mokume/input` の区画 ([ADR-0018] 決定 1) は**外から送る
/// 口**で、要求と応答の往復が 1 件ごとにファイルを触る形なので、毎フレームの入力には
/// 向かない。道具は既に子を起こしているので、そこに管が 1 本あれば足りる
/// ([ADR-0032] 決定 4)。
///
/// **面の意味は変えない。** ウィンドウから入る出来事も面から入る出来事も、スケッチから見れば
/// 同じ ``InputState`` に着く。
///
/// ## 塞がずに読む
///
/// 別の流れを立てない — 立てれば錠と隔離を持つことになる ([ADR-0010])。読み口を
/// 塞がない (`O_NONBLOCK`) ようにしてフレームごとに溜まっているぶんだけ引き取る。
/// 素朴に見に行く形で始める ([ADR-0008])。
///
/// ## 合図を増やさない
///
/// 読むのは**ウィンドウを持つ道具に起こされた子だけ**である — 共有面へ差し出すのと同じ条件で
/// ([ADR-0032] 決定 1)、直に走らせた子の標準入力 (端末) を横取りしないことも同じ決定から
/// 従う。**作るのは ``SketchApplication`` だけ**で、起こし方を読むのは
/// ``SharedFrameSurface/launchOwner`` 1 つである — こちらはその答えを受け取る。共有面を
/// 用意できずにウィンドウへ倒れた子も管は読む (道具が去ったことに気付く口が要る)。
///
/// **区画の在る無しを合図にしていた頃は、居合わせた実行まで管を開いた**
/// ([#2028](https://github.com/mokume-metal/mokume/issues/2028))。`O_NONBLOCK` は端末を
/// 共有する親のシェルにも残り (#2024)、書き出しは閉じた標準入力を「道具が去った」と読んで
/// 0 枚で止まった (#2025)。
///
/// [ADR-0008]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0008-mechanism-needs-demonstrated-harm.md
/// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
/// [ADR-0018]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0018-observation-and-control-surface.md
/// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
@MainActor
package final class StandardInputEvents {
    /// 一度に読み取る量。
    static let chunkSize = 4096

    /// 行が終わらないまま溜めてよい上限。
    ///
    /// **際限なく伸びないようにする。** 改行を含まないものを流し込まれ続けると、
    /// ここだけが太り続ける。越えたら溜めていたぶんを捨てる — 途中まで読んだ 1 件は
    /// どのみち解けない。
    static let pendingLimit = InputWire.lineLimit

    private let descriptor: Int32
    /// まだ行になっていないぶん。
    private var pending = Data()
    /// 読み取りに使い回す置き場 (``chunkSize`` バイト)。
    private var chunk = [UInt8](repeating: 0, count: StandardInputEvents.chunkSize)
    /// 行を解く。main actor の上でだけ使い、使い回す。
    private let decoder = JSONDecoder()
    /// 解けずに捨てた行の数。**「送ったのに効かない」の切り分けに要る。**
    private(set) var ignored = 0
    /// 受け取った出来事の数。
    private(set) var accepted = 0
    /// 相手が管を畳んだか。畳んだ後は読みに行かない。
    private(set) var isClosed = false
    /// 畳まれたことを、既に ``takeDeparture()`` で返したか。
    private var hasReportedDeparture = false

    /// 管を読み始める。**読み口に `O_NONBLOCK` を立て、戻さない** — 管は起こした道具が
    /// 引いたものなので、立てたまま終わってよい。
    ///
    /// **合図を自分では見ない。** 作ってよいかは出口を決めた側が知っている
    /// (``SketchApplication``・上の「合図を増やさない」)。経路ごとに合図を持つと、ウィンドウは道具の
    /// ものなのに触っても効かない、という片側だけ効いた状態が作れてしまう。
    package init(descriptor: Int32) {
        self.descriptor = descriptor
        // **塞がないようにする。** これを忘れると、次の 1 件が来るまでフレームが進まない
        let flags = fcntl(descriptor, F_GETFL)
        if flags >= 0 { _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) }
    }

    /// 溜まっているぶんを引き取って、合流点へ流す。
    ///
    /// **読み位置を添字で進め、取り出した行のぶんを詰め直すのは最後に 1 回だけ** ([#2383])。
    /// 行を取るたびに残りを写すと、まとめて届いたとき (録りを閉じている間や外からの
    /// `pause()` の間に溜まった後) に行数の 2 乗で効く。
    ///
    /// [#2383]: https://github.com/mokume-metal/mokume/issues/2383
    func drain(into state: InputState) {
        readAvailable()
        var start = pending.startIndex
        // **改行が来るまでは取り出さない** — 半分だけ届いた行を解こうとすると、その 1 件が
        // 消えるうえに次の行の頭を食う。残りは次の刻みに回る
        while let newline = pending[start...].firstIndex(of: UInt8(ascii: "\n")) {
            let line = pending[start..<newline]
            start = pending.index(after: newline)
            guard let event = self.event(from: line) else {
                ignored += 1
                continue
            }
            state.enqueue(event)
            accepted += 1
        }
        if start > pending.startIndex { pending.removeSubrange(pending.startIndex..<start) }
    }

    /// 道具が管を畳んでいたら 1 度だけ `true` を返す。**読んだら下ろす** (`StopSignals.takeRequest()`
    /// と同じ形) — 見に来るのは刻みごとなので、印を持たないと刻みの数だけ終わりを頼む。
    ///
    /// **管が畳まれたのは、ウィンドウの持ち主が居なくなったということである。** 管の書き口を持つのは
    /// 子を起こした道具だけで、道具は子を止めてから手放す — 子が生きているうちに畳まれるのは、
    /// 道具が後始末を通らずに消えた回 (捕まえない合図・`SIGKILL`) と、強制終了しても消えな
    /// かった子を道具が置いていく回 (`WatchSession.StopOutcome.abandoned`) だけである。ウィンドウは道具の
    /// ものなので一緒に消えており ([ADR-0032] 決定 1)、残った子には人が止める入口が無い
    /// ([#1427](https://github.com/mokume-metal/mokume/issues/1427))。
    ///
    /// **``drain(into:)`` を待たずに自分で読みに行く。** 止めている間や録りを閉じている間は
    /// フレームが入力を集めに来ないので、そこに頼ると気付けない回が残る。読み進めたぶんは
    /// 溜まりに残り、次の ``drain(into:)`` が配る。
    ///
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    func takeDeparture() -> Bool {
        readAvailable()
        guard isClosed, !hasReportedDeparture else { return false }
        hasReportedDeparture = true
        return true
    }

    /// いま読めるだけ読む。**待たない。**
    private func readAvailable() {
        guard !isClosed else { return }
        while true {
            let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                pending.append(contentsOf: chunk[0..<count])
                // **溜まりすぎたら捨てる。** 途中まで読んだ 1 件はどのみち解けない
                if pending.count > Self.pendingLimit {
                    pending.removeAll(keepingCapacity: false)
                    ignored += 1
                }
                continue
            }
            // 0 は相手が畳んだ合図。負は「いまは無い」(EAGAIN) か、読めない相手
            if count == 0 { isClosed = true }
            return
        }
    }

    /// 1 行を出来事にする。**知らない種別も、壊れた行も、その 1 件だけ捨てる**
    /// ([ADR-0018] 決定 3)。`line` は溜まりのスライスのまま受ける (写さない)。
    private func event(from line: Data) -> InputEvent? {
        guard !line.isEmpty, let raw = try? decoder.decode(RawInputEvent.self, from: line)
        else { return nil }
        return raw.event
    }

    /// 読み取りの置き場の先頭番地。検査が、読むたびに置き場を取り直していないことを確かめる。
    var chunkAddress: UInt {
        chunk.withUnsafeBytes { UInt(bitPattern: $0.baseAddress) }
    }
}
