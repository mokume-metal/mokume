// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import MokumeCore

/// 太い線で引いた曲線の、刻みの継ぎ目の埋め方 ([#1409])。GPU を要する。
///
/// 曲線は刻みの数だけの折れ線で引かれ、刻みどうしの継ぎ目にも帯の隙間が空く。
/// **継ぎ目は角ではない**ので、折れ目の形 (``StrokeJoin``) ではなく円板で埋める —
/// 線は刻みの折れ線から太さの半分の内側をちょうど塗る。かつては角と同じく軸に沿った
/// 正方形で埋めていたため、線が斜めに走る区間で正方形の角が帯の外へ出て、縁が
/// 鋸の歯のように太っていた。
///
/// 期待値は保存した画像ではなく次の 2 つから導く ([ADR-0019] 決定 4):
///
/// - **「同じ絵になるはず」の約束は、2 経路で描いてバイトで比べる** (弦の上の曲線と直線・
///   曲線の終点の角と `vertex` の角)
/// - **線の広がりは、CPU で式から出した刻みの折れ線との距離で見る。** 刻みの点は
///   Bernstein 多項式で求める。実装 (``Canvas/cubicPoint(_:_:_:_:_:)``) の写しではない
///
/// ## 画素と距離の対応
///
/// 線の頂点は画面で半画素寄せられる ([ADR-0039] 決定 2) ので、画素 (x, y) の中心は
/// 形の座標の (x, y) に当たる。画素の値は、画素の中の標本のうち帯か円板の内側にあるものの
/// 割合である ([ADR-0039] 決定 3)。標本は画素の中心に対して対称に置かれる (中心の 1 つか、向かい合う
/// 2 組) ので、凸の片では**過半が塗られた画素は、中心も内側にある。** だから「過半が塗られた画素の点」と
/// 「折れ線からの距離」を突き合わせられる。画素の正方形ごと外にある画素には、1 段も出ない。
///
/// [#1409]: https://github.com/mokume-metal/mokume/issues/1409
/// [ADR-0019]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0019-drawing-verification.md
/// [ADR-0039]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0039-pixel-grid-and-edge-antialiasing.md
@Suite(
    "曲線の刻みの継ぎ目",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct CurveJoinTests {
    private let black = Color.linear(red: 0, green: 0, blue: 0)
    private let white = Color.linear(red: 1, green: 1, blue: 1)

    /// 1 枚の面に描いて、表示の形で読む。**比べる 2 経路は毎回新しい面に描く。**
    private func render(width: Int = 64, height: Int = 64, _ body: (Canvas) -> Void) throws
        -> DisplayImage
    {
        let canvas = try CanvasFixture.make(gpu: RenderDevice(), width: width, height: height)
        try canvas.draw {
            canvas.background(black)
            canvas.noFill()
            canvas.stroke(white)
            body(canvas)
        }
        return try canvas.target.encodeForDisplay()
    }

    private func isInked(_ image: DisplayImage, _ x: Int, _ y: Int) -> Bool {
        image[x, y] != (0, 0, 0, 255)
    }

    /// 標本の過半が塗られた画素か。線は白なので、境目は 2/4 と 3/4 の間 (線形 0.625 = 表示の 206)。
    private func isMostlyInked(_ image: DisplayImage, _ x: Int, _ y: Int) -> Bool {
        image[x, y].red > 206
    }

    /// 中心から線の芯までの距離が `distance` の画素が、半幅 `half` の線の外を塗っているか。中心が外なら過半が
    /// 塗られず、画素の正方形 (中心から隅まで √½) ごと外なら 1 段も塗られない。余白 0.01 画素は、線の縁が画素の
    /// 中心をちょうど通るときの判定の揺れの分である。
    private func spills(_ image: DisplayImage, _ x: Int, _ y: Int, distance: Double, half: Double) -> Bool {
        (distance > half + 0.01 && isMostlyInked(image, x, y))
            || (distance > half + 0.01 + 0.5.squareRoot() && isInked(image, x, y))
    }

    /// 背景 (黒) でない画素の数。**比べる前に、比べる絵に何か出ていることを確かめる。**
    private func inkedPixels(_ image: DisplayImage) -> Int {
        var count = 0
        for y in 0..<image.height {
            for x in 0..<image.width where isInked(image, x, y) { count += 1 }
        }
        return count
    }

    private func differingPixels(_ a: DisplayImage, _ b: DisplayImage) -> Int {
        var count = 0
        for y in 0..<a.height {
            for x in 0..<a.width where a[x, y] != b[x, y] { count += 1 }
        }
        return count
    }

    // MARK: - 式 (CPU)

    /// 3 次のベジェの点。**Bernstein 多項式** B(t) = Σ C(3, i) (1 − t)^(3 − i) t^i P_i で求める。
    private static func bezierPoint(_ points: [SIMD2<Double>], _ t: Double) -> SIMD2<Double> {
        let binomial: [Double] = [1, 3, 3, 1]
        var point = SIMD2<Double>(0, 0)
        for (i, control) in points.enumerated() {
            point += control * (binomial[i] * pow(1 - t, Double(3 - i)) * pow(t, Double(i)))
        }
        return point
    }

    /// 曲線を引く折れ線 (刻みの点を始点から順に)。刻みは既定の 20。
    private static func steps(of points: [SIMD2<Double>], detail: Int = 20) -> [SIMD2<Double>] {
        (0...detail).map { bezierPoint(points, Double($0) / Double(detail)) }
    }

    /// 点から折れ線までの距離。
    private static func distance(from point: SIMD2<Double>, to polyline: [SIMD2<Double>])
        -> Double
    {
        zip(polyline, polyline.dropFirst()).map { a, b in
            let along = b - a
            let length = (along * along).sum()
            let s = length > 0 ? min(1, max(0, ((point - a) * along).sum() / length)) : 0
            let offset = point - (a + along * s)
            return (offset * offset).sum().squareRoot()
        }.min() ?? .infinity
    }

    // MARK: - 弦の上の曲線

    /// 完了条件 1。制御点は弦を 3 等分する点なので、曲線は弦そのものになる。
    ///
    /// **45° に走らせる。** 刻みの継ぎ目に軸に沿った正方形を置くと、正方形の角が帯の外へ
    /// 最大 (√2 − 1) × 太さ / 2 はみ出すのは、線が斜めのときである (軸に沿った線では
    /// 正方形が帯の中に収まり、違いが絵に出ない)。
    @Test("制御点を弦の上に置いた曲線は、同じ端点を vertex で結んだ直線と同じ絵になる")
    func chordCurveMatchesTheStraightLine() throws {
        let curved = try render { canvas in
            canvas.strokeWeight(10)
            canvas.beginShape()
            canvas.vertex(8, 8)
            canvas.bezierVertex(24, 24, 40, 40, 56, 56)
            canvas.endShape()
        }
        let straight = try render { canvas in
            canvas.strokeWeight(10)
            canvas.beginShape()
            canvas.vertex(8, 8)
            canvas.vertex(56, 56)
            canvas.endShape()
        }
        #expect(inkedPixels(straight) > 0)
        #expect(differingPixels(curved, straight) == 0)
    }

    /// 奥行きを持つ形は立体の経路で線を引く (``Canvas/strokeSolidRing(_:shapePoints:isClosed:)``)。
    /// 端と折れ目の規則は平面と同じ骨を通るので、同じ約束が立つ。
    @Test("奥行きを持つ曲線も、制御点が弦の上なら直線と同じ絵になる")
    func chordCurveWithDepthMatchesTheStraightLine() throws {
        let curved = try render { canvas in
            canvas.strokeWeight(10)
            canvas.beginShape()
            canvas.vertex(8, 8, 0)
            canvas.bezierVertex(24, 24, 40, 40, 56, 56)
            canvas.endShape()
        }
        let straight = try render { canvas in
            canvas.strokeWeight(10)
            canvas.beginShape()
            canvas.vertex(8, 8, 0)
            canvas.vertex(56, 56, 0)
            canvas.endShape()
        }
        #expect(inkedPixels(straight) > 0)
        #expect(differingPixels(curved, straight) == 0)
    }

    // MARK: - 置いた点は角のまま

    /// 曲線の**終点**は利用者が置いた点なので、そこで折れれば角である。折れ目の形は
    /// そこには効き続ける — `vertex` だけで置いた同じ折れ線と同じ絵になる。
    ///
    /// **辺を軸に沿わせ、太さを奇数 (9) にする。** 帯の縁が画素の境目に乗り、どの画素の
    /// 中心も縁の上に来ないので、経路の違う 2 つの絵が縁の判定で割れない。
    @Test("曲線の終点で折れる角は、vertex で置いた同じ角と同じ絵になる", arguments: [
        StrokeJoin.miter, .bevel, .round,
    ])
    func cornerAtTheEndOfACurveKeepsTheJoin(_ join: StrokeJoin) throws {
        func style(_ canvas: Canvas) {
            canvas.strokeWeight(9)
            canvas.strokeJoin(join)
        }
        let curved = try render { canvas in
            style(canvas)
            canvas.beginShape()
            canvas.vertex(10, 14)
            canvas.bezierVertex(24, 14, 38, 14, 52, 14)  // 弦の上。終点 (52, 14) で直角に折れる
            canvas.vertex(52, 50)
            canvas.endShape()
        }
        let straight = try render { canvas in
            style(canvas)
            canvas.beginShape()
            canvas.vertex(10, 14)
            canvas.vertex(52, 14)
            canvas.vertex(52, 50)
            canvas.endShape()
        }
        #expect(inkedPixels(straight) > 0)
        #expect(differingPixels(curved, straight) == 0)
    }

    // MARK: - 急に曲がる曲線

    /// 先端で刻み 1 つぶん 107° 折れ返る曲線。脚は斜めに走る。
    ///
    /// **左右対称の軸 (x = 32.5) を画素の中心に置かない。** 2 本の脚の内側の縁が軸の上で出会う凹んだ角では、
    /// 画素の中心は線の外なのに、左右の標本が別々の脚に入って過半が塗られることがある。軸を画素の境目に置けば、
    /// 凹んだ角でも中心は外・標本の過半も外になる。
    private static let hairpin: [SIMD2<Double>] = [
        SIMD2(10.5, 54), SIMD2(58.5, 4), SIMD2(6.5, 4), SIMD2(54.5, 54),
    ]

    private func renderHairpin() throws -> DisplayImage {
        let points = Self.hairpin
        return try render { canvas in
            canvas.strokeWeight(12)
            canvas.beginShape()
            canvas.vertex(points[0].x, points[0].y)
            canvas.bezierVertex(
                points[1].x, points[1].y, points[2].x, points[2].y, points[3].x, points[3].y)
            canvas.endShape()
        }
    }

    /// **急に曲がる継ぎ目では、帯と帯の間に本当に楔形の隙間が空く** (先端の刻みで 107°)。
    /// 継ぎ目を何も埋めなければ、刻みの折れ線から太さの半分の内側に塗られない画素が出る。
    ///
    /// 内側の余白 0.5 画素は円板の近似の分である。円板は半径に応じた多角形で、真円との
    /// 隔たりは 0.25 画素以下に収めてある (``Canvas/segmentCount(forRadius:)``)。
    @Test("太い線で引いた急な曲線は、刻みの折れ線から太さの半分の内側を隙間なく塗る")
    func sharpCurveLeavesNoGap() throws {
        let image = try renderHairpin()
        let polyline = Self.steps(of: Self.hairpin)
        let half = 6.0
        var missing: [(Int, Int)] = []
        for y in 0..<image.height {
            for x in 0..<image.width where !isInked(image, x, y) {
                if Self.distance(from: SIMD2(Double(x), Double(y)), to: polyline) <= half - 0.5 {
                    missing.append((x, y))
                }
            }
        }
        #expect(missing.isEmpty, "\(missing.count) 画素が塗られていない (最初は \(missing.first.map { "\($0)" } ?? ""))")
    }

    /// 線は刻みの折れ線から太さの半分より外を塗らない。**刻みの継ぎ目に正方形を置くと、
    /// 斜めに走る脚で正方形の角が帯の外へ出る** (#1409 の鋸の歯)。
    @Test("太い線で引いた曲線は、刻みの折れ線から太さの半分より外へはみ出さない")
    func curveStaysWithinHalfTheWeight() throws {
        let image = try renderHairpin()
        let polyline = Self.steps(of: Self.hairpin)
        let half = 6.0
        #expect(inkedPixels(image) > 0)
        var outside: [(Int, Int)] = []
        for y in 0..<image.height {
            for x in 0..<image.width where isInked(image, x, y) {
                let distance = Self.distance(from: SIMD2(Double(x), Double(y)), to: polyline)
                if spills(image, x, y, distance: distance, half: half) { outside.append((x, y)) }
            }
        }
        #expect(outside.isEmpty, "\(outside.count) 画素がはみ出している (最初は \(outside.first.map { "\($0)" } ?? ""))")
    }

    // MARK: - 輪郭の経路で描く円と円弧 (#1423・#1486)

    /// 絵を貼って塗る円と円弧は、距離関数の経路 (``Canvas/formAllowed(fills:)``) に乗れず、
    /// 周の点を結んだ折れ線として輪郭を引く。**周の点も曲線の刻みで、角ではない。**
    /// 扇の 3 つの角 (中心と弧の両端) も、折れ目の形によらず円板で埋める (#1486)。
    private func renderTextured(join: StrokeJoin, _ place: (Canvas) -> Void) throws
        -> DisplayImage
    {
        try render { canvas in
            // 絵の中身は問わない。塗りに絵が付いていることだけが経路を決める
            guard let picture = creating({ try canvas.createImage(1, 1) }) else { return }
            canvas.texture(picture)
            canvas.fill(black)
            canvas.strokeWeight(10)
            canvas.strokeJoin(join)
            place(canvas)
        }
    }

    /// 断片を付けた図形も三角形の経路で描く。断片は頂点の色をそのまま返すので、輪郭は
    /// 線の色 (白) のまま出る。**断片を作れなければ何も描かない** — 比べる前に
    /// `inkedPixels` で何か出ていることを確かめるので、空振りはそこで捕まる。
    private func renderShaded(join: StrokeJoin, _ place: (Canvas) -> Void) throws
        -> DisplayImage
    {
        try render { canvas in
            guard
                let shader = creating({ try canvas.makeShader(
                    "float4 paint(Fragment in, Values values) { return in.color; }") })
            else { return }
            canvas.shader(shader)
            canvas.strokeWeight(10)
            canvas.strokeJoin(join)
            place(canvas)
        }
    }

    /// 周の多角形は円に内接するので、帯と円板は中心から「半径 + 太さの半分」の内側に
    /// 収まる。周の点に正方形を置くと、周が斜めを向くところで角がその外へ出る。
    @Test("絵を貼って塗る円の輪郭は、半径と太さの半分の外へはみ出さない")
    func texturedCircleStaysWithinHalfTheWeight() throws {
        let image = try renderTextured(join: .miter) { $0.circle(32, 32, 36) }
        #expect(inkedPixels(image) > 0)
        var outside = 0
        for y in 0..<image.height {
            for x in 0..<image.width where isInked(image, x, y) {
                let offset = SIMD2(Double(x) - 32, Double(y) - 32)
                if spills(image, x, y, distance: (offset * offset).sum().squareRoot(), half: 18 + 5) { outside += 1 }
            }
        }
        #expect(outside == 0, "\(outside) 画素がはみ出している")
    }

    @Test("絵を貼って塗る円の輪郭は、折れ目の形によらず同じ絵になる")
    func texturedCircleIgnoresTheJoin() throws {
        let mitered = try renderTextured(join: .miter) { $0.circle(32, 32, 36) }
        let rounded = try renderTextured(join: .round) { $0.circle(32, 32, 36) }
        #expect(inkedPixels(rounded) > 0)
        #expect(differingPixels(mitered, rounded) == 0)
    }

    /// 三角形の経路へ乗せる手立て。どちらも扇を周の折れ線で引く。
    nonisolated enum PieRoute: CaseIterable, CustomTestStringConvertible, Sendable {
        /// 絵を貼って塗る (`texture()`)
        case textured
        /// 断片を付ける (`shader()`)
        case shaded

        var testDescription: String {
            switch self {
            case .textured: "絵を貼って塗る"
            case .shaded: "断片を付けた"
            }
        }
    }

    /// 64×64 の面の中心に置く扇。円と楕円、掃引が π 未満の組と π 超の組 (中心が凹の角に
    /// なる) を混ぜる。
    nonisolated struct Pie: CustomTestStringConvertible, Sendable {
        let width: Float
        let height: Float
        let start: Float
        let stop: Float
        var testDescription: String { "\(width)×\(height) の \(start)…\(stop) rad" }

        static let all = [
            Pie(width: 44, height: 44, start: 0.3, stop: 2.2),
            Pie(width: 44, height: 44, start: 0.3, stop: 0.3 + 1.4 * .pi),
            Pie(width: 50, height: 26, start: 0.4, stop: 2.4),
            Pie(width: 50, height: 26, start: -2, stop: 1.5),
        ]
    }

    /// 扇の 3 つの角 (中心と弧の両端) も、折れ目の形によらず円板で埋める (#1486)。
    /// 距離関数の経路は 3 つの角を真の距離で丸く出し、``StrokeJoin/miter`` の注記も
    /// 「扇形の角は折れ目の形によらず丸く出る」と約束している — 三角形の経路もそれに揃える。
    ///
    /// かつて (#1423) は 3 つの角だけを折れ目の形に従わせ、`miter` / `bevel` では角に
    /// 軸に沿った正方形を置いていた。`texture()` / `shader()` を 1 行足しただけで、
    /// 扇の角の形が変わっていた。
    @Test(
        "三角形の経路で描く扇の輪郭は、中心と弧の両端の角も含めて折れ目の形によらず同じ絵になる",
        arguments: PieRoute.allCases, Pie.all)
    func trianglePieIgnoresTheJoin(_ route: PieRoute, _ pie: Pie) throws {
        func place(_ canvas: Canvas) {
            canvas.arc(32, 32, pie.width, pie.height, pie.start, pie.stop)
        }
        func draw(_ join: StrokeJoin) throws -> DisplayImage {
            switch route {
            case .textured: try renderTextured(join: join, place)
            case .shaded: try renderShaded(join: join, place)
            }
        }
        let rounded = try draw(.round)
        let mitered = try draw(.miter)
        let beveled = try draw(.bevel)
        #expect(inkedPixels(rounded) > 0)
        #expect(differingPixels(mitered, rounded) == 0)
        #expect(differingPixels(beveled, rounded) == 0)
    }
}
