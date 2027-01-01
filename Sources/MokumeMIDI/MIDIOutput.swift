// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import MokumeCore
import MokumeDiagnostics

/// MIDI デバイス 1 台への出力。``Sketch/createMIDIOutput(_:)`` が作り、実行中のスケッチへ追加する。
///
/// ノートやコントロールチェンジを ``send(_:)`` で送り、``startClock(bpm:)`` で MIDI クロックを送る。DAW やシンセを
/// mokume から鳴らしたり、DAW のテンポを mokume に追従させたりするのに使う。
///
/// <!-- example: 文脈 var out: MIDIOutput? -->
/// ```swift
/// // 真ん中の C を鳴らす (mousePressed() の中などで)
/// out?.send(.noteOn(channel: 1, note: 60, velocity: 100))
/// ```
///
/// ## 切断されたことが読める
///
/// | 状態 | いつ |
/// | --- | --- |
/// | ``SourceState/running`` | 接続されていて、送れる |
/// | ``SourceState/disconnected`` | 切断された。送ったものは捨てる。再接続すれば戻る |
/// | ``SourceState/unavailable`` | そのデバイスが一度も接続されていない・実行中でないスケッチから作った |
/// | ``SourceState/stopped`` | スケッチから外した (``SketchPart/detach(_:)-(Inlet)``)。追加し直せば戻る |
///
/// 送れなかったことは ``state`` に出るほか、切断されている間に送ったときに 1 度だけ診断に出す。`observe` の応答の
/// `inputs` には載らない (送る側で、外から届くものを受けないため)。
///
/// ## 止めたときに音とクロックを残さない
///
/// スケッチが終わるとき・外したときに、押したままのノートのノートオフと、送っているクロックの停止
/// (``MIDIMessage/stop``) を送る。DAW の音が鳴りっぱなしにならず、再生も止まる。追加し直せば、クロックは
/// 再開 (``MIDIMessage/continue``) を送って続ける。
///
/// ## 記録と再生
///
/// 記録の再生 (`mokume replay`) では CoreMIDI に触れず、送っても何も出ない (1 度だけ警告する)。``state`` は、変わったフレームの分だけ載り、再生では
/// 同じフレームに同じ値を返す。そのため、**記録か再生をしている実行では、これらが変わるのはフレームの頭だけ**になる
/// (デバイスや相手の側で起きた変化が見えるのは、最大 1 フレーム遅れる)。``SketchPart/noLoop()`` で止めている間は、次に描く
/// フレームまで変わらない。
///
/// 許可は要らない。
public final class MIDIOutput: Inlet, @MainActor StatefulInlet {
    let id: String
    private let hub: MIDIHub
    private let now: () -> UInt64
    private let warn: (String) -> Void
    private var clock: MIDIClockSender

    /// 押したままのノート (`(チャンネル - 1) × 128 + ノート`)。
    private var held: Set<Int> = []
    /// 追加されている (``open()`` の後で、``close()`` の前)。
    private var isOpen = false
    /// 外したときにクロックを送っていた。追加し直したら続ける。
    private var clockSuspended = false
    /// 送れずに捨てたと言った。送れたら戻す。
    private var toldDropped = false
    /// 範囲外のメッセージを送らなかったと言った。
    private var toldInvalid = false
    private var lastState: SourceState = .unavailable
    /// 記録を流している実行で作った (送らない)。
    private let replaying: Bool
    /// 記録か再生をしている実行で、スケッチへ見せる状態。
    package let recordedState: RecordedSourceState?

    /// - Parameter replaying: 記録を流している実行で作ったか。送っても何も出ないことを、その理由で言う。
    init(
        id: String, hub: MIDIHub, replaying: Bool = false, now: @escaping () -> UInt64 = mach_absolute_time,
        ticksPerSecond: Double = MIDIClockSender.hostTicksPerSecond,
        warn: @escaping (String) -> Void = Diagnostics.warn
    ) {
        self.id = id
        self.hub = hub
        self.replaying = replaying
        recordedState = RecordedSourceState(name: "midi output: \(id)")
        self.now = now
        self.warn = warn
        clock = MIDIClockSender(bpm: 120, ticksPerSecond: ticksPerSecond)
    }

    /// 出力先の状態。
    ///
    /// 実行の記録に載る。記録か再生をしている実行では、変わるのはフレームの頭だけになる (型の説明の「記録と再生」)。
    public var state: SourceState { recordedState?.status(live: liveStatus).state ?? currentState }

    package var liveStatus: SourceStatus { SourceStatus(state: currentState) }

    /// 出力先の、いまの状態。出力自身は、送るかをこちらで決める。
    private var currentState: SourceState {
        guard isOpen else { return lastState }
        if replaying { return .running }
        if hub.destination(for: id) != nil { return .running }
        return hub.outputSlots.known.contains(id) ? .disconnected : .unavailable
    }

    /// メッセージを 1 つ、すぐに送る。
    ///
    /// <!-- example: 文脈 let out: MIDIOutput -->
    /// <!-- example: 文脈 init() { out = Self.createMIDIOutput(Self.midiOutputs()[0]) } -->
    /// ```swift
    /// out.send(.noteOn(channel: 1, note: 60, velocity: 100))      // 真ん中の C を押す
    /// out.send(.noteOff(channel: 1, note: 60, velocity: 0))       // 離す
    /// out.send(.controlChange(channel: 1, controller: 1, value: 64))
    /// ```
    ///
    /// **投げない。** 範囲に収まらないメッセージ (チャンネルが 1〜16 の外・値が 0〜127 の外) は送らず、1 度だけ警告する。
    /// 切断されている間・スケッチに追加されていない間に送ったものは捨て、1 度だけ診断に出す (送れたら、また出せるように戻る)。
    ///
    /// クロックは ``startClock(bpm:)`` に任せる。``MIDIMessage/clock`` もここから送れるが、フレームの間隔で送ることに
    /// なり、テンポが揺れる。
    public func send(_ message: MIDIMessage) {
        guard let word = MIDIUMP.encode(message) else {
            if !toldInvalid {
                toldInvalid = true
                warn("midi: \(id) did not send \(message): the channel must be 1...16 and the values 0...127")
            }
            return
        }
        guard deliver([MIDIScheduledWord(word: word, time: 0)]) else { return }
        remember(message)
    }

    /// テンポ (1 分あたりの拍)。``startClock(bpm:)`` が設定し、送っている間に変えると、まだ送っていないクロックから
    /// 新しい間隔になる。0 以下や数でない値は受け付けず、1 度だけ警告して前のままにする。
    public var bpm: Float {
        get { Float(clock.bpm) }
        set {
            guard newValue.isFinite, newValue > 0 else {
                warn("midi: \(id) kept the tempo at \(bpm) bpm: \(newValue) is not a positive tempo")
                return
            }
            if clock.setTempo(Double(newValue), now: now()) { hub.flush(id) }
            scheduleClock()
        }
    }

    /// MIDI クロックを送り始める。開始 (``MIDIMessage/start``) を送り、続けて **1 拍に 24 個** のクロックを
    /// `bpm` のテンポで送る。DAW の「外部の MIDI クロックに同期」を入れると、DAW がこのテンポで再生する。
    ///
    /// <!-- example: 文脈 let out: MIDIOutput -->
    /// <!-- example: 文脈 init() { out = Self.createMIDIOutput(Self.midiOutputs()[0]) } -->
    /// ```swift
    /// out.startClock(bpm: 120)
    /// ```
    ///
    /// **クロックの間隔はフレームの間隔に縛られない。** フレームごとに少し先 (0.5 秒) までのクロックを時刻付きで予約するので、
    /// フレームが揺れても間隔は揺れない。代償として、フレームが 0.5 秒より長く止まると、クロックもそこで途切れる
    /// (抜けた分を詰めて送らず、続きから等間隔で送る)。
    ///
    /// 送っている間に呼ぶと、開始を送り直して位置を 0 に戻す。テンポだけを変えるなら ``bpm`` に代入する。
    public func startClock(bpm: Float) {
        guard bpm.isFinite, bpm > 0 else {
            warn("midi: \(id) did not start the clock: \(bpm) is not a positive tempo")
            return
        }
        if clock.isRunning {
            clock.stop()
            hub.flush(id)
        }
        _ = clock.setTempo(Double(bpm), now: now())
        guard deliver([Self.immediately(.start)]) else { return }
        clock.start(at: now())
        scheduleClock()
    }

    /// MIDI クロックを止める。予約していたクロックを取り消し、停止 (``MIDIMessage/stop``) を送る。送っていなければ何もしない。
    public func stopClock() {
        clockSuspended = false
        guard clock.isRunning else { return }
        clock.stop()
        hub.flush(id)
        _ = deliver([Self.immediately(.stop)])
    }

    // MARK: - Inlet

    public func open() throws {
        isOpen = true
        lastState = currentState
        if clockSuspended, hub.destination(for: id) != nil {
            clockSuspended = false
            if deliver([Self.immediately(.continue)]) {
                clock.resume(at: now())
                scheduleClock()
            }
        }
    }

    public func supply() {
        let current = currentState
        defer { lastState = current }
        guard current == .running else { return }
        if lastState != .running {
            // 再接続した。押していたノートは、抜けている間に機材の側で離れている
            held = []
            toldDropped = false
            if clock.isRunning { clock.resume(at: now()) }
        }
        scheduleClock()
    }

    public func close() {
        guard isOpen else { return }
        let releases = held.sorted().map { key in
            Self.immediately(.noteOff(channel: key / 128 + 1, note: key % 128, velocity: 0))
        }
        held = []
        _ = hub.send(releases, to: id)
        if clock.isRunning {
            clock.stop()
            clockSuspended = true
            hub.flush(id)
            _ = hub.send([Self.immediately(.stop)], to: id)
        }
        isOpen = false
        lastState = .stopped
        recordedState?.closed()
    }

    // MARK: -

    /// 送る。追加されていない・切断されているなら捨てて、1 度だけ言う。
    private func deliver(_ events: [MIDIScheduledWord]) -> Bool {
        guard isOpen, !replaying, hub.send(events, to: id) else {
            if !toldDropped {
                toldDropped = true
                let reason =
                    !isOpen
                    ? "it is not added to a running sketch"
                    : replaying ? "the sketch is replaying a record (mokume replay)" : "the device is not connected"
                warn("midi: \(id) dropped what was sent while it is \(currentState): \(reason)")
            }
            return false
        }
        toldDropped = false
        return true
    }

    private func scheduleClock() {
        guard isOpen, hub.destination(for: id) != nil else { return }
        let word = Self.immediately(.clock).word
        _ = hub.send(clock.schedule(now: now()).map { MIDIScheduledWord(word: word, time: $0) }, to: id)
    }

    private func remember(_ message: MIDIMessage) {
        switch message.releasingZeroVelocity {
        case .noteOn(let channel, let note, _): held.insert((channel - 1) * 128 + note)
        case .noteOff(let channel, let note, _): held.remove((channel - 1) * 128 + note)
        default: break
        }
    }

    /// 範囲に収まったメッセージを、すぐに送る語にする (呼ぶ側が収まるものだけを渡す)。
    private static func immediately(_ message: MIDIMessage) -> MIDIScheduledWord {
        MIDIScheduledWord(word: MIDIUMP.encode(message) ?? 0, time: 0)
    }

    /// 送り始めてから予約したクロックの数 (検査が、受けた側の拍と突き合わせる)。
    var clocksScheduled: Int { clock.total }
}
