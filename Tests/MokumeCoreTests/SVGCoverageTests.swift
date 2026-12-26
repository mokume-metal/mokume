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
///   (``CoreSVGReference/antialiasingError`` × 見本の不透明度) の内の画素は、白黒が食い違っても数えない — #3725)。
///   閾値は不透明度に依らず 0.5 で、群の `opacity` を掛け忘れた絵をここで捕まえる (子が同じ倍率で薄まるので、
///   重心は動かない)。そのため見本の不透明度は 0.5 を越える (``templatesDeclareTheirOpacity()``)
/// - **線形の被覆で重みを付けた重心** (ずれの画素数)
///
/// 三角形の経路 (AA なし) の見本では、**参照の被覆が 0.5 から 5/255 以内の画素**(``CoreSVGReference/ties(_:margin:)``。
/// 辺が画素の中心のすぐそばを通り、白黒が参照の誤差の向きだけで決まる) を、白黒の食い違いの数・その割合の
/// 分母 (縁の画素)・両側の重心から外す (#3868・#4366)。0.5 から離れた画素の食い違いは外さない。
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
        /// 参照の側の重みの付け方。三角形の経路は AA なしで、参照の AA の重みを写せない (表の根拠)。
        let weightsReferenceByHalfTone: Bool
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

    /// 三角形の経路 (パス)。
    static let pathTemplates: [Template] = [
        Template(name: "star-evenodd", svg: star("evenodd"), weightsReferenceByHalfTone: true),
        Template(name: "star-nonzero", svg: star("nonzero"), weightsReferenceByHalfTone: true),
        Template(
            name: "square-hole-evenodd",
            svg: "<path d='M-25 -25 H25 V25 H-25 Z M-10 -10 H10 V10 H-10 Z' fill='white' fill-rule='evenodd'/>",
            weightsReferenceByHalfTone: true),
        Template(
            name: "square-hole-nonzero",
            svg: "<path d='M-25 -25 H25 V25 H-25 Z M-10 -10 V10 H10 V-10 Z' fill='white' fill-rule='nonzero'/>",
            weightsReferenceByHalfTone: true),
        Template(
            name: "blob",
            svg: "<path d='M-30 0 C-30 -40 30 -40 30 0 C30 40 -30 40 -30 0 Z' fill='white'/>",
            weightsReferenceByHalfTone: true),
    ]

    /// 距離関数の経路 (矩形・円) と、群の `opacity` が子ごとに掛かっても同じ絵になる見本 (子が離れている)。
    static let primitiveTemplates: [Template] = [
        Template(
            name: "rect-and-circle",
            svg: "<rect x='-30' y='-20' width='40' height='30' fill='white'/>"
                + "<circle cx='15' cy='10' r='18' fill='white'/>",
            weightsReferenceByHalfTone: false),
        Template(
            name: "group-opacity-apart",
            svg: "<g opacity='0.6'><circle cx='-24' cy='0' r='14' fill='white'/>"
                + "<circle cx='24' cy='4' r='10' fill='white'/></g>",
            weightsReferenceByHalfTone: false, opacity: 0.6),
    ]

    /// 群の `opacity` が重なる子の間で変わる見本 (#2878)。大きさの違う円が深く重なり、重なった所が偏るので、
    /// 子ごとに掛けると重なりの重みが 0.6 から 0.84 に増えて重心が動く。
    static let overlappingGroup = Template(
        name: "group-opacity-overlap",
        svg: "<g opacity='0.6'><circle cx='-8' cy='0' r='26' fill='white'/>"
            + "<circle cx='14' cy='8' r='20' fill='white'/></g>",
        weightsReferenceByHalfTone: false, opacity: 0.6)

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

    /// 1 件を描いて、参照と比べる。`tieMargin` は三角形の経路で外す画素の幅 (``CoreSVGReference/ties(_:margin:)``)。`nil` なら外さない。
    static func outcome(
        _ template: Template, _ input: ProbeInput, row: CoverageTable.Row, sketch: Loaded, runtime: SketchRuntime,
        tieMargin: Double? = CoreSVGReference.tieMargin, shiftingReferenceBy offset: Double = 0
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
        // 三角形の経路 (AA なし) は、参照の誤差の幅の内にある画素の白黒を決められない (#3868・#4366)
        let ties = template.weightsReferenceByHalfTone
            ? tieMargin.map { CoreSVGReference.ties(reference, margin: $0) } : nil
        let mismatches = CoreSVGReference.mismatches(
            measured, reference, margin: CoreSVGReference.antialiasingError * template.opacity, ties: ties)
        let edge = max(1, CoreSVGReference.edgePixels(referenceShape, width: size, excluding: ties))
        let rate = Double(mismatches) / Double(edge)

        let measuredCentroid = CoreSVGReference.centroid(measured, width: size, excluding: ties)
        let referenceWeights = template.weightsReferenceByHalfTone ? referenceShape.map { $0 ? 1.0 : 0.0 } : reference
        let referenceCentroid = CoreSVGReference.centroid(referenceWeights, width: size, excluding: ties)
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

    /// 定期の検査で赤になった置き方 (#3868)。辺が画素の中心を通り、参照の被覆が 127/255 (0.498) に量子化された 11 画素が
    /// 同じ辺に沿って mokume の 1.0 と食い違い、重心が動いた。
    ///
    /// seed `0x71e2ab6c575a8b4e` が作るのは縮める前の star-nonzero (0.153) で、Probe が縮めた先の star-evenodd (0.253)
    /// は seed では作れない。そこで、**両方の入力を値で直に与え**、除外なしで赤・除外ありで緑を固定する。
    @Test("辺が画素の中心を通る置き方 (#3868: star-nonzero と、縮めた先の star-evenodd) は、除外なしでは赤・除外ありでは緑")
    func edgeThroughPixelCentresIsNotAMismatch() throws {
        let row = try CoverageTable.row(.svgPath, on: .triangles, comparing: .halfToneAndCentroid)
        let sketch = Loaded()
        let runtime = try SketchRuntime(sketch: sketch, gpu: RenderDevice())
        let axes = Self.axes(Self.pathTemplates.count)
        let inputs: [(name: String, values: [Double])] = [
            ("star-nonzero (縮める前・0.153)", [1.0, 66.94672625041626, 69.07797931938602, 1.0094402039827333, 242.5744403773169]),
            ("star-evenodd (縮めた先・0.253)", [0.0, 66.95, 69.08, 1.0091451976082728, 242.57]),
        ]
        for (name, values) in inputs {
            let input = ProbeInput(axes: axes, values: values)
            let template = Self.pathTemplates[Int(input["template"])]
            let without = try Self.outcome(
                template, input, row: row, sketch: sketch, runtime: runtime, tieMargin: nil)
            let with = try Self.outcome(template, input, row: row, sketch: sketch, runtime: runtime)
            if case .fail = without {} else { Issue.record("\(name): 除外なしで赤になるはず: \(without)") }
            #expect(with == .pass, "\(name): 除外ありで緑のはず: \(with)")
        }
    }

    /// 定期の検査で赤になった置き方 (#4366)。傾き 1/2 の辺が画素の中心から 0.006 画素以内を通り、真の被覆が 0.502〜0.506 の
    /// 画素に参照が 126/255 (0.494) を返した。mokume の内外は辺の座標からの計算と一致していた。縮めた先は seed から
    /// 作れないので、両方を値で与える。
    ///
    /// 「1/255 では赤」は、いまの CoreSVG の誤差に依る。OS の版を上げてここだけが赤になったら、描画でなく参照が変わった。
    @Test("辺が画素の中心のそばを通る置き方 (#4366) は、量子化の幅 1/255 だけを外すと赤・参照の誤差の幅を外すと緑")
    func edgeWithinTheReferenceErrorIsNotAMismatch() throws {
        let row = try CoverageTable.row(.svgPath, on: .triangles, comparing: .halfToneAndCentroid)
        let sketch = Loaded()
        let runtime = try SketchRuntime(sketch: sketch, gpu: RenderDevice())
        let axes = Self.axes(Self.pathTemplates.count)
        let inputs: [(name: String, values: [Double])] = [
            ("star-nonzero (縮める前・0.165)", [1.0, 68.82234876849473, 68.9701460582601, 0.8351173440796111, 242.5761355607306]),
            ("star-evenodd (縮めた先・0.224)", [0.0, 68.82, 68.97, 0.8351173440796111, 242.5761355607306]),
        ]
        for (name, values) in inputs {
            let input = ProbeInput(axes: axes, values: values)
            let template = Self.pathTemplates[Int(input["template"])]
            let narrow = try Self.outcome(
                template, input, row: row, sketch: sketch, runtime: runtime, tieMargin: 1.0 / 255)
            let with = try Self.outcome(template, input, row: row, sketch: sketch, runtime: runtime)
            if case .fail = narrow {} else { Issue.record("\(name): 1/255 では赤になるはず (参照の誤差が OS の版で変わった可能性): \(narrow)") }
            #expect(with == .pass, "\(name): 参照の誤差の幅で緑のはず: \(with)")
        }
    }

    /// 外す画素があっても、本当のずれは見つかる: 参照だけを横へ 0.3 画素動かすと、この置き方では、どの見本でも赤になる。
    /// 幅そのものを止めるのは `CoreSVGReferenceTests` の `ties` の検査で、ここではない。
    @Test("5/255 以内の画素を外しても、描く位置が 0.3 画素ずれた絵は赤になる (#4366)")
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
                template, input, row: row, sketch: sketch, runtime: runtime, shiftingReferenceBy: 0.3)
            if case .fail = shifted {} else { Issue.record("\(template.name): 0.3 画素のずれを見逃した: \(shifted)") }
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
