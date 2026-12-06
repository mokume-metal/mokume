// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import mokume

/// 線のパスに、ポインタが許容幅まで近づいたかを問い、線の上のいちばん近い点に印を出す ([#4270])。
///
/// **`nearestPoint(to:)` は、線の上で問うた点にいちばん近い点を返す。** 線に当たったかは、その点までの距離を
/// 許容幅と比べる 1 行で決まる。パスは線の太さを持たないので、許容幅は描く側が決める。
///
/// - 青い線は、`createPath` で作った 3 次ベジェ 1 本の開いたパス。`setup()` で 1 度だけ作る
/// - 探る点 (白い三角) から半径 10 の輪の中に線が入ったら、線を太くし、最寄りの点に黄色い印を出す。外れている
///   ときの最寄りの点は灰色
/// - 開いたパスなので、両端を結ぶ閉じる辺は数えない。端の外から問うと、端の点が返る
///
/// ## 操作
///
/// ポインタを動かすまでは、面の中を回る点が線を横切る。動かしてからは、ポインタが探る点になる。
///
/// [#4270]: https://github.com/mokume-metal/mokume/issues/4270
final class PathAndPointer: Sketch {
    static var settings: SketchSettings {
        SketchSettings(width: 400, height: 300, title: "path and pointer")
    }

    /// 当たりとみなす、線からの距離。
    private let tolerance: Float = 10

    private var wave: Path?

    /// 最初に見たポインタの位置。ここから動いたら、ポインタを探る点にする。
    private var restingX: Float?
    private var restingY: Float?
    private var pointerMoved = false

    func setup() {
        wave = createPath {
            beginShape()
            vertex(40, 200)
            bezierVertex(130, 20, 270, 300, 360, 100)
            endShape()
        }
    }

    func draw() {
        background(18, 20, 26)
        guard let wave else { return }

        // ポインタが動くまでは、触らなくても当たり外れが変わるのが見えるよう、線を横切る点で問う
        if restingX == nil {
            restingX = mouseX
            restingY = mouseY
        } else if mouseX != restingX || mouseY != restingY {
            pointerMoved = true
        }
        let probe =
            pointerMoved
            ? Vector2(mouseX, mouseY)
            : Vector2(width / 2 + cos(time * 0.8) * 150, height / 2 + sin(time * 1.9) * 100)

        guard let near = wave.nearestPoint(to: probe) else { return }
        let distance = probe.distance(to: near)
        let hit = distance <= tolerance

        // 線。当たっていれば太く
        noFill()
        stroke(120, 200, 255)
        strokeWeight(hit ? 5 : 2)
        shape(wave)

        // 許容幅の輪と、最寄りの点への線
        strokeWeight(1)
        stroke(255, 255, 255, 90)
        circle(probe.x, probe.y, tolerance * 2)
        line(probe.x, probe.y, near.x, near.y)

        // 最寄りの点の印 (当たれば黄色) と、探る点の三角
        noStroke()
        if hit { fill(255, 220, 80) } else { fill(160) }
        circle(near.x, near.y, 9)
        fill(255)
        triangle(probe.x, probe.y, probe.x + 6, probe.y + 15, probe.x + 12, probe.y + 9)

        fill(160, 168, 190)
        textSize(12)
        text("nearestPoint(to:) → \(Int(distance.rounded())) px\(hit ? " (hit)" : "")", 12, 22)
    }
}
