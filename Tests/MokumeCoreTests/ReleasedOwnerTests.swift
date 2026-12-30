// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import Testing

@testable import MokumeCore

/// 持ち主を手放しても、投入済みの仕事が使う物は、その仕事が終わるまで生きている (#4349)。GPU を要する。
///
/// 見ているのは、常駐の集合に入れていない物 (``KeptForGPU``)。画素にも時間にも頼らず、
/// 弱い参照で数える。抱えた物が落ちるのは main actor の刈り (完了の知らせか ``RenderDevice/settle()``) だけなので、
/// main actor を譲らない間は、GPU がもう終わっていても残っている。
@Suite(
    "持ち主を手放した後の GPU の物",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
@MainActor struct ReleasedOwnerTests {
    private struct Watched {
        let name: String
        private(set) weak var object: AnyObject?
        init(_ name: String, _ object: Any) {
            self.name = name
            self.object = object as AnyObject
        }
    }

    enum Owner: String, CaseIterable {
        case canvas = "細かさを下げた canvas"
        case computation = "計算 (canvas は残す)"
        case output = "出力段を通した描画先"
        case presenter = "画面へ出す段"
        case inputs = "計算と画像の入力を使った canvas"
    }

    private static let fill =
        "kernel void fill(device float *out [[buffer(0)]], uint id [[thread_position_in_grid]]) { out[id] = 1; }"

    @Test("持ち主を手放しても、投入が終わるまで生きていて、終われば手放す", arguments: Owner.allCases)
    func survivesUntilTheSubmittedWorkFinishes(_ owner: Owner) throws {
        let gpu = try RenderDevice()
        // 投入の後まで残す持ち主。手放す側は `submit` の中で死ぬ
        let kept = try CanvasFixture.make(gpu: gpu, width: 16, height: 16)
        let watched = try autoreleasepool { try submit(as: owner, on: gpu, keeping: kept) }

        for one in watched {
            #expect(one.object != nil, "\(owner.rawValue): 投入が終わったと分かる前に、\(one.name) が解放された")
        }
        try autoreleasepool { try gpu.settle() }
        for one in watched {
            #expect(one.object == nil, "\(owner.rawValue): 投入が終わった後も、\(one.name) を抱え続けている")
        }
        #expect(gpu.heldResourceCount == 0)
    }

    /// 以後何も投げない土台では、次に刈る機会が来ない。終わった仕事の物を列へ積むと、そこに残り続ける。
    @Test("待つ仕事が無い土台で手放した物は、その場で解放し、抱えに残さない")
    func isNotHeldWhenNothingIsInFlight() throws {
        let gpu = try RenderDevice()
        // 1 度も投げていない土台
        weak var unused: NSObject?
        do {
            let object = NSObject()
            unused = object
            _ = KeptForGPU(object, gpu: gpu)
        }
        #expect(unused == nil)
        #expect(gpu.heldResourceCount == 0)

        // 投げた仕事が全部終わった土台
        let watched = try autoreleasepool {
            let target = try RenderTarget(gpu: gpu, width: 16, height: 16)
            _ = try target.encodeToImage()
            try gpu.settle()
            let pass = try #require(target.outputPassStorage)
            return [Watched("引数表", pass.argumentTable), Watched("パイプラインの状態", pass.state)]
        }
        for one in watched { #expect(one.object == nil, "終わった仕事の\(one.name) を抱えている") }
        #expect(gpu.heldResourceCount == 0)
    }

    /// 持ち主を作って 1 本投入し、待たずに手放す。返すのは、持ち主が抱えていた物の弱い参照。
    private func submit(as owner: Owner, on gpu: RenderDevice, keeping kept: Canvas) throws -> [Watched] {
        switch owner {
        case .canvas:
            let canvas = try Canvas(
                output: RenderTarget(gpu: gpu, width: 16, height: 16), gpu: gpu, pixelDensity: 0.5, upscale: .spatial)
            try canvas.draw {
                canvas.background(0)
                canvas.rect(2, 2, 8, 8)
                // 三角形の経路。4x の面を使わせる
                canvas.triangle(2, 2, 8, 2, 2, 8)
            }
            let surfaces = try #require(canvas.target.multisample)
            let effects = try canvas.effectPipeline()
            return [
                Watched("引数表", canvas.argumentTable),
                Watched("拡大の引数表", try effects.table(at: 0)),
                Watched("拡大のパイプラインの状態", try effects.builtinState(for: .enlarge)),
                Watched("4x の色の面", try #require(surfaces.color).object),
                Watched("4x の型板の面", surfaces.stencil.object),
                Watched("4x の奥行きの面", surfaces.depth.object),
            ]
        case .computation:
            let numbers = try kept.makeNumbers(count: 4)
            let computation = try kept.makeComputation(Self.fill, name: "fill")
            try kept.draw { kept.compute(computation, over: 4, writes: [numbers]) }
            return [Watched("計算のパイプラインの状態", computation.state)]
        case .output:
            let target = try RenderTarget(gpu: gpu, width: 16, height: 16)
            _ = try target.encodeToImage()
            let pass = try #require(target.outputPassStorage)
            return [Watched("引数表", pass.argumentTable), Watched("パイプラインの状態", pass.state)]
        case .presenter:
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let destination = try RenderTarget(gpu: gpu, width: 16, height: 16)
            try presenter.draw(kept.output, into: destination.texture)
            return [
                Watched("引数表", presenter.pipeline.argumentTable),
                Watched("パイプラインの状態", presenter.pipeline.state),
                Watched("サンプラー", presenter.pipeline.sampler.object),
            ]
        case .inputs:
            let canvas = try CanvasFixture.make(gpu: gpu, width: 16, height: 16)
            let numbers = try canvas.makeNumbers(count: 4)
            let computation = try canvas.makeComputation(Self.fill, name: "fill")
            // GPU で変換する大きさの画像。小さな入力は CPU の控えから写すだけで、引数表を使わない
            let side = 1024
            let image = try canvas.createImage(side, side)
            image.write(DisplayImage(width: side, height: side, bytes: Array(repeating: 127, count: side * side * 4)))
            try canvas.draw {
                canvas.compute(computation, over: 4, writes: [numbers])
                canvas.image(image, 0, 0, 16, 16)
            }
            var watched = [Watched("計算の引数表", try canvas.computePipeline().table(at: 0))]
            // 使ったスロットの表だけが作られている。写しから引いても、返るのは同じ表である
            for var pool in try #require(canvas.imageInputPass).tables {
                for index in 0..<pool.built { watched.append(Watched("画像の入力の引数表", try pool.table(at: index))) }
            }
            try #require(watched.count > 1, "検査の前提: 画像の入力が引数表を使っていない")
            return watched
        }
    }
}
