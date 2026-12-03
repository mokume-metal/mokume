// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import mokume

/// `noise()` から引いた向きへ粒が進み、その軌跡を重ねて糸のような模様を織る (フローフィールド。[#4264])。
///
/// **見どころは、背景を消さずに描き重ねること。** `background()` は `setup()` で 1 度だけ呼び、
/// `draw()` では粒が 1 フレームに進んだ分の短い線だけを描く。描いたものは次のフレームへ持ち越されるので、
/// 線が積もって流れの筋が浮かび上がる。線は `blendMode(.add)` で薄く足すので、多くの粒が通った
/// 道ほど明るくなる。
///
/// 向きは粒のいる場所の `noise(x, y, z)` で決める。近い場所は近い値を返すので、隣り合う粒は
/// 似た向きに進み、交わらない流れになる。3 つ目の座標に `time` を渡しているので、流れ自体も
/// ゆっくり形を変える。画面の外へ出た粒は `random()` で引いた場所へ置き直す。
///
/// `randomSeed()` と `noiseSeed()` を `setup()` で置いているので、何度走らせても同じ模様が育つ。
/// 種を変えると別の織物になる。
///
/// [#4264]: https://github.com/mokume-metal/mokume/issues/4264
final class NoiseAndThreads: Sketch {
    static var settings: SketchSettings {
        SketchSettings(width: 960, height: 540, title: "noise and threads")
    }

    private var walkers: [Vector2] = []

    func setup() throws {
        randomSeed(4264)
        noiseSeed(20261203)
        walkers = (0..<2400).map { _ in Vector2(random(width), random(height)) }
        background(8, 10, 18)
    }

    func draw() {
        // 前の絵をごく薄い背景色で覆い、古い筋を少しずつ沈める (覆わなければ白く飽和していく)
        noStroke()
        fill(8, 10, 18, 6)
        rect(0, 0, width, height)

        blendMode(.add)
        strokeWeight(1)
        for i in walkers.indices {
            let p = walkers[i]
            let angle = noise(p.x * 0.0025, p.y * 0.0025, time * 0.06) * TWO_PI * 2
            let next = Vector2(p.x + cos(angle) * 1.8, p.y + sin(angle) * 1.8)
            // 左は青緑、右は紫。場所で色相を変えると、流れが色の帯をまたいで混ざる
            stroke(color(hue: map(p.x, 0, width, 170, 300), saturation: 55, brightness: 85, alpha: 18))
            line(p, next)

            let outside = next.x < 0 || next.x > width || next.y < 0 || next.y > height
            walkers[i] = outside ? Vector2(random(width), random(height)) : next
        }
    }
}
