// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
@testable import MokumeProbe
import MokumeTestSupport
import Testing
import simd

@testable import MokumeCore

/// **SVG の描画は、CoreSVG が CPU で描いた絵と、50% の白黒と重心で一致する** ([#3494]・#3207 の提案 2)。GPU を要する。
///
/// `FillCoverageTests` は図形 (rect・円) を解析的な参照と画素ごとに比べる。SVG は塗り規則 (`evenodd`)・群の
/// `opacity`・入れ子の変換が絡み、解析的に書くと mokume の読み解きの写しになる。そこで、**外の描画器**
/// (CoreSVG・`NSImage(contentsOf:)`・``CoreSVGReference``) が CPU で描いた絵を参照にする。CoreGraphics の AA は
/// 円で画素ごとに最大 0.064 外れ (#3217 の実測)、mokume の許容より粗いので、**中間値は比べず**、
///
/// - **50% の被覆で白黒にした形** (一致しない画素の数を、縁の画素の数で割った割合。被覆の差が参照の AA の誤差
///   (``CoreSVGReference/antialiasingError`` × 見本の不透明度) の内の画素は、白黒が食い違っても数えない — #3725。三角形の経路は被覆を 4 つの標本で数えるので、
///   その差 (``triangleMargin``) の内を数えない)。
///   閾値は不透明度に依らず 0.5 で、群の `opacity` を掛け忘れた絵をここで捕まえる (子が同じ倍率で薄まるので、
///   重心は動かない)。そのため見本の不透明度は 0.5 を越える (``templatesDeclareTheirOpacity()``)
/// - **線形の被覆で重みを付けた重心** (ずれの画素数)
///
/// だけを比べる (``CoverageTable`` の「50% の白黒と重心」の行)。許容と根拠は表が持つ。
///
/// ## 見る SVG
///
/// 見本 (``templates``) を、位置・拡大・回転を**生成した変換**の下に置いて描く。変換は SVG 自身の
/// `transform` 属性に書くので、mokume と CoreSVG が同じ文を読む。見本は塗り規則 (evenodd・nonzero・穴)・曲線・
/// 矩形と円・群の `opacity` (子が離れているときと重なるとき)。
///
/// ## 比べない入力
///
/// **CSS の優先順位を含む入力は生成しない** (`<style>`・`class`・`!important`・`style` 属性)。CoreSVG が優先順位を
/// 誤り (#2348・#2334・#2410 の型)、比べると mokume の誤りと見分けられない。表が対象外として名乗る
/// (``CoverageTable/svgOutOfScope``)。
///
/// ## 重なる子の群
///
/// 群の `opacity` が重なった子へ**子ごとに掛かる**と ([#2878])、SVG と違う絵になる (重心が 0.6 画素ずれる)。
/// 重なる群は合成の単位にまとめて描き、不透明度を 1 度だけ掛ける ([#3564]) ので、重なる見本も参照と一致する。
///
/// ## 赤の読み方
///
/// `[coverage seed=0x…] template=… tx=… ty=… scale=… degrees=…: <見本> 一致しない画素 … (縁 …・許容 …) 重心のずれ …`。
/// 同じ赤は `MOKUME_PROBE_SEED=<その seed>` と `--filter` で、その 1 件だけを走らせて再現する。
///
/// [#3494]: https://github.com/mokume-metal/mokume/issues/3494
/// [#2878]: https://github.com/mokume-metal/mokume/issues/2878
/// [#3564]: https://github.com/mokume-metal/mokume/issues/3564
@Suite(
    "SVG の描画は CoreSVG の参照と 50% の白黒と重心で一致する",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct SVGCoverageTests {
    static let size = 128

    /// 生成する置き方の件数。PR・queue の経路に足す所要を 20 秒以内に収める (#3207 の K4)。
    static let cases = 100

    /// 面へ SVG を置くだけの作品。`path` が変わったら読み直す。
    final class Loaded: Sketch {
        static var settings = SketchSettings(width: 128, height: 128)
        var path = ""
        private var loaded = ""
        private var mark: Shape?
        init() {}
        func draw() {
            background(0)
            if path != loaded {
                loaded = path
                mark = try? loadShape(path)
            }
            if let mark { shape(mark) }
        }
    }

    /// 見本 1 つ。原点を中心に ±40 の内へ収める。
    struct Template: Sendable {
        let name: String
        let svg: String
        /// 白黒が食い違っても数えない、被覆の差 (不透明度 1 のとき)。
        let margin: Double
        /// 塗りの不透明度 (群の `opacity`)。縁の値はこの倍に薄まり、参照の AA の誤差も同じ倍になる。`svg` の
        /// `opacity='…'` と同じ値を書く (``templatesDeclareTheirOpacity()`` が突き合わせる)。
        var opacity: Double = 1
    }

    /// 一筆書きの五芒星 (中央の五角形は回り数 2)。`rule` は `evenodd` か `nonzero`。
    static func star(_ rule: String) -> String {
        let points = (0..<5).map { k -> String in
            let angle = (-90.0 + 144.0 * Double(k)) * .pi / 180
            return "\(34 * cos(angle)) \(34 * sin(angle))"
        }
        return "<path d='M\(points[0]) L\(points[1]) L\(points[2]) L\(points[3]) L\(points[4]) Z' "
            + "fill='white' fill-rule='\(rule)'/>"
    }

    /// 4x の標本で数えた被覆が面積と違い、しかも 50% の白黒が食い違うときの、差の上限 (``triangleMarginCoversTheSamples()``)。
    /// 傾きが 1/2 に近い縁では標本が 2 つずつ縁に沿って並ぶので、刻みの半分 (1/8) では足りない。参照の AA の誤差が
    /// 重なってこれを越える画素は少なく、割合の許容の内に収まる。
    static let triangleMargin = 0.31

    /// 三角形の経路 (パス)。
    static let pathTemplates: [Template] = [
        Template(name: "star-evenodd", svg: star("evenodd"), margin: triangleMargin),
        Template(name: "star-nonzero", svg: star("nonzero"), margin: triangleMargin),
        Template(
            name: "square-hole-evenodd",
            svg: "<path d='M-25 -25 H25 V25 H-25 Z M-10 -10 H10 V10 H-10 Z' fill='white' fill-rule='evenodd'/>",
            margin: triangleMargin),
        Template(
            name: "square-hole-nonzero",
            svg: "<path d='M-25 -25 H25 V25 H-25 Z M-10 -10 V10 H10 V-10 Z' fill='white' fill-rule='nonzero'/>",
            margin: triangleMargin),
        Template(
            name: "blob",
            svg: "<path d='M-30 0 C-30 -40 30 -40 30 0 C30 40 -30 40 -30 0 Z' fill='white'/>",
            margin: triangleMargin),
    ]

    /// 距離関数の経路 (矩形・円) と、群の `opacity` が子ごとに掛かっても同じ絵になる見本 (子が離れている)。
    static let primitiveTemplates: [Template] = [
        Template(
            name: "rect-and-circle",
            svg: "<rect x='-30' y='-20' width='40' height='30' fill='white'/>"
                + "<circle cx='15' cy='10' r='18' fill='white'/>",
            margin: CoreSVGReference.antialiasingError),
        Template(
            name: "group-opacity-apart",
            svg: "<g opacity='0.6'><circle cx='-24' cy='0' r='14' fill='white'/>"
                + "<circle cx='24' cy='4' r='10' fill='white'/></g>",
            margin: CoreSVGReference.antialiasingError, opacity: 0.6),
    ]

    /// 群の `opacity` が重なる子の間で変わる見本 (#2878)。大きさの違う円が深く重なり、重なった所が偏るので、
    /// 子ごとに掛けると重なりの重みが 0.6 から 0.84 に増えて重心が動く。
    static let overlappingGroup = Template(
        name: "group-opacity-overlap",
        svg: "<g opacity='0.6'><circle cx='-8' cy='0' r='26' fill='white'/>"
            + "<circle cx='14' cy='8' r='20' fill='white'/></g>",
        margin: CoreSVGReference.antialiasingError, opacity: 0.6)

    static func axes(_ count: Int) -> [ProbeAxis] {
        [
            ProbeAxis("template", 0..<Double(count), simplest: 0, step: 1),
            // 見本は ±40 の内で、拡大は最大 1.4 倍・回転しても ±57 の内に収まる
            ProbeAxis("tx", 62..<70, simplest: 64),
            ProbeAxis("ty", 62..<70, simplest: 64),
            ProbeAxis("scale", 0.8..<1.2, simplest: 1),
            ProbeAxis("degrees", 0..<360, simplest: 0),
        ]
    }

    static func document(_ template: Template, tx: Double, ty: Double, scale: Double, degrees: Double) -> String {
        "<svg xmlns='http://www.w3.org/2000/svg' width='\(size)' height='\(size)'>"
            + "<g transform='translate(\(tx) \(ty)) rotate(\(degrees)) scale(\(scale))'>\(template.svg)</g></svg>"
    }

    private static func short(_ value: Double) -> String { String(format: "%.3g", value) }

    /// 1 件を描いて、参照と比べる。`offset` は参照だけを横へ動かす量 (画素)。
    static func outcome(
        _ template: Template, _ input: ProbeInput, row: CoverageTable.Row, sketch: Loaded, runtime: SketchRuntime,
        shiftingReferenceBy offset: Double = 0
    ) throws -> Probe.Outcome {
        let text = document(
            template, tx: input["tx"], ty: input["ty"], scale: input["scale"], degrees: input["degrees"])
        for marker in CoverageTable.svgOutOfScopeMarkers where text.contains(marker) {
            return .fail("約束の外 (\(marker)) を生成している: \(template.name)")
        }
        let url = TestScratch.path("mokume-svg-coverage", pathExtension: "svg")
        try text.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        sketch.path = url.path
        try runtime.advance()
        let pixels = try runtime.target.readPixels()
        let measured = (0..<(size * size)).map { Double(pixels[$0 % size, $0 / size].premultipliedRed) }
        let compared = offset == 0
            ? text
            : document(
                template, tx: input["tx"] + offset, ty: input["ty"], scale: input["scale"], degrees: input["degrees"])
        let reference = try CoreSVGReference.render(svg: compared, width: size, height: size).coverage

        let referenceShape = CoreSVGReference.halfTone(reference)
        let mismatches = CoreSVGReference.mismatches(
            measured, reference,
            margin: template.margin * template.opacity)
        let edge = max(1, CoreSVGReference.edgePixels(referenceShape, width: size))
        let rate = Double(mismatches) / Double(edge)

        let measuredCentroid = CoreSVGReference.centroid(measured, width: size)
        let referenceCentroid = CoreSVGReference.centroid(reference, width: size)
        let shift: Double
        switch (measuredCentroid, referenceCentroid) {
        case (let a?, let b?): shift = simd_distance(a, b)
        case (nil, nil): shift = 0
        default: shift = .infinity
        }
        let tolerance = row.centroidTolerance ?? 0
        if rate <= row.tolerance, shift <= tolerance { return .pass }
        return .fail(
            "\(template.name) 一致しない画素 \(mismatches) (縁 \(edge)・割合 \(short(rate))・許容 \(short(row.tolerance)))"
                + " 重心のずれ \(short(shift)) 画素 (許容 \(short(tolerance)))")
    }

    /// 見本を生成した置き方で描き、全部が参照と一致するかを見る。
    private static func run(
        _ key: String, templates: [Template], row: CoverageTable.Row,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> Probe.Report {
        let sketch = Loaded()
        let runtime = try SketchRuntime(sketch: sketch, gpu: RenderDevice())
        return try Probe.run(
            "coverage", suite: "SVGCoverageTests", key: key, axes: axes(templates.count), cases: cases,
            environment: environment
        ) { input in
            try outcome(templates[Int(input["template"])], input, row: row, sketch: sketch, runtime: runtime)
        }
    }

    @Test("SVG のパス (evenodd・nonzero・穴・曲線) は、置き方によらず、参照と 50% の白黒と重心で一致する")
    func pathsMatchTheReference() throws {
        let row = try CoverageTable.row(.svgPath, on: .triangles, comparing: .halfToneAndCentroid)
        let report = try Self.run("svg-path", templates: Self.pathTemplates, row: row)
        #expect(report.failure == nil, "\(report.failure ?? "")")
        #expect(report.skipped == 0, "約束の外は無いはず: \(report.skipped) 件")
    }

    @Test("SVG の矩形・円と、離れた子の群の opacity は、置き方によらず、参照と 50% の白黒と重心で一致する")
    func primitivesMatchTheReference() throws {
        let row = try CoverageTable.row(.svgPrimitives, on: .distanceField, comparing: .halfToneAndCentroid)
        let report = try Self.run("svg-primitives", templates: Self.primitiveTemplates, row: row)
        #expect(report.failure == nil, "\(report.failure ?? "")")
        #expect(report.skipped == 0, "約束の外は無いはず: \(report.skipped) 件")
    }

    /// 定期の検査で、群の opacity の見本が白黒の割合 0.104 (許容 0.1) で赤になった置き方 (#3725)。食い違った 11 画素は
    /// どれも mokume が 0.50〜0.52・参照が 0.47〜0.49 で、差は参照の AA の誤差 (0.064 × 0.6) の内だった。
    @Test("参照の AA の誤差の内で境目の両側に分かれた画素は数えない: 定期の検査で赤になった置き方 (#3725) が通る")
    func seamPixelsWithinTheReferenceErrorAreNotMismatches() throws {
        let row = try CoverageTable.row(.svgPrimitives, on: .distanceField, comparing: .halfToneAndCentroid)
        let report = try Self.run(
            "svg-primitives", templates: Self.primitiveTemplates, row: row,
            environment: ["MOKUME_PROBE_SEED": "0x1d8bb61aa528b27b"])
        #expect(report.failure == nil, "\(report.failure ?? "")")
        #expect(report.ran == 1, "seed の 1 件だけが走るはず: \(report.ran) 件")
    }

    /// 縁の AA が無かったときに定期の検査で赤になった置き方 (#3868・#4366)。辺が画素の中心のすぐそばを通り、参照の誤差で
    /// 白黒の割れた画素が同じ辺に沿って並び、重心が動いた。縮めた先の star-evenodd は seed では作れないので、縮める前の
    /// star-nonzero とあわせて、入力を値で直に与える。
    @Test("辺が画素の中心のそばを通る置き方 (#3868・#4366 の、縮める前と縮めた先) も、画素を外さずに参照と一致する")
    func edgeThroughPixelCentresMatches() throws {
        let row = try CoverageTable.row(.svgPath, on: .triangles, comparing: .halfToneAndCentroid)
        let sketch = Loaded()
        let runtime = try SketchRuntime(sketch: sketch, gpu: RenderDevice())
        let axes = Self.axes(Self.pathTemplates.count)
        let inputs: [(name: String, values: [Double])] = [
            ("star-nonzero (#3868)", [1.0, 66.94672625041626, 69.07797931938602, 1.0094402039827333, 242.5744403773169]),
            ("star-evenodd (#3868)", [0.0, 66.95, 69.08, 1.0091451976082728, 242.57]),
            ("star-nonzero (#4366)", [1.0, 68.82234876849473, 68.9701460582601, 0.8351173440796111, 242.5761355607306]),
            ("star-evenodd (#4366)", [0.0, 68.82, 68.97, 0.8351173440796111, 242.5761355607306]),
        ]
        for (name, values) in inputs {
            let input = ProbeInput(axes: axes, values: values)
            let template = Self.pathTemplates[Int(input["template"])]
            let outcome = try Self.outcome(template, input, row: row, sketch: sketch, runtime: runtime)
            #expect(outcome == .pass, "\(name): \(outcome)")
        }
    }

    /// 許容の内に収まらないずれは見つかる: 参照だけを横へ 0.5 画素動かすと、この置き方では、どの見本でも赤になる。
    @Test("描く位置が 0.5 画素ずれた絵は赤になる (#4366)")
    func aShiftedDrawingIsStillCaught() throws {
        let row = try CoverageTable.row(.svgPath, on: .triangles, comparing: .halfToneAndCentroid)
        let sketch = Loaded()
        let runtime = try SketchRuntime(sketch: sketch, gpu: RenderDevice())
        let axes = Self.axes(Self.pathTemplates.count)
        for (index, template) in Self.pathTemplates.enumerated() {
            let input = ProbeInput(axes: axes, values: [Double(index), 66.3, 64.7, 1.05, 20])
            let straight = try Self.outcome(template, input, row: row, sketch: sketch, runtime: runtime)
            #expect(straight == .pass, "\(template.name): ずらさなければ緑のはず: \(straight)")
            let shifted = try Self.outcome(
                template, input, row: row, sketch: sketch, runtime: runtime, shiftingReferenceBy: 0.5)
            if case .fail = shifted {} else { Issue.record("\(template.name): 0.5 画素のずれを見逃した: \(shifted)") }
        }
    }

    /// seed からの再現 (縮める前の star-nonzero)。Probe が seed から同じ入力を作ることも固定する。
    @Test("定期の検査の seed は、1 件だけ走って緑になる", arguments: ["0x71e2ab6c575a8b4e", "0x7a64d3a6a7f962f2"])
    func scheduledSeedRuns(seed: String) throws {
        let row = try CoverageTable.row(.svgPath, on: .triangles, comparing: .halfToneAndCentroid)
        let report = try Self.run(
            "svg-path", templates: Self.pathTemplates, row: row,
            environment: ["MOKUME_PROBE_SEED": seed])
        #expect(report.failure == nil, "\(report.failure ?? "")")
        #expect(report.ran == 1, "seed の 1 件だけが走るはず: \(report.ran) 件")
    }

    /// 見本は ``primitiveTemplates`` へ移さずに別に走らせる — 見本の数が変わると、seed から作る置き方 (#3725 の
    /// seed を固定した検査) が変わる。
    @Test("重なる子の群の opacity は、群をまとめて描いてから 1 度だけ掛かり (#3564)、参照と 50% の白黒と重心で一致する")
    func overlappingGroupOpacityMatchesTheReference() throws {
        let row = try CoverageTable.row(.svgPrimitives, on: .distanceField, comparing: .halfToneAndCentroid)
        let report = try Self.run("svg-group-overlap", templates: [Self.overlappingGroup], row: row)
        #expect(report.failure == nil, "\(report.failure ?? "")")
        #expect(report.skipped == 0, "約束の外は無いはず: \(report.skipped) 件")
    }

    @Test("見本の opacity は、SVG の文の opacity と同じ値を名乗り (無ければ 1)、白黒の閾値 0.5 を越える")
    func templatesDeclareTheirOpacity() throws {
        for template in Self.pathTemplates + Self.primitiveTemplates + [Self.overlappingGroup] {
            let declared = try #/opacity='([0-9.]+)'/#.firstMatch(in: template.svg).map { Double($0.1) } ?? 1
            #expect(declared == template.opacity, "\(template.name): SVG は \(declared ?? .nan)・見本は \(template.opacity)")
            // 0.5 以下では参照の白黒が空になり、何を描いても白黒は一致する
            #expect(template.opacity > 0.5, "\(template.name): 不透明度 \(template.opacity) では白黒の検査が空になる")
        }
    }

    /// 4x の標本の位置は、Metal が決めた既定の位置 (画素の中心から)。
    @Test("三角形の経路の余白は、まっすぐな縁を 4x の標本で数えたときの、白黒が食い違う差の最大を覆い、緩すぎない")
    func triangleMarginCoversTheSamples() {
        let samples: [SIMD2<Double>] = [
            SIMD2(-0.125, -0.375), SIMD2(0.375, -0.125), SIMD2(-0.375, 0.125), SIMD2(0.125, 0.375),
        ]
        var worst = 0.0
        for step in 0..<720 {
            let angle = Double(step) * .pi / 360
            let normal = SIMD2(cos(angle), sin(angle))
            let along = SIMD2(-normal.y, normal.x)
            for offset in stride(from: -0.75, through: 0.75, by: 0.005) {
                let edge = SIMD2(0.5, 0.5) + normal * offset
                let area = CoverageReference.polygonCoverage(
                    [edge + along * 9, edge - along * 9, edge - along * 9 - normal * 9, edge + along * 9 - normal * 9],
                    width: 1, height: 1)[0]
                let counted = Double(samples.count { simd_dot($0, normal) < offset }) / 4
                if (area >= 0.5) != (counted >= 0.5) { worst = max(worst, abs(area - counted)) }
            }
        }
        #expect(worst <= Self.triangleMargin && worst > Self.triangleMargin - 0.02, "差の最大 \(worst)")
    }

    @Test("生成する SVG は、対象外の入力 (CSS の優先順位) を含まない")
    func templatesAvoidTheOutOfScopeInputs() {
        let all = Self.pathTemplates + Self.primitiveTemplates + [Self.overlappingGroup]
        for template in all {
            let text = Self.document(template, tx: 64, ty: 64, scale: 1, degrees: 0)
            for marker in CoverageTable.svgOutOfScopeMarkers {
                #expect(!text.contains(marker), "\(template.name) が \(marker) を含む")
            }
        }
    }
}
