// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd

@testable import MokumeCore

/// `shape(_:at:)` で区間が 2 つ以上の形をまとめて置いた絵が、同じ置き場所へ 1 つずつ置いた絵と、作業空間の画素の
/// 成分のビットまで一致することを、置き場所を重なりの層に分ける仕組み (``Canvas/placementLayers(of:at:)``) が
/// 崩しやすい場面で見る (#2533)。
///
/// 層は画面で覆う外接の見積もりで決まり、見積もりが小さいと同じ層に重なる置き場所が入って壊れるので、
/// 縁のにじみ・線の太さ・1 px の境ちょうどで隣り合う置き場所・置くときに組み直す幾何 (刻み直す円板・画面で
/// 太さの決まる立体の線) を含める。
@Suite(
    "まとめて置いた絵と 1 つずつ置いた絵の一致 (#2533)",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct ShapeAtPlacementOrderTests {
    private let size = 200

    /// 黒地に `body` を描いて、作業空間の画素と描く回数を返す。
    private func picture(_ body: (Canvas) -> Void) throws -> (pixels: PixelBuffer, calls: Int) {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: size, height: size)
        try canvas.draw {
            canvas.background(.linear(red: 0, green: 0, blue: 0))
            body(canvas)
        }
        return (try canvas.target.readPixels(), canvas.drawCallsInLastFrame)
    }

    /// 成分のビットが 1 つでも違う画素の数。
    private func differingPixels(_ a: PixelBuffer, _ b: PixelBuffer) -> Int {
        guard a.width == b.width, a.height == b.height else { return max(a.width * a.height, 1) }
        var count = 0
        var index = 0
        while index < a.components.count {
            for offset in 0..<4
            where a.components[index + offset].bitPattern != b.components[index + offset].bitPattern {
                count += 1
                break
            }
            index += 4
        }
        return count
    }

    /// 黒でない画素の数 (絵が空でないことの前提)。
    private func paintedPixels(_ a: PixelBuffer) -> Int {
        var count = 0
        var index = 0
        while index < a.components.count {
            if a.components[index] != 0 || a.components[index + 1] != 0 || a.components[index + 2] != 0 {
                count += 1
            }
            index += 4
        }
        return count
    }

    /// まとめて置いた絵と 1 つずつ置いた絵の、違う画素の数・描いた画素の数・それぞれの描く回数。
    private func compare(
        _ make: @escaping (Canvas) -> Shape, at placements: [Placement], setup: @escaping (Canvas) -> Void = { _ in }
    ) throws -> (gap: Int, painted: Int, together: Int, oneByOne: Int) {
        let together = try picture { canvas in
            setup(canvas)
            canvas.shape(make(canvas), at: placements)
        }
        let apart = try picture { canvas in
            setup(canvas)
            let shape = make(canvas)
            for placement in placements { canvas.shape(shape, at: [placement]) }
        }
        return (differingPixels(together.pixels, apart.pixels), paintedPixels(together.pixels), together.calls, apart.calls)
    }

    /// 種を固定した散らし方 (重なりを含む)。
    private func scattered(
        _ count: Int, seed: UInt64 = 0x2533, spread: Float = 160, rotate: Bool = false, depth: Bool = false,
        fill: ((Int) -> LinearRGBA?)? = nil
    ) -> [Placement] {
        var state = seed
        func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 24)
        }
        return (0..<count).map { index in
            let x = next() * spread
            let y = next() * spread
            let z = depth ? (next() - 0.5) * 80 : 0
            let rotation =
                depth
                ? Vector3(next() * 2 * .pi, next() * 2 * .pi, next() * 2 * .pi)
                : Vector3(0, 0, rotate ? next() * 2 * .pi : 0)
            let scale: Float = rotate ? 0.5 + next() : 1
            return Placement(x: x, y: y, z: z, scale: scale, rotation: rotation, fill: fill?(index))
        }
    }

    /// 赤い矩形 (距離関数の区間) の上に青い三角形 (平面の区間)。
    private func squareAndTriangle(_ canvas: Canvas) -> Shape {
        canvas.createShape {
            canvas.noStroke()
            canvas.fill(255, 0, 0)
            canvas.rect(0, 0, 40, 40)
            canvas.fill(0, 0, 255)
            canvas.triangle(0, 0, 40, 0, 0, 40)
        }
    }

    /// `batches` なら、層に分けたことで描く回数が 1 つずつ置いたときより減っていることも見る (どの置き場所も
    /// 全部と重なるとみなして置き場所ごとに倒れても、絵の一致だけは通ってしまうので)。
    private func expectIdentical(
        _ result: (gap: Int, painted: Int, together: Int, oneByOne: Int), _ label: String, batches: Bool = false
    ) {
        #expect(result.painted > 0, "前提: \(label) の絵が空")
        #expect(result.gap == 0, "\(label): まとめて置いた絵が 1 つずつと \(result.gap) 画素違う")
        if batches {
            #expect(
                result.together < result.oneByOne,
                "\(label): 層に分けていない (描く回数 \(result.together) / 1 つずつ \(result.oneByOne))")
        }
    }

    @Test("重なる置き場所")
    func overlapping() throws {
        expectIdentical(try compare(squareAndTriangle, at: scattered(120)), "重なる", batches: true)
    }

    @Test("回して拡大した置き場所")
    func rotatedAndScaled() throws {
        expectIdentical(try compare(squareAndTriangle, at: scattered(120, rotate: true)), "回した", batches: true)
    }

    @Test("3D の置き場所 (視点を通る平面と立体の混ざった形)")
    func throughTheView() throws {
        expectIdentical(try compare(squareAndTriangle, at: scattered(60, depth: true)), "3D 平面")
        expectIdentical(
            try compare(
                { canvas in
                    canvas.createShape {
                        canvas.noStroke()
                        canvas.fill(0, 255, 0)
                        canvas.box(20)
                        canvas.fill(255, 0, 0)
                        canvas.rect(0, 0, 40, 40)
                        canvas.fill(0, 0, 255)
                        canvas.triangle(0, 0, 40, 0, 0, 40)
                    }
                }, at: scattered(60, depth: true)),
            "3D 立体と平面", batches: true)
        expectIdentical(
            try compare(
                { canvas in
                    canvas.createShape {
                        canvas.noStroke()
                        canvas.fill(LinearRGBA(premultipliedRed: 0, green: 0.5, blue: 0, alpha: 0.5))
                        canvas.box(20)
                        canvas.blendMode(.add)
                        canvas.fill(0, 0, 255)
                        canvas.sphere(12)
                    }
                }, at: scattered(60, depth: true)),
            "3D 立体だけ", batches: true)
    }

    @Test("半透明の置き場所の色")
    func translucent() throws {
        let tints = [
            LinearRGBA(premultipliedRed: 0.5, green: 0.25, blue: 0, alpha: 0.5),
            LinearRGBA(premultipliedRed: 0, green: 0.25, blue: 0.5, alpha: 0.5),
        ]
        expectIdentical(
            try compare(squareAndTriangle, at: scattered(120, fill: { tints[$0 % 2] })), "半透明")
    }

    @Test("区間の途中で blendMode(.add) に変えた形")
    func additive() throws {
        expectIdentical(
            try compare(
                { canvas in
                    canvas.createShape {
                        canvas.noStroke()
                        canvas.fill(255, 0, 0)
                        canvas.rect(0, 0, 40, 40)
                        canvas.blendMode(.add)
                        canvas.fill(0, 0, 255)
                        canvas.triangle(0, 0, 40, 0, 0, 40)
                    }
                }, at: scattered(120)),
            ".add")
    }

    @Test("線のある形 (矩形と三角形の輪郭)")
    func stroked() throws {
        expectIdentical(
            try compare(
                { canvas in
                    canvas.createShape {
                        canvas.stroke(255, 255, 0)
                        canvas.strokeWeight(3)
                        canvas.fill(255, 0, 0)
                        canvas.rect(0, 0, 40, 40)
                        canvas.stroke(0, 255, 0)
                        canvas.fill(0, 0, 255)
                        canvas.triangle(0, 0, 40, 0, 0, 40)
                    }
                }, at: scattered(120)),
            "線あり")
    }

    @Test("縁のにじみだけが触れる置き場所 (幾何は離れている)")
    func antialiasedFringesTouch() throws {
        // 直径 20 の円を 20.4 ずつ・小数の位置にずらして並べる。幾何は 0.4 離れるが、縁を滑らかにする幅は重なり、
        // 三角形 (円の外接の左上半分) の縁は隣の円の縁のにじみに掛かる
        let placements = (0..<8).flatMap { row in
            (0..<9).map { column in
                Placement(x: 10.3 + Float(column) * 20.4, y: 10.7 + Float(row) * 20.4)
            }
        }
        expectIdentical(
            try compare(
                { canvas in
                    canvas.createShape {
                        canvas.noStroke()
                        canvas.fill(LinearRGBA(premultipliedRed: 0.6, green: 0, blue: 0, alpha: 0.6))
                        canvas.circle(0, 0, 20)
                        canvas.fill(LinearRGBA(premultipliedRed: 0, green: 0, blue: 0.6, alpha: 0.6))
                        canvas.triangle(-10, -10, 10, -10, -10, 10)
                    }
                }, at: placements),
            "縁のにじみ", batches: true)
    }

    @Test("1 px の境ちょうどで隣り合う置き場所 (線は境をまたぐ)")
    func touchingAtAPixelBoundary() throws {
        // 40 ずつ並べると矩形の幾何は整数の境で接し、太さ 1 の輪郭は半画素寄せて隣の矩形の縁の画素に掛かる
        let placements = (0..<4).flatMap { row in
            (0..<4).map { column in Placement(x: 20 + Float(column) * 40, y: 20 + Float(row) * 40) }
        }
        expectIdentical(
            try compare(
                { canvas in
                    canvas.createShape {
                        canvas.stroke(LinearRGBA(premultipliedRed: 0, green: 0.5, blue: 0, alpha: 0.5))
                        canvas.strokeWeight(1)
                        canvas.fill(LinearRGBA(premultipliedRed: 0.5, green: 0, blue: 0, alpha: 0.5))
                        canvas.rect(0, 0, 40, 40)
                        canvas.noStroke()
                        canvas.fill(0, 0, 255)
                        canvas.triangle(0, 0, 40, 0, 0, 40)
                    }
                }, at: placements),
            "1 px の境 (線あり)")
        expectIdentical(
            try compare(
                { canvas in
                    canvas.createShape {
                        canvas.noStroke()
                        canvas.fill(LinearRGBA(premultipliedRed: 0.5, green: 0, blue: 0, alpha: 0.5))
                        canvas.rect(0, 0, 40, 40)
                        canvas.fill(LinearRGBA(premultipliedRed: 0, green: 0, blue: 0.5, alpha: 0.5))
                        canvas.triangle(0, 0, 40, 0, 40, 40)
                    }
                }, at: placements),
            "1 px の境 (線なし)")
    }

    @Test("拡大して置くと刻み直す丸い端が、記録した頂点の外接より外へ出る")
    func rescaledDiscsReachPastTheRecordedVertices() throws {
        // 太さ 2 の線の丸い端 (半径 1) は、記録のときは 5 分割の多角形で周に内接し、左の頂点は -cos 36° ≒ -0.81 に
        // とどまる。100 倍で置くと円板を刻み直し (#1645)、左の端は -1 まで、記録した頂点より約 19 画素左へ出る。
        // 右の置き場所の端の円板が、左の置き場所の矩形 (後の区間) に掛かる
        let shape = { (canvas: Canvas) in
            canvas.createShape {
                canvas.noFill()
                canvas.stroke(255, 0, 0)
                canvas.strokeWeight(2)
                canvas.strokeCap(.round)
                canvas.beginShape()
                canvas.vertex(0, 0)
                canvas.vertex(0.1, 0)
                canvas.endShape()
                canvas.noStroke()
                canvas.fill(0, 0, 255)
                canvas.rect(1.2, -0.5, 0.8, 1)
            }
        }
        let placements = [Placement(x: -90, y: 100, scale: 100), Placement(x: 206, y: 100, scale: 100)]
        expectIdentical(try compare(shape, at: placements), "刻み直した丸い端")
    }

    @Test("拡大して置くと刻み直す円の塗り (断片を付けた円) が、記録した頂点の外接より外へ出る")
    func rescaledRingFillsReachPastTheRecordedVertices() throws {
        // 断片を付けた円は平面の周で塗り、拡大して置くと周を刻み直す (#1645)。半径 1 の円は記録のときは 5 分割で、
        // 左の頂点は -cos 36° ≒ -0.81 にとどまる。100 倍で置くと左の端は -1 まで出て、右の置き場所の円が左の
        // 置き場所の矩形 (後の区間) に掛かる
        let shape = { (canvas: Canvas) -> Shape in
            let paint = try? canvas.makeShader("float4 paint(Fragment in, Values values) { return in.color; }")
            return canvas.createShape {
                canvas.noStroke()
                if let paint { canvas.shader(paint) }
                canvas.fill(255, 0, 0)
                canvas.circle(0, 0, 2)
                canvas.resetShader()
                canvas.fill(0, 0, 255)
                canvas.rect(1.2, -0.5, 0.8, 1)
            }
        }
        let placements = [Placement(x: -90, y: 100, scale: 100), Placement(x: 206, y: 100, scale: 100)]
        expectIdentical(try compare(shape, at: placements), "刻み直した円の塗り")
    }

    @Test("刻み直す楕円の中心が形の原点から離れていても、刻み直した周を外接が覆う")
    func rescaledRingsAwayFromTheOrigin() throws {
        // 断片を付けた半径 1 の円を (-3, 0) に記録する。5 分割の左の頂点は -3.81 にとどまり、40 倍で置いて刻み直すと
        // 左の端は -4 まで、約 7.6 画素外へ出る。周の箱を原点に置くと、左の頂点のはみ出しを覆わない。右の置き場所の
        // 円の左端が左の置き場所の円 (後の区間) に掛かるかは升目の境目で決まるので、隔たりを少しずつ変えて見る
        let shape = { (canvas: Canvas) -> Shape in
            let paint = try? canvas.makeShader("float4 paint(Fragment in, Values values) { return in.color; }")
            return canvas.createShape {
                canvas.noStroke()
                if let paint { canvas.shader(paint) }
                canvas.fill(255, 0, 0)
                canvas.circle(-3, 0, 2)
                canvas.resetShader()
                canvas.fill(0, 0, 255)
                canvas.circle(0, 0, 2)
            }
        }
        for step in 0...20 {
            let apart = 198 + Float(step) * 0.1
            let placements = [Placement(x: 20, y: 100, scale: 40), Placement(x: 20 + apart, y: 100, scale: 40)]
            expectIdentical(try compare(shape, at: placements), "原点から離れた刻み直す円 (隔たり \(apart))")
        }
    }

    @Test("視点が画面を拡大すると、縁のにじみも画面で拡大されて隣の置き場所に掛かる")
    func fringesMagnifiedByTheView() throws {
        // 視野角 3° の視点は、奥行き 0 の面の 1 単位を約 22 画素に写す。縁を滑らかにする幅は寝かせた面の単位で
        // 決まるので、画面では約 22 倍に広がる。2 つ目の区間を足し合わせる円を、縁のにじみが触れる隔たりに並べる
        let shape = { (canvas: Canvas) -> Shape in
            canvas.createShape {
                canvas.noStroke()
                canvas.fill(LinearRGBA(premultipliedRed: 0.6, green: 0, blue: 0, alpha: 0.6))
                canvas.circle(0, 0, 8)
                canvas.blendMode(.add)
                canvas.fill(LinearRGBA(premultipliedRed: 0, green: 0, blue: 0.6, alpha: 0.6))
                canvas.circle(0, 0, 8)
            }
        }
        let narrow = { (canvas: Canvas) in canvas.perspective(3 * Float.pi / 180, 1, 1, 1000) }
        for step in 0...30 {
            let apart = 8 + Float(step) * 0.04
            let placements = [Placement(x: 100 - apart / 2, y: 100), Placement(x: 100 + apart / 2, y: 100)]
            expectIdentical(
                try compare(shape, at: placements, setup: narrow), "視点で拡大した縁のにじみ (隔たり \(apart))")
        }
    }

    @Test("細い長い線を、使い回す控えを最初に組む置き場所が層に分けても変わらない")
    func thinStrokeCacheIsBuiltInPlacementOrder() throws {
        // 十分長い細い開いた線は、同じ 2x2 の置き場所どうしで、最初に組んだ置き場所の位相の頂点を使い回す (#4104)。
        // P1 は P0 に重なって後ろの層に、P2 は離れていて前の層に入る。P1 と P2 は同じ 2x2 で位相が違うので、
        // 1 つずつ置けば P1 が組み、層の順に積むと P2 が組む
        let shape = { (canvas: Canvas) -> Shape in
            canvas.createShape {
                canvas.noFill()
                canvas.stroke(255, 0, 0)
                canvas.strokeWeight(0.3)
                canvas.beginShape()
                canvas.vertex(0, 0)
                canvas.vertex(120, 7)
                canvas.endShape()
                canvas.noStroke()
                canvas.fill(0, 0, 255)
                canvas.rect(0, 20, 10, 10)
            }
        }
        let placements = [
            Placement(x: 10, y: 10), Placement(x: 30, y: 15, scale: 0.5),
            Placement(x: 10.37, y: 150.61, scale: 0.5),
        ]
        expectIdentical(try compare(shape, at: placements), "細い長い線の控え")
    }

    @Test("出力の倍率の高い面で縮めて置いた太い立体の線は、描いた線が重なる置き場所を別の層に入れる")
    func solidStrokesWidenInDrawnPixels() throws {
        // 立体の線は置き場所の拡大によらず画面で太さが決まり、描く画素では「太さ ÷ 描く画素 1 つの単位」になる。
        // 出力の倍率 3 の面で太さ 40 の線は 120 画素 (片側 60) で、0.1 倍に縮めて置いても細くならない。
        // 太さを単位のまま余白にすると (3 + 40 画素) 片側の 60 画素に届かず、描いた線の重なる 2 つの置き場所が
        // 同じ層に入る
        let gpu = try RenderDevice()
        let scale = 3
        let output = try RenderTarget(gpu: gpu, width: size * scale, height: size * scale)
        let canvas = try Canvas(
            output: output, gpu: gpu, pixelDensity: 1, upscale: .spatial, outputScale: scale)
        let shape = canvas.createShape {
            canvas.noFill()
            canvas.stroke(255, 0, 0)
            canvas.strokeWeight(40)
            canvas.box(10)
            canvas.noStroke()
            canvas.fill(0, 0, 255)
            canvas.rect(0, 0, 2, 2)
        }
        let placements = [Placement(x: 40, y: 100, scale: 0.1), Placement(x: 40 + 37.33, y: 100, scale: 0.1)]
        // 前提: 1 つずつ描いた画素の囲みが横に重なる
        var extents: [ClosedRange<Int>] = []
        for placement in placements {
            try canvas.draw {
                canvas.background(.linear(red: 0, green: 0, blue: 0))
                canvas.shape(shape, at: [placement])
            }
            let pixels = try canvas.target.readPixels()
            var columns: [Int] = []
            for y in 0..<pixels.height {
                for x in 0..<pixels.width {
                    let index = (y * pixels.width + x) * 4
                    if pixels.components[index] != 0 || pixels.components[index + 2] != 0 { columns.append(x) }
                }
            }
            guard let low = columns.min(), let high = columns.max() else {
                Issue.record("前提: 置き場所 \(placement) の絵が空")
                return
            }
            extents.append(low...high)
        }
        #expect(extents[0].overlaps(extents[1]), "前提: 2 つの置き場所の描いた画素が重ならない \(extents)")
        var layers: [[Placement]] = []
        try canvas.draw { layers = canvas.placementLayers(of: shape, at: placements) }
        #expect(layers.count == 2, "描いた画素の重なる 2 つの置き場所が同じ層に入った (描いた列 \(extents))")
    }

    @Test("立体と平面の混ざった形・立体だけの形を、重なる 2D の置き場所へ")
    func solidMixes() throws {
        expectIdentical(
            try compare(
                { canvas in
                    canvas.createShape {
                        canvas.noStroke()
                        canvas.fill(LinearRGBA(premultipliedRed: 0, green: 0.5, blue: 0, alpha: 0.5))
                        canvas.box(20)
                        canvas.fill(255, 0, 0)
                        canvas.rect(0, 0, 40, 40)
                        canvas.fill(0, 0, 255)
                        canvas.triangle(0, 0, 40, 0, 0, 40)
                    }
                }, at: scattered(120, rotate: true)),
            "立体と平面", batches: true)
        expectIdentical(
            try compare(
                { canvas in
                    canvas.createShape {
                        canvas.stroke(255)
                        canvas.strokeWeight(1)
                        canvas.fill(0, 255, 0)
                        canvas.box(20)
                        canvas.noStroke()
                        canvas.blendMode(.add)
                        canvas.fill(0, 0, 255)
                        canvas.sphere(12)
                    }
                }, at: scattered(120)),
            "立体だけ (線あり)", batches: true)
    }
}
