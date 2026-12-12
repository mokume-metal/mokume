// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd

@testable import MokumeCore

/// `shape(_:at:)` で区間が 2 つ以上の形をまとめて置いた絵が、同じ置き場所へ 1 つずつ置いた絵と、作業空間の画素の
/// 成分のビットまで一致することを、速さを取り戻す試作 (#2533 の案 1・案 2) が崩しやすい場面で見る。
///
/// 案 1 (重なりの層に分ける) は、画面で覆う外接の見積もりが小さいと同じ層に重なる置き場所が入って壊れるので、
/// 縁のにじみ・線の太さ・1 px の境ちょうどで隣り合う置き場所を含める。案 2 (1 回の描画にまとめる) は、まとめて
/// 置く経路と 1 つずつ置く経路が同じシェーダーを通ることを見る。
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

    private func expectIdentical(
        _ result: (gap: Int, painted: Int, together: Int, oneByOne: Int), _ label: String
    ) {
        #expect(result.painted > 0, "前提: \(label) の絵が空")
        #expect(result.gap == 0, "\(label): まとめて置いた絵が 1 つずつと \(result.gap) 画素違う")
        print("[#2533] \(label): gap \(result.gap) painted \(result.painted) calls \(result.together) / \(result.oneByOne)")
    }

    @Test("重なる置き場所")
    func overlapping() throws {
        expectIdentical(try compare(squareAndTriangle, at: scattered(120)), "重なる")
    }

    @Test("回して拡大した置き場所")
    func rotatedAndScaled() throws {
        expectIdentical(try compare(squareAndTriangle, at: scattered(120, rotate: true)), "回した")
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
            "3D 立体と平面")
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
            "3D 立体だけ")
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
            "縁のにじみ")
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
            "立体と平面")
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
            "立体だけ (線あり)")
    }
}
