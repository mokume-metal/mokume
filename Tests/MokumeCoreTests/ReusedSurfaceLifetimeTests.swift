// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import Testing

@testable import MokumeCore

/// 描き切りをまたいで使う面 — 分けて描き切るときの標本ごとの奥行きと色・描き足すときの絵の写し — を、いつまで
/// 持つか (``RenderTarget/settleReusedSurfaces()``・ADR-0039 決定 3)。GPU を要する。
///
/// 見るのは作った回数と、残っているバイト数である。続かない面は何も残さず、続けて使う面は作り直さない。
@Suite(
    "描き切りをまたいで使う面の寿命",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct ReusedSurfaceLifetimeTests {
    /// フレームの描き方。
    enum Kind: CaseIterable, CustomTestStringConvertible {
        /// 塗り直して、分けずに描く。面を使わない。
        case whole
        /// 塗り直して、途中で画素を読む。標本ごとの奥行きと色を使う。
        case split
        /// 塗り直さずに描き足す。絵の写しを使う。
        case adding

        var testDescription: String {
            switch self {
            case .whole: "塗り直す"
            case .split: "分けて描き切る"
            case .adding: "描き足す"
            }
        }

        func place(on canvas: Canvas) {
            if self != .adding { canvas.background(0) }
            canvas.triangle(10, 60, 30, 10, 50, 60)
            if self == .split { _ = canvas.get(0, 0) }
            canvas.triangle(20, 60, 40, 10, 60, 60)
        }

        /// 使う面を作った回数。
        func made(on target: RenderTarget) -> Int {
            self == .adding ? target.pictureCopiesMade : target.heldMultisampleDepthsMade
        }
    }

    private func makeCanvas() throws -> Canvas {
        try CanvasFixture.make(gpu: RenderDevice(), width: 64, height: 64)
    }

    /// 描く先の色のほかに残っているバイト数。
    private func extraBytes(_ target: RenderTarget) -> Int { target.allocatedBytes - target.texture.allocatedSize }

    @Test("1 度だけ描いた面は、描く先の色のほかに何も残さない", arguments: [Kind.split, .adding])
    func drawnOnceKeepsNothing(_ kind: Kind) throws {
        let canvas = try makeCanvas()
        try canvas.draw { kind.place(on: canvas) }
        #expect(kind.made(on: canvas.target) == 1, "検査の前提: 面を使っていない")
        #expect(extraBytes(canvas.target) == 0, "\(extraBytes(canvas.target)) バイト残っている")

        let graphics = try canvas.createGraphics(64, 64)
        graphics.beginDraw()
        kind.place(on: graphics)
        graphics.endDraw()
        #expect(kind.made(on: graphics.target) == 1, "検査の前提: 面を使っていない")
        #expect(extraBytes(graphics.target) == 0, "描き場所に \(extraBytes(graphics.target)) バイト残っている")
    }

    @Test("続けて使う面も、1 枚おきに使う面も、作り直さない", arguments: [Kind.split, .adding], [1, 2, SurfaceReuse.remembered])
    func repeatedUseDoesNotRemake(_ kind: Kind, every period: Int) throws {
        let canvas = try makeCanvas()
        for frame in 0..<(period * 10) {
            try canvas.draw { (frame.isMultiple(of: period) ? kind : .whole).place(on: canvas) }
        }
        // 初めの 1 枚は続くか分からないので手放し、2 度目に作ったものを持ち続ける
        #expect(kind.made(on: canvas.target) == 2, "10 回使う間に \(kind.made(on: canvas.target)) 回作った")
        #expect(extraBytes(canvas.target) > 0)
    }

    @Test("使わないフレームが続いたら手放す", arguments: [Kind.split, .adding])
    func unusedSurfacesAreReleased(_ kind: Kind) throws {
        let canvas = try makeCanvas()
        for _ in 0..<3 { try canvas.draw { kind.place(on: canvas) } }
        try #require(extraBytes(canvas.target) > 0, "検査の前提: 続けて使う面を持っていない")
        for _ in 0...SurfaceReuse.remembered { try canvas.draw { Kind.whole.place(on: canvas) } }
        #expect(extraBytes(canvas.target) == 0, "\(extraBytes(canvas.target)) バイト残っている")
    }

    // MARK: - ランタイムを通す

    /// `frames` 枚のあいだ本体と描き場所を `kind` で描き、その後は塗り直すだけのスケッチ。`stops` ならその枚で止まる。
    final class Scene: Sketch {
        var runtime: SketchRuntime?
        var kind = Kind.split
        var frames = 3
        var stops = false
        private(set) var graphics: Canvas?
        private var drawn = 0

        func draw() {
            guard let canvas = runtime?.canvas else { return }
            if graphics == nil { graphics = try? canvas.createGraphics(64, 64) }
            drawn += 1
            guard drawn <= frames else {
                canvas.background(0)
                return
            }
            graphics?.beginDraw()
            if let graphics { kind.place(on: graphics) }
            graphics?.endDraw()
            kind.place(on: canvas)
            if stops, drawn == frames { runtime?.noLoop() }
        }
    }

    private func makeRuntime(_ sketch: Scene) throws -> SketchRuntime {
        let runtime = try SketchRuntime(sketch: sketch, gpu: RenderDevice())
        sketch.runtime = runtime
        return runtime
    }

    @Test("止まったスケッチは、どの描き場所にも面を残さない", arguments: [Kind.split, .adding], [true, false])
    func stoppedSketchKeepsNothing(_ kind: Kind, byAuthor: Bool) throws {
        let sketch = Scene()
        (sketch.kind, sketch.stops) = (kind, byAuthor)
        let runtime = try makeRuntime(sketch)
        for frame in 1...3 {
            try runtime.advance()
            let graphics = try #require(sketch.graphics)
            guard frame == 2 else { continue }
            try #require(extraBytes(runtime.canvas.target) > 0, "検査の前提: 本体が面を持っていない")
            try #require(extraBytes(graphics.target) > 0, "検査の前提: 描き場所が面を持っていない")
        }
        if !byAuthor {
            runtime.pause()
            try runtime.advance()
        }
        let graphics = try #require(sketch.graphics)
        #expect(extraBytes(runtime.canvas.target) == 0, "本体に残っている")
        #expect(extraBytes(graphics.target) == 0, "描き場所に残っている")
    }

    @Test("描かれなくなった描き場所は、スケッチのフレームが進めば面を手放す", arguments: [Kind.split, .adding])
    func abandonedGraphicsAreReleased(_ kind: Kind) throws {
        let sketch = Scene()
        sketch.kind = kind
        let runtime = try makeRuntime(sketch)
        for _ in 0..<3 { try runtime.advance() }
        let graphics = try #require(sketch.graphics)
        try #require(extraBytes(graphics.target) > 0, "検査の前提: 描き場所が面を持っていない")
        for _ in 0...SurfaceReuse.remembered { try runtime.advance() }
        #expect(extraBytes(graphics.target) == 0, "\(extraBytes(graphics.target)) バイト残っている")
    }

    /// 止まっている間のコールバックが描き切らせた立体の奥行きと標本ごとの色は、次に描くフレームが引き継ぐ。間に
    /// 描かない回が何度挟まっても、手放さない。
    @Test("止まっている間に描いた途中の中身を持つ面は、描かない回が挟まっても手放さない")
    func contentsBetweenFramesSurviveIdleRounds() throws {
        func picture(idleRounds: Int) throws -> PixelBuffer {
            let gpu = try RenderDevice()
            let canvas = try CanvasFixture.make(gpu: gpu, width: 96, height: 96)
            try canvas.draw { canvas.background(0) }
            canvas.carriesOver = true
            canvas.noStroke()
            canvas.push { canvas.translate(48, 48, 0); canvas.fill(255, 0, 0); canvas.box(50) }
            _ = canvas.get(0, 0)
            canvas.carriesOver = false
            for _ in 0..<idleRounds { canvas.target.releaseReusedSurfaces() }
            try canvas.draw {
                canvas.noStroke()
                canvas.push { canvas.translate(60, 48, -40); canvas.fill(0, 0, 255); canvas.box(50) }
            }
            return try canvas.target.readPixels()
        }
        let (direct, idled) = (try picture(idleRounds: 0), try picture(idleRounds: 3))
        try #require(direct[48, 48].premultipliedRed > 0.5 && direct[48, 48].premultipliedBlue < 0.1, "前後関係が前提と違う")
        #expect(direct == idled)
    }
}

/// 4x の描き切りの memoryless の面を、使うコマンドが終わるまで手放さないこと (``RenderDevice/retireMemoryless(_:)``)。
/// GPU を要する。
///
/// 常駐の集合もコマンドもこの面の参照を持たないので、描く先が死んだ時点で参照が落ちると、GPU がパスを描いている
/// 途中で解放しうる。**見るのは参照の寿命だけで、面を使う仕事は GPU に積まない** — 約束が破れているときに GPU を
/// 止めないためである。「終わっていない」は時間でなく、投入していないコマンドと、答えの来ない投入で作る。
@Suite(
    "memoryless の面の手放し方",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct MemorylessSurfaceRetirementTests {
    /// 描く先と、その 4x の面への弱参照。面への強い参照は描く先だけが持つ。
    private final class Scene {
        private(set) var target: RenderTarget?
        private weak var color: (any MTLTexture)?
        private weak var stencil: (any MTLTexture)?
        private weak var depth: (any MTLTexture)?

        init(gpu: RenderDevice) throws {
            try autoreleasepool {
                let target = try RenderTarget(gpu: gpu, width: 16, height: 16)
                try target.prepareMultisample(holding: false)
                let surfaces = try #require(target.multisample)
                (color, stencil, depth) = (surfaces.color, surfaces.stencil, surfaces.depth)
                self.target = target
            }
        }

        /// まだ生きている面の数。弱参照を読むと参照が autorelease されうるので、読むたびに落とす。
        var alive: Int { autoreleasepool { [color, stencil, depth].count { $0 != nil } } }

        func dropTarget() { autoreleasepool { target = nil } }
    }

    @Test("組み立て中のコマンドがあれば、その 1 本が終わるまで持ち、終われば手放す")
    func surfacesOutliveTheOpenCommands() throws {
        let gpu = try RenderDevice()
        let scene = try Scene(gpu: gpu)
        try gpu.settle()
        try gpu.withCommands { commands throws(RenderFailure) in
            scene.dropTarget()
            #expect(scene.alive == 3, "コマンドを投入する前に、面が \(3 - scene.alive) 枚解放された")
            gpu.commit(commands)
        }
        try gpu.settle()
        #expect(scene.alive == 0, "コマンドが終わった後も、面を \(scene.alive) 枚抱えている")
        #expect(gpu.retiredResourceCount == 0)
    }

    @Test("投入済みの仕事が終わっていなければ、描く先を手放しても持つ")
    func surfacesOutliveSubmittedWork() throws {
        // 答えの来ない投入は、土台を畳むときの待ちを期限切れにする。プロセスの関所に印を立てないよう、自前の関所を渡す
        let gpu = try RenderDevice(
            device: #require(MTLCreateSystemDefaultDevice()), slotCount: 1, queueGate: CommandQueueGate())
        gpu.signalWaitLimit = .milliseconds(50)
        let scene = try Scene(gpu: gpu)
        gpu.addUnansweredSubmissionForTesting()
        scene.dropTarget()
        #expect(scene.alive == 3, "仕事が終わる前に、面が \(3 - scene.alive) 枚解放された")
    }

    /// 列に置いた描き場所は、投入した仕事が抱える。その仕事が終わり、抱えたものを手放している最中に描く先が
    /// 死んでも、面は同じ片付けで手放される。
    @Test("終わった仕事が最後に抱えていた描く先も、面を残さず手放す")
    func surfacesLeaveWithTheWorkThatHeldTheTarget() throws {
        let gpu = try RenderDevice()
        let scene = try Scene(gpu: gpu)
        try gpu.withCommands { commands throws(RenderFailure) in
            gpu.commit(commands, retaining: scene.target.map { [$0] } ?? [])
        }
        scene.dropTarget()
        #expect(scene.alive == 3, "描く先を抱えている仕事を片付ける前に、面が解放された")
        try gpu.settle()
        #expect(scene.alive == 0, "仕事が終わった後も、面を \(scene.alive) 枚抱えている")
        #expect(gpu.retiredResourceCount == 0 && gpu.heldResourceCount == 0)
    }
}
