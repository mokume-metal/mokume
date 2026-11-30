// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// `static` を付けずに残したインスタンスの `var settings` を見つける (#4182)。
///
/// 設定は型から読む (`static var settings`)。インスタンスの `settings` は、説明の面に出さない要件として
/// `Sketch` に残してある。スケッチが自分で宣言していればその値が、していなければ既定の実装が型の値を返す。
/// **ここで読んだ値は比べるだけで、ウィンドウ・描画先・時計の組み立てには使わない。**
enum InstanceSettings {
    /// 比較の間だけ入る、ランタイムが型から読んだ設定。`Sketch` の既定の実装はこれをそのまま返す。
    ///
    /// 計算型の `static var settings` を読み直すと、読むたびに値が変わる設定では、インスタンスの `settings` を
    /// 書いていないスケッチでも比較が食い違う。
    static var comparing: SketchSettings?

    /// スケッチがインスタンスの `settings` に残した値。型の設定と同じなら (書いていないときも) `nil`。
    ///
    /// - Parameter declared: ランタイムが型から読んで、組み立てに使った設定。
    static func leftBehind(on sketch: any Sketch, declared: SketchSettings) -> SketchSettings? {
        comparing = declared
        defer { comparing = nil }
        let written = sketch.settings
        return written == declared ? nil : written
    }
}
