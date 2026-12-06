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
        /// `swift` は在るが、macOS の SDK が引けない。
        case sdkMissing
        /// 使えないが、文面から理由の型を決められない。
        case unrecognised
    }

    /// 聞き直した子の答え。
    nonisolated struct Answer: Equatable {
        var ending: ChildEnding
        var output: String
        var errors: String
    }

    /// 聞き直す口。起こせなかった・期限で殺したら `nil`。**検査が偽の答えを渡せる形にしてある。**
    typealias Asking = (_ executable: URL, _ arguments: [String]) -> Answer?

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

    /// 標準エラーから、人へ引く 1 行を選ぶ。知っている断片の行が先で、無ければ `error` を含む行、それも無ければ
    /// 最初の行。何も書いていなければ `nil`。
    static func quote(_ errors: String) -> String? {
        let lines = errors.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let marks = notInstalledMarks + licenseMarks + selectionMarks + sdkMarks
        return lines.first { line in marks.contains { line.contains($0) } }
            ?? lines.first { $0.contains("error") }
            ?? lines.first
    }

    /// 使えない理由の型を、標準エラーと `DEVELOPER_DIR` から選ぶ。
    ///
    /// **ライセンスと「入っていない」を先に見る** — どちらも `DEVELOPER_DIR` を直しても直らない。その次に
    /// `DEVELOPER_DIR` (立っていれば xcode-select の選択より先に効くので、向き先の直し方は届かない)。
    ///
    /// - Parameter sdk: SDK を聞いた答えか。知らない文面なら ``Unusable/sdkMissing`` にする。
    static func unusable(errors: String, developerDirectory: String?, sdk: Bool) -> Unusable {
        func says(_ marks: [String]) -> Bool { marks.contains { errors.contains($0) } }
        if says(licenseMarks) { return .licenseNotAgreed }
        if says(notInstalledMarks) { return .notInstalled }
        if let developerDirectory { return .developerDirectory(developerDirectory) }
        if says(selectionMarks) { return .selectionBroken }
        return sdk ? .sdkMissing : .unrecognised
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
    static func diagnose(asking ask: Asking, developerDirectory: String?) -> CommandFailure? {
        guard let found = ask(xcrunURL, ["--find", "swift"]) else { return nil }
        guard found.ending == .exited(0) else {
            return unavailable(found, asked: "xcrun --find swift", developerDirectory: developerDirectory, sdk: false)
        }
        if let sdk = ask(xcrunURL, ["--sdk", "macosx", "--show-sdk-path"]), sdk.ending != .exited(0) {
            return unavailable(
                sdk, asked: "xcrun --sdk macosx --show-sdk-path", developerDirectory: developerDirectory, sdk: true)
        }
        guard let version = ask(URL(fileURLWithPath: shimPath), ["--version"]), version.ending == .exited(0),
            let swift = swiftVersion(in: version.output),
            !DoctorCommand.meetsFloor(swift, floor: requiredSwiftVersion)
        else { return nil }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
            "mokume-toolchain-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard
            let dump = ask(
                URL(fileURLWithPath: shimPath), ["package", "--scratch-path", scratch.path, "dump-package"]),
            dump.ending != .exited(0), let line = tooOldLine(in: dump.errors)
        else { return nil }
        return .toolchainTooOld(said: line)
    }

    private static func unavailable(
        _ answer: Answer, asked: String, developerDirectory: String?, sdk: Bool
    ) -> CommandFailure {
        .toolchainUnavailable(
            said: quote(answer.errors) ?? "\(asked) \(answer.ending.phrase)",
            kind: unusable(errors: answer.errors, developerDirectory: developerDirectory, sdk: sdk))
    }

    /// 本物の子に聞き直す。`environment` は子 (`swift`) に渡した環境 (`nil` は親から継いだ)、`directory` は子の
    /// 作業ディレクトリ。
    static func diagnose(environment: [String: String]?, in directory: URL?) -> CommandFailure? {
        let developerDirectory = (environment ?? ProcessInfo.processInfo.environment)["DEVELOPER_DIR"]
            .flatMap { $0.isEmpty ? nil : $0 }
        return diagnose(
            asking: { executable, arguments in
                run(executable, arguments, environment: environment, in: directory)
            }, developerDirectory: developerDirectory)
    }

    /// 聞き直しの期限 (秒)。`dump-package` は 1 秒前後なので、それより十分長くする。
    static let askTimeout: TimeInterval = 30

    /// 子を起こし、標準出力と標準エラーを別々に読み切る。**待つ側が期限を持つ** — 越えたら殺して `nil`。
    /// 標準入力は継がせない (`mokume mcp` では JSON-RPC の経路である)。
    static func run(
        _ executable: URL, _ arguments: [String], environment: [String: String]?, in directory: URL?,
        timeout: TimeInterval = askTimeout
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
        do {
            try process.run()
        } catch {
            return nil
        }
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
            let pid = process.processIdentifier
            if pid > 0, process.isRunning { kill(pid, SIGKILL) }
            _ = exited.wait(until: .now() + 2)
            return nil
        }
        guard read.wait(timeout: deadline) == .success else { return nil }
        return Answer(
            ending: ChildEnding(of: process),
            output: String(decoding: outputData.withLock { $0 }, as: UTF8.self),
            errors: String(decoding: errorData.withLock { $0 }, as: UTF8.self))
    }
}
