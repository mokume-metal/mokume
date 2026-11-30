// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import MokumeTestSupport
import Synchronization
import Testing
import mokume

@testable import MokumeCLI
@testable import MokumeMac

@Suite("保存したら作り直して差し替える", .signalStateKept)
struct WatchSessionTests {
    /// 強制終了した後に、回収をこの秒数まで待つ (``WatchSession/killGrace`` として渡す)。
    ///
    /// 回収は Foundation 側の別スレッドで進み、負荷で本番の 0.5 秒を越えると `.abandoned` に倒れる。
    /// **`.killed` を期待する検査が見たいのは強制終了まで進んだこと** で、回収の速さではない。負荷の遅れでは
    /// 切れず、回収が本当に来ないときだけ越える桁にする。越えたら `.abandoned` に倒れて `== .killed` が赤になる
    /// = 回収が来なかったと読める。猶予が尽きたら `.abandoned` と名乗る本番の約束は、この検査では見ない
    static let reapDeadline: TimeInterval = 60

    /// 差し替えた外側の記録。
    @MainActor
    final class Recorder {
        var stamp: String? = "aaa"
        var buildStatus: Int32 = 0
        var buildOutput = "Build complete!"
        var clock: Double = 0
        var builds = 0
        var launches = 0
        var stampsGivenToChildren: [String?] = []
        /// 子へ渡した速さの名乗り。**渡さないと決めたときは nil であること**を見る
        var ratesGivenToChildren: [String?] = []
        /// 作り直しを頼まれた場所。**パッケージの場所であることを見る** (#331)
        var builtIn: [URL] = []
        /// 作り直しに入ったところ。**名乗りとの順序**を見るために要る。
        var onBuild: () -> Void = {}
        /// 走らせるものが建ったか。**通ったのに建っていない回**を作れるようにしてある。
        var productBuilt = true
        /// その回が探した product の名前。**土台が持つ名前とは別に置ける** — 宣言が
        /// 変わった回に、どちらの名前で名乗るかを見るため (#1067)。
        var product: String? = "sketch"
        /// 宣言を読み直したときに道具立てが答えなかった理由 (#2575)。
        var declarationFailure: CommandFailure?
        /// 作り直しの最中に待たせる口。**既定は何もしない。**
        ///
        /// 作り直しが main actor を離れたかどうかは、**離れている間に別の仕事が進むか**
        /// でしか見えない (#834)。ここで待たせて、その隙に main actor の仕事を積む。
        var whileBuilding: () async -> Void = {}
        /// 世代を取る最中に待たせる口。**既定は何もしない。** 使い方は ``whileBuilding`` と
        /// 同じで、世代を待つ間に main actor が空くかを見る (#2518)。
        var whileStamping: () async -> Void = {}
        /// 世代を取った回数。**待っている間の巡回が読みを重ねないこと**を見る (#2518)。
        var stampings = 0
        /// 作り直しを起こせなかったことにする誤り。**立っていれば、作り直しは投げる。**
        var failure: CommandFailure?
        /// 起こしたことにする子を返すか。**既定は返さない** (起こせなかった回になる)。
        ///
        /// 返すのは走らせていない `Process` である — 新しい絵が出るまでを測るのは子が居る回
        /// だけなので、居ることにだけ要る (#930)。
        var launchesChild = false
        /// 起こせなかった回に投げる誤り。**理由が記録と端末に載るか**を見る (#2521)。
        var launchFailure = CommandFailure.cannotLaunch(
            tool: "sketch", place: "/stub", reason: "the stub starts nothing")

        func hooks() -> WatchSession.Hooks {
            WatchSession.Hooks(
                rebuild: { directory throws(CommandFailure) in
                    self.onBuild()
                    self.builds += 1
                    self.builtIn.append(directory)
                    await self.whileBuilding()
                    if let failure = self.failure { throw failure }
                    // 作り直しには時間がかかる。刻む対象なので時計を進める
                    self.clock += 0.5
                    let bin = directory.appendingPathComponent("bin")
                    return RunCommand.Rebuilt(
                        status: self.buildStatus, output: self.buildOutput,
                        executable: self.productBuilt ? bin : nil, binPath: directory,
                        product: self.product, declarationFailure: self.declarationFailure)
                },
                launch: { _, _, stamp, rate throws(CommandFailure) in
                    self.launches += 1
                    self.stampsGivenToChildren.append(stamp)
                    self.ratesGivenToChildren.append(rate)
                    self.clock += 0.03
                    guard self.launchesChild else { throw self.launchFailure }
                    return Process()
                },
                now: { self.clock },
                stamp: { _ in
                    self.stampings += 1
                    await self.whileStamping()
                    return self.stamp
                })
        }
    }

    /// **人が見ている前でだけ足す。** 見張りを打った人には速さが要るが、機械が読む経路の
    /// 出力は 1 バイトも変えない ([ADR-0029] 決定 5 の 2 番目)。
    @Test("名乗ると決めた見張りは、構成の名前を子へ渡す")
    func aReportingSessionHandsTheConfigurationToTheChild() async throws {
        let recorder = Recorder()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(configuration: "release"), reportsRate: true,
            hooks: recorder.hooks())

        let report = await session.start()
        #expect(recorder.ratesGivenToChildren == ["release"])
        // **名乗りは 1 つの値から出る。** 子へ渡す名前と記録の名前が別々に決まると、
        // 読み手はどちらが実体か判定できない (#680)
        #expect(report.configuration == "release")
    }

    /// **選ばれていなければ道具立ての既定に任せ、名乗りだけ既定の名前を使う。**
    /// ここで `-c debug` と書き固めると、道具立てが既定を変えた日に黙ってずれる。
    @Test("構成が選ばれていなければ、道具立てへ渡す指定を持たない")
    func leavesTheDefaultConfigurationToTheToolchain() throws {
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: Recorder().hooks())
        #expect(session.context.configuration == nil)
        #expect(session.context.configurationName == RunCommand.toolchainDefaultConfigurationName)
        #expect(RunCommand.configurationArguments(session.context.configuration).isEmpty)
    }

    /// **始めることを、始める前に言う。** 作り直しはこの流れを塞ぐので、後から言うと
    /// 待っている間が無言になり、「見張れていない」と読まれる ([#695](https://github.com/mokume-metal/mokume/issues/695))。
    @Test("作り直しは、始める前に名乗る")
    func announcesBeforeItRebuilds() async throws {
        let recorder = Recorder()
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        var events: [String] = []
        session.willRebuild = { events.append($0 ? "初回を始める" : "変更で始める") }
        recorder.onBuild = { events.append("作り直す") }

        await session.start()
        recorder.stamp = "bbb"
        await session.tick()

        #expect(events == ["初回を始める", "作り直す", "変更で始める", "作り直す"])
    }

    /// **段数は組み立ての最中にだけ届く** (#4121)。終わった回の段数が遅れて届いても、1 枚目を待つ間や
    /// 次の回の表示に持ち越さない。終わりには `nil` で消させる。
    @Test("組み立ての段数は、組み立ての最中にだけ届き、終わりに消える")
    func buildProgressReachesOnlyWhileBuilding() async throws {
        let recorder = Recorder()
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        var seen: [BuildProgress?] = []
        session.buildProgressed = { seen.append($0) }
        recorder.onBuild = {
            session.receiveBuildProgress(BuildProgress(done: 1, total: 3))
            session.receiveBuildProgress(BuildProgress(done: 3, total: 5))
        }

        await session.start()
        // 組み立てが終わった後に届いた段数
        session.receiveBuildProgress(BuildProgress(done: 5, total: 5))

        #expect(
            seen == [BuildProgress(done: 1, total: 3), BuildProgress(done: 3, total: 5), nil])
    }

    /// 組み立てが通らなかった回も、段数を残さない。
    @Test("組み立てが失敗しても、段数は消える")
    func buildProgressClearsAfterAFailedBuild() async throws {
        let recorder = Recorder()
        recorder.buildStatus = 1
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        var seen: [BuildProgress?] = []
        session.buildProgressed = { seen.append($0) }
        recorder.onBuild = { session.receiveBuildProgress(BuildProgress(done: 2, total: 9)) }

        await session.start()

        #expect(seen == [BuildProgress(done: 2, total: 9), nil])
    }

    /// **名乗らないのが既定。** MCP サーバはスケッチを起こさないが、口の側が何も渡さなければ
    /// 何も起きないことを、ここで固定しておく。
    @Test("名乗りを渡さなければ、何も起きない")
    func staysSilentWithoutAListener() async throws {
        let recorder = Recorder()
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        await session.start()
        #expect(recorder.builds == 1)
    }

    private func makeDirectory() throws -> URL {
        let url = try TestScratch.directory("mokume-watch")
        return url
    }

    /// **通ったことと、走らせるものが在ることは別である。**
    ///
    /// かつてここは分かれていなかった — 実行ファイルを解決できなかった回も `ok: true` で
    /// 記録され、症状は「保存した → 作り直したと出た → 絵が止まっている」で、**記録の
    /// どこにも理由が出なかった** ([#1066](https://github.com/mokume-metal/mokume/issues/1066))。
    /// 置き場を共有すると、他のプロセスが実行ファイルを消した瞬間にこれを踏める。
    @Test("作り直しは通ったのに建っていない回は、成功として記録しない")
    func aRebuildThatBuiltNothingIsNotRecordedAsSuccess() async throws {
        let recorder = Recorder()
        recorder.productBuilt = false
        recorder.product = "hello"
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(product: "hello"),
            hooks: recorder.hooks())

        let report = await session.start()
        #expect(!report.ok, "建っていない回を成功として記録している")
        #expect(!report.launched)
        #expect(recorder.launches == 0, "走らせるものが無いのに起こそうとしている")
        // **記録に理由が出る。** 終了コードは 0 なので、それだけでは読み手に何も届かない
        #expect(report.output.contains("hello"))
        #expect(report.output.contains("was never built"))
        #expect(report.summary.contains("Build failed"))
        // 走っているものは落とさない (作り直しの失敗と同じ扱い)
        #expect(report.timings.relaunchMs == nil)
    }

    /// **名乗る名前は、その回が探したものである。**
    ///
    /// 見張りは宣言が変わった回に土台を導き直すので (``BuildResolver``)、始めたときの
    /// 名前を持ち回ると、`Package.swift` で product を改名した回に**前の名前**で
    /// 「建っていない」と言うことになる — 手元では `probe` を `probe-renamed` に改名した
    /// 回に「The build succeeded, but probe was never built」と出て、実際には
    /// `probe-renamed` が建っていた ([#1067](https://github.com/mokume-metal/mokume/issues/1067))。
    @Test("宣言が変わった回は、その回の product の名前で名乗る")
    func anUnbuiltProductIsNamedAsThisRebuildSawIt() async throws {
        let recorder = Recorder()
        recorder.productBuilt = false
        // 始めたときの宣言は "sketch"、この回に導き直した宣言は "renamed"
        recorder.product = "renamed"
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(product: "sketch"),
            hooks: recorder.hooks())

        let report = await session.start()
        #expect(report.output.contains("renamed"), "改名した先の名前で名乗っていない")
        #expect(!report.output.contains("sketch"), "始めたときの名前を持ち回っている")
    }

    /// 起こせなかったことも記録に出る。**作り直しの失敗とは別の状態**である。
    @Test("建ったのに起こせなかった回は、そう名乗る")
    func aRebuildThatCouldNotLaunchSaysSo() async throws {
        let recorder = Recorder()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())

        // Recorder の launch は既定で起こせない (理由を投げる)
        let report = await session.start()
        #expect(report.ok, "作り直し自体は通っている")
        #expect(!report.launched)
        #expect(report.summary.contains("could not start it"))
    }

    /// **起こせなかった理由を捨てない** ([#2521](https://github.com/mokume-metal/mokume/issues/2521))。
    /// `launched: false` だけでは、場所が消えたのか実行できないのかを誰も読めない — 理由は
    /// 本文の頭に置き、作り直しの出力はその後に続ける (建っていない回と同じ形)。
    @Test("建ったのに起こせなかった回は、起こせなかった理由を記録の本文の頭に載せる")
    func aLaunchFailureLeadsTheRecordedOutput() async throws {
        let recorder = Recorder()
        let directory = try makeDirectory()
        recorder.launchFailure = .placeUnusable(
            tool: "sketch", place: "/gone", presence: .missing)
        let session = WatchSession(
            directory: directory, context: testContext(), hooks: recorder.hooks())

        let report = await session.start()
        let reason = recorder.launchFailure.message
        #expect(report.output == reason + "\n\n" + recorder.buildOutput)

        let data = try Data(
            contentsOf: directory.appendingPathComponent(".mokume/build/status.json"))
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(decoded?["output"] as? String == report.output, "区画の記録に理由が載っていない")
        #expect(decoded?["launched"] as? Bool == false)
        #expect(decoded?["ok"] as? Bool == true)

        // 端末には、要約の次の行に理由だけが出る — 作り直しの出力は流さない
        let lines = WatchCommand.reportLines(
            report, holdingPrevious: session.keepsPreviousRunning)
        #expect(lines == [report.summary, reason], "\(lines)")
        #expect(report.summary.hasPrefix("Rebuilt, but could not start it: "))
        // ウィンドウの無い見張りは起こす前に止めるので、前の版は走っていない
        #expect(!session.keepsPreviousRunning)
    }

    /// **端末には理由だけを出す** (#2521 の反証)。作り直しは通っているので、`swift build` の
    /// 出力 (`[n/m] Compiling…`) を流しても読む人のすることは変わらない。理由が複数行でも
    /// 最初の空行までを出す。
    @Test("起こせなかった回の端末には、複数行の理由まで出して作り直しの出力は流さない")
    func theTerminalShowsOnlyTheReason() async throws {
        let recorder = Recorder()
        recorder.buildOutput = "[1/3] Compiling app main.swift\n[3/3] Linking sketch\nBuild complete!"
        // 2 行の理由
        recorder.launchFailure = .placeUnusable(tool: "sketch", place: "/gone", presence: .missing)
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())

        let report = await session.start()
        let reason = recorder.launchFailure.message
        #expect(reason.contains("\n"), "理由が 1 行では、複数行の区切りを確かめられない")
        #expect(report.notStartedReason == reason)
        let lines = WatchCommand.reportLines(report, holdingPrevious: false)
        #expect(lines == [report.summary, reason])
        #expect(!lines.joined().contains("Compiling"), "作り直しの出力を端末へ流した")
    }

    /// **ウィンドウのある見張りは、起こせなかった回も前の版を走らせ続ける** (#2521 の反証)。前の世代を
    /// 退役待ちへ残してから起こすので、端末は「前の版のまま待つ」と名乗る。ウィンドウの無い見張りは
    /// 起こす前に止めるので名乗らない。
    @Test(
        "起こせなかった回は、前の版が走り続けているときだけ前の版のまま待つと名乗る",
        arguments: [true, false])
    func aLaunchFailureHoldsThePreviousOnlyWhenItRuns(overlapping: Bool) async throws {
        let recorder = Recorder()
        let previous = Process()
        previous.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        previous.arguments = ["-f", "/dev/null"]
        // **待つ側が期限を持つ。** 残ったら殺す
        defer { if previous.isRunning { kill(previous.processIdentifier, SIGKILL) } }
        var hooks = recorder.hooks()
        var launches = 0
        hooks.launch = { _, _, _, _ throws(CommandFailure) in
            launches += 1
            guard launches == 1 else { throw recorder.launchFailure }
            do { try previous.run() } catch { throw .cannotLaunch(tool: "sleep", place: "", reason: "\(error)") }
            return previous
        }
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: hooks, stopTimeout: 1)
        session.overlapsGenerations = overlapping
        #expect(await session.start().launched)

        recorder.stamp = "bbb"
        let report = try #require(await session.tick())
        #expect(!report.launched)
        #expect(session.keepsPreviousRunning == overlapping)
        #expect(previous.isRunning == overlapping, "ウィンドウの有無で前の版の扱いが変わっていない")
        let lines = WatchCommand.reportLines(report, holdingPrevious: session.keepsPreviousRunning)
        #expect(lines.contains(WatchCommand.holdingLine) == overlapping, "\(lines)")
        await session.end()
    }

    /// **作り直しは通ったが、成果物に実行ビットが無い** (#2521 の反証)。作り直しは実行できる
    /// ものだけを「建った」と返すので、ここは起こす口まで届かず「建っていない」へ落ちていた。
    /// 作り直しの戻り (``RunCommand/Rebuilt``) から記録と端末までを通して見る。
    @Test("在るのに実行できない成果物は、建っていないではなく起こせないと名乗り、前の版を落とさない")
    func anUnrunnableProductIsNotCalledUnbuilt() async throws {
        let recorder = Recorder()
        let directory = try makeDirectory()
        let session = WatchSession(
            directory: directory, context: testContext(), hooks: recorder.hooks())
        recorder.launchesChild = true
        await session.start()

        // Recorder は「建っていない」ときに置き場 (= directory) と product を返す
        recorder.productBuilt = false
        let product = directory.appendingPathComponent("sketch")
        try "#!/bin/sh\nexit 0\n".write(to: product, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: product.path)
        recorder.stamp = "bbb"
        let report = try #require(await session.tick())

        let reason = CommandFailure.cannotLaunch(
            tool: "sketch", place: directory.path,
            reason: "\(product.path) is not executable (Permission denied)"
        ).message
        #expect(report.ok, "作り直しは通っている")
        #expect(!report.launched)
        #expect(report.output == reason + "\n\n" + recorder.buildOutput)
        #expect(!report.output.contains("was never built"), "在るものを建っていないと言った")
        #expect(recorder.launches == 1, "起こせないと分かっているのに差し替えに入った")
        #expect(session.child != nil, "前の版を落とした")
        #expect(WatchCommand.reportLines(report, holdingPrevious: false) == [report.summary, reason])

        // 裏側: 本当に無ければ、いままでどおり「建っていない」
        try FileManager.default.removeItem(at: product)
        recorder.stamp = "ccc"
        let unbuilt = try #require(await session.tick())
        #expect(!unbuilt.ok)
        #expect(unbuilt.output.contains("was never built"))
    }

    /// **作り直しの後に宣言を読み直して道具立てが答えなかった回を、「Package.swift を見よ」と
    /// 言わない** (#2575)。`product == nil` が「宣言に実行ファイルが無い」と「道具立てが答えなかった」を
    /// 混ぜていた。理由があれば記録の本文の頭にそれを名乗り、無ければ従来どおり。
    @Test("宣言を読み直せなかった回は、Package.swift を指さず、道具立てが答えなかったと名乗る")
    func anUnansweredDeclarationIsNotAMissingProduct() async throws {
        let recorder = Recorder()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        await session.start()

        let failure = CommandFailure.toolchainFailed(
            command: "swift package dump-package", status: 1)
        recorder.productBuilt = false
        recorder.product = nil
        recorder.declarationFailure = failure
        recorder.stamp = "bbb"
        let report = try #require(await session.tick())
        #expect(!report.ok)
        #expect(report.output.hasPrefix(failure.message + "\n\n"), "理由が本文の頭に無い")
        #expect(!report.output.contains("Package.swift"))

        // 裏側: 理由が無ければ (宣言に実行ファイルが無い)、いままでどおり
        recorder.declarationFailure = nil
        recorder.stamp = "ccc"
        let plain = try #require(await session.tick())
        #expect(plain.output.contains("Cannot find anything to run"))
        #expect(plain.output.contains("Package.swift"))
    }

    /// **`launched: false` の口はどれも理由を名乗る** (#2521)。終われと言われた後に作り直しが
    /// 通った回は、起こさないと決めたのは見張りの側で、本文にその 1 行が無いと起こせなかった回と
    /// 見分けが付かない。
    @Test("終われと言われた後で起こさなかった回は、そう名乗る")
    func aSkippedLaunchAfterStopSaysWhy() async throws {
        let recorder = Recorder()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        // **作り直しの最中に言われる。** 始める前に言われた回は作り直しそのものを始めない
        recorder.whileBuilding = { session.noteStopRequested() }

        let report = await session.start()
        #expect(recorder.builds == 1)
        #expect(report.ok)
        #expect(!report.launched)
        #expect(recorder.launches == 0)
        #expect(report.output == WatchSession.stopRequestedNotice + "\n\n" + recorder.buildOutput)
        // **要約も本文と同じことを言う** (#2521 の反証)。「起こせなかった」と言うと本文の頭と食い違う
        #expect(report.summary.hasPrefix("Rebuilt, not started because watching was ending: "))
        #expect(!report.summary.contains("could not start"))
        let lines = WatchCommand.reportLines(report, holdingPrevious: session.keepsPreviousRunning)
        #expect(lines == [report.summary, WatchSession.stopRequestedNotice])
    }

    /// **本物の起こす口が、在処と原因を名乗る** (#2521)。替え玉の検査は投げる形なので、`live` の
    /// 側で `try?` に戻っても緑のままになる — ここでは本物の `Process` を起こせない形で起こす。
    @Test("本物の起こす口は、起こせなかった在処と原因を投げる")
    func theLiveLaunchThrowsWhereAndWhy() throws {
        let directory = try TestScratch.directory("mokume-unlaunchable")
        defer { try? FileManager.default.removeItem(at: directory) }
        let hooks = WatchSession.Hooks.live(in: directory, invocation: Invocation())

        // 実行ビットを外した実行ファイル。`Process.run()` は「無い」と投げるが、在る
        let executable = directory.appendingPathComponent("sketch")
        try "#!/bin/sh\nexit 0\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: executable.path)
        #expect(
            throws: CommandFailure.cannotLaunch(
                tool: "sketch", place: directory.path,
                reason: "\(executable.path) is not executable (Permission denied)")
        ) {
            try hooks.launch(executable, directory, nil, nil)
        }

        // 見張りの途中で消えた場所
        let gone = directory.appendingPathComponent("gone", isDirectory: true)
        #expect(
            throws: CommandFailure.placeUnusable(tool: "sketch", place: gone.path, presence: .missing)
        ) {
            try hooks.launch(executable, gone, nil, nil)
        }

        // 走らせるものが無い (裏側。いままでどおり)
        let absent = directory.appendingPathComponent("absent")
        #expect(throws: CommandFailure.executableVanished(path: absent.path)) {
            try hooks.launch(absent, directory, nil, nil)
        }
    }

    @Test("最初の 1 回は、変化を待たずに作って走らせる")
    func buildsOnceAtTheStart() async throws {
        let recorder = Recorder()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())

        let report = await session.start()
        #expect(recorder.builds == 1)
        #expect(recorder.launches == 1)
        // 名乗ると決めていない見張りは、子へ速さの名乗りを渡さない (MCP サーバの側の既定)
        #expect(recorder.ratesGivenToChildren == [nil])
        #expect(report.ok)
        // 最初の 1 回は「保存から気付くまで」が無い
        #expect(report.timings.detectMs == nil)
        #expect(report.timings.buildMs > 0)
        #expect(report.timings.relaunchMs != nil)
    }

    @Test("変わっていなければ何もしない")
    func staysIdleWhenNothingChanged() async throws {
        let recorder = Recorder()
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        await session.start()

        #expect(await session.tick() == nil)
        #expect(await session.tick() == nil)
        #expect(recorder.builds == 1)
        #expect(recorder.launches == 1)
    }

    @Test("変わったら作り直して差し替え、所要時間を 3 つに分けて出す")
    func rebuildsAndReplacesOnChange() async throws {
        let recorder = Recorder()
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        await session.start()

        recorder.stamp = "bbb"
        let report = try #require(await session.tick())

        #expect(recorder.builds == 2)
        #expect(recorder.launches == 2)
        #expect(report.ok)
        #expect(report.timings.detectMs != nil)
        #expect(report.timings.buildMs > 0)
        #expect(report.timings.relaunchMs != nil)
        #expect(report.configuration == "debug")
    }

    @Test("新しい世代の刻印が、走らせる子へ渡る")
    func handsTheStampToTheChild() async throws {
        let recorder = Recorder()
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        await session.start()
        recorder.stamp = "bbb"
        await session.tick()

        // 読み手はこの刻印の変化で「保存した内容が反映されたか」を判定する
        #expect(recorder.stampsGivenToChildren == ["aaa", "bbb"])
    }

    /// **最初の 1 回の失敗を「前の版のまま」と言わない** ([#2875](https://github.com/mokume-metal/mokume/issues/2875))。
    /// 前の版はまだ 1 度も起きていないので、端末は走っている版が無いことと次の一手を名乗る。
    @Test("最初の作り直しが通らなかったら、前の版のまま待つとは名乗らない")
    func theFirstFailureDoesNotClaimAPreviousVersion() async throws {
        let recorder = Recorder()
        recorder.buildStatus = 1
        recorder.buildOutput = "error: cannot find 'circl' in scope"
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        session.overlapsGenerations = true

        let report = await session.start()
        #expect(!report.ok)
        #expect(!session.keepsPreviousRunning)
        let lines = WatchCommand.reportLines(report, holdingPrevious: session.keepsPreviousRunning)
        #expect(!lines.contains(WatchCommand.holdingLine), "\(lines)")
        #expect(lines.last == WatchCommand.nothingRunningLine, "\(lines)")
    }

    /// **前の版が走っている失敗は、これまでどおり前の版のまま待つと名乗る** (#2875 の裏)。
    @Test("前の版が走っているときの失敗は、前の版のまま待つと名乗る")
    func aLaterFailureHoldsTheRunningVersion() async throws {
        let recorder = Recorder()
        let previous = Process()
        previous.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        previous.arguments = ["-f", "/dev/null"]
        // **待つ側が期限を持つ。** 残ったら殺す
        defer { if previous.isRunning { kill(previous.processIdentifier, SIGKILL) } }
        var hooks = recorder.hooks()
        hooks.launch = { _, _, _, _ throws(CommandFailure) in
            do { try previous.run() } catch { throw .cannotLaunch(tool: "sleep", place: "", reason: "\(error)") }
            return previous
        }
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: hooks, stopTimeout: 1)
        session.overlapsGenerations = true
        #expect(await session.start().launched)

        recorder.stamp = "bbb"
        recorder.buildStatus = 1
        recorder.buildOutput = "error: cannot find 'circl' in scope"
        let report = try #require(await session.tick())
        #expect(!report.ok)
        #expect(session.keepsPreviousRunning)
        let lines = WatchCommand.reportLines(report, holdingPrevious: session.keepsPreviousRunning)
        #expect(lines.last == WatchCommand.holdingLine, "\(lines)")
        await session.end()
    }

    /// **映っていた前の世代が自分で終わり、次の世代が起動中のとき、作り直しの失敗は「何も動いていない」と言わない**
    /// ([#3482](https://github.com/mokume-metal/mokume/issues/3482))。死んだ G0 が `outgoing`、生きている G1 が
    /// `child` に居る。`outgoing` だけを見ると偽になり、起動を続けている G1 を無いと言う。
    @Test("映っていた世代が終わり、次の世代が起動中のとき、作り直しの失敗は前の版のまま待つと名乗る")
    func aFailureNamesTheStartingGenerationWhenTheShownOneEnded() async throws {
        let ready = Ready()
        let build = BuildSwitch()
        var hooks = hooks(running: "echo ready; read line", ready: ready)
        hooks.rebuild = { directory in
            RunCommand.Rebuilt(
                status: build.status, output: build.status == 0 ? "" : "error: cannot find 'circl' in scope",
                executable: build.status == 0 ? URL(fileURLWithPath: "/bin/sh") : nil,
                binPath: directory, product: "sketch")
        }
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: hooks, stopTimeout: 0.5)
        session.overlapsGenerations = true
        defer { session.stopBlocking() }

        // G0 が映る
        await session.start()
        ready.waitForLast()
        let shown = try #require(session.child)
        await session.generationPromoted(pid: shown.processIdentifier)
        session.generationShown(pid: shown.processIdentifier)

        // G0 が自分で終わる
        try #require(shown.standardInput as? Pipe).fileHandleForWriting.write(contentsOf: Data("bye\n".utf8))
        waitUntilGone(shown)
        #expect(!shown.isRunning, "検査の前提: 映っていた世代が自分で終わっている")
        _ = session.departed()

        // 保存して G1 を起こす (起動中・合図はまだ来ない)
        await session.tick()
        ready.waitForLast()
        let starting = try #require(session.child)
        #expect(session.outgoing === shown, "検査の前提: 死んだ G0 が前の世代に回っている")
        #expect(starting.isRunning, "検査の前提: 次の世代が起動中で生きている")

        // 作り直しが通らない保存
        build.status = 1
        let report = try #require(await session.tick())
        #expect(!report.ok)
        #expect(starting.isRunning)
        #expect(session.keepsPreviousRunning, "起動中の世代が生きているのに、走っている世代が無いと言う")
        let lines = WatchCommand.reportLines(report, holdingPrevious: session.keepsPreviousRunning)
        #expect(lines.last == WatchCommand.holdingLine, "\(lines)")
        #expect(!lines.contains(WatchCommand.nothingRunningLine), "\(lines)")
    }

    /// 作り直しの通り・通らない、子を起こせる・起こせないを、検査の途中で切り替える箱。
    @MainActor
    final class BuildSwitch {
        var status: Int32 = 0
        var launchFails = false
    }

    /// 台へ手放したと伝えられた子の番号を溜める箱。
    @MainActor
    final class PIDLog {
        var pids: [Int32] = []
    }

    /// 実物の子を起こし、`switches.launchFails` が立っている間は起こせない見張り (世代を重ねる)。
    @MainActor
    private func overlappingWithRefusableLaunch(
        ready: Ready, switches: BuildSwitch
    ) throws -> WatchSession {
        var hooks = hooks(running: "echo ready; read line", ready: ready)
        let start = hooks.launch
        hooks.launch = { executable, directory, stamp, rate throws(CommandFailure) in
            if switches.launchFails {
                throw .cannotLaunch(tool: "sh", place: "", reason: "the test refuses to start a child")
            }
            return try start(executable, directory, stamp, rate)
        }
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: hooks, stopTimeout: 0.5)
        session.overlapsGenerations = true
        return session
    }

    /// **起こせなかった保存は、走っている世代の役を動かさない** ([#3481](https://github.com/mokume-metal/mokume/issues/3481))。
    /// 映っている世代は現役 (`child`) のまま残り、「前の世代」(`outgoing`) に回らない。
    @Test("起こせなかった保存の後も、映っている世代は現役のまま走り続ける")
    func aRefusedLaunchKeepsTheShownGenerationCurrent() async throws {
        let ready = Ready()
        let switches = BuildSwitch()
        let session = try overlappingWithRefusableLaunch(ready: ready, switches: switches)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let shown = try #require(session.child)
        await session.generationPromoted(pid: shown.processIdentifier)
        session.generationShown(pid: shown.processIdentifier)

        switches.launchFails = true
        let report = try #require(await session.tick())
        #expect(report.ok && !report.launched, "検査の前提: 起こせなかった回")
        #expect(shown.isRunning, "起こせなかった保存が、走っていた世代を落とした")
        #expect(session.child === shown, "走っている世代が現役 (child) に残らない")
        #expect(session.outgoing == nil, "走っている世代を前の世代へ回している")
        #expect(session.waitingGeneration == nil)
        #expect(session.keepsPreviousRunning)

        // 次の保存で起こせれば、映っている世代が前の世代に回る (起こせなかった保存が挟まらなかった場合と同じ)
        switches.launchFails = false
        await session.tick()
        ready.waitForLast()
        #expect(shown.isRunning, "新しい世代が映る前に、映っている世代を畳んだ")
        #expect(session.outgoing === shown)
        #expect(session.waitingGeneration === session.child)
    }

    /// 乗り換えを待っていた世代は、起こせなかった保存の後も待ち続け、自分の番号の合図で畳まれない。
    @Test("起こせなかった保存の後も、乗り換えを待つ世代は待ちのまま、その番号の合図で畳まれない")
    func aRefusedLaunchKeepsTheWaitingGenerationWaiting() async throws {
        let ready = Ready()
        let switches = BuildSwitch()
        let session = try overlappingWithRefusableLaunch(ready: ready, switches: switches)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let waiting = try #require(session.child)
        #expect(session.waitingGeneration === waiting, "検査の前提: 乗り換えを待っている")

        switches.launchFails = true
        await session.tick()
        #expect(waiting.isRunning)
        #expect(session.child === waiting)
        #expect(session.outgoing == nil)
        #expect(session.waitingGeneration === waiting, "待ちを忘れた")

        // 台がこの世代へ乗り換えた合図。合図された世代は生きたまま映る
        await session.generationPromoted(pid: waiting.processIdentifier)
        #expect(waiting.isRunning, "合図された世代を、道具が畳んだ")
        #expect(session.waitingGeneration == nil)
        #expect(session.keepsPreviousRunning)
    }

    /// **待っている世代の倒れた目印は、起こせなかった保存で消えない。** 起こす前の掃除が、戻して待たせ続ける
    /// 世代の目印まで消すと、巡回が倒れた子の知らせを読めず、前の世代と倒れた子が並走し続ける。
    @Test("起こせなかった保存を挟んでも、待つ世代の倒れた目印は残り、巡回が倒れた扱いにする")
    func aRefusedLaunchKeepsTheWaitingGenerationsFellBackMarker() async throws {
        let ready = Ready()
        let switches = BuildSwitch()
        let session = try overlappingWithRefusableLaunch(ready: ready, switches: switches)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let waiting = try #require(session.child)
        let marker = try placeFellBackMarker(of: waiting, for: session)

        switches.launchFails = true
        await session.tick()
        #expect(session.waitingGeneration === waiting)
        #expect(FileManager.default.fileExists(atPath: marker.path), "起こす前の掃除が、待つ世代の倒れた目印を消した")
        #expect(await session.retireAfterFallback() != nil, "巡回が、待つ世代の倒れた知らせを読めない")
        #expect(session.waitingGeneration == nil)
        #expect(waiting.isRunning)
    }

    /// **映っていた世代を畳むときは、台へ手放したと伝える** ([#2983](https://github.com/mokume-metal/mokume/issues/2983))。
    /// 起こせなかった保存を挟んでも、映っている世代は次の成功する保存の後、合図が来ないまま次の保存で畳まれたときに
    /// 手放したと伝わる (起こせなかった保存が映っている世代を「前の世代」に回すと、待ち印が下りて伝わらない)。
    @Test("起こせなかった保存を挟んでも、映っている世代を合図なしの保存で畳むときは台へ手放したと伝える")
    func aRefusedLaunchStillRelinquishesTheShownGenerationWhenItIsRetired() async throws {
        let ready = Ready()
        let switches = BuildSwitch()
        let session = try overlappingWithRefusableLaunch(ready: ready, switches: switches)
        defer { session.stopBlocking() }
        let log = PIDLog()
        session.relinquishesDisplay = { log.pids.append(contentsOf: $0) }
        await session.start()
        ready.waitForLast()
        let shown = try #require(session.child)
        await session.generationPromoted(pid: shown.processIdentifier)
        session.generationShown(pid: shown.processIdentifier)

        switches.launchFails = true
        await session.tick()
        switches.launchFails = false
        await session.tick()  // G1 を起こす。G0 は前の世代に回るだけで畳まない
        ready.waitForLast()
        #expect(shown.isRunning)
        #expect(!log.pids.contains(shown.processIdentifier), "生きて映っている世代を、台へ手放したと伝えた")

        await session.tick()  // 合図が来ないまま次の保存。映っている G0 を畳む
        ready.waitForLast()
        waitUntilGone(shown)
        #expect(!shown.isRunning)
        #expect(log.pids.contains(shown.processIdentifier), "畳んだ映っている世代を、台へ手放したと伝えていない")
    }

    /// **戻すのは、まだ走っている世代だけである。** 自分で終わった世代を現役へ戻すと、名乗り済みの消え方を
    /// もう 1 度名乗る。
    @Test("起こせなかった保存で、自分で終わっていた世代は現役へ戻さず、消えたと二度名乗らない")
    func aRefusedLaunchDoesNotRestoreAGenerationThatEnded() async throws {
        let ready = Ready()
        let switches = BuildSwitch()
        let session = try overlappingWithRefusableLaunch(ready: ready, switches: switches)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let shown = try #require(session.child)
        await session.generationPromoted(pid: shown.processIdentifier)
        session.generationShown(pid: shown.processIdentifier)
        try #require(shown.standardInput as? Pipe).fileHandleForWriting.write(contentsOf: Data("bye\n".utf8))
        waitUntilGone(shown)
        #expect(session.departed() != nil, "検査の前提: 1 度目は名乗る")

        switches.launchFails = true
        await session.tick()
        #expect(session.child == nil, "死んだ世代を現役へ戻した")
        #expect(session.departed() == nil, "同じ消え方を二度名乗った")
        #expect(!session.keepsPreviousRunning)
    }

    @Test("作り直しに失敗したら、差し替えない")
    func keepsTheRunningVersionWhenTheBuildFails() async throws {
        let recorder = Recorder()
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        await session.start()

        recorder.stamp = "bbb"
        recorder.buildStatus = 1
        recorder.buildOutput = "error: cannot find 'circl' in scope"
        let report = try #require(await session.tick())

        #expect(!report.ok)
        #expect(report.status == 1)
        #expect(report.output.contains("circl"))
        // 差し替えていない = 直前の版が走り続けている
        #expect(recorder.launches == 1)
        #expect(report.timings.relaunchMs == nil)
    }

    /// **起こせなかった回も、作り直しの失敗と同じ顔にして理由を載せる。**
    ///
    /// かつては顔だけ揃えて理由を捨てていた — `try?` が投げられた誤りを丸ごと落とすので、
    /// 記録の `output` は空になり、読み手 (MCP サーバ) にも端末にも「失敗した」しか届かなかった
    /// ([#1100](https://github.com/mokume-metal/mokume/issues/1100))。`swift` が見つからない
    /// 手元で実際にそうなる。
    @Test("作り直しを起こせなかった回は、理由を記録に載せる")
    func aRebuildThatCouldNotStartKeepsTheReason() async throws {
        let recorder = Recorder()
        let directory = try makeDirectory()
        let session = WatchSession(
            directory: directory, context: testContext(), hooks: recorder.hooks())
        await session.start()

        recorder.stamp = "bbb"
        recorder.failure = .toolchainMissing("swift")
        let report = try #require(await session.tick())

        let reason = CommandFailure.toolchainMissing("swift").message
        #expect(report.output == reason, "投げられた誤りの説明が記録に載っていない")
        // **顔は作り直しの失敗と同じである。** 終了コードは 1 に倒し、差し替えない
        #expect(!report.ok)
        #expect(report.status == 1)
        #expect(!report.launched)
        #expect(recorder.launches == 1, "起こせなかったのに、走っている版を差し替えている")
        #expect(report.timings.relaunchMs == nil)

        // 区画のファイルにも同じ本文が載る — MCP サーバが読むのはこちらである
        let data = try Data(
            contentsOf: directory.appendingPathComponent(".mokume/build/status.json"))
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(decoded?["output"] as? String == reason)
        #expect(decoded?["status"] as? Int == 1)
        #expect(decoded?["ok"] as? Bool == false)
    }

    /// **本物の口も、起こせなかった理由を捨てない。**
    ///
    /// 上の検査は替え玉が投げる形なので、`live` の側で誤りを握り潰す形に戻っても緑のまま
    /// になる (#1100 の `try?` はそこに居た)。存在しない場所では `Process` が起動の時点で
    /// 投げるので、`swift` を 1 本も起こさずにその経路を通せる。
    ///
    /// **投げ返すのは、起こせなかった本当の理由である** (#2314)。以前はここが
    /// `toolchainMissing("swift")` を期待していた — 場所が無いだけなのに「swift が無い」と
    /// 名乗る読み替えを、検査が固定していた。
    @Test("本物の作り直しの口は、起こせなかった誤りを投げ返す")
    func theLiveRebuildThrowsWhatStoppedIt() async throws {
        let nowhere = TestScratch.path("mokume-nowhere", isDirectory: true)
        let hooks = WatchSession.Hooks.live(in: nowhere, invocation: Invocation())

        await #expect(
            throws: CommandFailure.placeUnusable(
                tool: "swift", place: nowhere.path, presence: .missing)
        ) {
            try await hooks.rebuild(nowhere)
        }
    }

    /// **本物の時計は、眠っている間は進まない時計である** ([#1940](https://github.com/mokume-metal/mokume/issues/1940))。
    ///
    /// 記録の所要時間 (`detect_ms` など) は 2 つの読みの差で、壁時計だと眠りを挟んだ差が眠った
    /// 分だけ膨らみ、時刻の巻き戻しで負になる (記録の形は 0 以上を約束している)。眠りも
    /// 時刻の書き換えも検査の中では起こせないので、**起点で見分ける** — 起動からの経過
    /// (`systemUptime`) と同じ目盛りなら、1970 年からの壁時計ではない。
    @Test("本物の時計は、壁時計ではなく眠りで進まない時計で読む")
    func theLiveClockIsNotTheWallClock() {
        let nowhere = FileManager.default.temporaryDirectory
        let hooks = WatchSession.Hooks.live(in: nowhere, invocation: Invocation())

        let reading = hooks.now()
        let uptime = ProcessInfo.processInfo.systemUptime
        #expect(abs(reading - uptime) < 5, "壁時計で読んでいる (読み \(reading)、起動からの経過 \(uptime))")
        #expect(hooks.now() >= reading, "時計が戻った")
    }

    @Test("壊れたままのソースで、作り直しを繰り返さない")
    func doesNotRetryTheSameBrokenSource() async throws {
        let recorder = Recorder()
        let session = WatchSession(directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        await session.start()
        recorder.stamp = "bbb"
        recorder.buildStatus = 1
        await session.tick()

        #expect(await session.tick() == nil)
        #expect(recorder.builds == 2)

        // 直せば、そのとき次の作り直しが走る
        recorder.stamp = "ccc"
        recorder.buildStatus = 0
        #expect(await session.tick() != nil)
        #expect(recorder.builds == 3)
    }

    @Test("結果が区画のファイルに残る")
    func leavesTheOutcomeInTheFacet() async throws {
        let recorder = Recorder()
        let directory = try makeDirectory()
        let session = WatchSession(directory: directory, context: testContext(), hooks: recorder.hooks())
        await session.start()

        let url = directory
            .appendingPathComponent(".mokume/build/status.json")
        let data = try Data(contentsOf: url)
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(decoded?["ok"] as? Bool == true)
        #expect(decoded?["schemaVersion"] as? Int == 1)
        #expect(decoded?["stamp"] as? String == "aaa")
        // 書きかけを掴ませない (原子的に置く)
        let names = try FileManager.default.contentsOfDirectory(
            atPath: directory.appendingPathComponent(".mokume/build").path)
        #expect(!names.contains { $0.hasSuffix(".tmp") })
    }

    @Test("区画の基準が別なら、記録はそちらへ置き、作り直しはパッケージの場所で行う")
    func writesTheOutcomeToTheFacetBase() async throws {
        let recorder = Recorder()
        let package = try makeDirectory()
        let work = try makeDirectory()
        // 走らせたスケッチは MOKUME_WORK_DIR に従って観測を書く。記録だけパッケージの
        // 場所に残ると、読み手から見て観測と記録が割れる (#331)
        let session = WatchSession(directory: package, context: testContext(), facetBase: work, hooks: recorder.hooks())
        await session.start()

        #expect(
            FileManager.default.fileExists(
                atPath: work.appendingPathComponent(".mokume/build/status.json").path))
        #expect(
            !FileManager.default.fileExists(
                atPath: package.appendingPathComponent(".mokume").path))
        // ビルドと世代の判定は動かない
        #expect(recorder.builtIn == [package])
    }
    // MARK: - 止め方

    /// 起こした子が「仕掛け終わった」と名乗る先。
    @MainActor
    final class Ready {
        /// 起こした順に溜まる管。
        ///
        /// **子ごとに新しい管を渡す。** 1 本を使い回すと、2 人目を起こすときには親側の端が
        /// 既に閉じられていて、道具立てが例外を投げる (実測: `NSFileHandleOperationException`)。
        var pipes: [Pipe] = []

        /// 最後に起こした子が仕掛け終わるのを待つ。
        ///
        /// **起こした直後は、まだ仕掛かっていない。** 数ミリ秒のうちに `SIGTERM` を送ると
        /// 既定の振る舞い (死ぬ) に落ちるので、応えない子を渡したつもりで**素直に止まる子**を
        /// 検めることになる (実測でそうなった)。
        ///
        /// 待ちは名乗りの 1 行で切れる。子が死んでいれば端が閉じるので、戻らなくならない。
        func waitForLast() {
            _ = pipes.last?.fileHandleForReading.availableData
        }
    }

    /// 実際に子を起こす外側。
    ///
    /// **`SIGTERM` を捕まえて何もしない子は、人が書けてしまう。** 待つ側が期限を持たないと、
    /// 終わるときだけでなく**保存のたびに**見張りが固まる
    /// ([#732](https://github.com/mokume-metal/mokume/issues/732))。
    ///
    /// - Parameters:
    ///   - ignores: 止めてくれと頼まれても応えないか。
    ///   - ready: 仕掛け終わったことを子が名乗る先。
    @MainActor
    private func hooks(ignoringTermination ignores: Bool, ready: Ready) -> WatchSession.Hooks {
        // **眠らせずに、来ない入力を待たせる。** 眠らせると、強制終了した後に
        // 眠りだけが残る (親を失った `sleep` は生き続ける)
        hooks(running: (ignores ? "trap '' TERM; " : "") + "echo ready; read line", ready: ready)
    }

    /// 実際に子を起こす外側。**走らせる中身を渡す。**
    ///
    /// 名乗り (`echo ready`) より後を差し替えれば、止め方だけでなく**終わり方**も作れる —
    /// 応えない子・自分から終わる子・落ちる子は、どれもここから 1 行で組める。
    @MainActor
    private func hooks(running script: String, ready: Ready) -> WatchSession.Hooks {
        WatchSession.Hooks(
            rebuild: { directory in
                RunCommand.Rebuilt(
                    status: 0, output: "", executable: URL(fileURLWithPath: "/bin/sh"),
                    binPath: directory, product: "sketch")
            },
            launch: { executable, _, _, _ throws(CommandFailure) in
                let process = Process()
                process.executableURL = executable
                process.arguments = ["-c", script]
                let pipe = Pipe()
                process.standardInput = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    throw .cannotLaunch(tool: "sh", place: "", reason: "\(error)")
                }
                ready.pipes.append(pipe)
                return process
            },
            now: { 0 },
            stamp: { _ in UUID().uuidString })
    }

    @Test("頼んで止まる子は、止めたと名乗る")
    func stopsAChildThatListens() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: hooks(ignoringTermination: false, ready: ready),
            stopTimeout: 1)
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        #expect(child.isRunning)

        var waits = 0
        session.willWaitForFinish = { _ in waits += 1 }
        #expect(await session.end() == .terminated)
        #expect(!child.isRunning)
        // **いつもの終わり方は無言のまま。** 素直に終わる子を待つ間は名乗らない
        #expect(waits == 0)
    }

    /// **待つ側が期限を持つ。** 期限が無ければ、ここは永久に戻らない (#732)。
    @Test("止めてくれと頼んでも応えない子は、期限で強制終了する")
    func killsAChildThatIgnoresTermination() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: hooks(ignoringTermination: true, ready: ready),
            stopTimeout: 0.2, killGrace: Self.reapDeadline)
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        #expect(child.isRunning)

        // **戻ってきたこと自体が、期限の効いている証拠である** — 期限が無ければ戻らない。戻るまでの
        // 秒数は見ない: 待ちは main の外で期限を測るが、戻りは main を通るので、同じ走者の他の検査が
        // main を数秒塞いでいる間は、期限どおり落とした後でも戻りが遅れる (#2576)
        #expect(await session.stop() == .killed)
        #expect(!child.isRunning)
    }

    /// **差し替えも同じ経路を通る。** 期限が無いと、終われないだけでなく**保存のたびに**
    /// 固まる (#732)。
    @Test("応えない子でも、差し替えは進む")
    func replacesEvenWhenTheChildIgnoresTermination() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: hooks(ignoringTermination: true, ready: ready),
            stopTimeout: 0.2, killGrace: Self.reapDeadline)
        await session.start()
        let first = try #require(session.child)
        ready.waitForLast()
        defer { session.stopBlocking() }

        await session.tick()
        #expect(!first.isRunning, "前の子が残っている")
        #expect(session.lastStop == .killed, "期限に掛かったことが残っていない")
        #expect(session.child !== first, "差し替わっていない")
    }

    // MARK: - 後始末を待つのは終えるときだけ (#1219)

    /// 頼まれてから後始末に 0.6 秒かかる子。撮っていた動画を閉じているスケッチの代わり。
    ///
    /// **1 行来ても終わらない。** 待ち方を `read` 1 回にしないのは、TERM の保留を解く手
    /// (``nudge(_:)``) が 1 行渡すからである — 1 行で終わる子だと、**頼まれていない子まで**
    /// 自分から終わって `.terminated` に見える。管が閉じれば `read` が偽を返して終わるので、
    /// 置き去りにされても生き続けない。
    ///
    /// - Parameter go: これが在るまで後始末に入らない (印は検査が置く)。**時間で終わらせない**
    ///   — 待ちが main の外で期限を測るようになり、同じ走者の他の検査が数秒止まっている間に
    ///   子が自分で終わると、「長く待つ間を名乗る」手前で決着してしまう (#2576)。
    private func hooksClosingSlowly(ready: Ready, after go: URL) -> WatchSession.Hooks {
        hooks(
            running: "trap 'while [ ! -e \"\(go.path)\" ]; do sleep 0.02; done; sleep 0.6; exit 0' TERM; "
                + "echo ready; while read line; do :; done",
            ready: ready)
    }

    /// 後始末が終わらない子。**期限で落とすしかない。**
    private func hooksNeverFinishingCleanup(ready: Ready) -> WatchSession.Hooks {
        hooks(
            running: "trap 'while :; do sleep 0.05; done' TERM; echo ready; while read line; do :; done",
            ready: ready)
    }

    /// 子の標準入力へ 1 行渡して、**保留された TERM の trap を走らせる。**
    ///
    /// **子の `sh` (bash 3.2) は、届いた TERM をすぐには処理しないことがある。** `echo ready` の
    /// 後・`read` が割り込める状態になる前に届くと trap は保留になり、**`read` が戻るまで
    /// 走らない**。誰も書かなければ `read` は戻らないので、後始末を始めてもいない子を期限で
    /// 落とすことになる — merge queue で 1 度そうなった
    /// ([#1394](https://github.com/mokume-metal/mokume/issues/1394)。手元では `ready` から
    /// 0〜250 µs 揺らして撃つと 1500 回に 1 回)。負荷はこの隙を広げる形で効くので、
    /// **上限を延ばしても直らない** — 落ちるまでの時間が延びるだけである。
    ///
    /// **後始末の途中の子には効かない。** trap の中で `exit` するので、渡した行は読まれない。
    ///
    /// **管が閉じていることは無い。** 呼ぶのは子が走っている間だけで、後始末の `sleep` も
    /// 読み口を受け継いでいる — `SIGPIPE` を心配しなくてよい。
    private func nudge(_ child: Process) {
        guard let pipe = child.standardInput as? Pipe else { return }
        try? pipe.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
    }

    /// **撮っていた動画を閉じ終えるまで待つ。** 3 秒で落としていた頃は、閉じている最中の
    /// スケッチを `SIGKILL` で落とし、開けない動画が残った (#1219)。
    ///
    /// **上限は後始末の時間 (0.6 秒) と桁を離して取る。** 通る回は子が終わった時点で戻るので、
    /// 延ばしても通る回の所要時間は変わらない (#1394)。
    @Test("見張りを終えるときは、後始末に時間のかかる子も待ってから、待っていると 1 度名乗る")
    func waitsForTheChildToFinishWhenWatchingEnds() async throws {
        let ready = Ready()
        let go = try makeDirectory().appendingPathComponent("go")
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooksClosingSlowly(ready: ready, after: go), stopTimeout: 0.2, finishTimeout: 30)
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()

        var waits: [TimeInterval] = []
        // **名乗られた時点で、保留された TERM を解く。** 名乗りは「頼んでから `stopTimeout` を
        // 越えた」合図なので、子は後始末の途中か、TERM を保留したまま `read` に入っているかの
        // どちらかである (``nudge(_:)``)
        session.willWaitForFinish = {
            waits.append($0)
            // **名乗られてから、後始末に入らせる。** 名乗りより先に子が終わる順は作れない
            try? Data().write(to: go)
            nudge(child)
        }

        #expect(await session.end() == .terminated, "後始末の途中で落とした")
        #expect(!child.isRunning)
        #expect(waits.count == 1, "長く待つ間を名乗っていない (または 2 度以上名乗った)")
        // 名乗るのは「この先さらに待つ上限」で、全体の上限から最初の待ちを引いたもの
        #expect(waits.first.map { abs($0 - 29.8) < 0.001 } == true)
    }

    /// **差し替えは保存のたびに払う待ちなので、延ばさない** (#732・#1219)。ウィンドウを持たない
    /// 見張りの差し替えは ``WatchSession/stop()`` を通るので、終えるときの口と分かれている
    /// ことをここで見る。
    @Test("差し替えは、後始末に時間のかかる子を待たずに落とす")
    func replacesWithoutWaitingForTheChildToFinish() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooksNeverFinishingCleanup(ready: ready), stopTimeout: 0.2, finishTimeout: 3, killGrace: Self.reapDeadline)
        var waits = 0
        session.willWaitForFinish = { _ in waits += 1 }
        await session.start()
        let first = try #require(session.child)
        ready.waitForLast()
        defer { session.stopBlocking() }

        await session.tick()
        #expect(!first.isRunning, "前の子が残っている")
        #expect(session.lastStop == .killed, "差し替えで後始末を待った")
        #expect(waits == 0, "差し替えで、終えるときの名乗りが出た")
    }

    /// **閉じる側の期限を写さない。** 閉じる側が延びたのにこちらが据え置かれると、閉じている
    /// 最中に落とす形へ黙って戻る。
    @Test("見張りを終えるときの既定の猶予は、動画を閉じる側の期限を覆う")
    func finishTimeoutCoversTheRecordingDeadline() {
        #expect(WatchSession.defaultFinishTimeout > RecordingDeadline.longestFinishSeconds)
        #expect(WatchSession.defaultFinishTimeout > WatchSession.defaultStopTimeout)
    }

    // MARK: - 誰も頼んでいない消え方 (#1103)

    /// 子が消えるのを待つ。
    ///
    /// **待つ側が期限を持つ。** 検査そのものに上限を書く形 (`.timeLimit`) は採らない —
    /// あれは検査の走り出しからの時計で測るので、無関係な検査が増えた日にここが赤くなる
    /// ([#564](https://github.com/mokume-metal/mokume/issues/564))。
    private func waitUntilGone(_ process: Process, timeout: TimeInterval = 2) {
        let deadline = DispatchTime.now() + timeout
        while process.isRunning, DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.005) }
    }

    @Test("自分から終わった子は、1 度だけ名乗られる")
    func namesTheChildThatEndedOnItsOwn() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(running: "echo ready; exit 7", ready: ready))
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        #expect(session.departed() == WatchSession.Departure(status: 7, wasSignalled: false))
        // **同じ消え方を二度言わない。** 巡回は 0.25 秒ごとに回るので、印が無ければ
        // 毎秒 4 回出し続ける
        #expect(session.departed() == nil)
    }

    /// **黙るのはその 1 人についてだけである。** 印を下ろさないと、最初の消失を名乗った
    /// 後は何度作り直しても二度と名乗らない — 見張りは付けっぱなしで使うものなので、
    /// 実質「最初の 1 回しか効かない」ことになる。
    @Test("作り直して起きた子が消えたら、もう一度名乗られる")
    func namesEachDepartureOnce() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(running: "echo ready; exit 7", ready: ready))
        await session.start()
        let first = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(first)
        #expect(session.departed() != nil)

        // 世代が変わるので、作り直して起こし直す
        await session.tick()
        let second = try #require(session.child)
        #expect(second !== first)
        ready.waitForLast()
        waitUntilGone(second)
        #expect(session.departed() != nil, "2 人目の消失が名乗られない")
    }

    /// **落ちたことは、自分から終わったことと別に読めなければならない。** 落ちたのなら
    /// 端末を遡る先があり、自分から終わったのならスケッチの側にそう書いてある。
    @Test("落ちた子は、落ちたと名乗られる")
    func namesTheChildThatCrashed() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(running: "echo ready; kill -SEGV $$", ready: ready))
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.wasSignalled)
        #expect(departure.status == SIGSEGV)
    }

    /// **道具が止めた回は名乗らない。** 終わるときも保存による差し替えも同じ経路を通るので、
    /// ここを分けないと「見張りを終える」たびに「勝手に消えた」と言うことになる。
    @Test("道具が止めた子は、消えたことにしない")
    func staysSilentWhenTheToolStoppedTheChild() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(ignoringTermination: false, ready: ready), stopTimeout: 1)
        await session.start()
        ready.waitForLast()

        #expect(await session.stop() == .terminated)
        #expect(session.departed() == nil)
    }

    /// **差し替えでも名乗らない。** 保存のたびに古い子は止まるが、それは道具が起こした
    /// 結果であって、誰も頼んでいない消え方ではない。
    @Test("差し替えで入れ替わった子も、消えたことにしない")
    func staysSilentWhenTheChildWasReplaced() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(ignoringTermination: false, ready: ready), stopTimeout: 1)
        await session.start()
        ready.waitForLast()
        defer { session.stopBlocking() }

        await session.tick()
        ready.waitForLast()
        #expect(session.departed() == nil)
    }

    // MARK: - 最初の絵を出す前に終わった子 (#3172)

    /// 起こすたびに別の中身を走らせる外側。**起こした順に使い、足りなければ最後のものを使う。**
    @MainActor
    final class Scripted {
        let scripts: [String]
        var launches = 0
        /// 作り直しの終了コード。0 以外なら、作り直しが通らなかった回を作れる。
        var rebuildStatus: Int32 = 0
        /// 変えた回だけ作り直す。
        var stamp = "s0"
        init(_ scripts: [String]) { self.scripts = scripts }
    }

    @MainActor
    private func hooks(scripted: Scripted, ready: Ready) -> WatchSession.Hooks {
        WatchSession.Hooks(
            rebuild: { directory in
                RunCommand.Rebuilt(
                    status: scripted.rebuildStatus, output: "build output",
                    executable: scripted.rebuildStatus == 0 ? URL(fileURLWithPath: "/bin/sh") : nil,
                    binPath: directory, product: "sketch")
            },
            launch: { executable, _, _, _ throws(CommandFailure) in
                let script = scripted.scripts[min(scripted.launches, scripted.scripts.count - 1)]
                scripted.launches += 1
                let process = Process()
                process.executableURL = executable
                process.arguments = ["-c", script]
                let pipe = Pipe()
                process.standardInput = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    throw .cannotLaunch(tool: "sh", place: "", reason: "\(error)")
                }
                ready.pipes.append(pipe)
                return process
            },
            now: { 0 },
            stamp: { _ in scripted.stamp })
    }

    /// ウィンドウのある見張り (世代を重ねる) を、起こすたびに別の中身を走らせる外側で組む。
    @MainActor
    private func windowed(
        _ scripted: Scripted, ready: Ready, directory: URL? = nil
    ) throws -> WatchSession {
        let session = WatchSession(
            directory: try directory ?? makeDirectory(), context: testContext(),
            hooks: hooks(scripted: scripted, ready: ready), stopTimeout: 0.5)
        session.overlapsGenerations = true
        return session
    }

    /// 区画の記録 (`status.json`) を読む。
    private func recordedStatus(of session: WatchSession) throws -> [String: Any] {
        let data = try Data(contentsOf: BuildReport.statusURL(under: session.facetBase))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// ウィンドウのある見張りで、前の版の後に新しい版を起こした形を作る (次の保存を 1 回通した後)。返り値の
    /// `first` が映っていた前の世代 (`outgoing`)、`second` が最後に起こした世代 (`child`)。
    @MainActor
    private func previousAndNew(
        _ scripted: Scripted, ready: Ready, previousShown: Bool, directory: URL? = nil
    ) async throws -> (session: WatchSession, first: Process, second: Process) {
        let session = try windowed(scripted, ready: ready, directory: directory)
        await session.start()
        ready.waitForLast()
        let first = try #require(session.child)
        if previousShown { session.generationShown(pid: first.processIdentifier) }
        scripted.stamp = "s1"
        await session.tick()
        ready.waitForLast()
        let second = try #require(session.child)
        #expect(session.outgoing === first)
        return (session, first, second)
    }

    /// **子を起こすたびに、その番号を台へ伝える** ([#3172](https://github.com/mokume-metal/mokume/issues/3172) の反証 2 回目)。
    /// 台は、乗り換えないと決めた世代の番号の覚えからそれを外す — 番号が一周して同じ番号を得た新しい子の目録を捨てない。
    @Test("子を起こすたびに、起こした子の番号を台へ伝える")
    func everyLaunchedChildIsAnnouncedToTheStage() async throws {
        let ready = Ready()
        let scripted = Scripted(["echo ready; read line", "echo ready; read line"])
        let session = try windowed(scripted, ready: ready)
        defer { session.stopBlocking() }
        var expected: [[Int32]] = []
        session.expectsGeneration = { expected.append($0) }
        await session.start()
        ready.waitForLast()
        let first = try #require(session.child)
        #expect(expected == [[first.processIdentifier]], "\(expected)")
        scripted.stamp = "s1"
        await session.tick()
        ready.waitForLast()
        let second = try #require(session.child)
        #expect(expected == [[first.processIdentifier], [second.processIdentifier]], "\(expected)")
    }

    /// **最初の絵を出す前に失敗で終わった子は、起動できなかった回である** ([#3172](https://github.com/mokume-metal/mokume/issues/3172))。
    /// 前の版が居ない最初の子の言い方も、ここで固定する: 要約・理由・「何も走っていない、直して保存」の順。
    @Test("最初の絵を出す前に失敗で終わった子は、起動できなかった回として記録し、前の版が居ないと端末に言う")
    func aChildThatFailsBeforeItsFirstFrameDidNotStart() async throws {
        let ready = Ready()
        let session = try windowed(Scripted(["echo ready; exit 7"]), ready: ready)
        defer { session.stopBlocking() }
        var told: [[Int32]] = []
        session.relinquishesDisplay = { told.append($0) }
        let started = await session.start()
        #expect(started.launched)
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart, "絵を出す前に失敗で終わった子を、自分で消えたと読んだ")
        #expect(!departure.keptPrevious)
        #expect(told == [[child.processIdentifier]], "\(told)")

        let report = try #require(departure.report)
        let reason =
            "Could not start sh in \(session.directory.path): it exited with code 7 before drawing its first frame"
        // 作り直しは通ったが起こせなかった回の形 (`ok: true, launched: false, notStartedReason`)
        #expect(report.ok && !report.launched)
        #expect(report.notStartedReason == reason)
        #expect(report.output == reason + "\n\n" + started.output)
        #expect(report.stamp == started.stamp)
        let recorded = try recordedStatus(of: session)
        #expect(recorded["ok"] as? Bool == true)
        #expect(recorded["launched"] as? Bool == false, "区画の記録が起動した回のまま")
        #expect(recorded["notStartedReason"] as? String == reason)

        #expect(
            WatchCommand.failedStartLines(departure)
                == [report.summary, reason, WatchCommand.nothingRunningLine])
        #expect(report.summary.hasPrefix("Rebuilt, but could not start it: "))
        #expect(!session.keepsPreviousRunning)
        // 同じ消え方は 1 度だけ
        #expect(session.departed() == nil)
    }

    @Test("1 枚目を出した後に失敗で終わった子は、これまでどおり自分で消えたと読み、記録は起動した回のまま")
    func aChildThatEndedAfterItsFirstFrameIsStillNamedAsDeparted() async throws {
        let ready = Ready()
        let session = try windowed(Scripted(["echo ready; read line; exit 7"]), ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        session.generationShown(pid: child.processIdentifier)
        session.send("go\n")
        waitUntilGone(child)

        #expect(session.departed() == WatchSession.Departure(status: 7, wasSignalled: false))
        #expect(try recordedStatus(of: session)["launched"] as? Bool == true)
    }

    /// **自分から終わるのは、起動の失敗ではない。** 絵を出す前に `exit(0)` した子を「起動できなかった」と
    /// 名乗らない。
    @Test("絵を出す前に終了コード 0 で終わった子は、起動できなかったとは名乗らない")
    func aChildThatExitedZeroBeforeItsFirstFrameDidNotFailToStart() async throws {
        let ready = Ready()
        let session = try windowed(Scripted(["echo ready; exit 0"]), ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        #expect(session.departed() == WatchSession.Departure(status: 0, wasSignalled: false))
        #expect(try recordedStatus(of: session)["launched"] as? Bool == true)
    }

    @Test("絵を出す前に落ちた子は、落ちたと名乗って起動できなかった回にする")
    func aChildThatCrashedBeforeItsFirstFrameDidNotStart() async throws {
        let ready = Ready()
        let session = try windowed(Scripted(["echo ready; kill -SEGV $$"]), ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart && departure.wasSignalled && departure.status == SIGSEGV)
        #expect(
            departure.report?.notStartedReason?.hasSuffix(
                "it crashed (signal \(SIGSEGV)) before drawing its first frame") == true,
            "\(String(describing: departure.report?.notStartedReason))")
    }

    /// **ウィンドウの無い見張りは、道具のウィンドウの知らせが来ない。** 子が起動中の印を置かなければ (別の版のライブラリ・
    /// 印を置く前に終わった子)、絵を出す前に終わった回と読まず、今までどおり自分で消えたと読む (でないと、
    /// 走っていた子が消えるたびに起動できなかったと誤読する)。印を置く子の読み方は下の #3222 の検査。
    @Test("ウィンドウの無い見張りでは、起動中の印を置かない子が失敗で終わっても、起動できなかったとは読まない")
    func aWindowlessSessionNeverReadsADepartureAsFailingToStart() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(scripted: Scripted(["echo ready; exit 7"]), ready: ready))
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)
        #expect(session.departed() == WatchSession.Departure(status: 7, wasSignalled: false))
    }

    /// **前の版を残して現役に戻す。** 台へ手放すのは起動できなかった子だけで、前の版のカーソルの頼みは
    /// そのまま効く。端末は、作り直しが通らなかった回と同じ「前の版のまま待つ」と言う。
    @Test("起動できなかった回は、1 枚目を出していた前の版を現役に戻し、台へはできなかった子だけを手放す")
    func aFailedStartKeepsThePreviousVersion() async throws {
        let ready = Ready()
        let (session, first, second) = try await previousAndNew(
            Scripted(["echo ready; read line; exit 0", "echo ready; exit 1"]), ready: ready,
            previousShown: true)
        defer { session.stopBlocking() }
        var told: [[Int32]] = []
        var abandoned: [[Int32]] = []
        session.relinquishesDisplay = { told.append($0) }
        session.abandonsIncoming = { abandoned.append($0) }
        waitUntilGone(second)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart && departure.keptPrevious)
        #expect(told == [[second.processIdentifier]], "前の版の頼みまで手放した: \(told)")
        #expect(abandoned == [[second.processIdentifier]], "台に、死んだ子へ乗り換えないと伝えていない: \(abandoned)")
        #expect(session.child === first, "前の版を現役に戻していない")
        #expect(session.outgoing == nil)
        #expect(first.isRunning)
        #expect(session.keepsPreviousRunning)
        #expect(session.waitingGeneration == nil, "戻した後も乗り換えを待っている")
        #expect(try recordedStatus(of: session)["launched"] as? Bool == false)
        let report = try #require(departure.report)
        #expect(
            WatchCommand.failedStartLines(departure)
                == [report.summary, try #require(report.notStartedReason), WatchCommand.holdingLine])

        // 戻した版が後で自分から消えたら、またそれを名乗る (1 枚目を出した版なので、自分で消えた)
        session.send("go\n")
        waitUntilGone(first)
        #expect(session.departed() == WatchSession.Departure(status: 0, wasSignalled: false))
    }

    /// **1 枚も出していない前の版は戻さない。** 台は次の目録で控えを捨てていて、戻しても映せない。
    @Test("1 枚目を出していない前の版は戻さず、前の版の頼みも手放す")
    func aFailedStartDoesNotKeepAPreviousVersionThatNeverDrew() async throws {
        let ready = Ready()
        let (session, first, second) = try await previousAndNew(
            Scripted(["echo ready; read line", "echo ready; exit 1"]), ready: ready,
            previousShown: false)
        defer { session.stopBlocking() }
        var told: [[Int32]] = []
        var abandoned = 0
        session.relinquishesDisplay = { told.append($0) }
        session.abandonsIncoming = { _ in abandoned += 1 }
        waitUntilGone(second)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart && !departure.keptPrevious)
        #expect(told == [[second.processIdentifier, first.processIdentifier]], "\(told)")
        #expect(abandoned == 0, "戻していないのに、乗り換えないと伝えた")
        #expect(session.child === second)
        #expect(WatchCommand.failedStartLines(departure).last == WatchCommand.nothingRunningLine)
    }

    /// 戻せないほど前の版が既に居なければ、戻さない。
    @Test("前の版が既に居なければ、戻さない")
    func aFailedStartDoesNotKeepAPreviousVersionThatIsGone() async throws {
        let ready = Ready()
        let (session, first, second) = try await previousAndNew(
            Scripted(["echo ready; read line; exit 0", "echo ready; exit 1"]), ready: ready,
            previousShown: true)
        defer { session.stopBlocking() }
        session.send("go\n")
        waitUntilGone(first)
        waitUntilGone(second)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart && !departure.keptPrevious)
        #expect(session.child === second)
    }

    /// **直すべき作り直しの失敗を、起動の失敗で消さない。** その子を起こした後に作り直しが通らなかった回の
    /// 記録 (`ok: false`) は、本文に直すものを持つ。
    @Test("起こした後に作り直しが通らなかった回の記録は、起動できなかった子の名乗りで消さない")
    func aFailedStartDoesNotOverwriteALaterBuildFailure() async throws {
        let ready = Ready()
        let scripted = Scripted(["echo ready; read line; exit 3"])
        let session = try windowed(scripted, ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        scripted.rebuildStatus = 1
        scripted.stamp = "s1"
        let failed = try #require(await session.tick())
        #expect(!failed.ok)
        session.send("go\n")
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart)
        let recorded = try recordedStatus(of: session)
        #expect(recorded["ok"] as? Bool == false, "作り直しの失敗の記録を上書きした")
        #expect((recorded["output"] as? String)?.contains("build output") == true)
        // 言葉の材料としては、起動できなかった形を持つ
        #expect(departure.report?.notStartedReason != nil)
    }

    /// **倒れた子 (自分のウィンドウを開いた) は、絵を出したものとして扱う。** 台からの合図は来ない。
    @Test("倒れた子は、台から 1 枚目の合図が来なくても、起動できなかったとは読まない")
    func aFallenChildIsNotReadAsFailingToStart() async throws {
        let ready = Ready()
        let (session, _, second) = try await previousAndNew(
            Scripted(["echo ready; read line", "echo ready; read line; exit 3"]), ready: ready,
            previousShown: true)
        defer { session.stopBlocking() }
        _ = try placeFellBackMarker(of: second, for: session)
        #expect(await session.retireAfterFallback() != nil)
        session.send("go\n")
        waitUntilGone(second)

        #expect(session.departed() == WatchSession.Departure(status: 3, wasSignalled: false))
    }

    /// **「乗り換えたとみなす」もう 1 つの口 (受け取れない世代) も、絵を出した扱いにする。** 描いていても台の合図が
    /// 来ないので、後で失敗で終わっても、絵を出す前に失敗したとは読まない (#3172 の反証)。
    @Test("受け取れない世代として乗り換えたとみなした子は、後で失敗で終わっても起動できなかったとは読まない")
    func anUndeliverableChildIsNotReadAsFailingToStart() async throws {
        let ready = Ready()
        let (session, _, second) = try await previousAndNew(
            Scripted(["echo ready; read line", "echo ready; read line; exit 3"]), ready: ready,
            previousShown: true)
        defer { session.stopBlocking() }
        let waiting = session.waitingGeneration
        #expect(await session.retireAfterUndeliverable(waiting: waiting) != nil)
        session.send("go\n")
        waitUntilGone(second)

        #expect(session.departed() == WatchSession.Departure(status: 3, wasSignalled: false))
    }

    /// **倒れた子が目印を置いてから巡回が見つけるまでに終わっても、起動できなかったとは読まない。** 巡回は
    /// 子の離脱を、倒れた子の口より先に見る。
    @Test("倒れた目印を置いた子は、巡回が目印を見つける前に失敗で終わっても、起動できなかったとは読まない")
    func aFallenChildThatEndedBeforeTheStepSawItsMarker() async throws {
        let ready = Ready()
        let (session, _, second) = try await previousAndNew(
            Scripted(["echo ready; read line", "echo ready; read line; exit 3"]), ready: ready,
            previousShown: true)
        defer { session.stopBlocking() }
        _ = try placeFellBackMarker(of: second, for: session)
        // 映っているのは前の世代なので、書き込みは新しい子の管へ直接送る
        try (second.standardInput as? Pipe)?.fileHandleForWriting.write(contentsOf: Data("go\n".utf8))
        waitUntilGone(second)

        #expect(session.departed() == WatchSession.Departure(status: 3, wasSignalled: false))
    }

    /// **見張りを終える合図 (Ctrl-C など) は子にも届く。** 道具が終わりの印を立てる前に子の離脱を見ても、
    /// 起動に失敗したとは名乗らない (記録も書き換えない)。
    @Test("終わりの合図で落ちた子は、絵を出す前でも起動できなかったとは読まず、記録を書き換えない", arguments: [SIGINT, SIGTERM, SIGHUP])
    func aChildEndedByAStopSignalDidNotFailToStart(signal: Int32) async throws {
        let ready = Ready()
        let session = try windowed(Scripted(["echo ready; kill -\(signal) $$"]), ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(!departure.failedToStart, "終わりの合図で落ちた子を、起動できなかったと読んだ")
        #expect(departure.wasSignalled && departure.status == signal)
        #expect(try recordedStatus(of: session)["launched"] as? Bool == true)
    }

    /// 番号を名乗らない古いライブラリの子の合図は、最後に起こした子のものと読む。
    @Test("番号を名乗らない 1 枚目の合図は、最後に起こした子のものと読む")
    func aShownSignalWithoutAPidCountsForTheLatestChild() async throws {
        let ready = Ready()
        let session = try windowed(Scripted(["echo ready; read line; exit 7"]), ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        session.generationShown(pid: nil)
        session.send("go\n")
        waitUntilGone(child)
        #expect(session.departed() == WatchSession.Departure(status: 7, wasSignalled: false))
    }

    /// **別の子の合図は、この子の分に数えない。** 前の版が出した合図で、起こしたばかりの子を絵を
    /// 出したと読まない。
    @Test("別の子の 1 枚目の合図は、この子が絵を出した根拠にならない")
    func aShownSignalForAnotherChildDoesNotCount() async throws {
        let ready = Ready()
        let session = try windowed(Scripted(["echo ready; read line; exit 7"]), ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        session.generationShown(pid: child.processIdentifier &+ 1)
        session.send("go\n")
        waitUntilGone(child)
        #expect(try #require(session.departed()).failedToStart)
    }

    // MARK: - 起動できなかった子の理由 (#3169)

    /// 理由を置いて終わる子の中身と、その場所を用意する。**子は自分の pid で置く** (本番の
    /// `WorkDirectory.noteStartFailure` と同じ名前)。**区画 `build` は作らない** — 最初の世代の速い失敗でも
    /// 理由が届くには、見張りが子を起こす前に用意しなければならない (#3169)。
    private func failingWithNote(_ lines: String) throws -> (directory: URL, script: String) {
        let directory = try makeDirectory()
        let facet = WorkDirectory.facet(WorkDirectory.buildFacetName, under: directory)
        let name = WorkDirectory.startFailureURL(forProcess: 0, under: facet).path.dropLast()
        return (directory, "echo ready; printf '\(lines)' > '\(name)'$$; exit 1")
    }

    /// **子が自分で渡した理由が、記録に載る。** 理由の頭の 1 行は 2 行目に、全文は作り直しの出力の前に置く。
    /// 子の標準エラーは読まない (この検査の子は標準エラーを捨てている)。
    @Test("起動できなかった子が区画へ置いた理由は、記録の理由の 2 行目と出力の頭に載り、置いたファイルは消える")
    func theReasonTheChildHandedOverLandsInTheRecord() async throws {
        let ready = Ready()
        let (directory, script) = try failingWithNote("setup() threw: boom\\n  detail line\\n")
        let facet = WorkDirectory.facet(WorkDirectory.buildFacetName, under: directory)
        #expect(!FileManager.default.fileExists(atPath: facet.path), "前提: 区画 build はまだ無い (最初の世代)")
        let session = try windowed(Scripted([script]), ready: ready, directory: directory)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart)
        let head = "Could not start sh in \(directory.path): it exited with code 1 before drawing its first frame"
        let recorded = try recordedStatus(of: session)
        #expect(recorded["launched"] as? Bool == false)
        let sketchReported = BuildReport.sketchReportedPrefix + "setup() threw: boom"
        #expect(recorded["notStartedReason"] as? String == head + "\n" + sketchReported)
        let output = try #require(recorded["output"] as? String)
        #expect(
            output.hasPrefix(head + "\n" + sketchReported + "\n\nsetup() threw: boom\n  detail line\n\n"),
            "\(output)")
        #expect(
            !FileManager.default.fileExists(
                atPath: WorkDirectory.startFailureURL(forProcess: child.processIdentifier, under: facet).path),
            "読んだ理由を消していない")
    }

    /// **子を起こす時点で、区画 `build` が在る** (反証 1 回目の指摘 4)。子は区画を作らず、在るときだけ理由を置く。
    /// 最初の世代では記録の書き込みで初めてできるので、見張りが先に用意しないと、速く落ちる子の理由は捨てられる。
    @Test("最初の世代でも、子を起こす時点で区画 build が在る")
    func theBuildFacetExistsWhenTheFirstChildIsLaunched() async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        let facet = WorkDirectory.facet(WorkDirectory.buildFacetName, under: directory)
        var base = hooks(scripted: Scripted(["echo ready; read line"]), ready: ready)
        let launch = base.launch
        var existedAtLaunch: [Bool] = []
        base.launch = { executable, directory, stamp, rate throws(CommandFailure) in
            existedAtLaunch.append(WorkDirectory.directoryExists(at: facet))
            return try launch(executable, directory, stamp, rate)
        }
        let session = WatchSession(
            directory: directory, context: testContext(), hooks: base, stopTimeout: 0.5)
        session.overlapsGenerations = true
        defer { session.stopBlocking() }
        #expect(!WorkDirectory.directoryExists(at: facet), "前提: 区画 build はまだ無い")

        await session.start()
        #expect(existedAtLaunch == [true], "子を起こす前に区画 build を用意していない: \(existedAtLaunch)")
    }

    /// **理由が空行や空白で始まっても、頭の行は最初の中身のある行である** (反証 1 回目の指摘 8 の見張り側)。
    @Test("子の理由が空行で始まっても、記録の頭の行は最初の中身のある行になる")
    func theHeadLineSkipsLeadingBlankLines() async throws {
        let ready = Ready()
        let (directory, script) = try failingWithNote("\\n  \\n   boom here\\nmore\\n")
        let session = try windowed(Scripted([script]), ready: ready, directory: directory)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        #expect(try #require(session.departed()).failedToStart)
        let reason = try #require(try recordedStatus(of: session)["notStartedReason"] as? String)
        #expect(reason.hasSuffix("\n" + BuildReport.sketchReportedPrefix + "boom here"), "\(reason)")
    }

    /// **前の見張りが残した「起動できなかった」記録は、始めるときに消える** (反証 2 回目の指摘 1)。新しい見張りの
    /// 最初の作り直しの間、前の回の理由で MCP サーバが答えない。作り直しの失敗・起こした記録は残す。
    @Test("見張りの開始は、前の見張りが残した起動できなかった記録を、最初の作り直しの前に消す", arguments: [
        (true, false, true), (false, false, false), (true, true, false),
    ])
    func startDiscardsAStaleNotStartedRecord(ok: Bool, launched: Bool, discarded: Bool) async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        let url = BuildReport.statusURL(under: directory)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stale: [String: Any] = [
            "schemaVersion": 1, "ok": ok, "status": 0, "output": "old", "configuration": "debug",
            "launched": launched, "notStartedReason": "Could not start sketch in /s: old", "timings": ["buildMs": 1],
        ]
        try JSONSerialization.data(withJSONObject: stale).write(to: url)
        var base = hooks(scripted: Scripted(["echo ready; read line"]), ready: ready)
        let rebuild = base.rebuild
        var existedAtRebuild: [Bool] = []
        base.rebuild = { directory throws(CommandFailure) in
            existedAtRebuild.append(FileManager.default.fileExists(atPath: url.path))
            return try await rebuild(directory)
        }
        let session = WatchSession(
            directory: directory, context: testContext(), hooks: base, stopTimeout: 0.5)
        defer { session.stopBlocking() }

        await session.start()
        #expect(existedAtRebuild == [!discarded], "最初の作り直しの時点の記録の有無が違う: \(existedAtRebuild)")
    }

    /// **子が理由を置いたなら、1 枚目を出した扱いの子でも起動できなかった回である** (合図の推定より先に効く)。
    /// 乗り換えの合図が先に来た子も、倒れた目印を置いた子 (自分のウィンドウに描く) も、理由が在れば確かな証拠になる。
    @Test("1 枚目を出した扱いの子や倒れた目印のある子でも、理由を置いて終わったなら起動できなかった回と読む", arguments: [false, true])
    func aReasonOutweighsTheShownGuess(fellBack: Bool) async throws {
        let ready = Ready()
        let (directory, script0) = try failingWithNote("boom\\n")
        let script = script0.replacingOccurrences(of: "echo ready;", with: "echo ready; read line;")
        let session = try windowed(Scripted([script]), ready: ready, directory: directory)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        if fellBack {
            let viewport = WatchCommand.viewportFacet(under: session.facetBase)
            try FileManager.default.createDirectory(at: viewport, withIntermediateDirectories: true)
            try Data().write(
                to: WorkDirectory.fellBackURL(forProcess: child.processIdentifier, under: viewport))
        } else {
            session.generationShown(pid: child.processIdentifier)
        }
        session.send("go\n")
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart, "理由を置いたのに起動できなかった回と読まなかった")
        let reason = try #require(try recordedStatus(of: session)["notStartedReason"] as? String)
        #expect(reason.hasSuffix(BuildReport.sketchReportedPrefix + "boom"), "\(reason)")
    }

    /// **記録に書かない回は、子の理由を記録に載せない** (反証 1 回目の指摘 7)。作り直しが通らなかった回の
    /// 記録 (`ok: false`) は直すものを持つので、子の理由で上書きしない。理由は読んで消し、端末の言葉の材料
    /// (返す記録) には載せる。
    @Test("作り直しが通らなかった記録の上には、子の理由を書かず、読んで消し、返す記録にだけ載せる")
    func aFailedRebuildRecordIsNotOverwrittenByTheChildsReason() async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        let facet = WorkDirectory.facet(WorkDirectory.buildFacetName, under: directory)
        let name = WorkDirectory.startFailureURL(forProcess: 0, under: facet).path.dropLast()
        let scripted = Scripted(["echo ready; read line; printf 'boom\\n' > '\(name)'$$; exit 1"])
        let session = try windowed(scripted, ready: ready, directory: directory)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        // 作り直しが通らなかった回の記録 (`ok: false`) を、子が終わる前に置く
        scripted.rebuildStatus = 1
        scripted.stamp = "s1"
        await session.tick()
        #expect(try recordedStatus(of: session)["ok"] as? Bool == false)
        session.send("go\n")
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart)
        let recorded = try recordedStatus(of: session)
        #expect(recorded["ok"] as? Bool == false, "失敗した作り直しの記録を上書きした")
        #expect(!(recorded["output"] as? String ?? "").contains("boom"), "子の理由を記録に載せた")
        #expect(departure.report?.output.contains("boom") == true, "返す記録に子の理由が無い")
        #expect(
            !FileManager.default.fileExists(
                atPath: WorkDirectory.startFailureURL(forProcess: child.processIdentifier, under: facet).path),
            "読んだ理由を消していない")
    }

    /// **ウィンドウの無い見張りでも、子が理由を置いて終わったなら起動できなかった回である** (#3222)。ウィンドウの有る無しは、
    /// 子が自分で渡した理由の確かさを変えない。置かれた理由は読んで消す。
    @Test("ウィンドウの無い見張りでも、子が理由を置いて終わったなら起動できなかった回と読み、理由は消す")
    func aWindowlessSessionReadsAReasonTheChildHandedOver() async throws {
        let ready = Ready()
        let (directory, script) = try failingWithNote("assembly failed\\n")
        let session = WatchSession(
            directory: directory, context: testContext(),
            hooks: hooks(scripted: Scripted([script]), ready: ready))
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart)
        let reason = try #require(try recordedStatus(of: session)["notStartedReason"] as? String)
        #expect(reason.hasSuffix(BuildReport.sketchReportedPrefix + "assembly failed"), "\(reason)")
        let facet = WorkDirectory.facet(WorkDirectory.buildFacetName, under: directory)
        #expect(
            !FileManager.default.fileExists(
                atPath: WorkDirectory.startFailureURL(forProcess: child.processIdentifier, under: facet).path))
    }

    // MARK: - ウィンドウの無い見張りと倒れた子 (#3222)

    /// 子が起動中の印 (`.starting.<pid>`) を置いてから `rest` を走らせる中身。**置き方は子の側
    /// (`WorkDirectory.markStarting`) と同じ綴り。** 区画 `build` は、見張りが子を起こす前に用意する。
    private func startingScript(in directory: URL, then rest: String) -> String {
        "echo ready; : > '\(startingPrefix(in: directory))'$$; \(rest)"
    }

    /// 印のファイル名の、pid の手前まで。
    private func startingPrefix(in directory: URL) -> String {
        let facet = WorkDirectory.facet(WorkDirectory.buildFacetName, under: directory)
        return String(WorkDirectory.startingURL(forProcess: 0, under: facet).path.dropLast())
    }

    private func windowless(_ script: String, in directory: URL, ready: Ready) -> WatchSession {
        WatchSession(
            directory: directory, context: testContext(),
            hooks: hooks(scripted: Scripted([script]), ready: ready))
    }

    /// **ウィンドウの無い見張りでも、1 枚目の前に失敗で終わった子は、起動できなかった回である。** 言葉も記録の形も
    /// ウィンドウのある見張りの起動失敗 (#3172) と同じ。前の版は止め済みなので、何も走っていない。
    @Test("ウィンドウの無い見張りでも、起動中の印を残したまま失敗で終わった子を、起動できなかった回と読む")
    func aWindowlessChildThatEndedWhileStartingDidNotStart() async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        let session = windowless(
            startingScript(in: directory, then: "exit 7"), in: directory, ready: ready)
        let started = await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart && !departure.keptPrevious)
        let reason =
            "Could not start sh in \(directory.path): it exited with code 7 before drawing its first frame"
        let report = try #require(departure.report)
        #expect(report.ok && !report.launched)
        #expect(report.notStartedReason == reason)
        #expect(report.output == reason + "\n\n" + started.output)
        let recorded = try recordedStatus(of: session)
        #expect(recorded["launched"] as? Bool == false, "区画の記録が起動した回のまま")
        #expect(recorded["notStartedReason"] as? String == reason)
        #expect(
            WatchCommand.failedStartLines(departure)
                == [report.summary, reason, WatchCommand.nothingRunningLine])
        #expect(session.departed() == nil, "同じ消え方を 2 度名乗った")
    }

    @Test("ウィンドウの無い見張りでも、起動中の印を残したまま落ちた子は、落ちたと名乗って起動できなかった回にする")
    func aWindowlessChildThatCrashedWhileStartingDidNotStart() async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        let session = windowless(
            startingScript(in: directory, then: "kill -SEGV $$"), in: directory, ready: ready)
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart && departure.wasSignalled && departure.status == SIGSEGV)
    }

    /// **1 枚目を出せば印が消える。** 消えた後で失敗した子は、走っていた子が消えた回で、これまでどおり。
    @Test("ウィンドウの無い見張りでは、1 枚目を出して印を消した後に失敗で終わった子は、自分で消えたと読む")
    func aWindowlessChildThatEndedAfterItsFirstFrameIsStillDeparted() async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        let session = windowless(
            startingScript(in: directory, then: "rm -f '\(startingPrefix(in: directory))'$$; exit 7"),
            in: directory, ready: ready)
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        #expect(session.departed() == WatchSession.Departure(status: 7, wasSignalled: false))
        #expect(try recordedStatus(of: session)["launched"] as? Bool == true)
    }

    @Test("ウィンドウの無い見張りでは、起動中の印を残していても、終了コード 0 で終わった子は起動の失敗にしない")
    func aWindowlessChildThatExitedZeroWhileStartingDidNotFailToStart() async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        let session = windowless(
            startingScript(in: directory, then: "exit 0"), in: directory, ready: ready)
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        #expect(session.departed() == WatchSession.Departure(status: 0, wasSignalled: false))
    }

    /// **倒れた子 (自分のウィンドウに描く) も同じ合図で覆う。** 目印 (`.fell-back.<pid>`) を置いた子は、これまで出した
    /// 扱いだった。`setup()` が投げて 1 枚も出さずに死んだ倒れた子は、起動できなかった回である。
    @Test("倒れた子が、起動中の印を残したまま失敗で終わったら、起動できなかった回と読む", arguments: [true, false])
    func aFallenChildThatEndedWhileStartingDidNotStart(drewFirstFrame: Bool) async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        // 出した子は、出したら印を消す (子の側の `markFirstFrame`)
        let rest =
            drewFirstFrame
            ? "read line; rm -f '\(startingPrefix(in: directory))'$$; exit 1" : "read line; exit 1"
        let session = try windowed(
            Scripted([startingScript(in: directory, then: rest)]), ready: ready, directory: directory)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        let viewport = WatchCommand.viewportFacet(under: session.facetBase)
        try FileManager.default.createDirectory(at: viewport, withIntermediateDirectories: true)
        try Data().write(
            to: WorkDirectory.fellBackURL(forProcess: child.processIdentifier, under: viewport))
        session.send("go\n")
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart == !drewFirstFrame, "倒れた子の読みが違う: \(departure)")
    }

    /// **ウィンドウのある・倒れていない子は、これまでどおり台の知らせだけで読む** (#3172 を変えない)。起動中の印が
    /// 残っていても台が出したと知らせていれば出した扱いで、印が消えていても台の知らせが無ければ出していない扱い。
    /// 2 つの合図が食い違っても、ウィンドウのある子は台の側が勝つ。
    @Test("ウィンドウのある子の読み分けは、起動中の印ではなく台の知らせで決まる", arguments: [true, false])
    func aWindowedChildIsStillReadByTheStageNotByTheStartingMark(shownByStage: Bool) async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        // 台が出したと知らせる子は印を残したまま、知らせない子は印を消してから終わる (食い違わせる)
        let rest =
            shownByStage
            ? "read line; exit 1" : "read line; rm -f '\(startingPrefix(in: directory))'$$; exit 1"
        let session = try windowed(
            Scripted([startingScript(in: directory, then: rest)]), ready: ready, directory: directory)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        if shownByStage { session.generationShown(pid: child.processIdentifier) }
        session.send("go\n")
        waitUntilGone(child)

        let departure = try #require(session.departed())
        #expect(
            departure.failedToStart == !shownByStage, "ウィンドウのある子の読みが、台の知らせに従わない: \(departure)")
    }

    /// **巡回が倒れた目印を先に見て消した後でも、起動中の印で読む** (#3222 の反証)。巡回は子の離脱の後に倒れた子の
    /// 口(`retireAfterFallback()`)を呼び、目印を消して前の世代を畳み、倒れた子を「乗り換えた」とみなす。その後で
    /// `setup()` が投げて 1 枚も出さずに死んだ子は、起動できなかった回である。
    @Test("倒れた目印を巡回が先に見て消した後でも、起動中の印を残して死んだ倒れた子は起動できなかった回と読む")
    func aFallenChildSeenByTheStepIsStillReadByItsStartingMark() async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        let mark = startingPrefix(in: directory)
        let (session, _, second) = try await previousAndNew(
            Scripted([
                "echo ready; read line",
                "echo ready; : > '\(mark)'$$; read line; exit 3",
            ]), ready: ready, previousShown: true, directory: directory)
        defer { session.stopBlocking() }
        _ = try placeFellBackMarker(of: second, for: session)
        #expect(await session.retireAfterFallback() != nil, "検査の前提: 巡回が目印を見た")
        try (second.standardInput as? Pipe)?.fileHandleForWriting.write(contentsOf: Data("go\n".utf8))
        waitUntilGone(second)

        let departure = try #require(session.departed())
        #expect(departure.failedToStart, "目印を消した後の倒れた子を、自分で消えたと読んだ")
        // 読んだ印は消す(死んだ pid の印を、次の作り直しまで残さない)
        let facet = WorkDirectory.facet(WorkDirectory.buildFacetName, under: directory)
        #expect(
            !FileManager.default.fileExists(
                atPath: WorkDirectory.startingURL(forProcess: second.processIdentifier, under: facet).path))
    }

    /// 巡回が見た後でも、1 枚目を出して印を消した倒れた子は、これまでどおり自分で消えたと読む。
    @Test("倒れた目印を巡回が先に見た後、印を消した(1 枚目を出した)倒れた子は、自分で消えたと読む")
    func aFallenChildThatDrewAfterTheStepSawItIsDeparted() async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        let mark = startingPrefix(in: directory)
        let (session, _, second) = try await previousAndNew(
            Scripted([
                "echo ready; read line",
                "echo ready; : > '\(mark)'$$; read line; rm -f '\(mark)'$$; exit 3",
            ]), ready: ready, previousShown: true, directory: directory)
        defer { session.stopBlocking() }
        _ = try placeFellBackMarker(of: second, for: session)
        #expect(await session.retireAfterFallback() != nil)
        try (second.standardInput as? Pipe)?.fileHandleForWriting.write(contentsOf: Data("go\n".utf8))
        waitUntilGone(second)

        #expect(session.departed() == WatchSession.Departure(status: 3, wasSignalled: false))
    }

    /// 「乗り換えたとみなす」もう 1 つの口(受け取れない世代)も同じ根: 台が何も言えない子は、起動中の印で読む。
    @Test("受け取れない世代として乗り換えたとみなした子も、起動中の印を残して死んだら起動できなかった回と読む")
    func anUndeliverableChildIsReadByItsStartingMark() async throws {
        let ready = Ready()
        let directory = try makeDirectory()
        let mark = startingPrefix(in: directory)
        let (session, _, second) = try await previousAndNew(
            Scripted([
                "echo ready; read line",
                "echo ready; : > '\(mark)'$$; read line; exit 3",
            ]), ready: ready, previousShown: true, directory: directory)
        defer { session.stopBlocking() }
        let waiting = session.waitingGeneration
        #expect(await session.retireAfterUndeliverable(waiting: waiting) != nil)
        try (second.standardInput as? Pipe)?.fileHandleForWriting.write(contentsOf: Data("go\n".utf8))
        waitUntilGone(second)

        #expect(try #require(session.departed()).failedToStart)
    }

    /// **番号は使い回される。** 止めた子・見ずに消えた子の印を残すと、同じ番号を巡り当てた新しい子が、
    /// 最初から起動中として終わったことになる。ただし生きている前の世代の印は残す。
    @Test("読まれずに残った起動中の印は、次の子を起こす前に掃かれる。生きている前の世代のものは残る")
    func leftoverStartingMarksAreSweptBeforeTheNextChild() async throws {
        let ready = Ready()
        let scripted = Scripted(["echo ready; read line", "echo ready; read line"])
        let directory = try makeDirectory()
        let facet = WorkDirectory.facet(WorkDirectory.buildFacetName, under: directory)
        try FileManager.default.createDirectory(at: facet, withIntermediateDirectories: true)
        let stray = WorkDirectory.startingURL(forProcess: 99999, under: facet)
        try Data().write(to: stray)
        let session = try windowed(scripted, ready: ready, directory: directory)
        defer { session.stopBlocking() }

        await session.start()
        #expect(!FileManager.default.fileExists(atPath: stray.path), "古い起動中の印が残っている")
        ready.waitForLast()
        let first = try #require(session.child)
        let alive = WorkDirectory.startingURL(forProcess: first.processIdentifier, under: facet)
        try Data().write(to: alive)
        scripted.stamp = "s1"
        await session.tick()
        #expect(session.outgoing === first)
        #expect(FileManager.default.fileExists(atPath: alive.path), "生きている前の世代の印まで掃いた")
    }

    /// **次の子の理由と取り違えない。** 読まれずに残った理由は、次の子を起こす前に掃く。
    @Test("読まれずに残った理由は、次の子を起こす前に掃かれる")
    func aLeftoverReasonIsSweptBeforeTheNextChild() async throws {
        let ready = Ready()
        let scripted = Scripted(["echo ready; read line"])
        let directory = try makeDirectory()
        let facet = WorkDirectory.facet(WorkDirectory.buildFacetName, under: directory)
        try FileManager.default.createDirectory(at: facet, withIntermediateDirectories: true)
        let stray = WorkDirectory.startFailureURL(forProcess: 99999, under: facet)
        try Data("stale".utf8).write(to: stray)
        let session = try windowed(scripted, ready: ready, directory: directory)
        defer { session.stopBlocking() }

        await session.start()
        #expect(!FileManager.default.fileExists(atPath: stray.path), "古い理由が残っている")
    }

    /// **次の作り直しで起動できれば、前の子の失敗は記録から消える。**
    @Test("起動できなかった回の次の作り直しで子が起動すれば、記録は起動した回に戻る")
    func theNextLaunchReplacesTheStartFailureRecord() async throws {
        let ready = Ready()
        let (directory, script) = try failingWithNote("boom\\n")
        let scripted = Scripted([script, "echo ready; read line"])
        let session = try windowed(scripted, ready: ready, directory: directory)
        defer { session.stopBlocking() }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)
        #expect(try #require(session.departed()).failedToStart)
        #expect(try recordedStatus(of: session)["launched"] as? Bool == false)

        scripted.stamp = "s1"
        await session.tick()
        ready.waitForLast()
        let recorded = try recordedStatus(of: session)
        #expect(recorded["launched"] as? Bool == true)
        #expect(recorded["notStartedReason"] == nil)
    }

    /// 口の側 (巡回の 1 拍) を通す: 前の版を残した回は畳まず、プレビューへ起こせなかったと出す。
    @Test("巡回は、起動できなかった回に前の版を残せれば畳まず、残せなければ畳む", arguments: [true, false])
    func theStepKeepsOrRetiresThePreviousVersion(keeps: Bool) async throws {
        let ready = Ready()
        let (session, first, second) = try await previousAndNew(
            Scripted(["echo ready; read line", "echo ready; exit 1"]), ready: ready,
            previousShown: keeps)
        defer { session.stopBlocking() }
        waitUntilGone(second)
        var lines: [(String?, Bool)] = []
        #expect(await WatchCommand.step(session, stopped: { false }, preview: { lines.append(($0, $1)) }))

        waitUntilGone(first, timeout: keeps ? 0.3 : 2)
        #expect(first.isRunning == keeps, "前の版の扱いが違う (残す: \(keeps))")
        let shown = try #require(lines.last)
        #expect(shown.0?.hasPrefix("Could not start sh: it exited with code 1") == true, "\(lines)")
        #expect(!shown.1, "回る印を止めていない")
    }

    // MARK: - 世代の重なり

    /// **止めてから起こすと、新しい子が最初の絵を焼くまで絵が途切れる** (手元では 417 ms・
    /// [#1142](https://github.com/mokume-metal/mokume/issues/1142))。順序を入れ替えて、画面が
    /// 入れ替わってから前の子を止める。
    @Test("重ねる見張りは、差し替えても前の子をすぐには止めない")
    func overlappingKeepsTheOutgoingChildAlive() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }

        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)

        await session.tick()
        ready.waitForLast()
        #expect(session.outgoing === leaving, "前の子を控えていない")
        #expect(leaving.isRunning, "画面が入れ替わる前に止めている")
        #expect(session.child !== leaving)

        await session.retireOutgoing()
        waitUntilGone(leaving)
        #expect(!leaving.isRunning, "入れ替わりの合図で止まっていない")
        #expect(session.outgoing == nil)
    }

    /// **合図が来ない回がある** (新しい世代が絵を出さずに消えた・ウィンドウがそもそも無い)。
    /// 重ねるのは 1 世代だけなので、次の差し替えが来たらそこで必ず止める。
    @Test("合図が来ないまま次の保存が来たら、そこで前の子を止める")
    func theOutgoingChildIsStoppedAtTheNextSwap() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }

        await session.start()
        ready.waitForLast()
        let first = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let second = try #require(session.child)
        #expect(session.outgoing === first)

        // 合図を送らないまま、もう 1 度保存された
        await session.tick()
        ready.waitForLast()
        waitUntilGone(first)
        #expect(!first.isRunning, "1 世代前が置き去りになっている")
        #expect(session.outgoing === second, "控えるのは直前の 1 世代だけである")
    }

    /// **ウィンドウが出せなかった実行では合図が来ない。** そこは今までどおり、止めてから起こす。
    @Test("重ねない見張りは、いままでどおり止めてから起こす")
    func withoutOverlapTheChildIsStoppedFirst() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(running: "echo ready; read line", ready: ready), stopTimeout: 0.5)
        defer { session.stopBlocking() }

        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        #expect(!leaving.isRunning, "止めずに起こしている")
        #expect(session.outgoing == nil)
    }

    /// **入力の宛先は「画面に出ている世代」である。** 重なっている間はまだ前の世代が映って
    /// いるので、そこへ届かないと、触った先と動く絵が食い違う。
    @Test("入力は、画面に出ている世代へ行く")
    func inputGoesToTheGenerationOnScreen() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }

        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)

        // 子は 1 行読んだら終わる。**どちらが終わったか**で宛先が分かる
        session.send("touch\n")
        waitUntilGone(leaving)
        #expect(!leaving.isRunning, "画面に出ている世代へ届いていない")
        #expect(arriving.isRunning, "まだ映っていない世代へ送っている")
    }

    // MARK: - 倒れた子 (#2350)

    /// 子が置く目印 (`.fell-back.<pid>`)。置き方は子の側 (`SharedFrameSurface.declareFallback`) と同じ綴り。
    private func placeFellBackMarker(of child: Process, for session: WatchSession) throws -> URL {
        let facet = WatchCommand.viewportFacet(under: session.facetBase)
        try FileManager.default.createDirectory(at: facet, withIntermediateDirectories: true)
        let marker = WorkDirectory.fellBackURL(forProcess: child.processIdentifier, under: facet)
        try Data().write(to: marker)
        return marker
    }

    /// **作り直した子が共有面を作れず自分のウィンドウへ倒れた回は、乗り換えの合図が来ない。** 前の世代
    /// (道具のウィンドウに映る) を畳まないと、2 つの子が次の保存まで走り続け、入力は前の世代へ行く。
    @Test("倒れた子の知らせが来たら、乗り換えの合図を待たずに前の世代を止め、入力の宛先は新しい子になる")
    func aChildThatFellBackRetiresTheOutgoingOne() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }

        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)
        #expect(session.outgoing === leaving)
        // 知らせが来ていないあいだは何も変わらない
        #expect(await session.retireAfterFallback() == nil)
        #expect(leaving.isRunning)
        #expect(session.outgoing === leaving)

        let marker = try placeFellBackMarker(of: arriving, for: session)
        let result = try #require(await session.retireAfterFallback())
        #expect(result.previous == .stopped)
        #expect(result.outcome != nil, "前の世代を止めた結果を返していない")
        waitUntilGone(leaving)
        #expect(!leaving.isRunning, "前の世代が退役していない")
        #expect(session.outgoing == nil)
        #expect(!FileManager.default.fileExists(atPath: marker.path), "見た目印を消していない")
        // 同じ知らせで、もう 1 度は働かない
        #expect(await session.retireAfterFallback() == nil)

        // 宛先は倒れた子 (新しい世代)。子は 1 行読んだら終わる
        session.send("touch\n")
        waitUntilGone(arriving)
        #expect(!arriving.isRunning, "入力が倒れた子へ届いていない")
    }

    /// **乗り換えを待っている世代の目印だけを読む。** 前の世代や、乗り換えた後の世代の目印で、
    /// 画面に出ている世代を畳まない。
    @Test("倒れた子の知らせは、乗り換えを待っている世代のものしか読まない")
    func onlyTheWaitingGenerationsMarkerCounts() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }

        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)

        // 前の世代の目印は、新しい世代のものと取り違えない
        _ = try placeFellBackMarker(of: leaving, for: session)
        #expect(await session.retireAfterFallback() == nil)
        #expect(leaving.isRunning)
        #expect(session.outgoing === leaving)

        // 乗り換えた後に置かれた目印は読まない (画面に出ている世代を畳まない)
        await session.generationPromoted()
        waitUntilGone(leaving)
        let late = try placeFellBackMarker(of: arriving, for: session)
        #expect(await session.retireAfterFallback() == nil)
        #expect(FileManager.default.fileExists(atPath: late.path))
        #expect(arriving.isRunning)
    }

    /// **掃いていない目印は、後の子が同じ pid を巡り当てると、倒れたと読まれる。** 新しい子を起こす前に
    /// 古い目印を掃く。退役のときも掃くが、乗り換えを待っている世代の目印はまだ見ていないので残す。
    @Test("古い倒れた目印は、新しい子を起こす前と退役のときに掃かれ、待っている世代の目印は残る")
    func staleFellBackMarkersAreSwept() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        let facet = WatchCommand.viewportFacet(under: session.facetBase)
        try FileManager.default.createDirectory(at: facet, withIntermediateDirectories: true)
        func marker(_ pid: Int32) -> URL { WorkDirectory.fellBackURL(forProcess: pid, under: facet) }
        func place(_ pid: Int32) throws { try Data().write(to: marker(pid)) }
        func exists(_ pid: Int32) -> Bool { FileManager.default.fileExists(atPath: marker(pid).path) }

        // 見る前に残った目印 (もう居ない世代のもの)。次の子を起こす前に掃かれる
        try place(999_001)
        await session.start()
        ready.waitForLast()
        #expect(!exists(999_001), "子を起こす前に古い目印を掃いていない")

        let first = try #require(session.child)
        // 見ないまま次の保存が来た世代の目印 (退役は乗り換えを待っている世代の目印を残すので、
        // 起こす前の掃除が要る)
        try place(first.processIdentifier)
        await session.tick()
        ready.waitForLast()
        #expect(!exists(first.processIdentifier), "2 回目の起こしの前に古い目印を掃いていない")
        let arriving = try #require(session.child)
        #expect(session.outgoing === first)

        // 退役: 乗り換えを待っている世代の目印は残り、ほかの古い目印は掃かれる
        try place(arriving.processIdentifier)
        try place(999_003)
        // 乗り換えの合図で畳む (乗り換えると、待っている世代は居なくなる)
        await session.retireOutgoing()
        #expect(!exists(999_003), "退役のときに古い目印を掃いていない")
        #expect(exists(arriving.processIdentifier), "乗り換えを待っている世代の目印まで掃いた")
    }

    /// **口の配線**: 巡回の 1 拍 (`step`) が倒れた子を見つけて前の世代を畳み、端末とプレビューへ名乗る。
    @Test("巡回の 1 拍は、倒れた子の知らせで前の世代を畳み、プレビューへ名乗る")
    func theLoopStepRetiresAndNamesAFallenChild() async throws {
        let kept = SignalState.current()
        defer { kept.restore() }
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)
        _ = try placeFellBackMarker(of: arriving, for: session)

        var lines: [(String?, Bool)] = []
        await WatchCommand.step(session, stopped: { false }, preview: { lines.append(($0, $1)) })

        waitUntilGone(leaving)
        #expect(!leaving.isRunning, "巡回が倒れた子を見つけて前の世代を畳んでいない")
        let named = WatchCommand.fellBackLine(previous: .stopped)
        #expect(lines.contains { $0.0 == named && $0.1 == false }, "プレビューへ名乗っていない: \(lines)")
    }

    // MARK: - 合図が名乗る子の番号で照合する (#2982)

    /// 保存を 2 度続けた回の並びを作る。B が映り、C を起こし、合図が来ないまま 2 度目の保存で B を畳み、
    /// C を前の世代へ回して D を待つ。
    private func twoSavesInARow(_ session: WatchSession, ready: Ready) async throws -> (
        mapped: Process, previous: Process, waiting: Process
    ) {
        await session.start()
        ready.waitForLast()
        let shown = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let second = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let third = try #require(session.child)
        waitUntilGone(shown)
        #expect(!shown.isRunning, "検査の前提: 映っていた世代が畳まれている")
        #expect(session.outgoing === second)
        #expect(session.waitingGeneration === third)
        return (shown, second, third)
    }

    /// **前の世代 (C) の乗り換えの合図は、待っている次の世代 (D) のものではない。** 番号を見ずに待ちを下ろして
    /// C を畳むと、D が倒れても見張りはもう待っていないので何もせず、道具のウィンドウには畳まれた C の絵が凍る。
    @Test("待っていない世代の乗り換えの合図は受けず、続けて D が倒れたら前の世代を畳める")
    func aPromotionOfTheOutgoingGenerationDoesNotEndTheWait() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        let generations = try await twoSavesInARow(session, ready: ready)

        // C (前の世代) が 1 枚焼いて乗り換えた合図。番号は C のもの
        let stopped = await session.generationPromoted(pid: generations.previous.processIdentifier)
        #expect(stopped == nil)
        #expect(generations.previous.isRunning, "待っていない世代の合図で、映っている世代を畳んだ")
        #expect(session.outgoing === generations.previous)
        #expect(session.waitingGeneration === generations.waiting, "待ちが下りた")

        // 続けて D が倒れる。待ちが残っているので、倒れた子の口が前の世代を畳める
        _ = try placeFellBackMarker(of: generations.waiting, for: session)
        #expect(await session.retireAfterFallback() != nil, "D の倒れを受けられない")
        waitUntilGone(generations.previous)
        #expect(!generations.previous.isRunning)
    }

    @Test("待っている世代の番号の合図は受けて前の世代を畳み、番号の無い合図は今までどおり受ける")
    func aPromotionOfTheWaitingGenerationRetiresTheOutgoingOne() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        let generations = try await twoSavesInARow(session, ready: ready)

        await session.generationPromoted(pid: generations.waiting.processIdentifier)
        waitUntilGone(generations.previous)
        #expect(!generations.previous.isRunning, "待っている世代の合図で前の世代を畳んでいない")
        #expect(session.waitingGeneration == nil)

        // 番号を名乗らない子 (古いライブラリ) の合図は、今までの推定どおり待っている世代のものと読む
        let readyLegacy = Ready()
        let other = try overlapping(ready: readyLegacy)
        defer { other.stopBlocking() }
        let again = try await twoSavesInARow(other, ready: readyLegacy)
        await other.generationPromoted(pid: nil)
        waitUntilGone(again.previous)
        #expect(!again.previous.isRunning, "番号の無い合図を受けていない")
    }

    @Test("受け取れない知らせは、読めた目録の番号が待っている世代でなければ受けない")
    func anUndeliverableNoticeFromAnotherGenerationIsNotTaken() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        let generations = try await twoSavesInARow(session, ready: ready)

        // 前の世代 (C) の目録の知らせ
        #expect(
            await session.retireAfterUndeliverable(
                waiting: generations.waiting, pid: generations.previous.processIdentifier) == nil)
        #expect(generations.previous.isRunning)
        #expect(session.waitingGeneration === generations.waiting)

        // 待っている世代 (D) の目録の知らせは受ける
        let taken = await session.retireAfterUndeliverable(
            waiting: generations.waiting, pid: generations.waiting.processIdentifier)
        #expect(taken != nil)
        waitUntilGone(generations.previous)
        #expect(!generations.previous.isRunning)
    }

    // MARK: - 台へ世代を手放したと伝える口 (#2983)

    /// **台は、畳まれた世代・居なくなった世代のカーソルの頼みを、読み直す契機が来ないまま持ち続ける**
    /// ([#2983](https://github.com/mokume-metal/mokume/issues/2983))。台の知らせを通らない 3 つの口
    /// (倒れた子・子の離脱・合図の来ないまま次の保存) から、台へ手放したと伝える。

    @Test("倒れた子の知らせで前の世代を畳むとき、台へ世代を手放したと伝える")
    func aFallenChildTellsTheDisplayToRelinquish() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        var told = 0
        session.relinquishesDisplay = { _ in told += 1 }
        await session.start()
        ready.waitForLast()
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)

        // 知らせが来ていないあいだは伝えない
        #expect(await session.retireAfterFallback() == nil)
        #expect(told == 0)
        _ = try placeFellBackMarker(of: arriving, for: session)
        #expect(await session.retireAfterFallback() != nil)
        #expect(told == 1, "倒れた子で台へ伝えていない")
        // 同じ知らせで、もう 1 度は伝えない
        #expect(await session.retireAfterFallback() == nil)
        #expect(told == 1)
    }

    @Test("子が消えたと名乗るとき、台へ世代を手放したと伝え、同じ消え方では 1 度だけ")
    func aDepartedChildTellsTheDisplayToRelinquish() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(running: "echo ready; exit 7", ready: ready))
        var told = 0
        session.relinquishesDisplay = { _ in told += 1 }
        await session.start()
        let child = try #require(session.child)
        ready.waitForLast()
        waitUntilGone(child)

        #expect(session.departed() != nil)
        #expect(told == 1, "子の離脱で台へ伝えていない")
        #expect(session.departed() == nil)
        #expect(told == 1, "同じ消え方で 2 度伝えた")
    }

    @Test("乗り換えの合図が来ないまま次の保存が来て、映っている世代を畳むとき、台へ手放したと伝える")
    func retiringTheDisplayedGenerationAtTheNextSwapTellsTheDisplay() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        var told = 0
        session.relinquishesDisplay = { _ in told += 1 }
        await session.start()
        ready.waitForLast()
        let shown = try #require(session.child)
        // 1 回目の保存: 映っている世代は前の世代になる。畳むものが無いので伝えない
        await session.tick()
        ready.waitForLast()
        #expect(session.outgoing === shown)
        #expect(told == 0, "畳む世代が無いのに伝えた")

        // 合図が来ないまま 2 回目の保存: 映っている世代を畳む
        await session.tick()
        ready.waitForLast()
        waitUntilGone(shown)
        #expect(!shown.isRunning)
        #expect(told == 1, "合図の来ない次の保存で台へ伝えていない")
    }

    /// **台へ伝えるのは、前の世代を止めた後である** ([#2983])。止める前に伝えると、止まるまでに書く 1 枚で
    /// 台が頼みを読み直す。倒れた子と、合図の来ないまま次の保存の 2 つの口で、伝えた時点で前の世代が
    /// もう動いていないことを見る。
    ///
    /// [#2983]: https://github.com/mokume-metal/mokume/issues/2983
    @Test("倒れた子の口は、前の世代を止めた後に台へ伝える")
    func aFallenChildTellsTheDisplayAfterStoppingThePreviousGeneration() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)
        var runningWhenTold: [Bool] = []
        session.relinquishesDisplay = { _ in runningWhenTold.append(leaving.isRunning) }
        _ = try placeFellBackMarker(of: arriving, for: session)
        #expect(await session.retireAfterFallback() != nil)
        #expect(runningWhenTold == [false], "前の世代を止める前に台へ伝えた: \(runningWhenTold)")
    }

    @Test("合図の来ないまま次の保存の口は、映っていた世代を止めた後に台へ伝える")
    func theNextSwapTellsTheDisplayAfterStoppingTheDisplayedGeneration() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let shown = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        var runningWhenTold: [Bool] = []
        session.relinquishesDisplay = { _ in runningWhenTold.append(shown.isRunning) }
        await session.tick()
        ready.waitForLast()
        #expect(runningWhenTold == [false], "映っていた世代を止める前に台へ伝えた: \(runningWhenTold)")
    }

    /// **手放す世代は番号で指す** ([#2982](https://github.com/mokume-metal/mokume/issues/2982))。台が、映っている
    /// 生きた世代に当てず、まだ採っていない死んだ子の目録も手放した扱いにするために。
    @Test("台へ伝える番号は、倒れた子・離脱・次の保存の 3 つの口で、手放す世代のものである")
    func theDisplayIsToldWhichGenerationsAreLetGo() async throws {
        // 倒れた子: 倒れた子と、畳む前の世代
        do {
            let ready = Ready()
            let session = try overlapping(ready: ready)
            defer { session.stopBlocking() }
            await session.start()
            ready.waitForLast()
            let leaving = try #require(session.child)
            await session.tick()
            ready.waitForLast()
            let arriving = try #require(session.child)
            var told: [[Int32]] = []
            session.relinquishesDisplay = { told.append($0) }
            _ = try placeFellBackMarker(of: arriving, for: session)
            #expect(await session.retireAfterFallback() != nil)
            #expect(
                told == [[arriving.processIdentifier, leaving.processIdentifier]], "倒れた子: \(told)")
        }
        // 次の保存: 畳んだ映っていた世代
        do {
            let ready = Ready()
            let session = try overlapping(ready: ready)
            defer { session.stopBlocking() }
            await session.start()
            ready.waitForLast()
            let shown = try #require(session.child)
            await session.tick()
            ready.waitForLast()
            var told: [[Int32]] = []
            session.relinquishesDisplay = { told.append($0) }
            await session.tick()
            ready.waitForLast()
            #expect(told == [[shown.processIdentifier]], "次の保存: \(told)")
        }
        // 離脱: 消えた子と、畳む前の世代
        do {
            let ready = Ready()
            let session = WatchSession(
                directory: try makeDirectory(), context: testContext(),
                hooks: hooks(running: "echo ready; exit 7", ready: ready))
            var told: [[Int32]] = []
            session.relinquishesDisplay = { told.append($0) }
            await session.start()
            let child = try #require(session.child)
            ready.waitForLast()
            waitUntilGone(child)
            #expect(session.departed() != nil)
            #expect(told == [[child.processIdentifier]], "離脱: \(told)")
        }
    }

    /// **映っている前の世代 (`outgoing`) が自分で終わる・落ちる回も、台へ伝える** ([#2983] の反証)。
    /// `departed()` は `child` だけを見るので、乗り換えを待つ間に映っている前の世代が消えても、台は
    /// 消えた世代の頼みを持ち続ける。
    ///
    /// [#2983]: https://github.com/mokume-metal/mokume/issues/2983
    @Test("映っている前の世代が自分で終わったら、台へその番号で伝え、1 度だけ伝える")
    func anOutgoingGenerationThatEndsTellsTheDisplay() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        #expect(session.outgoing === leaving)
        var told: [[Int32]] = []
        session.relinquishesDisplay = { told.append($0) }

        session.relinquishIfOutgoingDeparted()
        #expect(told.isEmpty, "生きている前の世代で伝えた")
        // 前の世代が自分で終わる (子は 1 行読んだら終わる。入力は映っている前の世代へ届く)
        session.send("touch\n")
        waitUntilGone(leaving)
        session.relinquishIfOutgoingDeparted()
        #expect(told == [[leaving.processIdentifier]], "\(told)")
        session.relinquishIfOutgoingDeparted()
        #expect(told.count == 1, "同じ世代を 2 度伝えた")
    }

    /// 受け取れない知らせで前の世代を畳むときも、畳んだ世代を台へ伝える (台が畳んだ世代を映しているかもしれない)。
    /// 乗り換えを待っている世代は、これから書くので含めない。
    @Test("受け取れない知らせで前の世代を畳むとき、畳んだ世代だけを台へ伝える")
    func anUndeliverableNoticeTellsTheDisplayWhichGenerationWasRetired() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)
        var told: [[Int32]] = []
        session.relinquishesDisplay = { told.append($0) }
        #expect(await session.retireAfterUndeliverable(waiting: arriving) != nil)
        #expect(told == [[leaving.processIdentifier]], "\(told)")
    }

    // MARK: - 道具のウィンドウが受け取れない世代 (#2928)

    /// **乗り換えの合図が来ない 2 つの形** (目録が読めない・面を引けない) は、道具のウィンドウだけが知る。
    /// 前の世代を残したまま、プレビューの「起こしている」が終わらない・端末は黙る、になっていた。
    @Test(
        "道具のウィンドウが絵を受け取れないと知らされたら、前の世代を畳み、入力は新しい子へ行き、プレビューと端末へ 1 度名乗る",
        arguments: [UndeliverableGeneration.unreadableManifest, .unreadableFile, .noSurface, .unusableSurface])
    func anUndeliverableGenerationRetiresTheOutgoingOne(cause: UndeliverableGeneration) async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)
        #expect(session.outgoing === leaving)

        var lines: [(String?, Bool)] = []
        // 知らせを受けた時点で待っている世代を控える (ウィンドウの口と同じ)
        let waiting = session.waitingGeneration
        #expect(waiting === arriving)
        // ウィンドウごとに知らせが来る (作品のウィンドウとプレビュー)。畳むのも名乗るのも 1 度
        for _ in 0..<2 {
            await WatchCommand.retireUndeliverable(
                cause, session: session, waiting: waiting, preview: { lines.append(($0, $1)) })
        }

        waitUntilGone(leaving)
        #expect(!leaving.isRunning, "前の世代が退役していない")
        #expect(session.outgoing == nil)
        #expect(lines.count == 1, "2 度名乗っている: \(lines)")
        let named = WatchCommand.undeliverableLine(previous: .stopped, cause: cause, inTerminal: false)
        #expect(lines.first?.0 == named && lines.first?.1 == false, "回る印を止めて名乗っていない: \(lines)")
        // プレビューには、版の形に関わる失敗なら候補を言う (権限・置き場の失敗に版の案内は付けない)
        #expect(named.contains("mokume doctor") == (cause == .unreadableManifest || cause == .noSurface), "\(named)")

        session.send("touch\n")
        waitUntilGone(arriving)
        #expect(!arriving.isRunning, "入力が新しい子へ届いていない")
    }

    /// **乗り換えを待っている、生きている世代のときだけ動く。** 乗り換えた後・子が居ない・重ねない見張りの
    /// 知らせで、画面に出ている世代を畳まない。
    @Test("受け取れない知らせは、乗り換えを待っていない世代・既に居ない子には何もしない")
    func anUndeliverableNoticeOnlyCountsForTheWaitingLiveGeneration() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)

        // 乗り換えた後の知らせは、画面に出ている世代を畳まない
        await session.generationPromoted()
        waitUntilGone(leaving)
        #expect(session.waitingGeneration == nil)
        #expect(await session.retireAfterUndeliverable(waiting: arriving) == nil)
        #expect(arriving.isRunning)

        // 乗り換えを待っていても、子が既に居ないときは「子の離脱」の口に任せる (二重に名乗らない)
        await session.tick()
        ready.waitForLast()
        let departing = try #require(session.child)
        let previous = try #require(session.outgoing)
        departing.terminate()
        waitUntilGone(departing)
        #expect(await session.retireAfterUndeliverable(waiting: departing) == nil)
        #expect(previous.isRunning, "居ない子の知らせで前の世代を畳んでいる")
        #expect(session.outgoing === previous)
    }

    /// 乗り換えを待たない見張り (ウィンドウが出せなかった実行) では、知らせの口が無いので何もしない。
    @Test("重ねない見張りは、受け取れない知らせを読まない")
    func withoutOverlapAnUndeliverableNoticeChangesNothing() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(running: "echo ready; read line", ready: ready), stopTimeout: 0.5)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let child = try #require(session.child)
        #expect(session.waitingGeneration == nil, "重ねない見張りは乗り換えを待たない")
        #expect(await session.retireAfterUndeliverable(waiting: child) == nil)
        #expect(child.isRunning)
    }

    /// **知らせは世代の印を持たず、`Task` で遅れて捌かれる。** 作り直しの続きが先に走ると、前の世代 (C) の
    /// 知らせが次の世代 (D) に当たり、まだ受け取れるかも分からない D の前の世代 (C) を畳んでしまう。受けた
    /// 時点で控えた世代と、いま待っている世代が違えば何もしない。
    @Test("受け取れない知らせは、知らせが出た後に世代が替わっていれば、次の世代には当たらない")
    func aStaleUndeliverableNoticeDoesNotHitTheNextGeneration() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        await session.tick()
        ready.waitForLast()
        let older = try #require(session.child)
        // 知らせを受けた (C が待っていた) 後、捌かれる前に作り直しの続きが走る
        let waiting = session.waitingGeneration
        #expect(waiting === older)
        await session.tick()
        ready.waitForLast()
        let newer = try #require(session.child)
        #expect(newer !== older)
        #expect(session.outgoing === older)

        var lines: [(String?, Bool)] = []
        await WatchCommand.retireUndeliverable(
            .noSurface, session: session, waiting: waiting, preview: { lines.append(($0, $1)) })
        #expect(lines.isEmpty, "前の世代の知らせで名乗っている: \(lines)")
        #expect(older.isRunning, "前の世代の知らせで、次の世代の前の世代を畳んでいる")
        #expect(session.outgoing === older)
        #expect(session.waitingGeneration === newer, "次の世代の待ちを下ろしている")
    }

    /// 見張りを終えている最中 (終わりを頼まれた後) に知らせが来ても、名乗らず畳まない。止める順序を横から割らない。
    @Test("終わりを頼まれた後の受け取れない知らせは、名乗らず畳まない")
    func anUndeliverableNoticeAfterAStopRequestChangesNothing() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)
        let waiting = session.waitingGeneration

        session.noteStopRequested()
        var lines: [(String?, Bool)] = []
        await WatchCommand.retireUndeliverable(
            .noSurface, session: session, waiting: waiting, preview: { lines.append(($0, $1)) })
        #expect(lines.isEmpty, "終える最中に名乗っている: \(lines)")
        #expect(leaving.isRunning && session.outgoing === leaving, "終える最中に前の世代を畳んでいる")
        #expect(arriving.isRunning)
    }

    /// 同じ候補を端末に 2 度言わない。目録が読めない形では、台が理由と候補を名乗り済み (#2889) なので、
    /// 端末の行はそれを指して繰り返さない。面を引けない形では台は何も言っていないので、行が候補を言う。
    @Test("端末の行は、台が候補を名乗った形ではそれを繰り返さない")
    func theTerminalLineDoesNotRepeatTheCandidateTheStageSaid() {
        let unreadable = WatchCommand.undeliverableLine(
            previous: .stopped, cause: .unreadableManifest, inTerminal: true)
        let noSurface = WatchCommand.undeliverableLine(
            previous: .stopped, cause: .noSurface, inTerminal: true)
        // 面は引けたが絵にできない形 (道具の GPU の事情) は、版の案内を付けない
        let unusable = WatchCommand.undeliverableLine(
            previous: .stopped, cause: .unusableSurface, inTerminal: true)
        #expect(!unusable.contains("mokume doctor") && unusable.contains("found"), "\(unusable)")
        let preview = WatchCommand.undeliverableLine(
            previous: .stopped, cause: .unreadableManifest, inTerminal: false)
        let file = WatchCommand.undeliverableLine(
            previous: .stopped, cause: .unreadableFile, inTerminal: false)
        #expect(!file.contains("mokume doctor"), "版の形と無関係な失敗に版の案内を付けている: \(file)")
        #expect(!unreadable.contains("mokume doctor"), "\(unreadable)")
        #expect(noSurface.contains("mokume doctor"), "\(noSurface)")
        #expect(preview.contains("mokume doctor"), "\(preview)")
        // 畳めずに置いていくときは、止めたと言わない。最初の子は前の世代を言わない
        let left = WatchCommand.undeliverableLine(previous: .left, cause: .noSurface, inTerminal: true)
        let none = WatchCommand.undeliverableLine(previous: .none, cause: .noSurface, inTerminal: true)
        #expect(!left.contains("is stopped") && left.contains("keeps running"), "\(left)")
        #expect(!none.contains("previous"), "\(none)")
    }

    /// 畳めずに置いていくときは、止めたと言い切らない。
    @Test("前の世代を畳めなかったときの行は、止めたと言わずに走り続けると言う")
    func theFallbackLineDoesNotClaimAStopThatDidNotHappen() {
        let stopped = WatchCommand.fellBackLine(previous: .stopped)
        let left = WatchCommand.fellBackLine(previous: .left)
        let none = WatchCommand.fellBackLine(previous: .none)
        #expect(stopped.contains("previous version is stopped"))
        #expect(!left.contains("is stopped"), "畳めていないのに止めたと言っている")
        #expect(left.contains("keeps running"))
        #expect(!none.contains("previous"), "前の世代が居ないのに前の世代を言っている")
    }

    /// 重ねない見張り (ウィンドウが出せなかった実行) には乗り換えを待つ世代が居ないので、目印があっても何もしない。
    @Test("重ねない見張りは、倒れた子の知らせを読まない")
    func withoutOverlapAMarkerChangesNothing() async throws {
        let ready = Ready()
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(running: "echo ready; read line", ready: ready), stopTimeout: 0.5)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        let child = try #require(session.child)

        _ = try placeFellBackMarker(of: child, for: session)
        #expect(await session.retireAfterFallback() == nil)
        #expect(child.isRunning)
    }

    /// 期限を越えたら子を落とす係。
    ///
    /// **`Process` は `Sendable` ではない**が、期限を数えるのは別の走りでなければならない
    /// (数える相手が main を塞いでいる)。落とす 1 手と落としたかの印だけをここへ閉じて渡す。
    ///
    /// **型ごと `nonisolated` にする。** 理由は `BuildProcess` の同名の係が書いているものと
    /// 同じで、既定の隔離 (`Package.swift` の `.defaultIsolation(MainActor.self)`) のままだと
    /// 期限を数える閉包まで main actor と推論され、別の走りで鳴った瞬間に落ちる
    /// (実測: `dispatch_assert_queue` の SIGTRAP でバンドルごと死ぬ)。**写しのままにするのは、
    /// 割れれば黙らずに落ちるからである** ([ADR-0008] 決定 6)。
    ///
    /// [ADR-0008]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0008-mechanism-needs-demonstrated-harm.md
    nonisolated private final class Deadline: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var killed = false
        init(_ process: Process) { self.process = process }
        var didKill: Bool { lock.withLock { killed } }

        /// 期限を仕掛ける。**鳴る先は main の外である。**
        ///
        /// - Returns: 間に合ったときに取り下げる札。
        func arm(after seconds: Double) -> DispatchWorkItem {
            let alarm = DispatchWorkItem { self.kill() }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: alarm)
            return alarm
        }

        private func kill() {
            lock.withLock { killed = true }
            process.terminate()
        }
    }

    /// **応えない子へ書き続けても、送る側は戻る。**
    ///
    /// 読み口に立てた `O_NONBLOCK` は親の書き口に効かない (管の両端は別の open file
    /// description) ので、親が立てないと管の容量 (64KB) が埋まった次の `write` で
    /// **main が永久に塞がる** — ウィンドウも保存の検出も合図の巡回も、まとめて止まる (#1296)。
    @Test("読まない子へ管の容量を越えて送っても、送る側は戻る")
    func sendingToAChildThatNeverReadsReturns() async throws {
        let ready = Ready()
        // **読まず・眠り続ける子。** `exec` で置き換えるので `sh` は残らず、止めるのは
        // この 1 人で済む (既定のヘルパが眠りを避けているのは、置き去りを作らないため)
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(running: "echo ready; exec tail -f /dev/null", ready: ready), stopTimeout: 1)
        defer { session.stopBlocking() }

        await session.start()
        ready.waitForLast()
        let child = try #require(session.child)

        // **待つ側が期限を持つ。** 塞がったらここで子を落とす — 読み口が閉じれば `write`
        // は EPIPE で戻るので、**壊れていても run 全体は固まらず**、救出した印が赤で名乗る
        let deadline = Deadline(child)
        let alarm = deadline.arm(after: 5)
        defer { alarm.cancel() }

        // 1 件は約 50 バイト。管の容量 (64KB) を十分に越える数を書く
        let line = #"{"type":"mouseMoved","x":123.45,"y":678.90}"# + "\n"
        // **`send(_:)` の約束どおり `SIGPIPE` を無視する** (実行時は `WatchCommand` が置く)。
        // 無視しないと、期限で救出した後の書き込みで**検査の走り自体が落ちて**、塞がったのか
        // 別の理由で死んだのかを読めない
        //
        // **無視するのは書いている間だけ** (#1937)。受け口を持ったまま `await` を跨ぐと、
        // 中断している間に走るほかの検査の控えと戻しが、この検査の内側に収まらない
        do {
            let kept = SignalState.current()
            defer { kept.restore() }
            signal(SIGPIPE, SIG_IGN)
            for _ in 0..<4_000 { session.send(line) }
        }

        #expect(!deadline.didKill, "読まない子への書き込みで塞がり、期限で落として戻した")
        // **救出されていない回にだけ訊く。** 落とした後の「消えている」は当たり前で、
        // ここで見たいのは**子が自分で消えていて、塞がる機会が無かった**回である
        if !deadline.didKill {
            #expect(child.isRunning, "子が自分で消えている — 塞がるかどうかを見られていない")
        }
    }

    /// 目印のファイルが現れるまで読まず、現れたら標準入力を全部ファイルへ写す子の台本。
    /// 待ちは子の中にあり、検査が終わるときに ``WatchSession/stopBlocking()`` が子ごと止める。
    private func readsWhenFlagged(flag: URL, out: URL) -> String {
        "echo ready; while [ ! -e '\(flag.path)' ]; do sleep 0.02; done; exec cat > '\(out.path)'"
    }

    /// 線の 1 行 (CLI の側からは `InputEvent.wireLine` が見えないので、同じ形を手で組む)。
    private static func dropLine(paths: [String]) -> String {
        let list = paths.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"type":"fileDropped","paths":["# + list + #"],"x":10.0,"y":20.0}"# + "\n"
    }

    private static func moveLine(_ x: Int, _ y: Int) -> String {
        #"{"type":"mouseMoved","x":"# + "\(x).0" + #","y":"# + "\(y).0" + "}\n"
    }

    /// ファイルが `size` バイトになるのを、期限つきで待つ。
    private func waitForFile(_ url: URL, size: Int, seconds: Double = 15) -> Data? {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let data = try? Data(contentsOf: url), data.count >= size { return data }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return try? Data(contentsOf: url)
    }

    /// **大きな 1 行は、短く書けても、書き切る** ([#3061](https://github.com/mokume-metal/mokume/issues/3061))。
    ///
    /// `fileDropped` の 1 行はパスの本数に比例して伸びる。管の容量 (64KB) を越える行は、非閉塞の `write` が
    /// 行の途中で短く戻ることがある。残りを捨てると、改行の無い断片が子の溜まりに残り、次の 1 行の頭に
    /// 継ぎ足されて両方を壊す。書き残しの間は他の行を割り込ませず、読み始めた子へ残りを書き切る。
    @Test("管の容量を越える 1 行は、短く書けても残りを持ち、子が読み始めたら書き切る。間の行は割り込まない")
    @MainActor
    func aLongLineIsWrittenToTheEndWithoutInterleaving() async throws {
        let ready = Ready()
        let folder = try makeDirectory()
        let flag = folder.appendingPathComponent("go-\(UUID().uuidString)")
        let out = folder.appendingPathComponent("out-\(UUID().uuidString).txt")
        let session = WatchSession(
            directory: folder, context: testContext(),
            hooks: hooks(running: readsWhenFlagged(flag: flag, out: out), ready: ready),
            stopTimeout: 1)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()

        let kept = SignalState.current()
        defer { kept.restore() }
        signal(SIGPIPE, SIG_IGN)

        // 長いパス 2000 本 (約 400KB・子の上限 1MiB の内側)。管の容量 64KB を大きく越える
        let paths = (0..<2000).map { "/tmp/" + String(repeating: "d\($0)/", count: 40) + "file.png" }
        let long = Self.dropLine(paths: paths)
        #expect(long.utf8.count > 300_000 && long.utf8.count < InputWire.lineLimit)
        session.send(long)
        #expect(
            session.unsentInputBytes > 0 && session.unsentInputBytes < long.utf8.count,
            "短く書けて残りを持つはずが、残り \(session.unsentInputBytes) バイト")

        // 書き残している間に来た行は、行の途中に入れず捨てる
        let between = Self.moveLine(1, 2)
        session.send(between)

        // 子が読み始める。続きは巡回 (flushPendingInput) が、期限つきで書く
        FileManager.default.createFile(atPath: flag.path, contents: Data())
        let deadline = Date().addingTimeInterval(15)
        while session.unsentInputBytes > 0, Date() < deadline {
            session.flushPendingInput()
            usleep(10_000)
        }
        #expect(session.unsentInputBytes == 0, "続きを書き切れなかった")
        // 書き切った後の行は、そのまま続く
        let after = Self.moveLine(3, 4)
        session.send(after)
        try (session.child?.standardInput as? Pipe)?.fileHandleForWriting.close()

        let expected = Data((long + after).utf8)
        let written = try #require(waitForFile(out, size: expected.count))
        #expect(written == expected, "子に届いた行が、書いたものと違う (\(written.count) / \(expected.count) バイト)")
    }

    /// **子の上限を越える 1 行は流さず、名乗る。** 流すと子は溜めたぶんを全部捨て、残りが行の頭を失った断片として届く。
    @Test("子の上限を越える 1 行は管へ流さず、大きさを名乗り、次の行は通る")
    @MainActor
    func anOversizedLineIsRefusedAndTheNextOneGoesThrough() async throws {
        let ready = Ready()
        let folder = try makeDirectory()
        let flag = folder.appendingPathComponent("go-\(UUID().uuidString)")
        let out = folder.appendingPathComponent("out-\(UUID().uuidString).txt")
        let session = WatchSession(
            directory: folder, context: testContext(),
            hooks: hooks(running: readsWhenFlagged(flag: flag, out: out), ready: ready),
            stopTimeout: 1)
        defer { session.stopBlocking() }
        await session.start()
        ready.waitForLast()
        FileManager.default.createFile(atPath: flag.path, contents: Data())

        let kept = SignalState.current()
        defer { kept.restore() }
        signal(SIGPIPE, SIG_IGN)

        var refused: [Int] = []
        session.onOversizedInput = { refused.append($0) }
        let huge = Self.dropLine(
            paths: Array(repeating: "/tmp/" + String(repeating: "x", count: 200), count: 6000))
        #expect(huge.utf8.count > InputWire.lineLimit)
        session.send(huge)
        #expect(refused == [huge.utf8.count])
        #expect(session.unsentInputBytes == 0)

        let small = Self.moveLine(5, 6)
        session.send(small)
        try (session.child?.standardInput as? Pipe)?.fileHandleForWriting.close()
        let expected = Data(small.utf8)
        let written = try #require(waitForFile(out, size: expected.count))
        #expect(written == expected, "上限を越えた行が流れた、または次の行が届かなかった")
    }

    /// **置いていかない。** 入れ替わりの合図が来る前に終わることがある。
    @Test("終わるときは、控えている子も置いていかない")
    func stoppingAlsoBringsDownTheOutgoingChild() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)

        await session.start()
        ready.waitForLast()
        let leaving = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        let arriving = try #require(session.child)
        #expect(session.outgoing === leaving)

        await session.stop()
        waitUntilGone(leaving)
        waitUntilGone(arriving)
        #expect(!leaving.isRunning, "控えていた子を置いていった")
        #expect(!arriving.isRunning)
        #expect(session.outgoing == nil)
    }

    // MARK: - 新しい絵が出るまで (#930)

    /// ウィンドウを出せた見張りを、替え玉の外側で組む。**最初の世代は乗り換わった後まで進めてある。**
    ///
    /// 最初の合図は絵を指さないので測らない — その先の、測れる差し替えから始めたい検査のため。
    @MainActor
    private func promotedOnce(_ recorder: Recorder) async throws -> WatchSession {
        recorder.launchesChild = true
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        session.overlapsGenerations = true
        await session.start()
        await session.generationPromoted()
        return session
    }

    /// 区画に書かれた記録の所要時間。**書かれていなければ `nil`。**
    private func writtenTimings(of session: WatchSession) throws -> [String: Any]? {
        let url = BuildReport.statusURL(under: session.facetBase)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return (object as? [String: Any])?["timings"] as? [String: Any]
    }

    /// **作者の実感は「保存してから新しい絵が出るまで」である。** `relaunchMs` は子を
    /// 起こし終えた時点で止まるので、ウィンドウが新しい絵を出すまでは誰も測っていなかった
    /// ([#930](https://github.com/mokume-metal/mokume/issues/930))。
    @Test("ウィンドウを出せた見張りは、乗り換えの合図で新しい絵が出るまでを記録へ足す")
    @MainActor
    func recordsTheTimeUntilTheNewPictureShows() async throws {
        let recorder = Recorder()
        let session = try await promotedOnce(recorder)

        recorder.stamp = "bbb"
        let started = recorder.clock + 0.5  // 作り直しが時計を 0.5 秒進めてから差し替えに入る
        let launched = try #require(await session.tick())
        // **起こし終えた時点の記録にはまだ無い** — 分かるのは合図が来てからである
        #expect(launched.timings.firstFrameMs == nil)
        #expect(try writtenTimings(of: session)?["firstFrameMs"] == nil)

        recorder.clock += 0.2
        await session.generationPromoted()

        let report = try #require(session.lastReport)
        let firstFrame = try #require(report.timings.firstFrameMs, "合図が来ても足されていない")
        #expect(abs(firstFrame - (recorder.clock - started) * 1000) < 1e-6)
        // **同じ時刻から数えるので、起こすまでを丸ごと含む**
        #expect(firstFrame >= (try #require(report.timings.relaunchMs)))
        // **後から読んでも入っている。** 足しただけで書き直さなければ、MCP サーバは古い記録を読む
        let written = try #require(try writtenTimings(of: session))
        #expect(written["firstFrameMs"] as? Double == firstFrame)
        #expect(written["relaunchMs"] as? Double == report.timings.relaunchMs)
    }

    /// **合図はウィンドウごとに来る** (作品のウィンドウとプレビュー)。2 度目で数え直すと、遅いほうのウィンドウの
    /// 時刻になる。
    @Test("2 つ目のウィンドウからの合図では、数え直さない")
    @MainActor
    func theSecondWindowsSignalDoesNotRecountIt() async throws {
        let recorder = Recorder()
        let session = try await promotedOnce(recorder)
        recorder.stamp = "bbb"
        await session.tick()
        recorder.clock += 0.2
        await session.generationPromoted()
        let first = try #require(session.lastReport?.timings.firstFrameMs)

        recorder.clock += 0.05
        await session.generationPromoted()
        #expect(session.lastReport?.timings.firstFrameMs == first)
        #expect(try writtenTimings(of: session)?["firstFrameMs"] as? Double == first)
    }

    /// **合図が来ない実行で、項目を作らない。** 既存の 3 本は従来どおり書く。
    @Test("ウィンドウを出せない見張りでは省き、既存の 3 本はそのまま書く")
    @MainActor
    func aSessionWithoutAWindowLeavesItOut() async throws {
        let recorder = Recorder()
        recorder.launchesChild = true
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        await session.start()
        await session.generationPromoted()

        recorder.stamp = "bbb"
        await session.tick()
        recorder.clock += 0.2
        // ウィンドウの無い実行に合図は来ないが、来ても測らない
        await session.generationPromoted()

        let report = try #require(session.lastReport)
        #expect(report.timings.firstFrameMs == nil)
        #expect(report.timings.detectMs != nil)
        #expect(report.timings.buildMs > 0)
        #expect(report.timings.relaunchMs != nil)
        let written = try #require(try writtenTimings(of: session))
        #expect(Set(written.keys) == ["detectMs", "buildMs", "relaunchMs"])
    }

    /// **出している世代が無い台は、1 枚目を待たずに乗り換える。** 最初の合図は「目録が
    /// 読めた」でしかないので、そこで測ると絵が出る前の数字になる。
    @Test("まだ合図を受けていない間に起こした世代は測らない")
    @MainActor
    func theGenerationBeforeAnySignalIsNotMeasured() async throws {
        let recorder = Recorder()
        recorder.launchesChild = true
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(), hooks: recorder.hooks())
        session.overlapsGenerations = true

        await session.start()
        recorder.clock += 0.2
        await session.generationPromoted()
        #expect(session.lastReport?.timings.firstFrameMs == nil)
        #expect(try writtenTimings(of: session)?["firstFrameMs"] == nil)
    }

    /// **起こした後に別の記録で上書きされたら、待っていた数字の行き先は無い。** 足すと、
    /// 作り直しの失敗の記録に、前の世代の絵の時刻が載る。
    @Test("起こした後に作り直しが失敗したら、その記録には足さない")
    @MainActor
    func aLaterFailedRebuildIsNotGivenTheTime() async throws {
        let recorder = Recorder()
        let session = try await promotedOnce(recorder)
        recorder.stamp = "bbb"
        await session.tick()

        recorder.stamp = "ccc"
        recorder.buildStatus = 1
        let failed = try #require(await session.tick())
        #expect(!failed.ok)
        await session.generationPromoted()
        #expect(session.lastReport?.timings.firstFrameMs == nil)
        #expect(try writtenTimings(of: session)?["firstFrameMs"] == nil)
    }

    /// **前の世代が生きたまま乗り換わっていなければ、次の合図がどちらのものか分からない。**
    /// 目録は世代の印を持たないので、測ると前の世代の絵の時刻を新しい世代の数字として書く。
    @Test("前の世代が乗り換わらずに生きているうちに差し替えた回は測らない")
    @MainActor
    func aSwapBeforeThePreviousGenerationShowedIsNotMeasured() async throws {
        let ready = Ready()
        let session = try overlapping(ready: ready)
        defer { session.stopBlocking() }

        await session.start()
        ready.waitForLast()
        await session.generationPromoted()
        // 2 世代目を起こし、**乗り換わらないうちに** 3 世代目へ差し替える
        await session.tick()
        ready.waitForLast()
        let unshown = try #require(session.child)
        await session.tick()
        ready.waitForLast()
        #expect(unshown.isRunning, "前の世代が生きている形を作れていない")

        await session.generationPromoted()
        #expect(session.lastReport?.timings.firstFrameMs == nil, "どちらの世代の合図か分からないのに測った")
    }

    /// 世代を重ねる見張りを組む。**実際に子を起こす** — 重なりは生きた子でしか見られない。
    @MainActor
    private func overlapping(ready: Ready) throws -> WatchSession {
        let session = WatchSession(
            directory: try makeDirectory(), context: testContext(),
            hooks: hooks(running: "echo ready; read line", ready: ready), stopTimeout: 0.5)
        session.overlapsGenerations = true
        return session
    }

}

@Suite("ソースの世代")
struct SourceStampTests {
    private func makeSketch() throws -> URL {
        let url = TestScratch.path("mokume-stamp", isDirectory: true)
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("Sources/app"), withIntermediateDirectories: true)
        try "// package".write(
            to: url.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "let a = 1".write(
            to: url.appendingPathComponent("Sources/app/main.swift"), atomically: true,
            encoding: .utf8)
        return url
    }

    @Test("中身が変われば変わり、変わらなければ変わらない")
    func followsTheContents() throws {
        let sketch = try makeSketch()
        let first = SourceStamp.current(for: sketch)
        #expect(first != nil)
        #expect(SourceStamp.current(for: sketch) == first)

        try "let a = 2".write(
            to: sketch.appendingPathComponent("Sources/app/main.swift"), atomically: true,
            encoding: .utf8)
        let second = SourceStamp.current(for: sketch)
        #expect(second != first)

        // **元に戻したら元の世代に戻る。** 時刻や連番で振ると、戻したのに別の世代を
        // 名乗り、読み手は反映されていない変更を反映済みと読む
        try "let a = 1".write(
            to: sketch.appendingPathComponent("Sources/app/main.swift"), atomically: true,
            encoding: .utf8)
        #expect(SourceStamp.current(for: sketch) == first)
    }

    @Test("名前が変わっても変わる")
    func followsTheNamesToo() throws {
        let sketch = try makeSketch()
        let first = SourceStamp.current(for: sketch)
        try FileManager.default.moveItem(
            at: sketch.appendingPathComponent("Sources/app/main.swift"),
            to: sketch.appendingPathComponent("Sources/app/other.swift"))
        #expect(SourceStamp.current(for: sketch) != first)
    }

    @Test("見張るのはソースだけ")
    func watchesOnlySources() throws {
        let sketch = try makeSketch()
        let first = SourceStamp.current(for: sketch)
        try "書き置き".write(
            to: sketch.appendingPathComponent("Sources/app/notes.txt"), atomically: true,
            encoding: .utf8)
        #expect(SourceStamp.current(for: sketch) == first)
    }

    /// **断片を保存しても作り直さない。**
    ///
    /// 断片は走らせたまま差し替わるので、作り直して起動し直すと差し替わる様子そのものが
    /// 見られなくなる — 保存のたびにウィンドウが開き直り、絵は最初から始まる。
    ///
    /// **資材の置き場 (`assets/`) の下でも同じ** — 置き場の資材は数えるようになったが
    /// (#2312)、断片は例外のまま。
    @Test(
        "断片を保存しても、作り直しは起きない",
        arguments: ["Sources/app/paint.metal", "Sources/app/assets/paint.metal"])
    func savingAFragmentDoesNotTriggerARebuild(fragment: String) throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        let first = SourceStamp.current(for: sketch)
        try write(
            "float4 paint(Fragment in, Values values) { return in.color; }", to: fragment,
            in: sketch)
        #expect(SourceStamp.current(for: sketch) == first)
    }

    // MARK: - 資材の置き場 (#2312)

    /// スケッチの中へ書く (置き場が無ければ作る)。
    private func write(_ text: String, to relative: String, in sketch: URL) throws {
        let url = sketch.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// **資材もビルドに入る** — `resources: [.copy("assets")]` で束へ写され、走っている
    /// スケッチはその写しを読む。数えないと、資材だけを変えた保存では作り直さず、古い写しを
    /// 読み続ける ([#2312](https://github.com/mokume-metal/mokume/issues/2312))。世代は中身から
    /// 導くので、元に戻せば元の世代に戻る。
    @Test("資材を書き換えれば世代が変わり、元に戻せば元の世代に戻る")
    func followsTheAssets() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        let first = SourceStamp.current(for: sketch)

        try write("two", to: "Sources/app/assets/v.txt", in: sketch)
        #expect(SourceStamp.current(for: sketch) != first, "資材を書き換えても世代が変わらない")

        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        #expect(SourceStamp.current(for: sketch) == first, "元に戻したのに別の世代を名乗る")
    }

    @Test("資材を足しても消しても、世代が変わる")
    func followsAssetsComingAndGoing() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        let first = SourceStamp.current(for: sketch)

        // 入れ子の置き場に足す (`.copy` は置き場を丸ごと写す)
        try write("dot", to: "Sources/app/assets/images/dot.png", in: sketch)
        let added = SourceStamp.current(for: sketch)
        #expect(added != first, "資材を足しても世代が変わらない")

        try FileManager.default.removeItem(
            at: sketch.appendingPathComponent("Sources/app/assets/images/dot.png"))
        #expect(SourceStamp.current(for: sketch) == first, "足したものを消しても元の世代に戻らない")

        try FileManager.default.removeItem(
            at: sketch.appendingPathComponent("Sources/app/assets/v.txt"))
        #expect(SourceStamp.current(for: sketch) != first, "資材を消しても世代が変わらない")
    }

    /// 境目。数えるのは置き場 (`Sources/<target>/assets/`) の下だけで、隠しファイル
    /// (`.DS_Store` など、ビルドに入れる意図の無いもの) は数えない。
    @Test("置き場の外の書き置きと、置き場の隠しファイルは数えない")
    func onlyVisibleFilesInTheAssetsDirectoryCount() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        let first = SourceStamp.current(for: sketch)

        try write("hidden", to: "Sources/app/assets/.DS_Store", in: sketch)
        try write("書き置き", to: "Sources/app/notes/assets.txt", in: sketch)
        try write("書き置き", to: "assets/v.txt", in: sketch)
        #expect(SourceStamp.current(for: sketch) == first)
    }

    /// 隠しの範囲は `FileManager` の `.skipsHiddenFiles` と同じ — 名前が `.` で始まるものに加えて、
    /// Finder の隠しの印 (`UF_HIDDEN`) の付いたファイルとディレクトリの中も数えない。
    @Test("置き場の、隠しの印の付いたファイルと、隠しディレクトリの中は数えない")
    func hiddenFlagsAndHiddenDirectoriesInTheAssetsDirectoryDoNotCount() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        let first = SourceStamp.current(for: sketch)

        try write("flagged", to: "Sources/app/assets/flagged.txt", in: sketch)
        try write("inside", to: "Sources/app/assets/flagged/inside.txt", in: sketch)
        try write("inside", to: "Sources/app/assets/.git/inside.txt", in: sketch)
        // 2 段目より深い位置でも同じ
        try write("hidden", to: "Sources/app/assets/sub/.DS_Store", in: sketch)
        try write("inside", to: "Sources/app/assets/sub/.cache/inside.txt", in: sketch)
        try write("hidden", to: "Sources/app/assets/sub/deeper/.hidden.txt", in: sketch)
        try write("flagged", to: "Sources/app/assets/sub/deeper/flagged.txt", in: sketch)
        for relative in [
            "Sources/app/assets/flagged.txt", "Sources/app/assets/flagged",
            "Sources/app/assets/sub/deeper/flagged.txt",
        ] {
            #expect(chflags(sketch.appendingPathComponent(relative).path, UInt32(UF_HIDDEN)) == 0)
        }
        let listed = SourceStamp.sources(in: sketch).map(\.lastPathComponent)
        #expect(
            !listed.contains("flagged.txt") && !listed.contains("inside.txt")
                && !listed.contains(".DS_Store") && !listed.contains(".hidden.txt"), "\(listed)")
        #expect(SourceStamp.current(for: sketch) == first)

        // 隠しの間にある見えるファイルは数える
        try write("seen", to: "Sources/app/assets/sub/deeper/seen.txt", in: sketch)
        #expect(SourceStamp.sources(in: sketch).map(\.lastPathComponent).contains("seen.txt"))
    }

    /// 置き場の名前の通常のファイルは置き場ではない — 中を持たないので何も数えない。
    @Test("置き場の名前の通常のファイルは数えず、書き換えても世代は変わらない")
    func aRegularFileNamedLikeThePlaceIsNotCounted() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets", in: sketch)
        let first = SourceStamp.current(for: sketch)
        let listed = SourceStamp.sources(in: sketch).map(\.lastPathComponent)
        #expect(!listed.contains("assets"), "\(listed)")
        try write("two", to: "Sources/app/assets", in: sketch)
        #expect(SourceStamp.current(for: sketch) == first)
    }

    /// 読めないディレクトリの中は数えず、隣のファイルは数え続ける。
    @Test("置き場の中の読めないディレクトリは飛ばし、隣のファイルは数える")
    func anUnreadableDirectoryInThePlaceIsSkipped() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/a.txt", in: sketch)
        try write("inner", to: "Sources/app/assets/locked/inner.txt", in: sketch)
        try write("one", to: "Sources/app/assets/z.txt", in: sketch)
        let locked = sketch.appendingPathComponent("Sources/app/assets/locked").path
        #expect(chmod(locked, 0) == 0)
        // 消す前に権限を戻す (defer は後に書いたものから走る)
        defer { chmod(locked, 0o755) }
        let listed = SourceStamp.sources(in: sketch).map(\.lastPathComponent)
        #expect(
            listed.contains("a.txt") && listed.contains("z.txt") && !listed.contains("inner.txt"),
            "\(listed)")
    }

    /// 世代に混ぜるパスは、名前の Unicode の形 (合成形・分解形) を保存されたまま保つ。
    /// 形が変わると、中身が同じでも別の世代を名乗る。
    @Test("置き場のファイルのパスは、合成形で保存された名前を合成形のまま挙げる")
    func assetPathsKeepTheStoredUnicodeForm() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        let composed = "\u{304C}.txt"  // が (合成形)
        // `URL` を通すと分解形で作られるので、`open(2)` でバイト列のまま作る
        let path = sketch.path + "/Sources/app/assets/" + composed
        let descriptor = open(path, O_CREAT | O_WRONLY, 0o644)
        #expect(descriptor >= 0)
        close(descriptor)
        let names = SourceStamp.sources(in: sketch).map { Array($0.path.utf8) }
        let wanted = Array(("/" + composed).utf8)
        #expect(names.contains { $0.suffix(wanted.count).elementsEqual(wanted) }, "\(names)")
    }

    /// **包みの中も数える** — `.copy` は置き場を丸ごと写すので、包みの形をしたディレクトリの中身も
    /// ビルドに入る (置き場の外の `.swift` の列挙は包みに降りないのと逆)。
    @Test("置き場の中の包みの中のファイルは数える")
    func filesInsideAPackageInTheAssetsDirectoryCount() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/Model.bundle/mesh.bin", in: sketch)
        let first = SourceStamp.current(for: sketch)
        #expect(
            SourceStamp.sources(in: sketch).map(\.lastPathComponent).contains("mesh.bin"))
        try write("two", to: "Sources/app/assets/Model.bundle/mesh.bin", in: sketch)
        #expect(SourceStamp.current(for: sketch) != first, "包みの中の書き換えを取りこぼした")
    }

    /// 数えるのは通常のファイルだけ。名前付きパイプのような特殊なファイルは、開くと書き手を
    /// 待って止まるので、挙げない (読まずに確かめるため、列挙だけを見る)。
    @Test("置き場の名前付きパイプは挙げない")
    func specialFilesInTheAssetsDirectoryAreNotListed() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        #expect(mkfifo(sketch.appendingPathComponent("Sources/app/assets/pipe").path, 0o600) == 0)
        let listed = SourceStamp.sources(in: sketch).map(\.lastPathComponent)
        #expect(listed.contains("v.txt") && !listed.contains("pipe"), "\(listed)")
    }

    /// 更新時刻を 1 時間前へ戻す。**保存してから時間の経ったファイル**の形にする — 読んだ時刻に
    /// 近い更新時刻の控えは信じない (``SourceStamp/Reader/racyWindow``) ので、書いた直後の
    /// ファイルは毎回読み直される。
    private func settle(_ relatives: [String], in sketch: URL) throws {
        for relative in relatives {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -3600)],
                ofItemAtPath: sketch.appendingPathComponent(relative).path)
        }
    }

    /// **巡回は 0.25 秒ごとに来るので、資材を毎回は読まない** (#2312 の完了条件 3)。資材には
    /// 動画やモデルのような大きなファイルが入りうる。読み直すのは属性 (大きさ・更新時刻・
    /// ファイル番号) が前回から変わったファイルだけで、世代は中身から導いたまま。
    @Test("属性の変わらないファイルは読み直さず、変わった 1 つだけを読み直す")
    func unchangedFilesAreNotReadAgain() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        try write(String(repeating: "x", count: 1 << 20), to: "Sources/app/assets/big.bin", in: sketch)
        try settle(
            ["Package.swift", "Sources/app/main.swift", "Sources/app/assets/v.txt",
             "Sources/app/assets/big.bin"], in: sketch)

        // **読み手は main actor の外で呼ばれうる** (#2518) ので、数える先も錠で守る
        let log = ReadLog()
        let reader = SourceStamp.Reader(summarize: { url in
            log.names.withLock { $0.append(url.lastPathComponent) }
            return SourceStamp.Reader.digest(of: url)
        })
        var reads: [String] { log.names.withLock { $0 } }

        let first = reader.current(for: sketch)
        #expect(
            Set(reads) == ["Package.swift", "main.swift", "v.txt", "big.bin"],
            "初回に読むべきものを読んでいない: \(reads)")

        log.names.withLock { $0.removeAll() }
        #expect(reader.current(for: sketch) == first)
        #expect(reads.isEmpty, "属性の変わらないファイルを読み直した: \(reads)")

        // 同じ大きさで書き換える。読み直すのはその 1 つだけ
        try write("two", to: "Sources/app/assets/v.txt", in: sketch)
        log.names.withLock { $0.removeAll() }
        let second = reader.current(for: sketch)
        #expect(reads == ["v.txt"], "書き換えた 1 つ以外も読み直した: \(reads)")
        #expect(second != first)

        // 控えを持たない 1 回きりの読みと、同じ世代を名乗る (控えは読む量だけを変える)
        #expect(second == SourceStamp.current(for: sketch))

        // 元に戻せば、控えのある読み手でも元の世代に戻る
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        #expect(reader.current(for: sketch) == first)
    }

    /// **属性が揃ったままの書き換えも拾う** (反証の指摘)。更新時刻の刻みが粗いボリューム
    /// (HFS+ は 1 秒・FAT は 2 秒) では、読んだのと同じ刻みの中で、同じ大きさのまま
    /// ファイル番号を保つ書き方で上書きされると、属性が前回と揃う。控えが無かった頃は毎回
    /// 中身を読んでいたので拾えていた。ここでは、更新時刻を書き換えの前と同じ値へ戻して
    /// その状況を作る。
    @Test("読んだ時刻に近い更新時刻の控えは信じず、属性の揃った書き換えも拾う")
    func aFreshFileIsReadAgainEvenWithTheSameAttributes() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("10", to: "Sources/app/assets/v.txt", in: sketch)
        try settle(["Package.swift", "Sources/app/main.swift"], in: sketch)
        let v = sketch.appendingPathComponent("Sources/app/assets/v.txt")
        // 読んだのと同じ刻みに落ちる更新時刻
        let tick = Date()
        try FileManager.default.setAttributes([.modificationDate: tick], ofItemAtPath: v.path)

        let reader = SourceStamp.Reader()
        let first = reader.current(for: sketch)

        // 同じ大きさで、ファイル番号を保ったまま上書きし、更新時刻も同じ刻みへ戻す
        let handle = try FileHandle(forWritingTo: v)
        try handle.write(contentsOf: Data("20".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: tick], ofItemAtPath: v.path)

        let second = reader.current(for: sketch)
        #expect(second != first, "属性の揃った書き換えを、控えのせいで取りこぼした")
        #expect(second == SourceStamp.current(for: sketch))
    }

    /// **リンクの先を書き換えた保存も拾う** ([#3983](https://github.com/mokume-metal/mokume/issues/3983))。
    /// `Sources` の中の `.swift` がスケッチの外のファイルへのシンボリックリンクのとき、中身は
    /// リンクの先から読む。読み直すかを決める属性もリンクの先から取らないと、リンク自体の
    /// 属性は変わらないので、持ち回る読み手だけが古い世代を名乗り続ける。
    @Test("リンクの先を書き換えれば、持ち回る読み手も世代を変え、変わらなければ読み直さない")
    func followsTheTargetOfALinkedSource() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        let outside = TestScratch.path("mokume-stamp-outside", pathExtension: "swift")
        defer { try? FileManager.default.removeItem(at: outside) }
        try "let sampleRed: Double = 242".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: sketch.appendingPathComponent("Sources/app/Palette.swift"),
            withDestinationURL: outside)
        // 先もリンク自体も、保存してから時間の経った形にする。リンク自体の更新時刻は
        // `setAttributes` では動かせない (先へ辿る) ので `lutimes` で戻す — 戻さないと、
        // 作ったばかりのリンクは読むたびに読み直され、取りこぼしが隠れる
        try settle(["Package.swift", "Sources/app/main.swift"], in: sketch)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: outside.path)
        let old = timeval(tv_sec: Int(Date().timeIntervalSince1970) - 3600, tv_usec: 0)
        #expect(lutimes(sketch.appendingPathComponent("Sources/app/Palette.swift").path, [old, old]) == 0)

        let log = ReadLog()
        let reader = SourceStamp.Reader(summarize: { url in
            log.names.withLock { $0.append(url.lastPathComponent) }
            return SourceStamp.Reader.digest(of: url)
        })
        var reads: [String] { log.names.withLock { $0 } }

        let first = reader.current(for: sketch)
        #expect(reads.contains("Palette.swift"), "リンクのソースを読んでいない: \(reads)")
        #expect(first == SourceStamp.current(for: sketch))

        // 変わらない巡回では、リンクのソースも読み直さない
        log.names.withLock { $0.removeAll() }
        #expect(reader.current(for: sketch) == first)
        #expect(reads.isEmpty, "属性の変わらないファイルを読み直した: \(reads)")

        // リンク自体は作り直さず、先だけを同じ大きさで書き換える
        try "let sampleRed: Double = 150".write(to: outside, atomically: true, encoding: .utf8)
        let second = reader.current(for: sketch)
        #expect(second != first, "リンクの先の書き換えを、持ち回る読み手が取りこぼした")
        #expect(second == SourceStamp.current(for: sketch), "持ち回る読み手と新しい読み手の世代が食い違う")
    }

    /// 外のファイルを書き、更新時刻を 1 時間前へ戻す。
    private func outsideFile(_ text: String, pathExtension: String = "swift") throws -> URL {
        let url = TestScratch.path("mokume-stamp-outside", pathExtension: pathExtension)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: url.path)
        return url
    }

    /// `at` に `destination` を指すリンクを作り、リンク自体の更新時刻も 1 時間前へ戻す
    /// (`setAttributes` は先へ辿るので `lutimes`)。
    private func link(_ at: URL, to destination: URL) throws {
        try FileManager.default.createSymbolicLink(at: at, withDestinationURL: destination)
        let old = timeval(tv_sec: Int(Date().timeIntervalSince1970) - 3600, tv_usec: 0)
        #expect(lutimes(at.path, [old, old]) == 0)
    }

    /// **多段のリンクの、途中のリンクを付け替えても拾う** (#3983 の反証)。`Palette.swift` →
    /// 中継 → 先、の中継だけを、同じ大きさ・古い更新時刻の別のファイルへ向け直す。入口のリンクも
    /// 置き場の中のファイルも何も変わらないので、属性を入口から取ると取りこぼす。
    @Test("多段のリンクの途中を、同じ大きさ・古い時刻の別のファイルへ向け直しても世代が変わる")
    func followsARetargetedIntermediateLink() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try settle(["Package.swift", "Sources/app/main.swift"], in: sketch)
        let first = try outsideFile("let sampleRed: Double = 242")
        let second = try outsideFile("let sampleRed: Double = 150")
        let middle = TestScratch.path("mokume-stamp-middle", pathExtension: "swift")
        defer {
            for url in [first, second, middle] { try? FileManager.default.removeItem(at: url) }
        }
        try link(middle, to: first)
        try link(sketch.appendingPathComponent("Sources/app/Palette.swift"), to: middle)

        let reader = SourceStamp.Reader()
        let before = reader.current(for: sketch)
        #expect(before == SourceStamp.current(for: sketch))
        #expect(reader.current(for: sketch) == before, "変わらない巡回で世代が動いた")

        try FileManager.default.removeItem(at: middle)
        try link(middle, to: second)
        let after = reader.current(for: sketch)
        #expect(after != before, "途中のリンクの付け替えを、持ち回る読み手が取りこぼした")
        #expect(after == SourceStamp.current(for: sketch))
    }

    /// **切れたリンクは数えない** — 中身が読めないので、置いていないのと同じ世代を名乗り、
    /// 落ちない。先が現れれば数える。
    @Test("切れたリンクは落ちずに数えず、先が現れれば数える")
    func aBrokenLinkIsNotCounted() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        let without = SourceStamp.current(for: sketch)
        let missing = TestScratch.path("mokume-stamp-missing", pathExtension: "swift")
        defer { try? FileManager.default.removeItem(at: missing) }
        try link(sketch.appendingPathComponent("Sources/app/Palette.swift"), to: missing)

        let reader = SourceStamp.Reader()
        #expect(reader.current(for: sketch) == without, "切れたリンクを数えた")

        try "let sampleRed: Double = 242".write(to: missing, atomically: true, encoding: .utf8)
        let appeared = reader.current(for: sketch)
        #expect(appeared != without, "先が現れても数えない")
        #expect(appeared == SourceStamp.current(for: sketch))
    }

    /// 境目。リンクの先を辿るのは数えると決めたもの (`Sources` の `.swift`) だけで、**置き場の
    /// 中のシンボリックリンクは数えないまま** ([#2519](https://github.com/mokume-metal/mokume/issues/2519)
    /// の確定条件。範囲の外と help と docc に書いてある)。
    @Test("置き場の中のシンボリックリンクは、先を書き換えても数えない")
    func linksInTheAssetsDirectoryStayUncounted() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        let outside = TestScratch.path("mokume-stamp-outside", pathExtension: "txt")
        defer { try? FileManager.default.removeItem(at: outside) }
        try "10".write(to: outside, atomically: true, encoding: .utf8)
        let first = SourceStamp.current(for: sketch)

        try FileManager.default.createSymbolicLink(
            at: sketch.appendingPathComponent("Sources/app/assets/linked.txt"),
            withDestinationURL: outside)
        #expect(SourceStamp.current(for: sketch) == first, "置き場のリンクを数えた")
        try "20".write(to: outside, atomically: true, encoding: .utf8)
        #expect(SourceStamp.current(for: sketch) == first, "置き場のリンクの先を数えた")
    }

    // MARK: - ディレクトリへのリンク (#3993)

    /// 外のディレクトリを作り、`files` を書いて、中身も自身も更新時刻を 1 時間前へ戻す。
    private func outsideDirectory(_ files: [String: String]) throws -> URL {
        let directory = try TestScratch.directory("mokume-stamp-outside-dir")
        let old = Date(timeIntervalSinceNow: -3600)
        for (name, text) in files {
            let url = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        return directory
    }

    /// **SwiftPM が組むものは見張る** (#3993)。`Sources/<target>/` の下に置いたディレクトリへの
    /// リンクの中の `.swift` を、SwiftPM は組む。数えないと、保存しても作り直さない。
    @Test("ディレクトリへのリンクの中の .swift を書き換えれば、持ち回る読み手も世代を変え、変わらなければ読み直さない")
    func followsALinkedSourceDirectory() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        let outside = try outsideDirectory(["Greeting.swift": #"let greeting = "from linked dir""#])
        defer { try? FileManager.default.removeItem(at: outside) }
        try settle(["Package.swift", "Sources/app/main.swift"], in: sketch)
        try link(sketch.appendingPathComponent("Sources/app/Lib"), to: outside)

        let log = ReadLog()
        let reader = SourceStamp.Reader(summarize: { url in
            log.names.withLock { $0.append(url.lastPathComponent) }
            return SourceStamp.Reader.digest(of: url)
        })
        var reads: [String] { log.names.withLock { $0 } }

        let first = reader.current(for: sketch)
        #expect(reads.contains("Greeting.swift"), "リンクしたディレクトリの中を読んでいない: \(reads)")
        #expect(first == SourceStamp.current(for: sketch))

        log.names.withLock { $0.removeAll() }
        #expect(reader.current(for: sketch) == first)
        #expect(reads.isEmpty, "属性の変わらないファイルを読み直した: \(reads)")

        // 同じ大きさで、中身だけを書き換える
        try #"let greeting = "from linked DIR""#.write(
            to: outside.appendingPathComponent("Greeting.swift"), atomically: true, encoding: .utf8)
        let second = reader.current(for: sketch)
        #expect(second != first, "リンクしたディレクトリの中の書き換えを取りこぼした")
        #expect(second == SourceStamp.current(for: sketch), "持ち回る読み手と新しい読み手の世代が食い違う")
    }

    /// **ディレクトリへのリンクの付け替えも拾う** (#3994 の反証と同じ穴)。同じ名前・同じ大きさ・
    /// 古い同じ時刻のファイルを持つ別のディレクトリへ向け直す。数える名前 (`Sources/app/Lib/…`) は
    /// 変わらないので、属性を読む先から取らないと取りこぼす。
    @Test("ディレクトリへのリンクを、同じ名前・大きさ・時刻のファイルを持つ別のディレクトリへ向け直しても世代が変わる")
    func followsARetargetedDirectoryLink() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try settle(["Package.swift", "Sources/app/main.swift"], in: sketch)
        let one = try outsideDirectory(["Greeting.swift": "let greeting = 1"])
        let two = try outsideDirectory(["Greeting.swift": "let greeting = 2"])
        defer { for url in [one, two] { try? FileManager.default.removeItem(at: url) } }
        let time = Date(timeIntervalSinceNow: -7200)
        for directory in [one, two] {
            try FileManager.default.setAttributes(
                [.modificationDate: time],
                ofItemAtPath: directory.appendingPathComponent("Greeting.swift").path)
        }
        let lib = sketch.appendingPathComponent("Sources/app/Lib")
        try link(lib, to: one)

        let reader = SourceStamp.Reader()
        let before = reader.current(for: sketch)
        #expect(reader.current(for: sketch) == before, "変わらない巡回で世代が動いた")

        try FileManager.default.removeItem(at: lib)
        try link(lib, to: two)
        let after = reader.current(for: sketch)
        #expect(after != before, "ディレクトリへのリンクの付け替えを取りこぼした")
        #expect(after == SourceStamp.current(for: sketch))
    }

    /// `Sources` の下の `.swift` を別のスレッドで列挙し、**待つ側が期限を持つ**。期限を越えたら
    /// 列挙に止まれと伝え、止まるのを同じ長さだけ待ってから `nil` を返す (止まらなければ記録する)。
    /// 合否は挙がったファイルで決め、期限は止まらない形を赤にするためだけに使う。
    private func swiftSourcesWithin(_ seconds: Double, in sketch: URL) -> [URL]? {
        let result = Mutex<[URL]?>(nil)
        let stop = Mutex(false)
        let done = DispatchSemaphore(value: 0)
        let sources = sketch.appendingPathComponent("Sources")
        Thread.detachNewThread {
            let found = SourceTree.files(
                under: sources, extensions: ["swift"], descendingIntoPackages: false,
                shouldContinue: { !stop.withLock { $0 } })
            result.withLock { $0 = found }
            done.signal()
        }
        if done.wait(timeout: .now() + seconds) == .success { return result.withLock { $0 } }
        stop.withLock { $0 = true }
        if done.wait(timeout: .now() + seconds) != .success {
            Issue.record("止まれと伝えても列挙が止まらない")
        } else if let partial = result.withLock({ $0 }) {
            Issue.record("止めた列挙が、途中までの一覧を歩き切った一覧として返した: \(partial.count) 件")
        }
        return nil
    }

    /// **止めた列挙は `nil` を返す** — 途中までの一覧を、歩き切った一覧と取り違えさせない。
    @Test("止めた列挙は、途中までの一覧ではなく nil を返す")
    func aStoppedWalkReturnsNil() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        let sources = sketch.appendingPathComponent("Sources")
        #expect(
            SourceTree.files(
                under: sources, extensions: ["swift"], descendingIntoPackages: false,
                shouldContinue: { false }) == nil)
        #expect(
            SourceTree.files(
                under: sources, extensions: ["swift"], descendingIntoPackages: false,
                shouldContinue: { true })?.map(\.lastPathComponent) == ["main.swift"])
    }

    /// `urls` の、`root` からの相対パス。
    private func relative(_ urls: [URL], to root: URL) -> [String] {
        urls.map { String($0.path.dropFirst(root.path.count + 1)) }
    }

    /// **循環するリンクでも列挙は止まり、同じファイルを 2 度数えない** (#3993)。自分の祖先を指す
    /// リンクと、互いを指す 2 本のリンクを置く。ディレクトリは実体ごとに 1 度だけ歩くので、挙がる
    /// `.swift` は実体の数と同じで、実体の側の名前で挙がる。**同じ外のディレクトリを指す 2 本の
    /// リンクは、名前の順で先のリンク (`Lib1`) の名前で挙がる。**
    @Test("祖先や互いを指すリンクがあっても列挙は返り、同じファイルを 2 度数えず、同じ先への 2 本のリンクは名前の順で先のリンクの名前で挙がる")
    func cyclicLinksEndAndCountEachFileOnce() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("let b = 1", to: "Sources/app/B/b.swift", in: sketch)
        try write("let c = 1", to: "Sources/app/C/c.swift", in: sketch)
        let app = sketch.appendingPathComponent("Sources/app")
        // 祖先を指すリンク
        try link(app.appendingPathComponent("B/up"), to: app)
        try link(app.appendingPathComponent("B/root"), to: sketch.appendingPathComponent("Sources"))
        // 互いを指すリンク
        try link(app.appendingPathComponent("B/toC"), to: app.appendingPathComponent("C"))
        try link(app.appendingPathComponent("C/toB"), to: app.appendingPathComponent("B"))
        // 外の同じディレクトリを 2 本のリンクが指す
        let outside = try outsideDirectory(["Shared.swift": "let shared = 1"])
        defer { try? FileManager.default.removeItem(at: outside) }
        try link(app.appendingPathComponent("Lib1"), to: outside)
        try link(app.appendingPathComponent("Lib2"), to: outside)

        let found = try #require(swiftSourcesWithin(10, in: sketch), "列挙が期限までに返らない")
        let names = relative(found, to: sketch).sorted()
        #expect(
            names == [
                "Sources/app/B/b.swift", "Sources/app/C/c.swift",
                "Sources/app/Lib1/Shared.swift", "Sources/app/main.swift",
            ], "\(names)")
    }

    /// **別々のディレクトリにある 2 本のリンクが同じ先を指すと、リンクを通ったパスの順で先の名前で
    /// 挙がる** — 実体のディレクトリを歩く順 (見つけた順) ではない。`B` は `A` より先に歩かれるので、
    /// 見つけた順なら `B/l` になる。
    @Test("別々のディレクトリの 2 本のリンクが同じ先を指すと、パスの順で先のリンクの名前で挙がる")
    func linksInDifferentDirectoriesFollowThePathOrder() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        let outside = try outsideDirectory(["Shared.swift": "let shared = 1"])
        defer { try? FileManager.default.removeItem(at: outside) }
        let app = sketch.appendingPathComponent("Sources/app")
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("A"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("B"), withIntermediateDirectories: true)
        try link(app.appendingPathComponent("B/l"), to: outside)
        try link(app.appendingPathComponent("A/m"), to: outside)
        let names = relative(
            SourceTree.files(
                under: sketch.appendingPathComponent("Sources"), extensions: ["swift"],
                descendingIntoPackages: false),
            to: sketch
        ).sorted()
        #expect(names == ["Sources/app/A/m/Shared.swift", "Sources/app/main.swift"], "\(names)")
    }

    /// **`Sources/<名前>` そのものがリンクでも、その先の `assets` は置き場** — 中の `.swift` は資材として
    /// 1 度だけ数え、置き場の中のディレクトリへのリンクは辿らない。
    @Test("Sources/<名前> がリンクでも、その先の assets は置き場として扱う")
    func theAssetsOfALinkedTargetAreThePlace() throws {
        let root = try TestScratch.directory("mokume-tree")
        defer { try? FileManager.default.removeItem(at: root) }
        try "// p".write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let target = try outsideDirectory([
            "main.swift": "print(1)", "assets/Inside.swift": "let a = 1",
        ])
        let other = try outsideDirectory(["Greeting.swift": "let greeting = 1"])
        defer { for url in [target, other] { try? FileManager.default.removeItem(at: url) } }
        try link(target.appendingPathComponent("assets/linked"), to: other)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try link(root.appendingPathComponent("Sources/app"), to: target)

        let listed = SourceStamp.sources(in: root).map(\.lastPathComponent)
        #expect(listed.filter { $0 == "Inside.swift" }.count == 1, "\(listed)")
        #expect(!listed.contains("Greeting.swift"), "\(listed)")
        #expect(listed.contains("main.swift"), "\(listed)")
    }

    /// **他所から置き場そのものを指すリンクは、`.swift` の列挙では辿らない** — 中のファイルは資材の
    /// 数え方が置き場の名前で 1 度だけ数える (見張りの世代には出る)。
    @Test("別の target の置き場を指すリンクは辿らず、置き場の中のファイルは資材として 1 度だけ数える")
    func aLinkToAnotherPlaceIsNotWalked() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("let x = 1", to: "Sources/other/assets/X.swift", in: sketch)
        try link(
            sketch.appendingPathComponent("Sources/app/Lib"),
            to: sketch.appendingPathComponent("Sources/other/assets"))

        let tree = relative(
            SourceTree.files(
                under: sketch.appendingPathComponent("Sources"), extensions: ["swift"],
                descendingIntoPackages: false),
            to: sketch)
        #expect(!tree.contains { $0.hasSuffix("X.swift") }, "\(tree)")
        let listed = SourceStamp.sources(in: sketch).map(\.path)
        #expect(listed.filter { $0.hasSuffix("/X.swift") }.count == 1, "\(listed)")
        #expect(listed.contains { $0.hasSuffix("Sources/other/assets/X.swift") }, "\(listed)")
    }

    /// **置き場そのものがリンクなら、中は数えない** (前から同じ。#2519 の「置き場のシンボリック
    /// リンクは範囲の外」)。資材の数え方は置き場のリンクの中へ降りず、`.swift` の列挙も置き場へ
    /// 降りない。
    @Test("置き場そのものがリンクなら、中を書き換えても世代は変わらない")
    func aLinkedPlaceIsNotCounted() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        let outside = try outsideDirectory(["v.txt": "one", "Inside.swift": "let a = 1"])
        defer { try? FileManager.default.removeItem(at: outside) }
        try link(sketch.appendingPathComponent("Sources/app/assets"), to: outside)
        let first = SourceStamp.current(for: sketch)
        try "two".write(to: outside.appendingPathComponent("v.txt"), atomically: true, encoding: .utf8)
        try "let a = 2".write(
            to: outside.appendingPathComponent("Inside.swift"), atomically: true, encoding: .utf8)
        #expect(SourceStamp.current(for: sketch) == first)
    }

    /// 歩き方の形 (#3993)。`SourceTree` を直に叩き、挙がる `.swift` を見る。SwiftPM が組むかは
    /// 形ごとに `swift build` で確かめた (`main.swift` から印の定数を参照して組めるか)。
    enum Shape: String, CaseIterable, Sendable {
        /// `Sources` そのものがリンク。SwiftPM は組む
        case linkedSources
        /// `Sources/<target>` がリンク。SwiftPM は組む
        case linkedTarget
        /// 切れたディレクトリへのリンク。SwiftPM は無視して組む
        case brokenLink
        /// 包み (`Foo.bundle`) へのリンク。SwiftPM は中の `.swift` も組む。見張りは包みの中を
        /// 数えない (#2519) ので、包みへ降りる側だけが挙げる
        case linkedPackage
        /// 隠しの名前 (`.hidden`) のリンク。SwiftPM は組まない
        case hiddenLink
    }

    @Test("リンクの形ごとに、SwiftPM が組むものを挙げる", arguments: Shape.allCases)
    func shapesOfLinks(shape: Shape) throws {
        let root = try TestScratch.directory("mokume-tree")
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = root.appendingPathComponent("Sources")
        let app = sources.appendingPathComponent("app")
        let outside: URL
        switch shape {
        case .linkedSources:
            outside = try outsideDirectory(["app/main.swift": "print(1)"])
            try link(sources, to: outside)
        case .linkedTarget:
            outside = try outsideDirectory(["main.swift": "print(1)"])
            try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
            try link(app, to: outside)
        case .brokenLink:
            outside = try outsideDirectory([:])
            try write("print(1)", to: "Sources/app/main.swift", in: root)
            try link(app.appendingPathComponent("Lib"), to: outside.appendingPathComponent("missing"))
        case .linkedPackage:
            outside = try outsideDirectory(["Foo.bundle/P.swift": "let p = 1"])
            try write("print(1)", to: "Sources/app/main.swift", in: root)
            try link(app.appendingPathComponent("Lib"), to: outside.appendingPathComponent("Foo.bundle"))
        case .hiddenLink:
            outside = try outsideDirectory(["M.swift": "let m = 1"])
            try write("print(1)", to: "Sources/app/main.swift", in: root)
            try link(app.appendingPathComponent(".hidden"), to: outside)
        }
        defer { try? FileManager.default.removeItem(at: outside) }

        for packages in [false, true] {
            let names = relative(
                SourceTree.files(under: sources, extensions: ["swift"], descendingIntoPackages: packages),
                to: root
            ).sorted()
            let expected =
                shape == .linkedPackage && packages
                ? ["Sources/app/Lib/P.swift", "Sources/app/main.swift"] : ["Sources/app/main.swift"]
            #expect(names == expected, "包みへ降りる: \(packages)")
        }
    }

    /// **見張りは包みの中を数えない** (#2519 の範囲。SwiftPM は組むが、範囲の外と書いてある)。
    @Test("包みの中の .swift は、見張りの世代に入らない")
    func packagesAreNotWatched() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        let first = SourceStamp.current(for: sketch)
        try write("let p = 1", to: "Sources/app/Foo.bundle/P.swift", in: sketch)
        #expect(SourceStamp.current(for: sketch) == first)
    }

    /// **置き場の中の `.swift` は 1 度だけ数え、置き場の中の `.swift` へのファイルのリンクは数えない**
    /// (#2519 の「置き場の中のシンボリックリンクは範囲の外」)。置き場の中は資材の数え方だけが数える。
    @Test("置き場の中の .swift は 1 度だけ数え、置き場の中の .swift へのリンクは数えない")
    func swiftInTheAssetsDirectoryCountsOnceAndLinksDoNot() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("let a = 1", to: "Sources/app/assets/Inside.swift", in: sketch)
        let listed = SourceStamp.sources(in: sketch).map(\.lastPathComponent)
        #expect(listed.filter { $0 == "Inside.swift" }.count == 1, "\(listed)")

        let outside = try outsideFile("let linked = 1")
        defer { try? FileManager.default.removeItem(at: outside) }
        let first = SourceStamp.current(for: sketch)
        try link(sketch.appendingPathComponent("Sources/app/assets/Linked.swift"), to: outside)
        #expect(SourceStamp.current(for: sketch) == first, "置き場の中の .swift へのリンクを数えた")
        try "let linked = 2".write(to: outside, atomically: true, encoding: .utf8)
        #expect(SourceStamp.current(for: sketch) == first, "置き場の中の .swift へのリンクの先を数えた")
    }

    /// **置き場は綴りでなくファイルとして見る** — 資材の数え方 (`Sources/<名前>/assets` で引く) と
    /// 揃える。大文字と小文字を区別しないボリュームでは `Assets` が置き場で、中のディレクトリへの
    /// リンクは辿らない。区別するボリュームでは `Assets` はただのディレクトリで、リンクを辿る。
    @Test("Assets と綴った置き場も、資材の数え方と同じく置き場として扱う")
    func aCapitalisedAssetsDirectoryFollowsTheVolume() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("let a = 1", to: "Sources/app/Assets/Inside.swift", in: sketch)
        let outside = try outsideDirectory(["Greeting.swift": "let greeting = 1"])
        defer { try? FileManager.default.removeItem(at: outside) }
        try link(sketch.appendingPathComponent("Sources/app/Assets/linked"), to: outside)
        let isPlace = FileManager.default.fileExists(
            atPath: sketch.appendingPathComponent("Sources/app/assets").path)

        let listed = SourceStamp.sources(in: sketch).map(\.lastPathComponent)
        #expect(listed.filter { $0 == "Inside.swift" }.count == 1, "\(listed)")
        #expect(listed.contains("Greeting.swift") == !isPlace, "置き場か: \(isPlace) → \(listed)")
    }

    /// 境目。**置き場 (`Sources/<target>/assets`) の中のディレクトリへのリンクは辿らない** — #2519 の
    /// 「置き場の中のシンボリックリンクは範囲の外」を、`.swift` の列挙でも保つ。
    @Test("置き場の中のディレクトリへのリンクは、.swift を持っていても数えない")
    func directoryLinksInTheAssetsDirectoryStayUncounted() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        try write("one", to: "Sources/app/assets/v.txt", in: sketch)
        let outside = try outsideDirectory(["Greeting.swift": "let greeting = 1", "v.txt": "x"])
        defer { try? FileManager.default.removeItem(at: outside) }
        let first = SourceStamp.current(for: sketch)
        try link(sketch.appendingPathComponent("Sources/app/assets/linked"), to: outside)
        #expect(SourceStamp.current(for: sketch) == first, "置き場の中のディレクトリへのリンクを数えた")
    }

    /// 要約を取った名前の帳面。
    private nonisolated final class ReadLog: Sendable {
        let names = Mutex<[String]>([])
    }

    /// 大きな資材を丸ごと記憶へ載せないために、要約は少しずつ読む。**少しずつ読んでも、
    /// 中身そのものの要約と同じ**でなければ、世代が中身から導かれていることにならない。
    @Test("要約は少しずつ読んでも、中身を丸ごと要約したものと同じ")
    func theStreamedDigestMatchesTheWholeContents() throws {
        let sketch = try makeSketch()
        defer { try? FileManager.default.removeItem(at: sketch) }
        // 読む単位 (1 MiB) を 2 度越えて、端数が残る大きさ
        let large = Data((0..<((5 << 20) / 2 + 7)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let url = sketch.appendingPathComponent("Sources/app/assets/large.bin")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try large.write(to: url)
        #expect(SourceStamp.Reader.digest(of: url) == Data(SHA256.hash(data: large)))

        let empty = sketch.appendingPathComponent("Sources/app/assets/empty.bin")
        try Data().write(to: empty)
        #expect(SourceStamp.Reader.digest(of: empty) == Data(SHA256.hash(data: Data())))

        #expect(SourceStamp.Reader.digest(of: sketch.appendingPathComponent("missing.bin")) == nil)
    }
}

/// 速さの名乗りを子へ渡す道 (#510)。
@Suite("速さの名乗りを渡す")
struct FrameRateHandoffTests {
    /// **渡したときだけ載る。** 置かないことで、受け取る側は「無ければ黙る」だけで済む。
    @Test("子へ渡す環境に載るのは、渡したものだけ")
    func onlyWhatWasGivenLandsInTheChildEnvironment() {
        let bare = RunCommand.childEnvironment([:], assetBundles: nil)
        #expect(bare[StartupReads.frameRateNotice.key] == nil)
        #expect(bare[StartupReads.sourceStamp.key] == nil)

        let carried = RunCommand.childEnvironment([:], stamp: "abc", reportingRate: "debug", assetBundles: nil)
        #expect(carried[StartupReads.frameRateNotice.key] == "debug")
        #expect(carried[StartupReads.sourceStamp.key] == "abc")
        #expect(RunCommand.childEnvironment(["A": "1"], assetBundles: nil)["A"] == "1", "親の環境は運ぶ")
    }

    /// **ウィンドウの持ち主は、起こした道具にしか決められない** ([#2028](https://github.com/mokume-metal/mokume/issues/2028))。
    /// 渡したときだけ載り、渡さなければ親の環境に在っても落とす — 見張りの子の環境から
    /// 打った `run` や `render` が継ぐと、区画が在るだけで居合わせた実行がウィンドウと管を奪う形に戻る。
    @Test("ウィンドウの持ち主は渡したときだけ載り、親の環境からは継がない")
    func theViewportOwnerLandsOnlyWhenGiven() throws {
        let key = StartupReads.viewportOwner.key
        #expect(RunCommand.childEnvironment([:], assetBundles: nil)[key] == nil)
        #expect(RunCommand.childEnvironment([key: "mokume watch"], assetBundles: nil)[key] == nil, "親の合図を継いだ")
        #expect(
            RunCommand.childEnvironment(
                [key: "mokume watch"], reportingRate: "debug", confirmingCloseFor: "mokume run", assetBundles: nil)[key]
                == nil,
            "run が渡す組み合わせでウィンドウの持ち主が載っている")
        let request = try #require(
            RenderRequest(frameRate: 30, frameCount: 3, destination: "/tmp/out.mov"))
        #expect(
            RunCommand.childEnvironment([key: "mokume watch"], rendering: request, assetBundles: nil)[key] == nil,
            "render が渡す組み合わせでウィンドウの持ち主が載っている")
        #expect(
            RunCommand.childEnvironment([:], viewportOwner: "mokume watch", assetBundles: nil)[key] == "mokume watch")
    }

    /// **本物の起こす口が、ウィンドウの持ち主として名乗りを渡す。** 替え玉の起こす口は環境を
    /// 組まないので、`live` の側で渡し忘れても上の検査は緑のままになる。環境を書き留める
    /// だけの子を起こして見る。
    @Test("本物の起こす口は、ウィンドウの持ち主として自分の名乗りを子へ渡す")
    func theLiveLaunchPassesItselfAsTheViewportOwner() throws {
        let directory = try TestScratch.directory("mokume-owner")
        defer { try? FileManager.default.removeItem(at: directory) }
        let seen = directory.appendingPathComponent("seen")
        let executable = directory.appendingPathComponent("sketch")
        try """
            #!/bin/sh
            printf '%s' "$\(StartupReads.viewportOwner.key)" > '\(seen.path)'
            """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let hooks = WatchSession.Hooks.live(in: directory, invocation: Invocation())
        let child = try hooks.launch(executable, directory, nil, nil)
        child.waitUntilExit()
        #expect(try String(contentsOf: seen, encoding: .utf8) == WatchSession.viewportOwnerName)
        #expect(WatchSession.viewportOwnerName.hasSuffix(" watch"))
    }

    /// 本物の起こす口が、`watch --record` の子へ世代の行き先と世代の印を一緒に渡す (#3999)。印が落ちると、子は
    /// 世代の行き先に置かれた利用者のファイルを消し・上書きする。
    @Test("本物の起こす口は、記録の世代の行き先と世代の印を子へ渡し、記録しない見張りは印を渡さない")
    func theLiveLaunchMarksTheRecordGeneration() throws {
        let directory = try TestScratch.directory("mokume-record-generation")
        defer { try? FileManager.default.removeItem(at: directory) }
        let seen = directory.appendingPathComponent("seen")
        let executable = directory.appendingPathComponent("sketch")
        try """
            #!/bin/sh
            printf '%s|%s' "$\(StartupReads.record.key)" "$\(StartupReads.recordGeneration.key)" > '\(seen.path)'
            """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let resolver = BuildResolver(directory: directory) { _ in
            BuildResolution(
                context: BuildContext(
                    configuration: nil, place: .inPackage(.localDependency), product: "sketch",
                    assets: .notCopied),
                binPath: directory)
        }
        let take = directory.appendingPathComponent("take.json").path

        let recording = WatchSession.Hooks.live(resolver: resolver, running: RunningBuild(), dependencies: .silent, recording: take)
        let child = try recording.launch(executable, directory, nil, nil)
        child.waitUntilExit()
        let expected = ReplayRequest.generation(of: take, number: 1) + "|1"
        #expect(try String(contentsOf: seen, encoding: .utf8) == expected)

        let plain = WatchSession.Hooks.live(resolver: resolver, running: RunningBuild(), dependencies: .silent)
        let other = try plain.launch(executable, directory, nil, nil)
        other.waitUntilExit()
        #expect(try String(contentsOf: seen, encoding: .utf8) == "|")
    }

    /// **置き場の元は、渡したときだけ載り、親の環境からは継がない** (#2517)。
    @Test("資材の置き場の元は渡したときだけ載り、親の環境からは継がない")
    func theAssetOriginLandsOnlyWhenGiven() {
        let key = StartupReads.assetOrigin.key
        #expect(RunCommand.childEnvironment([:], assetBundles: nil)[key] == nil)
        #expect(
            RunCommand.childEnvironment([key: "/a/Sources/wa/assets"], assetBundles: nil)[key] == nil, "親の合図を継いだ")
        #expect(
            RunCommand.childEnvironment([:], assetOrigin: "/a/Sources/wa/assets", assetBundles: nil)[key]
                == "/a/Sources/wa/assets")
    }

    /// **束に写される置き場だけを、宣言から決める** (#2517)。ディレクトリの並びから推し量らない。
    @Test("置き場の元は、product の target が .copy(\"assets\") を宣言したものだけから決める")
    func theAssetOriginComesFromTheDeclaration() throws {
        let root = TestScratch.path("mokume-origin", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func make(_ path: String) throws {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(path, isDirectory: true),
                withIntermediateDirectories: true)
        }
        func package(_ targets: String, products: String = #"{"name":"wa","type":{"executable":null},"targets":["wa"]}"#)
            throws -> SwiftPM.Package
        {
            try #require(
                SwiftPM.package(
                    inDumpOf: """
                        {"name":"wa","products":[\(products)],"targets":[\(targets)],
                         "platforms":[],"dependencies":[]}
                        """))
        }
        func origin(_ package: SwiftPM.Package, product: String? = "wa") -> SwiftPM.AssetsOrigin {
            package.assetsOrigin(forProduct: product, in: root, directoryName: "assets")
        }
        let copy = #""resources":[{"path":"assets","rule":{"copy":{}}}]"#
        try make("Sources/wa/assets")

        // 宣言した置き場だけ。`Sources/wa/assets` はここ
        guard case .source(let found) = origin(try package(#"{"name":"wa",\#(copy)}"#)) else {
            Issue.record("束に写される置き場を決められなかった")
            return
        }
        #expect(found.path.hasSuffix("/Sources/wa/assets"))
        // 宣言が無い・`.process`・別のファイルだけの `.copy` は、束に写されない — 渡さない
        for resources in [
            "", #""resources":[{"path":"assets","rule":{"process":{}}}]"#,
            #""resources":[{"path":"assets/img.png","rule":{"copy":{}}}]"#,
        ] {
            let target = resources.isEmpty ? #"{"name":"wa"}"# : #"{"name":"wa",\#(resources)}"#
            #expect(origin(try package(target)) == .notCopied, "\(resources) で渡している")
        }
        // 宣言が読めない・product が見つからない — 決められない
        #expect(origin(try package(#"{"name":"wa",\#(copy)}"#), product: nil) == .undecided)
        #expect(origin(try package(#"{"name":"wa",\#(copy)}"#), product: "other") == .undecided)

        // `path:` を指定した target
        try make("custom/place/assets")
        let moved = try package(#"{"name":"wa","path":"custom/place",\#(copy)}"#)
        guard case .source(let custom) = origin(moved) else {
            Issue.record("path: の target を決められなかった")
            return
        }
        #expect(custom.path.hasSuffix("/custom/place/assets"))

        // product を作らない target の置き場は、束に入らない (別の target が置き場を持っていても取らない)
        try make("Sources/other/assets")
        let unrelated = try package(
            #"{"name":"wa"},{"name":"other",\#(copy)}"#)
        #expect(origin(unrelated) == .notCopied)
        // 同じ product の target が 2 つ置き場を持てば、決められない (推し量らない)
        let both = try package(
            #"{"name":"wa",\#(copy)},{"name":"other",\#(copy)}"#,
            products: #"{"name":"wa","type":{"executable":null},"targets":["wa","other"]}"#)
        #expect(origin(both) == .undecided)
    }

    /// 本物の起こす口が、見張りの子へ置き場の元を渡す。導き手が決めた置き場を渡し、決められなければ渡さない。
    @Test("本物の起こす口は、導き手が決めた資材の置き場の元を子へ渡す")
    func theLiveLaunchPassesTheAssetOrigin() throws {
        let directory = TestScratch.path("mokume-origin", isDirectory: true)
        let assets = directory.appendingPathComponent("Sources/sketch/assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let seen = directory.appendingPathComponent("seen")
        let executable = directory.appendingPathComponent("sketch")
        try """
            #!/bin/sh
            printf '%s' "$\(StartupReads.assetOrigin.key)" > '\(seen.path)'
            """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)

        for (decided, expected) in [
            (SwiftPM.AssetsOrigin.source(assets), assets.path),
            (SwiftPM.AssetsOrigin.notCopied, ""), (SwiftPM.AssetsOrigin.undecided, ""),
        ] {
            let resolver = BuildResolver(directory: directory) { _ in
                BuildResolution(
                    context: BuildContext(
                        configuration: nil, place: .inPackage(.localDependency), product: "sketch",
                        assets: decided),
                    binPath: directory)
            }
            let hooks = WatchSession.Hooks.live(resolver: resolver, running: RunningBuild(), dependencies: .silent)
            let child = try hooks.launch(executable, directory, nil, nil)
            child.waitUntilExit()
            #expect(try String(contentsOf: seen, encoding: .utf8) == expected, "\(decided)")
        }
    }

    /// 決められなかったときだけ、置き場に断片が在れば名乗る。
    @Test("置き場の元を決められなかったときだけ、断片が在れば保存しても差し替わらないと名乗る")
    func anUndecidedOriginIsNamedOnlyWhenFragmentsExist() throws {
        let root = TestScratch.path("mokume-origin", isDirectory: true)
        let assets = root.appendingPathComponent("Sources/wa/assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func context(_ assets: SwiftPM.AssetsOrigin) -> BuildContext {
            BuildContext(
                configuration: nil, place: .inPackage(.localDependency), product: "wa", assets: assets)
        }
        // 断片が無ければ言うことが無い
        #expect(WatchCommand.assetsNotice(context: context(.undecided), in: root) == nil)
        try "float4 paint() {}".write(
            to: assets.appendingPathComponent("a.metal"), atomically: true, encoding: .utf8)
        let notice = try #require(WatchCommand.assetsNotice(context: context(.undecided), in: root))
        #expect(notice.contains(assets.path))
        // 決められた・束に写されない構成は言わない
        #expect(WatchCommand.assetsNotice(context: context(.source(assets)), in: root) == nil)
        #expect(WatchCommand.assetsNotice(context: context(.notCopied), in: root) == nil)
    }
}
