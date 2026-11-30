// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import SwiftUI
import Testing

@testable import MokumeCore
@testable import MokumeMac
@testable import mokume
@testable import MokumeCoreTestSupport

/// 同じ 1 つの値が、3 つの入口 (ウィンドウ・面・保存) から往復すること。
///
/// 入口ごとの往復は `ParameterKnobTests` / `ParameterExchangeTests` /
/// `ParameterStoreTests` がそれぞれ見ている。**ここが見るのは 3 つをまたぐ側**である
/// ([#517](https://github.com/mokume-metal/mokume/issues/517) 出口条件 1) — ウィンドウで動かした
/// 値が面から読め、面から書いた値がウィンドウに出て、どちらで動かしても次の起動で戻ること。
///
/// これが成り立つのは値の実体が 1 つしかないから ([ADR-0013] 決定 3) で、いまは
/// 入口ごとの検査がどれも「同じ ``ParamBox`` を読んでいる」ことを前提にしている。
/// **前提が崩れても入口ごとの検査は緑のまま**なので、崩れたら落ちる検査をここに置く。
///
/// [ADR-0013]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0013-parameter-model.md
@Suite("同じ 1 つの値が、3 つの入口から往復する")
@MainActor
struct ParameterRoundTripTests {
    final class Knobbed: Sketch {
        @Param(0...200) var radius: Double = 80
        @Param(choices: ["circle", "square"]) var shape: String = "circle"
    }

    // MARK: - 置き場と起動

    /// 3 つの入口が指す置き場。**やりとりの区画と保存は別の場所** (ADR-0030 決定 6)。
    struct Workspace {
        let facet: URL
        let saved: URL
    }

    /// 1 回の起動。ウィンドウ・面・保存は、どれもこの 1 つのスケッチを指す。
    struct Run {
        let sketch: Knobbed
        let store: ParamStore
        let surface: ParamSurface
    }

    private func makeWorkspace() throws -> Workspace {
        let root = TestScratch.path("mokume-round-trip", isDirectory: true)
        let facet = root.appendingPathComponent("params", isDirectory: true)
        try FileManager.default.createDirectory(at: facet, withIntermediateDirectories: true)
        return Workspace(facet: facet, saved: root.appendingPathComponent("params.json"))
    }

    /// 起動する。保存から戻し、面を開く — 実際の起動と同じ順である。
    ///
    /// **面には保存を渡す。** 外からの書き込みが待たずに保存されるのは、この結びによる
    /// (ADR-0030 決定 6)。
    private func launch(in workspace: Workspace) -> Run {
        let sketch = Knobbed()
        let registry = ParamRegistry(of: sketch)
        let store = ParamStore(registry: registry, at: workspace.saved)
        let surface = ParamSurface(directory: workspace.facet, registry: registry, store: store)
        surface.start(after: store.restore())
        return Run(sketch: sketch, store: store, surface: surface)
    }

    // MARK: - ウィンドウの入口

    private func knob(_ run: Run, _ name: String) throws -> any DeclaredParam {
        try #require(ParamCatalog.indexed(from: run.sketch).first { $0.name == name }).box
    }

    /// ウィンドウのつまみを引く。**ウィンドウが値を書く口をそのまま通す** — ``DeclaredParam/write(_:)``
    /// を直に呼ぶと、ウィンドウが写しを持ち始めても気づけない。
    private func turn(_ run: Run, _ name: String, to value: Double) throws {
        let box = try knob(run, name)
        KnobBinding.number(box, box.declaration.value).wrappedValue = value
    }

    /// ウィンドウで候補を選ぶ。
    private func choose(_ run: Run, _ name: String, _ text: String) throws {
        let box = try knob(run, name)
        KnobBinding.text(box).wrappedValue = text
    }

    /// ウィンドウに出る文字。行が描くのと同じ組み立てを通して読む。
    private func shown(_ run: Run, _ name: String) throws -> String {
        KnobText.value(of: try knob(run, name).declaration.value)
    }

    /// つまみを掴む。**掴んだ後に外から値が変われば、掴んだ口はその値を返す** —
    /// 口が値を持たず、読むたびに正典を読み直すからである。写しを持てばここが古い値を
    /// 返し続ける。
    private func grip(_ run: Run, _ name: String) throws -> Binding<Double> {
        let box = try knob(run, name)
        return KnobBinding.number(box, box.declaration.value)
    }

    // MARK: - 面の入口

    private func write(request: String, to workspace: Workspace) throws {
        try request.write(
            to: workspace.facet.appendingPathComponent("request.json"),
            atomically: true, encoding: .utf8)
    }

    private func report(from workspace: Workspace) throws -> [String: Any] {
        let data = try Data(
            contentsOf: workspace.facet.appendingPathComponent("report.json"))
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    private func params(in report: [String: Any]) -> [String: [String: Any]] {
        let entries = report["params"] as? [[String: Any]] ?? []
        return Dictionary(uniqueKeysWithValues: entries.map { ($0["name"] as? String ?? "", $0) })
    }

    /// 静かになるまで進める (ウィンドウで動かした値が書かれるのは、手が止まってから)。
    private func settle(_ store: ParamStore) async {
        await Task.yield()
        for _ in 0...ParamStore.quietFrames { store.tick() }
    }

    // MARK: - 往復

    @Test("ウィンドウで動かした値が、面の応答から読める")
    func theWindowReachesTheFacet() async throws {
        let workspace = try makeWorkspace()
        let run = launch(in: workspace)
        let first = try #require(try report(from: workspace)["revision"] as? Int)

        try turn(run, "radius", to: 120)
        try choose(run, "shape", "square")
        // 譲るループ (ウィンドウ) の形で回す。知らせは譲らなくても届く (#1704)
        await Task.yield()
        run.surface.drain()

        let report = try report(from: workspace)
        let values = params(in: report)
        #expect(values["radius"]?["value"] as? Double == 120)
        #expect(values["shape"]?["value"] as? String == "square")
        // 内容が変われば番号も進む (ADR-0030 決定 2)
        #expect((report["revision"] as? Int ?? 0) > first)
    }

    @Test("面から書いた値が、ウィンドウに出る")
    func theFacetReachesTheWindow() throws {
        let workspace = try makeWorkspace()
        let run = launch(in: workspace)
        // **書かれる前に掴んでおく。** 掴んだ後に正典が動くことを見たいので、
        // 書き込みの後に作り直しては口が値を持っているかどうかが分からない
        let dial = try grip(run, "radius")

        try write(
            request: """
                {"id":"r1","values":[
                  {"name":"radius","type":"float","value":45.5},
                  {"name":"shape","type":"string","value":"square"}
                ]}
                """, to: workspace)
        run.surface.drain()

        // ウィンドウが読むのは正典そのもの。写しを持てば、ここが古い値のまま残る
        #expect(try shown(run, "radius") == "45.50")
        #expect(try shown(run, "shape") == "square")
        #expect(dial.wrappedValue == 45.5, "ウィンドウのつまみが正典を読み直していない")
    }

    @Test("どちらの入口で動かしても、次の起動で戻る")
    func bothEntrancesSurviveARestart() async throws {
        let workspace = try makeWorkspace()
        let first = launch(in: workspace)

        // ウィンドウで動かす — 手が止まってから 1 回書かれる
        try turn(first, "radius", to: 120)
        await settle(first.store)
        // 面から書く — 書いた側が反映を見に来るので、待たずにその場で書かれる
        try write(
            request: """
                {"id":"r1","values":[{"name":"shape","type":"string","value":"square"}]}
                """, to: workspace)
        first.surface.drain()

        // 次の起動。置き場を指すだけで、両方の入口で動かした値が戻っている
        let second = launch(in: workspace)
        #expect(second.sketch.radius == 120)
        #expect(second.sketch.shape == "square")
        // 戻った値は、ウィンドウからも面からも同じに読める
        #expect(try shown(second, "radius") == "120.00")
        #expect(try shown(second, "shape") == "square")
        let values = params(in: try report(from: workspace))
        #expect(values["radius"]?["value"] as? Double == 120)
        #expect(values["shape"]?["value"] as? String == "square")
    }

    // MARK: - 起動をまたいだ要求 (#1143)

    /// 面から書いた要求は、応えた後もファイルとして残る。次の起動がそれを当て直すと、
    /// **その後にウィンドウで動かした値が黙って戻される**。
    @Test("面から書いた後にウィンドウで動かした値が、次の起動で古い書き込みに戻されない")
    func anOldWriteDoesNotUndoALaterTurn() async throws {
        let workspace = try makeWorkspace()
        let first = launch(in: workspace)
        try write(
            request: #"{"id":"r1","values":[{"name":"radius","type":"float","value":45.5}]}"#,
            to: workspace)
        first.surface.drain()
        try turn(first, "radius", to: 120)
        await settle(first.store)

        let second = launch(in: workspace)
        #expect(second.sketch.radius == 120)
        second.surface.drain()
        #expect(second.sketch.radius == 120, "応えた書き込みが、次の起動でもう一度当たっている")
    }

    /// 見張りは切り替えの瞬間だけ 2 世代を重ねる ([#1150](https://github.com/mokume-metal/mokume/pull/1150))。
    /// 次の世代は既に保存から値を戻しているので、その後に前の世代が応えた書き込みは
    /// **次の世代の値に入っていない**。「前の世代が応えた」を理由に見送ると、画面に残る
    /// 世代からその書き込みが落ちる。
    @Test("既に作られた次の世代にも、前の世代が後から応えた書き込みは当たる")
    func aWriteTheOutgoingGenerationAnswersStillReachesTheIncoming() throws {
        let workspace = try makeWorkspace()
        let outgoing = launch(in: workspace)
        let incoming = launch(in: workspace)
        try write(
            request: #"{"id":"r2","values":[{"name":"radius","type":"float","value":150}]}"#,
            to: workspace)

        outgoing.surface.drain()
        #expect(outgoing.sketch.radius == 150)
        incoming.surface.drain()
        #expect(incoming.sketch.radius == 150, "戻した値に入っていない書き込みを見送っている")
    }

    /// 区画に応えるのは権利を持つ 1 プロセスだけになった (#1162) が、**つまみは引き継いだ
    /// 時点で応答を読み直さない** — 読み直すと、前の世代が応えた書き込みを「応えた」として
    /// 見送り、上の検査が守る性質が別のプロセスの間でだけ壊れる。
    @Test("別のプロセスの前の世代が応えた書き込みも、引き継いだ次の世代に当たる")
    func aWriteAnsweredByAnOutgoingProcessReachesTheIncomingAfterHandover() throws {
        let workspace = try makeWorkspace()
        let outgoing = try OtherGenerationFixture(holding: workspace.facet)
        let incoming = launch(in: workspace)
        try write(
            request: #"{"id":"r3","values":[{"name":"radius","type":"float","value":170}]}"#,
            to: workspace)
        // 前の世代が応えた (応答だけが区画に残る)
        try Data(#"{"id":"r3"}"#.utf8).write(to: WorkDirectory.reportURL(under: workspace.facet))

        incoming.surface.drain()
        #expect(incoming.sketch.radius == 80, "前の世代が居る間に、次の世代にも書き込みが当たっている")

        outgoing.leave()
        incoming.surface.drain()
        #expect(incoming.sketch.radius == 170, "前の世代が応えた書き込みを、引き継いだ世代が見送っている")
    }
}
