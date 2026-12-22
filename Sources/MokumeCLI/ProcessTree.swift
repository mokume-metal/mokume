// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// 途中で止める子を、子孫ごと落とす (#4241・#4302)。
///
/// **直接の子だけを撃つと、子孫は launchd に付け替えられて残る。** `swift package dump-package` は宣言の評価を
/// 孫として起こし、その孫は自分のプロセスグループを持つ — プロセスグループで撃つ (`killpg`) と届かない。
/// `SIGINT` で SwiftPM に畳ませても、評価の孫は残る (コンパイルの `swift-frontend` も残ることがある)。なので親子関係で
/// 辿る。
///
/// **止めてから辿る。** 走っている子は、子を引いた後にも新しく子を起こせる。止まった (`SIGSTOP`) プロセスは子を
/// 起こせず、終わった子を刈り取れない — 引いた子の番号は、撃つまで別のプロセスへ使い回されない。全員を止め終えて
/// から `SIGKILL` を撃つ。
///
/// **撃つのは自分の直接の子の木だけ。** 番号は使い回されるので、辿り始めるプロセスは番号と開始時刻の組
/// (``Member``) で持ち、`SIGSTOP` の前後と `SIGKILL` の直前に組が一致するのを見る。止めた後に違っていたら、
/// 動かし直して撃たない。
///
/// 使い方は 2 つある。子が生きているうちに木ごと落とすなら ``kill(_:waitingUntil:)``。子が自分で終わるのを待ち、
/// 残った子孫だけを落とすなら ``Descendants``。
///
/// **辿れないもの**: 控える前にもう親から離れていた子孫 — 二重 fork で launchd に付け替わったものと、控えないまま
/// 子が終わって残ったもの。親が終わると親子関係は残らないので、撃たずに諦める。
nonisolated enum ProcessTree {
    /// 番号と開始時刻の組で指した 1 つのプロセス。番号が別のプロセスへ使い回されると、開始時刻が変わる。
    struct Member: Hashable {
        let pid: pid_t
        /// 開始時刻 (1970 年からのマイクロ秒)。`exec` では変わらない。
        let startedAt: Int64

        init(pid: pid_t, startedAt: Int64) {
            self.pid = pid
            self.startedAt = startedAt
        }

        /// いま番号が指しているプロセス。居なければ `nil`。
        init?(_ pid: pid_t) {
            guard pid > 0, let info = ProcessTree.info(of: pid) else { return nil }
            self.init(info)
        }

        fileprivate init(_ info: kinfo_proc) {
            let started = info.kp_proc.p_un.__p_starttime
            self.init(pid: info.kp_proc.p_pid, startedAt: Int64(started.tv_sec) * 1_000_000 + Int64(started.tv_usec))
        }

        /// 番号がまだこのプロセスを指しているか (ゾンビを含む)。
        var isCurrent: Bool { Member(pid) == self }

        /// まだ終わっていないか。**ゾンビは終わったと見る。**
        var isAlive: Bool {
            ProcessTree.info(of: pid).map { Member($0) == self && Int32($0.kp_proc.p_stat) != SZOMB } ?? false
        }
    }

    /// 子の子孫を、子が生きているうちから控えておき、子が終わった後に落とす。
    ///
    /// 子が終わると孫は launchd に付け替えられ、親子関係では辿れなくなる。``note()`` を子が終わるまで繰り返し呼ぶ。
    /// 最後に控えてから子が終わるまでに生まれた孫は辿れない。
    struct Descendants {
        private let root: Member
        private var noted: [Member] = []

        /// 控え始める。`pid` が自分の直接の子でなければ `nil`。
        init?(ofOwnChild pid: pid_t) {
            guard let root = ProcessTree.ownChild(pid) else { return nil }
            self.root = root
            note()
        }

        /// いまの子孫を控えに足し、終わったものを外す。
        mutating func note() {
            noted.removeAll { !$0.isAlive }
            var pending = [root] + noted
            var seen = Set(pending)
            while let parent = pending.popLast() {
                for child in ProcessTree.children(of: parent) where seen.insert(child).inserted {
                    noted.append(child)
                    pending.append(child)
                }
            }
        }

        /// 控えた子孫と、その下に居る者を落とす。消えるのは待たない (``remaining`` で見る)。
        ///
        /// - Parameter includingRoot: 子そのものも落とすか。
        /// - Parameter deadline: `SIGSTOP` で止まるのを待つ上限。
        mutating func strike(includingRoot: Bool, until deadline: DispatchTime) {
            let struck = ProcessTree.strike((includingRoot ? [root] : []) + noted, until: deadline)
            noted = struck.filter { $0 != root }
        }

        /// 控えた子孫のうち、まだ終わっていない者の番号。
        var remaining: [pid_t] { noted.filter(\.isAlive).map(\.pid) }
    }

    /// `root` を子孫ごと止めてから落とし、消えるのを `deadline` まで待つ。止める・撃つ・消えるのを待つのは、全部
    /// 合わせて `deadline` まで — 割り込めない待ちに入っていて期限までに消えない者は、置いて戻る。
    ///
    /// - Parameter root: 落とす子の番号。0 以下なら何もしない (`kill(0, …)` は自分のプロセスグループごと落とす)。
    ///   自分の直接の子でなければ何もしない。
    /// - Returns: 期限までに全員が消えたか (ゾンビは消えたと見る)。`root` が自分の子でなかった回も `true`。
    @discardableResult
    static func kill(_ root: pid_t, waitingUntil deadline: DispatchTime) -> Bool {
        guard let root = ownChild(root) else { return true }
        return waitUntilGone(strike([root], until: deadline), until: deadline)
    }

    /// `roots` とその子孫を全員止めてから `SIGKILL` を撃ち、撃った相手を返す。番号が別のプロセスへ使い回されて
    /// いた者は、撃たずに外す。
    ///
    /// **止まったのを見てから子を引く** (合図は非同期に届く)。止まるのを待つのは `deadline` まで — 割り込めない待ちに
    /// 入っている者は止まるまで時間がかかる。越えたら、その時点の子を引いて進む。
    static func strike(_ roots: [Member], until deadline: DispatchTime) -> [Member] {
        var found: [Member] = []
        var seen = Set<Member>()
        var pending = roots
        while let member = pending.popLast() {
            guard seen.insert(member).inserted, stop(member) else { continue }
            found.append(member)
            waitUntilStopped(member, until: deadline)
            pending.append(contentsOf: children(of: member))
        }
        for member in found where member.isCurrent { _ = Darwin.kill(member.pid, SIGKILL) }
        return found
    }

    /// `SIGSTOP` を撃つ。撃った相手が `member` でなかったら、動かし直して `false`。
    private static func stop(_ member: Member) -> Bool {
        guard member.isCurrent, Darwin.kill(member.pid, SIGSTOP) == 0 else { return false }
        guard member.isCurrent else {
            _ = Darwin.kill(member.pid, SIGCONT)
            return false
        }
        return true
    }

    /// 番号の子の状態 (`SRUN`・`SSTOP`・`SZOMB` など)。居なければ `nil`。
    static func state(of pid: pid_t) -> Int32? {
        info(of: pid).map { Int32($0.kp_proc.p_stat) }
    }

    private static func ownChild(_ pid: pid_t) -> Member? {
        guard pid > 0, let info = info(of: pid), info.kp_eproc.e_ppid == getpid() else { return nil }
        return Member(info)
    }

    private static func info(of pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    /// 直接の子。引いてから読むまでに番号が使い回された者は、親が違うので外れる。
    private static func children(of parent: Member) -> [Member] {
        let found = childPIDs(of: parent.pid).compactMap { pid -> Member? in
            guard let info = info(of: pid), info.kp_eproc.e_ppid == parent.pid else { return nil }
            return Member(info)
        }
        return parent.isCurrent ? found : []
    }

    private static func childPIDs(of pid: pid_t) -> [pid_t] {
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

    private static func waitUntilStopped(_ member: Member, until deadline: DispatchTime) {
        while let state = state(of: member.pid), state != SSTOP, state != SZOMB, member.isCurrent,
            DispatchTime.now() < deadline
        {
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }

    private static func waitUntilGone(_ members: [Member], until deadline: DispatchTime) -> Bool {
        var left = members
        while true {
            left.removeAll { !$0.isAlive }
            if left.isEmpty { return true }
            if DispatchTime.now() >= deadline { return false }
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }
}
