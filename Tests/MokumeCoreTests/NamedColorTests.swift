// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCore

/// 名前の付いた色 (`Color.red` など)。CSS 2.1 の 17 色を、CSS と同じ名前と値で持つ (#2595)。
@Suite("名前の付いた色")
struct NamedColorTests {
    /// CSS 2.1 の 17 色と、その sRGB の 0–255 の値 (CSS の仕様の値を書き写したもの)。
    nonisolated private static let css: [(name: String, color: Color, r: Int, g: Int, b: Int)] = [
        ("black", .black, 0, 0, 0), ("silver", .silver, 192, 192, 192),
        ("gray", .gray, 128, 128, 128), ("white", .white, 255, 255, 255),
        ("maroon", .maroon, 128, 0, 0), ("red", .red, 255, 0, 0),
        ("purple", .purple, 128, 0, 128), ("fuchsia", .fuchsia, 255, 0, 255),
        ("green", .green, 0, 128, 0), ("lime", .lime, 0, 255, 0),
        ("olive", .olive, 128, 128, 0), ("yellow", .yellow, 255, 255, 0),
        ("navy", .navy, 0, 0, 128), ("blue", .blue, 0, 0, 255),
        ("teal", .teal, 0, 128, 128), ("aqua", .aqua, 0, 255, 255),
        ("orange", .orange, 255, 165, 0),
    ]

    @Test("17 色すべてが、CSS の値で作った色とビットまで等しい")
    func everyNamedColorIsBitwiseTheColorOfItsCSSValue() {
        #expect(Self.css.count == 17)
        #expect(Set(Self.css.map(\.name)).count == 17)
        for entry in Self.css {
            let made = color(entry.r, entry.g, entry.b)
            #expect(
                entry.color.isBitwiseEqual(to: made),
                "\(entry.name): \(entry.color) は color(\(entry.r), \(entry.g), \(entry.b)) = \(made) と違う")
        }
        // 完了条件に挙げた 3 色を、書いた形のままでも見る
        #expect(Color.green.isBitwiseEqual(to: color(0, 128, 0)))
        #expect(Color.orange.isBitwiseEqual(to: color(255, 165, 0)))
        #expect(Color.white.isBitwiseEqual(to: color(255)))
    }

    /// 読み出しても CSS の値に戻る (sRGB の原色の値として持っている)。
    @Test("読み出しの red()・green()・blue() は CSS の値に戻り、不透明度は 255")
    func readingBackGivesTheCSSValues() {
        for entry in Self.css {
            #expect(abs(red(entry.color) - Float(entry.r)) < 0.01, "\(entry.name) の赤 \(red(entry.color))")
            #expect(abs(green(entry.color) - Float(entry.g)) < 0.01, "\(entry.name) の緑 \(green(entry.color))")
            #expect(abs(blue(entry.color) - Float(entry.b)) < 0.01, "\(entry.name) の青 \(blue(entry.color))")
            #expect(entry.color.alpha == 1, "\(entry.name) の不透明度 \(entry.color.alpha)")
        }
    }

    /// 17 色は互いに違う (同じ値を 2 つの名前に書き写さない)。
    @Test("17 色は互いに違う")
    func namedColorsAreDistinct() {
        #expect(Set(Self.css.map(\.color)).count == 17)
    }

    /// `.green` は CSS の暗い緑 (`#008000`) で、明るい緑は `.lime` である (SwiftUI の `.green` とは違う)。
    @Test("green は CSS の暗い緑で、明るい緑は lime")
    func greenIsCSSGreen() {
        #expect(Color.green != Color.lime)
        #expect(Color.green.premultipliedGreen < Color.lime.premultipliedGreen)
        #expect(abs(green(Color.green) - 128) < 0.01)
    }

    /// 隔離の外 (`nonisolated`) から読める。**この関数が組めることが検査である** — 名前の付いた色が
    /// main actor の隔離を持つと、読むところがコンパイルエラーになる。
    nonisolated private static func readOutsideTheMainActor() -> (Color, Rect, Color) {
        let tile = Rect(left: 24, top: 48, width: 40, height: 14, fill: .orange)
        return (Color.red, tile, .white)
    }

    @Test("main actor の外から読め、値型の fill に渡せる")
    func readableOutsideTheMainActor() async {
        let (red, tile, white) = await Task.detached { Self.readOutsideTheMainActor() }.value
        #expect(red == Color.red)
        #expect(tile.fill == Color.orange)
        #expect(white == Color.white)
    }

    @Test("値型の fill へ代入できる")
    func assignsToAShapeValuesFill() {
        var brick = Rect(left: 24, top: 48, width: 40, height: 14, fill: .orange)
        brick.fill = .navy
        #expect(brick.fill == Color.navy)
        var ball = Circle(x: 100, y: 100, radius: 40)
        ball.fill = .teal
        #expect(ball.fill == Color.teal)
    }

    /// 作例どおりの書き方が組める (`fill(.red); circle(100, 100, 40)`)。**組めることを見るだけで、
    /// 走らせない** — 描く経路の結果は既存の色の値の検査が見ている。
    @MainActor
    private static func spellingsCompile(_ sketch: some Sketch) {
        sketch.fill(.red)
        sketch.circle(100, 100, 40)
        sketch.stroke(.white)
        sketch.background(.black)
    }
}
