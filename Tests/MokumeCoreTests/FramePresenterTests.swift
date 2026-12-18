// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import QuartzCore
import Testing

@testable import MokumeCore

/// 画面へ差し出す経路の検査。GPU を要する。
///
/// ウィンドウそのものは機械で検められないが、**行き先だけを差し替えれば同じ経路が通る**ので、
/// 収まり方は画素で確かめられる。
@Suite(
    "画面への収まり",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct FramePresenterTests {
    /// 描いた絵を、指定した大きさの面へ収めて読み出す。
    private func presented(
        content: (width: Int, height: Int),
        into surface: (width: Int, height: Int)
    ) throws -> PixelBuffer {
        let gpu = try RenderDevice()
        let source = try RenderTarget(gpu: gpu, width: content.width, height: content.height)
        try source.fill(with: .linear(red: 1, green: 1, blue: 1))

        let destination = try RenderTarget(
            gpu: gpu, width: surface.width, height: surface.height)
        let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
        try presenter.draw(source, into: destination.texture)
        return try destination.readPixels()
    }

    @Test("縦横比が一致していれば、面いっぱいに絵が出る")
    func matchingAspectFillsEverything() throws {
        let pixels = try presented(content: (32, 16), into: (64, 32))
        #expect(pixels[0, 0].premultipliedRed == 1)
        #expect(pixels[63, 31].premultipliedRed == 1)
        #expect(pixels[32, 16].premultipliedRed == 1)
    }

    @Test("面のほうが横長なら、左右が黒帯になる")
    func widerSurfaceGetsBlackSideBands() throws {
        // 2:1 の絵を 4:1 の面へ。絵は中央の半分に収まる
        let pixels = try presented(content: (32, 16), into: (128, 32))
        #expect(pixels[2, 16].premultipliedRed == 0, "左が帯になっていない")
        #expect(pixels[125, 16].premultipliedRed == 0, "右が帯になっていない")
        #expect(pixels[64, 16].premultipliedRed == 1, "中央に絵が出ていない")
        #expect(pixels[64, 2].premultipliedRed == 1, "上端まで広がっていない")
        #expect(pixels[64, 29].premultipliedRed == 1, "下端まで広がっていない")
    }

    @Test("面のほうが縦長なら、上下が黒帯になる")
    func tallerSurfaceGetsBlackTopAndBottomBands() throws {
        let pixels = try presented(content: (32, 16), into: (32, 64))
        #expect(pixels[16, 2].premultipliedRed == 0, "上が帯になっていない")
        #expect(pixels[16, 61].premultipliedRed == 0, "下が帯になっていない")
        #expect(pixels[16, 32].premultipliedRed == 1, "中央に絵が出ていない")
        #expect(pixels[1, 32].premultipliedRed == 1, "左端まで広がっていない")
        #expect(pixels[30, 32].premultipliedRed == 1, "右端まで広がっていない")
    }

    /// 左半分が白・右半分が黒の絵を、いくつかの大きさの面へ収める。**絵そのものは面の大きさに
    /// 左右されず**、どの面でも、絵が占める範囲の左 4 分の 1 は白、右 4 分の 1 は黒に出る。
    /// 描いた側の大きさも変わらない。
    @Test("面の大きさが変わっても、絵の中身は変わらず、描いた側も作り直されない")
    func contentResolutionIsIndependentOfTheSurface() throws {
        let gpu = try RenderDevice()
        let canvas = try CanvasFixture.make(gpu: gpu, width: 32, height: 16)
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.noStroke()
            canvas.fill(.linear(red: 1, green: 1, blue: 1))
            canvas.rect(0, 0, 16, 16)
        }
        let source = canvas.target
        let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)

        // 面の大きさと、そこに絵が占める範囲 (左端・幅)。2:1 の絵は、縦に合わせて収まる
        let cases: [(size: (Int, Int), left: Int, width: Int)] = [
            ((64, 32), 0, 64),
            ((256, 128), 0, 256),
            ((256, 32), 96, 64),
            ((34, 400), 0, 34),
        ]
        for item in cases {
            let destination = try RenderTarget(gpu: gpu, width: item.size.0, height: item.size.1)
            try presenter.draw(source, into: destination.texture)
            let pixels = try destination.readPixels()
            // 絵の高さの真ん中の行で、左 4 分の 1 と右 4 分の 1 の位置を読む
            let row = item.size.1 / 2
            let whiteColumn = item.left + item.width / 4
            let blackColumn = item.left + item.width * 3 / 4
            #expect(pixels[whiteColumn, row].premultipliedRed == 1, "\(item.size) で左半分が白で出ていない")
            #expect(pixels[blackColumn, row].premultipliedRed == 0, "\(item.size) で右半分が黒で出ていない")
            // 描いた側は一度も作り直されない
            #expect(source.width == 32)
            #expect(source.height == 16)
        }
    }

    /// **差し出しは、投入した直後にそのスロットを読む投入として記録する。** 記録を飛ばすと、
    /// 次にこのスロットへ明るさを書くとき、まだ走っているかもしれない投入を待たない ([#1183])。
    ///
    /// かつては `draw` が投入の後で GPU の完了を待っており、その待ちが期限切れになると
    /// 記録を飛ばしていた。いまは待たずに返る ([#748]) — 待つのは面へ名乗る側
    /// (`SharedFrameSurface.publishPending()`) で、そこで投げても記録は既に済んでいる。
    /// 待つかどうかは GPU の速さで振れるので、記録そのものを見る。
    ///
    /// [#748]: https://github.com/mokume-metal/mokume/issues/748
    /// [#1183]: https://github.com/mokume-metal/mokume/issues/1183
    @Test("差し出しは待たずに返り、返った時点でスロットを読む投入として記録している")
    func aDrawRecordsItsSubmissionBeforeReturning() throws {
        let gpu = try RenderDevice()
        let source = try RenderTarget(gpu: gpu, width: 8, height: 8)
        try source.fill(with: .linear(red: 1, green: 1, blue: 1))
        let destination = try RenderTarget(gpu: gpu, width: 8, height: 8)
        let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)

        let submitted = gpu.submissionCount
        let settles = gpu.settleCalls
        let submission = try presenter.draw(source, into: destination.texture)
        #expect(submission == submitted + 1, "返した番号が、この投入のものではない")
        #expect(gpu.settleCalls == settles, "差し出しが投入済みの全完了を待っている")

        let ring = presenter.pipeline.ring
        #expect(
            ring.readers[ring.slot] == submission,
            "投入したのに、スロットを読む投入として記録していない")
        try gpu.settle()
    }
}

/// 画面へ出すかどうかの判定。
///
/// **GPU もウィンドウも要らない。** ウィンドウの状態は機械で作れないが、判定だけを純粋関数に切り出して
/// あるので、条件の組み合わせはここで固定できる。
@Suite("画面へ出すかどうか")
struct PresentDecisionTests {
    @Test("ウィンドウが見えていれば出す")
    func presentsWhileVisible() {
        #expect(FramePresenter.shouldPresent(windowIsVisible: true, hasPresented: true))
    }

    @Test("ウィンドウが見えていなければ出さない")
    func skipsWhileHidden() {
        #expect(!FramePresenter.shouldPresent(windowIsVisible: false, hasPresented: true))
    }

    /// 見えているかの判定はウィンドウが出てから更新されるので、それを待たずに描き終える
    /// スケッチ (1 枚しか描かないもの) が永久に何も表示しないことになる。
    @Test("まだ 1 枚も出していなければ、見えていなくても出す")
    func alwaysPresentsTheFirstFrame() {
        #expect(FramePresenter.shouldPresent(windowIsVisible: false, hasPresented: false))
    }
}

/// 差し出す面の常駐。GPU を要する。
///
/// 検証レイヤは、コマンドが触るテクスチャが常駐の集合に入っていることを要求する。
/// 差し出す面は**絵には出ない性質**なので (通し忘れても絵は普段どおり出る)、#351 の
/// `RenderTargetTests` と同じく**絵ではなく常駐の集合そのものを問う**。
///
/// [#357](https://github.com/mokume-metal/mokume/issues/357)
@Suite(
    "差し出す面の常駐",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct DrawableResidencyTests {
    /// 常駐していてよい面の数の上限。**環の枚数ではなく「増え続けていない」を表す。**
    ///
    /// 環の枚数 (3) より少し大きく取ってあるのは、環が同じでも時間をかけると
    /// 数種類の面が現れるためである ([#1288])。畳まない実装では面の環を作り直すたびに
    /// 積み上がった (120 件・85.2 MiB — [#357]) ので、この桁で見分けが付く。
    ///
    /// [#357]: https://github.com/mokume-metal/mokume/issues/357
    /// [#1288]: https://github.com/mokume-metal/mokume/issues/1288
    private static let boundedResidency = 8

    /// 面へ差し出す一式。行き先の面だけを外から動かせるようにして返す。
    private func makeSession(surface: Int) throws -> (
        gpu: RenderDevice, source: RenderTarget, presenter: FramePresenter, layer: CAMetalLayer
    ) {
        let gpu = try RenderDevice()
        let source = try RenderTarget(gpu: gpu, width: 32, height: 32)
        try source.fill(with: .linear(red: 1, green: 1, blue: 1))
        let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
        return (gpu, source, presenter, SurfaceFixture.make(gpu.device, size: surface))
    }

    @Test("差し出した面は常駐の集合に入る")
    func presentedDrawableJoinsTheResidencySet() throws {
        let (gpu, source, presenter, layer) = try makeSession(surface: 64)

        let presented = try presenter.present(source, to: layer)
        try #require(presented, "面を取れていない — この検査は何も見ていない")

        let allocations = gpu.drawableResidency.allAllocations
        #expect(!allocations.isEmpty, "差し出した面が常駐していない")
        #expect(
            allocations.allSatisfy { ($0 as? any MTLTexture)?.width == 64 },
            "いま差し出している面と別の大きさのものが残っている")
    }

    @Test("フレームを重ねても常駐の集合は膨らまない")
    func residencyStaysBoundedAcrossFrames() throws {
        let (gpu, source, presenter, layer) = try makeSession(surface: 64)

        for _ in 0..<120 { try presenter.present(source, to: layer) }

        // 面の環は Metal 側が持っていて、大きさが同じ限り有界である。**入れ直しても
        // 数が増えないこと**をここで固定する (集合なので冪等)。
        //
        // **上限を `maximumDrawableCount` に紐づけない** ([#1288])。守りたいのは
        // 「増え続けないこと」であって「環の枚数に収まること」ではなく、環の枚数は
        // Metal 側の都合で動く — macOS 27.0 では環が 3 枚でも、時間をかけると
        // 4 種類の面が現れる (1200 フレーム回すと 4 で頭打ちになる)。合わせに行くと
        // 環境が変わるたびにこの行が動く。
        //
        // [#1288]: https://github.com/mokume-metal/mokume/issues/1288
        #expect(
            gpu.drawableResidency.allocationCount <= Self.boundedResidency,
            "面が積み上がっている (\(gpu.drawableResidency.allocationCount) 件)")
    }

    @Test("面の大きさを変えても常駐の集合は膨らまない")
    func residencyStaysBoundedAcrossResizes() throws {
        let (gpu, source, presenter, layer) = try makeSession(surface: 200)

        var sizesPresented = 0
        for step in 0..<60 {
            layer.drawableSize = CGSize(width: 200 + step * 8, height: 200)
            var presented = false
            for _ in 0..<4 {
                if try presenter.present(source, to: layer) { presented = true }
            }
            if presented { sizesPresented += 1 }
        }

        // **ここが本番。** 大きさが変わると面の環ごと作り直されるので、古い面を畳まないと
        // 積み上がる — 畳まない実装では 120 件・85.2 MiB が常駐したままになった ([#357])。
        //
        // 大きさの違う面は別のテクスチャなので、**畳まなければ面を取れた大きさごとに
        // 最低 1 件ずつ残る** (60 通りなら 60 件以上)。上限 (8) はその桁から十分に離して
        // あり、畳む実装は最後の大きさの環のぶんしか残さない。上限を環の枚数に紐づけない
        // 理由は兄弟と同じ ([#1288] — 環が 3 枚でも 4 種類の面が現れる)。
        //
        // [#357]: https://github.com/mokume-metal/mokume/issues/357
        // [#1288]: https://github.com/mokume-metal/mokume/issues/1288
        try #require(
            sizesPresented > Self.boundedResidency,
            "面を取れた大きさが \(sizesPresented) 通りしかなく、畳まなくても上限に届かない — この検査は何も見ていない")
        #expect(
            gpu.drawableResidency.allocationCount <= Self.boundedResidency,
            "作り直される前の面が常駐に残り続けている (\(gpu.drawableResidency.allocationCount) 件)")
    }
}
