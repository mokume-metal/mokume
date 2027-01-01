// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 実行が実体をまだ作っていない間と、実体の `init` が投げた実行が持つ、何もしないスケッチ (#4183)。
///
/// 実体は実行を立てた後に、その文脈の中で作る (``SketchRuntime/adopt(_:)``)。`init` が投げた実行は、
/// 最初のフレームで ``RenderFailure/initFailed(reason:)`` を投げ、`setup()`・`draw()`・入力のコールバックを
/// このスケッチにも呼ばない。設定・つまみ・プラグインは持たない。
///
/// **`init` の最中は、実体の代理を務める** (#4417)。型の側の作る API が作ったものは代理を持ち主にし、実体ができたら、
/// 持ち主はその実体になる (``OwningSketch``)。
final class UnmadeSketch: Sketch {
    private weak var made: (any Sketch)?
    private(set) var isSettled = false

    /// 代理の先の実体。まだできていなければ代理自身。できた実体が消えていれば `nil`。
    var current: (any Sketch)? { isSettled ? made : self }

    /// 実体ができた。
    func settle(as sketch: any Sketch) {
        made = sketch
        isSettled = true
    }

    /// 実体の `init` が投げた。代理に戻る。
    func unsettle() {
        made = nil
        isSettled = false
    }

    func draw() {}
}
