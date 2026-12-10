// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Synchronization

/// 呼んだスレッドで起きたヒープの確保を数える。libmalloc が確保のたびに呼ぶ口 (`malloc_logger`。Instruments の
/// 確保の記録と同じ口) に数える関数を差し、ほかのスレッドの確保は数えない。
///
/// 口は 1 つのプロセスに 1 つなので、数える区間どうしは錠で順に並べ、差す前の値を戻す。数える関数は確保しない
/// (数と相手のスレッドは、差す前に作ってある原子値に置く)。
///
/// **ThreadSanitizer で組むと数えられない。** `malloc` は TSan の確保器が横取りして libmalloc を通らず、口は
/// 在っても呼ばれない。そのまま数えると、どの区間も 0 回になる (#4291)。この口を使う検査は Makefile の
/// `TSAN_SKIP` に足す。
public nonisolated enum ThreadAllocations {
    private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

    private static let target = Atomic<UInt>(0)
    private static let counted = Atomic<Int>(0)
    private static let order = Mutex(())
    /// 較正で作るオブジェクトの置き場。静的に置いて、確保を区間の外へ動かさせず、消させない。
    private nonisolated(unsafe) static var probe: AnyObject?
    private final class Probe {}

    private static let logger: Logger = { type, _, _, _, _, _ in
        // 2 は `MALLOC_LOG_TYPE_ALLOCATE` (`realloc` も立てる)
        guard type & 2 != 0,
            UInt(bitPattern: pthread_self()) == ThreadAllocations.target.load(ordering: .relaxed)
        else { return }
        ThreadAllocations.counted.add(1, ordering: .relaxed)
    }

    /// 口が在り、確保を実際に見ること。オブジェクトを 1 つ作るだけの区間を数えて確かめる。
    private static let sees: Bool = {
        guard let slot = Self.slot else { return false }
        // 素の `malloc` では確かめない — 最適化は、ほかのメモリを触らない呼び出しとして口を差す前へ動かす。
        // 型の初回の使用が runtime の内側で TSan を通らない確保をするので、1 度作ってから数える
        probe = Probe()
        let seen = counting(slot) { probe = Probe() }
        probe = nil
        return seen >= 1
    }()

    private static var slot: UnsafeMutablePointer<Logger?>? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")?.assumingMemoryBound(to: Logger?.self)
    }

    /// `body` の間に、呼んだスレッドで起きた確保の数。口が見つからないか、確保を見ない (TSan の下) なら `nil`。
    public static func count(_ body: () -> Void) -> Int? {
        guard sees, let slot else { return nil }
        return counting(slot, body)
    }

    private static func counting(_ slot: UnsafeMutablePointer<Logger?>, _ body: () -> Void) -> Int {
        order.withLock { _ in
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
}
