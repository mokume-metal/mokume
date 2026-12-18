// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCore

/// 不透明度の 2 つの読み出し — 割合の `c.alpha` と 255 尺度の `c.alpha255` — と、非推奨にした
/// `alpha(_:)` の戻り値が変わらないこと (#2756)。
@Suite("不透明度の 2 つの読み出し")
nonisolated struct ColorOpacityReadingTests {
    @Test("color(255, 0, 0, 128) の alpha は 128 / 255、alpha255 は 128")
    func halfTransparentRed() {
        let c = color(255, 0, 0, 128)
        #expect(c.alpha == Float(128) / 255)
        #expect(abs(c.alpha - 0.502) < 0.001)
        #expect(c.alpha255 == 128)
    }

    @Test("0–255 で書いた不透明度は、alpha255 で書いたとおりに読める")
    func everyWrittenOpacityReadsBack() {
        for written in 0...255 {
            #expect(color(0, 0, 0, written).alpha255 == Float(written), "\(written)")
        }
    }

    /// 255 は尺度で、バイトへの丸めではない。
    @Test("alpha255 は丸めない: 割合 0.5 なら 127.5")
    func alpha255DoesNotRound() {
        #expect(Color.display(red: 1, green: 1, blue: 1, alpha: 0.5).alpha255 == 127.5)
        #expect(color(0, 0, 0, 100.25).alpha255 == 100.25)
    }

    /// 締めるのは書く側で、読む側は持っている値をそのまま 255 倍する。
    @Test("範囲の外: 書く口が締めた値を読み、乗算済みの口で持たせた値は締めずに読む")
    func outOfRange() {
        #expect(color(0, 0, 0, 400).alpha255 == 255)
        #expect(color(0, 0, 0, -100).alpha255 == 0)
        #expect(Color(premultipliedRed: 0, green: 0, blue: 0, alpha: 1.5).alpha255 == 382.5)
        #expect(Color(premultipliedRed: 0, green: 0, blue: 0, alpha: -0.5).alpha255 == -127.5)
    }

    @Test("数でない値・無限は 0 を返し、割合の alpha は持っている値のまま")
    func nonFinite() {
        for opacity in [Float.nan, .infinity, -.infinity] {
            let c = Color(premultipliedRed: 0, green: 0, blue: 0, alpha: opacity)
            #expect(c.alpha255 == 0, "\(opacity)")
            #expect(c.alpha.bitPattern == opacity.bitPattern, "\(opacity)")
        }
    }

    /// 非推奨の `alpha(_:)` は、従来と同じ値を返し続ける。移行先の `alpha255` とビットまで等しい。
    @available(*, deprecated, message: "非推奨の alpha(_:) の戻り値を確かめる")
    @Test("非推奨の alpha(_:) は従来の値を返し、alpha255 とビットまで等しい")
    func deprecatedAlphaKeepsItsValues() {
        let samples: [(Color, Float)] = [
            (color(255, 0, 0, 128), 128),
            (color(0, 0, 0, 400), 255),
            (color(0, 0, 0, -100), 0),
            (Color.display(red: 1, green: 1, blue: 1, alpha: 0.5), 127.5),
            (Color(premultipliedRed: 0, green: 0, blue: 0, alpha: 1.5), 382.5),
            (Color(premultipliedRed: 0, green: 0, blue: 0, alpha: -0.5), -127.5),
            (Color(premultipliedRed: 0, green: 0, blue: 0, alpha: .nan), 0),
            (Color(premultipliedRed: 0, green: 0, blue: 0, alpha: .infinity), 0),
            (Color(premultipliedRed: 0, green: 0, blue: 0, alpha: -.infinity), 0),
            (.transparent, 0),
        ]
        for (c, expected) in samples {
            #expect(alpha(c) == expected, "\(c)")
            #expect(alpha(c).bitPattern == c.alpha255.bitPattern, "\(c)")
        }
    }
}
