// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Synchronization

/// 外から届く値の、最新の 1 つを預かる入れ物。
///
/// 外から届くものを受ける `Inlet` の、共通の土台である ([ADR-0042] 決定 4)。受け渡しは
/// 3 層で、この型はその真ん中を持つ。
///
/// 1. **OS のコールバック層** — 任意のスレッドで ``send(_:hostTime:)`` と
///    ``setState(_:)`` を呼ぶ
/// 2. **入れ物** — この型。最新の 1 つだけを持ち、新しいものが古いものを上書きする
///    ([ADR-0028] 決定 2 の「最新の 1 つ」)。溜まらない
/// 3. **フレーム** — `Inlet` の ``Inlet/supply()`` が ``take()`` で取り出す。
///    取り出したフレームが ``Arrival`` に記録される
///
/// **差し替えはここで行う** ([ADR-0028] 決定 6)。実機・記録の再生・合成した値の
/// どれも、同じ ``send(_:hostTime:)`` へ入れる。`Inlet` から先は、出どころを知らない。
///
/// ```swift
/// final class Thermometer: Inlet {
///     let input = ExternalInput<Double>(name: "thermometer", state: .running)
///     private(set) var celsius = 0.0
///     func supply() {
///         if let value = input.take() { celsius = value }
///     }
///     func close() { input.discardWaiting() }
///     var report: SourceReport? { input.report }
/// }
/// ```
///
/// **``Inlet/close()`` で ``discardWaiting()`` を呼ぶ。** 取り外した `Inlet` は `attach(_:)` で追加し直されうる
/// (``Inlet/open()``)。外す前に届いて読まれなかった値が残っていると、追加し直した最初のフレームの
/// ``take()`` が古い値を出す。
///
/// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
/// [ADR-0042]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0042-camera-and-audio-standard.md
public nonisolated final class ExternalInput<Value: Sendable>: Sendable {
    /// 何の `Inlet` か。観測の応答に出る名前。
    public let name: String

    private let latest = Mutex<(value: Value, hostTime: UInt64)?>(nil)
    private let current: Mutex<SourceState>
    private let arrival = Mutex<Arrival?>(nil)

    /// - Parameters:
    ///   - name: 観測の応答に出る名前。
    ///   - state: 始まりの状態。
    public init(name: String, state: SourceState) {
        self.name = name
        current = Mutex(state)
    }

    // MARK: - OS のコールバック層から (どのスレッドからでも)

    /// 届いた値を入れる。前に入っていて、まだ取り出されていないものは捨てる。
    ///
    /// - Parameters:
    ///   - value: 届いた値。
    ///   - hostTime: 届いた瞬間の host time。省けば呼んだ瞬間。
    public func send(_ value: Value, hostTime: UInt64 = mach_absolute_time()) {
        latest.withLock { $0 = (value, hostTime) }
    }

    /// 出どころの状態を変える。
    public func setState(_ state: SourceState) {
        current.withLock { $0 = state }
    }

    /// 出どころの状態。
    public var state: SourceState { current.withLock { $0 } }

    // MARK: - フレームから (main actor)

    /// 前に取り出した後に届いた値を取り出す。新しいものが無ければ `nil`。
    ///
    /// 取り出したフレームを ``lastArrival`` に記録する。``Inlet/supply()`` の中で呼ぶ —
    /// スケッチの外で呼ぶと、フレームは 0 として記録される。
    ///
    /// **`Codable` な値は、実行の記録 (`mokume run --record`) に載り、記録の再生 (`mokume replay`) では同じフレームの
    /// 同じ取り出しが記録の値を返す。** 決まりは ``ExternalQueue/take()`` と同じ。
    @MainActor
    public func take() -> Value? {
        var taken = latest.withLock { slot in defer { slot = nil }; return slot }
        let run = activeRun(for: .frame)
        let frame = run?.frameCount ?? 0
        let time = run?.authorTime ?? 0
        if let taker = run?.externalTaker {
            // 記録している実行は値を控え、流している実行は記録の値に差し替える (届いていた値は捨てる)
            let live = taken.map { [$0.value] } ?? []
            if let replayed = taker.takeExternal(live, from: self, named: name, frame: frame, time: time) {
                taken = replayed.last.map { (value: $0, hostTime: mach_absolute_time()) }
            }
        } else if run == nil, taken != nil {
            ReplayNotice.takenOutsideRun(name)
        }
        guard let taken else { return nil }
        arrival.withLock { $0 = Arrival(frame: frame, time: time, hostTime: taken.hostTime) }
        return taken.value
    }

    /// 最後に取り出した値が、どのフレームに割り当てられたか。まだなら `nil`。
    public var lastArrival: Arrival? { arrival.withLock { $0 } }

    /// まだ取り出されていない値を、読まずに捨てる。
    ///
    /// `Inlet` が ``Inlet/close()`` で呼ぶ。取り外した `Inlet` は追加し直されうる (``Inlet/open()``) ので、外す前に届いて
    /// 読まれなかった値を残すと、追加し直した最初の ``take()`` が古い値を出す。``lastArrival`` は変えない。
    /// 出どころ (OS のコールバックなど) が止まった後に呼ぶ — 先に捨てると、止まる間際に届いたものが残る。
    public func discardWaiting() {
        latest.withLock { $0 = nil }
    }

    /// 観測の応答に載せる報告。``Inlet/report`` から返す。
    public var report: SourceReport {
        SourceReport(name: name, state: state, lastArrival: lastArrival)
    }
}
