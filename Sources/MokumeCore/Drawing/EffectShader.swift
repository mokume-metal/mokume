// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import MokumeDiagnostics

/// 利用者が書いた効果。
///
/// 使い方は ``SketchPart/loadEffect(_:values:)`` にある。**平面・立体の塗りと同じ規約**で
/// 書ける — 前置きは自動で足され、書くのは `float4 effect(Pixel in, Values values)`
/// 1 本だけである。
public final class EffectShader {
    /// 断片・値・保存の拾い直しを持つ骨。**3 者で 1 つ** (``ShaderBox``)。
    private let box: ShaderBox

    /// この効果の名前。
    public let name: String
    /// いまのファイルの中身で差し替えられていなければ、その理由 (読めない・ビルドに失敗した)。
    ///
    /// **いま効いているシェーダとファイルが揃えば下りる** — 直してビルドできたときだけでなく、失敗した
    /// 後で、いま効いている中身へ戻して保存したときも下りる。同じ中身・同じ理由の失敗は、保存を
    /// 何度拾っても再ビルドせず、注意も 1 度しか出さない (#1830)。
    public var failure: String? { box.failure }
    /// 何度差し替わったか。**外から「届いたか」を待ち時間ではなく数で判定できる。**
    public var generation: Int { box.generation }

    /// いま通すパイプライン。差し替えに失敗しても**前のものが残る**。
    var state: any MTLRenderPipelineState { keptState.object }
    private var keptState: KeptForGPU<any MTLRenderPipelineState>
    var values: [String: ShaderValue] { box.values }
    var watcher: FileWatcher? { box.watcher }

    /// 断片の在処。保存を拾い直すのに使う。
    ///
    /// **公開しない。** 面に出せば外の語彙 (`URL`) が一覧に載るので、指し直したい需要が
    /// 出てから開ける ([ADR-0020] 決定 6・[ADR-0008])。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    /// [ADR-0008]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0008-mechanism-needs-demonstrated-harm.md
    var url: URL? { box.url }

    private let gpu: RenderDevice
    private let pipeline: EffectPipeline

    init(
        name: String, url: URL?, body: String, values: [String: ShaderValue],
        gpu: RenderDevice, pipeline: EffectPipeline
    ) throws(RenderFailure) {
        self.name = name
        self.gpu = gpu
        self.pipeline = pipeline
        self.box = ShaderBox(
            name: name, url: url, body: body, values: values,
            label: "effect", valuesHint: "the values you pass when making it")

        let library = try gpu.shaders.makeEffectLibrary(
            named: name, body: body, bodyName: box.bodyName, values: values)
        self.keptState = KeptForGPU(
            try pipeline.makeState(library: library, label: "mokume.effect.\(name)"), gpu: gpu)

        box.watch { [weak self] in self?.reload() }
    }

    /// いまの値を並べたもの。
    var packedValues: [Float] { box.packedValues }

    /// 描くために使われた (``ShaderBox/noteUsed()``)。
    func noteUsed() { box.noteUsed() }

    /// 渡す値を書き換える。
    ///
    /// **宣言していない名前は受け付けない** — シェーダはビルドするときに値の宣言ごと
    /// ビルドされるので、後から名前を増やすと再ビルドになる。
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

    /// 断片を読み直して組み直す。**読み直しと控えの更新は骨が持つ** (``ShaderBox/reload(inBackground:prepare:adopt:)``)。
    ///
    /// ウィンドウの経路では裏で組む (``Shader/reload()`` と同じ)。
    func reload() {
        box.reload(
            inBackground: gpu.shaderRebuildsRunInBackground,
            prepare: { (body: String) throws(RenderFailure) -> BuildJob<any MTLRenderPipelineState> in
                let library = try gpu.shaders.effectLibraryJob(
                    named: name, body: body, bodyName: box.bodyName, values: values)
                let state = pipeline.stateJob(label: "mokume.effect.\(name)")
                return BuildJob(
                    now: { () throws(RenderFailure) in try state.makeNow(library: library.runNow()) },
                    later: { () async throws(RenderFailure) in
                        try await state.make(library: library.run())
                    })
            },
            adopt: { rebuilt in
                // 入れ替えた古い状態は、投入済みのフレームが終わるまで包みが抱えさせる (``KeptForGPU``)
                keptState = KeptForGPU(rebuilt, gpu: gpu)
            })
    }
}
