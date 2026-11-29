// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import MokumeCore

/// 保持した形の検査。GPU を要する。
@Suite(
    "保持した形",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct ShapeTests {
    private func makeCanvas(width: Int = 64, height: Int = 64) throws -> Canvas {
        try CanvasFixture.make(gpu: RenderDevice(), width: width, height: height)
    }

    /// スケッチをウィンドウを出さずに回すランタイム。**GPU は条件の掛かったこの型の本体で作る** (`GPUGateTests`)。
    private func makeRuntime(_ sketch: some Sketch) throws -> SketchRuntime {
        try SketchRuntime(sketch: sketch, gpu: RenderDevice())
    }

    /// 4 隅を 2 枚の三角形で張った立体の面。番号で指すかを選べる。
    private func patch(_ canvas: Canvas, indexed: Bool, x: Float = 0) {
        let corners: [SIMD2<Float>] = [
            SIMD2(x, 0), SIMD2(x + 20, 0), SIMD2(x + 20, 20), SIMD2(x, 20),
        ]
        let order = [0, 1, 2, 0, 2, 3]
        canvas.noStroke()
        canvas.fill(.linear(red: 1, green: 0, blue: 0))
        canvas.beginShape(.triangles)
        canvas.normal(0, 0, 1)
        if indexed {
            for corner in corners { canvas.vertex(corner.x, corner.y, 0) }
            for number in order { canvas.index(number) }
        } else {
            for number in order { canvas.vertex(corners[number].x, corners[number].y, 0) }
        }
        canvas.endShape()
    }

    private func makeDot(_ canvas: Canvas, _ color: LinearRGBA) -> Shape {
        canvas.createShape {
            canvas.noStroke()
            canvas.fill(color)
            canvas.rect(0, 0, 4, 4)
        }
    }

    /// 組み立ての中で変換とスタイルを積んで置く葉。`Sketches/TypeAndImagery.swift` が
    /// `setup()` で書いているのと同じ形である。**頂点の並びで記録する**ので、置かれた
    /// 座標をそのまま読める。
    private func makeLeaf(_ canvas: Canvas) -> Shape {
        canvas.createShape {
            canvas.push()
            canvas.translate(17, 9)
            canvas.rotate(0.7)
            canvas.noStroke()
            canvas.fill(.linear(red: 0, green: 0.8, blue: 0.3))
            canvas.beginShape()
            canvas.vertex(0, -8)
            canvas.vertex(6, 0)
            canvas.vertex(0, 8)
            canvas.vertex(-6, 0)
            canvas.endShape(.close)
            canvas.pop()
        }
    }

    // MARK: - 畳まれていること

    /// 完了条件「組にした形が 1 度の描画に畳まれる」。
    ///
    /// **絵ではなく描画の呼び出し回数で見る。** 子を 1 つずつ描く実装でも絵は同じに
    /// なるので、絵を見ても畳まれているかは判定できない。
    @Test("組にした形は、何個入っていても 1 度の描画で出る")
    func aGroupCollapsesIntoASingleDrawCall() throws {
        let canvas = try makeCanvas()
        let group = Shape.group((0..<500).map { _ in makeDot(canvas, .linear(red: 1, green: 0, blue: 0)) })

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(group, 8, 8)
        }
        #expect(canvas.drawCallsInLastFrame == 1)
        // 矩形は距離関数で描く基本図形なので、頂点ではなく置き場所として記録される (#752)
        #expect(group.vertexCount == 0)
        #expect(group.forms.count == 500)
    }

    @Test("組にしても、区切りの数は増えない")
    func groupingDoesNotAddRuns() throws {
        let canvas = try makeCanvas()
        let one = makeDot(canvas, .linear(red: 1, green: 0, blue: 0))
        #expect(one.drawCallCount == 1)
        #expect(Shape.group([one, one, one]).drawCallCount == 1)
        #expect((one + one).drawCallCount == 1)
    }

    @Test("番号で指した形を保持すると、持ち歩く頂点も面の数だけ増えない")
    func indexedShapeHoldsSharedVertices() throws {
        // #938 の完了条件を数で見る側。**保持した形が物差しになる** —
        // ``Shape/vertexCount`` は公開されているので、利用者からも同じ数が読める
        let canvas = try makeCanvas()
        let expanded = canvas.createShape { patch(canvas, indexed: false) }
        let indexed = canvas.createShape { patch(canvas, indexed: true) }

        #expect(expanded.vertexCount == 6)  // 三角形 2 枚 × 3 点
        #expect(indexed.vertexCount == 4)  // 四角の 4 隅
    }

    @Test("番号で指した形を組にしても、区切りの数は増えない")
    func groupingIndexedShapesDoesNotAddRuns() throws {
        // 番号は並びの位置そのものなので、繋ぐときに値をずらさないと畳めない。
        // 畳めないと**組にしても描く回数が増えない**という ``Shape/drawCallCount`` の
        // 宣言が、番号を使ったときだけ破れる
        let canvas = try makeCanvas()
        let one = canvas.createShape { patch(canvas, indexed: true) }
        #expect(one.drawCallCount == 1)
        #expect(Shape.group([one, one, one]).drawCallCount == 1)
        #expect(Shape.group([one, one, one]).vertexCount == 12)
    }

    @Test("組にして置いた番号の形は、1 つずつ置いたのと同じ絵になる")
    func groupedIndexedShapesMatchSeparatePlacements() throws {
        // 畳むときに番号の値へ写し先のずれを足し忘れると、2 つ目以降が 1 つ目の点を
        // 指す。**中身の違う形を組にしないと出ない** — 同じ形を 2 つ組にした場合は、
        // 間違った先を指しても同じ頂点が並んでいるので絵が変わらない
        let canvas = try makeCanvas()
        let left = canvas.createShape { patch(canvas, indexed: true, x: 0) }
        let right = canvas.createShape { patch(canvas, indexed: true, x: 26) }

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(Shape.group([left, right]), 4, 4)
        }
        let grouped = try canvas.target.encodeForDisplay()

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(left, 4, 4)
            canvas.shape(right, 4, 4)
        }
        let separate = try canvas.target.encodeForDisplay()

        var differing = 0
        for y in 0..<grouped.height {
            for x in 0..<grouped.width where grouped[x, y] != separate[x, y] { differing += 1 }
        }
        #expect(differing == 0)
    }

    @Test("続けて置いた形どうしも、同じ 1 度の描画に並ぶ")
    func consecutiveShapesShareTheSameDrawCall() throws {
        let canvas = try makeCanvas()
        let dot = makeDot(canvas, .linear(red: 0, green: 1, blue: 0))

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            for index in 0..<10 { canvas.shape(dot, Float(index) * 5, 8) }
        }
        #expect(canvas.drawCallsInLastFrame == 1)
    }

    /// 完了条件「大量の要素で、毎フレーム組み立てるより速い」。
    ///
    /// **数字そのものは環境に依るので、倍率にだけ条件を置く。** 保持の意味は
    /// 「組み立て直さずに済む」ことなので、ここが逆転していたら道具として成立しない。
    ///
    /// **最適化した実行ファイルでしか測らない。** 検査用の実行ファイルは既定では
    /// 最適化されておらず、そこで測ると再生側の行列計算が関数呼び出しのまま残り、
    /// 組み立て側との差が実際より小さく出る (実測: 最適化なしで 490ms 対 122ms = 4.0x、
    /// 最適化ありで 28.6ms 対 1.9ms = 15x)。**速さの主張は最適化した実行ファイルに
    /// ついてのもの**なので、測れない構成では測らずに、測っていないことを出力へ出す
    /// (最適化なしでも壁 2 倍は越えるが、debug の数字は性能の根拠にしない)。
    ///
    /// ## なぜ曲線と輪郭を持つ形なのか
    ///
    /// 測る絵は `changelog.d/retained-shapes.feature.md` が数字を引いている形
    /// (「曲線と輪郭を持つ形 2000 個」) と、参照シーンの `drawRetainedShapes`
    /// (`SceneLedgerTests.swift`) が使っている葉に揃えてある。**公開した約束と同じ形で
    /// 測る**のが選ぶ理由で、倍率が大きく出るからではない。
    ///
    /// ## この検査が見ていないもの
    ///
    /// **基本図形だけで組んだ形 (置き場所の経路) の速さは見ていない。** `circle()` や
    /// `rect()` は 1 インスタンス 1 クアッド + 距離関数で描くようになったので
    /// ([#772](https://github.com/mokume-metal/mokume/issues/772))、組み立て直しでも
    /// 置き場所を 1 個 append するだけになった — 再生側 (`placeForms`) も同じ append で
    /// **仕事量が一致し**、倍率は 2.15–2.43x に留まって壁 2 倍がノイズの中に入る
    /// ([#1086](https://github.com/mokume-metal/mokume/issues/1086) で実測)。
    /// **これは退行ではなく `circle()` が 60 倍速くなった成果の裏側**で、速さの根拠は
    /// `placeForms` の実装コメント (「頂点を 1 つも触らないので、円を含む形も、頂点を
    /// 並べた形と同じ速さで置ける」) が持つ。置き場所の経路が**畳まれている**ことは、
    /// この suite の「組にした形は、何個入っていても 1 度の描画で出る」が
    /// `drawCallsInLastFrame` と `Shape/forms` の数で**決定論的に (debug でも)** 見ている。
    ///
    /// ## 1 ウィンドウ目は GPU のフレーム壁を測る
    ///
    /// 暖機で飛んでいるフレームがあると、`measure` の最初のウィンドウは環にした置き場の
    /// 空き待ち ([#754](https://github.com/mokume-metal/mokume/issues/754)) に毎回入り、
    /// CPU の投入費用ではなく GPU のフレーム所要時間を測る。GPU の仕事は組み立て直しでも
    /// 再生でも同じ絵なので、**壁に当たったウィンドウでは両方が同じ数字になり倍率が 1 へ潰れる**
    /// (#1086 が報告した 0.446 対 0.450 がこれである)。だから **CPU の費用が壁より
    /// 十分に高い絵で測る** — 葉 2000 個の組み立て直しは 28ms で、壁 (0.45ms) の 60 倍以上
    /// ある。基本図形だけの絵では届かない。
    @Test(
        "大量の要素では、毎フレーム組み立てるより速い",
        .enabled(if: !isDebugBuild, "最適化していない実行ファイルでは速さを測らない"))
    func replayingBeatsRebuildingForManyElements() throws {
        let canvas = try makeCanvas(width: 256, height: 256)
        let count = 2000

        // 曲線 (bezierVertex) と輪郭 (stroke) を持つ葉。参照シーンの drawRetainedShapes と
        // 同じ組み立てで、頂点を三角形へ開く経路に乗る
        func build(on canvas: Canvas) {
            for index in 0..<count {
                canvas.fill(.linear(red: 0.4, green: 0.85, blue: 0.45))
                canvas.stroke(.linear(red: 0.12, green: 0.35, blue: 0.2))
                canvas.strokeWeight(2)
                let x = Float(index % 50) * 4 + 20
                let y = Float(index / 50) * 5 + 20
                canvas.beginShape()
                canvas.vertex(x, y - 14)
                canvas.bezierVertex(x + 10, y - 9, x + 10, y + 9, x, y + 14)
                canvas.bezierVertex(x - 10, y + 9, x - 10, y - 9, x, y - 14)
                canvas.endShape(.close)
            }
        }

        let retained = canvas.createShape { build(on: canvas) }

        // **測る前に、頂点の経路に乗っていることを数で確かめる。** 絵を基本図形だけの
        // ものに替えると置き場所の経路へ移り、測っているものが変わったことに気付かないまま
        // 倍率だけが通る (上の「この検査が見ていないもの」)
        #expect(retained.vertexCount > 0)

        // 温める。1 回目には確保のぶんが混ざる
        for _ in 0..<3 {
            try canvas.draw { build(on: canvas) }
            try canvas.draw { canvas.shape(retained) }
        }

        let rebuilt = try measure { try canvas.draw { build(on: canvas) } }
        let replayed = try measure { try canvas.draw { canvas.shape(retained) } }

        #expect(
            replayed * 2 < rebuilt,
            "保持した形の再生 \(replayed * 1000)ms が、組み立て直し \(rebuilt * 1000)ms の半分未満に収まらない")
    }

    private func measure(_ body: () throws -> Void) rethrows -> Double {
        var best = Double.infinity
        for _ in 0..<5 {
            let started = ProcessInfo.processInfo.systemUptime
            try body()
            best = min(best, ProcessInfo.processInfo.systemUptime - started)
        }
        return best
    }

    // MARK: - 焼き付いた色

    /// 完了条件「保持した形が、周囲のスタイル変更に影響されない」。
    @Test("置くときに塗りを変えても、形の色は変わらない")
    func ambientFillDoesNotReachARetainedShape() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let dot = canvas.createShape {
            canvas.noStroke()
            canvas.fill(.linear(red: 1, green: 0, blue: 0))
            canvas.rect(0, 0, 16, 16)
        }

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.fill(.linear(red: 0, green: 0, blue: 1))
            canvas.shape(dot)
        }
        #expect(canvas.get(8, 8) == .linear(red: 1, green: 0, blue: 0))
    }

    @Test("置くときに輪郭を止めても、形の輪郭は出る")
    func ambientNoStrokeDoesNotReachARetainedShape() throws {
        let canvas = try makeCanvas(width: 32, height: 32)
        let outlined = canvas.createShape {
            canvas.noFill()
            canvas.stroke(.linear(red: 0, green: 1, blue: 0))
            canvas.strokeWeight(4)
            canvas.rect(8, 8, 16, 16)
        }

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.noStroke()
            canvas.shape(outlined)
        }
        #expect(canvas.get(8, 8).green > 0.5)
    }

    // MARK: - 焼き付いた塗り (利用者の断片)

    /// 面を 1 枚読んでそのまま返す断片。**面の差し替えが絵に出る**ので、
    /// どの面で描かれたかを画素で見分けられる。
    private static let toneShader = """
        float4 paint(Fragment in, Values values, Surfaces surfaces) {
            return mokume_sample(surfaces.tone, in.place);
        }
        """

    /// 完了条件 1。**`fill` / `stroke` と同じく、断片も形の中に焼き付く。**
    ///
    /// 焼き付かないと「組み立てるコードを読めば何色になるかが分かる」という
    /// ``Sketch/createShape(_:)`` の約束が `shader()` のときだけ破れる。
    @Test("断片で塗った形は、置く前に断片を外しても記録した塗りで出る")
    func aRetainedShapeKeepsTheFragmentItWasBuiltWith() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let green = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return float4(0.0, 1.0, 0.0, 1.0); }")

        canvas.shader(green)
        let painted = canvas.createShape {
            canvas.noStroke()
            // 断片が落ちていれば、この頂点の色 (赤) がそのまま出る
            canvas.fill(.linear(red: 1, green: 0, blue: 0))
            canvas.rect(0, 0, 16, 16)
        }
        canvas.resetShader()

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(painted)
        }
        #expect(canvas.get(8, 8) == .linear(red: 0, green: 1, blue: 0))
    }

    /// 完了条件 1 の逆向き。**置く側の断片は形に届かない。**
    @Test("置くときに断片を掛けても、組み込みの塗りで記録した形は組み込みのまま")
    func anAmbientFragmentDoesNotReachARetainedShape() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        // 任意多角形は距離関数の経路に載らないので、三角形の列として記録される
        let plain = canvas.createShape {
            canvas.noStroke()
            canvas.fill(.linear(red: 1, green: 0, blue: 0))
            canvas.beginShape()
            canvas.vertex(0, 0)
            canvas.vertex(16, 0)
            canvas.vertex(16, 16)
            canvas.vertex(0, 16)
            canvas.endShape(.close)
        }
        let green = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return float4(0.0, 1.0, 0.0, 1.0); }")

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shader(green)
            canvas.shape(plain)
        }
        #expect(canvas.get(8, 8) == .linear(red: 1, green: 0, blue: 0))
    }

    /// 完了条件 2。**面だけ差し替えた 2 区間は、組にしても 1 本に畳まれない。**
    ///
    /// 畳まれると 1 つ目の面で両方が描かれる — `Shader/set(_:_:)-(_,ShaderSurface)` は
    /// 列を閉じるが値は変えないので、面を見ない判定では区別が付かない。
    @Test("面だけ差し替えて組み立てた 2 つの形は、組にしてもそれぞれの面で描かれる")
    func groupingKeepsTheSurfaceOfEachRun() throws {
        let canvas = try makeCanvas(width: 32, height: 16)
        let first = try canvas.createImage(4, 4)
        first.fill(.linear(red: 1, green: 0, blue: 0))
        let second = try canvas.createImage(4, 4)
        second.fill(.linear(red: 0, green: 1, blue: 0))
        let shader = try canvas.makeShader(
            Self.toneShader, surfaces: ["tone": .image(first)])

        canvas.shader(shader)
        let left = canvas.createShape {
            canvas.noStroke()
            canvas.rect(0, 0, 16, 16)
        }
        shader.set("tone", .image(second))
        let right = canvas.createShape {
            canvas.noStroke()
            canvas.rect(16, 0, 16, 16)
        }
        canvas.resetShader()

        let both = Shape.group([left, right])
        // 面が違えば設定が違うので、区間は 2 本のまま
        #expect(both.drawCallCount == 2)

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 1))
            canvas.shape(both)
        }
        #expect(canvas.get(8, 8) == .linear(red: 1, green: 0, blue: 0))
        #expect(canvas.get(24, 8) == .linear(red: 0, green: 1, blue: 0))
    }

    /// 完了条件 3。**畳み判定が塗りの設定を全部見ている**ことを、1 つずつ変えて見る。
    ///
    /// ここが赤くなったら、`Shape.Run` に足したフィールドが判定から漏れている。
    @Test("塗りの設定が 1 つでも違えば、組にしても畳まれない")
    func runsThatDifferInAnyPaintSettingAreNotMerged() throws {
        let canvas = try makeCanvas(width: 32, height: 16)
        func box(_ x: Float) -> Shape {
            canvas.createShape {
                canvas.noStroke()
                canvas.rect(x, 0, 16, 16)
            }
        }

        // 何も変えなければ畳まれる (この検査自身が、下の 2 本の対照になる)
        let sameShader = try canvas.makeShader(
            Self.toneShader,
            surfaces: ["tone": .image(try canvas.createImage(4, 4))])
        canvas.shader(sameShader)
        #expect(Shape.group([box(0), box(16)]).drawCallCount == 1)

        // 面だけ差し替える
        let other = try canvas.createImage(4, 4)
        let left = box(0)
        sameShader.set("tone", .image(other))
        #expect(Shape.group([left, box(16)]).drawCallCount == 2)
        canvas.resetShader()

        // 値だけ差し替える
        let valued = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return float4(values.level, 0.0, 0.0, 1.0); }",
            values: ["level": 0.25])
        canvas.shader(valued)
        let dim = box(0)
        valued.set("level", 0.75)
        #expect(Shape.group([dim, box(16)]).drawCallCount == 2)

        // 断片だけ差し替える
        let bright = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return float4(1.0, 1.0, 1.0, 1.0); }")
        let byValued = box(0)
        canvas.shader(bright)
        #expect(Shape.group([byValued, box(16)]).drawCallCount == 2)
        canvas.resetShader()

        // 数の並びだけ差し替える
        let numbers = try canvas.makeNumbers(count: 4)
        canvas.shader(bright)
        let withoutNumbers = box(0)
        canvas.numbers(numbers)
        #expect(Shape.group([withoutNumbers, box(16)]).drawCallCount == 2)
        canvas.resetNumbers()
        canvas.resetShader()
    }

    // MARK: - 記録が外へ漏れないこと

    @Test("組み立ての間に触ったスタイルは、外へ残らない")
    func buildingDoesNotLeakStyle() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.noStroke()
            canvas.fill(.linear(red: 0, green: 0, blue: 1))
            _ = canvas.createShape {
                canvas.fill(.linear(red: 1, green: 0, blue: 0))
                canvas.blendMode(.add)
                canvas.rect(0, 0, 4, 4)
            }
            // 組み立ての中で変えた塗りと混ぜ方が残っていれば、ここが赤くなる
            canvas.rect(0, 0, 16, 16)
        }
        #expect(canvas.get(8, 8) == .linear(red: 0, green: 0, blue: 1))
    }

    /// 断片はスタイルの一式に含まれない (積み降ろしでは戻らない) ので、組み立てが
    /// 自分で戻さないと外へ残る ([#836])。
    ///
    /// [#836]: https://github.com/mokume-metal/mokume/issues/836
    @Test("組み立ての間に掛けた断片は、外へ残らない")
    func buildingDoesNotLeakTheFragment() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let green = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return float4(0.0, 1.0, 0.0, 1.0); }")
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.noStroke()
            canvas.fill(.linear(red: 0, green: 0, blue: 1))
            _ = canvas.createShape {
                canvas.shader(green)
                canvas.rect(0, 0, 4, 4)
            }
            // 組み立ての中で掛けた断片が残っていれば、ここが緑になる
            canvas.rect(0, 0, 16, 16)
        }
        #expect(canvas.get(8, 8) == .linear(red: 0, green: 0, blue: 1))
    }

    /// 数の並びも断片と同じく、スタイルの一式に含まれない ([#836])。
    ///
    /// 断片は並びの**先頭だけ**を読む。渡していない列に束ねられるのは 1 個の 0 なので、
    /// 添字を振って読むと範囲外読み出しになる ([#919])。
    ///
    /// [#836]: https://github.com/mokume-metal/mokume/issues/836
    /// [#919]: https://github.com/mokume-metal/mokume/issues/919
    @Test("組み立ての間に渡した並びは、外へ残らない")
    func buildingDoesNotLeakTheNumbers() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let showFirst = try canvas.makeShader(
            """
            float4 paint(Fragment in, Values values) {
                float v = in.numbers[0];
                return float4(v, v, v, 1);
            }
            """)
        let lit = try canvas.makeNumbers(count: 1)
        lit.fill(1)
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.noStroke()
            canvas.shader(showFirst)
            _ = canvas.createShape {
                canvas.numbers(lit)
                canvas.rect(0, 0, 4, 4)
            }
            // 組み立ての中で渡した並びが残っていれば、ここが白くなる
            canvas.rect(0, 0, 16, 16)
        }
        #expect(canvas.get(8, 8) == .linear(red: 0, green: 0, blue: 0))
    }

    /// 積み降ろし (`pushStyle()` / `pushMatrix()`) はフレームの中でしか効かない。組み立てが
    /// それに頼ると、`setup()` で組み立てたときに退避も復帰も空振りし、利用者が触っていない
    /// 積み降ろしの警告だけが出る ([#1041])。
    ///
    /// [#1041]: https://github.com/mokume-metal/mokume/issues/1041
    @Test("フレームの外で組み立てても、中で触った塗りは外へ残らず、警告も出ない")
    func buildingOutsideTheFrameDoesNotLeakStyle() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        canvas.fill(.linear(red: 0, green: 0, blue: 1))
        _ = canvas.createShape {
            canvas.fill(.linear(red: 1, green: 0, blue: 0))
            canvas.rect(0, 0, 4, 4)
        }
        #expect(canvas.style.fill == .linear(red: 0, green: 0, blue: 1))
        #expect(!canvas.warnings.hasWarned(.styleOutsideFrame))
        #expect(!canvas.warnings.hasWarned(.transformOutsideFrame))
    }

    /// 組み立ての中は**形自身の座標で記録する文脈**なので、中で書いた変換もスタイルの
    /// 積み降ろしも形に焼き付く。フレームの外でだけ落ちると、`setup()` で組み立てた形が
    /// 1 か所へ重なる ([#1172]) — 参照スケッチ (`Sketches/TypeAndImagery.swift`) の
    /// 9 枚の葉がそうなっていた。
    ///
    /// [#1172]: https://github.com/mokume-metal/mokume/issues/1172
    @Test("フレームの外で組み立てても、中で書いた変換は形に焼き付く")
    func buildingOutsideTheFrameKeepsTheTransformWrittenInside() throws {
        let canvas = try makeCanvas(width: 32, height: 32)
        var inside = Shape.empty
        try canvas.draw { inside = makeLeaf(canvas) }
        let outside = makeLeaf(canvas)

        #expect(!outside.isEmpty)
        #expect(outside.vertices.map(\.position) == inside.vertices.map(\.position))
        #expect(!canvas.warnings.hasWarned(.transformOutsideFrame))
        #expect(!canvas.warnings.hasWarned(.styleOutsideFrame))
    }

    /// 積み降ろしは**記録の中で閉じる**。積んだまま抜けたぶんが外の段として残ると、
    /// 組み立てのあとの `pop()` が、記録の中で積んだ状態へ戻してしまう ([#1172])。
    ///
    /// [#1172]: https://github.com/mokume-metal/mokume/issues/1172
    @Test("組み立ての中で積んだまま抜けても、外の変換は動かない")
    func buildingDoesNotLeakTheStackItPushed() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        var expected = Transform.identity
        expected.translate(x: 5, y: 5)
        try canvas.draw {
            canvas.translate(5, 5)
            _ = canvas.createShape {
                canvas.push()
                canvas.translate(9, 9)
                canvas.rect(0, 0, 4, 4)
            }
            // 記録の中で積んだ段が外へ残っていれば、ここで (9, 9) ぶん動いた状態へ戻る
            canvas.pop()
            #expect(canvas.transform == expected)
        }
    }

    /// 逆向きも同じ — 記録の中の `pop()` は、記録より前に積んだ段を取らない ([#1172])。
    ///
    /// [#1172]: https://github.com/mokume-metal/mokume/issues/1172
    @Test("組み立ての中の pop() は、外で積んだ段を取らない")
    func buildingDoesNotPopTheStackFromOutside() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        try canvas.draw {
            canvas.fill(.linear(red: 0, green: 0, blue: 1))
            canvas.push()
            canvas.translate(5, 5)
            canvas.fill(.linear(red: 1, green: 0, blue: 0))
            _ = canvas.createShape {
                canvas.pop()
                canvas.rect(0, 0, 4, 4)
            }
            // 外の段はまだ積まれたまま。ここで初めて積む前の状態へ戻る
            canvas.pop()
            #expect(canvas.transform == .identity)
            #expect(canvas.style.fill == .linear(red: 0, green: 0, blue: 1))
        }
    }

    @Test("組み立てたぶんが、そのフレームの絵に紛れ込まない")
    func buildingDoesNotDrawByItself() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            _ = canvas.createShape {
                canvas.noStroke()
                canvas.fill(.linear(red: 1, green: 0, blue: 0))
                canvas.rect(0, 0, 16, 16)
            }
        }
        #expect(canvas.get(8, 8) == .linear(red: 0, green: 0, blue: 0))
    }

    @Test("どこで組み立てても、同じ形になる")
    func theBuildingPlaceDoesNotChangeTheShape() throws {
        let canvas = try makeCanvas(width: 32, height: 32)
        var here = Shape.empty
        var moved = Shape.empty
        try canvas.draw {
            here = makeDot(canvas, .linear(red: 1, green: 0, blue: 0))
            canvas.push()
            canvas.translate(17, 9)
            canvas.rotate(0.7)
            moved = makeDot(canvas, .linear(red: 1, green: 0, blue: 0))
            canvas.pop()
        }
        #expect(here.vertices.map(\.position) == moved.vertices.map(\.position))
    }

    /// **形が持つ混ぜ方で描かれる。** 状態を戻すときに列を閉じないと、形の頂点が
    /// 戻したあとの混ぜ方で描かれる。
    @Test("形は、自分が持っている混ぜ方で描かれる")
    func aShapeIsDrawnWithItsOwnBlendMode() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let adding = canvas.createShape {
            canvas.noStroke()
            canvas.blendMode(.add)
            canvas.fill(.linear(red: 0.25, green: 0, blue: 0))
            canvas.rect(0, 0, 16, 16)
        }

        try canvas.draw {
            canvas.background(.linear(red: 0.5, green: 0, blue: 0))
            canvas.blendMode(.blend)
            canvas.shape(adding)
        }
        // 足し合わせなら 0.75。置き換えなら 0.25 になる
        #expect(canvas.get(8, 8).red == 0.75)
    }

    @Test("形が持ち込んだ混ぜ方は、置いたあとに残らない")
    func aShapeDoesNotLeakItsBlendMode() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let adding = canvas.createShape {
            canvas.noStroke()
            canvas.blendMode(.add)
            canvas.fill(.linear(red: 0.5, green: 0, blue: 0))
            canvas.rect(0, 0, 8, 8)
        }

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.noStroke()
            canvas.shape(adding)
            // 混ぜ方が残っていれば、下地の赤に足されて 1.0 を超える
            canvas.fill(.linear(red: 0.5, green: 0, blue: 0))
            canvas.rect(0, 8, 8, 8)
        }
        #expect(canvas.get(4, 12).red == 0.5)
    }

    // MARK: - 置き方

    @Test("置いた場所に出る")
    func aShapeLandsWhereItIsPlaced() throws {
        let canvas = try makeCanvas(width: 32, height: 32)
        let dot = makeDot(canvas, .linear(red: 1, green: 0, blue: 0))

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(dot, 20, 12)
        }
        #expect(canvas.get(22, 14) == .linear(red: 1, green: 0, blue: 0))
        #expect(canvas.get(2, 2) == .linear(red: 0, green: 0, blue: 0))
    }

    @Test("置くときの変換が効く")
    func theAmbientTransformApplies() throws {
        let canvas = try makeCanvas(width: 32, height: 32)
        let dot = makeDot(canvas, .linear(red: 1, green: 0, blue: 0))

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.push()
            canvas.translate(20, 12)
            canvas.shape(dot)
            canvas.pop()
        }
        #expect(canvas.get(22, 14) == .linear(red: 1, green: 0, blue: 0))
    }

    @Test("保持した形の絵は、その場で描いた絵と一致する")
    func retainedAndImmediateDrawTheSamePicture() throws {
        func paint(_ canvas: Canvas) {
            canvas.stroke(.linear(red: 0.2, green: 0.9, blue: 1))
            canvas.strokeWeight(3)
            canvas.fill(.linear(red: 0.95, green: 0.4, blue: 0.2))
            canvas.beginShape()
            canvas.vertex(6, 6)
            canvas.vertex(26, 10)
            canvas.bezierVertex(30, 20, 20, 28, 8, 26)
            canvas.endShape(.close)
        }

        let immediate = try makeCanvas(width: 32, height: 32)
        try immediate.draw {
            immediate.background(.linear(red: 0, green: 0, blue: 0))
            paint(immediate)
        }

        let retained = try makeCanvas(width: 32, height: 32)
        let shape = retained.createShape { paint(retained) }
        try retained.draw {
            retained.background(.linear(red: 0, green: 0, blue: 0))
            retained.shape(shape)
        }

        #expect(try retained.target.readPixels() == immediate.target.readPixels())
    }

    // MARK: - 形の中で置いた立体の塗りと変換 (#1297)

    /// 形を (100, 100) に置いた絵。**光を置かない**ので、塗った色がそのまま画素に出る。
    private func picture(placing shape: Shape, on canvas: Canvas) throws -> DisplayImage {
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(shape, 100, 100)
        }
        return try canvas.target.encodeForDisplay()
    }

    /// 背景 (黒) でない画素の数。見るのは `center` から縦横 `reach` 画素の正方形の中だけ。
    private func litCount(
        _ image: DisplayImage, around center: (x: Int, y: Int), reach: Int,
        where matches: ((red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)) -> Bool = {
            $0.red > 0 || $0.green > 0 || $0.blue > 0
        }
    ) -> Int {
        var count = 0
        for y in (center.y - reach)...(center.y + reach) {
            for x in (center.x - reach)...(center.x + reach) where matches(image[x, y]) {
                count += 1
            }
        }
        return count
    }

    /// 赤が勝っている画素か。**255, 0, 0 とは比べない** — 書き出しは表示の色域で符号化する
    /// ので、`fill(255, 0, 0)` の赤も 234, 51, 35 前後で出る。落ちた箱の白 (3 成分が揃う) と
    /// 背景の黒は、どちらもここを通らない。
    private func isRed(_ sample: (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)) -> Bool {
        sample.red > 128 && sample.red > 3 * UInt16(sample.green) && sample.red > 3 * UInt16(sample.blue)
    }

    /// 完了条件 1。**立体の色と変換は頂点に焼く。** 組み込みの形は頂点を白で持ち、色と
    /// 変換を置き場所の側に持つので、記録が置き場所を捨てると形の原点に白い箱が出る。
    @Test("形の中で塗って動かした立体は、その色でその場所に出る")
    func aSolidKeepsTheFillAndTransformWrittenInside() throws {
        let canvas = try makeCanvas(width: 200, height: 160)
        let crate = canvas.createShape {
            canvas.noStroke()
            canvas.fill(255, 0, 0)
            canvas.translate(50, 0, 0)
            canvas.box(20)
        }
        let image = try picture(placing: crate, on: canvas)

        #expect(isRed(image[150, 100]), "中で動かした先に赤い箱が出ていない")
        #expect(litCount(image, around: (100, 100), reach: 15) == 0, "形の原点に何かが出ている")
    }

    /// 完了条件 2。同じ形が続くと 2 個目からは置き場所しか増えないので、置き場所を
    /// 捨てる記録には 1 個ぶんの頂点しか残らない。
    @Test("形の中で動かして 2 つ置いた立体は、2 つとも出る")
    func twoSolidsInsideAShapeBothAppear() throws {
        let canvas = try makeCanvas(width: 200, height: 160)
        let pair = canvas.createShape {
            canvas.noStroke()
            canvas.box(10)
            canvas.translate(30, 0, 0)
            canvas.box(10)
        }
        let image = try picture(placing: pair, on: canvas)

        #expect(litCount(image, around: (100, 100), reach: 2) > 0, "1 つ目の箱が出ていない")
        #expect(litCount(image, around: (130, 100), reach: 2) > 0, "2 つ目の箱が出ていない")
        #expect(litCount(image, around: (115, 100), reach: 2) == 0, "2 つの箱の間が埋まっている")
    }

    /// 完了条件 5。**焼き込んでも区間は増えない** — 焼いた頂点はその場で並べる列へ積む
    /// ので、2 つの箱は 1 本の区間に並ぶ。焼く前から 1 で、焼いた後も保つことを見る。
    @Test("形の中で 2 つ置いた立体も、描く回数は 1 回")
    func twoSolidsInsideAShapeStayInOneRun() throws {
        let canvas = try makeCanvas(width: 8, height: 8)
        let pair = canvas.createShape {
            canvas.noStroke()
            canvas.box(10)
            canvas.translate(30, 0, 0)
            canvas.box(10)
        }
        #expect(pair.drawCallCount == 1)
    }

    /// 完了条件 8。**置き場所を頂点へ焼いたこと**を数で見る。2 つ目の箱が置き場所 1 つで
    /// 済む作り (置き場所を記録に持たせる道) では、頂点は 1 組のままになる。
    @Test("形の中で 2 つ置いた立体は、頂点を 2 組ぶん持つ")
    func twoSolidsInsideAShapeHoldTwoSetsOfVertices() throws {
        let canvas = try makeCanvas(width: 8, height: 8)
        let single = canvas.createShape {
            canvas.noStroke()
            canvas.box(10)
        }
        let pair = canvas.createShape {
            canvas.noStroke()
            canvas.box(10)
            canvas.translate(30, 0, 0)
            canvas.box(10)
        }
        #expect(single.vertexCount > 0)
        #expect(pair.vertexCount == 2 * single.vertexCount)
    }

    /// 完了条件 3。**線は元から世界の座標へ焼かれていた**ので、塗りだけが形の原点へ
    /// 落ちて 2 つがずれた。塗りも線も、中で動かした先の同じ箱に載ることを見る。
    @Test("形の中で線を付けて動かした立体は、塗りと線が同じ箱に載る")
    func aStrokedSolidKeepsFillAndStrokeTogether() throws {
        let canvas = try makeCanvas(width: 200, height: 160)
        let crate = canvas.createShape {
            canvas.stroke(0, 0, 255)
            canvas.fill(255, 0, 0)
            canvas.translate(50, 0, 0)
            canvas.box(20)
        }
        let image = try picture(placing: crate, on: canvas)

        #expect(isRed(image[150, 100]), "中で動かした先の箱に塗りが載っていない")
        let blue = litCount(image, around: (150, 100), reach: 20) {
            $0.blue > 0 && $0.red == 0
        }
        #expect(blue > 0, "中で動かした先の箱に線が載っていない")
        #expect(litCount(image, around: (100, 100), reach: 15) == 0, "形の原点に何かが出ている")
    }

    /// 完了条件 4 の前半。**入れ子の置き場所も焼く。** 組み立ての中で置き直した形の
    /// 置き場所を記録が捨てると、中で書いた `translate` が落ちる。
    @Test("立体を含む形を形の中で動かして置いても、動かした先に出る")
    func aNestedSolidShapeKeepsTheTransformWrittenOutside() throws {
        let canvas = try makeCanvas(width: 200, height: 160)
        let inner = canvas.createShape {
            canvas.noStroke()
            canvas.fill(255, 0, 0)
            canvas.box(20)
        }
        let outer = canvas.createShape {
            canvas.translate(50, 0, 0)
            canvas.shape(inner)
        }
        let image = try picture(placing: outer, on: canvas)

        #expect(isRed(image[150, 100]), "入れ子の形が動かした先に赤く出ていない")
        #expect(litCount(image, around: (100, 100), reach: 15) == 0, "形の原点に何かが出ている")
    }

    /// 入れ子の置き場所を焼くときは、**読む順も一緒に写す**。写さないと、番号で指した形が
    /// 3 つずつ束ねただけの並びとして描かれるか、元の形の頂点を指す。
    @Test("番号で指した立体の形も、形の中で動かして置いた先に出る")
    func aNestedIndexedSolidShapeKeepsTheTransformWrittenOutside() throws {
        let canvas = try makeCanvas(width: 200, height: 160)
        let inner = canvas.createShape { patch(canvas, indexed: true) }
        let outer = canvas.createShape {
            canvas.translate(30, 0, 0)
            canvas.shape(inner)
        }
        let image = try picture(placing: outer, on: canvas)

        #expect(outer.vertexCount == inner.vertexCount, "置き直しで頂点の共有が崩れている")
        // 面は三角形 2 枚。**両方の三角形の中を 1 点ずつ見る** — 読む順が落ちると、並べた
        // 順に 3 つずつ読まれて 1 枚目 (右上) しか出ない
        #expect(isRed(image[146, 104]), "動かした先の右上の三角形が出ていない")
        #expect(isRed(image[134, 116]), "動かした先の左下の三角形が出ていない")
        #expect(litCount(image, around: (110, 110), reach: 5) == 0, "元の場所に何かが出ている")
    }

    /// 完了条件 4 の後半。`Sketch.createShape` の doc にある組み方 (中で動かした形を
    /// `Shape.group` で繋ぐ) を、立体で書いたもの。
    @Test("中で動かした立体の形を組にしても、それぞれの場所に出る")
    func groupedSolidShapesKeepTheirOwnPlaces() throws {
        let canvas = try makeCanvas(width: 200, height: 160)
        let inner = canvas.createShape {
            canvas.noStroke()
            canvas.fill(255, 0, 0)
            canvas.box(20)
        }
        let left = canvas.createShape {
            canvas.translate(-30, 0, 0)
            canvas.shape(inner)
        }
        let right = canvas.createShape {
            canvas.translate(30, 0, 0)
            canvas.shape(inner)
        }
        let image = try picture(placing: Shape.group([left, right]), on: canvas)

        #expect(isRed(image[70, 100]), "左の箱が出ていない")
        #expect(isRed(image[130, 100]), "右の箱が出ていない")
        #expect(litCount(image, around: (100, 100), reach: 2) == 0, "2 つの箱が真ん中に重なっている")
    }

    /// 読み込んだモデルも組み込みの形と同じ経路 (`placeMesh`) を通るので、同じく焼く。
    ///
    /// **その場で描いた絵とは画素単位では比べない。** 焼いた頂点は CPU で行列を掛け、
    /// その場で描いた頂点は GPU で掛けるので、最下位ビットの違いで縁の画素が動きうる。
    /// 落ちていれば形の原点に白く出るので、ほぼ全部の画素が食い違う。
    @Test("形の中で置いたモデルも、中で書いた塗りと変換で出る")
    func aModelInsideAShapeKeepsTheFillAndTransformWrittenInside() throws {
        func paint(_ canvas: Canvas, _ model: Model) {
            canvas.noStroke()
            canvas.fill(255, 0, 0)
            canvas.translate(50, 0, 0)
            canvas.scale(0.4, 0.4, 0.4)
            canvas.model(model)
        }

        let immediate = try makeCanvas(width: 200, height: 160)
        let immediateModel = try immediate.loadModel(ModelFixture.pyramid)
        try immediate.draw {
            immediate.background(.linear(red: 0, green: 0, blue: 0))
            immediate.translate(100, 100, 0)
            paint(immediate, immediateModel)
        }
        let expected = try immediate.target.encodeForDisplay()

        let retained = try makeCanvas(width: 200, height: 160)
        let retainedModel = try retained.loadModel(ModelFixture.pyramid)
        let gem = retained.createShape { paint(retained, retainedModel) }
        let image = try picture(placing: gem, on: retained)

        var lit = 0
        var differing = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                if isRed(expected[x, y]) { lit += 1 }
                if expected[x, y] != image[x, y] { differing += 1 }
            }
        }
        #expect(lit > 100, "その場で描いたモデルが赤く出ていない (比べる相手が成り立っていない)")
        #expect(differing * 50 <= lit, "形の中で置いたモデルが、その場で描いた絵と食い違う")
    }

    // MARK: - 鏡映して置く (#1446)

    /// 光を正面から当てた場面へ、`place` で何かを置いた絵 (128×128・真ん中が原点)。
    private func frontLitPicture(_ canvas: Canvas, place: () -> Void) throws -> DisplayImage {
        try canvas.draw {
            canvas.background(20)
            canvas.directionalLight(255, 255, 255, 0, 0, -1)
            canvas.noStroke()
            canvas.fill(230, 60, 40)
            canvas.translate(64, 64, 0)
            place()
        }
        return try canvas.target.encodeForDisplay()
    }

    /// 四角錐の角と面。**横の鏡映で自分に重なる**ので、鏡映して回した絵は逆に回した絵と
    /// 同じになる (``ModelFixture/pyramidText`` と同じ形・同じ巻き方)。
    private static let pyramidCorners: [SIMD3<Float>] = [
        SIMD3(-1, 0, -1), SIMD3(1, 0, -1), SIMD3(1, 0, 1), SIMD3(-1, 0, 1), SIMD3(0, 1.6, 0),
    ]
    private static let pyramidFaces: [[Int]] = [
        [0, 1, 4], [1, 2, 4], [2, 3, 4], [3, 0, 4], [3, 2, 1], [3, 1, 0],
    ]

    @Test("向きを書かずに並べた立体の形を鏡映して置いても、見る側から光を受ける")
    func aMirroredShapeWithDerivedNormalsCatchesTheLight() throws {
        // 形から求めた向きは、断片が「裏を向いている」と判定した面で裏返す。置き場所で
        // 鏡映すると巻き方が裏返るので、表の巻き方を列ごと裏返さないと、見る側を向いた
        // 面が視線と逆の向きで光を受けて暗くなる
        func picture(mirrored: Bool) throws -> DisplayImage {
            let canvas = try makeCanvas(width: 128, height: 128)
            let gem = canvas.createShape {
                canvas.noStroke()
                canvas.fill(230, 60, 40)
                canvas.beginShape(.triangles)
                for face in Self.pyramidFaces {
                    for corner in face {
                        let point = Self.pyramidCorners[corner] * 30
                        canvas.vertex(point.x, point.y, point.z)
                    }
                }
                canvas.endShape()
            }
            return try frontLitPicture(canvas) {
                if mirrored { canvas.scale(-1, 1, 1) }
                canvas.rotateY(mirrored ? 0.6 : -0.6)
                canvas.rotateX(0.5)
                canvas.shape(gem)
            }
        }

        let mirrored = try picture(mirrored: true)
        let rotated = try picture(mirrored: false)
        let difference = PictureDifference.between(mirrored, rotated)
        #expect(difference.shapePixels > 1000, "形が写っていない (\(difference))")
        #expect(difference.fraction <= 0.02, "鏡映した形が逆に回した形と食い違う (\(difference))")
    }

    @Test("形の中で鏡映して置いた箱は、鏡映せずに置いても、同じ形になる回転の箱と同じ絵に写る")
    func aBoxMirroredInsideAShapeLooksLikeTheEquivalentRotation() throws {
        // 記録の間は置き場所を頂点へ焼く (#1297) ので、鏡映は頂点の巻き方に焼き付き、
        // 置くときの置き場所は鏡映しない。焼いた頂点はその場で並べる列に入って両面で
        // 描かれ、箱は向きを書いて持つので、捨て方にも求めた向きの裏返しにも掛からない
        // — 直す前から写る見込みの経路で、#1446 の直しが崩さないことの見張り
        let baked = try makeCanvas(width: 128, height: 128)
        let crate = baked.createShape {
            baked.noStroke()
            baked.fill(230, 60, 40)
            baked.scale(-1, 1, 1)
            baked.rotateY(0.6)
            baked.rotateX(0.5)
            baked.box(56)
        }
        let placed = try frontLitPicture(baked) { baked.shape(crate) }

        let direct = try makeCanvas(width: 128, height: 128)
        let rotated = try frontLitPicture(direct) {
            direct.rotateY(-0.6)
            direct.rotateX(0.5)
            direct.box(56)
        }
        let difference = PictureDifference.between(placed, rotated)
        #expect(difference.shapePixels > 1000, "箱が写っていない (\(difference))")
        #expect(difference.fraction <= 0.02, "形の中で鏡映した箱が回転の箱と食い違う (\(difference))")
    }

    @Test("形の中で鏡映して置いた、面の向きの無いモデルも、見る側から光を受ける")
    func aModelMirroredInsideAShapeCatchesTheLight() throws {
        // 焼いた頂点は何も動かさない置き場所で描くので、列の表の巻き方は裏返らない。
        // 鏡映は焼いた三角形の巻き方に残るので、焼く側が巻き方を戻さないと、形から
        // 求めた向きが視線と逆の向きで光を受ける
        let baked = try makeCanvas(width: 128, height: 128)
        let bakedModel = try baked.loadModel(ModelFixture.pyramid, normalize: false)
        let gem = baked.createShape {
            baked.noStroke()
            baked.fill(230, 60, 40)
            baked.scale(-1, 1, 1)
            baked.rotateY(0.6)
            baked.rotateX(0.5)
            baked.scale(30, 30, 30)
            baked.model(bakedModel)
        }
        let placed = try frontLitPicture(baked) { baked.shape(gem) }

        let direct = try makeCanvas(width: 128, height: 128)
        let directModel = try direct.loadModel(ModelFixture.pyramid, normalize: false)
        let rotated = try frontLitPicture(direct) {
            direct.rotateY(-0.6)
            direct.rotateX(0.5)
            direct.scale(30, 30, 30)
            direct.model(directModel)
        }
        let difference = PictureDifference.between(placed, rotated)
        #expect(difference.shapePixels > 1000, "モデルが写っていない (\(difference))")
        #expect(
            difference.fraction <= 0.02, "形の中で鏡映したモデルが逆に回したモデルと食い違う (\(difference))")
    }

    @Test("番号で指した、向きを書かない形を形の中で鏡映して置き直しても、見る側から光を受ける")
    func anIndexedShapeMirroredInsideAShapeCatchesTheLight() throws {
        // 入れ子の置き直しは読む順ごと焼く。巻き方を戻すのは頂点ではなく読む順の側になる
        // ので、上の検査 (並べた順に読む頂点) とは別の分岐を通る。頂点は三角形ごとに別に
        // 並べて共有しない — 共有すると向きが角ごとに均されて、鏡映で自分に重ならない
        func gem(on canvas: Canvas) -> Shape {
            canvas.createShape {
                canvas.noStroke()
                canvas.fill(230, 60, 40)
                canvas.beginShape(.triangles)
                for face in Self.pyramidFaces {
                    for corner in face {
                        let point = Self.pyramidCorners[corner] * 30
                        canvas.vertex(point.x, point.y, point.z)
                    }
                }
                for number in 0..<(Self.pyramidFaces.count * 3) { canvas.index(number) }
                canvas.endShape()
            }
        }

        let baked = try makeCanvas(width: 128, height: 128)
        let inner = gem(on: baked)
        let outer = baked.createShape {
            baked.scale(-1, 1, 1)
            baked.rotateY(0.6)
            baked.rotateX(0.5)
            baked.shape(inner)
        }
        let placed = try frontLitPicture(baked) { baked.shape(outer) }

        let direct = try makeCanvas(width: 128, height: 128)
        let reference = gem(on: direct)
        let rotated = try frontLitPicture(direct) {
            direct.rotateY(-0.6)
            direct.rotateX(0.5)
            direct.shape(reference)
        }
        let difference = PictureDifference.between(placed, rotated)
        #expect(difference.shapePixels > 1000, "形が写っていない (\(difference))")
        #expect(
            difference.fraction <= 0.02, "形の中で鏡映した形が逆に回した形と食い違う (\(difference))")
    }

    // MARK: - 貼る絵が記録に残ること

    /// 縞の絵を焼く。
    ///
    /// **一色にしない。** 焼き場 (字形の面) の空いている区画は白なので、白い絵を貼ると
    /// 「記録した面を読んだ」と「焼き場を読んだ」が同じ絵になり、[#914] を見分けられない。
    ///
    /// [#914]: https://github.com/mokume-metal/mokume/issues/914
    private func makeStripes(_ canvas: Canvas) throws -> Image {
        let picture = try canvas.createImage(8, 8)
        for y in 0..<8 {
            for x in 0..<8 {
                picture.set(
                    x, y,
                    (x + y) % 2 == 0
                        ? .linear(red: 0.9, green: 0.1, blue: 0.1)
                        : .linear(red: 0.1, green: 0.2, blue: 0.9))
            }
        }
        return picture
    }

    /// 完了条件 1・2。**組んだフレームより後で置いても、記録した絵で出る。**
    ///
    /// 置く側は `texture()` を呼んでいないので、面を置く側の状態で選び直す実装では
    /// 焼き場へ倒れる ([#914])。その場で描いた絵と突き合わせれば、倒れたことが画素に出る。
    ///
    /// [#914]: https://github.com/mokume-metal/mokume/issues/914
    @Test("絵を貼った立体は、組んだフレームより後で置いても記録した絵で出る")
    func retainedTexturedSolidKeepsItsPicture() throws {
        func paint(_ canvas: Canvas, _ picture: Image) {
            canvas.noStroke()
            canvas.fill(.linear(red: 1, green: 1, blue: 1))
            canvas.texture(picture)
            canvas.beginShape(.triangles)
            canvas.normal(0, 0, 1)
            canvas.vertex(-20, -20, 0, 0, 0)
            canvas.normal(0, 0, 1)
            canvas.vertex(20, -20, 0, 8, 0)
            canvas.normal(0, 0, 1)
            canvas.vertex(0, 20, 0, 4, 8)
            canvas.endShape()
        }

        let immediate = try makeCanvas()
        let immediatePicture = try makeStripes(immediate)
        try immediate.draw {
            immediate.background(.linear(red: 0, green: 0, blue: 0))
            immediate.push()
            immediate.translate(32, 32, 0)
            paint(immediate, immediatePicture)
            immediate.pop()
        }

        let retained = try makeCanvas()
        let retainedPicture = try makeStripes(retained)
        // **フレームの外で組む。** ここが #914 の要である
        let shape = retained.createShape { paint(retained, retainedPicture) }
        try retained.draw {
            retained.background(.linear(red: 0, green: 0, blue: 0))
            retained.push()
            retained.translate(32, 32, 0)
            retained.shape(shape)
            retained.pop()
        }

        #expect(try retained.target.readPixels() == immediate.target.readPixels())
    }

    /// 完了条件 3。**平面の区間でも同じことが成り立つ。**
    ///
    /// `beginFlat` は面を触らないので現状でも通るが、検査が無かった — 立体だけ直して
    /// 平面が割れる (あるいはその逆) を捕まえる場所として置く。
    @Test("絵を貼った平面の形も、組んだフレームより後で置いても記録した絵で出る")
    func retainedTexturedFlatKeepsItsPicture() throws {
        func paint(_ canvas: Canvas, _ picture: Image) {
            canvas.noStroke()
            canvas.fill(.linear(red: 1, green: 1, blue: 1))
            canvas.texture(picture)
            canvas.beginShape()
            canvas.vertex(8, 8, 0, 0)
            canvas.vertex(56, 8, 8, 0)
            canvas.vertex(56, 56, 8, 8)
            canvas.vertex(8, 56, 0, 8)
            canvas.endShape(.close)
        }

        let immediate = try makeCanvas()
        let immediatePicture = try makeStripes(immediate)
        try immediate.draw {
            immediate.background(.linear(red: 0, green: 0, blue: 0))
            paint(immediate, immediatePicture)
        }

        let retained = try makeCanvas()
        let retainedPicture = try makeStripes(retained)
        let shape = retained.createShape { paint(retained, retainedPicture) }
        try retained.draw {
            retained.background(.linear(red: 0, green: 0, blue: 0))
            retained.shape(shape)
        }

        #expect(try retained.target.readPixels() == immediate.target.readPixels())
    }

    /// 完了条件 4。**その場で並べる頂点は、その場で束ねた絵で決まる。**
    ///
    /// 記録した形とは向きが逆で、こちらは置く側 (= その場) の状態が正しい。
    /// これを守っているのは `appendSolidVertex` で、頂点ごとに `uv` の有無を見て
    /// 面を選び直している — つまり `beginSolids` の `useFillTexture()` は
    /// **この経路にとっては冗長である** (外しても本検査は通る。実測した)。
    ///
    /// それでも置くのは、#914 の直しがこちらの向きを壊していないことを見るためである。
    @Test("その場で並べる立体は、その場で束ねた絵で決まる")
    func immediateSolidUsesTheBoundPicture() throws {
        func paint(_ canvas: Canvas) {
            canvas.noStroke()
            canvas.fill(.linear(red: 1, green: 1, blue: 1))
            canvas.beginShape(.triangles)
            canvas.normal(0, 0, 1)
            canvas.vertex(-20, -20, 0, 0, 0)
            canvas.normal(0, 0, 1)
            canvas.vertex(20, -20, 0, 8, 0)
            canvas.normal(0, 0, 1)
            canvas.vertex(0, 20, 0, 4, 8)
            canvas.endShape()
        }

        let bound = try makeCanvas()
        let picture = try makeStripes(bound)
        try bound.draw {
            bound.background(.linear(red: 0, green: 0, blue: 0))
            bound.texture(picture)
            bound.push()
            bound.translate(32, 32, 0)
            paint(bound)
            bound.pop()
        }

        let unbound = try makeCanvas()
        try unbound.draw {
            unbound.background(.linear(red: 0, green: 0, blue: 0))
            unbound.noTexture()
            unbound.push()
            unbound.translate(32, 32, 0)
            paint(unbound)
            unbound.pop()
        }

        // 束ねた側は縞を読み、束ねていない側は焼き場を読む — **同じ絵にはならない**
        #expect(try bound.target.readPixels() != unbound.target.readPixels())
    }

    // MARK: - 組んだ後に書き換えた絵

    /// 形が絵を読む口。**記録した面は 2 か所に残る** — 貼る絵 (`Run.texture`) と、断片へ
    /// 渡した面 (`Run.paint.surfaces`)。貼る絵は平面と立体で置き直す経路が分かれる。
    enum PictureReader: String, CaseIterable, CustomTestStringConvertible {
        case flat
        case solid
        case shaderSurface

        var testDescription: String {
            switch self {
            case .flat: "貼った平面"
            case .solid: "貼った立体"
            case .shaderSurface: "断片の面"
            }
        }

        /// `picture` を読んで描く手順。形の中でもその場でも同じものを使う。
        @MainActor
        func body(_ canvas: Canvas, _ picture: Image) throws -> () -> Void {
            switch self {
            case .flat:
                return {
                    canvas.noStroke()
                    canvas.fill(.linear(red: 1, green: 1, blue: 1))
                    canvas.texture(picture)
                    canvas.beginShape()
                    canvas.vertex(8, 8, 0, 0)
                    canvas.vertex(56, 8, 8, 0)
                    canvas.vertex(56, 56, 8, 8)
                    canvas.vertex(8, 56, 0, 8)
                    canvas.endShape(.close)
                }
            case .solid:
                return {
                    canvas.noStroke()
                    canvas.fill(.linear(red: 1, green: 1, blue: 1))
                    canvas.texture(picture)
                    canvas.beginShape(.triangles)
                    canvas.normal(0, 0, 1)
                    canvas.vertex(12, 12, 0, 0, 0)
                    canvas.normal(0, 0, 1)
                    canvas.vertex(52, 12, 0, 8, 0)
                    canvas.normal(0, 0, 1)
                    canvas.vertex(32, 52, 0, 4, 8)
                    canvas.endShape()
                }
            case .shaderSurface:
                let shader = try canvas.makeShader(
                    """
                    float4 paint(Fragment in, Values values, Surfaces surfaces) {
                        return mokume_sample(surfaces.tone, in.place);
                    }
                    """,
                    surfaces: ["tone": .image(picture)])
                return {
                    canvas.noStroke()
                    canvas.shader(shader)
                    canvas.rect(8, 8, 48, 48)
                }
            }
        }
    }

    private let red = LinearRGBA.linear(red: 1, green: 0, blue: 0)
    private let green = LinearRGBA.linear(red: 0, green: 1, blue: 0)

    /// #1253 の完了条件 1・2。**組んだ後で書き換えた絵は、形だけを置き直したフレームにも出る。**
    ///
    /// 同じフレームで `image()` を描くと、そちらの経路が送るので隠れる。ここでは形の他に
    /// 何も描かず、書き換えた後の絵をその場で描いたものと突き合わせる。
    @Test(
        "組んだ後で絵を書き換えると、形だけを置き直したフレームに書き換えた画素が出る",
        arguments: PictureReader.allCases)
    func rewrittenPictureReachesAReplacedShape(_ reader: PictureReader) throws {
        let retained = try makeCanvas()
        let picture = try retained.createImage(8, 8)
        picture.fill(red)
        let shape = retained.createShape(try reader.body(retained, picture))
        try retained.draw {
            retained.background(.linear(red: 0, green: 0, blue: 0))
            retained.shape(shape)
        }
        let before = try retained.target.readPixels()

        picture.fill(green)
        try retained.draw {
            retained.background(.linear(red: 0, green: 0, blue: 0))
            retained.shape(shape)
        }
        let after = try retained.target.readPixels()

        let immediate = try makeCanvas()
        let immediatePicture = try immediate.createImage(8, 8)
        immediatePicture.fill(green)
        let paint = try reader.body(immediate, immediatePicture)
        try immediate.draw {
            immediate.background(.linear(red: 0, green: 0, blue: 0))
            paint()
        }

        // 書き換えが絵を変えることの裏 (変わらない絵なら、送らなくても一致してしまう)
        #expect(before != after, "書き換えた画素が面へ送られていない")
        #expect(after == (try immediate.target.readPixels()))
    }

    @Test("保持した形を配置した後の画像更新も描き切りへ届く", arguments: PictureReader.allCases)
    func pictureChangedAfterPlacement(_ reader: PictureReader) throws {
        let canvas = try makeCanvas()
        let picture = try canvas.createImage(8, 8)
        picture.fill(red)
        let shape = canvas.createShape(try reader.body(canvas, picture))
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(shape)
        }
        let before = try canvas.target.readPixels()
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(shape)
            picture.fill(green)
        }
        let after = try canvas.target.readPixels()
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(shape)
        }
        #expect(before != after)
        #expect(after == (try canvas.target.readPixels()))
    }

    /// #1253 の完了条件 3。**書き換えていない絵は、置き直しても送りを頼まない。**
    ///
    /// 送りは描き切りが届けるので、頼んだことは登録簿 (`RenderDevice.pendingUploads`) に
    /// 載ったかで見る (#749)。置く口の直後に見て、書き換えたフレームでは載ることも見る —
    /// 載らない実装でも通る検査にしない。
    @Test("書き換えていない絵を読む形は、置き直しても送りを頼まない", arguments: PictureReader.allCases)
    func untouchedPictureIsNotSentAgainWhenReplaced(_ reader: PictureReader) throws {
        let canvas = try makeCanvas()
        let picture = try canvas.createImage(8, 8)
        picture.fill(red)
        let shape = canvas.createShape(try reader.body(canvas, picture))
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(shape)
        }
        #expect(!picture.needsUpload, "組んだときの絵が届いていない")

        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(shape)
            canvas.shape(shape, 4, 4)
            #expect(!picture.isQueuedForUpload, "書き換えていない絵の送りを頼んでいる")
            #expect(canvas.gpu.pendingUploads.isEmpty)
        }

        picture.fill(green)
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            canvas.shape(shape)
            // 2 度置いても、登録簿には 1 度だけ載る
            canvas.shape(shape, 4, 4)
            #expect(picture.isQueuedForUpload, "書き換えた絵の送りを頼んでいない")
            #expect(canvas.gpu.pendingUploads.owners.count == 1)
        }
        #expect(!picture.needsUpload, "書き換えた絵が描き切りで届いていない")
    }

    @Test("何も入っていない形を置いても、何も起きない")
    func placingAnEmptyShapeDoesNothing() throws {
        let canvas = try makeCanvas(width: 8, height: 8)
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 1))
            canvas.shape(.empty)
            canvas.shape(canvas.createShape {})
        }
        #expect(canvas.get(4, 4) == .linear(red: 0, green: 0, blue: 1))
        #expect(Shape.empty.isEmpty)
    }
}

// MARK: - 組み立ての中で効かない口 (#1588)

/// 組み立ての中で効かない口が言う文面を、**実装とは別の場所に写して突き合わせる**
/// (`OutsideCallTests` と同じ形)。形に焼き付かない設定の 10 通は #1529 で足した。
private let insideShapeNotices: [Canvas.InsideShape: String] = [
    .background:
        "background() does nothing inside createShape { }. A shape cannot hold a repaint of "
            + "the whole surface, so call it before or after building the shape",
    .pixels:
        "Pixels are not read or written inside createShape { }, because what is built there has "
            + "not been drawn yet. There, get() returns transparent, set() and loadPixels() do "
            + "nothing, and pixels is not read again",
    .drawnOut:
        "createShape { }: the frame was drawn out while the shape was being built, so what was "
            + "built up to then was drawn into the frame, and the shape is empty. This is most "
            + "likely a fault inside mokume — please report it with this message at "
            + "https://github.com/mokume-metal/mokume/issues (#2850)",
    .frameEnd:
        "createShape { }: the frame of the canvas being built on was closed inside the shape by "
            + "endDraw(), so it stays open until the shape is finished and closes there; until then "
            + "the canvas is still drawing. Close it after building the shape",
    .frameStart:
        "createShape { }: a frame of the canvas being built on was started inside the shape (by "
            + "beginDraw() or draw { }). Starting it would drop what was built, so it was not "
            + "started: beginDraw() does nothing there, nor does the endDraw() that pairs with it, "
            + "and draw { } runs its block as part of the shape. Start the frame before or after "
            + "building the shape",
    .camera:
        "The camera and projection do nothing inside createShape { }. A shape cannot hold a "
            + "camera, so place it before or after building the shape",
    .clip:
        "The clip does nothing inside createShape { }. A clip works in the coordinates of the "
            + "surface, so a shape cannot hold it. Write it before or after building the shape",
    .effects:
        "Effects do nothing inside createShape { }. A shape cannot hold effects, so write them "
            + "before or after building the shape",
    .filter:
        "filter() does nothing inside createShape { }. It applies effects to the picture drawn "
            + "so far, which a shape has not drawn yet, so call it before or after building the shape",
    .light:
        "Lights do nothing inside createShape { }. A shape cannot hold a light, so place it "
            + "before or after building the shape",
    .surroundings:
        "The surroundings do nothing inside createShape { }. A shape cannot hold them, so place "
            + "them before or after building the shape",
    .shadow:
        "Shadows do nothing inside createShape { }. A shape cannot hold how shadows are cast or "
            + "received, so write it before or after building the shape",
    .material:
        "Materials do nothing inside createShape { }. A shape cannot hold a material, so write "
            + "it before or after building the shape",
    .particles:
        "Particles are not moved or drawn inside createShape { }. A shape cannot hold them, so "
            + "handle them before or after building the shape",
    .compute:
        "Compute is not run inside createShape { }. A shape cannot hold it, so ask for it before "
            + "or after building the shape",
    .positionLayout:
        "shape(at:layout:) does nothing inside createShape { }. A shape bakes the positions it "
            + "places into its vertices, but positions that a computation wrote live on the GPU "
            + "and are never read back, so call it before or after building the shape",
    .brightness:
        "exposure() and toneMapping() do nothing inside createShape { }. They set the brightness "
            + "of the whole surface, which a shape cannot hold, so call them before or after "
            + "building the shape",
    .debug:
        "debugMode() and noDebugMode() do nothing inside createShape { }. A shape cannot "
            + "hold the debug grid and axes, so call them before or after building the shape",
    .compositeGroup:
        "A composite group is not opened inside createShape { }. It draws into an "
            + "intermediate surface when it is placed, which a shape cannot record, so it was "
            + "not drawn as one group",
]

/// 組み立ての中で呼ぶ、画素の口。
enum PixelCallInsideShape: CaseIterable, CustomTestStringConvertible {
    case get
    case set
    case loadPixels
    case readPixels
    case writePixels
    case updatePixels

    var testDescription: String { "\(self)" }

    /// 書く口か。書く口は描き場所のフレームの中でだけ書ける。`updatePixels` (`Pixels.update`・#2450) も、
    /// 入口で許可を 1 回尋ねる書く口である。
    var writes: Bool { self == .set || self == .writePixels || self == .updatePixels }

    /// 呼ぶ。`get` の戻り値だけを返す。
    func call(on canvas: Canvas) -> LinearRGBA? {
        let white = LinearRGBA.linear(red: 1, green: 1, blue: 1)
        switch self {
        case .get: return canvas.get(5, 5)
        case .set: canvas.set(5, 5, white)
        case .loadPixels: canvas.loadPixels()
        case .readPixels: _ = canvas.pixels[5, 5]
        case .writePixels: canvas.pixels[5, 5] = white
        case .updatePixels: canvas.pixels.update { _, _, _ in white }
        }
        return nil
    }
}

/// 組み立ての中で揺らぎの設定を書き換える口 ([#1855] の経路 1)。本体の口と、置き場を共有する
/// 描き場所の口 (`pg.noiseSeed(7)` を本体の組み立ての中で呼ぶ・#1503)。
///
/// [#1855]: https://github.com/mokume-metal/mokume/issues/1855
enum NoiseChangeInsideShape: CaseIterable, CustomTestStringConvertible {
    case seed
    case detail
    case seedOnGraphics
    case detailOnGraphics

    var testDescription: String { "\(self)" }

    func change(on canvas: Canvas, graphics: Canvas) {
        switch self {
        case .seed: canvas.noiseSeed(7)
        case .detail: canvas.noiseDetail(2, 0.3)
        case .seedOnGraphics: graphics.noiseSeed(7)
        case .detailOnGraphics: graphics.noiseDetail(2, 0.3)
        }
    }
}

/// 組み立ての中で、組み立てている描き場所のフレームを開いて閉じる形 ([#1855] の反証 1)。
///
/// [#2201] から、フレームの外の描き場所では組み立ての中でフレームを始めない (閉包は組み立ての続きとして
/// 走り、対の `endDraw()` も何もしない)。
///
/// [#1855]: https://github.com/mokume-metal/mokume/issues/1855
/// [#2201]: https://github.com/mokume-metal/mokume/issues/2201
enum FrameInsideShape: CaseIterable, CustomTestStringConvertible {
    /// フレームの外の描き場所で、組み立ての中に `draw { }`。始めずに、閉包を組み立ての続きとして走らせる
    case drawOutsideAFrame
    /// 同じく、組み立ての中に `beginDraw()` と `endDraw()` の対 (`draw { }` と結果が揃うことの対照)
    case beginAndEndDrawOutsideAFrame
    /// フレームの外の描き場所で、入れ子の組み立ての内側に `draw { }`
    case drawInsideANestedBuild
    /// フレームの中の描き場所で、組み立ての中に `draw { }`。開いたフレームの続きとして走り、閉じない
    case drawInsideAnOpenFrame

    var testDescription: String { "\(self)" }
}

/// 組み立ての中で、組み立てている面のフレームを始める口 ([#2201])。
///
/// [#2201]: https://github.com/mokume-metal/mokume/issues/2201
enum FrameStartInsideShape: CaseIterable, CustomTestStringConvertible {
    case beginDraw
    /// `draw { }` の閉包の中で四角を置く (形に入ることを見る)
    case draw

    var testDescription: String { "\(self)" }
}

/// 描き場所の組み立ての中で本体のフレームを始めた後、その描き場所のフレームがどう終わるか ([#2509])。
/// どれも組み立ての出口で捨てる (#1834 と同じ規則・出口まで待たせるだけ) ことを、出口の後の呼び方ごとに見る。
///
/// [#2509]: https://github.com/mokume-metal/mokume/issues/2509
enum AfterMainFrameStartInsideBuild: CaseIterable, CustomTestStringConvertible {
    /// 組み立てが終わるだけ。捨てるのは出口である
    case exitOnly
    /// 出口の後に、描き場所の `endDraw()`。組み立てていない閉じ忘れと同じく、既に捨てたと言って何もしない
    case lateEndDraw
    /// 組み立ての中で、本体のフレームが始まった後に描き場所の `endDraw()` を呼ぶ。閉じて前のフレームの
    /// 中身を描くのではなく、出口で捨てる側に揃える
    case endDrawInsideBuild
    /// 出口の後に、捨てた描き場所を読む (`get`・`loadPixels()`・`set`)。越えたまま残さないので、
    /// フレームの外の扱い (前の絵が返る・書き込みは書かれない)
    case readAfterExit

    var testDescription: String { "\(self)" }
}

/// 組み立ての前に、描き場所のフレームが本体のフレームの境目を越える形 ([#2509])。
///
/// [#2509]: https://github.com/mokume-metal/mokume/issues/2509
enum HostBeforeLayerBuild: CaseIterable, CustomTestStringConvertible {
    /// 本体が `beginDraw()` で開いたフレームの中で、描き場所を開く (`setup()` で `canvas.beginDraw()` と書く形)
    case hostOpen
    /// 本体の `draw { }` の中で描き場所を開き、本体のフレームが終わった後に組み立てる
    case openedInAnEarlierHostFrame

    var testDescription: String { "\(self)" }
}

/// [#2201] の経路 2 をスケッチで踏む: `setup()` か `draw()` で、フレームを開いていない描き場所の
/// 組み立ての中で、円を置いてから、その描き場所のフレームを始める (`beginDraw()` か `draw { }`)。
/// 直す前は、フレームの頭の検めが組み立ての記録を「フレームの外で置いたもの」として捨て、
/// `placementLeak` (mokume の不具合を名乗る注意) を言い、mokume の検査の中では止まっていた。
///
/// [#2201]: https://github.com/mokume-metal/mokume/issues/2201
final class FrameStartInsideLayerBuild: Sketch {
    var call = FrameStartInsideShape.beginDraw
    /// `setup()` で組み立てるか (偽なら 1 枚目の `draw()`)
    var inSetup = true
    var layer: Canvas?
    var shape = Shape.empty
    var built = false
    var drawingAfterTheBuild = true
    init() {}
    static var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 30) }

    func setup() {
        layer = creating({ try createGraphics(16, 16) })
        if inSetup { build() }
    }

    func draw() {
        background(.linear(red: 0, green: 0, blue: 0))
        if !inSetup, !built { build() }
    }

    private func build() {
        guard let layer else { return }
        built = true
        shape = layer.createShape {
            layer.noStroke()
            layer.fill(.linear(red: 0, green: 1, blue: 0))
            layer.circle(0, 0, 20)
            switch call {
            case .beginDraw: layer.beginDraw()
            case .draw:
                try? layer.draw {
                    layer.fill(.linear(red: 0, green: 0, blue: 1))
                    layer.rect(4, 4, 2, 2)
                }
            }
        }
        drawingAfterTheBuild = layer.isDrawing
    }
}

/// [#2509] の再現をそのままスケッチで踏む: `setup()` で `canvas.beginDraw()` の後に `layer.beginDraw()` し、
/// 描き場所の組み立ての中で円を置いてから `canvas.beginDraw()` (本体の 2 度目のフレームの始まり)。
/// 直す前は、本体のフレームの始まりが組み立て中の描き場所の開いたフレームをその場で捨て、形が空になって
/// `shapeDrawnOutWhileBuilding` (mokume の不具合を名乗る注意) を言っていた。いまは出口まで待たせて、出口で
/// 捨てる。
///
/// [#2509]: https://github.com/mokume-metal/mokume/issues/2509
final class MainFrameStartInsideLayerBuild: Sketch {
    var layer: Canvas?
    var shape = Shape.empty
    var layerOpenAfterTheBuild = true
    init() {}
    static var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 30) }

    func setup() {
        layer = creating({ try createGraphics(16, 16) })
        guard let layer else { return }
        canvas.beginDraw()
        layer.beginDraw()
        shape = layer.createShape {
            layer.noStroke()
            layer.fill(.linear(red: 0, green: 1, blue: 0))
            layer.circle(0, 0, 20)
            canvas.beginDraw()
        }
        layerOpenAfterTheBuild = layer.isDrawing
        // 組み立ての出口が捨てた後の endDraw() は、既に捨てたと言って何もしない
        layer.endDraw()
        canvas.endDraw()
    }

    func draw() {
        background(.linear(red: 0, green: 0, blue: 0))
    }
}

extension ShapeTests {
    private static let black = LinearRGBA.linear(red: 0, green: 0, blue: 0)
    private static let red = LinearRGBA.linear(red: 1, green: 0, blue: 0)
    private static let green = LinearRGBA.linear(red: 0, green: 1, blue: 0)
    private static let blue = LinearRGBA.linear(red: 0, green: 0, blue: 1)
    private static let magenta = LinearRGBA.linear(red: 1, green: 0, blue: 1)

    /// 右下に赤い三角形を置く。内側の (11, 11) が赤くなる。
    private func placeTriangle(_ canvas: Canvas) {
        canvas.noStroke()
        canvas.fill(Self.red)
        canvas.triangle(8, 8, 16, 8, 8, 16)
    }

    /// 原点に緑の円を置く。(3, 3) を覆う。
    private func placeCircle(_ canvas: Canvas) {
        canvas.noStroke()
        canvas.fill(Self.green)
        canvas.circle(0, 0, 20)
    }

    @Test("文面は写しのまま")
    func insideShapeNoticesKeepTheirWording() {
        for (subject, original) in insideShapeNotices {
            #expect(subject.notice == original, "\(subject) の文面が変わっている")
        }
        for subject in Canvas.InsideShape.allCases {
            #expect(insideShapeNotices[subject] != nil, "\(subject) の原文が検査に無い")
        }
    }

    /// 同じフレームで先に置いてから組み立ての中で塗り直すと、溜め場が空になり、出口の切り出しが
    /// 溜め場の外を指して落ちていた ([#1588])。塗り直しは形に焼き付く先が無いので、注意して
    /// 無視する。周囲の背景も同じ鍵で言う。
    ///
    /// [#1588]: https://github.com/mokume-metal/mokume/issues/1588
    @Test("組み立ての中の塗り直しは、落ちずに注意して無視する", arguments: [false, true])
    func backgroundInsideABuildIsIgnored(surroundings: Bool) throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        var shape = Shape.empty
        try canvas.draw {
            canvas.background(Self.black)
            placeTriangle(canvas)
            shape = canvas.createShape {
                if surroundings {
                    canvas.background(Surroundings.sky)
                } else {
                    canvas.background(.linear(red: 1, green: 1, blue: 1))
                }
                placeCircle(canvas)
            }
        }
        #expect(canvas.get(11, 11) == Self.red, "先に置いた三角形が塗り直された")
        #expect(canvas.get(3, 3) == Self.black, "組み立てた円がフレームに出た")
        #expect(!shape.isEmpty)
        #expect(
            canvas.warnings.message(for: .backgroundInsideShape)
                == insideShapeNotices[.background])
        #expect(!canvas.warnings.hasWarned(.shapeDrawnOutWhileBuilding))

        try canvas.draw {
            canvas.background(Self.black)
            canvas.shape(shape, 8, 8)
        }
        #expect(canvas.get(8, 8) == Self.green, "組み立てた円が形に残っていない")
    }

    /// 画素の口は描き切ってから読み書きするので、組み立ての中で呼ぶと溜め場が空になって
    /// 落ちていた ([#1588])。組み立ての中では描き切らずに注意し、`get` は透明を返す。
    ///
    /// [#1588]: https://github.com/mokume-metal/mokume/issues/1588
    @Test(
        "組み立ての中の画素の口は、落ちずに注意して描き切らない",
        arguments: PixelCallInsideShape.allCases)
    func pixelsInsideABuildAreIgnored(_ call: PixelCallInsideShape) throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        var shape = Shape.empty
        var read: LinearRGBA?
        try canvas.draw {
            canvas.background(Self.black)
            placeTriangle(canvas)
            shape = canvas.createShape {
                placeCircle(canvas)
                read = call.call(on: canvas)
            }
        }
        if call == .get { #expect(read == .transparent) }
        #expect(canvas.get(11, 11) == Self.red, "先に置いた三角形がフレームから消えた")
        #expect(canvas.get(3, 3) == Self.black, "組み立てた円がフレームに出た")
        #expect(canvas.get(5, 5) != .linear(red: 1, green: 1, blue: 1), "組み立ての中で画素を書いた")
        #expect(!shape.isEmpty)
        #expect(canvas.warnings.message(for: .pixelsInsideShape) == insideShapeNotices[.pixels])
    }

    /// 先に何も溜めていなくても、組み立ての中で読むと描き切るので、円がフレームへ描かれて形から
    /// 抜けていた ([#1588] の完了条件 3)。
    ///
    /// [#1588]: https://github.com/mokume-metal/mokume/issues/1588
    @Test("何も溜めずに組み立ての中で読んでも、組み立てた円はフレームに出ず形に残る")
    func readingInsideABuildKeepsTheShape() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        var shape = Shape.empty
        try canvas.draw {
            canvas.background(Self.black)
            shape = canvas.createShape {
                placeCircle(canvas)
                _ = canvas.get(5, 5)
            }
        }
        #expect(canvas.get(3, 3) == Self.black, "組み立てた円がフレームに出た")
        #expect(!shape.isEmpty)

        try canvas.draw {
            canvas.background(Self.black)
            canvas.shape(shape, 8, 8)
        }
        #expect(canvas.get(8, 8) == Self.green)
    }

    /// `setup()` の中 (持ち越しの区間) で組み立てても同じ ([#1588] の完了条件 5)。区間の外の
    /// 塗り直しは、区間の外の注意を先に言う (`PlacingOutsideFrameTests` の
    /// `backgroundInsideCreateShapeOutsideIsRefused`)。
    ///
    /// [#1588]: https://github.com/mokume-metal/mokume/issues/1588
    @Test("setup() の中で組み立てても、塗り直しと画素の口は落ちずに注意する", arguments: [false, true])
    func callsInsideABuildDuringSetupAreIgnored(reading: Bool) throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        canvas.carriesOver = true
        placeTriangle(canvas)
        let shape = canvas.createShape {
            if reading {
                _ = canvas.get(5, 5)
            } else {
                canvas.background(.linear(red: 1, green: 1, blue: 1))
            }
            placeCircle(canvas)
        }
        canvas.carriesOver = false
        #expect(!shape.isEmpty)
        #expect(canvas.warnings.hasWarned(reading ? .pixelsInsideShape : .backgroundInsideShape))

        try canvas.draw {}
        #expect(canvas.placementsFoundOutsideRegions == 0)
        #expect(canvas.get(11, 11) == Self.red, "setup() で置いた三角形が持ち越されていない")
        #expect(canvas.get(3, 3) != Self.green, "組み立てた円がフレームに出た")
    }

    @Test("区間の外の組み立ての中で読んでも、落ちずに注意する")
    func readingInsideABuildOutsideTheRegionsIsIgnored() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let shape = canvas.createShape {
            placeCircle(canvas)
            _ = canvas.get(5, 5)
        }
        #expect(!shape.isEmpty)
        #expect(canvas.warnings.hasWarned(.pixelsInsideShape))
    }

    /// 普段の組み立ては黙ったまま ([#1588] の完了条件 6)。
    ///
    /// [#1588]: https://github.com/mokume-metal/mokume/issues/1588
    @Test("普段の組み立てでは、組み立ての中の注意は出ない")
    func ordinaryBuildingSaysNothingAboutInsideCalls() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let build = {
            _ = canvas.createShape {
                canvas.push()
                canvas.translate(2, 2)
                placeCircle(canvas)
                canvas.rect(0, 0, 4, 4)
                canvas.pop()
            }
        }
        build()
        try canvas.draw {
            canvas.background(Self.black)
            placeTriangle(canvas)
            build()
        }
        for key in [
            Canvas.Warning.backgroundInsideShape, .pixelsInsideShape, .shapeDrawnOutWhileBuilding,
        ] {
            #expect(!canvas.warnings.hasWarned(key), "\(key) を言った")
        }
    }

    // MARK: - 組み立ての途中で面を描き切らない (#1855)
    //
    // 約束 1 (`createShape { }` は中で描いたものを形として返し、そのフレームには描かない) と、約束 2
    // (置いたものは置いた時点の揺らぎの設定と、置いた時点の描き場所の絵で描く) を両方守る。直す前は
    // 約束 2 を守る描き切りが組み立ての途中に入り、形が空になって、描き切りまでに組み立てたぶんが
    // フレームへ描かれていた (#1588 の安全網)。

    /// 経路 1 ([#1855] の案 D)。揺らぎの設定は列ごとに写すので、書き換えても面を描き切らない。直す前は
    /// 置き場を共有する面を描き切り (`Canvas.changeNoise`)、組み立ての区間を失って空の形を返していた。
    ///
    /// 円は書き換えより前に、四角は後に組み立てる — どちらも形に入る。`nested` は入れ子の組み立ての
    /// 内側で書き換える (内も外も空になっていた)。
    ///
    /// [#1855]: https://github.com/mokume-metal/mokume/issues/1855
    @Test(
        "組み立ての中で揺らぎの設定を書き換えても、形は中で描いたものを持ち、フレームには出ない",
        arguments: NoiseChangeInsideShape.allCases, [false, true])
    func changingTheNoiseInsideABuildKeepsTheShape(
        _ change: NoiseChangeInsideShape, nested: Bool
    ) throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let layer = try canvas.createGraphics(16, 16)
        var shape = Shape.empty
        var passes = -1
        try canvas.draw {
            canvas.background(Self.black)
            placeTriangle(canvas)
            let build = {
                canvas.createShape {
                    placeCircle(canvas)
                    change.change(on: canvas, graphics: layer)
                    canvas.fill(Self.blue)
                    canvas.rect(4, 4, 2, 2)
                }
            }
            if nested {
                shape = canvas.createShape { canvas.shape(build()) }
            } else {
                shape = build()
            }
            passes = canvas.passesThisFrame
        }
        #expect(passes == 0, "組み立ての途中で本体を描き切った")
        #expect(!shape.isEmpty)
        #expect(!canvas.warnings.hasWarned(.shapeDrawnOutWhileBuilding))
        #expect(canvas.get(11, 11) == Self.red, "組み立ての前に置いた三角形が出ていない")
        #expect(canvas.get(3, 3) == Self.black, "組み立てた円がフレームに出た")
        #expect(canvas.get(5, 5) == Self.black, "組み立てた四角がフレームに出た")

        try canvas.draw {
            canvas.background(Self.black)
            canvas.shape(shape, 8, 8)
        }
        #expect(canvas.get(8, 8) == Self.green, "書き換えより前に組み立てた円が形に入っていない")
        #expect(canvas.get(13, 13) == Self.blue, "書き換えより後に組み立てた四角が形に入っていない")
    }

    /// 経路 2 ([#1855] の案 E)。組み立ての中で置いた描き場所が描き換わっても、置いた側は描き切らず、
    /// **組み立ての入口より前の列だけ**を置いた時点の絵の写しへ差し替える (#1656 の写しを組み立ての中へ
    /// 広げる)。組み立てた列は描き場所を読み続け、形として持ち歩く — 後で置けば、置いたときの絵を読む。
    /// 直す前は組み立ての中では写さずに描き切り、空の形を返していた。
    ///
    /// `continuing` は、描き換えの後にも同じ描き場所を組み立てる。
    ///
    /// [#1855]: https://github.com/mokume-metal/mokume/issues/1855
    @Test(
        "置いた描き場所を組み立ての中で描き換えても、形は中で描いたものを持ち、先に置いた所は置いた時点の絵で出る",
        arguments: [false, true])
    func changingAPlacedTargetInsideABuildKeepsTheShape(continuing: Bool) throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let layer = try canvas.createGraphics(8, 8)
        layer.beginDraw()
        layer.background(Self.blue)
        layer.endDraw()
        var shape = Shape.empty
        var passes = -1
        var copied = -1
        try canvas.draw {
            canvas.background(Self.black)
            // 右上に、置いた時点の絵 (青)
            canvas.image(layer, 8, 0)
            shape = canvas.createShape {
                placeCircle(canvas)
                // 形の中で描き場所を読む (左下)
                canvas.image(layer, 0, 8)
                layer.beginDraw()
                layer.background(Self.magenta)
                layer.endDraw()
                // 描き換えた後にも読む (右下)
                if continuing { canvas.image(layer, 8, 8) }
            }
            passes = canvas.passesThisFrame
            copied = canvas.placedPicturesCopied
        }
        #expect(passes == 0, "組み立ての途中で本体を描き切った")
        #expect(copied == 1, "先に置いた描き場所の絵を写していない")
        #expect(!shape.isEmpty)
        #expect(!canvas.warnings.hasWarned(.shapeDrawnOutWhileBuilding))
        #expect(canvas.get(12, 4) == Self.blue, "先に置いた描き場所が置いた時点の絵で出ていない")
        #expect(canvas.get(3, 3) == Self.black, "組み立てた円がフレームに出た")
        #expect(canvas.get(4, 12) == Self.black, "組み立ての中で置いた描き場所がフレームに出た")
        #expect(canvas.get(12, 12) == Self.black, "組み立ての中で置いた描き場所がフレームに出た")

        try canvas.draw {
            canvas.background(Self.black)
            canvas.shape(shape)
        }
        #expect(canvas.get(3, 3) == Self.green, "組み立てた円が形に入っていない")
        #expect(canvas.get(4, 12) == Self.magenta, "形が置いたときの描き場所の絵を読んでいない")
        if continuing {
            #expect(canvas.get(12, 12) == Self.magenta, "描き換えの後に組み立てた分が形に入っていない")
        }
    }

    /// 置いた側が置いた時点の絵の写しを持てない場面。
    enum NoPictureCopy: CaseIterable, CustomTestStringConvertible {
        /// 写しの上限 (``Canvas/placedPictureCopyLimit``) に達した
        case limitReached
        /// 写しを取るのに失敗した
        case copyFails

        var testDescription: String {
            switch self {
            case .limitReached: "写しの上限"
            case .copyFails: "写しの失敗"
            }
        }
    }

    /// 経路 2 の逃げ道 ([#1855] の案 E の代償・[#2850])。置いた側の写しが上限 (``Canvas/placedPictureCopyLimit``)
    /// に達しているか写しの取得が失敗すれば、置いた時点の絵を守るために置いた側を描き切る。**描き切るのは組み立ての
    /// 前に置いた列だけで、組み立てている区間は描き切らずに残す** — 形は組み立てた中身を持ち、安全網の注意は出ない。
    /// 直す前は組み立ての区間ごと描き切って空の形を返し、組み立てた円がフレームに出た。
    ///
    /// [#1855]: https://github.com/mokume-metal/mokume/issues/1855
    /// [#2850]: https://github.com/mokume-metal/mokume/issues/2850
    @Test(
        "置いた側が写しを持てなくても、組み立ての中の描き換えは組み立てた中身を残し、先に置いた所だけを描き切る",
        arguments: NoPictureCopy.allCases)
    func changingAPlacedTargetWithoutACopyInsideABuildKeepsTheShape(cause: NoPictureCopy) throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let layer = try canvas.createGraphics(8, 8)
        var shape = Shape.empty
        var passes = -1
        try canvas.draw {
            canvas.background(Self.black)
            switch cause {
            case .limitReached:
                // 「置く → 描き換える」を上限の回数だけ繰り返し、写しを使い切る
                for _ in 0..<Canvas.placedPictureCopyLimit {
                    canvas.image(layer, 8, 0)
                    layer.beginDraw()
                    layer.background(Self.blue)
                    layer.endDraw()
                }
            case .copyFails:
                layer.beginDraw()
                layer.background(Self.blue)
                layer.endDraw()
            }
            canvas.image(layer, 8, 0)
            if cause == .copyFails { canvas.failPlacedPictureCopyForTesting = .encoderUnavailable }
            shape = canvas.createShape {
                placeCircle(canvas)
                layer.beginDraw()
                layer.background(Self.magenta)
                layer.endDraw()
                // 描き切りの後にも組み立てる (左下)
                canvas.image(layer, 0, 8)
                // さらに描き換えても、組み立てた区間は写しへ差し替えず、描き場所のいまの絵を読み続ける
                // (組み立ての前の列はもう描いたので、写すものが無い)
                layer.beginDraw()
                layer.background(Self.red)
                layer.endDraw()
            }
            canvas.failPlacedPictureCopyForTesting = nil
            passes = canvas.passesThisFrame
        }
        switch cause {
        case .limitReached:
            #expect(canvas.placedPictureCopyLimitReached == 1, "組み立ての中で写しを試していない")
        case .copyFails:
            #expect(canvas.placedPicturesCopied == 0, "写しの失敗が差し込まれていない")
        }
        #expect(passes == 1, "置いた側を描き切っていない (検査の前提)")
        #expect(!shape.isEmpty, "組み立てた中身が形に残っていない")
        #expect(!canvas.warnings.hasWarned(.shapeDrawnOutWhileBuilding), "安全網に届いた")
        // 描き切りは組み立ての前の列だけ。置いた時点の絵 (青) を守り、組み立てた分はフレームに出ない
        #expect(canvas.get(12, 4) == Self.blue, "先に置いた描き場所が置いた時点の絵で出ていない")
        #expect(canvas.get(3, 3) == Self.black, "組み立てた円がフレームに出た")
        #expect(canvas.get(4, 12) == Self.black, "組み立ての中で置いた描き場所がフレームに出た")

        try canvas.draw {
            canvas.background(Self.black)
            canvas.shape(shape)
        }
        #expect(canvas.get(3, 3) == Self.green, "描き切りより前に組み立てた円が形に入っていない")
        #expect(canvas.get(4, 12) == Self.red, "描き切りの後に組み立てた描き場所が、描き場所のいまの絵を読んでいない")
    }

    /// 形の記録の特徴を文字にしたもの。読む面 (描き場所) は面ごとに別なので含めず、頂点・添字・置き場所・
    /// 区間の位置と数・輪郭・塗りの区間・線・部品を比べる。
    ///
    /// **続く区間で設定が同じものは 1 本にして比べる。** 逃げ道は開いている列を閉じてから預けるので、描き切りの
    /// 前後で同じ設定の列が 2 本に分かれる。描く順も絵も変わらない (列の切れ目だけが違う)。
    private func signature(of shape: Shape) -> String {
        var merged: [Shape.Run] = []
        for run in shape.runs {
            if var last = merged.last, last.sameSettings(as: run), last.start + last.count == run.start,
                last.indexStart + last.indexCount == run.indexStart || run.indexCount == 0
            {
                last.count += run.count
                last.indexCount += run.indexCount
                merged[merged.count - 1] = last
            } else {
                merged.append(run)
            }
        }
        let runs = merged.map {
            "\($0.source) \($0.mode) \($0.start) \($0.count) \($0.indexStart) \($0.indexCount)"
        }
        return [
            "vertices \(shape.vertices)", "solid \(shape.solidVertices)", "indices \(shape.solidIndices)",
            "forms \(shape.forms)", "runs \(runs)", "strokes \(shape.strokeRanges)",
            "fills \(shape.fillRanges)", "solidStrokes \(shape.solidStrokes)",
            "gpuStrokes \(shape.gpuStrokes)", "parts \(shape.solidParts)",
        ].joined(separator: "\n")
    }

    /// 2 つの文字の、最初に違う行。
    private func difference(_ left: String, _ right: String) -> String {
        for (a, b) in zip(left.split(separator: "\n"), right.split(separator: "\n")) where a != b {
            return "\(a.prefix(400)) <> \(b.prefix(400))"
        }
        return ""
    }

    /// 平面・基本図形・細い輪郭・立体・入れ子の形を、`between` の前後で記録する。
    private func buildMixed(_ canvas: Canvas, picture: Canvas, between: () -> Void) {
        canvas.noStroke()
        canvas.fill(Self.green)
        canvas.circle(6, 6, 8)
        canvas.fill(Self.red)
        canvas.triangle(2, 12, 10, 12, 6, 20)
        canvas.stroke(Self.blue)
        canvas.strokeWeight(0.3)
        canvas.line(0, 0, 20, 14)
        // 輪郭のある立体 (立体の線の元)
        canvas.stroke(Self.green)
        canvas.strokeWeight(0.5)
        canvas.fill(Self.magenta)
        canvas.push()
        canvas.translate(14, 14, 0)
        canvas.box(6)
        canvas.pop()
        canvas.noStroke()
        patch(canvas, indexed: true)
        // 太い輪郭のある三角形と楕円 (輪郭の区間・輪の塗りの区間)
        canvas.stroke(Self.red)
        canvas.strokeWeight(2)
        canvas.fill(Self.blue)
        canvas.triangle(12, 10, 20, 10, 16, 16)
        // 絵を貼った塗りは基本図形の経路に乗らず、輪の塗りの区間を記録する
        canvas.texture(picture)
        canvas.ellipse(10, 10, 12, 8)
        canvas.noTexture()
        canvas.noStroke()
        between()
        patch(canvas, indexed: true, x: 2)
        canvas.fill(Self.blue)
        canvas.rect(12, 2, 6, 6)
        canvas.stroke(Self.green)
        canvas.strokeWeight(1)
        canvas.line(2, 18, 18, 18)
        canvas.noStroke()
        canvas.fill(Self.red)
        canvas.push()
        canvas.translate(6, 14, 0)
        canvas.sphere(3, detail: 8)
        canvas.pop()
        let inner = canvas.createShape {
            canvas.noStroke()
            canvas.fill(Self.green)
            canvas.circle(3, 3, 4)
            canvas.box(2)
        }
        canvas.shape(inner, 1, 1)
    }

    /// 完了条件 2 ([#2850])。置いた側を描き切る逃げ道に入った組み立ては、**描き切りの無い組み立てと同じ形**になる。
    /// 描き切りは組み立てている区間を預けて溜め場の先頭へ引き戻すので、区間の位置 (頂点・添字・置き場所・列) が
    /// ずれると、形が欠けるか別のものを指す。組み立ての前にも、平面・立体・基本図形・細い輪郭を置いて、起点が 0
    /// でない所から戻す。`nested` は入れ子の内側で逃げ道に入る (外側の印も引く)。
    ///
    /// [#2850]: https://github.com/mokume-metal/mokume/issues/2850
    @Test("置いた側を描き切る逃げ道に入った組み立ては、描き切りの無い組み立てと同じ形になる", arguments: [false, true])
    func aBuildThatDrawsOutThePlacedPartIsTheSameShape(nested: Bool) throws {
        func run(drawsOut: Bool) throws -> (shape: Shape, passes: Int, canvas: Canvas) {
            let canvas = try makeCanvas(width: 24, height: 24)
            let layer = try canvas.createGraphics(8, 8)
            var shape = Shape.empty
            var passes = -1
            try canvas.draw {
                canvas.background(Self.black)
                // 組み立ての前に置いたもの。どの並びも起点が 0 でなくなる
                canvas.noStroke()
                canvas.fill(Self.red)
                canvas.rect(0, 0, 3, 3)
                canvas.stroke(Self.green)
                canvas.strokeWeight(0.3)
                canvas.line(0, 23, 23, 0)
                canvas.noStroke()
                canvas.fill(Self.blue)
                canvas.push()
                canvas.translate(20, 20, 0)
                canvas.sphere(2, detail: 8)
                canvas.pop()
                canvas.image(layer, 16, 0)
                // 添字のある立体も組み立ての前に置く (添字の並びの起点も 0 でなくなる)
                patch(canvas, indexed: true, x: 3)
                if drawsOut { canvas.failPlacedPictureCopyForTesting = .encoderUnavailable }
                let between = {
                    guard drawsOut else { return }
                    layer.beginDraw()
                    layer.background(Self.magenta)
                    layer.endDraw()
                }
                if nested {
                    shape = canvas.createShape {
                        canvas.noStroke()
                        canvas.fill(Self.red)
                        canvas.rect(20, 20, 3, 3)
                        let inner = canvas.createShape { self.buildMixed(canvas, picture: layer, between: between) }
                        canvas.shape(inner)
                    }
                } else {
                    shape = canvas.createShape { buildMixed(canvas, picture: layer, between: between) }
                }
                canvas.failPlacedPictureCopyForTesting = nil
                passes = canvas.passesThisFrame
                // 描き切りの無いほうも、組み立ての後に同じ絵へ描き換える (形が読む描き場所の絵を揃える)
                if !drawsOut {
                    layer.beginDraw()
                    layer.background(Self.magenta)
                    layer.endDraw()
                }
            }
            return (shape, passes, canvas)
        }
        let plain = try run(drawsOut: false)
        let drawn = try run(drawsOut: true)
        #expect(plain.passes == 0, "検査の前提: 描き切りの無い組み立てが描き切った")
        // 検査の前提: 並べ替えを見たい並びが、どれも中身を持つ
        #expect(!plain.shape.strokeRanges.isEmpty, "輪郭の区間が無い")
        #expect(!plain.shape.fillRanges.isEmpty, "輪の塗りの区間が無い")
        #expect(!plain.shape.solidIndices.isEmpty, "添字が無い")
        #expect(!plain.shape.solidStrokes.isEmpty, "立体の線が無い")
        #expect(drawn.passes == 1, "検査の前提: 逃げ道に入っていない")
        #expect(!drawn.canvas.warnings.hasWarned(.shapeDrawnOutWhileBuilding), "安全網に届いた")
        #expect(
            signature(of: drawn.shape) == signature(of: plain.shape),
            Comment(rawValue: "預けて戻した形が、描き切りの無い形と違う: " + difference(signature(of: drawn.shape), signature(of: plain.shape))))

        // 形を置いた絵も同じ
        func picture(_ run: (shape: Shape, passes: Int, canvas: Canvas)) throws -> [LinearRGBA] {
            var pixels: [LinearRGBA] = []
            try run.canvas.draw {
                run.canvas.background(Self.black)
                run.canvas.shape(run.shape)
            }
            for y in 0..<24 { for x in 0..<24 { pixels.append(run.canvas.get(x, y)) } }
            return pixels
        }
        #expect(try picture(drawn) == picture(plain), "形を置いた絵が違う")
    }

    /// 逃げ道の描き切りが投げても ([#2850])、預けた組み立ての区間は元の位置へ戻り、形は欠けない。描き切れなかった
    /// 組み立ての前の列は溜め場に残り、フレームの終わりの描き切りが描く。
    ///
    /// [#2850]: https://github.com/mokume-metal/mokume/issues/2850
    @Test("置いた側の描き切りが失敗しても、組み立てた区間は元の位置へ戻り、形は欠けない")
    func aFailedDrawOutKeepsTheBuiltShape() throws {
        func build(failing: Bool) throws -> Shape {
            let canvas = try makeCanvas(width: 24, height: 24)
            let layer = try canvas.createGraphics(8, 8)
            var shape = Shape.empty
            try canvas.draw {
                canvas.background(Self.black)
                canvas.noStroke()
                canvas.fill(Self.red)
                canvas.rect(0, 0, 3, 3)
                canvas.image(layer, 16, 0)
                if failing {
                    canvas.failPlacedPictureCopyForTesting = .encoderUnavailable
                    canvas.failureForTesting = .encoderUnavailable
                }
                shape = canvas.createShape {
                    buildMixed(canvas, picture: layer) {
                        guard failing else { return }
                        layer.beginDraw()
                        layer.background(Self.magenta)
                        layer.endDraw()
                    }
                }
                canvas.failPlacedPictureCopyForTesting = nil
                canvas.failureForTesting = nil
                #expect(!canvas.warnings.hasWarned(.shapeDrawnOutWhileBuilding), "安全網に届いた")
            }
            return shape
        }
        #expect(try signature(of: build(failing: true)) == signature(of: build(failing: false)))
    }

    /// 面どうしが置き合っていると、置いた側を描き切る逃げ道の中で、同じ面の逃げ道へもう一度入る ([#2850] の反証)。
    /// 描き切りは先に、自分を置いた面に絵を写させる (`settlePlacersBeforeChange()`) ので、P の描き切りが Q に写させ、
    /// Q の描き切りが P に写させる。内側は溜め場が空で走り、外側は描き切りの後でもう一度印を引く — 二重に引くと
    /// 印が負になり、形が欠けるか、安全網が空の形を返す。
    ///
    /// [#2850]: https://github.com/mokume-metal/mokume/issues/2850
    @Test("置き合う面で逃げ道が入れ子になっても、印を二重に引かず、形は組み立てた中身を持つ")
    func aReenteredDrawOutDoesNotRebaseTwice() throws {
        func build(reentering: Bool) throws -> (shape: Shape, canvas: Canvas) {
            let main = try makeCanvas(width: 24, height: 24)
            let p = try main.createGraphics(24, 24)
            let q = try main.createGraphics(24, 24)
            let r = try main.createGraphics(8, 8)
            var shape = Shape.empty
            try main.draw {
                // P と Q は描いている最中 (置いても注意だけで置ける)
                p.beginDraw()
                q.beginDraw()
                p.background(Self.black)
                // P は R と Q を置き、Q は P を置く。R が描き換わると、P の描き切りが Q に写させ、Q の描き切りが
                // P に写させる
                p.image(r, 16, 0)
                p.image(q, 0, 16)
                q.image(p, 0, 0)
                if reentering {
                    p.failPlacedPictureCopyForTesting = .encoderUnavailable
                    q.failPlacedPictureCopyForTesting = .encoderUnavailable
                }
                shape = p.createShape {
                    self.buildMixed(p, picture: r) {
                        guard reentering else { return }
                        r.beginDraw()
                        r.background(Self.magenta)
                        r.endDraw()
                    }
                }
                p.failPlacedPictureCopyForTesting = nil
                q.failPlacedPictureCopyForTesting = nil
                #expect(!p.warnings.hasWarned(.shapeDrawnOutWhileBuilding), "安全網に届いた")
                p.endDraw()
                q.endDraw()
            }
            return (shape, p)
        }
        let plain = try build(reentering: false)
        let nested = try build(reentering: true)
        #expect(!nested.shape.isEmpty)
        #expect(signature(of: nested.shape) == signature(of: plain.shape), "入れ子の逃げ道を通った形が、通らない形と違う")
    }

    /// 経路 3 ([#1855] の案 G)。描き場所の組み立ての中で、その描き場所の `endDraw()` を呼ぶと、1 度
    /// 注意して**一番外の組み立ての出口まで閉じるのを待たせる**。直す前は呼んだ時点でフレームを閉じ、
    /// 描き切りが組み立ての区間を空にして、空の形を返していた。
    ///
    /// 呼んだ後に組み立てた四角も形に入る。`nested` は入れ子の内側で呼ぶ — 閉じるのは外側の出口で、
    /// 1 度だけである。
    ///
    /// [#1855]: https://github.com/mokume-metal/mokume/issues/1855
    @Test(
        "描き場所の組み立ての中で endDraw() を呼ぶと、フレームは組み立ての出口で閉じ、形は中で描いたものを持つ",
        arguments: [false, true])
    func endingTheDrawInsideABuildClosesTheFrameAtTheExit(nested: Bool) throws {
        let host = try makeCanvas(width: 16, height: 16)
        let layer = try host.createGraphics(16, 16)
        let framesBefore = layer.framesDrawn
        layer.beginDraw()
        layer.background(Self.black)
        placeTriangle(layer)
        var openAfterTheCall = false
        var openAfterTheInnerExit = false
        let build = {
            layer.createShape {
                placeCircle(layer)
                layer.endDraw()
                openAfterTheCall = layer.isDrawing
                layer.fill(Self.blue)
                layer.rect(4, 4, 2, 2)
            }
        }
        let shape: Shape
        if nested {
            shape = layer.createShape {
                let inner = build()
                openAfterTheInnerExit = layer.isDrawing
                layer.shape(inner)
            }
        } else {
            shape = build()
        }
        #expect(openAfterTheCall, "呼んだ時点でフレームを閉じた")
        if nested { #expect(openAfterTheInnerExit, "内側の組み立ての出口でフレームを閉じた") }
        #expect(!layer.isDrawing, "組み立ての出口の後もフレームが開いたまま")
        #expect(layer.framesDrawn == framesBefore + 1, "閉じたフレームの数が 1 でない")
        #expect(!shape.isEmpty)
        #expect(layer.warnings.message(for: .frameEndInsideShape) == insideShapeNotices[.frameEnd])
        #expect(!layer.warnings.hasWarned(.shapeDrawnOutWhileBuilding))
        #expect(layer.get(11, 11) == Self.red, "組み立ての前に置いた三角形が出ていない")
        #expect(layer.get(3, 3) == Self.black, "組み立てた円がフレームに出た")

        layer.beginDraw()
        layer.background(Self.black)
        layer.shape(shape, 8, 8)
        layer.endDraw()
        #expect(layer.get(8, 8) == Self.green, "組み立てた円が形に入っていない")
        #expect(layer.get(13, 13) == Self.blue, "endDraw() の後に組み立てた四角が形に入っていない")
        #expect(!layer.warnings.hasWarned(.notDrawing), "出口で閉じた後の endDraw() を閉じ忘れと取り違えた")
    }

    /// 経路 3 の兄弟 ([#1855] の反証 1)。`draw { }` も閉包の終わりで `endFrame()` → `flush()` と進み、
    /// 組み立ての中で開いた `draw { }` は組み立ての区間ごと描き切って形を空にしていた。#1855 では出口まで
    /// 閉じるのを待たせた。
    ///
    /// [#2201] から、フレームの外の描き場所では**組み立ての中でフレームを始めない** — `draw { }` は閉包を
    /// 組み立ての続きとして走らせ、`beginDraw()` と対の `endDraw()` は何もしない (`InsideShape.frameStart`)。
    /// 始めると、それより前に組み立てたものが「フレームの外で置いたもの」として捨てられていた。描き場所は
    /// フレームの外のままで、`draw { }` と `beginDraw()` / `endDraw()` の対で結果が揃う。
    ///
    /// 開いているフレームの中の `draw { }` は、そのフレームの続きとして走って閉じない (今までどおり)。
    ///
    /// [#1855]: https://github.com/mokume-metal/mokume/issues/1855
    /// [#2201]: https://github.com/mokume-metal/mokume/issues/2201
    @Test(
        "組み立ての中でフレームを開こうとしても、閉じていた描き場所は始めず、開いていたなら続きとして走る。どちらも形は中で描いたものを持つ",
        arguments: FrameInsideShape.allCases)
    func openingAFrameInsideABuildKeepsTheShape(_ form: FrameInsideShape) throws {
        let host = try makeCanvas(width: 16, height: 16)
        let layer = try host.createGraphics(16, 16)
        layer.beginDraw()
        layer.background(Self.black)
        layer.endDraw()
        if form == .drawInsideAnOpenFrame { layer.beginDraw() }
        let framesBefore = layer.framesDrawn
        var drawingAfterTheBody = false
        func circleAndSquare() {
            placeCircle(layer)
            layer.fill(Self.blue)
            layer.rect(4, 4, 2, 2)
        }
        let build = {
            layer.createShape {
                switch form {
                case .drawOutsideAFrame, .drawInsideANestedBuild, .drawInsideAnOpenFrame:
                    try? layer.draw { circleAndSquare() }
                case .beginAndEndDrawOutsideAFrame:
                    layer.beginDraw()
                    circleAndSquare()
                    layer.endDraw()
                }
                drawingAfterTheBody = layer.isDrawing
            }
        }
        let shape: Shape
        if form == .drawInsideANestedBuild {
            shape = layer.createShape { layer.shape(build()) }
        } else {
            shape = build()
        }
        #expect(!shape.isEmpty)
        #expect(!layer.warnings.hasWarned(.shapeDrawnOutWhileBuilding))
        #expect(!layer.warnings.hasWarned(.frameEndInsideShape), "閉じていないのに注意した")
        if form == .drawInsideAnOpenFrame {
            #expect(drawingAfterTheBody, "組み立ての中でフレームを閉じた")
            #expect(layer.isDrawing, "開いていたフレームを組み立ての出口で閉じた")
            #expect(layer.framesDrawn == framesBefore)
            #expect(!layer.warnings.hasWarned(.frameStartInsideShape), "始めていないのに注意した")
            layer.endDraw()
        } else {
            #expect(!drawingAfterTheBody, "組み立ての中で描き場所のフレームを始めた")
            #expect(!layer.isDrawing, "組み立ての出口の後に描き場所のフレームが開いている")
            #expect(layer.framesDrawn == framesBefore, "組み立ての中で始めたフレームを閉じた")
            #expect(
                layer.warnings.message(for: .frameStartInsideShape) == insideShapeNotices[.frameStart])
            #expect(
                !layer.warnings.hasWarned(.notDrawing),
                "始めなかった beginDraw() と対の endDraw() を、beginDraw() より前と言った")
        }
        #expect(layer.get(3, 3) == Self.black, "組み立てた円がフレームに出た")

        layer.beginDraw()
        layer.background(Self.black)
        layer.shape(shape, 8, 8)
        layer.endDraw()
        #expect(layer.get(8, 8) == Self.green, "組み立てた円が形に入っていない")
        #expect(layer.get(13, 13) == Self.blue, "組み立てた四角が形に入っていない")
    }

    /// [#2201] の経路 2 (完了条件 1)。フレームを開いていない描き場所の組み立ての中で、円を置いてから
    /// その描き場所のフレームを始める。**始めない** — 円を持つ形が返り、描き場所はフレームの外のまま。
    /// 直す前は、フレームの頭の検めが組み立てた円を「フレームの外で置いたもの」として捨て、形が空になり、
    /// `placementLeak` (mokume の不具合を名乗る注意) を言っていた。mokume の検査の中では `assertionFailure`
    /// で止まる (検査の中では止まるのが既定 — `Canvas.stopsOnPlacementOutsideRegions`)。
    ///
    /// `setup()` の中 (本体は持ち越しの区間) と `draw()` の中 (本体のフレームの中) の両方で見る。
    ///
    /// [#2201]: https://github.com/mokume-metal/mokume/issues/2201
    @Test(
        "フレームを開いていない描き場所の組み立ての中でその描き場所のフレームを始めても、始めずに形が中で描いたものを持つ",
        arguments: [true, false], FrameStartInsideShape.allCases)
    func startingTheFrameOfAClosedTargetInsideABuildKeepsTheShape(
        inSetup: Bool, call: FrameStartInsideShape
    ) throws {
        let sketch = FrameStartInsideLayerBuild()
        sketch.inSetup = inSetup
        sketch.call = call
        let runtime = try makeRuntime(sketch)
        try runtime.advance()
        let layer = try #require(sketch.layer, "描き場所を作れなかった")
        #expect(sketch.built, "組み立てていない")
        #expect(!sketch.drawingAfterTheBuild, "組み立ての出口の後に描き場所のフレームが開いている")
        #expect(!layer.isDrawing)
        #expect(!sketch.shape.isEmpty)
        #expect(layer.placementsFoundOutsideRegions == 0, "組み立ての記録を置き漏れと見なした")
        #expect(!layer.warnings.hasWarned(.placementLeak))
        #expect(!layer.warnings.hasWarned(.shapeDrawnOutWhileBuilding))
        #expect(!layer.warnings.hasWarned(.frameEndInsideShape))
        #expect(
            layer.warnings.message(for: .frameStartInsideShape) == insideShapeNotices[.frameStart])

        layer.beginDraw()
        layer.background(Self.black)
        layer.shape(sketch.shape, 8, 8)
        layer.endDraw()
        #expect(layer.get(8, 8) == Self.green, "組み立てた円が形に入っていない")
        if call == .draw {
            #expect(layer.get(13, 13) == Self.blue, "draw { } の中で組み立てた四角が形に入っていない")
        }
    }

    /// [#2201] の経路 1 (完了条件 2)。直に作った面 (時刻の置き場の持ち主) が `beginDraw()` で開いた
    /// フレームの中の組み立てで、もう一度フレームを始める。**始めない** — 開いていたフレームはそのまま
    /// 続き、続く `endDraw()` で組み立ての前に置いた四角が描かれる。直す前は、持ち主の面では `beginDraw()`
    /// で開いたフレームがいつも境目を越えた扱いになるので、閉じ忘れとして捨てて始め直し、形が空になって
    /// いた。
    ///
    /// [#2201]: https://github.com/mokume-metal/mokume/issues/2201
    @Test(
        "直に作った面が beginDraw() で開いたフレームの中の組み立てで、もう一度フレームを始めても、捨てずに形が中で描いたものを持つ",
        arguments: FrameStartInsideShape.allCases)
    func startingTheOwnersFrameAgainInsideABuildKeepsTheFrame(_ call: FrameStartInsideShape) throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        canvas.beginDraw()
        canvas.background(Self.black)
        canvas.noStroke()
        canvas.fill(Self.red)
        canvas.rect(0, 0, 4, 4)
        let framesBefore = canvas.framesDrawn
        let shape = canvas.createShape {
            placeCircle(canvas)
            switch call {
            case .beginDraw: canvas.beginDraw()
            case .draw:
                try? canvas.draw {
                    canvas.fill(Self.blue)
                    canvas.rect(4, 4, 2, 2)
                }
            }
        }
        #expect(canvas.isDrawing, "開いていたフレームが続いていない")
        #expect(canvas.framesDrawn == framesBefore, "開いていたフレームを捨てた")
        #expect(!shape.isEmpty)
        #expect(!canvas.warnings.hasWarned(.unfinishedFrameDropped))
        #expect(!canvas.warnings.hasWarned(.shapeDrawnOutWhileBuilding))
        #expect(
            canvas.warnings.message(for: .frameStartInsideShape) == insideShapeNotices[.frameStart])
        canvas.endDraw()
        #expect(canvas.get(2, 2) == Self.red, "組み立ての前に置いた四角が、続く endDraw() で描かれていない")
        #expect(canvas.get(6, 6) == Self.black, "組み立てた円がフレームに出た")

        try canvas.draw {
            canvas.background(Self.black)
            canvas.shape(shape, 8, 8)
        }
        #expect(canvas.get(8, 8) == Self.green, "組み立てた円が形に入っていない")
        if call == .draw {
            #expect(canvas.get(13, 13) == Self.blue, "draw { } の中で組み立てた四角が形に入っていない")
        }
    }

    /// [#2201] の完了条件 3。組み立ての中で `endDraw()` を待たせた後の `beginDraw()` を、持ち主の面でも
    /// 描き場所でも同じく `frameStart` で断り、フレームは出口で 1 度だけ閉じる (#1855 の案 G のまま)。
    /// 直す前は、描き場所では「`endDraw()` がまだ」と言って断り (`Warning.alreadyDrawing`)、持ち主の面では
    /// 待たせたフレームを閉じ忘れとして捨てて始め直していた (形は空・出口の後もフレームが開いたまま)。
    /// `nested` は入れ子の内側で呼ぶ。
    ///
    /// [#2201]: https://github.com/mokume-metal/mokume/issues/2201
    @Test(
        "組み立ての中で endDraw() を待たせた後の beginDraw() は、持ち主の面でも描き場所でも始めず、フレームは出口で 1 度だけ閉じる",
        arguments: [false, true], [false, true])
    func beginningAgainAfterAnAwaitedEndInsideABuildIsRefused(onGraphics: Bool, nested: Bool) throws {
        let host = try makeCanvas(width: 16, height: 16)
        let target = try onGraphics ? host.createGraphics(16, 16) : host
        target.beginDraw()
        target.background(Self.black)
        placeTriangle(target)
        let framesBefore = target.framesDrawn
        var drawingAfterTheCall = false
        let build = {
            target.createShape {
                placeCircle(target)
                target.endDraw()
                target.beginDraw()
                drawingAfterTheCall = target.isDrawing
                target.fill(Self.blue)
                target.rect(4, 4, 2, 2)
            }
        }
        let shape = nested ? target.createShape { target.shape(build()) } : build()
        #expect(drawingAfterTheCall, "待たせたフレームが組み立ての中で閉じた")
        #expect(!target.isDrawing, "組み立ての出口の後もフレームが開いたまま")
        #expect(target.framesDrawn == framesBefore + 1, "閉じたフレームの数が 1 でない")
        #expect(!shape.isEmpty)
        #expect(!target.warnings.hasWarned(.unfinishedFrameDropped), "待たせたフレームを捨てた")
        #expect(!target.warnings.hasWarned(.shapeDrawnOutWhileBuilding))
        #expect(
            !target.warnings.hasWarned(.alreadyDrawing),
            "閉じるのを待たせた後の beginDraw() を「endDraw() がまだ」と言った")
        #expect(
            target.warnings.message(for: .frameStartInsideShape) == insideShapeNotices[.frameStart])
        #expect(target.get(11, 11) == Self.red, "組み立ての前に置いた三角形が出ていない")
        #expect(target.get(3, 3) == Self.black, "組み立てた円がフレームに出た")

        target.beginDraw()
        target.background(Self.black)
        target.shape(shape, 8, 8)
        target.endDraw()
        #expect(target.get(8, 8) == Self.green, "組み立てた円が形に入っていない")
        #expect(target.get(13, 13) == Self.blue, "beginDraw() の後に組み立てた四角が形に入っていない")
    }

    /// [#2509] の完了条件 1・2・3。描き場所の組み立ての中で、本体のフレームを始める (`canvas.beginDraw()`・
    /// `canvas.draw { }`)。**組み立て中の描き場所の開いたフレームは、その場で捨てず、組み立ての出口まで待たせて
    /// 出口で捨てる** (#1855 の案 G の `endDraw()` と同じ仕組み・#1834 と同じ規則)。形は円を持ち、
    /// `shapeDrawnOutWhileBuilding` (空の形と「mokume の不具合」を名乗る注意) は出ない。直す前は、本体の
    /// フレームの始まりが `dropFrameLeftOpen(before:)` で描き場所の開いたフレームをその場で捨て、組み立てた円ごと
    /// 消えて形が空になっていた。
    ///
    /// 出口で捨てるので、**越えたまま開いたフレームを出口の後に残さない** (ADR-0021 決定 4)。出口の後は
    /// フレームの外で、前の絵が読め、書き込みは書かれず、遅れた `endDraw()` は既に捨てたと言って何もしない。
    /// 組み立てにフレーム N の中身を置いていても、描かれない (捨てる)。
    ///
    /// [#1834]: https://github.com/mokume-metal/mokume/issues/1834
    /// [#2509]: https://github.com/mokume-metal/mokume/issues/2509
    @Test(
        "描き場所の組み立ての中で本体のフレームを始めても、形は中で描いたものを持ち、描き場所のフレームは出口で捨てる",
        arguments: HostBeforeLayerBuild.allCases, FrameStartInsideShape.allCases)
    func startingTheMainFrameInsideAGraphicsBuildDropsTheFrameAtTheExit(
        _ before: HostBeforeLayerBuild, _ call: FrameStartInsideShape
    ) throws {
        for then in AfterMainFrameStartInsideBuild.allCases {
            try runMainFrameStartInsideAGraphicsBuild(before, call, then)
        }
    }

    private func runMainFrameStartInsideAGraphicsBuild(
        _ before: HostBeforeLayerBuild, _ call: FrameStartInsideShape,
        _ then: AfterMainFrameStartInsideBuild
    ) throws {
        let label = "\(before)/\(call)/\(then)"
        let host = try makeCanvas(width: 16, height: 16)
        let layer = try host.createGraphics(16, 16)
        // 前のフレームで描き切った絵 (青)。捨てたフレームの中身 (赤の三角形) に置き換わらない
        layer.beginDraw()
        layer.background(Self.blue)
        layer.endDraw()
        switch before {
        case .hostOpen:
            host.beginDraw()
            layer.beginDraw()
        case .openedInAnEarlierHostFrame:
            try host.draw { layer.beginDraw() }
        }
        layer.background(Self.black)
        placeTriangle(layer)
        let framesBefore = layer.framesDrawn
        var openInsideTheBuild = false
        let shape = layer.createShape {
            placeCircle(layer)
            switch call {
            case .beginDraw: host.beginDraw()
            case .draw: try? host.draw {}
            }
            if then == .endDrawInsideBuild { layer.endDraw() }
            openInsideTheBuild = layer.isDrawing
        }
        #expect(!shape.isEmpty, "\(label): 本体のフレームの始まりが、組み立てた円ごと形を空にした")
        #expect(!layer.warnings.hasWarned(.shapeDrawnOutWhileBuilding), Comment(rawValue: label))
        #expect(!layer.warnings.hasWarned(.placementLeak), Comment(rawValue: label))
        if then != .endDrawInsideBuild {
            #expect(openInsideTheBuild, "\(label): 組み立てている間に、描き場所のフレームを捨てた")
        }
        #expect(!layer.isDrawing, "\(label): 出口の後も、越えたまま開いたフレームが残っている")
        #expect(layer.framesDrawn == framesBefore + 1, "\(label): 出口で捨てていない")
        #expect(layer.warnings.hasWarned(.unfinishedFrameDropped), Comment(rawValue: label))
        #expect(layer.get(11, 11) == Self.blue, "\(label): 捨てたフレームの三角形が描かれた")

        switch then {
        case .exitOnly: break
        case .lateEndDraw:
            layer.endDraw()
            #expect(layer.warnings.hasWarned(.endDrawAfterFrameDropped), Comment(rawValue: label))
            #expect(!layer.warnings.hasWarned(.notDrawing), Comment(rawValue: label))
            #expect(layer.get(11, 11) == Self.blue, "\(label): 遅れた endDraw() が前のフレームの中身を描いた")
        case .endDrawInsideBuild:
            #expect(
                layer.warnings.hasWarned(.endDrawAfterFrameDropped),
                "\(label): 捨てると決まったフレームの endDraw() を、閉じるものとして待たせた")
            #expect(!layer.warnings.hasWarned(.frameEndInsideShape), Comment(rawValue: label))
        case .readAfterExit:
            layer.loadPixels()
            #expect(layer.get(11, 11) == Self.blue, "\(label): 読み込みが捨てたフレームの中身を描き切った")
            layer.set(11, 11, Self.green)
            #expect(layer.get(11, 11) == Self.blue, "\(label): 捨てた後の書き込みが書かれた")
        }

        layer.beginDraw()
        layer.background(Self.black)
        layer.shape(shape, 8, 8)
        layer.endDraw()
        #expect(layer.get(8, 8) == Self.green, "\(label): 組み立てた円が形に入っていない")
    }

    /// [#2834] の完了条件 1。持ち主の面 (直に作った面) が `beginDraw()` で開いたフレームの中の組み立てで、
    /// 補助の関数が `beginDraw()`〜`endDraw()` の対を呼ぶ。`beginDraw()` は断られる (`frameStart`) ので、
    /// **対の `endDraw()` も何もしない** — 外のフレームを閉じず、出口まで待たせもしない。出口の後に置いた
    /// ものはフレームに描かれ、呼び手の最後の `endDraw()` がフレームを閉じて `notDrawing` を言わない。
    /// 直す前は、対の `endDraw()` が外のフレームを出口で閉じ、出口の後に置いたものはフレームの外として
    /// 捨てられ、最後の `endDraw()` は `notDrawing` を言っていた。
    ///
    /// `nested` は入れ子の内側の組み立てで呼ぶ。
    ///
    /// [#2834]: https://github.com/mokume-metal/mokume/issues/2834
    @Test(
        "組み立ての中で断られた beginDraw() と対の endDraw() は何もせず、外のフレームは呼び手の endDraw() が閉じる",
        arguments: [false, true])
    func anEndDrawPairedWithARefusedBeginDrawDoesNothing(nested: Bool) throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        canvas.beginDraw()
        canvas.background(Self.black)
        placeTriangle(canvas)
        let framesBefore = canvas.framesDrawn
        func helper() {
            canvas.beginDraw()
            canvas.endDraw()
        }
        var openAfterTheHelper = false
        let build = {
            canvas.createShape {
                placeCircle(canvas)
                helper()
                openAfterTheHelper = canvas.isDrawing
            }
        }
        let shape = nested ? canvas.createShape { canvas.shape(build()) } : build()
        #expect(!shape.isEmpty)
        #expect(openAfterTheHelper, "対の endDraw() が外のフレームを閉じた")
        #expect(canvas.isDrawing, "対の endDraw() が外のフレームを出口で閉じた")
        #expect(canvas.framesDrawn == framesBefore)
        #expect(
            !canvas.warnings.hasWarned(.frameEndInsideShape), "断られた beginDraw() と対の endDraw() を出口まで待たせた")
        #expect(
            canvas.warnings.message(for: .frameStartInsideShape) == insideShapeNotices[.frameStart])
        canvas.fill(Self.blue)
        canvas.rect(4, 4, 2, 2)
        canvas.endDraw()
        #expect(!canvas.isDrawing, "呼び手の endDraw() が閉じていない")
        #expect(canvas.framesDrawn == framesBefore + 1)
        #expect(!canvas.warnings.hasWarned(.notDrawing), "呼び手の endDraw() を beginDraw() より前と言った")
        #expect(canvas.get(11, 11) == Self.red, "組み立ての前に置いた三角形が出ていない")
        #expect(canvas.get(5, 5) == Self.blue, "出口の後に置いた四角がフレームに描かれていない")
        #expect(canvas.get(3, 3) == Self.black, "組み立てた円がフレームに出た")
    }

    /// [#2834] の完了条件 1 の兄弟。**組み立ての前に、同じ本体のフレームの中で `beginDraw()` を開いた描き場所**
    /// (持ち主の面ではない)。組み立ての中の補助の `beginDraw()` は `alreadyDrawing` で何もしない (断りではない)
    /// が、始めていないのは同じなので、対の `endDraw()` も何もしない。直す前は、対の `endDraw()` が外のフレームを
    /// 出口まで待たせて閉じ、出口の後に置いたものが捨てられ、呼び手の最後の `endDraw()` が `notDrawing` を言っていた。
    ///
    /// [#2834]: https://github.com/mokume-metal/mokume/issues/2834
    @Test("同じ本体のフレームで開いた描き場所の組み立ての中の beginDraw() 〜 endDraw() の対は、外のフレームを閉じない")
    func anEndDrawPairedWithAnIdleBeginDrawOnAnOpenGraphicsDoesNothing() throws {
        let host = try makeCanvas(width: 16, height: 16)
        let layer = try host.createGraphics(16, 16)
        host.beginDraw()
        layer.beginDraw()
        layer.background(Self.black)
        placeTriangle(layer)
        let framesBefore = layer.framesDrawn
        var openAfterTheHelper = false
        let shape = layer.createShape {
            placeCircle(layer)
            layer.beginDraw()
            layer.endDraw()
            openAfterTheHelper = layer.isDrawing
        }
        #expect(!shape.isEmpty)
        #expect(openAfterTheHelper, "対の endDraw() が外のフレームを閉じた")
        #expect(layer.isDrawing, "対の endDraw() が外のフレームを出口で閉じた")
        #expect(layer.framesDrawn == framesBefore)
        #expect(!layer.warnings.hasWarned(.frameEndInsideShape), "何もしなかった beginDraw() と対の endDraw() を出口まで待たせた")
        layer.fill(Self.blue)
        layer.rect(4, 4, 2, 2)
        layer.endDraw()
        #expect(!layer.isDrawing, "呼び手の endDraw() が閉じていない")
        #expect(layer.framesDrawn == framesBefore + 1)
        #expect(!layer.warnings.hasWarned(.notDrawing), "呼び手の endDraw() を beginDraw() より前と言った")
        #expect(layer.get(11, 11) == Self.red, "組み立ての前に置いた三角形が出ていない")
        #expect(layer.get(5, 5) == Self.blue, "出口の後に置いた四角がフレームに描かれていない")
        #expect(layer.get(3, 3) == Self.black, "組み立てた円がフレームに出た")
    }

    /// [#2834] の兄弟。本体のフレームが捨てた描き場所の印 (`droppedAtTheMainFrame`) は、組み立ての外では
    /// 次の `beginDraw()` が下ろす。組み立ての中で断られた `beginDraw()` も下ろし、対の `endDraw()` の後の
    /// 呼び手の `endDraw()` は、組み立ての外と同じく `notDrawing` を言う (「既に捨てた」を言わない)。
    ///
    /// [#2834]: https://github.com/mokume-metal/mokume/issues/2834
    @Test(
        "断られた beginDraw() も、捨てたことを名乗る印を下ろす (組み立ての外の beginDraw() と揃える)",
        arguments: [false, true])
    func anIdleBeginDrawClearsTheDroppedMarkLikeAnOrdinaryOne(inBuild: Bool) throws {
        let host = try makeCanvas(width: 16, height: 16)
        let layer = try host.createGraphics(16, 16)
        try host.draw { layer.beginDraw() }
        try host.draw {}  // 本体のフレームが、閉じ忘れた描き場所のフレームを捨てる
        #expect(!layer.isDrawing)
        let pair = {
            layer.beginDraw()
            layer.endDraw()
        }
        if inBuild {
            _ = layer.createShape {
                placeCircle(layer)
                pair()
            }
        } else {
            pair()
        }
        layer.endDraw()  // 呼び手の、対の無い endDraw()
        #expect(layer.warnings.hasWarned(.notDrawing), "対の無い endDraw() が beginDraw() より前と言われていない")
        #expect(
            !layer.warnings.hasWarned(.endDrawAfterFrameDropped),
            "対の beginDraw() を挟んだ後の endDraw() に、既に捨てたと言った")
    }

    /// [#2834] の完了条件 2。フレームの外の描き場所の組み立ての中で、`beginDraw()` を書き忘れて `endDraw()` を
    /// 呼ぶ。対の `beginDraw()` が無いので、本来の `notDrawing` を言い、`frameStart` (「`beginDraw()` で
    /// フレームを始めようとした」) は言わない。その後に本当に断った `beginDraw()` は `frameStart` を言う
    /// (鍵を先に使い切らない)。
    ///
    /// [#2834]: https://github.com/mokume-metal/mokume/issues/2834
    @Test("組み立ての中で beginDraw() の無い endDraw() は notDrawing を言い、frameStart の鍵は使わない")
    func anEndDrawWithoutABeginDrawInsideABuildSaysNotDrawing() throws {
        let host = try makeCanvas(width: 16, height: 16)
        let layer = try host.createGraphics(16, 16)
        let first = layer.createShape {
            placeCircle(layer)
            layer.endDraw()
        }
        #expect(!first.isEmpty)
        #expect(layer.warnings.hasWarned(.notDrawing), "beginDraw() の書き忘れを言っていない")
        #expect(!layer.warnings.hasWarned(.frameStartInsideShape), "始めようとしていないのに frameStart を言った")
        #expect(!layer.warnings.hasWarned(.frameEndInsideShape))

        _ = layer.createShape {
            placeCircle(layer)
            layer.beginDraw()
        }
        #expect(
            layer.warnings.message(for: .frameStartInsideShape) == insideShapeNotices[.frameStart],
            "本当に断った beginDraw() が frameStart を言わない")
    }

    /// [#2834] の完了条件 2・3 の境目。断られた `beginDraw()` の数は組み立ての出口で下ろす — 対の
    /// `endDraw()` を書き忘れても、次の組み立ての `endDraw()` (組み立ての前に開いたフレームを閉じる
    /// #1855 の案 G) が、前の組み立ての断った数と対にならない。
    ///
    /// [#2834]: https://github.com/mokume-metal/mokume/issues/2834
    @Test("断られた beginDraw() の数は組み立ての出口で下ろし、次の組み立ての endDraw() は出口まで待たせる")
    func refusedBeginDrawsDoNotCarryToTheNextBuild() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        canvas.beginDraw()
        canvas.background(Self.black)
        _ = canvas.createShape {
            placeCircle(canvas)
            canvas.beginDraw()  // 断られる。対の endDraw() は書き忘れた
        }
        let shape = canvas.createShape {
            placeCircle(canvas)
            canvas.endDraw()  // 組み立ての前に開いたフレームを閉じる (#1855)
        }
        #expect(!shape.isEmpty)
        #expect(
            canvas.warnings.message(for: .frameEndInsideShape) == insideShapeNotices[.frameEnd],
            "次の組み立ての endDraw() を、前の組み立ての断った beginDraw() と対にした")
        #expect(!canvas.isDrawing, "待たせたフレームが出口で閉じていない")
    }

    /// [#2509] の完了条件 1。本文の再現をスケッチの `setup()` でそのまま踏み、形が円を持ち、
    /// `shapeDrawnOutWhileBuilding` が出ないこと。描き場所のフレームは出口で捨てる。
    ///
    /// [#2509]: https://github.com/mokume-metal/mokume/issues/2509
    @Test("setup() で描き場所の組み立ての中に canvas.beginDraw() と書いても、形は円を持ち、空の形の注意は出ない")
    func theIssueReproductionKeepsTheCircle() throws {
        let sketch = MainFrameStartInsideLayerBuild()
        let runtime = try makeRuntime(sketch)
        try runtime.advance()
        let layer = try #require(sketch.layer, "描き場所を作れなかった")
        #expect(!sketch.shape.isEmpty, "形が空になった")
        #expect(!sketch.layerOpenAfterTheBuild, "出口の後も、越えたまま開いたフレームが残っている")
        #expect(!layer.warnings.hasWarned(.shapeDrawnOutWhileBuilding))
        #expect(!layer.warnings.hasWarned(.placementLeak))
        #expect(layer.warnings.hasWarned(.unfinishedFrameDropped))
        #expect(layer.warnings.hasWarned(.endDrawAfterFrameDropped))

        layer.beginDraw()
        layer.background(Self.black)
        layer.shape(sketch.shape, 8, 8)
        layer.endDraw()
        #expect(layer.get(8, 8) == Self.green, "組み立てた円が形に入っていない")
    }

    /// [#2509] の完了条件 2 の 2 つ目の呼び手。持ち越しの区間に入るとき (`carriesOver` の `didSet`) も、
    /// 組み立て中の描き場所のフレームはその場で捨てず、出口で捨てる。`building` が偽なら対照で、組み立てて
    /// いない描き場所の閉じ忘れは今までどおり区間に入るときに捨てる (#1834)。
    ///
    /// [#2509]: https://github.com/mokume-metal/mokume/issues/2509
    @Test(
        "持ち越しの区間に入るとき、組み立て中の描き場所のフレームは出口で捨て、組み立てていないものはその場で捨てる",
        arguments: [true, false])
    func enteringACarryOverSpanDropsTheFrameOfAGraphicsBeingBuiltAtTheExit(building: Bool) throws {
        let host = try makeCanvas(width: 16, height: 16)
        let layer = try host.createGraphics(16, 16)
        try host.draw { layer.beginDraw() }
        layer.background(Self.black)
        let framesBefore = layer.framesDrawn
        let enter = {
            host.carriesOver = true
            host.carriesOver = false
        }
        if building {
            var openInsideTheBuild = false
            let shape = layer.createShape {
                placeCircle(layer)
                enter()
                openInsideTheBuild = layer.isDrawing
            }
            #expect(!shape.isEmpty, "区間に入るときが、組み立てた円ごと形を空にした")
            #expect(openInsideTheBuild, "組み立てている間に、描き場所のフレームを捨てた")
            #expect(!layer.warnings.hasWarned(.shapeDrawnOutWhileBuilding))
            #expect(!layer.isDrawing, "出口の後も、越えたまま開いたフレームが残っている")
            #expect(layer.framesDrawn == framesBefore + 1)
            #expect(layer.warnings.hasWarned(.unfinishedFrameDropped))
        } else {
            enter()
            #expect(!layer.isDrawing, "組み立てていない描き場所の閉じ忘れを、区間に入るときに捨てていない")
            #expect(layer.framesDrawn == framesBefore + 1)
            #expect(layer.warnings.hasWarned(.unfinishedFrameDropped))
        }
    }

    /// 置いた描き場所の画素は、組み立ての中でも読める ([#2203])。**断るのは、自分の面が組み立ての途中の
    /// ときだけ。** 読み込みの描き切りは、置いた側 (組み立ての途中の本体) に置いた時点の絵を写させる
    /// が、組み立ての入口より前の列を写しへ差し替えるだけで本体を描き切らせない (#1855 の案 E)。#1588 では、
    /// この読み込みが組み立ての区間ごと本体を描き切らせていたので断っていた。
    ///
    /// [#2203]: https://github.com/mokume-metal/mokume/issues/2203
    @Test(
        "置いた描き場所の画素を組み立ての中で読み書きすると、描き場所の色が読め、本体の組み立ては描き切られない",
        arguments: PixelCallInsideShape.allCases)
    func readingAPlacedTargetInsideABuildKeepsTheShape(_ call: PixelCallInsideShape) throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let layer = try canvas.createGraphics(16, 16)
        var shape = Shape.empty
        var read: LinearRGBA?
        try canvas.draw {
            layer.beginDraw()
            layer.background(Self.green)
            layer.endDraw()
            canvas.background(Self.black)
            placeTriangle(canvas)
            canvas.image(layer, 200, 200)
            shape = canvas.createShape {
                placeCircle(canvas)
                // 書く口は、描き場所のフレームの中でだけ書ける (置いてよい区間・#1672)。組み立ての中で
                // 描き場所を描き換えるのは #1855 の案 E で許したことで、その中で書く
                if call.writes { layer.beginDraw() }
                read = call.call(on: layer)
                if call.writes { layer.endDraw() }
            }
        }
        if call == .get { #expect(read == Self.green, "置いた描き場所の色が読めない: \(String(describing: read))") }
        if call.writes {
            #expect(layer.get(5, 5) == .linear(red: 1, green: 1, blue: 1), "置いた描き場所へ書いた画素が載っていない")
        }
        #expect(!shape.isEmpty)
        #expect(canvas.get(11, 11) == Self.red)
        #expect(canvas.get(3, 3) == Self.black, "組み立てた円がフレームに出た")
        #expect(!layer.warnings.hasWarned(.pixelsInsideShape), "置いた描き場所の画素の口を断った")
        #expect(!layer.warnings.hasWarned(.pixelWriteOutsideFrame), "書く口が区間の外と言った (検査の前提)")
        #expect(!canvas.warnings.hasWarned(.shapeDrawnOutWhileBuilding))
        // 組み立てた円は形に入っている
        try canvas.draw {
            canvas.background(Self.black)
            canvas.shape(shape, 8, 8)
        }
        #expect(canvas.get(8, 8) == Self.green, "組み立てた円が形に残っていない")
    }

    /// 写しを持てないとき (上限・失敗) も同じ ([#2203]・[#2904] の上限と失敗の 2 場面と同じ形)。置いた側は
    /// 組み立ての前の列だけを描き切り、組み立てている区間は残る — 読んだ値は描き場所の色で、形は組み立てた
    /// 中身を持ち、組み立てた図形はフレームに出ず、安全網 (`shapeDrawnOutWhileBuilding`) は出ない。
    ///
    /// [#2203]: https://github.com/mokume-metal/mokume/issues/2203
    /// [#2904]: https://github.com/mokume-metal/mokume/pull/2904
    @Test(
        "置いた側が写しを持てなくても、置いた描き場所を組み立ての中で読めて、形は組み立てた中身を残す",
        arguments: NoPictureCopy.allCases, PixelCallInsideShape.allCases)
    func readingAPlacedTargetWithoutACopyInsideABuildKeepsTheShape(
        cause: NoPictureCopy, call: PixelCallInsideShape
    ) throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let layer = try canvas.createGraphics(16, 16)
        var shape = Shape.empty
        var read: LinearRGBA?
        var passes = -1
        try canvas.draw {
            canvas.background(Self.black)
            switch cause {
            case .limitReached:
                // 「置く → 描き換える」を上限の回数だけ繰り返し、写しを使い切る
                for _ in 0..<Canvas.placedPictureCopyLimit {
                    canvas.image(layer, 200, 200)
                    layer.beginDraw()
                    layer.background(Self.blue)
                    layer.endDraw()
                }
            case .copyFails:
                layer.beginDraw()
                layer.background(Self.blue)
                layer.endDraw()
            }
            // 読み込みの描き切りが要る (描き場所を描いた後)。最後の描き換えの後で置く
            layer.beginDraw()
            layer.background(Self.green)
            layer.endDraw()
            canvas.image(layer, 200, 200)
            if cause == .copyFails { canvas.failPlacedPictureCopyForTesting = .encoderUnavailable }
            shape = canvas.createShape {
                placeCircle(canvas)
                if call.writes { layer.beginDraw() }
                read = call.call(on: layer)
                if call.writes { layer.endDraw() }
            }
            canvas.failPlacedPictureCopyForTesting = nil
            passes = canvas.passesThisFrame
        }
        switch cause {
        case .limitReached:
            #expect(canvas.placedPictureCopyLimitReached >= 1, "組み立ての中で写しを試していない")
        case .copyFails:
            #expect(canvas.placedPicturesCopied == 0, "写しの失敗が差し込まれていない")
        }
        #expect(passes >= 1, "置いた側を描き切っていない (検査の前提)")
        if call == .get { #expect(read == Self.green, "置いた描き場所の色が読めない: \(String(describing: read))") }
        #expect(!shape.isEmpty, "組み立てた中身が形に残っていない")
        #expect(!canvas.warnings.hasWarned(.shapeDrawnOutWhileBuilding), "安全網に届いた")
        #expect(!layer.warnings.hasWarned(.pixelsInsideShape), "置いた描き場所の画素の口を断った")
        #expect(!layer.warnings.hasWarned(.pixelWriteOutsideFrame), "書く口が区間の外と言った (検査の前提)")
        #expect(canvas.get(3, 3) == Self.black, "組み立てた円がフレームに出た")

        try canvas.draw {
            canvas.background(Self.black)
            canvas.shape(shape, 8, 8)
        }
        #expect(canvas.get(8, 8) == Self.green, "描き切りより前に組み立てた円が形に入っていない")
    }

    /// 面どうしが置き合っていて、置いた描き場所を読む ([#2203])。描き換えの側の
    /// `aReenteredDrawOutDoesNotRebaseTwice` ([#2850]) と同じ形で、**読む口でも**、逃げ道 (置いた側を描き切る)
    /// が入れ子になっても印を二重に引かず、形は組み立てた中身を持つ。P は R と Q を置き、Q は P を置く。
    /// R を P の組み立ての中で読むと、R の読み込みが P に写させ (上限・失敗で P を描き切り)、P の描き切りが
    /// Q に写させる。
    ///
    /// [#2203]: https://github.com/mokume-metal/mokume/issues/2203
    /// [#2850]: https://github.com/mokume-metal/mokume/issues/2850
    @Test("置き合う面の組み立ての中で置いた描き場所を読んでも、印を二重に引かず、形は組み立てた中身を持つ")
    func aReenteredDrawOutOnReadDoesNotRebaseTwice() throws {
        func build(reading: Bool) throws -> (shape: Shape, canvas: Canvas, read: LinearRGBA?) {
            let main = try makeCanvas(width: 24, height: 24)
            let p = try main.createGraphics(24, 24)
            let q = try main.createGraphics(24, 24)
            let r = try main.createGraphics(8, 8)
            var shape = Shape.empty
            var read: LinearRGBA?
            try main.draw {
                // R に描いておく。読み込みが要る
                r.beginDraw()
                r.background(Self.blue)
                r.endDraw()
                p.beginDraw()
                q.beginDraw()
                p.background(Self.black)
                p.image(r, 16, 0)
                p.image(q, 0, 16)
                q.image(p, 0, 0)
                if reading {
                    p.failPlacedPictureCopyForTesting = .encoderUnavailable
                    q.failPlacedPictureCopyForTesting = .encoderUnavailable
                }
                shape = p.createShape {
                    self.buildMixed(p, picture: r) {
                        guard reading else { return }
                        read = r.get(5, 5)
                    }
                }
                p.failPlacedPictureCopyForTesting = nil
                q.failPlacedPictureCopyForTesting = nil
                #expect(!p.warnings.hasWarned(.shapeDrawnOutWhileBuilding), "安全網に届いた")
                p.endDraw()
                q.endDraw()
            }
            return (shape, p, read)
        }
        let plain = try build(reading: false)
        let reading = try build(reading: true)
        #expect(reading.read == Self.blue, "置いた描き場所の色が読めない: \(String(describing: reading.read))")
        #expect(!reading.shape.isEmpty)
        #expect(signature(of: reading.shape) == signature(of: plain.shape), "読んで逃げ道を通った形が、通らない形と違う")
        #expect(!reading.canvas.warnings.hasWarned(.pixelsInsideShape))
    }

    /// 対照: 読み込み済みの描き場所は、組み立ての中でも読める。描き切らないので誰の組み立ても
    /// 壊さない。
    @Test("読み込み済みの描き場所は、組み立ての中でも読める")
    func readingALoadedTargetInsideABuildIsAllowed() throws {
        let canvas = try makeCanvas(width: 16, height: 16)
        let layer = try canvas.createGraphics(16, 16)
        var shape = Shape.empty
        var read: LinearRGBA?
        try canvas.draw {
            layer.beginDraw()
            layer.background(Self.green)
            layer.endDraw()
            canvas.image(layer, 200, 200)
            _ = layer.get(0, 0)
            shape = canvas.createShape {
                placeCircle(canvas)
                read = layer.get(5, 5)
            }
        }
        #expect(read == Self.green)
        #expect(!shape.isEmpty)
        #expect(!layer.warnings.hasWarned(.pixelsInsideShape))
    }
}

/// 最適化していない実行ファイルか。
///
/// `assert` は最適化すると消えるので、その中で立てた旗が残っているかで分かる。
nonisolated let isDebugBuild: Bool = {
    var debug = false
    assert(
        {
            debug = true
            return true
        }())
    return debug
}()
