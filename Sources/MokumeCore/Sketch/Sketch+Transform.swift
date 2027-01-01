// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// 直接呼べる描画のうち、座標の変換。
extension SketchPart {
    /// 原点をずらす。
    ///
    /// **図形の座標は変えない。** ずらすのは原点のほうで、同じ `square(0, 0, 80)` が
    /// 違う場所に出る。下の例はどれも同じ 1 行で四角を描いていて、違うのは前に呼ぶ
    /// ``translate(_:_:)`` だけである (薄い線が原点にいたときの位置)。
    ///
    /// 横だけずらす:
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(40, 110, 80)
    ///     translate(150, 0)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     square(40, 110, 80)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の枠だけの四角の右に、同じ大きさの橙色の四角が並んでいる | symmetric=y -->
    ///     ![灰色の枠だけの四角の右に、同じ大きさの橙色の四角が並んでいる](https://i.gyazo.com/d8565ad7689f0e2e6e941e67bbc4e521.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 縦だけずらす:
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(160, 30, 80)
    ///     translate(0, 140)
    ///     noStroke()
    ///     fill(89, 191, 242)
    ///     square(160, 30, 80)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の枠だけの四角の下に、同じ大きさの水色の四角が並んでいる | symmetric=x -->
    ///     ![灰色の枠だけの四角の下に、同じ大きさの水色の四角が並んでいる](https://i.gyazo.com/9fc1a44f04d9824e271d7e7b41348f60.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **重ねて呼ぶと足し合わさる。** 2 度呼べば 2 度ぶんずれる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noStroke()
    ///     fill(89, 97, 115)
    ///     square(30, 30, 60)
    ///     translate(100, 70)
    ///     fill(140, 153, 178)
    ///     square(30, 30, 60)
    ///     translate(100, 70)
    ///     fill(242, 217, 89)
    ///     square(30, 30, 60)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 濃い灰・薄い灰・黄の四角が、左上から右下へ等間隔の階段状に並んでいる -->
    ///     ![濃い灰・薄い灰・黄の四角が、左上から右下へ等間隔の階段状に並んでいる](https://i.gyazo.com/34f38b8787b1fa3885607cecb0c02ed6.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 1 snippet=e1676e34 image=e7ee23d571aad98e
    // shot: 2 snippet=0dab2481 image=bc284a322ccb6212
    // shot: 3 snippet=58a41dae image=f6ee46368662a97a
    public func translate(_ x: some ScalarConvertible, _ y: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (x, y) = (x.asFloat, y.asFloat)
        canvas.translate(x, y)
    }

    /// 回す。縦軸が下向きなので、正の角度は画面の上で時計回りに見える。
    ///
    /// **回る中心は原点である。** 図形の真ん中ではないので、原点から離れた図形を回すと
    /// 位置ごと動く。真ん中で回したいときは ``translate(_:_:)`` で原点を図形の
    /// 中心へ運んでから回す — 下の例はどれもそうしている (薄い枠が回す前の位置)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     translate(200, 150)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(-60, -60, 120)
    ///     rotate(0.26)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     square(-60, -60, 120)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の枠の正方形に、少しだけ時計回りに傾いた橙色の正方形が重なっている -->
    ///     ![灰色の枠の正方形に、少しだけ時計回りに傾いた橙色の正方形が重なっている](https://i.gyazo.com/300b6d0d1da440a9870f4acc031c753a.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 45 度 (`0.79` ラジアン) 回すと、正方形は菱形に見える:
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     translate(200, 150)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(-60, -60, 120)
    ///     rotate(0.79)
    ///     noStroke()
    ///     fill(89, 191, 242)
    ///     square(-60, -60, 120)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の枠の正方形の上に、45 度傾いて菱形に見える水色の正方形が重なっている | symmetric=xy -->
    ///     ![灰色の枠の正方形の上に、45 度傾いて菱形に見える水色の正方形が重なっている](https://i.gyazo.com/2e2eaa92540cb2ed4c451a7ab6c626d2.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **負の角度は反対向き** (画面の上で反時計回り):
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     translate(200, 150)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     rect(-90, -30, 180, 60)
    ///     rotate(-0.52)
    ///     noStroke()
    ///     fill(242, 217, 89)
    ///     rect(-90, -30, 180, 60)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 横長の灰色の枠に、左端が上がる向きに傾いた黄色の横長の四角が重なっている -->
    ///     ![横長の灰色の枠に、左端が上がる向きに傾いた黄色の横長の四角が重なっている](https://i.gyazo.com/ecf4b8de60ef0df71f05fca81cceefac.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 1 snippet=27bff880 image=ded6afd62f30a963
    // shot: 2 snippet=00e07a33 image=964c0c2cfa4cb30b
    // shot: 3 snippet=8ea7daa7 image=ede1ead15876aad2
    public func rotate(_ radians: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let radians = radians.asFloat
        canvas.rotate(radians)
    }

    /// 伸ばす・縮める。
    ///
    /// **基準は原点で、図形の中心ではない。** 倍率は軸ごとに別々に決まるので、片方だけ
    /// 渡せば片方だけ伸びる。下の例は原点をキャンバスの中央へ運んでから掛けている (薄い枠が
    /// 等倍のときの位置)。
    ///
    /// 横だけ 2 倍:
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     translate(200, 150)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(-45, -45, 90)
    ///     scale(2, 1)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     square(-45, -45, 90)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の枠の正方形をまたいで、横に 2 倍伸びた橙色の長方形が重なっている | symmetric=xy -->
    ///     ![灰色の枠の正方形をまたいで、横に 2 倍伸びた橙色の長方形が重なっている](https://i.gyazo.com/915a186c59e876ceaab7de34aeaf8e43.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 縦だけ半分:
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     translate(200, 150)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(-45, -45, 90)
    ///     scale(1, 0.5)
    ///     noStroke()
    ///     fill(89, 191, 242)
    ///     square(-45, -45, 90)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の枠の正方形の中に、縦が半分に潰れた水色の横長の四角が収まっている | symmetric=xy -->
    ///     ![灰色の枠の正方形の中に、縦が半分に潰れた水色の横長の四角が収まっている](https://i.gyazo.com/b90a4cd4abe2b3ce6389f57f79c03100.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **線の太さも一緒に掛かる。** 掛けた後に引く線は、倍率のぶん太く (細く) 見える。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     translate(200, 150)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(-45, -45, 90)
    ///     scale(1.6, 1.6)
    ///     stroke(242, 217, 89)
    ///     square(-45, -45, 90)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 細い灰色の枠の正方形の外側に、一回り大きく線も太い黄色の枠の正方形がある | symmetric=xy -->
    ///     ![細い灰色の枠の正方形の外側に、一回り大きく線も太い黄色の枠の正方形がある](https://i.gyazo.com/53a9d2e281bd7fbd7b91c8e7bdf7bc0f.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 1 snippet=6b558fd6 image=5f69b2873a044934
    // shot: 2 snippet=2941aa4a image=825d0aaa62c57c3a
    // shot: 3 snippet=5ae25e26 image=ed0adda6574649fd
    public func scale(_ x: some ScalarConvertible, _ y: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (x, y) = (x.asFloat, y.asFloat)
        canvas.scale(x, y)
    }

    /// 全部の軸を同じ倍率で伸ばす・縮める。
    ///
    /// ``scale(_:_:_:)`` に同じ値を 3 つ渡す (`scale(s, s, s)`) のと同じで、**縦横も奥行きも
    /// 一緒に** 伸びる。平面だけを描いているときは奥行きが見えないので、`scale(s, s)` と同じ
    /// 絵になる。立体を置くときは、奥へ伸ばしたぶんも倍率どおりに掛かる (Processing の
    /// `scale(s)` と同じ)。基準は原点で、図形の中心ではない。**負の値は反転で、0 は潰れる。**
    ///
    /// 平面だけを軸ごとに変えたいときは ``scale(_:_:)`` を使う。
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 参照 scale(_:_:)
    public func scale(_ s: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let s = s.asFloat
        canvas.scale(s)
    }

    /// 原点を奥行きも含めてずらす。
    ///
    /// **奥行きは見ている側が正。** 正の値を渡すと手前へ、負の値を渡すと奥へ動く
    /// (Processing・p5.js の向きに合わせてある)。
    ///
    /// **平面版との違いは、大きさが変わること。** 既定の視点は遠近が付くので、
    /// まったく同じ球でも手前に置いたほうが大きく見える。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     for (index, depth) in [Float(-110), 0, 80].enumerated() {
    ///         push {
    ///             translate(90 + Float(index) * 105, 150, depth)
    ///             sphere(28)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ半径の橙色の球が 3 つ。左から右へ、奥から手前へ置いてあり、右へ行くほど大きく見える -->
    ///     ![同じ半径の橙色の球が 3 つ。左から右へ、奥から手前へ置いてあり、右へ行くほど大きく見える](https://i.gyazo.com/0ca0d57c5d7b2f4d2a7ad042e1acc3be.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 1 snippet=01348fa7 image=07846f1b641d2e30
    public func translate(_ x: some ScalarConvertible, _ y: some ScalarConvertible, _ z: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (x, y, z) = (x.asFloat, y.asFloat, z.asFloat)
        canvas.translate(x, y, z)
    }

    /// 横軸まわりに回す。
    ///
    /// 縦軸が下向きなので、正の角度は**上の面が奥へ倒れる**向きに見える。
    /// 下の 3 段階は同じ板で、**縦が詰まっていく**。横幅は軸に沿っているので変わらない
    /// はずだが、傾いた板の上の辺が手前へ来るぶん**遠近で少しだけ広がる**。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     for (index, angle) in [Float(0), 0.6, 1.2].enumerated() {
    ///         push {
    ///             translate(70 + Float(index) * 130, 150, 0)
    ///             rotateX(angle)
    ///             box(100, 44, 8)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の横長の板が 3 つ。左から右へ、縦だけが詰まって奥へ倒れていく -->
    ///     ![橙色の横長の板が 3 つ。左から右へ、縦だけが詰まって奥へ倒れていく](https://i.gyazo.com/dbf9aa9f38f3c04d11c70c0f26701518.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 1 snippet=95ddffdf image=375552cc3fc90f46
    public func rotateX(_ radians: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let radians = radians.asFloat
        canvas.rotateX(radians)
    }

    /// 縦軸まわりに回す。
    ///
    /// 正の角度は、右の面が奥へ回る向きに見える。
    /// ``rotateX(_:)`` とまったく同じ板を同じ角度で回しているが、**詰まるのは横のほう**
    /// である。こちらも縦が遠近で少しだけ伸びる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     for (index, angle) in [Float(0), 0.6, 1.2].enumerated() {
    ///         push {
    ///             translate(70 + Float(index) * 130, 150, 0)
    ///             rotateY(angle)
    ///             box(100, 44, 8)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ橙色の板が 3 つ。左から右へ、横だけが詰まって右の面が奥へ回っていく | symmetric=y -->
    ///     ![同じ橙色の板が 3 つ。左から右へ、横だけが詰まって右の面が奥へ回っていく](https://i.gyazo.com/cace99aefc52d6e736e7b0ec6183a4de.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 1 snippet=191de039 image=bee1f3939075a932
    public func rotateY(_ radians: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let radians = radians.asFloat
        canvas.rotateY(radians)
    }

    /// 奥行きの軸まわりに回す。``rotate(_:)`` と同じ。
    ///
    /// **こちらは画面の中で回るだけ** — 板が傾いても、こちらを向いた面が奥へ倒れない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     for (index, angle) in [Float(0), 0.6, 1.2].enumerated() {
    ///         push {
    ///             translate(70 + Float(index) * 130, 150, 0)
    ///             rotateZ(angle)
    ///             box(100, 44, 8)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ橙色の板が 3 つ。左から右へ画面の中で傾いていくが、奥へは倒れない -->
    ///     ![同じ橙色の板が 3 つ。左から右へ画面の中で傾いていくが、奥へは倒れない](https://i.gyazo.com/1fff3b31b702e6ea723b0ea2f48e833c.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 1 snippet=a63c80a4 image=7bb71c95e586551c
    public func rotateZ(_ radians: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let radians = radians.asFloat
        canvas.rotateZ(radians)
    }

    /// 奥行きも含めて伸ばす・縮める。
    ///
    /// **奥行きだけを伸ばした立体は、正面からでは分からない。** 下の 3 つは同じ場所・
    /// 同じ向きに置いてあり、変えたのは伸ばす軸だけ — 横へ伸ばすと横幅がそのまま倍に
    /// なるが、奥へ伸ばしたぶんは**回してある角度のぶんだけ**しか横幅に出ない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     push {
    ///         translate(200, 55, 0)
    ///         rotateY(0.35)
    ///         box(50)
    ///     }
    ///     push {
    ///         translate(200, 150, 0)
    ///         rotateY(0.35)
    ///         scale(2, 1, 1)
    ///         box(50)
    ///     }
    ///     push {
    ///         translate(200, 245, 0)
    ///         rotateY(0.35)
    ///         scale(1, 1, 2)
    ///         box(50)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の箱が縦に 3 つ。上は立方体、真ん中は横へ広く、下は奥へ伸びていて上より少しだけ広い -->
    ///     ![橙色の箱が縦に 3 つ。上は立方体、真ん中は横へ広く、下は奥へ伸びていて上より少しだけ広い](https://i.gyazo.com/dc27c49e6404feb4da1d26b2fd16cb79.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 1 snippet=c53fabb4 image=6d718d528778c495
    public func scale(_ x: some ScalarConvertible, _ y: some ScalarConvertible, _ z: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (x, y, z) = (x.asFloat, y.asFloat, z.asFloat)
        canvas.scale(x, y, z)
    }

    /// 横方向へ斜めに歪める。
    ///
    /// **縦の辺だけが傾く。** 横の辺は水平のまま残るので、正方形は平行四辺形になる。
    /// ずれる量は原点からの縦の距離に比例するので、**正の角度では下の辺ほど右へ**動く
    /// (薄い枠が歪める前の位置)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     translate(200, 150)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(-55, -55, 110)
    ///     shearX(0.5)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     square(-55, -55, 110)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の枠の正方形に、下辺が右へずれた橙色の平行四辺形が重なっている -->
    ///     ![灰色の枠の正方形に、下辺が右へずれた橙色の平行四辺形が重なっている](https://i.gyazo.com/98f56cb2b7105d9dd81c942b15c55b0c.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **負の角度は反対へ倒れる**:
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     translate(200, 150)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(-55, -55, 110)
    ///     shearX(-0.5)
    ///     noStroke()
    ///     fill(89, 191, 242)
    ///     square(-55, -55, 110)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の枠の正方形に、下辺が左へずれた水色の平行四辺形が重なっている -->
    ///     ![灰色の枠の正方形に、下辺が左へずれた水色の平行四辺形が重なっている](https://i.gyazo.com/c277b5975ace695b3db9b386516e3ac5.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 1 snippet=ecea4b47 image=000c4947b57f3573
    // shot: 2 snippet=1e816167 image=62c40626596af9cd
    public func shearX(_ radians: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let radians = radians.asFloat
        canvas.shearX(radians)
    }

    /// 縦方向へ斜めに歪める。
    ///
    /// ``shearX(_:)`` と軸が入れ替わる — **横の辺だけが傾き**、縦の辺は垂直のまま残る。
    /// ずれる量は原点からの横の距離に比例するので、**正の角度では右の辺ほど下へ**動く。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     translate(200, 150)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(-55, -55, 110)
    ///     shearY(0.5)
    ///     noStroke()
    ///     fill(242, 217, 89)
    ///     square(-55, -55, 110)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の枠の正方形に、右辺が下へずれた黄色の平行四辺形が重なっている -->
    ///     ![灰色の枠の正方形に、右辺が下へずれた黄色の平行四辺形が重なっている](https://i.gyazo.com/70b9843cca75dbf395d1777fd43f1dd9.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **負の角度は反対へ倒れる**:
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     translate(200, 150)
    ///     noFill()
    ///     stroke(89, 97, 115)
    ///     strokeWeight(2)
    ///     square(-55, -55, 110)
    ///     shearY(-0.5)
    ///     noStroke()
    ///     fill(140, 217, 140)
    ///     square(-55, -55, 110)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の枠の正方形に、右辺が上へずれた緑色の平行四辺形が重なっている -->
    ///     ![灰色の枠の正方形に、右辺が上へずれた緑色の平行四辺形が重なっている](https://i.gyazo.com/8e53328999775cab84ba517b3ffd9017.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 変換は**フレームを越えない**。`draw()` の中で毎フレーム書く。`setup()` と止まっている間の入力のコールバックでも効き、その後に置いたものへ焼き付くが、呼び出しを抜けると戻る (`draw()` へは持ち越さない)。
    // shot: 1 snippet=e8584e7d image=8575019f60f4faa0
    // shot: 2 snippet=305667e2 image=f97f89541ad84b41
    public func shearY(_ radians: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let radians = radians.asFloat
        canvas.shearY(radians)
    }
}
