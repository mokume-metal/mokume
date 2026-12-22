// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT
//
// 使い捨ての切り分け (#2427)。merge しない。1 プロセスで 1 つの場面を 1 回だけ描き、GPU の結末を JSON の 1 行で出す。
//
//   hang-2427 arcs <個数> <同時に投入する面の数>   1 点に回転だけ違う弧を重ねる
//   hang-2427 health                               小さな三角形を 1 枚描き、画素を読む
//
//   HANG_STORAGE=private|memoryless   4x の色・型板・奥行きの置き場
//   HANG_OUTPUT=full|slim             頂点の出力 (slim は増やす前)

import Foundation
import Metal

@testable import MokumeCore

/// GPU を待つ期限。
let limit = 20

func emit(_ fields: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
    print(String(decoding: data, as: UTF8.self))
    fflush(stdout)
}

func makeCanvas() throws -> Canvas {
    let gpu = try RenderDevice()
    gpu.signalWaitLimit = .seconds(limit)
    let output = try RenderTarget(gpu: gpu, width: 128, height: 128)
    return try Canvas(output: output, gpu: gpu, pixelDensity: 0.5, upscale: .spatial)
}

let arguments = CommandLine.arguments
let environment = ProcessInfo.processInfo.environment
var result: [String: Any] = [
    "storage": environment["HANG_STORAGE"] ?? "memoryless", "output": environment["HANG_OUTPUT"] ?? "full",
]

do {
    if arguments.dropFirst().first == "health" {
        result["scene"] = "health"
        let canvas = try makeCanvas()
        try canvas.draw {
            canvas.background(0)
            canvas.noStroke()
            canvas.fill(255)
            canvas.triangle(8, 8, 120, 8, 64, 120)
        }
        let picture = try canvas.target.readPixels()
        let lit = picture.components.reduce(into: 0) { if $1 > 0.5 { $0 += 1 } }
        // 透明度の成分は、背景だけでも全画素が 1 になる
        result["ok"] = lit > picture.components.count / 4
    } else {
        guard arguments.count == 4, let count = Int(arguments[2]), let surfaces = Int(arguments[3]) else { exit(64) }
        result["scene"] = "arcs"
        result["count"] = count
        result["surfaces"] = surfaces
        var canvases: [Canvas] = []
        for _ in 0..<surfaces { canvases.append(try makeCanvas()) }
        // ハングを見た検査と同じく、待たずに続けて投入する
        for canvas in canvases {
            let shader = try canvas.makeShader("float4 paint(Fragment in, Values values) { return in.color; }")
            try canvas.draw {
                canvas.background(0)
                canvas.noStroke()
                canvas.fill(255)
                canvas.shader(shader)
                for index in 0..<count {
                    canvas.pushMatrix()
                    canvas.translate(64, 64)
                    canvas.rotate(Float(index) * 0.113 + 0.02)
                    canvas.arc(0, 0, 40, 28, 0.3, 4.1)
                    canvas.popMatrix()
                }
            }
        }
        result["vertices"] = HangProbe.vertices.withLock { $0 }
        for canvas in canvases { try canvas.gpu.settle() }
        // 結末の知らせは合図より遅れて届くことがある
        let expected = canvases.reduce(0) { $0 + Int($1.gpu.submissionCount) }
        let deadline = ContinuousClock.now + .seconds(5)
        while HangProbe.outcomes.withLock({ $0.count }) < expected, ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        result["submissions"] = expected
        result["ok"] = HangProbe.outcomes.withLock { $0.count == expected && $0.allSatisfy { $0.code == nil } }
    }
} catch {
    result["ok"] = false
    result["thrown"] = "\(error)"
}

let outcomes = HangProbe.outcomes.withLock { $0 }
result["reported"] = outcomes.count
result["gpuMilliseconds"] = outcomes.map { (($0.end - $0.start) * 1_000_000).rounded() / 1000 }
result["errors"] = outcomes.compactMap { outcome -> [String: Any]? in
    guard let code = outcome.code else { return nil }
    return ["domain": outcome.domain ?? "", "code": code, "text": outcome.text ?? ""]
}
emit(result)
exit(result["ok"] as? Bool == true ? 0 : 1)
