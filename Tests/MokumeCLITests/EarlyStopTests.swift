// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import MokumeCore
import MokumeTestSupport
import Synchronization
import Testing

@testable import MokumeCLI

/// 自分の受け口をまだ置いていない間に終わりの合図を受けた道具が、起こした `swift` を子孫ごと止めてから終わる (#4330)。
///
/// 替え玉の子は ``TimedOutDescendantsTests`` と同じ形 (自分のプロセスグループを持つ孫と、その下の曾孫) にする。
@Suite("受け口を置く前の終わりの合図", .signalStateKept)
struct EarlyStopTests {
    private typealias Tree = TimedOutDescendantsTests

    /// 待つ上限 (秒)。合否を決めない安全網。
    private nonisolated static let limit: TimeInterval = 20

    /// 条件が成り立つまで、呼んだ糸を塞いで待つ。
    private nonisolated static func reaches(within limit: TimeInterval = limit, _ condition: () -> Bool) -> Bool {
        let deadline = DispatchTime.now() + limit
        while DispatchTime.now() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return condition()
    }

    /// 番号のファイルが指す者のうち、まだ生きている者の名前。
    private nonisolated static func left(in directory: URL) -> [String] {
        ["go", "grand", "great"].filter { name in
            Tree.writtenPID(in: directory.appendingPathComponent(name)).map {
                Tree.alive($0, namedAnyOf: name == "great" ? ["sleep"] : Tree.shells)
            } ?? false
        }
    }

    /// 検査が落ちても置いていかない。
    private nonisolated static func killLeft(in directory: URL) {
        for name in left(in: directory) {
            if let pid = Tree.writtenPID(in: directory.appendingPathComponent(name)) { kill(pid, SIGKILL) }
        }
    }

    /// 走者のプロセスを道具に見立て、子を待って main が塞がっている間に、別の糸から自分へ合図を撃つ。
    ///
    /// **撃つ回が、合図の知らせと受け口の前後の両方を踏む**: 知らせが先に届いた回も、止めずに待ち続けない。
    @Test(
        "子を待つ間に合図を受けたら、子孫ごと止めてから終わる", arguments: TimedOutDescendantsTests.Door.allCases,
        [SIGINT, SIGTERM, SIGHUP, SIGALRM, SIGQUIT])
    func aSignalStopsTheChildWithItsDescendants(door: TimedOutDescendantsTests.Door, number: Int32) throws {
        let directory = try TestScratch.directory("mokume-early-stop")
        defer { Self.killLeft(in: directory) }
        let kept = SignalState.current()
        defer { kept.restore() }
        signal(number, SIG_DFL)

        let events = Mutex<[String]>([])
        let sent = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            defer { sent.signal() }
            let grown = Self.reaches { Self.left(in: directory).count == 3 }
            // 受け口が無ければ撃たない (走者ごと終わる)。子を落とせば、待っている口は戻る
            guard grown, !Self.isDefault(number) else {
                events.withLock { $0.append(grown ? "受け口が置かれていない" : "子孫が揃わない") }
                return Self.killLeft(in: directory)
            }
            kill(getpid(), number)
            // 止まらなければ、子を待っている口は戻らない。落として、残ったことを合否にする
            guard !Self.reaches(within: 10, { Self.left(in: directory).isEmpty }) else { return }
            events.withLock { $0.append("子孫が残った") }
            Self.killLeft(in: directory)
        }

        let second = directory.appendingPathComponent("second")
        EarlyStop.covering(dying: { received in
            events.withLock { $0.append("合図 \(received) で終わる・残り \(Self.left(in: directory))") }
        }) {
            let script = "echo $$ > \"$3\"; set -m; trap 'exit 130' INT; \(Tree.spawnGrand); wait"
            let unread = door.run(Tree.shell(script, in: directory), running: nil)
            events.withLock { $0.append(unread ? "続き" : "止めた子の答えを読んだ") }
            // 止めると決めた後は、続きが次の子を起こさない
            let next = Process()
            next.executableURL = URL(fileURLWithPath: "/usr/bin/touch")
            next.arguments = [second.path]
            _ = door.run(next, running: nil)
        }
        #expect(sent.wait(timeout: .now() + Self.limit) == .success)
        // 終わるのが先で、子を待っていた糸はその後にしか進まない
        #expect(events.withLock { $0 } == ["合図 \(number) で終わる・残り []", "続き"])
        #expect(!FileManager.default.fileExists(atPath: second.path), "止めた後に次の子を起こした")
        #expect(Self.isDefault(number), "受け口を元へ戻していない")
    }

    private nonisolated static func isDefault(_ number: Int32) -> Bool {
        RunCommand.currentAction(number).__sigaction_u.__sa_handler == nil
    }

    @Test("子が走っていない間に受けた合図でも、1 度だけ、続きへ戻る前に終わる")
    func aSignalWithoutAChildStillEnds() {
        let kept = SignalState.current()
        defer { kept.restore() }
        signal(SIGTERM, SIG_DFL)
        let died = Mutex<[Int32]>([])
        EarlyStop.covering(dying: { received in died.withLock { $0.append(received) } }) {
            kill(getpid(), SIGTERM)
            // 受け口がどの糸で走るかは決まっていない。走る前に区間を出ると、走者が既定の動きで終わる
            #expect(Self.reaches { earlyStopSignal.load(ordering: .relaxed) != 0 })
        }
        #expect(died.withLock { $0 } == [SIGTERM])
        #expect(earlyStopSignal.load(ordering: .relaxed) == 0, "受けた番号が次の区間へ残る")
    }

    @Test("無視で継いだ合図には受け口を置かず、区間を出れば全部が元へ戻る")
    func ignoredSignalsStayIgnored() {
        let kept = SignalState.current()
        defer { kept.restore() }
        for number in WatchCommand.stopSignals { signal(number, SIG_DFL) }
        signal(SIGINT, SIG_IGN)
        let before = StopSignals.snapshot(WatchCommand.stopSignals)
        EarlyStop.covering {
            #expect(StopSignals.isIgnored(RunCommand.currentAction(SIGINT)))
            #expect(!Self.isDefault(SIGTERM))
        }
        #expect(StopSignals.changed(since: before).isEmpty)
        #expect(EarlyStop.running == nil)
    }

    @Test("止めきれなかった回だけ名乗り、置いていった者の番号を添える")
    func onlyTroubledStopsAreAnnounced() throws {
        #expect(EarlyStop.line(for: .terminated) == nil)
        #expect(EarlyStop.line(for: .notRunning) == nil)
        #expect(EarlyStop.line(for: .killed)?.contains("Killed") == true)
        #expect(try #require(EarlyStop.line(for: .abandoned(pid: 4242))).contains("PID 4242"))
    }

    // MARK: - 本物の道具

    private nonisolated final class Anchor {}

    /// この検査の束の隣にある、ビルド済みの道具。
    private nonisolated static let tool: URL? = {
        var candidates = [Bundle(for: Anchor.self).bundleURL.deletingLastPathComponent()]
        candidates += Bundle.allBundles.filter { $0.bundleURL.pathExtension == "xctest" }
            .map { $0.bundleURL.deletingLastPathComponent() }
        return candidates.map { $0.appendingPathComponent("mokume-cli") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }()

    /// 道具の口と、合図を撃つときに待っている `swift` の用。
    nonisolated enum Stage: String {
        case run, watch, render, replay, bundle, mcp
        case doctor
        /// `run` が `swift build` を待っている間。
        case runBuilding
        /// `watch` が、置き場を決めた後に依存の版を読んでいる間。
        case watchReadingVersion

        /// その口で見る段。**口を足したら、ここが組めなくなる** — `swift` を起こす口なら区間で包み、段を足す。
        static func covering(_ verb: Command.Verb) -> [Stage] {
            switch verb {
            case .run: [.run, .runBuilding]
            case .watch: [.watch, .watchReadingVersion]
            case .render: [.render]
            case .replay: [.replay]
            case .bundle: [.bundle]
            case .doctor: [.doctor]
            case .mcp: [.mcp]
            // 道具立てを起こさない
            case .new, .examples, .help, .version: []
            }
        }

        var waitingFor: String {
            switch self {
            case .doctor: "version"
            case .runBuilding: "build"
            case .mcp, .watchReadingVersion: "version-of-dependency"
            default: "dump"
            }
        }

        func arguments(package: String, directory: URL) -> [String] {
            switch self {
            case .run, .watch, .bundle, .doctor, .mcp: [rawValue, package]
            case .runBuilding: ["run", package, "--scratch-path", directory.appendingPathComponent("build").path]
            case .watchReadingVersion: ["watch", package]
            case .render:
                ["render", package, "--fps", "60", "--seconds", "1", "--out", directory.appendingPathComponent("a.mov").path]
            case .replay: ["replay", directory.appendingPathComponent("take.json").path, package]
            }
        }
    }

    /// `PATH` の先頭に置いた偽の `swift` を道具に起こさせ、道具だけに合図を撃つ。**口ごとに区間で包んだかを見る。**
    ///
    /// **main actor の外で待つ。** 道具は、期限 (``DependencyVersion/declarationTimeout`` など) を過ぎた `swift` を
    /// 自分で止める。ほかの検査が main actor を塞いでいる間に期限が来ると、起きていた偽の `swift` を見られない。
    @Test("どの口も、swift を待つ間の合図で swift を子孫ごと残さず、その合図で終わる",
        arguments: Command.Verb.allCases.flatMap(Stage.covering))
    nonisolated func everyCommandStopsItsSwift(stage: Stage) async throws {
        let tool = try #require(Self.tool, "ビルド済みの mokume-cli が検査の束の隣に無い")
        let directory = try TestScratch.directory("mokume-early-stop-tool")
        defer { Self.killLeft(in: directory) }
        let process = Process()
        process.executableURL = tool
        process.arguments = stage.arguments(package: try Self.makeSketch(in: directory).path, directory: directory)
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = directory.path + ":/usr/bin:/bin"
        environment["WAITING_FOR"] = stage.waitingFor
        environment[BuildDirectory.environmentKey] = directory.appendingPathComponent("shared").path
        environment["MOKUME_WORK_DIR"] = nil
        process.environment = environment
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        if stage == .mcp {
            let call = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"reference","arguments":{"name":"api"}}}"#
            try input.fileHandleForWriting.write(contentsOf: Data((call + "\n").utf8))
        }

        try #require(
            try await pollUntil { !process.isRunning || Self.left(in: directory).count == 3 } && process.isRunning,
            "偽の swift を起こさなかった")
        kill(process.processIdentifier, SIGINT)
        try #require(try await pollUntil { !process.isRunning }, "合図で終わらない")
        #expect(Self.left(in: directory).isEmpty, "起こした swift か、その子孫が残っている")
        #expect(process.terminationReason == .uncaughtSignal, "合図で終わったことが、起こした側から見えない")
        #expect(process.terminationStatus == SIGINT)
    }

    /// 糸を手放しながら待つ。**期限は時刻でなく回数で持つ** — ほかの検査が糸を塞いでいる間に時刻の期限が過ぎると、
    /// 1 歩も進めないまま諦める。
    private nonisolated func pollUntil(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<4_000 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    /// 作例と、偽の `swift` (`WAITING_FOR` の用で呼ばれた回だけ、孫と曾孫を起こして待つ) を置く。
    private nonisolated static func makeSketch(in directory: URL) throws -> URL {
        let package = directory.appendingPathComponent("Slow", isDirectory: true)
        let files = [
            "Slow/Package.swift": "// swift-tools-version: 6.0\n",
            "Slow/mokume-app.json": #"{"name":"Slow","identifier":"test.slow","version":"0.1.0"}"#,
            // fork から引いた形。依存の版を読むのに、宣言をもう 1 度読ませる
            "Slow/Package.resolved": """
            {"originHash":"0","version":3,"pins":[{"identity":"fork","kind":"remoteSourceControl",
            "location":"https://example.invalid/fork.git","state":{"revision":"0","version":"0.1.0"}}]}
            """,
            "dump.json": """
            {"name":"Slow","dependencies":[],"targets":[{"name":"Slow","type":"executable"}],
            "products":[{"name":"Slow","targets":["Slow"],"type":{"executable":null}}]}
            """,
            "swift": """
            #!/bin/bash
            here=\(directory.path)
            case "$*" in
              *--version*) asked=version;;
              *--scratch-path*dump-package*) asked=version-of-dependency;;
              *dump-package*) asked=dump;;
              *--show-bin-path*) asked=binpath;;
              build*) asked=build;;
            esac
            if [ "$asked" = "$WAITING_FOR" ]; then
              set -- "$here/grand" "$here/great"
              echo $$ > "$here/go"; set -m; trap 'exit 130' INT; \(Tree.spawnGrand); wait; exit
            fi
            case "$asked" in
              version) echo "Apple Swift version 6.4";;
              dump | version-of-dependency) cat "$here/dump.json";;
              # 作例の隣を答えない — 道具は、ここにある前の `Slow` を消してから組む
              binpath) echo "$here/products";;
            esac
            """,
        ]
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        for (path, text) in files {
            try Data(text.utf8).write(to: directory.appendingPathComponent(path))
        }
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: directory.appendingPathComponent("swift").path)
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Schemas/examples/replay-record.json")
        try FileManager.default.copyItem(at: sample, to: directory.appendingPathComponent("take.json"))
        return package
    }
}
