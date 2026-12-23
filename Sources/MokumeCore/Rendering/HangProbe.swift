// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import Synchronization

/// 使い捨ての確かめ (#4349) の、投入ごとの控え。**控えるだけで、投入の中身・順番・待ちは変えない。**
///
/// 控えは記憶に溜め、プロセスの終わりに `HANG_RECORD` のファイルへ 1 投入 1 行の JSON で書く。結末が誤りだった投入だけは、
/// 届いた時点で標準エラーへも 1 行出す (終わりまで走らないことがあるため)。
nonisolated enum HangProbe {
    /// 描く命令 1 つ。
    struct Draw: Codable, Sendable {
        var pipeline: String
        var vertices: Int
        var instances: Int
    }

    /// 投入 1 本。
    struct Submission: Codable, Sendable {
        /// 土台を作った順の番号。この検査は canvas ごとに土台を 1 つ作るので、canvas の番号でもある。
        var device: Int
        /// 土台の中での投入の番号。
        var submission: UInt64
        /// 描き切った面 (大きさ・標本の数・列の数)。描き切りでない投入は `nil`。
        var canvas: String?
        var draws: [Draw]
        /// 投入した時刻と、GPU の始まりと終わり (どれも起動からの秒)。
        var committed: Double
        var start: Double?
        var end: Double?
        var error: String?
    }

    private struct State {
        var devices = 0
        var pipeline = "?"
        var canvas: String?
        var draws: [Draw] = []
        var submissions: [Submission] = []
        /// 包みが手放した物の数。`held` は投入の完了まで預けた・`skipped` は預けずに手放した (OFF)。
        /// どちらも、仕事が終わったとまだ確かめていなかった物だけを数え、確かめた後の物は `settled` に入れる。
        var held = 0
        var skipped = 0
        var settled = 0
    }

    private static let state = Mutex(State())

    /// 終わりに書き出す約束を 1 度だけする。
    private static let writesAtExit: Void = { atexit { HangProbe.write() } }()

    static func nextDevice() -> Int {
        _ = writesAtExit
        return state.withLock { state in
            state.devices += 1
            return state.devices
        }
    }

    static func use(_ pipeline: any MTLRenderPipelineState) {
        let label = pipeline.label ?? "?"
        state.withLock { $0.pipeline = label }
    }

    static func draw(vertices: Int, instances: Int) {
        state.withLock { $0.draws.append(Draw(pipeline: $0.pipeline, vertices: vertices, instances: instances)) }
    }

    static func release(unfinished: Bool, skipped: Bool) {
        state.withLock { state in
            if !unfinished {
                state.settled += 1
            } else if skipped {
                state.skipped += 1
            } else {
                state.held += 1
            }
        }
    }

    static func canvas(_ description: String) { state.withLock { $0.canvas = description } }

    /// 投入の手前で、積んだ描く命令を引き取って 1 本にする。返すのは控えの中の位置。
    static func commit(device: Int, submission: UInt64) -> Int {
        let now = ProcessInfo.processInfo.systemUptime
        return state.withLock { state in
            state.submissions.append(
                Submission(
                    device: device, submission: submission, canvas: state.canvas, draws: state.draws, committed: now))
            state.canvas = nil
            state.draws = []
            return state.submissions.count - 1
        }
    }

    static func finish(_ index: Int, start: Double, end: Double, error: (any Error)?) {
        let reason = error.map(CommandFaultLog.reason(of:))
        let failed: Submission? = state.withLock { state in
            state.submissions[index].start = start
            state.submissions[index].end = end
            state.submissions[index].error = reason
            return reason == nil ? nil : state.submissions[index]
        }
        if let failed { FileHandle.standardError.write(Data("mokume-hang: failed ".utf8) + line(failed)) }
    }

    private static func line(_ submission: Submission) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return ((try? encoder.encode(submission)) ?? Data("{}".utf8)) + Data("\n".utf8)
    }

    private static func write() {
        let released = state.withLock {
            "mokume-hang: released held=\($0.held) skipped=\($0.skipped) settled=\($0.settled)\n"
        }
        FileHandle.standardError.write(Data(released.utf8))
        guard let path = ProcessInfo.processInfo.environment["HANG_RECORD"], !path.isEmpty else { return }
        let submissions = state.withLock { $0.submissions }
        guard !submissions.isEmpty else { return }
        try? submissions.reduce(into: Data()) { $0.append(line($1)) }.write(to: URL(fileURLWithPath: path))
    }
}
