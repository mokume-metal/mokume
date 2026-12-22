// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT
//
// 使い捨ての切り分け (#2427)。merge しない。4x の面の置き場と頂点の出力を環境変数で切り替え、投入の結末をそのまま控える。

import Foundation
import Metal
import Synchronization

nonisolated enum HangProbe {
    /// 4x の色・型板・奥行きを private で作るか (既定は memoryless)。
    static let usesPrivateSurfaces = ProcessInfo.processInfo.environment["HANG_STORAGE"] == "private"
    /// 頂点の出力を増やす前の形で組むか。
    static let usesSlimOutput = ProcessInfo.processInfo.environment["HANG_OUTPUT"] == "slim"

    static var compileOptions: MTLCompileOptions? {
        guard usesSlimOutput else { return nil }
        let options = MTLCompileOptions()
        options.preprocessorMacros = ["HANG_SLIM": NSNumber(value: 1)]
        return options
    }

    struct Outcome: Sendable {
        var domain: String?
        var code: Int?
        var text: String?
        var start: Double
        var end: Double
    }

    /// 届いた投入の結末 (届いた順)。
    static let outcomes = Mutex<[Outcome]>([])

    static func note(error: (any Error)?, start: Double, end: Double) {
        let failure = error.map { $0 as NSError }
        outcomes.withLock {
            $0.append(
                Outcome(
                    domain: failure?.domain, code: failure?.code, text: error.map(CommandFaultLog.reason(of:)),
                    start: start, end: end))
        }
    }

    /// 描く命令に渡した頂点の数 (置き場所の数を掛けたもの)。
    static let vertices = Mutex<Int>(0)

    static func draw(vertices count: Int, instances: Int = 1) { vertices.withLock { $0 += count * instances } }
}
