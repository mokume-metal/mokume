// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

// 平面の基本図形を、1 インスタンス = 1 クアッド + 距離関数で描く経路 (#752)。
//
// 矩形・楕円・扇形・線・点は頂点を組み立てない。置き場所 (`FormInstance`) に寸法まで
// 載せて 1 つの列に並べ、断片関数が距離関数で形を出す。寸法違いでも種別違いでも列は
// 切れず、色の変化も変換 (push / rotate / translate) も置き場所が持つ。
//
// 三角形で組み立てる経路に残るのは、任意多角形 (`beginShape`)・三角形・四角形・字・
// 画像と、貼る絵 (`texture()`) か利用者の断片 (`shader()`) が効いている基本図形である
// (`formAllowed(fills:)`)。前者は距離関数で表せず、後者は断片が読む面・頂点の属性を
// 契約として持つので、そこへ距離関数の被覆を挟むと意味が変わる。
extension Canvas {
    /// 開いている基本図形の列ひとつぶん。
    struct OpenForm {
        /// 置き場所の並びの中で、この列が始まる位置。
        var instanceStart: Int
        /// この列の図形が持つもの (塗り・輪郭)。**列の中で揃っている。**
        ///
        /// 断片は有無で特化してあり (`kFormHasFill` / `kFormHasStroke`)、パイプラインが
        /// 組ごとに分かれるので、変わったら列を閉じる ([#771])。
        ///
        /// [#771]: https://github.com/mokume-metal/mokume/issues/771
        var flags: UInt32
        /// この列に、描く画素で 1 画素より細い塗りか、1 画素より細い (潰れた) 輪郭の帯の穴か、
        /// 近似の距離場では輪郭の位置がずれすぎる楕円を含みうる図形が 1 つでもあるか
        /// (``FormInstance/mayHaveThinFill(unitsPerDrawnPixel:)``・
        /// ``FormInstance/mayHaveThinHole(unitsPerDrawnPixel:)``・#2186・
        /// ``FormInstance/mayNeedExactRing(unitsPerDrawnPixel:)``・#2742)。
        ///
        /// 立っていれば、閉じるときに ``FormInstance/thinFillsFlag`` を足して、断片の分岐を
        /// 残した組で描く。**変わっても列を切らない** — 細い塗りと太い塗りが混ざった列は
        /// 含む側の組で描けば絵が変わらないので、寸法違いが 1 列に並ぶ性質を崩さない ([#1477])。
        ///
        /// [#1477]: https://github.com/mokume-metal/mokume/issues/1477
        var hasThinFill = false
        /// この列に、縁が画素の軸に斜めになりうる図形が 1 つでもあるか
        /// (``FormInstance/mayHaveObliqueEdge(unitsPerDrawnPixel:)``・#2991)。立っていれば、閉じるときに
        /// ``FormInstance/obliqueEdgesFlag`` を足す。``hasThinFill`` と同じく、変わっても列を切らない。
        var hasObliqueEdge = false
        /// 置いた平面の三角形 (``FormInstance/flatTriangleKind``) だけの列か (#2533 の案 2・試作)。三角形は塗り / 輪郭の
        /// 特化に依らないので、立っている間は次の基本図形の旗に合わせ、列を切らない
        var trianglesOnly = false
    }

    /// 基本図形をこの経路で描いてよいか。
    ///
    /// 貼る絵は**塗りにしか効かない**ので、塗りを持たない線と点は絵が束ねてあっても
    /// この経路でよい。利用者の断片は塗りも輪郭も塗るので、どちらも三角形の経路へ。
    ///
    /// 形の切り抜きを記録している間 (``clip(_:)``) は使わない。型板には三角形の塗りを描く (距離関数の縁は
    /// 型板に描けない)。
    func formAllowed(fills: Bool) -> Bool {
        currentShader == nil && !(fills && style.hasFill && style.picture != nil) && clipRecorder == nil
    }

    /// 基本図形を溜める側へ移る。**開いている平面の列・立体の列はここで閉じる**
    /// (呼び出し順どおりに重ねる — ``beginFlat()`` と対)。
    ///
    /// 列に入る置き場所が上限 (``instanceCapacity``) に達したら閉じて開き直す。
    /// 描く回数が増えるだけで、絵は 1 ビットも変わらない。
    ///
    /// **塗り / 輪郭の有無が変わっても閉じる。** 断片は有無で特化してあるので、
    /// 組ごとにパイプラインが違う ([#771])。寸法違い・種別違い・色違い・変換違いは
    /// 今までどおり 1 列に並ぶ — 切れるのは「塗りを持つ図形」と「持たない図形 (線と点)」
    /// の境目だけで、これは #424 の畳みが `hasFill` / `hasStroke` を鍵に含めていた
    /// 頃と同じ粒度である。
    ///
    /// 描く画素で 1 画素より細い塗りを含みうる図形 (`thinFill`) は、列を切らずに列の旗へ
    /// 足す (``OpenForm/hasThinFill``)。
    ///
    /// [#771]: https://github.com/mokume-metal/mokume/issues/771
    func beginForm(flags: UInt32, thinFill: Bool, obliqueEdge: Bool, view: FlatView? = nil) {
        // 列の行列が変わるなら閉じる (#3830)。保持した形は置き場所の変換と合わせた置き方を渡す
        enterFlatView((view ?? currentFlatView).clip)
        if openSource != .form {
            closeBatch()
            openSource = .form
        }
        if let open = openForm,
            (open.flags != flags && !open.trianglesOnly) || isBatchFull(formInstances.count, since: open.instanceStart)
        {
            closeBatch()
        }
        if openForm == nil {
            openForm = OpenForm(instanceStart: formInstances.count, flags: flags)
        } else if openForm?.trianglesOnly == true {
            openForm?.flags = flags
            openForm?.trianglesOnly = false
        }
        if thinFill { openForm?.hasThinFill = true }
        if obliqueEdge { openForm?.hasObliqueEdge = true }
    }

    /// 置いた平面の三角形を基本図形の列へ積む側へ移る (#2533 の案 2・試作)。塗り / 輪郭の旗では列を切らない。
    func beginFormTriangle(view: FlatView) {
        enterFlatView(view.clip)
        if openSource != .form {
            closeBatch()
            openSource = .form
        }
        if let open = openForm, isBatchFull(formInstances.count, since: open.instanceStart) { closeBatch() }
        if openForm == nil {
            openForm = OpenForm(instanceStart: formInstances.count, flags: FormInstance.fillsFlag)
            openForm?.trianglesOnly = true
        }
    }

    /// 開いている基本図形の列を閉じる。
    ///
    /// 光も材質も周囲も効かない (平面は光を受けない)。読む面も無いが、区間の形を
    /// 保持した形と揃えるため `texture` にはいまの面を入れておく。
    ///
    /// **塗りは常に組み込みのもの。** この経路へ来られるのは断片が効いていない図形だけで
    /// (``formAllowed(fills:)``)、描くのも基本図形専用のパイプラインである。
    ///
    /// **光・材質・周囲は既定を置く — 断片が受け取らないからである。** 基本図形の断片
    /// (`Shapes.metal` の `mokume_formFragment`) の引数は混ぜ方と置き場所と下地だけで、
    /// 平面・立体が使う `MOKUME_SHAPE_PARAMS` (`Common.metal`) にある光 (buffer 6) ・
    /// 材質 (8) ・周囲 (9) を持たない。だから平面の列との差は写し忘れではない。
    func closeFormBatch() {
        guard let open = openForm else { return }
        openForm = nil
        let count = formInstances.count - open.instanceStart
        guard count > 0 else { return }
        batches.append(
            Batch(
                run: Shape.Run(
                    mode: style.blendMode, texture: currentTexture,
                    paint: .builtIn,
                    source: .form, start: open.instanceStart, count: count,
                    indexStart: 0, indexCount: 0, viewportClips: recordingViewportClips),
                clip: style.clip,
                clipShape: style.clipShape,
                // 列を開いたときの行列 (素の場合は面の座標へ落とす行列・``enterFlatView(_:)``・#3830)
                matrix: openFlatClip ?? projection,
                lightRange: 0..<0,
                material: .default,
                viewer: SIMD4(0, 0, -1, 0),
                view: matrix_identity_float4x4,
                surroundings: .none,
                // 断片は揺らぎを引かない (組み込みの塗りだけ) が、列の値は揃えて閉じた時点のものを持つ
                noise: noiseSettings,
                castsShadow: false,
                instanceStart: open.instanceStart,
                instanceCount: count,
                formFlags: open.flags | (open.hasThinFill ? FormInstance.thinFillsFlag : 0)
                    | (open.hasObliqueEdge ? FormInstance.obliqueEdgesFlag : 0)))
    }

    /// 基本図形を 1 つ置く。
    ///
    /// - Parameters:
    ///   - center: 形の中心 (変換を掛ける前の座標)。
    ///   - half: 半幅・半高 (楕円は半径。線は半分の長さと 0)。
    ///   - axis: 形自身の横軸の向き (長さ 1)。線だけが線の向きを渡す。
    ///   - arc: 扇形の開始角と掃引。
    ///   - arcClosure: 扇形の閉じ方 (``FormInstance/ArcClosure``・#2428)。扇形以外では読まない。
    ///   - fills: この形が塗りを持ちうるか (線と点は持たない)。
    ///   - cornerRadius: 矩形の角の半径 (形自身の座標。半幅・半高の小さいほう以下に締めてある・
    ///     #2757)。矩形以外と、角を丸めない矩形は 0。
    ///   - cap: 端の形。渡さなければいまの設定。点は孤立した端として `square` を `project` に読み替える。
    ///   - strokes: 輪郭を引くか。偽なら、いまの設定が輪郭を引くときも塗りだけを置く。破線の図形が、
    ///     塗りをここで置き、輪郭は破線の片で引くのに使う (``appendDashedForm(_:center:half:arc:arcClosure:cornerRadius:outline:)``・#2835)。
    func appendForm(
        _ kind: FormInstance.Kind, center: SIMD2<Float>, half: SIMD2<Float>,
        axis: SIMD2<Float> = SIMD2(1, 0), arc: SIMD2<Float> = .zero,
        arcClosure: FormInstance.ArcClosure = .pie,
        fills: Bool, cap: StrokeCap? = nil, cornerRadius: Float = 0, strokes: Bool = true
    ) {
        // 区間の外では置かない (``Canvas/canPlace``・#1672)
        guard canPlace else { return warnOutsideFrame(.placing) }
        // **色は `Optional` にしない。** 持つかどうかは旗で渡す (``FormInstance/init``)
        let drawsFill = fills && style.hasFill
        let drawsStroke = strokes && style.hasStroke && style.strokeWeight > 0
        guard drawsFill || drawsStroke else { return }

        // いまの変換の 2x2 に、形自身の横軸の向きを掛ける (線以外は単位)
        let columns = flatTransform.matrix.columns
        let c0 = SIMD2(columns.0.x, columns.0.y)
        let c1 = SIMD2(columns.1.x, columns.1.y)
        let x = c0 * axis.x + c1 * axis.y
        let y = c0 * (-axis.y) + c1 * axis.x
        let instance = FormInstance(
            kind: kind, linear: SIMD4(x.x, x.y, y.x, y.y),
            offset: flatTransform.placed(x: center.x, y: center.y), half: half, arc: arc,
            arcClosure: arcClosure, halfWeight: style.strokeWeight / 2, cornerRadius: cornerRadius,
            fill: style.fill.components, stroke: style.stroke.components,
            fills: drawsFill, strokes: drawsStroke,
            cap: cap ?? style.strokeCap, join: style.strokeJoin)
        // 数でない値・潰れた変換は置かない。三角形のときも面積が無くて何も出なかった
        guard instance.isPlaceable, half.x.isFinite, half.y.isFinite,
            style.strokeWeight.isFinite, arc.x.isFinite, arc.y.isFinite
        else { return }

        // ベクターへ書くなら、割る前の形をここで控える (控えるのは観測で、描く道は変えない・#3139)
        if let sink = vectorSink() {
            recordVectorForm(
                sink, kind: kind, center: center, half: half, axis: axis, arc: arc,
                arcClosure: arcClosure, cornerRadius: cornerRadius, fills: drawsFill,
                strokes: drawsStroke, cap: cap ?? style.strokeCap)
        }

        // 細い塗りと、輪郭の帯の細い穴 (#2186) は同じ旗に乗る (``FormInstance/thinFillsFlag``)
        beginForm(
            flags: instance.meta.w,
            thinFill: instance.mayHaveThinPart(unitsPerDrawnPixel: unitsPerDrawnPixel),
            obliqueEdge: instance.mayHaveObliqueEdge(unitsPerDrawnPixel: unitsPerDrawnPixel))
        formInstances.append(instance)
    }

    /// 基本図形の幾何だけを、保持する形の記録へ足す。**何も描かない** (``Shape/geometryForms``・#2428)。
    ///
    /// 描く経路が置き場所を足さない (三角形の経路・塗りを止めた破線の輪郭) 円弧が、記録の間だけ呼ぶ。
    /// 外接を閉じ方の幾何から求めるための置き場所で、描く旗 (塗り・輪郭) は持たない。引数は ``appendForm`` と同じ。
    func noteGeometryForm(
        _ kind: FormInstance.Kind, center: SIMD2<Float>, half: SIMD2<Float>, arc: SIMD2<Float>,
        arcClosure: FormInstance.ArcClosure
    ) {
        guard recordingShape else { return }
        let columns = flatTransform.matrix.columns
        let instance = FormInstance(
            kind: kind, linear: SIMD4(columns.0.x, columns.0.y, columns.1.x, columns.1.y),
            offset: flatTransform.placed(x: center.x, y: center.y), half: half, arc: arc,
            arcClosure: arcClosure, halfWeight: 0, fill: .zero, stroke: .zero, fills: false,
            strokes: false, cap: style.strokeCap, join: style.strokeJoin)
        guard instance.isPlaceable, half.x.isFinite, half.y.isFinite, arc.x.isFinite, arc.y.isFinite
        else { return }
        recordedGeometryForms.append(instance)
    }

    /// 基本図形を ``appendForm`` が置くか。**画面が置かない図形 (潰れた・桁あふれした変換・数でない寸法) を、画面を通らずに
    /// ベクターへ控える口 (破線の輪郭) が、画面と同じ関門で見るのに使う** (#3350)。判定は ``appendForm`` と同じ式。
    func formIsPlaceable(
        center: SIMD2<Float>, half: SIMD2<Float>, axis: SIMD2<Float> = SIMD2(1, 0), arc: SIMD2<Float> = .zero
    ) -> Bool {
        let columns = flatTransform.matrix.columns
        let c0 = SIMD2(columns.0.x, columns.0.y)
        let c1 = SIMD2(columns.1.x, columns.1.y)
        let x = c0 * axis.x + c1 * axis.y
        let y = c0 * (-axis.y) + c1 * axis.x
        return FormInstance.isPlaceable(
            linear: SIMD4(x.x, x.y, y.x, y.y), offset: flatTransform.placed(x: center.x, y: center.y))
            && half.x.isFinite && half.y.isFinite && style.strokeWeight.isFinite && arc.x.isFinite
            && arc.y.isFinite
    }

    /// 線を基本図形として置く。長さが 0 でも端の形ぶんは出る (点と同じ規則)。
    func appendLineForm(_ a: SIMD2<Float>, _ b: SIMD2<Float>) {
        let delta = b - a
        let length = (delta.x * delta.x + delta.y * delta.y).squareRoot()
        guard length.isFinite else { return }
        // 長さちょうどで切る端は、長さ 0 の線では何も描かない (三角形のときと同じ)
        if length == 0, style.strokeCap == .square { return }
        let axis = length > 0 ? delta / length : SIMD2(1, 0)
        appendForm(
            .line, center: (a + b) / 2, half: SIMD2(length / 2, 0), axis: axis, fills: false)
    }

    /// 点を基本図形として置く。大きさは線の太さ、形は端の形が決める。
    ///
    /// 孤立した端なので、長さちょうどで切る形 (`square`) も正方形として出る
    /// (``StrokeCap/square`` の「線の長さちょうど」は線が無いと決まらない)。
    func appendPointForm(_ point: SIMD2<Float>) {
        appendForm(
            .line, center: point, half: .zero, fills: false,
            cap: style.strokeCap == .round ? .round : .project)
    }
}
