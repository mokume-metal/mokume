// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import MokumeCore

/// 色の値の成分の名前 (`premultipliedRed` など) と、保存した値の形が変わらないこと (#2756)。
///
/// 成分を外から書き換えられないことは、キーパスが `WritableKeyPath` に組まれないことで見る。書き換えの文
/// (`veil.alpha = 0.3`) は組み上がらないので検査に書けないが、キーパスの型は同じ「外から書けるか」で決まる。
@Suite("色の値の成分の名前")
nonisolated struct ColorComponentNamesTests {
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    /// 4 成分とも、外から書き換えられない。`public var` に戻すと、`WritableKeyPath` の多重定義が
    /// 選ばれて赤くなる。
    @Test("成分と不透明度は読むだけで、書き換えの口を持たない")
    func componentsAreReadOnly() {
        #expect(!Self.isWritable(\Color.premultipliedRed))
        #expect(!Self.isWritable(\Color.premultipliedGreen))
        #expect(!Self.isWritable(\Color.premultipliedBlue))
        #expect(!Self.isWritable(\Color.alpha))
        // 対照: 外から書ける値型のプロパティは書ける側に組まれる (多重定義の選びが効いていること)
        #expect(Self.isWritable(\Rect.fill))
    }

    private static func isWritable<Root, Value>(_ path: WritableKeyPath<Root, Value>) -> Bool { true }
    private static func isWritable<Root, Value>(_ path: KeyPath<Root, Value>) -> Bool { false }

    @Test("成分の名前は、アルファを掛けた線形の値を読み、不透明度は掛けない")
    func namesReadThePremultipliedValues() {
        // 乗算前の (1, 0.5, 0)・不透明度 0.5 は、乗算済みの (0.5, 0.25, 0)・不透明度 0.5 になる
        let half = Color(straightRed: 1, green: 0.5, blue: 0, alpha: 0.5)
        #expect(half.premultipliedRed == 0.5)
        #expect(half.premultipliedGreen == 0.25)
        #expect(half.premultipliedBlue == 0)
        #expect(half.alpha == 0.5)
        // 乗算済みの口は締めず、渡した値のままを読む
        let raw = Color(premultipliedRed: 2, green: -1, blue: 0.5, alpha: 1.5)
        #expect(raw.premultipliedRed == 2 && raw.premultipliedGreen == -1)
        #expect(raw.premultipliedBlue == 0.5 && raw.alpha == 1.5)
    }

    /// 移行の対応表 (`changelog.d/color-components-read-only.breaking.md`) の、不透明度を変える 2 通り。
    /// **掛ける**口と**置き換える**書き方は、半透明の色では別の値になる。
    @Test("不透明度を変える 2 通り: 掛けるのは color(c, a)・置き換えるのは読み直して作り直す")
    func changingTheOpacityMultipliesOrReplaces() {
        let opaque = color(255, 255, 255)
        let half = color(255, 255, 255, 128)
        // 不透明な色は、どちらも同じ (0.3 × 255 の不透明度)
        for result in [
            color(opaque, 0.3 * 255),
            color(red(opaque), green(opaque), blue(opaque), 0.3 * 255),
        ] {
            #expect(abs(result.alpha255 - 0.3 * 255) < 0.1, "\(result.alpha255)")
        }
        // 半透明の色では、掛けると 128 × 0.3 になり、置き換えると 0.3 × 255 になる
        let multiplied = color(half, 0.3 * 255)
        let replaced = color(red(half), green(half), blue(half), 0.3 * 255)
        #expect(abs(multiplied.alpha255 - 128 * 0.3) < 0.1, "\(multiplied.alpha255)")
        #expect(abs(replaced.alpha255 - 0.3 * 255) < 0.1, "\(replaced.alpha255)")
        // 置き換えても、色みは動かない (乗算していない値は同じ)
        #expect(abs(red(replaced) - 255) < 0.5 && abs(green(replaced) - 255) < 0.5)
    }

    /// 改名前の形で保存した JSON が読め、保存し直しても値が変わらない。
    @Test("キーが red・green・blue・alpha の JSON を読み、同じキーで書き出す")
    func legacyKeysStillRoundTrip() throws {
        let json = Data(#"{"red":0.5,"green":0,"blue":0.25,"alpha":0.5}"#.utf8)
        let color = try decoder.decode(Color.self, from: json)
        #expect(color.premultipliedRed == 0.5)
        #expect(color.premultipliedGreen == 0)
        #expect(color.premultipliedBlue == 0.25)
        #expect(color.alpha == 0.5)
        let written = try #require(
            JSONSerialization.jsonObject(with: encoder.encode(color)) as? [String: Double])
        #expect(written == ["red": 0.5, "green": 0, "blue": 0.25, "alpha": 0.5])
        #expect(try decoder.decode(Color.self, from: encoder.encode(color)) == color)
    }

    @Test("改名前の形で保存した Rect の fill を読み、同じキーで書き戻す")
    func legacyRectFillStillRoundTrips() throws {
        let json = Data(
            #"{"left":4,"top":5,"width":6,"height":7,"fill":{"red":0.5,"green":0,"blue":0,"alpha":0.5}}"#.utf8)
        let rect = try decoder.decode(Rect.self, from: json)
        let fill = try #require(rect.fill)
        #expect(fill.premultipliedRed == 0.5 && fill.alpha == 0.5)
        let written = try #require(
            JSONSerialization.jsonObject(with: encoder.encode(rect)) as? [String: Any])
        let writtenFill = try #require(written["fill"] as? [String: Double])
        #expect(writtenFill == ["red": 0.5, "green": 0, "blue": 0, "alpha": 0.5])
        #expect(try decoder.decode(Rect.self, from: encoder.encode(rect)) == rect)
    }

    @Test("Circle の fill も、改名前と同じキーで書き、読み直しても変わらない")
    func circleFillKeepsItsKeys() throws {
        let fill = Color(straightRed: 0.9, green: 0.3, blue: 0.3, alpha: 0.5)
        let circle = Circle(x: 1.5, y: -2, radius: 3, fill: fill)
        let written = try #require(
            JSONSerialization.jsonObject(with: encoder.encode(circle)) as? [String: Any])
        let keys = try #require(written["fill"] as? [String: Double]).keys.sorted()
        #expect(keys == ["alpha", "blue", "green", "red"])
        #expect(try decoder.decode(Circle.self, from: encoder.encode(circle)) == circle)
    }

    /// 失敗系: 新しい名前のキーは受けない (保存する形は `red` のまま)。キーが欠けていれば読めない。
    @Test("新しい名前をキーにした JSON と、キーが欠けた JSON は読めない")
    func newNamesAreNotKeys() {
        let renamed = Data(
            #"{"premultipliedRed":0.5,"premultipliedGreen":0,"premultipliedBlue":0,"alpha":1}"#.utf8)
        #expect(throws: DecodingError.self) { try decoder.decode(Color.self, from: renamed) }
        let missing = Data(#"{"red":0.5,"green":0,"alpha":1}"#.utf8)
        #expect(throws: DecodingError.self) { try decoder.decode(Color.self, from: missing) }
    }
}
