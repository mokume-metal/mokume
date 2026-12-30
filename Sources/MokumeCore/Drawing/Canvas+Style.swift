// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT
//
// 描く状態を書き換える口と、その状態で列を閉じる仕組み。

import Metal
import simd

extension Canvas {

    public func fill(_ color: Color) {
        // 数でない成分・無限の成分は、塗りを変えずに断る。数の形と同じ鍵で言う (#1706)
        guard color.isFinite else { return warnNotANumberColor(.fill) }
        // 勾配で塗っていれば、色に替わる前に列を閉じる (``setGradient(_:)``)
        setGradient(nil)
        style.fill = color
        style.hasFill = true
        syncGradientShader()
    }

    /// 図形の内側を塗らない。
    public func noFill() {
        // 勾配で塗っている列は、塗らない設定に替わる前に閉じる。勾配は覚えておく
        if paintsWithGradient { closeBatch() }
        style.hasFill = false
        syncGradientShader()
    }

    public func stroke(_ color: Color) {
        guard color.isFinite else { return warnNotANumberColor(.stroke) }
        style.stroke = color
        style.hasStroke = true
    }

    /// 線を引かない。図形の輪郭も出なくなる。
    public func noStroke() { style.hasStroke = false }

    public func strokeWeight(_ weight: some ScalarConvertible) {
        let weight = weight.asFloat
        // 負の太さ・数でない値・無限は 0 にして、1 度知らせる (#1698)。`>=` は NaN も弾く。
        // 無限を通すと、形の経路 (`appendForm`) が形ごと黙って捨て、塗りも出ない (#1698 の
        // 反証 5)。字の大きさ (`textMeasure`) が無限を 0 にするのと揃える
        guard weight >= 0, weight.isFinite else {
            warnRounded(
                .badStrokeWeight, "strokeWeight", "the weight", takes: "a finite value of 0 or more",
                passed: weight, used: 0)
            style.strokeWeight = 0
            return
        }
        style.strokeWeight = weight
    }

    // 溜めている列をその場で閉じる (混ぜ方と同じ理由)。
    //
    // 面の外へ出た指定を面の内側へ収めるのは、この世代の GPU が範囲外の切り抜きを
    // 受け取ると検証で落ちるためである。指定をそのまま渡さない。
    //
    // **矩形は出す画素の小数のまま覚える** ([#1641])。画素へ丸めるのは描く画素が決まる
    // 所 (``scissor(_:)``) の 1 か所だけで、ここで整数へ切り捨てると、細かさ 1 では左右とも
    // 左へ寄り、細かさ 1 未満では丸めが 2 段に重なる。
    //
    // [#1641]: https://github.com/mokume-metal/mokume/issues/1641
    public func clip(_ a: some ScalarConvertible, _ b: some ScalarConvertible, _ c: some ScalarConvertible, _ d: some ScalarConvertible) {
        placeClip(a.asFloat, b.asFloat, c.asFloat, d.asFloat, boxMode: nil)
    }

    /// 矩形の切り抜きを `Rect` で決める。``rectMode(_:)`` が既定 (`.corner`) のときの
    /// ``clip(_:_:_:_:)`` に `rect` の左上と幅・高さを渡すのと同じ。**``rectMode(_:)`` に従わない** —
    /// `Rect` は左上で置く値なので、値のとおり左上から読む (#3784)。
    public func clip(_ rect: Rect) {
        placeClip(rect.left, rect.top, rect.width, rect.height, boxMode: .corner)
    }

    /// 矩形の切り抜きを置く。`boxMode` が `nil` なら 4 つの数を ``rectMode(_:)`` で読む。
    private func placeClip(_ a: Float, _ b: Float, _ c: Float, _ d: Float, boxMode: ShapeMode?) {
        // **切り抜きはフレームを越えない** (ADR-0021 決定 4)。描画先の座標で効き、形に焼き付か
        // ないので、形の組み立ての中ではフレームの中でも断る (同 決定 4 の追補・#1529)。値の
        // 検めより先に断る。形の切り抜きの閉包の中では、閉包の中だと分かる文面で言う
        if clipRecorder != nil { return refuseInsideClip(.nested) }
        guard admits(.clip) else { return }
        // 数でない値・無限は、収めた先が決まらない。切り抜きを触らずに返す
        // (ADR-0020 決定 5 の「安全な既定へ倒す」・他の入口と同じ倒し方)
        guard a.isFinite, b.isFinite, c.isFinite, d.isFinite else { return warnBadClipOnce() }
        let box = Self.resolveBox(a, b, c, d, mode: boxMode ?? style.rectMode)
        // **矩形は呼んだ時点の変換で面へ写す** ([#2721])。手本 (Processing) の既定の描き手は、切り抜きを
        // 今の変換の下の座標で読む。面に沿わない変換 (回転・剪断) は、写した 4 つの角を囲む面に沿った矩形を
        // scissor に置き、回した矩形そのものを型板の 1 段に置く ([#2431])。角を取って最小・最大を取るので、幅や高さが負の
        // 矩形・鏡映しの変換は裏返して読まれる (手本が負の幅・高さを裏返して読むのと同じ)
        //
        // [#2721]: https://github.com/mokume-metal/mokume/issues/2721
        let (rawLeft, rawTop) = (box.x, box.y)
        let (rawRight, rawBottom) = (box.x + box.width, box.y + box.height)
        // 読み方を解く算術は、有限の指定でも数でない値になりうる (`rectMode(.radius)` の `-∞ + ∞`)。
        // 収める先が決まらないので、数でない指定と同じに切り抜きを触らずに返す
        guard !rawLeft.isNaN, !rawTop.isNaN, !rawRight.isNaN, !rawBottom.isNaN else {
            return warnOnce(
                .clipNotResolvable,
                "clip(): the four numbers resolve to a rectangle with an edge that is not a number "
                    + "under the current rectMode (an overflow such as -infinity + infinity), so the "
                    + "clip was left as it was")
        }
        // **端は有限の大きな値へ収めてから変換を通す。** 溢れた端 (`±∞`) は、変換の行列の 0 との積が
        // 数でない値 (`0 * ∞`) になり、収める先が決まらなくなる。収める値 (1e18) は面より桁違いに大きいので、
        // 面に沿った変換の下では収めても同じ面の外にある。回転・剪断・大きな縮小の下では、収めた端の写る先が
        // 本物の端と同じとは限らないが、面を覆う矩形は覆ったままになる (無限大の矩形は面全体を通す)
        let limit: Float = 1e18
        let left = min(max(rawLeft, -limit), limit)
        let top = min(max(rawTop, -limit), limit)
        let right = min(max(rawRight, -limit), limit)
        let bottom = min(max(rawBottom, -limit), limit)
        noteTransformRead()
        var (xx, xy, yx, yy) = (
            transform.matrix.columns.0.x, transform.matrix.columns.1.x,
            transform.matrix.columns.0.y, transform.matrix.columns.1.y
        )
        let (shiftX, shiftY) = (transform.matrix.columns.3.x, transform.matrix.columns.3.y)
        // 面に沿った変換 (平行移動・拡大・鏡映し・90 度刻みの回転) かを、**軸の像ごと**に行列の成分で見る。
        // 許すのは、面に沿う変換を `Float` で作ったときに出る丸めだけ: 軸の像の小さい成分が、大きい成分の
        // 4 ulp (`4 * Float.ulpOfOne` ≒ 4.8e-7) 以下。`rotate(.pi / 2)` の `cos` は `-4.4e-8` で、この内に収まる。
        // 倍率の比が大きい非一様の変換でも、列ごとに見るので許容が緩まない (`[[1000, 0.001], [0, 1]]` の剪断は
        // 0.001 ≫ 4.8e-7 で、面に沿わない)。これより大きい成分は本物の回転・剪断で、面から遠い矩形では座標の
        // ずれになるので、0 にせず、下で回した矩形の段 (ステンシル) を置いて切る
        // 面に沿うなら、丸めのぶんの成分を 0 にして写す — 縁が画素の中心に乗る矩形を 90 度回しても、
        // 丸めで縁の 1 列が落ちない
        // (行列に有限でない成分があるときは、列ごとの比が無限の許容にならず、成分を 0 に潰さない。写した角が
        // 有限でなくなるので、下の検めが変換の溢れとして断る)
        let tolerance = 4 * Float.ulpOfOne
        let diagonal = abs(yx) <= tolerance * abs(xx) && abs(xy) <= tolerance * abs(yy)
        let anti = abs(xx) <= tolerance * abs(yx) && abs(yy) <= tolerance * abs(xy)
        if diagonal {
            (xy, yx) = (0, 0)
        } else if anti {
            (xx, yy) = (0, 0)
        }
        // 4 つの角を写す。配列も閉包も作らない (毎フレーム何度も呼ばれる)
        let (p0x, p0y) = (xx * left + xy * top + shiftX, yx * left + yy * top + shiftY)
        let (p1x, p1y) = (xx * right + xy * top + shiftX, yx * right + yy * top + shiftY)
        let (p2x, p2y) = (xx * right + xy * bottom + shiftX, yx * right + yy * bottom + shiftY)
        let (p3x, p3y) = (xx * left + xy * bottom + shiftX, yx * left + yy * bottom + shiftY)
        guard p0x.isFinite, p0y.isFinite, p1x.isFinite, p1y.isFinite, p2x.isFinite, p2y.isFinite,
            p3x.isFinite, p3y.isFinite
        else { return warnClipTransformOverflowOnce() }
        let minX = min(min(p0x, p1x), min(p2x, p3x))
        var maxX = max(max(p0x, p1x), max(p2x, p3x))
        let minY = min(min(p0y, p1y), min(p2y, p3y))
        var maxY = max(max(p0y, p1y), max(p2y, p3y))
        // 幅か高さが 0 の矩形は空のままにする。回した後の囲む矩形は 0 でなくなるが、変換の無いときに
        // 空の切り抜きが、回すと線の太さを持つ切り抜きになってはいけない
        if rawLeft == rawRight { maxX = minX }
        if rawTop == rawBottom { maxY = minY }
        // **`Float` のまま面の内へ収める。** 画素へ丸めるのは ``scissor(_:)`` で、そこでは
        // 面の内の値しか `Int` にしない (`Int(_:Float)` は面より桁違いに大きい値でトラップする・
        // [#1302])。入力が有限でも、読み方を解く算術 (`c * 2`) は ±∞ へ溢れうる
        //
        // [#1302]: https://github.com/mokume-metal/mokume/issues/1302
        let clipLeft = min(max(0, minX), width)
        let clipTop = min(max(0, minY), height)
        let clipRight = min(max(clipLeft, maxX), width)
        let clipBottom = min(max(clipTop, maxY), height)
        let clip = ClipRect(left: clipLeft, top: clipTop, right: clipRight, bottom: clipBottom)
        // **回した・剪断した矩形は、型板の 1 段で切る** ([#2431])。scissor は囲む矩形のまま残し、型板が回した
        // 矩形の外を落とす。矩形の `clip()` は置き換えなので、形の切り抜きの段も外す (面に沿う矩形では空にする)。
        // 幅か高さが 0 の矩形は scissor が空なので、段を置かない
        //
        // [#2431]: https://github.com/mokume-metal/mokume/issues/2431
        let rotated: ClipLayers? =
            diagonal || anti || rawLeft == rawRight || rawTop == rawBottom
            ? nil
            : Self.rectangleClipLayers(
                SIMD2(p0x, p0y), SIMD2(p1x, p1y), SIMD2(p2x, p2y), SIMD2(p3x, p3y))
        // **正規化まで済ませた後で、効く切り抜きが変わるときだけ閉じる** (#2789)。列が持つのは閉じた
        // 時点の切り抜きなので、ビット列まで同じなら閉じても閉じなくても列の中身は同じになる
        if let current = style.clip, current.isBitwiseEqual(to: clip), style.clipShape == nil, rotated == nil {
            return
        }
        closeBatch()
        style.clip = clip
        style.clipShape = rotated
    }

    public func noClip() {
        // 切り抜きの無いフレームの外でも言う。フレームの外では何も変えない口も、書いた
        // ことを知らせる (変換の `resetMatrix()` / `popMatrix()` と同じ扱い・#970)
        if clipRecorder != nil { return refuseInsideClip(.nested) }
        guard admits(.clip) else { return }
        guard style.clip != nil || style.clipShape != nil else { return }
        closeBatch()
        style.clip = nil
        style.clipShape = nil
    }

    /// 収めようのない切り抜きを、初回だけ知らせる。
    ///
    /// 毎フレーム起きうるので繰り返さない (``Diagnostics/warn(_:)`` の但し書き)。
    private func warnBadClipOnce() {
        warnOnce(
            .badClip,
            "clip(): got a coordinate that is not a number, or an infinite one, so the clip was "
                + "left as it was")
    }

    /// 渡された数は有限でも、いまの変換が矩形を数でない値・無限へ運んだ。
    ///
    /// **``warnBadClipOnce()`` とは鍵を分ける。** あちらは渡した数を直す話で、こちらは変換 (倍率が大きすぎる・
    /// 行列が溢れている) を直す話である。同じ鍵だと、先に出た文面が後の原因を隠す。
    private func warnClipTransformOverflowOnce() {
        warnOnce(
            .clipTransformOverflow,
            "clip(): the current transform carries the rectangle to a value that is not a number, "
                + "or an infinite one, so the clip was left as it was")
    }

    /// 描くものを、下にある絵とどう混ぜるか。
    ///
    /// **溜めているキューをその場で閉じる。** 既に置いた図形が後の混ぜ方で描かれないように
    /// するためで、閉じ忘れは「設定を変えたときだけ絵が崩れる」形で現れる。
    public func blendMode(_ mode: BlendMode) {
        guard mode != style.blendMode else { return }
        closeBatch()
        style.blendMode = mode
    }

    /// 描き切りが描く位置をどれだけ揺らすか (描く先の画素・[#1913])。**列を落とす行列は、どれも
    /// この 1 つの規則で揺らす** (``jittered(_:drawingInFrame:)``)。
    ///
    /// 選ぶのは、**描く先に既にある絵と同じ揺らし**である。描く先の絵は、それを最初に出す先へ広げる
    /// 拡大が同じ揺らしを戻すので、その時点で揃う。
    ///
    /// - フレームの描き切り (フレームの中の途中の描き切りと、フレームの終わりの描き切り): このフレームで
    ///   描く絵と同じ、次に広げるフレームの揺らし。フレームの終わりの拡大が ``UpscaleStage/jitterInSource``
    ///   で戻す。フレームの中で 1 度でも描き切った後の追い付き (置く口・出す先を読む口) も同じ揺らしを
    ///   戻す ([#2103])
    /// - フレームの外の描き切り (`setup()` と止まっている間のコールバックで描き切らせる): 描く先に残る
    ///   最後のフレームの絵と同じ、最後に広げたフレームの揺らし。追い付き
    ///   (``catchUpOutput(writingBackPixels:)``) が ``UpscaleStage/lastJitterInSource`` で戻す。描く先の上
    ///   では最後のフレームに描いた絵とまったく同じ絵になるので、効果の前の控え (同じ列・同じ値で描く) と
    ///   奥行き (同じ描き切りが書く) も含めて、以後は最後のフレームの絵と同じに扱われる
    ///
    /// **代償 (時間方向がもともと負うもの):** 次に描くフレームの終わりの拡大は、描く先の全体を次の揺らし
    /// で戻し、履歴を位置で合わせ直さない (`kEffectAccumulate`)。だから塗り直さないスケッチでは、描く先に
    /// 残った絵は次のフレームで揺らしの差 (最大で描く画素 1 個弱) だけずれて混ざる。フレームの外で
    /// 描き切らせた図形も、前のフレームに描いた絵と一緒に同じだけずれる (追い付きが走らずに次のフレームへ
    /// 進む形 — 同じコールバックで `redraw()` を呼ぶ — でも同じ)。
    ///
    /// **列を閉じる時点ではなく、描き切る時点で選ぶ。** 止まっている間に置いて閉じた列 (混ぜ方の
    /// 切り替えで閉じる) も、描き切らせなければ次のフレームの描き切りで描かれ、そのフレームの揺らしで
    /// 戻される。閉じる時点の状態で選ぶと、こちらがずれる。
    ///
    /// 空間方向では揺らさない (``UpscaleStage/jitter`` が 0)。まだ 1 枚も広げていなければ、2 つは
    /// 同じである。
    ///
    /// [#1913]: https://github.com/mokume-metal/mokume/issues/1913
    /// [#2103]: https://github.com/mokume-metal/mokume/issues/2103
    func jitter(drawingInFrame: Bool) -> SIMD2<Float> {
        guard let stage = upscaleStage else { return .zero }
        return drawingInFrame ? stage.jitter : stage.lastJitter
    }

    /// 落とす行列に、描き切りの揺らし (``jitter(drawingInFrame:)``) を足す。**描き切りが列ごとの値を
    /// 置くときに足す** — 列 (`Batch.matrix`) には揺らす前の行列を持たせる。
    ///
    /// **見るビューポートではなく行列を動かす。** ビューポートの原点は画素の単位へ丸められる (実測) ので、
    /// 画素の内側を揺らせない。行列なら切り取りの立方体の上で足せる。
    ///
    /// 足すのは切り取りの立方体の座標なので、割る前の高さぶんを掛けて足す — 立体は
    /// 遠いほど `w` が大きく、定数を足すと奥ほど揺れなくなる。
    func jittered(_ matrix: simd_float4x4, drawingInFrame: Bool) -> simd_float4x4 {
        let offset = jitter(drawingInFrame: drawingInFrame)
        guard offset != .zero else { return matrix }
        var shift = matrix_identity_float4x4
        shift.columns.3.x = offset.x * 2 / Float(pixelWidth)
        // 縦は落とす行列が向きを裏返しているので、面の下向きは立方体の上では逆になる
        shift.columns.3.y = -offset.y * 2 / Float(pixelHeight)
        return shift * matrix
    }

    /// 切り抜きを、実際に刻む画素へ写す ([#1641])。
    ///
    /// **画素の中心が矩形の内 (縁の上を含む) にある画素を通す。** 覆う割合が半分以上の画素を
    /// 通すことに当たり、同じ矩形の `rect` を 50% で白黒にした形と一致する (ADR-0039 決定 1)。
    /// ちょうど半分の画素は通す側に倒す — 同じ矩形の切り抜きが、その矩形の縁を削らない。
    ///
    /// 切り抜きは利用者が出す細かさの座標で指定するので、描く画素へは ``unitsPerDrawnPixel``
    /// で写してから同じ規則で丸める。**細かさ 1 未満では描く画素の格子でしか切れない**ので、
    /// 縁のずれは描く画素の半分 (細かさ 0.5 で出す画素 1 つ) まで残る。
    ///
    /// **丸めたあとで面の内側へ収める** — この世代の GPU は範囲外の切り抜きを受け取ると
    /// 検証で落ちる。幅か高さが 0 の矩形は、縁の上の画素も通さない。
    ///
    /// [#1641]: https://github.com/mokume-metal/mokume/issues/1641
    func scissor(_ clip: ClipRect?) -> MTLScissorRect {
        guard let clip else {
            return MTLScissorRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        }
        let drawnPerOutput = 1 / unitsPerDrawnPixel
        /// 中心が `[low, high]` に入る画素の範囲 (端は含まない上限)。値は面の内に収めてあるので、
        /// 描く画素へ写しても `Int` に収まる
        func span(_ low: Float, _ high: Float, scale: Float, limit: Int) -> (start: Int, end: Int) {
            guard high > low else { return (0, 0) }
            let start = min(max(0, Int((low * scale - 0.5).rounded(.up))), limit)
            let end = min(max(start, Int((high * scale - 0.5).rounded(.down)) + 1), limit)
            return (start, end)
        }
        let (left, right) = span(clip.left, clip.right, scale: drawnPerOutput.x, limit: pixelWidth)
        let (top, bottom) = span(clip.top, clip.bottom, scale: drawnPerOutput.y, limit: pixelHeight)
        return MTLScissorRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// 切り抜きの矩形。**出す画素の小数のまま**、面の内へ収めて覚える ([#1641])。画素へ
    /// 丸めるのは ``scissor(_:)`` だけである。
    ///
    /// [#1641]: https://github.com/mokume-metal/mokume/issues/1641
    struct ClipRect: Equatable {
        var left: Float
        var top: Float
        var right: Float
        var bottom: Float
    }

    /// 溜めている頂点を、いまの混ぜ方の列として閉じる。
    ///
    /// 位置は**その並びの中で**数える。平面と立体は別の並びに溜まるので、それぞれの
    /// 最後の列の終わりが次の列の始まりになる。
    func closeBatch() {
        // 先送りした四角の列は、閉じる (#2446)。閉じる列が無くても下ろす
        deferredRunOpen = false
        // 細い線を広げた頂点の印は、閉じた列が持っていく (#1637)。閉じる列が無くても下ろす
        defer { openBatchHasThinCoverage = false }
        defer { openFlatContent = [] }
        defer { openBatchGlyphColored = nil }
        // **`switch` で振る。** `if` 連鎖だと `VertexSource` にケースが増えた日、
        // ここだけ黙って平面の経路へ落ちる (他の 5 箇所は `switch` なので止まる)
        switch openSource {
        case .solid: return closeSolidBatch()
        case .form: return closeFormBatch()
        case .flat: break
        }
        // **雛形は列と一緒に閉じる。** 開いたままにすると、次に来た同じ形が「もう閉じた
        // 列の頂点」を指す置き場所を足してしまう
        let template = openFlat
        openFlat = nil
        // **線の区間は閉じる列が持っていく** (#3579)。図形の途中で閉じたら、ここまでを区間にして、続きは
        // 次の列で数える
        if let figure = flatStrokeFigure {
            if figure.stenciled { noteFlatStrokeSection(from: figure.start) }
            flatStrokeFigure?.start = vertices.count
        }
        let sections = flatStrokeStencilSections
        flatStrokeStencilSections.removeAll(keepingCapacity: true)
        let start = openFlatRunStart
        let count = vertices.count - start
        guard count > 0 else { return }
        batches.append(
            Batch(
                run: Shape.Run(
                    mode: style.blendMode, texture: currentTexture,
                    paint: effectivePaint,
                    source: .flat, start: start, count: count, indexStart: 0, indexCount: 0,
                    viewportClips: recordingViewportClips, flatContent: openFlatContent),
                clip: style.clip,
                clipShape: style.clipShape,
                // ここへ来るのは平面だけ (上の `switch` が他を返している)。**列を開いたときの行列を持つ** —
                // 素の場合は面の座標へ落とす行列、視点を決めた・奥行きのある変換の下では視点の行列を通す
                // (``enterFlatView(_:)``・#3830)。平面は光を受けない — 立体の側は `closeSolidBatch` が
                // 視点行列と閉じた時点の光を持って閉じる
                matrix: openFlatClip ?? projection,
                lightRange: 0..<0,
                material: .default,
                viewer: SIMD4(0, 0, -1, 0),
                // 平面は面の向きを持たない (断片へは 0 が届く) ので、移す行列は効かない
                view: matrix_identity_float4x4,
                surroundings: bakeSurroundings(),
                noise: noiseSettings,
                castsShadow: false,
                // 畳んでいない列は、何も動かさない置き場所 (添字 0) を 1 つ通る
                instanceStart: template?.instanceStart ?? 0,
                instanceCount: template.map { flatInstances.count - $0.instanceStart } ?? 1,
                strokeStart: template?.strokeStart ?? .max))
        batches[batches.count - 1].thinCoverage = openBatchHasThinCoverage
        batches[batches.count - 1].strokeStencilSections = sections
        // 細い塗りの雛形の列は、塗りの頂点を頂点段で組む (#2208)
        if let template, template.key.thinFillCapacity > 0 {
            batches[batches.count - 1].thinFillExpands = true
            batches[batches.count - 1].thinFillStart = template.thinFillStart
        }
        // 貼る絵のある雛形の塗りは、読み取り位置を置き場所ごとに箱から作る (#3555)
        if let template { batches[batches.count - 1].fillBox = template.fillBox }
        // 細い輪郭を頂点段で広げ直す雛形 (#3733)
        if let template { batches[batches.count - 1].thinStrokeParams = template.thinStrokeParams }
        // 特化できる列か (面を読まない・色を補間しない) は、ここで 1 度だけ決める。細い線の被覆は移した後
        batches[batches.count - 1].flatVariant = flatVariantKey(of: batches[batches.count - 1])
    }

    /// この平面の列を描く、特化したパイプラインの鍵 (#4405)。特化できる列でなければ `nil`。
    ///
    /// 対象は組み込みの塗りだけである。利用者の断片は面も色も自分で読むので外す。
    ///
    /// - **面を読まない**: 絵や字を読む頂点を積んでいない列と、読む面が白い 1×1 の列。面が返すのは白だけで、掛けても
    ///   色は変わらない
    /// - **色を補間しない**: どの三角形も 3 頂点が同じ色の列。補間しても頂点の値のままである。縁を滑らかにするときだけ外す。
    ///   1 標本では画素の中心の補間で済み、外すとかえって遅い
    ///
    /// **列の選び方は既定の組と同じ** (``ShapePipeline/BlendStates/Column/init(drawing:)``)。
    private func flatVariantKey(of batch: Batch) -> ShapePipeline.FlatVariantKey? {
        guard batch.source == .flat, batch.run.paint.shader == nil else { return nil }
        let content = batch.run.flatContent
        let readsWhite = specializesWhiteFlats && (!content.contains(.readsPicture) || readsBlankPicture)
        let uniformColor = specializesUniformFlats && isSmooth && !content.contains(.variesColor)
        guard readsWhite || uniformColor else { return nil }
        return ShapePipeline.FlatVariantKey(
            readsWhite: readsWhite, uniformColor: uniformColor, column: .init(drawing: batch))
    }

    /// 開いている平面の列が始まる頂点の番号 (最後に閉じた平面の列の終わり)。
    var openFlatRunStart: Int {
        // 後ろから探す。閉包を標準ライブラリへ渡すと、列ごとに隔離の実行時検査を払う (#1779)
        for batch in batches.reversed() where batch.source == .flat {
            return batch.run.start + batch.run.count
        }
        return 0
    }

    /// 断片へ渡す面を、いま列に写し取る ([#407](https://github.com/mokume-metal/mokume/issues/407))。
    ///
    /// 並びは宣言と同じ名前順。**置いた記録はここでは取らない** — 塗りを比べるだけの読み
    /// (``usePaint(_:)``) もここを通るので、取ると置いていない描き場所まで記録が残る。記録は
    /// 図形を積む口 (``notePaintPlacement()``) が取る。
    private func snapshotSurfaces() -> [HeldTexture] {
        guard let shader = currentShader, !shader.surfaces.isEmpty else { return [] }
        return shader.orderedSurfaces.map { $0.held(reading: self) }
    }

    /// いま生きている状態 (``shader(_:)`` / ``numbers(_:)``) から作る塗り。
    private var livePaint: Shape.Paint {
        // 勾配の断片は、値をいまの勾配から出す (``gradientValues``)
        Shape.Paint(
            shader: currentShader, values: gradientValues ?? currentShader?.packedValues ?? [],
            surfaces: snapshotSurfaces(), numbers: currentNumbers,
            namedNumbers: currentShader?.orderedNumbers ?? [])
    }

    /// いま列を閉じたら、その列が持つ塗り。
    ///
    /// **保持した形を置いている間は、記録した塗りが勝つ。** 生きている状態から作るのは、
    /// 記録した塗りが無いとき (いつもの描画) だけである。
    var effectivePaint: Shape.Paint { replayedPaint ?? livePaint }

    /// 開いている列が揺らぎを読みうるか ([#1855] の反証 6)。**揺らぎを引くのは利用者の断片だけ**で、
    /// 組み込みの塗りと基本図形の列 (塗りはいつも組み込み・``closeFormBatch()``) は引かない。揺らぎの
    /// 書き換えが閉じるのは、これが立つ列だけ (``changeNoise(_:)``)。閉じない列は、閉じた時点の設定を
    /// 持つが読まれない。
    ///
    /// 開いている列の塗りは、いまの塗り (``effectivePaint``) と同じである — 塗りを替える口
    /// (``shader(_:)``・``usePaint(_:)`` ほか) は替える前に列を閉じる。
    ///
    /// [#1855]: https://github.com/mokume-metal/mokume/issues/1855
    var openRunReadsNoise: Bool { openSource != .form && effectivePaint.shader != nil }

    /// 記録した塗りへ移る。
    ///
    /// **同じなら列は閉じない**ので、続けて置いた形は前の形と同じ列に並び、描く回数は
    /// 増えない (``blendMode(_:)`` / ``useTexture(_:)`` と同じ規則)。
    func usePaint(_ paint: Shape.Paint) {
        guard paint != effectivePaint else { return }
        // **先に閉じる。** ここまでに置いた頂点は、移る前の塗りのものである
        closeBatch()
        replayedPaint = paint
    }

    /// 記録した塗りを外し、生きている状態へ戻す。
    ///
    /// **戻す操作が列を閉じる**ので、いま置いた頂点は記録した塗りで描かれる。閉じるのは
    /// 生きている塗りと違うときだけで、同じなら次に描くものと 1 列に並ぶ。
    func stopReplayingPaint() {
        guard let replayed = replayedPaint else { return }
        if replayed != livePaint { closeBatch() }
        replayedPaint = nil
    }

    /// 開いている雛形を閉じる。**畳めない頂点を置く前に呼ぶ。**
    ///
    /// 字・画像・その場で並べた頂点が雛形の列へ紛れ込むと、置き場所の数だけ**それらも
    /// 繰り返し描かれる**。雛形を組み立てている最中は、その頂点自身がここを通るので
    /// 何もしない。
    func closeFlatTemplate() {
        guard openFlat != nil, !buildingFlatTemplate else { return }
        closeBatch()
    }

    /// 開いている立体の列を閉じる。
    ///
    /// 頂点の区間と置き場所の区間を**両方**持って閉じる。頂点は形ごとに 1 組しか
    /// 無いので、「最後の列の終わりが次の始まり」という数え方はできない。
    ///
    /// 読む順の区間は置き場所と同じ数え方 (末尾までの差) で取る — この列の添字は
    /// 開いてから閉じるまでの間に、並びの末尾へ順に積まれるためである。
    private func closeSolidBatch() {
        guard let open = openSolid else { return }
        openSolid = nil
        let instanceCount = open.external?.count ?? (solidInstances.count - open.instanceStart)
        guard open.vertexCount > 0, instanceCount > 0 else { return }
        let indexStart = open.indexStart ?? 0
        let indexCount = open.ownIndexCount ?? open.indexStart.map { solidIndices.count - $0 } ?? 0
        // **外の置き場から置き場所を取る列は添字を持てない。** 粒が GPU に書かせる
        // 引数は `MTLDrawPrimitivesIndirectArguments` で、添字版とは構造体が違う —
        // 混ぜると引数を読み違えて、絵だけが黙って崩れる
        precondition(
            open.external == nil || indexCount == 0,
            "a run that takes its positions from an outside buffer cannot carry indices")
        batches.append(
            Batch(
                run: Shape.Run(
                    mode: style.blendMode, texture: currentTexture,
                    paint: effectivePaint,
                    source: .solid,
                    start: open.vertexStart, count: open.vertexCount,
                    indexStart: indexStart, indexCount: indexCount, viewportClips: recordingViewportClips,
                    flatContent: []),
                clip: style.clip,
                clipShape: style.clipShape,
                matrix: viewProjection,
                lightRange: bakeActiveLights(),
                material: style.material.receiving(shadow: style.receivesShadow),
                viewer: viewer,
                view: viewMatrix,
                surroundings: bakeSurroundings(),
                noise: noiseSettings,
                castsShadow: style.castsShadow,
                instanceStart: open.external == nil ? open.instanceStart : 0,
                instanceCount: instanceCount,
                instances: open.external?.instances,
                indirectArguments: open.external?.arguments,
                cullMode: cullMode(for: open),
                backFaceParts: backFaceParts(closing: open),
                backFaceInstances: open.external == nil ? open.backFaceInstances : [],
                frontFacing: frontFacing(for: open),
                isMirrored: open.isMirrored,
                solidSource: open.source,
                strokeGeometry: open.strokeGeometry, strokePlacement: open.strokePlacement,
                fillGeometry: open.fillGeometry, usesUnitShape: open.usesUnitShape))
        batches[batches.count - 1].thinCoverage = openBatchHasThinCoverage
        batches[batches.count - 1].strokeStencilSections = open.strokeStencilSections
        // 粒の列は、順に依らない混ぜ方なら奥行きを読むだけで描く (#3107)
        batches[batches.count - 1].readsDepthOnly = open.isParticles && style.blendMode.isOrderIndependent
        // 落とす列は、影を焼く範囲の中心にする注視点を閉じた時点の視点から持つ (#3842)
        if style.castsShadow { batches[batches.count - 1].shadowFocus = currentCamera.center.simd }
        // フレームで最初の立体の列は、目印の格子と軸を描く視点を残す (#3857)。形の組み立ての中で閉じた
        // 列が書いた値は、組み立ての出口が戻す (``createShape(_:)``)
        if firstSolidCamera == nil { firstSolidCamera = currentCamera }
        // 特化できる列か (光の分岐を外す・ブレンドを外す) は、ここで 1 度だけ決める (#1795・#2366)。
        // 細い線の被覆は直前に移したので、その後
        let closed = batches.count - 1
        batches[closed].solidVariant = solidVariantKey(
            of: batches[closed], opaque: isOpaqueFill(open, closing: batches[closed]))
        warnIfMaterialCannotShow()
    }

    /// 閉じようとしている立体の列が、裏を向いた面を捨ててよいか (``Batch/cullMode``)。
    ///
    /// **捨ててよいのは、裏面が絵に出ようのない列だけ**である。閉じた組み込みの形で、
    /// 裏面が絵に出うるスタイル (``placementMayShowBackFaces``) で置いた形が 1 つも無い
    /// 列だけが捨てる。**迷う側は両面**で、捨てないことは遅くなるだけで絵を間違えない。
    ///
    /// **スタイルは、閉じる時点ではなく形を置いたときのものを読む**
    /// (``OpenSolid/mayShowBackFaces``)。後から変えた設定は、既に置いた形に効かない
    /// ([#1564](https://github.com/mokume-metal/mokume/issues/1564))。
    ///
    /// **鏡映と裏返す投影は、ここでは見ない。** どちらも巻き方を裏返すだけで、裏面が絵に
    /// 出るようにはしない — 裏返った巻き方は表の巻き方 (``frontFacing(for:)``) の側で
    /// 戻し、捨て方は `.back` のまま保つ ([#1446](https://github.com/mokume-metal/mokume/issues/1446))。
    private func cullMode(for open: OpenSolid) -> MTLCullMode {
        guard open.strokeGeometry == nil,
            case .mesh(let shape) = open.source, shape.isClosed, !open.mayShowBackFaces
        else { return .none }
        return .back
    }

    /// 閉じようとしている立体の列の、裏 → 表の順で描きうる部品 (``Batch/backFaceParts``)。
    ///
    /// 置き場所で置く組み込みの形・モデルの列は、形全体を 1 つの部品にする。部品そのものには印を
    /// 付けず、印は置き場所の側 (``OpenSolid/backFaceInstances``) が持つ。印の付いた置き場所が無い
    /// 列と、向きの求まらないモデルの列は部品にしない。それ以外の列は、置いたときに記録した部品
    /// (``OpenSolid/parts``) をそのまま渡す。外の置き場から取る列 (粒) と GPU の線の列は、個数を
    /// GPU が書く・帯は部品でないので、部品を持たない。
    private func backFaceParts(closing open: OpenSolid) -> [SolidPart] {
        guard open.external == nil, open.strokeGeometry == nil else { return [] }
        switch open.source {
        case .mesh, .model:
            guard let winding = open.meshWinding, winding != .unknown else { return [] }
            return [
                SolidPart(
                    range: open.vertexStart..<(open.vertexStart + open.vertexCount), isIndexed: false,
                    showsBackFaces: false, insideOut: winding == .inward)
            ]
        case .retained, .retainedGeometry, .freeform:
            return open.parts
        }
    }

    /// 置き場所 1 つが、裏面を絵に出しうるか。**裏 → 表で描く印を付ける口は、どれもこれを通る**
    /// (``Batch/backFaceParts``)。
    ///
    /// `styled` は置いたスタイルが裏面を絵に出しうるか (``placementMayShowBackFaces``)。保持した形を
    /// 置くときは偽を渡す — 記録したときのスタイルは部品の印 (``SolidPart/showsBackFaces``) に残って
    /// いて、置く側のスタイルは形に効かない。置き場所の色 (``SolidInstance/color``) が透けていれば、
    /// スタイルによらず裏面が絵に出うる。
    func placementShowsBackFaces(_ placement: SolidInstance, styled: Bool) -> Bool {
        styled || placement.color.w < 1
    }

    /// いまのスタイルで置く形は、裏面が絵に出うるか (``cullMode(for:)``)。
    ///
    /// 出うるのは、次のどれか 1 つでも当たる形である: 半透明の塗り (奥の面が手前の面を
    /// 通して見える)・貼る絵 (透けた画素から奥が見える)・重ねる以外の混ぜ方 (奥の面も
    /// 足し合わせに寄与する)・利用者の断片 (透明を返したり画素を捨てたりできる)。
    ///
    /// **形を置くときに読み、列へ記録する** (``OpenSolid/mayShowBackFaces``)。4 つとも同じ
    /// 扱いにしてある — 混ぜ方と断片は変えれば列を閉じるので、いまは閉じる時点に読んでも
    /// 同じ答えになるが、読み方を 1 つにしておけば、閉じない設定が混ざっても食い違わない。
    ///
    /// 記録した置き場所は、両面で描くだけでなく、4 つの条件のどれでも**置き場所ごと・部品ごとに
    /// 裏 → 表の順で描く** (``Batch/backFaceParts``)。立体は奥行きを書くので、1 回で描くと手前の
    /// 面が奥の面を捨て、奥の面が出るかが形の向きで変わる
    /// ([#1549](https://github.com/mokume-metal/mokume/issues/1549))。保持した形の中で置いた形
    /// には、記録したときのこの値が部品 (``SolidPart/showsBackFaces``) として残り、置くときの
    /// スタイルではなく記録したときのスタイルで判じる。
    var placementMayShowBackFaces: Bool {
        style.fill.alpha < 1 || style.picture != nil || style.blendMode != .blend
            || currentShader != nil
    }

    /// 閉じようとしている立体の列の、表の巻き方 (``Batch/frontFacing``)。
    ///
    /// **置き場所の鏡映と、画面の縦横を裏返す投影の組で決まる。** どちらも画面での巻き方を
    /// 1 度ずつ裏返すので、片方だけなら反時計回りが表になり、両方なら元へ戻る。投影は
    /// **閉じた時点の視点**から読む (視点を当てると列が閉じるので、列の中で投影は変わらない)。
    private func frontFacing(for open: OpenSolid) -> MTLWinding {
        open.isMirrored != currentCamera.flipsScreen ? .counterClockwise : .clockwise
    }

    /// 効きようのない材質を、初回だけ知らせる ([ADR-0020] 決定 5)。
    ///
    /// **黙って無視しないための口である。** どちらも式としては正しく振る舞っていて、
    /// 絵だけが「書いたのに効かない」「真っ黒」になる — 利用者からは自分のコードを
    /// 疑うしかない形の失敗なので、起きた場所で知らせる。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    private func warnIfMaterialCannotShow() {
        switch Material.unusableReason(
            style.material, lights: activeLights, surroundings: activeSurroundings)
        {
        case nil:
            return
        case .noLight:
            warnOnce(
                .materialWithoutLight,
                "A material is being written, but not a single light or surrounding has been placed. "
                    + "A solid with neither comes out as one flat colour, so no material takes effect")
        case .metalWithoutSurroundings:
            warnOnce(
                .metalWithoutSurroundings,
                "Metalness is raised, but there is nothing to reflect. Metal is only visible by "
                    + "reflecting what is around it, so without surroundings() or "
                    + "ambientLight() only the sheen is left and it goes dark")
        }
    }

    /// いま効いている周囲を、この列の形へ詰める。
    ///
    /// 周囲そのものを出す列 (`background(.sky)`) はここを通らない — 呼んだ時点のスタイルを
    /// 読まずに、置き換える列が自分で詰める (``Canvas/replaceSurface(with:)``・#1685)。
    private func bakeSurroundings() -> PackedSurroundings {
        guard openSource == .solid, let activeSurroundings else { return .none }
        return activeSurroundings.packed()
    }

    /// 平面を溜める側へ戻る。**立体の列が開いていれば閉じる。**
    ///
    /// 立体の列を開いたまま平面を溜めると、呼び出し順どおりの重なりが崩れる
    /// ([ADR-0021] 決定 2)。
    ///
    /// [ADR-0021]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0021-solid-space-and-frame-assembly.md
    ///
    /// - Parameter view: 置き方。省くといまの変換と視点の置き方 (``currentFlatView``)。保持した形は、置き場所の
    ///   変換と合わせた置き方を渡す。**列の行列が変わるなら閉じる** (``enterFlatView(_:)``・#3830)。
    func beginFlat(view: FlatView? = nil) {
        // 先送りした四角だけの列へ、ほかの平面の頂点を足さない (#2446)。要る段の画素へ置き直すとき、列ごと
        // 読む面を差し替えるので、紛れ込んだ頂点の読む位置が合わなくなる
        if deferredRunOpen && !isPlacingDeferredGlyph { closeBatch() }
        enterFlatView((view ?? currentFlatView).clip)
        notePaintPlacement()
        // **平面の頂点はどれもここを通る。** 畳めない頂点が開いている雛形へ紛れ込むのを
        // 止める場所を、1 つに保つ
        closeFlatTemplate()
        guard openSource != .flat else { return }
        closeBatch()
        openSource = .flat
    }

    /// これから積む図形の塗りが断片の面として描き場所を読むなら、**置いたことをいま記録する**
    /// ([#1653])。
    ///
    /// 貼る絵 (``useTexture(_:)``) と同じく、記録は置いた時点で取る。列を閉じる時点で取ると、
    /// 置いた後に描き場所が描き換わったとき先に置いた図形まで後の絵になり、描き切る前の
    /// 描き場所を読んだ注意も「いつ置いたか」ではなく「いつ閉じたか」で決まってしまう。
    ///
    /// 呼ぶのは図形を積む口 — 平面は ``beginFlat()`` (頂点はどれもここを通る) と、畳む口の
    /// 入口 (``draw(folding:at:outline:)``。溜め場を組み替える前に呼ぶ・#2042)、立体は ``beginSolids()`` (置く口はどれもここを通る)。基本図形の列は
    /// 利用者の断片で塗らない (``formAllowed(fills:)``) ので呼ばない。**保持した形を置いている
    /// 間は、記録した塗りの面を読む** (``effectivePaint`` と同じ優先)。
    ///
    /// 形の組み立て中は記録しない (``note(placing:)`` が飛ばす)。組み立てた図形は形へ抜かれ、
    /// 形を置くときにここを通り直す。
    ///
    /// [#1653]: https://github.com/mokume-metal/mokume/issues/1653
    func notePaintPlacement() {
        if let replayedPaint {
            for held in replayedPaint.surfaces {
                if let graphics = (held.owner as? RenderTarget)?.drawer { note(placing: graphics) }
            }
            return
        }
        // **記録済みなら何もしない** (``paintSurfacesNoted``)。記録が落ちた・断片か面が替わった・
        // 読む描き場所が描き始めたときは控えが外れているので、下で取り直す。断片を読むより先に
        // 見る — 線や字は三角形ごとにここを通る
        if paintSurfacesNoted == placedGraphicsDrops { return }
        guard let currentShader, !currentShader.drawnSurfaces.isEmpty else { return }
        for graphics in currentShader.drawnSurfaces { note(placing: graphics) }
        // 記録を取れた区間でだけ控える (``note(placing:)`` は区間の外と組み立ての中を飛ばす)。
        // **読む描き場所が追い付けなかった回も控えてよい** ([#2042])。追い付きはその描き場所が次に描き
        // 切るまで見送られ (``placingCatchUpDeferred``)、その描き切りが置いた側へ写させて記録を落とす
        // ので、控えも外れて次に置くとき記録 (と追い付き) をやり直す
        //
        // [#2042]: https://github.com/mokume-metal/mokume/issues/2042
        if writesToSurface, !recordingShape { paintSurfacesNoted = placedGraphicsDrops }
    }

    /// いま効いている光を置き場へ写し、その区間を返す。
    private func bakeActiveLights() -> Range<Int> {
        guard !activeLights.isEmpty else { return 0..<0 }
        let start = lightStorage.count
        lightStorage.append(contentsOf: activeLights)
        return start..<lightStorage.count
    }

    /// 線の端の形。
    public func strokeCap(_ cap: StrokeCap) { style.strokeCap = cap }

    /// 線の折れ目の形。
    public func strokeJoin(_ join: StrokeJoin) { style.strokeJoin = join }

    public func strokeDash(_ length: some ScalarConvertible, _ gap: some ScalarConvertible) {
        let (length, gap) = (length.asFloat, gap.asFloat)
        // 負の値・数でない値・無限・両方 0 は、破線を置かず実線へ戻して 1 度知らせる (#2835)。
        // `>=` は NaN も弾く。足して溢れる周期も、刻めないので同じに扱う
        guard length >= 0, gap >= 0, length.isFinite, gap.isFinite, (length + gap).isFinite,
            length + gap > 0
        else {
            warnOnce(
                .badStrokeDash,
                "strokeDash(): the length and the gap take finite values of 0 or more (not both "
                    + "0), but \(length) and \(gap) were passed, so the line was drawn solid")
            style.strokeDash = nil
            return
        }
        // 間隔が 0 なら途切れない。実線と同じ指定なので、刻まない
        style.strokeDash = gap == 0 ? nil : StrokeDash(length: length, gap: gap)
    }

    /// 線を破線にする。``strokeDash(_:_:)`` に同じ値を同じ順で渡すのと同じ (#3786)。
    public func strokeDash(length: some ScalarConvertible, gap: some ScalarConvertible) {
        strokeDash(length, gap)
    }

    public func noStrokeDash() { style.strokeDash = nil }

    /// 矩形に渡す座標の読み方。
    public func rectMode(_ mode: ShapeMode) { style.rectMode = mode }

    /// 楕円と円弧に渡す座標の読み方。
    public func ellipseMode(_ mode: ShapeMode) { style.ellipseMode = mode }

}
