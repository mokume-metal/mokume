// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// 期限で殺す子を、子孫ごと落とす (#4241)。
///
/// **直接の子だけを撃つと、子孫は launchd に付け替えられて残る。** `swift package dump-package` は宣言の評価を
/// 孫として起こし、その孫は自分のプロセスグループを持つ — プロセスグループで撃つ (`killpg`) と届かない。
/// `SIGINT` で SwiftPM に畳ませても、評価の孫は残る。なので親子関係で辿る。
///
/// **止めてから辿る。** 走っている子は、子を引いた後にも新しく子を起こせる。止まった (`SIGSTOP`) プロセスは子を
/// 起こせず、終わった子を刈り取れない — 引いた子の番号は、撃つまで別のプロセスへ使い回されない。全員を止め終えて
/// から `SIGKILL` を撃つ。
///
/// **撃つのは自分の直接の子の木だけ。** 根を止めた後に、親が自分かを見る — 生きているのを見てから撃つまでの間に
/// 子が終わって刈り取られ、番号が別のプロセスへ使い回されていたら、そのプロセスを動かし直して何も撃たない。
///
/// **辿れないもの**: 撃つ前にもう親から離れていた子孫 — 二重 fork で launchd に付け替わったものと、子が自分で
/// 終わった後に残ったもの (管の書き口を継いで読みを塞ぐ孫など)。後者は子が終わった時点で付け替わっているので、
/// 呼び手は撃たずに諦める。
nonisolated enum ProcessTree {
    /// `root` を子孫ごと止めてから落とし、消えるのを `deadline` まで待つ。止める・撃つ・消えるのを待つのは、全部
    /// 合わせて `deadline` まで — 割り込めない待ちに入っていて期限までに消えない者は、置いて戻る。
    ///
    /// - Parameter root: 落とす子の番号。0 以下なら何もしない (`kill(0, …)` は自分のプロセスグループごと落とす)。
    ///   自分の直接の子でなければ何もしない。
    /// - Returns: 期限までに全員が消えたか (ゾンビは消えたと見る)。`root` が自分の子でなかった回も `true`。
    @discardableResult
    static func kill(_ root: pid_t, waitingUntil deadline: DispatchTime) -> Bool {
        guard root > 0, Darwin.kill(root, SIGSTOP) == 0 else { return true }
        guard parent(of: root) == getpid() else {
            _ = Darwin.kill(root, SIGCONT)
            return true
        }
        let found = stopAll(from: root, until: deadline)
        for pid in found { _ = Darwin.kill(pid, SIGKILL) }
        return waitUntilGone(found, until: deadline)
    }

    /// `root` とその子孫を止め、止めた番号を返す (`root` が先頭)。
    ///
    /// **止まったのを見てから子を引く** (合図は非同期に届く)。止まるのを待つのは `deadline` まで — 割り込めない待ちに
    /// 入っている者は止まるまで時間がかかる。越えたら、その時点の子を引いて進む。
    private static func stopAll(from root: pid_t, until deadline: DispatchTime) -> [pid_t] {
        var found: [pid_t] = []
        var seen = Set<pid_t>()
        var pending = [root]
        while let pid = pending.popLast() {
            guard seen.insert(pid).inserted, Darwin.kill(pid, SIGSTOP) == 0 else { continue }
            found.append(pid)
            waitUntilStopped(pid, until: deadline)
            pending.append(contentsOf: children(of: pid))
        }
        return found
    }

    /// 番号の子の状態 (`SRUN`・`SSTOP`・`SZOMB` など)。居なければ `nil`。
    static func state(of pid: pid_t) -> Int32? {
        info(of: pid).map { Int32($0.kp_proc.p_stat) }
    }

    /// 番号の子の親。居なければ `nil`。
    static func parent(of pid: pid_t) -> pid_t? {
        info(of: pid).map { $0.kp_eproc.e_ppid }
    }

    private static func info(of pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    /// 直接の子の番号。
    static func children(of pid: pid_t) -> [pid_t] {
        var capacity = 64
        while true {
            var buffer = [pid_t](repeating: 0, count: capacity)
            // 返るのはバイト数ではなく番号の数 (`proc_listpids` と違う)
            let count = Int(
                buffer.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) })
            guard count > 0 else { return [] }
            guard count >= capacity else { return buffer.prefix(count).filter { $0 > 0 } }
            capacity *= 4
        }
    }

    private static let pollInterval: TimeInterval = 0.002

    private static func waitUntilStopped(_ pid: pid_t, until deadline: DispatchTime) {
        while let state = state(of: pid), state != SSTOP, state != SZOMB, DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }

    private static func waitUntilGone(_ pids: [pid_t], until deadline: DispatchTime) -> Bool {
        var left = pids
        while true {
            left.removeAll { pid in state(of: pid).map { $0 == SZOMB } ?? true }
            if left.isEmpty { return true }
            if DispatchTime.now() >= deadline { return false }
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }
}
