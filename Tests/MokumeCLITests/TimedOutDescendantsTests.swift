// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import MokumeTestSupport
import Synchronization
import Testing

@testable import MokumeCLI

/// 途中で止めた子の子孫を残さない。期限で殺した問い (#4241) と、見張りが途中で止めた作り直し (#4302) を見る。
///
/// `swift package dump-package` は宣言の評価を自分のプロセスグループを持つ孫として起こすので、直接の子だけを撃つと
/// 孫は launchd に付け替えられて残る。**替え玉の子で同じ形を作る**: `set -m` (ジョブ制御) の下で起こした孫は
/// 自分のプロセスグループを持ち、その下に曾孫を置く。検査は実物の `swift` を起こさない。
@Suite("途中で止めた子の子孫")
struct TimedOutDescendantsTests {
    /// 孫 (自分の pgid) と曾孫を起こし、番号をファイルに書いてから待ち続ける子。
    private static func treeProcess(writingTo directory: URL) -> Process {
        let grand = directory.appendingPathComponent("grand").path
        let great = directory.appendingPathComponent("great").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "set -m; /bin/sh -c '/bin/sleep 600 & echo $! > \"$2\"; wait' sh x \"$2\" & echo $! > \"$1\"; wait",
            "sh", grand, great,
        ]
        return process
    }

    /// `/bin/sh` が実際に走らせるシェルの名前 (macOS では `bash` などの実体の名前で見える)。
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash"]

    /// 番号の子が生きているか。**ゾンビは生きていない** と見る。番号が別のプロセスへ使い回されていても取り違えない
    /// よう、名前も見る。
    private static func alive(_ pid: pid_t, namedAnyOf names: Set<String>) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        let command = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return info.kp_proc.p_stat != SZOMB && names.contains(command)
    }

    /// 書けていれば番号。**書き途中 (空) も書けていないと見る。**
    private static func writtenPID(in file: URL) -> pid_t? {
        (try? String(contentsOf: file, encoding: .utf8))
            .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// 期限で殺した後の子孫を見る。検査が落ちても子孫を置いていかない (見つけた番号だけを後で撃つ)。
    ///
    /// **合否を期限の長さで決めない** (#4030・#4071)。子孫が番号を書き終える前に期限が来た回は、書けた番号だけを
    /// 確かめてから、期限を倍にしてやり直す — 込んだ機械で起動が遅れても、残ったかどうかの判定は変わらない。
    private static func expectNoDescendantsLeft(
        killingWith ask: (Process, TimeInterval) -> Void, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        for timeout in [1.0, 2, 4, 8, 16] {
            let directory = try TestScratch.directory("mokume-timed-out-descendants")
            let process = treeProcess(writingTo: directory)
            ask(process, timeout)
            let grand = writtenPID(in: directory.appendingPathComponent("grand"))
            let great = writtenPID(in: directory.appendingPathComponent("great"))
            defer {
                if let grand, alive(grand, namedAnyOf: shells) { kill(grand, SIGKILL) }
                if let great, alive(great, namedAnyOf: ["sleep"]) { kill(great, SIGKILL) }
            }
            #expect(!process.isRunning, "期限を越えた子が残っている", sourceLocation: sourceLocation)
            if let grand {
                #expect(!alive(grand, namedAnyOf: shells), "子が起こした孫 (別のプロセスグループ) が残っている", sourceLocation: sourceLocation)
            }
            if let great {
                #expect(!alive(great, namedAnyOf: ["sleep"]), "孫が起こした曾孫が残っている", sourceLocation: sourceLocation)
            }
            if grand != nil, great != nil { return }
        }
        Issue.record("16 秒の期限でも子孫が番号を書き終えなかった", sourceLocation: sourceLocation)
    }

    @Test("依存の木・宣言の問いは、期限で殺した子の孫と曾孫を残さない")
    func askLeavesNoDescendants() throws {
        try Self.expectNoDescendantsLeft { process, timeout in
            #expect(BundleCommand.ask(process, timeout: timeout).status == BundleCommand.unansweredStatus)
        }
    }

    @Test("道具立ての聞き直しは、期限で殺した子の孫と曾孫を残さない")
    func toolchainRunLeavesNoDescendants() throws {
        try Self.expectNoDescendantsLeft { process, timeout in
            // `Toolchain.run` は子を自分で作るので、同じ引数で起こさせる
            #expect(
                Toolchain.run(
                    process.executableURL!, process.arguments ?? [], environment: nil, in: nil,
                    timeout: timeout) == nil)
        }
    }

    /// **撃つのは自分の直接の子の木だけ。** 番号が使い回されて自分の子でないプロセスを指していたら、止めたままにも
    /// 落としもしない。自分の子を渡せば、その下の木ごと落ちる。
    @Test("子孫ごと落とす部品は、自分の子でない番号には何もしない")
    func onlyOwnChildrenAreKilled() throws {
        let directory = try TestScratch.directory("mokume-process-tree-own-child")
        let file = directory.appendingPathComponent("grand")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "/bin/sleep 600 & echo $! > \"$1\"; wait", "sh", file.path]
        try process.run()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        // 番号が書かれるのを待つ (待つ側が期限を持つ。合否は書けたかで決める)
        let ready = DispatchTime.now() + 30
        var written = Self.writtenPID(in: file)
        while written == nil, DispatchTime.now() < ready {
            Thread.sleep(forTimeInterval: 0.01)
            written = Self.writtenPID(in: file)
        }
        let grand = try #require(written, "孫が番号を書かなかった")
        defer { if Self.alive(grand, namedAnyOf: ["sleep"]) { kill(grand, SIGKILL) } }

        #expect(ProcessTree.kill(grand, waitingUntil: .now() + 2))
        #expect(Self.alive(grand, namedAnyOf: ["sleep"]), "自分の子でない番号を落とした")
        #expect(ProcessTree.state(of: grand) != SSTOP, "自分の子でない番号を止めたままにした")

        #expect(ProcessTree.kill(process.processIdentifier, waitingUntil: .now() + 5))
        #expect(!Self.alive(grand, namedAnyOf: ["sleep"]), "自分の子を渡したのに、その下の孫が残っている")
    }

    // MARK: - 作り直しを途中で止める (#4302)

    /// 見張りが作り直しの `swift` を起こす口。**どちらで起こした子も、止め方は同じ** (``RunningBuild`` が掴む)。
    nonisolated enum Door: CaseIterable {
        /// `swift build`・`swift package dump-package` (``RunCommand/capture(_:capturing:errors:running:progress:)``)。
        case capture
        /// 依存の木の問い (``BundleCommand/ask(_:timeout:running:)``)。
        case ask
        /// 道具立ての聞き直し (``Toolchain/run(_:_:environment:in:timeout:running:)``)。
        case diagnosis

        /// 起こして、終わるまで待つ。
        ///
        /// - Returns: 止めた子の終わり方を、道具立ての答えに読んでいないか。
        func run(_ process: Process, running: RunningBuild) -> Bool {
            switch self {
            case .capture:
                _ = try? RunCommand.capture(process, capturing: true, errors: .discard, running: running)
                return true
            case .ask:
                _ = BundleCommand.ask(process, timeout: 600, running: running)
                return true
            case .diagnosis:
                // 子を自分で作る口なので、同じ引数で起こさせる
                return Toolchain.run(
                    process.executableURL!, process.arguments ?? [], environment: nil, in: nil, timeout: 600,
                    running: running) == nil
            }
        }
    }

    /// 孫 (自分の pgid) と曾孫を起こす手 (`$1`・`$2` に番号を書く)。
    private nonisolated static let spawnGrand =
        "/bin/sh -c '/bin/sleep 600 & echo $! > \"$1\"; wait' sh \"$2\" & echo $! > \"$1\""

    /// `script` を走らせる子。`$1`・`$2` は孫と曾孫の番号の行き先、`$3` は検査が置く「終わってよい」の印。
    private nonisolated static func shell(_ script: String, in directory: URL) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh"] + ["grand", "great", "go"].map { directory.appendingPathComponent($0).path }
        process.standardInput = FileHandle.nullDevice
        return process
    }

    /// 待つ回数の上限。**期限は時刻でなく回数で持つ** — ほかの検査が main actor を塞いでいる間に時刻の期限が
    /// 過ぎると、1 歩も進めないまま諦める。
    private static let turns = 24_000

    /// 条件が成り立つまで待つ。**待つ側が期限を持つ** (``turns``)。
    private static func reaches(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<turns {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    /// 番号が書かれるのを待って返す。
    private static func descendants(
        in directory: URL, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> (grand: pid_t, great: pid_t) {
        let files = ["grand", "great"].map { directory.appendingPathComponent($0) }
        _ = try await reaches { files.allSatisfy { writtenPID(in: $0) != nil } }
        let written = files.compactMap { writtenPID(in: $0) }
        try #require(written.count == 2, "孫と曾孫が番号を書かなかった", sourceLocation: sourceLocation)
        return (written[0], written[1])
    }

    private static func killLeft(_ pids: (grand: pid_t, great: pid_t)) {
        if alive(pids.grand, namedAnyOf: shells) { kill(pids.grand, SIGKILL) }
        if alive(pids.great, namedAnyOf: ["sleep"]) { kill(pids.great, SIGKILL) }
    }

    private static func expectGone(
        _ pids: (grand: pid_t, great: pid_t), sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(!alive(pids.grand, namedAnyOf: shells), "作り直しの孫 (別のプロセスグループ) が残っている", sourceLocation: sourceLocation)
        #expect(!alive(pids.great, namedAnyOf: ["sleep"]), "作り直しの曾孫が残っている", sourceLocation: sourceLocation)
    }

    /// 手順を決着まで進める。**待つ側が期限を持つ** (``turns``)。
    private static func finish(_ shutdown: inout WatchSession.Shutdown) async throws -> WatchSession.StopOutcome? {
        for _ in 0..<turns {
            if case .finished(let outcome) = shutdown.poll(now: .now()) { return outcome }
            try await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    /// `SIGINT` を受けた `swift` は自分だけ終わり、宣言の評価は launchd に付け替えられて残る。替え玉の子も
    /// `SIGINT` で自分だけ終わる。
    @Test("作り直しを途中で止めると、作り直しの孫と曾孫も残らない", arguments: Door.allCases, [false, true])
    @MainActor
    func stoppingARebuildLeavesNoDescendants(door: Door, blocking: Bool) async throws {
        let directory = try TestScratch.directory("mokume-stopped-rebuild")
        let running = RunningBuild()
        let returned = Mutex<Bool?>(nil)
        // 並行プールの糸を塞がないように、専用の糸で待たせる
        Thread.detachNewThread {
            let process = Self.shell("set -m; trap 'exit 130' INT; \(Self.spawnGrand); wait", in: directory)
            let unread = door.run(process, running: running)
            returned.withLock { $0 = unread }
        }
        let pids = try await Self.descendants(in: directory)
        defer { Self.killLeft(pids) }

        let recorder = WatchSessionTests.Recorder()
        let gate = WatchOffMainTests.Gate()
        recorder.whileBuilding = { await gate.wait() }
        var hooks = recorder.hooks()
        hooks.stopRebuild = { running.stop() }
        let session = WatchSession(
            directory: try TestScratch.directory("mokume-stopped-rebuild-session"), context: testContext(),
            hooks: hooks, stopTimeout: WatchSessionTests.reapDeadline, killGrace: WatchSessionTests.reapDeadline)
        let building = Task { await session.start() }
        try #require(try await Self.reaches { gate.isWaiting }, "作り直しに入らなかった")

        if blocking {
            session.stopBlocking()
        } else {
            #expect(await session.stopRebuilding() == .terminated, "SIGINT で終わった子を、強制終了したと名乗った")
        }
        Self.expectGone(pids)
        #expect(try await Self.reaches { returned.withLock { $0 != nil } }, "起こした口が戻らない")
        #expect(returned.withLock { $0 } != false, "止めた子の終わり方を、聞き直しの答えに読んだ")

        gate.open()
        _ = await building.value
    }

    /// 撃つ前に 1 度控えるだけでは、撃った後に始まった評価を取り逃す。
    @Test("SIGINT を撃った後に生まれた孫も残さない")
    func descendantsBornAfterTheInterruptAreStopped() async throws {
        let directory = try TestScratch.directory("mokume-stopped-rebuild-late")
        let process = Self.shell(
            """
            set -m
            trap '\(Self.spawnGrand.replacingOccurrences(of: "'", with: "'\\''")); while [ ! -e "$3" ]; do /bin/sleep 0.02; done; exit 130' INT
            echo ready
            while :; do /bin/sleep 0.02; done
            """, in: directory)
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        _ = output.fileHandleForReading.availableData

        var shutdown = WatchSession.Shutdown(
            process, timeout: 600, stopTimeout: 600, killGrace: WatchSessionTests.reapDeadline, interrupting: true)
        let pids = try await Self.descendants(in: directory)
        defer { Self.killLeft(pids) }
        #expect(shutdown.poll(now: .now()) == .waiting)
        try Data().write(to: directory.appendingPathComponent("go"))
        #expect(try await Self.finish(&shutdown) == .terminated)
        Self.expectGone(pids)
    }

    @Test("SIGINT に応えない作り直しは、強制終了のときに孫と曾孫ごと落とす")
    func aRebuildKilledAtTheDeadlineLeavesNoDescendants() async throws {
        let directory = try TestScratch.directory("mokume-stopped-rebuild-killed")
        let process = Self.shell("set -m; trap '' INT; \(Self.spawnGrand); wait", in: directory)
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let pids = try await Self.descendants(in: directory)
        defer { Self.killLeft(pids) }

        var shutdown = WatchSession.Shutdown(
            process, timeout: 0.1, stopTimeout: 0.1, killGrace: WatchSessionTests.reapDeadline, interrupting: true)
        #expect(try await Self.finish(&shutdown) == .killed)
        #expect(!process.isRunning)
        Self.expectGone(pids)
    }

    /// 依存の取得の途中の `git` は、`SIGTERM` で錠を消してから終わる。`SIGKILL` で落とすと錠が残る。
    @Test("期限を越えて強制終了するとき、孫は後始末を終えてから消える")
    func aDescendantFinishesItsCleanupBeforeDying() async throws {
        let directory = try TestScratch.directory("mokume-stopped-rebuild-cleanup")
        let lock = directory.appendingPathComponent("go")
        // `$3` を錠に見立てる。孫は `SIGTERM` を受けると、少し掛けて錠を消してから終わる
        let process = Self.shell(
            """
            set -m; trap '' INT; : > "$3"
            /bin/sh -c '
                trap "/bin/sleep 0.2; /bin/rm -f \"$2\"; exit 0" TERM
                /bin/sleep 600 & echo $! > "$1"; wait
            ' sh "$2" "$3" & echo $! > "$1"
            wait
            """, in: directory)
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let pids = try await Self.descendants(in: directory)
        defer { Self.killLeft(pids) }
        #expect(FileManager.default.fileExists(atPath: lock.path))

        var shutdown = WatchSession.Shutdown(
            process, timeout: 0.1, stopTimeout: 0.1, killGrace: WatchSessionTests.reapDeadline, interrupting: true)
        #expect(try await Self.finish(&shutdown) == .killed)
        #expect(!FileManager.default.fileExists(atPath: lock.path), "孫が錠を消す前に落とした")
        Self.expectGone(pids)
    }

    /// 手順の時刻は検査が渡す。猶予 (`grace`) は機械の負荷では切れない長さにし、検査が越えさせる。
    @Test("SIGTERM に応えない孫は、猶予の後に落とす")
    func aDescendantIgnoringTerminateIsKilledAfterTheGrace() async throws {
        let directory = try TestScratch.directory("mokume-stopped-rebuild-ignoring")
        let process = Self.shell("set -m; trap '' INT TERM; \(Self.spawnGrand); wait", in: directory)
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let pids = try await Self.descendants(in: directory)
        defer { Self.killLeft(pids) }

        let grace: TimeInterval = 3600
        let start = DispatchTime.now()
        var shutdown = WatchSession.Shutdown(
            process, timeout: 1, stopTimeout: 1, killGrace: grace, interrupting: true, now: start)
        #expect(shutdown.poll(now: start + 1) == .waiting)
        try #require(try await Self.reaches { !process.isRunning })
        #expect(shutdown.poll(now: start + 1) == .waiting)
        #expect(Self.alive(pids.grand, namedAnyOf: Self.shells), "猶予を待たずに孫を落とした")

        let expired = start + 1 + grace * 2
        var outcome: WatchSession.StopOutcome?
        _ = try await Self.reaches {
            if case .finished(let result) = shutdown.poll(now: expired) { outcome = result }
            return outcome != nil
        }
        #expect(outcome == .killed)
        Self.expectGone(pids)
    }

    /// 子孫を落とすのは作り直しを止めるときだけ。スケッチが起こしたものには触らない。
    @Test("スケッチの子を SIGTERM で止めるときは、その孫に触らない")
    func aSketchStoppedWithTerminateKeepsItsDescendants() async throws {
        let directory = try TestScratch.directory("mokume-stopped-sketch")
        let process = Self.shell("set -m; trap 'exit 0' TERM; \(Self.spawnGrand); wait", in: directory)
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let pids = try await Self.descendants(in: directory)
        defer { Self.killLeft(pids) }

        var shutdown = WatchSession.Shutdown(
            process, timeout: 60, stopTimeout: 60, killGrace: WatchSessionTests.reapDeadline, interrupting: false)
        #expect(try await Self.finish(&shutdown) == .terminated)
        #expect(Self.alive(pids.grand, namedAnyOf: Self.shells), "スケッチの孫を落とした")
        #expect(ProcessTree.state(of: pids.grand) != SSTOP, "スケッチの孫を止めたままにした")
    }

    /// 控えてから撃つまでに番号が使い回されたら、番号は同じで開始時刻の違うプロセスを指す。
    @Test("控えた番号の開始時刻が違えば、止めも落としもしない")
    func aReusedNumberIsLeftAlone() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["600"]
        try process.run()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        let real = try #require(ProcessTree.Member(process.processIdentifier))
        let reused = ProcessTree.Member(pid: real.pid, startedAt: real.startedAt - 1)

        #expect(ProcessTree.strike([reused], until: .now() + 2).isEmpty, "別のプロセスを撃つ相手に数えた")
        #expect(Self.alive(real.pid, namedAnyOf: ["sleep"]), "別のプロセスを落とした")
        #expect(ProcessTree.state(of: real.pid) != SSTOP, "別のプロセスを止めたままにした")

        #expect(ProcessTree.strike([real], until: .now() + 5) == [real])
        process.waitUntilExit()
        #expect(process.terminationReason == .uncaughtSignal)
    }

    // MARK: - 偽のプロセスの表で見る

    /// 偽のプロセスの表。撃たれた合図を控え、`react` で表を変える。**本物のプロセスには 1 つも撃たない。**
    ///
    /// 番号は本物の番号の上限 (99999) より上を使う。
    private nonisolated final class FakeTable: Sendable {
        typealias Entry = ProcessTree.System.Entry
        struct Shot: Equatable {
            let pid: pid_t
            let signal: Int32
        }

        private let entries: Mutex<[pid_t: Entry]>
        private let log = Mutex<[Shot]>([])
        private let react: @Sendable (Shot, inout [pid_t: Entry]) -> Void

        init(_ entries: [pid_t: Entry], react: @escaping @Sendable (Shot, inout [pid_t: Entry]) -> Void) {
            self.entries = Mutex(entries)
            self.react = react
        }

        var shots: [Shot] { log.withLock { $0 } }

        /// 合図によらない変化 (自分で終わる・親が変わる) を起こす。
        func change(_ body: (inout [pid_t: Entry]) -> Void) { entries.withLock { body(&$0) } }

        var system: ProcessTree.System {
            ProcessTree.System(
                entry: { pid in self.entries.withLock { $0[pid] } },
                childPIDs: { pid in self.entries.withLock { $0.filter { $0.value.parent == pid }.map(\.key) } },
                signal: { pid, signal in
                    let shot = Shot(pid: pid, signal: signal)
                    self.log.withLock { $0.append(shot) }
                    self.entries.withLock { self.react(shot, &$0) }
                    return true
                })
        }

        /// 合図のとおりに止まり、消える。
        static let obedient: @Sendable (Shot, inout [pid_t: Entry]) -> Void = { shot, entries in
            switch shot.signal {
            case SIGSTOP: entries[shot.pid]?.state = SSTOP
            case SIGCONT: entries[shot.pid]?.state = SRUN
            case SIGKILL: entries[shot.pid] = nil
            default: break
            }
        }
    }

    /// 一致を見てから `SIGSTOP` が届くまでに番号が使い回されたら、止めてしまった別のプロセスを動かし直す。
    @Test("SIGSTOP を撃つ間に番号が使い回されたら、動かし直して撃たない")
    func aNumberReusedWhileStoppingIsResumed() {
        let table = FakeTable([500_001: .init(parent: 1, startedAt: 10, state: SRUN)]) { shot, entries in
            if shot.signal == SIGSTOP { entries[shot.pid]?.startedAt = 20 }
            FakeTable.obedient(shot, &entries)
        }
        let struck = ProcessTree.strike(
            [.init(pid: 500_001, startedAt: 10)], until: .now() + 60, in: table.system)
        #expect(struck.isEmpty)
        #expect(table.shots == [.init(pid: 500_001, signal: SIGSTOP), .init(pid: 500_001, signal: SIGCONT)])
    }

    /// 全員を止め終えてから撃つので、止めてから撃つまでに間が在る。
    @Test("SIGKILL の直前に番号が使い回されていたら、その番号は撃たない")
    func aNumberReusedBeforeKillingIsSpared() {
        let other = ProcessTree.System.Entry(parent: 1, startedAt: 99, state: SRUN)
        let table = FakeTable([
            500_001: .init(parent: 1, startedAt: 10, state: SRUN),
            500_002: .init(parent: 500_001, startedAt: 11, state: SRUN),
        ]) { shot, entries in
            FakeTable.obedient(shot, &entries)
            // 子を止めている間に、先に止めた親の番号が別のプロセスを指すようになる
            if shot == .init(pid: 500_002, signal: SIGSTOP) { entries[500_001] = other }
        }
        _ = ProcessTree.strike([.init(pid: 500_001, startedAt: 10)], until: .now() + 60, in: table.system)
        #expect(
            table.shots == [
                .init(pid: 500_001, signal: SIGSTOP), .init(pid: 500_002, signal: SIGSTOP),
                .init(pid: 500_002, signal: SIGKILL),
            ])
    }

    /// 親が先に終わると、別のプロセスグループの子は、止まったままなら孤児のグループとして `SIGHUP` を受ける (#4369)。
    @Test("後始末をさせて落とすとき、下の子孫から順に撃ち、子を最後に落とす")
    func theRootIsKilledAfterItsDescendantsAreResumed() throws {
        let table = FakeTable(
            [
                500_001: .init(parent: getpid(), startedAt: 10, state: SRUN),
                500_002: .init(parent: 500_001, startedAt: 11, state: SRUN),
                500_003: .init(parent: 500_002, startedAt: 12, state: SRUN),
            ], react: FakeTable.obedient)
        var descendants = try #require(ProcessTree.Descendants(ofOwnChild: 500_001, system: table.system))
        descendants.killRootTerminatingOthers(until: .now() + 60)
        #expect(
            table.shots == [
                .init(pid: 500_001, signal: SIGSTOP), .init(pid: 500_002, signal: SIGSTOP),
                .init(pid: 500_003, signal: SIGSTOP),
                .init(pid: 500_003, signal: SIGTERM), .init(pid: 500_003, signal: SIGCONT),
                .init(pid: 500_002, signal: SIGTERM), .init(pid: 500_002, signal: SIGCONT),
                .init(pid: 500_001, signal: SIGKILL),
            ])
    }

    /// 間の親が先に終わると、残りは子から辿れず、控えだけが頼りになる。
    @Test("間の親が先に終わって離れた子孫も、下から順に撃つ")
    func detachedDescendantsAreResumedFromTheBottom() throws {
        let table = FakeTable(
            [
                500_001: .init(parent: getpid(), startedAt: 10, state: SRUN),
                500_002: .init(parent: 500_001, startedAt: 11, state: SRUN),
                500_003: .init(parent: 500_002, startedAt: 12, state: SRUN),
                500_004: .init(parent: 500_003, startedAt: 13, state: SRUN),
            ], react: FakeTable.obedient)
        var descendants = try #require(ProcessTree.Descendants(ofOwnChild: 500_001, system: table.system))
        table.change {
            $0[500_002] = nil
            $0[500_003]?.parent = 1
        }
        descendants.killRootTerminatingOthers(until: .now() + 60)
        #expect(
            table.shots.filter { $0.signal == SIGSTOP }.map(\.pid) == [500_001, 500_003, 500_004],
            "子を最初に、離れた者は上から止めなかった")
        #expect(
            table.shots.filter { $0.signal != SIGSTOP } == [
                .init(pid: 500_004, signal: SIGTERM), .init(pid: 500_004, signal: SIGCONT),
                .init(pid: 500_003, signal: SIGTERM), .init(pid: 500_003, signal: SIGCONT),
                .init(pid: 500_001, signal: SIGKILL),
            ])
    }

    /// 離れた者は、グループを孤児にしないだけの親を持たない。同じグループに居うる、子に繋がった者を後に残す。
    @Test("離れた子孫は、子に繋がっている子孫より先に撃つ")
    func detachedDescendantsAreResumedBeforeAttachedOnes() throws {
        let table = FakeTable(
            [
                500_001: .init(parent: getpid(), startedAt: 10, state: SRUN),
                500_002: .init(parent: 500_001, startedAt: 11, state: SRUN),
                500_003: .init(parent: 500_002, startedAt: 12, state: SRUN),
                500_004: .init(parent: 500_003, startedAt: 13, state: SRUN),
            ], react: FakeTable.obedient)
        var descendants = try #require(ProcessTree.Descendants(ofOwnChild: 500_001, system: table.system))
        table.change {
            $0[500_003] = nil
            $0[500_004]?.parent = 1
            $0[500_005] = .init(parent: 500_002, startedAt: 14, state: SRUN)
        }
        descendants.killRootTerminatingOthers(until: .now() + 60)
        #expect(
            table.shots.filter { $0.signal != SIGSTOP } == [
                .init(pid: 500_004, signal: SIGTERM), .init(pid: 500_004, signal: SIGCONT),
                .init(pid: 500_005, signal: SIGTERM), .init(pid: 500_005, signal: SIGCONT),
                .init(pid: 500_002, signal: SIGTERM), .init(pid: 500_002, signal: SIGCONT),
                .init(pid: 500_001, signal: SIGKILL),
            ])
    }

    /// 上から撃つと、止まった子孫が `SIGHUP` で動き出し、撃たれる前に子を起こせる (#4369)。
    @Test("木ごと落とすとき、下の子孫から順に撃つ")
    func aTreeIsKilledFromTheBottom() {
        let table = FakeTable(
            [
                500_001: .init(parent: getpid(), startedAt: 10, state: SRUN),
                500_002: .init(parent: 500_001, startedAt: 11, state: SRUN),
                500_003: .init(parent: 500_002, startedAt: 12, state: SRUN),
            ], react: FakeTable.obedient)
        #expect(ProcessTree.kill(500_001, waitingUntil: .now() + 60, in: table.system))
        #expect(
            table.shots == [
                .init(pid: 500_001, signal: SIGSTOP), .init(pid: 500_002, signal: SIGSTOP),
                .init(pid: 500_003, signal: SIGSTOP),
                .init(pid: 500_003, signal: SIGKILL), .init(pid: 500_002, signal: SIGKILL),
                .init(pid: 500_001, signal: SIGKILL),
            ])
    }

    /// 下の者を先に止めると、止まる前に上の者が終わったとき、下の者が `SIGHUP` で動き出す (#4371)。
    @Test("残った子孫を落とすとき、上から止め、控えていない子も親より先に撃つ")
    func remainingDescendantsAreKilledFromTheBottom() throws {
        let table = FakeTable(
            [
                500_001: .init(parent: getpid(), startedAt: 10, state: SRUN),
                500_002: .init(parent: 500_001, startedAt: 11, state: SRUN),
                500_003: .init(parent: 500_002, startedAt: 12, state: SRUN),
            ], react: FakeTable.obedient)
        var descendants = try #require(ProcessTree.Descendants(ofOwnChild: 500_001, system: table.system))
        table.change {
            $0[500_001] = nil
            $0[500_002]?.parent = 1
            $0[500_004] = .init(parent: 500_003, startedAt: 13, state: SRUN)
        }
        descendants.strike(until: .now() + 60)
        #expect(
            table.shots == [
                .init(pid: 500_002, signal: SIGSTOP), .init(pid: 500_003, signal: SIGSTOP),
                .init(pid: 500_004, signal: SIGSTOP),
                .init(pid: 500_004, signal: SIGKILL), .init(pid: 500_003, signal: SIGKILL),
                .init(pid: 500_002, signal: SIGKILL),
            ])
        #expect(descendants.remaining.isEmpty)
    }

    /// 離れた者どうしの上下は、控えの並びにしか残らない。1 度落とした後の控えでも、上から止める。
    @Test("落としても消えない子孫を落とし直すときも、上から止める")
    func survivorsAreStoppedFromTheTopAgain() throws {
        let table = FakeTable([
            500_001: .init(parent: getpid(), startedAt: 10, state: SRUN),
            500_002: .init(parent: 500_001, startedAt: 11, state: SRUN),
            500_003: .init(parent: 500_002, startedAt: 12, state: SRUN),
            500_004: .init(parent: 500_003, startedAt: 13, state: SRUN),
        ]) { shot, entries in
            // `SIGKILL` でも、割り込めない待ちに入っていてすぐには消えない
            if shot.signal != SIGKILL { FakeTable.obedient(shot, &entries) }
        }
        var descendants = try #require(ProcessTree.Descendants(ofOwnChild: 500_001, system: table.system))
        table.change {
            $0[500_001] = nil
            $0[500_002]?.parent = 1
        }
        descendants.strike(until: .now() + 60)
        // 間の親が消え、下の 1 人も離れる
        table.change {
            $0[500_003] = nil
            $0[500_004]?.parent = 1
        }
        let first = table.shots.count
        descendants.strike(until: .now() + 60)
        #expect(
            table.shots.dropFirst(first) == [
                .init(pid: 500_002, signal: SIGSTOP), .init(pid: 500_004, signal: SIGSTOP),
                .init(pid: 500_004, signal: SIGKILL), .init(pid: 500_002, signal: SIGKILL),
            ])
    }

    /// 繋がる先も離れていると、いまの親子関係だけでは上下が分からない。`500_004` と `500_005` が同じグループなら、
    /// 先に `500_005` を撃つと、`500_004` が止まったまま孤児になる (#4371)。
    @Test("離れた子孫は、別の離れた者に繋がっている子孫より先に撃つ")
    func detachedDescendantsAreKilledBeforeThoseUnderAnotherDetachedOne() throws {
        let table = FakeTable(
            [
                500_001: .init(parent: getpid(), startedAt: 10, state: SRUN),
                500_002: .init(parent: 500_001, startedAt: 11, state: SRUN),
                500_003: .init(parent: 500_002, startedAt: 12, state: SRUN),
                500_004: .init(parent: 500_003, startedAt: 13, state: SRUN),
                500_005: .init(parent: 500_002, startedAt: 14, state: SRUN),
            ], react: FakeTable.obedient)
        var descendants = try #require(ProcessTree.Descendants(ofOwnChild: 500_001, system: table.system))
        table.change {
            $0[500_001] = nil
            $0[500_002]?.parent = 1
            $0[500_003] = nil
            $0[500_004]?.parent = 1
        }
        descendants.strike(until: .now() + 60)
        #expect(table.shots.filter { $0.signal == SIGSTOP }.map(\.pid) == [500_002, 500_005, 500_004])
        #expect(table.shots.filter { $0.signal == SIGKILL }.map(\.pid) == [500_004, 500_005, 500_002])
    }

    /// 本物の子の下に、止まりも消えもしない偽の孫が居る表。
    private static func stubbornTable(under root: pid_t) -> FakeTable {
        FakeTable([
            root: .init(parent: getpid(), startedAt: 1, state: SRUN),
            500_001: .init(parent: root, startedAt: 2, state: SRUN),
        ]) { _, _ in }
    }

    /// 撃つ前に全員が止まるのを待つ分が猶予を使い切っても、撃った後に猶予が残る。**手順の時刻は検査が渡す** ので、
    /// 機械の負荷で変わらない (止まらない孫が、待つ上限まで必ず待たせる)。
    @Test("強制終了の猶予は、止まるのを待った分を除いて、撃った後から数える")
    func theGraceIsCountedAfterTheStrike() throws {
        let process = Self.shell("trap '' INT; echo ready; exec /bin/sleep 600", in: try TestScratch.directory("mokume-grace"))
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        _ = output.fileHandleForReading.availableData

        let grace: TimeInterval = 0.05
        let start = DispatchTime.now()
        let table = Self.stubbornTable(under: process.processIdentifier)
        var shutdown = WatchSession.Shutdown(
            process, timeout: 1, stopTimeout: 1, killGrace: grace, interrupting: true, now: start, system: table.system)
        #expect(shutdown.poll(now: start) == .waiting)
        #expect(shutdown.poll(now: start + 1) == .waiting)
        let root = process.processIdentifier
        let asked: [FakeTable.Shot] = [
            .init(pid: root, signal: SIGSTOP), .init(pid: 500_001, signal: SIGSTOP),
            .init(pid: 500_001, signal: SIGTERM), .init(pid: 500_001, signal: SIGCONT),
            .init(pid: root, signal: SIGKILL),
        ]
        #expect(table.shots == asked, "全員を止めてから、孫に後始末をさせ、子を最後に落とす")
        #expect(shutdown.poll(now: start + 1 + grace) == .waiting, "撃つ前に待った分で、猶予が切れた")
        #expect(table.shots == asked, "猶予の中で、もう 1 度撃った")
        #expect(shutdown.poll(now: start + 3600) == .waiting)
        #expect(
            table.shots.dropFirst(asked.count) == [
                .init(pid: 500_001, signal: SIGSTOP), .init(pid: 500_001, signal: SIGKILL),
            ])
        #expect(shutdown.poll(now: start + 3600 + grace) == .waiting, "撃つ前に待った分で、猶予が切れた")
        #expect(shutdown.poll(now: start + 7200) == .finished(.abandoned(pid: root)))
    }

    /// 後始末をする者は新しく子を起こせる。親が先に終わると辿れないので、待つ間も控え直す。
    @Test("孫が後始末の途中で起こした子も、残さない")
    func aChildBornDuringTheCleanupIsNoted() async throws {
        // `SIGINT` を受けて先に終わらない偽の `swift`。`SIGSTOP` で止めておいても、macOS では `SIGINT` で終わる
        let process = Self.shell(
            "trap '' INT; echo ready; exec /bin/sleep 600", in: try TestScratch.directory("mokume-cleanup-born"))
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        _ = output.fileHandleForReading.availableData
        let root = process.processIdentifier
        let table = FakeTable([
            root: .init(parent: getpid(), startedAt: 1, state: SRUN),
            500_001: .init(parent: root, startedAt: 2, state: SRUN),
        ]) { shot, entries in
            FakeTable.obedient(shot, &entries)
            if shot == .init(pid: 500_001, signal: SIGCONT) {
                entries[500_002] = .init(parent: 500_001, startedAt: 3, state: SRUN)
            }
        }

        let grace: TimeInterval = 3600
        let start = DispatchTime.now()
        var shutdown = WatchSession.Shutdown(
            process, timeout: 1, stopTimeout: 1, killGrace: grace, interrupting: true, now: start, system: table.system)
        #expect(shutdown.poll(now: start + 1) == .waiting)
        kill(root, SIGKILL)
        try #require(try await Self.reaches { !process.isRunning })
        #expect(shutdown.poll(now: start + 1) == .waiting)
        table.change {
            $0[500_001] = nil
            $0[500_002]?.parent = 1
        }
        #expect(shutdown.poll(now: start + 1) == .waiting, "後始末の途中で生まれた子を置いて、決着した")
        #expect(shutdown.poll(now: start + 1 + grace * 2) == .finished(.killed))
        #expect(table.shots.suffix(2) == [.init(pid: 500_002, signal: SIGSTOP), .init(pid: 500_002, signal: SIGKILL)])
    }

    @Test("子が終わった後も消えない孫は、猶予を待ってから置いていくと名乗る")
    func aDescendantThatNeverDiesIsAbandonedAfterTheGrace() async throws {
        let process = Self.shell("exec /bin/sleep 600", in: try TestScratch.directory("mokume-sweep"))
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }

        let grace: TimeInterval = 0.05
        let start = DispatchTime.now()
        let table = Self.stubbornTable(under: process.processIdentifier)
        var shutdown = WatchSession.Shutdown(
            process, timeout: 1, stopTimeout: 1, killGrace: grace, interrupting: true, now: start, system: table.system)
        kill(process.processIdentifier, SIGKILL)
        try #require(try await Self.reaches { !process.isRunning })

        #expect(shutdown.poll(now: start) == .waiting)
        #expect(table.shots.map(\.pid) == [500_001, 500_001], "孫だけを、止めてから落とす")
        #expect(shutdown.poll(now: start + grace) == .waiting, "撃つ前に待った分で、猶予が切れた")
        #expect(shutdown.poll(now: start + 3600) == .finished(.abandoned(pid: 500_001)))
    }
}
