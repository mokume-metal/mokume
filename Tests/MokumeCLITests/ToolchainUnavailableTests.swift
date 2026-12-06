// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCLI

/// Command Line Tools が使えない・古いときに、直し方を名乗るか (#4263)。
///
/// `DEVELOPER_DIR` を子の環境にだけ据えて、本物の `/usr/bin/swift` (xcrun の代理) と xcrun を
/// 通す — xcrun の文面を写した偽物ではなく、道具立てが実際に出す言葉で判定することを確かめる。
@Suite("Command Line Tools が使えないことを名乗る")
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

    // MARK: - 文面の判定 (純関数)

    /// 手元の xcrun が実際に書いた文面 (`DEVELOPER_DIR` を無い場所・Developer でない場所・ファイル・
    /// libxcrun だけ置いた場所に向けたもの) と、`libxcselect` の書式から作った文面。
    @Test(
        "xcrun / xcode-select が Command Line Tools を使えないと名乗った行を当てる",
        arguments: [
            "xcrun: error: missing DEVELOPER_DIR path: /nonexistent",
            "xcrun: error: invalid DEVELOPER_DIR path (/tmp), missing xcrun at: /tmp/usr/bin/xcrun",
            "xcrun: error: invalid active developer path (/Library/Developer/CommandLineTools), "
                + "missing xcrun at: /Library/Developer/CommandLineTools/usr/bin/xcrun",
            "xcrun: error: unable to exec Xcode native xcrun (Not a directory).",
            "swift: error: unable to find Xcode installation from active developer path \"/x\", "
                + "use xcode-select to change",
            "xcrun: error: active developer path (\"/Applications/Xcode.app/Contents/Developer\") does not exist",
            "xcode-select: note: No developer tools were found, requesting install.",
            "xcode-select: error: No developer tools were found and no install could be requested "
                + "(possibly because there is no active GUI session).",
            "xcode-select: Failed to locate 'swift', requesting installation of command line developer tools.",
            "xcrun: error: unable to find utility \"swift\", not a developer tool or in PATH",
        ])
    func toolchainUnavailabilityLinesAreRecognised(line: String) {
        #expect(Toolchain.unavailability(in: line) == line)
        // 前後に別の行があっても、当たった 1 行だけを返す
        #expect(Toolchain.unavailability(in: "warning: something\n  \(line)\nmore\n") == line)
    }

    /// **別の理由の失敗 (宣言が読めない・古い道具立て・場所) を Command Line Tools の欠けと取り違えない。**
    /// 文面が変わって当たらなくなった回も `nil` で、呼び手は変更前の名乗りに戻る。
    @Test(
        "別の理由の失敗と、知らない文面は当てない",
        arguments: [
            "",
            "error: Could not find Package.swift in this directory or any of its parent directories.",
            "error: 'probe': Invalid manifest",
            "error: package 'probe' is using Swift tools version 6.2.0 but the installed version is 6.1.0",
            "xcrun: error: something Apple says in a future release",
            "error: unable to invoke subcommand: /usr/bin/swift-frobnicate (No such file or directory)",
        ])
    func otherFailuresAreNotRecognised(text: String) {
        #expect(Toolchain.unavailability(in: text) == nil)
    }

    // MARK: - 子を起こす口 (本物の xcrun を通す)

    @Test("DEVELOPER_DIR が無い場所を指すと、run / watch の失敗が直し方を名乗る")
    func aMissingDeveloperDirectoryIsNamedWithTheFix() throws {
        let process = swiftThroughEnv(["--version"], extra: ["DEVELOPER_DIR": "/nonexistent"])
        #expect(
            throws: CommandFailure.toolchainUnavailable(
                said: "xcrun: error: missing DEVELOPER_DIR path: /nonexistent",
                developerDirectory: "/nonexistent")
        ) {
            try RunCommand.capture(process, capturing: true, errors: .discard)
        }
        let message = CommandFailure.toolchainUnavailable(
            said: "xcrun: error: missing DEVELOPER_DIR path: /nonexistent",
            developerDirectory: "/nonexistent"
        ).message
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
            Issue.record("Command Line Tools が使えないのに答えが返った")
        } catch {
            guard case .toolchainUnavailable(let said, let developerDirectory) = error else {
                Issue.record("別の失敗で名乗った: \(error)")
                return
            }
            #expect(said.contains("unable to exec Xcode native xcrun"), "\(said)")
            #expect(developerDirectory == file.path)
        }
    }

    /// `DEVELOPER_DIR` が立っていない回は、それを直せとは言わない。
    @Test("DEVELOPER_DIR が立っていなければ、直し方は xcode-select だけを名乗る")
    func withoutDeveloperDirectoryOnlyXcodeSelectIsNamed() {
        let message = CommandFailure.toolchainUnavailable(
            said: "xcode-select: note: No developer tools were found, requesting install.",
            developerDirectory: nil
        ).message
        #expect(message.contains("xcode-select --install"), "\(message)")
        #expect(message.contains("xcode-select -p"), "\(message)")
        #expect(!message.contains("DEVELOPER_DIR"), "\(message)")
    }

    /// **xcrun が在処を答える回は聞き直しても当たらない** — 宣言が読めない・ビルドの失敗は、今までどおり
    /// 終了コードで読まれる。この検査を走らせている道具立ては使えるので、本物の xcrun は在処を答える。
    @Test("xcrun が swift の在処を答える回は、Command Line Tools を疑わない")
    func aWorkingXcrunIsNotBlamed() {
        #expect(Toolchain.askXcrun(environment: nil) == nil)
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
    @Test("合図で落ちた・0 で終わった・swift でない子には、xcrun へ聞き直さない")
    func onlyAFailedSwiftIsAskedAbout() {
        var asked = 0
        func unavailability(_ arguments: [String], _ ending: ChildEnding) -> CommandFailure? {
            let process = swiftThroughEnv([], extra: [:])
            process.arguments = arguments
            return RunCommand.toolchainUnavailability(of: process, ending: ending) { _ in
                asked += 1
                return "xcrun: error: missing DEVELOPER_DIR path: /nonexistent"
            }
        }
        #expect(unavailability(["swift", "build"], .exited(0)) == nil)
        #expect(unavailability(["swift", "build"], .signalled(SIGTERM)) == nil)
        #expect(unavailability(["codesign", "-v"], .exited(1)) == nil)
        #expect(asked == 0)
        #expect(
            unavailability(["swift", "build"], .exited(1))
                == .toolchainUnavailable(
                    said: "xcrun: error: missing DEVELOPER_DIR path: /nonexistent",
                    developerDirectory: nil))
        #expect(asked == 1)
    }

    // MARK: - doctor

    @Test("doctor の Toolchain の行は、Command Line Tools が使えないことと直し方を名乗る")
    func doctorNamesTheUnavailableToolsAndTheFix() {
        let place = URL(fileURLWithPath: "/sketch", isDirectory: true)
        let said = "xcrun: error: missing DEVELOPER_DIR path: /nonexistent"
        let reading = Toolchain.read(in: place) { _ throws(CommandFailure) in
            throw .toolchainUnavailable(said: said, developerDirectory: nil)
        }
        guard case .unanswered(let reason) = reading else {
            Issue.record("答えたことになった: \(reading)")
            return
        }
        #expect(
            DoctorCommand.toolchainLine(nil, unanswered: reason)
                == "Toolchain: \(DoctorCommand.unknown) — the Xcode command line tools cannot be used "
                + "(\(said)) — `xcode-select --install` installs them, and `xcode-select -p` shows "
                + "which ones are in use")
    }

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
