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
}
