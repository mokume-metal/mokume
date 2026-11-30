// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin

/// 送る MIDI クロックの時刻を決める時計。**機材にも OS の時計にも触れない**純粋な値型で、検査が偽の時刻を
/// 渡して時刻の並びを確かめる。
///
/// クロックはフレームごとに送らない — 60 fps のフレームに揃えると、120 BPM (毎秒 48 個) のクロックの間隔が
/// 16.7 ms と 33.3 ms に割れて揺れる。代わりに、フレームのたびに「いまから先読みの幅 (``lookahead``) までの
/// クロック」の時刻 (host time) を等間隔に決めて、CoreMIDI に時刻付きで予約する。フレームが揺れても、
/// 予約したクロックの間隔は揺れない。
///
/// 時刻は区間ごとに `起点 + i × 間隔` で決める (足し算を重ねず、誤差を溜めない)。テンポを変えたら、届いた
/// 最後のクロックの次から新しい区間を始める。
///
/// **フレームが先読みの幅を越えて止まったら、抜けた分を詰めて送らない。** いまから新しい区間を始める。詰めて
/// 送ると受ける側がテンポの急な変化として読むので、間隔が揃ったまま 1 度だけ途切れるほうを取る。
nonisolated struct MIDIClockSender: Equatable {
    /// 予約しておく先の幅 (秒)。フレームがこれより長く止まると、クロックが途切れる。
    static let lookahead = 0.5

    /// host time の 1 秒あたりの刻みの数。
    let ticksPerSecond: Double
    /// テンポ (1 分あたりの拍)。
    private(set) var bpm: Double
    /// 送っているか。
    private(set) var isRunning = false
    /// 送り始めてから予約したクロックの数。区間をまたいで数える。
    private(set) var total = 0

    /// いまの区間の 0 番目のクロックの時刻。
    private var anchor: UInt64 = 0
    /// いまの区間で予約したクロックの数。
    private var scheduled = 0

    init(bpm: Double, ticksPerSecond: Double) {
        self.bpm = bpm
        self.ticksPerSecond = ticksPerSecond
    }

    /// クロックの間隔 (host time の刻み)。24 クロックで 1 拍。
    var interval: Double { ticksPerSecond * 60 / bpm / Double(MIDIClock.clocksPerBeat) }

    /// `now` から送り始める。最初のクロックは `now` に置く (先に送る Start の直後に届く)。
    mutating func start(at now: UInt64) {
        isRunning = true
        total = 0
        begin(at: now)
    }

    /// 送るのをやめる。予約済みのクロックの取り消しは、呼ぶ側が CoreMIDI に頼む。
    mutating func stop() {
        isRunning = false
    }

    /// 止めた後 (機材が抜かれた・外された) に、`now` から数えた位置を保ったまま送り直す。
    mutating func resume(at now: UInt64) {
        isRunning = true
        begin(at: now)
    }

    /// `now` から先読みの幅までの、まだ予約していないクロックの時刻。送っていなければ空。
    mutating func schedule(now: UInt64) -> [UInt64] {
        guard isRunning else { return [] }
        // 予約した分が尽きて、次のクロックの時刻が過ぎている (フレームが先読みの幅を越えて止まった)
        if time(scheduled) < now { begin(at: now) }
        let horizon = now + UInt64(Self.lookahead * ticksPerSecond)
        var times: [UInt64] = []
        while time(scheduled) <= horizon {
            times.append(time(scheduled))
            scheduled += 1
        }
        total += times.count
        return times
    }

    /// テンポを変える。送っている間なら、`now` の後に予約していたクロックは取り消されたものとして、届いた最後の
    /// クロックの次から新しい間隔で組み直す。**取り消すべき予約があれば `true`** (呼ぶ側が CoreMIDI に取り消しを頼む)。
    mutating func setTempo(_ bpm: Double, now: UInt64) -> Bool {
        guard isRunning else {
            self.bpm = bpm
            return false
        }
        let delivered = (0..<scheduled).prefix { time($0) <= now }.count
        let cancelled = scheduled - delivered
        let next = delivered > 0 ? time(delivered - 1) : nil
        total -= cancelled
        self.bpm = bpm
        if let next {
            begin(at: next + UInt64(interval.rounded()))
        } else {
            // まだ 1 つも届いていない。最初のクロックの時刻はそのまま
            scheduled = 0
        }
        return cancelled > 0
    }

    private mutating func begin(at time: UInt64) {
        anchor = time
        scheduled = 0
    }

    private func time(_ index: Int) -> UInt64 {
        anchor + UInt64((Double(index) * interval).rounded())
    }

    /// 実機の host time の 1 秒あたりの刻みの数。
    static let hostTicksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1_000_000_000 * Double(info.denom) / Double(info.numer)
    }()
}
