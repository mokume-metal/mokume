// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal

/// 描いた絵を表示できる面へ写すためのパイプライン。
///
/// 描画そのものには手を入れない — [ADR-0012] 決定 1 のとおり、画面表示は成果物の
/// テクスチャを受け取る経路の 1 つにすぎない。
///
/// [ADR-0012]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0012-view-layer.md
@MainActor final class PresentPipeline {
    /// 写す元のテクスチャを渡す口の番号 (シェーダ側の `texture(0)`)。
    static let sourceTextureIndex = 0
    /// 読み取り方を渡す口の番号 (シェーダ側の `sampler(0)`)。
    static let samplerIndex = 0
    /// 明るさを写す段の設定を渡す口の番号 (シェーダ側の `buffer(0)`)。
    static let brightnessBufferIndex = 0
    /// 引数のテーブルに束ねられる置き場・面・読み取り方の数。上の口の番号はすべて
    /// これより小さい (`ShaderInterfaceTests` が、入口の関数が宣言する番号と突き合わせる)。
    static let bufferBindCount = 1
    static let textureBindCount = 1
    static let samplerBindCount = 1

    var state: any MTLRenderPipelineState { keptState.object }
    var argumentTable: any MTL4ArgumentTable { keptArgumentTable.object }
    private let keptState: KeptForGPU<any MTLRenderPipelineState>
    private let keptArgumentTable: KeptForGPU<any MTL4ArgumentTable>
    private let sampler: KeptForGPU<any MTLSamplerState>

    /// 差し出しごとに書く置き場の環。
    ///
    /// **描き切りの環とは別に持つ。** 差し出しは描き切りとは別の投入で、しかも
    /// ``RenderDevice/commit(_:signalling:)`` は GPU の完了を待たない — 描き切りが
    /// 投入済みの全部を待っていた間はその待ちに守られていたが、待ちを環へ縮めた
    /// 時点で、次の差し出しが前の差し出しの読んでいる置き場を書き潰す ([#754] が
    /// 「深さを増やした瞬間に競合する」と名指しした潜在ハザード)。
    ///
    /// [#754]: https://github.com/mokume-metal/mokume/issues/754
    let ring: FrameRing
    /// 明るさを写す段の設定を置く領域。差し出しごとに書き換える。
    private let brightnessStorage: GrowableBuffer

    init(gpu: RenderDevice, pixelFormat: MTLPixelFormat) throws(RenderFailure) {
        let library = try gpu.shaders.presentLibrary()

        let vertexFunction = MTL4LibraryFunctionDescriptor()
        vertexFunction.name = "presentVertexMain"
        vertexFunction.library = library

        let fragmentFunction = MTL4LibraryFunctionDescriptor()
        fragmentFunction.name = "presentFragmentMain"
        fragmentFunction.library = library

        let descriptor = MTL4RenderPipelineDescriptor()
        descriptor.label = "mokume.present"
        descriptor.vertexFunctionDescriptor = vertexFunction
        descriptor.fragmentFunctionDescriptor = fragmentFunction
        descriptor.colorAttachments[0]!.pixelFormat = pixelFormat

        let compiler = try gpu.shaders.compiler()
        do {
            keptState = KeptForGPU(try compiler.makeRenderPipelineState(descriptor: descriptor), gpu: gpu)
        } catch {
            throw .pipelineUnavailable(reason: error.localizedDescription)
        }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        samplerDescriptor.supportArgumentBuffers = true
        guard let sampler = gpu.device.makeSamplerState(descriptor: samplerDescriptor) else {
            throw .samplerUnavailable
        }
        self.sampler = KeptForGPU(sampler, gpu: gpu)

        let ring = FrameRing(gpu: gpu)
        self.ring = ring
        brightnessStorage = GrowableBuffer(
            gpu: gpu, ring: ring, stride: Brightness.byteCount, minimumCapacity: 1,
            label: "mokume.present.brightness")

        let tableDescriptor = MTL4ArgumentTableDescriptor()
        tableDescriptor.label = "mokume.present.arguments"
        tableDescriptor.maxBufferBindCount = Self.bufferBindCount
        tableDescriptor.maxTextureBindCount = Self.textureBindCount
        tableDescriptor.maxSamplerStateBindCount = Self.samplerBindCount
        do {
            keptArgumentTable = KeptForGPU(
                try gpu.device.makeArgumentTable(descriptor: tableDescriptor), gpu: gpu)
        } catch {
            throw .argumentTableUnavailable(reason: error.localizedDescription)
        }
        argumentTable.setSamplerState(sampler.gpuResourceID, index: Self.samplerIndex)
    }

    /// 写す元のテクスチャを差し替える。
    func setSource(_ texture: any MTLTexture) {
        argumentTable.setTexture(texture.gpuResourceID, index: Self.sourceTextureIndex)
    }

    /// 明るさを写す段の設定を差し替える。**書く前に環を 1 つ進める。**
    ///
    /// 並びを持っているのは ``Brightness/write(to:)`` である — 折れ始める明るさまで
    /// 一緒に渡すのも含め、断片が読む形の正本はあちら 1 つ。
    func setBrightness(_ brightness: Brightness) throws(RenderFailure) {
        try ring.advance()
        let buffer = try brightnessStorage.buffer(holding: 1)
        brightness.write(to: buffer.contents())
        argumentTable.setAddress(buffer.gpuAddress, index: Self.brightnessBufferIndex)
    }

    /// 直前の投入を、いまのスロットを読む投入として覚える。**投入した直後に呼ぶ。**
    func noteSubmission() {
        ring.noteSubmission()
    }
}
