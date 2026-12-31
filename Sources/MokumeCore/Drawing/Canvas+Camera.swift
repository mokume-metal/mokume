// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

// どこから、どう見るかを決める。**視点はシーンの記述なのでフレームを越えない**
// ([ADR-0021] 決定 4)。寿命と空間の取り方は ``Camera`` と同 ADR が定める。
//
// [ADR-0021]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0021-solid-space-and-frame-assembly.md
extension Canvas {

    // 視点だけを既定へ戻す。投影は残す。
    public func camera() {
        // **いまの投影から始める** — 9 引数の形と同じ組み立て方。既定の視点を丸ごと
        // 当てると、`ortho()` で決めた写し方まで既定の透視へ戻る (#1371)
        let fitting = defaultCamera
        var camera = currentCamera
        camera.eye = fitting.eye
        camera.center = fitting.center
        camera.up = fitting.up
        apply(camera, name: "camera")
    }

    // 見る位置・見ている先・上方向を決める。
    public func camera(
        _ eyeX: some ScalarConvertible, _ eyeY: some ScalarConvertible, _ eyeZ: some ScalarConvertible,
        _ centerX: some ScalarConvertible, _ centerY: some ScalarConvertible, _ centerZ: some ScalarConvertible,
        _ upX: some ScalarConvertible, _ upY: some ScalarConvertible, _ upZ: some ScalarConvertible
    ) {
        let (eyeX, eyeY, eyeZ, centerX, centerY, centerZ, upX, upY, upZ) = (eyeX.asFloat, eyeY.asFloat, eyeZ.asFloat, centerX.asFloat, centerY.asFloat, centerZ.asFloat, upX.asFloat, upY.asFloat, upZ.asFloat)
        var camera = currentCamera
        camera.eye = Vector3(SIMD3(eyeX, eyeY, eyeZ))
        camera.center = Vector3(SIMD3(centerX, centerY, centerZ))
        camera.up = Vector3(SIMD3(upX, upY, upZ))
        apply(camera, name: "camera")
    }

    /// 見る位置・見ている先・上方向を `Vector3` で決める。``camera(_:_:_:_:_:_:_:_:_:)`` に
    /// 3 つの値の成分を渡すのと同じ (#3778)。
    public func camera(eye: Vector3, center: Vector3, up: Vector3) {
        camera(eye.x, eye.y, eye.z, center.x, center.y, center.z, up.x, up.y, up.z)
    }

    // 作っておいた視点を当てる。
    public func setCamera(_ camera: Camera) {
        apply(camera, name: "setCamera")
    }

    // 透視投影を既定へ戻す。
    public func perspective() {
        apply(replacingProjection: Camera.defaultPerspective(width: width, height: height))
    }

    // 遠くのものほど小さく写す。
    public func perspective(_ fieldOfView: some ScalarConvertible, _ aspect: some ScalarConvertible, _ near: some ScalarConvertible, _ far: some ScalarConvertible) {
        let (fieldOfView, aspect, near, far) = (fieldOfView.asFloat, aspect.asFloat, near.asFloat, far.asFloat)
        apply(
            replacingProjection: .perspective(
                fieldOfView: fieldOfView, aspect: aspect, near: near, far: far))
    }

    /// 遠くのものほど小さく写す。``perspective(_:_:_:_:)`` に同じ順で渡すのと同じ (#3779)。
    public func perspective(
        fieldOfView: some ScalarConvertible, aspect: some ScalarConvertible, near: some ScalarConvertible, far: some ScalarConvertible
    ) {
        perspective(fieldOfView, aspect, near, far)
    }

    // 平行投影を既定へ戻す。
    public func ortho() {
        apply(replacingProjection: Camera.defaultOrthographic(width: width, height: height))
    }

    // 距離によらず同じ大きさで写す。
    public func ortho(
        _ left: some ScalarConvertible, _ right: some ScalarConvertible, _ bottom: some ScalarConvertible, _ top: some ScalarConvertible, _ near: some ScalarConvertible, _ far: some ScalarConvertible
    ) {
        let (left, right, bottom, top, near, far) = (left.asFloat, right.asFloat, bottom.asFloat, top.asFloat, near.asFloat, far.asFloat)
        apply(
            replacingProjection: .orthographic(
                left: left, right: right, bottom: bottom, top: top, near: near, far: far))
    }

    /// 距離によらず同じ大きさで写す。``ortho(_:_:_:_:_:_:)`` に同じ順で渡すのと同じ (#3779)。
    public func ortho(
        left: some ScalarConvertible, right: some ScalarConvertible, bottom: some ScalarConvertible, top: some ScalarConvertible,
        near: some ScalarConvertible, far: some ScalarConvertible
    ) {
        ortho(left, right, bottom, top, near, far)
    }

    // 遠くのものほど小さく写す。写す範囲を、手前の面の上の端で与える。
    public func frustum(
        _ left: some ScalarConvertible, _ right: some ScalarConvertible, _ bottom: some ScalarConvertible, _ top: some ScalarConvertible, _ near: some ScalarConvertible, _ far: some ScalarConvertible
    ) {
        let (left, right, bottom, top, near, far) = (left.asFloat, right.asFloat, bottom.asFloat, top.asFloat, near.asFloat, far.asFloat)
        apply(
            replacingProjection: .frustum(
                left: left, right: right, bottom: bottom, top: top, near: near, far: far))
    }

    /// 写す範囲を、手前の面の上の端で与える。``frustum(_:_:_:_:_:_:)`` に同じ順で渡すのと同じ。
    public func frustum(
        left: some ScalarConvertible, right: some ScalarConvertible, bottom: some ScalarConvertible, top: some ScalarConvertible,
        near: some ScalarConvertible, far: some ScalarConvertible
    ) {
        frustum(left, right, bottom, top, near, far)
    }

    // MARK: - 当てる

    /// 視点を当てる。**列をその場で閉じる**ので、既に置いた立体は置いた時点の視点で
    /// 描かれる ([ADR-0021] 決定 2 の「記録した列だけで絵が決まる」)。
    ///
    /// フレームの外に書かれた視点は、
    /// どのフレームにも属さないので警告して無視する (同 決定 4)。黙って捨てると「書いたのに
    /// 効かない」だけが残る。
    ///
    /// **投影も `perspective()` / `ortho()` / `frustum()` と同じ述語で検める** ([#1495])。値ごと当てる口
    /// (`setCamera(_:)`) は投影を持ち込めるので、ここで見ないと 2 つの口の受ける範囲がずれる。
    /// 断ったら値を丸ごと捨てる — 視点だけが当たると、どこまで効いたかが読めない。
    ///
    /// [#1495]: https://github.com/mokume-metal/mokume/issues/1495
    private func apply(_ camera: Camera, name: String) {
        guard admits(.camera) else { return }
        guard camera.isUsable else { return warnBadCamera(name) }
        guard Self.isUsable(camera.projection) else { return warnBadCameraProjection(name) }
        closeAndStore(camera)
    }

    /// 投影だけを差し替える。**視点の位置は動かさない** — どこから見るかと、どう写すかは
    /// 別の指定なので、片方を書いたときにもう片方が既定へ戻ると驚きになる。
    private func apply(replacingProjection projection: Camera.Projection) {
        guard admits(.camera) else { return }
        guard Self.isUsable(projection) else { return warnBadProjection(projection) }
        var camera = currentCamera
        camera.projection = projection
        closeAndStore(camera)
    }

    /// 効いている視点を差し替える。**閉じるのは、いま効いている視点とビット列まで違うときだけ**
    /// (#2789)。列が持つ視点は閉じた時点の ``currentCamera`` なので、同じ視点を当て直しても列は
    /// 変わらない。控えは同じときも書く — 既定の視点を当てた後に面の大きさが変わっても、
    /// 当てた値のまま残る従来の振る舞いを保つ。
    private func closeAndStore(_ camera: Camera) {
        if !currentCamera.isBitwiseEqual(to: camera) { closeBatch() }
        cameraStorage = camera
    }

    /// 投影として成り立つか。**範囲が潰れていると絵が丸ごと消える**ので、当てる前に見る。
    ///
    /// **述語はここ 1 つで、投影を差し替える口と値ごと当てる口の 2 つの経路がこれを呼ぶ**
    /// ([#1495])。口ごとに持つと、受ける範囲が黙ってずれる。
    ///
    /// [#1495]: https://github.com/mokume-metal/mokume/issues/1495
    private static func isUsable(_ projection: Camera.Projection) -> Bool {
        switch projection {
        case let .perspective(fieldOfView, aspect, near, far):
            guard Camera.isDrawable(fieldOfView, aspect, near, far) else { return false }
            return fieldOfView > 0 && fieldOfView < .pi && aspect > 0 && near > 0 && far > near
        case let .orthographic(left, right, bottom, top, near, far):
            guard Camera.isDrawable(left, right, bottom, top, near, far) else { return false }
            return left != right && bottom != top && near != far
        case let .frustum(left, right, bottom, top, near, far):
            guard Camera.isDrawable(left, right, bottom, top, near, far) else { return false }
            return left != right && bottom != top && near > 0 && far > near
        }
    }

    /// 成り立たない視点を、初回だけ知らせる。描画は投げずに、いまの視点のまま続ける。
    private func warnBadCamera(_ name: String) {
        warnOnce(
            .badCamera,
            "\(name)(): the eye and what it looks at are the same, or up lines up with the view "
                + "direction, or a value is not a number, so the camera was left as it was")
    }

    /// 値ごと当てた視点の投影が成り立たないことを、初回だけ知らせる。視点の側は成り立って
    /// いても値を丸ごと捨てるので、文面は視点が残ったことを言う。
    private func warnBadCameraProjection(_ name: String) {
        warnOnce(
            .badCamera,
            "\(name)(): the projection is one that perspective(), ortho() and frustum() refuse (the range being "
                + "captured is collapsed, or a value is out of range or not a number), so the camera "
                + "was left as it was")
    }

    /// 成り立たない投影を、初回だけ知らせる。
    private func warnBadProjection(_ projection: Camera.Projection) {
        let name: String
        switch projection {
        case .perspective: name = "perspective"
        case .orthographic: name = "ortho"
        case .frustum: name = "frustum"
        }
        warnOnce(
            .badCamera,
            "\(name)(): the range being captured is collapsed, or a value is out of range or not a number, "
                + "so the projection was left as it was")
    }
}
