// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Synchronization
import Testing

@testable import MokumeCLI

/// 道具立て (Command Line Tools・Xcode) が使えない・古いときに、理由と直し方を名乗るか (#4263)。
///
/// 本物の `/usr/bin/swift` (xcrun の代理) と xcrun を、`DEVELOPER_DIR` を子の環境にだけ据えて通す検査と、
/// 聞き直す口に偽の答えを渡して、手元で作れない状態 (道具が無い・ライセンス・SDK の欠け・古い Swift) を
/// 通す検査からなる。
@Suite("道具立てが使えない・古いことを名乗る")
struct ToolchainUnavailableTests {
    /// `env` 越しに `swift` を起こす子。環境は `PATH` を固めたうえで `extra` を足したもの。
    private func swiftThroughEnv(
        _ arguments: [String], extra: [String: String], path: String = "/usr/bin:/bin"
    ) -> Process {
        let process = Process()
        process.executableURL = RunCommand.envURL
        process.arguments = ["swift"] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = path
        environment.merge(extra) { _, new in new }
        process.environment = environment
        return process
    }

    // MARK: - 文面 (純関数)

    /// 手元の xcrun が実際に書いた文面と、`libxcselect`・`libxcrun` の書式から作った文面。
    @Test(
        "xcrun / xcode-select の文面と子の環境から、直し方を選ぶ理由の型を決める",
        arguments: [
            ("xcode-select: note: No developer tools were found, requesting install.", Toolchain.Overrides(), false,
                Toolchain.Unusable.notInstalled),
            ("xcode-select: error: No developer tools were found and no install could be requested "
                + "(possibly because there is no active GUI session).", .init(), false, .notInstalled),
            ("xcode-select: Failed to locate 'swift', requesting installation of command line developer tools.",
                .init(), false, .notInstalled),
            ("You have not agreed to the Xcode license agreements. Please run 'sudo xcodebuild -license' from "
                + "within a Terminal window to review and agree to the Xcode and Apple SDKs license.",
                .init(developerDirectory: "/Applications/Xcode.app/Contents/Developer"), false, .licenseNotAgreed),
            ("xcrun: error: missing DEVELOPER_DIR path: /nonexistent", .init(developerDirectory: "/nonexistent"), false,
                .developerDirectory("/nonexistent")),
            ("xcrun: error: invalid DEVELOPER_DIR path (/tmp), missing xcrun at: /tmp/usr/bin/xcrun",
                .init(developerDirectory: "/tmp"), false, .developerDirectory("/tmp")),
            ("xcrun: error: invalid active developer path (/Library/Developer/CommandLineTools), "
                + "missing xcrun at: /Library/Developer/CommandLineTools/usr/bin/xcrun", .init(), false, .selectionBroken),
            ("xcrun: error: active developer path (\"/Applications/Xcode.app/Contents/Developer\") does not exist",
                .init(), false, .selectionBroken),
            ("swift: error: unable to find Xcode installation from active developer path \"/x\", "
                + "use xcode-select to change", .init(), false, .selectionBroken),
            ("xcrun: error: unable to exec Xcode native xcrun (Not a directory).", .init(), false, .selectionBroken),
            ("xcrun: error: unable to find utility \"swift\", not a developer tool or in PATH", .init(), false,
                .selectionBroken),
            // 残った古い SDKROOT は「swift が無い」と言わせる (手元の実物)。向き先の直し方へ向かわせない
            ("xcrun: error: Failed to determine realpath of '/nonexistent' (errno=No such file or directory)\n"
                + "xcrun: error: unable to find utility \"swift\", not a developer tool or in PATH",
                .init(developerDirectory: "/Applications/Xcode.app/Contents/Developer", sdkRoot: "/nonexistent"), false,
                .sdkRoot("/nonexistent")),
            // 使える SDK を指す SDKROOT (`swift test` の子・Xcode のビルドの中) は、xcrun が名乗らなければ見ない
            ("xcrun: error: missing DEVELOPER_DIR path: /nonexistent",
                .init(developerDirectory: "/nonexistent", sdkRoot: "/Applications/Xcode.app/Contents/Developer/"
                    + "Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.2.sdk"), false,
                .developerDirectory("/nonexistent")),
            ("xcodebuild: error: SDK \"macosx\" cannot be located.", .init(), true,
                .sdkMissing(developerDirectory: nil)),
            // SDK だけが欠けた回は、DEVELOPER_DIR が立っていても SDK の欠けとして名乗る (DEVELOPER_DIR は添える)
            ("xcodebuild: error: SDK \"macosx\" cannot be located.", .init(developerDirectory: "/opt/dev"), true,
                .sdkMissing(developerDirectory: "/opt/dev")),
            // SDK を聞いた答えでも、向き先の欠けを名乗ったなら向き先の直し方を選ぶ
            ("xcrun: error: invalid active developer path (/x), missing xcrun at: /x/usr/bin/xcrun", .init(), true,
                .selectionBroken),
            // 知らない文面は、型を決めない (直し方は確かめ方だけになる)
            ("xcrun: error: something Apple says in a future release", .init(), false, .unrecognised),
            ("", .init(), false, .unrecognised),
        ] as [(String, Toolchain.Overrides, Bool, Toolchain.Unusable)])
    func eachMessageChoosesItsKind(
        errors: String, overrides: Toolchain.Overrides, sdk: Bool, kind: Toolchain.Unusable
    ) {
        #expect(Toolchain.unusable(errors: errors, overrides: overrides, sdk: sdk) == kind)
    }

    @Test("子の環境の上書きは、空の値を立っていないとみなす")
    func overridesIgnoreEmptyValues() {
        #expect(
            Toolchain.Overrides(environment: ["DEVELOPER_DIR": "", "SDKROOT": "/s", "TOOLCHAINS": "t", "PATH": "/usr/bin"])
                == Toolchain.Overrides(developerDirectory: nil, sdkRoot: "/s", toolchains: "t"))
    }

    @Test("引く 1 行は、知っている断片の行・error の行・最初の行の順に選ぶ")
    func theQuotedLineIsChosen() {
        // `xcrun --sdk` は xcodebuild の雑音の行を先に書く (手元の実物)
        let sdk = """
            2026-12-06 11:45:21.890 xcodebuild[82035:14287305] Writing error result bundle to /var/folders/x.xcresult
            xcodebuild: error: SDK "macosx" cannot be located.
            xcrun: error: unable to lookup item 'Path' in SDK 'macosx'
            """
        #expect(Toolchain.quote(sdk) == "xcodebuild: error: SDK \"macosx\" cannot be located.")
        #expect(Toolchain.quote("note: first\nxcrun: error: something new\n") == "xcrun: error: something new")
        #expect(Toolchain.quote("  just one line  \n") == "just one line")
        #expect(Toolchain.quote("\n \n") == nil)
        // SDKROOT の回は、その値を含む error の行を引く (人が SDKROOT に気付けるように)
        let sdkRoot = """
            xcrun: error: Failed to determine realpath of '/nonexistent' (errno=No such file or directory)
            xcrun: error: unable to find utility "swift", not a developer tool or in PATH
            """
        #expect(
            Toolchain.quote(sdkRoot, naming: "/nonexistent")
                == "xcrun: error: Failed to determine realpath of '/nonexistent' (errno=No such file or directory)")
    }

    /// **直し方は理由の型で選ぶ。** 向き先が壊れた・ライセンス・知らない回に「入れよ」と言わない。
    @Test("直し方は、理由の型ごとに選ぶ")
    func adviceFollowsTheKind() {
        func advice(_ kind: Toolchain.Unusable) -> String {
            CommandFailure.toolchainUnavailableAdvice(kind).joined(separator: "\n")
        }
        #expect(advice(.notInstalled).contains("xcode-select --install"))
        #expect(advice(.notInstalled).contains("xcode-select -p"))

        let developer = advice(.developerDirectory("/nonexistent"))
        #expect(developer.contains("DEVELOPER_DIR is set (/nonexistent)"))
        #expect(developer.contains("xcode-select -p"))
        #expect(developer.contains("xcode-select --install"))

        #expect(advice(.selectionBroken).contains("sudo xcode-select --reset"))
        #expect(advice(.selectionBroken).contains("--switch"))
        #expect(!advice(.selectionBroken).contains("--install"))

        #expect(advice(.licenseNotAgreed).contains("sudo xcodebuild -license"))
        #expect(!advice(.licenseNotAgreed).contains("--install"))

        #expect(advice(.sdkMissing(developerDirectory: nil)).contains("SDK"))
        #expect(!advice(.sdkMissing(developerDirectory: nil)).contains("--install"))
        #expect(!advice(.sdkMissing(developerDirectory: nil)).contains("DEVELOPER_DIR"))
        let sdkUnderDeveloper = advice(.sdkMissing(developerDirectory: "/opt/dev"))
        #expect(sdkUnderDeveloper.contains("SDK is missing"))
        #expect(sdkUnderDeveloper.contains("DEVELOPER_DIR is set (/opt/dev)"))

        let sdkRoot = advice(.sdkRoot("/old/MacOSX15.sdk"))
        #expect(sdkRoot.contains("SDKROOT is set (/old/MacOSX15.sdk)"))
        #expect(!sdkRoot.contains("--reset"))
        #expect(!sdkRoot.contains("--install"))

        #expect(advice(.unrecognised).contains("xcode-select -p"))
        #expect(!advice(.unrecognised).contains("--install"))
        #expect(!advice(.unrecognised).contains("--reset"))
    }

    /// **入っている版が下限に届かない断りだけを当てる。** 届いているのに断ったのは、スケッチの tools-version が
    /// 新しすぎるのであって、道具立ての更新では直らない。
    @Test(
        "SwiftPM の tools-version の断りは、入っている版が下限に届かないときだけ当てる",
        arguments: [
            ("error: 'probe': package 'probe' is using Swift tools version 6.2.0 but the installed version is 6.1.0",
                true),
            ("error: 'probe': package 'probe' is using Swift tools version 6.2.0 but the installed version is 6.1",
                true),
            ("error: 'probe': package 'probe' is using Swift tools version 6.2.0 but the installed version is 5.10.1",
                true),
            ("error: 'tv': package 'tv' is using Swift tools version 9.9.0 but the installed version is 6.4.2", false),
            ("error: 'tv': package 'tv' is using Swift tools version 9.9.0 but the installed version is 6.2.0", false),
            ("error: 'tv': package 'tv' is using Swift tools version 9.9.0 but the installed version is 6.10.0", false),
            ("error: 'probe': Invalid manifest", false),
            ("", false),
        ])
    func tooOldLinesAreThoseBelowTheFloor(line: String, tooOld: Bool) {
        #expect(Toolchain.tooOldLine(in: "warning: x\n\(line)\n") == (tooOld ? line : nil))
    }

    // MARK: - 聞き直す順 (偽の答え)

    /// 聞いたものを数え、決まった答えを返す口。
    private final class FakeAsker: @unchecked Sendable {
        var asked: [[String]] = []
        var timeouts: [TimeInterval] = []
        let answers: ([String]) -> Toolchain.Answer?

        init(_ answers: @escaping ([String]) -> Toolchain.Answer?) {
            self.answers = answers
        }

        /// - Parameters:
        ///   - deadline: 締め切り。既定は十分先。
        ///   - now: 時計。既定は本物。
        func diagnose(
            _ overrides: Toolchain.Overrides = .init(), deadline: DispatchTime = .now() + 3600,
            now: @escaping () -> DispatchTime = { DispatchTime.now() }
        ) -> CommandFailure? {
            Toolchain.diagnose(
                asking: { _, arguments, timeout in
                    self.asked.append(arguments)
                    self.timeouts.append(timeout)
                    return self.answers(arguments)
                }, overrides: overrides, deadline: deadline, now: now)
        }
    }

    private static func ok(_ output: String = "") -> Toolchain.Answer {
        Toolchain.Answer(ending: .exited(0), output: output, errors: "")
    }

    private static func failed(_ status: Int32, _ errors: String) -> Toolchain.Answer {
        Toolchain.Answer(ending: .exited(status), output: "", errors: errors)
    }

    /// **使えないかは xcrun の終了コードで決める** — 文面が一覧に無くても使えないと言う (直し方は確かめ方だけ)。
    @Test("xcrun が swift の在処を答えなければ、文面に関わらず使えないと言う")
    func aFailingXcrunIsUnusableWhateverItSays() {
        let license = "You have not agreed to the Xcode license agreements. Please run 'sudo xcodebuild -license'."
        let licensed = FakeAsker { _ in Self.failed(69, license) }
        #expect(licensed.diagnose() == .toolchainUnavailable(said: license, kind: .licenseNotAgreed))
        #expect(licensed.asked == [["--find", "swift"]])

        let silent = FakeAsker { _ in Self.failed(1, "") }
        #expect(
            silent.diagnose()
                == .toolchainUnavailable(said: "xcrun --find swift exited with code 1", kind: .unrecognised))

        let unknown = FakeAsker { _ in Self.failed(72, "xcrun: error: something Apple says in a future release") }
        #expect(
            unknown.diagnose()
                == .toolchainUnavailable(
                    said: "xcrun: error: something Apple says in a future release", kind: .unrecognised))
    }

    @Test("swift は在るが SDK が引けなければ、SDK の欠けとして使えないと言う")
    func aMissingSDKIsUnusable() {
        let asker = FakeAsker { arguments in
            arguments.first == "--find"
                ? Self.ok("/Library/Developer/CommandLineTools/usr/bin/swift\n")
                : Self.failed(1, "xcodebuild[1:2] Writing error result bundle\nxcodebuild: error: SDK \"macosx\" cannot be located.\n")
        }
        #expect(
            asker.diagnose()
                == .toolchainUnavailable(
                    said: "xcodebuild: error: SDK \"macosx\" cannot be located.", kind: .sdkMissing(developerDirectory: nil)))
        #expect(asker.asked == [["--find", "swift"], ["--sdk", "macosx", "--show-sdk-path"]])
    }

    /// 版が下限に届かず、SwiftPM が tools-version を断ったときだけ古いと言う。版が届いていれば `dump-package` を
    /// 起こさない (失敗のたびに数百 ms 足さない)。
    @Test("Swift が下限に届かず SwiftPM が tools-version を断ったときだけ、古いと言う")
    func anOldSwiftIsNamedOnlyWhenSwiftPMRefuses() {
        let line = "error: 'probe': package 'probe' is using Swift tools version 6.2.0 but the installed version is 6.1.0"
        func asker(version: String, dump: Toolchain.Answer) -> FakeAsker {
            FakeAsker { arguments in
                switch arguments.first {
                case "--version": Self.ok("Apple Swift version \(version) (swiftlang-x)\nTarget: arm64\n")
                case "package": dump
                default: Self.ok("/usr/bin/x\n")
                }
            }
        }
        let old = asker(version: "6.1.0", dump: Self.failed(1, "\(line)\n"))
        #expect(old.diagnose() == .toolchainTooOld(said: line, toolchains: nil))
        // TOOLCHAINS が古い toolchain を選んでいる回は、それを持って名乗る
        let picked = asker(version: "6.1.0", dump: Self.failed(1, "\(line)\n"))
        #expect(
            picked.diagnose(.init(toolchains: "swift-6.1-RELEASE"))
                == .toolchainTooOld(said: line, toolchains: "swift-6.1-RELEASE"))
        #expect(old.asked.last?.first == "package")
        #expect(old.asked.last?.last == "dump-package")

        // 古いが、断りは別の理由 (宣言の誤り) — 道具立てのせいにしない
        let broken = asker(version: "6.1.0", dump: Self.failed(1, "error: 'probe': Invalid manifest\n"))
        #expect(broken.diagnose() == nil)

        // 下限に届いている — dump-package を起こさない
        let current = asker(version: "6.4.2", dump: Self.failed(1, "\(line)\n"))
        #expect(current.diagnose() == nil)
        #expect(!current.asked.contains { $0.first == "package" })

        // 版が読めない — 決めつけない
        let unreadable = FakeAsker { arguments in
            arguments.first == "--version" ? Self.ok("something else\n") : Self.ok()
        }
        #expect(unreadable.diagnose() == nil)
    }

    @Test("xcrun を起こせなければ、何も決めない")
    func anUnlaunchableXcrunDecidesNothing() {
        #expect(FakeAsker { _ in nil }.diagnose() == nil)
    }

    // MARK: - 子を起こす口 (本物の xcrun・SwiftPM を通す)

    @Test("DEVELOPER_DIR が無い場所を指すと、run / watch の失敗が直し方を名乗る")
    func aMissingDeveloperDirectoryIsNamedWithTheFix() throws {
        let process = swiftThroughEnv(["--version"], extra: ["DEVELOPER_DIR": "/nonexistent"])
        let expected = CommandFailure.toolchainUnavailable(
            said: "xcrun: error: missing DEVELOPER_DIR path: /nonexistent", kind: .developerDirectory("/nonexistent"))
        #expect(throws: expected) {
            try RunCommand.capture(process, capturing: true, errors: .discard)
        }
        let message = expected.message
        #expect(message.contains("xcode-select --install"), "\(message)")
        #expect(message.contains("xcode-select -p"), "\(message)")
        #expect(message.contains("DEVELOPER_DIR is set (/nonexistent)"), "\(message)")
        #expect(!message.contains("did not answer"), "\(message)")
    }

    @Test("DEVELOPER_DIR がファイルを指しても、xcrun の言った理由で名乗る")
    func aDeveloperDirectoryThatIsAFileIsNamed() throws {
        let file = try TestScratch.directory("mokume-clt").appendingPathComponent("not-a-directory")
        try Data().write(to: file)
        let process = swiftThroughEnv(["--version"], extra: ["DEVELOPER_DIR": file.path])
        do {
            _ = try RunCommand.capture(process, capturing: true, errors: .discard)
            Issue.record("道具立てが使えないのに答えが返った")
        } catch {
            guard case .toolchainUnavailable(let said, let kind) = error else {
                Issue.record("別の失敗で名乗った: \(error)")
                return
            }
            #expect(said.contains("unable to exec Xcode native xcrun"), "\(said)")
            #expect(kind == .developerDirectory(file.path))
        }
    }

    /// `SIGINT` を受けた `swift` は、終了コードで終わることがある。**止めると決めた後の失敗を聞き直すと、掴まれない子を
    /// 起こすうえ、止めたことを道具立ての不備と名乗る** (#4302)。
    ///
    /// 走り終える前に止めた回を作るため、`DEVELOPER_DIR` の下に置いた偽の xcrun に `swift` を引き受けさせる
    /// (`/usr/bin/swift` はそこへ渡す)。聞き直しには使えないと答えるので、聞き直した回は失敗を名乗る。
    @Test("止めると決めた後に失敗した swift は、道具立てを聞き直さず終了コードで返す", arguments: [false, true])
    func aStoppedSwiftIsNotAskedAbout(stopped: Bool) async throws {
        let directory = try TestScratch.directory("mokume-clt-stopped")
        let place = { (name: String) in directory.appendingPathComponent(name) }
        let bin = place("usr/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let xcrun = bin.appendingPathComponent("xcrun")
        try """
        #!/bin/sh
        if [ "$1" != swift ]; then echo asked >> "\(place("asked").path)"; exit 1; fi
        : > "\(place("started").path)"
        while [ ! -e "\(place("go").path)" ]; do /bin/sleep 0.02; done
        exit 1
        """.write(to: xcrun, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: xcrun.path)
        let exists = { (name: String) in FileManager.default.fileExists(atPath: place(name).path) }

        let running = RunningBuild()
        let answer = Mutex<Result<Int32, CommandFailure>?>(nil)
        let child = swiftThroughEnv(["build"], extra: ["DEVELOPER_DIR": directory.path])
        // 並行プールの糸を塞がないように、専用の糸で待たせる
        Thread.detachNewThread {
            let result = Result { () throws(CommandFailure) in
                try RunCommand.capture(child, capturing: true, errors: .discard, running: running).status
            }
            answer.withLock { $0 = result }
        }
        // 待つ側が期限を持つ。時刻でなく回数で数える (main actor が塞がれていた間を、待った分に数えない)
        func reaches(_ condition: () -> Bool) async throws -> Bool {
            for _ in 0..<24_000 {
                if condition() { return true }
                try await Task.sleep(for: .milliseconds(5))
            }
            return condition()
        }
        let started = try await reaches { exists("started") }
        if stopped { #expect(running.stop() != nil) }
        try Data().write(to: place("go"))
        try #require(started, "偽の xcrun が起きなかった")
        try #require(try await reaches { answer.withLock { $0 != nil } }, "起こした口が戻らない")

        #expect(exists("asked") == !stopped)
        switch answer.withLock({ $0 }) {
        case .success(let status): #expect(stopped && status == 1, "\(status)")
        case .failure(.toolchainUnavailable): #expect(!stopped, "止めたことを、道具立ての不備と名乗った")
        case let other: Issue.record("別の終わり方をした: \(String(describing: other))")
        }
    }

    /// **道具立てが使えて古くもない回は何も決めない** — 宣言が読めない・ビルドの失敗は、今までどおり終了コードで
    /// 読まれる。この検査を走らせている道具立ては使えて、下限にも届いている。
    @Test("使える道具立てを、使えない・古いと言わない")
    func aWorkingToolchainIsNotBlamed() throws {
        let directory = try TestScratch.directory("mokume-clt-working")
        #expect(Toolchain.diagnose(environment: nil, in: directory, deadline: .now() + Toolchain.askTimeout) == nil)
    }

    /// **SwiftPM が実際に書く断りの形で、当てる関数を確かめる。** 手元の道具立ては下限より新しいので、古い道具立ての
    /// 断りは作れない — 逆向き (スケッチの tools-version が新しすぎる) の断りを本物の SwiftPM に書かせ、同じ書式の
    /// 入っている版だけを下限より古く読み替えて当たることを見る。
    @Test("本物の SwiftPM の tools-version の断りの書式で、古い道具立てだけを当てる")
    func swiftPMsRealRefusalHasTheExpectedShape() throws {
        let package = try TestScratch.directory("mokume-clt-tools-version")
        try "// swift-tools-version: 9.9\nimport PackageDescription\nlet package = Package(name: \"tv\")\n"
            .write(to: package.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let scratch = try TestScratch.directory("mokume-clt-tools-version-scratch")
        let answer = try #require(
            Toolchain.run(
                URL(fileURLWithPath: Toolchain.shimPath), ["package", "--scratch-path", scratch.path, "dump-package"],
                environment: nil, in: package))
        #expect(answer.ending != .exited(0))
        let line = try #require(
            answer.errors.split(separator: "\n").map(String.init).first {
                $0.contains("is using Swift tools version 9.9.0 but the installed version is ")
            }, "\(answer.errors)")
        // 入っている版は下限以上なので当てない
        #expect(Toolchain.tooOldLine(in: answer.errors) == nil)
        // 同じ書式で入っている版だけを古くすると当たる
        let installed = try #require(line.range(of: "the installed version is ")).upperBound
        let older = line[..<installed] + "6.1.0"
        #expect(Toolchain.tooOldLine(in: String(older)) == String(older))
    }

    /// **走った `swift` が xcrun の代理でなければ、xcrun が壊れていても聞き直さない** — 別に入れた
    /// `swift` (swiftly など) の失敗を、xcrun の向き先のせいにしない。
    @Test("PATH で先に見つかる swift が xcrun の代理でなければ、終了コードのまま返す")
    func anotherSwiftsFailureIsReturned() throws {
        let directory = try TestScratch.directory("mokume-clt-other-swift")
        let swift = directory.appendingPathComponent("swift")
        try "#!/bin/sh\nexit 1\n".write(to: swift, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swift.path)
        let process = swiftThroughEnv(
            ["--version"], extra: ["DEVELOPER_DIR": "/nonexistent"],
            path: "\(directory.path):/usr/bin:/bin")

        let result = try RunCommand.capture(process, capturing: true, errors: .discard)

        #expect(result.status == 1)
        #expect(
            !Toolchain.pathFindsXcrunShim(environment: ["PATH": "\(directory.path):/usr/bin"], in: nil))
        #expect(Toolchain.pathFindsXcrunShim(environment: ["PATH": "/usr/bin:\(directory.path)"], in: nil))
        // `PATH` が立っていなければ `env` と同じく `/usr/bin:/bin` を引く
        #expect(Toolchain.pathFindsXcrunShim(environment: [:], in: nil))
    }

    /// 聞き直すのは `env` 越しの `swift` が自分で 0 以外で終わったときだけ。聞く口を差し替えて、
    /// 聞いたかどうかを数える。
    @Test("合図で落ちた・0 で終わった・swift でない子には、聞き直さない")
    func onlyAFailedSwiftIsAskedAbout() {
        var asked = 0
        let unusable = CommandFailure.toolchainUnavailable(
            said: "xcrun: error: missing DEVELOPER_DIR path: /nonexistent", kind: .unrecognised)
        func failure(_ arguments: [String], _ ending: ChildEnding) -> CommandFailure? {
            let process = swiftThroughEnv([], extra: [:])
            process.arguments = arguments
            return RunCommand.toolchainFailure(of: process, ending: ending) { _, _, _ in
                asked += 1
                return unusable
            }
        }
        #expect(failure(["swift", "build"], .exited(0)) == nil)
        #expect(failure(["swift", "build"], .signalled(SIGTERM)) == nil)
        #expect(failure(["codesign", "-v"], .exited(1)) == nil)
        #expect(asked == 0)
        #expect(failure(["swift", "build"], .exited(1)) == unusable)
        #expect(asked == 1)
    }

    /// **残った古い `SDKROOT` を、向き先の壊れと取り違えない** (本物の xcrun を通す)。
    @Test("SDKROOT が無い SDK を指すと、SDKROOT を直すよう名乗る")
    func aStaleSDKRootIsNamed() throws {
        let process = swiftThroughEnv(["--version"], extra: ["SDKROOT": "/nonexistent"])
        do {
            _ = try RunCommand.capture(process, capturing: true, errors: .discard)
            Issue.record("道具立てが使えないのに答えが返った")
        } catch {
            guard case .toolchainUnavailable(let said, let kind) = error else {
                Issue.record("別の失敗で名乗った: \(error)")
                return
            }
            #expect(kind == .sdkRoot("/nonexistent"))
            #expect(said.contains("/nonexistent"), "\(said)")
            #expect(error.message.contains("SDKROOT is set (/nonexistent)"), "\(error.message)")
            #expect(!error.message.contains("--reset"), "\(error.message)")
        }
    }

    /// **作り直しの記録 (掴んで混ぜた出力) は捨てない。** 道具立ての理由を後ろに足し、元の終了コードを返す。
    @Test("作り直しの記録には、元の出力と終了コードを残したうえで道具立ての理由を足す")
    func theRebuildRecordKeepsTheOriginalOutput() throws {
        let process = swiftThroughEnv(["--version"], extra: ["DEVELOPER_DIR": "/nonexistent"])
        let result = try RunCommand.capture(process, capturing: true, errors: .merge)
        #expect(result.status == 1)
        let lines = result.output.split(separator: "\n").map(String.init)
        // 子 (xcrun の代理) が書いた行が先に残り、後ろに名乗りが続く
        #expect(lines.first == "xcrun: error: missing DEVELOPER_DIR path: /nonexistent", "\(result.output)")
        #expect(
            lines.dropFirst().first
                == "\(CommandFailure.toolchainUnavailableHead): xcrun: error: missing DEVELOPER_DIR path: /nonexistent",
            "\(result.output)")
        // 混ぜない形では、今までどおり投げる
        #expect(throws: CommandFailure.self) {
            try RunCommand.capture(
                swiftThroughEnv(["--version"], extra: ["DEVELOPER_DIR": "/nonexistent"]), capturing: true,
                errors: .discard)
        }
    }

    /// **聞き直しは呼び手の締め切りを越えない。** 時計を差し替えて、子を起こすたびに 10 秒進める。締め切りは 15 秒
    /// 先なので、2 本目には残りの 5 秒だけを許し、3 本目は起こさずに何も決めない。
    @Test("聞き直しは締め切りの残りだけを子に許し、過ぎたら次の子を起こさない")
    func diagnosisStopsAtTheDeadline() {
        let start = DispatchTime(uptimeNanoseconds: 1_000_000_000_000)
        var clock = start
        let asker = FakeAsker { arguments in
            clock = clock + 10
            return arguments.first == "--version"
                ? Self.ok("Apple Swift version 6.1.0 (swiftlang-x)\n") : Self.ok("/usr/bin/x\n")
        }
        #expect(asker.diagnose(deadline: start + 15, now: { clock }) == nil)
        #expect(asker.asked == [["--find", "swift"], ["--sdk", "macosx", "--show-sdk-path"]])
        #expect(asker.timeouts == [15, 5])

        // 締め切りを既に過ぎていれば、1 本も起こさない
        let late = FakeAsker { _ in Self.failed(1, "xcrun: error: missing DEVELOPER_DIR path: /x") }
        #expect(late.diagnose(deadline: start, now: { start }) == nil)
        #expect(late.asked.isEmpty)
    }

    // MARK: - doctor と、宣言を読む口

    @Test("doctor の Toolchain の行は、道具立てが使えないことと直し方を名乗る")
    func doctorNamesTheUnavailableToolsAndTheFix() {
        let place = URL(fileURLWithPath: "/sketch", isDirectory: true)
        let said = "xcode-select: note: No developer tools were found, requesting install."
        let reading = Toolchain.read(in: place) { _ throws(CommandFailure) in
            throw .toolchainUnavailable(said: said, kind: .notInstalled)
        }
        guard case .unanswered(let reason) = reading else {
            Issue.record("答えたことになった: \(reading)")
            return
        }
        #expect(
            DoctorCommand.toolchainLine(nil, unanswered: reason)
                == "Toolchain: \(DoctorCommand.unknown) — the developer tools that provide swift cannot be used "
                + "(\(said)) — `xcode-select --install` installs the Command Line Tools, and `xcode-select -p` "
                + "shows which ones are in use")
    }

    @Test("古い道具立ての失敗は、Swift と Command Line Tools の下限と更新の仕方を名乗る")
    func anOldToolchainNamesTheFloor() {
        let line = "error: 'probe': package 'probe' is using Swift tools version 6.2.0 but the installed version is 6.1.0"
        let message = CommandFailure.toolchainTooOld(said: line, toolchains: nil).message
        #expect(message.contains(line))
        #expect(message.contains("Swift 6.2 / Command Line Tools 26 or newer"), "\(message)")
        #expect(message.contains("softwareupdate --list"), "\(message)")
        #expect(!message.contains("did not answer"), "\(message)")
        #expect(!message.contains("TOOLCHAINS"), "\(message)")
        // TOOLCHAINS が選んでいるなら、それを先に言う (Command Line Tools を更新しても直らない)
        let picked = CommandFailure.toolchainTooOld(said: line, toolchains: "swift-6.1-RELEASE").message
            .split(separator: "\n").map(String.init)
        #expect(picked.count == 3, "\(picked)")
        #expect(picked.dropFirst().first?.hasPrefix("TOOLCHAINS is set (swift-6.1-RELEASE)") == true, "\(picked)")
    }

    /// `doctor`・MCP が依存を名乗るときに起こす `dump-package` (``DependencyVersion``) も、道具立てが使えない回は
    /// 「Package.swift が読めない」とだけ言わず、理由と直し方を名乗る。
    @Test("宣言を読む口も、道具立てが使えない理由を名乗る")
    func theDeclarationReaderNamesTheUnavailableTools() throws {
        let sketch = try TestScratch.directory("mokume-clt-declaration")
        try "// swift-tools-version: 6.2\nimport PackageDescription\nlet package = Package(name: \"x\")\n"
            .write(to: sketch.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let provider = DependencyVersion.declaredProvider(forPackageAt: sketch) { scratch in
            swiftThroughEnv(
                ["package", "--scratch-path", scratch.path, "dump-package"],
                extra: ["DEVELOPER_DIR": "/nonexistent"])
        }
        guard case .unread(let toolchain?) = provider else {
            Issue.record("理由を持たずに読めなかった: \(provider)")
            return
        }
        #expect(toolchain.contains("missing DEVELOPER_DIR path: /nonexistent"), "\(toolchain)")
        let text = DependencyVersion.explanation(of: .declarationUnread(toolchain: toolchain), naming: false)
        #expect(text.contains("could not be read, because the developer tools that provide swift cannot be used"))
        #expect(text.contains("DEVELOPER_DIR is set (/nonexistent)"), "\(text)")
    }

    // MARK: - 下限

    @Test(
        "doctor の Toolchain の行は、Swift の版が下限を満たすかを macOS の行と同じ形で名乗る",
        arguments: [
            ("Apple Swift version 6.1 (swiftlang-6.1.0.110.21 clang-1700.0.13.3)", false),
            ("Apple Swift version 6.1.2 (swiftlang-6.1.2.1.2 clang-1700.0.13.5)", false),
            ("Apple Swift version 6.2 (swiftlang-6.2.0.19.9 clang-1700.3.19.1)", true),
            ("Apple Swift version 6.3.3 (swiftlang-6.3.3.1.3 clang-2000.0.0.0)", true),
            ("Apple Swift version 6.10 (swiftlang-6.10.0.0.1 clang-9999.0.0.0)", true),
            ("swift-driver version: 1.120.5 Apple Swift version 5.10 (swiftlang-5.10.0.13 clang-1500.3.9.4)", false),
        ])
    func doctorJudgesTheSwiftFloor(version: String, meets: Bool) {
        let line = DoctorCommand.toolchainLine(version)
        #expect(
            line
                == (meets
                    ? "Toolchain: \(version) (meets the Swift 6.2 floor)"
                    : "Toolchain: \(version) (below the floor — mokume needs Swift 6.2 / "
                        + "Command Line Tools 26 or newer)"))
    }

    /// 読めない名乗りには判定を足さない (読めないものは名乗らない)。
    @Test("Swift の版が読めない名乗りには、下限の判定を足さない")
    func anUnreadableVersionIsNotJudged() {
        #expect(DoctorCommand.toolchainLine("Swift something") == "Toolchain: Swift something")
        #expect(Toolchain.swiftVersion(in: "Apple Swift version (dev)") == nil)
        #expect(Toolchain.swiftVersion(in: "Apple Swift version 6.3.") == "6.3")
    }

    /// 下限は、本体が名乗る `swift-tools-version` と同じでなければならない — ずれると doctor が満たすと言った
    /// 道具立てで、本体が組めない。
    @Test("下限の Swift の版は、本体の Package.swift の swift-tools-version と同じ")
    func theFloorMatchesTheLibrary() throws {
        let manifest = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Package.swift")
        let first = try String(contentsOf: manifest, encoding: .utf8).split(separator: "\n").first.map(String.init)
        #expect(first == "// swift-tools-version: \(Toolchain.requiredSwiftVersion)")
    }

    /// 下限は、ひな形が名乗る `swift-tools-version` と同じでなければならない — ずれると doctor が
    /// 満たすと言った道具立てで、作ったばかりのスケッチが組めない。
    @Test("下限の Swift の版は、ひな形の swift-tools-version と同じ")
    func theFloorMatchesTheTemplate() throws {
        let template = try String(
            contentsOf: Templates.directory().appendingPathComponent("Package.swift.template"),
            encoding: .utf8)
        let first = template.split(separator: "\n").first.map(String.init)
        #expect(first == "// swift-tools-version: \(Toolchain.requiredSwiftVersion)")
    }
}
