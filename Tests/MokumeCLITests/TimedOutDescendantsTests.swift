// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import MokumeTestSupport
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

        func run(_ process: Process, running: RunningBuild) {
            switch self {
            case .capture:
                _ = try? RunCommand.capture(process, capturing: true, errors: .discard, running: running)
            case .ask:
                _ = BundleCommand.ask(process, timeout: 600, running: running)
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

    /// 条件が成り立つまで待つ。**待つ側が期限を持つ。**
    private static func reaches(_ condition: () -> Bool) async throws -> Bool {
        let deadline = DispatchTime.now() + 60
        while !condition(), DispatchTime.now() < deadline { try await Task.sleep(for: .milliseconds(5)) }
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

    /// 手順を決着まで進める。**待つ側が期限を持つ。**
    private static func finish(_ shutdown: inout WatchSession.Shutdown) async throws -> WatchSession.StopOutcome? {
        let deadline = DispatchTime.now() + 120
        while DispatchTime.now() < deadline {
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
        let returned = WatchOffMainTests.Flag()
        // 並行プールの糸を塞がないように、専用の糸で待たせる
        Thread.detachNewThread {
            let process = Self.shell("set -m; trap 'exit 130' INT; \(Self.spawnGrand); wait", in: directory)
            door.run(process, running: running)
            returned.raise()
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
        #expect(try await Self.reaches { returned.isRaised }, "起こした口が戻らない")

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

    /// 宣言が変わった回の作り直しは、置き場を導き直すところ (``RunCommand/context(in:invocation:running:environment:home:announce:resolver:afterReading:)``)
    /// から始まる。掴まずに起こすと、止める口はその子を知らない。
    @Test("置き場を導き直す子も、止める口が掴む")
    func theChildrenOfTheResolutionAreHeld() throws {
        let running = RunningBuild()
        _ = running.stop()
        // 掴まれている口は、止めると決めた後に子を起こさない
        let directory = try TestScratch.directory("mokume-stopped-resolution")
        #expect(throws: CommandFailure.rebuildStopped) {
            try RunCommand.context(
                in: directory, invocation: Invocation(place: directory.path), running: running,
                resolver: { _, _ in }, afterReading: { _ in })
        }
        RunCommand.launchResolve(["package", "init", "--type", "empty"], in: directory, running: running)
        #expect(
            !FileManager.default.fileExists(atPath: directory.appendingPathComponent("Package.swift").path),
            "止めると決めた後に、依存の解決の子を起こした")
    }
}
