// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 使い捨ての切り分けの版 (#2427)。環境変数 `HANG_VARIANT` で 1 つだけ選び、無ければ元の木と同じに振る舞う。
///
/// どの版も、描き切りの投入が終わるまで抱える物を足すだけで、投入の中身・順番・CPU の待ちは変えない。
/// 選んだ版を標準エラーへ 1 行で名乗る。知らない名前は止める (綴りの誤りで元の木を走らせない)。
nonisolated enum HangVariant: String {
    /// canvas の引数表だけ。
    case t1 = "T1"
    /// 拡大の段だけ。拡大が使う表と組を持つのは ``UpscaleStage`` でなく ``EffectPipeline`` なので、両方を抱える。
    case t2 = "T2"
    /// canvas ごと。
    case t3 = "T3"
    /// ``t2`` のうち、組み込みの効果の組 (`MTLRenderPipelineState`) だけ。
    case t4 = "T4"

    static let current: HangVariant? = {
        let name = ProcessInfo.processInfo.environment["HANG_VARIANT"] ?? ""
        FileHandle.standardError.write(Data("mokume-hang: variant [\(name)]\n".utf8))
        guard !name.isEmpty else { return nil }
        guard let variant = HangVariant(rawValue: name) else { fatalError("unknown HANG_VARIANT \(name)") }
        return variant
    }()

    /// 選んだ版が、`canvas` の描き切りの投入に抱えさせる物。描き切りのコマンドを組み終えた後で呼ぶ。
    ///
    /// `canvas` と ``EffectPipeline`` は土台を抱え返すが、環は投入の完了で土台の `held` から落ちたときに切れる。
    @MainActor static func kept(for canvas: Canvas) -> [AnyObject] {
        switch current {
        case nil: []
        case .t1: [canvas.argumentTable]
        case .t2: [canvas.effectPipelineStorage as AnyObject?, canvas.upscaleStage].compactMap { $0 }
        case .t3: [canvas]
        case .t4: canvas.effectPipelineStorage?.hangStates ?? []
        }
    }
}
