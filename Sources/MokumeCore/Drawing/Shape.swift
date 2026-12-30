// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import simd
import Synchronization

/// 構築し終えた形。
///
/// 中身は**焼き付けた頂点の並び**である。子の一覧ではないので、組にしてもまとめる工程は
/// 要らない — 組にした時点で 1 本の並びになっている。使い方と、そう作った理由は
/// ``SketchPart/createShape(_:)`` にある。
///
/// ## まとめられない構成が作れない
///
/// 「子を 1 つずつ描く」実装が生まれる余地を型から消してある。組にする操作
/// (``group(_:)`` と ``+(_:_:)``) は並びを繋ぐだけで、木を作らない。
///
/// ## 奥行きを持つ形
///
/// 穴・輪郭・頂点ごとの色は、この設計では**形の種類ではなく頂点の性質**である。
/// 奥行きで広がるのは頂点の中身であって、形の種類ごとの対応表ではない
/// ([ADR-0021] 決定 5)。「平面では効くが立体では通知なしに無視される」機能が生まれる
/// 場所が無い。奥行きを持つ頂点は並びが別なだけで、**区間が呼び出し順を持つ**ので
/// 平面と混ざった形もそのまま保持できる。
///
/// [ADR-0021]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0021-solid-space-and-frame-assembly.md
public struct Shape {
    /// 焼き付けた頂点。位置は**形自身の座標**で、置く場所の変換は描くときに掛かる。
    let vertices: [ShapeVertex]
    /// 焼き付けた立体の頂点。同じく形自身の座標で、面の向きも変換前のもの。
    let solidVertices: [SolidVertex]
    /// 立体の頂点を読む順。**``solidVertices`` の番号そのもの** (区間の中での相対では
    /// ない) なので、繋ぐときは値に写し先のずれを足す (``group(_:)``)。
    ///
    /// 相対にして描くときに `baseVertex` でずらす作り方もあるが、採らない —
    /// ``append(_:to:)`` が畳んだ 2 区間で後半が別の頂点を指すことになり、添字を持つ
    /// 形だけ ``drawCallCount`` の宣言 (組にしても増えない) が破れる。写す量は
    /// 4 B/個で、隣で写している頂点 (96 B/個) に対して誤差である。
    let solidIndices: [UInt32]
    /// 焼き付けた平面の基本図形 (矩形・楕円・扇形・線・点)。形自身の座標での置き場所。
    ///
    /// 頂点を持たない — 置くときは 2x2 と平行移動に置き場所の変換を掛けるだけで、
    /// 円をいくつ含む形でも置く費用は同じである (``FormInstance``)。
    let forms: [FormInstance]
    /// **描かない**置き場所。外接 (``bounds``) のためだけに幾何を持つ (#2428)。
    ///
    /// 円弧は、距離関数の経路で描くなら ``forms`` の置き場所が幾何を持つ。三角形の経路 (`texture()` /
    /// `shader()`) と、塗りを止めた破線の輪郭では、置き場所が無く、頂点や周の点だけが残るので、それらから外接を
    /// 求めると閉じ方でなく経路に従ってしまう (塗りを止めた既定の弧が、扇の中心を落とす)。ここに足した置き場所は
    /// ``runs`` に載らず、置いても描かない。外接の和と、入れ子の記録へ引き継ぐ(`Canvas.shape(_:at:)`)ときの変換だけに使う。
    let geometryForms: [FormInstance]
    /// 頂点の並びを、面と混ぜ方の変わり目で区切ったもの。
    let runs: [Run]
    /// ``vertices`` のうち**輪郭の頂点**の区間。
    ///
    /// 輪郭は画面で半画素寄せる ([ADR-0039] 決定 2) が、記録した頂点は形自身の座標で、
    /// 置く場所の変換がまだ決まっていない。置くときに行列を掛けた直後に、この区間だけを
    /// 寄せる (`Canvas.place(_:of:at:)`)。**頂点の大きさは変えない** — GPU へ渡る頂点に印を
    /// 足すと、字や画像を含む平面の全頂点が太る。立体の輪郭は頂点が名乗る
    /// (`SolidVertex.stroke`) ので、ここには載らない。
    ///
    /// **区間は、置くときに半透明の色を掛けるなら引き直す素材も持つ** (``StrokeRange``・#1829・#1920)。
    ///
    /// [ADR-0039]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0039-pixel-grid-and-edge-antialiasing.md
    let strokeRanges: [StrokeRange]
    /// ``strokeRanges`` のうち、引く素材を持つ区間があるか。置くたびに区間を走査しないための印。
    let hasCarvedStrokes: Bool
    /// ``vertices`` のうち**楕円・弧の周の塗り**の区間と、置くときに刻み直す素材 (``RingFillRange``・#1645)。
    /// 名指しの基本図形 (`rect`・一周の楕円) の塗りは、置いた後に細くなったら広げる素材も兼ねる (#1934)。
    ///
    /// 周は記録のときの拡大で刻んであるので、**拡大して置くと記録した多角形がそのまま拡大される**。
    /// 置いた後の大きさで要る分割数が増えるなら、この区間を刻み直した頂点に差し替える。輪郭の側は
    /// ``strokeRanges`` の ``StrokeRange/thin`` が同じ役を持つ。
    let fillRanges: [RingFillRange]
    /// 置いた後の拡大で、周か円板を刻み直す余地のある区間があるか (#1645)。拡大して置くときだけ、
    /// 区間を走査する。縮めて置く形と、周も円板も持たない形は走査しない。
    let mayRescale: Bool
    /// 組み直す素材を持つ輪郭のうち、記録した後の太さがいちばん細いもの (#1637)。置く行列で
    /// これが描く画素で 1 画素以上なら、どの輪郭も細くならないので区間を走査しない。
    /// 組み直す輪郭が無ければ無限大。
    let thinnestRecordedWeight: Float
    /// 置いた後に細くなった輪郭を組み直した頂点の控え (#1637)。形 1 つに 1 つ。
    let thinCache = ThinStrokeCache()
    /// 置き場所を重なりの層に分けるための、形自身の座標の外接の控え (``Canvas/placementLayers(of:at:)``)。形 1 つに 1 つ。
    let placementBounds = PlacementBoundsCache()
    /// ``solidVertices`` のうち**立体の線の頂点**の区間と、その線の元 (点と繋がり・スタイル)。
    ///
    /// 立体の線の帯は視点に合わせて組むので、記録したときの視点で組んだ位置のままでは
    /// 置いた先で合わない。置くときに線の元を置いた後の点といまの視点で組み直し、この
    /// 区間の代わりに差し込む (``SolidStrokePiece``・[#1547])。区間は ``solidVertices`` の番号である。
    ///
    /// [#1547]: https://github.com/mokume-metal/mokume/issues/1547
    let solidStrokes: [SolidStrokePiece]
    /// ``solidStrokes`` のうち、**置くときに GPU で組める**組み込み立体の線 (#1756)。
    /// 焼いた頂点はそのまま持ち、組めるときだけその区間を積まずに GPU の列で描く。
    let gpuStrokes: [RetainedGPUStroke]
    /// 記録した形 1 つずつの部品 (``SolidPart``)。区間は形自身の並びの番号で、添字を持つ区間なら
    /// 読む順の並び (``solidIndices``)、持たなければ頂点の並び (``solidVertices``) で数える。
    ///
    /// **裏面が絵に出うるかは、記録したときのスタイルで決まる** (``SolidPart/showsBackFaces``)。
    /// 置く側のスタイルではない — 区間の設定 (混ぜ方・貼る絵・断片) と同じく、形に焼き付く。
    /// 置き場所の色が透けていれば、どの部品も立つ。立った部品は置き場所ごとに裏 → 表の順で描き、
    /// 部品どうしは記録した順のまま描く
    /// ([#1565](https://github.com/mokume-metal/mokume/issues/1565))。
    let solidParts: [SolidPart]
    /// ``fillRanges`` のうち名指しの基本図形の塗りで、記録した後の幅がいちばん細いもの (#1934・
    /// ``RingFillRecipe/recordedFillSpan``)。置く行列でこれが描く画素で 1 画素以上なら、どの塗りも
    /// 細くならないので区間を走査しない。名指しの基本図形の塗りが無ければ無限大。
    let thinnestRecordedFill: Float
    /// 平面の部分の幾何の外接 (``bounds``)。焼くときに求めて持つ (``measureBounds(vertices:strokeRanges:forms:geometryForms:)``)。
    let planeBox: PlaneBox?
    /// 立体の頂点が、全部 α がちょうど 1 か (数でない値は偽)。立体の頂点が無ければ真。
    ///
    /// 置くたびに頂点を読み直さずに、不透明な列かを決められる (``Canvas/isOpaqueFill(_:closing:)``・
    /// [#2366])。**形全体で 1 つ** — 区間ごとには持たず、1 つでも透ける頂点があれば形のどの区間も偽に
    /// 倒す (偽は今までどおりブレンドで描くだけ)。
    ///
    /// [#2366]: https://github.com/mokume-metal/mokume/issues/2366
    let solidAlphaIsOne: Bool
    /// 立体の頂点が、全部同じ読み取り位置を指すならその位置。違う位置があれば `nil`。
    /// 頂点が無ければ `nil`。上の ``solidAlphaIsOne`` と同じ口で使う (焼き場の白い区画かの判定)。
    let solidCommonUV: SIMD2<Float>?
    /// 立体の頂点と添字の見分け。**作った形ごとに違い、再び使われない** (#2791)。
    ///
    /// 立体の頂点・添字・部品・線は作った後に変わらない (`let`) ので、この番号が同じなら中身も同じである。
    /// 形を値として写しても番号は付いてくる。GPU の置き場 (``Canvas/modelFills``) と影の指紋が、頂点を
    /// 読み直さずに「同じ形」を見分ける鍵にする。形を組み立てる口は ``init`` の 1 つだけなので、
    /// 中身の違う形が同じ番号を持つ経路は無い。
    let solidGeometryID: Int
    /// **合成の単位**の範囲 ([#3564])。区間 (``runs``) のうち、ひとまとめに描いてから不透明度を 1 度だけ
    /// 掛ける範囲で、読み込んだ SVG の重なりのある半透明の群と、塗りと線を両方持つ半透明の要素が持つ。
    ///
    /// **木にしない** — 平らな区間の並びに、始まりと終わりの印を添えるだけである。並びは始まりの小さい順
    /// (同じ始まりなら外側が先) で、範囲どうしは入れ子になるか離れる。置く口 (``Canvas/shape(_:at:)``) は
    /// 範囲ごとに合成の単位 (``Canvas/withCompositeGroup(opacity:covering:_:)``) を開き、組にする口
    /// (``group(_:)``) と入れ子の記録は範囲を引き継ぐ。範囲の境目では区間を畳まない。
    ///
    /// [#3564]: https://github.com/mokume-metal/mokume/issues/3564
    let compositeGroups: [CompositeRange]
    /// 表示枠の切り抜き (``Run/viewportClips``) を持つ区間があるか。置くたびに区間を走査しないための印。
    let hasViewportClips: Bool

    /// 区間を切る表示枠 1 つ (``Run/viewportClips``・#2879)。描く順に並べた 4 隅の四角形 (回した・剪断した表示枠は
    /// 平行四辺形)。読み込んだ SVG の入れ子の `<svg>` が持ち、置くときに型板の 1 段 (``Canvas/ClipLayers``) になる。
    struct ViewportClip: Equatable {
        var p0: SIMD2<Float>
        var p1: SIMD2<Float>
        var p2: SIMD2<Float>
        var p3: SIMD2<Float>

        /// `matrix` の平面の成分 (x・y と平行移動) で写した 4 隅。数でない・無限になる角があれば `nil`。
        ///
        /// 奥行きと視点は通さない — 切り抜きは面の上の範囲である (矩形の `clip()` が変換を読むのと同じ読み方)。
        func moved(by matrix: simd_float4x4) -> ViewportClip? {
            func move(_ point: SIMD2<Float>) -> SIMD2<Float> {
                let x = matrix.columns.0.x * point.x + matrix.columns.1.x * point.y + matrix.columns.3.x
                let y = matrix.columns.0.y * point.x + matrix.columns.1.y * point.y + matrix.columns.3.y
                return SIMD2(x, y)
            }
            let moved = ViewportClip(p0: move(p0), p1: move(p1), p2: move(p2), p3: move(p3))
            for corner in [moved.p0, moved.p1, moved.p2, moved.p3] {
                guard corner.x.isFinite, corner.y.isFinite else { return nil }
            }
            return moved
        }
    }

    /// 合成の単位の範囲 1 つ (``Shape/compositeGroups``)。
    struct CompositeRange: Equatable {
        /// 範囲の区間 (``Shape/runs`` の番号。溜め場で記録している間は ``Canvas/batches`` の番号)。
        var runs: Range<Int>
        /// まとめて描いた後に掛ける不透明度。
        var opacity: Float
        /// 中に描くものの外接 (形自身の座標)。線の太さなど縁の分を含む。
        var bounds: PlaneBox
        /// まとめた中間面を置く四角の混ぜ方。範囲を記録したときのもの (SVG なら既定の `blend`)。
        ///
        /// **置く側の混ぜ方は読まない** — 範囲の外の区間も、記録した区間の設定で描く (``Canvas/replaying(_:_:)``・
        /// #788・#1649)。置く側の `blendMode()` で置くと、1 つの形の中で単位の部分だけが違う混ぜ方になる
        /// (#3564 の反証 1)。
        var mode: BlendMode = .blend
        /// まとめた中間面を置く四角の塗り。範囲を記録したときのもの (SVG なら利用者の断片なし)。置く側の
        /// `shader()` は読まない (``mode`` と同じ理由)。
        var paint: Paint = .builtIn

        /// 区間の番号を `offset` ずらした写し。
        func shifted(by offset: Int) -> CompositeRange {
            var moved = self
            moved.runs = (runs.lowerBound + offset)..<(runs.upperBound + offset)
            return moved
        }
    }

    /// 区間を塗るもの一式。
    ///
    /// **4 つで 1 つの意味 (何で塗るか) を成すので、まとめて持つ。** 別々に持つと
    /// 「一部だけ戻す」「一部だけ比べる」実装が書けてしまう — [#788] の (1) は置く側が
    /// 4 つのうち 0 個しか戻さず、(2) は畳む側が `surfaces` だけ比べていなかった。
    ///
    /// [#788]: https://github.com/mokume-metal/mokume/issues/788
    struct Paint: Equatable {
        /// この区間を塗るもの。`nil` なら組み込みの塗り。
        @ByIdentityOrNone var shader: Shader?
        /// 利用者が渡した値。**区間の先頭で取り込んだもの**を持ち歩く。
        var values: [Float]
        /// 利用者が渡した面。値と同じく**区間の先頭で取り込んだもの**を、宣言と同じ
        /// 並び (名前順) で持ち歩く。
        ///
        /// 描くときに生きている ``Shader`` から読み直さないのは、**後から差し替えた面で
        /// 前の図形まで描かれる**からである (値がここに写し取られているのと同じ理由)。
        /// 写し取るのは面だけでなく持ち主も — 差し替えで断片が手放した絵を、この区間が
        /// 読み終わるまで生かしておくため (``HeldTexture``)。
        var surfaces: [HeldTexture]
        /// この区間の塗りが読む数の並び。`nil` なら読まない。
        @ByIdentityOrNone var numbers: Numbers?
        /// 利用者が名前で渡した数の並び (#3576)。面と同じく**区間の先頭で取り込んだもの**を、宣言と
        /// 同じ並び (名前順) で持ち歩く。後から ``Shader/set(_:_:)-(_,Numbers)`` で差し替えた並びで、
        /// 前の図形まで描かれないようにするため。
        var namedNumbers: [Numbers] = []

        /// 組み込みの塗り。**利用者の断片が効いていない区間**が持つ。
        static let builtIn = Paint(shader: nil, values: [], surfaces: [], numbers: nil)

        /// **値はビット列で比べる。** 値の並びには `int` の整数と `bool` のバイトがそのまま入っている
        /// ので、`Float ==` で比べると誤る — `Int.min` の `0x80000000` は `-0.0` で `0` と等しく、
        /// 記録した塗りに移れない。`-1` のように NaN のビット列になる整数は自分自身とも等しくならず、
        /// 同じ塗りで毎回列を閉じる (`BitwiseEquality.swift` と同じ作法)。
        static func == (left: Paint, right: Paint) -> Bool {
            left._shader == right._shader && left.surfaces == right.surfaces
                && left._numbers == right._numbers
                && left.namedNumbers.elementsEqual(right.namedNumbers, by: ===)
                && left.values.count == right.values.count
                && zip(left.values, right.values).allSatisfy { $0.bitPattern == $1.bitPattern }
        }
    }

    /// 平面の頂点の並びが持つ、断片の仕事を決める事実 (#4405)。**どちらも無い並びは、面を読まず色も補間しない断片で描ける**
    /// (``ShapePipeline/FlatVariantKey``)。
    ///
    /// 頂点を積む口が立て、列を閉じるときに区間が持っていく (``Canvas/openFlatContent``)。立て過ぎても遅くなるだけだが、
    /// **立て忘れると絵が変わる。**
    struct FlatContent: OptionSet, Sendable {
        let rawValue: UInt8
        /// 面の白い区画の外 (貼る絵・画像・字・利用者が書いた読み取り位置) を読む頂点がある。
        static let readsPicture = FlatContent(rawValue: 1 << 0)
        /// 3 頂点の色がビットまで同じとは言えない三角形がある。
        static let variesColor = FlatContent(rawValue: 1 << 1)
    }

    /// 同じ設定で続けて描ける区間。
    ///
    /// フィールドは 2 つの役に分かれる — **区間の設定** (`mode` / `texture` / `paint` /
    /// `source`) と、**並びの中での位置** (`start` / `count` / `indexStart` /
    /// `indexCount`)。畳めるかは前者の一致で決まるので、判定 (``sameSettings(as:)``)
    /// は後者と、描き方を変えない ``Run/flatContent`` だけを外して残り全部を比べる。
    struct Run: Equatable {
        var mode: BlendMode
        var texture: HeldTexture
        /// この区間を塗るもの。
        var paint: Paint
        /// どちらの並びから描くか。
        var source: Canvas.VertexSource
        var start: Int
        var count: Int
        /// 読む順の並び (``Shape/solidIndices``) の中での区間。
        ///
        /// **`indexCount == 0` が「添字を使わない」**を表す。既定値を持たせないのは、
        /// `Run` を組み立てる場所が増えた日に**黙って非添字へ倒れない**ようにするため
        /// である (``sameSettings(as:)`` が合成された `==` に委ねているのと同じ向き)。
        var indexStart: Int
        var indexCount: Int
        /// この区間を切る表示枠 (外側が先・#2879)。置くときに 1 枠 1 段で型板に積み、全部の交わりの中だけを描く。
        /// 空なら切らない。**既定の値を持たない** (``indexCount`` と同じ理由) — 列を閉じる口は、記録している表示枠
        /// (``Canvas/recordingViewportClips``) を写す。
        ///
        /// 区間の設定なので、違う表示枠の区間は畳まない (``sameSettings(as:)``)。
        var viewportClips: [ViewportClip]
        /// この区間の平面の頂点が、絵や字を読むか・三角形の中で色を変えるか。平面のほかの区間では空。**既定の値を持たない**
        /// (``indexCount`` と同じ理由)。
        ///
        /// **区間の設定ではない** — 違っていても 1 本に畳み、畳んだ区間が両方を持つ (``Shape/append(_:to:folding:)``)。
        var flatContent: FlatContent

        /// 添字で読む区間か。
        var isIndexed: Bool { indexCount > 0 }

        /// 位置と長さを除いた設定が同じか。**続けて 1 本に伸ばせるかの判定。**
        ///
        /// 見るものを 1 つずつ並べないのは、`Run` にフィールドを足したときに
        /// **ここへ足し忘れる**からである ([#788] の (2) は `surfaces` を並べ忘れた
        /// 判定が原因で、面だけ差し替えた 2 区間が 1 本に畳まれていた)。
        ///
        /// 合成された `==` に委ねると、足したフィールドの行き先が 2 通りに定まる —
        /// 比べられるもの (値型) は**黙って判定に入り**、比べられないもの (参照型) は
        /// **`Equatable` を合成できないとコンパイラが名乗る**。判定側に書き足す場所が
        /// 無いので、更新漏れという状態が作れない。
        ///
        /// [#788]: https://github.com/mokume-metal/mokume/issues/788
        func sameSettings(as other: Run) -> Bool {
            var mine = self
            var theirs = other
            mine.start = 0
            mine.count = 0
            mine.indexStart = 0
            mine.indexCount = 0
            theirs.start = 0
            theirs.count = 0
            theirs.indexStart = 0
            theirs.indexCount = 0
            mine.flatContent = []
            theirs.flatContent = []
            return mine == theirs
        }

        /// この区間が読む面を、読む直前に整える。**置き直す経路はここを通す。**
        ///
        /// 記録した面 (`texture` / `paint.surfaces`) は、組んだ時点で送った後の面を指す
        /// だけである。その場で置く経路と違って ``Picture/prepare()`` を通らないので、
        /// 組んだ後で画像を書き換えても、呼ばなければ書き換えた画素が面へ届かない ([#1253])。
        ///
        /// [#1253]: https://github.com/mokume-metal/mokume/issues/1253
        func prepareSurfaces() {
            texture.prepare()
            for surface in paint.surfaces { surface.prepare() }
        }
    }

    init(
        vertices: [ShapeVertex], solidVertices: [SolidVertex] = [],
        solidIndices: [UInt32] = [], forms: [FormInstance] = [], runs: [Run],
        strokeRanges: [StrokeRange] = [], fillRanges: [RingFillRange] = [],
        geometryForms: [FormInstance] = [], solidStrokes: [SolidStrokePiece] = [],
        gpuStrokes: [RetainedGPUStroke] = [], solidParts: [SolidPart] = [],
        compositeGroups: [CompositeRange] = [], planeBox knownBox: PlaneBox?? = nil
    ) {
        self.compositeGroups = compositeGroups
        // 閉包を標準ライブラリの高階関数へ渡さずにループで見る (隔離の実行時検査を避ける・#1779)
        var clipped = false
        for run in runs where !run.viewportClips.isEmpty {
            clipped = true
            break
        }
        hasViewportClips = clipped
        // 繋ぐだけの組 (`group`) は子の外接の和を渡す。渡さなければ焼いた並びから求める
        planeBox =
            knownBox
            ?? Self.measureBounds(
                vertices: vertices, strokeRanges: strokeRanges, forms: forms,
                geometryForms: geometryForms)
        self.geometryForms = geometryForms
        self.vertices = vertices
        self.solidVertices = solidVertices
        self.solidIndices = solidIndices
        self.forms = forms
        self.runs = runs
        self.strokeRanges = strokeRanges
        self.fillRanges = fillRanges
        // 閉包を標準ライブラリの高階関数へ渡さずにループで組む (隔離の実行時検査を避ける・#1779)
        var carved = false
        var thinnest = Float.infinity
        // 刻み直せる塗りは楕円・弧の周だけ。名指しの基本図形の `rect` は、細さを測る素材として
        // 同じ並びに居る (#1934)
        var rescalable = false
        var thinnestFill = Float.infinity
        for fill in fillRanges {
            if fill.recipe.outline.ring != nil { rescalable = true }
            thinnestFill = min(thinnestFill, fill.recipe.recordedFillSpan)
        }
        thinnestRecordedFill = thinnestFill
        for stroke in strokeRanges {
            if stroke.carved != nil { carved = true }
            if let thin = stroke.thin {
                thinnest = min(thinnest, thin.recordedWeight)
                if thin.mayRescale { rescalable = true }
            }
        }
        hasCarvedStrokes = carved
        thinnestRecordedWeight = thinnest
        mayRescale = rescalable
        self.solidStrokes = solidStrokes
        self.gpuStrokes = gpuStrokes
        self.solidParts = solidParts
        // 立体の頂点の色と読み取り位置を 1 度だけ読む (閉包を渡さずにループで・#1779)
        var opaque = true
        var commonUV: SIMD2<Float>? = solidVertices.first?.uv
        for vertex in solidVertices {
            if vertex.color.w != 1 { opaque = false }
            if vertex.uv != commonUV { commonUV = nil }
            if !opaque && commonUV == nil { break }
        }
        solidAlphaIsOne = opaque
        solidCommonUV = commonUV
        solidGeometryID = Self.nextSolidGeometryID()
    }

    /// 立体の見分けの元。**`Canvas` ごとではなく、プロセスで 1 つ** (``Model/nextIdentity()`` と同じ作法・#1846)。
    ///
    /// 形は `Sendable` な値で、組み立てる口はどの隔離から呼ばれても番号が重ならないよう、原子的に数える。
    nonisolated private static let solidGeometryIDs = Atomic<Int>(0)

    /// 次の見分け。**呼ぶたびに違う値を返す** (1 から始まる)。
    nonisolated static func nextSolidGeometryID() -> Int {
        solidGeometryIDs.add(1, ordering: .relaxed).newValue
    }

    /// 頂点の区間 `runRange` に収まる輪郭のうち、引く素材を持つもの。頂点の並びの順。
    ///
    /// 区間を跨ぐ輪郭は差し替えない (引く素材は輪郭ひとつぶんなので、一部だけは置けない)。
    /// 輪郭は記録の順に並び、互いに重ならないので、走査は 1 度で済む。
    func carvedStrokes(within runRange: Range<Int>) -> [StrokeRange] {
        guard hasCarvedStrokes else { return [] }
        var found: [StrokeRange] = []
        var floor = runRange.lowerBound
        for stroke in strokeRanges
        where stroke.carved != nil && !stroke.range.isEmpty && stroke.range.lowerBound >= floor
            && stroke.range.upperBound <= runRange.upperBound
        {
            found.append(stroke)
            floor = stroke.range.upperBound
        }
        return found
    }

    /// 立体の区間 `run` に収まる部品 (``solidParts``)。区間と同じ数え方 (添字の有無) のものだけ。
    func solidParts(in run: Run) -> [SolidPart] {
        guard run.source == .solid, !solidParts.isEmpty else { return [] }
        let range =
            run.isIndexed
            ? run.indexStart..<(run.indexStart + run.indexCount) : run.start..<(run.start + run.count)
        var found: [SolidPart] = []
        for part in solidParts
        where part.isIndexed == run.isIndexed && range.contains(part.range.lowerBound)
            && part.range.upperBound <= range.upperBound
        {
            found.append(part)
        }
        return found
    }

    /// 平面の部分の外接矩形。**線の太さを含まない**幾何の外接で、形自身の座標のまま返す (置く場所の
    /// 変換は掛かっていない)。
    ///
    /// 読み込んだ SVG (``SketchPart/loadShape(_:)``) の寸法や、構築した形の広がりを問うのに使う。
    /// たとえば形の中心を原点へ寄せて置き直すなら、`shape(read, -box.center.x, -box.center.y)` と
    /// 書ける。ファイルを開いて確かめた寸法をコードへ写さずに済む。
    ///
    /// - **線の太さを含まない。** `strokeWeight(8)` で描いても、`rect(10, 20, 100, 50)` の外接は
    ///   `Rect(left: 10, top: 20, width: 100, height: 50)` のまま。線の端や折れ目の張り出しも含まない
    /// - **基本図形はその形が描く幾何で外接する。** `circle(0, 0, 40)` は `(-20, -20, 40, 40)`、
    ///   `arc(0, 0, 100, 100, 0, .pi / 2)` は楕円全体の箱ではなく、中心と弧が作る扇の箱 `(0, 0, 50, 50)`
    ///   (弧の端の三角関数は `Float` の丸めぶんだけずれる)。**中心を箱に入れるのは扇を塗る形 (閉じ方を渡さない
    ///   `arc` と `.pie`) で、`.chord`・`.open` は弧と弦だけの箱になる。** 箱は閉じ方が決める幾何の外接で、
    ///   `noFill()` や `noStroke()` にしても、`texture()`・`shader()`・`strokeDash()` を付けて三角形や破線のセグメントで
    ///   描いても変わらない (`arc` だけは、描く経路が違っても外接を閉じ方の幾何から求める)。角を丸めた `rect` は
    ///   丸めない `rect` と同じ箱になる
    /// - **形の構築中の変換 (`translate`・`scale`・`rotate`) は掛かった後の座標で外接する。**
    ///   `createShape { translate(50, 0); rect(0, 0, 10, 10) }` は `(50, 0, 10, 10)`。回した矩形は、
    ///   回した後の軸に沿った外接になる
    /// - **字と画像は、置く矩形の外接である** (字のインクの部分だけの箱ではない)。`texture()` や
    ///   `shader()` を効かせた円など、距離関数でなく多角形で描く基本図形 (`arc` を除く) は、刻んだ周の点の外接に
    ///   なり、真の外接より刻み幅の分だけ小さくなりうる
    /// - **立体は見ない。** 立体の頂点は箱に入らず、平面の部分が無い形 (`Shape.empty`・立体だけの形・
    ///   塗りも線も描かない図形だけの形) は `nil` を返す。1 点だけの形 (`point`) は幅も高さも 0 の矩形を返す
    ///
    /// ``group(_:)`` と `+` で繋いだ形は、子の外接の和になる。置き直し (``SketchPart/shape(_:_:_:)-(Shape,_,_)``) で
    /// 位置や大きさを変えるときは、返した矩形に同じ変換を掛けて使う。
    ///
    /// 焼くときに求めて持つので、何度問うても費用は変わらない。
    public var bounds: Rect? { planeBox?.rect }

    /// 何も入っていない形。
    public static let empty = Shape(vertices: [], runs: [])

    /// 三角形を生成するのに使った頂点の数。
    ///
    /// 距離関数で描く基本図形 (矩形・楕円・扇形・線・点) は頂点を持たないので数えない —
    /// 円を 1000 個含む形でもここは 0 でありうる。
    public var vertexCount: Int { vertices.count + solidVertices.count }

    /// 何も入っていないか。
    public var isEmpty: Bool { vertices.isEmpty && solidVertices.isEmpty && forms.isEmpty }

    /// この形を 1 か所に置いて描くのに要する描画の回数 (形の区間の数)。
    ///
    /// **組にしても増えないこと**をここで確かめられる。子を 1 つずつ描く作りでは
    /// 組にするたびにここが増えるので、「保持にしたのに速くならない」を絵ではなく
    /// 数で見つけられる。2 以上になるのは、混ぜ方・貼るテクスチャ (`texture()`)・シェーダ (`shader()`) が形の中で
    /// 変わるときと、三角形で構成する図形 (`triangle`・`beginShape()` など)・距離関数で描く図形 (`rect`・
    /// `circle`・`line` など)・立体が形の中で入れ替わるときと、読み込んだ SVG の入れ子の `<svg>` の表示枠
    /// (``SketchPart/loadShape(_:)``) が形の中で替わるときである。
    ///
    /// インスタンスを並べてまとめて置く (``SketchPart/shape(_:at:)``) と、2 以上の形は、インスタンスごとに
    /// この回数ずつ描く ([#2305]・立体だけの形も同じ・[#2495])。
    ///
    /// 入れ子の `<svg>` を表示枠で切り抜く形 (``SketchPart/loadShape(_:)``) は、1 の形でもインスタンスごとに
    /// この回数ずつ描く。表示枠を切り抜きとして描く回数 (インスタンスごとに、表示枠 1 つにつき最大 2 回) は、
    /// ここに数えない。
    ///
    /// [#2305]: https://github.com/mokume-metal/mokume/issues/2305
    /// [#2495]: https://github.com/mokume-metal/mokume/issues/2495
    public var drawCallCount: Int { runs.count }

    // MARK: - 組にする

    /// 複数の形を 1 つにまとめる。
    ///
    /// 繋ぎ目の前後で設定が同じなら区間も 1 つにまとめられるので、**組にしても描く回数は
    /// 増えない**。
    public static func group(_ shapes: [Shape]) -> Shape {
        var vertices: [ShapeVertex] = []
        var solidVertices: [SolidVertex] = []
        var solidIndices: [UInt32] = []
        var forms: [FormInstance] = []
        var geometryForms: [FormInstance] = []
        var runs: [Run] = []
        var strokeRanges: [StrokeRange] = []
        var fillRanges: [RingFillRange] = []
        var solidStrokes: [SolidStrokePiece] = []
        var gpuStrokes: [RetainedGPUStroke] = []
        var solidParts: [SolidPart] = []
        var compositeGroups: [CompositeRange] = []
        // 前の形の最後の区間が、合成の単位の終わりか (次の形の最初の区間と畳まない)
        var previousEndsGroup = false
        var box: PlaneBox?
        vertices.reserveCapacity(shapes.reduce(0) { $0 + $1.vertices.count })
        forms.reserveCapacity(shapes.reduce(0) { $0 + $1.forms.count })

        for shape in shapes {
            box = PlaneBox.union(box, shape.planeBox)
            let flatOffset = vertices.count
            let solidOffset = solidVertices.count
            let indexOffset = solidIndices.count
            let formOffset = forms.count
            vertices.append(contentsOf: shape.vertices)
            solidVertices.append(contentsOf: shape.solidVertices)
            // **値そのものにずれを足す。** 添字は写し先の並びの番号なので、区間だけ
            // ずらすと繋いだ 2 つ目以降が 1 つ目の頂点を指す (``solidIndices``)
            solidIndices.append(contentsOf: shape.solidIndices.map { $0 + UInt32(solidOffset) })
            forms.append(contentsOf: shape.forms)
            geometryForms.append(contentsOf: shape.geometryForms)
            // 引く素材は区間の番号を持たないので、区間だけをずらして持ち越す (箱は共有する)
            strokeRanges.append(
                contentsOf: shape.strokeRanges.map { $0.shifted(by: flatOffset) })
            fillRanges.append(contentsOf: shape.fillRanges.map { $0.shifted(by: flatOffset) })
            solidStrokes.append(
                contentsOf: shape.solidStrokes.map { piece in
                    var piece = piece
                    piece.vertexStart += solidOffset
                    return piece
                })
            // GPU で組める線も、区間の番号だけをずらして持ち越す (#1756)。区間を畳んでも
            // 頂点の番号は変わらないので、置く側の判定はそのまま効く
            for var stroke in shape.gpuStrokes {
                stroke.vertices = (stroke.vertices.lowerBound + solidOffset)..<(stroke.vertices.upperBound + solidOffset)
                gpuStrokes.append(stroke)
            }
            // 部品も、数える並びのずれだけずらして持ち越す
            for part in shape.solidParts {
                solidParts.append(part.shifted(by: part.isIndexed ? indexOffset : solidOffset))
            }
            // 合成の単位の境目 (始まりと終わり) では区間を畳まない (#3564)。畳むと、単位の外の区間が単位の中へ
            // 入る。畳んだ後の番号へ範囲を移すので、区間ごとに行き先を控える
            var boundaries: Set<Int> = []
            for group in shape.compositeGroups {
                boundaries.insert(group.runs.lowerBound)
                boundaries.insert(group.runs.upperBound)
            }
            var landed: [Int] = []
            if !shape.compositeGroups.isEmpty { landed.reserveCapacity(shape.runs.count) }
            for (index, var run) in shape.runs.enumerated() {
                switch run.source {
                case .flat: run.start += flatOffset
                case .solid:
                    run.start += solidOffset
                    if run.isIndexed { run.indexStart += indexOffset }
                case .form: run.start += formOffset
                }
                let breaks = boundaries.contains(index) || (index == 0 && previousEndsGroup)
                append(run, to: &runs, folding: !breaks)
                if !shape.compositeGroups.isEmpty { landed.append(runs.count - 1) }
            }
            for group in shape.compositeGroups {
                var moved = group
                moved.runs = landed[group.runs.lowerBound]..<(landed[group.runs.upperBound - 1] + 1)
                compositeGroups.append(moved)
            }
            if !shape.runs.isEmpty { previousEndsGroup = boundaries.contains(shape.runs.count) }
        }
        return Shape(
            vertices: vertices, solidVertices: solidVertices, solidIndices: solidIndices,
            forms: forms, runs: runs, strokeRanges: strokeRanges, fillRanges: fillRanges,
            geometryForms: geometryForms, solidStrokes: solidStrokes,
            gpuStrokes: gpuStrokes, solidParts: solidParts, compositeGroups: compositeGroups,
            planeBox: .some(box))
    }

    /// 2 つの形を 1 つにまとめる。
    public static func + (lhs: Shape, rhs: Shape) -> Shape { group([lhs, rhs]) }

    /// 区間を足す。直前と設定が同じなら伸ばすだけにする。
    ///
    /// **添字を使う区間は、読む順の並びの中でも連続していないと伸ばせない。** 頂点の
    /// 区間だけを見て伸ばすと、伸ばした先が飛び飛びの添字を描くことになる。片方だけが
    /// 添字を使う組も伸ばせない — 描く口が違う (``Shape/Run/isIndexed``)。
    private static func append(_ run: Run, to runs: inout [Run], folding: Bool = true) {
        if folding, var last = runs.last, last.sameSettings(as: run), last.start + last.count == run.start,
            last.isIndexed == run.isIndexed,
            !run.isIndexed || last.indexStart + last.indexCount == run.indexStart
        {
            last.count += run.count
            last.indexCount += run.indexCount
            last.flatContent.formUnion(run.flatContent)
            runs[runs.count - 1] = last
            return
        }
        runs.append(run)
    }
}

// MARK: - 輪郭の区間

/// ``Shape/vertices`` のうち**輪郭の頂点の 1 区間**と、置くときに引き直しうる素材。
///
/// 不透明の線は、片 (帯・折れ目・端・刻みの円板) を**重ねたまま**積む
/// (``Canvas/strokeOverlapsShow`` が偽・重ねても同じ色になるので) が、保持した形は
/// **置くときに半透明の色を掛けられる** (``Placement/fill``)。重ねたまま半透明にすると、
/// 重なった所だけが 2〜3 回混ざって濃くなる ([#1829])。そこで、片を引いて積んだ頂点を
/// 置くときに用意し (`carved`)、掛ける色が半透明ならその区間を差し替える。
///
/// **用意するのは、半透明の色で最初に置くときである。** 記録のたびに引くと、色を掛けない形にも
/// 記録の時間とメモリを払わせる ([#1920])。記録は素材を組んだところで止める。
///
/// **区間の頂点は、記録したときの積み方のまま変えない。** 不透明のまま置く形 (いちばん
/// よくある) は今までどおり重ねたまま置く。引いた頂点は切り口を単精度で求めるので、縁から
/// 1/1000 画素ほどの所に中心が乗る画素の塗りが入れ替わりうる ([#1536] の判断)。
///
/// [#1536]: https://github.com/mokume-metal/mokume/issues/1536
/// [#1829]: https://github.com/mokume-metal/mokume/issues/1829
/// [#1920]: https://github.com/mokume-metal/mokume/issues/1920
struct StrokeRange {
    /// ``Shape/vertices`` の中での区間。
    var range: Range<Int>
    /// 区間の代わりに積む、片を引いた頂点の元。**区間の頂点と同じ座標** (形自身の座標で、
    /// 半画素寄せの前)。`nil` なら差し替えない — 半透明の線で記録した 1 つの領域の輪郭は記録のときに
    /// 引いてあり、`replace` は重ねても同じ色になり、引かずに積んだ輪郭 (``stacked``) は型板で 1 回にする。
    var carved: CarvedStroke?
    /// 置いた後に描く画素で 1 画素より細くなるなら、広げて組み直す素材 (#1637)。`nil` なら
    /// 組み直さない (区間の一部だけを置き直したもの)。
    var thin: ThinStrokeRecipe?
    /// この輪郭が属する図形の番号 (#3580)。**同じ番号の区間が 1 つの図形** — 原始形の外周・穴・破線の片で、
    /// 置くときに型板の区間 1 つにまとめる (``Canvas/place(_:of:at:carved:)``)。番号は図形の最初の頂点の番号で、
    /// 区間と一緒にずらす (``shifted(by:)``) ので、形の中で一意かつ形の頭からの位置になる。`nil` は図形の外で
    /// 積んだ輪郭 (区間 1 つが図形 1 つ)。
    var figure: Int?
    /// 1 つの領域として引けない輪郭を、記録のときに片を引かずに重ねて積んだか (#3580)。置くときに重なりが
    /// 絵に出るなら、この区間を型板の区間に入れる。**記録のときに決めて持ち越す** — 組み直す素材
    /// (``thin``) を持ち越さない区間 (一部だけを置き直したもの) でも、積み方は変わらない。
    var stacked: Bool

    init(
        _ range: Range<Int>, carved: CarvedStroke? = nil, thin: ThinStrokeRecipe? = nil, figure: Int? = nil,
        stacked: Bool = false
    ) {
        self.range = range
        self.carved = carved
        self.thin = thin
        self.figure = figure
        self.stacked = stacked
    }

    /// 区間だけを `offset` ずらした写し。
    func shifted(by offset: Int) -> StrokeRange {
        StrokeRange(
            (range.lowerBound + offset)..<(range.upperBound + offset), carved: carved, thin: thin,
            figure: figure.map { $0 + offset }, stacked: stacked)
    }
}

// MARK: - 参照を同一性で比べる包み

// 断片も数の並びも参照型で、**値としての等しさを持たない**。包まずに ``Shape/Run``
// へ置くと `Equatable` を合成できず、比べる側を手で書くことになる — 手で書いた判定は
// フィールドを足したときに書き足し忘れる (#788)。
//
// 包みは呼び出し側の綴りを変えない (`run.paint.shader` はそのまま `Shader?`)。面は包みで
// なく ``HeldTexture`` が同じ役を持つ — 比べ方が同じでも、持ち主を抱える責務が加わる。

/// 参照 1 つ、または無しを同一性で比べる。
@propertyWrapper
struct ByIdentityOrNone<Object: AnyObject>: Equatable {
    var wrappedValue: Object?

    init(wrappedValue: Object?) { self.wrappedValue = wrappedValue }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.wrappedValue === rhs.wrappedValue }
}

// MARK: - 面と持ち主の組

/// 溜める側が読む面と、**その面を常駐させている持ち主**の組。
///
/// ## なぜ面だけを持たないか
///
/// 持ち主 (``Image`` / ``RenderTarget`` / 字形の頁) は、死ぬときに
/// ``RenderDevice/retire(_:)`` で面を常駐から退かせる。外す番は**死んだ時点の投入番号**で
/// 決まるので、溜める側 (束・保持した形) が面だけを抱えていると、面を読む投入に番号が
/// 付く前に持ち主が死に、読み終わる前に面が外れる ([#1079]・[#1178])。常駐していない面を
/// 読んだ結果は未定義で、しかも絵は多くの場合正しく出るので、症状から原因へ辿れない。
///
/// 持ち主ごと抱えれば、持ち主が死ぬのは読む側 (完了まで抱えられる束・形) が手放した後に
/// なり、そのとき付く番号は必ず読む投入以降になる。**番号の決め方は変えずに済む。**
///
/// ## 持ち主なしでは作れない
///
/// 生の面を溜める場所を足した日に、持ち主を持たせ忘れると黙って壊れる。そこで
/// ``Canvas/useTexture(_:)`` はこの組しか受け取らず、組は持ち主を渡さなければ作れない
/// 形にしてある — 忘れる余地を型に残さない。
///
/// 比べるのは面の同一性だけである。同じ面なら持ち主も同じなので、畳めるかの判定
/// (``Shape/Run/sameSettings(as:)``) は面だけを持っていた頃と変わらない。
///
/// ## 描き場所の面は、読むたびに引く ([#2388])
///
/// 描き場所 (``RenderTarget``) の面は、効果を通すフレームで効果の控えと取り替わる
/// (``Canvas/exchangeTargetWithCarry()``)。組んだ時点の面を値で持ち歩くと、取り替えた後は効果を通す前の
/// 絵 (や書かれていない面) を読み、置いた時点の写しを取る判定 (``Canvas``・描き場所の面と `===` で比べる) からも
/// 外れる。そこで持ち主が描き場所なら**描き場所そのものを持ち**、面は ``texture`` を読むたびに引く —
/// 取り替わらなかった頃の「同じ描き場所なら同じ面」が、取り替えの後も成り立つ。面を持たないので、
/// 取り替えの相手の面 (``RenderTarget/exchangePartner``) の寿命も、描き場所と一緒に抱えることになる。
///
/// [#2388]: https://github.com/mokume-metal/mokume/issues/2388
/// [#1079]: https://github.com/mokume-metal/mokume/issues/1079
/// [#1178]: https://github.com/mokume-metal/mokume/issues/1178
struct HeldTexture: Equatable {
    /// 面の出どころ。**描き場所だけは、面を持たずに描き場所そのものを持つ** (``texture``)。
    private enum Source {
        /// 取り替わらない面 (画像・字形の頁・写し) と、その持ち主。
        case fixed(texture: any MTLTexture, owner: AnyObject)
        /// 描き場所。面は読むたびに引く。
        case rendered(RenderTarget)
    }

    private let source: Source

    /// 端の外を繰り返して読むか (``Canvas/textureWrap(_:)`` の `.repeat`・[#3717])。**塗りが貼る絵だけが立てる**
    /// (``Canvas/useFillTexture()``)。同じ面でも読み方が違えば別の列になる (``==``)。
    ///
    /// [#3717]: https://github.com/mokume-metal/mokume/issues/3717
    var repeats = false

    /// 面と、その面を常駐させている持ち主の組を作る。持ち主が描き場所 (``RenderTarget``) なら、
    /// 渡した面は使わず、描き場所のいまの面を読む組になる (``texture``)。
    init(texture: any MTLTexture, owner: AnyObject) {
        if let target = owner as? RenderTarget {
            source = .rendered(target)
        } else {
            source = .fixed(texture: texture, owner: owner)
        }
    }

    /// 死ぬと面を常駐から退かせるもの。この組が生きている間は死なない。
    var owner: AnyObject {
        switch source {
        case .fixed(_, let owner): owner
        case .rendered(let target): target
        }
    }

    /// 読む面。**持ち主が描き場所なら、読む時点の描き場所の面** ([#2388])。
    ///
    /// 描き場所の面は、効果を通すフレームで効果の控えと取り替わる (``Canvas/exchangeTargetWithCarry()``)
    /// ので、組んだ時点の面を持ち歩くと、取り替えた後に効果を通す前の絵 (や、書かれていない面) を読む。
    /// 描き場所は「いまの絵」を読ませる約束なので、**読むたびに引く** — 保持した形も、断片へ渡した面も、
    /// 置いた時点の写しを取る判定 (``Canvas``) も、同じ面を見る。画像・字形の頁・写しの面は取り替わらない。
    ///
    /// [#2388]: https://github.com/mokume-metal/mokume/issues/2388
    var texture: any MTLTexture {
        switch source {
        case .fixed(let texture, _): texture
        case .rendered(let target): target.texture
        }
    }

    /// 引数表へ束ねる番地。
    var gpuResourceID: MTLResourceID { texture.gpuResourceID }

    /// 字の焼き場の頁か。置き換える列は、これを読む列でだけ字形の外の余白を捨てる
    /// (``ShapePipeline/glyphPageBufferIndex``)。
    var isGlyphPage: Bool { owner is GlyphPage }

    /// 断片へ渡す面の読み方の印 (``ShapePipeline/glyphPageBufferIndex``)。0 は端を延ばして読む面、1 は字の
    /// 焼き場の頁、2 は端の外を繰り返して読む面。
    var readingFlag: Int { isGlyphPage ? 1 : repeats ? 2 : 0 }

    /// 読む直前に整える。持ち主が画像なら、書き換えた画素の送りをここで頼む。
    ///
    /// **送りは ``Picture/prepare()`` に任せる** — 送りの入口を 1 つに保つためで、
    /// 送り方が変わってもこちらは書き換えずに済む。字形の頁は整えるものが無い。描き場所は
    /// ここではなく、置いた時点で置く口の記録 (``Canvas/note(placing:)``) が追い付かせる (#2042)。
    func prepare() {
        if let image = owner as? Image { Picture.loaded(image).prepare() }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.texture === rhs.texture && lhs.repeats == rhs.repeats }
}
