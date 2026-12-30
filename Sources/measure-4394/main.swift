// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT
//
// 使い捨ての計測 (#4394 の完了条件 5・6)。merge しない。
//
//   measure-4394 time <プロセスの番号> <組の数>     GPU 時間の標本を TSV で出す
//   measure-4394 memory <場面>                      面の確保を TSV で出す (場面ごとに 1 プロセス)
//
// MEASURE_SMOOTH=false で、縁を滑らかにしない面で同じ場面を測る。

import Foundation
import Metal

@testable import MokumeCore

/// 縁を滑らかにするか (`MEASURE_SMOOTH`)。滑らかにしない側を基準 (`main`) として表にする。
let smooth = ProcessInfo.processInfo.environment["MEASURE_SMOOTH"] != "false"
let variant = smooth ? "branch" : "main"

let width = 1920
let height = 1080

/// 決まった列の乱数。どの版でも同じ絵を置く。
struct Sequence64 {
    var state: UInt64
    mutating func next(_ low: Float, _ high: Float) -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return low + (high - low) * Float(state >> 40) / Float(1 << 24)
    }
}

/// 1 つの描く先と、そこに置く形。
final class Stage {
    let gpu: RenderDevice
    let canvas: Canvas
    var shapes: [String: Shape] = [:]
    /// 読み終えた最後の区切りの番号。前の区切りの時刻を読み直さないため。
    var lastSeen = 0

    init() throws {
        gpu = try RenderDevice()
        canvas = try Canvas(
            output: try RenderTarget(gpu: gpu, width: width, height: height), gpu: gpu, pixelDensity: 1,
            upscale: .spatial, outputScale: 1, smooth: smooth)
    }

    func shape(_ name: String, _ build: (Canvas) -> Void) -> Shape {
        if let made = shapes[name] { return made }
        let made = canvas.createShape { build(canvas) }
        shapes[name] = made
        return made
    }

    /// 寸法違いの葉 2,000 枚 (曲線の任意形状)。
    var leaves: Shape {
        shape("leaves") { canvas in
            var random = Sequence64(state: 2427)
            canvas.noStroke()
            for _ in 0..<2_000 {
                let (x, y) = (random.next(0, Float(width)), random.next(0, Float(height)))
                let (length, half) = (random.next(24, 90), random.next(6, 22))
                let angle = random.next(0, 2 * .pi)
                func at(_ along: Float, _ across: Float) -> (Float, Float) {
                    (x + cos(angle) * along - sin(angle) * across, y + sin(angle) * along + cos(angle) * across)
                }
                let (tip, a, b) = (at(length, 0), at(length * 0.3, half), at(length * 0.7, half))
                let (c, d) = (at(length * 0.7, -half), at(length * 0.3, -half))
                canvas.fill(random.next(40, 255), random.next(80, 255), random.next(20, 120))
                canvas.beginShape()
                canvas.vertex(x, y)
                canvas.bezierVertex(a.0, a.1, b.0, b.1, tip.0, tip.1)
                canvas.bezierVertex(c.0, c.1, d.0, d.1, x, y)
                canvas.endShape(.close)
            }
        }
    }

    /// 小さな三角形 40,000 枚と、画面を覆う半透明 40 枚 (ADR-0039 の測定と同じ組み合わせ)。
    var smallAndCovering: Shape {
        shape("smallAndCovering") { canvas in
            var random = Sequence64(state: 1137)
            canvas.noStroke()
            canvas.beginShape(.triangles)
            for _ in 0..<40_000 {
                let (x, y) = (random.next(0, Float(width)), random.next(0, Float(height)))
                canvas.fill(random.next(0, 255), random.next(0, 255), random.next(0, 255))
                canvas.vertex(x, y)
                canvas.vertex(x + random.next(2, 9), y + random.next(-4, 4))
                canvas.vertex(x + random.next(-4, 4), y + random.next(2, 9))
            }
            for index in 0..<40 {
                canvas.fill(Float(index * 6), 120, 200, 12)
                canvas.vertex(0, 0)
                canvas.vertex(Float(width) * 2, 0)
                canvas.vertex(0, Float(height) * 2)
            }
            canvas.endShape()
        }
    }

    /// 束を置く場所。少しずつずらす。
    static func placements(_ count: Int, stepZ: Float) -> [Placement] {
        var placements: [Placement] = []
        for index in 0..<count {
            let x: Float = Float(index) * 37 - 160
            let y: Float = Float(index * 53 % 211) - 100
            let z: Float = Float(index) * stepZ
            placements.append(Placement(x: x, y: y, z: z))
        }
        return placements
    }

    /// 葉の束を、ずらして 10 回置く (20,000 枚)。CPU の仕事を減らし、GPU を切れ目なく働かせる。
    func manyLeaves() {
        canvas.shape(leaves, at: Self.placements(10, stepZ: 0))
    }

    /// 立体 80 個の束 (4 つ)。
    func solidPart(_ part: Int) -> Shape {
        shape("solids-\(part)") { canvas in
            var random = Sequence64(state: UInt64(1888 + part))
            canvas.noStroke()
            for index in 0..<80 {
                canvas.push {
                    canvas.translate(random.next(0, Float(width)), random.next(0, Float(height)), random.next(-300, 100))
                    canvas.rotateX(random.next(0, 6))
                    canvas.rotateY(random.next(0, 6))
                    canvas.fill(random.next(60, 255), random.next(60, 255), random.next(60, 255))
                    if index.isMultiple(of: 2) {
                        canvas.box(random.next(60, 160))
                    } else {
                        canvas.sphere(random.next(40, 100))
                    }
                }
            }
        }
    }

    /// 光つきの立体 1,920 個 (束 4 つを 6 回ずつ・互いに重なる)。束の間で `cuts` 回 (0・1・3) 描き切る。
    func solids(cuts: Int, cut: () throws -> Void) throws {
        canvas.lights()
        for part in 0..<4 {
            if cuts > 0, part > 0, part.isMultiple(of: 4 / (cuts + 1)) { try cut() }
            canvas.shape(solidPart(part), at: Self.placements(6, stepZ: -40))
        }
    }

    /// 数式の図形だけ: 寸法違いの円 4,000 個 (輪郭つき) と、画面を覆う円と矩形 60 個。
    func forms() {
        var random = Sequence64(state: 905)
        canvas.stroke(255)
        canvas.strokeWeight(2)
        for _ in 0..<4_000 {
            canvas.fill(random.next(0, 255), random.next(0, 255), random.next(0, 255))
            canvas.circle(random.next(0, Float(width)), random.next(0, Float(height)), random.next(6, 40))
        }
        canvas.noStroke()
        for index in 0..<60 {
            canvas.fill(200, Float(index * 4), 90, 12)
            if index.isMultiple(of: 2) {
                canvas.rect(0, 0, Float(width), Float(height))
            } else {
                canvas.circle(Float(width) / 2, Float(height) / 2, Float(width) * 1.2)
            }
        }
    }
}

/// 測る場面。`submissions` は 1 フレームの投入の数で、控えられるフレームの区切り (64) に収めるのに使う。
struct Scene {
    let name: String
    var submissions = 1
    /// 塗り直して始めるか。偽なら前の絵に描き足す。
    var clears = true
    let draw: (Stage) throws -> Void
}

func cutWithoutWaiting(_ stage: Stage) -> () throws -> Void {
    {
        try stage.canvas.flush(applyingEffects: false)
        // 投入ごとの時刻を読めるように、区切りを投入ごとに置く
        stage.gpu.markFrameStart()
    }
}

let scenes: [Scene] = [
    Scene(name: "forms/clear") { $0.forms() },
    Scene(name: "leaves/clear") { $0.manyLeaves() },
    Scene(name: "small+covering/clear") { $0.canvas.shape($0.smallAndCovering) },
    Scene(name: "solids/clear") { try $0.solids(cuts: 0) {} },
    Scene(name: "leaves/add", clears: false) { $0.manyLeaves() },
    Scene(name: "small+covering/add", clears: false) { $0.canvas.shape($0.smallAndCovering) },
    Scene(name: "solids/split-1", submissions: 2) { try $0.solids(cuts: 1, cut: cutWithoutWaiting($0)) },
    Scene(name: "solids/split-3", submissions: 4) { try $0.solids(cuts: 3, cut: cutWithoutWaiting($0)) },
    Scene(name: "solids/get-1", submissions: 2) { stage in
        try stage.solids(cuts: 1) {
            _ = stage.canvas.get(0, 0)
            stage.gpu.markFrameStart()
        }
    },
]

/// 閉包の中で起きた失敗を外へ出しながら 1 フレーム描く。
func frame(_ stage: Stage, clears: Bool, _ body: () throws -> Void) throws {
    var failure: (any Error)?
    stage.gpu.markFrameStart()
    try stage.canvas.draw {
        if clears { stage.canvas.background(20) }
        do { try body() } catch { failure = error }
    }
    if let failure { throw failure }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
}

/// 続けて描いた 1 区切りから、1 フレームあたりの GPU 時間 (ms) と、その間に GPU が仕事をしていた割合を出す。
///
/// 前のフレームと重なって走った分を二重に数えないように、投入の区間の和集合の長さで数える。
/// 区切りの頭の数フレームは捨て、残りは捨てたフレームが終わった時刻から数える。
func block(_ scene: Scene, _ stage: Stage) throws -> (milliseconds: Double, busy: Double) {
    let discarded = 4
    let frames = min(40, 60 / scene.submissions)
    for _ in 0..<frames { try frame(stage, clears: scene.clears) { try scene.draw(stage) } }
    stage.gpu.markFrameStart()
    let expected = frames * scene.submissions
    try stage.gpu.settle()
    let deadline = ContinuousClock.now + .seconds(10)
    var spans: [RenderDevice.GPUFrameTime] = []
    while ContinuousClock.now < deadline {
        spans = stage.gpu.completedGPUFrameTimes.suffix(expected)
        if let last = spans.last, let first = spans.first, spans.count == expected,
            last.frame - first.frame == expected - 1, last.frame > stage.lastSeen
        {
            break
        }
        spans = []
        Thread.sleep(forTimeInterval: 0.002)
    }
    guard spans.count == expected else { throw Failure(description: "\(scene.name): GPU times did not arrive") }
    guard spans.allSatisfy({ $0.span.submissions == 1 }) else {
        throw Failure(description: "\(scene.name): expected one submission per mark")
    }
    stage.lastSeen = spans.last!.frame
    let head = spans.prefix(discarded * scene.submissions)
    let origin = head.map(\.span.end).max()!
    var covered = origin
    var busy = 0.0
    for time in spans.dropFirst(head.count).sorted(by: { $0.span.start < $1.span.start }) {
        let start = max(time.span.start, covered)
        if time.span.end > start {
            busy += time.span.end - start
            covered = time.span.end
        }
    }
    return (busy * 1000 / Double(frames - discarded), busy / (covered - origin))
}

func measureTime(process: String, rounds: Int) throws {
    let stage = try Stage()
    let only = ProcessInfo.processInfo.environment["MEASURE_SCENES"]?.split(separator: ",").map(String.init)
    for scene in scenes where only?.contains(scene.name) ?? true {
        // 形の組み立て・パイプラインの準備を測る前に済ませる
        _ = try block(scene, stage)
            let before = stage.canvas.target.multisampledPassesMade
        for round in 0..<rounds {
            let result = try block(scene, stage)
            print("time", process, scene.name, variant, round, result.milliseconds, result.busy, separator: "\t")
        }
            let passes = stage.canvas.target.multisampledPassesMade - before
            print("passes", process, scene.name, variant, passes, separator: "\t")
    }
}

/// 面の確保。土台を 1 つだけ作ったプロセスの中で、落ち着いた後の `currentAllocatedSize` を読む。
func measureMemory(scene: String) throws {
    let stage = try Stage()
    let (gpu, canvas) = (stage.gpu, stage.canvas)
    func report(_ moment: String) throws {
        try gpu.settle()
        print("memory", scene, moment, variant, "device", gpu.device.currentAllocatedSize, separator: "\t")
            let surfaces = canvas.target.multisample
            let list: [(String, (any MTLTexture)?)] = [
                ("color", surfaces?.color?.object), ("stencil", surfaces?.stencil.object), ("depth", surfaces?.depth.object),
                ("heldDepth", surfaces?.heldDepth), ("heldColor", surfaces?.heldColor),
                ("carryColor", surfaces?.carryColor), ("carryDepth", surfaces?.carryDepth),
                ("pictureCopy", canvas.target.pictureCopy),
            ]
            for (name, texture) in list {
                guard let texture else { continue }
                let mode = texture.storageMode == .memoryless ? "memoryless" : "private"
                print("memory", scene, moment, variant, "\(name) (\(mode))", texture.allocatedSize, separator: "\t")
            }
    }
    // 名前が `-once` で終わる場面は 1 度だけ描く。ほかは続けて描き、持ち続ける面が揃ってから読む
    for _ in 0..<(scene.hasSuffix("-once") ? 1 : 8) {
        switch scene.replacingOccurrences(of: "-once", with: "") {
        case "forms": try frame(stage, clears: true) { stage.forms() }
        case "clear": try frame(stage, clears: true) { canvas.shape(stage.leaves) }
        case "add": try frame(stage, clears: false) { canvas.shape(stage.leaves) }
        case "split":
            try frame(stage, clears: true) { try stage.solids(cuts: 1) { try canvas.flush(applyingEffects: false) } }
        case "stopped-after-effects", "stopped-after-effects-twice":
            // 効果を通したフレームの後、止まったまま描き足す。面が要るのは、止まっている間から次のフレームの頭まで
            try frame(stage, clears: true) {
                canvas.shape(stage.leaves)
                canvas.effects([.vignette(amount: 0.6)])
            }
            canvas.carriesOver = true
            for index in 0..<(scene.hasSuffix("twice") ? 2 : 1) {
                canvas.push {
                    canvas.translate(Float(400 + index * 80), 400)
                    canvas.box(200)
                }
                _ = canvas.get(0, 0)
            }
            try report("stopped")
            canvas.carriesOver = false
        default: throw Failure(description: "unknown scene \(scene)")
        }
    }
    try report("after")
}

let arguments = CommandLine.arguments
do {
    switch arguments.dropFirst().first {
    case "time" where arguments.count == 4:
        guard let rounds = Int(arguments[3]), rounds > 0 else { throw Failure(description: "bad rounds") }
        try measureTime(process: arguments[2], rounds: rounds)
    case "memory" where arguments.count == 3:
        try measureMemory(scene: arguments[2])
    default: throw Failure(description: "usage: measure-4394 time <process> <rounds> | memory <scene>")
    }
} catch {
    FileHandle.standardError.write(Data("measure-4394: \(error)\n".utf8))
    exit(1)
}
