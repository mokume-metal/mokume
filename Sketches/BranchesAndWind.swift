// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import mokume

/// 再帰で枝分かれする木が、風になびいて揺れる ([#4264])。
///
/// **見どころは、枝を 1 本描く関数が自分自身を 2 回呼ぶだけで木になること。** `branch` は
/// 線を 1 本引いて先端へ `translate` し、左右へ `rotate` した 2 本の短い枝を描く。それぞれの枝は
/// `push { }` の中で描くので、片方で回した向きはもう片方へ漏れない。深さが決めた数に届いたら
/// 花を置いて止める。
///
/// 揺れは枝ごとに引いた `noise(id, time)` で付ける。枝の番号 `id` が違えば揺れ方が違い、
/// 時刻で滑らかに変わる。先へ行くほど揺れ幅を大きくして、梢がよくしなるようにしている。
/// 揺れは根元から先へ積み重なる (親の枝の回転を子が受け継ぐ) ので、全体がひとつの風に吹かれて見える。
///
/// 枝の開きと長さも、枝ごとに `noise(id)` で少しずらしている。時刻を渡さないので形は決まったまま、
/// 左右対称の作り物らしさだけが崩れる。
///
/// `maxDepth` を 1 つ増やすと枝の数は倍になる。`spread` の幅を変えると枝の開きが変わる。
///
/// [#4264]: https://github.com/mokume-metal/mokume/issues/4264
final class BranchesAndWind: Sketch {
    static var settings: SketchSettings {
        SketchSettings(width: 960, height: 540, title: "branches and wind")
    }

    private let maxDepth = 10

    func setup() throws {
        noiseSeed(4264)
    }

    func draw() {
        background(244, 238, 226)

        // 地面
        noStroke()
        fill(214, 204, 186)
        rect(0, height - 36, width, 36)

        translate(width / 2, height - 36)
        branch(length: 120, depth: 0, id: 1)
    }

    private func branch(length: Float, depth: Int, id: Int) {
        let thickness = Float(maxDepth - depth) * 1.3 + 1
        stroke(70 - depth * 4, 52 - depth * 3, 44 - depth * 2)
        strokeWeight(thickness)
        line(0, 0, 0, -length)
        translate(0, -length)

        guard depth < maxDepth else {
            noStroke()
            fill(color(hue: 340 + noise(Float(id) * 0.7) * 30, saturation: 35, brightness: 98, alpha: 210))
            circle(0, 0, 9)
            return
        }

        // 枝ごとの揺れ。深いほど大きく揺らす
        let gust = (noise(Float(id) * 0.37, time * 0.5) - 0.5) * 0.5 * Float(depth + 1) / Float(maxDepth)
        for side: Float in [-1, 1] {
            let child = id * 2 + (side < 0 ? 0 : 1)
            // 開きと長さを枝ごとに少しずらし、左右対称の作り物らしさを崩す (時刻は渡さないので形は動かない)
            let spread = 0.3 + noise(Float(child) * 0.91) * 0.3
            let shrink = 0.66 + noise(Float(child) * 1.33 + 50) * 0.16
            push {
                rotate(side * spread + gust)
                branch(length: length * shrink, depth: depth + 1, id: child)
            }
        }
    }
}
