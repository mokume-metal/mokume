// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd

@testable import MokumeCore

/// 細い線の開いた端を、描く画素の列 (行) の境目で切る形 (``ThinEndCut``・#3745) の式。GPU は使わない。
@Suite("細い線の開いた端は、描く画素の列の境目で切る (#3745)")
nonisolated struct ThinEndCutTests {
    /// 向き `angle` の帯の、列 (行) が帯を切る長さを整数 n にした半幅 (``Canvas/widenedBand(_:along:)`` と同じ量)。
    static func half(angle: Float, drawn: Float) -> Float {
        let axis = max(abs(cos(angle)), abs(sin(angle)))
        let crossings: Float = drawn / axis <= 1 ? 1 : 2
        return crossings * axis / 2
    }

    /// 凸多角形の面積。
    static func area(_ polygon: [SIMD2<Float>]) -> Double {
        var twice = 0.0
        for index in polygon.indices {
            let (a, b) = (polygon[index], polygon[(index + 1) % polygon.count])
            twice += Double(a.x) * Double(b.y) - Double(b.x) * Double(a.y)
        }
        return abs(twice) / 2
    }

    @Test(
        "端の列の片は、主軸の境目 2 本に頂点を持つ幅 1 の平行四辺形で、面積は n になる",
        arguments: [Float(0.81), 0.3556817963340136, Float.pi / 4, 2.4, -0.3, 1.2])
    func pieceSpansOneColumn(_ angle: Float) throws {
        for drawn in [Float(0.34375), 0.9] {
            let inward = SIMD2(cos(angle), sin(angle))
            let half = Self.half(angle: angle, drawn: drawn)
            let axis = abs(inward.x) >= abs(inward.y) ? 0 : 1
            let crossings = (2 * half / abs(inward[axis])).rounded()
            for shift in stride(from: Float(0), to: 1, by: 0.125) {
                let base = SIMD2<Float>(20.25, 31.5 + shift)
                let cut = try #require(
                    ThinEndCut(end: SIMD2(0.3, -0.2), far: SIMD2(0.3, -0.2) + inward * 10, extend: 0, half: half, base: base))
                let piece = cut.piece
                // 頂点はどれも境目 (絶対座標の整数) に乗る
                for vertex in piece {
                    let absolute = vertex[cut.axis] + base[cut.axis]
                    #expect(abs(absolute - absolute.rounded()) < 1e-4, "角度 \(angle)・頂点 \(vertex)")
                }
                #expect(abs(Self.area(piece) - Double(crossings)) < 1e-3, "角度 \(angle)・面積 \(Self.area(piece))")
                // 割合は、端点から内側の境目までの長さ
                let along = cut.sign * (cut.tip[cut.axis] + base[cut.axis])
                #expect(abs(cut.fraction - (along.rounded(.down) + 1 - along)) < 1e-5)
                #expect(cut.fraction > 0 && cut.fraction <= 1)
                // 帯を切った残りは、境目から内側だけにある
                let band = [SIMD2<Float>(-50, -50), SIMD2(50, -50), SIMD2(50, 50), SIMD2(-50, 50)]
                for vertex in cut.trimmed(band) {
                    #expect(cut.sign * (vertex[cut.axis] - cut.boundary) >= -1e-5)
                }
            }
        }
    }

    @Test("1 本の帯の両端が同じ列に入るなら、1 つの片にして割合は両端の差にする")
    func shortBandMergesIntoOnePiece() throws {
        let inward = SIMD2<Float>(cos(0.5), sin(0.5))
        let half = Self.half(angle: 0.5, drawn: 0.3)
        let base = SIMD2<Float>(10.1, 0)
        let (a, b) = (SIMD2<Float>(0, 0), SIMD2<Float>(0, 0) + inward * 0.5)
        let start = try #require(ThinEndCut(end: a, far: b, extend: 0, half: half, base: base))
        let end = try #require(ThinEndCut(end: b, far: a, extend: 0, half: half, base: base, axis: start.axis))
        let one = try #require(ThinEndCut.merged(start, end))
        #expect(abs(one.fraction - inward.x * 0.5) < 1e-5)
        // 隣の列に入る長さなら 1 つにしない
        let longer = a + inward * 2
        let far = try #require(ThinEndCut(end: longer, far: a, extend: 0, half: half, base: base, axis: start.axis))
        #expect(ThinEndCut.merged(start, far) == nil)
        #expect(!start.overlaps(far))
    }
}

/// 開いた端を列の境目で切った細い線の光の量と、切るかどうかの選び方 (#3745)。
@Suite(
    "開いた端を列の境目で切った細い線は、置く位置によらず太さぶんの濃さで出る (#3745)",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct ThinEndCutRenderTests {
    static let size = 128

    private static func makeCanvas(density: Float) throws -> Canvas {
        let gpu = try RenderDevice()
        let output = try RenderTarget(gpu: gpu, width: size, height: size)
        return try Canvas(output: output, gpu: gpu, pixelDensity: density, upscale: .spatial)
    }

    private static func light(_ canvas: Canvas) throws -> Double {
        let pixels = try canvas.target.readPixels()
        var total = 0.0
        for y in 0..<pixels.height {
            for x in 0..<pixels.width { total += Double(pixels[x, y].premultipliedRed) }
        }
        return total
    }

    /// 細かく刻んだ一直線の折れ線の置き方 (平面か立体か・端の形・角度・細かさ)。
    struct Subdivided: Sendable, CustomTestStringConvertible {
        let solid: Bool
        let cap: StrokeCap
        let angle: Float
        let density: Float
        var testDescription: String { "\(solid ? "立体" : "平面")・\(cap)・角度 \(angle)・細かさ \(density)" }
    }

    nonisolated static let subdivided: [Subdivided] = [false, true].flatMap { solid in
        [StrokeCap.square, .project, .round].flatMap { cap in
            [(Float(0.81), Float(0.34375)), (0.3556817963340136, 0.390625), (.pi / 4, 0.25)].map {
                Subdivided(solid: solid, cap: cap, angle: $0.0, density: $0.1)
            }
        }
    }

    /// 長さ 40 の一直線を 0.25 刻みの点で並べた開いた線を、`row` の置き方・端の形 `cap`・縦のずらし `dy` で描いた光の量。
    private static func subdividedLight(
        _ row: Subdivided, cap: StrokeCap, dy: Float, canvas: Canvas, shader: Shader
    ) throws -> Double {
        try canvas.draw {
            canvas.background(0)
            canvas.noFill()
            canvas.stroke(255)
            canvas.strokeWeight(1)
            canvas.strokeCap(cap)
            if !row.solid { canvas.shader(shader) }
            canvas.translate(64, 64 + dy)
            canvas.rotate(row.angle)
            canvas.beginShape()
            for index in 0...160 {
                let x = -20 + Float(index) * 0.25
                if row.solid { canvas.vertex(x, 0, 0) } else { canvas.vertex(x, 0) }
            }
            canvas.endShape()
        }
        return try light(canvas)
    }

    /// 端の形 `cap` の両端の面積 (描く画素で太さ `drawn` のとき)。**切り方の式 (``ThinEndCut/extent(of:weight:)``) から
    /// 作らない** — 延ばす長さを誤っても期待が一緒に動かないように、端の形の定義から書く。`.project` は太さの半分ずつ
    /// 延ばした長方形 2 つ、`.round` は直径が太さの半円 2 つ (#3748)。
    static func endArea(_ cap: StrokeCap, drawn: Double) -> Double {
        switch cap {
        case .square: 0
        case .project: drawn * drawn
        case .round: Double.pi * drawn * drawn / 4
        }
    }

    /// 曲線の刻みのように、端の線分が描く画素の 1 列より短い開いた線 (第 34 波の反証の指摘)。長さ 40 の一直線を
    /// 0.25 刻みの点で並べると、端の列には短い線分が何本も入る。端の列の片を先に積むので、後の帯が列に入っても
    /// 列の光の量は割合のとおりになる。期待は帯 `40 × 太さ` と両端の面積 (``endArea(_:drawn:)``) の和 (描く画素)。
    @Test("端の線分が 1 列より短い開いた線も、置く位置によらず太さぶんの濃さで出る", arguments: subdivided)
    func subdividedLinesKeepTheirWeight(_ row: Subdivided) throws {
        let canvas = try Self.makeCanvas(density: row.density)
        let shader = try canvas.makeShader("float4 paint(Fragment in, Values values) { return in.color; }")
        let drawn = Double(row.density)
        let expected = 40 * drawn * Double(row.density) + Self.endArea(row.cap, drawn: drawn)
        var broken: [String] = []
        for step in 0..<12 {
            let dy = Float(step) * 0.25
            let measured = try Self.subdividedLight(row, cap: row.cap, dy: dy, canvas: canvas, shader: shader)
            if abs(measured - expected) > 0.1 * expected {
                broken.append("dy \(dy): 光の量 \(measured) (期待 \(expected))")
            }
        }
        #expect(broken.isEmpty, "\(row.testDescription): \(broken.joined(separator: " / "))")
    }

    /// **端の光の量は、端の形の面積ぶん**。同じ置き方の四角い端の線との差を、両端の面積 (``endArea(_:drawn:)``) の
    /// ±10% で見る (#3748)。線全体の ±10% では、長さ 40 の線の端の延長を誤っても (細かさ 0.25 で端の面積は全体の 2%)
    /// 見えないので、端の量だけを取り出して比べる。列の境目で切った線は置く位置によらず光の量が合う (誤差は全体の
    /// 0.1% 以下) ので、差は端の面積に近い。
    @Test(
        "端の光の量は、同じ線の四角い端との差で見て、端の形の面積ぶんになる (#3748)",
        arguments: subdivided.filter { $0.cap != .square })
    func capsAddTheirArea(_ row: Subdivided) throws {
        let canvas = try Self.makeCanvas(density: row.density)
        let shader = try canvas.makeShader("float4 paint(Fragment in, Values values) { return in.color; }")
        let expected = Self.endArea(row.cap, drawn: Double(row.density))
        var broken: [String] = []
        for step in 0..<12 {
            // 1/8 画素の倍数に置くと、端の辺が 4x の標本の位置にちょうど乗る
            let dy = Float(step) * 0.25 + 0.06
            let capped = try Self.subdividedLight(row, cap: row.cap, dy: dy, canvas: canvas, shader: shader)
            let flat = try Self.subdividedLight(row, cap: .square, dy: dy, canvas: canvas, shader: shader)
            if abs(capped - flat - expected) > 0.1 * expected {
                broken.append("dy \(dy): 端の光の量 \(capped - flat) (期待 \(expected))")
            }
        }
        #expect(broken.isEmpty, "\(row.testDescription): \(broken.joined(separator: " / "))")
    }

    /// 保持した形の控えの鍵 (#3745 の決定 A・#3903)。開いた端を持つ**短い**輪郭 (描く画素で
    /// ``ThinStrokeRecipe/phaseFreeMinimumLength`` 未満) は、端の形によらず副画素の位相が変わると組み直し、描く画素で
    /// 整数だけずれた置き場所 (同じ位相) では組み直さない。十分に長い線は位相を鍵に含めない
    /// (#3864・#3903・``retainedEndsReuseAcrossPhases(cap:bent:)``)。閉じた輪郭は位相で組み直さない。
    ///
    /// 短い線は、どの位相でもその場で引いた同じ線と画素ごとに同じ絵になる。違う位相の片を使い回すと、端の画素の濃さが
    /// 置いた位相の割合と食い違い、切り口の頂点も境目 (整数の座標) から外れる。
    @Test(
        "短い開いた端の保持した形は、位相ごとに組み直して控え、どの位相でもその場で引いた線と同じ絵になる",
        arguments: [StrokeCap.square, .project, .round])
    func retainedOpenEndsAreKeyedByPhase(_ cap: StrokeCap) throws {
        // 細かさ 0.25 なら、ずらしを 1/8 刻みで選ぶと描く画素の位相がちょうど表せる (同じ位相の比べが丸めで割れない)
        let density: Float = 0.25
        let canvas = try Self.makeCanvas(density: density)
        var line: Shape?
        var longLine: Shape?
        var ring: Shape?
        try canvas.draw {
            canvas.noFill()
            canvas.stroke(255)
            canvas.strokeWeight(1)
            canvas.strokeCap(cap)
            line = canvas.createShape {
                canvas.beginShape()
                canvas.vertex(-20, 0)
                canvas.vertex(20, 0)
                canvas.endShape()
            }
            // 描く画素で長さ 40。位相を鍵から外す長さ (``ThinStrokeRecipe/phaseFreeMinimumLength`` 以上・#3864・#3903)
            longLine = canvas.createShape {
                canvas.beginShape()
                canvas.vertex(-80, 0)
                canvas.vertex(80, 0)
                canvas.endShape()
            }
            ring = canvas.createShape {
                canvas.beginShape()
                canvas.vertex(-20, -10)
                canvas.vertex(20, -10)
                canvas.vertex(20, 10)
                canvas.vertex(-20, 10)
                canvas.endShape(.close)
            }
        }
        let (open, closed) = (try #require(line), try #require(ring))
        let shader = try canvas.makeShader("float4 paint(Fragment in, Values values) { return in.color; }")
        // 出す画素 1 / 細かさ は描く画素 1 つ (同じ位相)
        let pixel = 1 / density
        func place(_ shape: Shape, dy: Float) throws -> (pixels: PixelBuffer, rebuilt: Int) {
            let before = canvas.thinStrokesRebuilt
            try canvas.draw {
                canvas.background(0)
                canvas.translate(64, 64 + dy)
                canvas.rotate(0.81)
                canvas.shape(shape)
            }
            return (try canvas.target.readPixels(), canvas.thinStrokesRebuilt - before)
        }
        /// 同じ置き方でその場で引いた線 (三角形の経路)。控えた片が正しい位相のものなら、同じ片になる
        func direct(dy: Float) throws -> PixelBuffer {
            try canvas.draw {
                canvas.background(0)
                canvas.noFill()
                canvas.stroke(255)
                canvas.strokeWeight(1)
                canvas.strokeCap(cap)
                canvas.shader(shader)
                canvas.translate(64, 64 + dy)
                canvas.rotate(0.81)
                canvas.beginShape()
                canvas.vertex(-20, 0)
                canvas.vertex(20, 0)
                canvas.endShape()
            }
            return try canvas.target.readPixels()
        }
        // 帯は縦寄り (0.81 rad) なので、行の位相を 1/4 ずつ回す。同じ位相へ戻る置き場所も挟む
        var broken: [String] = []
        for dy in [Float(0), 1, 2, 3, pixel, 1 + 2 * pixel, 1.5, 0.5, 2.5, 0] {
            let placed = try place(open, dy: dy).pixels
            let reference = try direct(dy: dy)
            var worst: Float = 0
            for y in 0..<reference.height {
                for x in 0..<reference.width { worst = max(worst, abs(placed[x, y].premultipliedRed - reference[x, y].premultipliedRed)) }
            }
            // 8 bit の 2 段まで (被覆を運ぶ値の丸め)
            if worst > 2 / 255 { broken.append("dy \(dy): 画素の差 \(worst)") }
        }
        #expect(broken.isEmpty, "\(cap): \(broken.joined(separator: " / "))")
        // 新しい位相は組み直し、同じ位相は控えを使う
        #expect(try place(open, dy: 0.125).rebuilt == 1)
        #expect(try place(open, dy: 0.125 + pixel).rebuilt == 0)
        #expect(try place(open, dy: 0.125).rebuilt == 0)
        // 描く画素で長さ 40 の線は、端の形によらず位相が変わっても控えを使い回す (#3903)
        let long = try #require(longLine)
        _ = try place(long, dy: 0)
        #expect(try place(long, dy: 0.125).rebuilt == 0, "\(cap): 長い線")
        // 閉じた輪郭は、位相を変えても組み直さない (最初の 1 度だけ)
        _ = try place(closed, dy: 0)
        #expect(try place(closed, dy: 0.37).rebuilt == 0)
    }

    /// 端の形 `cap` の保持した形の、控えの使い回しの実測 (#3864・#3903)。`points` は開いた線の頂点 (出す画素)。
    /// 置き場所 (`placements` の x・y のずらしと向き `angle`) ごとに置き、組み直しの回数と、その場で引いた線との光の量の比を返す。
    private static func retained(
        _ points: [SIMD2<Float>], cap: StrokeCap, density: Float, placements: [(dx: Float, dy: Float, angle: Float)]
    ) throws -> (rebuilt: Int, worstRatio: Double) {
        try retained(cap: cap, density: density, placements: placements) { canvas in
            canvas.beginShape()
            for point in points { canvas.vertex(point.x, point.y) }
            canvas.endShape()
        }
    }

    /// ``retained(_:cap:density:placements:)`` の、形を `figure` で描く形 (曲線にも使う)。
    private static func retained(
        cap: StrokeCap, density: Float, placements: [(dx: Float, dy: Float, angle: Float)],
        figure: @MainActor (Canvas) -> Void
    ) throws -> (rebuilt: Int, worstRatio: Double) {
        let canvas = try makeCanvas(density: density)
        var line: Shape?
        try canvas.draw {
            canvas.noFill()
            canvas.stroke(255)
            canvas.strokeWeight(1)
            canvas.strokeCap(cap)
            line = canvas.createShape { figure(canvas) }
        }
        let shape = try #require(line)
        let shader = try canvas.makeShader("float4 paint(Fragment in, Values values) { return in.color; }")
        func total(_ pixels: PixelBuffer) -> Double {
            var sum = 0.0
            for y in 0..<pixels.height { for x in 0..<pixels.width { sum += Double(pixels[x, y].premultipliedRed) } }
            return sum
        }
        var rebuilt = 0
        var worst = 1.0
        for (dx, dy, angle) in placements {
            let before = canvas.thinStrokesRebuilt
            try canvas.draw {
                canvas.background(0)
                canvas.translate(64 + dx, 64 + dy)
                canvas.rotate(angle)
                canvas.shape(shape)
            }
            rebuilt += canvas.thinStrokesRebuilt - before
            let placed = total(try canvas.target.readPixels())
            try canvas.draw {
                canvas.background(0)
                canvas.noFill()
                canvas.stroke(255)
                canvas.strokeWeight(1)
                canvas.strokeCap(cap)
                canvas.shader(shader)
                canvas.translate(64 + dx, 64 + dy)
                canvas.rotate(angle)
                figure(canvas)
            }
            let ratio = placed / total(try canvas.target.readPixels())
            if abs(ratio - 1) > abs(worst - 1) { worst = ratio }
        }
        return (rebuilt, worst)
    }

    /// 開いた端の保持した形は、十分に長ければ端の形によらず、位相の違う置き場所でも控えた片を使い回す (#3864・#3903)。
    /// #3748 の決定 A は丸い端も、#3745 の決定 A は四角い端・延ばす端も位相ごとに組み直したが、#3859 の決定 (光の量の
    /// 許容 ±25%) の下で戻した。端の片はどの端の形でも平らな延長で、平行移動しても面積が変わらないので、光の量はその場で
    /// 引いた線とほぼ変わらない。代償: 画素ごとの濃さはその場で引いた線と違う (片を作った位相の列の境目で切ったままなので)。
    /// 端の形によらず、1 画素ぶん丸ごと違う画素もある (#3903・#4104)。
    /// 違う画素は端の近くに多いが、直線・折れ線では端から離れた画素にも出る。
    @Test(
        "長い開いた端の保持した形は、端の形によらず、位相・向きが変わっても組み直さず、光の量はその場で引いた線と変わらない (#3864・#3903)",
        arguments: [StrokeCap.round, .square, .project], [false, true])
    func retainedEndsReuseAcrossPhases(cap: StrokeCap, bent: Bool) throws {
        // 描く画素で長さ 40 (``ThinStrokeRecipe/phaseFreeMinimumLength`` 以上)
        let placements: [(dx: Float, dy: Float, angle: Float)] = [
            (0, 0, 0.81), (0.125, 0.5, 0.81), (0.5, 1.5, 0.81), (1.375, 2.375, 0.81), (0.3, 3.1, 0.81), (0.125, 0.5, 0.81),
            (0.2, 0.7, 0.3), (0.9, 0.1, 1.2), (0.45, 0.45, 2.4),
        ]
        let points: [SIMD2<Float>] = bent ? [SIMD2(-40, 0), SIMD2(0, 10), SIMD2(40, 0)] : [SIMD2(-40, 0), SIMD2(40, 0)]
        let (rebuilt, worst) = try Self.retained(points, cap: cap, density: 0.5, placements: placements)
        // 向きが違う置き場所 (2x2 が違う) は組み直す。向き 4 通りで 4 回、同じ向きの位相違いでは組み直さない
        #expect(rebuilt == 4, "\(cap): 組み直した回数: \(rebuilt)")
        // 光の量は ±10% で粗く見張るだけ。測った値に張り付けると、端の画素の丸めが GPU や細かさで揺れたときに割れる。
        // ±25% (#3859) の門は ``DensityInvarianceTests`` の `roundRetainedReusedAcrossPhases`・`flatRetainedReusedAcrossPhases` が持つ
        #expect(abs(worst - 1) <= 0.1, "\(cap): 光の量の比 \(worst)")
    }

    /// 短い線 (描く画素で ``ThinStrokeRecipe/phaseFreeMinimumLength`` より短い) と、両端が近い線 (描く画素で
    /// ``ThinStrokeRecipe/phaseFreeMinimumGap`` より近い) は、端の形によらず位相ごとに組み直す (#3864・#3903)。端を切るかどうか
    /// (端の列の中で曲がるか・両端の片が重なるか) が位相で変わり、控えを使い回すと短い折れ線の光の量がその場で組んだ値の
    /// ×1.26〜×1.30 になった (丸い端)。
    @Test(
        "短い線と両端が近い線は、端の形によらず、位相が変わると組み直す (#3864・#3903)",
        arguments: [StrokeCap.round, .square, .project], [
            // 描く画素で長さ 3 ほどの折れ線
            [SIMD2<Float>(-3, 0), SIMD2(0, 0.75), SIMD2(3, 0)],
            // 長さは足りるが、両端が描く画素で 1 しか離れていない開いた周
            [SIMD2<Float>(-10, 2), SIMD2(-10, 10), SIMD2(10, 10), SIMD2(10, -10), SIMD2(-10, -10), SIMD2(-10, 0)],
        ])
    func retainedShortEndsRebuildByPhase(cap: StrokeCap, points: [SIMD2<Float>]) throws {
        let placements: [(dx: Float, dy: Float, angle: Float)] = [(0, 0, 0.81), (0.125, 0.5, 0.81), (0.5, 1.5, 0.81)]
        let (rebuilt, _) = try Self.retained(points, cap: cap, density: 0.5, placements: placements)
        #expect(rebuilt == 3, "\(cap): 組み直した回数: \(rebuilt)")
    }

    /// 位相を残す線引きの両側 (#3864・#3903)。`drawnLength` は描く画素での長さ (2 点の線)、`drawnGap` は描く画素での両端の距離
    /// (長さ 40 以上の U 字)。線引き (``ThinStrokeRecipe/phaseFreeMinimumLength`` の 32・``ThinStrokeRecipe/phaseFreeMinimumGap``
    /// の 6) の 0.1 手前は位相 3 通りで 3 回組み直し、0.1 先は 1 回だけ組む。端の形によらず同じ線引きである。**数はわざと
    /// 書き写す** — 線引きを動かすと、どちらかの側が赤になる (線引きの根拠は ``ThinStrokeRecipe/phaseFreeMinimumLength`` の注釈)。
    @Test(
        "開いた端の線は、端の形によらず、描く画素で長さ 32・両端の距離 6 を境に、手前は位相ごとに組み直し、先は控えを使い回す (#3864・#3903)",
        arguments: [StrokeCap.round, .square, .project], [(Float(31.9), Float(0), 3), (32.1, 0, 1), (0, 5.9, 3), (0, 6.1, 1)])
    func retainedEndsPhaseFreeBoundary(cap: StrokeCap, bound: (drawnLength: Float, drawnGap: Float, rebuilds: Int)) throws {
        let (drawnLength, drawnGap, rebuilds) = bound
        // 細かさ 0.5 なので、出す画素の座標は描く画素の 2 倍
        let points: [SIMD2<Float>] =
            drawnGap == 0
            ? [SIMD2(-drawnLength, 0), SIMD2(drawnLength, 0)]
            : [SIMD2(-drawnGap, 0), SIMD2(-drawnGap, 40), SIMD2(drawnGap, 40), SIMD2(drawnGap, 0)]
        let placements: [(dx: Float, dy: Float, angle: Float)] = [(0, 0, 0.81), (0.125, 0.5, 0.81), (0.5, 1.5, 0.81)]
        let (rebuilt, _) = try Self.retained(points, cap: cap, density: 0.5, placements: placements)
        #expect(rebuilt == rebuilds, "\(cap) 長さ \(drawnLength)・両端 \(drawnGap): 組み直した回数: \(rebuilt)")
    }

    /// 形 `figure` を細かさ `density` で記録したときの、描く画素での周の長さと両端の距離 (線引きが測る量と同じ:
    /// 記録した刻みの周・``ThinStrokeRecipe/endsAreFreeOfPhase(drawnBy:)``)。回すだけの置き場所では変わらない。
    private static func recordedLengthAndGap(
        density: Float, figure: @MainActor (Canvas) -> Void
    ) throws -> (length: Float, gap: Float) {
        let canvas = try makeCanvas(density: density)
        var held: Shape?
        try canvas.draw {
            canvas.noFill()
            canvas.stroke(255)
            canvas.strokeWeight(1)
            held = canvas.createShape { figure(canvas) }
        }
        let shape = try #require(held)
        let points = try #require(shape.strokeRanges.compactMap(\.thin).first).outline.points
        var length: Float = 0
        for index in 1..<points.count { length += simd_length(points[index] - points[index - 1]) }
        return (length * density, simd_length(points[points.count - 1] - points[0]) * density)
    }

    /// 線引きの両側を、折れ線と曲線 (`curveVertex`) でも 3 つの端の形で踏む (#3903 の反証 6)。`target` は描く画素での
    /// 長さ (`gap` が偽) か両端の距離 (`gap` が真)。曲線は刻みの長さが前もって分からないので、記録した周を測って大きさを
    /// 合わせ直し、測った量が `target` の ±0.02 に入ってから置く。手前 (31.9・5.9) は位相 3 通りで 3 回、先 (32.1・6.1) は
    /// 1 回組む。端の形ごとに別の線引きを使う変異・延ばした分を長さに足す変異は、どちらかの側で赤になる。
    @Test(
        "折れ線と曲線も、端の形によらず、描く画素で長さ 32・両端の距離 6 を境に組み直すかが分かれる (#3903)",
        arguments: [StrokeCap.round, .square, .project], [
            (curve: false, gap: false, target: Float(31.9), rebuilds: 3), (false, false, 32.1, 1),
            (false, true, 5.9, 3), (false, true, 6.1, 1),
            (true, false, 31.9, 3), (true, false, 32.1, 1), (true, true, 5.9, 3), (true, true, 6.1, 1),
        ])
    func bentAndCurvedEndsPhaseFreeBoundary(
        cap: StrokeCap, row: (curve: Bool, gap: Bool, target: Float, rebuilds: Int)
    ) throws {
        let density: Float = 0.5
        // 出す画素で書く。細かさ 0.5 なので描く画素の 2 倍
        func figure(_ size: Float) -> @MainActor (Canvas) -> Void {
            switch (row.curve, row.gap) {
            case (false, false):
                // (-a, 0) → (0, a/2) → (a, 0)。描く画素で長さ √5 a / 2・両端 a
                let a = 2 * size / Float(5).squareRoot()
                return { canvas in
                    canvas.beginShape()
                    canvas.vertex(-a, 0)
                    canvas.vertex(0, a / 2)
                    canvas.vertex(a, 0)
                    canvas.endShape()
                }
            case (false, true):
                // 長さ 60 の 2 本を、描く画素で両端 `size` の V 字に折る
                return { canvas in
                    canvas.beginShape()
                    canvas.vertex(-size, 0)
                    canvas.vertex(0, 120)
                    canvas.vertex(size, 0)
                    canvas.endShape()
                }
            case (true, false):
                // S 字。`size` は全体の倍率 (長さは測って合わせる)
                return { canvas in
                    let (step, lift) = (size, size * 0.6)
                    canvas.beginShape()
                    canvas.curveVertex(-1.5 * step, lift)
                    canvas.curveVertex(-1.5 * step, 0)
                    canvas.curveVertex(-0.5 * step, lift)
                    canvas.curveVertex(0.5 * step, -lift)
                    canvas.curveVertex(1.5 * step, 0)
                    canvas.curveVertex(1.5 * step, -lift)
                    canvas.endShape()
                }
            case (true, true):
                // 半径 30 の円をほぼ一周する C 字。両端の弦が描く画素で `size`
                return { canvas in
                    let radius: Float = 30
                    let start = asin(size / radius)
                    let count = 12
                    canvas.beginShape()
                    for index in -1...(count + 1) {
                        let angle = start + (2 * .pi - 2 * start) * Float(index) / Float(count)
                        canvas.curveVertex(radius * cos(angle), radius * sin(angle))
                    }
                    canvas.endShape()
                }
            }
        }
        var size = row.target
        var measured = try Self.recordedLengthAndGap(density: density, figure: figure(size))
        for _ in 0..<6 {
            let current = row.gap ? measured.gap : measured.length
            if abs(current - row.target) <= 0.02 { break }
            size *= row.target / current
            measured = try Self.recordedLengthAndGap(density: density, figure: figure(size))
        }
        let current = row.gap ? measured.gap : measured.length
        try #require(abs(current - row.target) <= 0.02, "\(row): 記録した量 \(current) が合わない")
        // 長さを見る行は両端が遠く、両端を見る行は長さが足りていること (片方の線引きだけを踏む)
        if row.gap { #expect(measured.length >= 40) } else { #expect(measured.gap >= 8) }
        let placements: [(dx: Float, dy: Float, angle: Float)] = [(0, 0, 0.81), (0.125, 0.5, 0.81), (0.5, 1.5, 0.81)]
        let (rebuilt, _) = try Self.retained(cap: cap, density: density, placements: placements, figure: figure(size))
        #expect(rebuilt == row.rebuilds, "\(cap) \(row) (記録した長さ \(measured.length)・両端 \(measured.gap)): 組み直した回数 \(rebuilt)")
    }

    /// 切るかどうかの選び方 (平面)。端点の重なる開いた周 (A → B → C → A) は、両端の列の片が同じ列を 2 度数えるので
    /// 切らない (第 34 波の反証の指摘)。置き場所の位相が分からない組み方 (畳む雛形) も切らない。丸い端は、面積の等しい
    /// 平らな延長 (太さ × π / 8) で切る (#3748)。
    @Test("平面の線は、端点の重なる開いた周・位相の分からない組み方では端を切らず、丸い端は面積の等しい延長で切る")
    func planeEndsAreCutOnlyWhereTheyCanBe() throws {
        let canvas = try Self.makeCanvas(density: 0.5)
        // translate(64, 64.3) の後に rotate(0.81)
        let (cosine, sine) = (cos(Float(0.81)), sin(Float(0.81)))
        let matrix = simd_float4x4(
            SIMD4(cosine, sine, 0, 0), SIMD4(-sine, cosine, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(64, 64.3, 0, 1))
        func ends(
            _ points: [SIMD2<Float>], cap: StrokeCap, snapped: Bool = true, dash: Bool = false
        ) throws -> Canvas.ThinEnds {
            var outline = Canvas.Outline(points: points, isClosed: false, fills: false)
            outline.isDashPiece = dash
            let thin = try #require(canvas.thinOutline(outline, weight: 1, placedBy: matrix, snapped: snapped))
            canvas.strokeCap(cap)
            var drawn: [SIMD2<Float>] = []
            for point in points { drawn.append(thin.linear * point) }
            return canvas.thinEnds(drawn, outline: outline, thin: thin, offset: .zero)
        }
        let (a, b, c) = (SIMD2<Float>(-20, 0), SIMD2<Float>(20, 0), SIMD2<Float>(0, 25))
        let apart = try ends([a, b, c], cap: .square)
        #expect(apart.startCut != nil && apart.endCut != nil)
        let touching = try ends([a, b, c, a], cap: .square)
        #expect(touching.startCut == nil && touching.endCut == nil)
        // 丸い端は、四角い端の端点から `.project` の延長 (太さの半分) の π / 4 倍 (太さ × π / 8) だけ外で切る
        let round = try ends([a, b, c], cap: .round)
        let project = try ends([a, b, c], cap: .project)
        for (square, rounded, projected) in [
            (apart.startCut, round.startCut, project.startCut), (apart.endCut, round.endCut, project.endCut),
        ] {
            let (flat, tip, far) = (try #require(square), try #require(rounded), try #require(projected))
            #expect(abs(simd_length(tip.tip - flat.tip) / simd_length(far.tip - flat.tip) - .pi / 4) < 1e-4)
        }
        let unsnapped = try ends([a, b, c], cap: .project, snapped: false)
        #expect(unsnapped.startCut == nil && unsnapped.endCut == nil)
        // 破線の片は切らない (隣の片の端の列の片と型板で食い合う・#3745 の反証 1)
        let dash = try ends([a, b, c], cap: .square, dash: true)
        #expect(dash.startCut == nil && dash.endCut == nil)
        // 端の線分が 1 列より短く、列の中で曲がる線は、その端を切らない (#3745 の反証 3)。曲がらない側の端は切る
        let bent = try ends([a, a + SIMD2(0.4, 0), a + SIMD2(0.4, 30), b], cap: .square)
        #expect(bent.startCut == nil && bent.endCut != nil)
        canvas.strokeCap(.round)
    }

    /// 切るかどうかの選び方 (立体)。辺が 1 本だけ来る点が端で、端点の重なる開いた周は切らない (第 34 波の反証の指摘)。
    /// 画面で潰れた辺を持つ点 (同じ位置の点を続けた周の端) も端にしない。
    @Test("立体の線は、端点の重なる開いた周と画面で潰れた端の辺では端を切らない")
    func solidEndsAreCutOnlyWhereTheyCanBe() throws {
        let canvas = try Self.makeCanvas(density: 0.5)
        let thin = try #require(canvas.solidThinBand(weight: 1))
        let camera = StrokeCamera(canvas.currentCamera, width: canvas.width, height: canvas.height)
        func cuts(
            _ points: [SIMD3<Float>], edges given: [(Int, Int)]? = nil, cap: StrokeCap = .square
        ) -> SolidEndCuts {
            var edges: [(Int, Int)] = []
            for index in 0..<(points.count - 1) { edges.append((index, index + 1)) }
            canvas.strokeCap(cap)
            defer { canvas.strokeCap(.round) }
            return canvas.solidEndCuts(world: points, edges: given ?? edges, curveSteps: [], thin: thin, camera: camera)
        }
        func pieces(_ points: [SIMD3<Float>]) -> Int { cuts(points).pieces.count }
        let (a, b, c) = (SIMD3<Float>(40, 50, 0), SIMD3<Float>(90, 70, 0), SIMD3<Float>(60, 100, 0))
        #expect(pieces([a, b, c]) == 2)
        #expect(pieces([a, b, c, a]) == 0)
        // 丸い端も切る (面積の等しい平らな延長・#3748)
        #expect(cuts([a, b, c], cap: .round).pieces.count == 2)
        // 同じ位置の点を続けた端は、画面で潰れた辺を持つので端にならない (向こうの端だけ切る)
        #expect(pieces([a, a, b, c]) == 1)
        // 2 点の短い線で両端が同じ列なら、1 つの片
        #expect(pieces([a, a + SIMD3(0.3, 0.1, 0)]) == 1)
        // 端の辺が 1 列より短く、列の中で曲がる線は、その端を切らない (#3745 の反証 3)
        #expect(pieces([a, a + SIMD3(0.3, 0, 0), a + SIMD3(0.3, 30, 0), b]) == 1)
        // 1 つにまとめた短い辺の端が別の端と重なれば、相方も一緒に切らない (#3745 の反証 2)。相方の端の帯だけ
        // 境目で切ると、短い辺が消える
        let netted = cuts(
            [a, a + SIMD3(0.3, 0.1, 0), a + SIMD3(0.6, 0, 0), SIMD3(80, 60, 0)], edges: [(0, 1), (2, 3)])
        #expect(netted.cuts[0] == nil && netted.cuts[1] == nil && netted.cuts[2] == nil)
        // 離れた端 (点 3) だけを切る
        #expect(netted.pieces.map(\.point) == [3])
        // 開いた端の多い網でも、別の辺の端どうしで重なる片は 1 つも残さない (#3748 の反証 7)。重なりは x の下端で
        // 並べて近い相手だけと比べるので、並びで間に別の端が挟まる組も見落とさないことを、狭い所に短い辺を密に
        // 置いた網で見る
        var state: UInt64 = 0x3748
        func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 24)
        }
        var crowd: [SIMD3<Float>] = []
        var crowdEdges: [(Int, Int)] = []
        for index in 0..<300 {
            let start = SIMD3(40 + next() * 40, 40 + next() * 40, 0)
            let angle = next() * 2 * .pi
            crowd.append(start)
            crowd.append(start + SIMD3(cos(angle), sin(angle), 0) * (2 + next() * 6))
            crowdEdges.append((2 * index, 2 * index + 1))
        }
        let crowded = cuts(crowd, edges: crowdEdges, cap: .round)
        #expect(!crowded.pieces.isEmpty)
        var overlapping = 0
        for (one, first) in crowded.pieces.enumerated() {
            for second in crowded.pieces[(one + 1)...] where second.edge != first.edge {
                guard let box = first.cut.box, let other = second.cut.box else { continue }
                if ThinEndCut.overlap(box, other) { overlapping += 1 }
            }
        }
        #expect(overlapping == 0, "重なったまま残った片の組 \(overlapping)")
    }
}
