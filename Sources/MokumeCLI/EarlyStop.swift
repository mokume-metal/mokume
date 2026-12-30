// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import MokumeCore
import Synchronization

/// ``EarlyStop`` が受けた終わりの合図の番号。**受けていなければ 0。** 受け口 (C の関数) から書く。
nonisolated let earlyStopSignal = Atomic<Int32>(0)

/// 終わりの合図を受けたら、走っている `swift` を子孫ごと止めてから、同じ合図で終わる (#4330)。
///
/// **合図を自分で受ける口がまだ無い間に使う。** 子は自分のプロセスグループを持つので、端末の Control + C は道具にしか
/// 届かない。既定のままだと道具だけが終わり、`swift` と、`swift` が起こした宣言の評価やコンパイルが launchd に
/// 付け替えられて残る。`run`・`render`・`replay` はスケッチを起こすまで、`watch` は自分の受け口を置くまで、
/// `bundle`・`doctor`・`mcp` は終わりまでを ``covering(_:dying:_:)`` で包む。
///
/// **止め方は見張りが作り直しを止める手順 (``WatchSession/Shutdown``) と同じ。** 応えない子が居ても、終わるまでの
/// 上限はその手順が持つ。
nonisolated enum EarlyStop {
    /// いまの区間が、起こした子を掴ませる先。区間の外では `nil`。
    ///
    /// 子を起こして待つ口 (``RunCommand/capture(_:capturing:errors:running:progress:)``・
    /// ``BundleCommand/ask(_:timeout:running:)``・``Toolchain/run(_:_:environment:in:timeout:running:)``) は、掴む先を
    /// 渡されなければこれを使う。引数で運ぶと、渡し忘れた口の子だけが残る。**別の糸で起こす子には届かない。**
    @TaskLocal static var running: RunningBuild?

    /// `body` を走らせる間、終わりの合図を受ける。無視で継いだ合図には受け口を置かない (背面の起動・`nohup` の約束)。
    ///
    /// - Parameters:
    ///   - running: 起こした子を掴む先。呼び手が自分の掴み先を子に渡すなら、同じものを渡す。
    ///   - dying: 子を止め終えた後の終わり方。**検査が、走者を終わらせずに受けた合図を見るために渡せる形にしてある。**
    ///     戻れば `body` の続きが走る。
    static func covering<Value, Failure: Error>(
        _ running: RunningBuild = RunningBuild(), dying: @escaping @Sendable (Int32) -> Void = { die(by: $0) },
        _ body: () throws(Failure) -> Value
    ) throws(Failure) -> Value {
        let watch = Watch(running: running, dying: dying)
        defer { watch.end() }
        return try $running.withValue(running) { Result { () throws(Failure) in try body() } }.get()
    }

    /// 止めた結果のうち、人が知るべきもの (期限に掛かった) を名乗る行。素直に終わった回は `nil`。
    ///
    /// 止めたのは `swift` かその子孫、`codesign` なので、スケッチとは言わない。
    static func line(for outcome: WatchSession.StopOutcome) -> String? {
        switch outcome {
        case .notRunning, .terminated: nil
        case .killed: "Killed the command this was waiting for (it did not answer SIGINT)"
        case .abandoned(let pid):
            "The command this was waiting for outlived being killed (PID \(pid)) and has to be brought down by hand"
        }
    }

    /// 受けた合図で自分を終わらせる。**`exit` で番号を返す形にしない** — 起こしたシェルのスクリプトは、子が合図で
    /// 終わったのを見て自分も止まる。
    static func die(by number: Int32) -> Never {
        signal(number, SIG_DFL)
        kill(getpid(), number)
        // 合図は別の糸へ届くので、終わるまで進まない。合図を遮ったまま起こされていれば届かない
        Thread.sleep(forTimeInterval: 1)
        _exit(128 + number)
    }

    /// 1 つの区間の受け口。
    ///
    /// **受け口の中では番号を書くだけにする。** 止める手順は async-signal-safe でなく、呼んだ糸は子を待って塞がって
    /// いるので、合図の知らせ (`DispatchSource`) を受けた ``queue`` で進める。
    ///
    /// **`@unchecked Sendable` の根拠は ``queue`` である。** 書き換わる `settled` は、この待ち行列の上でだけ触る。
    private final class Watch: @unchecked Sendable {
        private let queue = DispatchQueue(label: "mokume.early-stop", qos: .userInitiated)
        private let running: RunningBuild
        private let dying: @Sendable (Int32) -> Void
        private var replaced: [(number: Int32, previous: sigaction)] = []
        private var sources: [any DispatchSourceSignal] = []
        private var settled = false

        init(running: RunningBuild, dying: @escaping @Sendable (Int32) -> Void) {
            self.running = running
            self.dying = dying
            earlyStopSignal.store(0, ordering: .relaxed)
            running.holdWhenStopped { [weak self] in self?.settle() }
            for number in WatchCommand.stopSignals {
                let previous = RunCommand.currentAction(number)
                guard !StopSignals.isIgnored(previous) else { continue }
                var action = sigaction()
                action.__sigaction_u.__sa_handler = { earlyStopSignal.store($0, ordering: .relaxed) }
                action.sa_flags = SA_RESTART
                sigaction(number, &action, nil)
                replaced.append((number, previous))
                let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
                // **番号は知らせの側でも書く。** 知らせは、受け口が番号を書くより先に届くことがある
                source.setEventHandler { [weak self] in
                    earlyStopSignal.store(number, ordering: .relaxed)
                    self?.stopIfAsked()
                }
                // 知らせの登録は遅れて済む。受け口を置いてからそれまでに届いた合図を、ここで拾う
                source.setRegistrationHandler { [weak self] in self?.stopIfAsked() }
                source.resume()
                sources.append(source)
            }
        }

        /// 受け口を元へ戻す。**合図を受けていれば、止め終えるまで戻らない** — 先に戻すと、`body` の続きが子を残して
        /// 道具を終わらせるか、2 つ目の合図が止める途中の道具を終わらせる。
        ///
        /// 戻した後に届いた合図は元の動きに従い、戻す前に受けた合図は番号が残っている。どちらでもない合図は無いので、
        /// 番号を見た後は、遅れて届く知らせを捨てる (``settled``)。
        func end() {
            if earlyStopSignal.load(ordering: .relaxed) == 0 { StopSignals.restore(replaced) }
            queue.sync {
                stopIfAsked()
                settled = true
            }
            StopSignals.restore(replaced)
            for source in sources { source.cancel() }
            running.holdWhenStopped(nil)
            earlyStopSignal.store(0, ordering: .relaxed)
        }

        private func settle() { queue.sync { stopIfAsked() } }

        /// 合図を受けていれば、走っている子を止めて終わる。2 度目からは何もしない。
        private func stopIfAsked() {
            let number = earlyStopSignal.load(ordering: .relaxed)
            guard number != 0, !settled else { return }
            settled = true
            if let child = running.stop(), child.isRunning {
                var shutdown = WatchSession.Shutdown(
                    child, timeout: WatchSession.defaultStopTimeout, stopTimeout: WatchSession.defaultStopTimeout,
                    killGrace: WatchSession.killGrace, interrupting: true)
                if let line = EarlyStop.line(for: shutdown.run()) {
                    FileHandle.standardError.write(Data((line + "\n").utf8))
                }
            }
            dying(number)
        }
    }
}
