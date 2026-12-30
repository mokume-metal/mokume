// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import Synchronization
import simd

/// 図形を描くためのパイプラインと、資源の受け渡し口。
///
/// この世代の Metal では、シェーダへ資源を渡すのは**引数のテーブル**で、GPU 上の
/// 番地を指す。テーブルの用意とパイプラインの構築をここにまとめる。
///
/// 頂点を組み立てる側は組み込みのものしかない — 利用者が差し替えるのは塗りだけなので、
/// **利用者の断片から作るパイプラインも、頂点側は同じものを使う。**
///
/// ## 持ち主は ``RenderDevice`` で、面は分け合う ([#2785])
///
/// ここが抱えるのは**組み上がったら変わらないもの**だけ — ライブラリ・組み立て器・
/// パイプライン・奥行きの扱い (基本図形のパイプラインは使うときに 1 本ずつ組んで控える・
/// 組んだ 1 本は変わらない — [#3114])。組み込みの原文からできる値で、面にも利用者の断片にも
/// 依らない。なので ``RenderDevice/shapePipeline(pixelFormat:)`` が GPU ごと・出力形式ごとに
/// 1 つ組み、面は何枚作っても同じものを使う。面を作るたびに組み直すと、描き場所を動的に
/// 作る場面が、寸法にも内容にも依らない費用を払い続ける。
///
/// **面ごとに変わるもの (引数のテーブル) はここに置かない。** 束ねる番地は描くたびに書き換わる
/// ので、分け合うと面どうしで束ねが漏れる。面が自分の分を作る (``makeArgumentTable(gpu:)``)。
///
/// [#2785]: https://github.com/mokume-metal/mokume/issues/2785
/// [#3114]: https://github.com/mokume-metal/mokume/issues/3114
final class ShapePipeline {
    /// 同じ絵を描く、**混ぜ方ごとに分かれたパイプラインの組**。
    ///
    /// 断片が `[[color(0)]]` を宣言すると、同じ画素へ来る断片は順に並べる必要が
    /// あり、重なりの多い絵ではそれ自体が費用になる。既定の重ね方 (`.blend`) は
    /// 乗算済みの source-over なので**固定機能のブレンドと式が一致し**、下地を読まない断片で描く
    /// ([#758](https://github.com/mokume-metal/mokume/issues/758))。置き換え (`.replace`) は
    /// 形が掛かる面積だけを置き換え、**縁の画素では被覆の残りに下地を残す** (`c·S + (1 − c)·D`・
    /// [#3111](https://github.com/mokume-metal/mokume/issues/3111))。ブレンドは切る。基本図形の
    /// 断片は下地を読んで残りを足し、三角形の経路は縁が被覆 1 なので下地を読まない — 被覆が 1 未満に
    /// なりうる列 (細い線の帯・置き換えで置いた字) だけが、下地を読む列 (`composite`) の断片で描く。
    ///
    /// 残りの混ぜ方は固定機能では表せないので、今までどおり断片が下地を読んで混ぜる。
    ///
    /// ## どの混ぜ方がどちらの経路へ行くか
    ///
    /// **この表が一覧の実体である**
    /// ([ADR-0001](https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0001-founding-principles.md)
    /// 原則 9)。`BlendMode` の doc と `Shaders/Common.metal` の `mokume_composite` は
    /// ここを指すだけで、写しを持たない
    /// ([#887](https://github.com/mokume-metal/mokume/issues/887))。
    ///
    /// | 混ぜ方 | 列 | 描く断片 | 下地 | 混ぜる主体 |
    /// | --- | --- | --- | --- | --- |
    /// | `.blend` (0) | `blend` | `mokume_fragmentDirect` / `mokume_formFragmentBlend` | 読まない | 固定機能のブレンド |
    /// | `.replace` (9) | `replace` (被覆が 1 未満になりうる列は `composite`) | `mokume_fragmentReplace` (被覆 1) / `mokume_formFragmentReplace` / `mokume_fragmentMain` (細い線の帯・置き換えで置いた字) | 基本図形と `composite` の列は読む (被覆の残りに下地を残す)・三角形の経路 (被覆 1) は読まない | 断片 (形が掛かる面積を置き換え、残りに下地を残す) |
    /// | `.add` … `.screen` (1–8) | `composite` | `mokume_fragmentMain` / `mokume_formFragment` | 読む | `mokume_composite` |
    ///
    /// 番号は `BlendMode.rawIndex` (正本は `Shaders/Kinds.metal`)。**`mokume_composite`
    /// へ 0 と 9 が届く経路は無い** — 選び分けは `state(for:)` の 1 箇所で起き、
    /// 前 2 者が使う断片は `mode` を引数に取らない。
    struct BlendStates {
        /// 断片が下地を読んで混ぜる列 (`.blend` と `.replace` 以外)。
        let composite: any MTLRenderPipelineState
        /// 重ねる列。断片は下地を読まず、固定機能のブレンドが混ぜる。
        let blend: any MTLRenderPipelineState
        /// 置き換える列。ブレンドは切る。基本図形の断片は、形が掛かる面積を置き換え、掛からない面積 (縁の画素の
        /// 被覆の残り) には下地を残す。三角形の経路の断片は縁が被覆 1 なので、下地を読まずにそのまま置く。
        let replace: any MTLRenderPipelineState

        /// 3 つとも。差し替えた後も、投入済みのフレームが終わるまで抱えるのに使う
        /// (``RenderDevice/holdUntilSubmittedWorkFinishes(_:)``)。
        var all: [AnyObject] { [composite, blend, replace] }

        /// ``StatesJob`` が組んだ 3 本 (`composite`・`blend`・`replace` の順) から。
        init(_ built: BuiltStates) {
            precondition(built.states.count == 3, "a blend set is built from exactly three states")
            composite = built.states[0]
            blend = built.states[1]
            replace = built.states[2]
        }

        /// その列を描くパイプライン。**置き換える列のうち、被覆が 1 未満になりうる列 (細い線を広げた頂点を
        /// 持つ列・置き換えで字を置いた列) だけは下地を読む列** (`composite`) で描く (#1637・#3111)。
        /// 覆う割合だけを置き換え、残りの下地を残す (`mokume_fragmentMain` の置き換えの分岐)。
        func drawing(_ batch: Canvas.Batch) -> any MTLRenderPipelineState {
            state(in: Column(drawing: batch))
        }

        /// その混ぜ方で描くパイプライン。
        func state(for mode: BlendMode) -> any MTLRenderPipelineState {
            state(in: Column(mode))
        }

        /// その列のパイプライン。
        private func state(in column: Column) -> any MTLRenderPipelineState {
            switch column {
            case .blend: blend
            case .replace: replace
            case .composite: composite
            }
        }

        /// 3 本のうちの 1 本を指す列。**混ぜ方からどの本へ行くかを決めるのはここ 1 か所**で、
        /// 3 本を一度に組む経路 (``init(_:)``) も、基本図形を 1 本ずつ組む経路
        /// (``ShapePipeline/formState(for:mode:sampleCount:)``・#3114) も、この並びを使う。
        enum Column: CaseIterable, Sendable {
            case composite, blend, replace

            init(_ mode: BlendMode) {
                switch mode {
                case .blend: self = .blend
                case .replace: self = .replace
                default: self = .composite
                }
            }

            /// **その列を描く列。** 置き換える列のうち、被覆が 1 未満になりうる列 (細い線を広げた頂点を持つ列・
            /// 置き換えで字を置いた列) だけは下地を読む列 (`composite`) で描く (#1637・#3111・
            /// ``BlendStates/drawing(_:)``)。**列を選ぶのはここ 1 か所**で、
            /// 3 本一組で描く経路も、特化した 1 本を選ぶ経路 (``ShapePipeline/SolidVariantKey``・#1795) も
            /// この列を通る — 例外を写し持つと、片方だけが直されて絵が割れる。
            init(drawing batch: Canvas.Batch) {
                self = batch.run.mode == .replace && batch.thinCoverage ? .composite : .init(batch.run.mode)
            }

            /// ``ShapePipeline/blendPlans(pixelFormat:label:vertexFunctionName:fragmentFunctionName:blendFragmentFunctionName:replaceFragmentFunctionName:formFlags:unlit:)``
            /// が返す 3 本の中での位置。
            var planIndex: Int {
                switch self {
                case .composite: 0
                case .blend: 1
                case .replace: 2
                }
            }
        }
    }

    /// 頂点の並びを渡す口の番号 (シェーダ側の `buffer(0)`)。
    static let vertexBufferIndex = 0
    /// 描画先の座標へ落とす行列を渡す口の番号 (シェーダ側の `buffer(1)`)。
    static let projectionBufferIndex = 1
    /// 混ぜ方の番号を渡す口の番号 (シェーダ側の `buffer(2)`)。
    static let blendModeBufferIndex = 2
    /// 列が字の焼き場を読むかを渡す口の番号 (シェーダ側の `buffer(3)`)。置き換える列の
    /// 断片 (``flatReplaceFragmentFunctionName``) だけが読む。
    ///
    /// 面の中身の種類を渡していた口 (`textureKindBufferIndex`) が、色を持つ字形を色のまま
    /// 描く変更で空いた番号を使っている
    /// ([#468](https://github.com/mokume-metal/mokume/pull/468))。
    static let glyphPageBufferIndex = 3
    /// フレームを通して変わらない値を渡す口の番号 (シェーダ側の `buffer(4)`)。
    static let uniformsBufferIndex = 4
    /// 利用者が渡した値の口の番号 (シェーダ側の `buffer(5)`)。
    static let valuesBufferIndex = 5
    /// この列に効く光の区間を渡す口の番号 (シェーダ側の `buffer(6)`)。
    static let lightingBufferIndex = 6
    /// 置いた光を渡す口の番号 (シェーダ側の `buffer(7)`)。
    static let lightsBufferIndex = 7
    /// この列の材質を渡す口の番号 (シェーダ側の `buffer(8)`)。
    static let materialBufferIndex = 8
    /// この列に効く周囲を渡す口の番号 (シェーダ側の `buffer(9)`)。
    static let surroundingsBufferIndex = 9
    /// 立体の置き場所を渡す口の番号 (シェーダ側の `buffer(10)`)。
    static let instanceBufferIndex = 10
    /// 塗りが読む数の並びを渡す口の番号 (シェーダ側の `buffer(11)`)。
    static let numbersBufferIndex = 11
    /// 平面の頂点ごとの被覆を渡す口の番号 (シェーダ側の `buffer(12)`・#1637)。
    static let coverageBufferIndex = 12
    /// 細い塗りの雛形の、記述の置き場を渡す口の番号 (シェーダ側の `buffer(13)`・#2208)。
    static let thinFillBufferIndex = 13
    /// 細い塗りの雛形の、置き場所ごとの記述の先頭と数を渡す口の番号 (シェーダ側の `buffer(14)`・#2208)。
    static let thinFillSpanBufferIndex = 14
    /// 利用者が名前で宣言した数の並びを渡す口の、最初の番号 (シェーダ側の `buffer(15)` から・#3576)。
    static let namedNumbersBufferIndex = 15
    /// 1 つの断片へ名前で渡せる数の並びの本数。**上限の正典はここ 1 か所**で、原稿を組み立てる側
    /// (`ShaderSource`)・入口 (`Common.metal`)・断る側 (`Canvas.loadShader`) がこれを見る (面の
    /// ``surfaceCapacity`` と同じ形・#3576)。
    ///
    /// 口は使う本数によらず全部が束ねられ、**空きの口には 1 個の 0 を束ねる**。断片が読めるのは宣言した
    /// 名前 (`numbers.<名前>`) だけなので、空きの口が読まれることは無い。束ねるのは面の口と同じ作りに
    /// 揃えるためである。macOS 27 の手元では、空きの口を束ねなくても `MTL_DEBUG_LAYER=1`・
    /// `MTL_SHADER_VALIDATION=1` のどちらの検証層も名指さなかった (#3576 の反証)。
    static let namedNumbersCapacity = 4
    /// 読む面を渡す口の番号 (シェーダ側の `texture(0)`)。
    static let textureIndex = 0
    /// 焼き付けた影を渡す口の番号 (シェーダ側の `texture(1)`)。
    static let shadowTextureIndex = 1
    /// 利用者が宣言した面を渡す口の、最初の番号 (シェーダ側の `texture(2)` から)。
    static let surfaceTextureIndex = 2
    /// 1 つの断片へ渡せる面の枚数。**上限の正典はここ 1 か所**で、原稿を組み立てる側
    /// (`ShaderSource`)・入口 (`Common.metal`)・断る側 (`Canvas.loadShader`) が
    /// これを見る ([#407](https://github.com/mokume-metal/mokume/issues/407))。
    ///
    /// 口は使う枚数によらず全部が束ねられる。**空きの口にも何かを束ねる**ので、
    /// 宣言より多く読もうとした断片も、絵が乱れるだけで異常終了はしない。
    static let surfaceCapacity = 4

    /// 引数のテーブルに束ねられる置き場の数。上の口の番号はすべてこれより小さい
    /// (`ShaderInterfaceTests` が、入口の関数が宣言する番号と突き合わせる)。
    static let bufferBindCount = namedNumbersBufferIndex + namedNumbersCapacity
    /// 引数のテーブルに束ねられる面の数。利用者の面の口が最後に並ぶ。
    static let textureBindCount = surfaceTextureIndex + surfaceCapacity

    /// 組み込みの塗りで描くパイプライン。**混ぜ方ごとに 3 本ある** (``BlendStates``)。
    let states: BlendStates

    /// 立体を組み込みの塗りで描くパイプライン。頂点の落とし方だけが違う。
    let solidStates: BlendStates
    /// 正の寸法の球・箱・平面・円柱の塗りを、単位の形の頂点と置き場所の軸ごとの寸法で描く
    /// パイプライン ([#1862]・[#2386])。頂点関数だけが別のライブラリ (`UnitShape.metal`) にあり、
    /// 断片は ``solidStates`` と同じ。
    ///
    /// [#1862]: https://github.com/mokume-metal/mokume/issues/1862
    /// [#2386]: https://github.com/mokume-metal/mokume/issues/2386
    let unitShapeStates: BlendStates
    /// 単位の形の列を影へ焼くパイプライン (``shadowState`` の単位の形の版)。
    let unitShapeShadowState: any MTLRenderPipelineState
    let solidStrokeStates: BlendStates
    let solidStrokeShadowState: any MTLRenderPipelineState

    /// 三角形の経路を含む描き切りの標本の数 (ADR-0039 決定 3)。**4 は Metal のどの機種でも使える**
    /// (`supportsTextureSampleCount(_:)` の説明の表)。8 は一部の機種だけが持つ。
    ///
    /// 縁を滑らかにしないスケッチ (``SketchSettings/smooth``) は 1 標本で描く (``sampleCount``)。
    static let multisampleCount = 4

    /// 三角形の経路 (平面・立体・単位の形・立体の線・断片・型板) のパイプラインを組んだ標本の数。``multisampleCount`` か 1。
    /// 数式の図形の組だけは、描き切りごとに数を選ぶ (``FormKey/sampleCount``)。
    let sampleCount: Int

    /// 光から見た奥行きを焼き付けるパイプライン。**頂点だけで、断片を持たない。**
    ///
    /// 焼くのは奥行きの面 1 枚で、それは前後判定が書く。色の面が無いので断片には
    /// 書く先が無く、置かない ([#757](https://github.com/mokume-metal/mokume/issues/757))。
    let shadowState: any MTLRenderPipelineState

    /// 平面の基本図形を距離関数で描くパイプライン ([#752])。
    ///
    /// 頂点も断片も専用で、利用者の断片は差し替えられない — 断片が読む面・頂点の
    /// 属性を契約に持つ利用者の断片は、三角形の経路 (``states``) に居続ける。
    ///
    /// **塗り / 輪郭の有無でも分かれる。** 断片は無い側の綴りを持たないほうが速く
    /// (面を覆う矩形 200 枚で 1.4 ms)、有無は列ごとに決まっているので function constant
    /// で特化できる ([#771])。鍵は旗 (``FormInstance/fillsFlag`` | `strokesFlag`) —
    /// 塗りも輪郭も無い図形は置かれないので 0 は使わない。
    ///
    /// **1 画素より細い塗り・輪郭の帯の細い穴を含むかでも分かれる** (``FormInstance/thinFillsFlag``・
    /// [#1477]・[#2186])。3 つの組 (旗 1・2・3) のそれぞれに、細い形の分岐を残した組 (旗 5・6・7) がある。
    ///
    /// [#752]: https://github.com/mokume-metal/mokume/issues/752
    /// [#771]: https://github.com/mokume-metal/mokume/issues/771
    /// [#1477]: https://github.com/mokume-metal/mokume/issues/1477
    /// [#2186]: https://github.com/mokume-metal/mokume/issues/2186
    ///
    /// ## 組むのは使うときで、1 本ずつ ([#3114])
    ///
    /// 組は 12 組 × 3 本 = 36 本あり、全部を ``Canvas`` を作るときに組むと、Metal のコンパイルの
    /// キャッシュが無いとき (版を上げた直後・初めて開く `.app`) に起動が 1.5 秒延びた (#2991)。
    /// 旗の組は絵の中身で決まり、混ぜ方も絵ごとなので、1 つの絵が使う組は数本しかない。
    /// **最初にその旗・その混ぜ方で描くフレームの頭 (``Canvas`` の溜めた列の用意) で組み、
    /// 控えて使い回す。** 起動で組むのは ``defaultFormKey`` の 1 本だけ。
    ///
    /// [#3114]: https://github.com/mokume-metal/mokume/issues/3114
    private let formPipelines: Mutex<[FormKey: any MTLRenderPipelineState]>

    /// 立体の塗りを、列の中身に合わせて特化したパイプライン ([#1795]・[#2366])。
    ///
    /// 立体の塗りの既定の組 (``solidStates``・``unitShapeStates``) は、光・周囲・背景のどれも通り、
    /// 混ぜ方ごとに固定機能のブレンドを付けた形で組む。列の中身が分かれば、その組より軽い組で描ける:
    ///
    /// - **光も周囲も置かない列** (``SolidVariantKey/unlit``・#1795): 光の分岐を function constant で
    ///   外す。分岐は必ず偽なので画素は変わらず、塗りが律速の場面で断片の費用だけが減る
    /// - **不透明と CPU で分かる列** (``SolidVariantKey/opaque``・#2366): ブレンドを外す。Apple GPU
    ///   (TBDR) の隠面除去は、遮る側になれるのがブレンドなし・捨てなしの断片だけなので、奥から手前へ
    ///   重ねても隠れた層の断片を走らせずに済む。α がちょうど 1 の source-over と書き込みは一致する
    ///
    /// **組むのは使うときに 1 本ずつ** (基本図形と同じ・[#3114]) で、起動では 1 本も組まない。
    /// 特化できる列の無い絵は、1 本も組まない。
    ///
    /// **組めなかった鍵は控えて、組み直さない。** 描く側は、組めなかった鍵の列を既定の組 (起動で
    /// 組み済み・画素は同じ) で描く。
    ///
    /// [#1795]: https://github.com/mokume-metal/mokume/issues/1795
    /// [#2366]: https://github.com/mokume-metal/mokume/issues/2366
    /// [#3114]: https://github.com/mokume-metal/mokume/issues/3114
    ///
    /// **平面の塗りも、同じ仕組みで特化する** (``FlatVariantKey``・#4405)。控えも組む所も 1 つで、鍵だけが違う。
    private let variantPipelines: Mutex<VariantPipelines>

    /// ``variantPipelines`` の中身。
    struct VariantPipelines {
        var built: [VariantKey: any MTLRenderPipelineState] = [:]
        /// 組めなかった鍵と、その失敗。毎フレーム組み直さない。失敗まで持つのは、控えがデバイスで共有なので、
        /// 組もうとしなかった 2 つ目以降のキャンバスにも「組めていない」と言わせるため。
        var failed: [VariantKey: RenderFailure] = [:]
        /// 検査が組む失敗を差し込む口 (``failBuildingVariantsForTesting(_:)``)。製品では常に `nil`。
        var failureForTesting: RenderFailure?
    }

    /// 特化した塗りのパイプライン 1 本の鍵。
    enum VariantKey: Hashable, Sendable {
        case solid(SolidVariantKey)
        case flat(FlatVariantKey)
    }

    /// 特化した平面の塗りのパイプライン 1 本の鍵 (#4405)。
    ///
    /// 平面の既定の組 (``states``) の断片は、絵・字・頂点ごとの色のどれでも描けるように、読む位置を決めて面を読み、
    /// 色を補間する。列がそのどれかを持たないと分かれば、値の変わらない処理を外した組で描ける。
    struct FlatVariantKey: Hashable, Sendable {
        /// 読む面が白しか返さないか (`kShapeReadsWhiteValue`)。
        let readsWhite: Bool
        /// どの三角形も 3 頂点が同じ色か (`kShapeUniformColorValue`)。
        let uniformColor: Bool
        /// **その列を描く列** (``BlendStates/Column/init(drawing:)``)。
        let column: BlendStates.Column
    }

    /// 特化した立体の塗りのパイプライン 1 本の鍵。
    struct SolidVariantKey: Hashable, Sendable {
        /// 単位の形の頂点関数 (``unitShapeVertexFunctionName``) で組むか。偽なら ``solidVertexFunctionName``。
        let isUnitShape: Bool
        /// 光の分岐を外すか (#1795)。
        let unlit: Bool
        /// ブレンドを外すか (#2366)。**重ねる列 (`.blend`) だけが不透明でありうる** ので、真の鍵の
        /// 列は `blend` に決まる。
        let opaque: Bool
        /// **その列を描く列** (``BlendStates/Column/init(drawing:)``)。
        let column: BlendStates.Column
    }

    /// 積む列が使う、特化したパイプラインを、積む前に組み済みにして返す。
    ///
    /// **投げない。** 組めなかった鍵は返す辞書に載せず (``VariantPreparation/failure`` に最初の失敗を持たせる)、
    /// 描く側が既定の組へ戻る — 特化は速さだけを変えるので、組めないことでフレームを落とさない。
    /// **組むときは錠を持たない** (コンパイルの間、ほかの読み手を止めない)。
    func prepareVariants(_ keys: [VariantKey]) -> VariantPreparation {
        var preparation = VariantPreparation()
        for key in keys where preparation.states[key] == nil {
            let lookup = variantPipelines.withLock { pipelines -> VariantLookup in
                if let state = pipelines.built[key] { return .built(state) }
                if let failure = pipelines.failed[key] { return .failed(failure) }
                return .missing(pipelines.failureForTesting)
            }
            switch lookup {
            case .built(let state):
                preparation.states[key] = state
            case .failed(let failure):
                // 組み直さない。ただし、このキャンバスにも 1 度言えるよう、控えた失敗を返す
                preparation.failure = preparation.failure ?? failure
                continue
            case .missing(let injected):
                do throws(RenderFailure) {
                    if let injected { throw injected }
                    let state = try Self.makeVariantState(
                        compiler: compiler, vertexLibrary: vertexLibrary,
                        unitShapeLibrary: unitShapeLibrary, pixelFormat: pixelFormat,
                        sampleCount: sampleCount, key: key)
                    // 同時に組んだ側があれば、先に控えた 1 本を使う
                    preparation.states[key] = variantPipelines.withLock { pipelines in
                        if let existing = pipelines.built[key] { return existing }
                        pipelines.built[key] = state
                        return state
                    }
                } catch {
                    variantPipelines.withLock { $0.failed[key] = error }
                    preparation.failure = preparation.failure ?? error
                }
            }
        }
        return preparation
    }

    /// ``prepareVariants(_:)`` が控えを引いた結果。
    private enum VariantLookup {
        case built(any MTLRenderPipelineState)
        case failed(RenderFailure)
        case missing(RenderFailure?)
    }

    /// ``prepareVariants(_:)`` の答え。
    struct VariantPreparation {
        /// 組み済みの鍵と、その 1 本。
        var states: [VariantKey: any MTLRenderPipelineState] = [:]
        /// 組めなかった鍵の最初の失敗。
        var failure: RenderFailure?
    }

    /// 組み済みの特化した立体のパイプラインの本数 (検査用)。
    var builtSolidVariantCount: Int {
        variantPipelines.withLock { pipelines in
            pipelines.built.keys.count { if case .solid = $0 { true } else { false } }
        }
    }

    /// 組み済みの特化した平面のパイプラインの本数 (検査用)。
    var builtFlatVariantCount: Int {
        variantPipelines.withLock { pipelines in
            pipelines.built.keys.count { if case .flat = $0 { true } else { false } }
        }
    }

    /// 特化したパイプラインを組むとき、この失敗を投げさせる (検査用・`nil` で戻す)。
    /// 組めなかったときに既定の組で描き続けることを、検査から作る穴 (`failureForTesting` と同じ形)。
    /// 公開はしない。
    func failBuildingVariantsForTesting(_ failure: RenderFailure?) {
        variantPipelines.withLock { $0.failureForTesting = failure }
    }

    /// 基本図形のパイプライン 1 本の鍵 — 旗の組と、混ぜ方の列。
    struct FormKey: Hashable, Sendable {
        let flags: UInt32
        let column: BlendStates.Column
        /// 描くパスの標本の数。数式の図形だけの描き切りは 1、三角形の経路と混ざる描き切りは ``ShapePipeline/sampleCount``。
        var sampleCount = 1
    }

    /// **起動で組む 1 本。** 既定の描き方 (塗りも輪郭もあり・重ねる) で `circle` を描く列 —
    /// 楕円は縁が軸に斜めになりうる形なので、旗に斜めの縁が立つ。ほかは使うときに組む。
    static let defaultFormKey = FormKey(
        flags: FormInstance.fillsFlag | FormInstance.strokesFlag | FormInstance.obliqueEdgesFlag,
        column: .blend)

    /// 組むパイプラインの旗の組。細い形の分岐の旗は、塗りだけの組には細い塗りで、輪郭だけの組には
    /// 帯の細い穴で立つ (``FormInstance/mayHaveThinFill(unitsPerDrawnPixel:)`` は塗りの無い形に、
    /// ``FormInstance/mayHaveThinHole(unitsPerDrawnPixel:)`` は輪郭の無い形に「含まない」と答える)。
    ///
    /// **縁が画素の軸に斜めになりうる形を含むか** (``FormInstance/obliqueEdgesFlag``・#2991) でも分かれ、
    /// 上の 6 つのそれぞれに、斜めの縁の分岐を残した組がある (12 組)。
    static let formFlagCombinations: [UInt32] = {
        let base: [UInt32] = [
            FormInstance.fillsFlag, FormInstance.strokesFlag,
            FormInstance.fillsFlag | FormInstance.strokesFlag,
            FormInstance.fillsFlag | FormInstance.thinFillsFlag,
            FormInstance.strokesFlag | FormInstance.thinFillsFlag,
            FormInstance.fillsFlag | FormInstance.strokesFlag | FormInstance.thinFillsFlag,
        ]
        return base + base.map { $0 | FormInstance.obliqueEdgesFlag }
    }()

    /// その旗の組・その混ぜ方で描くパイプライン。**まだ組んでいなければここで組む** (#3114)。
    ///
    /// 組むのは数十 ms (キャッシュが無いとき) で、描くフレームの頭でそれを払う。
    /// ``Canvas`` は積む前に ``prepareForms(_:sampleCount:)`` で組み済みにするので、積む側は組み済みの
    /// 1 本を引くだけである (``builtFormState(for:mode:sampleCount:)``)。
    func formState(
        for flags: UInt32, mode: BlendMode, sampleCount: Int = 1
    ) throws(RenderFailure) -> any MTLRenderPipelineState {
        let key = FormKey(flags: flags, column: .init(mode), sampleCount: sampleCount)
        return try formPipelines.withLock { (built) throws(RenderFailure) in
            if let state = built[key] { return state }
            let state = try Self.makeFormState(
                compiler: compiler, vertexLibrary: vertexLibrary, pixelFormat: pixelFormat, key: key)
            built[key] = state
            return state
        }
    }

    /// 組み済みの 1 本。組んでいなければ ``prepareForms(_:sampleCount:)`` を呼び忘れている。
    func builtFormState(
        for flags: UInt32, mode: BlendMode, sampleCount: Int = 1
    ) -> any MTLRenderPipelineState {
        let key = FormKey(flags: flags, column: .init(mode), sampleCount: sampleCount)
        guard let state = formPipelines.withLock({ $0[key] }) else {
            preconditionFailure(
                "the form pipeline for flags \(flags) (\(key.column), \(sampleCount) samples) was not prepared before encoding")
        }
        return state
    }

    /// 積む列が使う基本図形のパイプラインを、積む前に組み済みにする。
    func prepareForms(
        _ uses: some Sequence<(flags: UInt32, mode: BlendMode)>, sampleCount: Int = 1
    ) throws(RenderFailure) {
        for use in uses { _ = try formState(for: use.flags, mode: use.mode, sampleCount: sampleCount) }
    }

    /// いまの組み済みの本数 (検査用)。
    var builtFormStateCount: Int { formPipelines.withLock { $0.count } }

    /// 平面の奥行きの扱い — **常に通し、書かない**。
    ///
    /// 平面は奥行きを持たない挿入レイヤーなので ([ADR-0021] 決定 2)、書かないことで
    /// 後から来た立体の前後関係を汚さない。
    ///
    /// [ADR-0021]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0021-solid-space-and-frame-assembly.md
    let flatDepthState: (any MTLDepthStencilState)?

    /// 立体の奥行きの扱い — **手前だけを通し、書く**。
    let solidDepthState: (any MTLDepthStencilState)?

    /// 順に依らない混ぜ方で積む粒の列の奥行きの扱い — **手前だけを通し、書かない** ([#3107])。
    ///
    /// 粒の板は透明な角を持つ柔らかい粒でありうるが、奥行きの書き込みは断片が捨てない限り角にも及ぶ。
    /// 書くと、手前の粒の透明な角が後に描く奥の粒を奥行きで切り、加算の重なりに四角い欠けが出る。
    /// GPU が枠の順に並べて描く粒は、作品側が奥から並べられない ([ADR-0021] 決定 2)。読むのは保つので、
    /// 粒より前に描いた立体の奥にある粒は隠れる。対象は ``Canvas/Batch/readsDepthOnly``。
    ///
    /// [#3107]: https://github.com/mokume-metal/mokume/issues/3107
    /// [ADR-0021]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0021-solid-space-and-frame-assembly.md
    let solidReadOnlyDepthState: (any MTLDepthStencilState)?

    /// 面を置き換える列の奥行きの扱い — **常に通し、書く** (`Canvas.Batch.replacesSurface`・[#1685])。
    ///
    /// 置き換えは、先に描いた立体の奥行きに左右されない。比べると、途中の描き切りで載った
    /// 立体の画素で板が落ちる ([#1657])。
    ///
    /// [#1657]: https://github.com/mokume-metal/mokume/issues/1657
    /// [#1685]: https://github.com/mokume-metal/mokume/issues/1685
    let replaceDepthState: (any MTLDepthStencilState)?

    /// 1 つの図形の線を 1 回だけ混ぜる区間の**印**の扱い ([ADR-0046]・``Canvas/Batch/strokeStencilSections``)。
    ///
    /// 奥行きは立体と同じ (手前だけを通し、書く)。型板は参照値 (いまは 0) と等しい画素だけを通し
    /// (読む 0xFF)、通った画素の線のビット (0x80) を立てる。**同じ区間の 2 つ目以降の片は、印の立った
    /// 画素で落ちる** — 折れ目・端・稜の集まる点も、奥行きの違う稜が画面で交わる所も 1 回だけ混ざる。
    /// 型板で落ちた片は奥行きも書かない。
    ///
    /// 印を「参照値と等しい」にしてあるのは、切り抜き ([#2431]) が参照値を自分の段数に変えるだけで、
    /// 線も切り抜きの中だけに塗られるようにするためである。下の 7 ビットは切り抜きのために空けておく。
    ///
    /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
    /// [#2431]: https://github.com/mokume-metal/mokume/issues/2431
    let strokeMarkDepthState: (any MTLDepthStencilState)?

    /// 印を付けた区間の**消し描き**の扱い — 同じ区間をもう 1 度描き、線のビットを 0 へ戻す ([ADR-0046])。
    ///
    /// 色は書かない (``strokeEraseState(vertexFunctionName:)``)。**奥行きは書く** — 印では、奥の稜を先に積んだ交点で手前の稜が
    /// 型板で落ちて奥行きを書かないので、交点に奥の稜の奥行きが残る。消し描きが手前の稜の奥行きを書き直さ
    /// ないと、後に置いた形がそこだけ手前の稜を突き抜ける ([#2183])。奥行きで落ちた画素も型板は戻す
    /// (`depthFailureOperation`)。
    ///
    /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
    /// [#2183]: https://github.com/mokume-metal/mokume/issues/2183
    let strokeEraseDepthState: (any MTLDepthStencilState)?

    /// 平面の線の区間の**印**の扱い ([ADR-0046]・[#3579])。型板は ``strokeMarkDepthState`` と同じで、
    /// 奥行きは平面と同じく比べずに通し、書かない (``flatDepthState``)。
    ///
    /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
    /// [#3579]: https://github.com/mokume-metal/mokume/issues/3579
    let flatStrokeMarkDepthState: (any MTLDepthStencilState)?

    /// 平面の線の区間の**消し描き**の扱い ([ADR-0046])。型板は ``strokeEraseDepthState`` と同じで、
    /// 奥行きは比べずに通し、書かない。
    ///
    /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
    let flatStrokeEraseDepthState: (any MTLDepthStencilState)?

    /// 形の切り抜きの中だけを通す奥行きの扱い ([#2431])。奥行きは対になる状態 (``flatDepthState``・
    /// ``solidDepthState``・``solidReadOnlyDepthState``・``replaceDepthState``) と同じで、型板の下位 7 ビットが
    /// 参照値 (列の段数) と等しい画素だけを通し、型板は書かない。
    ///
    /// [#2431]: https://github.com/mokume-metal/mokume/issues/2431
    let clippedFlatDepthState: (any MTLDepthStencilState)?
    let clippedSolidDepthState: (any MTLDepthStencilState)?
    let clippedSolidReadOnlyDepthState: (any MTLDepthStencilState)?
    let clippedReplaceDepthState: (any MTLDepthStencilState)?

    /// 形の切り抜きの段を**足す**扱い ([#2431])。下位 7 ビットが参照値 (1 つ外の段数) と等しい画素だけを 1 増やす。
    /// 1 つの段の中で三角形が重なっても、2 枚目は増えた画素で落ちるので**段の中は和**になり、外の段の外の画素は
    /// 通らないので**外の段とは交わり**になる。奥行きは比べずに通し、書かない。色は書かない
    /// (``clipLayerState()``)。上の 1 ビット (線の印) は読みも書きもしない。
    ///
    /// [#2431]: https://github.com/mokume-metal/mokume/issues/2431
    let clipLayerAddDepthState: (any MTLDepthStencilState)?
    /// 形の切り抜きの段を**外す**扱い ([#2431])。下位 7 ビットが参照値 (外す段の段数) と等しい画素だけを 1 減らす。
    /// 足したときと同じ三角形で描くので、足した画素だけが正確に 1 つ外の段へ戻る。
    ///
    /// [#2431]: https://github.com/mokume-metal/mokume/issues/2431
    let clipLayerRemoveDepthState: (any MTLDepthStencilState)?

    /// 切り抜きのある列の線の印の**消し描き** ([#2431])。``strokeEraseDepthState``・``flatStrokeEraseDepthState``
    /// と同じく線のビットを 0 へ戻すが、**切り抜きの中 (下位 7 ビットが列の段数) だけ**を描く。立体の消し描きは
    /// 奥行きを書くので、ウィンドウの外まで描くと、見えない線の奥行きが残って後に置く立体を隠す。ウィンドウの外では印も
    /// 付いていない (印は段数と等しい画素だけを通す) ので、戻すものも無い。
    ///
    /// [#2431]: https://github.com/mokume-metal/mokume/issues/2431
    let clippedStrokeEraseDepthState: (any MTLDepthStencilState)?
    let clippedFlatStrokeEraseDepthState: (any MTLDepthStencilState)?

    /// 線のビット。下の 7 ビットは切り抜きの段数に使う ([#2431])。
    static let strokeStencilBit: UInt32 = 0x80
    /// 形の切り抜きの段数のビット ([#2431])。
    static let clipStencilBits: UInt32 = 0x7F

    /// 形の切り抜きの層を型板へ描く組 ([#2431])。**層を描くフレームの頭で初めて組み、控えて使い回す。**
    private let clipLayerPipeline = Mutex<(any MTLRenderPipelineState)?>(nil)

    /// 消し描きのパイプライン (頂点関数の名前ごと)。**区間を描くフレームの頭で初めて組み、控えて使い回す**
    /// (``strokeEraseState(vertexFunctionName:)``・起動の時間を戻さない・#3114)。
    private let strokeErasePipelines = Mutex<[String: any MTLRenderPipelineState]>([:])

    private let vertexLibrary: any MTLLibrary
    /// 単位の形の頂点関数だけを持つライブラリ。**Shapes とは別に組む** — 同じライブラリへ足すと、
    /// 既存の頂点関数の組み上がり方が変わりうる (`UnitShape.metal` の冒頭)。
    private let unitShapeLibrary: any MTLLibrary
    private let compiler: any MTL4Compiler
    private let pixelFormat: MTLPixelFormat

    init(
        gpu: RenderDevice, pixelFormat: MTLPixelFormat, sampleCount: Int = ShapePipeline.multisampleCount
    ) throws(RenderFailure) {
        self.pixelFormat = pixelFormat
        self.sampleCount = sampleCount
        let library = try gpu.shaders.makeShapeLibrary(
            named: "Shapes", body: gpu.shaders.bundledShaderSource(named: "Shapes"),
            bodyName: ShaderLibraries.bundledName("Shapes"))
        self.vertexLibrary = library
        let unitShapeLibrary = try gpu.shaders.makeShapeLibrary(
            named: "UnitShape", body: gpu.shaders.bundledShaderSource(named: "UnitShape"),
            bodyName: ShaderLibraries.bundledName("UnitShape"))
        self.unitShapeLibrary = unitShapeLibrary

        let compiler = try gpu.shaders.compiler()
        self.compiler = compiler

        self.states = try Self.makeBlendStates(
            compiler: compiler, vertexLibrary: library, fragmentLibrary: library,
            pixelFormat: pixelFormat, sampleCount: sampleCount, label: "mokume.shapes",
            vertexFunctionName: Self.flatVertexFunctionName)
        self.solidStates = try Self.makeBlendStates(
            compiler: compiler, vertexLibrary: library, fragmentLibrary: library,
            pixelFormat: pixelFormat, sampleCount: sampleCount, label: "mokume.solids",
            vertexFunctionName: Self.solidVertexFunctionName)
        self.unitShapeStates = try Self.makeBlendStates(
            compiler: compiler, vertexLibrary: unitShapeLibrary, fragmentLibrary: library,
            pixelFormat: pixelFormat, sampleCount: sampleCount, label: "mokume.unit-shapes",
            vertexFunctionName: Self.unitShapeVertexFunctionName)
        self.unitShapeShadowState = try Self.makeDepthOnlyState(
            compiler: compiler, vertexLibrary: unitShapeLibrary, label: "mokume.unit-shape-shadow",
            vertexFunctionName: Self.unitShapeVertexFunctionName)

        self.solidStrokeStates = try Self.makeBlendStates(
            compiler: compiler, vertexLibrary: library, fragmentLibrary: library,
            pixelFormat: pixelFormat, sampleCount: sampleCount, label: "mokume.solid-strokes",
            vertexFunctionName: Self.solidStrokeVertexFunctionName)
        self.solidStrokeShadowState = try Self.makeDepthOnlyState(
            compiler: compiler, vertexLibrary: library, label: "mokume.solid-stroke-shadow",
            vertexFunctionName: Self.solidStrokeVertexFunctionName)
        self.shadowState = try Self.makeDepthOnlyState(
            compiler: compiler, vertexLibrary: library, label: "mokume.shadow",
            vertexFunctionName: Self.solidVertexFunctionName)
        // 基本図形の組 (旗の組 12 × 混ぜ方 3 列) は使うときに 1 本ずつ組む (#3114)。
        // ここで組むのは既定の描き方の 1 本だけ
        let defaultKey = Self.defaultFormKey
        self.formPipelines = Mutex([
            defaultKey: try Self.makeFormState(
                compiler: compiler, vertexLibrary: library, pixelFormat: pixelFormat,
                key: defaultKey)
        ])

        // 特化した塗りも使うときに組む (#1795・#4405)。起動では 1 本も組まない
        self.variantPipelines = Mutex(VariantPipelines())

        let flat = MTLDepthStencilDescriptor()
        flat.label = "mokume.depth.flat"
        flat.depthCompareFunction = .always
        flat.isDepthWriteEnabled = false
        self.flatDepthState = gpu.device.makeDepthStencilState(descriptor: flat)

        let solid = MTLDepthStencilDescriptor()
        solid.label = "mokume.depth.solid"
        solid.depthCompareFunction = .lessEqual
        solid.isDepthWriteEnabled = true
        self.solidDepthState = gpu.device.makeDepthStencilState(descriptor: solid)

        let readOnly = MTLDepthStencilDescriptor()
        readOnly.label = "mokume.depth.solid-read-only"
        readOnly.depthCompareFunction = .lessEqual
        readOnly.isDepthWriteEnabled = false
        self.solidReadOnlyDepthState = gpu.device.makeDepthStencilState(descriptor: readOnly)

        let replacing = MTLDepthStencilDescriptor()
        replacing.label = "mokume.depth.replace"
        replacing.depthCompareFunction = .always
        replacing.isDepthWriteEnabled = true
        self.replaceDepthState = gpu.device.makeDepthStencilState(descriptor: replacing)

        func strokeStencil(
            compare: MTLCompareFunction, pass: MTLStencilOperation, depthFailure: MTLStencilOperation
        ) -> MTLStencilDescriptor {
            let stencil = MTLStencilDescriptor()
            stencil.stencilCompareFunction = compare
            stencil.stencilFailureOperation = .keep
            stencil.depthFailureOperation = depthFailure
            stencil.depthStencilPassOperation = pass
            stencil.readMask = 0xFF
            stencil.writeMask = Self.strokeStencilBit
            return stencil
        }
        // 印: 型板が参照値と等しい画素だけを通し、線のビットを立てる (いまのビットは 0 なので反転で立つ)
        let mark = MTLDepthStencilDescriptor()
        mark.label = "mokume.stencil.stroke-mark"
        mark.depthCompareFunction = .lessEqual
        mark.isDepthWriteEnabled = true
        let marking = strokeStencil(compare: .equal, pass: .invert, depthFailure: .keep)
        mark.frontFaceStencil = marking
        mark.backFaceStencil = marking
        self.strokeMarkDepthState = gpu.device.makeDepthStencilState(descriptor: mark)
        // 消し描き: 型板によらず通し、奥行きで落ちても線のビットを 0 へ戻す
        let erase = MTLDepthStencilDescriptor()
        erase.label = "mokume.stencil.stroke-erase"
        erase.depthCompareFunction = .lessEqual
        erase.isDepthWriteEnabled = true
        let erasing = strokeStencil(compare: .always, pass: .zero, depthFailure: .zero)
        erase.frontFaceStencil = erasing
        erase.backFaceStencil = erasing
        self.strokeEraseDepthState = gpu.device.makeDepthStencilState(descriptor: erase)
        // 平面の線の印と消し描き: 型板は同じで、奥行きは平面と同じく比べずに通し、書かない
        let flatMark = MTLDepthStencilDescriptor()
        flatMark.label = "mokume.stencil.flat-stroke-mark"
        flatMark.depthCompareFunction = .always
        flatMark.isDepthWriteEnabled = false
        flatMark.frontFaceStencil = marking
        flatMark.backFaceStencil = marking
        self.flatStrokeMarkDepthState = gpu.device.makeDepthStencilState(descriptor: flatMark)
        let flatErase = MTLDepthStencilDescriptor()
        flatErase.label = "mokume.stencil.flat-stroke-erase"
        flatErase.depthCompareFunction = .always
        flatErase.isDepthWriteEnabled = false
        flatErase.frontFaceStencil = erasing
        flatErase.backFaceStencil = erasing
        self.flatStrokeEraseDepthState = gpu.device.makeDepthStencilState(descriptor: flatErase)

        // 形の切り抜き (#2431)。型板の下位 7 ビットを段数として読み書きする
        func clipStencil(
            pass: MTLStencilOperation = .keep, depthFailure: MTLStencilOperation = .keep, writeMask: UInt32 = 0
        ) -> MTLStencilDescriptor {
            let stencil = MTLStencilDescriptor()
            stencil.stencilCompareFunction = .equal
            stencil.stencilFailureOperation = .keep
            stencil.depthFailureOperation = depthFailure
            stencil.depthStencilPassOperation = pass
            stencil.readMask = Self.clipStencilBits
            stencil.writeMask = writeMask
            return stencil
        }
        func state(
            _ label: String, depth: MTLCompareFunction, writesDepth: Bool, stencil: MTLStencilDescriptor
        ) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.label = label
            descriptor.depthCompareFunction = depth
            descriptor.isDepthWriteEnabled = writesDepth
            descriptor.frontFaceStencil = stencil
            descriptor.backFaceStencil = stencil
            return gpu.device.makeDepthStencilState(descriptor: descriptor)
        }
        let inside = clipStencil()
        self.clippedFlatDepthState = state(
            "mokume.stencil.clipped-flat", depth: .always, writesDepth: false, stencil: inside)
        self.clippedSolidDepthState = state(
            "mokume.stencil.clipped-solid", depth: .lessEqual, writesDepth: true, stencil: inside)
        self.clippedSolidReadOnlyDepthState = state(
            "mokume.stencil.clipped-solid-read-only", depth: .lessEqual, writesDepth: false, stencil: inside)
        self.clippedReplaceDepthState = state(
            "mokume.stencil.clipped-replace", depth: .always, writesDepth: true, stencil: inside)
        self.clipLayerAddDepthState = state(
            "mokume.stencil.clip-layer-add", depth: .always, writesDepth: false,
            stencil: clipStencil(pass: .incrementClamp, writeMask: Self.clipStencilBits))
        self.clipLayerRemoveDepthState = state(
            "mokume.stencil.clip-layer-remove", depth: .always, writesDepth: false,
            stencil: clipStencil(pass: .decrementClamp, writeMask: Self.clipStencilBits))
        let clippedErasing = clipStencil(pass: .zero, depthFailure: .zero, writeMask: Self.strokeStencilBit)
        self.clippedStrokeEraseDepthState = state(
            "mokume.stencil.clipped-stroke-erase", depth: .lessEqual, writesDepth: true, stencil: clippedErasing)
        self.clippedFlatStrokeEraseDepthState = state(
            "mokume.stencil.clipped-flat-stroke-erase", depth: .always, writesDepth: false,
            stencil: clippedErasing)
    }

    /// 形の切り抜きの層を型板へ描く組 ([#2431])。**まだ組んでいなければここで組む。**
    ///
    /// 頂点関数は平面の ``flatVertexFunctionName`` で、**断片を持たない** — 型板だけを書き、色は書かない
    /// (書くマスクを空に)。Shapes に断片を足さないので、既存の頂点関数の組み上がり方は動かない (#1796)。
    ///
    /// [#2431]: https://github.com/mokume-metal/mokume/issues/2431
    func clipLayerState() throws(RenderFailure) -> any MTLRenderPipelineState {
        try clipLayerPipeline.withLock { (built) throws(RenderFailure) in
            if let built { return built }
            let state = try StatePlan(
                label: "mokume.stencil.clip-layer", vertexFunctionName: Self.flatVertexFunctionName,
                fragmentFunctionName: nil, specialization: [], sourceOver: false, pixelFormat: pixelFormat,
                sampleCount: sampleCount
            ).makeNow(compiler: compiler, vertexLibrary: vertexLibrary, fragmentLibrary: vertexLibrary)
            built = state
            return state
        }
    }

    /// 線の印を消し描きするパイプライン ([ADR-0046])。**まだ組んでいなければここで組む。**
    ///
    /// **印と同じライブラリの同じ頂点関数**で組む — 立体の線は ``solidVertexFunctionName``、平面の線は
    /// ``flatVertexFunctionName`` (利用者の断片の列も、頂点関数は同じライブラリの同じ関数を使う)。消し描きは
    /// 印と同じ画素を覆う前提に立つ — 同じライブラリへ関数を足すだけで既存の頂点関数の組み上がり方が変わりうる
    /// (`UnitShape.metal` の冒頭・#1796 で影の奥行きが 1 ビット動いた) ので、別の頂点関数は使わない。
    /// 断片は捨てない直の断片で、色は書かない (書くマスクを空に)。
    ///
    /// 利用者の断片 (``Shader``) の列の消し描きは、ここではなく断片ごとに組む
    /// (``makeStrokeEraseState(fragmentLibrary:label:vertexFunctionName:)``・``Shader/strokeEraseState(for:)``)。
    ///
    /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
    func strokeEraseState(
        vertexFunctionName: String = ShapePipeline.solidVertexFunctionName
    ) throws(RenderFailure) -> any MTLRenderPipelineState {
        try strokeErasePipelines.withLock { (built) throws(RenderFailure) in
            if let state = built[vertexFunctionName] { return state }
            let state = try makeStrokeEraseState(
                fragmentLibrary: vertexLibrary, label: "mokume.stencil.stroke-erase",
                vertexFunctionName: vertexFunctionName)
            built[vertexFunctionName] = state
            return state
        }
    }

    /// 消し描きのパイプラインを、`fragmentLibrary` の直の断片 (`mokume_fragmentDirect`) で組む。控えない。
    ///
    /// **利用者の断片の列は、その断片のライブラリで組む** ([#3577])。印は列の組 (利用者の `paint()`) で
    /// 描くので、`paint()` が `discard_fragment()` で捨てた画素には何も書かない。組み込みの断片で消し描きすると、
    /// 捨てた画素にも線の奥行きを書き、見えない線が後に置く立体を隠す。同じ断片で消し描きすれば、印と同じ
    /// 画素を捨てる。頂点関数は印と同じもの (既定は立体の ``solidVertexFunctionName``) を渡す。
    ///
    /// 平面の線の消し描きは奥行きを書かない (``flatStrokeEraseDepthState``) ので、捨てた画素を覆っても型板を
    /// 0 へ戻すだけで絵に出ない。利用者の断片の列でも組み込みの断片で消し描きする。
    ///
    /// [#3577]: https://github.com/mokume-metal/mokume/issues/3577
    func makeStrokeEraseState(
        fragmentLibrary: any MTLLibrary, label: String,
        vertexFunctionName: String = ShapePipeline.solidVertexFunctionName
    ) throws(RenderFailure) -> any MTLRenderPipelineState {
        var plan = Self.plan(
            label: label, vertexFunctionName: vertexFunctionName,
            fragmentFunctionName: Self.flatDirectFragmentFunctionName, sourceOver: false,
            formFlags: nil, unlit: true, pixelFormat: pixelFormat, sampleCount: sampleCount)
        plan.writesColor = false
        return try plan.makeNow(
            compiler: compiler, vertexLibrary: vertexLibrary, fragmentLibrary: fragmentLibrary)
    }

    /// 面が自分で持つ引数のテーブル。**面ごとに 1 つ作る** — 共有しない理由は型の説明を参照。
    static func makeArgumentTable(gpu: RenderDevice) throws(RenderFailure) -> any MTL4ArgumentTable {
        let tableDescriptor = MTL4ArgumentTableDescriptor()
        tableDescriptor.label = "mokume.shapes.arguments"
        tableDescriptor.maxBufferBindCount = bufferBindCount
        tableDescriptor.maxTextureBindCount = textureBindCount
        do {
            return try gpu.device.makeArgumentTable(descriptor: tableDescriptor)
        } catch {
            throw .argumentTableUnavailable(reason: error.localizedDescription)
        }
    }

    /// 平面の頂点を落とす関数の名前。
    static let flatVertexFunctionName = "shapeVertexMain"
    /// 立体の頂点を落とす関数の名前。
    static let solidVertexFunctionName = "solidVertexMain"
    /// 単位の形の塗りの頂点を落とす関数の名前 (`UnitShape.metal`)。
    static let unitShapeVertexFunctionName = "unitShapeVertexMain"
    static let solidStrokeVertexFunctionName = "solidStrokeVertexMain"
    /// 三角形の経路の断片の名前 (下地を読む側)。
    static let flatFragmentFunctionName = "mokume_fragmentMain"
    /// 三角形の経路の断片の名前 (**下地を読まない側** — 重ねる列)。
    static let flatDirectFragmentFunctionName = "mokume_fragmentDirect"
    /// 三角形の経路の断片の名前 (**下地を読まない側** — 置き換える列。被覆 1 の図形だけが使う)。
    ///
    /// 三角形の図形は塗る所だけを覆うので捨てる所が無いが、**字は字形の外接矩形に余白を
    /// 付けた四角**として置かれ、字形の外が余白になる。置き換える列でそこを書くと下地が
    /// 抜けるので、字の焼き場を読む列に限って字形の被覆 0 を捨てる
    /// ([#1557](https://github.com/mokume-metal/mokume/issues/1557))。どの列かは
    /// ``glyphPageBufferIndex`` の口で渡す。
    static let flatReplaceFragmentFunctionName = "mokume_fragmentReplace"
    /// 基本図形のクアッドを置く頂点関数の名前。
    static let formVertexFunctionName = "formVertexMain"
    /// 基本図形を距離関数で塗る断片の名前 (下地を読む側)。
    static let formFragmentFunctionName = "mokume_formFragment"
    /// 基本図形を距離関数で塗る断片の名前 (**重ねる列** — 下地を読まず、捨てもしない)。
    static let formBlendFragmentFunctionName = "mokume_formFragmentBlend"
    /// 基本図形を距離関数で塗る断片の名前 (**置き換える列** — 縁の被覆の残りに下地を残し、余白は捨てる)。
    static let formReplaceFragmentFunctionName = "mokume_formFragmentReplace"

    /// 利用者の断片で塗るパイプラインを組む。**組み込みと同じく混ぜ方ごとに 3 本**。
    ///
    /// 組み込みだけを固定機能のブレンドへ載せると、同じ `paint` を書いても経路で速さが
    /// 変わる — 「組み込みも利用者の断片も同じ合成を通る」(`Common.metal`) を、速さの
    /// 側でも保つ。
    func makeStates(
        fragmentLibrary: any MTLLibrary, label: String,
        vertexFunctionName: String = ShapePipeline.flatVertexFunctionName
    ) throws(RenderFailure) -> BlendStates {
        try Self.makeBlendStates(
            compiler: compiler, vertexLibrary: vertexLibrary(for: vertexFunctionName),
            fragmentLibrary: fragmentLibrary, pixelFormat: pixelFormat, sampleCount: sampleCount,
            label: label, vertexFunctionName: vertexFunctionName)
    }

    /// ``makeStates(fragmentLibrary:label:vertexFunctionName:)`` を、断片のライブラリが出来る前に
    /// 用意する。裏で組む経路 (``ShaderBox``・[#2365]) が使い、組み方は同じ 3 本である。
    ///
    /// [#2365]: https://github.com/mokume-metal/mokume/issues/2365
    func statesJob(
        label: String, vertexFunctionName: String = ShapePipeline.flatVertexFunctionName
    ) -> StatesJob {
        StatesJob(
            compiler: compiler, vertexLibrary: vertexLibrary(for: vertexFunctionName),
            plans: Self.blendPlans(
                pixelFormat: pixelFormat, label: label, vertexFunctionName: vertexFunctionName,
                sampleCount: sampleCount))
    }

    /// 頂点関数を持つライブラリ。単位の形の頂点関数だけが別のライブラリにある。
    private func vertexLibrary(for vertexFunctionName: String) -> any MTLLibrary {
        vertexFunctionName == Self.unitShapeVertexFunctionName ? unitShapeLibrary : vertexLibrary
    }

    /// 同じ絵を描く 3 本を組む (``BlendStates``)。
    ///
    /// 断片の名前を渡さなければ、三角形の経路の入口 (`mokume_fragmentMain` /
    /// `mokume_fragmentDirect` / `mokume_fragmentReplace`) を使う — 利用者の断片もここから組む。
    private static func makeBlendStates(
        compiler: any MTL4Compiler, vertexLibrary: any MTLLibrary,
        fragmentLibrary: any MTLLibrary, pixelFormat: MTLPixelFormat, sampleCount: Int, label: String,
        vertexFunctionName: String,
        fragmentFunctionName: String = ShapePipeline.flatFragmentFunctionName,
        blendFragmentFunctionName: String = ShapePipeline.flatDirectFragmentFunctionName,
        replaceFragmentFunctionName: String = ShapePipeline.flatReplaceFragmentFunctionName,
        formFlags: UInt32? = nil
    ) throws(RenderFailure) -> BlendStates {
        let built = try StatesJob(
            compiler: compiler, vertexLibrary: vertexLibrary,
            plans: blendPlans(
                pixelFormat: pixelFormat, label: label, vertexFunctionName: vertexFunctionName,
                fragmentFunctionName: fragmentFunctionName,
                blendFragmentFunctionName: blendFragmentFunctionName,
                replaceFragmentFunctionName: replaceFragmentFunctionName, formFlags: formFlags,
                sampleCount: sampleCount)
        ).makeNow(fragmentLibrary: fragmentLibrary)
        return BlendStates(built)
    }

    /// 基本図形のパイプライン 1 本をその場で組む。組み方は 3 本一組のときと同じ ``blendPlans`` を通り、
    /// 旗の組と列だけを選ぶ。
    private static func makeFormState(
        compiler: any MTL4Compiler, vertexLibrary: any MTLLibrary, pixelFormat: MTLPixelFormat,
        key: FormKey
    ) throws(RenderFailure) -> any MTLRenderPipelineState {
        let plans = blendPlans(
            pixelFormat: pixelFormat, label: "mokume.forms.\(key.flags)",
            vertexFunctionName: formVertexFunctionName,
            fragmentFunctionName: formFragmentFunctionName,
            blendFragmentFunctionName: formBlendFragmentFunctionName,
            replaceFragmentFunctionName: formReplaceFragmentFunctionName, formFlags: key.flags,
            sampleCount: key.sampleCount)
        return try plans[key.column.planIndex].makeNow(
            compiler: compiler, vertexLibrary: vertexLibrary, fragmentLibrary: vertexLibrary)
    }

    /// 特化した塗りのパイプライン 1 本をその場で組む。
    private static func makeVariantState(
        compiler: any MTL4Compiler, vertexLibrary: any MTLLibrary, unitShapeLibrary: any MTLLibrary,
        pixelFormat: MTLPixelFormat, sampleCount: Int, key: VariantKey
    ) throws(RenderFailure) -> any MTLRenderPipelineState {
        switch key {
        case .solid(let key):
            return try makeSolidVariantState(
                compiler: compiler, vertexLibrary: vertexLibrary, unitShapeLibrary: unitShapeLibrary,
                pixelFormat: pixelFormat, sampleCount: sampleCount, key: key)
        case .flat(let key):
            var label = "mokume.shapes"
            if key.readsWhite { label += ".white" }
            if key.uniformColor { label += ".uniform" }
            let plan = blendPlans(
                pixelFormat: pixelFormat, label: label, vertexFunctionName: flatVertexFunctionName,
                flatVariant: key, sampleCount: sampleCount)[key.column.planIndex]
            return try plan.makeNow(
                compiler: compiler, vertexLibrary: vertexLibrary, fragmentLibrary: vertexLibrary)
        }
    }

    /// 特化した立体の塗りのパイプライン 1 本をその場で組む。組み方は 3 本一組のときと同じ
    /// ``blendPlans`` を通り、列だけを選ぶ。ブレンドを外す組 (``SolidVariantKey/opaque``) は、重ねる列の
    /// 断片 (下地を読まず、捨てもしない) をブレンドなしで組む ([#1795]・[#2366])。
    ///
    /// [#1795]: https://github.com/mokume-metal/mokume/issues/1795
    /// [#2366]: https://github.com/mokume-metal/mokume/issues/2366
    private static func makeSolidVariantState(
        compiler: any MTL4Compiler, vertexLibrary: any MTLLibrary, unitShapeLibrary: any MTLLibrary,
        pixelFormat: MTLPixelFormat, sampleCount: Int, key: SolidVariantKey
    ) throws(RenderFailure) -> any MTLRenderPipelineState {
        let vertexFunctionName =
            key.isUnitShape ? unitShapeVertexFunctionName : solidVertexFunctionName
        var label = key.isUnitShape ? "mokume.unit-shapes" : "mokume.solids"
        if key.unlit { label += ".unlit" }
        let plan: StatePlan
        if key.opaque {
            plan = Self.plan(
                label: label + ".opaque", vertexFunctionName: vertexFunctionName,
                fragmentFunctionName: flatDirectFragmentFunctionName, sourceOver: false,
                formFlags: nil, unlit: key.unlit, pixelFormat: pixelFormat, sampleCount: sampleCount)
        } else {
            plan = blendPlans(
                pixelFormat: pixelFormat, label: label, vertexFunctionName: vertexFunctionName,
                unlit: key.unlit, sampleCount: sampleCount)[key.column.planIndex]
        }
        // 頂点関数は単位の形だけ別のライブラリにあり、断片はどちらも Shapes にある
        return try plan.makeNow(
            compiler: compiler, vertexLibrary: key.isUnitShape ? unitShapeLibrary : vertexLibrary,
            fragmentLibrary: vertexLibrary)
    }

    /// 3 本の組み方。`composite`・`blend`・`replace` の順 (``BlendStates/init(_:)`` が読む順)。
    private static func blendPlans(
        pixelFormat: MTLPixelFormat, label: String, vertexFunctionName: String,
        fragmentFunctionName: String = ShapePipeline.flatFragmentFunctionName,
        blendFragmentFunctionName: String = ShapePipeline.flatDirectFragmentFunctionName,
        replaceFragmentFunctionName: String = ShapePipeline.flatReplaceFragmentFunctionName,
        formFlags: UInt32? = nil, unlit: Bool = false, flatVariant: FlatVariantKey? = nil, sampleCount: Int
    ) -> [StatePlan] {
        [
            plan(
                label: label, vertexFunctionName: vertexFunctionName,
                fragmentFunctionName: fragmentFunctionName, sourceOver: false,
                formFlags: formFlags, unlit: unlit, flatVariant: flatVariant, pixelFormat: pixelFormat,
                sampleCount: sampleCount),
            plan(
                label: "\(label).blend", vertexFunctionName: vertexFunctionName,
                fragmentFunctionName: blendFragmentFunctionName, sourceOver: true,
                formFlags: formFlags, unlit: unlit, flatVariant: flatVariant, pixelFormat: pixelFormat,
                sampleCount: sampleCount),
            plan(
                label: "\(label).replace", vertexFunctionName: vertexFunctionName,
                fragmentFunctionName: replaceFragmentFunctionName, sourceOver: false,
                formFlags: formFlags, unlit: unlit, flatVariant: flatVariant, pixelFormat: pixelFormat,
                sampleCount: sampleCount),
        ]
    }

    /// 塗りの有無を渡す function constant の番号 (シェーダ側の `kFormHasFill`)。
    static let formHasFillConstantIndex = 0
    /// 輪郭の有無を渡す function constant の番号 (シェーダ側の `kFormHasStroke`)。
    static let formHasStrokeConstantIndex = 1
    /// 1 画素より細い塗りを含むかを渡す function constant の番号 (シェーダ側の `kFormHasThinFill`)。
    static let formHasThinFillConstantIndex = 2
    /// 縁が画素の軸に斜めになりうる形を含むかを渡す function constant の番号 (シェーダ側の
    /// `kFormHasObliqueEdge`・#2991)。
    static let formHasObliqueEdgeConstantIndex = 3
    /// 光と周囲を受けうるかを渡す function constant の番号 (シェーダ側の `kShapeLitValue`)。
    /// 利用者の断片が宣言する番号と重ならないよう、大きく取ってある。
    static let shapeLitConstantIndex = 65000
    /// 画素あたり複数の標本で描くかを渡す function constant の番号 (シェーダ側の `kShapeMultisampledValue`)。
    static let shapeMultisampledConstantIndex = 65002
    /// 読む面が白しか返さないかを渡す function constant の番号 (シェーダ側の `kShapeReadsWhiteValue`)。
    static let shapeReadsWhiteConstantIndex = 65003
    /// どの三角形も 1 色かを渡す function constant の番号 (シェーダ側の `kShapeUniformColorValue`)。
    static let shapeUniformColorConstantIndex = 65004

    /// その頂点関数で組む断片に、光と周囲の分岐を残すか ([#1778])。
    ///
    /// **`false` は分岐を原稿から外す。** 平面と立体の輪郭は向きを 0 で出し、光・周囲・
    /// 背景の旗も持たない列なので、分岐は必ず偽になる — 外しても色の式は同じで、居るだけの
    /// 費用だけが消える (面を覆う半透明のクアッド 40 枚で GPU 時間 −35%)。
    ///
    /// **`true` は分岐を残す。** 立体の塗りは光・周囲・背景 (`Canvas.replaceSurface(with:)` の
    /// 置き換える列) のすべてを通るので分岐が要る。知らない頂点関数も同じく残す側に倒す —
    /// 外すのは「必ず偽」と言える関数に限る。
    ///
    /// **三角形の経路の断片は、どちらの値でも必ず特化して組む。** function constant を
    /// 読む関数は、値を渡さない記述のままではパイプラインにできない (Metal の検証層が
    /// 「特化した関数を使え」と断る — 実測)。
    ///
    /// [#1778]: https://github.com/mokume-metal/mokume/issues/1778
    static func shapeLit(forVertexFunction name: String) -> Bool {
        switch name {
        case flatVertexFunctionName, solidStrokeVertexFunctionName: false
        default: true
        }
    }

    /// 断片を特化する値。**渡さない値は `nil`** で、``specialized(_:_:)`` はそれを決めない。
    struct FragmentConstants: Equatable {
        /// 基本図形の断片へ渡す旗の組 (`kFormHas*`)。
        var formFlags: UInt32?
        /// 三角形の経路の断片へ渡す光の有無 (`kShapeLitValue`)。
        var lit: Bool?
        /// 三角形の経路の断片へ渡す、画素あたり複数の標本で描くか (`kShapeMultisampledValue`)。1 標本なら、縁の画素の
        /// 値を三角形の範囲に収める処理を断片から外す。
        var multisampled: Bool?
        /// 平面の特化した組 (``FlatVariantKey``) の断片だけへ渡す、読む面が白しか返さないか (`kShapeReadsWhiteValue`)。
        var readsWhite: Bool?
        /// 平面の特化した組の断片だけへ渡す、どの三角形も 1 色か (`kShapeUniformColorValue`)。
        var uniformColor: Bool?
    }

    /// その列の断片へ渡す特化の値。**光の有無を決めるのはここだけ**で、``makeState`` は
    /// 返した値をそのまま特化に渡す ([#2293])。
    ///
    /// 光の分岐を外し損ねても色は変わらず遅くなるだけなので、絵の検査では捕まらない。
    /// 決める箇所を 1 つにして、`UnlitFragmentTests` がここを見る。
    ///
    /// - 基本図形の断片 (`formFlags` あり) は旗だけを受け取り、`kShapeLitValue` も `kShapeMultisampledValue` も読まない
    /// - 三角形の経路の断片は光の有無と、標本が複数かだけを受け取り、`kFormHas*` を読まない
    ///   (値は ``shapeLit(forVertexFunction:)``。**`unlit` は、光も周囲も置かない列だと呼ぶ側が
    ///   言い切れるとき**で、頂点関数が分岐を残す立体の塗りも分岐を外して組む・[#1795])
    /// - 平面の特化した組 (`flatVariant` あり・#4405) の断片は、列が読む面と色の事実も受け取る
    ///
    /// [#2293]: https://github.com/mokume-metal/mokume/issues/2293
    /// [#1795]: https://github.com/mokume-metal/mokume/issues/1795
    static func fragmentConstants(
        vertexFunctionName: String, formFlags: UInt32?, unlit: Bool = false, flatVariant: FlatVariantKey? = nil,
        sampleCount: Int
    ) -> FragmentConstants {
        FragmentConstants(
            formFlags: formFlags,
            lit: formFlags == nil ? !unlit && shapeLit(forVertexFunction: vertexFunctionName) : nil,
            multisampled: formFlags == nil ? sampleCount > 1 : nil,
            readsWhite: flatVariant?.readsWhite, uniformColor: flatVariant?.uniformColor)
    }

    /// 断片を旗の組と光の有無で特化する記述。
    ///
    /// **渡さない値は決めない** — 三角形の経路の断片は `kFormHas*` を読まないので旗を
    /// 渡す先が無く、基本図形の断片は `kShapeLitValue` を読まないので光の有無を渡す先が
    /// 無い。どちらも無ければ特化せずに元の記述を返す。
    ///
    /// ## `specializedName` は渡さない
    ///
    /// **特化した関数に名前を付けない。渡すなら C の識別子 (`[A-Za-z_][A-Za-z0-9_]*`)
    /// に限る。** そこから外れた綴りを渡すと、**パイプラインの作成は成功したまま断片が
    /// 1 度も走らなくなる** — エラーも警告も返らず、検証層も黙る。症状は「その列の図形が
    /// 画面から消える」だけで、原因へ辿る手掛かりが 1 つも残らない ([#776])。
    ///
    /// 断片段だけが黙るのは、**断片を持たないパイプラインが合法だから**である
    /// (``makeDepthOnlyState`` がそれを組んでいる)。頂点段・計算段なら同じ誤りは
    /// 「関数が要る」の表明に当たって落ちるが、その表明文も名前については何も言わない。
    ///
    /// 名前は飾りの札ではなく、**特化した関数に付け直す新しい名前**である — Metal 3 の
    /// 同名の口 (`MTLFunctionDescriptor.specializedName`) がそう書いている。Metal 4 の
    /// 側は「optional な名前を割り当てる」としか書いておらず、**綴りへの要求はどこにも
    /// 書かれていない** (書かれていないとおり任意の名前を許すべきなのか、識別子に限る
    /// のが仕様なのかは決められていない。Apple への報告の文面は #776 にある)。
    ///
    /// 読める札が欲しいだけなら、パイプラインの `label` が既にそれを持っている
    /// (`mokume.forms.1` など)。分かった振る舞いは `SpecializedNameTests` が固定して
    /// いるので、Metal 側が変われば赤で知らせる。
    ///
    /// [#776]: https://github.com/mokume-metal/mokume/issues/776
    nonisolated static func specialized(
        _ function: MTL4LibraryFunctionDescriptor, _ values: [StatePlan.BoolConstant]
    ) -> MTL4FunctionDescriptor {
        guard !values.isEmpty else { return function }
        let constants = MTLFunctionConstantValues()
        for value in values {
            var flag = value.value
            constants.setConstantValue(&flag, type: .bool, index: value.index)
        }

        let descriptor = MTL4SpecializedFunctionDescriptor()
        descriptor.functionDescriptor = function
        descriptor.constantValues = constants
        return descriptor
    }

    /// 特化の値を、渡す番号と組にして並べる (``specialized(_:_:)`` へ渡す形)。
    private static func specializationValues(
        _ constants: FragmentConstants
    ) -> [StatePlan.BoolConstant] {
        var values: [StatePlan.BoolConstant] = []
        if let formFlags = constants.formFlags {
            values.append(.init(index: formHasFillConstantIndex, value: (formFlags & FormInstance.fillsFlag) != 0))
            values.append(.init(index: formHasStrokeConstantIndex, value: (formFlags & FormInstance.strokesFlag) != 0))
            values.append(.init(index: formHasThinFillConstantIndex, value: (formFlags & FormInstance.thinFillsFlag) != 0))
            values.append(.init(index: formHasObliqueEdgeConstantIndex, value: (formFlags & FormInstance.obliqueEdgesFlag) != 0))
        }
        if let lit = constants.lit {
            values.append(.init(index: shapeLitConstantIndex, value: lit))
        }
        if let multisampled = constants.multisampled {
            values.append(.init(index: shapeMultisampledConstantIndex, value: multisampled))
        }
        if let readsWhite = constants.readsWhite {
            values.append(.init(index: shapeReadsWhiteConstantIndex, value: readsWhite))
        }
        if let uniformColor = constants.uniformColor {
            values.append(.init(index: shapeUniformColorConstantIndex, value: uniformColor))
        }
        return values
    }

    /// パイプライン 1 本の組み方。**main で解いた平たい値だけを持つ** ので、裏の糸でも記述子を
    /// 組める ([#2365])。
    ///
    /// 記述子は関数の記述を代入の時点で写し取る (`copy`) ので、ライブラリが出来る前に組んで
    /// おいて後から差すことはできない。裏で組む経路は、ライブラリが出来た後にここから組む。
    /// その場で組む経路も同じここを通る — 組み方を 2 か所に持たない。
    ///
    /// [#2365]: https://github.com/mokume-metal/mokume/issues/2365
    nonisolated struct StatePlan: Sendable {
        /// 特化で渡す真偽の値 1 つ。
        struct BoolConstant: Sendable, Equatable {
            let index: Int
            let value: Bool
        }

        let label: String
        let vertexFunctionName: String
        /// 断片の名前。`nil` なら奥行きと型板だけを書く (色の面は、形式を持てば宣言して書かない)。
        let fragmentFunctionName: String?
        let specialization: [BoolConstant]
        let sourceOver: Bool
        let pixelFormat: MTLPixelFormat
        /// 描くパスの標本の数。
        let sampleCount: Int
        /// 色を書くか。書かない組 (線の印の消し描き・``ShapePipeline/strokeEraseState(vertexFunctionName:)``) は書くマスクを空にする。
        var writesColor = true

        func descriptor(
            vertexLibrary: any MTLLibrary, fragmentLibrary: any MTLLibrary
        ) -> MTL4RenderPipelineDescriptor {
            let vertexFunction = MTL4LibraryFunctionDescriptor()
            vertexFunction.name = vertexFunctionName
            vertexFunction.library = vertexLibrary

            let descriptor = MTL4RenderPipelineDescriptor()
            descriptor.label = label
            descriptor.vertexFunctionDescriptor = vertexFunction
            descriptor.rasterSampleCount = sampleCount
            guard let fragmentFunctionName else {
                descriptor.fragmentFunctionDescriptor = nil
                // 色の面を持つパスで型板だけを書く組 (形の切り抜きの層・#2431) は、面の形式を宣言して書かない。
                // 宣言しないと、パスの色の面と形式が食い違う。影の奥行きだけの組は形式を持たない (`.invalid`)
                if pixelFormat != .invalid {
                    let attachment = descriptor.colorAttachments[0]!
                    attachment.pixelFormat = pixelFormat
                    attachment.writeMask = []
                }
                return descriptor
            }

            let fragmentFunction = MTL4LibraryFunctionDescriptor()
            fragmentFunction.name = fragmentFunctionName
            fragmentFunction.library = fragmentLibrary
            // 基本図形の断片は光の有無を読まず、三角形の経路の断片は旗を読まない
            descriptor.fragmentFunctionDescriptor = ShapePipeline.specialized(
                fragmentFunction, specialization)


            // **固定機能のブレンドを使うのは、乗算済みの source-over だけ。** 色は
            // アルファ乗算済みなので ([ADR-0011] 決定 4)、重ねるのは
            // `source + destination × (1 − source.a)` の 1 本で、係数の組
            // (`one` / `oneMinusSourceAlpha`) がそのままこの式になる — 断片が書いていた
            // 式と一致するので、割ったことでアルファの扱いがばらつく余地は無い。
            //
            // 残りの混ぜ方は係数の組では表せないので、今までどおり断片が下地を読んで
            // 混ぜる (`mokume_composite`)。
            //
            // [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = pixelFormat
            if sourceOver {
                attachment.blendingState = .enabled
                attachment.rgbBlendOperation = .add
                attachment.alphaBlendOperation = .add
                attachment.sourceRGBBlendFactor = .one
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            } else {
                attachment.blendingState = .disabled
            }
            if !writesColor { attachment.writeMask = [] }
            return descriptor
        }

        /// その場で組む。
        func makeNow(
            compiler: any MTL4Compiler, vertexLibrary: any MTLLibrary,
            fragmentLibrary: any MTLLibrary
        ) throws(RenderFailure) -> any MTLRenderPipelineState {
            let descriptor = descriptor(vertexLibrary: vertexLibrary, fragmentLibrary: fragmentLibrary)
            do {
                return try compiler.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                throw .pipelineUnavailable(reason: error.localizedDescription)
            }
        }

        /// 裏で組む。組んでいる間、呼んだ側の糸を塞がない。
        func make(
            compiler: any MTL4Compiler, vertexLibrary: any MTLLibrary,
            fragmentLibrary: any MTLLibrary
        ) async throws(RenderFailure) -> any MTLRenderPipelineState {
            let descriptor = descriptor(vertexLibrary: vertexLibrary, fragmentLibrary: fragmentLibrary)
            do {
                return try await compiler.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                throw .pipelineUnavailable(reason: error.localizedDescription)
            }
        }
    }

    /// 混ぜ方ごとの 3 本を、利用者の断片のライブラリが出来てから組む仕事 ([#2365])。
    ///
    /// [#2365]: https://github.com/mokume-metal/mokume/issues/2365
    nonisolated struct StatesJob: Sendable {
        let compiler: any MTL4Compiler
        let vertexLibrary: any MTLLibrary
        /// `composite`・`blend`・`replace` の順。
        let plans: [StatePlan]

        func makeNow(fragmentLibrary: any MTLLibrary) throws(RenderFailure) -> BuiltStates {
            var states: [any MTLRenderPipelineState] = []
            for plan in plans {
                states.append(try plan.makeNow(
                    compiler: compiler, vertexLibrary: vertexLibrary, fragmentLibrary: fragmentLibrary))
            }
            return BuiltStates(states: states)
        }

        func make(fragmentLibrary: any MTLLibrary) async throws(RenderFailure) -> BuiltStates {
            var states: [any MTLRenderPipelineState] = []
            for plan in plans {
                states.append(try await plan.make(
                    compiler: compiler, vertexLibrary: vertexLibrary, fragmentLibrary: fragmentLibrary))
            }
            return BuiltStates(states: states)
        }
    }

    /// ``StatesJob`` が組んだ 3 本。main で ``BlendStates`` に収める。
    nonisolated struct BuiltStates: Sendable {
        let states: [any MTLRenderPipelineState]
    }

    private static func plan(
        label: String, vertexFunctionName: String, fragmentFunctionName: String,
        sourceOver: Bool, formFlags: UInt32?, unlit: Bool, flatVariant: FlatVariantKey? = nil,
        pixelFormat: MTLPixelFormat, sampleCount: Int
    ) -> StatePlan {
        StatePlan(
            label: label, vertexFunctionName: vertexFunctionName,
            fragmentFunctionName: fragmentFunctionName,
            specialization: specializationValues(
                fragmentConstants(
                    vertexFunctionName: vertexFunctionName, formFlags: formFlags, unlit: unlit,
                    flatVariant: flatVariant, sampleCount: sampleCount)),
            sourceOver: sourceOver, pixelFormat: pixelFormat, sampleCount: sampleCount)
    }


    /// 奥行きだけを書くパイプラインを組む (影の焼き付け)。
    ///
    /// 断片を渡さないと、ラスタライズと前後判定だけが走る。色の面は 1 つも宣言しない —
    /// 宣言すると、書く断片が無いのに面が付いている形になる。
    private static func makeDepthOnlyState(
        compiler: any MTL4Compiler, vertexLibrary: any MTLLibrary, label: String,
        vertexFunctionName: String
    ) throws(RenderFailure) -> any MTLRenderPipelineState {
        try StatePlan(
            label: label, vertexFunctionName: vertexFunctionName, fragmentFunctionName: nil,
            specialization: [], sourceOver: false, pixelFormat: .invalid, sampleCount: 1
        ).makeNow(compiler: compiler, vertexLibrary: vertexLibrary, fragmentLibrary: vertexLibrary)
    }
}
