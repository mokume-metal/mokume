// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import mokume

/// 格子に並べた円が、中心から外へ広がる波紋に合わせてふくらむ・しぼむ ([#4264])。
///
/// **見どころは、`for` の二重ループと `sin` だけで波紋が描けること。** 円ごとに画面の中心からの
/// 距離 `d` を測り、`sin(d * 0.035 - time * 2.4)` の値を大きさに写している。距離が同じ円は
/// 同じ大きさになるので輪ができ、`time` を引いているので輪は外へ進む。色相も距離と時刻から決め、
/// 輪ごとに色が移ろう。
///
/// 数字を 1 つ変えて保存すると、その場で絵が変わる。`0.035` を大きくすると輪が細かくなり、
/// `2.4` を大きくすると速くなる。`spacing` を小さくすると円が細かく敷き詰まる。
///
/// [#4264]: https://github.com/mokume-metal/mokume/issues/4264
final class DotsAndRipples: Sketch {
    static var settings: SketchSettings {
        SketchSettings(width: 960, height: 540, title: "dots and ripples")
    }

    func draw() {
        background(12, 14, 22)
        noStroke()

        let spacing: Float = 24
        for y in stride(from: spacing / 2, to: height, by: spacing) {
            for x in stride(from: spacing / 2, to: width, by: spacing) {
                // 中心からの距離で波の位相を決める。同じ距離の円は同じ大きさになり、輪になる
                let d = dist(x, y, width / 2, height / 2)
                let wave = sin(d * 0.035 - time * 2.4)
                fill(color(hue: 190 + d * 0.25 - time * 30, saturation: 65, brightness: 95))
                circle(x, y, map(wave, -1, 1, 2, spacing * 0.95))
            }
        }
    }
}
