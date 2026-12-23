// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal

/// 出力段を通した絵を、**面に描かずに**書き出すためのパイプライン。
///
/// [ADR-0024] 決定 6 が要求する「取り出す道」の本体である。画面へ差し出す経路
/// (``PresentPipeline``) と**同じシェーダのファイルを読む** — 明るさの曲線と
/// 伝達関数を 2 箇所に持つと、同じフレームなのに出口ごとに違う絵が出る。
///
/// 違いは書き先だけで、あちらは面 (線形の広い形式・帯と収まりを伴う) へ、
/// こちらは絵と同じ大きさの 8 bit のテクスチャへ書く。
///
/// [ADR-0024]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0024-extension-seams.md
// `isolated deinit` を持つ型は隔離を明示する。**理由は `RenderDevice` の冒頭が持つ**
// (release のテストビルドでは既定隔離が取り込み側から見失われる・#761)。
@MainActor final class OutputPass {
    /// 出力段を通した絵の画素の形式。
    ///
    /// **伝達関数は断片が掛けるので、`_srgb` の付かない形式を使う。** 付けると
    /// 土台がもう一度掛けて二重になる。量子化 ([ADR-0011] 決定 6) の段も断片が
    /// しきい値の表で決め、書き込みには段そのもの (k / 255) を渡す — 書き込みの丸めに
    /// 段を決めさせると、CPU の出力段と境目で 1 段ずれる ([#1762])。
    ///
    /// [#1762]: https://github.com/mokume-metal/mokume/issues/1762
    ///
    /// [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
    static let pixelFormat: MTLPixelFormat = .rgba8Unorm

    /// 1 画素あたりのバイト数 (4 成分 × 1 バイト)。
    static let bytesPerPixel = 4

    /// 読む元のテクスチャを渡す口の番号 (シェーダ側の `texture(0)`)。
    static let sourceTextureIndex = 0
    /// 明るさを写す段の設定を渡す口の番号 (シェーダ側の `buffer(0)`)。
    static let brightnessBufferIndex = 0
    /// 量子化のしきい値の表を渡す口の番号 (シェーダ側の `buffer(1)`)。
    static let thresholdsBufferIndex = 1
    /// 引数のテーブルに束ねられる置き場・面の数。上の口の番号はすべてこれより小さい
    /// (`ShaderInterfaceTests` が、入口の関数が宣言する番号と突き合わせる)。
    static let bufferBindCount = 2
    static let textureBindCount = 1

    var state: any MTLRenderPipelineState { keptState.object }
    var argumentTable: any MTL4ArgumentTable { keptArgumentTable.object }
    private let keptState: KeptForGPU<any MTLRenderPipelineState>
    private let keptArgumentTable: KeptForGPU<any MTL4ArgumentTable>
    /// 明るさを写す段の設定を置く領域。取り出すたびに書き換える。
    private let brightnessBuffer: any MTLBuffer
    /// 量子化のしきい値の表 (``OutputStage/quantizeThresholds``)。作るときに 1 度だけ書き、
    /// 以後は GPU が読むだけである。
    private let thresholdsBuffer: any MTLBuffer
    /// 死ぬときに置き場を退かせる先。
    private let gpu: RenderDevice

    init(gpu: RenderDevice) throws(RenderFailure) {
        self.gpu = gpu
        let library = try gpu.shaders.presentLibrary()

        let vertexFunction = MTL4LibraryFunctionDescriptor()
        vertexFunction.name = "presentVertexMain"
        vertexFunction.library = library

        let fragmentFunction = MTL4LibraryFunctionDescriptor()
        fragmentFunction.name = "presentEncodeFragmentMain"
        fragmentFunction.library = library

        let descriptor = MTL4RenderPipelineDescriptor()
        descriptor.label = "mokume.output.encode"
        descriptor.vertexFunctionDescriptor = vertexFunction
        descriptor.fragmentFunctionDescriptor = fragmentFunction
        descriptor.colorAttachments[0]!.pixelFormat = Self.pixelFormat

        let compiler = try gpu.shaders.compiler()
        do {
            keptState = KeptForGPU(try compiler.makeRenderPipelineState(descriptor: descriptor), gpu: gpu)
        } catch {
            throw .pipelineUnavailable(reason: error.localizedDescription)
        }

        // **投げうる準備を先に済ませ、置き場は最後に作る。** 置き場は作った時点で常駐の集合に
        // 入るが、init が途中で投げると `isolated deinit` は走らず、退かせる者がいなくなる
        // (``ImageInputPass`` と同じ順)
        let tableDescriptor = MTL4ArgumentTableDescriptor()
        tableDescriptor.label = "mokume.output.arguments"
        tableDescriptor.maxBufferBindCount = Self.bufferBindCount
        tableDescriptor.maxTextureBindCount = Self.textureBindCount
        do {
            keptArgumentTable = KeptForGPU(
                try gpu.device.makeArgumentTable(descriptor: tableDescriptor), gpu: gpu)
        } catch {
            throw .argumentTableUnavailable(reason: error.localizedDescription)
        }

        let thresholds = OutputStage.quantizeThresholds
        let brightnessBuffer = try gpu.makeReadableBuffer(byteCount: Brightness.byteCount)
        let thresholdsBuffer: any MTLBuffer
        do {
            thresholdsBuffer = try gpu.makeReadableBuffer(
                byteCount: thresholds.count * MemoryLayout<Float>.stride)
        } catch {
            gpu.retire(brightnessBuffer)
            throw error
        }
        // **まだどの投入にも載っていない置き場なので、待たずに書いてよい**
        thresholds.withUnsafeBytes { bytes in
            thresholdsBuffer.contents().copyMemory(
                from: bytes.baseAddress!, byteCount: bytes.count)
        }
        self.brightnessBuffer = brightnessBuffer
        self.thresholdsBuffer = thresholdsBuffer
        argumentTable.setAddress(thresholdsBuffer.gpuAddress, index: Self.thresholdsBufferIndex)
    }

    /// **明るさとしきい値の置き場を常駐から退かせる** ([#795])。
    ///
    /// [#795]: https://github.com/mokume-metal/mokume/issues/795
    isolated deinit {
        gpu.retire(brightnessBuffer)
        gpu.retire(thresholdsBuffer)
    }

    /// 読む元のテクスチャを差し替える。
    func setSource(_ texture: any MTLTexture) {
        argumentTable.setTexture(texture.gpuResourceID, index: Self.sourceTextureIndex)
    }

    /// 明るさを写す段の設定を差し替える。
    ///
    /// 並びを持っているのは ``Brightness/write(to:)`` である。画面へ差し出す経路と
    /// 同じ断片のファイルを読む以上、**組み立ての正本も 1 つでなければならない。**
    func setBrightness(_ brightness: Brightness) {
        brightness.write(to: brightnessBuffer.contents())
        argumentTable.setAddress(
            brightnessBuffer.gpuAddress, index: Self.brightnessBufferIndex)
    }
}
