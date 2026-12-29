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
/// から合図 (`SIGKILL`、後始末をさせる相手には `SIGTERM`) を撃つ。
///
/// **下の子孫から撃ち、親は後にする。** 親が終わって孤児になったプロセスグループに、止まったままの者が居れば、カーネルが
/// グループへ `SIGHUP` と `SIGCONT` を送る。親を先に撃つと、下の者は撃たれる前に動き出し、後始末の途中で死ぬか、
/// 新しく子を起こす (#4369)。
///
/// **止めるのは逆に、上の者から。** 下の者を先に止めると、上の者は止まるまでに自分で終われる。残った下の者は止まったまま
/// 孤児のグループになり、同じ `SIGHUP` と `SIGCONT` で動き出す (#4371)。
///
/// **撃つのは自分の直接の子の木だけ。** 番号は使い回されるので、辿り始めるプロセスは番号と開始時刻の組
/// (``Member``) で持ち、`SIGSTOP` の前後と、続く合図を撃つ直前に組が一致するのを見る。止めた後に違っていたら、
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
        init?(_ pid: pid_t, in system: System = .live) {
            guard pid > 0, let entry = system.entry(pid) else { return nil }
            self.init(pid: pid, startedAt: entry.startedAt)
        }

        /// 番号がまだこのプロセスを指しているか (ゾンビを含む)。
        func isCurrent(in system: System) -> Bool { Member(pid, in: system) == self }

        /// まだ終わっていないか。**ゾンビは終わったと見る。**
        func isAlive(in system: System) -> Bool {
            system.entry(pid).map { $0.startedAt == startedAt && $0.state != SZOMB } ?? false
        }
    }

    /// プロセスの表を読み、合図を撃つ口。**検査が偽の表を渡せる形にしてある** — 撃つ直前に番号が使い回された回と、
    /// `SIGKILL` でも消えない者は、本物のプロセスでは作れない。
    struct System: Sendable {
        /// 番号の指すプロセス。
        struct Entry {
            var parent: pid_t
            /// 開始時刻 (``Member/startedAt``)。
            var startedAt: Int64
            /// `SRUN`・`SSTOP`・`SZOMB` など。
            var state: Int32
        }

        /// 番号の指すプロセスを読む。居なければ `nil`。
        var entry: @Sendable (pid_t) -> Entry?
        /// 直接の子の番号を引く。
        var childPIDs: @Sendable (pid_t) -> [pid_t]
        /// 合図を撃つ。届けば `true`。
        var signal: @Sendable (pid_t, Int32) -> Bool

        /// 本物のカーネル。
        static let live = System(
            entry: { ProcessTree.entry(of: $0) }, childPIDs: { ProcessTree.childPIDs(of: $0) },
            signal: { Darwin.kill($0, $1) == 0 })
    }

    /// 子の子孫を、子が生きているうちから控えておき、子が終わった後に落とす。
    ///
    /// 子が終わると孫は launchd に付け替えられ、親子関係では辿れなくなる。``note()`` を子が終わるまで繰り返し呼ぶ。
    /// 最後に控えてから子が終わるまでに生まれた孫は辿れない。
    struct Descendants {
        private let system: System
        private let root: Member
        /// 親が子より前に並ぶ。親が終わって離れた後も、この並びだけが上下を覚えている。
        private var noted: [Member] = []

        /// 控え始める。`pid` が自分の直接の子でなければ `nil`。
        init?(ofOwnChild pid: pid_t, system: System = .live) {
            guard let root = ProcessTree.ownChild(pid, in: system) else { return nil }
            self.system = system
            self.root = root
            note()
        }

        /// いまの子孫を控えに足し、終わったものを外す。
        mutating func note() {
            noted.removeAll { !$0.isAlive(in: system) }
            var pending = [root] + noted
            var seen = Set(pending)
            while let parent = pending.popLast() {
                for child in ProcessTree.children(of: parent, in: system) where seen.insert(child).inserted {
                    noted.append(child)
                    pending.append(child)
                }
            }
        }

        /// 控えた子孫と、その下に居る者を `SIGKILL` で落とす。消えるのは待たない (``remaining`` で見る)。
        ///
        /// - Parameter deadline: `SIGSTOP` で止まるのを待つ上限。
        mutating func strike(until deadline: DispatchTime) {
            noted = ProcessTree.strike(noted, until: deadline, in: system)
        }

        /// 子を `SIGKILL` で落とし、子孫には `SIGTERM` で後始末をさせる。終わるのは待たない (``remaining`` で見る)。
        ///
        /// `git` は `SIGTERM` を受けると、作業コピーの錠 (`index.lock`) を消してから終わる。`SIGKILL` では錠が残り、
        /// 次の依存の解決が失敗する。`SIGTERM` は止まっている間は届かないので、続けて `SIGCONT` を撃つ。
        ///
        /// 子は最初に止め、子孫へ撃ち終えてから最後に落とす。それまで止まったままなので、待たせる間に新しい子を
        /// 起こさない。
        ///
        /// - Parameter deadline: `SIGSTOP` で止まるのを待つ上限。
        mutating func killRootTerminatingOthers(until deadline: DispatchTime) {
            let root = root
            let stopped = ProcessTree.stopAll([root] + noted, until: deadline, in: system)
            noted = stopped.filter { $0 != root }
            ProcessTree.signal(noted, with: [SIGTERM, SIGCONT], in: system)
            if stopped.contains(root) { ProcessTree.signal([root], with: [SIGKILL], in: system) }
        }

        /// 控えた子孫のうち、まだ終わっていない者の番号。
        var remaining: [pid_t] { noted.filter { $0.isAlive(in: system) }.map(\.pid) }
    }

    /// `root` を子孫ごと止めてから落とし、消えるのを `deadline` まで待つ。止める・撃つ・消えるのを待つのは、全部
    /// 合わせて `deadline` まで — 割り込めない待ちに入っていて期限までに消えない者は、置いて戻る。
    ///
    /// - Parameter root: 落とす子の番号。0 以下なら何もしない (`kill(0, …)` は自分のプロセスグループごと落とす)。
    ///   自分の直接の子でなければ何もしない。
    /// - Returns: 期限までに全員が消えたか (ゾンビは消えたと見る)。`root` が自分の子でなかった回も `true`。
    @discardableResult
    static func kill(_ root: pid_t, waitingUntil deadline: DispatchTime, in system: System = .live) -> Bool {
        guard let root = ownChild(root, in: system) else { return true }
        return waitUntilGone(strike([root], until: deadline, in: system), until: deadline, in: system)
    }

    /// `roots` とその子孫を全員止めてから `SIGKILL` を撃ち、撃った相手を止めた順に返す。番号が別のプロセスへ使い回されて
    /// いた者は、撃たずに外す。
    ///
    /// - Parameter roots: 親を子より前に並べる。
    /// - Parameter deadline: `SIGSTOP` で止まるのを待つ上限。
    static func strike(_ roots: [Member], until deadline: DispatchTime, in system: System = .live) -> [Member] {
        let stopped = stopAll(roots, until: deadline, in: system)
        signal(stopped, with: [SIGKILL], in: system)
        return stopped
    }

    /// `roots` とその子孫を `roots` の前から全員止め、止めた順に返す。`roots` が親を子より前に並べていれば、返す並びも
    /// そうなる。
    ///
    /// **止まったのを見てから子を引く** (合図は非同期に届く)。止まるのを待つのは `deadline` まで — 割り込めない待ちに
    /// 入っている者は止まるまで時間がかかる。越えたら、その時点の子を引いて進む。
    private static func stopAll(_ roots: [Member], until deadline: DispatchTime, in system: System) -> [Member] {
        var found: [Member] = []
        var seen = Set<Member>()
        var pending = Array(roots.reversed())
        while let member = pending.popLast() {
            guard seen.insert(member).inserted, stop(member, in: system) else { continue }
            found.append(member)
            waitUntilStopped(member, until: deadline, in: system)
            pending.append(contentsOf: children(of: member, in: system))
        }
        return found
    }

    /// 止めてある `members` に、下の子孫から 1 人ずつ `signals` を順に撃つ。撃つ直前に、番号がまだその者を指している
    /// のを見る。
    private static func signal(_ members: [Member], with signals: [Int32], in system: System) {
        for member in descendantsFirst(members, in: system) {
            for signal in signals where member.isCurrent(in: system) { _ = system.signal(member.pid, signal) }
        }
    }

    /// 子が親より前に来る並び。`members` の中に居る先祖の多い者から並べる。
    ///
    /// **間の親が終わって launchd に付け替えられた者は、その下の者と一緒に、繋がっている者より前へ置く。** グループは、
    /// 外に親を持つ者が居る間は孤児にならない。離れた者にはその親が居ないので、同じグループの繋がっている者を先に
    /// 撃つと、離れた者が止まったまま孤児になる。
    private static func descendantsFirst(_ members: [Member], in system: System) -> [Member] {
        var parents: [pid_t: pid_t] = [:]
        for member in members { parents[member.pid] = system.entry(member.pid)?.parent }
        func depth(_ member: Member) -> Int {
            var depth = 0
            var pid = member.pid
            // 読む間に番号が使い回されると、親子が輪になりうる。人数で打ち切る
            while depth < members.count, let parent = parents[pid], parents[parent] != nil {
                depth += 1
                pid = parent
            }
            return parents[pid] == 1 ? members.count + depth : depth
        }
        return members.map { ($0, depth($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// `SIGSTOP` を撃つ。撃った相手が `member` でなかったら、動かし直して `false`。
    private static func stop(_ member: Member, in system: System) -> Bool {
        guard member.isCurrent(in: system), system.signal(member.pid, SIGSTOP) else { return false }
        guard member.isCurrent(in: system) else {
            _ = system.signal(member.pid, SIGCONT)
            return false
        }
        return true
    }

    /// 番号の子の状態 (`SRUN`・`SSTOP`・`SZOMB` など)。居なければ `nil`。
    static func state(of pid: pid_t) -> Int32? { entry(of: pid)?.state }

    private static func ownChild(_ pid: pid_t, in system: System) -> Member? {
        guard pid > 0, let entry = system.entry(pid), entry.parent == getpid() else { return nil }
        return Member(pid: pid, startedAt: entry.startedAt)
    }

    private static func entry(of pid: pid_t) -> System.Entry? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let started = info.kp_proc.p_un.__p_starttime
        return System.Entry(
            parent: info.kp_eproc.e_ppid,
            startedAt: Int64(started.tv_sec) * 1_000_000 + Int64(started.tv_usec),
            state: Int32(info.kp_proc.p_stat))
    }

    /// 直接の子。引いてから読むまでに番号が使い回された者は、親が違うので外れる。
    private static func children(of parent: Member, in system: System) -> [Member] {
        let found = system.childPIDs(parent.pid).compactMap { pid -> Member? in
            guard let entry = system.entry(pid), entry.parent == parent.pid else { return nil }
            return Member(pid: pid, startedAt: entry.startedAt)
        }
        return parent.isCurrent(in: system) ? found : []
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

    private static func waitUntilStopped(_ member: Member, until deadline: DispatchTime, in system: System) {
        while let entry = system.entry(member.pid), entry.startedAt == member.startedAt, entry.state != SSTOP,
            entry.state != SZOMB, DispatchTime.now() < deadline
        {
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }

    private static func waitUntilGone(_ members: [Member], until deadline: DispatchTime, in system: System) -> Bool {
        var left = members
        while true {
            left.removeAll { !$0.isAlive(in: system) }
            if left.isEmpty { return true }
            if DispatchTime.now() >= deadline { return false }
            Thread.sleep(forTimeInterval: pollInterval)
        }
    }
}
