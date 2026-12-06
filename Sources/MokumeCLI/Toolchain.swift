// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import mokume

/// 道具立て (Swift) の名乗り。
///
/// ## なぜ切り分けの口から出したのか
///
/// 読み手が 2 つになった。**切り分けの口**は人へ見せるために読み、**ビルドの置き場**は
/// 鍵の一部にするために読む — 置き場の 55% (モジュールキャッシュと prebuilt) は
/// 道具立ての産物なので、版が動いたものを同じ部屋へ入れると硬い失敗になる
/// ([ADR-0037])。
///
/// 別々に読むと、片方が読み方を変えた日にもう片方が追随しない。**綴りはここ 1 箇所。**
///
/// [ADR-0037]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0037-shared-build-directory.md
///
/// **main actor には置かない。** 見張りの作り直しは巡回とは別の糸から進むので、
/// そこから辿るものが隔離されていると待ちが main actor へ戻ってしまう
/// ([#1067](https://github.com/mokume-metal/mokume/issues/1067)・ADR-0010 決定 4)。
nonisolated enum Toolchain {
    /// 道具立てに聞いた結果。
    ///
    /// **聞いて答えなかった理由を捨てない** (#2522)。`doctor` が「could not launch swift」の
    /// 1 文しか持たなかった頃は、`swift` が `PATH` に無い回も、入れない場所で起こせなかった回も、
    /// 0 以外で終わった回も同じ文になり、人を Xcode の入れ直しへ向かわせていた。
    nonisolated enum Reading: Equatable {
        /// 名乗り 1 行 (`swift-driver version: …` など)。
        case version(String)
        /// 答えなかった。`reason` は人へ見せる 1 行で、**何が起きたかだけを言う**。
        case unanswered(reason: String)
    }

    /// 道具立てに聞いて、名乗りか、答えなかった理由を返す。**投げない。**
    ///
    /// 起こせなかった失敗は、子を起こす口が読み分けたもの (``RunCommand/launchFailure(of:error:executableMissing:)``・
    /// `env` 越しの 127) をそのまま理由にする。ここで読み替えない。
    ///
    /// - Parameter ask: 聞く口。**検査から偽の答え・失敗を渡せる形にしてある** — 聞く側は
    ///   `/usr/bin/env swift` を書き固めている (`PATH` を差し替えずに、127 の回を通すため)。
    static func read(
        in directory: URL,
        asking ask: (URL) throws(CommandFailure) -> (status: Int32, output: String) = {
            directory throws(CommandFailure) in
            try RunCommand.swift(["--version"], in: directory, capturing: true, errors: .discard)
        }
    ) -> Reading {
        let result: (status: Int32, output: String)
        do throws(CommandFailure) {
            result = try ask(directory)
        } catch {
            return .unanswered(reason: reason(for: error))
        }
        guard result.status == 0 else {
            return .unanswered(reason: "swift --version exited with code \(result.status)")
        }
        let first = result.output.split(separator: "\n").first.map(String.init)
        guard let trimmed = first?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else {
            return .unanswered(reason: "swift --version printed nothing")
        }
        return .version(trimmed)
    }

    /// 起こせなかった失敗を、道具立てを聞けなかった理由の 1 行にする。
    ///
    /// **`swift` が無いことと、無いとは言えないことを混ぜない。** 無いと言うのは
    /// ``CommandFailure/toolchainMissing(_:)`` (`env` が 127 で終わった) だけで、場所が使えない・
    /// OS の事情で起こせない回は、その理由を名乗る。Command Line Tools を使えないと言うのは、xcrun が
    /// そう名乗った回 (``CommandFailure/toolchainUnavailable(said:developerDirectory:)``) だけである。
    static func reason(for failure: CommandFailure) -> String {
        switch failure {
        case .toolchainMissing(let tool):
            "\(tool) was not found on the PATH — install the Xcode command line tools"
        case .toolchainUnavailable(let said, let developerDirectory):
            "the Xcode command line tools cannot be used (\(said)) — "
                + CommandFailure.toolchainUnavailableAdvice(developerDirectory: developerDirectory)
                .joined(separator: "; ")
        case .placeUnusable(let tool, let place, let presence):
            "\(tool) cannot start in \(place): \(presence.reason)"
        case .cannotLaunch(let tool, let place, let reason):
            "\(tool) could not start in \(place): \(reason)"
        default:
            failure.message
        }
    }

    // MARK: - Command Line Tools が使えない

    /// xcrun の代理 (`/usr/bin/swift` ほか) と xcode-select が、Command Line Tools を使えないときに
    /// 標準エラーへ書く文面の断片。書式は `libxcselect`・`libxcrun` が持つもの:
    ///
    /// - `xcrun: error: missing DEVELOPER_DIR path: %s`
    /// - `xcrun: error: invalid %s path (%s), missing xcrun at: %s` (`%s` は `DEVELOPER_DIR` か `active developer`)
    /// - `xcrun: error: active developer path ("%s") %s`
    /// - `xcrun: error: unable to exec Xcode native xcrun (%s).`
    /// - `%s: error: unable to find Xcode installation from active developer path "%s", use xcode-select to change`
    /// - `xcode-select: note: No developer tools were found, requesting install.` と、その error の形
    /// - `xcode-select: Failed to locate '%s', requesting installation of command line developer tools.`
    /// - `%s: error: unable to find utility "swift", not a developer tool or in PATH`
    ///
    /// **文面が変わって当たらなくなったら、何も名乗らない** — 呼び手は「道具立てが答えなかった」に戻り、
    /// 誤った直し方は言わない。
    static let unavailabilityMarks = [
        "missing DEVELOPER_DIR path",
        ", missing xcrun at: ",
        "active developer path (\"",
        "unable to exec Xcode native xcrun",
        "unable to find Xcode installation from active developer path",
        "No developer tools were found",
        "requesting installation of command line developer tools",
        "unable to find utility \"swift\"",
    ]

    /// 標準エラーから、Command Line Tools を使えないと名乗った最初の 1 行を返す。当たらなければ `nil`。
    static func unavailability(in errors: String) -> String? {
        errors.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { line in unavailabilityMarks.contains { line.contains($0) } }
    }

    /// xcrun に `swift` の在処を聞き直し、Command Line Tools を使えないと名乗ったらその 1 行を返す。
    ///
    /// 子 (`swift`) と同じ環境で聞く — `DEVELOPER_DIR` の有無で xcrun の向き先が変わる。**xcrun が
    /// 在処を答えた・起こせなかった・名乗りが当たらなかったら `nil`**: `swift` は別の理由
    /// (宣言が読めない・ビルドの失敗) で答えなかったのであり、Command Line Tools を疑わせない。
    static func askXcrun(environment: [String: String]?) -> String? {
        let process = Process()
        process.executableURL = xcrunURL
        process.arguments = ["--find", "swift"]
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardError = pipe
        let exited = ExitWait(for: process)
        do {
            try process.run()
        } catch {
            return nil
        }
        let errors = pipe.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        guard ChildEnding(of: process) != .exited(0) else { return nil }
        return unavailability(in: String(decoding: errors, as: UTF8.self))
    }

    /// xcrun の代理。Command Line Tools も Xcode も、ここから選ばれる。
    static let xcrunURL = URL(fileURLWithPath: "/usr/bin/xcrun")

    /// `env` が `PATH` から選ぶ `swift` が、xcrun の代理 (`/usr/bin/swift`) か。
    ///
    /// **xcrun に聞き直すのは、走った `swift` が xcrun を通るときだけ。** 別に入れた `swift`
    /// (swiftly など) が答えなかったのを、xcrun の向き先のせいにしない。`PATH` の読み方は `env`
    /// (execvp) に揃える: 立っていなければ `/usr/bin:/bin`、空の要素と相対の要素は子の作業
    /// ディレクトリから解く。
    static func pathFindsXcrunShim(
        environment: [String: String], in directory: URL?
    ) -> Bool {
        let path = environment["PATH"] ?? "/usr/bin:/bin"
        for entry in path.split(separator: ":", omittingEmptySubsequences: false) {
            let base: URL
            if entry.hasPrefix("/") {
                base = URL(fileURLWithPath: String(entry), isDirectory: true)
            } else {
                guard let directory else { continue }
                base = entry.isEmpty
                    ? directory : directory.appendingPathComponent(String(entry), isDirectory: true)
            }
            let candidate = base.appendingPathComponent("swift", isDirectory: false)
            guard RunCommand.standing(of: candidate) == .runnable else { continue }
            return candidate.resolvingSymlinksInPath().path == shimPath
        }
        return false
    }

    /// xcrun の代理としての `swift` の在処。
    static let shimPath = "/usr/bin/swift"

    // MARK: - 下限

    /// 要る Swift の版。ひな形の `swift-tools-version` と同じで、Command Line Tools 26 が持つ版。
    static let requiredSwiftVersion = "6.2"
    /// ``requiredSwiftVersion`` を持つ Command Line Tools の版。
    static let requiredToolsVersion = "26"

    /// 名乗り 1 行 (`Apple Swift version 6.3.3 (swiftlang-…)`) から Swift の版を取り出す。読めなければ `nil`。
    static func swiftVersion(in version: String) -> String? {
        guard let range = version.range(of: "Swift version ") else { return nil }
        var number = version[range.upperBound...].prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
        while number.hasSuffix(".") { number = number.dropLast() }
        guard number.first?.isNumber == true else { return nil }
        return String(number)
    }

    /// 道具立ての名乗り 1 行。**答えなければ `nil`** (投げない)。
    ///
    /// 置き場の鍵が読む形で、`nil` は「共有しない」へ倒れる — 読めないことが黙って共有を
    /// 許すことにはならない。理由が要る読み手 (`doctor`) は ``read(in:)`` を使う。
    static func describe(in directory: URL) -> String? {
        guard case .version(let version) = read(in: directory) else { return nil }
        return version
    }
}
