// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Synchronization
import Testing
import mokume

@testable import MokumeCLI
@testable import MokumeMac

/// 走らせたスケッチの終わり方が、道具の終わり方にどう出るか。
///
/// **終わる場所は `main.swift` の 1 つだけである。** 途中で `exit` を呼ぶと、名乗りも
/// 後始末もその catch を素通りする — 素通りしたことは出力からは読めないので、
/// 経路が 2 系統あること自体を型で塞いである。
@Suite("スケッチを走らせる", .signalStateKept)
struct RunCommandTests {
    /// 指定した終了コードで終わるだけの実行ファイルを置く。`seconds` だけ眠ってから終わる。
    private func makeExecutable(exiting status: Int32, after seconds: Double = 0) throws -> URL {
        let directory = try TestScratch.directory("mokume-run")
        let executable = directory.appendingPathComponent("sketch")
        try "#!/bin/sh\nsleep \(seconds)\nexit \(status)\n".write(
            to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return executable
    }

    /// 合図で自分を落とすだけの実行ファイルを置く (`kill -s <NAME> $$`)。`fatalError` の代わり。
    private func makeCrasher(signal name: String) throws -> URL {
        let directory = try TestScratch.directory("mokume-run-crash")
        let executable = directory.appendingPathComponent("sketch")
        try "#!/bin/sh\nkill -s \(name) $$\n".write(
            to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return executable
    }

    /// 自分の番号を `pid` へ書いて眠るだけの実行ファイルを置く。合図の検査の子。
    ///
    /// **番号を書き終えてから名乗る** (途中を読ませない)。`exec` で番号を保ったまま眠る。
    /// 眠る長さは番号を待つ期限 (30 秒) より長く取る — 合図が負荷で遅れても、子が先に終わらない (#4331)。
    /// - Parameter ignoringTermination: 渡された `SIGTERM` に応えない (固まったスケッチの代わり)。
    private func makeSleeper(ignoringTermination: Bool = false) throws -> (directory: URL, marker: URL, executable: URL) {
        let directory = try TestScratch.directory("mokume-run-signal")
        let marker = directory.appendingPathComponent("pid")
        let executable = directory.appendingPathComponent("sketch")
        try """
            #!/bin/sh
            \(ignoringTermination ? "trap '' TERM" : ":")
            echo $$ > '\(marker.path).tmp' && mv '\(marker.path).tmp' '\(marker.path)'
            exec sleep 120
            """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return (directory, marker, executable)
    }

    /// 書かれた番号を読む。**期限までに書かれなければ `nil`** (期限は安全網・#564)。
    private nonisolated static func waitForPID(in marker: URL) -> pid_t? {
        let deadline = DispatchTime.now() + 30
        while DispatchTime.now() < deadline {
            if let text = try? String(contentsOf: marker, encoding: .utf8),
                let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
            {
                return pid
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return nil
    }

    /// 両方の流れへ 1 行ずつ書くだけの子。
    ///
    /// **偽の道具立てを `PATH` へ置く形は採らない。** `swift(_:in:capturing:errors:)` は
    /// 実行するものを `/usr/bin/env swift` に固定しているので、そちらからは差し替え
    /// られない。管の配線は `capture(_:capturing:errors:)` が持つので、任意の子を
    /// そこへ渡せば同じ配線を通せる。
    private func makeTalkativeChild() -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "echo out; echo err >&2"]
        return process
    }

    @Test("掴む形で愚痴を混ぜると、子が stderr にだけ書いた行も出力に載る")
    func mergedErrorsReachTheOutput() throws {
        let result = try RunCommand.capture(
            makeTalkativeChild(), capturing: true, errors: .merge)

        #expect(result.status == 0)
        #expect(result.output.contains("err"), "stderr の行が出力に載っていない")
        #expect(result.output.contains("out"), "stdout の行まで落としている")
    }

    /// 混ぜる先が広がっていないことの裏。
    ///
    /// 出力をファイルパスや JSON として解く呼び出し (`binPath` / `dumpPackage` /
    /// `Toolchain.describe`) は、警告 1 行が混ざるだけで解けなくなる ([#731])。
    ///
    /// [#731]: https://github.com/mokume-metal/mokume/issues/731
    @Test("愚痴を混ぜない形では、stderr の行は出力に載らない")
    func inheritedErrorsStayOutOfTheOutput() throws {
        let result = try RunCommand.capture(
            makeTalkativeChild(), capturing: true, errors: .inherit)

        #expect(result.output.contains("out"))
        #expect(!result.output.contains("err"), "混ぜない形なのに stderr が出力へ入った")
    }

    /// `env` 越しに起こす子。`swift` を実際に `PATH` から消さずに、同じ経路を通す。
    private func makeChildThroughEnv(_ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = RunCommand.envURL
        process.arguments = arguments
        return process
    }

    /// `/usr/bin/env` 自体は必ず起動できるので、起動の失敗としては届かない。
    /// **見逃すと空の出力が「走らせるものが無い」と読まれ、Package.swift を疑わせる**
    /// ([#1157](https://github.com/mokume-metal/mokume/issues/1157))。
    @Test("env 越しに探した道具が無ければ、道具が無いと投げる")
    func aMissingToolIsThrownAsSuch() {
        let tool = "mokume-no-such-tool-\(UUID().uuidString)"
        #expect(throws: CommandFailure.toolchainMissing(tool)) {
            try RunCommand.capture(
                makeChildThroughEnv([tool, "build"]), capturing: true, errors: .discard)
        }
    }

    /// 裏側。道具が在って失敗した回は今までどおり呼び手へ終了コードを返す — そこから先の
    /// 「ビルドが通らない」「走らせるものが無い」の案内は、呼び手の経路が変わらず持つ。
    @Test("env 越しに見つかった道具の失敗は、投げずに終了コードを返す")
    func aFoundToolsFailureIsReturned() throws {
        let result = try RunCommand.capture(
            makeChildThroughEnv(["false"]), capturing: true, errors: .discard)
        #expect(result.status == 1)
    }

    @Test("env 越しでない子の 127 は、その子の終了コードとして返す")
    func a127FromAnyOtherChildIsReturned() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exit 127"]
        let result = try RunCommand.capture(process, capturing: true, errors: .discard)
        #expect(result.status == 127)
    }

    // MARK: - 起こせなかった理由 (#2314)

    private func missingPlace() -> URL {
        TestScratch.path("mokume-no-such-place", isDirectory: true)
    }

    /// **起こせなかったことを、道具が無いことと決めつけない。** `Process.run()` は作業
    /// ディレクトリが無いときも、実行ファイルが無いときと同じ失敗で投げる。`swift` は
    /// `/usr/bin/env` 越しに起こすので env 自体は在り、どれも道具の不在と読むと
    /// 「Xcode を入れ直せ」と人を遠ざける (`doctor` の規律 3)。
    @Test("作業ディレクトリが無くて swift を起こせなければ、道具が無いとは言わない")
    func aMissingPlaceIsNotAMissingTool() {
        let missing = missingPlace()
        let expected = CommandFailure.placeUnusable(
            tool: "swift", place: missing.path, presence: .missing)
        #expect(throws: expected) {
            try RunCommand.swift(["--version"], in: missing, capturing: true, errors: .discard)
        }
        #expect(expected.message.contains("\(missing.path): no such directory"))
        #expect(!expected.message.contains("Install the Xcode"), "道具の入れ直しへ案内している")
        #expect(expected.message.contains("Check the place you gave"))
    }

    @Test("作業ディレクトリがファイルなら、ディレクトリでないと言う")
    func aFileAsThePlaceIsNamed() throws {
        let executable = try makeExecutable(exiting: 0)
        #expect(
            throws: CommandFailure.placeUnusable(
                tool: "swift", place: executable.path, presence: .notDirectory)
        ) {
            try RunCommand.swift(["--version"], in: executable, capturing: true, errors: .discard)
        }
    }

    /// **入れない場所を「無い」と言わない** (#2314 の反証)。`Process.run()` は、`chmod 000` の
    /// 親の下を作業ディレクトリにしても `NSFileNoSuchFileError` で投げる (実測)。在る場所を
    /// 「no such directory」と言うと、在る場所を探させる。
    @Test("入れない場所で swift を起こせなければ、無いとは言わずに入れない理由を言う")
    func anUnreachablePlaceIsNotCalledMissing() throws {
        let locked = try makeLockedParent()
        defer { unlock(locked) }
        let place = locked.appendingPathComponent("child", isDirectory: true)
        let reason = String(cString: strerror(EACCES))
        let expected = CommandFailure.placeUnusable(
            tool: "swift", place: place.path, presence: .unreachable(reason: reason))
        #expect(throws: expected) {
            try RunCommand.swift(["--version"], in: place, capturing: true, errors: .discard)
        }
        #expect(!expected.message.contains("no such directory"))
        #expect(expected.message.contains(reason))
    }

    /// **場所に関わらない理由で、場所を疑わせない** (#2314 の反証)。場所はディレクトリで
    /// 実行ファイルも在るのに起こせなかった回 (ここでは中身が実行形式でない `ENOEXEC`) は、
    /// 「渡した場所を確かめよ」と言わない。
    @Test("場所でも実行ファイルの不在でもない理由なら、OS の事情を言い、場所を確かめよとは言わない")
    func aNonPlaceReasonDoesNotBlameThePlace() throws {
        let directory = try TestScratch.directory("mokume-run-noexec")
        defer { try? FileManager.default.removeItem(at: directory) }
        let garbage = directory.appendingPathComponent("sketch")
        try Data([0x00, 0x01, 0x02, 0x03, 0xFF, 0xFE]).write(to: garbage)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: garbage.path)

        let expected = CommandFailure.cannotLaunch(
            tool: "sketch", place: directory.path, reason: String(cString: strerror(ENOEXEC)))
        #expect(throws: expected) {
            try RunCommand.launch(garbage, in: directory, environment: RunCommand.childEnvironment(assetBundles: nil))
        }
        #expect(!expected.message.contains("Check the place you gave"), "場所を疑わせている")
        #expect(!expected.message.contains("no such directory"))
    }

    // MARK: - 場所の在り方 (#2314 の反証)

    /// 検索の権利を外した親 (`chmod 000`) を作る。**戻すのは呼び手** (`unlock`)。
    private func makeLockedParent() throws -> URL {
        let locked = TestScratch.path("mokume-run-locked", isDirectory: true)
        try FileManager.default.createDirectory(
            at: locked.appendingPathComponent("child", isDirectory: true),
            withIntermediateDirectories: true)
        chmod(locked.path, 0)
        return locked
    }

    private func unlock(_ locked: URL) {
        chmod(locked.path, 0o755)
        try? FileManager.default.removeItem(at: locked)
    }

    /// **「無い」は `ENOENT` のときだけ。** 入れない・symlink が巡る・symlink の宛先が無い、は
    /// 理由を言う。`.directory` になるのは ``WorkDirectory/directoryExists(at:)`` が `true` を
    /// 返すときだけ (同じ判定であること)。
    @Test("場所の在り方は、無い・ディレクトリでない・辿り着けないを分け、ディレクトリの判定は WorkDirectory と同じ")
    func presenceTellsMissingFromUnreachable() throws {
        let root = try TestScratch.directory("mokume-run-presence")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file")
        try "".write(to: file, atomically: true, encoding: .utf8)
        let dangling = root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(
            atPath: dangling.path, withDestinationPath: root.appendingPathComponent("nowhere").path)
        let loopA = root.appendingPathComponent("loop-a")
        let loopB = root.appendingPathComponent("loop-b")
        try FileManager.default.createSymbolicLink(atPath: loopA.path, withDestinationPath: loopB.path)
        try FileManager.default.createSymbolicLink(atPath: loopB.path, withDestinationPath: loopA.path)
        let linkToDirectory = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: linkToDirectory.path, withDestinationPath: root.path)
        let locked = try makeLockedParent()
        defer { unlock(locked) }
        let behindLock = locked.appendingPathComponent("child", isDirectory: true)

        let cases: [(URL, GivenPath.Presence)] = [
            (root, .directory),
            (linkToDirectory, .directory),
            (file, .notDirectory),
            (root.appendingPathComponent("nope"), .missing),
            (behindLock, .unreachable(reason: String(cString: strerror(EACCES)))),
            (loopA, .unreachable(reason: String(cString: strerror(ELOOP)))),
            (dangling, .unreachable(reason: "a symbolic link to something that is not there")),
        ]
        for (place, expected) in cases {
            let presence = GivenPath.Presence.of(place)
            #expect(presence == expected, "\(place.lastPathComponent)")
            #expect(
                (presence == .directory) == WorkDirectory.directoryExists(at: place),
                "WorkDirectory と判定が割れた: \(place.lastPathComponent)")
        }
    }

    /// 裏側。実行ファイルが本当に無ければ、いままでどおり道具が無いと言う。
    @Test("実行ファイルそのものが無ければ、いままでどおり道具が無いと言う")
    func aMissingExecutableIsStillAMissingTool() {
        let process = Process()
        process.executableURL = missingPlace().appendingPathComponent("mokume-tool")
        #expect(throws: CommandFailure.toolchainMissing("mokume-tool")) {
            try RunCommand.capture(process, capturing: true, errors: .discard)
        }
    }

    /// スケッチを起こす口 (`launch`) も同じ読み替えをしていた — 起こせなければどれも
    /// 「走らせるものが無い (Package.swift の products を見よ)」だった。
    @Test("スケッチを在らない場所で起こせなければ、走らせるものが無いとは言わない")
    func aSketchInAMissingPlaceIsNotAMissingExecutable() throws {
        let executable = try makeExecutable(exiting: 0)
        let missing = missingPlace()
        #expect(
            throws: CommandFailure.placeUnusable(
                tool: "sketch", place: missing.path, presence: .missing)
        ) {
            try RunCommand.launch(executable, in: missing, environment: RunCommand.childEnvironment(assetBundles: nil))
        }
        // 裏側。走らせるものが無ければ、無いと言う — ただし `Package.swift` を指さない (#2522)。
        // `launch` に届く実行ファイルは宣言済みで、作り直しの直後に建ったことを確かめたもの
        // なので、無いのは消えたのであって、宣言のせいではない
        let absent = missingPlace().appendingPathComponent("sketch")
        #expect(throws: CommandFailure.executableVanished(path: absent.path)) {
            try RunCommand.launch(absent, in: executable.deletingLastPathComponent(), environment: RunCommand.childEnvironment(assetBundles: nil))
        }
    }

    /// **起こした後の案内が、宣言を見直せと言わない** (#2522 の完了条件 4)。宣言から走らせる
    /// ものを決められない回 (`bundle` など) の `noExecutable` は、`Package.swift` を指すのが
    /// 正しいので変わらない。
    @Test("起こす前に消えた実行ファイルは、Package.swift ではなく消えたことを名乗る")
    func aVanishedExecutableDoesNotPointAtPackageSwift() {
        let gone = CommandFailure.executableVanished(path: "/bin/sketch").message
        #expect(gone.contains("/bin/sketch"))
        #expect(gone.contains("gone"))
        #expect(!gone.contains("Package.swift"))
        #expect(CommandFailure.noExecutable(path: "/sketch").message.contains("Package.swift"))
    }

    /// **stat が通ることと、入れることは別である** (#2522)。自身に x の無いディレクトリは
    /// `Presence.of` で `.directory` と読めるのに、`chdir` が `EACCES` で子を起こせない。
    /// 起こせなかった理由 (`Permission denied`) は、`doctor` が名乗れるよう値として運ばれる。
    @Test("探索権の無い作業ディレクトリでは、起こせなかった理由として入れないことを名乗る")
    func aWorkingDirectoryWithoutSearchPermissionIsNamedByItsReason() throws {
        let executable = try makeExecutable(exiting: 0)
        let locked = executable.deletingLastPathComponent()
            .appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        chmod(locked.path, 0)
        defer { chmod(locked.path, 0o755) }
        #expect(
            throws: CommandFailure.cannotLaunch(
                tool: "sketch", place: locked.path, reason: String(cString: strerror(EACCES)))
        ) {
            try RunCommand.launch(executable, in: locked, environment: RunCommand.childEnvironment(assetBundles: nil))
        }
    }

    /// **在るのに実行できないスケッチを「走らせるものが無い」と言わない** ([#2521](https://github.com/mokume-metal/mokume/issues/2521))。
    /// `Process.run()` は実行ビットの無いファイルにも「無い」と投げるので、誤りの文面に頼ると
    /// 「Package.swift の products を見よ」と、在るものを探しに行かせる。
    @Test("実行ビットの無いスケッチは、走らせるものが無いではなく実行できないと名乗る")
    func aSketchWithoutTheExecuteBitSaysSo() throws {
        let executable = try makeExecutable(exiting: 0)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: executable.path)
        let place = executable.deletingLastPathComponent()
        #expect(
            throws: CommandFailure.cannotLaunch(
                tool: "sketch", place: place.path,
                reason: "\(executable.path) is not executable (Permission denied)")
        ) {
            try RunCommand.launch(executable, in: place, environment: RunCommand.childEnvironment(assetBundles: nil))
        }
    }

    // MARK: - `..` で始まる場所 (#2314)

    /// **在るのに起こせないものを、どれも「無い」と言わない** (#2521 の反証)。`Process.run()` は
    /// 実行ビットの無いファイル・探索権の無いディレクトリの下・宛先の無い symlink のどれにも
    /// 「doesn't exist」を投げ、`fileExists` も後の 2 つで偽を返す。作業ディレクトリの側
    /// (``GivenPath/Presence``) と同じく、stat し直して読み分ける。
    @Test("起こせない走らせるものは、実行ビット・中身・ディレクトリ・探索権・宛先の無い symlink を読み分ける")
    func unrunnableExecutablesAreToldApart() throws {
        let place = try TestScratch.directory("mokume-run-unrunnable")
        let locked = place.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        defer {
            chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: place)
        }
        func reason(_ executable: URL) -> CommandFailure {
            do {
                try RunCommand.launch(executable, in: place, environment: RunCommand.childEnvironment(assetBundles: nil))
                return .noExecutable(path: "(起こせてしまった)")
            } catch { return error }
        }
        func expect(
            _ executable: URL, _ text: String, sourceLocation: SourceLocation = #_sourceLocation
        ) {
            #expect(
                reason(executable) == .cannotLaunch(
                    tool: executable.lastPathComponent, place: place.path, reason: text),
                sourceLocation: sourceLocation)
        }

        // 1. 実行ビットが無い (0644)
        let plain = place.appendingPathComponent("plain")
        try "#!/bin/sh\nexit 0\n".write(to: plain, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plain.path)
        expect(plain, "\(plain.path) is not executable (Permission denied)")

        // 2. 実行ビットは在るが中身が実行形式でない (ENOEXEC) — OS の事情を言う
        let garbage = place.appendingPathComponent("garbage")
        try Data([0x00, 0x01, 0x02, 0x03, 0xFF, 0xFE]).write(to: garbage)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: garbage.path)
        expect(garbage, String(cString: strerror(ENOEXEC)))

        // 3. ディレクトリ
        let directory = place.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        expect(directory, "\(directory.path) is a directory, not a program")

        // 4. 探索権の無いディレクトリの中
        let inside = locked.appendingPathComponent("sketch")
        try "#!/bin/sh\nexit 0\n".write(to: inside, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inside.path)
        chmod(locked.path, 0o600)
        expect(inside, "\(inside.path) cannot be reached (Permission denied)")
        chmod(locked.path, 0o755)

        // 5. 宛先の無い symlink
        let dangling = place.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(
            at: dangling, withDestinationURL: place.appendingPathComponent("nowhere"))
        expect(dangling, "\(dangling.path) is a symbolic link to something that is not there")

        // 裏側: 本当に無ければ、いままでどおり「走らせるものが無い」
        let absent = place.appendingPathComponent("absent")
        #expect(reason(absent) == .executableVanished(path: absent.path))
    }

    /// **作り直しは通ったが、成果物に実行ビットが無い** (#2521 の反証)。作り直しは実行できる
    /// ものだけを「建った」と返すので、`run` はここで「建っていない (置き場を消してやり直せ)」と
    /// 言っていた。作り直しの戻りから起こす前までを通して見る。
    @Test("run は、在るのに実行できない成果物を建っていないと言わず、起こせないと名乗る")
    func runCallsAnUnrunnableProductUnrunnable() throws {
        let executable = try makeExecutable(exiting: 0)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: executable.path)
        let bin = executable.deletingLastPathComponent()
        let sketch = bin.appendingPathComponent("package", isDirectory: true)
        let built = RunCommand.Rebuilt(
            status: 0, output: "Build complete!", executable: nil, binPath: bin, product: "sketch")
        #expect(
            throws: CommandFailure.cannotLaunch(
                tool: "sketch", place: sketch.path,
                reason: "\(executable.path) is not executable (Permission denied)")
        ) {
            try RunCommand.executable(from: built, in: sketch)
        }
        // 裏側: 本当に無ければ、いままでどおり「建っていない」
        try FileManager.default.removeItem(at: executable)
        #expect(throws: CommandFailure.productNotBuilt(product: "sketch", path: bin.path)) {
            try RunCommand.executable(from: built, in: sketch)
        }
        // 置き場の外を指す名前は、そこに在るものを成果物と読まない
        let escaping = RunCommand.Rebuilt(
            status: 0, output: "", executable: nil, binPath: bin, product: "..")
        #expect(throws: CommandFailure.productNotBuilt(product: "..", path: bin.path)) {
            try RunCommand.executable(from: escaping, in: sketch)
        }
    }

    /// 自分の作業ディレクトリ (シンボリックリンクを解いたもの) を `marker` へ書いて終わる子。
    private func makeWorkingDirectoryRecorder() throws -> (executable: URL, marker: URL) {
        let directory = try TestScratch.directory("mokume-run-pwd")
        let marker = directory.appendingPathComponent("pwd")
        let executable = directory.appendingPathComponent("sketch")
        try """
            #!/bin/sh
            /bin/pwd -P > '\(marker.path).tmp' && mv '\(marker.path).tmp' '\(marker.path)'
            """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return (executable, marker)
    }

    /// シンボリックリンクを解いた絶対パス (`/var` → `/private/var`)。`/bin/pwd -P` と比べる。
    private static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// `走らせた場所/a/b` から打った、という形の置き場を作る。
    private func makeTypedFrom() throws -> (root: URL, typedFrom: URL) {
        let root = TestScratch.path("mokume-run-dotdot", isDirectory: true)
        let typedFrom = root.appendingPathComponent("a/b", isDirectory: true)
        try FileManager.default.createDirectory(at: typedFrom, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("a/c", isDirectory: true),
            withIntermediateDirectories: true)
        return (root, typedFrom)
    }

    /// **子は、渡した場所で動く。** 相対の `URL` のまま `Process.currentDirectoryURL` へ
    /// 渡すと、Foundation は先頭の `..` だけを落とす — `..`・`../..` は投げずに走らせた
    /// 場所で子を動かし、`../c` は `<走らせた場所>/c` を名指しして起動に失敗していた。
    @Test(
        "`..` で始まる場所を渡しても、スケッチは意図した場所で動く",
        arguments: [("..", "a"), ("../..", ""), ("../c", "a/c")])
    func aPlaceStartingWithDotDotRunsTheSketchThere(place: String, expected: String) throws {
        let (root, typedFrom) = try makeTypedFrom()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try makeWorkingDirectoryRecorder()
        let invocation = Invocation(place: place, currentDirectory: typedFrom)

        try RunCommand.launch(recorder.executable, in: try invocation.directory, environment: RunCommand.childEnvironment(assetBundles: nil))

        let ran = try String(contentsOf: recorder.marker, encoding: .utf8)
            .trimmingCharacters(in: .newlines)
        #expect(ran == Self.realPath(root.appendingPathComponent(expected, isDirectory: true)))
    }

    /// 見張りがスケッチを起こす口 (`WatchSession.Hooks.live`) も、同じ場所で起こす。
    @MainActor
    @Test("`..` で始まる場所を見張りに渡しても、スケッチは意図した場所で動く")
    func aPlaceStartingWithDotDotRunsTheWatchedSketchThere() throws {
        let (root, typedFrom) = try makeTypedFrom()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try makeWorkingDirectoryRecorder()
        let invocation = Invocation(place: "..", currentDirectory: typedFrom)
        let hooks = WatchSession.Hooks.live(in: try invocation.directory, invocation: invocation)

        let process = try hooks.launch(recorder.executable, try invocation.directory, nil, nil)
        // **待つ側が期限を持つ。** 越えたら子を殺して赤にする
        defer { if process.isRunning { process.terminate() } }
        let ran = try #require(Self.waitForText(in: recorder.marker), "期限までに書かれなかった")
        #expect(ran == Self.realPath(root.appendingPathComponent("a", isDirectory: true)))
    }

    /// 書かれた中身を読む。**期限までに書かれなければ `nil`** (期限は安全網・#564)。
    private nonisolated static func waitForText(in marker: URL) -> String? {
        let deadline = DispatchTime.now() + 30
        while DispatchTime.now() < deadline {
            if let text = try? String(contentsOf: marker, encoding: .utf8) {
                return text.trimmingCharacters(in: .newlines)
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return nil
    }

    /// `swift` を起こす口 (`RunCommand.swift`) も、同じ場所で起こす。`dump-package` が
    /// 読んだ宣言で、どのパッケージの中で動いたかが分かる。
    @Test("`..` で始まる場所を渡しても、swift は意図したパッケージの中で動く")
    func aPlaceStartingWithDotDotRunsSwiftThere() throws {
        let (root, typedFrom) = try makeTypedFrom()
        defer { try? FileManager.default.removeItem(at: root) }
        let package = root.appendingPathComponent("a/c", isDirectory: true)
        try FileManager.default.createDirectory(
            at: package.appendingPathComponent("Sources/probe", isDirectory: true),
            withIntermediateDirectories: true)
        try """
            // swift-tools-version: 6.2
            import PackageDescription
            let package = Package(
                name: "probe",
                products: [.executable(name: "probe", targets: ["probe"])],
                targets: [.executableTarget(name: "probe")]
            )
            """.write(
            to: package.appendingPathComponent("Package.swift"), atomically: true,
            encoding: .utf8)
        try "".write(
            to: package.appendingPathComponent("Sources/probe/main.swift"), atomically: true,
            encoding: .utf8)

        let invocation = Invocation(place: "../c", currentDirectory: typedFrom)
        let declared = try RunCommand.dumpPackage(in: try invocation.directory)
        #expect(declared?.executableProductName == "probe")
    }

    @Test("0 以外で終わったスケッチは、終了コードを載せて投げる")
    func nonZeroExitsAreThrown() throws {
        let executable = try makeExecutable(exiting: 3)
        #expect(throws: CommandFailure.sketchExited(status: 3)) {
            try RunCommand.launch(executable, in: executable.deletingLastPathComponent(), environment: RunCommand.childEnvironment(assetBundles: nil))
        }
    }

    /// 自分から終わったスケッチと、合図で落ちたスケッチを、終了コードの形で取り違えない
    /// ([#2315](https://github.com/mokume-metal/mokume/issues/2315))。`fatalError` は SIGTRAP で、
    /// 合図の番号は 5 — `Process.terminationStatus` だけを読むと `exit(5)` と同じ「code 5」になる。
    /// **この 2 つは番号が同じなので、見分けられることがこの検査の中身である。**
    @Test("合図で落ちたスケッチは、同じ番号で exit したスケッチと見分けて名乗る")
    func aSignalledSketchIsNotAnExitWithTheSameNumber() throws {
        let exited = try makeExecutable(exiting: Int32(SIGTRAP))
        #expect(throws: CommandFailure.sketchExited(status: SIGTRAP)) {
            try RunCommand.launch(exited, in: exited.deletingLastPathComponent(), environment: RunCommand.childEnvironment(assetBundles: nil))
        }
        let crashed = try makeCrasher(signal: "TRAP")
        #expect(throws: CommandFailure.sketchSignalled(signal: SIGTRAP)) {
            try RunCommand.launch(crashed, in: crashed.deletingLastPathComponent(), environment: RunCommand.childEnvironment(assetBundles: nil))
        }
        // 名乗りと終了コード: 合図は 128 + 番号 (シェルの `$?` と同じ)、exit は番号そのもの
        let signalled = CommandFailure.sketchSignalled(signal: SIGTRAP)
        #expect(signalled.exitCode == 128 + SIGTRAP)
        #expect(signalled.message.contains("signal 5 (SIGTRAP)"))
        #expect(!signalled.message.contains("exited with code"))
        #expect(CommandFailure.sketchExited(status: SIGTRAP).exitCode == SIGTRAP)
        #expect(CommandFailure.sketchExited(status: SIGTRAP).message.contains("exited with code 5"))
        // 道具が止めた回 (`stopped`) と、スケッチが外から落とされた回は、同じ終了コードでも文面で分かれる
        #expect(CommandFailure.stopped(signal: SIGTERM).exitCode == 143)
        #expect(CommandFailure.sketchSignalled(signal: SIGTERM).exitCode == 143)
        #expect(CommandFailure.sketchSignalled(signal: SIGTERM).message != CommandFailure.stopped(signal: SIGTERM).message)
    }

    /// 道具立て (`swift`) や `codesign` を起こす口の戻りも、合図で落ちた子を合図の番号のまま
    /// 返さない — `buildFailed` と記録 (`build-status` の `status`) が、5 で終わった回と
    /// 合図 5 で落ちた回を取り違える。
    @Test("起こした子が合図で落ちたら、終了コードの戻りは 128 + 番号で返す")
    func aSignalledChildComesBackAsShellStatus() throws {
        func status(of script: String) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script]
            return try RunCommand.capture(process, capturing: true, errors: .discard).status
        }
        #expect(try status(of: "exit 5") == 5)
        #expect(try status(of: "kill -s TRAP $$") == 128 + SIGTRAP)
        #expect(try status(of: "kill -s KILL $$") == 128 + SIGKILL)
        // `env` 越しの 127 の読み分けは、合図の番号 127 を拾わない (127 は合図でなく終了コード)
        #expect(ChildEnding.exited(127).shellStatus == 127)
    }

    @Test("子の終わり方は、終了コードと合図を分けて数にする")
    func childEndingsAreToldApart() {
        #expect(ChildEnding.exited(3).shellStatus == 3)
        #expect(ChildEnding.signalled(SIGTRAP).shellStatus == 133)
        #expect(ChildEnding.exited(3).phrase == "exited with code 3")
        #expect(ChildEnding.signalled(SIGSEGV).phrase == "ended by signal 11 (SIGSEGV)")
        // 名前を持たない合図は、番号だけを言う
        #expect(ChildEnding.signalled(SIGUSR1).phrase == "ended by signal \(SIGUSR1)")
    }

    @Test("0 で終わったスケッチは、何も投げない")
    func cleanExitsAreQuiet() throws {
        let executable = try makeExecutable(exiting: 0)
        try RunCommand.launch(executable, in: executable.deletingLastPathComponent(), environment: RunCommand.childEnvironment(assetBundles: nil))
    }

    /// **道具の PID だけへ届く合図で、スケッチを孤児にしない**
    /// ([#1171](https://github.com/mokume-metal/mokume/issues/1171))。
    ///
    /// エージェントやスクリプトが道具だけを止める経路 (SIGTERM / SIGHUP) に加えて、**端末の
    /// Control + C (SIGINT) もこの経路である** — `Process` は子を別のプロセスグループに置くので、
    /// 端末が前面のグループへ配る SIGINT は道具にしか届かない
    /// ([#1618](https://github.com/mokume-metal/mokume/issues/1618))。ここでは検査の走者そのものを
    /// 道具に見立て、**自分のプロセスへ**合図を送る。
    ///
    /// **既定の受け口から始める。** 走者が SIGINT を無視で継いでいると、道具は受けない側へ倒れる
    /// (背面の起動の約束) ので、合図ごとに既定へ戻してから走らせ、終わったら継いだものへ戻す。
    ///
    /// **壊れた実装で走者ごと死なせない。** 受け口が置かれていなければ合図を送らずに失敗を
    /// 記録し、受け口が子へ渡さなければ期限で子を落として失敗を記録する — どちらでも
    /// `launch` の待ちは戻る。
    @Test(
        "道具だけへ終わりの合図が届いても、走らせていたスケッチを残さずに終わる",
        arguments: WatchCommand.stopSignals)
    func aStopSignalTakesTheSketchDownToo(stopSignal: Int32) throws {
        /// 糸をまたいで結果を受け渡す箱。**触るのは終わりの合図の後だけ**なので鍵は要らない。
        nonisolated final class Sender: @unchecked Sendable {
            var failures: [String] = []
            var pid: pid_t?
            let done = DispatchSemaphore(value: 0)
        }
        let (directory, marker, executable) = try makeSleeper()
        defer { try? FileManager.default.removeItem(at: directory) }

        let kept = SignalState.current()
        defer { kept.restore() }
        signal(stopSignal, SIG_DFL)
        let sender = Sender()
        // **並行プールに載せず、専用の糸で送る** (上の `theRunningChildCanBeTakenOutAndStopped`
        // と同じ理由)。期限はどれも安全網である (#564)
        Thread.detachNewThread {
            defer { sender.done.signal() }
            sender.pid = Self.waitForPID(in: marker)
            guard let pid = sender.pid else {
                sender.failures.append("スケッチが起きない")
                return
            }
            var current = sigaction()
            sigaction(stopSignal, nil, &current)
            guard current.__sigaction_u.__sa_handler != nil else {
                sender.failures.append("走らせている間、合図の受け口が置かれていない")
                kill(pid, SIGKILL)
                return
            }
            kill(getpid(), stopSignal)
            let gone = DispatchTime.now() + 10
            while kill(pid, 0) == 0, DispatchTime.now() < gone {
                Thread.sleep(forTimeInterval: 0.005)
            }
            if kill(pid, 0) == 0 {
                sender.failures.append("道具が合図を受けたのに、スケッチが残っている")
                kill(pid, SIGKILL)
            }
        }

        #expect(throws: CommandFailure.stopped(signal: stopSignal)) {
            try RunCommand.launch(executable, in: directory, environment: RunCommand.childEnvironment(assetBundles: nil))
        }
        #expect(sender.done.wait(timeout: .now() + 60) == .success, "合図を送る糸が戻らない")
        for failure in sender.failures { Issue.record(Comment(rawValue: failure)) }
        let pid = try #require(sender.pid)
        #expect(kill(pid, 0) != 0, "launch が戻った後もスケッチが残っている")

        var after = sigaction()
        sigaction(stopSignal, nil, &after)
        #expect(after.__sigaction_u.__sa_handler == nil, "走り終えた後に、合図の受け口を元へ戻していない")
    }

    /// **固まったスケッチを時間で切る起動は、必ず戻る** (#4397)。`alarm` の合図は 1 度しか来ないので、応えない
    /// スケッチを待ち続けると、時間を切ったのに道具ごと残る。端末の Control + \\ (`SIGQUIT`) は、Control + C に応えない
    /// スケッチから抜ける最後の手なので、同じく待ち続けない (#4400)。
    @Test("時間切れの合図か Control + \\ に応えないスケッチは、期限を過ぎたら落として終わる", arguments: [
        [SIGALRM], [SIGQUIT], [SIGINT, SIGQUIT], [SIGQUIT, SIGINT],
    ])
    func anAlarmOrQuitEndsASketchThatDoesNotAnswer(signals: [Int32]) throws {
        let (directory, marker, executable) = try makeSleeper(ignoringTermination: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let kept = SignalState.current()
        defer { kept.restore() }
        for number in signals { signal(number, SIG_DFL) }
        // 期限を持つ合図は、後から別の合図が届いても替わらない
        let named = try #require(signals.first { $0 != SIGINT })

        let sent = DispatchSemaphore(value: 0)
        let stuck = Mutex(false)
        Thread.detachNewThread {
            defer { sent.signal() }
            guard let pid = Self.waitForPID(in: marker) else { return }
            // 受け口が無ければ撃たない (走者ごと終わる)
            for number in signals where RunCommand.currentAction(number).__sigaction_u.__sa_handler != nil {
                kill(getpid(), number)
                // 受けた順を決める
                let taken = DispatchTime.now() + 5
                while runStopSignal == 0, DispatchTime.now() < taken { Thread.sleep(forTimeInterval: 0.005) }
            }
            let deadline = DispatchTime.now() + 10
            while kill(pid, 0) == 0, DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.005) }
            guard kill(pid, 0) == 0 else { return }
            stuck.withLock { $0 = true }
            kill(pid, SIGKILL)
        }
        #expect(throws: CommandFailure.stopped(signal: named)) {
            try RunCommand.launch(
                executable, in: directory, environment: RunCommand.childEnvironment(assetBundles: nil),
                finishTimeout: 0.2)
        }
        #expect(sent.wait(timeout: .now() + 60) == .success)
        #expect(!stuck.withLock { $0 }, "応えないスケッチを落とさずに待ち続けた")
    }

    /// **期限を持つ合図の番号は、同時に走った別の受け口にも替えられない** (#4416)。
    ///
    /// Control + \ の受け口が番号を書く間に、別のスレッドで Control + C の受け口が走ると、「読んで、決めて、書く」が
    /// 1 手でなければ、後から書いたほうが残って期限が消える。どちらが先でも、残るのは期限を持つほうである。
    /// 合図は送らず、受け口を直に呼ぶ。
    @Test("期限を持つ合図の番号は、同時に届いた Control + C に替えられない")
    func aSignalWithADeadlineSurvivesASimultaneousOne() throws {
        let kept = SignalState.current()
        defer { kept.restore() }
        let replaced = RunCommand.installStopForwarding([SIGINT, SIGQUIT])
        defer { RunCommand.restoreStopHandlers(replaced) }
        let receiver = try #require(RunCommand.currentAction(SIGQUIT).__sigaction_u.__sa_handler)

        runChildPID = 0
        var lost = 0
        for _ in 0..<50_000 {
            runStopSignal = 0
            DispatchQueue.concurrentPerform(iterations: 2) { receiver($0 == 0 ? SIGINT : SIGQUIT) }
            if runStopSignal != SIGQUIT { lost += 1 }
        }
        #expect(lost == 0, "期限を持つ合図の番号が \(lost) 回、別の番号に替わった")
    }

    /// **受け口は割り込んだ先の errno を変えずに戻る** (#3234)。
    ///
    /// 受け口は子へ `kill` を撃つ。`kill` は失敗すると errno を書くので、戻さなければ、割り込まれた
    /// 呼び出しの後に errno を読むコード (`waitpid` の失敗の読み)が、受け口の失敗を自分のものと読む。
    /// 子の宛先を存在しえない番号にして `kill` を `ESRCH` で失敗させ、受け口を直に呼んで、置いた errno が残るのを見る。
    ///
    /// **合図は送らない** — 受け口を置いたまま直に呼ぶので、走者へ届く合図は無い。
    @Test("終わりの合図の受け口は、子へ撃つ kill が失敗しても、割り込んだ先の errno を変えない")
    func theStopReceiverLeavesErrnoAlone() throws {
        let kept = SignalState.current()
        defer { kept.restore() }

        // **再利用されえない番号で `kill` を `ESRCH` にする。** 回収した子の番号は、別のプロセスへ
        // 再利用されると無関係なプロセスへ SIGTERM が飛ぶ。pid は 99999 で巻き戻るので、それを
        // 越える番号は存在しない
        let gone: pid_t = 2_000_000_000
        try #require(kill(gone, 0) != 0 && errno == ESRCH, "存在しえない番号が在る")

        let replaced = RunCommand.installStopForwarding([SIGTERM])
        defer { RunCommand.restoreStopHandlers(replaced) }
        let handler = try #require(RunCommand.currentAction(SIGTERM).__sigaction_u.__sa_handler)

        runChildPID = gone
        errno = EBADF
        handler(SIGTERM)
        let after = errno
        runChildPID = 0

        #expect(after == EBADF, "受け口が errno を書き換えた (\(after): \(String(cString: strerror(after))))")
        #expect(runStopSignal == SIGTERM, "受け口が印を立てていない")
    }

    /// **無視で継いだ合図には受け口を置かない** — 背面 (`&`) で起こされた起動の `SIGINT` と、`nohup` の `SIGHUP` の
    /// 約束を上書きしない (子の `StopSignals.install` と同じ規則・判定も同じ `StopSignals.isIgnored`)。
    @Test("終わりの合図は、無視で継いでいなければ受けて子へ渡す", arguments: WatchCommand.stopSignals)
    func aSignalIsForwardedUnlessInheritedAsIgnored(number: Int32) {
        var ignored = sigaction()
        ignored.__sigaction_u.__sa_handler = SIG_IGN
        var standard = sigaction()
        standard.__sigaction_u.__sa_handler = SIG_DFL

        #expect(RunCommand.stopSignals(current: { _ in standard }) == WatchCommand.stopSignals)
        #expect(
            RunCommand.stopSignals(current: { $0 == number ? ignored : standard })
                == WatchCommand.stopSignals.filter { $0 != number })
    }

    /// 上の規則を、**走らせている間の受け口で**確かめる。`launch` の既定がこの規則を通らずに
    /// 合図を足すと、背面で起こした `run` が端末の Control + C で、`nohup` で起こした `run` が端末を閉じて止まる。
    ///
    /// 子は合図を介さずに落とす (道具が受けていないことを見るのが目的なので、走者へは送らない)。
    @Test("無視で継いだ合図は、走らせている間も無視のままにしておく", arguments: WatchCommand.stopSignals)
    func anIgnoredSignalStaysIgnoredWhileRunning(number: Int32) throws {
        /// 糸をまたいで結果を受け渡す箱。**触るのは子が落ちた後だけ**なので鍵は要らない。
        nonisolated final class Watcher: @unchecked Sendable {
            var failures: [String] = []
            let done = DispatchSemaphore(value: 0)
        }
        let (directory, marker, executable) = try makeSleeper()
        defer { try? FileManager.default.removeItem(at: directory) }

        let kept = SignalState.current()
        defer { kept.restore() }
        signal(number, SIG_IGN)

        let watcher = Watcher()
        Thread.detachNewThread {
            defer { watcher.done.signal() }
            guard let pid = Self.waitForPID(in: marker) else {
                watcher.failures.append("スケッチが起きない")
                return
            }
            if !StopSignals.isIgnored(RunCommand.currentAction(number)) {
                watcher.failures.append("無視で継いだ合図 \(number) に、受け口を置いた")
            }
            kill(pid, SIGTERM)
        }

        // 外から SIGTERM で落とされた子は、合図で落ちたと名乗る (道具が止めた回ではない)
        #expect(throws: CommandFailure.sketchSignalled(signal: SIGTERM)) {
            try RunCommand.launch(executable, in: directory, environment: RunCommand.childEnvironment(assetBundles: nil))
        }
        #expect(watcher.done.wait(timeout: .now() + 60) == .success, "見る糸が戻らない")
        for failure in watcher.failures { Issue.record(Comment(rawValue: failure)) }
        #expect(
            StopSignals.isIgnored(RunCommand.currentAction(number)), "走り終えた後に無視を戻していない")
    }

    // MARK: - 待つ間に割り込ませない (#1937)

    /// main の実行ループに載ったほかの仕事の代わり。**待ちの中で走ったら、そのとき見たものを残す。**
    ///
    /// 実行ループに載る仕事の実物は、駆動源 (`ScreenDisplayLink` → `SketchApplication.displayLinkFired()`
    /// → 旗 `sketchStopRequested` を読んで下ろす) と、見張りの巡回のタイマー
    /// (`WatchCommand.step` → 印 `watchStopRequested` を読む) である。どちらも合図の印を触る。
    final class Bystander {
        /// 子を待っている最中か。検査が待ちの前後で立てて下ろす。
        var waiting = false
        /// 待ちの中で走ったか。
        private(set) var ranInside = false
        /// 待ちの中で走ったときに見た宛先 (`runChildPID`)。
        private(set) var destinationSeenInside: pid_t = 0
        private var timer: Timer?

        /// 次の巡で鳴るタイマーを、main の実行ループへ載せる。鳴ると、宛先を書き換える
        /// (内側の `launch` は最後に 0 へ戻す)。**合図は送らない** — 待ちの中で走っても、
        /// 走者ごと落とさずに赤で名乗る。
        func arm() {
            let timer = Timer(timeInterval: 0, repeats: false) { _ in
                MainActor.assumeIsolated { self.fire() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        /// 鳴らなかったタイマーを畳む。**待ちの外では鳴らさない** — 後の検査の中で鳴ると、
        /// その検査の宛先を書き換える。
        func disarm() {
            timer?.invalidate()
            timer = nil
        }

        private func fire() {
            if waiting {
                ranInside = true
                destinationSeenInside = runChildPID
            }
            runChildPID = 0
        }
    }

    /// **待つ間に、ほかの仕事を入れ子で走らせない** ([#1937])。
    ///
    /// 待ちが main の実行ループを回すと、そこに載った仕事 (``Bystander`` の説明) が待ちの中で
    /// 走る。受け口・宛先を持ったまま待つ検査 (上の合図の検査) の前提が、待ちの最中に
    /// 書き換わる。ここでは、次の巡で鳴るタイマーを載せてから待ち、待ちの中で鳴らないことを見る。
    ///
    /// **main actor の待ち行列に積まれた仕事 (ほかの検査そのもの) は、`waitUntilExit()` の中でも
    /// 走らなかった** (Swift 6.4 の走者で実測・#1937)。入れ子に走るのは実行ループの仕事だけで、
    /// だからタイマーで見る。
    ///
    /// [#1937]: https://github.com/mokume-metal/mokume/issues/1937
    @Test("走らせているスケッチを待つ間に、実行ループに載ったほかの仕事が割り込んで宛先を書き換えない")
    func nothingElseRunsWhileWaitingForTheSketch() throws {
        let executable = try makeExecutable(exiting: 0, after: 0.3)
        let directory = executable.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bystander = Bystander()
        bystander.arm()
        defer { bystander.disarm() }

        bystander.waiting = true
        try RunCommand.launch(executable, in: directory, environment: RunCommand.childEnvironment(assetBundles: nil))
        bystander.waiting = false

        #expect(
            !bystander.ranInside,
            """
            launch の待ちの中でほかの仕事が走り、走らせている子の宛先 \
            (runChildPID = \(bystander.destinationSeenInside)) を書き換えた
            """)
    }

    /// 道具立て (`swift`) を待つ口も同じである。見張りの口 (`WatchCommand.run`) は、受け口を
    /// 控えてから戻すまでの間に、宣言を読む `swift` をここで待つ。
    @Test("道具立てを待つ間に、実行ループに載ったほかの仕事が割り込まない")
    func nothingElseRunsWhileWaitingForTheToolchain() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.3"]
        let bystander = Bystander()
        bystander.arm()
        defer { bystander.disarm() }

        bystander.waiting = true
        let result = try RunCommand.capture(process, capturing: false, errors: .inherit)
        bystander.waiting = false

        #expect(result.status == 0)
        #expect(!bystander.ranInside, "capture の待ちの中でほかの仕事が走った")
    }

    /// **合図で止めた回は、慣習の 128 + 番号で終わる。** スケッチの成否として 15 を返すと、
    /// 止めた側は「スケッチが自分で失敗した」と読む。
    @Test("合図で止めた回は、スケッチの失敗とは別の終わり方を名乗る")
    func aStoppedRunSaysItWasStopped() {
        #expect(CommandFailure.stopped(signal: SIGTERM).exitCode == 128 + SIGTERM)
        #expect(!CommandFailure.stopped(signal: SIGTERM).message.contains("sketch's own output"))
    }

    /// **引き継ぐのはスケッチの終了コードだけ。**
    ///
    /// 呼ぶ側が `run` に見ているのは道具の成否ではなくスケッチの成否である。組み立ての
    /// 失敗は道具自身の失敗なので、ほかの失敗と同じ 1 で終わる。
    @Test("道具自身の失敗は 1 で終わる")
    func onlyTheSketchExitCodePassesThrough() {
        #expect(CommandFailure.sketchExited(status: 3).exitCode == 3)
        #expect(CommandFailure.sketchExited(status: 130).exitCode == 130)
        #expect(CommandFailure.buildFailed(status: 3).exitCode == 1)
        #expect(CommandFailure.templatesMissing.exitCode == 1)
    }

    @Test("道具が足した失敗ではないことが、文面から読める")
    func theMessageSaysWhoseFailureItIs() {
        let message = CommandFailure.sketchExited(status: 3).message
        #expect(message.contains("3"))
        #expect(message.contains("the tool"))
    }

    /// **合図を渡すのは `run` だけである** ([#1120](https://github.com/mokume-metal/mokume/issues/1120))。
    ///
    /// 見張り (`watch`) は渡さない — 子はウィンドウを持たず、確認は道具の側が出している
    /// ([ADR-0032] 決定 1)。渡さなければ載らないので、受け取る側は「無ければ確かめない」
    /// だけで済む。
    ///
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    @Test("ウィンドウの × を確かめさせる合図は、渡したときだけ子の環境に載る")
    func theCloseSignalLandsOnlyWhenGiven() {
        #expect(RunCommand.childEnvironment([:], assetBundles: nil)[StartupReads.closeConfirmation.key] == nil)
        #expect(
            RunCommand.childEnvironment([:], stamp: "abc", reportingRate: "debug", assetBundles: nil)[
                StartupReads.closeConfirmation.key] == nil,
            "見張りが渡す組み合わせで合図が載っている")

        let carried = RunCommand.childEnvironment([:], confirmingCloseFor: "mokume run", assetBundles: nil)
        #expect(carried[StartupReads.closeConfirmation.key] == "mokume run")
    }

    /// **区画の基準は、道具と子で同じ場所を指す** (#2323 の反証)。`MOKUME_WORK_DIR` が相対
    /// パスだと、道具は自分の作業ディレクトリ (走らせた場所) から解き、子は作業ディレクトリを
    /// スケッチに替えて起こされるので環境の相対値をスケッチから解く — `MOKUME_WORK_DIR=wd
    /// mokume watch ../probe` で、道具は `<走らせた場所>/wd` を、子は `<probe>/wd` を見て、
    /// 観測も入力も黙って噛み合わなくなる。子へは道具が解いた絶対パスを渡す。
    @Test("相対の MOKUME_WORK_DIR は、道具が解いた絶対パスで子へ渡る")
    func aRelativeWorkDirectoryReachesTheChildResolved() throws {
        let key = StartupReads.workDirectory.key
        let toolSide = try #require(WorkDirectory.given(environment: [key: "wd"]))

        let environment = RunCommand.childEnvironment([key: "wd"], assetBundles: nil)
        #expect(environment[key] == toolSide.path)
        #expect(environment[key]?.hasPrefix("/") == true, "相対のまま子へ渡している")
        // 与えられていなければ、置かない (子は自分の既定に任せる)
        #expect(RunCommand.childEnvironment([:], assetBundles: nil)[key] == nil)
        #expect(RunCommand.childEnvironment([key: ""], assetBundles: nil)[key] == "", "空は与えられていない扱いのまま運ぶ")

        // 子を、道具とは別の作業ディレクトリ (スケッチ) で起こし、受け取った値を
        // その場所から解く — 子が見る区画の基準である
        let sketch = try TestScratch.directory("mokume-run-workdir")
        defer { try? FileManager.default.removeItem(at: sketch) }
        let marker = sketch.appendingPathComponent("given")
        let child = sketch.appendingPathComponent("sketch")
        try """
            #!/bin/sh
            printf '%s' "$\(key)" > '\(marker.path)'
            """.write(to: child, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: child.path)

        try RunCommand.launch(child, in: sketch, environment: environment)

        let received = try String(contentsOf: marker, encoding: .utf8)
        let childSide = URL(fileURLWithPath: received, isDirectory: true, relativeTo: sketch)
            .standardizedFileURL
        #expect(childSide.path == toolSide.standardizedFileURL.path, "子が別の区画を見る")
    }

    // MARK: - 出来上がりの置き場 (#1067)

    /// **置き場を聞くのに `swift` を 1 本起こす。** 見張りは宣言が変わるまでそれを持ち回る
    /// ので (``BuildResolver``)、渡されたら聞き直さないことがここの約束である —
    /// 聞き直すと、手元の実測で毎回 315 ms が作り直しの時間に乗る
    /// ([#1067](https://github.com/mokume-metal/mokume/issues/1067))。
    ///
    /// **`Package.swift` の無い場所で見る。** 作り直しそのものは即座に失敗するが、
    /// 置き場をどこから得たかは結果に載るので、そこだけを見れば `swift build` の完走を
    /// 待たずに済む。
    @Test("置き場を渡した回は、道具立てに聞き直さない")
    func aGivenBinPathIsUsedAsIs() throws {
        let directory = try makeEmptyDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let given = directory.appendingPathComponent("given-bin", isDirectory: true)

        let rebuilt = try RunCommand.rebuild(
            in: directory, context: testContext(), dependencies: .silent, capturing: true, binPath: given)

        #expect(rebuilt.binPath == given, "渡した置き場を使わず、道具立てに聞き直している")
    }

    /// **作り直しは、組んだ後に固定を読み直して食い違いを名乗る** (#4074)。固定を確定させるのは組み立てなので、
    /// 起動の行 (組む前) だけでは、置き場を明示した新しいスケッチや要求を上げた `Package.swift` で黙るか古い版を言う。
    /// `run`・`render`・`replay`・`bundle`・`watch` はどれもこの作り直しで組む。**組む手の中で `Package.resolved` を
    /// 書き換える** — 読む位置を組み立ての前へ動かすと、組み立てが書いた固定を読めずに赤になる。
    @Test("作り直しは組んだ後に食い違いを読み、変わったときだけ 1 度名乗る")
    func rebuildingNamesTheDependencyMismatchOnceItChanges() throws {
        let directory = try makeEmptyDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let given = directory.appendingPathComponent("given-bin", isDirectory: true)
        let resolved = directory.appendingPathComponent("Package.resolved")
        let said = SaidLines()
        let notice = DoctorCommand.MismatchNotice(tool: "0.46.0", say: { said.append($0) })
        /// 組む手。`version` を固定してから `status` で終わる (`nil` なら固定に触れない)。
        func rebuild(pinning version: String?, status: Int32 = 0) throws {
            _ = try RunCommand.rebuild(
                in: directory, context: testContext(), dependencies: notice, capturing: true, binPath: given,
                compiling: { directory, _ throws(CommandFailure) in
                    if let version {
                        try? Data(
                            #"{"pins":[{"identity":"mokume","state":{"version":"\#(version)"}}],"version":3}"#.utf8
                        ).write(to: directory.appendingPathComponent("Package.resolved"))
                    }
                    return (status, "")
                })
        }

        // 起動の行 (組む前): 固定がまだ無い (置き場を明示した新しいスケッチ)
        notice.check(in: directory)
        #expect(said.all.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: resolved.path))
        // 組み立てが 0.47.0 を固定し、コンパイルで通らなかった (解決は済んでいる)
        try rebuild(pinning: "0.47.0", status: 1)
        #expect(said.all == [DoctorCommand.dependencyLine("0.47.0", tool: "0.46.0")])
        // 同じ固定のまま作り直しても、2 度は言わない
        try rebuild(pinning: nil)
        #expect(said.all.count == 1, "\(said.all)")
        // 見張りの途中で要求を上げ、組み立てが 0.48.0 を固定し直した
        try rebuild(pinning: "0.48.0")
        #expect(said.all.last == DoctorCommand.dependencyLine("0.48.0", tool: "0.46.0"))
        #expect(said.all.count == 2, "\(said.all)")
    }

    /// **見張りの作り直しは、渡した名乗りの手で組んだ後に名乗る** (2 回目の反証・指摘 2)。導き手だけを差し替えた本物の口
    /// (``WatchSession/Hooks/live(resolver:running:dependencies:stamps:keepTime:recording:progress:assetBundles:rebuilding:)``)
    /// で作り直す。組み立ては `Package.swift` の無い場所で即座に失敗させる (失敗した回も読む)。
    @Test("見張りの作り直しは、渡した名乗りの手で食い違いを名乗る")
    func theWatcherRebuildNamesTheDependencyMismatch() async throws {
        let directory = try makeEmptyDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bin = directory.appendingPathComponent("given-bin", isDirectory: true)
        let resolver = BuildResolver(directory: directory) { _ in
            BuildResolution(context: testContext(), binPath: bin)
        }
        let line = DoctorCommand.dependencyLine("0.47.0", tool: "0.46.0")
        let said = SaidLines()
        let hooks = WatchSession.Hooks.live(
            resolver: resolver, running: RunningBuild(), dependencies: .alwaysSaying(line, to: said))

        let rebuilt = try await hooks.rebuild(directory)
        #expect(rebuilt.status != 0, "Package.swift の無い場所の組み立てが通った")
        #expect(said.all == [line])
    }

    /// 裏。**渡さなければ今までどおり聞く** — `run` と `bundle` はこちらを通る。
    ///
    /// **ここだけは宣言のあるディレクトリで見る。** Swift 6.4 の
    /// `swift build --show-bin-path` は `Package.swift` の無い場所では置き場を 1 つも
    /// 印字せずに失敗するので、空のディレクトリでは「聞いた形」そのものを作れない
    /// ([#1275](https://github.com/mokume-metal/mokume/issues/1275))。中身の無い宣言で
    /// 足りるので、作り直しの完走を待たない作りは変わらない。
    @Test("置き場を渡さなければ、道具立てに聞く")
    func anAbsentBinPathIsAskedFor() throws {
        let directory = try makeDeclaredDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let rebuilt = try RunCommand.rebuild(
            in: directory, context: testContext(), dependencies: .silent, capturing: true)

        // place を組み立てて確かめない (道具立てが並びを変えた日に黙って別の場所を指す)。
        // **このパッケージの下の `.build` であること**だけを見る
        #expect(
            rebuilt.binPath.path.contains(directory.lastPathComponent),
            "聞いた先が別のパッケージの下になっている")
        #expect(rebuilt.binPath.lastPathComponent != "given-bin")
        #expect(rebuilt.binPath.path.contains(".build"), "道具立てが答える置き場の形をしていない")
    }

    // MARK: - 作り直しが先に消すもの (#2502)

    /// 置き場 (`bin`) とその周りの、消えてはならないものを並べた木。
    ///
    /// ```
    /// <root>/
    ///   package/            Package.swift の無い場所 (作り直しは即座に失敗する)
    ///   layout/
    ///     marker.txt        bin の親にある印
    ///     victim/keep.txt   bin の隣
    ///     bin/
    ///       other.txt       bin の中の別のファイル
    ///       victim/keep.txt bin の中の別のディレクトリ (`sub/../victim` の行き先)
    ///       sub/
    /// ```
    private struct Layout {
        let root: URL
        let package: URL
        let bin: URL
        /// 消えてはならない印のファイル。
        let kept: [URL]

        init() throws {
            root = TestScratch.path("mokume-rebuild-guard", isDirectory: true)
            let layout = root.appendingPathComponent("layout", isDirectory: true)
            package = root.appendingPathComponent("package", isDirectory: true)
            bin = layout.appendingPathComponent("bin", isDirectory: true)
            let manager = FileManager.default
            for directory in [
                package, bin.appendingPathComponent("victim"), bin.appendingPathComponent("sub"),
                layout.appendingPathComponent("victim"),
            ] {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            kept = [
                layout.appendingPathComponent("marker.txt"),
                layout.appendingPathComponent("victim/keep.txt"),
                bin.appendingPathComponent("other.txt"),
                bin.appendingPathComponent("victim/keep.txt"),
            ]
            for file in kept { try "keep".write(to: file, atomically: true, encoding: .utf8) }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func rebuild(product: String) throws -> RunCommand.Rebuilt {
            try RunCommand.rebuild(
                in: package, context: testContext(product: product), dependencies: .silent, capturing: true, binPath: bin)
        }
    }

    /// **作り直しが先に消すのは、置き場の直下にある自分の前の産物 (`<product>` と
    /// `<product>.dSYM`) だけ**である。product の名前は `Package.swift` から来るが、
    /// 名前から作った場所を検めずに渡すと、`..` を含む名前は置き場の外を指す
    /// ([#2502](https://github.com/mokume-metal/mokume/issues/2502))。SwiftPM がそういう名前を
    /// 断るかには頼らない。
    @Test(
        "product の名前が置き場の外・置き場そのものを指す形でも、置き場の外と中の別のものは消えない",
        arguments: ["../victim", "..", ".", "sub/../victim", "../bin", "victim/..", "sub/.."])
    func rebuildNeverRemovesOutsideItsOwnProducts(product: String) throws {
        let layout = try Layout()
        defer { layout.remove() }

        try layout.rebuild(product: product)

        for file in layout.kept {
            #expect(
                FileManager.default.fileExists(atPath: file.path),
                "product \(product) で、消えてはならないものが消えた: \(file.path)")
        }
        #expect(FileManager.default.fileExists(atPath: layout.bin.path), "置き場そのものが消えた")
    }

    /// 陽性側。**いつもの名前は従来どおり先に消える** — 前の版が残ると「いま建ったか」を
    /// 言えない (`rebuild` の消す理由)。守りが広すぎて消さなくなっていないことを見る。
    @Test("いつもの名前なら、置き場の直下の実行ファイルと dSYM は先に消える")
    func rebuildStillRemovesItsOwnPreviousProducts() throws {
        let layout = try Layout()
        defer { layout.remove() }
        let executable = layout.bin.appendingPathComponent("Grain")
        let symbols = layout.bin.appendingPathComponent("Grain.dSYM/Contents", isDirectory: true)
        try "old".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: symbols, withIntermediateDirectories: true)

        try layout.rebuild(product: "Grain")

        #expect(!FileManager.default.fileExists(atPath: executable.path), "前の実行ファイルが残った")
        #expect(
            !FileManager.default.fileExists(
                atPath: layout.bin.appendingPathComponent("Grain.dSYM").path),
            "前の dSYM が残った")
        for file in layout.kept {
            #expect(FileManager.default.fileExists(atPath: file.path), "別のものが消えた: \(file.path)")
        }
    }

    /// **消さなくなった分、`..` などが「建った実行ファイル」として返ってはならない** (#2502 の反証)。
    /// `isExecutableFile` はディレクトリにも真を返すので、`bin/..` (= `bin` の親) や
    /// `bin/victim` (ディレクトリ) を、実在する実行ファイルとして名乗っていた。
    @Test(
        "product の名前が置き場の直下を指さない・ディレクトリを指すなら、建った実行ファイルとは言わない",
        arguments: ["../victim", "..", ".", "sub/../victim", "../bin", "victim/..", "sub/..", "victim"])
    func rebuildNeverReportsADirectoryAsBuilt(product: String) throws {
        let layout = try Layout()
        defer { layout.remove() }

        let rebuilt = try layout.rebuild(product: product)

        #expect(rebuilt.executable == nil, "product \(product) で、建ったと言っている: \(String(describing: rebuilt.executable))")
    }

    /// 「建った」と見るのは、置き場の直下にある通常のファイルで実行できるものだけ。
    @Test("建った実行ファイルは、直下の実行できる通常のファイルだけ")
    func onlyARegularExecutableFileInTheBinCountsAsBuilt() throws {
        let layout = try Layout()
        defer { layout.remove() }
        let manager = FileManager.default
        let tool = layout.bin.appendingPathComponent("Grain")
        try "binary".write(to: tool, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let plain = layout.bin.appendingPathComponent("Plain")
        try "text".write(to: plain, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plain.path)

        #expect(RunCommand.builtExecutable(named: "Grain", in: layout.bin) == tool)
        #expect(RunCommand.builtExecutable(named: "Plain", in: layout.bin) == nil, "実行できないものを建ったと言った")
        #expect(RunCommand.builtExecutable(named: "victim", in: layout.bin) == nil, "ディレクトリを建ったと言った")
        #expect(RunCommand.builtExecutable(named: "Absent", in: layout.bin) == nil)
    }

    /// **守りは、ファイルの在る・無しで結果を変えない** (#2502 の反証)。`standardizedFileURL` は
    /// 在るパスの先頭 `/private` を外し、在らないパスはそのまま返すので、`/tmp`・`/var` 配下の置き場で
    /// 行き先の無い symlink (`bin/<product>` が dangling) だけが、従来は消せたのに守りで空になった。
    @Test("/tmp 配下でも、行き先の無い symlink は前の産物として消える")
    func aDanglingLinkUnderTmpIsStillRemoved() throws {
        // `/tmp` は `/private/tmp` への symlink。`temporaryDirectory` (`/var/folders/…`) も同じ形だが、
        // 症状の出る綴りを名指しする
        let root = URL(fileURLWithPath: "/private/tmp/mokume-dangling-\(UUID().uuidString)", isDirectory: true)
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = bin.appendingPathComponent("Dang")
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: "/nonexistent-\(UUID().uuidString)")

        #expect(RunCommand.previousArtifacts(of: "Dang", in: bin).first?.lastPathComponent == "Dang")

        let package = root.appendingPathComponent("package", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        _ = try RunCommand.rebuild(
            in: package, context: testContext(product: "Dang"), dependencies: .silent, capturing: true, binPath: bin)
        #expect(
            (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil,
            "行き先の無い symlink が残った")
    }

    /// 置き場の綴りによらない: `..` を含む・symlink を通る・在る/無い。
    @Test("置き場が .. を含む綴り・symlink でも、直下の産物は前の産物として返る")
    func theBinSpellingDoesNotChangeTheAnswer() throws {
        let root = URL(fileURLWithPath: "/tmp/mokume-spell-\(UUID().uuidString)", isDirectory: true)
        let real = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(
            at: real.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let link = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: real.appendingPathComponent("bin").path)
        defer { try? FileManager.default.removeItem(at: root) }

        let spellings = [
            real.appendingPathComponent("bin"),
            URL(fileURLWithPath: root.path + "/sub/../real/bin", isDirectory: true),
            link,
            URL(fileURLWithPath: root.path + "/absent/bin", isDirectory: true),  // 在らない
            URL(fileURLWithPath: "/private" + root.path + "/real/bin", isDirectory: true),
        ]
        for bin in spellings {
            let found = RunCommand.previousArtifacts(of: "Grain", in: bin)
            #expect(found.map(\.lastPathComponent) == ["Grain", "Grain.dSYM"], "\(bin.path)")
            #expect(RunCommand.previousArtifacts(of: "../victim", in: bin).isEmpty, "\(bin.path)")
            // `..` 自身は返らない (`...dSYM` は直下の通常の名前なので返ってよい)
            #expect(
                RunCommand.previousArtifacts(of: "..", in: bin).map(\.lastPathComponent)
                    == ["...dSYM"], "\(bin.path)")
        }
    }

    // MARK: - 置き場の答えの読み方 (#2316)

    /// **終了コードを見る。** 空の出力だけを見ていた頃は、道具立てが断った回
    /// (`--show-bin-path -c Release` が usage を出して非 0 で終わる) を「Package.swift に
    /// 実行ファイルが無い」と名乗っていた ([#2316](https://github.com/mokume-metal/mokume/issues/2316))。
    /// 原因が道具立てなのに宣言を疑わせる形は、`env` の 127 で塞いだ #1157 と同類である。
    ///
    /// **答えは偽の子から取る。** `binPath(in:context:)` は `/usr/bin/env swift` を書き固めて
    /// いるので、管の配線を持つ `capture` に任意の子を渡し、その答えを同じ読み手に通す (#731)。
    @Test("置き場を聞かれた道具立てが 0 以外で終わったら、宣言ではなく道具立ての失敗として名乗る")
    func aRefusedBinPathIsTheToolchainsFailure() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "echo 'error: usage' >&2; exit 64"]
        let answer = try RunCommand.capture(process, capturing: true, errors: .discard)
        let asked = ["build", "--show-bin-path", "-c", "Release"]

        let thrown = #expect(throws: CommandFailure.self) {
            try RunCommand.binPath(from: answer, asking: asked)
        }
        #expect(
            thrown == .toolchainFailed(command: "swift build --show-bin-path -c Release", status: 64))
        let message = try #require(thrown).message
        #expect(!message.contains("Package.swift"), "道具立ての失敗なのに宣言を疑わせている: \(message)")
        #expect(message.contains("swift build --show-bin-path -c Release"), "何を打ったかを名乗っていない")
        #expect(message.contains("64"), "終了コードを名乗っていない")
        // **見張りはこの文面を記録に載せ、MCP サーバの読み手には端末の「上」が無い** (反証の指摘)。
        // 理由が流れた先と、それをもう一度読む手を言う
        #expect(!message.contains("above"), "記録の読み手に無い「上」を指している: \(message)")
        #expect(message.contains("standard error"), "理由の行き先を名乗っていない: \(message)")
    }

    /// 読み方の境目。**0 以外なら、道が印字されていても読まない** — 終了コードを見ずに
    /// 出力の有無だけで決めると、途中まで書いて断った回の道を採る。0 でも空なら答えていない。
    @Test("置き場は 0 で終わって道を答えたときだけ読み、それ以外は道具立ての失敗にする")
    func onlyAnAnsweredBinPathIsRead() throws {
        let asked = ["build", "--show-bin-path"]
        #expect(
            try RunCommand.binPath(
                from: (0, "/sketch/.build/arm64-apple-macosx/debug\n"), asking: asked)
                == URL(fileURLWithPath: "/sketch/.build/arm64-apple-macosx/debug", isDirectory: true))
        #expect(throws: CommandFailure.toolchainFailed(command: "swift build --show-bin-path", status: 1)) {
            try RunCommand.binPath(from: (1, "/sketch/.build/debug\n"), asking: asked)
        }
        #expect(throws: CommandFailure.toolchainFailed(command: "swift build --show-bin-path", status: 0)) {
            try RunCommand.binPath(from: (0, " \n"), asking: asked)
        }
    }

    /// **宣言を読めなかった理由を、宣言の不備と取り違えない** (#2483)。`dump-package` が 0 以外で
    /// 終わると、出力は JSON でないので `nil` に畳まれ、`bundle` はそれを「実行ファイルを宣言
    /// していない」(`noExecutable`) と名乗っていた。0 で終わって宣言に実行ファイルが無い回との
    /// 違いは、終了コードにしか無い。
    @Test("宣言は、0 以外で終わった回を道具立ての失敗として、0 で読めない回を読めないものとして分ける")
    func aDeclarationReadIsToldApartByHowTheToolchainAnswered() throws {
        let dump = #"{"name": "probe", "products": [{"name": "probe", "type": {"executable": null}}]}"#
        let declared = RunCommand.declaration(from: (0, dump))
        #expect(declared.package?.executableProductName == "probe")
        #expect(declared.failure == nil)

        // 0 以外 — 出力に JSON が混じっていても読まない。理由は道具立てが標準エラーで名乗っている
        let refused = RunCommand.declaration(from: (1, dump))
        #expect(refused == .unanswered(status: 1))
        #expect(refused.package == nil)
        #expect(
            refused.failure
                == .toolchainFailed(command: "swift package dump-package", status: 1))
        let message = try #require(refused.failure).message
        #expect(!message.contains("Package.swift"), "道具立ての失敗なのに宣言を疑わせている: \(message)")

        // 0 で終わったが読めない — 宣言の不備でも、道具立ての「終了コード 0」の失敗でもない
        let unreadable = RunCommand.declaration(from: (0, "not json"))
        #expect(unreadable == .unreadable)
        #expect(unreadable.package == nil)
        #expect(
            unreadable.failure == .declarationUnreadable(command: "swift package dump-package"))
        #expect(!(try #require(unreadable.failure)).message.contains("Package.swift"))

        // 0 で終わって宣言に実行ファイルが無い — 従来どおり、読めて、product が無いだけ
        let library = RunCommand.declaration(
            from: (0, #"{"name": "lib", "products": [{"name": "lib", "type": {"library": ["automatic"]}}]}"#))
        #expect(library.package != nil)
        #expect(library.package?.executableProductName == nil)
    }

    /// **作り直しの後に宣言を読み直す口は、起こせなかった失敗を `nil` に化かさない** (#2575)。
    /// 化かすと、人には「走らせるものが無い (Package.swift を見よ)」と届く。道具立てが
    /// 答えなかった回 (0 以外) は従来どおり `nil` で、読めない宣言のまま進む。
    @Test("作り直しの後の宣言の読み直しは、起こせなかった失敗を product なしに化かさない")
    func theProductReadAfterTheBuildDoesNotSwallowAFailure() throws {
        let missing = URL(
            fileURLWithPath: "/nonexistent-\(UUID().uuidString)", isDirectory: true)
        let unknown = BuildContext(configuration: nil, place: .inPackage(.unreadableManifest), product: nil)
        #expect(
            throws: CommandFailure.placeUnusable(
                tool: "swift", place: missing.path, presence: .missing)
        ) {
            try RunCommand.productAfterBuild(context: unknown, in: missing)
        }
        // 名前が分かっていれば、読み直さない (起こさないので、場所が無くても投げない)
        let known = BuildContext(
            configuration: nil, place: .inPackage(.unreadableManifest), product: "probe")
        let kept = try RunCommand.productAfterBuild(context: known, in: missing)
        #expect(kept.product == "probe")
        #expect(kept.failure == nil)
    }

    /// **`product == nil` が 3 つを混ぜない** (#2575)。宣言に実行ファイルが無い・道具立てが答えなかった・
    /// 答えが読めなかったは、人へ見せるときの名乗りが違う。作り直しの戻りは、読み直して分かった
    /// 理由を運び、`run` / `render` の `executable(from:)` がそれを投げる (「Package.swift を見よ」と
    /// 言わない)。見張りの側の名乗りは `WatchSessionTests.anUnansweredDeclarationIsNotAMissingProduct`。
    @Test("作り直しの後に宣言を読めなかった回は、読めなかった理由を運び、実行ファイルが無いとは言わない")
    func aDeclarationUnreadAfterTheBuildKeepsItsReason() throws {
        let place = URL(fileURLWithPath: "/sketch", isDirectory: true)
        let unknown = BuildContext(
            configuration: nil, place: .inPackage(.unreadableManifest), product: nil)
        func read(_ answer: RunCommand.Declaration) throws -> (product: String?, failure: CommandFailure?) {
            try RunCommand.productAfterBuild(
                context: unknown, in: place,
                declaring: { _, _ throws(CommandFailure) in answer })
        }

        let refused = try read(.unanswered(status: 1))
        #expect(refused.product == nil)
        #expect(refused.failure == .toolchainFailed(command: "swift package dump-package", status: 1))
        let garbled = try read(.unreadable)
        #expect(garbled.product == nil)
        #expect(garbled.failure == .declarationUnreadable(command: "swift package dump-package"))
        // 宣言に実行ファイルが無い (読めている) — 理由は無い。`noExecutable` に届く
        let library = try #require(
            SwiftPM.package(
                inDumpOf: #"{"name": "lib", "products": [{"name": "lib", "type": {"library": ["automatic"]}}]}"#))
        let declared = try read(.declared(library))
        #expect(declared.product == nil)
        #expect(declared.failure == nil)

        // 人へ見せる口: 理由があればそれを投げ、無ければ従来の `noExecutable`
        func rebuilt(_ failure: CommandFailure?) -> RunCommand.Rebuilt {
            RunCommand.Rebuilt(
                status: 0, output: "", executable: nil, binPath: place, product: nil,
                declarationFailure: failure)
        }
        #expect(throws: try #require(refused.failure)) {
            try RunCommand.executable(from: rebuilt(refused.failure), in: place)
        }
        #expect(throws: try #require(garbled.failure)) {
            try RunCommand.executable(from: rebuilt(garbled.failure), in: place)
        }
        #expect(throws: CommandFailure.noExecutable(path: place.path)) {
            try RunCommand.executable(from: rebuilt(nil), in: place)
        }
    }

    /// 宣言だけを置いたディレクトリ。**中身は持たない** — 置き場を答えられれば足りる。
    private func makeDeclaredDirectory() throws -> URL {
        let directory = try makeEmptyDirectory()
        try """
            // swift-tools-version: 6.2
            import PackageDescription
            let package = Package(name: "bin-path-probe", targets: [.target(name: "Probe")])
            """.write(
            to: directory.appendingPathComponent("Package.swift"), atomically: true,
            encoding: .utf8)
        return directory
    }

    private func makeEmptyDirectory() throws -> URL {
        let directory = try TestScratch.directory("mokume-binpath")
        return directory
    }

    // MARK: - 走っている作り直しを掴む (#1147)

    /// **作り直しは `swift` を何度か呼ぶ** (`--show-bin-path` → `build` → 場合により
    /// `dump-package`)。止めると決めた後に 2 本目を起こすと、それが新しく `.build` の鍵を
    /// 握って、止めたはずの作り直しが続く ([#1147](https://github.com/mokume-metal/mokume/issues/1147))。
    @Test("止めると決めた後は、次の子を起こさずに投げる")
    func aStoppedBuildLaunchesNothingMore() {
        let running = RunningBuild()
        #expect(running.stop() == nil, "何も起こしていないのに子を掴んでいる")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exit 0"]
        #expect(throws: CommandFailure.rebuildStopped) {
            try RunCommand.capture(process, capturing: true, errors: .discard, running: running)
        }
        #expect(process.processIdentifier == 0, "止めると決めた後に子を起こした")
    }

    /// **掴んだ子は、終わったら手放す。** 手放さないと、次に止める口は終わった子を返し、
    /// 呼ぶ側は居ない相手に合図を撃つことになる。
    @Test("走っている子は止める口から取り出せて、終われば手放される")
    func theRunningChildCanBeTakenOutAndStopped() throws {
        /// 糸をまたいで結果を受け渡す箱。**触るのは終わりの合図の後だけ**なので鍵は要らない。
        nonisolated final class Outcome: @unchecked Sendable {
            var status: Int32?
            let done = DispatchSemaphore(value: 0)
        }
        let marker = TestScratch.path("mokume-running-build")
        let running = RunningBuild()
        let outcome = Outcome()
        // **並行プールに載せず、専用の糸で待つ。** `Task.detached` で待たせたら、`make ci-check`
        // の並列の下でプールの糸が他の検査に塞がれ、60 秒待っても子が起きなかった (CI で実測)。
        // `Process` は閉じた中で作る (送れる値ではない)。起きたことは子が印を置いて名乗る
        //
        // **印は組み込みのリダイレクトで置き、`touch` を呼ばない。** `/bin/sh` (bash) は前面の子を
        // 待つ間に SIGINT を受けても、子が普通に終われば「子が処理した」とみなして続きを実行する。
        // `touch` が終わってから刈り取るまでのウィンドウに撃つと `exec sleep` まで進んで眠り切り、
        // 待ちの期限と同時に赤くなった — 負荷の下ほどウィンドウは広い (#1166)。子を待たなければウィンドウは無い
        Thread.detachNewThread {
            defer { outcome.done.signal() }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", ": > '\(marker.path)'; exec sleep 120"]
            outcome.status = try? RunCommand.capture(
                process, capturing: true, errors: .discard, running: running
            ).status
        }
        // **待つ側が期限を持つ** (#564)。期限は安全網で、子の寿命より短い (#4331)
        let deadline = DispatchTime.now() + 30
        while !FileManager.default.fileExists(atPath: marker.path), DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }

        let child = try #require(running.stop(), "走っている子を掴んでいない")
        child.interrupt()
        #expect(outcome.done.wait(timeout: .now() + 30) == .success, "止めた子を待つ糸が戻らない")
        // 合図で落ちた子の終了コードは `128 + 番号` (シェルの `$?` と同じ・#2315)
        #expect(outcome.status == 128 + SIGINT, "取り出した子が、止めた合図で終わっていない")
        #expect(running.stop() == nil, "終わった子を掴んだままでいる")
    }
}
