// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd

@testable import MokumeCore

/// #2533 の一時の計測 (コミットしない・使い捨ての Draft PR の専用機でだけ走らせる)。
///
/// #2479 と同じ仕方: release・800×600 の面に `Canvas.draw { background; shape(s, at: places) }` を 12 枚暖めてから
/// 120 枚描き、1 枚ごとの `draw` の壁時計 (中央値 / p95)・GPU まで待った 1 枚 ((120 枚 + 最後の `readPixels()`) ÷ 120)・
/// 描く回数 (`drawCallsInLastFrame`)・積んだ描く呼び出し (`drawsEncodedInLastFrame`) を、`BENCH_2533_OUT` の
/// ファイルへ 1 場面 1 行で足す。
@Suite(
    "#2533 の計測", .serialized,
    .enabled(if: RenderDevice.isAvailable && ProcessInfo.processInfo.environment["BENCH_2533_OUT"] != nil))
struct ShapeAtBenchmark2533Tests {
    enum Scatter: String, Sendable {
        /// x ∈ [0, 760)・y ∈ [0, 560) だけ (平面の形の表)
        case flat
        /// それに回転 (rx, ry) ∈ [0, 2π) (#2479 の立体の混ざった形の計測)
        case tilted
    }

    struct Scene: CustomTestStringConvertible, Sendable {
        let name: String
        let count: Int
        let scatter: Scatter
        var testDescription: String { "\(name) × \(count) (\(scatter.rawValue))" }
    }

    nonisolated static let scenes: [Scene] = {
        var all: [Scene] = []
        for name in ["rect+triangle", "box+rect+triangle", "box(a128)+rect+triangle", "stroked rect+triangle"] {
            for count in [100, 1000, 10000] {
                let scatter: Scatter = name.hasPrefix("box") ? .tilted : .flat
                all.append(Scene(name: name, count: count, scatter: scatter))
            }
        }
        // 立体の混ざった形を平面に散らした場合 (案 1 の層が効く置き方)
        all.append(Scene(name: "box+rect+triangle", count: 10000, scatter: .flat))
        // #2479 の陰性対照と、立体だけで区間 2 つの形 (#2495)
        all.append(Scene(name: "triangle x2 (1 region flat)", count: 10000, scatter: .flat))
        all.append(Scene(name: "circle+rect (1 region form)", count: 10000, scatter: .flat))
        all.append(Scene(name: "box+add sphere", count: 10000, scatter: .tilted))
        all.append(Scene(name: "box(a128)+add sphere(a128)", count: 10000, scatter: .tilted))
        return all
    }()

    static func makeShape(_ name: String, on canvas: Canvas) -> Shape {
        canvas.createShape { drawBody(name, on: canvas) }
    }

    static func drawBody(_ name: String, on canvas: Canvas) {
            switch name {
            case "rect+triangle":
                canvas.noStroke()
                canvas.fill(255, 0, 0)
                canvas.rect(0, 0, 40, 40)
                canvas.fill(0, 0, 255)
                canvas.triangle(0, 0, 40, 0, 0, 40)
            case "stroked rect+triangle":
                canvas.stroke(255)
                canvas.strokeWeight(1)
                canvas.fill(255, 0, 0)
                canvas.rect(0, 0, 40, 40)
                canvas.fill(0, 0, 255)
                canvas.triangle(0, 0, 40, 0, 0, 40)
            case "box+rect+triangle", "box(a128)+rect+triangle":
                canvas.noStroke()
                canvas.fill(0, 255, 0, name.hasPrefix("box(a128)") ? 128 : 255)
                canvas.box(20)
                canvas.fill(255, 0, 0)
                canvas.rect(0, 0, 40, 40)
                canvas.fill(0, 0, 255)
                canvas.triangle(0, 0, 40, 0, 0, 40)
            case "triangle x2 (1 region flat)":
                canvas.noStroke()
                canvas.fill(255, 0, 0)
                canvas.triangle(0, 0, 40, 0, 0, 40)
                canvas.fill(0, 0, 255)
                canvas.triangle(40, 0, 40, 40, 0, 40)
            case "circle+rect (1 region form)":
                canvas.noStroke()
                canvas.fill(255, 0, 0)
                canvas.circle(20, 20, 40)
                canvas.fill(0, 0, 255)
                canvas.rect(0, 0, 20, 20)
            case "box+add sphere":
                canvas.noStroke()
                canvas.fill(0, 255, 0)
                canvas.box(20)
                canvas.blendMode(.add)
                canvas.fill(0, 0, 255)
                canvas.sphere(12)
            case "box(a128)+add sphere(a128)":
                canvas.noStroke()
                canvas.fill(0, 255, 0, 128)
                canvas.box(20)
                canvas.blendMode(.add)
                canvas.fill(0, 0, 255, 128)
                canvas.sphere(12)
            default:
                fatalError("unknown scene \(name)")
            }
    }

    static func placements(_ count: Int, _ scatter: Scatter) -> [Placement] {
        var state: UInt64 = 0x2479
        func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 24)
        }
        return (0..<count).map { _ in
            let x = next() * 760
            let y = next() * 560
            switch scatter {
            case .flat:
                return Placement(x: x, y: y)
            case .tilted:
                return Placement(x: x, y: y, rotation: Vector3(next() * 2 * .pi, next() * 2 * .pi, 0))
            }
        }
    }

    @Test("場面", arguments: scenes)
    func measure(_ scene: Scene) throws {
        let out = try #require(ProcessInfo.processInfo.environment["BENCH_2533_OUT"])
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: 800, height: 600)
        let shape = Self.makeShape(scene.name, on: canvas)
        let places = Self.placements(scene.count, scene.scatter)
        func frame() throws {
            try canvas.draw {
                canvas.background(.linear(red: 0, green: 0, blue: 0))
                canvas.shape(shape, at: places)
            }
        }
        for _ in 0..<12 { try frame() }
        _ = try canvas.target.readPixels()
        let clock = ContinuousClock()
        var samples: [Double] = []
        samples.reserveCapacity(120)
        let start = clock.now
        for _ in 0..<120 {
            let t0 = clock.now
            try frame()
            samples.append(Self.milliseconds(clock.now - t0))
        }
        _ = try canvas.target.readPixels()
        let gpuPerFrame = Self.milliseconds(clock.now - start) / 120
        samples.sort()
        let median = (samples[59] + samples[60]) / 2
        let p95 = samples[Int((Double(samples.count) * 0.95).rounded(.up)) - 1]
        let line = String(
            format: "%@\t%@\t%d\t%.3f\t%.3f\t%.3f\t%d\t%d\n",
            scene.name, scene.scatter.rawValue, scene.count, median, p95, gpuPerFrame,
            canvas.drawCallsInLastFrame, canvas.drawsEncodedInLastFrame)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try handle.close()
    }

    /// 試作が絵そのものを変えるかの目安: 形を置き場所へ 1 つずつ置いた絵と、同じ図形を `push`・`translate` で直に描いた絵の
    /// 違う画素の数 (main では 0 のはず)。
    @Test("置いた形と直に描いた図形", arguments: ["rect+triangle", "stroked rect+triangle"])
    func retainedVersusImmediate(_ name: String) throws {
        let out = try #require(ProcessInfo.processInfo.environment["BENCH_2533_OUT"])
        let places = Self.placements(100, .flat)
        let retained = try CanvasFixture.make(gpu: RenderDevice(), width: 800, height: 600)
        let shape = Self.makeShape(name, on: retained)
        try retained.draw {
            retained.background(.linear(red: 0, green: 0, blue: 0))
            for place in places { retained.shape(shape, at: [place]) }
        }
        let immediate = try CanvasFixture.make(gpu: RenderDevice(), width: 800, height: 600)
        try immediate.draw {
            immediate.background(.linear(red: 0, green: 0, blue: 0))
            for place in places {
                immediate.push()
                immediate.translate(place.x, place.y)
                Self.drawBody(name, on: immediate)
                immediate.pop()
            }
        }
        let a = try retained.target.readPixels()
        let b = try immediate.target.readPixels()
        var gap = 0
        var index = 0
        while index < a.components.count {
            for offset in 0..<4 where a.components[index + offset].bitPattern != b.components[index + offset].bitPattern {
                gap += 1
                break
            }
            index += 4
        }
        let line = "retained-vs-immediate\t\(name)\t100\tgap\t\(gap)\n"
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try handle.close()
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) * 1000 + Double(attoseconds) / 1e15
    }
}
