// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import MokumeCore

/// 長く回しても重くならないことを、**多数フレームで数えて**見る。
///
/// ## なぜ数える形でしか見られないか
///
/// 「毎フレーム走る経路は、フレームごとに新しい置き場を確保しない」は、破れても例外が
/// 出ない。絵は正しく出たまま、走らせ続けたときにだけ少しずつ重くなる。単発の検査では
/// 1 度目の確保と 2 度目の確保が見分けられないので、**回した数だけ増えるかどうか**を
/// 見るしかない (親フェーズ [#385] の全体条件 2)。
///
/// ## 数えるものは既にある
///
/// ``RenderDevice`` を通して確保した資源はすべて ``RenderDevice/makeResident(_:)`` を
/// 通り、常駐の集合に入る。集合から外れるのは差し出す面の環だけなので、
/// `residencySet.allocationCount` は**この土台が確保した資源の総数**そのものである。
/// 数えるための機構を足していないのは、既にあるもので測れるからである ([ADR-0008])。
///
/// ## footprint では数えない
///
/// **物理メモリ (`phys_footprint`) は、読む時刻で数字が変わる。** 手元で漏れを疑って
/// footprint を読むときは、次の 2 つを踏まえる — 踏まえずに読んだ数字で、伸びていない
/// ものを「伸び続ける」と起票したことがある ([#1209])。
///
/// - **基準も終点も、``RenderDevice/settle()`` の直後ではなく少し待ってから読む。**
///   直後は解放が OS に返り切る前を読む。#1209 の実測では、描かない `Canvas` を 128 回
///   作り捨てた直後が +57 MiB、0.25 秒後が +2 MiB だった
/// - **GPU の仕事を投入しない回し方では、外す番を待つ列が `settle()` まで溜まる。**
///   ``RenderDevice/retire(_:)`` は番を控えるだけなので、1 度も描かずに作り捨てると
///   N 回分を最後の `settle()` まで常駐の集合が抱える。`settle()` の**後**に
///   `allocationCount` を数えると 0 に見えるので、溜まり方を見るなら**前**に
///   ``RenderDevice/retiredResourceCount`` も読む
///
/// 実測の表と、計測に使った検査は [#1209] にある。
///
/// ## 何を回すか
///
/// M6 で足した段を**全部載せた 1 フレーム**を回す — 計算・粒・効果・拡大・描き場所・
/// 出力段。段ごとに分けて回すと、段と段の間で作られるもの (拡大の中間の面など) が
/// どちらの検査にも入らない。
///
/// [#385]: https://github.com/mokume-metal/mokume/issues/385
/// [#1209]: https://github.com/mokume-metal/mokume/issues/1209
/// [ADR-0008]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0008-mechanism-needs-demonstrated-harm.md
@Suite(
    "長く回しても増えない",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct FrameGrowthTests {
    /// 温めるフレーム数。**最初の数フレームは確保して当たり前**なので数えない
    /// (置き場は要る分だけ、要るときに作られる)。
    private static let warmUp = 24
    /// 数えるフレーム数。温めたあとの伸びは、ここに比例して出る。
    private static let longRun = 200

    @Test("毎フレーム走る経路が、フレームごとに置き場を確保しない")
    func theFramePathStopsAllocating() throws {
        let gpu = try RenderDevice()
        let stage = try Stage(gpu: gpu)

        for _ in 0..<Self.warmUp { try stage.frame() }
        let settled = gpu.residencySet.allocationCount

        for _ in 0..<Self.longRun { try stage.frame() }
        let after = gpu.residencySet.allocationCount

        #expect(
            after == settled,
            """
            \(Self.longRun) フレームで置き場が \(after - settled) 個増えた
            (温めた後は 1 つも増えないはず)。

            毎フレーム走る経路のどこかが、フレームごとに新しい置き場を作っている
            ([ADR-0023] 決定 5)。破れても例外は出ず、長く走らせたときにだけ重くなるので、
            ここで止める。増えた数がフレーム数に比例していれば毎フレーム 1 つ、
            粒の数に比例していれば粒ごとに 1 つである。
            """)
    }

    /// 完了の知らせは、main actor を譲らずに回す間も溜まらない ([#1594])。
    ///
    /// **この関数は同期で、待つ間も main actor を譲らない。** 知らせは main actor へ積まれて
    /// から走るので、譲れば走ってしまい、溜まり方が見えなくなる。ウィンドウを出さない書き出しや
    /// 検査のループがこの形で `advance()` を回す — 誰が叩くかは外側の話
    /// (``SketchRuntime`` の説明) なので、叩き方で溜まり方が変わってはならない。
    ///
    /// 直す前は、投入ごとに 1 本積んでいた。N 枚で N 本以上 (1 枚に投入が 1 本以上ある) 溜まり、
    /// 譲るまで 1 本も走らなかった。
    ///
    /// **ここが読むのは器の数え (`queuedNoticeCount`) である。** ハンドラが器の答えを無視して
    /// 毎回積む誤りはここでは赤くならない (譲らない限り走った数は数えられない)。積まれた
    /// `Task` の数は、譲った後に走った回数として `FrameSyncTests` の
    /// `coalescedNoticesReleaseTheLastSubmission` が数える。
    ///
    /// [#1594]: https://github.com/mokume-metal/mokume/issues/1594
    @Test("main actor を譲らずにフレームを回しても、完了の知らせは 1 本までしか積まれない")
    func completionNoticesDoNotPileUpWithoutYielding() throws {
        let gpu = try RenderDevice()
        let target = try RenderTarget(gpu: gpu, width: 32, height: 32)
        let canvas = try Canvas(target: target, gpu: gpu)
        for _ in 0..<Self.longRun {
            try canvas.draw {
                canvas.background(.display(red: 0, green: 0, blue: 0))
                canvas.rect(4, 4, 8, 8)
            }
        }

        try #require(
            gpu.awaitNoticesWithoutYielding(),
            "\(gpu.submissionCount) 本の投入に、知らせが \(gpu.arrivedNoticeCount) 本しか届いていない")
        #expect(
            gpu.queuedNoticeCount <= 1,
            """
            main actor を譲らずに \(Self.longRun) フレーム (投入 \(gpu.submissionCount) 本) 回したら、\
            走っていない完了の知らせが \(gpu.queuedNoticeCount) 本溜まった。

            知らせは main actor が空くまで走れない。投入ごとに積むと、譲らないループでは
            フレームに比例して溜まり続ける ([#1594](https://github.com/mokume-metal/mokume/issues/1594))。
            """)
    }

    /// 置き場を取り直させる回数。倍増で伸びるので、**要求を毎回倍にする**。
    private static let regrowths = 6

    @Test("置き場を何度も取り直しても、常駐の集合が増え続けない")
    func regrowingBuffersDoesNotPileUpResidency() throws {
        let gpu = try RenderDevice()
        let target = try RenderTarget(gpu: gpu, width: 64, height: 64)
        let canvas = try Canvas(target: target, gpu: gpu)

        /// 図形を `count` 個置く 1 フレーム。数を増やすと置き場が足りなくなり、
        /// ``GrowableBuffer`` が全スロットを取り直す。
        func frame(shapes count: Int) throws {
            try canvas.draw {
                canvas.background(.linear(red: 0, green: 0, blue: 0))
                canvas.noStroke()
                for index in 0..<count {
                    canvas.fill(.linear(red: Float(index % 8) / 8, green: 0.4, blue: 0.6))
                    canvas.rect(Float(index % 64), Float((index / 64) % 64), 1, 1)
                }
            }
        }

        // **環のスロットが全部埋まるまで温める。** 最初にそのスロットが回ってきた
        // フレームは確保して当たり前である
        for _ in 0..<RenderDevice.defaultSlotCount { try frame(shapes: 64) }
        let settled = gpu.residencySet.allocationCount

        var shapes = 64
        for _ in 0..<Self.regrowths {
            shapes *= 2
            for _ in 0..<RenderDevice.defaultSlotCount { try frame(shapes: shapes) }
        }
        let after = gpu.residencySet.allocationCount

        #expect(
            after == settled,
            """
            置き場を \(Self.regrowths) 回取り直したら、常駐の集合が \(after - settled) 個増えた
            (取り直しは古いほうを外すので、増減 0 のはず)。

            倍増で使い回す置き場が、取り直した古いほうを常駐の集合から外していない
            ([#738](https://github.com/mokume-metal/mokume/issues/738))。絵は正しく出たまま、
            長く走らせたときにだけメモリを食う。
            """)
    }

    // MARK: - 死んだ資源が常駐から外れる

    // 上の 2 本と見ているものが違う。あちらは「毎フレーム確保しない」で、こちらは
    // **確保したものが死んだときに常駐から外れるか**である。常駐の集合は入れたものを
    // 抱えるので、外す手を通さない限り、持ち主が死んでも中身は解放されない (#738)。

    /// 字形の面を広げさせる回数。256 → 2048 まで 3 段。**上限まで行かせない** —
    /// 4096 の面は 1 枚で 128 MiB あり、検査の費用が跳ね上がる。
    private static let atlasGrowths = 3

    @Test("字形の面を広げても、常駐の集合が増え続けない")
    func regrowingTheGlyphAtlasDoesNotPileUpResidency() throws {
        let gpu = try RenderDevice()
        let atlas = try GlyphAtlas(gpu: gpu)
        let settled = gpu.residencySet.allocationCount

        for _ in 0..<Self.atlasGrowths { try atlas.grow(gpu: gpu) }
        // 退かせたものが外れるのは、投入済みのコマンドが終わってからである
        try gpu.settle()
        let after = gpu.residencySet.allocationCount

        #expect(
            after == settled,
            """
            字形の面を \(Self.atlasGrowths) 回広げたら、常駐の集合が \(after - settled) 個増えた
            (広げるのは取り直しなので、増減 0 のはず)。

            `GlyphAtlas.grow` が前の面を常駐から退かせていない
            ([#738](https://github.com/mokume-metal/mokume/issues/738))。面は 256 から
            4096 まで倍々に育つので、外さないと最後は 1 枚 128 MiB の面まで全部残る。
            """)
        #expect(atlas.size == GlyphAtlas.initialSize << Self.atlasGrowths)
    }

    /// 作っては手放す回数。
    private static let churns = 32

    @Test("絵を作っては手放しても、常駐の集合が増え続けない")
    func discardedImagesLeaveTheResidencySet() throws {
        let gpu = try RenderDevice()
        let target = try RenderTarget(gpu: gpu, width: 32, height: 32)
        let canvas = try Canvas(target: target, gpu: gpu)

        // 2 枚目までは作って当たり前 (描き足すときの絵の写しは、2 度使った面だけが持ち続ける)。その後の伸びを見る
        for _ in 0..<2 {
            let first = try canvas.createImage(16, 16)
            try canvas.draw { canvas.image(first, 0, 0) }
        }
        try gpu.settle()
        let settled = gpu.residencySet.allocationCount

        for _ in 0..<Self.churns {
            let picture = try canvas.createImage(16, 16)
            try canvas.draw { canvas.image(picture, 0, 0) }
        }
        try gpu.settle()
        let after = gpu.residencySet.allocationCount

        #expect(
            after == settled,
            """
            絵を \(Self.churns) 枚作って手放したら、常駐の集合が \(after - settled) 個残った
            (手放した絵の面は外れるはずなので、増減 0)。

            `Image` が死んでも面が常駐の集合に抱えられたままだと、絵そのものが解放されない
            ([#738](https://github.com/mokume-metal/mokume/issues/738))。`draw()` の中で
            `loadImage` を呼ぶ書き方は、これでフレームごとに 1 枚ずつ積む。
            """)
    }

    // 下の 2 本は、束や形が面を**持ち主ごと**抱えるようにした ([#1079]・[#1178]) ことで
    // 開きうる穴を見る。持ち主を抱える側が手放し忘れると、今度は外れないまま積む。
    //
    // [#1079]: https://github.com/mokume-metal/mokume/issues/1079
    // [#1178]: https://github.com/mokume-metal/mokume/issues/1178

    @Test("draw の中で絵を作っては手放しても、常駐の集合が増え続けない")
    func picturesDiscardedInsideDrawLeaveTheResidencySet() throws {
        let gpu = try RenderDevice()
        let target = try RenderTarget(gpu: gpu, width: 32, height: 32)
        let canvas = try Canvas(target: target, gpu: gpu)

        func frame() throws {
            var failure: (any Error)?
            try canvas.draw {
                do {
                    let picture = try canvas.createImage(16, 16)
                    canvas.image(picture, 0, 0)
                } catch {
                    failure = error
                }
            }
            if let failure { throw failure }
        }

        try frame()
        try frame()
        try gpu.settle()
        let settled = gpu.residencySet.allocationCount

        for _ in 0..<Self.churns { try frame() }
        try gpu.settle()
        let after = gpu.residencySet.allocationCount

        #expect(
            after == settled,
            """
            draw の中で絵を \(Self.churns) 枚作って手放したら、常駐の集合が \(after - settled) 個
            残った (増減 0 のはず)。

            列や描き場所が、読み終えた後も絵の持ち主を抱え続けている。**最後に置いた 1 枚が
            残るだけならここでは赤くならない** (温めた値にも 1 枚含まれる) — そちらは
            `ResidencyReaderTests` の各検査の末尾 (読み終えた後に外れる) が見る。
            """)
        #expect(gpu.retiredResourceCount == 0)
    }

    @Test("絵や字を含む形を作っては手放しても、常駐の集合が増え続けない")
    func discardedShapesLeaveTheResidencySet() throws {
        let gpu = try RenderDevice()
        let target = try RenderTarget(gpu: gpu, width: 32, height: 32)
        let canvas = try Canvas(target: target, gpu: gpu)

        func churn() throws {
            let picture = try canvas.createImage(16, 16)
            let shape = canvas.createShape {
                canvas.image(picture, 0, 0)
                canvas.text("mokume", 2, 16)
            }
            try canvas.draw { canvas.shape(shape, 0, 0) }
        }

        try churn()
        try churn()
        try gpu.settle()
        let settled = gpu.residencySet.allocationCount

        for _ in 0..<Self.churns { try churn() }
        try gpu.settle()
        let after = gpu.residencySet.allocationCount

        #expect(
            after == settled,
            """
            絵と字を含む形を \(Self.churns) 個作って手放したら、常駐の集合が \(after - settled) 個
            残った (増減 0 のはず)。形の区間が抱える持ち主が、形を手放しても解放されていない。
            """)
        #expect(gpu.retiredResourceCount == 0)
    }

    // 下の 2 本は、描き場所を作っては捨てる書き方で積んでいた持ち主を見る ([#795])。
    // 描き場所 1 つは描画先 (色・奥行き)・`Canvas` 自身の置き場・環に載る置き場の最終
    // 世代を持ち、影や効果や出力段を通すとさらに持つ。**どれか 1 つが退かなくても赤くなる**
    // よう、1 本目は描き場所の基本の形を、2 本目は段を全部通した形を回す。
    //
    // [#795]: https://github.com/mokume-metal/mokume/issues/795

    @Test("描き場所を作っては手放しても、常駐の集合が増え続けない")
    func discardedGraphicsLeaveTheResidencySet() throws {
        let gpu = try RenderDevice()
        let target = try RenderTarget(gpu: gpu, width: 32, height: 32)
        let canvas = try Canvas(target: target, gpu: gpu)

        func churn() throws {
            let graphics = try canvas.createGraphics(16, 16)
            // **1 度は描く。** 描かないと環に載る置き場も焼いていない影の面も作られず、
            // それらを退かせ忘れても数が動かない
            try graphics.draw {
                graphics.background(.linear(red: 0, green: 0, blue: 0))
                graphics.noStroke()
                graphics.circle(8, 8, 6)
                graphics.box(4)
            }
            try canvas.draw { canvas.image(graphics, 0, 0) }
        }

        try churn()
        try churn()
        try gpu.settle()
        let settled = gpu.residencySet.allocationCount

        for _ in 0..<Self.churns { try churn() }
        try gpu.settle()
        let after = gpu.residencySet.allocationCount

        #expect(
            after == settled,
            """
            描き場所を \(Self.churns) 個作って手放したら、常駐の集合が \(after - settled) 個
            残った (増減 0 のはず)。

            描画先 (`RenderTarget`)・`Canvas` 自身の置き場・環に載る置き場 (`GrowableBuffer`)
            のどれかが、持ち主が死んでも常駐から退いていない
            ([#795](https://github.com/mokume-metal/mokume/issues/795))。
            """)
        #expect(gpu.retiredResourceCount == 0)
    }

    @Test("影・効果・拡大・出力段を通した描き場所を作っては手放しても、常駐の集合が増え続けない")
    func discardedStagedGraphicsLeaveTheResidencySet() throws {
        let gpu = try RenderDevice()

        func churn() throws {
            let output = try RenderTarget(gpu: gpu, width: 32, height: 32)
            // 描く細かさを落として、拡大の段 (前のフレームの控え) と内側の描く先を立てる
            let canvas = try Canvas(output: output, gpu: gpu, pixelDensity: 0.5, upscale: .temporal)
            try canvas.draw {
                canvas.background(.linear(red: 0.1, green: 0.1, blue: 0.1))
                canvas.directionalLight(.linear(red: 1, green: 1, blue: 1), -0.6, 0.6, -0.5)
                canvas.shadows(true)
                canvas.shadowDetail(ShadowMap.detailRange.lowerBound)
                canvas.noStroke()
                canvas.box(8)
                canvas.effects([.bloom(amount: 0.5, threshold: 0.4, radius: 8)])
            }
            // 画素の写しと、出力段の置き場・パイプライン
            _ = output.pixels
            _ = try output.encodeToImage().read()
        }

        try churn()
        try gpu.settle()
        let settled = gpu.residencySet.allocationCount

        for _ in 0..<Self.churns { try churn() }
        try gpu.settle()
        let after = gpu.residencySet.allocationCount

        #expect(
            after == settled,
            """
            影・効果・拡大・出力段を通した描き場所を \(Self.churns) 個作って手放したら、
            常駐の集合が \(after - settled) 個残った (増減 0 のはず)。

            焼き付け先 (`ShadowMap`)・段の途中の絵 (`StageImage`)・画素の写し (`PixelMirror`)・
            出力段 (`EncodedImage` / `OutputPass`) のどれかが、持ち主が死んでも常駐から退いて
            いない ([#795](https://github.com/mokume-metal/mokume/issues/795))。
            """)
        #expect(gpu.retiredResourceCount == 0)
    }

    /// 断片と計算を作っては手放す回数。**組み立てが要るので少なくする。**
    private static let shaderChurns = 8

    @Test("断片・計算を作っては手放しても、常駐の集合と控えが増え続けない")
    func discardedShadersLeaveTheCanvas() throws {
        let gpu = try RenderDevice()
        let target = try RenderTarget(gpu: gpu, width: 32, height: 32)
        let canvas = try Canvas(target: target, gpu: gpu)

        func churn() throws {
            let computation = try canvas.makeComputation(
                """
                kernel void churn(device float *field [[buffer(0)]],
                                  constant Values &values [[buffer(MOKUME_VALUES)]],
                                  uint id [[thread_position_in_grid]])
                {
                    field[id] = values.tone;
                }
                """,
                name: "churn", values: ["tone": .number(1)])
            let field = try canvas.makeNumbers(count: 16)
            try canvas.draw { canvas.compute(computation, over: 16, writes: [field]) }
        }

        try churn()
        try gpu.settle()
        let settled = gpu.residencySet.allocationCount

        for _ in 0..<Self.shaderChurns { try churn() }
        try gpu.settle()
        let after = gpu.residencySet.allocationCount

        #expect(
            after == settled,
            """
            計算と数の並びを \(Self.shaderChurns) 回作って手放したら、
            常駐の集合が \(after - settled) 個残った (増減 0 のはず)。

            作った計算を面が強く抱え続けると、値の置き場も数の並びも死ねない
            ([#738](https://github.com/mokume-metal/mokume/issues/738))。
            """)
        #expect(
            canvas.computations.count <= 1,
            """
            手放した計算の控えが \(canvas.computations.count) 個ぶん面に残っている
            (残ってよいのは、いちばん最後に足した 1 つの入れ物だけ)。
            観測へ失敗を載せるための控えは、**弱く**持てば足りる。
            """)
    }

    /// 段を全部載せた 1 フレーム。**フレームをまたいで持つものは、ここで 1 度だけ作る。**
    private final class Stage {
        /// 場の細かさ。
        static let cells = 256

        let target: RenderTarget
        let canvas: Canvas
        let trail: Canvas
        let field: Numbers
        let stir: Computation
        let paint: Shader
        let dust: Particles
        var randomness = Randomness(seed: 20_260_830)
        var step = 0

        init(gpu: RenderDevice) throws {
            target = try RenderTarget(gpu: gpu, width: 128, height: 128)
            // **描く細かさを落として拡大させる。** 拡大の段も毎フレーム走る経路である
            canvas = try Canvas(output: target, gpu: gpu, pixelDensity: 0.5, upscale: .spatial)
            trail = try canvas.createGraphics(64, 64)
            field = try canvas.makeNumbers(count: Self.cells)
            field.fill(0)
            stir = try canvas.makeComputation(
                """
                kernel void stir(device float *field [[buffer(0)]],
                                 constant Values &values [[buffer(MOKUME_VALUES)]],
                                 uint id [[thread_position_in_grid]])
                {
                    field[id] = 0.5 + 0.5 * sin(float(id) * 0.05 + values.time);
                }
                """,
                name: "stir", values: ["time": 0])
            paint = try canvas.makeShader(
                """
                float4 paint(Fragment in, Values values) {
                    uint index = uint(clamp(in.place.x, 0.0, 0.999) * values.cells);
                    float heat = in.numbers[index];
                    return float4(heat, heat * 0.5, 0.2, 1.0);
                }
                """,
                values: ["cells": .number(Float(Self.cells))])
            dust = try canvas.makeParticles(count: 4000)
        }

        /// 1 フレーム分。**毎フレーム同じ仕事**をする。
        func frame() throws {
            let seconds = Float(step) / 60
            stir.set("time", .number(seconds))
            try canvas.draw {
                canvas.compute(stir, over: Self.cells, writes: [field])
                canvas.background(.display(red: 0.04, green: 0.05, blue: 0.08))

                // 描き場所は消さずに描き足す
                trail.beginDraw()
                trail.noStroke()
                trail.fill(.display(red: 1, green: 0.6, blue: 0.25, alpha: 0.6))
                trail.circle(32 + cos(seconds * 3) * 20, 32 + sin(seconds * 3) * 20, 8)
                trail.endDraw()
                canvas.image(trail, 0, 0)

                // 計算が書いた数をそのまま絵にする
                canvas.noStroke()
                canvas.fill(.display(red: 1, green: 1, blue: 1))
                canvas.numbers(field)
                canvas.shader(paint)
                canvas.rect(0, 96, 128, 32)
                canvas.resetShader()
                canvas.resetNumbers()

                // 粒。**枠は使い回される**ので、寿命が尽きても置き場は増えない
                canvas.emit(
                    dust, from: .point(64, 120), toward: .plane((-2.4)...(-0.75)), rate: 900,
                    speed: 60...140, life: 0.6...1.4, size: 2...4,
                    color: .linear(red: 1, green: 0.72, blue: 0.35), using: &randomness)
                canvas.force(dust, [.gravity(0, 200), .drag(0.25)])
                canvas.particles(dust)

                // 番号で読む立体。**溜め場を捨て損ねると、ここだけがフレーム数に
                // 比例して伸びる** — 番号の並びは頂点とは別の置き場なので、頂点の側を
                // 捨てていても気づけない
                canvas.lights()
                canvas.fill(.display(red: 0.6, green: 0.8, blue: 1))
                canvas.beginShape(.triangles)
                canvas.normal(0, 0, 1)
                for corner in [(20, 8), (44, 8), (44, 32), (20, 32)] as [(Float, Float)] {
                    canvas.vertex(corner.0, corner.1, 4)
                }
                for number in [0, 1, 2, 0, 2, 3] { canvas.index(number) }
                canvas.endShape()

                canvas.effects([
                    .bloom(amount: 0.6, threshold: 0.4, radius: 8),
                    .vignette(amount: 0.5),
                ])
            }
            // 出力段も毎フレーム走る経路である (画面へ出す・書き出すのはここから)
            _ = try target.encodeForDisplay()
            step += 1
        }
    }
}

extension RenderDevice {
    /// 投入した分の完了の知らせが**届く**まで待つ。**main actor を譲らずに眠る** ([#1594])。
    ///
    /// 知らせは Metal 側の糸で届き、main actor へ積まれてから走る。譲って待つと積んだ知らせが
    /// 走ってしまい、譲らないループでの溜まり方が見えなくなる。同期の関数なので、async の
    /// 検査から呼んでもここでは譲らない。
    ///
    /// 期限は ``RenderDevice/waitLimitSeconds`` から取る。届いたら `true`。
    ///
    /// [#1594]: https://github.com/mokume-metal/mokume/issues/1594
    func awaitNoticesWithoutYielding() -> Bool {
        let deadline = DispatchTime.now() + Double(Self.waitLimitSeconds)
        while arrivedNoticeCount < Int(submissionCount), DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        return arrivedNoticeCount == Int(submissionCount)
    }
}
