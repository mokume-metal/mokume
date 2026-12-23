// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import MokumeDiagnostics

/// 利用者が書いた計算。
///
/// 使い方は ``SketchPart/makeComputation(_:name:values:)`` にある。
// `Canvas` と同じ隔離で使う型なので隔離を明示する。**理由は `RenderDevice` の冒頭が
// 持つ** (release のテストビルドでは既定隔離が取り込み側から見失われる・#761)。
@MainActor public final class Computation {
    /// 断片・値・保存の拾い直しを持つ骨。**3 者で 1 つ** (``ShaderBox``)。
    private let box: ShaderBox

    /// この計算の名前。**シェーダの中のエントリポイント関数もこの名前**で書く。
    public let name: String
    /// いまのファイルの中身で差し替えられていなければ、その理由 (読めない・ビルドに失敗した)。
    ///
    /// **いま効いているシェーダとファイルが揃えば下りる** — 直してビルドできたときだけでなく、失敗した
    /// 後で、いま効いている中身へ戻して保存したときも下りる。同じ中身・同じ理由の失敗は、保存を
    /// 何度拾っても再ビルドせず、注意も 1 度しか出さない (#1830)。
    public var failure: String? { box.failure }
    /// 何度差し替わったか。**外から「届いたか」を待ち時間ではなく数で判定できる。**
    public var generation: Int { box.generation }

    /// いま走らせるパイプライン。差し替えに失敗しても**前のものが残る**。
    var state: any MTLComputePipelineState { keptState.object }
    private var keptState: KeptForGPU<any MTLComputePipelineState>
    /// いま効いている値。
    var values: [String: ShaderValue] { box.values }
    var watcher: FileWatcher? { box.watcher }
    /// いま効いている値を、断片へ渡す並びに詰めたもの。
    ///
    /// **GPU の置き場は持たない。** 頼み (``ComputeDispatch``) が積まれた時点でここを
    /// 写し、流す段で頼みごとの区画へ書く ([#932])。1 本の置き場を持って書き換えて
    /// いたときは、溜めた頼みが流す段で**最後の値だけ**を読んだので、同じ計算を値を
    /// 変えて 2 度頼むと後の値が両方に効いた。
    ///
    /// [#932]: https://github.com/mokume-metal/mokume/issues/932
    var packedValues: [Float] { box.packedValues }

    /// 描くために使われた (``ShaderBox/noteUsed()``)。
    func noteUsed() { box.noteUsed() }

    /// 断片の在処。保存を拾い直すのに使う。
    ///
    /// **公開しない。** 面に出せば外の語彙 (`URL`) が一覧に載るので、指し直したい
    /// 需要が出てから開ける ([ADR-0020] 決定 6・[ADR-0008])。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    /// [ADR-0008]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0008-mechanism-needs-demonstrated-harm.md
    var url: URL? { box.url }

    private let gpu: RenderDevice
    private let pipeline: ComputePipeline

    convenience init(
        name: String, url: URL?, body: String, values: [String: ShaderValue],
        gpu: RenderDevice, pipeline: ComputePipeline
    ) throws(RenderFailure) {
        try self.init(
            name: name, url: url, body: body, values: values,
            library: gpu.shaders.makeComputeLibrary(
                named: name, body: body, bodyName: ShaderSource.bodyName(name, url: url),
                values: values),
            gpu: gpu, pipeline: pipeline)
    }

    /// 組んであるライブラリから作る。**`body` はそのライブラリの原文である。**
    ///
    /// 同じ原文から入口を何本も取り出すとき (``Canvas/makeParticles(count:)``) に使う。
    /// 入口ごとに組むと、同じ原文を入口の数だけ組むことになる
    /// ([#728](https://github.com/mokume-metal/mokume/issues/728))。
    init(
        name: String, url: URL?, body: String, values: [String: ShaderValue],
        library: any MTLLibrary, gpu: RenderDevice, pipeline: ComputePipeline
    ) throws(RenderFailure) {
        self.name = name
        self.gpu = gpu
        self.pipeline = pipeline
        self.box = ShaderBox(
            name: name, url: url, body: body, values: values,
            label: "computation", valuesHint: "the values you pass when making it")

        self.keptState = KeptForGPU(
            try pipeline.makeState(
                library: library, functionName: name, label: "mokume.computation.\(name)",
                bodyName: box.bodyName),
            gpu: gpu)
        box.watch { [weak self] in self?.reload() }
    }

    /// 渡す値を書き換える。
    ///
    /// **宣言していない名前は受け付けない** — シェーダはビルドするときに値の宣言ごと
    /// ビルドされるので、後から名前を増やすと再ビルドになる。増やすかどうかは作るときに決める。
    ///
    /// **効くのは、この後に頼んだ計算からである。** 既に頼んである計算は積まれた時点の
    /// 値を持っているので、ここでの書き換えに引きずられない ([#932])。
    ///
    /// [#932]: https://github.com/mokume-metal/mokume/issues/932
    public func set(_ name: String, _ value: ShaderValue) {
        box.assign(name, value)
    }

    /// 渡す値を、Swift の値のまま書き換える (``ShaderValueConvertible``)。
    ///
    /// `Float`・`Int`・`Double` の変数も、`Vector2`・`Vector3`・`Color`・`Bool`・`Transform` も
    /// 包まずに渡せる。宣言と違う型の値は警告して拒否する。
    public func set(_ name: String, _ value: some ShaderValueConvertible) {
        set(name, value.shaderValue)
    }

    // MARK: - 差し替え

    /// 断片を読み直して組み直す。**読み直しと控えの更新は骨が持つ** (``ShaderBox/reload(inBackground:prepare:adopt:)``)。
    ///
    /// ウィンドウの経路では裏で組む (``Shader/reload()`` と同じ)。
    func reload() {
        box.reload(
            inBackground: gpu.shaderRebuildsRunInBackground,
            prepare: { (body: String) throws(RenderFailure) -> BuildJob<any MTLComputePipelineState> in
                let library = try gpu.shaders.computeLibraryJob(
                    named: name, body: body, bodyName: box.bodyName, values: values)
                let state = pipeline.stateJob(
                    functionName: name, label: "mokume.computation.\(name)", bodyName: box.bodyName)
                return BuildJob(
                    now: { () throws(RenderFailure) in try state.makeNow(library: library.runNow()) },
                    later: { () async throws(RenderFailure) in
                        try await state.make(library: library.run())
                    })
            },
            adopt: { rebuilt in
                // 入れ替えた古い状態は、投入済みの計算が終わるまで包みが抱えさせる (``KeptForGPU``)
                keptState = KeptForGPU(rebuilt, gpu: gpu)
            })
    }
}
