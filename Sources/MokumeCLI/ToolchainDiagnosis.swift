// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization
import mokume

/// `swift` (xcrun の代理) が答えなかったときに、道具立てそのものが使えない・古いのかを確かめる (#4263)。
///
/// macOS の `/usr/bin/swift` は xcrun の代理で、Command Line Tools が無い・向き先が壊れている・ライセンスに
/// 同意していない回は `env` の 127 にならず、0 以外で終わる。子の標準エラーは呼び手の行き先へ流すので、
/// **子が終わった後に、同じ環境で xcrun と `swift` に聞き直す**。
///
/// **使えないかどうかは xcrun の終了コードで決める。** 文面は引用と、直し方を選ぶこと (``Unusable``) にだけ使う —
/// 文面が変わっても、直し方が「`xcode-select -p` で確かめる」に戻るだけで、誤った直し方は言わない。
nonisolated extension Toolchain {
    /// 道具立てが使えない理由の型。**直し方はこれで選ぶ** (``CommandFailure/toolchainUnavailableAdvice(_:)``)。
    nonisolated enum Unusable: Equatable {
        /// 開発者の道具が入っていない (xcode-select が入れるよう求めた)。
        case notInstalled
        /// `DEVELOPER_DIR` が立っていて、xcode-select の選択より先に効いている。値はその中身。
        case developerDirectory(String)
        /// xcode-select の向き先が壊れている (消えた Xcode・中身の欠けた場所)。
        case selectionBroken
        /// Xcode のライセンスに同意していない。
        case licenseNotAgreed
        /// `swift` は在るが、macOS の SDK が引けない。値は立っていた `DEVELOPER_DIR` (SDK はそこから引かれる)。
        case sdkMissing(developerDirectory: String?)
        /// `SDKROOT` が立っていて、xcrun がその値を名乗って失敗した。値はその中身。**どの型より先に見る** —
        /// 残った古い `SDKROOT` は xcrun に「swift が無い」と言わせ、向き先の直し方へ人を向かわせる。
        case sdkRoot(String)
        /// 使えないが、文面から理由の型を決められない。
        case unrecognised
    }

    /// 聞き直した子の答え。
    nonisolated struct Answer: Equatable {
        var ending: ChildEnding
        var output: String
        var errors: String
    }

    /// 聞き直す口。`timeout` はその子に許す秒数 (呼び手の締め切りまでの残り)。起こせなかった・期限で殺したら `nil`。
    /// **検査が偽の答えを渡せる形にしてある。**
    typealias Asking = (_ executable: URL, _ arguments: [String], _ timeout: TimeInterval) -> Answer?

    /// 子の環境のうち、xcode-select の選択より先に効く上書き。空の値は立っていないとみなす。
    nonisolated struct Overrides: Equatable {
        var developerDirectory: String?
        var sdkRoot: String?
        var toolchains: String?

        init(developerDirectory: String? = nil, sdkRoot: String? = nil, toolchains: String? = nil) {
            self.developerDirectory = developerDirectory
            self.sdkRoot = sdkRoot
            self.toolchains = toolchains
        }

        init(environment: [String: String]) {
            func value(_ key: String) -> String? { environment[key].flatMap { $0.isEmpty ? nil : $0 } }
            self.init(
                developerDirectory: value("DEVELOPER_DIR"), sdkRoot: value("SDKROOT"), toolchains: value("TOOLCHAINS"))
        }
    }

    // MARK: 文面

    /// 開発者の道具が入っていないと名乗る断片 (`libxcselect`)。
    /// `xcode-select: note: No developer tools were found, requesting install.` と、その error の形・
    /// `xcode-select: Failed to locate '%s', requesting installation of command line developer tools.`
    static let notInstalledMarks = [
        "No developer tools were found",
        "requesting installation of command line developer tools",
    ]

    /// ライセンスに同意していないと名乗る断片 (`… agreed to the Xcode license agreements … sudo xcodebuild -license …`)。
    static let licenseMarks = ["xcodebuild -license", "license agreement"]

    /// xcode-select の向き先 (または `DEVELOPER_DIR`) が壊れていると名乗る断片 (`libxcselect`・`libxcrun`):
    ///
    /// - `xcrun: error: missing DEVELOPER_DIR path: %s`
    /// - `xcrun: error: invalid %s path (%s), missing xcrun at: %s` (`%s` は `DEVELOPER_DIR` か `active developer`)
    /// - `xcrun: error: active developer path ("%s") %s`
    /// - `xcrun: error: unable to exec Xcode native xcrun (%s).`
    /// - `%s: error: unable to find Xcode installation from active developer path "%s", use xcode-select to change`
    /// - `%s: error: unable to find utility "swift", not a developer tool or in PATH`
    static let selectionMarks = [
        "missing DEVELOPER_DIR path",
        ", missing xcrun at: ",
        "active developer path",
        "unable to exec Xcode native xcrun",
        "unable to find utility \"swift\"",
    ]

    /// SDK が引けないと名乗る断片 (`xcodebuild: error: SDK "macosx" cannot be located.`・
    /// `xcrun: error: unable to lookup item 'Path' in SDK 'macosx'`)。
    static let sdkMarks = ["cannot be located", "unable to lookup item 'Path' in SDK"]

    /// 標準エラーから、人へ引く 1 行を選ぶ。`naming` (`SDKROOT` の値など) を含む `error` の行が先で、次に知っている
    /// 断片の行、無ければ `error` を含む行、それも無ければ最初の行。何も書いていなければ `nil`。
    static func quote(_ errors: String, naming value: String? = nil) -> String? {
        let lines = errors.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let marks = notInstalledMarks + licenseMarks + selectionMarks + sdkMarks
        if let value, let named = lines.first(where: { $0.contains(value) && $0.contains("error") }) { return named }
        return lines.first { line in marks.contains { line.contains($0) } }
            ?? lines.first { $0.contains("error") }
            ?? lines.first
    }

    /// 使えない理由の型を、標準エラーと子の環境の上書き (``Overrides``) から選ぶ。
    ///
    /// **xcrun が `SDKROOT` の値を名乗ったら、それを最初に見る** (残った古い `SDKROOT` は xcrun に「swift が無い」と
    /// 言わせ、向き先とは無関係)。値を名乗らない失敗では見ない — `SDKROOT` は使える SDK を指して立っていることが多い
    /// (`swift test` の子・Xcode のビルドの中)。次に
    /// ライセンスと「入っていない」 — どちらも `DEVELOPER_DIR` を直しても直らない。その次に `DEVELOPER_DIR`
    /// (立っていれば xcode-select の選択より先に効くので、向き先の直し方は届かない)。
    ///
    /// - Parameter sdk: SDK を聞いた答えか。`swift` は見つかっているので、向き先の文面が無ければ SDK の欠けとし、
    ///   `DEVELOPER_DIR` が立っていてもその型にはしない (SDK の欠けに添えて名乗る)。
    static func unusable(errors: String, overrides: Overrides, sdk: Bool) -> Unusable {
        func says(_ marks: [String]) -> Bool { marks.contains { errors.contains($0) } }
        if let sdkRoot = overrides.sdkRoot, errors.contains(sdkRoot) { return .sdkRoot(sdkRoot) }
        if says(licenseMarks) { return .licenseNotAgreed }
        if says(notInstalledMarks) { return .notInstalled }
        if sdk {
            if overrides.developerDirectory == nil, says(selectionMarks) { return .selectionBroken }
            return .sdkMissing(developerDirectory: overrides.developerDirectory)
        }
        if let developerDirectory = overrides.developerDirectory { return .developerDirectory(developerDirectory) }
        if says(selectionMarks) { return .selectionBroken }
        return .unrecognised
    }

    /// SwiftPM が宣言の tools-version を断った行 (`… is using Swift tools version 6.2.0 but the installed version
    /// is 6.1.0`) のうち、**入っている版が下限 (``requiredSwiftVersion``) に届かないもの**。無ければ `nil`。
    ///
    /// 入っている版が下限以上なら、スケッチの tools-version が道具立てより新しいのであって、道具立てが古いのではない。
    static func tooOldLine(in errors: String) -> String? {
        let marker = " but the installed version is "
        for raw in errors.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.contains("is using Swift tools version "),
                let range = line.range(of: marker)
            else { continue }
            let installed = line[range.upperBound...].prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
            guard installed.first?.isNumber == true else { continue }
            if !DoctorCommand.meetsFloor(String(installed), floor: requiredSwiftVersion) { return line }
        }
        return nil
    }

    // MARK: 聞き直す

    /// 聞き直して、道具立てが使えない・古いことを名乗る失敗を返す。**そうでなければ `nil`** で、呼び手は終了コードで
    /// 今までどおり読む (宣言が読めない・ビルドの失敗)。
    ///
    /// 1. `xcrun --find swift` が 0 以外で終わった → 使えない
    /// 2. `xcrun --sdk macosx --show-sdk-path` が 0 以外で終わった → 使えない (SDK の欠け)
    /// 3. `swift --version` が下限に届かず、`dump-package` が tools-version を断った → 古い
    ///
    /// 3 の `dump-package` は、版が下限に届かないときだけ起こす (使い捨ての置き場で。`.build` の錠を取らない)。
    ///
    /// **呼び手の締め切り (`deadline`) を越えない。** 子にはそれぞれ残りの時間だけを許し、締め切りを過ぎたら次の子を
    /// 起こさずに `nil` を返す (何も決めない)。
    ///
    /// - Parameter now: いまの時刻。**検査が時計を進めるために渡せる形にしてある。**
    static func diagnose(
        asking ask: Asking, overrides: Overrides, deadline: DispatchTime,
        now: () -> DispatchTime = { DispatchTime.now() }
    ) -> CommandFailure? {
        func within(_ executable: URL, _ arguments: [String]) -> Answer? {
            let current = now()
            guard current < deadline else { return nil }
            let remaining = TimeInterval(deadline.uptimeNanoseconds - current.uptimeNanoseconds) / 1_000_000_000
            return ask(executable, arguments, min(askTimeout, remaining))
        }
        guard let found = within(xcrunURL, ["--find", "swift"]) else { return nil }
        guard found.ending == .exited(0) else {
            return unavailable(found, asked: "xcrun --find swift", overrides: overrides, sdk: false)
        }
        if let sdk = within(xcrunURL, ["--sdk", "macosx", "--show-sdk-path"]), sdk.ending != .exited(0) {
            return unavailable(sdk, asked: "xcrun --sdk macosx --show-sdk-path", overrides: overrides, sdk: true)
        }
        guard let version = within(URL(fileURLWithPath: shimPath), ["--version"]), version.ending == .exited(0),
            let swift = swiftVersion(in: version.output),
            !DoctorCommand.meetsFloor(swift, floor: requiredSwiftVersion)
        else { return nil }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
            "mokume-toolchain-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard
            let dump = within(
                URL(fileURLWithPath: shimPath), ["package", "--scratch-path", scratch.path, "dump-package"]),
            dump.ending != .exited(0), let line = tooOldLine(in: dump.errors)
        else { return nil }
        return .toolchainTooOld(said: line, toolchains: overrides.toolchains)
    }

    private static func unavailable(
        _ answer: Answer, asked: String, overrides: Overrides, sdk: Bool
    ) -> CommandFailure {
        let kind = unusable(errors: answer.errors, overrides: overrides, sdk: sdk)
        let naming: String? = if case .sdkRoot(let value) = kind { value } else { nil }
        return .toolchainUnavailable(
            said: quote(answer.errors, naming: naming) ?? "\(asked) \(answer.ending.phrase)", kind: kind)
    }

    /// 本物の子に聞き直す。`environment` は子 (`swift`) に渡した環境 (`nil` は親から継いだ)、`directory` は子の
    /// 作業ディレクトリ、`deadline` は呼び手の締め切り、`running` は起こした子を掴む先。
    static func diagnose(
        environment: [String: String]?, in directory: URL?, deadline: DispatchTime, running: RunningBuild? = nil
    ) -> CommandFailure? {
        diagnose(
            asking: { executable, arguments, timeout in
                run(
                    executable, arguments, environment: environment, in: directory, timeout: timeout,
                    running: running)
            }, overrides: Overrides(environment: environment ?? ProcessInfo.processInfo.environment),
            deadline: deadline)
    }

    /// 聞き直しの期限 (秒)。`dump-package` は 1 秒前後なので、それより十分長くする。
    static let askTimeout: TimeInterval = 30

    /// 子を起こし、標準出力と標準エラーを別々に読み切る。**待つ側が期限を持つ** — 越えたら殺して `nil`。
    /// 標準入力は継がせない (`mokume mcp` では JSON-RPC の経路である)。
    ///
    /// - Parameter running: 起こした子を外から止められるように掴む先 (``RunningBuild``)。止めると決めた後は起こさず、
    ///   止めた子の答えも読まずに `nil` — 止めた合図で落ちたことを、道具立てが使えないと読まない。
    static func run(
        _ executable: URL, _ arguments: [String], environment: [String: String]?, in directory: URL?,
        timeout: TimeInterval = askTimeout, running: RunningBuild? = nil
    ) -> Answer? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = directory }
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        let deadline = DispatchTime.now() + timeout
        let exited = ExitWait(for: process)
        let running = running ?? EarlyStop.running
        do {
            if let running {
                guard try running.launch(process) else { return nil }
            } else {
                try process.run()
            }
        } catch {
            return nil
        }
        defer { running?.finished() }
        // **2 本の管を別の糸で読む。** 片方を読み切るまで待つと、もう片方が埋まった子が書けずに止まる
        let read = DispatchGroup()
        let outputData = Mutex(Data())
        let errorData = Mutex(Data())
        let outputReader = output.fileHandleForReading
        let errorReader = errors.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async(group: read) {
            let data = outputReader.readDataToEndOfFile()
            outputData.withLock { $0 = data }
        }
        DispatchQueue.global(qos: .userInitiated).async(group: read) {
            let data = errorReader.readDataToEndOfFile()
            errorData.withLock { $0 = data }
        }
        guard exited.wait(until: deadline) else {
            // 子孫ごと落とす (``BundleCommand/ask(_:timeout:running:)`` と同じ・#4241)
            let pid = process.processIdentifier
            let grace = DispatchTime.now() + 2
            if pid > 0, process.isRunning { ProcessTree.kill(pid, waitingUntil: grace) }
            _ = exited.wait(until: grace)
            return nil
        }
        guard read.wait(timeout: deadline) == .success, running?.isStopped != true else { return nil }
        return Answer(
            ending: ChildEnding(of: process),
            output: String(decoding: outputData.withLock { $0 }, as: UTF8.self),
            errors: String(decoding: errorData.withLock { $0 }, as: UTF8.self))
    }
}
