// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import MokumeDiagnostics

/// 描いた結果が置かれる場所。
///
/// [ADR-0012] 決定 1 のとおり、**レンダリングの成果物はテクスチャ**で、画面表示は
/// それを受け取る経路の 1 つにすぎない。だから描画先は画面より先に立ち、画面を
/// 持たない実行でも同じものが同じように描かれる。
///
/// 画素は半精度浮動小数で持つ ([ADR-0011] 決定 2)。表示できる範囲を超えた明るさと、
/// 色域の外側の値を、出力段まで捨てずに運ぶためである。
///
/// [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
/// [ADR-0012]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0012-view-layer.md
// `isolated deinit` を持つ型は隔離を明示する。**理由は `RenderDevice` の冒頭が持つ**
// (release のテストビルドでは既定隔離が取り込み側から見失われる・#761)。
@MainActor public final class RenderTarget: EffectSurface {
    /// 作業空間の画素の形式。
    package static let pixelFormat: MTLPixelFormat = .rgba16Float

    /// 奥行きを覚えておく面の形式。
    static let depthFormat: MTLPixelFormat = .depth32Float
    /// 型板の面の形式 (``MultisampleSurfaces/stencil``)。奥行きの面とは別に持つ — 奥行きを `depth32Float_stencil8` に
    /// 替えると、形式を借りる影の面 (``ShadowMap``) と控えの奥行きの写しまで動く ([ADR-0046])。
    ///
    /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
    static let stencilFormat: MTLPixelFormat = .stencil8

    /// 1 画素あたりのバイト数 (4 成分 × 半精度浮動小数 2 バイト)。
    static let bytesPerPixel = 8

    /// 明るさを画面へ写す段の設定。**画面の性質なのでフレームを越える**。
    ///
    /// ここに置くのは、効く先が「この描画先から出て行く絵すべて」だからである。
    /// 画面へ差し出す経路も書き出す経路も、行き先は違っても出どころはここ 1 つ
    /// なので、設定も 1 つで足りる。
    package var brightness = Brightness.default

    /// 幅 (画素)。
    public let width: Int
    /// 高さ (画素)。
    public let height: Int

    /// 描く先の面。**GPU 専用 (`.private`) で、CPU からは読めない。**
    ///
    /// CPU から読める置き場の上に載せた面 (buffer-backed のリニアテクスチャ) なら写しを
    /// 取らずに読めるが、その形には GPU のロスレス圧縮も並べ替えも効かず、**画素を読まない
    /// スケッチまで、描く・効果を通す・画面へ写すたびに素の帯域を払っていた** ([#753])。
    /// 読むときは写し (``pixelMirror``) を取る。
    ///
    /// [#753]: https://github.com/mokume-metal/mokume/issues/753
    ///
    /// **効果を通すフレームでは、効果の控え (``StageImage``) と取り替わる** ([#2388])。取り替えるのは
    /// ``exchangeTexture(with:)`` だけで、ウィンドウ・書き出し・読む画素はどれも、そのときの
    /// この面を読めばよい (読む口に手は入れない)。
    ///
    /// **面を持ち歩く側は、面を値で写し取らない。** 取り替えた後は、組んだ時点の面が控えの面になる。
    /// 面を溜める側は ``HeldTexture`` で描き場所そのものを持ち (読むたびに ``texture`` を引く)、
    /// 取り替えの相手 (``exchangePartner``) は、この描き場所が生きている間は生きている。
    ///
    /// [#2388]: https://github.com/mokume-metal/mokume/issues/2388
    package private(set) var texture: any MTLTexture

    /// この面と取り替わる面 (効果の控え) の持ち主 ([#2388])。**強く持つ。**
    ///
    /// 取り替えると、組んだ時点の面は相手の面になり、相手の持ち主 (``Canvas`` の効果のパイプライン) が
    /// 死ぬとき面を常駐から退かせる (``StageImage``)。面を溜める側 (``HeldTexture``) は持ち主をこの描き場所
    /// として抱えるので、描き場所だけが生き残って相手が先に死ぬと、読む面が常駐から外れる ([#1079]・
    /// [#1178] と同じ型の穴)。ここで抱えれば、2 枚の面は同じ寿命で、この描き場所が死ぬとき一緒に退く。
    /// 取り替えた最初のとき (``exchangeTexture(with:)``) に結ぶ。
    ///
    /// [#1079]: https://github.com/mokume-metal/mokume/issues/1079
    /// [#1178]: https://github.com/mokume-metal/mokume/issues/1178
    /// [#2388]: https://github.com/mokume-metal/mokume/issues/2388
    private(set) var exchangePartner: StageImage?

    /// 打ち切られた投入の取り消しで、面の中身が変わったと名乗った回数 (``noteTextureReplaced()`` を呼んだ回数・
    /// 作ってから通算)。``contentRevision`` の一部。**取り替え (``exchangeTexture(with:)``) の回数ではない** —
    /// 通常の取り替えは投入が面を名乗る番号 (``lastWriteSubmission``) で足りて、ここは進めない。頭で戻した回の
    /// 打ち切りは面を取り替え直さないが、中身は変わるので数える。
    private var texturesReplaced: UInt64 = 0

    /// 三角形の経路を含む描き切りが描く 4x の面 (ADR-0039 決定 3)。**初めて 4x で描き切るときに作る**
    /// (``prepareMultisample(holding:drawingIntoCarry:)``) ので、数式の図形だけを描く面は 1 枚も持たない。
    ///
    /// **奥行きと型板は 4x の面だけが持つ。** 立体・線の型板・形の切り抜きはどれも三角形の経路で、それを含む描き切りは
    /// 必ず 4x で描く。1 標本で描く数式の図形だけの描き切りは、奥行きも型板も比べず書かない。
    private(set) var multisample: MultisampleSurfaces?

    /// P1 だけが作る、1 標本のパスの奥行き (private) と型板 (memoryless)。
    private let singleSampleDepth: (any MTLTexture)?
    private let singleSampleStencil: (any MTLTexture)?

    /// 4x の描き切りの面。色・型板・奥行きは memoryless で、パスの外へ何も運ばない。運ぶのは 2 つだけ:
    ///
    /// - **描く先の絵**: パスの終わりに描く先 (1 標本の正本) へ resolve する。描き足す描き切りは、頭で
    ///   正本の写し (``pictureCopy``) を全標本へ描き戻す
    /// - **分けて描き切るときの奥行きと色** (D1・案 a): 残す・引き継ぐ描き切りだけが、private の
    ///   ``heldDepth`` と ``heldColor`` を読み書きする。標本ごとの値を潰さずに次の描き切りへ渡す
    struct MultisampleSurfaces {
        /// 色。memoryless。パスの終わりに描く先へ resolve する。
        let color: any MTLTexture
        /// 線を 1 回だけ混ぜる印 ([ADR-0046]) と形の切り抜きの段数 (#2431) を書く型板。memoryless。
        ///
        /// **パスごとに 0 から始めて捨てる。** 印を付けた区間は、同じパスの中で消し描きが 0 へ戻す
        /// (``ShapePipeline``) ので、描き切りをまたいで運ぶものは無い。上の 1 ビット (0x80) が線の印で、下の
        /// 7 ビットが切り抜きの段数である。
        ///
        /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
        let stencil: any MTLTexture
        /// 奥行きを引き継がず残さない描き切り (フレームの終わり) の奥行き。memoryless。
        let depth: any MTLTexture
        /// 分けて描き切るときの奥行き。private。
        var heldDepth: (any MTLTexture)?
        /// 分けて描き切るときの色。private。
        var heldColor: (any MTLTexture)?
        /// 止まっている間に、効果を通す前の絵の控えへ 4x で描いた標本ごとの色 (private)。控えが次のフレームの
        /// 頭で描く先へ戻るとき、``heldColor`` と入れ替わる。
        var carryColor: (any MTLTexture)?
        /// 止まっている間に効果を通す前の絵の控えへ 4x で描くときの奥行き (``heldDepth`` の写し・private)。
        var carryDepth: (any MTLTexture)?

        /// 引き継ぐ private の面。
        var held: [any MTLTexture] { [heldDepth, heldColor, carryColor, carryDepth].compactMap { $0 } }
    }

    /// 描く先か控えの絵の写し (1 標本・private)。描き足す 4x の描き切りが頭で描き戻す元と、書き戻した画素を
    /// 見分けるための書き戻す前の絵に使う (``copyPicture(of:into:)``)。使うのは積んだコマンドの中だけである。
    private(set) var pictureCopy: (any MTLTexture)?

    /// 引き継ぐ面 (``MultisampleSurfaces/held``) と写し (``pictureCopy``) を、いつまで持つか。
    /// 規則は ``settleReusedSurfaces()``。
    private var heldReuse = SurfaceReuse()
    private var copyReuse = SurfaceReuse()

    /// 4x の面 (``multisample``) を作った回数 (検査用)。作るのは高々 1 回。
    private(set) var multisampleSurfacesMade = 0
    /// 4x の奥行きを保存する面 (``MultisampleSurfaces/heldDepth``) を作った回数 (検査用)。
    private(set) var heldMultisampleDepthsMade = 0
    /// 控えへ描くときの 4x の奥行き (``MultisampleSurfaces/carryDepth``) を作った回数 (検査用)。
    private(set) var multisampleCarryDepthsMade = 0
    /// 絵の写し (``pictureCopy``) を作った回数 (検査用)。
    private(set) var pictureCopiesMade = 0
    /// 4x のパスを組んだ回数 (検査用)。
    private(set) var multisampledPassesMade = 0

    let gpu: RenderDevice

    /// この面を出す先 (``Canvas/output``) に持つ描き場所。
    ///
    /// **面を読む側が、置いたことを記録し直すために引く** ([#1543])。溜めた列が持つのは面
    /// (``HeldTexture``) だけなので、ここが無いと、貼った塗りや保持した形がどの描き場所を
    /// 読んでいるかを辿れない。弱く持つ — 持ち主は描き場所のほうで、面が寿命を延ばす
    /// 筋合いが無い。書くのは ``Canvas`` の組み立ての最後だけである。
    ///
    /// [#1543]: https://github.com/mokume-metal/mokume/issues/1543
    weak var drawer: Canvas?

    /// 出す先のテクスチャを書く最下層が、書く直前に呼ぶ検算 ([#1942])。
    ///
    /// **この面を出す先に持つ描き場所 (``drawer``) を置いた側が、もう居ないこと。**
    /// ``Canvas/settlePlacersBeforeChange()`` を通った後は空になるので、関所を通さずに出す先を書く口は、
    /// ここで debug の検査が落とす (release では何もしない)。
    ///
    /// **出す先を書く口の登録簿を兼ねる。** 呼ぶのは、出す先を書く最下層の 5 系統である。描く先への
    /// パスの記述 (``makeRenderPass(clearColor:multisampling:)``。描き切りと ``fill(with:)``)・
    /// 画素の書き戻し (``encodePixelWriteBack(into:)``)・``Canvas`` の拡大 (`encodeUpscale`・
    /// `encodeEnlargement`)・面の取り替え (``exchangeTexture(with:)``・[#2388])・効果を通した絵での上書き
    /// (``copy(_:into:in:)``・[#2455])。出す先を書く口を足すときは、書く前に関所を通し、最下層がここを呼ぶ
    /// ことを確かめる。関所はコマンドを開く前に通す要があり、最下層の中へ畳めないので、口ごとに
    /// 呼ぶ形が残る。その足し忘れを、ここが捕まえる。出す先を**読む**口の登録簿は対になる側で、
    /// ``catchUpWithDrawnPicture()`` が指す ([#2104])。
    ///
    /// [#1942]: https://github.com/mokume-metal/mokume/issues/1942
    /// [#2104]: https://github.com/mokume-metal/mokume/issues/2104
    /// [#2388]: https://github.com/mokume-metal/mokume/issues/2388
    /// [#2455]: https://github.com/mokume-metal/mokume/issues/2455
    func assertPlacersSettledBeforeWriting() {
        assert(
            drawer?.placers.isEmpty ?? true,
            "A door that writes a canvas output must call Canvas.settlePlacersBeforeChange() first")
    }

    /// 面から面へ全体を写す blit を、前後の関所つきで積む。
    ///
    /// **写し先が描く先 (``RenderTarget``) なら、出す先を書く口なので、書く前に関所を通したことを検算する**
    /// (``assertPlacersSettledBeforeWriting()``)。呼ぶ側は ``Canvas/settlePlacersBeforeChange()`` を先に通す。
    /// 写し先を効果の控え (``StageImage``) とするときは検算は要らない。**面を書く blit はこの 1 本で、検算を
    /// 持たない写しを別に置かない** — 描く先を渡せば登録簿を素通りして書けてしまう。
    /// 段が書き終わるのを待ち、写し終わるのを後の段が待つ。
    static func copy(
        _ source: any MTLTexture, into destination: any EffectSurface, in commands: any MTL4CommandBuffer
    ) throws(RenderFailure) {
        if let target = destination as? RenderTarget {
            target.assertPlacersSettledBeforeWriting()
            target.heldContents.color = false
        }
        try encodeCopy(of: source, into: destination.texture, in: commands)
    }

    /// 面から面への写しの本体。描く先を書く口は、検算を持つ ``copy(_:into:in:)`` を通す。
    private static func encodeCopy(
        of source: any MTLTexture, into destination: any MTLTexture, in commands: any MTL4CommandBuffer
    ) throws(RenderFailure) {
        guard let encoder = commands.makeComputeCommandEncoder() else {
            throw .encoderUnavailable
        }
        encoder.barrier(
            afterQueueStages: [.fragment, .blit], beforeStages: .blit, visibilityOptions: .device)
        encoder.copy(sourceTexture: source, destinationTexture: destination)
        encoder.barrier(
            afterStages: .blit, beforeQueueStages: [.vertex, .fragment, .blit],
            visibilityOptions: .device)
        encoder.endEncoding()
    }

    /// 画素の写し。**頼まれてはじめて作り、以後は使い回す。**
    ///
    /// 出口が 1 つも無いスケッチが出力段の置き場を払わないのと同じ作法で、画素を
    /// 読まない描画先はここで 1 バイトも払わない。
    private(set) var pixelMirror: PixelMirror?

    /// 前に ``pixels`` が返したビュー。写しごとに不変 (置き場の先頭・大きさ・行の間隔) なので取っておき、
    /// 有効なら作り直さずに返す (``pixels``・#2369)。ビューは写しを抱えるだけで、中身の新しさは持たない。
    private var readableWindow: Pixels?

    /// CPU が写しへ書いたまま、まだテクスチャへ戻していないか。
    var hasPendingPixelWrites: Bool { pixelMirror?.hasPendingWrites ?? false }

    /// この面の中身を書き換える仕事を積んだ回数 ([#2618](https://github.com/mokume-metal/mokume/issues/2618))。
    /// 描き切りが描く先を変えるとき (``Canvas`` の描き切りの `changesTarget`) と、CPU が書いた画素を書き戻したとき
    /// (``markPixelsWrittenBack(by:)``) に進む。**等しさだけに使う** — 観測の持ち出しが、`draw()` の終わりから
    /// 撮るまでの間に絵が書き換えられたか (止めている間の入力のコールバックが描いた・画素を書いた) を見る。
    /// 多めに数えるのはよい (書き換えたと読んで、持ち出さない側に倒れる) が、数え漏らしてはならない。
    private(set) var contentWrites: UInt64 = 0

    /// 中身を書き換える仕事を積んだ (``contentWrites``)。
    func noteContentWritten() { contentWrites &+= 1 }

    /// 写しを作った回数。**作り直していないこと**と、**頼まれていなければ 0 のまま**
    /// であることを検査から数えるための目印。
    private(set) var pixelMirrorsMade = 0

    /// 写しからテクスチャへ書き戻す blit を積んだ回数。``Pixels`` へ書いたフレームだけ増える。
    private(set) var pixelWriteBacksEncoded = 0

    /// 書き戻しの組み立てを失敗させる差し込み (検査用)。製品の経路では常に `nil`。
    ///
    /// 書き戻しが投げるのは口 (encoder) を開けないときだけで、検査から自然には作れない。一方で
    /// **失敗した回に書き込み待ちが残るか**は、止まっている間の書き戻し ([#1906]) が約束する
    /// ことそのものなので、本物の失敗が起きる位置 (口を開く直前) に 1 つだけ穴を空けてある
    /// (`Canvas.failureForTesting` と同じ形)。公開はしない。
    ///
    /// [#1906]: https://github.com/mokume-metal/mokume/issues/1906
    var failPixelWriteBackForTesting: RenderFailure?

    /// テクスチャから写しへ読み戻す blit を積んだ回数。画素を読むフレームだけ増える。
    private(set) var pixelReadbacksEncoded = 0

    /// 出力段を通した絵の置き場。**頼まれてはじめて作り、以後は使い回す。**
    ///
    /// 出口が 1 つも無いスケッチはここで 1 バイトも払わない (観測が無ければ
    /// 払わないのと同じ作法)。使い回すのは [ADR-0023] 決定 5 による。
    ///
    /// [ADR-0023]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0023-frame-stages-and-outputs.md
    var encodedStorage: EncodedImage?
    /// 出力段を通した絵の 2 枚目の置き場 ([#2743])。**出口へ配るのを持ち越したフレームの絵を
    /// 上書きしないために、初めて持ち越したときに 1 度だけ作り、以後は使い回す。**
    ///
    /// 出口へ配るのは、その絵を組んだ投入の結末 (GPU が打ち切ったか) を確かめてからである
    /// (`SketchRuntime` の `settleOldestOutletFrame(waiting:)`)。結末が配る時点で届いていなければ
    /// 配るのを次のフレームへ持ち越すので、その間のフレームはこちらへ組む
    /// (``encodeToImage(avoiding:)``)。持ち越さないスケッチ (間合いを取って回るウィンドウ) は作らない。
    ///
    /// [#2743]: https://github.com/mokume-metal/mokume/issues/2743
    var spareEncodedStorage: EncodedImage?
    /// 同期で読む ``encodeForDisplay(scale:)`` が出力段を通した絵の置き場 ([#1752])。
    ///
    /// **出口へ渡す ``encodedStorage``・``spareEncodedStorage`` とは別に持つ。** あちらは出口へ渡すのを
    /// 1〜2 フレーム控えている (#927・持ち越し #2743) ので、合間の同期の読み出しが同じ置き場へ組むと、
    /// 控えの中身が書き換わる。頼まれてはじめて作り、以後は使い回す。
    ///
    /// [#1752]: https://github.com/mokume-metal/mokume/issues/1752
    var displayStorage: EncodedImage?
    /// 出力段を通すパイプライン。同じく頼まれてはじめて作る。
    var outputPassStorage: OutputPass?

    /// 最後に出力段を投入した番号。まだ 1 度も通っていなければ 0。
    ///
    /// **次に出力段を組む前に、これを名指しで待つ** ([#927])。``OutputPass`` は明るさを
    /// GPU 可視の置き場へ CPU で書くので、前の出力段が走っている最中には書けない。
    /// 出力段は環に載っていないため、待つ範囲は「前の 1 本」で名乗る。
    ///
    /// [#927]: https://github.com/mokume-metal/mokume/issues/927
    var lastEncodeSubmission: UInt64 = 0

    /// 出力段を通した絵の置き場を作った回数。**作り直していないこと**を
    /// 検査から数えるための目印。高々 2 (``encodedStorage`` と ``spareEncodedStorage``)。
    var encodedImagesMade = 0

    /// 投げる読む口 (``readPixels()``・``encodeForDisplay(scale:)`` と、それを通る口) が、GPU の
    /// 打ち切りを最後に判定した投入の番号 ([#1932])。**次の判定の範囲はこれより後から始まる。**
    ///
    /// 作るときは、面を塗って始める投入より前の番号にする — 塗る投入もこの面の絵の一部である。
    /// 面を作る前の投入は範囲に入れない (土台の累計を条件にすると、絵が無事な回まで投げる)。
    ///
    /// [#1932]: https://github.com/mokume-metal/mokume/issues/1932
    private(set) var judgedThrough: UInt64

    /// 判定で見つけた、**この面へ書いた投入**の打ち切り。この面へ書く新しい投入が積まれるまで
    /// 持ち越す ([#1932])。
    ///
    /// 打ち切られた描画は 1 画素も書かないので、面の中身はその後も仕上がっていない。持ち越さないと、
    /// 投げた直後に何も描かずに読み直したとき、読み戻しを積み直して (範囲はその 1 本だけになり)
    /// 仕上がっていない中身を成功として返す。`lastWrite` は持ち越しを始めた時点の
    /// ``lastWriteSubmission`` で、**この面へ書く投入が積まれて**それが進めば下ろす。読み戻し・
    /// 出力段・何も描かない描き切り・別の面への投入・計算は、この面の中身を変えないので下ろさない。
    /// 立てるのも、打ち切られた投入がこの面へ書いていたときだけ — 読むだけの投入 (別の読む口の
    /// 読み戻しなど) の打ち切りは、その回の読みが投げるだけで持ち越さない。
    ///
    /// [#1932]: https://github.com/mokume-metal/mokume/issues/1932
    private var heldDrop: (reason: String, lastWrite: UInt64)?

    /// この面の中身を書き換えた最後の投入の番号 ([#1932])。
    ///
    /// 書く投入を投入する口が、``RenderDevice/commit(_:retaining:writing:)`` に面を渡して進める
    /// (描き切り・塗り・書き戻し・効果・拡大)。作ったときは、面を塗って始める投入の番号。
    ///
    /// [#1932]: https://github.com/mokume-metal/mokume/issues/1932
    private(set) var lastWriteSubmission: UInt64 = 0

    /// この面の絵が変わったことの印 — ウィンドウと出口へ出し直すかを決める番号 ([#2367])。
    ///
    /// **増える一方で、絵が変わるたびに増える。** 2 つの足し合わせである:
    ///
    /// - GPU への書き込み: ``lastWriteSubmission`` (投入が面を名乗るたびに進む。写しの有効性を
    ///   決める番号と同じ・#2786)
    /// - CPU の画素の書き込み: ``PixelMirror/cpuWriteCount`` (``Pixels`` へ書くたびに進む)。書いた画素は
    ///   次に GPU がこの面へ触るまで戻らないので、面に着く前の書き込みを数える
    /// - 投入を介さない面の持ち替え: 打ち切られた投入の取り替えを戻すとき (``noteTextureReplaced()``・
    ///   [#2388])。持ち替えは投入の番号を進めないので、別に数える
    ///
    /// 止まっている間のスケッチが、この番号が前に出したときと同じなら、ウィンドウの present も共有面の写しも
    /// 飛ばす (``SketchApplication``)。**番号を上げる場所はこの 3 つの口だけである** — 面を変える口を
    /// 足したら、どれかを通す。
    ///
    /// [#2388]: https://github.com/mokume-metal/mokume/issues/2388
    ///
    /// [#2367]: https://github.com/mokume-metal/mokume/issues/2367
    package var contentRevision: UInt64 {
        lastWriteSubmission &+ (pixelMirror?.cpuWriteCount ?? 0) &+ texturesReplaced
    }

    /// 面を塗って始めた投入の番号。打ち切られていれば、この面へ書いた投入の打ち切りとして数える
    /// (塗る口は面の持ち主を知らないので、打ち切りの記録に面が添えられない)。
    private var clearSubmission: UInt64 = 0

    /// 診断: 作ったときの塗りが打ち切られて、塗り直した回数 (#2199)。
    private(set) var surfaceClearsRepeated = 0

    /// 出力段を通った道を通った回数。
    ///
    /// **置き場を作った回数とは別に要る。** 置き場は 1 枚を使い回すので、作った回数は
    /// 何回通っても 1 のままである。「出口が 1 つも無ければ道を 1 回も通らない」
    /// ([ADR-0023] 決定 5) を検査から見るのはこちら。
    ///
    /// [ADR-0023]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0023-frame-stages-and-outputs.md
    var encodePassCount = 0

    /// 指定した大きさの描画先を確保する。
    public init(gpu: RenderDevice, width: Int, height: Int) throws(RenderFailure) {
        // descriptor を組む前に、寸法の関所を通す (負の寸法は descriptor へ写せない)
        try RenderDevice.checkTextureSize(width: width, height: height)
        self.gpu = gpu
        self.width = width
        self.height = height
        // 下で塗って始める投入から、投げる読む口の範囲に入れる
        self.judgedThrough = gpu.submissionCount

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        // 透明な黒から始める。塗り直さずに描き足す最初のフレームが読むのは、この値
        let texture = try gpu.makeClearedTexture(descriptor: descriptor)
        texture.label = "mokume.target"
        self.texture = texture
        // 塗る投入は直前の 1 本である
        clearSubmission = gpu.submissionCount
        lastWriteSubmission = clearSubmission

        if HangVariant.current == .p1 {
            let depth = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: Self.depthFormat, width: width, height: height, mipmapped: false)
            depth.usage = [.renderTarget]
            depth.storageMode = .private
            let depthTexture = try gpu.makeTexture(descriptor: depth)
            depthTexture.label = "mokume.target.depth"
            let stencil = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: Self.stencilFormat, width: width, height: height, mipmapped: false)
            stencil.usage = [.renderTarget]
            stencil.storageMode = .memoryless
            let stencilTexture = try gpu.makeMemorylessTexture(descriptor: stencil)
            stencilTexture.label = "mokume.target.stencil"
            (singleSampleDepth, singleSampleStencil) = (depthTexture, stencilTexture)
        } else {
            (singleSampleDepth, singleSampleStencil) = (nil, nil)
        }
        // 塗りが打ち切られたら、後に書く投入が無ければ塗り直す (``submissionSettled(_:dropped:)``・#2199)
        gpu.awaitSettlement(of: clearSubmission, by: self)
    }

    /// 確保しているバイト数 (`allocatedSize`)。4x の色・型板・奥行きは memoryless なので数えない。4x の描き切りが
    /// 持つ private の面 (引き継ぐ奥行きと色・絵の写し) は数える。合成の単位の中間面の置き場が、持つ面の重さに
    /// 数える (#4029)。
    var allocatedBytes: Int {
        texture.allocatedSize + (pictureCopy?.allocatedSize ?? 0)
            + (multisample?.held ?? []).reduce(0) { $0 + $1.allocatedSize }
    }

    /// **面を常駐から退かせる** ([#795])。
    ///
    /// 常駐の集合は入れたものを抱えるので、描画先を手放しても面は解放されない。
    /// `createGraphics` で描き場所を作っては捨てる書き方は、これで 1 回ごとに積んでいた。
    /// 置いた列がまだ面を読むなら、列が描画先ごと抱えている (`Picture.held`) ので
    /// ここは走らない ([#1079])。写しと出力段の置き場は、それぞれの持ち主が自分で退く。
    ///
    /// [#795]: https://github.com/mokume-metal/mokume/issues/795
    /// [#1079]: https://github.com/mokume-metal/mokume/issues/1079
    isolated deinit {
        gpu.retire(texture)
        if let singleSampleDepth { gpu.retire(singleSampleDepth) }
        // memoryless の面は常駐していないので、外す番も無い
        for surface in multisample?.held ?? [] { gpu.retire(surface) }
        if let pictureCopy { gpu.retire(pictureCopy) }
    }

    // MARK: - 4x の描き切り

    /// 4x で描き切る前に、そのパスが使う面をそろえる (ADR-0039 決定 3)。**作るのは要る面だけ**で、いつまで持つかは
    /// ``settleReusedSurfaces()`` が決める。
    ///
    /// - Parameters:
    ///   - holding: 奥行きと色を残すか引き継ぐ (``MultisampleSurfaces/heldDepth``・
    ///     ``MultisampleSurfaces/heldColor`` を読み書きする) か。
    ///   - drawingIntoCarry: 効果を通す前の絵の控えへも描くか (控えの標本ごとの色を
    ///     ``MultisampleSurfaces/carryColor`` に残す)。
    func prepareMultisample(holding: Bool, drawingIntoCarry: Bool = false) throws(RenderFailure) {
        let count = ShapePipeline.multisampleCount
        if multisample == nil {
            func memoryless(_ format: MTLPixelFormat, _ label: String) throws(RenderFailure) -> any MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: format, width: width, height: height, mipmapped: false)
                descriptor.textureType = .type2DMultisample
                descriptor.sampleCount = count
                descriptor.usage = [.renderTarget]
                descriptor.storageMode = .memoryless
                let texture = try gpu.makeMemorylessTexture(descriptor: descriptor)
                texture.label = label
                return texture
            }
            multisample = MultisampleSurfaces(
                color: try memoryless(Self.pixelFormat, "mokume.target.x\(count)"),
                stencil: try memoryless(Self.stencilFormat, "mokume.target.stencil.x\(count)"),
                depth: try memoryless(Self.depthFormat, "mokume.target.depth.x\(count)"))
            multisampleSurfacesMade += 1
        }
        if holding || drawingIntoCarry { heldReuse.used = true }
        if holding, multisample?.heldDepth == nil {
            multisample?.heldDepth = try makeMultisampleSurface(Self.depthFormat, label: "mokume.target.depth.x\(count).held")
            heldMultisampleDepthsMade += 1
        }
        if holding, multisample?.heldColor == nil {
            multisample?.heldColor = try makeMultisampleSurface(Self.pixelFormat, label: "mokume.target.x\(count).held")
        }
        if drawingIntoCarry, multisample?.carryColor == nil {
            multisample?.carryColor = try makeMultisampleSurface(Self.pixelFormat, label: "mokume.target.x\(count).carry")
        }
    }

    /// 標本ごとの値を描き切りをまたいで保存できる private の面を作る。
    private func makeMultisampleSurface(_ format: MTLPixelFormat, label: String) throws(RenderFailure) -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.textureType = .type2DMultisample
        descriptor.sampleCount = ShapePipeline.multisampleCount
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .private
        let texture = try gpu.makeTexture(descriptor: descriptor)
        texture.label = label
        return texture
    }

    /// 止まっている間に控えへ 4x で描くときの奥行き (``MultisampleSurfaces/carryDepth``)。要るときに作る。
    func multisampleCarryDepth() throws(RenderFailure) -> any MTLTexture {
        if let made = multisample?.carryDepth { return made }
        precondition(multisample != nil, "4x surfaces are prepared before a carry is drawn at 4x")
        let made = try makeMultisampleSurface(
            Self.depthFormat, label: "mokume.target.depth.x\(ShapePipeline.multisampleCount).carry")
        multisample?.carryDepth = made
        multisampleCarryDepthsMade += 1
        return made
    }

    /// 引き継ぐ面が、次の描き切りへ渡す中身を持っているか。
    struct HeldContents: Equatable {
        /// ``MultisampleSurfaces/heldDepth`` が、ここまでに描いた立体の奥行きを持っているか。
        var depth = false
        /// ``MultisampleSurfaces/heldColor`` が、いまの描く先の絵を標本ごとに持っているか。立っている間は、描き足す
        /// 描き切りが正本を描き戻さずにこれを引き継ぐ。
        var color = false
        /// ``MultisampleSurfaces/carryColor`` が、いまの控えの絵を標本ごとに持っているか。
        var carryColor = false
    }

    /// 引き継ぐ面の中身。立てるのは ``Canvas`` の描き切りの後で、フレームの終わりに全部下ろす。描く先を描き切りの
    /// 外で書き換える口は、標本ごとの色を下ろす。
    var heldContents = HeldContents()

    /// 描く先と控えの標本ごとの色を入れ替える。控えを描く先へ戻す面の取り替えと対にする。
    func exchangeMultisampleColor() {
        guard var surfaces = multisample else { return }
        swap(&surfaces.heldColor, &surfaces.carryColor)
        multisample = surfaces
        let contents = heldContents
        heldContents = HeldContents(
            depth: contents.depth, color: contents.carryColor, carryColor: contents.color)
    }

    /// `source` (描く先か控え) を絵の写し (``pictureCopy``) へ写す blit を積む。写しが無ければ作る。前の段 (書き戻し・
    /// 前の 4x のパス) が終わるのを待ち、写し終わるのを続くパスと blit が待つ。
    @discardableResult
    func copyPicture(
        of source: any MTLTexture, into commands: any MTL4CommandBuffer
    ) throws(RenderFailure) -> any MTLTexture {
        let copy: any MTLTexture
        if let pictureCopy {
            copy = pictureCopy
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead]
            descriptor.storageMode = .private
            copy = try gpu.makeTexture(descriptor: descriptor)
            copy.label = "mokume.target.copy"
            pictureCopy = copy
            pictureCopiesMade += 1
        }
        copyReuse.used = true
        try Self.encodeCopy(of: source, into: copy, in: commands)
        return copy
    }

    /// 4x の保存した奥行きを、控えへ描くときの奥行きへ写す blit を積む。描く先へのパスより先に積む
    /// (描く先へのパスが奥行きを書き換えるため)。
    func encodeMultisampleCarryDepthCopy(into commands: any MTL4CommandBuffer) throws(RenderFailure) {
        guard let held = multisample?.heldDepth else {
            preconditionFailure("a carried 4x depth is copied only while a depth is held")
        }
        try Self.encodeCopy(of: held, into: multisampleCarryDepth(), in: commands)
    }

    // MARK: - 引き継ぐ面をいつまで持つか

    /// フレームの終わりに、引き継ぐ面 (``MultisampleSurfaces/held``) と絵の写し (``pictureCopy``) を持ち続けるかを
    /// 決める。**どちらも中身はフレームを越えない** ので、いつ手放しても絵は変わらず、変わるのは作り直す回数と
    /// 確保しているバイト数だけである。規則は 1 つで、2 組へ別々に当てる:
    ///
    /// 1. **続けて使う見込みがあるときだけ持つ。** 直近の ``SurfaceReuse/remembered`` フレームの内に前にも使った組は
    ///    持ち続け、初めて使った組はその場で手放す — 1 度だけ描く面 (`createGraphics`) は、描き終えれば何も残さない
    /// 2. 使わないフレームが ``SurfaceReuse/remembered`` 続いたら手放す。1 枚おきに使う組は作り直さない
    /// 3. この面のフレームが来なくなったら手放す。スケッチのフレームで数えるのが
    ///    ``RenderDevice/sweepReusedSurfaces()``、描かない回にすぐ手放すのが
    ///    ``RenderDevice/releaseReusedSurfaces()``
    func settleReusedSurfaces() {
        if HangVariant.current == .p2 { return }
        if heldReuse.endFrame() { releaseHeldSurfaces() }
        if copyReuse.endFrame() { releasePictureCopy() }
        sketchFramesSinceSettled = 0
        if keepsReusedSurfaces { gpu.noteKeepsReusedSurfaces(self) }
    }

    /// この面が最後にフレームを終えてから始まったスケッチのフレームの数。
    private var sketchFramesSinceSettled = 0

    /// 引き継ぐ面か絵の写しを持っているか。
    var keepsReusedSurfaces: Bool { pictureCopy != nil || multisample?.held.isEmpty == false }

    /// スケッチの次のフレームが始まった (規則 3)。
    func noteSketchFrame() {
        sketchFramesSinceSettled += 1
        if sketchFramesSinceSettled > SurfaceReuse.remembered { releaseReusedSurfaces() }
    }

    /// 持っている組を手放す。**中身を次の描き切りへ渡す途中の面と、前に確かめてから使った面は手放さない** — 止まって
    /// いる間に描き足すコールバックは、次に描くフレームまで同じ面を使う。
    func releaseReusedSurfaces() {
        let (usedHeld, usedCopy) = (heldReuse.takeUse(), copyReuse.takeUse())
        guard !usedHeld, !usedCopy, heldContents == HeldContents() else { return }
        releaseHeldSurfaces()
        releasePictureCopy()
    }

    private func releaseHeldSurfaces() {
        for surface in multisample?.held ?? [] { gpu.retire(surface) }
        multisample?.heldDepth = nil
        multisample?.heldColor = nil
        multisample?.carryColor = nil
        multisample?.carryDepth = nil
    }

    private func releasePictureCopy() {
        if let pictureCopy { gpu.retire(pictureCopy) }
        pictureCopy = nil
    }

    // MARK: - 画素として見る

    /// 描いた結果を画素として読み書きする面。返るのは描画先の写しへのビューである。
    ///
    /// 中身が確定しているのは GPU の仕事が終わったあとだけで、描画の経路は投入しても
    /// 待たない (#727)。だから**ここで待つ** — 投入済みのものが全部終わっていれば
    /// 何もせず返る。写しが最後に映してから GPU に新しい投入があれば、ここで読み戻しを
    /// 1 本積んで待つ (描き切りが読み戻しを積んでいれば、それは起きない)。ウィンドウは生の
    /// ポインタなので、**取ったフレームの中で使い切る**。
    ///
    /// **落ちない** ([ADR-0020] 決定 5)。写しを用意できなければ大きさ 0 のビューを返す —
    /// 読むと透明、書いても何も起きない。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    ///
    /// ## 同じ答えを 1 画素ごとに取り直さない ([#2369])
    ///
    /// 画素を 1 つ読み書きするたびにこの口を通る書き方 (`pixels[x, y]`) では、待ちと写しの確かめを
    /// 毎回やり直すと、費用の大半がそこに行く。前に返したウィンドウがまだ有効なら、**待たずに同じウィンドウを返す**。
    /// 有効とは、次の 3 つがそろうこと:
    ///
    /// - 前に ``RenderDevice/settle()`` が成功した後に、新しい投入が無い (``RenderDevice/isSettledThroughLatest``)。
    ///   投入は 1 本の道が ``RenderDevice/submissionCount`` を進めるので、見落とさない
    /// - 打ち切られた読み戻しの照会 (``RenderDevice/revokeDroppedDeliveries()``) を通した後でも、写しが
    ///   最新である (CPU が書いたままか、この面への最後の書き込み以後に映してある。別の面への投入では
    ///   崩れない・``mirrorIsCurrent(_:)``・#2786)
    /// - 写しが同じである (ビューは写しごとに不変)
    ///
    /// どれかが崩れていれば、今までどおりの遅い道 (待つ・映し直す・警告する) を通る。
    ///
    /// [#2369]: https://github.com/mokume-metal/mokume/issues/2369
    var pixels: Pixels {
        if let window = readableWindow, gpu.isSettledThroughLatest {
            gpu.revokeDroppedDeliveries()
            if let mirror = pixelMirror, window.mirror === mirror, mirrorIsCurrent(mirror) {
                return window
            }
        }
        gpu.settleQuietly(orWarn: "Could not wait for the GPU before reading pixels")
        do {
            let mirror = try mirrorForReading()
            // **写しが同じなら、ビューも同じでよい** (ビューは写しごとに不変)。別の面への投入で高速路の
            // 「新しい投入が無い」が崩れた回でも、ウィンドウの作り直しを払わない ([#2786])
            //
            // [#2786]: https://github.com/mokume-metal/mokume/issues/2786
            if let window = readableWindow, window.mirror === mirror { return window }
            let window = Pixels(
                base: mirror.storage.contents(), width: width, height: height,
                bytesPerRow: mirror.bytesPerRow, mirror: mirror)
            readableWindow = window
            return window
        } catch {
            Diagnostics.warn("Could not make a copy of the pixels: \(error.headline)")
            return .unavailable
        }
    }

    // MARK: - 写し

    /// 写し。無ければ作る。
    private func mirrorHolding() throws(RenderFailure) -> PixelMirror {
        if let pixelMirror { return pixelMirror }
        let mirror = try PixelMirror(gpu: gpu, width: width, height: height)
        pixelMirror = mirror
        pixelMirrorsMade += 1
        return mirror
    }

    /// 写しが、この面のいまの中身を映しているか。**読み戻しを積み直す要否も、前に返したビューを
    /// 使い回してよいかも、この 1 つの式で決める** (``mirrorForReading()``・``pixels``)。
    ///
    /// 見るのは**この面への書き込み**である — ``lastWriteSubmission`` 以後に映していれば、その後に
    /// 同じ ``RenderDevice`` へ積まれた別の面への投入 (描画・計算・アップロード) があっても、この面の
    /// 中身は変わっていない。かつては土台の投入の通し番号 (`gpu.submissionCount`) と比べていたので、
    /// 別の面が動くたびに静止した面の写しが無効になり、全面を読み戻し直していた ([#2786])。
    ///
    /// - CPU が書いたまま戻していない写しは CPU の側が最新なので、映し直さない。
    /// - 映した番号 (``PixelMirror/syncedThrough``) が 0 の写しは、まだ映していない、捨てた書き込みを載せて
    ///   いる、打ち切られた読み戻しの中身を載せているかもしれない — 無効である。
    /// - 描き切りの末尾に読み戻しを積む投入は、面を書く投入でもある。同じ番号で映してあるので、
    ///   等号を許す。
    ///
    /// **打ち切られた書き込みも ``lastWriteSubmission`` を進める** (投入が名乗る・``noteWritten(by:)``)
    /// ので、写しは無効のままになる。内容の有効性は番号で、打ち切りの記録は ``heldDrop`` が持つ — 混ぜない。
    ///
    /// [#2786]: https://github.com/mokume-metal/mokume/issues/2786
    private func mirrorIsCurrent(_ mirror: PixelMirror) -> Bool {
        mirror.hasPendingWrites
            || (mirror.syncedThrough > 0 && mirror.syncedThrough >= lastWriteSubmission)
    }

    /// いまの絵を映した写し。**呼ぶ前に ``RenderDevice/settle()`` が済んでいること。**
    ///
    /// CPU が書いたまま戻していない写しは CPU の側が最新なので、映し直さない。それ以外で、
    /// この面への最後の書き込みより前にしか映していなければ (``mirrorIsCurrent(_:)``)、読み戻しを
    /// 1 本積んで終わるまで待つ。
    ///
    /// **「映した」の印は結末を見ずに付ける。** 結末が届くのは後なので、ここでは待たない。読み戻しが
    /// 打ち切られていたと分かったら、投げる読む口の判定 (``judgeDroppedWork()``) が印を下ろす
    /// ([#1932])。読み戻しは写しを書くだけで面の中身は変えないので、書く先として面を渡さない。
    ///
    /// [#1932]: https://github.com/mokume-metal/mokume/issues/1932
    private func mirrorForReading() throws(RenderFailure) -> PixelMirror {
        // 打ち切られた読み戻しの「映した」を、映し直すかを見る前に下ろす (#2199)
        gpu.revokeDroppedDeliveries()
        let mirror = try mirrorHolding()
        if mirrorIsCurrent(mirror) { return mirror }
        let submission = try gpu.withCommands { commands throws(RenderFailure) in
            try encodePixelReadback(into: commands)
            return gpu.commit(commands)
        }
        markPixelsMirrored(through: submission)
        try gpu.settle()
        return mirror
    }

    /// テクスチャから写しへ読み戻す blit を積む。**描き切りの末尾に積む形。**
    ///
    /// 積んだコマンドを投入したら、その番号を ``markPixelsMirrored(through:)`` で
    /// 知らせる — 知らせないと、次に ``pixels`` を頼まれたときにもう 1 本積む。
    func encodePixelReadback(into commands: any MTL4CommandBuffer) throws(RenderFailure) {
        let mirror = try mirrorHolding()
        guard let encoder = commands.makeComputeCommandEncoder() else {
            throw .encoderUnavailable
        }
        // **描き終わるのを待つ。** この世代は encoder をまたぐ依存を自動では張らない
        // (#341)。前の書き戻し (blit) も待つ — 間に描画が無い形でも順が崩れないように
        encoder.barrier(
            afterQueueStages: [.fragment, .blit], beforeStages: .blit,
            visibilityOptions: .device)
        encoder.copy(
            sourceTexture: texture, sourceSlice: 0, sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            destinationBuffer: mirror.storage, destinationOffset: 0,
            destinationBytesPerRow: mirror.bytesPerRow, destinationBytesPerImage: 0)
        encoder.endEncoding()
        pixelReadbacksEncoded += 1
    }

    /// 読み戻しを積んだコマンドが、番号 `submission` で投入されたことを記録する。
    ///
    /// **結末を見ずに記録する** — 呼ぶ 2 か所 (``mirrorForReading()`` と、描き切りの末尾に読み戻しを
    /// 積む `Canvas` の描き切り) は投入した直後で、結末はまだ届いていない。その投入が打ち切られて
    /// いたら、投げる読む口の判定 (``judgeDroppedWork()``) が範囲の中に見つけて投げ、
    /// 印を下ろす ([#1932])。投げない口 (`pixels`・`get`・`loadPixels()`) は投げないが
    /// ([ADR-0020] 決定 5)、**結末が届いた後で土台が同じく印を下ろす** ([#2199])。読み戻しは面を書かない
    /// ので、面の中身は無事で、次の読みが映し直せば取り戻せる。結末が届くまでの読みは古い写しを返す。
    ///
    /// [#2199]: https://github.com/mokume-metal/mokume/issues/2199
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    /// [#1932]: https://github.com/mokume-metal/mokume/issues/1932
    func markPixelsMirrored(through submission: UInt64) {
        guard let pixelMirror else { return }
        pixelMirror.syncedThrough = submission
        // 打ち切られていたら、投げない口でも「映した」を下ろす (``submissionSettled(_:dropped:)``・#2199)
        gpu.awaitSettlement(of: submission, by: self)
    }

    /// CPU が写しへ書いたものをテクスチャへ戻す blit を積む。**書いていなければ何も積まない。**
    ///
    /// GPU がこの描画先へ触るコマンドの**先頭**に積む (描き切り・出力段)。積んだ blit を
    /// 後続の段が待つ仕掛けもここで積む。
    ///
    /// **この描画先を描く先に持つ ``Canvas`` があるなら、それを通す**
    /// (`Canvas.encodePixelWriteBackKeepingCarry(into:)`)。効果を掛けた面では、止まっている間に
    /// 書いた画素を効果を通す前の絵へも写す要があり、ここを直に呼ぶとそれが抜ける ([#1524])。
    ///
    /// - Returns: 積んだら `true`。**積んだコマンドを投入したら ``markPixelsWrittenBack(by:)``
    ///   で知らせる** — ここでは「戻した」ことにしない。積んだ後で組み立てが投げると
    ///   コマンドは捨てられるので、ここで下ろすと CPU の書き込みが黙って失われる ([#1183])。
    ///
    /// [#1183]: https://github.com/mokume-metal/mokume/issues/1183
    /// [#1524]: https://github.com/mokume-metal/mokume/issues/1524
    func encodePixelWriteBack(into commands: any MTL4CommandBuffer) throws(RenderFailure) -> Bool {
        guard let mirror = pixelMirror, mirror.hasPendingWrites else { return false }
        if let failPixelWriteBackForTesting { throw failPixelWriteBackForTesting }
        assertPlacersSettledBeforeWriting()
        guard let encoder = commands.makeComputeCommandEncoder() else {
            throw .encoderUnavailable
        }
        encoder.copy(
            sourceBuffer: mirror.storage, sourceOffset: 0, sourceBytesPerRow: mirror.bytesPerRow,
            sourceBytesPerImage: 0,
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            destinationTexture: texture, destinationSlice: 0, destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        // **戻し終わるのを、続く描画・効果・読み戻しが待つ。** `.device` を渡さないと
        // 実行順だけ揃って中身が見えない (#341 で実測)
        encoder.barrier(
            afterStages: .blit, beforeQueueStages: [.vertex, .fragment, .blit],
            visibilityOptions: .device)
        encoder.endEncoding()
        pixelWriteBacksEncoded += 1
        return true
    }

    /// 書き戻しを積んだコマンドが投入されたことを記録する。**投入の後でだけ呼ぶ。**
    ///
    /// 積んでから投入するまでの間に CPU が写しへ書く経路は無い (どちらも main actor の上で
    /// 続けて走る) ので、ここで下ろしても書き込みは取りこぼさない。
    ///
    /// **書き戻した投入の番号を写しに残す** (``PixelMirror/writtenBackBy``)。その投入が打ち切られて
    /// いたら、書いた画素は面へ届いていない。投げる読む口の判定がそれを見つけたとき、写しをまだ
    /// 読み戻しで上書きしていなければ、書き込み待ちを立て直す (``judgeDroppedWork()``・[#1932])。
    ///
    /// **その投入が打ち切られたら、結末が届いた後で土台が同じ立て直しをする** (``rewritePixels(droppedAt:)``・
    /// [#2199])。投げる読む口を呼ばない経路 (ウィンドウ・`save()`・録り) でも、書いた画素を次の描き切りが戻す。
    /// 呼び手 (描き切り・追い付き・出力段の書き戻し) はすべてここを通るので、預けるのもここ 1 か所である。
    ///
    /// [#1932]: https://github.com/mokume-metal/mokume/issues/1932
    /// [#2199]: https://github.com/mokume-metal/mokume/issues/2199
    func markPixelsWrittenBack(by submission: UInt64) {
        guard let pixelMirror else { return }
        noteContentWritten()
        pixelMirror.hasPendingWrites = false
        pixelMirror.writtenBackBy = submission
        gpu.awaitSettlement(of: submission, by: self)
    }

    /// 書いた画素を書き戻した投入 `submission` が打ち切られた。**写しが書いた画素の唯一の写しなら、
    /// 書き込み待ちを立て直す** — 次にこの面へ触る投入が書き戻し直す。立て直したら `true`。
    ///
    /// **打ち切りから立て直す口はここ 1 つにする** ([#2199])。投げる読む口の判定 (``judgeDroppedWork()``・
    /// [#1932]) と、結末が届いた後の土台の取り消し (``RenderDevice/revokeDroppedDeliveries()``) の両方が
    /// 呼ぶ。先に立て直した側の後では、書き込み待ちが立っている (か、書き戻し直して番号が進んでいる)
    /// ので、もう片方は何もしない — 2 度書き戻さない。
    ///
    /// 立て直さないのは、書き戻した番号がもう `submission` でない (書き戻し直した・捨てた) とき、書き込み
    /// 待ちが既に立っている (CPU の側が最新) とき、写しを読み戻しで上書きした後 (書いた画素は写しにも
    /// 残っていない) とき、**打ち切りの後でこの面へ書く投入があったとき** (``lastWriteSubmission`` が
    /// `submission` より進んだ) である。
    ///
    /// 最後の条件を置くのは、**書き戻しが写しの全面を面へ戻す**からである。打ち切りの後にこの面へ描いた
    /// 分 (結末が届くまでの数フレーム) があれば、書き戻し直しはそれを打ち切る前の絵へ巻き戻す — 背景を
    /// 塗らずに重ねるスケッチではその数フレームの線が消え、効果を通した面では効果を通す前の絵の控えまで
    /// 古い絵に置き換わる (#2199 の反証 1)。立て直さなければ失うのは書いた画素だけなので、そちらに倒す。
    /// 書いた画素は、打ち切られた回の描いた絵と同じく取り戻さない側に入る。
    ///
    /// [#1932]: https://github.com/mokume-metal/mokume/issues/1932
    /// [#2199]: https://github.com/mokume-metal/mokume/issues/2199
    @discardableResult
    func rewritePixels(droppedAt submission: UInt64) -> Bool {
        guard let pixelMirror, pixelMirror.writtenBackBy == submission,
            pixelMirror.holdsWrittenBackPixels, lastWriteSubmission == submission
        else { return false }
        pixelMirror.hasPendingWrites = true
        return true
    }

    /// CPU が写しへ書いたまま戻していないものを、**戻さずに捨てる** ([#1678])。書いていなければ
    /// 何もしない。
    ///
    /// 呼ぶのは描かずに捨てたフレームの片付け (``Canvas`` の `discardFrame()`) と、全面を塗り直す
    /// ``fill(with:)`` である。**書き込み待ちを捨てる口はここ 1 つにする** — 旗だけを下ろす形を
    /// 2 つ目の口に書くと、写しの印を戻し忘れる。
    ///
    /// 捨てたフレームで捨てるのは、書いた画素が置いた図形と同じくそのフレームに属するからである
    /// ([ADR-0021] 決定 4 の追補 (2026-09-27))。捨てたフレームの図形が次のフレームで描かれない
    /// のと同じく、書いた画素も次の描き切りで面へ戻さない。
    ///
    /// **写しは捨てた値を載せたままなので、「まだ映していない」へ戻す** (``PixelMirror/syncedThrough``
    /// を 0 に)。旗を下ろすだけだと、投入が進んでいなければ次の読み出しが写しをそのまま返し、捨てた
    /// 画素が見える。描く先は作るときに 1 本投入している (塗って始める) ので、0 は投入の番号と
    /// 一致せず、次に読むときに面から映し直す。
    ///
    /// [ADR-0021]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0021-solid-space-and-frame-assembly.md
    /// [#1678]: https://github.com/mokume-metal/mokume/issues/1678
    func discardPixelWrites() {
        guard let mirror = pixelMirror, mirror.hasPendingWrites else { return }
        mirror.hasPendingWrites = false
        mirror.syncedThrough = 0
        // 前に書き戻した画素の上に捨てた画素が載っているので、書き戻しの打ち切りから立て直さない
        mirror.writtenBackBy = 0
    }

    // MARK: - 描く

    /// この描画先へ描くパスの記述を作る。
    ///
    /// - Parameters:
    ///   - clearColor: 塗り直す色。`nil` なら前の内容の上に描き足す。
    ///   - multisampling: 三角形の経路を含む描き切りの、4x のパスの引き継ぎ (ADR-0039 決定 3)。`nil` なら 1 標本で、
    ///     奥行きも型板も持たない — 1 標本で描く数式の図形は、どちらも比べず書かない。
    func makeRenderPass(
        clearColor: Color?, multisampling: Multisampling? = nil
    ) -> MTL4RenderPassDescriptor {
        assertPlacersSettledBeforeWriting()
        if let multisampling {
            return makeMultisampledRenderPass(clearColor: clearColor, multisampling)
        }
        let pass = MTL4RenderPassDescriptor()
        let attachment = pass.colorAttachments[0]!
        attachment.texture = texture
        attachment.storeAction = .store
        if let clearColor {
            attachment.loadAction = .clear
            // **面へ移す関所を通す** (上限を越えた成分を図形の経路と同じ ±65504 で止める・#1691)
            attachment.clearColor = HalfSurface.clearColor(clearColor)
        } else {
            attachment.loadAction = .load
        }
        if let singleSampleDepth, let singleSampleStencil {
            let depth = pass.depthAttachment!
            depth.texture = singleSampleDepth
            depth.loadAction = .clear
            depth.clearDepth = 1
            depth.storeAction = .dontCare
            let stencil = pass.stencilAttachment!
            stencil.texture = singleSampleStencil
            stencil.loadAction = .clear
            stencil.clearStencil = 0
            stencil.storeAction = .dontCare
        }
        return pass
    }

    /// 4x のパスが、前後の描き切りと何を受け渡すか。
    struct Multisampling {
        /// 前の描き切りが残した奥行きを引き継ぐか。**「同じフレームで既に描き切ったか」ではない** ([#1888]) —
        /// フレームの最後の描き切りは奥行きを捨てるので、フレームの合間の最初の描き切りに読める奥行きは無い。逆に、
        /// フレームの合間 (止まっている間・`setup()`) に描き切って残した奥行きは、次のフレームの最初の描き切りが
        /// 引き継ぐ。立てるかどうかは ``Canvas`` が決める。
        ///
        /// [#1888]: https://github.com/mokume-metal/mokume/issues/1888
        var continuingDepth = false
        /// 前の描き切りが残した標本ごとの色を引き継ぐか。
        var continuingColor = false
        /// このあとに引き継いで描き切りうるか (同じフレームの続きと、フレームの合間に描き切るとき)。奥行きと
        /// 標本ごとの色を残す。
        var keeping = false
    }

    /// 4x の描き切りのパス (ADR-0039 決定 3)。面は ``prepareMultisample(holding:drawingIntoCarry:)`` で
    /// そろえてある。
    ///
    /// 色は memoryless の面に描き、終わりに描く先へ resolve する。memoryless の面は読み込めないので、
    /// 描き足すパスは塗って始め、描く側が頭で正本の写しを全標本へ描き戻す (``RenderDevice/drawBackState(sampleCount:onlyChanged:)``)。
    ///
    /// **奥行きはフレームごとに作り直す。** いちばん奥から始めるので、最初に置いた立体は必ず通り、あとから来た手前の
    /// ものがそれを隠す。「フレームごと」であって「パスごと」ではない — 1 フレームを何回かに分けて描き切ることが
    /// ある (画素を読む・置いた描き場所の描き換えのうち、置いた側の写しの上限に達した・写しを用意できないとき) ので、
    /// 途中の区切りで消すと描いた順で決まる絵に戻る。フレームの合間に描き切った立体も、次に描くフレームの絵の
    /// 一部なので引き継ぐ (ADR-0021 決定 2 の改訂 (2026-09-30)・#1888)。残して引き継ぐのは保存の面
    /// (``MultisampleSurfaces/heldDepth``) だけで、引き継がず残さないパスは memoryless の奥行きで描く —
    /// 分けて描き切らないスケッチは、奥行きの書き出しを払わない。
    private func makeMultisampledRenderPass(
        clearColor: Color?, _ multisampling: Multisampling
    ) -> MTL4RenderPassDescriptor {
        guard let surfaces = multisample else {
            preconditionFailure("4x surfaces are prepared before a 4x pass is made")
        }
        multisampledPassesMade += 1
        let pass = MTL4RenderPassDescriptor()
        let attachment = pass.colorAttachments[0]!
        attachment.texture = surfaces.color
        attachment.resolveTexture = texture
        attachment.loadAction = .clear
        attachment.clearColor = clearColor.map { HalfSurface.clearColor($0) } ?? MTLClearColor()
        attachment.storeAction = .multisampleResolve
        // 分けて描き切るフレームは、標本ごとの色を private の面で次の描き切りへ渡す (案 a)
        if multisampling.continuingColor || multisampling.keeping {
            guard let held = surfaces.heldColor else {
                preconditionFailure("the held 4x color is prepared before a pass keeps or continues it")
            }
            attachment.texture = held
            if multisampling.continuingColor { attachment.loadAction = .load }
            if multisampling.keeping { attachment.storeAction = .storeAndMultisampleResolve }
        }

        let depth = pass.depthAttachment!
        if multisampling.continuingDepth || multisampling.keeping {
            guard let held = surfaces.heldDepth else {
                preconditionFailure("the held 4x depth is prepared before a pass keeps or continues it")
            }
            depth.texture = held
        } else {
            depth.texture = surfaces.depth
        }
        if multisampling.continuingDepth {
            depth.loadAction = .load
        } else {
            depth.loadAction = .clear
            depth.clearDepth = 1
        }
        depth.storeAction = multisampling.keeping ? .store : .dontCare

        let stencil = pass.stencilAttachment!
        stencil.texture = surfaces.stencil
        stencil.loadAction = .clear
        stencil.clearStencil = 0
        stencil.storeAction = .dontCare
        return pass
    }

    /// 描画先を 1 色で塗り、GPU が終わるまで待つ。
    ///
    /// **効果を掛けたキャンバスの描画先 (``Canvas/output`` など) を止まっている間に塗るときは、``Canvas``
    /// の API を通す** (`background()`)。ここで塗ると、次のフレームの入りになる効果を通す前の絵には
    /// 届かない ([#1524](https://github.com/mokume-metal/mokume/issues/1524))。
    ///
    /// **出す先を塗る前に、置いた側へ置いた時点の絵をコピーさせる** ([#1942])。この描画先を出力先に持つ
    /// グラフィックスが置かれていても、置いた側に塗った後の絵は出ない。
    ///
    /// [#1942]: https://github.com/mokume-metal/mokume/issues/1942
    public func fill(with color: Color) throws(RenderFailure) {
        // 描画先の絵が変わる前に、置いた側へ写させる (`Canvas.settlePlacersBeforeChange()`)。置いた側が
        // 居なければ (`createGraphics` が作った直後など) 何もしない。コマンドを開く前に通す
        drawer?.settlePlacersBeforeChange()
        // 全画素を塗り直すので、写しに残っていた CPU の書き込みは戻さず捨てる。**旗だけ下ろさず、
        // 捨てる口を通す** ([#1678] の反証 3) — 塗る投入より前に投げると、投入の番号が進まないまま
        // 捨てた値を載せた写しが読まれる
        //
        // [#1678]: https://github.com/mokume-metal/mokume/issues/1678
        discardPixelWrites()
        heldContents.color = false
        try gpu.withCommands { commands throws(RenderFailure) in
            guard
                let encoder = commands.makeRenderCommandEncoder(
                    descriptor: makeRenderPass(clearColor: color))
            else {
                throw .encoderUnavailable
            }
            encoder.endEncoding()
            try gpu.commitAndWait(commands, writing: [self])
        }
    }

    // MARK: - 読み出す

    /// 描画先の内容を CPU 側へ読み出す。
    ///
    /// 読み出せるのは**作業空間そのままの値**で、表示のための変換は経ていない。
    /// 表示・書き出しのための変換は出力段が 1 度だけ行う ([ADR-0011] 決定 3)。
    ///
    /// 読むのはコピー (`pixels` と同じバッファ) である。待つのはコミット済みの描画が終わる
    /// まで (全部終わっていれば何もしない・#727) で、コピーが古ければ読み戻しを 1 本積んで
    /// 待つ。行の間隔が幅ぶんより広いことがあるので、値としての ``PixelBuffer`` へ移す
    /// ときに詰める。
    ///
    /// **GPU が仕上げなかった絵は返さない** ([#1932])。返す絵が依存したコミットのどれかを GPU が打ち切って
    /// いたら、``RenderFailure/workDropped(reason:)`` を投げる。打ち切られたコミットは 1 画素も書かない
    /// のに、完了のシグナルは進むので、待ちが成り立っても絵は仕上がっていないことがある ([#1065])。
    ///
    /// - **依存したコミット (判定の範囲)**: この描画先で前に投げる読む API (これと ``encodeForDisplay(scale:)``・
    ///   ``writePNG(to:)``) が判定した後に、同じ ``RenderDevice`` へ積まれたコミットすべて。この読みが
    ///   積んだ読み戻しまでを含む。初めての読みでは、描画先を作ったときから。**描画先へ書くコミットに絞らない** —
    ///   置いた別のグラフィックスの描画のように、絵が依存するのに描画先へは書かないコミットもあるためで、同じ土台の
    ///   別の描画先へのコミットの打ち切りでも投げる
    /// - **判定は結末が届いてから**下す。シグナルが進んだ後も、結末が届くまで待つ。待つ上限は
    ///   ``RenderDevice/waitLimitSeconds`` で、シグナルの待ちとは別に数える (最長でシグナルと結末のそれぞれの
    ///   上限ぶん待つ)。上限までに届かなかった結末は、打ち切りとして投げる (理由はそう報告する)
    /// - **投げた後**: この描画先へ書いたコミット (描画・塗り・書き戻し・効果・拡大) が打ち切られていたら、
    ///   描画先の中身は仕上がっていないので、この描画先へ書く新しいコミットが積まれるまで、何も積まずに同じ理由で
    ///   投げる。この描画先へ書かないコミット (読み戻し・出力段・別の描画先への描画・計算) だけが打ち切られていた
    ///   なら、その回だけ投げ、次の読みは描画先を読み直す。CPU が書いた画素の書き戻しが打ち切られていた
    ///   とき、**打ち切りの後にこの描画先へ描いていなければ**、書いた画素は失わず、次にこの描画先へ描くときに
    ///   書き戻し直す。**描いていれば、`set()` などで書いた画素は失われうる** — 書き戻しはコピーの全面を
    ///   戻すので、書き戻し直すと後から描いた絵を巻き戻すため ([#2199])
    ///
    /// 毎フレーム読む API (`pixels`・`loadPixels()`・`get`) は投げない ([ADR-0020] 決定 5)。打ち切りは
    /// 最初の 1 回だけ警告として報告する。
    ///
    /// [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    /// [#1065]: https://github.com/mokume-metal/mokume/issues/1065
    /// [#1932]: https://github.com/mokume-metal/mokume/issues/1932
    /// [#2199]: https://github.com/mokume-metal/mokume/issues/2199
    public func readPixels() throws(RenderFailure) -> PixelBuffer {
        try refuseHeldDrop()
        // 出す先なら、止まっている間に変わった描く先を広げ直してから読む ([#1882])
        //
        // [#1882]: https://github.com/mokume-metal/mokume/issues/1882
        try catchUpWithDrawnPicture()
        try gpu.settle()
        // **CPU が書いた画素を書き戻したまま、まだ読み戻していない写しは、読み戻しで上書きする前に
        // 判定する。** 書き戻しが打ち切られていれば、書いた画素は写しにしか残っていない (#1932)
        if let pixelMirror, pixelMirror.holdsWrittenBackPixels { try judgeDroppedWork() }
        let mirror = try mirrorForReading()
        try judgeDroppedWork()
        let count = width * 4 * height
        let rowBytes = width * Self.bytesPerPixel
        let source = mirror.storage.contents()
        precondition(
            MemoryLayout<Float16>.stride * 4 == Self.bytesPerPixel && mirror.bytesPerRow >= rowBytes
                && mirror.storage.length >= (height - 1) * mirror.bytesPerRow + rowBytes)
        // 全行を写して全要素を初期化するので、0 で埋めずに確保する
        let components = [Float16](unsafeUninitializedCapacity: count) { buffer, initialized in
            let destination = UnsafeMutableRawPointer(buffer.baseAddress!)
            for row in 0..<height {
                destination.advanced(by: row * rowBytes)
                    .copyMemory(from: source.advanced(by: row * mirror.bytesPerRow), byteCount: rowBytes)
            }
            initialized = count
        }
        return PixelBuffer(width: width, height: height, components: components)
    }

    // MARK: - 投げる読む口の判定 (#1932)

    /// 打ち切りの判定の範囲を、いま土台に積まれている最後の投入の後から始める。**これより前の投入は、次の
    /// 読み出しの判定に入れない。**
    ///
    /// 使い回す作業の面 (``Image/filtered(_:)``) のように、中身を毎回すべて書き直してから読む面が使う。
    /// 範囲を捨てるのは、面を作ってからの別の面の投入 (スケッチ本体の描画など) の打ち切りで、この読み出しが
    /// 巻き添えになって投げないため。この呼び出しの後に積んだ投入 (描画・読み戻し) は判定に入る。
    func judgeDroppedWorkFromNow() {
        judgedThrough = gpu.submissionCount
    }

    /// 前の判定でこの面へ書いた投入の打ち切りを見つけたまま、この面へ書く新しい投入が無ければ、
    /// 同じ理由で投げる。**投げる読む口の頭で、何かを積む前に呼ぶ。**
    ///
    /// この面へ書く新しい投入が積まれていれば持ち越しを下ろし、次の判定に任せる。
    func refuseHeldDrop() throws(RenderFailure) {
        guard let held = heldDrop else { return }
        guard lastWriteSubmission == held.lastWrite else {
            heldDrop = nil
            return
        }
        throw .workDropped(reason: held.reason)
    }

    /// この面の中身を書き換える投入が、番号 `submission` で投入された。
    /// ``RenderDevice/commit(_:retaining:writing:)`` が呼ぶ。
    func noteWritten(by submission: UInt64) {
        lastWriteSubmission = submission
    }

    /// 面を、効果の控え `partner` の面と取り替える ([#2388])。**写さない。**
    ///
    /// ``Canvas/exchangeTargetWithCarry()`` だけが呼ぶ。2 回取り替えれば元の面である。**初めて取り替える
    /// とき、相手をこの描き場所に結ぶ** (``exchangePartner``)。
    ///
    /// **出す先を書き換える口なので、置いた側が居ないことを検算する** ([#1942]・
    /// ``assertPlacersSettledBeforeWriting()``)。呼ぶ側は ``Canvas/settlePlacersBeforeChange()`` を先に通す
    /// (描き切りの頭・打ち切りの取り消し ``Canvas/carryDropped(_:)``)。
    ///
    /// 2 枚の面は同じ形 (大きさ・形式) でなければならない — 描く細かさの控えとだけ取り替える。
    ///
    /// [#1942]: https://github.com/mokume-metal/mokume/issues/1942
    /// [#2388]: https://github.com/mokume-metal/mokume/issues/2388
    func exchangeTexture(with partner: StageImage) {
        assertPlacersSettledBeforeWriting()
        assert(
            partner.width == width && partner.height == height
                && partner.texture.pixelFormat == texture.pixelFormat,
            "A target only exchanges its surface with a surface of the same shape")
        if exchangePartner !== partner { exchangePartner = partner }
        swap(&texture, &partner.texture)
        heldContents.color = false
    }

    /// 面の中身を、投入を介さずに別の絵へ持ち替えた ([#2388])。**写しの「映した」を下ろし、
    /// 出し直す印 (``contentRevision``) を進める。**
    ///
    /// 持ち替えは ``exchangeTexture(with:)`` を、打ち切られた投入の記帳を取り消すとき (``Canvas/carryDropped(_:)``)
    /// にもう一度呼ぶ。投入が書いた面の番号 (``lastWriteSubmission``) は進まないので、映してある写しを
    /// 新しいと見誤らないように下ろし、止まっている間のウィンドウが出し直せるように印を進める。CPU が書いた
    /// まま戻していない写しは CPU の側が最新なので触らない。
    ///
    /// [#2388]: https://github.com/mokume-metal/mokume/issues/2388
    func noteTextureReplaced() {
        texturesReplaced &+= 1
        guard let pixelMirror, !pixelMirror.hasPendingWrites else { return }
        pixelMirror.syncedThrough = 0
    }

    /// 投げる読む口が、返す絵の拠った範囲の投入を判定する。**範囲の投入を待ち終えてから呼ぶ。**
    ///
    /// 範囲は ``judgedThrough`` の後から、いま土台に積まれている最後の投入まで。結末が届くのを
    /// 待ち (``RenderDevice/droppedWork(after:through:)``)、打ち切りがあれば番号の最も小さいものの
    /// 理由で投げる。
    ///
    /// 投げるときは、打ち切られた投入に合わせて写しと持ち越しを直す。
    ///
    /// - **この面へ書いた投入**が打ち切られていたら、持ち越す (``heldDrop``)。面の中身は仕上がって
    ///   いない。読むだけの投入 (読み戻し・出力段) や別の面への投入だけなら持ち越さない — 面は無事で、
    ///   次の読みは今の中身を読み直す
    /// - **CPU が書いた画素の書き戻し**が打ち切られていて、写しをまだ読み戻しで上書きしていなければ、
    ///   写しが書いた画素の唯一の写しである。書き込み待ちを立て直し、次にこの面へ触る投入が書き
    ///   戻し直す
    /// - それ以外は写しの「映した」を下ろす — 打ち切られた読み戻しの中身を、次の読みがそのまま返さ
    ///   ないように。CPU が書いたまま戻していない写しは CPU の側が最新なので触らない
    func judgeDroppedWork() throws(RenderFailure) {
        let through = gpu.submissionCount
        let drops = gpu.droppedWork(after: judgedThrough, through: through)
        judgedThrough = through
        guard let first = drops.first else { return }
        let surface = ObjectIdentifier(self)
        if let wrote = drops.first(where: {
            $0.wrote.contains(surface) || $0.submission == clearSubmission
        }) {
            heldDrop = (wrote.reason, lastWriteSubmission)
        }
        if let pixelMirror, !pixelMirror.hasPendingWrites {
            let writeBack = pixelMirror.writtenBackBy
            let rewrote =
                drops.contains { $0.submission == writeBack } && rewritePixels(droppedAt: writeBack)
            if !rewrote { pixelMirror.syncedThrough = 0 }
        }
        throw .workDropped(reason: first.reason)
    }
}

/// 描画先の画素の写し。CPU から読み書きできる置き場。
///
/// **どちらが最新かを 2 つの値で持つ。** `hasPendingWrites` が立っていれば CPU の側が
/// 最新で、次に GPU がこの描画先へ触る前に書き戻される。立っていなければ GPU の側が
/// 最新で、`syncedThrough` (最後に映した投入の番号) より新しい投入があれば映し直す。
// `isolated deinit` を持つ型は隔離を明示する。**理由は `RenderDevice` の冒頭が持つ**
// (release のテストビルドでは既定隔離が取り込み側から見失われる・#761)。
@MainActor final class PixelMirror {
    /// 置き場。`.shared` なので CPU からそのまま読み書きできる。
    let storage: any MTLBuffer
    /// 死ぬときに置き場を退かせる先。
    private let gpu: RenderDevice
    /// 1 行あたりのバイト数。
    let bytesPerRow: Int
    /// CPU が書いたまま、まだテクスチャへ戻していないか。
    var hasPendingWrites = false
    /// CPU が写しへ書いた回数 (作ってから通算)。``RenderTarget/contentRevision`` の一部。
    ///
    /// 書き込み待ちの旗とは別に数える: 旗は戻すと下りるが、この数は下りない。ウィンドウへ出す側は「前に出した
    /// ときから書かれたか」を見るので、書き込み待ちが戻された後でも、書いた事実が残らなければならない。
    private(set) var cpuWriteCount: UInt64 = 0

    /// CPU が写しへ書いた。**書く口 (``Pixels``) はすべてここを通る** — 旗を直に立てると数えそびれ、
    /// 止まっている間に書いた画素がウィンドウにも出口にも出ない ([#2367])。
    ///
    /// [#2367]: https://github.com/mokume-metal/mokume/issues/2367
    func noteCPUWrite() {
        hasPendingWrites = true
        cpuWriteCount &+= 1
    }
    /// この番号までの投入の結果を映している。0 は面を映していない — まだ 1 度も映していないか、
    /// 捨てた書き込みを載せている (``RenderTarget/discardPixelWrites()``) か、打ち切られた読み戻しの
    /// 中身を載せているかもしれない (``RenderTarget/judgeDroppedWork()``・#1932)。
    ///
    /// **積んだ時点で進め、結末は見ない** (読み戻しの結末は後から届く)。打ち切られていたと分かるのは
    /// 投げる読む口の判定で、そこで 0 に戻す。
    var syncedThrough: UInt64 = 0
    /// CPU が書いた画素を最後に書き戻した投入の番号。まだ書き戻していないか、書き込み待ちを捨てたら 0。
    ///
    /// 書き戻しが打ち切られると、書いた画素は面へ届かず、写しにしか残らない。投げる読む口の判定は、
    /// 写しをまだ読み戻しで上書きしていなければ (``holdsWrittenBackPixels``)、書き込み待ちを立て直す
    /// (``RenderTarget/judgeDroppedWork()``・#1932)。
    var writtenBackBy: UInt64 = 0

    /// CPU が書いた画素を書き戻した後、写しをまだ読み戻しで上書きしていないか。書き戻しと読み戻しが
    /// 同じ投入に載る (描き切りの末尾) ときも含む — 打ち切られたなら、どちらも走っていない。
    var holdsWrittenBackPixels: Bool {
        !hasPendingWrites && writtenBackBy > 0 && syncedThrough <= writtenBackBy
    }

    init(gpu: RenderDevice, width: Int, height: Int) throws(RenderFailure) {
        // blit の行間隔に整列の要求は無い (リニアテクスチャを置き場に載せるときの要求は
        // ここには効かない) ので、幅ぶんそのままでよい
        bytesPerRow = width * RenderTarget.bytesPerPixel
        storage = try gpu.makeReadableBuffer(byteCount: bytesPerRow * height)
        storage.label = "mokume.target.mirror"
        self.gpu = gpu
    }

    /// **置き場を常駐から退かせる** ([#795])。画素のビュー (``Pixels``) は写しを抱えるので、
    /// ウィンドウを使い切るまではここは走らない。
    ///
    /// [#795]: https://github.com/mokume-metal/mokume/issues/795
    isolated deinit { gpu.retire(storage) }
}

// MARK: - 打ち切られた投入の結末 (#2199)

extension RenderTarget: SettlementObserver {
    /// この面の記帳を進めた投入の結末が届いた ([#2199])。打ち切られていたら、まだその投入の記帳が
    /// 生きているものだけを取り消す。
    ///
    /// - **書き戻し**: 書き込み待ちを立て直す (``rewritePixels(droppedAt:)``。後にこの面へ書く投入が
    ///   あれば立て直さない)
    /// - **読み戻し**: 写しの「映した」を下ろす。写しは打ち切られた読み戻しの前の中身 (初めてなら 0) の
    ///   ままなので、次の読みが面から映し直す。書き込み待ちが立っていれば CPU の側が最新なので触らない。
    ///   投げる読む口の判定 (``judgeDroppedWork()``) と同じ扱いである
    /// - **作ったときの塗り**: 後にこの面へ書く投入も、CPU が写しへ書いたまま戻していない画素も無ければ、
    ///   透明な黒で塗り直す (``clearAgain()``)。どちらかがあれば取り戻さない — 描いた分を塗り潰さない。
    ///   写しへ書いた画素は塗られていない面を映した写しの上に載っていて、書き戻しは写しの全面を戻すので、
    ///   塗り直しても書き戻しが未定義の中身で上書きする (書き戻しを立て直さないのと同じ向き・#2199 の
    ///   反証 C9)
    package func submissionSettled(_ submission: UInt64, dropped: Bool) {
        guard dropped else { return }
        rewritePixels(droppedAt: submission)
        if let pixelMirror, !pixelMirror.hasPendingWrites, pixelMirror.syncedThrough == submission {
            pixelMirror.syncedThrough = 0
        }
        if submission == clearSubmission, lastWriteSubmission == submission,
            pixelMirror?.hasPendingWrites != true
        {
            clearAgain()
        }
    }

    /// 作ったときの塗りが打ち切られた面を、透明な黒で塗り直す ([#2199])。**待たない。** 塗れなければ
    /// 1 行名乗って諦める (面の中身は未定義のまま — 塗り直す前と同じ)。
    ///
    /// 置いた側には写させない — 塗り直すのは、まだ何も書かれていない面だけで、置いた側が読んだはずの
    /// 中身 (透明な黒) に揃える書き込みだからである。
    ///
    /// [#2199]: https://github.com/mokume-metal/mokume/issues/2199
    private func clearAgain() {
        let pass = MTL4RenderPassDescriptor()
        let attachment = pass.colorAttachments[0]!
        attachment.texture = texture
        attachment.loadAction = .clear
        attachment.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        attachment.storeAction = .store
        do {
            let submission = try gpu.withCommands { commands throws(RenderFailure) in
                guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
                    throw .encoderUnavailable
                }
                encoder.endEncoding()
                return gpu.commit(commands, writing: [self])
            }
            clearSubmission = submission
            // 写しは塗られていない面を映しているかもしれないので、次の読みに映し直させる
            pixelMirror?.syncedThrough = 0
            gpu.awaitSettlement(of: submission, by: self)
            surfaceClearsRepeated += 1
        } catch {
            Diagnostics.warn(
                "Could not clear a surface again after the GPU dropped its first clear: \(error.headline)")
        }
    }
}

/// 作り直せる面 1 組を、フレームをまたいで持ち続けるかの控え (``RenderTarget/settleReusedSurfaces()``)。
nonisolated struct SurfaceReuse {
    /// 使わないフレームが何枚続いたら、もう使わないと見なすか。
    static let remembered = 8

    /// 前に ``endFrame()`` か ``takeUse()`` を通ってから、使ったか。
    var used = false
    /// 最後に使ったフレームから数えたフレームの数。使ったことがないか、忘れたら `nil`。
    private var framesSinceUse: Int?

    /// フレームを 1 つ終える。手放すなら真。
    mutating func endFrame() -> Bool {
        if used {
            used = false
            defer { framesSinceUse = 0 }
            return framesSinceUse == nil
        }
        guard let frames = framesSinceUse else { return true }
        framesSinceUse = frames < Self.remembered ? frames + 1 : nil
        return framesSinceUse == nil
    }

    /// 使った印を読んで下ろす。使ったことは、次のフレームの終わりの見込みに数える。
    mutating func takeUse() -> Bool {
        guard used else { return false }
        used = false
        framesSinceUse = 0
        return true
    }
}
