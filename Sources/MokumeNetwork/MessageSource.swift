// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeCore
import Synchronization

/// メッセージの出どころ。**実物のポートも注入した列も、同じ取りこぼさないキュー (``ExternalQueue``) へ
/// メッセージを入れる** ([ADR-0028] 決定 6・[ADR-0042] 決定 4 の「供給元を差し替えられる」)。
///
/// キューから先 (``OSCPort``・``TextPort``) は出どころを知らない。だから注入した列で回した検査が、
/// 実物で受けたときの受け渡しの正しさをそのまま固定する。
///
/// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
/// [ADR-0042]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0042-camera-and-audio-standard.md
protocol MessageSource<Message>: AnyObject {
    /// 届くメッセージの型。
    associatedtype Message: Sendable
    /// 始める。状態は `queue` へ入れる。
    func start(into queue: ExternalQueue<Message>)
    /// フレームごと、取り出す前に呼ばれる。
    func pump(into queue: ExternalQueue<Message>)
    /// 止める。返った後は何も入れない。
    func stop()
}

/// 受け口・繋ぎが受けた移り変わりの数と、最後のもの。**読むだけの値** — 振る舞いを決めない。
///
/// 知らせ (``ListenerStatus``・``ConnectorStatus`` の `tellOnce`) は、同じ種類を受けられるまで 1 度しか
/// 言わない。そのため知らせの行だけでは、「使用中が続いている」「開き直しが止まった」「手放す前の 1 行が
/// 残っているだけ」を読み分けられない。移り変わりの数は、開き直しのたびに増える (止まれば増えない)。
/// 検査が、受け口が期限までに `running` にならなかった回の名乗りに載せる (#2945)。
nonisolated struct EventTrace: Sendable, Equatable {
    /// 受けた移り変わりの数 (知らせなかったものも数える)。
    var count = 0
    /// 最後に受けた移り変わり。まだ 1 つも受けていなければ `nil`。
    var last: String?
}

/// 移り変わりの跡 (``EventTrace``) を読める出どころ。
protocol EventTracing: AnyObject {
    var trace: EventTrace { get }
}

/// 記録したメッセージの列を、フレームごとに 1 束ずつ入れる出どころ。**ポートも開かない。**
///
/// `batches[i]` は、作ってから i 番目のフレームで届く。終わりまで行けば始まりへ戻る。どの束が
/// 入るかはフレームの数え方だけで決まるので、同じ列からは何度回しても同じメッセージが同じ
/// フレームに届く ([ADR-0028] 決定 7・[ADR-0025] の水準 2)。
///
/// **外して足し直しても、フレームの数え方は変わらない** (時刻どおり・[#3152])。外していた間も
/// フレームは進んでいたものとして、足し直したときに列の位置をその数だけ進める (外していた間の束は届かない)。
/// 実物のポートが外している間も相手に送られ続けるのと同じである。
///
/// [#3152]: https://github.com/mokume-metal/mokume/issues/3152
/// [ADR-0025]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0025-determinism-levels.md
/// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
final class RecordedSource<Message: Sendable>: MessageSource {
    let batches: [[Message]]
    private var next = 0
    private var detached: DetachedFrames

    /// - Parameter owner: 外していた間に進んだフレームを数える持ち主。`nil` なら足し直しでも位置を進めない。
    init(batches: [[Message]], owner: (any Sketch)? = nil) {
        self.batches = batches
        detached = DetachedFrames(owner: owner)
    }

    func start(into queue: ExternalQueue<Message>) {
        // 最初の開きは 0。足し直しは、外していた間に進んだフレームの数だけ進める
        if !batches.isEmpty { next = (next + detached.reopen()) % batches.count }
        queue.setState(.running)
    }

    func pump(into queue: ExternalQueue<Message>) {
        guard queue.state == .running, !batches.isEmpty else { return }
        for message in batches[next] { queue.send(message) }
        next = (next + 1) % batches.count
    }

    func stop() {
        detached.close()
    }
}

/// 記録の再生 (`mokume replay`) の間、実物の出どころの代わりに立つ出どころ (#3572)。**ポートもデバイスも開かず、
/// 列へ何も入れない。** 値は、列の取り出し (``ExternalQueue/take()``) が記録から返す。
///
/// 状態は ``SourceState/running`` にする (記録した列を流す ``RecordedSource`` と同じ)。記録は入り口の状態を
/// 持たないので、記録した実行の移り変わり (開く途中・使用中・切断) は再現しない。
final class ReplayedSource<Message: Sendable>: MessageSource {
    func start(into queue: ExternalQueue<Message>) { queue.setState(.running) }
    func pump(into queue: ExternalQueue<Message>) {}
    func stop() {}
}

/// 受け口の移り変わり (``PortListener/Event``) を列の状態に写し、初めてのものを 1 度だけ言う。
///
/// OSC・UDP・TCP・WebSocket が同じ文面で名乗る (``label`` だけが違う)。受けられたら、また
/// 言えるように戻す。
nonisolated final class ListenerStatus: Sendable {
    /// 文面の頭に出す名乗り (`OSC`・`UDP`・`TCP`・`WebSocket`)。
    let label: String
    /// 頼んだポート。文面に出す。
    let port: Int
    /// 開き直すまでの秒数。文面に出す。
    let retryAfter: TimeInterval
    private let warn: @Sendable (String) -> Void
    /// 知らせた移り変わり。同じものは 2 度言わない。
    private let told = Mutex<Set<String>>([])
    /// 実際に開いたポート。開くまで `nil`。
    private let bound = Mutex<Int?>(nil)
    private let events = Mutex(EventTrace())

    init(
        label: String, port: Int, retryAfter: TimeInterval,
        warn: @escaping @Sendable (String) -> Void
    ) {
        self.label = label
        self.port = port
        self.retryAfter = retryAfter
        self.warn = warn
    }

    /// 実際に開いたポート。0 を頼んだときに、OS が選んだ番号を知るために使う。
    var boundPort: Int? { bound.withLock { $0 } }

    /// 受けた移り変わりの跡。読むだけ。
    var trace: EventTrace { events.withLock { $0 } }

    /// 移り変わりを状態に写し、初めてのものなら知らせる。
    func apply<Value>(_ event: PortListener.Event, to queue: ExternalQueue<Value>) {
        events.withLock {
            $0.count += 1
            $0.last = "\(event)"
        }
        switch event {
        case .ready(let opened):
            bound.withLock { $0 = opened }
            queue.setState(.running)
            told.withLock { $0.removeAll() }
        case .portInUse:
            queue.setState(.unavailable)
            tellOnce(
                "portInUse",
                "\(label) cannot listen on port \(port) because another app is using it. It starts "
                    + "receiving when the port is freed")
        case .denied:
            queue.setState(.denied)
            tellOnce(
                "denied",
                "\(label) on port \(port) is blocked by macOS (Local Network). Allow it in System "
                    + "Settings > Privacy & Security > Local Network, then start the sketch again")
        case .failed(let reason):
            queue.setState(queue.state == .running ? .disconnected : .unavailable)
            tellOnce(
                "failed",
                "\(label) cannot listen on port \(port) (\(reason)). It tries again every "
                    + "\(Int(retryAfter.rounded(.up))) second(s)")
        }
    }

    /// 空の datagram で送り元の流れが閉じたことを、診断に 1 行出す (#2363)。同じ送り元に 2 度言わないのは、
    /// 呼ぶ側 (``DatagramListener``) が覚えている。
    ///
    /// 何が落ちたかは分からない (空の直後に同じ送り元から届いたものを、Network.framework は黙って捨てうる)
    /// ので、「落ちたかもしれない」と言う。名乗る受け口の名は、作る口が付ける名 (`udp :6000`・`osc :9000`) と同じ綴り。
    func tellEmptyClosed(from sender: String) {
        warn(
            "\(label.lowercased()) :\(boundPort ?? port): an empty datagram from \(sender) closed "
                + "its flow, so datagrams that arrived from the same sender right after it (within "
                + "about 1 ms) may have been dropped. Said once per sender")
    }

    /// 理由 `key` ごとに 1 度だけ知らせる。文面 `message` は、知らせるときだけ組み立てる。
    func tellOnce(_ key: String, _ message: @autoclosure () -> String) {
        let first = told.withLock { $0.insert(key).inserted }
        if first { warn(message()) }
    }
}

/// UDP のポートで受ける出どころ。届いた datagram をその場で読み、メッセージにしてキューへ入れる。
///
/// 読み方 (`decode`) だけを差し替える — OSC はパケットを読み、文字列は 1 datagram を 1 つの
/// 文字列にする。読めなかった数は列に数える。**ちょうど ``Datagram/sizeLimit`` バイトの datagram は、
/// ループバックで切れた疑いがあるので読まずに捨てて、読めなかった数に入れる。** ポートが使用中・拒まれた・
/// 失敗したときは ``ListenerStatus`` が状態に写し、それぞれ 1 度だけ知らせる。
nonisolated final class DatagramSource<Message: Sendable>: MessageSource, EventTracing,
    @unchecked Sendable
{
    // `@unchecked Sendable`: 可変の状態は ``listener`` だけで、main actor (start / stop) でだけ
    // 触る。受け口の手続きが触るのは ``status`` (錠を持つ) と列 (それ自身が錠を持つ) だけ。

    /// 1 つの datagram を読んだ結果。`unreadable` は読めずに捨てた数。
    typealias Decode = @Sendable ([UInt8]) -> (messages: [Message], unreadable: Int)

    let port: Int
    let host: String?
    let retryAfter: TimeInterval
    let idleAfter: TimeInterval
    /// 送り元の黙りを測る時計 (``DatagramListener`` へそのまま渡す)。
    private let now: @Sendable () -> TimeInterval
    /// 受け口を作る手続き (``DatagramListener`` へそのまま渡す)。`nil` なら本物のポートを開く。
    private let acceptor: DatagramListener.Acceptor?
    private let decode: Decode
    private let status: ListenerStatus
    private var listener: DatagramListener?

    /// 失敗したとき、何秒後に開き直すか (既定)。
    static var defaultRetry: TimeInterval { 1 }

    init(
        label: String, port: Int, host: String? = nil, retryAfter: TimeInterval = defaultRetry,
        idleAfter: TimeInterval = DatagramListener.defaultIdleAfter,
        now: @escaping @Sendable () -> TimeInterval = DatagramListener.systemClock,
        acceptor: DatagramListener.Acceptor? = nil,
        decode: @escaping Decode, warn: @escaping @Sendable (String) -> Void
    ) {
        self.port = port
        self.host = host
        self.retryAfter = retryAfter
        self.idleAfter = idleAfter
        self.now = now
        self.acceptor = acceptor
        self.decode = decode
        status = ListenerStatus(label: label, port: port, retryAfter: retryAfter, warn: warn)
    }

    /// 実際に開いたポート。0 を頼んだときに、OS が選んだ番号を知るために使う。
    var boundPort: Int? { status.boundPort }

    /// 受け口の移り変わりの跡 (``EventTracing``)。
    var trace: EventTrace { status.trace }

    /// 受け口がいま持っている送り元の数 (検査が上限を確かめるため)。
    var connectionCount: Int { listener?.connectionCount ?? 0 }

    /// 受け口の送り元の出入りの数 (検査が「黙っていない送り元は閉じない」を確かめるため)。
    var tally: SenderTally { listener?.tally ?? SenderTally() }

    func start(into queue: ExternalQueue<Message>) {
        queue.setState(.unavailable)
        let listener = DatagramListener(
            port: port, host: host, retryAfter: retryAfter, idleAfter: idleAfter, now: now,
            received: { [decode] bytes, hostTime in
                // ループバックで切れた先頭だけを読むと、黙って別の文字列や、束の頭のメッセージだけを
                // 渡すことになる。切れたものはちょうど上限の長さで届く (別の機械からは全長で届く)
                guard Datagram.isReceivable(bytes.count) else {
                    queue.discardUnreadable()
                    return
                }
                let decoded = decode(bytes)
                for message in decoded.messages { queue.send(message, hostTime: hostTime) }
                queue.discardUnreadable(decoded.unreadable)
            },
            closedByEmpty: { [status] sender in
                status.tellEmptyClosed(from: sender)
            },
            changed: { [status] event in
                status.apply(event, to: queue)
            },
            acceptor: acceptor)
        self.listener = listener
        listener.start()
    }

    func pump(into queue: ExternalQueue<Message>) {}

    func stop() {
        listener?.stop()
        listener = nil
    }
}
