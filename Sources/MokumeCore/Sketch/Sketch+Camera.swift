// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// 視点と投影。
extension SketchPart {
    /// 視点を既定へ戻す。投影はそのまま残す。
    ///
    /// 既定は**キャンバスがちょうど収まる位置から、キャンバスを正面に見る**視点である。だから何も
    /// 指定せずに置いた立体は画素の大きさで見え、奥行き 0 に置いたものは同じ座標に
    /// 描いた平面の図形とぴったり重なる。
    ///
    /// **戻すのは視点 (見る位置・見ている先・上方向) だけである。** ``ortho()`` や
    /// ``perspective(_:_:_:_:)`` で決めた写し方は、`camera()` を書いた後も効き続ける —
    /// どこから見るかと、どう写すかは別の指定なので、片方を戻したときにもう片方まで
    /// 既定へ戻ると驚きになる。写し方も既定の透視へ戻すときは ``perspective()`` を
    /// 合わせて書く。
    ///
    /// **重なることは絵で確かめられる。** 下は斜めの視点にしてから `camera()` で
    /// 戻し、奥行き 0 の面と、同じ座標に描いた平面の四角を重ねたものである。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     // 斜めから見る視点にしてから、既定へ戻す
    ///     camera(200, -150, 300, 200, 150, 0, 0, 1, 0)
    ///     camera()
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     push {
    ///         translate(120, 100, 0)
    ///         plane(120, 120)
    ///     }
    ///     // 同じ座標に描いた平面の図形も、同じ視点を通る
    ///     noFill()
    ///     stroke(89, 191, 242)
    ///     strokeWeight(3)
    ///     square(60, 40, 120)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の正方形の面に、同じ大きさの水色の細い四角がずれなく重なっている -->
    ///     ![橙色の正方形の面に、同じ大きさの水色の細い四角がずれなく重なっている](https://i.gyazo.com/67a9da0282d827831c808c826e16ffd2.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 視点は**フレームを越えない**。`draw()` の中で毎フレーム書く。初期化の
    ///   ときや、止まっている間の入力のコールバックで書いた視点はどのフレームにも
    ///   属さないので、警告して無視される。
    // shot: 1 snippet=9ea4458d image=f063dd0f16fbc4c0
    public func camera() { liveCanvas()?.camera() }

    /// 見る位置・見ている先・上方向を決める。
    ///
    /// 座標は世界の座標で、**いまの変換の影響を受けない** — 視点は「何をどう置くか」
    /// ではなく「どこから見るか」なので、積んだ変換とは別に決まる。
    ///
    /// **平面の図形も視点を通る。** `rect` / `circle` / `text` / `image` のような 2 次元の図形も、
    /// 立体と同じ空間 (奥行き 0 と、変換の奥行き) に置かれ、視点を動かせば立体と一緒に動く。
    /// 奥行き 0 に置いた立体と、同じ座標に描いた平面の図形は、どの視点でも重なる (重なる様子は
    /// ``camera()`` の絵にある)。重なりは呼び出し順のままで、平面の図形は立体の奥行きに隠れない。
    ///
    /// 画面に重ねる文字や目印 (得点・照準など) は、``camera()`` で視点を戻してから描く。視点を
    /// 動かしたうえで 3 次元の点へキャンバスの座標の目印を置くときは、``screenX(_:_:_:)`` /
    /// ``screenY(_:_:_:)`` でキャンバスの座標を読み、``camera()`` で戻してからその座標に描く。
    ///
    /// 下は**同じ高さに置いた 3 つの立方体を、上から見下ろした**もの。正面から見た絵
    /// (``perspective()`` の 1 枚) では、どれが手前かは大きさの差でしか分からない —
    /// 見下ろすと**奥行きが上下のずれになる**ので、並びがそのまま位置として読める。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     // 上から見下ろす。奥行きの違いが上下のずれになる
    ///     camera(200, -150, 300, 200, 150, 0, 0, 1, 0)
    ///     // 同じ大きさの立方体を、横と奥行きだけ変えて 3 つ
    ///     for (x, z) in [(Float(105), Float(80)), (200, 0), (325, -80)] {
    ///         push {
    ///             translate(x, 150, z)
    ///             rotateY(0.6)
    ///             rotateX(0.35)
    ///             box(48)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 3 つの立方体が左下から右上へ階段のように並んでいる。奥に置いたものほど画面の上に写っている -->
    ///     ![3 つの立方体が左下から右上へ階段のように並んでいる。奥に置いたものほど画面の上に写っている](https://i.gyazo.com/2fcef1c426299169fee5c1bd2ce08ad4.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Parameters:
    ///   - eyeX: 見る位置。
    ///   - eyeY: 見る位置。
    ///   - eyeZ: 見る位置。**奥行きは手前が正**なので、正の値が画面の手前になる。
    ///   - centerX: 見ている先。
    ///   - centerY: 見ている先。
    ///   - centerZ: 見ている先。
    ///   - upX: どちらを上とするか。
    ///   - upY: どちらを上とするか。**縦軸は下向き**なので、`(0, 1, 0)` が普通の向きになる。
    ///   - upZ: どちらを上とするか。
    ///
    /// - Note: 視点は**フレームを越えない**。`draw()` の中で毎フレーム書く。
    ///   見る位置と見ている先が同じ・上方向が視線と重なるといった成り立たない指定は、
    ///   警告してそれまでの視点のまま続ける。
    // shot: 1 snippet=13204ba3 image=cfef61ff169667a5
    public func camera(
        _ eyeX: some ScalarConvertible, _ eyeY: some ScalarConvertible, _ eyeZ: some ScalarConvertible,
        _ centerX: some ScalarConvertible, _ centerY: some ScalarConvertible, _ centerZ: some ScalarConvertible,
        _ upX: some ScalarConvertible, _ upY: some ScalarConvertible, _ upZ: some ScalarConvertible
    ) {
        guard let canvas = liveCanvas() else { return }
        let (eyeX, eyeY, eyeZ, centerX, centerY, centerZ, upX, upY, upZ) = (eyeX.asFloat, eyeY.asFloat, eyeZ.asFloat, centerX.asFloat, centerY.asFloat, centerZ.asFloat, upX.asFloat, upY.asFloat, upZ.asFloat)
        canvas.camera(eyeX, eyeY, eyeZ, centerX, centerY, centerZ, upX, upY, upZ)
    }

    /// 見る位置・見ている先・上方向を、それぞれ `Vector3` で決める。
    ///
    /// ``camera(_:_:_:_:_:_:_:_:_:)`` に 3 つの値の成分を同じ順で渡すのと同じ視点になる。座標の読み方・
    /// 投影を残すこと・成り立たない指定の扱いもそちらと同じで、違うのは**どの数が何の値かを呼び出しの
    /// 行で読める**ことだけである。上方向は省けない (Processing の形と同じく、書いた値がそのまま効く)。
    ///
    /// ```swift
    /// // camera(200, -150, 300, 200, 150, 0, 0, 1, 0) と同じ視点
    /// camera(eye: Vector3(200, -150, 300), center: Vector3(200, 150, 0), up: Vector3(0, 1, 0))
    /// ```
    ///
    /// - Parameters:
    ///   - eye: 見る位置。
    ///   - center: 見ている先。
    ///   - up: どちらを上とするか。**縦軸は下向き**なので、`Vector3(0, 1, 0)` が普通の向きになる。
    // shot: 参照 camera(_:_:_:_:_:_:_:_:_:)
    public func camera(eye: Vector3, center: Vector3, up: Vector3) {
        guard let canvas = liveCanvas() else { return }
        canvas.camera(eye: eye, center: center, up: up)
    }

    /// いま効いている視点を、値として取る。
    ///
    /// 視点はフレームを越えないので、**複数の視点を持ちたければ値で持つ**。初期化の
    /// ときに作っておいて、毎フレーム ``setCamera(_:)`` で当てる。
    ///
    /// 下は初期化のときに既定の視点を値で取り、見る位置だけを左上へずらした 2 つ目を
    /// 作って、20 枚ごとに当て替えたもの。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     var views: [Camera] = []
    ///
    ///     func setup() {
    ///         let front = currentCamera
    ///         var above = front
    ///         above.eye += Vector3(-150, -200, 0)
    ///         views = [front, above]
    ///     }
    ///
    ///     func draw() {
    ///         setCamera(views[frameCount / 20 % 2])
    ///         background(23, 26, 31)
    ///         lights()
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         push {
    ///             translate(200, 150, 0)
    ///             box(110)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の立方体を、正面から見た四角い絵と、左上から見下ろして上と左の面が見える絵が、交互に切り替わる | frames=60 -->
    ///     ![橙色の立方体を、正面から見た四角い絵と、左上から見下ろして上と左の面が見える絵が、交互に切り替わる](https://i.gyazo.com/7c011d26ab0df9ce802420a42c02ce3f.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=c2908b1d image=70ca3bad5ecb9716
    public var currentCamera: Camera {
        liveCanvas(.read(returning: "the camera that fits a 1×1 surface"))?.currentCamera
            ?? Camera.fitting(width: 1, height: 1)
    }

    /// 作っておいた視点を当てる。
    ///
    /// **1 つのフレームに複数の視点を混ぜられる。** 視点を当てると、そこまでに置いた
    /// ものは**置いた時点の視点のまま**フラッシュされるためである。下は場面を斜めから
    /// 見て、目盛りだけ既定の視点へ戻して描いたもの — 戻したほうは奥行き 0 なので、
    /// 平面の図形と同じように座標どおりの長方形として出る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     let front = currentCamera
    ///     // 場面は斜めから見る
    ///     camera(200, -150, 300, 200, 150, 0, 0, 1, 0)
    ///     fill(242, 115, 64)
    ///     push {
    ///         translate(200, 150, 0)
    ///         rotateY(0.6)
    ///         box(120)
    ///     }
    ///     // 目盛りだけ既定の視点へ戻して描く
    ///     setCamera(front)
    ///     fill(89, 191, 242)
    ///     push {
    ///         translate(60, 250, 0)
    ///         plane(80, 24)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 斜めから見た橙色の立方体の下に、水色の細長い長方形が画面と平行に置かれている -->
    ///     ![斜めから見た橙色の立方体の下に、水色の細長い長方形が画面と平行に置かれている](https://i.gyazo.com/5d34b59acb744a0aea712c49b5c41827.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 視点は**フレームを越えない**。`draw()` の中で毎フレーム当てる。
    ///   見る位置と見ている先が同じ・上方向が視線と重なるといった成り立たない視点や、
    ///   ``perspective(_:_:_:_:)`` / ``ortho(_:_:_:_:_:_:)`` が受けない投影 (写す範囲が
    ///   潰れている・画角が 0 以下か π 以上・横 ÷ 縦の比か手前の面までの距離が 0 以下・
    ///   数でない値) を持つ値は、警告して丸ごと捨て、それまでの視点のまま続ける。
    ///
    /// - Note: **平面の図形もこの指定を通る** — 立体と同じ空間に置かれる。画面に重ねる 2D は、
    ///   ``camera()`` と ``perspective()`` で戻してから描く (``camera(_:_:_:_:_:_:_:_:_:)``)。
    // shot: 1 snippet=bb6efab1 image=68414e18ab2f39f6
    public func setCamera(_ camera: Camera) { liveCanvas()?.setCamera(camera) }

    /// 透視投影を既定へ戻す。
    ///
    /// 既定の画角・手前と奥の面は、**既定の視点の距離から導かれている**。
    ///
    /// 下はこの節のほかの絵と同じ場面を、既定の透視投影で写したもの。比べるときの
    /// 基準になる。**3 つの立方体は同じ大きさ**で、置いた奥行きだけが違う。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     // 投影を既定へ戻す
    ///     perspective()
    ///     // 同じ大きさの立方体を、横と奥行きだけ変えて 3 つ
    ///     for (x, z) in [(Float(105), Float(80)), (200, 0), (325, -80)] {
    ///         push {
    ///             translate(x, 150, z)
    ///             rotateY(0.6)
    ///             rotateX(0.35)
    ///             box(48)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ大きさの立方体が 3 つ。手前に置いたものほど大きく写っている -->
    ///     ![同じ大きさの立方体が 3 つ。手前に置いたものほど大きく写っている](https://i.gyazo.com/7baade35964b2d51e12b9b3b5341e2d0.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 投影は**フレームを越えない**。`draw()` の中で毎フレーム書く。
    // shot: 1 snippet=55783d4c image=7f3ddeb199d73cc2
    public func perspective() { liveCanvas()?.perspective() }

    /// 遠くのものほど小さく写す。
    ///
    /// 下の 2 枚は ``perspective()`` の絵と同じ場面で、引数だけを変えている。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     // 画角を広げる (既定は π/3)
    ///     perspective(1.6, width / height, 26, 2600)
    ///     // 同じ大きさの立方体を、横と奥行きだけ変えて 3 つ
    ///     for (x, z) in [(Float(105), Float(80)), (200, 0), (325, -80)] {
    ///         push {
    ///             translate(x, 150, z)
    ///             rotateY(0.6)
    ///             rotateX(0.35)
    ///             box(48)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 3 つの立方体がどれも小さくなり、画面の中央寄りに集まっている -->
    ///     ![3 つの立方体がどれも小さくなり、画面の中央寄りに集まっている](https://i.gyazo.com/415a58d7859a619f954732834748accf.png)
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
    ///     // 奥の面を手前へ寄せる
    ///     perspective(Float.pi / 3, width / height, 26, 300)
    ///     // 同じ大きさの立方体を、横と奥行きだけ変えて 3 つ
    ///     for (x, z) in [(Float(105), Float(80)), (200, 0), (325, -80)] {
    ///         push {
    ///             translate(x, 150, z)
    ///             rotateY(0.6)
    ///             rotateX(0.35)
    ///             box(48)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 立方体が 2 つしか写っていない。いちばん奥に置いた 3 つ目が消えている -->
    ///     ![立方体が 2 つしか写っていない。いちばん奥に置いた 3 つ目が消えている](https://i.gyazo.com/94c9c0c2e0a9b64a4db7a780584882c6.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Parameters:
    ///   - fieldOfView: 縦方向の画角 (ラジアン)。**広げるほど写る範囲が広がり、その
    ///     ぶん被写体は小さくなる。** 視点を動かさずに画角だけ変えても**遠近の強さは
    ///     変わらない** — 手前と奥の大きさの比を決めているのは、画角ではなく視点から
    ///     の距離である。
    ///   - aspect: 横 ÷ 縦の比。ふつうは `width / height`。**キャンバスの縦横比と違えると、立体は
    ///     伸びて写る** (キャンバスより小さくすると横に伸びる)。**立体の線の太さは伸びず、画面の画素の
    ///     まま**である — `strokeWeight` は画面の横にも縦にも、その画素の太さで出る。
    ///   - near: 手前の面までの距離。**これより手前は写らない。**
    ///   - far: 奥の面までの距離。**これより奥は写らない。**
    ///
    /// - Note: 投影は**フレームを越えない**。`draw()` の中で毎フレーム書く。
    ///
    /// - Note: **平面の図形もこの指定を通る** — 立体と同じ空間に置かれる。画面に重ねる 2D は、
    ///   ``perspective()`` で写し方を戻してから描く (``camera(_:_:_:_:_:_:_:_:_:)``)。
    // shot: 1 snippet=3a4d0190 image=749a66fcc215d52c
    // shot: 2 snippet=f4171074 image=ecbd0ec4876ef7aa
    public func perspective(_ fieldOfView: some ScalarConvertible, _ aspect: some ScalarConvertible, _ near: some ScalarConvertible, _ far: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (fieldOfView, aspect, near, far) = (fieldOfView.asFloat, aspect.asFloat, near.asFloat, far.asFloat)
        canvas.perspective(fieldOfView, aspect, near, far)
    }

    /// 遠くのものほど小さく写す。4 つの数を、ラベルを付けて渡す。
    ///
    /// ``perspective(_:_:_:_:)`` に同じ値を同じ順で渡すのと同じ投影になる。値の意味・受けない値の扱いも
    /// そちらと同じで、違うのは**どの数が画角でどれが奥の面かを呼び出しの行で読める**ことだけである。
    /// ラベルは ``Camera/Projection/perspective(fieldOfView:aspect:near:far:)`` と揃えてある。
    ///
    /// ```swift
    /// // perspective(1.6, width / height, 26, 2600) と同じ投影
    /// perspective(fieldOfView: 1.6, aspect: width / height, near: 26, far: 2600)
    /// ```
    // shot: 参照 perspective(_:_:_:_:)
    public func perspective(
        fieldOfView: some ScalarConvertible, aspect: some ScalarConvertible, near: some ScalarConvertible, far: some ScalarConvertible
    ) {
        guard let canvas = liveCanvas() else { return }
        canvas.perspective(fieldOfView: fieldOfView.asFloat, aspect: aspect.asFloat, near: near.asFloat, far: far.asFloat)
    }

    /// 平行投影を既定へ戻す。
    ///
    /// 範囲は**既定の視点を中心にキャンバス 1 枚ぶん**である。だから `ortho()` だけを書いても
    /// 被写体は隅へ寄らず、奥に置いたものも切れない。奥行き 0 に置いたものが平面の
    /// 図形と重なる性質も、透視投影の既定と同じように成り立つ。
    ///
    /// ``perspective()`` の絵と同じ場面である。**奥行きが違っても大きさが変わらない**
    /// ので、3 つの立方体は同じ幅で並ぶ。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     // 平行投影へ切り替える
    ///     ortho()
    ///     // 同じ大きさの立方体を、横と奥行きだけ変えて 3 つ
    ///     for (x, z) in [(Float(105), Float(80)), (200, 0), (325, -80)] {
    ///         push {
    ///             translate(x, 150, z)
    ///             rotateY(0.6)
    ///             rotateX(0.35)
    ///             box(48)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 3 つの立方体が同じ大きさで横に並んでいる。奥に置いたものも小さくなっていない -->
    ///     ![3 つの立方体が同じ大きさで横に並んでいる。奥に置いたものも小さくなっていない](https://i.gyazo.com/89f06f2390ce59040ade4a77bf6d15ff.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 投影は**フレームを越えない**。`draw()` の中で毎フレーム書く。
    // shot: 1 snippet=54ae93a5 image=fa77f51658d54604
    public func ortho() { liveCanvas()?.ortho() }

    /// 距離によらず同じ大きさで写す。
    ///
    /// 範囲は**視点から見た座標**で与える。
    ///
    /// ```swift
    /// // 面 1 枚ぶんを、視点を中心に写す (ortho() と同じ範囲)
    /// ortho(-width / 2, width / 2, height / 2, -height / 2, 60, 6000)
    /// ```
    ///
    /// **範囲を広げるほど小さく写る。** 下は ``ortho()`` と同じ場面を、キャンバス 1 枚半ぶんの
    /// 範囲で写したもの。3 つとも同じ幅である点は変わらない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     // 面 1 枚ぶんより広い範囲を写す (既定は 400×300 ぶん)
    ///     ortho(-300, 300, 225, -225, 60, 2600)
    ///     // 同じ大きさの立方体を、横と奥行きだけ変えて 3 つ
    ///     for (x, z) in [(Float(105), Float(80)), (200, 0), (325, -80)] {
    ///         push {
    ///             translate(x, 150, z)
    ///             rotateY(0.6)
    ///             rotateX(0.35)
    ///             box(48)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 3 つの立方体が同じ大きさで並んでいる。ortho() の絵より一回り小さく、中央へ寄っている -->
    ///     ![3 つの立方体が同じ大きさで並んでいる。ortho() の絵より一回り小さく、中央へ寄っている](https://i.gyazo.com/799bf84fb75e0aa0e4009c9cf717a4ec.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Parameters:
    ///   - left: 画面の左端に来る位置。
    ///   - right: 画面の右端に来る位置。
    ///   - bottom: **画面の下端**に来る位置。
    ///   - top: **画面の上端**に来る位置。
    ///   - near: 手前の面までの距離。これより手前は写らない。
    ///   - far: 奥の面までの距離。これより奥は写らない。
    ///
    /// - Important: 縦軸が下向きなので、**`top` のほうが `bottom` より小さい数**になる。
    ///   引数は画面の側を正として読む — `top` は画面の上端であって、行列の慣行で言う
    ///   上側ではない。取り違えても警告は出ず、絵が上下反転するだけなので注意する
    ///   (閉じた立体も、手前の面が見えたまま反転する)。
    ///
    /// - Note: 範囲の横 ÷ 縦をキャンバスの縦横比と違えると、立体は伸びて写る (キャンバスより横を狭くすると
    ///   横に伸びる)。**立体の線の太さは伸びず、画面の画素のまま**である — `strokeWeight` は
    ///   画面の横にも縦にも、その画素の太さで出る。
    ///
    /// - Note: 投影は**フレームを越えない**。`draw()` の中で毎フレーム書く。
    ///
    /// - Note: **平面の図形もこの指定を通る** — 立体と同じ空間に置かれる。画面に重ねる 2D は、
    ///   ``perspective()`` で写し方を戻してから描く (``camera(_:_:_:_:_:_:_:_:_:)``)。
    // shot: 1 snippet=c3c58354 image=93db50d865610d0e
    public func ortho(
        _ left: some ScalarConvertible, _ right: some ScalarConvertible, _ bottom: some ScalarConvertible, _ top: some ScalarConvertible, _ near: some ScalarConvertible, _ far: some ScalarConvertible
    ) {
        guard let canvas = liveCanvas() else { return }
        let (left, right, bottom, top, near, far) = (left.asFloat, right.asFloat, bottom.asFloat, top.asFloat, near.asFloat, far.asFloat)
        canvas.ortho(left, right, bottom, top, near, far)
    }

    /// 距離によらず同じ大きさで写す。範囲の 6 つの数を、ラベルを付けて渡す。
    ///
    /// ``ortho(_:_:_:_:_:_:)`` に同じ値を同じ順で渡すのと同じ投影になる。値の意味・受けない値の扱いも
    /// そちらと同じで、違うのは**どの数がどの端かを呼び出しの行で読める**ことだけである。ラベルは
    /// ``Camera/Projection/orthographic(left:right:bottom:top:near:far:)`` と揃えてある。
    ///
    /// ```swift
    /// // ortho(-300, 300, 225, -225, 60, 2600) と同じ投影
    /// ortho(left: -300, right: 300, bottom: 225, top: -225, near: 60, far: 2600)
    /// ```
    ///
    /// - Important: 縦軸が下向きなので、**`top` のほうが `bottom` より小さい数**になる
    ///   (``ortho(_:_:_:_:_:_:)`` と同じ)。ラベルがあっても、値の向きは Processing の形のまま読む。
    // shot: 参照 ortho(_:_:_:_:_:_:)
    public func ortho(
        left: some ScalarConvertible, right: some ScalarConvertible, bottom: some ScalarConvertible, top: some ScalarConvertible,
        near: some ScalarConvertible, far: some ScalarConvertible
    ) {
        guard let canvas = liveCanvas() else { return }
        canvas.ortho(
            left: left.asFloat, right: right.asFloat, bottom: bottom.asFloat, top: top.asFloat, near: near.asFloat, far: far.asFloat)
    }

    /// 遠くのものほど小さく写す。写す範囲を、手前の面の上の 4 つの端で決める。Processing の `frustum()` に当たる。
    ///
    /// ``perspective(_:_:_:_:)`` は視線が写す範囲の真ん中を通る形しか書けない。こちらは**範囲を片寄せできる** ので、
    /// 画面の一部だけを大きく写したり、横に並べた複数の画面へ 1 つの場面を分けて写したりできる。
    ///
    /// 下は ``perspective()`` の絵と同じ場面から、右半分の真ん中を 2 倍に写したもの。視点は動かしていないので、
    /// 立方体の見える向きも、大きさの比も変わらない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     // 手前の面で、perspective() が写す範囲の半分の幅と高さ
    ///     let near: Float = 26
    ///     let halfHeight = near * tan(Float.pi / 6)
    ///     let halfWidth = halfHeight * width / height
    ///     // 左の端を視線の上に置き、右半分だけを写す
    ///     frustum(0, halfWidth, halfHeight / 2, -halfHeight / 2, near, 2600)
    ///     // 同じ大きさの立方体を、横と奥行きだけ変えて 3 つ
    ///     for (x, z) in [(Float(105), Float(80)), (200, 0), (325, -80)] {
    ///         push {
    ///             translate(x, 150, z)
    ///             rotateY(0.6)
    ///             rotateX(0.35)
    ///             box(48)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左端で半分に切れた大きな立方体と、右寄りにひと回り小さい立方体。perspective() の絵の右半分を 2 倍にした絵になっている -->
    ///     ![左端で半分に切れた大きな立方体と、右寄りにひと回り小さい立方体。perspective() の絵の右半分を 2 倍にした絵になっている](https://i.gyazo.com/f29e8d1e1d50bfcfb71a8eb66260dbd5.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 端は**視線からの隔たり**で、手前の面 (`near` の距離) の上で測る。範囲が視線の上下・左右で対称なら
    /// ``perspective(_:_:_:_:)`` と同じ絵になる — 画角が `fov` なら、端は `near * tan(fov / 2)` である。
    /// `near` だけを変えると写る範囲も変わるので、端も同じ比で変える。
    ///
    /// - Parameters:
    ///   - left: 画面の左端に来る位置。
    ///   - right: 画面の右端に来る位置。
    ///   - bottom: **画面の下端**に来る位置。
    ///   - top: **画面の上端**に来る位置。
    ///   - near: 手前の面までの距離。0 より大きい数で渡す。これより手前は写らない。
    ///   - far: 奥の面までの距離。`near` より大きい数で渡す。これより奥は写らない。
    ///
    /// - Important: 縦軸が下向きなので、**`top` のほうが `bottom` より小さい数**になる
    ///   (``ortho(_:_:_:_:_:_:)`` と同じ)。引数は画面の側を正として読む。取り違えても警告は出ず、絵が上下反転する。
    ///   Processing の `frustum()` は `bottom` に小さい数を渡すので、移すときは `bottom` と `top` の符号を反転する
    ///   (`frustum(-10, 0, 0, 10, 10, 200)` なら `frustum(-10, 0, 0, -10, 10, 200)`)。
    ///
    /// - Note: 範囲の横 ÷ 縦をキャンバスの縦横比と違えると、立体は伸びて写る。**立体の線の太さは伸びず、画面の
    ///   画素のまま**である。
    ///
    /// - Note: 幅か高さが 0 の範囲・0 以下の `near`・`near` 以下の `far`・数でない値は受けない。1 度だけ警告して、
    ///   前の投影のまま描く。
    ///
    /// - Note: 投影は**フレームを越えない**。`draw()` の中で毎フレーム書く。平面の図形もこの指定を通る
    ///   (``perspective(_:_:_:_:)``)。
    // shot: 1 snippet=cdd65ae7 image=a569ffe103049699
    public func frustum(
        _ left: some ScalarConvertible, _ right: some ScalarConvertible, _ bottom: some ScalarConvertible, _ top: some ScalarConvertible, _ near: some ScalarConvertible, _ far: some ScalarConvertible
    ) {
        guard let canvas = liveCanvas() else { return }
        let (left, right, bottom, top, near, far) = (left.asFloat, right.asFloat, bottom.asFloat, top.asFloat, near.asFloat, far.asFloat)
        canvas.frustum(left, right, bottom, top, near, far)
    }

    /// 遠くのものほど小さく写す。写す範囲の 6 つの数を、ラベルを付けて渡す。
    ///
    /// ``frustum(_:_:_:_:_:_:)`` に同じ値を同じ順で渡すのと同じ投影になる。値の意味・受けない値の扱いも
    /// そちらと同じで、違うのは**どの数がどの端かを呼び出しの行で読める**ことだけである。ラベルは
    /// ``Camera/Projection/frustum(left:right:bottom:top:near:far:)`` と揃えてある。
    ///
    /// ```swift
    /// // frustum(0, 20, 7.5, -7.5, 26, 2600) と同じ投影
    /// frustum(left: 0, right: 20, bottom: 7.5, top: -7.5, near: 26, far: 2600)
    /// ```
    ///
    /// - Important: 縦軸が下向きなので、**`top` のほうが `bottom` より小さい数**になる
    ///   (``frustum(_:_:_:_:_:_:)`` と同じ)。
    // shot: 参照 frustum(_:_:_:_:_:_:)
    public func frustum(
        left: some ScalarConvertible, right: some ScalarConvertible, bottom: some ScalarConvertible, top: some ScalarConvertible,
        near: some ScalarConvertible, far: some ScalarConvertible
    ) {
        guard let canvas = liveCanvas() else { return }
        canvas.frustum(
            left: left.asFloat, right: right.asFloat, bottom: bottom.asFloat, top: top.asFloat, near: near.asFloat, far: far.asFloat)
    }

    /// 床の格子と 3 本の軸を出し、立体の空間の向きを読めるようにする。
    ///
    /// 縦軸が**下向き**・奥行きが**手前で正**という空間は Processing と同じだが、
    /// three.js や Blender から来ると読み違えやすい。`draw()` に 1 行書くと、キャンバスの中心・奥行き 0
    /// (`(width / 2, height / 2, 0)`、既定の視点と ``orbit`` の見ている先と同じ所) を通る
    /// 水平の面 (xz の面) に格子が出て、そこから 3 本の軸が伸びる。**軸の色は x が赤・y が緑・
    /// z が青** (p5.js と同じ)。緑の軸が**画面の下へ**伸びるのが、縦軸が下向きであることの目印である。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     // 斜め上から見下ろす
    ///     camera(200, -150, 300, 200, 150, 0, 0, 1, 0)
    ///     debugMode()
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     push {
    ///         translate(260, 120, -60)
    ///         box(50)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 斜め上から見た灰色の床の格子の中央から、赤・緑・青の短い軸が伸び、緑は下へ向かう。格子の右奥の上に橙色の箱が浮く -->
    ///     ![斜め上から見た灰色の床の格子の中央から、赤・緑・青の短い軸が伸び、緑は下へ向かう。格子の右奥の上に橙色の箱が浮く](https://i.gyazo.com/1e873d4ede75b1431f54e6d6554890d2.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - 格子: 1 辺がキャンバスの短いほうの辺と同じ長さで、10 に割る。灰色で、太さは 1 画素
    /// - 軸: 中心から +x・+y・+z へ、キャンバスの短いほうの辺の 1/4 の長さ。太さは 2 画素
    ///
    /// 描くのは**そのフレームの終わり**で、**そのフレームで最初に立体を置いたときの視点と投影から
    /// 見た位置に出る** (立体を置かないフレームでは、フレームの終わりの視点から)。立体を置いた後に
    /// 視点を変えても動かない — 名札や手元の表示を書く前に ``camera()`` と ``perspective()`` で
    /// 視点を戻してよい。立体の途中で視点を変えても後の視点には引っぱられず、画素を読む区切りが
    /// 入っても変わらない (影の範囲の中心と同じ決め方)。立体の陰に入れば隠れる。`translate()` などの変換・`stroke()` などのスタイル・``shader(_:)`` は効かない
    /// (書いた値はそのまま次の図形に効き続ける)。大きさや分割を選ぶ引数はまだ無い。
    ///
    /// - Note: **シーンの記述なので、`draw()` の中で毎フレーム書く。** 書かなかったフレームには
    ///   出ない。p5.js は `setup()` で 1 度だけ書く形だが、ここでは `setup()` や止まっている
    ///   間の入力のコールバックで書くと、ほかのシーンの記述 (``camera()``・``lights()`` など) と
    ///   同じく警告して無視される。同じフレームで後から消すときは ``noDebugMode()``。
    // shot: 1 snippet=503bc3f4 image=f636fa1e62438f22
    public func debugMode() { liveCanvas()?.debugMode() }

    /// このフレームでは、``debugMode()`` の格子と軸を出さない。
    ///
    /// **同じフレームで後に書いたほうが勝つ。** `debugMode()` の後に書けば消え、前に書いても
    /// 何も起きない。書かなかったフレームには最初から出ないので、出したくないときは
    /// `debugMode()` を書かなければ足りる — これは、いつも `debugMode()` を書く部品の後で、
    /// そのフレームだけ消したいときの API である。
    ///
    /// <!-- example: 文脈 var showsGuides = false -->
    /// ```swift
    /// debugMode()
    /// if !showsGuides { noDebugMode() }   // 切り替えで消す
    /// ```
    ///
    /// - Note: ``debugMode()`` と同じくシーンの記述で、`draw()` の外で書くと警告して無視される。
    // shot: 参照 debugMode()
    public func noDebugMode() { liveCanvas()?.noDebugMode() }
}
