// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import mokume

/// 2 本の曲線が交わる所に印を打つ ([#4269])。
///
/// **`intersections(with:)` は、2 本のパスの線が交わる点を返す。** 点は呼んだ側 (`p`) の線を始点から辿った順に
/// 並ぶので、印に番号を振ると、青い線の左から順になる。
///
/// - 青と橙の線は、`createPath` で作った 3 次ベジェ 1 本ずつの開いたパス。橙の線は制御点を時刻で揺らすので、
///   交点が線に沿って動き、揺れの一方の端では 3 つから 1 つに減る
/// - 曲線は刻んだ折れ線どうしで交わりを求める。印は描いた線 (同じ折れ線) の上に乗る
///
/// [#4269]: https://github.com/mokume-metal/mokume/issues/4269
final class CurvesAndCrossings: Sketch {
    static var settings: SketchSettings {
        SketchSettings(width: 400, height: 300, title: "curves and crossings")
    }

    func draw() {
        background(18, 20, 26)

        let p = createPath {
            beginShape()
            vertex(40, 230)
            bezierVertex(120, -40, 260, 340, 360, 60)
            endShape()
        }
        // 橙の線の制御点を揺らす。揺れの中ほど (sway = 0) で、Issue の作例の絵と同じ形 (交点 3 つ) を通る
        let sway = sin(time * 1.2) * 120
        let q = createPath {
            beginShape()
            vertex(40, 90)
            bezierVertex(160, 300 + sway, 250, -60 - sway, 360, 200)
            endShape()
        }

        noFill()
        strokeWeight(2)
        stroke(120, 200, 255)
        shape(p)
        stroke(255, 170, 90)
        shape(q)

        // 交点は青い線を辿った順。番号を振って並びを見せる
        let crossings = p.intersections(with: q)
        for (index, crossing) in crossings.enumerated() {
            noStroke()
            fill(255)
            circle(crossing.x, crossing.y, 10)
            fill(200, 206, 222)
            textSize(12)
            text("\(index + 1)", crossing.x + 8, crossing.y - 8)
        }

        fill(160, 168, 190)
        textSize(12)
        text("p.intersections(with: q) → \(crossings.count) points", 12, 22)
    }
}
