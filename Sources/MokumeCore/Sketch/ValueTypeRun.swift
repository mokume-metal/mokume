// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// スケッチの実体を知らない値の型 (``Countdown`` と、`MokumeGame` の `Camera2D`・`ArcadeBody`) が、走っている実行を読む口。
///
/// 値の型は ``SketchPart`` を名乗らない (名乗ると描く語彙まで生える) ので、呼んだスケッチを引けない。フレームの外では、
/// 映しているスケッチがちょうど 1 つのときだけ読める (``activeRun(for:from:)``)。読めなければ、利用者が呼んだ口の名前
/// `call` で 1 度だけ警告する (``OutsideRun/Use/readFromValue(returning:)``・#4228)。
@MainActor
package enum ValueTypeRun {
    /// 走っている実行。引けなければ警告して `nil`。`value` は、代わりに使う値の人が読む綴り。
    static func runtime(calledAs call: String, using value: String) -> SketchRuntime? {
        guard let runtime = activeRun(for: .read) else {
            OutsideRun.log.warn(call, .readFromValue(returning: value))
            return nil
        }
        return runtime
    }

    /// ``SketchPart/width`` と同じ画面の幅。引けなければ 0。
    package static func width(calledAs call: String) -> Float {
        runtime(calledAs: call, using: "a width of 0")?.activeCanvas.width ?? 0
    }

    /// ``SketchPart/deltaTime`` と同じ刻み (秒)。引けなければ 0。
    package static func deltaTime(calledAs call: String) -> Float {
        runtime(calledAs: call, using: "a time step of 0")?.deltaTime ?? 0
    }
}
