// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Synchronization

/// 呼んだスレッドで起きたヒープの確保を数える。libmalloc が確保のたびに呼ぶ口 (`malloc_logger`。Instruments の
/// 確保の記録と同じ口) に数える関数を差し、ほかのスレッドの確保は数えない。
///
/// 口は 1 つのプロセスに 1 つなので、数える区間どうしは錠で順に並べ、差す前の値を戻す。数える関数は確保しない
/// (数と相手のスレッドは、差す前に作ってある原子値に置く)。
public nonisolated enum ThreadAllocations {
    private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

    private static let target = Atomic<UInt>(0)
    private static let counted = Atomic<Int>(0)
    private static let order = Mutex(())

    private static let logger: Logger = { type, _, _, _, _, _ in
        // 2 は `MALLOC_LOG_TYPE_ALLOCATE` (`realloc` も立てる)
        guard type & 2 != 0,
            UInt(bitPattern: pthread_self()) == ThreadAllocations.target.load(ordering: .relaxed)
        else { return }
        ThreadAllocations.counted.add(1, ordering: .relaxed)
    }

    /// `body` の間に、呼んだスレッドで起きた確保の数。口が見つからなければ `nil`。
    public static func count(_ body: () -> Void) -> Int? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
        let slot = symbol.assumingMemoryBound(to: Logger?.self)
        return order.withLock { _ in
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
