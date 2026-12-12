// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCLI

/// 期限で殺した子の子孫を残さない (#4241)。
///
/// `swift package dump-package` は宣言の評価を自分のプロセスグループを持つ孫として起こすので、直接の子だけを撃つと
/// 孫は launchd に付け替えられて残る。**替え玉の子で同じ形を作る**: `set -m` (ジョブ制御) の下で起こした孫は
/// 自分のプロセスグループを持ち、その下に曾孫を置く。検査は実物の `swift` を起こさない。
@Suite("期限で殺した子の子孫")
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

    private static func pid(in file: URL) throws -> pid_t {
        let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return try #require(pid_t(text), "番号が読めない: \(text)")
    }

    /// 期限で殺した後の子孫を見る。検査が落ちても子孫を置いていかない (見つけた番号だけを後で撃つ)。
    private static func expectNoDescendantsLeft(
        killingWith ask: (Process) -> Void, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let directory = try TestScratch.directory("mokume-timed-out-descendants")
        let process = treeProcess(writingTo: directory)
        ask(process)
        let grandFile = directory.appendingPathComponent("grand")
        let greatFile = directory.appendingPathComponent("great")
        let grand = try pid(in: grandFile)
        let great = try pid(in: greatFile)
        defer {
            if alive(grand, namedAnyOf: shells) { kill(grand, SIGKILL) }
            if alive(great, namedAnyOf: ["sleep"]) { kill(great, SIGKILL) }
        }
        #expect(!process.isRunning, "期限を越えた子が残っている", sourceLocation: sourceLocation)
        #expect(!alive(grand, namedAnyOf: shells), "子が起こした孫 (別のプロセスグループ) が残っている", sourceLocation: sourceLocation)
        #expect(!alive(great, namedAnyOf: ["sleep"]), "孫が起こした曾孫が残っている", sourceLocation: sourceLocation)
    }

    /// 子孫が番号を書き終えるまでの余裕を持たせた期限。**合否は期限の長さで決めない** — 書き終えていなければ
    /// 番号が読めずに落ちるだけで、残ったかどうかの判定は期限に依らない。
    private static let timeout: TimeInterval = 3

    @Test("依存の木・宣言の問いは、期限で殺した子の孫と曾孫を残さない")
    func askLeavesNoDescendants() throws {
        try Self.expectNoDescendantsLeft { process in
            #expect(BundleCommand.ask(process, timeout: Self.timeout).status == BundleCommand.unansweredStatus)
        }
    }

    @Test("道具立ての聞き直しは、期限で殺した子の孫と曾孫を残さない")
    func toolchainRunLeavesNoDescendants() throws {
        try Self.expectNoDescendantsLeft { process in
            // `Toolchain.run` は子を自分で作るので、同じ引数で起こさせる
            #expect(
                Toolchain.run(
                    process.executableURL!, process.arguments ?? [], environment: nil, in: nil,
                    timeout: Self.timeout) == nil)
        }
    }
}
