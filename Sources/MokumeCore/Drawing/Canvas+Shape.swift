// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

// 保持した形。意味の説明は利用者が最初に触る層 (`Sketch`) が正本で、ここは受け口である
// ([ADR-0020] 決定 4)。
//
// 組み立ては**いつもの描画をそのまま記録する**形で行う。図形の三角形分割も輪郭の生成も
// 経路が 1 つしかないので、保持した形と即時に描いた形が食い違わない。奥行きを持つ頂点も
// 同じ経路を通るので、**立体だけ保持できないということが起きない** ([ADR-0021] 決定 5)。
//
// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
// [ADR-0021]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0021-solid-space-and-frame-assembly.md
extension Canvas {
    /// 形を構築して保持する。
    public func createShape(_ body: () -> Void) -> Shape {
        // **入口と出口は、ランタイムが持つ乱数の列へも知らせる** (#1936)。中で書いた種は ``Manner`` の
        // 外 (`Canvas` の外) にあるので、出口の戻しはそちらが受ける。早い抜け方 (下の空の形) でも
        // 対で呼ぶよう、`defer` で置く
        //
        // **知らせる先は面ではなく、いま走っているランタイムと同じ寿命の 1 口から引く** (#2041)。
        // 面の作り方 (直に作った面・描き場所) に依らず、種を書く先と同じランタイムへ届く。入口で
        // 1 度だけ引いて控え、出口も同じ相手へ知らせる
        let listener = shapeAssemblyListener
        listener?.shapeAssemblyBegan()
        defer { listener?.shapeAssemblyEnded() }
        // **道の記録 (``createPath(_:)``) は、入れ子の組み立てへ持ち込まない。** 中の `createShape { }` の輪郭が
        // 外の道へ漏れ、中の形が空になる。外の記録は出口で戻す (``createPath(_:)`` は、この中で立てる)
        let savedPathRecorder = pathRecorder
        pathRecorder = nil
        defer { pathRecorder = savedPathRecorder }
        // 形の切り抜きの記録 (``clip(_:)``) も同じ。中の `createShape { }` の塗りが外の切り抜きへ漏れない
        let savedClipRecorder = clipRecorder
        clipRecorder = nil
        defer { clipRecorder = savedClipRecorder }
        closeBatch()
        // 記録する表示枠 (``recordingViewportClips``・#2879) も、入口で閉じた列の後で空にし、出口で外の値へ戻す。
        // 戻すのは出口で記録の最後の列を閉じた後 (`defer` は最後に走る) — 最後の列は中の表示枠で閉じる
        let savedViewportClips = recordingViewportClips
        recordingViewportClips = []
        defer { recordingViewportClips = savedViewportClips }
        // 目印を描く視点 (``firstSolidCamera``・#3857) は、記録した立体では決めない — 記録した立体は
        // フレームに置いたものではない。入口で閉じた列までを控え、出口で記録の最後の列を閉じた後に戻す
        let savedFirstSolidCamera = firstSolidCamera
        // **入口の長さは、局所変数ではなく溜め場の側に積む** ([#2850])。組み立ての途中で置いた側を描き切る
        // 逃げ道 (``flushBeforeBuild()``) が、組み立てている区間を溜め場の先頭へ引き戻すとき、入れ子の
        // 内側を含めて印も同じ量だけ引く。出口はここから読む
        //
        // [#2850]: https://github.com/mokume-metal/mokume/issues/2850
        shapeMarks.append(ShapeMark(of: self))
        let level = shapeMarks.count - 1
        defer { shapeMarks.removeLast() }

        // 形自身の座標で記録し、変更した状態は出口で復元する。
        // **復元対象は Style より広い** (断片・数の並びなど) ので、push/pop ではなく Manner で写す。
        // 断片と並びは形に焼き付けるため入口では外さず、出口でだけ戻す (#788)。
        // 戻す対象は Manner が持ち、Canvas の格納と Style の各フィールドを
        // 「戻す・切り離す・断る・触らない」に分けた ShapeExitTests が網羅性を確かめる (#1684)。
        //
        // [#1684]: https://github.com/mokume-metal/mokume/issues/1684
        let savedManner = Manner(of: self)
        transform = .identity
        // 外で決めた勾配は、形自身の座標で読み直す (``rebaseGradientForShapeAssembly()``)
        rebaseGradientForShapeAssembly()
        // 切り抜きは外さない — 記録した区間は切り抜きを持たない (``Shape/Run``) ので、記録の中で
        // 効いていても形には入らない。外して出口で戻すと、組み立ての中でフレームが閉じたときに
        // 閉じたフレームの切り抜きを書き戻す (``Manner`` は形に焼き付かないものを戻さない・#1684)
        // **記録の間は畳まない。** 畳むと置き場所が溜め場の側に残り、記録した頂点からは
        // どこへ置くかが落ちる (`Canvas.recordingShape`)
        let savedRecording = recordingShape
        recordingShape = true
        // **積んだ履歴は記録の中で閉じる。** 記録の間も `push()` / `pop()` は効く
        // (`Canvas.isShaping`) ので、切り離さないと記録の中の `pop()` が記録より前に
        // 積んだ段を取り、記録の中で積んだまま抜けた段はあとの `pop()` に拾われる
        // ([#1172])
        //
        // [#1172]: https://github.com/mokume-metal/mokume/issues/1172
        let savedFloor = enterStackScope()
        // **組み立て中の形も記録の中で閉じる** ([#1607])。積み履歴と同じく、形の組み立ては
        // 釣り合う単位の 1 つである (ADR-0021 決定 4 の追補 (2026-09-15)・(2026-09-27))。
        // 切り離さないと、外で開いた形を記録の中の `beginShape()` が黙って上書きし、記録の中で
        // 開いたままの形は外へ漏れて、外の `vertex()` が形自身の座標の点に積み足す
        //
        // [#1607]: https://github.com/mokume-metal/mokume/issues/1607
        let savedShape = takeOpenShape()

        body()

        // 入口の長さ。**逃げ道が組み立てた区間を引き戻していれば、その分だけ引かれている** ([#2850])
        let mark = shapeMarks[level]
        let vertexStart = mark.vertices
        let solidStart = mark.solidVertices
        let solidIndexStart = mark.solidIndices
        let formStart = mark.formInstances
        let instanceStart = mark.solidInstances
        let runStart = mark.batches
        let strokeRangeStart = mark.recordedStrokeRanges
        let fillRangeStart = mark.recordedFillRanges
        let geometryStart = mark.recordedGeometryForms
        let solidStrokeStart = mark.recordedSolidStrokes
        let gpuStrokeStart = mark.recordedGPUStrokes
        let compositeStart = mark.recordedCompositeGroups
        let discardsAtStart = mark.discards

        // 記録の中で開いたまま抜けた形は、形ごと捨てて 1 度知らせる。外で開いていた形はその後に
        // 戻す — 記録の中からは続けられない
        discardShapeLeftOpen()
        restoreOpenShape(savedShape)
        recordingShape = savedRecording
        // 断った `beginDraw()` の数は、一番外の出口で下ろす (#2834)
        if !savedRecording { refusedBeginDrawsInsideShape = 0 }
        // 記録の中で積んだまま抜けた段は、名指してから捨てる (#2399)
        warnIfStacksLeftOpen(before: "\(assemblyCall) { … }")
        leaveStackScope(restoring: savedFloor)
        closeBatch()
        // 上で閉じた記録の最後の列は、旗 (`recordingShape`) を下ろした後に閉じるので、ここで戻す (#3857)
        firstSolidCamera = savedFirstSolidCamera
        // **組み立ての中で待たせた自分のフレームの終わり (`endDraw()`) を、一番外の出口で閉じる**
        // (#1855 の案 G)。
        // `defer` は後に書いたものから走るので、閉じるのは下の状態の戻しの後 — 閉じる側が既定へ
        // 戻した値を、出口が組み立て前の値で書き戻さない。早い抜け方 (下の安全網) でも閉じる
        defer { if !savedRecording { closeFrameAwaitingShape() } }
        // 状態を戻すのは、記録したぶんを溜め場から抜いた後 (下の「抜いてから状態を戻す」)
        defer { savedManner.restore(on: self) }
        // **出口の安全網** ([#1588])。記録の途中で溜め場を捨てると、上で控えた区間は溜め場の外を
        // 指す。塗り直しと画素の口と自分のフレームを始めること (`beginDraw()`・`draw { }`・#2201) は記録の
        // 中で断り、揺らぎの書き換え・置いた描き場所の描き換え・自分のフレームの終わり (`endDraw()`) は
        // 描き切らない (#1855)。組み立て中の描き場所の開いたままのフレームを本体の次のフレームの頭が
        // 閉じ忘れとして捨てることも、捨てるのを出口まで延ばして (``dropAwaitingShape``) 無くした (#2509)。
        // 置いた側がもう 1 枚の写しを持てない (上限・失敗) ときの描き換えも、組み立ての前の列だけを描き切って
        // 組み立てた区間は溜め場に残す (``flushBeforeBuild()``・#2850)。**製品の経路にはもう溜め場を捨てる道は
        // 無い。** ここは mokume の不具合に備えた網で、捨てられていたら、描き切る前に記録したものはもう描かれて
        // 取り戻せないので、描き切った後に記録した残りも溜め場から抜き、空の形を返す。見分けは長さではなく
        // 捨てた回数で行う (``pendingDiscards``)
        //
        // [#1588]: https://github.com/mokume-metal/mokume/issues/1588
        guard pendingDiscards == discardsAtStart else {
            // 前の区切りで描いた立体の影 (持ち越した落とす側) は残す (#1656)
            discardPending(keepingCasters: true)
            warnInsideShape(.drawnOut)
            return .empty
        }
        let recorded = Array(vertices[vertexStart...])
        // 輪郭の区間も形自身の 0 起点へ引き戻し、覚えていた側からは抜く (入れ子の記録なら
        // 外側の記録には、置き直した頂点の区間として `place(_:of:at:)` が積み直す)。
        // 引いて積んだ頂点は区間の番号を持たないので、区間だけを引き戻す
        let recordedStrokes = recordedStrokeRanges[strokeRangeStart...].map {
            $0.shifted(by: -vertexStart)
        }
        recordedStrokeRanges.removeLast(recordedStrokeRanges.count - strokeRangeStart)
        // 楕円・弧の塗りの区間も、同じく形自身の 0 起点へ引き戻して抜く (#1645)
        let recordedFills = recordedFillRanges[fillRangeStart...].map {
            $0.shifted(by: -vertexStart)
        }
        recordedFillRanges.removeLast(recordedFillRanges.count - fillRangeStart)
        // 描かずに幾何だけ覚えた置き場所は、頂点の区間を持たないので、そのまま抜く (#2428)
        let recordedGeometry = Array(recordedGeometryForms[geometryStart...])
        recordedGeometryForms.removeLast(recordedGeometryForms.count - geometryStart)
        let recordedSolid = Array(solidVertices[solidStart...])
        // 立体の線の元も形自身の 0 起点へ引き戻し、覚えていた側からは抜く (入れ子の記録
        // なら外側の記録には、置き直した線として `placeSolid` が積み直す)
        let recordedPieces = recordedSolidStrokes[solidStrokeStart...].map { piece in
            var piece = piece
            piece.vertexStart -= solidStart
            return piece
        }
        recordedSolidStrokes.removeLast(recordedSolidStrokes.count - solidStrokeStart)
        var recordedGPU: [RetainedGPUStroke] = []
        for var stroke in recordedGPUStrokes[gpuStrokeStart...] {
            stroke.vertices = (stroke.vertices.lowerBound - solidStart)..<(stroke.vertices.upperBound - solidStart)
            recordedGPU.append(stroke)
        }
        recordedGPUStrokes.removeLast(recordedGPUStrokes.count - gpuStrokeStart)
        // 合成の単位の範囲も、列の番号を形自身の 0 起点へ引き戻して抜く (#3564)
        let recordedComposites = recordedCompositeGroups[compositeStart...].map { $0.shifted(by: -runStart) }
        recordedCompositeGroups.removeLast(recordedCompositeGroups.count - compositeStart)
        // **添字の値も形自身の 0 起点へ引き戻す。** 値は頂点の並びの番号そのものなので、
        // 区間だけずらすと記録した形が溜め場に残っていた頂点を指す (``Shape/solidIndices``)
        let recordedIndices = solidIndices[solidIndexStart...].map { $0 - UInt32(solidStart) }
        let recordedForms = Array(formInstances[formStart...])
        // 記録した形 1 つずつの部品も、形自身の 0 起点へ引き戻す (``Shape/solidParts``)
        var recordedParts: [SolidPart] = []
        for batch in batches[runStart...] where batch.source == .solid {
            for part in batch.backFaceParts {
                recordedParts.append(part.shifted(by: part.isIndexed ? -solidIndexStart : -solidStart))
            }
        }
        let runs = batches[runStart...].map {
            var run = $0.run
            switch run.source {
            case .flat: run.start -= vertexStart
            case .solid:
                run.start -= solidStart
                if run.isIndexed { run.indexStart -= solidIndexStart }
            case .form: run.start -= formStart
            }
            return run
        }

        // 記録したぶんを溜め場から抜く。**抜いてから状態を戻す** — 先に戻すと、
        // 記録した頂点が戻したあとの設定で閉じられる
        vertices.removeLast(vertices.count - vertexStart)
        trimCoverage(to: vertexStart)
        solidVertices.removeLast(solidVertices.count - solidStart)
        solidIndices.removeLast(solidIndices.count - solidIndexStart)
        formInstances.removeLast(formInstances.count - formStart)
        // 記録の間に開いた置き場所も抜く。**形は何も動かさない置き場所で置き直される**
        // ので、記録側で持ち歩く必要が無い
        solidInstances.removeLast(solidInstances.count - instanceStart)
        batches.removeLast(batches.count - runStart)

        return Shape(
            vertices: recorded, solidVertices: recordedSolid, solidIndices: recordedIndices,
            forms: recordedForms, runs: Array(runs), strokeRanges: recordedStrokes,
            fillRanges: recordedFills, geometryForms: recordedGeometry,
            solidStrokes: recordedPieces, gpuStrokes: recordedGPU, solidParts: recordedParts,
            compositeGroups: recordedComposites)
    }

    /// 形の組み立ての入口が控える、溜め場の各並びの長さ ([#2850])。
    ///
    /// 出口は、ここから後ろを形として抜く。入れ子は 1 段ずつ積む (``Canvas/shapeMarks``)。**組み立ての途中で置いた側を
    /// 描き切る逃げ道 (``flushBeforeBuild()``) は、組み立てている区間を溜め場の先頭へ引き戻す** ので、積んである印を
    /// 全部同じ量だけ引く (``rebase(from:to:)``)。
    ///
    /// **欄の名前は `Canvas` の格納の名前と同じにしてある。** 溜め場の並びを足すときは、検査の表
    /// (`ShapeExitTests` の「溜め場」の群) と、ここと ``HeldBuild`` の欄が同じ名前の集まりであることを、
    /// 検査 (`ShapeExitTests.shapeMarkAndHeldBuildCoverTheStorageLists`) が見る。
    ///
    /// [#2850]: https://github.com/mokume-metal/mokume/issues/2850
    struct ShapeMark {
        var vertices: Int
        var solidVertices: Int
        var solidIndices: Int
        var formInstances: Int
        var solidInstances: Int
        var batches: Int
        var recordedStrokeRanges: Int
        var recordedFillRanges: Int
        var recordedGeometryForms: Int
        var recordedSolidStrokes: Int
        var recordedGPUStrokes: Int
        var recordedCompositeGroups: Int
        /// 溜め場を捨てた回数 (``Canvas/pendingDiscards``) の、「記録の途中で捨てていない」ときの値。出口の
        /// 安全網がいまの回数と比べる。入口では入口の回数で、逃げ道が描き切りで進めた分は足す。
        var discards: Int

        init(of canvas: Canvas) {
            vertices = canvas.vertices.count
            solidVertices = canvas.solidVertices.count
            solidIndices = canvas.solidIndices.count
            formInstances = canvas.formInstances.count
            solidInstances = canvas.solidInstances.count
            batches = canvas.batches.count
            recordedStrokeRanges = canvas.recordedStrokeRanges.count
            recordedFillRanges = canvas.recordedFillRanges.count
            recordedGeometryForms = canvas.recordedGeometryForms.count
            recordedSolidStrokes = canvas.recordedSolidStrokes.count
            recordedGPUStrokes = canvas.recordedGPUStrokes.count
            recordedCompositeGroups = canvas.recordedCompositeGroups.count
            discards = canvas.pendingDiscards
        }

        /// 溜め場の並びの長さの、`canvas` の溜め場の長さを越えない値。記録の途中で溜め場を捨てた不具合の
        /// 後でも、切り出しが溜め場の外を指さない (出口の安全網が空の形を返す)。
        func clamped(toPoolOf canvas: Canvas) -> ShapeMark {
            let pool = ShapeMark(of: canvas)
            var clamped = self
            clamped.vertices = min(vertices, pool.vertices)
            clamped.solidVertices = min(solidVertices, pool.solidVertices)
            clamped.solidIndices = min(solidIndices, pool.solidIndices)
            clamped.formInstances = min(formInstances, pool.formInstances)
            clamped.solidInstances = min(solidInstances, pool.solidInstances)
            clamped.batches = min(batches, pool.batches)
            clamped.recordedStrokeRanges = min(recordedStrokeRanges, pool.recordedStrokeRanges)
            clamped.recordedFillRanges = min(recordedFillRanges, pool.recordedFillRanges)
            clamped.recordedGeometryForms = min(recordedGeometryForms, pool.recordedGeometryForms)
            clamped.recordedSolidStrokes = min(recordedSolidStrokes, pool.recordedSolidStrokes)
            clamped.recordedGPUStrokes = min(recordedGPUStrokes, pool.recordedGPUStrokes)
            clamped.recordedCompositeGroups = min(recordedCompositeGroups, pool.recordedCompositeGroups)
            return clamped
        }

        /// 長さを、`origin` を起点とした位置から `base` を起点とした位置へ移す。
        mutating func rebase(from origin: ShapeMark, to base: ShapeMark) {
            vertices += base.vertices - origin.vertices
            solidVertices += base.solidVertices - origin.solidVertices
            solidIndices += base.solidIndices - origin.solidIndices
            formInstances += base.formInstances - origin.formInstances
            solidInstances += base.solidInstances - origin.solidInstances
            batches += base.batches - origin.batches
            recordedStrokeRanges += base.recordedStrokeRanges - origin.recordedStrokeRanges
            recordedFillRanges += base.recordedFillRanges - origin.recordedFillRanges
            recordedGeometryForms += base.recordedGeometryForms - origin.recordedGeometryForms
            recordedSolidStrokes += base.recordedSolidStrokes - origin.recordedSolidStrokes
            recordedGPUStrokes += base.recordedGPUStrokes - origin.recordedGPUStrokes
            recordedCompositeGroups += base.recordedCompositeGroups - origin.recordedCompositeGroups
        }
    }

    /// 組み立てている区間を、描き切りの間だけ溜め場から預かった入れ物 ([#2850])。
    ///
    /// 預かるのは印 (``ShapeMark``) より後ろの区間で、溜め場の並びは印の長さまで切り詰める。**戻すときは、
    /// 出口が形を抜くときと同じ計算** (``Canvas/createShape(_:)`` の `shifted(by:)` と `run.start` の引き) で、
    /// 区間の中の位置を戻す先の起点へ移す。戻す先は、描き切りが空にした溜め場の末尾 (ふつうは先頭)。
    ///
    /// 欄の名前は ``ShapeMark`` と同じく、`Canvas` の格納の名前に揃えてある。
    struct HeldBuild {
        let origin: ShapeMark
        var vertices: [ShapeVertex]
        var solidVertices: [SolidVertex]
        var solidIndices: [UInt32]
        var formInstances: [FormInstance]
        var solidInstances: [SolidInstance]
        var batches: [Batch]
        var recordedStrokeRanges: [StrokeRange]
        var recordedFillRanges: [RingFillRange]
        var recordedGeometryForms: [FormInstance]
        var recordedSolidStrokes: [SolidStrokePiece]
        var recordedGPUStrokes: [RetainedGPUStroke]
        var recordedCompositeGroups: [Shape.CompositeRange]
        /// 切り詰める前の被覆。描き切りが投げて溜め場が手つかずのままなら、そのまま戻す。
        let coverageBefore: [CoverageSpan]

        /// `canvas` から `origin` より後ろの区間を預け、並びを切り詰める。
        init(taking canvas: Canvas, after origin: ShapeMark) {
            self.origin = origin
            coverageBefore = canvas.coverageSpans
            vertices = Array(canvas.vertices[origin.vertices...])
            canvas.vertices.removeLast(vertices.count)
            solidVertices = Array(canvas.solidVertices[origin.solidVertices...])
            canvas.solidVertices.removeLast(solidVertices.count)
            solidIndices = Array(canvas.solidIndices[origin.solidIndices...])
            canvas.solidIndices.removeLast(solidIndices.count)
            formInstances = Array(canvas.formInstances[origin.formInstances...])
            canvas.formInstances.removeLast(formInstances.count)
            solidInstances = Array(canvas.solidInstances[origin.solidInstances...])
            canvas.solidInstances.removeLast(solidInstances.count)
            batches = Array(canvas.batches[origin.batches...])
            canvas.batches.removeLast(batches.count)
            recordedStrokeRanges = Array(canvas.recordedStrokeRanges[origin.recordedStrokeRanges...])
            canvas.recordedStrokeRanges.removeLast(recordedStrokeRanges.count)
            recordedFillRanges = Array(canvas.recordedFillRanges[origin.recordedFillRanges...])
            canvas.recordedFillRanges.removeLast(recordedFillRanges.count)
            recordedGeometryForms = Array(canvas.recordedGeometryForms[origin.recordedGeometryForms...])
            canvas.recordedGeometryForms.removeLast(recordedGeometryForms.count)
            recordedSolidStrokes = Array(canvas.recordedSolidStrokes[origin.recordedSolidStrokes...])
            canvas.recordedSolidStrokes.removeLast(recordedSolidStrokes.count)
            recordedGPUStrokes = Array(canvas.recordedGPUStrokes[origin.recordedGPUStrokes...])
            canvas.recordedGPUStrokes.removeLast(recordedGPUStrokes.count)
            recordedCompositeGroups = Array(canvas.recordedCompositeGroups[origin.recordedCompositeGroups...])
            canvas.recordedCompositeGroups.removeLast(recordedCompositeGroups.count)
            // 被覆は頂点の番号で持つ。描き切りが頂点より先の番号を引かないよう、切り詰めた先を指す分は落とす
            canvas.trimCoverage(to: origin.vertices)
        }

        /// 描き切りが済んだ (あるいは投げた) 溜め場の末尾 (`base`) へ、預けた区間を引き戻して戻す。
        ///
        /// 溜め場が手つかず (`base` が預けた時点の印と同じ) なら、位置は動かず、被覆も元へ戻す。描き切りの中で
        /// 別の描き切りが組み立ての区間を先頭へ引き戻していた (入れ子・``Canvas/flushBeforeBuild()``) ときは、
        /// 溜め場は空になっているので、その末尾へ引き戻す。
        func putBack(rebasedTo base: ShapeMark, on canvas: Canvas) {
            let vertexShift = base.vertices - origin.vertices
            let solidShift = base.solidVertices - origin.solidVertices
            let indexShift = base.solidIndices - origin.solidIndices
            let formShift = base.formInstances - origin.formInstances
            let batchShift = base.batches - origin.batches
            canvas.vertices.append(contentsOf: vertices)
            canvas.solidVertices.append(contentsOf: solidVertices)
            canvas.solidIndices.append(
                contentsOf: solidIndices.map { UInt32(Int($0) + solidShift) })
            canvas.formInstances.append(contentsOf: formInstances)
            canvas.solidInstances.append(contentsOf: solidInstances)
            canvas.recordedStrokeRanges.append(
                contentsOf: recordedStrokeRanges.map { $0.shifted(by: vertexShift) })
            canvas.recordedFillRanges.append(
                contentsOf: recordedFillRanges.map { $0.shifted(by: vertexShift) })
            canvas.recordedGeometryForms.append(contentsOf: recordedGeometryForms)
            canvas.recordedSolidStrokes.append(
                contentsOf: recordedSolidStrokes.map { piece in
                    var piece = piece
                    piece.vertexStart += solidShift
                    return piece
                })
            canvas.recordedGPUStrokes.append(
                contentsOf: recordedGPUStrokes.map { stroke in
                    var stroke = stroke
                    stroke.vertices =
                        (stroke.vertices.lowerBound + solidShift)..<(stroke.vertices.upperBound + solidShift)
                    return stroke
                })
            // 合成の単位の範囲は列の番号を指すので、列と同じだけずらす (#3564)
            canvas.recordedCompositeGroups.append(
                contentsOf: recordedCompositeGroups.map { $0.shifted(by: batchShift) })
            for var batch in batches {
                // 列の位置は並びごとに違う (出口が形を抜くときと同じ分け方・同じ前提)。**位置は `Batch.relocate(to:)`
                // を通して置き直す** — 位置から導く値 (裏 → 表で描く部品の区間) も同じだけずれる (#2043)。記録の
                // 間は、自分の頂点の置き場を持つ列 (粒・読み込んだモデル・GPU の線) も畳みも通らないので、
                // 出口と同じく全部の列が溜め場の位置を持つ。置き場所の位置 (`instanceStart` など) は動かさない —
                // 預けた列はもう描かれず、出口が形として抜くだけで、出口は置き場所を捨てる (形は何も動かさない
                // 置き場所で置き直される)
                var run = batch.run
                switch batch.source {
                case .flat:
                    run.start += vertexShift
                case .solid:
                    run.start += solidShift
                    if run.isIndexed { run.indexStart += indexShift }
                case .form:
                    run.start += formShift
                }
                batch.relocate(to: run)
                canvas.batches.append(batch)
            }
            // 溜め場が手つかずなら、切り詰めた被覆も元へ戻す。引き戻した先の被覆は出口が捨てる (`trimCoverage`) ので、
            // 形には入らない
            if base.batches == origin.batches && base.vertices == origin.vertices {
                canvas.coverageSpans = coverageBefore
            }
        }
    }

    /// 置いた側を描き切る。**形を組み立てている最中なら、組み立てている区間は描き切りへ渡さずに残す** ([#2850])。
    ///
    /// 置いた描き場所の描き換えが、置いた側の写しの上限に達したか写しの取得に失敗したとき、置いた時点の絵を守る
    /// ために置いた側 (``keepPicture(placedFrom:)``) を描き切る。溜め場ごと描き切ると、組み立てた区間が形に
    /// ならずフレームに出て、形が空になっていた (出口の安全網・``InsideShape/drawnOut``)。描き切るのは**組み立ての前に
    /// 置いた列だけ**でよい — 組み立てた列は形として抜かれ、フレームには描かれない。
    ///
    /// 手順: 組み立てている区間を預ける → 組み立ての前の列を描き切る → 預けた区間を溜め場の先頭へ引き戻す。
    /// 入れ子の印も同じ量だけ引く。組み立ての前の列はもう描いたので、以降の描き換えで写しは要らない
    /// (``Canvas/shapeRecordingRunStart`` が先頭を指す)。**描き切りが投げても、預けた区間は戻す** (組み立てが欠けない)。
    ///
    /// **描き切りの中で、同じ面のこの口へもう一度入ることがある。** 描き切りは先に、自分を置いた面に置いた時点の
    /// 絵を写させる (``settlePlacersBeforeChange()``) ので、面どうしが置き合っていると、その連鎖が自分の
    /// ``keepPicture(placedFrom:)`` へ戻ってくる。内側は溜め場が空 (外側が預けた) で走り、印を先頭へ引く。外側は
    /// 描き切りの後で、**預けたときの印ではなく、そのときの印**から引き戻す (二重に引かない) し、捨てた回数の
    /// 補正も「印と回数の差」を保つ形で行う (内側の分を二重に足さない)。
    ///
    /// 組み立ての外では、ただの途中の描き切りである。
    ///
    /// [#2850]: https://github.com/mokume-metal/mokume/issues/2850
    func flushBeforeBuild() throws(RenderFailure) {
        guard recordingShape, let first = shapeMarks.first else {
            try flush(applyingEffects: false)
            return
        }
        // 開いている列は組み立ての列である。閉じてから預ける
        closeBatch()
        let held = HeldBuild(taking: self, after: first.clamped(toPoolOf: self))
        // 印の回数と溜め場を捨てた回数の差。描き切りが回数を進めても、差は保つ (組み立ての区間を捨てたのではない)
        let gaps = shapeMarks.map { $0.discards &- pendingDiscards }
        do {
            // 効果はフレームの終わりに立つ段なので、途中の描き切りでは通さない
            try flush(applyingEffects: false)
        } catch {
            held.putBack(rebasedTo: ShapeMark(of: self), on: self)
            throw error
        }
        // 読む面 (``currentTexture``) も描き切りが焼き場へ戻すが、それは開いている列の控えで、次に置くときに
        // 塗りから取り直される
        let base = ShapeMark(of: self)
        held.putBack(rebasedTo: base, on: self)
        let current = shapeMarks[0]
        for index in shapeMarks.indices {
            shapeMarks[index].rebase(from: current, to: base)
            shapeMarks[index].discards = pendingDiscards &+ gaps[index]
        }
    }

    /// 形の組み立ての出口で、組み立て前へ戻す状態 ([#1684])。入口で写し、出口で戻す。
    ///
    /// 載せるのは**形に焼き付く描き方**と、形自身の座標で記録するために畳む変換である。描き方は
    /// 形の中で効き (組み立てるコードを読めば何色・何段で刻まれるかが分かる)、外へは残らない。
    /// 形に焼き付かない設定 (シーンの記述・露出) は、ここで戻すのではなく組み立ての中で断る
    /// (``admits(_:)``)。積み履歴と組み立て中の形は、ここではなく切り離して閉じる。
    ///
    /// **`Style` のうちフレームに属するフィールド (切り抜き・材質・影の落とし方と受け方) は
    /// 戻さない** (``Style/keepingFrameFields(of:)``)。組み立ての中では断るので普段は変わらないが、
    /// 組み立ての途中でフレームが閉じると、閉じる側が既定へ戻した値を、出口が閉じたフレームの値で
    /// 書き戻していた。フレームの頭はこの 3 つを戻さないので、次のフレームへ持ち越された (#1671 が
    /// 塞いだのと同じ破れ方・#1684 の反証)。組み立ての中の自分の `endDraw()` は、今は出口でこの戻しの
    /// 後に閉じ (#1855)、自分のフレームを始め直すことは断る (#2201)。本体の頭が組み立て中の描き場所の
    /// 閉じ忘れたフレームを捨てる道も、捨てるのを出口まで延ばした (#2509) ので、組み立ての途中でフレームが
    /// 閉じる道は残っていない。出口の捨てる側も、この戻しの後に走る (``closeFrameAwaitingShape()``)。
    ///
    /// **`Canvas` の外にある状態は、ここではなく ``ShapeAssemblyListener`` が受ける** (乱数の種・
    /// [#1936])。
    ///
    /// **項目を足すときは、検査の表 (`ShapeExitTests`) の「戻す」に汚す手順も足す。** 表が
    /// 汚して、出口の直後に戻ったかを見る。「断る」に載る `Style` のフィールドは、組み立ての中で
    /// フレームを閉じた後に書き戻されないかを表が見る。
    ///
    /// [#1684]: https://github.com/mokume-metal/mokume/issues/1684
    /// [#1936]: https://github.com/mokume-metal/mokume/issues/1936
    struct Manner {
        let style: Style
        let transform: Transform
        let texture: HeldTexture
        let shader: Shader?
        let numbers: Numbers?
        let curveDetail: Int
        let curveTightness: Float
        /// 揺らぎの種と細かさ。形に焼き付くのは、記録の中で CPU の `noise()` が返した値だけで
        /// ある。断片の `mokume_noise` は列を閉じた時点の種で引き (``Canvas/Batch/noise``)、記録した
        /// 区間 (``Shape/Run``) は種を持たないので、形を置いたときの種を使う。
        let noise: ValueNoise

        init(of canvas: Canvas) {
            style = canvas.currentStyle
            transform = canvas.transform
            texture = canvas.currentTexture
            shader = canvas.currentShader
            numbers = canvas.currentNumbers
            curveDetail = canvas.currentCurveDetail
            curveTightness = canvas.currentCurveTightness
            noise = canvas.noiseSettings
        }

        /// 写した値へ戻す。
        ///
        /// **揺らぎは ``Canvas/changeNoise(_:)`` で戻す。** 置き場は描き場所と共有するので、中の
        /// 設定で図形を置いた面があれば、戻す前にその開いた列を閉じさせる (置いた時点の種で引く・
        /// #1503)。描き切らないので、組み立てより前に置いた図形も入口で閉じた列の設定で引かれる
        /// (#1855)。書き換えていなければ何もしない。
        func restore(on canvas: Canvas) {
            canvas.currentTexture = texture
            canvas.currentShader = shader
            canvas.currentNumbers = numbers
            canvas.currentCurveDetail = curveDetail
            canvas.currentCurveTightness = curveTightness
            canvas.transform = transform
            canvas.currentStyle = style.keepingFrameFields(of: canvas.style)
            canvas.changeNoise { $0 = noise }
        }
    }

    // 保持した形を置く。
    public func shape(_ shape: Shape, _ x: some ScalarConvertible = 0, _ y: some ScalarConvertible = 0) {
        let (x, y) = (x.asFloat, y.asFloat)
        place(shape, at: [Placement(x: x, y: y)])
    }

    // 保持した形を、置き場所ぶんだけまとめて置く。
    public func shape(_ shape: Shape, at placements: [Placement]) {
        place(shape, at: placements)
    }

    /// 保持した形を、渡した置き場所ぶんだけ置く。
    ///
    /// **区間が 1 つの形の立体の区間は、頂点を 1 度だけ置いて置き場所を並べる** (区間が 2 つ以上なら、下の
    /// とおり置き場所ごとに置き直す)。基本図形の区間も置き場所に変換を掛けるだけで、頂点は触らない。
    /// 三角形で組み立てた平面の区間だけは置き場所ごとに頂点を展開する (その区間には置き場所の仕組みが
    /// 無い)。どれも、同じ置き場所を 1 つずつ書いたときと同じ絵になる。
    ///
    /// **区間が 2 つ以上の形は、置き場所を外に回す** ([#2305] の決定 B・[#2495] の決定 A)。置き場所ごとに
    /// 区間を一巡して積むので、重なる置き場所の前後は 1 つずつ置いたときと同じ「置き場所の順」になる。
    /// 区間を外に回していた頃は、前の置き場所の後の区間が、後の置き場所の前の区間の上に出ていた。
    /// 立体も同じである — 立体の奥行きの検めは `lessEqual` で半透明でも奥行きを書くので、半透明の所と
    /// 同じ奥行きの所は描いた順が絵に出る。**代償は描く回数で**、置き場所ごとに区間の数だけ描く (1 つずつ
    /// 置いたときと同じ回数)。平面と距離関数は列の種類が違い、区間が替わるたびに列が閉じる。区間が 1 つの
    /// 形は、順の入れ替わる相手が無いので、置き場所の並び全体を 1 度で積み、描く回数は 1 回である。ただし合成の
    /// 単位と表示枠の切り抜きを持つ形は、区間が 1 つでも置き場所ごとに置く (置き場所ごとに中間面・型板の段を作る)。
    ///
    /// 立体の区間を置き場所を外に回して置くと、立体の区間も置き場所ごとに
    /// ``openRetainedSolid(_:of:mirrored:external:isParticles:)`` を通る — 頂点と添字を置き場所の数だけ溜め場へ写す
    /// (区間ごとに 1 度だったのが、区間 × 置き場所になる)。部品と線の走査も置き場所ごとに走り、半透明の
    /// 部品は 1 列に置き場所 1 つになる (1 つずつ置いたときと同じ費用)。
    ///
    /// [#2305]: https://github.com/mokume-metal/mokume/issues/2305
    /// [#2495]: https://github.com/mokume-metal/mokume/issues/2495
    private func place(_ shape: Shape, at placements: [Placement]) {
        // 区間の外では置かない (``Canvas/canPlace``・#1672)。置き場所の検めより先に断る
        guard canPlace else { return warnOutsideFrame(.placing) }
        guard !shape.isEmpty else { return }
        var usable: [Placement] = []
        usable.reserveCapacity(placements.count)
        // 置けない置き場所は、何が数でなかったかを覚えて注意で名指す (#1706 の反証 7)
        var badGeometry = false
        var badFill = false
        for placement in placements {
            if placement.isUsable {
                usable.append(placement)
            } else {
                badGeometry = badGeometry || !placement.hasFiniteGeometry
                badFill = badFill || !placement.hasFiniteFill
            }
        }
        if usable.count != placements.count {
            warnBadPlacement(geometry: badGeometry, fill: badFill)
        }
        guard !usable.isEmpty else { return }
        // 保持した形は周と穴を持たないので、ベクターへ書けない (#3139)
        for _ in usable { noteVectorDrop(.retainedShape) }

        // 描かずに幾何だけ持つ置き場所 (``Shape/geometryForms``) は、記録の中で置くときだけ、外側の記録へ
        // 置き場所の変換を掛けて引き継ぐ (外接のため・#2428)。描く区間には載らない
        if recordingShape, !shape.geometryForms.isEmpty {
            for placement in usable {
                let matrix = transform.matrix * placement.transform.matrix
                for form in shape.geometryForms {
                    let moved = form.placed(by: matrix, tint: nil)
                    if moved.isPlaceable { recordedGeometryForms.append(moved) }
                }
            }
        }

        // 合成の単位の範囲を持つ形は、置き場所ごとに範囲の単位を開いて置く (#3564)。表示枠の切り抜きを持つ形も、
        // 置き場所ごとに枠を写して当てるので、置き場所ごとに置く (#2879)
        if !shape.compositeGroups.isEmpty || shape.hasViewportClips {
            for placement in usable {
                placeComposed(shape, in: 0..<shape.runs.count, groups: shape.compositeGroups[...], at: placement)
            }
            return
        }

        // 半透明の色を掛ける置き場所があるときだけ、区間ごとに差し替える輪郭を求める。
        // 色を掛けない置き場所だけなら、輪郭を走査しない (輪郭の多い形を毎フレーム置いても増えない)
        var translucent = false
        for placement in usable where (placement.fill?.alpha ?? 1) < 1 {
            translucent = true
            break
        }
        let runs = shape.runs
        // 差し替える輪郭は区間で決まる。置き場所ごとに (置き場所を外に回すときも) 求め直さない
        var carvedByRun: [[StrokeRange]] = []
        if translucent {
            carvedByRun.reserveCapacity(runs.count)
            for run in runs {
                carvedByRun.append(
                    run.source == .flat
                        ? shape.carvedStrokes(within: run.start..<(run.start + run.count)) : [])
            }
        }
        // 置き場所を外に回すなら、区間の並びを置き場所の数だけ繰り返して 1 度に通す — 区間の設定の
        // 出入り (``replaying(_:_:)``) は並び全体で 1 度のままにする。`turn` が何巡目のどの区間かを持つ
        let byPlacement = usable.count > 1 && runs.count > 1
        // 案 2 (#2533 の試作): 立体を含まず距離関数の区間を持つ形は、平面の区間を置いた三角形として距離関数の列へ
        // 積む。置き場所を外に回した順のまま 1 つの列に並ぶ。**置き場所の数で分けない** — 1 つずつ置く経路も同じ変換を通す
        let mergesIntoForms = !recordingShape && Self.mergesFlatIntoForms(shape)
        var turn = 0
        replaying(repeatElement(runs, count: byPlacement ? usable.count : 1).joined()) { run in
            let index = turn % runs.count
            let round = turn / runs.count
            turn += 1
            let targets = byPlacement ? usable[round...round] : usable[...]
            switch run.source {
            case .flat:
                let carved = translucent ? carvedByRun[index] : []
                for placement in targets
                where !(mergesIntoForms && placeFlatAsForms(run, of: shape, at: placement, carved: carved)) {
                    place(run, of: shape, at: placement, carved: carved)
                }
            case .solid:
                placeSolid(run, of: shape, at: targets)
            case .form:
                for placement in targets { placeForms(run, of: shape, at: placement) }
            }
        }
    }

    // MARK: - 案 2 の試作 (#2533)

    /// 平面の区間を距離関数の列へ三角形として積む形か。区間が 2 つ以上で、立体を含まず、距離関数の区間を持ち、
    /// 平面の区間がどれも組み込みの塗りで字の焼き場 (白い区画) を読むもの。
    static func mergesFlatIntoForms(_ shape: Shape) -> Bool {
        guard shape.runs.count > 1 else { return false }
        var hasForm = false
        for run in shape.runs {
            switch run.source {
            case .solid: return false
            case .form: hasForm = true
            case .flat:
                if run.paint.shader != nil || !run.texture.isGlyphPage || run.count % 3 != 0 { return false }
            }
        }
        return hasForm
    }

    /// 平面の区間を、置き場所 1 つで、三角形 1 つ = 置き場所 1 つとして距離関数の列へ積む。積めない区間 (組み直す・
    /// 刻み直す輪郭がある・型板の区間が要る・三角形の中で色か読む位置が違う) は何もせず偽を返し、呼ぶ側がいまの
    /// 経路で置く。どれも置き場所ごとの判定なので、まとめて置いても 1 つずつ置いても同じ側へ倒れる。
    private func placeFlatAsForms(
        _ run: Shape.Run, of shape: Shape, at placement: Placement, carved candidates: [StrokeRange]
    ) -> Bool {
        let view = flatView(of: transform.matrix * placement.transform.matrix)
        let matrix = view.placing.matrix
        let runRange = run.start..<(run.start + run.count)
        let tint = placement.fill
        let translucent = (tint?.alpha ?? 1) < 1
        let replaced = replacements(
            in: runRange, of: shape, placedBy: matrix, translucent: translucent,
            carved: translucent ? candidates : [])
        guard replaced.isEmpty else { return false }
        // 輪郭の区間は半画素寄せる。重なりが絵に出る輪郭は型板の区間が要るので、いまの経路へ
        var shifted: [Range<Int>] = []
        for index in shape.strokeRanges.indices {
            let whole = shape.strokeRanges[index].range
            guard whole.overlaps(runRange) else { continue }
            if shape.strokeRanges[index].stacked
                && Self.overlapsShow(
                    blendMode: run.mode, shaded: false,
                    alpha: shape.vertices[whole.lowerBound].color.w * (tint?.alpha ?? 1))
            {
                return false
            }
            shifted.append(max(whole.lowerBound, runRange.lowerBound)..<min(whole.upperBound, runRange.upperBound))
        }
        let uv = shape.vertices[run.start].uv
        var corner = run.start
        while corner < runRange.upperBound {
            let (a, b, c) = (shape.vertices[corner], shape.vertices[corner + 1], shape.vertices[corner + 2])
            guard a.uv == uv, b.uv == uv, c.uv == uv, a.color == b.color, a.color == c.color else { return false }
            corner += 3
        }
        var placed = Array(shape.vertices[runRange])
        placed.withUnsafeMutableBufferPointer { buffer in
            for index in buffer.indices { Self.move(&buffer[index], by: matrix, tint: tint) }
        }
        for range in shifted {
            for index in range { placed[index - run.start].position += 0.5 }
        }
        var first = 0
        while first < placed.count {
            beginFormTriangle(view: view)
            let (a, b, c) = (placed[first].position, placed[first + 1].position, placed[first + 2].position)
            var triangle = FormInstance(
                kind: .rect, linear: SIMD4(a.x, a.y, b.x, b.y), offset: SIMD2(c.x, c.y), half: .zero,
                halfWeight: 0, fill: placed[first].color, stroke: .zero, fills: true, strokes: false,
                cap: .round, join: .miter)
            triangle.meta = SIMD4(FormInstance.flatTriangleKind, 0, 0, FormInstance.fillsFlag)
            formInstances.append(triangle)
            first += 3
        }
        return true
    }

    // MARK: - 合成の単位の範囲を持つ形 (#3564)

    /// 合成の単位の範囲 (``Shape/compositeGroups``) を持つ形の区間 `range` を、置き場所 1 つに置く。
    ///
    /// 範囲の外の区間はそのまま置き、範囲は合成の単位にして置く (``placeCompositeRange(_:_:inner:at:)``)。
    /// `groups` は `range` の中にある範囲 (始まりの小さい順・外側が先)。置き場所ごとに区間を一巡するので、
    /// 置き場所を並べても 1 つずつ置いたときと同じ順に重なる。
    private func placeComposed(
        _ shape: Shape, in range: Range<Int>, groups: ArraySlice<Shape.CompositeRange>, at placement: Placement
    ) {
        var cursor = range.lowerBound
        var rest = groups
        while cursor < range.upperBound {
            // 範囲は入れ子になるか離れるので、ここへ来るのは始まりが手前に無いものだけ (崩れた並びで戻らない)
            while let first = rest.first, first.runs.lowerBound < cursor { rest = rest.dropFirst() }
            guard let group = rest.first, group.runs.lowerBound == cursor else {
                let end = min(rest.first?.runs.lowerBound ?? range.upperBound, range.upperBound)
                placePlainRuns(shape, cursor..<end, at: placement)
                cursor = end
                continue
            }
            let inside = rest.dropFirst()
            let after = inside.firstIndex { $0.runs.lowerBound >= group.runs.upperBound } ?? inside.endIndex
            placeCompositeRange(shape, group, inner: inside[..<after], at: placement)
            rest = inside[after...]
            cursor = max(cursor + 1, min(group.runs.upperBound, range.upperBound))
        }
    }

    /// 範囲の外の区間を、記録した区間の設定で置く (``place(_:at:)`` が置き場所 1 つで置くのと同じ)。
    ///
    /// 区間が表示枠 (``Shape/Run/viewportClips``) を持てば、置き場所の変換で写して当ててから置き、置き終えたら戻す
    /// (#2879)。続く区間が同じ表示枠なら当て直さない。
    private func placePlainRuns(_ shape: Shape, _ range: Range<Int>, at placement: Placement) {
        guard !range.isEmpty else { return }
        let translucent = (placement.fill?.alpha ?? 1) < 1
        let targets = [placement]
        let clipBase = viewportClipBase
        var clipped: [Shape.ViewportClip] = []
        defer { if !clipped.isEmpty { restoreViewportClips(clipBase) } }
        replaying(shape.runs[range]) { run in
            if run.viewportClips != clipped {
                applyViewportClips(
                    run.viewportClips, over: clipBase, placedBy: transform.matrix * placement.transform.matrix)
                clipped = run.viewportClips
            }
            switch run.source {
            case .flat:
                let carved = translucent ? shape.carvedStrokes(within: run.start..<(run.start + run.count)) : []
                place(run, of: shape, at: placement, carved: carved)
            case .solid:
                placeSolid(run, of: shape, at: targets[...])
            case .form:
                placeForms(run, of: shape, at: placement)
            }
        }
    }

    /// 合成の単位の範囲 1 つを置く。
    ///
    /// - 置くときは、範囲の中を 1 枚の中間面にまとめて描き、不透明度を 1 度だけ掛けて重ねる
    ///   (``withCompositeGroup(opacity:covering:_:)``)。中の範囲 (`inner`) は、中間面の上で同じように置く
    /// - 形の組み立ての中では単位を開かず、範囲を外側の記録へ引き継ぐ (``recordCompositeGroup(opacity:covering:_:)``)。
    ///   外接は外側の形の座標へ移す
    /// - **単位にできないとき** (視点を通る・細かさが 1 未満・外接を移せない変換・記録した混ぜ方が `replace`・中間面を作れない) は、
    ///   範囲の中の色ごとに不透明度を掛けて置き (重なった所は濃く出る)、そのことを 1 度知らせる。黙って色ごとに
    ///   掛けず、描かないこともしない (#3564 の 2026-11-10 の決定)。置く側の混ぜ方が `replace` でも、中間面は
    ///   記録した混ぜ方 (SVG なら `blend`) で置くので単位にできる (#3564 の 2026-11-12 の決定)
    private func placeCompositeRange(
        _ shape: Shape, _ group: Shape.CompositeRange, inner: ArraySlice<Shape.CompositeRange>, at placement: Placement
    ) {
        let placing = placement.transform.matrix
        if recordingShape {
            if let bounds = Self.placedBox(group.bounds, by: transform.matrix * placing) {
                recordCompositeGroup(
                    opacity: group.opacity, covering: bounds, placedWith: (group.mode, group.paint)
                ) {
                    placeComposed(shape, in: group.runs, groups: inner, at: placement)
                }
                return
            }
        } else if !placesThroughView(transform.matrix * placing),
            let bounds = Self.placedBox(group.bounds, by: placing)
        {
            // 置き場所が奥行きを持つ (視点を通る) なら、中間面の画素と置く側の画素が重ならないので開かない。
            // 面の側の理由 (視点・細かさ・混ぜ方) は単位が見る。**中間面は記録した混ぜ方と塗りで置く** — 範囲の外の
            // 区間と同じく、置く側の `blendMode()`・`shader()` を読まない (1 つの形の中で描き方を割らない・反証 1)
            let drawn = withCompositeGroup(
                opacity: group.opacity, covering: bounds, placedWith: (group.mode, group.paint)
            ) { surface in
                surface.placeComposed(shape, in: group.runs, groups: inner, at: placement)
            }
            if drawn { return }
        }
        warnOnce(
            .compositeGroupPerShape,
            "A shape whose overlapping parts are drawn together and then faded as one (the opacity of an SVG "
                + "group, or of an SVG element with both fill and stroke) was placed where they cannot be drawn "
                + "together (under a camera or a 3D transform, with pixelDensity below 1, with a transform "
                + "that is not finite, or because the surface to draw them on could not be made), so the "
                + "opacity was applied to each part. Where the parts overlap the result is more opaque than in "
                + "the SVG")
        var perShape = placement
        perShape.fill = Self.fade(placement.fill, by: group.opacity)
        placeComposed(shape, in: group.runs, groups: inner, at: perShape)
    }

    /// 形自身の座標の箱を `matrix` で置いた先の外接。角が数でない・無限なら `nil`。
    private static func placedBox(_ box: PlaneBox, by matrix: simd_float4x4) -> PlaneBox? {
        var placed: PlaneBox?
        for corner in [
            SIMD2(box.minX, box.minY), SIMD2(box.maxX, box.minY), SIMD2(box.maxX, box.maxY), SIMD2(box.minX, box.maxY),
        ] {
            let moved = matrix * SIMD4<Float>(corner.x, corner.y, 0, 1)
            guard moved.x.isFinite, moved.y.isFinite else { return nil }
            placed.include(SIMD2(moved.x, moved.y))
        }
        return placed
    }

    /// 置き場所の色に、不透明度 `opacity` を掛けた色 (乗算済み)。色が無ければ、不透明度だけの白。
    private static func fade(_ tint: LinearRGBA?, by opacity: Float) -> LinearRGBA {
        LinearRGBA(
            premultipliedRed: (tint?.red ?? 1) * opacity, green: (tint?.green ?? 1) * opacity,
            blue: (tint?.blue ?? 1) * opacity, alpha: (tint?.alpha ?? 1) * opacity)
    }

    /// 記録した区間の設定へ移って `place` で頂点を積み、置く側の設定へ戻す。
    ///
    /// **記録した区間を置き直す口は、どれもここを通る** — 保持した形 (``shape(_:at:)``) と、
    /// 粒の板の 2 経路 (`placeFromGPU` / `placeFromCPU`) である。区間の設定
    /// (混ぜ方・貼る絵の面・塗り) の出入りを口ごとに写して書いていた頃は、粒の速い経路だけが
    /// 塗りと面の張り直しを落とし、置く時点の `texture()` / `shader()` で描いていた ([#1649])。
    /// 手順を 1 か所に置けば、段を足しても口ごとに足し忘れることが無い。
    ///
    /// 控えて戻すのは**並び全体で 1 度だけ**である。区間ごとに戻すと、続けて置いた形が前の形と
    /// 同じ列に並ばなくなる (移る操作は、同じなら列を閉じない)。
    ///
    /// [#1649]: https://github.com/mokume-metal/mokume/issues/1649
    func replaying(_ runs: some Sequence<Shape.Run>, _ place: (Shape.Run) -> Void) {
        let savedMode = style.blendMode
        let savedTexture = currentTexture

        for run in runs {
            // **記録した面を読む前に整える。** 組んだ後で書き換えた画像は、ここで送らないと
            // 形だけを置くフレームに出ない ([#1253])
            //
            // [#1253]: https://github.com/mokume-metal/mokume/issues/1253
            run.prepareSurfaces()
            // 区間の設定へ移る。**同じなら列は閉じない**ので、続けて置いた形は
            // 前の形と同じ列に並び、描く回数は増えない
            blendMode(run.mode)
            useTexture(run.texture)
            // **塗りも記録したものへ戻す。** 置く時点の shader() で塗ると、組み立てる
            // コードを読んでも何色になるかが分からない形になる (#788)
            usePaint(run.paint)
            if run.source == .solid {
                // **立体は区間を先に開いてから、記録した面を束ね直す。**
                // `beginSolids` は `useFillTexture()` を通るので、**置く側の**
                // `style.picture` で面を選び直してしまう — 置く側は普通 `texture()` を
                // 呼んでいないので焼き場へ倒れ、記録した面が捨てられる ([#914])。
                //
                // 直後に置くと描かれていたのは、`createShape` が `openSource` を
                // `.solid` のまま抜けて `beginSolids` が早期 return するからで、
                // **フレームをまたぐと上書きされる**という非対称になっていた。
                //
                // `beginSolids` の側は触らない。あちらの `useFillTexture()` は
                // その場で並べる頂点 (`inSolidBatch`) にとっては正しい振る舞いである。
                //
                // [#914]: https://github.com/mokume-metal/mokume/issues/914
                beginSolids()
                useTexture(run.texture)
            }
            place(run)
        }

        // 記録した設定を外へ漏らさない。**戻す操作が列を閉じる**ので、いま置いた
        // 頂点は区間の設定で描かれる
        blendMode(savedMode)
        useTexture(savedTexture)
        stopReplayingPaint()
    }

    /// 平面の区間を置く。**立体の列が開いていれば閉じる** (呼び出し順どおりに重ねる)。
    ///
    /// **掛ける色が半透明なら、不透明の線の区間は、引いて積んだ頂点に差し替える**
    /// ([#1829]・[#1920])。不透明の線は記録のとき片を重ねたまま積む
    /// (``Canvas/strokeOverlapsShow``) ので、そのまま半透明にすると角と継ぎ目だけが濃くなる。
    /// 色なしと不透明の色は、これまでどおり重ねたまま置く — 差し替えるのは、置き場所の色の
    /// 不透明度 (``LinearRGBA/alpha``) が 1 を下回るときだけである。
    ///
    /// **引くのは、その形を半透明の色で最初に置くとき 1 度だけ。** 引いた頂点は形の側
    /// (``CarvedStroke``) に控えるので、2 回目以降は控えた頂点を移して積むだけで済む。
    ///
    /// - Parameter carved: この区間で、引く素材を持つ輪郭 (``Shape/carvedStrokes(within:)``)。
    ///   半透明の色を掛ける置き場所がなければ空でよい
    ///
    /// [#1829]: https://github.com/mokume-metal/mokume/issues/1829
    /// [#1920]: https://github.com/mokume-metal/mokume/issues/1920
    private func place(
        _ run: Shape.Run, of shape: Shape, at placement: Placement, carved candidates: [StrokeRange]
    ) {
        // 置き場所の変換と合わせた行列で置き方を決める (#3830)。視点を決めた・奥行きのある置き場所は、寝かせた
        // 座標へ置き、列の行列が視点を通す
        let view = flatView(of: transform.matrix * placement.transform.matrix)
        let matrix = view.placing.matrix
        // **勾配で塗った区間は、置く変換のぶん勾配の式を直して塗る** (#2433)。頂点は置き場所で動くので、
        // 勾配も形と一緒に動く。置き場所ごとに式が違うので、塗りは置き場所ごとに替わる (列が割れる)。
        // 開く前に替える — 替えると列を閉じる
        if run.paint.shader != nil { usePaint(paint(run.paint, placedBy: matrix)) }
        // **まとめて写してから、その場で移す。** 1 頂点ずつ足すと、置くたびに
        // 溜め場の伸長判定を通ることになる — 保持の速さはここで決まる
        let base = vertices.count
        beginFlat(view: view)
        let runRange = run.start..<(run.start + run.count)
        let tint = placement.fill
        // 差し替える輪郭 (頂点の並びの順)。色を掛けない置き場所は、半透明の分が空になる。
        // 置いた後に細くなる輪郭は、色によらず組み直した頂点で差し替える (#1637)
        let translucent = (tint?.alpha ?? 1) < 1
        let replaced = replacements(
            in: runRange, of: shape, placedBy: matrix, translucent: translucent,
            carved: translucent ? candidates : [])
        if replaced.isEmpty {
            vertices.append(contentsOf: shape.vertices[runRange])
        } else {
            var cursor = run.start
            for (range, replacement, coverage) in replaced {
                vertices.append(contentsOf: shape.vertices[cursor..<range.lowerBound])
                // 組み直した細い輪郭の被覆は、積んだ先の番号へずらして付ける (#1637)
                let at = vertices.count
                vertices.append(contentsOf: replacement)
                for span in coverage {
                    noteCoverage(
                        span.value,
                        in: (at + span.range.lowerBound)..<(at + span.range.upperBound))
                }
                cursor = range.upperBound
            }
            vertices.append(contentsOf: shape.vertices[cursor..<runRange.upperBound])
        }
        let end = vertices.count
        vertices.withUnsafeMutableBufferPointer { buffer in
            for index in base..<end { Self.move(&buffer[index], by: matrix, tint: tint) }
        }
        // **輪郭は、行列を掛けた直後に画面で半画素寄せる** (`Shape.strokeRanges`)。記録の中で
        // 置き直すときは変換がまだ決まらないので寄せず、外側の記録へ区間を渡す。差し替えた
        // 輪郭は頂点の数が変わるので、置いた先の区間はずれを足して求める
        var shift = 0
        var next = 0
        // **型板の区間は図形ごとにまとめる** (#3580)。同じ図形の番号 (``StrokeRange/figure``) で続く輪郭が 1 つの
        // 区間になる。**入れるかも図形ごとに決める** — 輪郭が 1 つでも入るなら図形全体を入れる (その場で描くときの
        // ``Canvas/strokingOneFigure(_:)`` と同じ単位。一様でない拡大で一部の輪郭だけが細くなっても図形を割らない)。
        // 記録の中で置き直すときは、置くたびに番号を振り直して外側の記録へ渡す (同じ形を 2 回置けば別々の図形)
        var section: (figure: Int?, range: Range<Int>, takes: Bool)?
        var figureIDs: [Int: Int] = [:]
        func closeSection() {
            if let open = section, open.takes { noteFlatStrokeSection(open.range) }
            section = nil
        }
        // 区間だけを読む。`StrokeRange` ごと写すと、置くたびに引いた頂点の参照を数え直す
        for index in shape.strokeRanges.indices {
            let whole = shape.strokeRanges[index].range
            guard whole.overlaps(runRange) else { continue }
            // 手前にある差し替え (刻み直した楕円・弧の塗り・#1645) の頂点数の違いも、ずれへ足す
            while next < replaced.count, replaced[next].range.upperBound <= whole.lowerBound {
                shift += replaced[next].vertices.count - replaced[next].range.count
                next += 1
            }
            let lower = max(whole.lowerBound, runRange.lowerBound)
            let upper = min(whole.upperBound, runRange.upperBound)
            let placed: Range<Int>
            var carved: CarvedStroke?
            var thin: ThinStrokeRecipe?
            // 置いた後に細くなって組み直した輪郭か (被覆を持つ)。細い片は色によらず重なりが絵に出る
            var rebuiltThin = false
            if next < replaced.count, replaced[next].range == whole {
                rebuiltThin = !replaced[next].coverage.isEmpty
                // 差し替えた頂点 (引いて積んだ・細さを補って組み直した) は、色と太さが確定している。
                // 外側の記録へは、この頂点の区間として渡す
                let count = replaced[next].vertices.count
                let start = lower - run.start + base + shift
                placed = start..<(start + count)
                shift += count - whole.count
                next += 1
                // **細さは外側を置くまで決まらないので、組み直す素材は持ち越す** (#1637)。半透明の
                // 色で引いて積んだ頂点に差し替えた輪郭も、外側を縮めて置けば細くなる
                // (記録の中で差し替わるのは、引いて積んだ頂点だけ。外側の記録の頂点は引いてある)
                if recordingShape, let source = shape.strokeRanges[index].thin {
                    thin = source.moved(by: matrix, tint: tint, carvedNow: true)
                }
            } else {
                placed = (lower - run.start + base + shift)..<(upper - run.start + base + shift)
                // 外側の記録へは、引く素材・組み直す素材も移して渡す (使うのは外側を置くとき)。
                // **その場で描くときは要らない** — 置く数だけ素材の箱を作ることになる。区間の一部
                // だけを置くときは、素材も一部になってしまうので持ち越さない
                // (`Optional.map` に閉包を渡さず `if let` で受ける — 隔離の実行時検査を払う・#1779)
                if recordingShape, lower == whole.lowerBound, upper == whole.upperBound {
                    if let source = shape.strokeRanges[index].carved {
                        carved = CarvedStroke(moving: source, by: matrix, tint: tint)
                    }
                    if let source = shape.strokeRanges[index].thin {
                        thin = source.moved(by: matrix, tint: tint, carvedNow: false)
                    }
                }
            }
            let figure = shape.strokeRanges[index].figure
            if recordingShape {
                var placedFigure: Int?
                if let figure {
                    placedFigure = figureIDs[figure] ?? placed.lowerBound
                    figureIDs[figure] = placedFigure
                }
                recordedStrokeRanges.append(
                    StrokeRange(
                        placed, carved: carved, thin: thin, figure: placedFigure,
                        stacked: shape.strokeRanges[index].stacked))
                continue
            }
            vertices.withUnsafeMutableBufferPointer { buffer in
                for index in placed { buffer[index].position += 0.5 }
            }
            // 1 つの領域として引けない輪郭で、重なりが絵に出る置き方なら、型板の区間に入れる (記録のときに
            // 引かずに積んである・``Canvas/strokeOutlineAsStyled(_:discSegments:)``)
            // `stacked` だけを読む (区間を丸ごと写さない)
            let stacked = shape.strokeRanges[index].stacked
            let stencils =
                !placed.isEmpty && stacked
                && (rebuiltThin
                    || Self.overlapsShow(
                        blendMode: run.mode, shaded: run.paint.shader != nil,
                        alpha: shape.vertices[whole.lowerBound].color.w * (tint?.alpha ?? 1)))
            if let open = section, figure != nil, open.figure == figure, open.range.upperBound == placed.lowerBound {
                section = (figure, open.range.lowerBound..<placed.upperBound, open.takes || stencils)
            } else {
                closeSection()
                section = (figure, placed, stencils)
            }
        }
        closeSection()
        // 記録の中で置き直すときは、楕円・弧の塗りを刻み直す素材も外側の記録へ渡す (使うのは外側を
        // 置くとき・#1645)。**その場で置くときは要らない。** 塗りは半画素寄せないので、区間の
        // 番号だけを求める
        if recordingShape, !shape.fillRanges.isEmpty {
            var fillShift = 0
            var fillNext = 0
            for fill in shape.fillRanges {
                let whole = fill.range
                guard whole.lowerBound >= runRange.lowerBound,
                    whole.upperBound <= runRange.upperBound
                else { continue }
                while fillNext < replaced.count,
                    replaced[fillNext].range.upperBound <= whole.lowerBound
                {
                    fillShift += replaced[fillNext].vertices.count - replaced[fillNext].range.count
                    fillNext += 1
                }
                let start = whole.lowerBound - run.start + base + fillShift
                recordedFillRanges.append(
                    RingFillRange(
                        start..<(start + whole.count),
                        recipe: fill.recipe.moved(by: matrix, tint: tint)))
            }
        }
    }

    /// 平面の区間 `runRange` で、記録した頂点の代わりに積む輪郭 (頂点の並びの順)。
    ///
    /// - 置いた後に描く画素で 1 画素より細くなる輪郭は、広げて組み直した頂点 (#1637・
    ///   ``Canvas/thinVertices(_:placedBy:cache:stroke:)``)。**記録の中で置き直すときは判断しない** —
    ///   外側を置くまで行列が決まらないので、素材を外側の記録へ渡す
    /// - そうでなく、置いた後の拡大で円板や周の分割数が記録のときより増える輪郭は、刻み直して
    ///   頂点 (#1645・``Canvas/rescaledVertices(_:placedBy:translucent:cache:stroke:)``)。**積み方は
    ///   記録のときに合わせる** — 不透明の線は重ねたまま積み、半透明の色を掛けて置くときだけ引く。
    ///   楕円・弧の塗りも、刻み直した頂点で差し替える
    ///   (``Canvas/rescaledFillVertices(_:placedBy:cache:fill:)``)。
    ///   **拡大して置くときだけ調べる**。縮めて置くときも、記録の中で置き直すときも調べない
    /// - そうでなく `carved` に含まれる輪郭は、引いて積んだ頂点 (半透明の色を掛けて置くとき)
    /// - 置いた後に描く画素で 1 画素より細くなる名指しの基本図形の塗りは、広げて組み直した頂点
    ///   (#1934・``Canvas/thinFillVertices(_:placedBy:cache:fill:)``)。楕円の刻み直しより先に見る。
    ///   形の中で最も細い塗りでも細くならなければ走査しない
    ///
    /// 区間を跨ぐ輪郭は差し替えない (素材は輪郭ひとつぶんなので、一部だけは置けない)。
    private func replacements(
        in runRange: Range<Int>, of shape: Shape, placedBy matrix: simd_float4x4,
        translucent: Bool, carved: [StrokeRange]
    ) -> [(range: Range<Int>, vertices: [ShapeVertex], coverage: [CoverageSpan])] {
        // 形の中で最も細い輪郭でも細くならなければ、走査しない (いちばんよくある置き方)。
        // 2 つの行列の最小の特異値の積は、積の行列の最小の特異値を越えない
        let mayThin =
            !recordingShape
            && Self.thinnestDrawnWeight(shape.thinnestRecordedWeight, by: drawnLinear(matrix)) < 1
        // 拡大して置くときだけ、周と円板の刻みが記録のときより増えうる。**拡大率が 1 を越えなければ、
        // どの輪郭も増えない** (分割数は半径の単調な関数で、行列の積の最大の特異値は特異値の積を
        // 越えない)。形が周も円板も持たなければ、それも走査しない (#1645)
        let mayRescale = !recordingShape && shape.mayRescale && Self.splitScale(of: matrix) > 1
        // 細い塗りも同じ見積もりで、形の中で最も細い名指しの基本図形の塗りから測る (#1934)
        let mayThinFill =
            !recordingShape
            && Self.thinnestDrawnWeight(shape.thinnestRecordedFill, by: drawnLinear(matrix)) < 1
        guard mayThin || mayRescale || mayThinFill || !carved.isEmpty else { return [] }
        var found: [(range: Range<Int>, vertices: [ShapeVertex], coverage: [CoverageSpan])] = []
        var carvedIndex = 0
        for index in shape.strokeRanges.indices {
            let stroke = shape.strokeRanges[index]
            guard !stroke.range.isEmpty, stroke.range.lowerBound >= runRange.lowerBound,
                stroke.range.upperBound <= runRange.upperBound
            else { continue }
            while carvedIndex < carved.count,
                carved[carvedIndex].range.lowerBound < stroke.range.lowerBound
            {
                carvedIndex += 1
            }
            if mayThin, let recipe = stroke.thin,
                let rebuilt = thinVertices(
                    recipe, placedBy: matrix, cache: shape.thinCache, stroke: index)
            {
                found.append((stroke.range, rebuilt.vertices, rebuilt.coverage))
            } else if mayRescale, let recipe = stroke.thin,
                let rebuilt = rescaledVertices(
                    recipe, placedBy: matrix, translucent: translucent, cache: shape.thinCache,
                    stroke: index)
            {
                found.append((stroke.range, rebuilt, []))
            } else if carvedIndex < carved.count, carved[carvedIndex].range == stroke.range {
                found.append((stroke.range, carved[carvedIndex].carved?.vertices ?? [], []))
            }
        }
        if mayRescale || mayThinFill {
            let before = found.count
            for index in shape.fillRanges.indices {
                let fill = shape.fillRanges[index]
                guard !fill.range.isEmpty, fill.range.lowerBound >= runRange.lowerBound,
                    fill.range.upperBound <= runRange.upperBound
                else { continue }
                if mayThinFill,
                    let rebuilt = thinFillVertices(
                        fill.recipe, placedBy: matrix, cache: shape.thinCache, fill: index)
                {
                    found.append((fill.range, rebuilt.vertices, rebuilt.coverage))
                } else if mayRescale,
                    let rebuilt = rescaledFillVertices(
                        fill.recipe, placedBy: matrix, cache: shape.thinCache, fill: index)
                {
                    found.append((fill.range, rebuilt, []))
                }
            }
            // 塗りは輪郭より先に積まれる。頂点の並びの順に直す
            if found.count > before {
                found.sort { $0.range.lowerBound < $1.range.lowerBound }
            }
        }
        return found
    }

    /// 頂点を置き場所へ移す。行列を掛け、置き場所の色を掛ける。
    @inline(__always)
    private static func move(_ vertex: inout ShapeVertex, by matrix: simd_float4x4, tint: LinearRGBA?) {
        let point = SIMD4<Float>(vertex.position.x, vertex.position.y, 0, 1)
        let moved = matrix * point
        vertex.position = SIMD2<Float>(moved.x, moved.y)
        // 置き場所の色は**掛かる**。渡さなければ何も掛からない
        if let tint {
            let color = vertex.color
            vertex.color = SIMD4<Float>(
                color.x * tint.red, color.y * tint.green, color.z * tint.blue, color.w * tint.alpha)
        }
    }

    /// 引いて積んだ頂点を、区間の頂点と同じように置き場所へ移した写し。
    static func moved(
        _ vertices: [ShapeVertex], by matrix: simd_float4x4, tint: LinearRGBA?
    ) -> [ShapeVertex] {
        var vertices = vertices
        for index in vertices.indices { move(&vertices[index], by: matrix, tint: tint) }
        return vertices
    }

    /// 基本図形の区間を置く。**開いている平面・立体の列は閉じる** (呼び出し順どおりに重ねる)。
    ///
    /// 記録した置き場所は形自身の座標なので、いまの変換と置き場所の変換を合成して
    /// 掛ける。頂点を 1 つも触らないので、**円を含む形も、頂点を並べた形と同じ速さで置ける**。
    private func placeForms(_ run: Shape.Run, of shape: Shape, at placement: Placement) {
        // 置き場所の変換と合わせた置き方 (#3830・平面の区間と同じ)
        let view = flatView(of: transform.matrix * placement.transform.matrix)
        let matrix = view.placing.matrix
        for form in shape.forms[run.start..<(run.start + run.count)] {
            let moved = form.placed(by: matrix, tint: placement.fill)
            // 潰れた変換で置いた形は面積を持たない (直に描いたときと同じく何も出ない)
            guard moved.isPlaceable else { continue }
            // 細い塗り (と輪郭の帯の細い穴・#2186) は**置いた後の変換で**判定する — 記録した
            // ときの大きさが同じでも、縮めて置けば細くなる
            beginForm(
                flags: moved.meta.w,
                thinFill: moved.mayHaveThinPart(unitsPerDrawnPixel: unitsPerDrawnPixel),
                obliqueEdge: moved.mayHaveObliqueEdge(unitsPerDrawnPixel: unitsPerDrawnPixel), view: view)
            formInstances.append(moved)
        }
    }

    /// 立体の区間を置く。
    ///
    /// 位置と一緒に**面の向きも移す** — 移さないと、回して置いた形だけ光が付いて
    /// 回らない。位置と違って向きには軸ごとの倍率が逆に効くので、専用の行列を使う。
    private func placeSolid(_ run: Shape.Run, of shape: Shape, at placements: ArraySlice<Placement>) {
        // 閉包を標準ライブラリの高階関数へ渡さずにループで組む。main actor の文脈の閉包は
        // 要素ごとに隔離の実行時検査を払う (#1779)
        var instances: [SolidInstance] = []
        instances.reserveCapacity(placements.count)
        for placement in placements {
            let combined = Transform(matrix: transform.matrix * placement.transform.matrix)
            instances.append(
                SolidInstance(
                    matrix: combined.matrix, normalMatrix: combined.normalMatrix,
                    // 記録した頂点が色を持つので、置き場所は**白** (掛けても
                    // 変わらない)。渡された色があればそれを掛ける
                    color: placement.fill
                        ?? LinearRGBA(premultipliedRed: 1, green: 1, blue: 1, alpha: 1)))
        }
        // 記録した形 1 つずつの部品 (``SolidPart``) を持ち歩く。どの部品を裏 → 表で描くかは、
        // 記録したときのスタイルと置き場所の色で決まる (``Shape/solidParts``)
        placeSolid(run, of: shape, instances: instances, carriesParts: true)
    }

    /// 立体の区間を、組み上がった置き場所ぶんだけ置く。
    ///
    /// **置き場所から行列を組むのは呼ぶ側**で、ここは列へ積むだけを持つ。粒の参照の経路は
    /// 板を視点へ向けた行列を自分で組むので、``Placement`` を通らずにここへ来る。
    ///
    /// **組み立ての中で置き直すときは、置き場所ごとに頂点へ焼く** ([#1297])。記録は置き場所を
    /// 持ち歩かないので、置き場所を並べたままだと、中で書いた変換が外側の記録から落ちる
    /// (組み込みの形の ``placeMesh(_:winding:mesh:)`` と同じ理由)。
    ///
    /// **立体の線を持つ区間も、置き場所ごとに頂点へ焼く** ([#1547])。線の帯は視点に
    /// 合わせて組むので、置き場所の行列を掛けただけでは向き・幅・目の側への寄せが記録した
    /// ときのまま残る。焼いた後で、線の頂点の位置だけを置いた後の点で組み直す
    /// (``appendPlacedSolidVertices(_:indices:strokes:placedBy:parts:)``)。線を持たない区間は並べたまま置く。
    ///
    /// [#1297]: https://github.com/mokume-metal/mokume/issues/1297
    /// [#1547]: https://github.com/mokume-metal/mokume/issues/1547
    ///
    /// `carriesParts` が真なら、記録した形 1 つずつの部品 (``Shape/solidParts``) を列へ渡す。
    /// 裏面が絵に出うる部品は、置き場所ごとに裏 → 表の順で描かれる (``Batch/backFaceParts``)。
    /// **粒は渡さない** — 板 1 枚で自分の面が自分を隠すことが無く、描き分けると描く回数が粒の
    /// 数だけ増える。
    func placeSolid(
        _ run: Shape.Run, of shape: Shape, instances: some Collection<SolidInstance>,
        carriesParts: Bool = false, isParticles: Bool = false
    ) {
        beginSolids()
        let parts = carriesParts ? shape.solidParts(in: run) : []
        let runRange = run.start..<(run.start + run.count)
        var pieces: [SolidStrokePiece] = []
        for piece in shape.solidStrokes where runRange.contains(piece.vertexStart) {
            pieces.append(piece)
        }
        if recordingShape || !pieces.isEmpty {
            let vertices = shape.solidVertices[runRange]
            let indices: ArraySlice<UInt32>? =
                run.isIndexed
                ? shape.solidIndices[run.indexStart..<(run.indexStart + run.indexCount)] : nil
            let gpuStrokes = retainedGPUStrokes(in: run, of: shape)
            if !gpuStrokes.isEmpty {
                for instance in instances {
                    placeSplittingGPUStrokes(
                        run, of: shape, pieces: pieces, gpuStrokes: gpuStrokes, parts: parts,
                        by: instance)
                }
                return
            }
            for instance in instances {
                appendPlacedSolidVertices(
                    vertices, indices: indices, strokes: pieces, placedBy: instance, parts: parts)
            }
            return
        }
        // 形の立体の頂点と添字を GPU の置き場に持てる区間は、溜め場へ積まずにそこから読む (#2791)。
        // 粒の板など ``placeSolid`` を部品なしで呼ぶ口は、これまでの経路のまま
        let owned = carriesParts ? ownedFill(for: shape) : nil
        var remaining = instances[...]
        while let first = remaining.first {
            // **頂点は列ごとに 1 度だけ置く。** 上限に達したら列を閉じて置き直す —
            // 描く回数が増えるだけで、絵は 1 ビットも変わらない
            //
            // **鏡映の符号が変わったときも開き直す** ([#1446])。表の巻き方は列ごとに 1 つ
            // (``Canvas/Batch/frontFacing``) なので、鏡映した置き場所と鏡映していない置き場所は
            // 同じ列に並べられない
            //
            // [#1446]: https://github.com/mokume-metal/mokume/issues/1446
            let mirrored = first.isMirrored
            let start =
                owned.map { openOwnedRetainedSolid(run, of: shape, in: $0, mirrored: mirrored) }
                ?? openRetainedSolid(run, of: shape, mirrored: mirrored, isParticles: isParticles)
            // 部品を列の描く単位へ写す。頂点も添字も、形の中の位置から写した先までずらすだけ。
            // 置き場所の色で立つ部品は、置き場所の印 (``OpenSolid/backFaceInstances``) で表す —
            // 部品に印を付けると、同じ列の不透明の置き場所まで 2 回で描く
            if let open = openSolid, !parts.isEmpty {
                let shift = run.isIndexed
                    ? (open.indexStart ?? 0) - run.indexStart : open.vertexStart - run.start
                var moved: [SolidPart] = []
                moved.reserveCapacity(parts.count)
                for part in parts { moved.append(part.shifted(by: shift)) }
                openSolid?.parts = moved
            }
            while let instance = remaining.first, instance.isMirrored == mirrored,
                !isBatchFull(solidInstances.count, since: start)
            {
                solidInstances.append(instance)
                if !parts.isEmpty, placementShowsBackFaces(instance, styled: false) {
                    openSolid?.backFaceInstances.append(solidInstances.count - 1 - start)
                }
                remaining = remaining.dropFirst()
            }
        }
    }

    /// 区間の中で、置くときに GPU で組める線 (``Shape/gpuStrokes``・#1756)。組めない区間なら空。
    ///
    /// **記録の中で置き直すときは使わない** — 外側の記録は頂点と線の元で持ち歩く (入れ子)。
    /// 添字を持つ区間・通常以外の混ぜ方の区間も、CPU の帯のまま置く。
    private func retainedGPUStrokes(in run: Shape.Run, of shape: Shape) -> [RetainedGPUStroke] {
        guard placesRetainedStrokesOnGPU, !recordingShape, !run.isIndexed, run.mode == .blend,
            !shape.gpuStrokes.isEmpty
        else { return [] }
        let runRange = run.start..<(run.start + run.count)
        var strokes: [RetainedGPUStroke] = []
        for stroke in shape.gpuStrokes
        where runRange.contains(stroke.vertices.lowerBound)
            && stroke.vertices.upperBound <= runRange.upperBound
        {
            strokes.append(stroke)
        }
        return strokes
    }

    /// 保持した形の区間を 1 か所に置く。**GPU で組める線はその区間を積まずに GPU の列で描き、
    /// 残りは焼いて積む** (#1756)。
    ///
    /// 区間は記録した順に割るので、塗り → 線 → 次の形の塗り … の重ね順は CPU で置いたときと
    /// 同じである (全部の塗り → 全部の線へ並べ替えない)。置き場所の色で線が透ける・骨が
    /// 作れない線は割らずに、焼いた帯のまま置く。
    private func placeSplittingGPUStrokes(
        _ run: Shape.Run, of shape: Shape, pieces: [SolidStrokePiece],
        gpuStrokes: [RetainedGPUStroke], parts: [SolidPart], by instance: SolidInstance
    ) {
        func placeBaked(_ segment: Range<Int>) {
            guard !segment.isEmpty else { return }
            var inside: [SolidStrokePiece] = []
            for piece in pieces where segment.contains(piece.vertexStart) { inside.append(piece) }
            // 区間に収まる部品だけを渡す (線で割った区間を跨ぐ部品は無い — 部品は塗りの区間で、
            // 線はその後ろに積まれる)
            appendPlacedSolidVertices(
                shape.solidVertices[segment], indices: nil, strokes: inside, placedBy: instance,
                parts: parts)
        }
        var cursor = run.start
        for stroke in gpuStrokes {
            // 置き場所の色は線にも掛かる (焼いた頂点に掛かるのと同じ式)。透けたら GPU の
            // 条件 (不透明) から外れるので、焼いた帯のまま置く。骨の円板で刻みが足りない太さの
            // 丸い端 (#2011) も同じく、焼いた帯 (置くときに組み直す) のまま置く
            let color = SIMD4(stroke.color.red, stroke.color.green, stroke.color.blue, stroke.color.alpha)
                * instance.color
            guard color.w == 1, case .mesh(let solid) = stroke.source,
                let (geometry, geometryScale) = gpuStrokeGeometry(
                    of: stroke.source, weight: stroke.weight, cap: stroke.cap, mesh: { solid.make() })
            else { continue }
            placeBaked(cursor..<stroke.vertices.lowerBound)
            openGPUStroke(
                of: stroke.source, geometry: geometry, matrix: instance.matrix * stroke.matrix,
                weight: stroke.weight, cap: stroke.cap,
                color: LinearRGBA(
                    premultipliedRed: color.x, green: color.y, blue: color.z, alpha: color.w),
                uv: stroke.uv, geometryScale: geometryScale)
            cursor = stroke.vertices.upperBound
        }
        placeBaked(cursor..<(run.start + run.count))
    }

    /// 保持した形の区間を置き場所で焼いて積み、**区間の中の立体の線は、置いた後の点で組み直して
    /// 差し込む** ([#1547]・[#1893])。
    ///
    /// 線は記録した区間を丸ごと、組み直した頂点に差し替える (``SolidStrokePiece``)。組み直すのは
    /// その場の線と同じ手順で、頂点の数は記録と違ってよい。差し込むのは記録した区間のあった所
    /// なので、塗りとの重ね順は変わらない。添字の列では、線の頂点は自分の番号を名乗って並んで
    /// いる (`appendSolidVertex`) ので、その並びを組み直した頂点の番号の並びに差し替え、後ろの
    /// 頂点を指す番号はずれのぶんだけ送る。線の頂点は置き場所の色と白い区画を、記録した区間の
    /// 先頭の頂点から受け継ぐ (線 1 本は 1 色で積まれる)。
    ///
    /// 鏡映する置き場所では、添字を持たない区間の三角形を 1 枚ずつ裏返す (焼いた頂点と同じ)。
    ///
    /// **組み直した線のうち重なりが絵に出るもの (``solidStrokeOverlapsShow(alpha:)``) は、線 1 本を 1 回だけ
    /// 混ぜる区間として列に覚える** ([ADR-0046]・[#3577])。その場で組む線と同じ約束で、置く向きによらず、
    /// 折れ目・端・稜の集まる点も、奥行きの違う稜が画面で交わる所も 1 回になる。区間は塗りの部品の外に
    /// あり、同じ列の部品は裏 → 表のまま描く (`Canvas.encodeBackThenFront`)。
    ///
    /// **組み立ての中では組み直さず、焼いた頂点のまま線を外側の記録へ渡す。** 置き場所が決まる
    /// のは外側の形を置くときなので、そこで組み直す (``createShape(_:)``)。
    ///
    /// - Parameter strokes: 区間の中の線。`vertexStart` は `vertices` の番号 (形の頂点の並びの番号)
    ///
    /// [ADR-0046]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0046-stroke-stencil.md
    /// [#1547]: https://github.com/mokume-metal/mokume/issues/1547
    /// [#1893]: https://github.com/mokume-metal/mokume/issues/1893
    /// [#3577]: https://github.com/mokume-metal/mokume/issues/3577
    private func appendPlacedSolidVertices(
        _ vertices: ArraySlice<SolidVertex>, indices: ArraySlice<UInt32>?, strokes: [SolidStrokePiece],
        placedBy instance: SolidInstance, parts: [SolidPart]
    ) {
        if recordingShape || strokes.isEmpty {
            let base = solidVertices.count
            appendPlacedSolidVertices(vertices, indices: indices, placedBy: instance, parts: parts)
            guard recordingShape else { return }
            for piece in strokes {
                var moved = piece.moved(by: instance.matrix)
                moved.vertexStart = base + (piece.vertexStart - vertices.startIndex)
                if instance.isMirrored && indices == nil { moved.isReversed.toggle() }
                recordedSolidStrokes.append(moved)
            }
            return
        }
        let lower = vertices.startIndex
        // 差し込んだ後の頂点の並び (置き場所を掛けたもの)。記録した番号 → 並びの位置。線の区間は、
        // 先頭だけが組み直した頂点の区間の先頭を指し、残りは -1
        var placed: [SolidVertex] = []
        placed.reserveCapacity(vertices.count)
        var numbers = [Int](repeating: -1, count: vertices.count)
        // `stenciled` は 1 回だけ混ぜる線か (ADR-0046・`solidStrokeOverlapsShow(alpha:)`)
        var blocks: [(recorded: Range<Int>, placed: Range<Int>, stenciled: Bool)] = []
        var cursor = lower
        func appendBaked(upTo end: Int) {
            while cursor < end {
                numbers[cursor - lower] = placed.count
                placed.append(instance.placing(vertices[cursor]))
                cursor += 1
            }
        }
        // 被覆が 1 未満の線があるか。**印は列を開いた後に立てる** — 先に立てると、頂点を積む
        // ときに開き直す列 (`openFreeformSolid` が閉じる前の列) へ印が渡って下ろされる (#1637)
        var thin = false
        for piece in strokes.sorted(by: { $0.vertexStart < $1.vertexStart }) {
            appendBaked(upTo: piece.vertexStart)
            var prototype = instance.placing(vertices[piece.vertexStart])
            let (corners, coverage) = rebuiltSolidStroke(piece.moved(by: instance.matrix))
            // 被覆も置く面で決まる (#1637)。線の頂点なので 0 にはならない
            prototype.stroke = coverage
            if coverage < 1 { thin = true }
            let start = placed.count
            for corner in corners {
                var vertex = prototype
                vertex.position = corner.position
                vertex.shapePosition = corner.shape
                // 細い線の帯は、帯ごとに画面の向きで被覆が違う (#3734)
                vertex.stroke = corner.coverage
                placed.append(vertex)
            }
            numbers[piece.vertexStart - lower] = start
            // 置き場所の色を掛けた不透明度で決める — 不透明の線も、透けた色で置けば重なりが絵に出る
            blocks.append((
                piece.vertexStart..<(piece.vertexStart + piece.vertexCount), start..<placed.count,
                solidStrokeTakesSection(
                    alpha: prototype.color.w, coverage: coverage, isLonePoint: piece.isLonePoint)))
            cursor = piece.vertexStart + piece.vertexCount
        }
        appendBaked(upTo: vertices.endIndex)

        // 読む順も差し替える。線の頂点は自分の番号を順に名乗っているので、先頭で組み直した頂点の
        // 番号を並べ、残りは捨てる。記録した読む順の位置 → 差し替えた位置も控える (部品を写すため)
        var order: [UInt32]?
        var positions: [Int] = []
        // 1 回だけ混ぜる線の区間。添字を持つなら差し替えた読む順の並び、持たなければ並びの位置で数える
        var strokeSections: [Range<Int>] = []
        if let indices {
            var heads: [Int: Int] = [:]
            for (offset, block) in blocks.enumerated() { heads[block.recorded.lowerBound] = offset }
            var built: [UInt32] = []
            built.reserveCapacity(indices.count)
            positions.reserveCapacity(indices.count)
            for index in indices {
                positions.append(built.count)
                let number = Int(index)
                if let block = heads[number] {
                    let start = built.count
                    for placedIndex in blocks[block].placed { built.append(UInt32(placedIndex)) }
                    if blocks[block].stenciled { strokeSections.append(start..<built.count) }
                } else if numbers[number - lower] >= 0 {
                    built.append(UInt32(numbers[number - lower]))
                }
            }
            order = built
        } else {
            for block in blocks where block.stenciled { strokeSections.append(block.placed) }
        }
        // 塗りの部品を差し込んだ後の位置へ写す (部品は塗りの区間で、線の区間を跨がない)
        var movedParts: [SolidPart] = []
        for part in parts {
            if indices != nil {
                guard part.isIndexed, let indices, indices.indices.contains(part.range.lowerBound),
                    part.range.upperBound <= indices.endIndex
                else { continue }
                let start = positions[part.range.lowerBound - indices.startIndex]
                movedParts.append(SolidPart(
                    range: start..<(start + part.range.count), isIndexed: true,
                    showsBackFaces: part.showsBackFaces, insideOut: part.insideOut))
            } else {
                guard !part.isIndexed, vertices.indices.contains(part.range.lowerBound),
                    part.range.upperBound <= vertices.endIndex, numbers[part.range.lowerBound - lower] >= 0
                else { continue }
                let start = numbers[part.range.lowerBound - lower]
                movedParts.append(SolidPart(
                    range: start..<(start + part.range.count), isIndexed: false,
                    showsBackFaces: part.showsBackFaces, insideOut: part.insideOut))
            }
        }
        appendPlacedSolidVertices(
            placed[...], indices: order?[...], placedBy: .identity, parts: movedParts,
            showsBackFaces: placementShowsBackFaces(instance, styled: false),
            mirrored: instance.isMirrored, strokeSections: strokeSections)
        if thin { openBatchHasThinCoverage = true }
    }

    /// 保持した形の頂点を積んで、置き場所を入れる列を開く。返すのはその列の先頭。
    ///
    /// **先頭を返すのは、上限に達したかを同じ形で数えるため** (``Canvas/isBatchFull(_:since:)``)。
    /// `openSolid` から読み直すと、開いた直後に強制開示が要る。`mirrored` はこの列に入れる
    /// 置き場所の鏡映の符号 (``Canvas/OpenSolid/isMirrored``)。
    ///
    /// `external` を渡すと、置き場所を溜め場ではなく外の置き場から取る列になる
    /// (``Canvas/OpenSolid/external``)。粒の速い経路だけが使う。**頂点の積み直しは同じ手順を
    /// 通す** — 粒の側に写して持つと、ここに段を足した日に粒だけが落とす ([#1649] の反証)。
    ///
    /// [#1649]: https://github.com/mokume-metal/mokume/issues/1649
    @discardableResult
    func openRetainedSolid(
        _ run: Shape.Run, of shape: Shape, mirrored: Bool, external: ExternalInstances? = nil,
        isParticles: Bool = false
    ) -> Int {
        closeBatch()
        let start = solidVertices.count
        solidVertices.append(
            contentsOf: shape.solidVertices[run.start..<(run.start + run.count)])
        // **読む順も一緒に積み直す。** 積まずに開くと、添字を持つ形が置いた瞬間に
        // 非添字の経路へ落ち、頂点を 3 つずつ束ねただけの並びとして描かれる。
        // 値は形自身の 0 起点なので、写した先までのずれを足す
        let indexStart = run.isIndexed ? solidIndices.count : nil
        if run.isIndexed {
            // ずれは負にもなる (形の中での位置より、溜め場の末尾が手前のことがある)
            let shift = start - run.start
            solidIndices.reserveCapacity(solidIndices.count + run.indexCount)
            for index in shape.solidIndices[run.indexStart..<(run.indexStart + run.indexCount)] {
                solidIndices.append(UInt32(Int(index) + shift))
            }
        }
        retainedSerial += 1
        let instanceStart = solidInstances.count
        // **外の置き場から置き場所を取る列は添字を持てない** (`closeSolidBatch`)。粒の板は
        // 添字を持たない四角なので当たらないが、黙って非添字へ倒さず、ここで止める
        assert(external == nil || !run.isIndexed, "an indexed run cannot read external instances")
        openSolid = OpenSolid(
            source: .retained(serial: retainedSerial), vertexStart: start,
            vertexCount: run.count, indexStart: indexStart, instanceStart: instanceStart,
            external: external, isMirrored: mirrored)
        // 不透明な列の判定が頂点を読み直さずに済むよう、形が持つ答えを写す (#2366)
        openSolid?.retainedVerticesAreOpaque = shape.solidAlphaIsOne
        openSolid?.retainedReadsWhiteCell = shape.solidCommonUV == whiteUV
        openSolid?.isParticles = isParticles
        return instanceStart
    }

    /// 置けない置き場所を、初回だけ知らせる。**原因を名指す** — 位置・倍率・回転か、塗り
    /// (`Placement.fill`) か ([#1706] の反証 7)。鍵は 1 つで、初めに言った文面が残る。
    ///
    /// [#1706]: https://github.com/mokume-metal/mokume/issues/1706
    private func warnBadPlacement(geometry: Bool, fill: Bool) {
        let parts = [
            geometry ? "position, scale or rotation" : nil, fill ? "fill" : nil,
        ].compactMap { $0 }.joined(separator: " or ")
        warnOnce(
            .badPlacement,
            "shape(at:): some placements held a value that is not a number, or an infinite one, "
                + "in their \(parts), so those were not placed")
    }
}

extension Canvas.Style {
    /// 描き方のフィールドはこの値のまま、**フレームに属するフィールド (切り抜き・材質・影の
    /// 落とし方と受け方) は `current` のもの**にした値 ([#1684])。
    ///
    /// 形の組み立ての出口 (``Canvas/Manner``) が使う。どのフィールドがフレームに属するかは
    /// ADR-0021 決定 4 の表で、検査の表 (`CanvasTests.FrameState` の `frameStyle`・`ShapeExitTests` の
    /// 「断る」) が同じ 4 つを持つ。`Style` にフィールドを足すと、`ShapeExitTests` がどちらかに
    /// 分けるまで赤になり、「断る」に分けたものがここで書き戻されると赤になる。
    ///
    /// [#1684]: https://github.com/mokume-metal/mokume/issues/1684
    func keepingFrameFields(of current: Self) -> Self {
        var style = self
        style.clip = current.clip
        style.clipShape = current.clipShape
        style.material = current.material
        style.castsShadow = current.castsShadow
        style.receivesShadow = current.receivesShadow
        return style
    }
}
