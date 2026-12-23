// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// `@MainActor` を明示する理由は ``RenderDevice`` の冒頭と同じ (`isolated deinit` を持つ型は隔離を明示する)。

/// GPU が使う物のうち、**常駐の集合に入れていないもの** — 引数表・パイプラインの状態・サンプラー・memoryless の
/// テクスチャ — の持ち主。手放した時点までに投入した仕事が終わるまで、中身を ``RenderDevice`` へ預ける。
///
/// この世代のコマンドは使う相手を保持しない。バッファとテクスチャは常駐の集合が抱え、持ち主が `deinit` で
/// ``RenderDevice/retire(_:)`` を呼ぶが、集合に入れていない物には抱える者がいない。持ち主の `deinit` に書き並べると、
/// 物を足したときに書き忘れるので、物のほうを包む。差し替えも手放すのと同じなので、包みごと代入すれば足りる。
///
/// **``RenderDevice`` 自身が持つ物は包まない。** 包みは土台を抱え返すので環になる。土台は `deinit` で投入済みの仕事を
/// 待ち、期限を越えても終わらなければ、持っている物を ``CommandQueueGate`` へ渡して残す。
@MainActor final class KeptForGPU<Object> {
    let object: Object
    private let gpu: RenderDevice

    init(_ object: Object, gpu: RenderDevice) {
        self.object = object
        self.gpu = gpu
    }

    isolated deinit {
        let skips = HangVariant.current == .off
        HangProbe.release(unfinished: gpu.hangAwaitsSubmittedWork, skipped: skips)
        // 切り分け (#4349) の OFF は、ここの預けだけを飛ばす
        if skips { return }
        gpu.holdUntilSubmittedWorkFinishes([object as AnyObject])
    }
}
