// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 実行が実体をまだ作っていない間と、実体の `init` が投げた実行が持つ、何もしないスケッチ (#4183)。
///
/// 実体は実行を立てた後に、その文脈の中で作る (``SketchRuntime/adopt(_:)``)。`init` が投げた実行は、
/// 最初のフレームで ``RenderFailure/initFailed(reason:)`` を投げ、`setup()`・`draw()`・入力のコールバックを
/// このスケッチにも呼ばない。設定・つまみ・プラグインは持たない。
final class UnmadeSketch: Sketch {
    func draw() {}
}
