// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CoreMIDI
import MokumeTestSupport
import Testing

@testable import MokumeCore
@testable import MokumeMIDI

/// コントロールチェンジの現在値の表 (``MIDIControllers``)。受けるスレッドで 1 件ごとに入れて送るので、確保しない (#4254)。
@Suite("コントロールチェンジの表")
struct MIDIControllersTests {
    @Test("入れた値は、チャンネルを指せばそのチャンネルの、省けばどのチャンネルでも最後に届いたものが読め、範囲の外と未着は nil")
    func valuesAreKeptPerChannelAndLatest() {
        var table = MIDIControllers()
        #expect(table.isEmpty)
        #expect(table == MIDIControllers())
        table.set(channel: 1, controller: 0, value: 0)
        table.set(channel: 16, controller: 127, value: 127)
        table.set(channel: 3, controller: 127, value: 5)
        #expect(!table.isEmpty)
        #expect(table.value(controller: 0, channel: 1) == 0)
        #expect(table.value(controller: 127, channel: 16) == 127)
        #expect(table.value(controller: 127, channel: 3) == 5)
        #expect(table.value(controller: 127, channel: nil) == 5, "どのチャンネルでも、最後に届いたもの")
        #expect(table.value(controller: 0, channel: 2) == nil, "未着")
        #expect(table.value(controller: 1, channel: nil) == nil, "未着")
        #expect(table.value(controller: 128, channel: 1) == nil)
        #expect(table.value(controller: -1, channel: nil) == nil)
        #expect(table.value(controller: 0, channel: 0) == nil)
        #expect(table.value(controller: 0, channel: 17) == nil)
        var other = MIDIControllers()
        other.set(channel: 1, controller: 0, value: 0)
        other.set(channel: 16, controller: 127, value: 127)
        #expect(table != other, "最後に届いた値が違う")
        other.set(channel: 3, controller: 127, value: 5)
        #expect(table == other)
        // 最後に届いた値は同じで、チャンネルごとの表だけが違う
        var first = MIDIControllers()
        first.set(channel: 1, controller: 7, value: 64)
        var second = MIDIControllers()
        second.set(channel: 2, controller: 7, value: 64)
        #expect(first.value(controller: 7, channel: nil) == second.value(controller: 7, channel: nil))
        #expect(first != second, "チャンネルごとの表が違う")
    }

    @Test("CC を 1 件ずつ表へ入れて最新の 1 つへ送っても、受けるスレッドで確保が起きない")
    func settingAndSendingDoesNotAllocate() throws {
        let input = ExternalInput<MIDIControllers>(name: "cc", state: .running)
        var table = MIDIControllers()
        // 1 度目の送りで、入れ物の側が持つものを作り終えておく
        table.set(channel: 1, controller: 1, value: 1)
        input.send(table, hostTime: 0)
        let allocations = try #require(
            ThreadAllocations.count {
                // 範囲の for-in は、最適化しない組み立てでは 1 周ごとに確保するので、while で回す
                var index = 0
                while index < 1000 {
                    table.set(channel: index % 16 + 1, controller: index % 128, value: index % 128)
                    input.send(table, hostTime: UInt64(index))
                    index += 1
                }
            }, "確保を数える口が無い")
        #expect(allocations == 0, "確保 \(allocations) 回")
        // 数える口が確保を数えられること (0 のまま通らないこと) を、同じスレッドの確保で確かめる
        var made: [Int] = []
        let control = try #require(ThreadAllocations.count { made = [Int](repeating: 0, count: 64) })
        #expect(control >= 1 && made.count == 64)
        // 送った表は最後に入れた値を持つ
        #expect(table.value(controller: 999 % 128, channel: 999 % 16 + 1) == 999 % 128)
    }

    @Test("受け口 (MIDIInbox.receive) に CC を 1 件ずつ入れても、受けるスレッドで確保が起きない")
    @MainActor
    func receivingControlChangesDoesNotAllocate() throws {
        // 出来事の列は上限まで埋まると古いものを捨てて入れ替えるので、先に上限を超えるまで入れて、列と表の置き場を
        // 作り終えておく
        let inbox = MIDIInbox(name: "cc", state: .running, capacity: 16)
        var index = 0
        while index < 64 {
            inbox.receive(.controlChange(channel: 1, controller: index % 128, value: 1), hostTime: UInt64(index))
            index += 1
        }
        let allocations = try #require(
            ThreadAllocations.count {
                var index = 0
                while index < 1000 {
                    inbox.receive(
                        .controlChange(channel: index % 16 + 1, controller: index % 128, value: index % 128),
                        hostTime: UInt64(index))
                    index += 1
                }
            }, "確保を数える口が無い")
        #expect(allocations == 0, "確保 \(allocations) 回")
        // 表は受けた CC を持ち、列は上限まで溜めて古いものを捨てている
        let taken = inbox.take()
        #expect(taken.controllers?.value(controller: 999 % 128, channel: 999 % 16 + 1) == 999 % 128)
        #expect(taken.messages.count == 16)
        #expect(inbox.messages.overflowed == 64 + 1000 - 16)
    }
}

/// 押されているノートの集まり (``MIDIHeldNotes``)。
@Suite("押されているノートの集まり")
struct MIDIHeldNotesTests {
    private func listed(_ held: MIDIHeldNotes) -> [[Int]] {
        var seen: [[Int]] = []
        held.forEach { seen.append([$0, $1]) }
        return seen
    }

    @Test("端のチャンネルとノートも別々に持ち、入れた順によらずチャンネル・ノートの小さい順に渡す")
    func keepsEachNoteInOrder() {
        var held = MIDIHeldNotes()
        #expect(listed(held).isEmpty)
        for (channel, note) in [(16, 127), (2, 0), (1, 64), (1, 127), (1, 0), (1, 63), (16, 0), (1, 64)] {
            held.insert(channel: channel, note: note)
        }
        #expect(listed(held) == [[1, 0], [1, 63], [1, 64], [1, 127], [2, 0], [16, 0], [16, 127]])
        held.remove(channel: 1, note: 127)
        held.remove(channel: 16, note: 127)
        held.remove(channel: 5, note: 5)
        #expect(listed(held) == [[1, 0], [1, 63], [1, 64], [2, 0], [16, 0]])
        held.removeAll()
        #expect(listed(held).isEmpty)
    }
}

/// CoreMIDI のパケットから入れ物まで (#4280)。
@Suite("MIDI の受信の口")
struct MIDIReceivingTests {
    /// 1 つのパケットに `words` を入れたリストを作り、そのパケットを `body` へ渡す。
    private func withPacket(_ words: [UInt32], _ body: (UnsafePointer<MIDIEventPacket>) -> Void) {
        var list = MIDIEventList()
        let first = MIDIEventListInit(&list, ._1_0)
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, first, 7, words.count, words)
        withUnsafePointer(to: &list) { list in
            for packet in list.unsafeSequence() { body(packet) }
        }
    }

    @Test("パケットの中を直に指した語の並びは、CoreMIDI が写して返す語の並びと同じ", arguments: [1, 2, 64])
    func wordsPointIntoThePacket(count: Int) {
        let words = (0..<count).map { 0x2090_0001 + UInt32($0) << 8 }
        var seen: [[UInt32]] = []
        withPacket(words) { packet in
            seen.append(Array(CoreMIDIBackend.words(of: packet)))
            seen.append(Array(packet.words()))
        }
        #expect(seen == [words, words])
    }

    @Test("パケットの語を読んで 2 つの入れ物へ配るまで (ノート・CC・クロック・読めない語)、受けるスレッドで確保が起きない")
    @MainActor
    func receivingPacketsDoesNotAllocate() throws {
        let feed = MIDIFeed()
        let inboxes = (0..<2).map { MIDIInbox(name: "midi \($0)", state: .running, capacity: 16) }
        for inbox in inboxes { feed.add(inbox) }
        // 1 周ごとに違うノートを押す語の並びを、先に全部作っておく。離すのは半分だけで、押されたままのノートが増える
        let notes = (0..<1000).map { index -> [UInt32] in
            let channel = UInt32(index / 128 % 16) << 16
            let note = UInt32(index % 128) << 8
            return [
                0x2090_0064 | channel | note, 0x20B0_0001 | channel | note, 0x10F8_0000, 0x20E0_0040,
                index % 2 == 0 ? 0x2080_0000 | channel | note : 0x10FE_0000,
            ]
        }
        let words = notes.flatMap { $0 }
        // 出来事の列は上限まで伸びると確保しないので、先に上限まで埋める
        words.withUnsafeBufferPointer { feed.receive(UnsafeBufferPointer(rebasing: $0[0..<100]), hostTime: 1) }
        let allocations = try #require(
            words.withUnsafeBufferPointer { words in
                ThreadAllocations.count {
                    // 範囲の for-in は、最適化しない組み立てでは 1 周ごとに確保するので、while で回す
                    var start = 0
                    while start < words.count {
                        feed.receive(
                            UnsafeBufferPointer(start: words.baseAddress! + start, count: 5), hostTime: UInt64(start))
                        start += 5
                    }
                }
            }, "確保を数える口が無い")
        #expect(allocations == 0, "確保 \(allocations) 回")
        for inbox in inboxes {
            #expect(inbox.messages.unreadable == 20 + 1000)
            let taken = inbox.take()
            #expect(taken.messages.last == .controlChange(channel: 8, controller: 999 % 128, value: 1))
            // 離していない奇数のノートが、抜いたときに全部離される (列の上限は 16 なので最後の 16 個が残る)
            inbox.unplug()
            #expect(inbox.take().messages.last == .noteOff(channel: 8, note: 999 % 128, velocity: 0))
        }
    }
}
