// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore
@testable import MokumeNetwork

/// `init` で型の側から開いたポートは、記録と再生・片付けで `setup()` で開いたポートと同じに扱う (#4417)。
///
/// 受け口は疑似 (``StreamSeams``) で、実物のポートは開かない。GPU を要する。
@Suite(
    "init で開いたポートの記録・再生・片付け",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct PortsInInitTests {
    struct Refused: Error {}

    final class Ports: Sketch {
        static var settings: SketchSettings { .size(8, 8) }
        /// 開いた後に `init` が投げるか。
        nonisolated(unsafe) static var refuses = false
        /// 最後に開いたポート。`init` が投げた実行は実体を残さないので、ここから読む。
        nonisolated(unsafe) static var opened: TCPServer?

        let port: TCPServer
        private(set) var heard: [Int: [String]] = [:]

        init() throws {
            port = try Self.createTCPServer(65_531)
            Self.opened = port
            if Self.refuses { throw Refused() }
        }

        func draw() {
            if !port.messages.isEmpty { heard[frameCount] = port.messages }
            expose("messages", port.messages.joined(separator: ","))
        }
    }

    /// 開いた回数 (疑似の手続きは別のスレッドから呼ばれうる)。
    nonisolated final class Opens: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func note() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private func opening<Value>(_ body: () throws -> Value) throws -> (value: Value, opened: Int) {
        let opens = Opens()
        let value = try StreamSeams.$current.withValue(StreamSeams(open: { _ in opens.note() })) { try body() }
        return (value, opens.count)
    }

    @Test("init で開いたポートへ届いた文字列は記録に載り、再生ではポートを開かず同じフレームへ届く")
    func aPortOpenedInInitIsRecordedAndReplayed() throws {
        let url = try TestScratch.directory("mokume-ports-in-init").appendingPathComponent("take.json")
        let recording = try opening {
            let runtime = try SketchRuntime(
                sketchType: Ports.self, making: { try Ports() }, gpu: RenderDevice(),
                clock: .frameIndex(frameRate: 60), now: { 0 }, persistsParams: false,
                record: try #require(ReplayRequest(destination: url.path, generation: false)))
            let sketch = try #require(runtime.sketch as? Ports)
            for frame in 1...5 {
                if frame == 3 { sketch.port.input.send("0.3") }
                try runtime.advance()
            }
            runtime.closePlugins()
            return sketch.heard
        }
        #expect(recording.opened == 1)
        #expect(recording.value == [3: ["0.3"]])

        let written = try ReplayRecord.read(from: url)
        let player = ReplayPlayer(record: written, source: url.path, reportURL: nil)
        let replaying = try opening {
            let runtime = try SketchRuntime(
                sketchType: Ports.self, making: { try Ports() }, gpu: RenderDevice(),
                clock: .frameIndex(frameRate: written.frameRate), now: { 0 }, persistsParams: false, opensFacets: false,
                handover: player.clockStart, replaying: player)
            var advances = 0
            while !player.isFinished, advances < written.steps.count * 2 + 10 {
                player.beginAdvance(at: Double(advances))
                try runtime.advance()
                advances += 1
            }
            try #require(player.isFinished)
            let report = try #require(runtime.finishReplaying())
            let heard = (runtime.sketch as? Ports)?.heard
            runtime.closePlugins()
            return (report, heard)
        }
        #expect(replaying.opened == 0, "再生で受け口を開いた")
        #expect(replaying.value.1 == [3: ["0.3"]])
        let report = replaying.value.0
        #expect(report.matched, "\(String(describing: report.firstMismatch)) \(report.problem ?? "")")
        #expect(report.unreproducible.isEmpty, "\(report.unreproducible)")
    }

    @Test("ポートを開いた後に init が投げると、起動の失敗として止まり、後片付けでポートは止まる")
    func aPortOpenedByAFailedInitIsClosed() throws {
        Ports.refuses = true
        defer {
            Ports.refuses = false
            Ports.opened = nil
        }
        let result = try opening {
            let runtime = try SketchRuntime(
                sketchType: Ports.self, making: { try Ports() }, gpu: RenderDevice(),
                clock: .frameIndex(frameRate: 60), persistsParams: false)
            #expect(throws: RenderFailure.self) { try runtime.advance() }
            runtime.closePlugins()
        }
        #expect(result.opened == 1)
        #expect(try #require(Ports.opened).state == .stopped)
    }
}
