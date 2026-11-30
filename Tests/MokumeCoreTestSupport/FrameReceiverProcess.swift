// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import Testing

/// 本体の中の最小の受け手 (`frame-receiver`) を子として起こす ([ADR-0049] 決定 7・[#3922])。
///
/// [ADR-0049]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0049-share-frames-to-other-processes.md
/// [#3922]: https://github.com/mokume-metal/mokume/issues/3922
nonisolated final class FrameReceiverProcess: @unchecked Sendable {
    /// 組んだ受け手の実行ファイル。検査の束の隣にある (`ReplayRecordProcess.executable` と同じ探し方)。
    static let executable: URL? = {
        final class Anchor {}
        var candidates = [Bundle(for: Anchor.self).bundleURL.deletingLastPathComponent()]
        candidates += Bundle.allBundles.filter { $0.bundleURL.pathExtension == "xctest" }
            .map { $0.bundleURL.deletingLastPathComponent() }
        for directory in candidates {
            let url = directory.appendingPathComponent("frame-receiver")
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }()

    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var collected: [[String: Any]] = []

    init(arguments: [String]) throws {
        process.executableURL = try #require(Self.executable)
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // 終わった受け手へ 1 行書いても、検査のプロセスを SIGPIPE で落とさない (書けなかったことは `try?` で捨てる)
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.take(handle.availableData)
        }
        try process.run()
    }

    private func take(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        buffer += data
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer = Data(buffer[buffer.index(after: newline)...])
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                collected.append(object)
            }
        }
    }

    /// これまでに出た出来事。
    var events: [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return collected
    }

    func events(named name: String) -> [[String: Any]] {
        events.filter { $0["event"] as? String == name }
    }

    /// 受け手に終わるよう言う (標準入力に 1 行)。
    func stop() {
        try? input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
    }

    /// 待ち行列を詰めて止まっている受け手 (`--clog-attempt`) に、読み始めるよう言う。
    func resume() {
        try? input.fileHandleForWriting.write(contentsOf: Data("resume\n".utf8))
    }

    /// 条件が立つまで待つ。**期限で諦める** (`body` は待つ間に回す仕事)。
    @MainActor @discardableResult
    func wait(upTo seconds: Double, doing body: () -> Void = {}, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            body()
            if condition() { return true }
            usleep(2_000)
        }
        return condition()
    }

    deinit {
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}
