// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// 名前の付いた色。値は `color(r, g, b)` を呼んで作るので、0–255 の口で作った色とビットまで等しい。
// 名前と値は CSS の正本のままにする — 後で文字列の色名 (ADR-0033 決定 7) を足したとき、`.red` と
// `"red"` が同じ色になるように。SVG の読みが持つ 148 色の表 (`SVGFile.namedColors`) は別物で、
// こちらに寄せない (公開の値は CSS 2.1 の 17 色に限る)。

/// 名前の付いた色。
///
/// CSS 2.1 の 17 色を、**CSS と同じ名前と値** (sRGB の 0–255) で持つ。`.orange` は `color(255, 165, 0)` と
/// 同じ色である。色の値を受ける所ならどこにでも渡せる:
///
/// ```swift
/// fill(.red)
/// circle(100, 100, 40)
///
/// var brick = Rect(left: 24, top: 48, width: 40, height: 14, fill: .orange)
/// brick.fill = .navy
/// ```
///
/// **`.green` は CSS の暗い緑 (`#008000`) で、明るい緑は `.lime` である。** SwiftUI の `.green` とは違い、
/// p5.js の `fill('green')` と同じ色になる。灰色は `.gray` と綴る (`grey` は持たない)。
///
/// どれも不透明で、隔離の外 (`nonisolated` な関数や別のスレッド) から読める。ほかの名前の色は
/// ``color(hex:)`` か ``color(_:_:_:_:)`` で作る。
extension Color {
    /// CSS の `black` (`#000000`)。`color(0, 0, 0)` と同じ色。
    public nonisolated static let black = color(0, 0, 0)
    /// CSS の `silver` (`#c0c0c0`)。`color(192, 192, 192)` と同じ色。
    public nonisolated static let silver = color(192, 192, 192)
    /// CSS の `gray` (`#808080`)。`color(128, 128, 128)` と同じ色。
    public nonisolated static let gray = color(128, 128, 128)
    /// CSS の `white` (`#ffffff`)。`color(255, 255, 255)` と同じ色。
    public nonisolated static let white = color(255, 255, 255)
    /// CSS の `maroon` (`#800000`)。`color(128, 0, 0)` と同じ色。
    public nonisolated static let maroon = color(128, 0, 0)
    /// CSS の `red` (`#ff0000`)。`color(255, 0, 0)` と同じ色。
    ///
    /// 色の値の赤の成分は ``premultipliedRed`` (作業空間の値) か ``red(_:)`` (sRGB の 0–255) で読む。
    public nonisolated static let red = color(255, 0, 0)
    /// CSS の `purple` (`#800080`)。`color(128, 0, 128)` と同じ色。
    public nonisolated static let purple = color(128, 0, 128)
    /// CSS の `fuchsia` (`#ff00ff`)。`color(255, 0, 255)` と同じ色。
    public nonisolated static let fuchsia = color(255, 0, 255)
    /// CSS の `green` (`#008000`)。`color(0, 128, 0)` と同じ色。
    ///
    /// **暗い緑である。** 明るい緑 (`#00ff00`) は ``lime``。色の値の緑の成分は ``premultipliedGreen``
    /// (作業空間の値) か ``green(_:)`` (sRGB の 0–255) で読む。
    public nonisolated static let green = color(0, 128, 0)
    /// CSS の `lime` (`#00ff00`)。`color(0, 255, 0)` と同じ色。
    public nonisolated static let lime = color(0, 255, 0)
    /// CSS の `olive` (`#808000`)。`color(128, 128, 0)` と同じ色。
    public nonisolated static let olive = color(128, 128, 0)
    /// CSS の `yellow` (`#ffff00`)。`color(255, 255, 0)` と同じ色。
    public nonisolated static let yellow = color(255, 255, 0)
    /// CSS の `navy` (`#000080`)。`color(0, 0, 128)` と同じ色。
    public nonisolated static let navy = color(0, 0, 128)
    /// CSS の `blue` (`#0000ff`)。`color(0, 0, 255)` と同じ色。
    ///
    /// 色の値の青の成分は ``premultipliedBlue`` (作業空間の値) か ``blue(_:)`` (sRGB の 0–255) で読む。
    public nonisolated static let blue = color(0, 0, 255)
    /// CSS の `teal` (`#008080`)。`color(0, 128, 128)` と同じ色。
    public nonisolated static let teal = color(0, 128, 128)
    /// CSS の `aqua` (`#00ffff`)。`color(0, 255, 255)` と同じ色。
    public nonisolated static let aqua = color(0, 255, 255)
    /// CSS の `orange` (`#ffa500`)。`color(255, 165, 0)` と同じ色。
    public nonisolated static let orange = color(255, 165, 0)
}
