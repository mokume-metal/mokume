// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import MokumeTestSupport
import Testing

@testable import MokumeCore

/// 描き切りが GPU の完了を待たなくなったことと、それでも壊れないことの検査。GPU を要する。
///
/// **GPU が速い機械でも決定的にする。** 待ちが要るかどうかは GPU が終わっているかで
/// 決まるので、「まだ終わっていない」を構造で作る — 数百万回まわる計算を同じフレームに
/// 積み、描き切りが返った時点で GPU が確実に走っているようにする。回転が短すぎれば
/// `#require` が「何も見ていない」と名乗って赤くなる。
///
/// [#727](https://github.com/mokume-metal/mokume/issues/727)
///
/// **suite の中は直列に走らせる** ([#1999](https://github.com/mokume-metal/mokume/issues/1999))。
/// GPU を長く占める `spin` を並列の検査が同時に何本も積むと、GPU が command buffer を hang と
/// 判定して打ち切る (`kIOGPUCommandBufferCallbackErrorHang`)。立て直しでは同じ時刻に GPU に
/// いた**別の検査の仕事まで捨てられ** (`InnocentVictim`)、関係の無い suite が赤くなる。GPU は
/// 画面の描画と共有なので、重なれば WindowServer ごと止まる。回転を短くすると「まだ終わって
/// いない」を構造で作れなくなるので、回数は変えずに積む本数のほうを 1 本にする。
@Suite(
    "描き切りの待ち",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct FrameSyncTests {
    /// GPU を数十 ms 以上占める計算。**1 本の糸が長い依存の鎖をたどる**ので、幅を
    /// 広げても速くならず、最適化で畳まれもしない。
    private static let spin = """
        kernel void spin(device float *out [[buffer(0)]],
                         uint id [[thread_position_in_grid]])
        {
            float acc = 0.5;
            for (uint i = 0; i < 6000000u; ++i) { acc = fma(acc, 1.0000001f, 0.25f); }
            out[id] = acc;
        }
        """

    /// 渡された値を並びへ書く。**面をまたぐ順の検査が、書く側に使う**断片。
    private static let stamp = """
        kernel void stamp(device float *out [[buffer(0)]],
                          constant Values &values [[buffer(MOKUME_VALUES)]],
                          uint id [[thread_position_in_grid]])
        {
            out[id] = values.amount;
        }
        """

    /// 読んだ値をそのまま書き写す。
    private static let copy = """
        kernel void copy(device const float *from [[buffer(0)]],
                         device float *to [[buffer(1)]],
                         uint id [[thread_position_in_grid]])
        {
            to[id] = from[id];
        }
        """

    private struct Bench {
        let gpu: RenderDevice
        let canvas: Canvas
        let scratch: Numbers
        let spin: Computation

        /// このフレームの描き切りに、GPU を占める計算を積む。**`draw` の中で呼ぶ。**
        func keepGPUBusy() {
            canvas.compute(spin, over: 1, writes: [scratch])
        }

        /// **回転を積む検査は、冒頭で `defer { bench.leaveIdle() }` を置く** ([#1999])。
        ///
        /// 回転を投入したまま返ると、次の検査が自分の土台で積む回転と GPU の上で重なり、
        /// ドライバがどちらかを hang と見て打ち切る。立て直しでは同じ時刻の別の検査の仕事まで
        /// 捨てられる (下の「見終えたら GPU を空にして出る」・[#1063])。`defer` にするのは、
        /// `#require` が途中で抜けても片付けるため。`Bench` の `deinit` に置かないのは、
        /// 土台を手放したときの待ちを時間で測る検査が、その待ちを見なくなるため。
        ///
        /// [#1063]: https://github.com/mokume-metal/mokume/issues/1063
        /// [#1999]: https://github.com/mokume-metal/mokume/issues/1999
        func leaveIdle() {
            gpu.settleQuietly(orWarn: "検査の後片付けで GPU を待てなかった")
        }
    }

    /// - Parameter slotCount: コマンドの置き場の本数。`nil` なら既定。
    private func makeBench(width: Int = 32, height: Int = 32, slotCount: Int? = nil) throws -> Bench {
        let gpu: RenderDevice
        if let slotCount {
            guard let device = MTLCreateSystemDefaultDevice() else {
                throw RenderFailure.deviceUnavailable
            }
            gpu = try RenderDevice(device: device, slotCount: slotCount)
        } else {
            gpu = try RenderDevice()
        }
        let target = try RenderTarget(gpu: gpu, width: width, height: height)
        let canvas = try Canvas(target: target, gpu: gpu)
        let scratch = try canvas.makeNumbers(count: 1)
        let spin = try canvas.makeComputation(Self.spin, name: "spin")
        return Bench(gpu: gpu, canvas: canvas, scratch: scratch, spin: spin)
    }

    private let red = Color.linear(red: 1, green: 0, blue: 0)
    private let white = Color.linear(red: 1, green: 1, blue: 1)
    private let black = Color.linear(red: 0, green: 0, blue: 0)

    @Test("描き切りは GPU の完了を待たずに返り、画素を読むときに待つ")
    func flushReturnsBeforeTheGPUFinishes() throws {
        let bench = try makeBench()
        defer { bench.leaveIdle() }
        let canvas = bench.canvas

        try canvas.draw {
            bench.keepGPUBusy()
            canvas.background(black)
            canvas.fill(red)
            canvas.rect(0, 0, 32, 32)
        }
        // **ここが本題。** 待っていたら GPU はもう終わっている
        try #require(!bench.gpu.isIdle, "描き切りが返った時点で GPU が終わっている — 回転が短いか、待っている")

        let pixels = try canvas.target.readPixels()
        #expect(bench.gpu.isIdle, "画素を読んだ後なのに GPU が終わっていない")
        try #require(bench.gpu.blockingWaits > 0, "一度も止まっていない — 読む前の待ちが効いていない")
        // **alpha も見る。** 塗った背景は不透明なので、`a == 1` は「少なくとも背景は
        // 載っている」ことを言う。`red`/`green` だけでは、塗り直しの効いた黒と
        // 1 画素も書かれていない面 (`a == 0`) を分けられない — #1063 の起票は
        // そこを取り違えて「背景は載っているので後続の描画だけが落ちた」と読んでいた
        #expect(pixels[16, 16].alpha == 1, "面に 1 画素も書かれていない\(bench.gpu.faultNote())")
        #expect(pixels[16, 16].premultipliedRed == 1, "赤が載っていない\(bench.gpu.faultNote())")
        #expect(pixels[16, 16].premultipliedGreen == 0, "赤のはずの画素に緑が載っている\(bench.gpu.faultNote())")
    }

    @Test("数の並びへ書く口は待たず、読むと書いた値が返る")
    func numbersWriteWithoutWaiting() throws {
        let bench = try makeBench()
        defer { bench.leaveIdle() }
        let numbers = try bench.canvas.makeNumbers(count: 4)

        try bench.canvas.draw { bench.keepGPUBusy() }
        try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない")

        // **書く口は控えに積むだけ** (#749)。かつてはここで投入済みの全部を待っていた
        let before = bench.gpu.settleCalls
        numbers.set(1, at: 0)
        numbers.set([1, 2])
        numbers.fill(3)
        numbers.set(4, at: 3)
        #expect(bench.gpu.settleCalls == before, "書く口が待ちを頼んでいる")
        #expect(!bench.gpu.isIdle, "書いた時点で GPU が終わっている — どこかで待っている")

        // 読む口は控えを流してから待つので、書いた直後に読んでも書いた値が返る
        #expect(bench.canvas.read(numbers) == [3, 3, 3, 4], "控えが読み戻しに届いていない")
    }

    @Test("計算の結果を読む口は、溜まりが空でも待つ")
    func readingNumbersWaitsEvenWithNothingPending() throws {
        let bench = try makeBench()
        defer { bench.leaveIdle() }

        try bench.canvas.draw { bench.keepGPUBusy() }
        try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない")

        // 回転の結果は fma の鎖なので、1 つの値に収束している。0 (初期値) でなければ
        // 「終わってから読んだ」ことになる
        let values = bench.canvas.read(bench.scratch)
        #expect(bench.gpu.isIdle)
        #expect(values[0] != 0, "計算が終わる前の値を読んでいる\(bench.gpu.faultNote())")
    }

    @Test("画像を面へ送る口は待たず、描き切りが届ける")
    func imageUploadDoesNotWait() throws {
        let bench = try makeBench()
        defer { bench.leaveIdle() }
        let canvas = bench.canvas
        let image = try canvas.createImage(2, 2)

        try canvas.draw {
            bench.keepGPUBusy()
            canvas.image(image, 0, 0)
        }
        try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない")

        // CPU 側を書き換える (面へはまだ送らない)
        image.set(0, 0, red)
        var idleWhenPlaced = true
        let before = bench.gpu.settleCalls
        try canvas.draw {
            // 置くときに送りを頼むだけで、面へ書くのは描き切りの GPU 側のコピーである (#749)
            canvas.image(image, 0, 0)
            idleWhenPlaced = bench.gpu.isIdle
        }
        #expect(!idleWhenPlaced, "置いた時点で前のフレームの GPU が終わっている — 送りが待っている")
        #expect(bench.gpu.settleCalls == before, "送りが待ちを頼んでいる")
        #expect(!image.needsUpload, "描き切りの後も送り直しの旗が立っている")
    }

    /// 字形を焼く口は、以前は焼く直前に投入済みの全部を待っていた (#934)。#1792 で画像と同じ形に移した —
    /// 焼いた画素は控えに積み、描き切りが GPU 側のコピーで届ける。
    @Test("字形を焼く口は待たず、描き切りが届ける")
    func glyphBakingDoesNotWait() throws {
        let bench = try makeBench(width: 64, height: 64)
        defer { bench.leaveIdle() }
        let canvas = bench.canvas

        try canvas.draw { bench.keepGPUBusy() }
        try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない")

        var idleAfterBaking = true
        let before = bench.gpu.settleCalls
        try canvas.draw {
            // 初めて出る字形なので、ここで焼く
            canvas.text("A", 8, 40)
            idleAfterBaking = bench.gpu.isIdle
        }
        #expect(!idleAfterBaking, "字形を焼いた時点で、前のフレームの GPU が終わっている — 焼く口が待っている")
        #expect(bench.gpu.settleCalls == before, "字形を焼く口が待ちを頼んでいる")
    }

    @Test("前のフレームの GPU が読んでいる置き場を、次のフレームの CPU が書き換えない")
    func nextFrameDoesNotOverwriteBuffersStillBeingRead() throws {
        let bench = try makeBench()
        defer { bench.leaveIdle() }
        let canvas = bench.canvas

        // フレーム N: 左半分を白く。GPU はこの頂点をしばらく読み続ける
        try canvas.draw {
            bench.keepGPUBusy()
            canvas.background(black)
            canvas.fill(white)
            canvas.rect(0, 0, 16, 32)
        }
        try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない")

        // フレーム N+1: 右半分を赤く。同じ頂点の置き場へ書く — 待たずに書けば N の絵が壊れる
        // が、N の絵は上書きされるので、壊れは「N+1 の絵が期待と違う」形でしか見えない。
        // だから N+1 を単独で描いた絵と比べる
        try canvas.draw {
            canvas.background(black)
            canvas.fill(red)
            canvas.rect(16, 0, 16, 32)
        }
        let actual = try canvas.target.encodeForDisplay()

        let fresh = try makeBench()
        try fresh.canvas.draw {
            fresh.canvas.background(black)
            fresh.canvas.fill(red)
            fresh.canvas.rect(16, 0, 16, 32)
        }
        let expected = try fresh.canvas.target.encodeForDisplay()

        #expect(
            actual.bytes == expected.bytes,
            "絵が食い違う\(bench.gpu.faultNote())\(fresh.gpu.faultNote())")
    }

    // MARK: - フレームごとに書く置き場の環 (#754)

    /// 環が 1 周するのに要る描き切りの数より多く回す。
    private var framesPastOneLap: Int { RenderDevice.defaultSlotCount + 3 }

    @Test("GPU を占めたフレームの次のフレームは、書く前に投入済みの全完了を待たない")
    func theNextFrameWritesWithoutDrainingTheGPU() throws {
        let bench = try makeBench()
        defer { bench.leaveIdle() }
        let canvas = bench.canvas

        // **先に温める。** 置き場を初めて取るフレームは取り直しの中で待つので、
        // 「毎フレーム待っているか」を見るにはそこを過ぎてから測る
        for _ in 0..<framesPastOneLap {
            try canvas.draw {
                canvas.background(black)
                canvas.fill(red)
                canvas.rect(0, 0, 32, 32)
            }
        }

        try canvas.draw {
            bench.keepGPUBusy()
            canvas.background(black)
            canvas.fill(red)
            canvas.rect(0, 0, 32, 32)
        }
        try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない")

        let waits = bench.gpu.blockingWaits
        try canvas.draw {
            canvas.background(black)
            canvas.fill(white)
            canvas.rect(0, 0, 16, 32)
        }

        #expect(
            bench.gpu.blockingWaits == waits,
            "描き切りが投入済みの全完了を待っている — 環が効いていない")
        #expect(
            !bench.gpu.isIdle,
            "次のフレームを書き終えた時点で GPU が空いている — どこかで全完了を待っている")
    }

    /// 毎フレーム GPU 可視メモリへ書く口 ([#749])。
    ///
    /// [#749]: https://github.com/mokume-metal/mokume/issues/749
    enum FrameWriter: CaseIterable, CustomTestStringConvertible {
        /// 数の並びへ書き、それを読む計算を頼む。
        case numbers
        /// 粒を出して進める。
        case particles
        /// 画像を書き換えて置く。
        case image

        var testDescription: String {
            switch self {
            case .numbers: "数の並び"
            case .particles: "粒"
            case .image: "画像"
            }
        }
    }

    /// 書く口を使う場面。`use` は `draw` の中で呼び、`check` は最後のフレームの結果を見る。
    private struct WriterScene {
        let use: (Int) -> Void
        let check: () throws -> Void
    }

    private static let copyKernel = """
        kernel void copyInto(device const float *source [[buffer(0)]],
                             device float *out [[buffer(1)]],
                             uint id [[thread_position_in_grid]])
        {
            out[id] = source[id];
        }
        """

    /// 数の並びへ書く値。フレームごとに違うので、1 つ前のフレームの値を読めば落ちる。
    private static func written(at frame: Int) -> [Float] {
        (0..<4).map { Float(frame * 10 + $0) }
    }

    private func particleFrame(on canvas: Canvas, _ dust: Particles, _ randomness: inout Randomness) {
        canvas.background(black)
        canvas.emit(
            dust, from: .point(16, 16), toward: .plane(0...(2 * Float.pi)), rate: 600,
            speed: 10...30, life: 0.4...1.2, size: 2...4, color: white, using: &randomness)
        canvas.force(dust, [.gravity(0, 30)])
        canvas.particles(dust)
    }

    private func makeScene(_ writer: FrameWriter, on bench: Bench, lastFrame: Int) throws
        -> WriterScene
    {
        let canvas = bench.canvas
        switch writer {
        case .numbers:
            let numbers = try canvas.makeNumbers(count: 4)
            let copied = try canvas.makeNumbers(count: 4)
            let copy = try canvas.makeComputation(Self.copyKernel, name: "copyInto")
            return WriterScene(
                use: { frame in
                    numbers.set(Self.written(at: frame))
                    canvas.compute(copy, over: 4, reads: [numbers], writes: [copied])
                },
                check: {
                    #expect(
                        canvas.read(copied) == Self.written(at: lastFrame),
                        "計算が、そのフレームで書いた値を読んでいない\(bench.gpu.faultNote())")
                })
        case .particles:
            let dust = try canvas.makeParticles(count: 256)
            var randomness = Randomness(seed: 749)
            // **物差しは GPU を空けて同じ列を描いたもの。** 置くのが遅れたり、前のフレームの
            // 状態を踏み潰したりすれば、状態の並びが食い違う
            let reference = try makeBench()
            let referenceDust = try reference.canvas.makeParticles(count: 256)
            var referenceRandomness = Randomness(seed: 749)
            return WriterScene(
                use: { _ in self.particleFrame(on: canvas, dust, &randomness) },
                check: {
                    for _ in 0...lastFrame {
                        try reference.canvas.draw {
                            self.particleFrame(
                                on: reference.canvas, referenceDust, &referenceRandomness)
                        }
                    }
                    let state = canvas.read(dust.state)
                    #expect(state.contains { $0 != 0 }, "粒が 1 つも置かれていない")
                    #expect(
                        state == reference.canvas.read(referenceDust.state),
                        "GPU を回したまま進めた粒が、空けて進めた粒と食い違う\(bench.gpu.faultNote())")
                })
        case .image:
            let image = try canvas.createImage(2, 2)
            func color(_ frame: Int) -> Color { frame.isMultiple(of: 2) ? red : white }
            return WriterScene(
                use: { frame in
                    image.fill(color(frame))
                    canvas.background(black)
                    canvas.image(image, 0, 0, 32, 32)
                },
                check: {
                    let pixel = try canvas.target.readPixels()[16, 16]
                    let expected: Float = lastFrame.isMultiple(of: 2) ? 0 : 1
                    #expect(pixel.premultipliedRed == 1, "置いた画像が面に載っていない\(bench.gpu.faultNote())")
                    #expect(
                        pixel.premultipliedGreen == expected,
                        "面に載ったのが、そのフレームで書いた画素ではない\(bench.gpu.faultNote())")
                })
        }
    }

    /// 完了条件 1〜3 ([#749])。**待ちを書く口へ戻すと `blockingWaits` が増えて赤になる。**
    ///
    /// [#749]: https://github.com/mokume-metal/mokume/issues/749
    @Test(
        "GPU を占めたフレームの次のフレームで毎フレーム書く口を使っても、投入済みの全完了を待たない",
        arguments: FrameWriter.allCases)
    func frameWritersDoNotDrainTheGPU(_ writer: FrameWriter) throws {
        let bench = try makeBench()
        defer { bench.leaveIdle() }
        let canvas = bench.canvas
        let busyFrame = framesPastOneLap
        let scene = try makeScene(writer, on: bench, lastFrame: busyFrame + 1)

        // **先に温める。** 置き場 (控えの置き場を含む) を初めて取るフレームは取り直しの
        // 中で待つので、「毎フレーム待っているか」を見るにはそこを過ぎてから測る
        for frame in 0..<busyFrame {
            try canvas.draw { scene.use(frame) }
        }

        try canvas.draw {
            bench.keepGPUBusy()
            scene.use(busyFrame)
        }
        try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない")

        let waits = bench.gpu.blockingWaits
        try canvas.draw { scene.use(busyFrame + 1) }

        #expect(
            bench.gpu.blockingWaits == waits,
            "\(writer.testDescription)へ書く口が、投入済みの全完了を待っている")
        #expect(
            !bench.gpu.isIdle,
            "次のフレームを書き終えた時点で GPU が空いている — どこかで全完了を待っている")

        try scene.check()
    }

    /// [#1870] の完了条件 3。面をまたいでぶつかる頼みは、先に頼まれた面の計算を早く投入する。
    /// その投入は描き切りと同じく環を進めて名指しで待つだけで、**投入済みの全完了は待たない**。
    /// 全完了を待つ読み戻しの形 (`settle()`) へ戻すと `blockingWaits` が増えて赤になる。
    ///
    /// [#1870]: https://github.com/mokume-metal/mokume/issues/1870
    @Test("GPU を占めたフレームの次のフレームで、面をまたぐ順のために早く投入しても、全完了を待たない")
    func aCrossSurfaceOrderDoesNotDrainTheGPU() throws {
        let bench = try makeBench()
        let (gpu, canvas) = (bench.gpu, bench.canvas)
        let layer = try canvas.createGraphics(32, 32)
        let stamp = try canvas.makeComputation(Self.stamp, name: "stamp", values: ["amount": 3])
        let copy = try canvas.makeComputation(Self.copy, name: "copy")
        let source = try canvas.makeNumbers(count: 1)
        let copied = try canvas.makeNumbers(count: 1)
        // 本体が書いた並びを、描き場所が後から読む。描き場所の頼みが、本体の計算を先に投入させる
        func frame() throws {
            try canvas.draw {
                canvas.background(black)
                canvas.compute(stamp, over: 1, writes: [source])
                layer.beginDraw()
                layer.compute(copy, over: 1, reads: [source], writes: [copied])
                layer.endDraw()
            }
        }

        // **先に温める。** 置き場を初めて取るフレームは取り直しの中で待つ
        for _ in 0..<framesPastOneLap { try frame() }
        try gpu.settle()
        try canvas.draw { bench.keepGPUBusy() }
        try #require(!gpu.isIdle, "回転が短い — この検査は何も見ていない")

        let (waits, submitted) = (gpu.blockingWaits, gpu.submissionCount)
        try frame()

        // 早い投入 (本体の計算) ・描き場所の描き切り・本体の描き切り。早い投入が起きていなければ 2 本
        try #require(gpu.submissionCount - submitted == 3, "面をまたぐ順のための早い投入が起きていない")
        #expect(gpu.blockingWaits == waits, "早い投入が、投入済みの全完了を待っている")
        #expect(canvas.read(copied) == [3], "描き場所が、本体の書いた値を読めていない")
    }

    @Test("環は、そのスロットを読む投入が終わるまで返らない")
    func advancingWaitsForTheSubmissionThatReadsTheSlot() throws {
        let bench = try makeBench()
        defer { bench.leaveIdle() }
        // **描き切りが使う環とは別に、この検査だけの環を持つ。** 見たいのは機構そのもの
        // (進めて・記録して・1 周したら待つ) で、描き切りの都合を混ぜない
        let ring = FrameRing(gpu: bench.gpu)

        try ring.advance()
        try bench.canvas.draw { bench.keepGPUBusy() }
        // いま投入した描き切りが、このスロットの置き場を読む
        ring.noteSubmission()
        try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない")

        // 途中のスロットはまだ誰にも読まれていないので、待たずに通り抜ける
        for _ in 1..<ring.slotCount {
            try ring.advance()
            #expect(!bench.gpu.isIdle, "誰も読んでいないスロットで待っている")
        }

        // 1 周して戻ってきた。記録した投入が終わっていなければならない
        try ring.advance()
        #expect(
            bench.gpu.isIdle,
            "環が 1 周したのに、そのスロットを読む投入がまだ走っている — advance が待っていない")
    }

    @Test("環が浅い土台では、そのスロットを読む投入だけを待つ")
    func aShallowRingWaitsForItsOwnSlotOnly() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw RenderFailure.deviceUnavailable
        }
        // 置き場を 1 本にすると、**次の描き切りに必ず同じスロットが回ってくる**
        let gpu = try RenderDevice(device: device, slotCount: 1)
        defer { gpu.settleQuietly(orWarn: "検査の後片付けで GPU を待てなかった") }  // Bench.leaveIdle と同じ
        let target = try RenderTarget(gpu: gpu, width: 32, height: 32)
        let canvas = try Canvas(target: target, gpu: gpu)
        let scratch = try canvas.makeNumbers(count: 1)
        let spin = try canvas.makeComputation(Self.spin, name: "spin")

        func frame() throws {
            try canvas.draw {
                canvas.compute(spin, over: 1, writes: [scratch])
                canvas.background(black)
                canvas.fill(red)
                canvas.rect(0, 0, 32, 32)
            }
        }

        // **組み立ての待ちは数えない。** 描画先を透明な黒で塗る仕事や字形の面の用意は
        // 1 度きりで、フレームの経路には乗らない
        try frame()
        let waits = gpu.blockingWaits
        let ringWaits = gpu.ringWaits
        for _ in 0..<4 { try frame() }

        #expect(gpu.ringWaits > ringWaits, "環が 1 段しか無いのに一度も待っていない")
        #expect(
            gpu.blockingWaits == waits,
            "投入済みの全完了を待っている — 待ちが縮んでいない")
    }

    /// **見るのは絵で、見えるのは「置き場が分かれていること」である。**
    ///
    /// 環の**待ち**のほうはここでは見えない — コマンドの置き場の環が同じ深さで先に待つので、
    /// `advance()` の待ちを外しても絵は壊れない (実際に外して確かめた)。待ちが自分の
    /// 不変条件を自分で守っていることは、1 つ上の検査が直に見る。
    ///
    /// ここが見るのは、**スロットごとに別の置き場へ書いていること**である。1 本に戻すと、
    /// まだ読まれている置き場を次のフレームが書き潰し、帯が抜ける。差し出しを挟むのは
    /// コマンドの置き場の環を倍の速さで回して、覆いを 1.5 フレームぶんまで浅くするため。
    @Test("差し出しを挟んで環が 1 周しても、前のフレームが読んでいる置き場を書き換えない")
    func framesAcrossOneLapDoNotOverwriteBuffersStillBeingRead() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw RenderFailure.deviceUnavailable
        }
        let gpu = try RenderDevice(device: device)
        defer { gpu.settleQuietly(orWarn: "検査の後片付けで GPU を待てなかった") }  // Bench.leaveIdle と同じ
        let target = try RenderTarget(gpu: gpu, width: 64, height: 64)
        let canvas = try Canvas(target: target, gpu: gpu)
        let scratch = try canvas.makeNumbers(count: 1)
        let spin = try canvas.makeComputation(Self.spin, name: "spin")
        let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
        let layer = SurfaceFixture.make(device, size: 64)
        let bands = framesPastOneLap

        // **`background` を呼ばない**ので、フレームの絵は前のフレームの上に積み上がる
        // (描画先の読み込みが `.load` になる)。壊れたフレームの跡が最後まで残るので、
        // 1 度読むだけで全フレームぶんを見られる
        try canvas.draw {
            canvas.compute(spin, over: 1, writes: [scratch])
            canvas.background(black)
        }
        var presented = 0
        for band in 0..<bands {
            try canvas.draw {
                // **毎フレーム GPU を占める。** 占めなければ CPU が追いつかれてしまい、
                // 環が守っているのか偶然終わっていたのかが分けられない
                canvas.compute(spin, over: 1, writes: [scratch])
                Self.paintBand(on: canvas, at: band, of: bands)
            }
            if try presenter.present(target, to: layer) { presented += 1 }
        }
        try #require(!gpu.isIdle, "回転が短い — この検査は何も見ていない")
        try #require(presented > 0, "面を 1 度も取れていない — 差し出しが投入を積んでいない")

        let pixels = try canvas.target.readPixels()
        for band in 0..<bands {
            let expected = Self.bandColor(at: band, of: bands)
            let (x, y) = Self.bandProbe(at: band, of: bands)
            let actual = pixels[x, y]
            #expect(
                abs(actual.premultipliedRed - expected.premultipliedRed) < 0.02
                    && abs(actual.premultipliedGreen - expected.premultipliedGreen) < 0.02
                    && abs(actual.premultipliedBlue - expected.premultipliedBlue) < 0.02,
                """
                \(band) 本目の帯が壊れている (期待 \(expected)、実際 \(actual))。
                そのフレームの置き場を、次のフレームの CPU が読まれている間に書き換えている\
                \(gpu.faultNote())
                """)
        }
    }

    /// 1 フレームぶんの帯を描く。**列を 2 つ以上持たせる** — 切り取りを切り替えると
    /// 列が閉じるので、列ごとの置き場 (行列・値・材質・周囲) も同じフレームで 2 区画
    /// 使われる。
    private static func paintBand(on canvas: Canvas, at index: Int, of count: Int) {
        let height = 64 / Float(count)
        let top = Float(index) * height
        let color = bandColor(at: index, of: count)
        for half in 0..<2 {
            canvas.clip(Float(half) * 32, top, 32, height)
            canvas.fill(color)
            canvas.rect(0, top, 64, height)
        }
        canvas.noClip()
    }

    /// 帯ごとの色。**帯どうしを区別できる**ように、番号から作る。
    private static func bandColor(at index: Int, of count: Int) -> Color {
        let step = Float(index + 1) / Float(count + 1)
        return .linear(red: step, green: 1 - step, blue: 0.5)
    }

    /// その帯を代表する画素。帯の真ん中を見る (縁の丸めを踏まない)。
    private static func bandProbe(at index: Int, of count: Int) -> (Int, Int) {
        let height = 64 / count
        return (16, index * height + height / 2)
    }

    @Test("描画の土台を手放すときは、実行中のコマンドが終わるのを待つ")
    func droppingTheDeviceWaitsForInFlightWork() throws {
        // まず回転 1 回ぶんの長さを、同じ絵で測る (機械ごとに違うので自分で測る)。
        // **時計は眠っている間は進まない種類で、2 つの測りとも同じものを使う** — 眠りの間も
        // 進む時計 (`ContinuousClock`) だと、回転の測りの最中に眠ったときだけ回転が膨らみ、
        // 比べが偽の赤になる (#1940)
        let clock = SuspendingClock()
        let reference = try makeBench()
        let measured = clock.now
        try reference.canvas.draw { reference.keepGPUBusy() }
        try reference.gpu.settle()
        let spinDuration = clock.now - measured
        try #require(spinDuration > .milliseconds(20), "回転が短すぎて、待ちの有無を時間で分けられない")

        // 待たずに手放す。土台が畳まれる前に GPU の完了を待っていれば、その時間ぶんかかる
        let dropped = clock.now
        try autoreleasepool {
            let bench = try makeBench()
            try bench.canvas.draw { bench.keepGPUBusy() }
            try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない")
        }
        let dropDuration = clock.now - dropped
        #expect(
            dropDuration >= spinDuration / 2,
            "土台が GPU の完了を待たずに畳まれた (手放しに \(dropDuration)、回転は \(spinDuration))")
    }

    @Test("draw の中で作って手放した絵は、GPU が終わるまで生きる")
    func resourcesDroppedDuringDrawOutliveTheGPU() throws {
        let bench = try makeBench()
        let canvas = bench.canvas

        // 見るのは GPU が実際に読む面。`Image` そのものは列が抱えないので、利用者が
        // 手放せばすぐ消える (それでよい — GPU が読むのは面のほう)
        weak var droppedTexture: (any MTLTexture)?
        try canvas.draw {
            bench.keepGPUBusy()
            let image = creating({ try canvas.createImage(2, 2) })
            image?.set(0, 0, red)
            if let image { canvas.image(image, 0, 0) }
            droppedTexture = image?.texture
        }
        try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない")

        // 呼ぶ側の参照は落ちたが、GPU がまだ読んでいる間は生きている
        #expect(droppedTexture != nil, "GPU が読んでいる途中で面が解放された")
        #expect(bench.gpu.heldResourceCount > 0)

        try bench.gpu.settle()
        #expect(bench.gpu.heldResourceCount == 0, "終わったのに抱え続けている")
        // ここで消えるかどうかは常駐の集合が面を保持するかで決まる。保持するなら消えず、
        // それはそれで安全 (#738 が別に見ている)。だから消えることは要求しない
    }

    // MARK: - 出口へ渡す道 (#927)

    /// GPU を占めながら、フレームごとに白と黒を交互に塗るスケッチ。
    ///
    /// **色でフレームを言えるようにしてある。** 白と黒は 8 bit へ落ちても 255 と 0 の
    /// ままなので、受け取った絵がどのフレームのものかを画素 1 つで判定できる。
    final class BusyOutletSketch: Sketch {
        /// 走らせる前に差し込む (``Sketch`` は引数なしで作れる必要がある)。
        nonisolated(unsafe) static var declared: [any Outlet] = []

        private var spin: Computation?
        private var scratch: Numbers?

        static var settings: SketchSettings { SketchSettings(width: 32, height: 32) }
        var plugins: [any Plugin] { [OutletPlugin(outlets: Self.declared)] }

        /// フレーム `frame` で塗る明るさ (8 bit)。偶数フレームが白。
        static func brightness(atFrame frame: Int) -> UInt8 { frame % 2 == 0 ? 255 : 0 }

        func setup() {
            scratch = creating({ try makeNumbers(count: 1) })
            spin = creating({ try makeComputation(FrameSyncTests.spin, name: "spin") })
        }

        func draw() {
            if let spin, let scratch { compute(spin, over: 1, writes: [scratch]) }
            // 0〜255 の灰色で塗る (255 = 白・0 = 黒)
            background(Double(Self.brightness(atFrame: frameCount)))
        }
    }

    /// 出口を刺しただけの、**GPU を占めないスケッチ**。寿命の検査に使う。
    ///
    /// `BusyOutletSketch` を使い回せない — あちらは毎フレーム回転を積むので、
    /// `await` で main actor を明け渡す検査から使うと、明け渡した先で走る検査と
    /// GPU を取り合い、ドライバがどちらかを打ち切る ([#1063])。
    ///
    /// [#1063]: https://github.com/mokume-metal/mokume/issues/1063
    final class QuietOutletSketch: Sketch {
        nonisolated(unsafe) static var declared: [any Outlet] = []

        static var settings: SketchSettings { SketchSettings(width: 32, height: 32) }
        var plugins: [any Plugin] { [OutletPlugin(outlets: Self.declared)] }

        func draw() { background(0) }
    }

    struct OutletPlugin: Plugin {
        let outlets: [any Outlet]
        func register(into registry: PluginRegistry) {
            for outlet in outlets { registry.add(outlet: outlet) }
        }
    }

    /// 受け取ったフレームの番号と、絵の明るさを覚える出口。
    ///
    /// `readsBytes` が false なら ``OutputFrame/bytes()`` を呼ばない — **読み戻しを
    /// 払わない出口** (Syphon のように texture をそのまま渡す側) を模す。
    final class WatchingOutlet: Outlet {
        let readsBytes: Bool
        private(set) var frames: [(frame: Int, level: UInt8)] = []

        init(readsBytes: Bool) { self.readsBytes = readsBytes }

        func receive(_ frame: OutputFrame) {
            frames.append((frame.frame, readsBytes ? frame.bytes()[0, 0].0 : 0))
        }
    }

    private func makeOutletRuntime(_ outlets: [any Outlet]) throws -> (SketchRuntime, RenderDevice)
    {
        BusyOutletSketch.declared = outlets
        let gpu = try RenderDevice()
        return (try SketchRuntime(sketch: BusyOutletSketch(), gpu: gpu), gpu)
    }

    @Test("出口が刺さっていても、フレームは GPU の完了を待たずに返る")
    func framesWithOutletsDoNotDrainTheGPU() throws {
        // 読み戻しを払わない出口。**この形が毎フレーム全ドレインを踏んでいた** (#927)
        let outlet = WatchingOutlet(readsBytes: false)
        let (runtime, gpu) = try makeOutletRuntime([outlet])

        // **先に温める。** 置き場を初めて取るフレームは取り直しの中で待つ
        for _ in 0..<framesPastOneLap { try runtime.advance() }
        let drains = gpu.blockingWaits

        for _ in 0..<4 { try runtime.advance() }

        #expect(!gpu.isIdle, "フレームから返った時点で GPU が終わっている — 道が待っている")
        #expect(gpu.blockingWaits == drains, "出口へ渡す道が投入済みの全完了を待っている")
        #expect(outlet.frames.count > 0, "1 枚も配られていない")

        // **見終えたら GPU を空にして出る。** この検査は 10 フレームぶんの回転を投入したまま
        // 返るので、片付けないと次の検査が自分の土台で回転を積む間ずっと GPU に居残る。
        // 2 つの発行口が長い 1 糸の計算を持ち込むと、ドライバがどちらかを打ち切り、
        // **打ち切られた側は 1 画素も書かないのに合図は進む** ([#1063])。実測では、この
        // 1 行の有無で `FrameSyncTests` 30 回の打ち切りが 44 回と 0 回に分かれた。
        //
        // **土台の `isolated deinit` は当てにできない** ([#1076])。抱えている資源
        // (`held`) が土台を抱え返している間は誰も土台を畳めないので、「実行中のものが
        // 終わる前に畳まない」は**畳めるとき (= 待つものが無いとき) にしか発火しない**。
        // 片付けはここで明示的に行う。
        //
        // [#1063]: https://github.com/mokume-metal/mokume/issues/1063
        // [#1076]: https://github.com/mokume-metal/mokume/issues/1076
        try gpu.settle()
    }

    @Test("出口が受け取る絵は 1 枚遅れで届き、中身は確定している")
    func outletsReceiveASettledPictureOneFrameLate() throws {
        let outlet = WatchingOutlet(readsBytes: true)
        let (runtime, gpu) = try makeOutletRuntime([outlet])

        try runtime.advance()
        try #require(!gpu.isIdle, "回転が短い — この検査は何も見ていない")
        #expect(outlet.frames.isEmpty, "組んだフレームでそのまま配っている")

        try runtime.advance()
        try runtime.advance()
        // 閉じるときに、まだ配っていない最後の 1 枚が届く
        runtime.closePlugins()

        #expect(outlet.frames.map(\.frame) == [1, 2, 3], "1 枚遅れの並びになっていない")
        for received in outlet.frames {
            // **待たずに渡していれば、ここに 1 つ前のフレームの色が出る** (白黒が交互
            // なので、1 枚ずれれば必ず食い違う)
            #expect(
                received.level == BusyOutletSketch.brightness(atFrame: received.frame),
                "\(received.frame) 枚目の絵が組み上がる前に配られている\(gpu.faultNote())")
        }
    }

    // MARK: - 共有面へ差し出す道 (#748)

    /// ベンチの描画先を差し出す共有面と、焼く口。区画はファイルを置かないので作らない。
    private func makeSharedSurface(for bench: Bench) throws -> (SharedFrameSurface, FramePresenter) {
        let target = bench.canvas.output
        let directory = TestScratch.path("mokume-viewport", isDirectory: true)
        let shared = try SharedFrameSurface(
            gpu: bench.gpu, width: target.width, height: target.height, at: directory)
        let presenter = try FramePresenter(gpu: bench.gpu, pixelFormat: RenderTarget.pixelFormat)
        return (shared, presenter)
    }

    private func sharedNumbers(frame: Int) -> FrameNumbers {
        FrameNumbers(frameCount: frame, time: Double(frame) / 60, frameRate: nil, frameTimeMs: nil)
    }

    /// フレーム `frame` で塗る赤の強さ。**面が 1 周しても同じ値に戻らない** — 面は
    /// `slotCount` 枚で回るので、待たずに名乗れば同じ面の 1 周前の色が出る。7 と互いに素に
    /// しておけば、どの周期でも食い違う。8 分の 1 刻みなので半精度で丸まらない。
    private func sharedLevel(atFrame frame: Int) -> Float { Float(frame % 7 + 1) / 8 }

    @Test("共有面へ差し出しても、フレームは GPU の完了を待たずに返る")
    func sharedSurfaceWritesDoNotDrainTheGPU() throws {
        let bench = try makeBench()
        let canvas = bench.canvas
        let (shared, presenter) = try makeSharedSurface(for: bench)

        // **先に温める。** 置き場を初めて取るフレームは取り直しの中で待つ
        var frame = 0
        for _ in 0..<framesPastOneLap {
            frame += 1
            try canvas.draw { canvas.background(black) }
            try shared.write(canvas.output, using: presenter, numbers: sharedNumbers(frame: frame))
        }
        let drains = bench.gpu.blockingWaits

        for _ in 0..<4 {
            frame += 1
            try canvas.draw {
                bench.keepGPUBusy()
                canvas.background(black)
            }
            try shared.write(canvas.output, using: presenter, numbers: sharedNumbers(frame: frame))
        }

        #expect(!bench.gpu.isIdle, "書き込みから返った時点で GPU が終わっている — 面へ焼く道が待っている")
        #expect(bench.gpu.blockingWaits == drains, "面へ焼く道が投入済みの全完了を待っている")
        // **いま焼いた絵は名乗らない** (待たないので)。名乗りは焼きの結末を見てからなので、結末が
        // 合図より遅れて届く間は、もう 1 枚遅れうる (#2735)
        #expect(shared.frameNumber <= frame - 1, "いま焼いた絵まで名乗っている — 焼きを待っている")

        // **見終えたら GPU を空にして出る** (#1063。上の出口の検査と同じ理由)
        try bench.gpu.settle()
    }

    /// **置き場の環を深くして、GPU を数フレーム遅らせる。** 既定の 3 本では、次の差し出しを
    /// 開く口 (``RenderDevice`` の置き場の待ち) が 1 つ前のフレームの描画を待ち、その直後に
    /// 積まれた差し出しも読む前に終わってしまう — 名指しの待ちを外しても緑のままだった。
    /// 8 本あれば開く口が待つのは 4 フレーム前なので、控えの投入は名乗る時点で本当に終わって
    /// いない。
    ///
    /// **投入回数を観測回数の代わりにしない** (#3614)。焼きの結末は完了の合図より遅れて
    /// 届くので、書き込みだけを続けると、名乗りが見送られ続けて 1 枚も読めないことがある。
    /// 各面が名乗るまで期限付きで公開を試し、その面の画素を必ず照合する。結末を意図的に
    /// 遅らせた側でも同じ照合を通す。
    @Test("読み手が掴む共有面の中身は、その面が名乗る枚数の絵である", arguments: [false, true])
    func theNewestSharedSurfaceHoldsTheFrameItNames(holdBurnOutcomes: Bool) throws {
        let bench = try makeBench(slotCount: 8)
        defer {
            bench.gpu.releaseHeldOutcomesForTesting()
            bench.leaveIdle()
        }
        let canvas = bench.canvas
        let (shared, presenter) = try makeSharedSurface(for: bench)

        var checked = 0
        for frame in 1...(SharedFrameSurface.slotCount + 6) {
            try canvas.draw {
                bench.keepGPUBusy()
                canvas.background(Color.linear(red: sharedLevel(atFrame: frame), green: 0, blue: 0))
            }
            bench.gpu.holdsNextOutcomeForTesting = holdBurnOutcomes
            try shared.write(canvas.output, using: presenter, numbers: sharedNumbers(frame: frame))
            if frame == 1 { try #require(!bench.gpu.isIdle, "回転が短い — この検査は何も見ていない") }

            if holdBurnOutcomes {
                try shared.publishPending()
                #expect(
                    SharedFrameSurface.newest(among: shared.ids)?.frame != frame,
                    "結末の届いていない面を名乗った")
                bench.gpu.releaseHeldOutcomesForTesting()
            }

            // 焼いた投入より後にも仕事を残す。公開を待つために全 GPU 完了を待つ形にはしない。
            try canvas.draw { bench.keepGPUBusy() }
            let deadline = ContinuousClock.now + .seconds(RenderDevice.waitLimitSeconds)
            while SharedFrameSurface.newest(among: shared.ids)?.frame != frame,
                ContinuousClock.now < deadline
            {
                try shared.publishPending()
                if SharedFrameSurface.newest(among: shared.ids)?.frame != frame {
                    Thread.sleep(forTimeInterval: 0.001)
                }
            }
            let newest = try #require(
                SharedFrameSurface.newest(among: shared.ids),
                "\(frame) 枚目の公開を待っても、面が 1 枚も名乗らなかった")
            try #require(newest.frame == frame, "\(frame) 枚目の公開が期限までに届かなかった")
            let pixel = try #require(SharedSurfaceReader.pixel(id: newest.id, x: 16, y: 16))
            // **名指しで待たずに名乗れば、ここに同じ面の 1 周前の色が出る**
            #expect(
                pixel.red == sharedLevel(atFrame: newest.frame),
                "\(newest.frame) 枚目を名乗る面に、別のフレームの絵が載っている\(bench.gpu.faultNote())")
            checked += 1
        }
        #expect(checked >= SharedFrameSurface.slotCount + 2, "読み手が掴めた回数が少ない")
        try bench.gpu.settle()
    }

    // MARK: - 抱えている資源の手放し (#1076)

    /// 条件が満たされるまで待つ。
    ///
    /// **待つ側が main actor を明け渡す。** 完了の知らせは Metal 側の糸で届き、抱えて
    /// いる資源を刈るのは main actor へ渡してからなので、待つ側が回り続けていると渡す
    /// 先が空かない (`ShaderTests` の同名のヘルパと同じ理由・同じ形)。
    ///
    /// 期限は ``RenderDevice/waitLimitSeconds`` から取る — 壁時計の絶対値を検査に
    /// 書かないため。越えたら「届かなかった」として赤くする (`.timeLimit` は使わない。
    /// [#564](https://github.com/mokume-metal/mokume/issues/564))。
    private func waitUntil(
        _ condition: () -> Bool, within seconds: Double = Double(RenderDevice.waitLimitSeconds),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let deadline = DispatchTime.now() + seconds
        while !condition(), DispatchTime.now() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "\(seconds) 秒待っても届かなかった", sourceLocation: sourceLocation)
    }

    /// **これが [#1076] の芯である。** 抱えている資源を刈る契機が「次に誰かが土台へ
    /// 頼んだとき」しか無いと、最後のフレームの後は永久に刈られない。抱えた資源が土台を
    /// 抱え返している系統 (利用者の塗り・数の並び・利用者の効果・出口) では、それが
    /// そのまま保持環になり、土台が畳まれず GPU の仕事が居残る。
    ///
    /// [#1076]: https://github.com/mokume-metal/mokume/issues/1076
    @Test("抱えている資源は、誰も待たなくても完了の知らせで手放される")
    func heldResourcesGoOnCompletionWithoutAnyoneWaiting() async throws {
        let bench = try makeBench()
        let canvas = bench.canvas

        try canvas.draw {
            canvas.background(black)
            canvas.fill(red)
            canvas.rect(0, 0, 32, 32)
        }
        // **GPU を占めなくてよい。** 刈りは main actor へ渡ってから効くので、ここを
        // 明け渡すまでは絶対に走れない — 回転を積んで「まだ終わっていない」を作る必要が
        // ない。**積んではならない**でもある: 下の `await` で main actor を明け渡すと
        // 他の検査が割り込んで走るので、そこへ数十 ms の計算を残すと 2 つの発行口が
        // GPU を取り合い、打ち切りを招く (#1063)
        try #require(bench.gpu.heldResourceCount > 0, "投入したのに何も抱えていない")
        let settles = bench.gpu.settleCalls

        try await waitUntil { bench.gpu.heldResourceCount == 0 }
        #expect(bench.gpu.settleCalls == settles, "刈るために待ちを頼んでいる")
        // **手放されたのは、仕事が終わった後である。** 刈る契機が完了そのものなので、
        // 抱えていたものが無くなった時点で投入済みの仕事は全部終わっている — #727 の
        // 「実行中のものが終わる前に畳まない」は、この形では待つのではなく順序で満たされる
        #expect(bench.gpu.isIdle, "抱えているものが無いのに、まだ走っている")
    }

    /// 土台を抱え返す 4 系統。**どれも `held` から辿れる強参照の鎖である。**
    ///
    /// | 系統 | 鎖 |
    /// | --- | --- |
    /// | 利用者の塗り | `HeldFrame` → `Batch` → `Shape.Paint.shader` → `Shader.gpu` |
    /// | 数の並び | 同 → `Shape.Paint.numbers` → `Numbers.gpu` |
    /// | 利用者の効果 | `HeldFrame` → `Effect.custom` → `EffectShader.gpu` (と `.pipeline`) |
    /// | 出口 | `commit(_:retaining:)` へ渡す `EncodedImage` → `EncodedImage.gpu` |
    ///
    /// **型ごとに参照を弱くする手は採れない** — 利用者の効果は鎖が 2 本あるので片方を
    /// 弱くしても切れず、`Shape.Paint` に欄が増えるたびに漏れる。切るのは `held` の側で、
    /// それがこの検査群が守っているものである。
    enum HeldPath: String, CaseIterable {
        case userShader = "利用者の塗り"
        case numbers = "数の並び"
        case userEffect = "利用者の効果"
        case outlet = "出口"
    }

    @Test("土台を抱え返す資源を載せたフレームの後、土台は畳まれる", arguments: HeldPath.allCases)
    func aFrameHoldingTheDeviceStillReleasesIt(_ path: HeldPath) async throws {
        weak var device: RenderDevice?

        try autoreleasepool {
            if path == .outlet {
                // 出口の経路は走りが組む (`encodeToImage` が `EncodedImage` を抱えさせる)。
                // **GPU を占めないスケッチを使う** (`QuietOutletSketch` の doc の理由)
                QuietOutletSketch.declared = [WatchingOutlet(readsBytes: false)]
                let gpu = try RenderDevice()
                device = gpu
                let runtime = try SketchRuntime(sketch: QuietOutletSketch(), gpu: gpu)
                try runtime.advance()
                return
            }

            let gpu = try RenderDevice()
            device = gpu
            let target = try RenderTarget(gpu: gpu, width: 32, height: 32)
            let canvas = try Canvas(target: target, gpu: gpu)
            switch path {
            case .userShader:
                let shader = try canvas.makeShader(Self.flatShader)
                try canvas.draw {
                    canvas.background(black)
                    canvas.shader(shader)
                    canvas.rect(0, 0, 32, 32)
                }
            case .numbers:
                let shader = try canvas.makeShader(Self.flatShader)
                let numbers = try canvas.makeNumbers(count: 4)
                try canvas.draw {
                    canvas.background(black)
                    canvas.shader(shader)
                    canvas.numbers(numbers)
                    canvas.rect(0, 0, 32, 32)
                }
            case .userEffect:
                let effect = try canvas.makeEffect(
                    "float4 effect(Pixel in, Values values) { return mokume_at(in, in.place); }")
                try canvas.draw {
                    canvas.effects([.custom(effect)])
                    canvas.background(black)
                    canvas.fill(red)
                    canvas.rect(0, 0, 32, 32)
                }
            case .outlet:
                break
            }
        }

        try await waitUntil { device == nil }
    }

    /// 塗りが読む並びを 1 つ持つ断片。**中身は何でもよい** — 見たいのは鎖であって絵ではない。
    private static let flatShader =
        "float4 paint(Fragment in, Values values) { return float4(0.0, 1.0, 0.0, 1.0); }"

    /// 1 フレームの形。**投入が 1 フレームに複数あるもの**を含める — 合体すると、1 本の知らせが
    /// 別のフレームの投入の分までまとめて刈る ([#1594])。出口は描き切りの後に出力段を別に
    /// 投入するので、1 フレームに投入が 2 本になる (効果は描き切りと同じ投入に載るので増えない)。
    ///
    /// [#1594]: https://github.com/mokume-metal/mokume/issues/1594
    enum NoticeFrame: String, CaseIterable {
        case plain = "塗るだけ"
        case outlet = "出口を載せる"
    }

    /// 合体した知らせでも、**最後の投入まで誰も頼まずに刈られる** ([#1594])。
    ///
    /// main actor を譲らずに回して知らせを合体させ、そのあとで譲る。直した形では積んだ知らせは
    /// 1 本だけで、それが走るときに届いている最大の番号まで刈る。
    ///
    /// **控える番号の誤り (先に積んだ知らせの番号のまま刈る) は、この検査では赤くならない。**
    /// 刈る側は番号と合図の進んでいるほうまで刈り、譲って待つ間に合図が追いつくからである。
    /// 合図が遅れる並びは実物では起こせる保証が無いので、`CoalescedNoticesTests` が手で並べて
    /// 押さえる。ここが見るのは、合体しても誰も頼まずに畳めること ([#1076] の芯) である。
    ///
    /// [#1076]: https://github.com/mokume-metal/mokume/issues/1076
    /// [#1594]: https://github.com/mokume-metal/mokume/issues/1594
    @Test("譲らずに回して合体した知らせも、最後の投入まで誰も待たずに刈る", arguments: NoticeFrame.allCases)
    func coalescedNoticesReleaseTheLastSubmission(_ shape: NoticeFrame) async throws {
        let bench = try makeBench()
        let canvas = bench.canvas
        let frames = 200
        let first = bench.gpu.submissionCount

        for _ in 0..<frames {
            try canvas.draw {
                canvas.background(black)
                canvas.fill(red)
                canvas.rect(0, 0, 16, 16)
            }
            if shape == .outlet { _ = try canvas.target.encodeToImage() }
        }
        let submitted = bench.gpu.submissionCount - first
        if shape == .outlet {
            try #require(
                submitted > UInt64(frames), "検査の前提: 出口を載せても 1 フレームに投入が 1 本しかない")
        }

        // **ここまで main actor を譲らない。** 届くのを待つ間も譲らずに眠る
        try #require(bench.gpu.awaitNoticesWithoutYielding(), "知らせが全部届かなかった")
        #expect(bench.gpu.queuedNoticeCount <= 1, "知らせが合体していない")

        let settles = bench.gpu.settleCalls
        let runs = bench.gpu.noticeRuns
        try await waitUntil {
            bench.gpu.heldResourceCount == 0 && bench.gpu.retiredResourceCount == 0
        }
        // **積まれた `Task` の数は、走った側で数える** (反証 3)。器の数え (`queuedNoticeCount`)
        // は器の答えしか映さず、ハンドラが答えを無視して毎回積んでも 1 に見える。main の列は
        // 積まれた順に捌かれるので、少し眠ってから数えれば、溜まっていた分はすべて走り終えている
        try await Task.sleep(for: .milliseconds(100))
        #expect(
            bench.gpu.noticeRuns - runs <= 1,
            """
            譲らずに \(frames) フレーム (投入 \(submitted) 本) 回した後で譲ったら、完了の知らせが \
            \(bench.gpu.noticeRuns - runs) 本走った。main actor へ積む知らせが合体していない
            ([#1594](https://github.com/mokume-metal/mokume/issues/1594))。
            """)
        #expect(bench.gpu.settleCalls == settles, "刈るために待ちを頼んでいる")
        #expect(bench.gpu.queuedNoticeCount == 0, "譲った後も走っていない知らせが残っている")
        #expect(bench.gpu.isIdle, "抱えているものが無いのに、まだ走っている")
    }

    /// 二次被害のほう。**環が生きている間は `Numbers` の `deinit` も走らない**ので、
    /// 置き場が常駐の集合から外れないまま残る ([#738] が閉じた穴が、その間だけ開く)。
    ///
    /// [#738]: https://github.com/mokume-metal/mokume/issues/738
    @Test("持ち主が死んだ置き場は、誰も待たなくても常駐から外れる")
    func retiredStorageLeavesResidencyOnCompletion() async throws {
        let bench = try makeBench()
        let canvas = bench.canvas
        let shader = try canvas.makeShader(Self.flatShader)
        weak var numbers: Numbers?

        try autoreleasepool {
            let owned = try canvas.makeNumbers(count: 4)
            numbers = owned
            try canvas.draw {
                // 回転は積まない (上の検査と同じ理由)
                canvas.background(black)
                canvas.shader(shader)
                canvas.numbers(owned)
                canvas.rect(0, 0, 32, 32)
                // **面の手も離す。** ここを外すと `Canvas` が「これから描くものが読む並び」
                // として持ち続けるので、見たい鎖 (`held` → `Paint` → `Numbers`) の
                // 代わりに面の寿命を見てしまう
                canvas.resetNumbers()
            }
        }
        // GPU がまだ読んでいる間は、呼ぶ側が手放しても生きている
        try #require(numbers != nil, "GPU が読んでいる途中で置き場が解放された")

        try await waitUntil { numbers == nil }
        #expect(bench.gpu.retiredResourceCount == 0, "常駐から外す番を待ったまま残っている")
    }
}
