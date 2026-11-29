// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import MokumeDiagnostics
import Synchronization

/// 外から届くイベントを、取りこぼさずに溜めるキュー。
///
/// ``ExternalInput`` (最新の 1 つ) と対になる、外から届くものの入れ物である ([ADR-0028] 決定 2 の
/// 「落とさない列」、つまり取りこぼさないキュー)。押された・離された・届いたメッセージのように、**1 つでも取りこぼすと意味が
/// 変わるもの**を入れる。受け渡しの 3 層は ``ExternalInput`` と同じで、この型は真ん中を持つ。
///
/// 1. **OS のコールバック層** — 任意のスレッドで ``send(_:hostTime:)``・``discardUnreadable(_:)``・
///    ``setState(_:)`` を呼ぶ
/// 2. **入れ物** — この型。届いた順に溜める
/// 3. **フレーム** — `Inlet` の ``Inlet/supply()`` が ``take()`` で、前に取り出した後に届いた
///    **全部**を取り出す。取り出したフレームが ``Arrival`` に記録される
///
/// ```swift
/// final class Doorbell: Inlet {
///     let input = ExternalQueue<String>(name: "doorbell", state: .running)
///     private(set) var rings: [String] = []
///     func supply() { rings = input.take() }
///     func close() { input.discardWaiting() }
///     var report: SourceReport? { input.report }
/// }
/// ```
///
/// **``Inlet/close()`` で ``discardWaiting()`` を呼ぶ。** 取り外した `Inlet` は `attach(_:)` で追加し直されうる
/// (``Inlet/open()``)。外す前に届いて読まれなかったものが残っていると、追加し直した最初のフレームの
/// ``take()`` が古いものを出す。
///
/// ## 上限で捨て、捨てたことを報告する
///
/// **上限の無い列は、読まない利用者のところで無限に伸びる。** だから上限 (``capacity``) を持ち、
/// 超えたら**古いものから**捨てる — 新しいものほど、いまの様子を表しているからである。捨てた数と、
/// 届いたが読めずに捨てた数 (``discardUnreadable(_:)``) を数え、**次に読まれたときに**診断へ出す。
/// 通知なしに捨てると、「値が来ない」のが送っていないからなのか捨てられたからなのか区別できない。
/// 捨て続けても行が埋まらないよう、通知は 1 秒に 1 度までにまとめる。
///
/// **差し替えはここで行う** ([ADR-0028] 決定 6)。実機・記録の再生・合成したイベントのどれも、
/// 同じ ``send(_:hostTime:)`` へ入れる。`Inlet` から先は、出どころを知らない。
///
/// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
public nonisolated final class ExternalQueue<Value: Sendable>: Sendable {
    /// 何の `Inlet` か。観測の応答と診断に出る名前。
    public let name: String
    /// 溜めておける数。超えたら古いものから捨てる。
    public let capacity: Int

    private let waiting: Mutex<Waiting<Value>>
    private let current: Mutex<SourceState>
    private let arrival = Mutex<Arrival?>(nil)
    private let told = Mutex(Told())
    private let warn: @Sendable (String) -> Void
    private let now: @Sendable () -> TimeInterval

    /// 知らせの間隔 (秒)。この間に捨てたものは、次の知らせにまとめて出す。
    static var noticeInterval: TimeInterval { 1 }

    /// - Parameters:
    ///   - name: 観測の応答と診断に出る名前。
    ///   - state: 始まりの状態。
    ///   - capacity: 溜めておける数。1 より小さければ 1 にする。
    public convenience init(name: String, state: SourceState, capacity: Int = 4096) {
        self.init(
            name: name, state: state, capacity: capacity, warn: { Diagnostics.warn($0) },
            now: { ProcessInfo.processInfo.systemUptime })
    }

    /// 検査が知らせの行き先と時計を差し替える口。
    init(
        name: String, state: SourceState, capacity: Int,
        warn: @escaping @Sendable (String) -> Void,
        now: @escaping @Sendable () -> TimeInterval
    ) {
        self.name = name
        self.capacity = max(1, capacity)
        waiting = Mutex(Waiting<Value>(capacity: max(1, capacity)))
        current = Mutex(state)
        self.warn = warn
        self.now = now
    }

    // MARK: - OS のコールバック層から (どのスレッドからでも)

    /// 届いたものを列の後ろへ入れる。上限に達していれば、いちばん古いものを捨てて数える。
    ///
    /// - Parameters:
    ///   - value: 届いたもの。
    ///   - hostTime: 届いた瞬間の host time。省けば呼んだ瞬間。
    public func send(_ value: Value, hostTime: UInt64 = mach_absolute_time()) {
        waiting.withLock { $0.append(value, hostTime: hostTime) }
    }

    /// 届いたが読めなかったものを、列に入れずに捨てたと数える。数は次に読まれたときに診断へ出る。
    ///
    /// - Parameter count: 捨てた数。
    public func discardUnreadable(_ count: Int = 1) {
        guard count > 0 else { return }
        waiting.withLock { $0.unreadable += count }
    }

    /// 出どころの状態を変える。
    public func setState(_ state: SourceState) {
        current.withLock { $0 = state }
    }

    /// 出どころの状態。
    public var state: SourceState { current.withLock { $0 } }

    // MARK: - フレームから (main actor)

    /// 前に取り出した後に届いたものを、届いた順に全部取り出す。無ければ空。
    ///
    /// 1 つ以上取り出したら、そのフレームを ``lastArrival`` に記録する。前に読んだ後に捨てた
    /// ものがあれば、ここで診断に出す。``Inlet/supply()`` の中で呼ぶ — スケッチの外で呼ぶと、
    /// フレームは 0 として記録される。
    ///
    /// **`Codable` な値は、実行の記録 (`mokume run --record`) に載る。** 取り出した値が、取り出したフレームの番号と
    /// 時刻つきで記録され、記録の再生 (`mokume replay`) では、同じフレームの同じ取り出しが記録の値を返す。再生中に
    /// ``send(_:hostTime:)`` で届いた値は捨てる。実物のポートやデバイスを開くかは入れ物からは決められないので、
    /// 開く側が ``SketchPart/isReplaying`` を読んで省く。`Codable` でない値は記録に載らず、記録は「再現を保証しない」と
    /// 理由つきで名乗る。記録に載るのは ``Inlet/supply()``・`draw()`・入力のコールバックの中で取り出した値で、
    /// `setup()` の中や `Task` の続きで取り出した値は載らない (記録がそう名乗る)。
    @MainActor
    public func take() -> [Value] {
        let drained = waiting.withLock { $0.drain() }
        let run = activeRun(for: .frame)
        let frame = run?.frameCount ?? 0
        let time = run?.authorTime ?? 0
        var values = drained.values
        var hostTime = drained.lastHostTime
        if let taker = run?.externalTaker {
            // 記録している実行は値を控え、流している実行は記録の値に差し替える (届いていた値は捨てる)
            if let replayed = taker.takeExternal(values, from: self, named: name, frame: frame, time: time) {
                values = replayed
                hostTime = replayed.isEmpty ? nil : mach_absolute_time()
            }
        } else if run == nil, !values.isEmpty {
            ReplayNotice.takenOutsideRun(name)
        }
        if let hostTime {
            arrival.withLock { $0 = Arrival(frame: frame, time: time, hostTime: hostTime) }
        }
        tellDiscards(overflowed: drained.overflowed, unreadable: drained.unreadable)
        return values
    }

    /// 最後に取り出したものが、どのフレームに割り当てられたか。まだなら `nil`。
    public var lastArrival: Arrival? { arrival.withLock { $0 } }

    /// 観測の応答に載せる報告。``Inlet/report`` から返す。
    public var report: SourceReport {
        SourceReport(name: name, state: state, lastArrival: lastArrival)
    }

    /// まだ取り出されていないものを、読まずに捨てる (数えず、診断にも出さない)。
    ///
    /// `Inlet` が ``Inlet/close()`` で呼ぶ。取り外した `Inlet` は追加し直されうる (``Inlet/open()``) ので、外す前に届いて
    /// 読まれなかったものを残すと、追加し直した最初の ``take()`` が古いものを出す。上限で捨てた数・読めずに捨てた数と
    /// ``lastArrival`` は変えない。出どころ (OS のコールバックなど) が止まった後に呼ぶ — 先に捨てると、止まる間際に届いたものが残る。
    public func discardWaiting() {
        waiting.withLock { $0.removeAll() }
    }

    // MARK: - 捨てた数

    /// 上限で捨てた数 (始まってからの累計)。
    var overflowed: Int { waiting.withLock { $0.overflowed } }
    /// 読めずに捨てた数 (始まってからの累計)。
    var unreadable: Int { waiting.withLock { $0.unreadable } }
    /// 検査が読む: 環が手放さずに持っている容量(取り出した後も下がらない)。
    var retainedCapacity: Int { waiting.withLock { $0.retainedCapacity } }

    /// 前に知らせた後に増えた分を、間隔を空けて 1 行で言う。
    private func tellDiscards(overflowed: Int, unreadable: Int) {
        let message: String? = told.withLock { told in
            guard overflowed > told.overflowed || unreadable > told.unreadable else { return nil }
            let moment = now()
            if let last = told.at, moment - last < Self.noticeInterval { return nil }
            var parts: [String] = []
            if overflowed > told.overflowed {
                let count = overflowed - told.overflowed
                parts.append(
                    "\(count) \(count == 1 ? "was" : "were") dropped because \(capacity) "
                        + "\(capacity == 1 ? "was" : "were") already waiting to be read "
                        + "(\(overflowed) in all)")
            }
            if unreadable > told.unreadable {
                let count = unreadable - told.unreadable
                parts.append(
                    "\(count) could not be read and \(count == 1 ? "was" : "were") discarded "
                        + "(\(unreadable) in all)")
            }
            told = Told(overflowed: overflowed, unreadable: unreadable, at: moment)
            return "\(name): " + parts.joined(separator: "; ")
        }
        if let message { warn(message) }
    }
}

/// 溜まっているものと、捨てた数。錠の内側でだけ触る。
private nonisolated struct Waiting<Value: Sendable>: Sendable {
    /// 環。満ちるまでは後ろへ足し、満ちたら ``head`` (いちばん古いもの) を上書きして進める。
    private var ring: [(value: Value, hostTime: UInt64)] = []
    private var head = 0
    private let capacity: Int
    /// 上限で捨てた数 (累計)。
    private(set) var overflowed = 0
    /// 読めずに捨てた数 (累計)。
    var unreadable = 0

    init(capacity: Int) { self.capacity = capacity }

    var retainedCapacity: Int { ring.capacity }

    mutating func append(_ value: Value, hostTime: UInt64) {
        guard ring.count == capacity else {
            ring.append((value, hostTime))
            return
        }
        ring[head] = (value, hostTime)
        head = (head + 1) % capacity
        overflowed += 1
    }

    /// 溜まっているものを捨てる。数えた累計は変えない。**環の容量は手放さない** — 高頻度で届くものが
    /// 毎フレーム、環の置き場を解放して取り直さない。
    mutating func removeAll() {
        ring.removeAll(keepingCapacity: true)
        head = 0
    }

    /// 届いた順に全部を取り出し、空にする。
    ///
    /// 環が折り返していても、古い順の 2 区間を 1 つの配列へ直に写す (中間の配列を挟まない)。
    mutating func drain() -> (
        values: [Value], lastHostTime: UInt64?, overflowed: Int, unreadable: Int
    ) {
        let count = ring.count
        let values = [Value](unsafeUninitializedCapacity: count) { buffer, initialized in
            guard let out = buffer.baseAddress else { return }
            var next = 0
            for index in head..<count {
                (out + next).initialize(to: ring[index].value)
                next += 1
            }
            for index in 0..<head {
                (out + next).initialize(to: ring[index].value)
                next += 1
            }
            initialized = count
        }
        // いちばん新しいもの: 折り返していれば head の 1 つ前、そうでなければ末尾
        let lastHostTime = count == 0 ? nil : ring[head == 0 ? count - 1 : head - 1].hostTime
        removeAll()
        return (values, lastHostTime, overflowed, unreadable)
    }
}

/// 前に知らせたときの累計と時刻。
private nonisolated struct Told: Sendable {
    var overflowed = 0
    var unreadable = 0
    var at: TimeInterval?
}
