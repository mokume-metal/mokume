// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCore
@testable import MokumeMIDI

@Suite("UMP の書き出し (送る側)")
struct MIDIUMPEncodeTests {
    @Test("真ん中の C のノートオンは 0x2090_3C64。チャンネル 16 は下位の 4 ビットが F")
    func channelVoiceWords() {
        #expect(MIDIUMP.encode(.noteOn(channel: 1, note: 60, velocity: 100)) == 0x2090_3C64)
        #expect(MIDIUMP.encode(.noteOff(channel: 16, note: 127, velocity: 0)) == 0x208F_7F00)
        #expect(MIDIUMP.encode(.controlChange(channel: 2, controller: 1, value: 127)) == 0x20B1_017F)
    }

    @Test("範囲に収まらないメッセージは書かない")
    func invalidIsNotEncoded() {
        #expect(MIDIUMP.encode(.noteOn(channel: 17, note: 60, velocity: 100)) == nil)
        #expect(MIDIUMP.encode(.noteOn(channel: 0, note: 60, velocity: 100)) == nil)
        #expect(MIDIUMP.encode(.controlChange(channel: 1, controller: 128, value: 0)) == nil)
        #expect(MIDIUMP.encode(.songPosition(sixteenths: 16384)) == nil)
    }

    @Test("書いた語を読むと同じメッセージに戻る (境界の値と、拍に関わる 5 種すべて)")
    func roundTrip() {
        let messages: [MIDIMessage] = [
            .noteOn(channel: 1, note: 0, velocity: 1), .noteOn(channel: 16, note: 127, velocity: 127),
            .noteOff(channel: 9, note: 64, velocity: 0), .controlChange(channel: 16, controller: 0, value: 127),
            .clock, .start, .stop, .continue, .songPosition(sixteenths: 0), .songPosition(sixteenths: 16383),
            .songPosition(sixteenths: 200),
        ]
        let words = messages.compactMap(MIDIUMP.encode)
        #expect(words.count == messages.count)
        #expect(MIDIUMP.decode(words) == MIDIUMP.Decoded(messages: messages, unreadable: 0))
    }
}

@Suite("送るクロックの時刻 (偽の時刻)")
struct MIDIClockSenderTests {
    /// 1 秒を 1,000,000 刻みとする偽の host time。
    private static let second = 1_000_000.0

    @Test("120 BPM で 0.5 秒先まで: 1 拍 (24 個) が 0.5 秒に収まり、間隔はどれも 1/48 秒")
    func evenIntervals() {
        var clock = MIDIClockSender(bpm: 120, ticksPerSecond: Self.second)
        clock.start(at: 1_000)
        let times = clock.schedule(now: 1_000)
        // 0 番目から 0.5 秒ちょうどまで: 0, 1/48, ..., 24/48 秒の 25 個
        #expect(times.count == 25)
        #expect(times.first == 1_000)
        let gaps = zip(times.dropFirst(), times).map { Int($0) - Int($1) }
        #expect(gaps.allSatisfy { abs($0 - 20_833) <= 1 }, "\(gaps)")
        // 次のフレームでは、予約済みの分を除いて先へ延びる
        let more = clock.schedule(now: 1_000 + 33_333)
        let joint = Int(more.first ?? 0) - Int(times.last ?? 0)
        #expect(abs(joint - 20_833) <= 1, "予約の継ぎ目も同じ間隔 (\(joint))")
        #expect(clock.total == times.count + more.count)
    }

    @Test("フレームが揺れても、予約した時刻は等間隔のまま")
    func jitteryFramesKeepEvenClocks() {
        var clock = MIDIClockSender(bpm: 120, ticksPerSecond: Self.second)
        clock.start(at: 0)
        var all: [UInt64] = []
        var now: UInt64 = 0
        for step in [16_667, 40_000, 5_000, 33_333, 100_000, 16_667] {
            all += clock.schedule(now: now)
            now += UInt64(step)
        }
        let gaps = zip(all.dropFirst(), all).map { Int($0) - Int($1) }
        #expect(gaps.allSatisfy { abs($0 - 20_833) <= 1 }, "\(gaps)")
    }

    @Test("テンポを半分にすると、届いた最後のクロックの次から間隔が 2 倍。取り消すべき予約があると言う")
    func tempoChangeRetimesFromTheLastDelivered() {
        var clock = MIDIClockSender(bpm: 120, ticksPerSecond: Self.second)
        clock.start(at: 0)
        let first = clock.schedule(now: 0)
        // 0.1 秒の時点で届いているのは 0〜4 番目 (0, 20833, ..., 83333)
        #expect(clock.setTempo(60, now: 100_000) == true)
        #expect(clock.total == 5)
        let next = clock.schedule(now: 100_000)
        #expect(next.first == first[4] + 41_667)
        let gaps = zip(next.dropFirst(), next).map { Int($0) - Int($1) }
        #expect(gaps.allSatisfy { abs($0 - 41_667) <= 1 }, "\(gaps)")
    }

    @Test("止めている間はテンポを変えても予約を取り消さず、何も予約しない")
    func stoppedSchedulesNothing() {
        var clock = MIDIClockSender(bpm: 120, ticksPerSecond: Self.second)
        #expect(clock.schedule(now: 0).isEmpty)
        #expect(clock.setTempo(90, now: 0) == false)
        clock.start(at: 0)
        _ = clock.schedule(now: 0)
        clock.stop()
        #expect(clock.schedule(now: 100_000).isEmpty)
    }

    @Test("フレームが先読みを越えて止まったら、抜けた分を詰めずに、いまから等間隔で続ける")
    func stallDoesNotBurst() {
        var clock = MIDIClockSender(bpm: 120, ticksPerSecond: Self.second)
        clock.start(at: 0)
        _ = clock.schedule(now: 0)
        let after = clock.schedule(now: 2_000_000)
        #expect(after.first == 2_000_000, "過ぎた時刻のクロックは送らない")
        #expect(after.count == 25)
    }
}

/// 出力を、偽の CoreMIDI と偽の時刻で回す。本物の機材は要らない。
@Suite("MIDI の出力 (偽の CoreMIDI)", .serialized)
struct MIDIOutputTests {
    private static let second = 1_000_000.0

    private final class Clock {
        var now: UInt64 = 0
    }

    private func make(
        destinations: [MIDISourceInfo] = [.init(uniqueID: 7, name: "IAC Bus 1", endpoint: 70)]
    ) throws -> (FakeMIDIBackend, MIDIHub, MIDIOutput, Clock, Box) {
        let backend = FakeMIDIBackend()
        backend.currentDestinations = destinations
        let hub = MIDIHub(backend: backend)
        hub.start()
        let clock = Clock()
        let warnings = Box()
        let output = MIDIOutput(
            id: "IAC Bus 1 #1", hub: hub, now: { clock.now }, ticksPerSecond: Self.second,
            warn: { warnings.lines.append($0) })
        try output.open()
        return (backend, hub, output, clock, warnings)
    }

    final class Box {
        var lines: [String] = []
    }

    @Test("出力の一覧は入力と別に、同じ識別子の規則で並ぶ")
    func listsDestinations() {
        let backend = FakeMIDIBackend()
        backend.current = [.init(uniqueID: 1, name: "IAC Bus 1", endpoint: 1)]
        backend.currentDestinations = [
            .init(uniqueID: 7, name: "IAC Bus 1", endpoint: 70), .init(uniqueID: 8, name: "Synth", endpoint: 80),
        ]
        let hub = MIDIHub(backend: backend)
        hub.start()
        #expect(hub.devices.map(\.id) == ["IAC Bus 1 #1"])
        #expect(hub.outputDevices.map(\.id) == ["IAC Bus 1 #1", "Synth #1"])
        backend.currentDestinations.removeLast()
        hub.refresh()
        #expect(hub.outputDevices.map(\.isConnected) == [true, false], "抜いたものも残る")
    }

    @Test("ノートを送ると、その出力へ UMP 1 語がすぐ出る")
    func sendsNote() throws {
        let (backend, _, output, _, _) = try make()
        output.send(.noteOn(channel: 1, note: 60, velocity: 100))
        #expect(backend.sent[7] == [MIDIScheduledWord(word: 0x2090_3C64, time: 0)])
        #expect(output.state == .running)
    }

    @Test("範囲外のメッセージは送らず、1 度だけ警告する")
    func invalidIsNotSent() throws {
        let (backend, _, output, _, warnings) = try make()
        output.send(.noteOn(channel: 17, note: 60, velocity: 100))
        output.send(.controlChange(channel: 1, controller: 1, value: 200))
        #expect(backend.sent[7] == nil)
        #expect(warnings.lines.count == 1, "\(warnings.lines)")
    }

    @Test("startClock は開始を送り、続けて等間隔のクロックを予約する。stopClock は取り消して停止を送る")
    func clockStartAndStop() throws {
        let (backend, _, output, clock, _) = try make()
        clock.now = 5_000
        output.startClock(bpm: 120)
        let sent = backend.sent[7] ?? []
        #expect(sent.first == MIDIScheduledWord(word: 0x10FA_0000, time: 0))
        let clocks = sent.dropFirst()
        #expect(clocks.count == 25)
        #expect(clocks.allSatisfy { $0.word == 0x10F8_0000 })
        #expect(clocks.first?.time == 5_000)
        output.stopClock()
        #expect(backend.flushed[7] == 1)
        #expect(backend.sent[7]?.last == MIDIScheduledWord(word: 0x10FC_0000, time: 0))
        // 止めた後のフレームでは何も予約しない
        let count = backend.sent[7]?.count
        clock.now += 100_000
        output.supply()
        #expect(backend.sent[7]?.count == count)
    }

    @Test("送っている間に bpm を変えると、予約を取り消して新しい間隔で組み直す")
    func tempoChangeFlushes() throws {
        let (backend, _, output, clock, _) = try make()
        output.startClock(bpm: 120)
        clock.now = 100_000
        output.bpm = 60
        #expect(backend.flushed[7] == 1)
        let after = Array((backend.sent[7] ?? []).suffix(2))
        #expect(after.count == 2)
        let gap = Int(after[1].time) - Int(after[0].time)
        #expect(abs(gap - 41_667) <= 1, "\(after)")
        output.bpm = -1
        #expect(output.bpm == 60, "負のテンポは受け付けない")
    }

    @Test("抜くと disconnected になり送ったものは捨てる。挿し直すと running に戻り、クロックが続く")
    func unplugAndReplug() throws {
        let (backend, hub, output, clock, warnings) = try make()
        output.startClock(bpm: 120)
        let destination = backend.currentDestinations
        backend.currentDestinations = []
        hub.refresh()
        output.supply()
        #expect(output.state == .disconnected)
        let count = backend.sent[7]?.count
        output.send(.noteOn(channel: 1, note: 60, velocity: 100))
        output.send(.noteOn(channel: 1, note: 61, velocity: 100))
        #expect(backend.sent[7]?.count == count)
        #expect(warnings.lines.count == 1, "\(warnings.lines)")

        backend.currentDestinations = destination
        hub.refresh()
        clock.now = 3_000_000
        output.supply()
        #expect(output.state == .running)
        let resumed = (backend.sent[7] ?? []).dropFirst(count ?? 0)
        #expect(resumed.first?.time == 3_000_000, "挿し直したいまからクロックを続ける")
    }

    @Test("外すと押していたノートを離し、クロックに停止を送る。足し直すと再開を送って続ける")
    func closeReleasesNotesAndStopsClock() throws {
        let (backend, _, output, clock, _) = try make()
        output.send(.noteOn(channel: 2, note: 64, velocity: 90))
        output.send(.noteOn(channel: 1, note: 60, velocity: 90))
        output.send(.noteOn(channel: 1, note: 60, velocity: 0))  // 速度 0 は離した
        output.startClock(bpm: 120)
        let before = backend.sent[7]?.count ?? 0
        output.close()
        let closing = (backend.sent[7] ?? []).dropFirst(before).map(\.word)
        #expect(closing == [0x2081_4000, 0x10FC_0000])
        #expect(output.state == .stopped)

        clock.now = 2_000_000
        try output.open()
        let reopened = (backend.sent[7] ?? []).dropFirst(before + closing.count)
        #expect(reopened.first?.word == 0x10FB_0000)
        #expect(reopened.dropFirst().first?.time == 2_000_000)
    }

    @Test("送ったクロックと開始を受ける側 (2 本目の数え方) に通すと、拍が送った数 ÷ 24 に一致する")
    func loopbackBeatMatches() throws {
        let (backend, _, output, clock, _) = try make()
        output.startClock(bpm: 120)
        for _ in 0..<90 {
            clock.now += 16_667
            output.supply()
        }
        var received = MIDIClock()
        for message in MIDIUMP.decode((backend.sent[7] ?? []).map(\.word)).messages { received.apply(message) }
        #expect(output.clocksScheduled > 24 * 3)
        #expect(received.beat == output.clocksScheduled / 24)
        #expect(received.count == output.clocksScheduled)
    }

    @Test("一度も繋がっていない出力は unavailable で、送っても何も出ない")
    func neverConnected() throws {
        let (backend, _, output, _, _) = try make(destinations: [])
        #expect(output.state == .unavailable)
        output.send(.noteOn(channel: 1, note: 60, velocity: 100))
        #expect(backend.sent.isEmpty)
    }
}

@MainActor
@Suite("走っている実行の外から作った MIDI の出力")
struct MIDIOutputOutsideRunTests {
    @Test("外から作ると何も送らない出力を返し、呼んだ口の名前で 1 度だけ警告する")
    func outsideRunWarnsByItsOwnName() {
        let log = OutsideRun()
        OutsideRun.$current.withValue(log) {
            let sketch = MIDISketch()
            let device = MIDIDevice(id: "Nowhere #1", name: "Nowhere", isConnected: false)
            for _ in 0..<2 {
                let output = sketch.createMIDIOutput(device)
                #expect(output.state == .unavailable)
            }
            #expect(log.messages.count == 1, "2 度呼んでも 1 行")
            #expect(log.messages.first?.contains("createMIDIOutput(_:)") == true, "\(log.messages)")
        }
    }
}
