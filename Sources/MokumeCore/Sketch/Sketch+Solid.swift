// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// 立体。
extension SketchPart {
    /// 立方体を置く。
    ///
    /// 中心は原点で、大きさは画素で数える。**何も指定しなければ画素の大きさで
    /// 見える** — 既定の視点はキャンバスがちょうど収まる位置に置いてあるので、`box(120)` は
    /// 120 画素の箱として出る。動かすには ``translate(_:_:_:)`` と ``rotateY(_:)``
    /// などを重ねる。
    ///
    /// ```swift
    /// func draw() {
    ///     background(20, 23, 31)
    ///     fill(242, 115, 76)
    ///     push {
    ///         translate(width / 2, height / 2, 0)
    ///         rotateY(0.6)
    ///         box(120)
    ///     }
    /// }
    /// ```
    ///
    /// - Note: 光を 1 つも置かなければ塗り 1 色で出る。立体らしく見せるには
    ///   ``lights()`` を `draw()` の中で呼ぶ。
    /// - Note: ``stroke(_:)`` の線は**形の稜線**に引かれる — 隣り合う面が折れている
    ///   ところと、平らな面の縁である。箱なら 12 本で、面を三角形に割った対角線は
    ///   出ない。線は既定で有効なので、塗りだけにするには ``noStroke()`` を書く。
    ///   ``noFill()`` にすれば線だけになる。どの立体も同じ規則で線を引く。
    ///
    /// **面ごとに明るさが違う**ので、同じ塗り 1 色でも角が読める。下の絵はどれも
    /// ``lights()`` を置き、キャンバスのまん中へ運んでから斜めに回して見ている。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     box(150)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の立方体が斜めから見えている。3 つの面がそれぞれ違う明るさで出ている -->
    ///     ![橙色の立方体が斜めから見えている。3 つの面がそれぞれ違う明るさで出ている](https://i.gyazo.com/1bdd84128af31936dc217d09bbc31680.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=8d592c84 image=393ed98d23dc0c8d
    public func box(_ size: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let size = size.asFloat
        canvas.box(size)
    }

    /// 幅・高さ・奥行きを別々に決めた箱を置く。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     box(230, 80, 60)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 横に長く薄い橙色の板。斜めから見えていて、奥行きが薄いことが分かる -->
    ///     ![横に長く薄い橙色の板。斜めから見えていて、奥行きが薄いことが分かる](https://i.gyazo.com/bbcc71c9a143b20496326fd89a9f6f30.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=2553ebe3 image=d5dd1796c0ed78f3
    public func box(_ width: some ScalarConvertible, _ height: some ScalarConvertible, _ depth: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (width, height, depth) = (width.asFloat, height.asFloat, depth.asFloat)
        canvas.box(width, height, depth)
    }

    /// 球を置く。
    ///
    /// **`detail` を下げると面が見えてくる。** 下の 2 枚は同じ半径で、割り方だけを
    /// 変えている (既定は 24)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     sphere(110)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の球。左上から光が当たり、右下へ向かって暗くなっている -->
    ///     ![橙色の球。左上から光が当たり、右下へ向かって暗くなっている](https://i.gyazo.com/214b2691b182413d43ab584845507288.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     sphere(110, detail: 6)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ大きさの立体だが、面が数えられるほど粗く、丸みが多角形になっている -->
    ///     ![同じ大きさの立体だが、面が数えられるほど粗く、丸みが多角形になっている](https://i.gyazo.com/29ea09c83c7b5a5c736b91adeba6659d.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Parameters:
    ///   - radius: 半径 (画素)。
    ///   - detail: **一周をいくつに割るか。** 上下は半周なので、その半分で割る。
    ///     3〜128 で、外の値は近い端へ丸めて 1 度だけ通知する。
    ///
    /// - Note: **`detail` は p5.js・Processing とは違う形である。** p5.js の `sphere(radius, detailX, detailY)` は
    ///   経度と緯度を別々の位置引数で渡し、Processing は状態の `sphereDetail()` で決める。こちらは
    ///   形をまたいで同じ意味の 1 本 (一周をいくつに割るか) にそろえた。同じ値を渡して形ごとに違う
    ///   細かさになるのを避けるためで、p5.js の `detailX` / `detailY` に当たる別々の指定は無い
    ///   ([ADR-0020] 決定 1)。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    // shot: 1 snippet=51775b2d image=a6a0ae41aef27788
    // shot: 2 snippet=3c04508e image=745f339a02fb67d1
    public func sphere(_ radius: some ScalarConvertible, detail: Int = Canvas.defaultSolidDetail) {
        guard let canvas = liveCanvas() else { return }
        let radius = radius.asFloat
        canvas.sphere(radius, detail: detail)
    }

    /// 楕円体を置く。**3 つの半径を軸ごとに決めた球**である。
    ///
    /// 3 つとも同じ値なら ``sphere(_:detail:)`` と同じ形になる。**半径は x・y・z の順**で、
    /// 縦軸は下向きなので 2 つ目が背の高さにあたる。下の 2 枚は同じ割り方で、半径だけを
    /// 振っている。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     ellipsoid(60, 120, 60)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 縦に長い橙色の卵形。左上から光が当たり、右下へ向かって暗くなっている -->
    ///     ![縦に長い橙色の卵形。左上から光が当たり、右下へ向かって暗くなっている](https://i.gyazo.com/917c3c3407b47d08b03a68e4eced5c3b.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     ellipsoid(120, 45, 120)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 横に広がって上下に潰れた橙色の円盤状の立体。傾いているので上面が見えている -->
    ///     ![横に広がって上下に潰れた橙色の円盤状の立体。傾いているので上面が見えている](https://i.gyazo.com/f66cbf82bcbc3bc560d254bd1a734885.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 同じ形は ``scale(_:_:_:)`` と ``sphere(_:detail:)`` でも作れるが、そちらは**配置の変換を動かす**ので、
    ///   後続へ残さないよう ``push(_:)`` の閉包で包む必要がある。`ellipsoid` は形の側が半径を持つので変換は汚れない。
    ///
    /// - Parameters:
    ///   - x: 横の半径 (画素)。
    ///   - y: 縦の半径 (画素)。
    ///   - z: 奥行きの半径 (画素)。
    ///   - detail: **一周をいくつに割るか。** 球と同じく、上下は半周なのでその半分で割る。
    ///     3〜128 で、外の値は近い端へ丸めて 1 度だけ通知する。
    ///
    /// - Note: **`detail` は p5.js・Processing とは違う形である。** 理由は ``sphere(_:detail:)`` の Note。
    // shot: 1 snippet=b469d265 image=43af482829a39864
    // shot: 2 snippet=44cb3b83 image=e6e6ca74420b6efe
    public func ellipsoid(
        _ x: some ScalarConvertible, _ y: some ScalarConvertible, _ z: some ScalarConvertible,
        detail: Int = Canvas.defaultSolidDetail
    ) {
        guard let canvas = liveCanvas() else { return }
        let (x, y, z) = (x.asFloat, y.asFloat, z.asFloat)
        canvas.ellipsoid(x, y, z, detail: detail)
    }

    /// 平らな面を置く。画面の側を向く。
    ///
    /// 奥行き 0 に置いた面は、同じ座標に描いた ``rect(_:_:_:_:)`` とぴったり重なる。
    /// **傾けると空間の中の 1 枚として見える** — 厚みは無いので、真横から見れば消える。
    /// 面が 1 つしか無いぶん**明るさは一様**になり、傾きは輪郭の形にだけ出る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     plane(220, 160)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の 1 枚の面。面が 1 つしか無いので明るさは一様で、傾きは輪郭が長方形でないことにだけ出ている -->
    ///     ![橙色の 1 枚の面。面が 1 つしか無いので明るさは一様で、傾きは輪郭が長方形でないことにだけ出ている](https://i.gyazo.com/506b761cdd3af1b4d19f83381d60c243.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=3ddae47c image=e2247c518d463136
    public func plane(_ width: some ScalarConvertible, _ height: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (width, height) = (width.asFloat, height.asFloat)
        canvas.plane(width, height)
    }

    /// 円柱を置く。軸は縦。
    ///
    /// こちらも `detail` を下げると面が見えてくる。下の 2 枚は同じ寸法で、割り方だけを
    /// 変えている。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     cylinder(80, 180)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の円柱が斜めに立っていて、上の蓋が楕円に見えている -->
    ///     ![橙色の円柱が斜めに立っていて、上の蓋が楕円に見えている](https://i.gyazo.com/d54daf59f4d28f7c2345166186e28fee.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     cylinder(80, 180, detail: 6)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ寸法だが一周が 6 つに割られ、六角柱になっている -->
    ///     ![同じ寸法だが一周が 6 つに割られ、六角柱になっている](https://i.gyazo.com/da2eb4f75068bbeaebec1419bac03224.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Parameters:
    ///   - radius: 半径 (画素)。
    ///   - height: 高さ (画素)。
    ///   - detail: **一周をいくつに割るか。**
    ///     3〜128 で、外の値は近い端へ丸めて 1 度だけ通知する。
    ///
    /// - Note: **`detail` は p5.js・Processing とは違う形である。** 理由は ``sphere(_:detail:)`` の Note。
    // shot: 1 snippet=3382160f image=3bde9d3ece3eac1e
    // shot: 2 snippet=14bac537 image=390283050ca3b82c
    public func cylinder(
        _ radius: some ScalarConvertible, _ height: some ScalarConvertible, detail: Int = Canvas.defaultSolidDetail
    ) {
        guard let canvas = liveCanvas() else { return }
        let (radius, height) = (radius.asFloat, height.asFloat)
        canvas.cylinder(radius, height, detail: detail)
    }

    /// 円錐を置く。軸は縦で、先は上を向く。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     cone(90, 190)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の円錐が斜めに立っていて、先が上を向き、底の円が楕円に見えている -->
    ///     ![橙色の円錐が斜めに立っていて、先が上を向き、底の円が楕円に見えている](https://i.gyazo.com/e59b017f27abb4d9c2d1c83128c1f403.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Parameters:
    ///   - radius: 底の半径 (画素)。
    ///   - height: 高さ (画素)。
    ///   - detail: **一周をいくつに割るか。**
    ///     3〜128 で、外の値は近い端へ丸めて 1 度だけ通知する。
    ///
    /// - Note: **`detail` は p5.js・Processing とは違う形である。** 理由は ``sphere(_:detail:)`` の Note。
    // shot: 1 snippet=c6e05232 image=5c17b3cc62f95ad7
    public func cone(
        _ radius: some ScalarConvertible, _ height: some ScalarConvertible,
        detail: Int = Canvas.defaultSolidDetail
    ) {
        guard let canvas = liveCanvas() else { return }
        let (radius, height) = (radius.asFloat, height.asFloat)
        canvas.cone(radius, height, detail: detail)
    }

    /// 輪を置く。穴は画面の側を向く。
    ///
    /// **2 つの半径のうち、後ろが管の太さである。** 下の 2 枚は輪の大きさを変えずに、
    /// 管だけを太くしている。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     torus(100, 20)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の細い輪が斜めに傾いていて、中央に大きな穴が空いている -->
    ///     ![橙色の細い輪が斜めに傾いていて、中央に大きな穴が空いている](https://i.gyazo.com/8b7b90c39853b42d5f2b97cb9b8d411b.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     translate(200, 150, 0)
    ///     rotateY(0.6)
    ///     rotateX(0.35)
    ///     torus(100, 50)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ大きさの輪だが管が太く、中央の穴が小さくなっている -->
    ///     ![同じ大きさの輪だが管が太く、中央の穴が小さくなっている](https://i.gyazo.com/d2bac68d7bac507a925f9ce23a6614ec.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Parameters:
    ///   - radius: 中心から管の中心までの距離 (画素)。
    ///   - tubeRadius: 管の半径 (画素)。
    ///   - detail: **一周をいくつに割るか。** 輪の一周も管の一周も同じ数で割る。
    ///     3〜128 で、外の値は近い端へ丸めて 1 度だけ通知する。
    ///
    /// - Note: **`detail` は p5.js・Processing とは違う形である。** 理由は ``sphere(_:detail:)`` の Note。
    // shot: 1 snippet=7978e71b image=1a67eb943ef405dc
    // shot: 2 snippet=21763f89 image=47e8ea5bd3ef6673
    public func torus(
        _ radius: some ScalarConvertible, _ tubeRadius: some ScalarConvertible, detail: Int = Canvas.defaultSolidDetail
    ) {
        guard let canvas = liveCanvas() else { return }
        let (radius, tubeRadius) = (radius.asFloat, tubeRadius.asFloat)
        canvas.torus(radius, tubeRadius, detail: detail)
    }
}
