// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Synchronization
import Testing

@testable import MokumeCore
@testable import MokumeMIDI

/// 呼んだスレッドで起きたヒープの確保を数える。libmalloc が確保のたびに呼ぶ口 (`malloc_logger`。Instruments の
/// 確保の記録と同じ口) に数える関数を差し、ほかのスレッドの確保は数えない。
///
/// 口は 1 つのプロセスに 1 つなので、使う suite は `.serialized` にし、差す前の値を戻す。数える関数は確保しない
/// (数と相手のスレッドは、差す前に作ってある原子値に置く)。
private enum ThreadAllocations {
    typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

    private static let target = Atomic<UInt>(0)
    private static let counted = Atomic<Int>(0)

    private static let logger: Logger = { type, _, _, _, _, _ in
        // 2 は `MALLOC_LOG_TYPE_ALLOCATE` (`realloc` も立てる)
        guard type & 2 != 0,
            UInt(bitPattern: pthread_self()) == ThreadAllocations.target.load(ordering: .relaxed)
        else { return }
        ThreadAllocations.counted.add(1, ordering: .relaxed)
    }

    /// `body` の間に、呼んだスレッドで起きた確保の数。口が見つからなければ `nil`。
    static func count(_ body: () -> Void) -> Int? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
        let slot = symbol.assumingMemoryBound(to: Logger?.self)
        // 数える関数が読む値を、差す前に作る (遅れて作ると、その確保が口を呼び返す)
        let logger = Self.logger
        target.store(UInt(bitPattern: pthread_self()), ordering: .relaxed)
        counted.store(0, ordering: .relaxed)
        let previous = slot.pointee
        slot.pointee = logger
        body()
        slot.pointee = previous
        target.store(0, ordering: .relaxed)
        return counted.load(ordering: .relaxed)
    }
}

/// コントロールチェンジの現在値の表 (``MIDIControllers``)。受けるスレッドで 1 件ごとに入れて送るので、確保しない (#4254)。
@Suite("コントロールチェンジの表", .serialized)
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
