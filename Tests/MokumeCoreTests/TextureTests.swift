// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing
import simd

@testable import MokumeCore

/// 焼いた絵を面に貼る口の検査。GPU を要する。
///
/// ## 何をどこで見るか
///
/// 貼れているかの判定は目が担う ([ADR-0019] 決定 1)。ここが見るのは**目には
/// 判定できない性質**である:
///
/// - 貼っていないときの頂点が、貼る口が無かった頃と**同一**であること
///   (絵は変わらないので、絵からは判定できない)
/// - 貼る絵が**塗りにしか効かない**こと (輪郭・字・周囲は焼き場を読み続ける)。
///   列の読む面を数えるので、色の似た絵に紛れない
/// - 組み込みの形が持つ読み取り位置が 0…1 に収まり、継ぎ目が 1 で閉じること
///
/// 貼った絵が正しい向きで出ることだけは画素で見る — 上下が逆でも「貼れてはいる」
/// ので、構造からは判定できないためである。
///
/// [ADR-0019]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0019-drawing-verification.md
@Suite(
    "貼る絵",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct TextureTests {
    private let black = Color.linear(red: 0, green: 0, blue: 0)
    private let white = Color.linear(red: 1, green: 1, blue: 1)
    private let red = Color.linear(red: 1, green: 0, blue: 0)

    private func makeCanvas(width: Int = 64, height: Int = 64) throws -> Canvas {
        try CanvasFixture.make(gpu: RenderDevice(), width: width, height: height)
    }

    private func pixels(of canvas: Canvas) throws -> DisplayImage {
        try canvas.target.encodeForDisplay()
    }

    /// 4 つの区画をそれぞれ 1 色で塗った絵。**どの隅がどこへ行ったかが読める。**
    ///
    /// 左上 赤 / 右上 緑 / 左下 青 / 右下 白。
    ///
    /// 色は作業空間の原色 (`.linear`) で書く。純色のまま 255 / 0 に出るので、どの区画が
    /// どこへ行ったかを完全一致で読める (色の入口は ColorSurfaceTests が見る — #911)。
    private func makeQuadrants(_ canvas: Canvas, size: Int = 16) throws -> Image {
        let image = try canvas.createImage(size, size)
        let half = size / 2
        for y in 0..<size {
            for x in 0..<size {
                let color: Color =
                    switch (x < half, y < half) {
                    case (true, true): .linear(red: 1, green: 0, blue: 0)
                    case (false, true): .linear(red: 0, green: 1, blue: 0)
                    case (true, false): .linear(red: 0, green: 0, blue: 1)
                    case (false, false): .linear(red: 1, green: 1, blue: 1)
                    }
                image.set(x, y, color)
            }
        }
        return image
    }

    // MARK: - 貼っていないときは何も変わらない

    @Test("貼る絵を束ねていなければ、頂点は 1 つも変わらない")
    func withoutATextureTheVerticesAreUnchanged() throws {
        func trace(bindingThenClearing: Bool) throws -> ([ShapeVertex], [SolidVertex]) {
            let canvas = try makeCanvas()
            var flat: [ShapeVertex] = []
            var solid: [SolidVertex] = []
            try canvas.draw {
                if bindingThenClearing {
                    let image = creating({ try self.makeQuadrants(canvas) })
                    if let image { canvas.texture(image) }
                    canvas.noTexture()
                }
                canvas.fill(self.red)
                canvas.stroke(self.white)
                // 四角形は三角形の経路で積まれる (矩形は距離関数で描くので頂点を持たない — #752)
                canvas.quad(4, 4, 24, 4, 24, 16, 4, 16)
                canvas.push()
                canvas.translate(32, 32, 0)
                canvas.box(10)
                canvas.pop()
                flat = canvas.vertices
                solid = canvas.solidVertices
            }
            return (flat, solid)
        }

        let plain = try trace(bindingThenClearing: false)
        let cleared = try trace(bindingThenClearing: true)

        // **束ねて外した後も、束ねたことが無いのと 1 ビットも変わらない**
        #expect(plain.0.count == cleared.0.count)
        #expect(plain.1.count == cleared.1.count)
        #expect(zip(plain.0, cleared.0).allSatisfy { $0.uv == $1.uv })
        #expect(zip(plain.1, cleared.1).allSatisfy { $0.uv == $1.uv })
        // 焼き場の白い区画を指したままであること (立体も平面も同じ 1 点)
        #expect(plain.1.allSatisfy { $0.uv == plain.0[0].uv })
    }

    // MARK: - 効く先

    @Test("束ねると塗りの列だけが絵の面を読み、輪郭の列は焼き場のまま")
    func onlyFillsReadThePastedImage() throws {
        let canvas = try makeCanvas()
        var readsImage: [Bool] = []
        try canvas.draw {
            let image = creating({ try self.makeQuadrants(canvas) })
            guard let image else { return }
            canvas.texture(image)
            canvas.fill(self.white)
            canvas.stroke(self.red)
            canvas.strokeWeight(4)
            canvas.rect(8, 8, 32, 32)
            canvas.closeBatch()
            readsImage = canvas.batches.map { $0.run.texture.texture === image.texture }
        }

        // 塗りと輪郭で列が分かれ、**先に置いた塗りだけ**が絵を読む
        #expect(readsImage == [true, false])
    }

    @Test("字には貼られない")
    func textIsNeverPasted() throws {
        let canvas = try makeCanvas()
        var readsImage: [Bool] = []
        try canvas.draw {
            let image = creating({ try self.makeQuadrants(canvas) })
            guard let image else { return }
            canvas.texture(image)
            canvas.fill(self.white)
            canvas.textSize(12)
            canvas.text("あ", 4, 20)
            canvas.closeBatch()
            readsImage = canvas.batches.map { $0.run.texture.texture === image.texture }
        }
        #expect(!readsImage.isEmpty)
        #expect(readsImage.allSatisfy { !$0 })
    }

    @Test("周囲そのものには貼られない")
    func theSurroundingsAreNeverPasted() throws {
        let canvas = try makeCanvas()
        var readsImage: [Bool] = []
        try canvas.draw {
            let image = creating({ try self.makeQuadrants(canvas) })
            guard let image else { return }
            canvas.texture(image)
            // 周囲そのものを出すのは「背景として描く」ほう
            canvas.background(Surroundings.sky)
            canvas.closeBatch()
            readsImage = canvas.batches.map { $0.run.texture.texture === image.texture }
        }
        #expect(!readsImage.isEmpty)
        #expect(readsImage.allSatisfy { !$0 })
    }

    // MARK: - 寿命

    @Test("貼る絵は積める")
    func thePastedImageIsPartOfTheStyle() throws {
        let canvas = try makeCanvas()
        try canvas.draw {
            let image = creating({ try self.makeQuadrants(canvas) })
            guard let image else { return }
            canvas.push()
            canvas.texture(image)
            #expect(canvas.style.picture?.texture === image.texture)
            canvas.pop()
            #expect(canvas.style.picture == nil)

            canvas.texture(image)
            canvas.noTexture()
            #expect(canvas.style.picture == nil)
        }
    }

    // MARK: - 組み込みの形が持つ読み取り位置

    @Test(
        "組み込みの形の読み取り位置は 0…1 に収まる",
        arguments: [
            SolidShape.box(width: 20, height: 30, depth: 40),
            .plane(width: 20, height: 30),
            .sphere(radius: 10, detail: 12),
            .ellipsoid(radiusX: 10, radiusY: 25, radiusZ: 6, detail: 12),
            .cylinder(radius: 10, height: 20, detail: 12),
            .cone(radius: 10, height: 20, detail: 12),
            .torus(ringRadius: 10, tubeRadius: 3, detail: 12),
        ])
    func builtInShapesStayInsideTheImage(_ shape: SolidShape) throws {
        let mesh = shape.make()
        #expect(!mesh.points.isEmpty)
        for point in mesh.points {
            #expect(point.uv.x >= 0 && point.uv.x <= 1)
            #expect(point.uv.y >= 0 && point.uv.y <= 1)
        }
        // **端まで使う。** 縮こまっていると、貼った絵の一部しか出ない
        #expect(mesh.points.contains { $0.uv.x >= 0.999 })
        #expect(mesh.points.contains { $0.uv.y >= 0.999 })
    }

    @Test("箱は 6 面それぞれに 1 枚ずつ収める")
    func aBoxCarriesOneImagePerFace() throws {
        let mesh = SolidShape.box(width: 20, height: 20, depth: 20).make()
        // 6 面 × 2 枚 × 3 点
        #expect(mesh.points.count == 36)
        for face in 0..<6 {
            let corners = Set(
                mesh.points[(face * 6)..<(face * 6 + 6)].map { SIMD2($0.uv.x, $0.uv.y) })
            #expect(corners == [SIMD2(0, 0), SIMD2(0, 1), SIMD2(1, 1), SIMD2(1, 0)])
        }
    }

    @Test("球の継ぎ目は 0 ではなく 1 で閉じる")
    func theSphereSeamClosesAtOne() throws {
        let mesh = SolidShape.sphere(radius: 10, detail: 8).make()
        // 一周の最後の帯が 0 へ戻ると、その 1 枚だけに絵の全部が押し込まれる
        #expect(mesh.points.contains { $0.uv.x == 1 })
    }

    // MARK: - 自分で書く読み取り位置

    @Test("書いた読み取り位置は絵の画素として読まれる")
    func writtenCoordinatesAreReadAsPixels() throws {
        let canvas = try makeCanvas()
        var written: [SIMD2<Float>] = []
        try canvas.draw {
            guard let image = creating({ try self.makeQuadrants(canvas, size: 16) }) else { return }
            canvas.texture(image)
            canvas.fill(self.white)
            canvas.noStroke()
            canvas.beginShape()
            canvas.vertex(0, 0, 0, 0, 0)
            canvas.vertex(20, 0, 0, 16, 0)
            canvas.vertex(20, 20, 0, 16, 16)
            canvas.endShape(.close)
            written = canvas.solidVertices.map(\.uv)
        }
        // 16 画素の絵に 16 を書けば、面の端 (1.0) を指す
        #expect(written.contains(SIMD2(0, 0)))
        #expect(written.contains(SIMD2(1, 0)))
        #expect(written.contains(SIMD2(1, 1)))
    }

    @Test("全部の頂点に読み取り位置を書いても、貼った絵は消えない", arguments: [false, true])
    func writingEveryCoordinateStillPastesTheImage(hasDepth: Bool) throws {
        // **倒れ先を作らない経路。** 書かれていない点が 1 つも無ければ囲みの箱は
        // 1 度も引かれないので求めないが、それを「貼る絵が無い」と取り違えると、
        // 平面は焼き場の白い区画を読み、立体も頂点ごとに面を切り替えてしまう。
        // どちらも**貼った絵が消える**形で出る ([#915])
        //
        // [#915]: https://github.com/mokume-metal/mokume/issues/915
        func render(writingAll: Bool) throws -> DisplayImage {
            let canvas = try makeCanvas()
            try canvas.draw {
                canvas.background(self.black)
                guard let image = creating({ try self.makeQuadrants(canvas, size: 16) }) else { return }
                canvas.texture(image)
                canvas.fill(self.white)
                canvas.noStroke()
                canvas.beginShape()
                let corners: [(Float, Float)] = [(8, 8), (56, 8), (56, 56), (8, 56)]
                let reads: [(Float, Float)] = [(0, 0), (16, 0), (16, 16), (0, 16)]
                for (corner, read) in zip(corners, reads) {
                    switch (writingAll, hasDepth) {
                    case (true, true): canvas.vertex(corner.0, corner.1, 0, read.0, read.1)
                    case (true, false): canvas.vertex(corner.0, corner.1, read.0, read.1)
                    case (false, true): canvas.vertex(corner.0, corner.1, 0)
                    case (false, false): canvas.vertex(corner.0, corner.1)
                    }
                }
                canvas.endShape(.close)
            }
            return try pixels(of: canvas)
        }

        // 4 隅を四角の 4 隅へ写す書き方は、囲みの箱の倒れ先と同じ位置になる。
        // **書いても書かなくても同じ絵**が出るのが正しい
        let pasted = try render(writingAll: true)
        #expect(try pasted.bytes == render(writingAll: false).bytes)
        // 貼れていること自体も見る (両方とも消えていたら上は緑のままになる)
        #expect(pasted[20, 20] != pasted[44, 44], "4 区画の絵が 1 色に潰れている")
    }

    @Test("書かなかった頂点は形の囲みの箱から決まる")
    func unwrittenVerticesFallBackToTheBoundingBox() throws {
        let canvas = try makeCanvas()
        var written: [SIMD2<Float>] = []
        try canvas.draw {
            guard let image = creating({ try self.makeQuadrants(canvas) }) else { return }
            canvas.texture(image)
            canvas.fill(self.white)
            canvas.noStroke()
            canvas.beginShape()
            canvas.vertex(10, 10)
            canvas.vertex(30, 10)
            canvas.vertex(30, 50)
            canvas.vertex(10, 50)
            canvas.endShape(.close)
            canvas.closeBatch()
            written = canvas.vertices.map(\.uv)
        }
        // 囲みの箱の四隅がそのまま絵の四隅になる
        #expect(written.contains(SIMD2(0, 0)))
        #expect(written.contains(SIMD2(1, 0)))
        #expect(written.contains(SIMD2(1, 1)))
        #expect(written.contains(SIMD2(0, 1)))
    }

    // MARK: - 絵を束ねずに書く読み取り位置 (#1140)

    /// 帯をどの経路で置くか。
    enum StripRoute: String, CaseIterable, CustomTestStringConvertible {
        case flat, solid, retained
        var testDescription: String { rawValue }
    }

    /// 左端から右端へ `u` を書いた帯を、面の横幅いっぱいに置く。
    ///
    /// `u` は 0…`span` で書く — **割らずに届けば** 断片は `span` を知っているので
    /// 0…1 へ戻せる。割られていれば (1 画素ぶんの絵とは違う大きさで割られていれば)
    /// 右端が 1 に届かない。
    private func placeStrip(
        _ canvas: Canvas, route: StripRoute, span: Float, width: Float = 64
    ) {
        func strip() {
            canvas.beginShape(.triangleStrip)
            for i in 0...8 {
                let t = Float(i) / 8
                if route == .solid {
                    canvas.vertex(t * width, 16, 0, t * span, 0)
                    canvas.vertex(t * width, 48, 0, t * span, 1)
                } else {
                    canvas.vertex(t * width, 16, t * span, 0)
                    canvas.vertex(t * width, 48, t * span, 1)
                }
            }
            canvas.endShape()
        }
        if route == .retained {
            canvas.shape(canvas.createShape { strip() })
        } else {
            strip()
        }
    }

    @Test("絵を束ねていなければ、書いた読み取り位置は割られずに断片へ届く", arguments: StripRoute.allCases)
    func writtenCoordinatesReachTheFragmentWithoutAPicture(route: StripRoute) throws {
        let canvas = try makeCanvas()
        let span: Float = 4
        // 読み取り位置だけで色を決める断片。**絵は 1 画素も読まない**
        let shader = try canvas.makeShader(
            """
            float4 paint(Fragment in, Values values) {
                return float4(in.uv.x / \(span), in.uv.y, 0.0, 1.0);
            }
            """)
        try canvas.draw {
            canvas.background(self.black)
            canvas.noStroke()
            canvas.fill(self.white)
            canvas.noTexture()
            canvas.shader(shader)
            self.placeStrip(canvas, route: route, span: span)
        }

        let left = canvas.get(2, 32)
        let right = canvas.get(61, 32)
        // **頂点ごとに違う値が届く。** 届かなければ全点が焼き場の白い区画 (同じ定数) を指し、
        // 左右が同じ色になる
        #expect(left != right)
        // 割らずに届いていること — 右端は u = span なので赤が 1 近くまで上がる
        #expect(left.premultipliedRed < 0.1)
        #expect(right.premultipliedRed > 0.9)
        // v も届く (上端 0・下端 1)
        #expect(canvas.get(32, 18).premultipliedGreen < 0.15)
        #expect(canvas.get(32, 46).premultipliedGreen > 0.85)
    }

    @Test("絵を束ねずに読み取り位置を書いても、組み込みの塗りの色は変わらない", arguments: StripRoute.allCases)
    func writtenCoordinatesKeepTheBuiltInFill(route: StripRoute) throws {
        let canvas = try makeCanvas()
        try canvas.draw {
            canvas.background(self.black)
            canvas.noStroke()
            canvas.fill(self.red)
            canvas.noTexture()
            // 0…1 を大きく越える位置を書く。書いた位置で焼き場を読ませると、
            // 字形の区画や透明な余白を拾って塗りが欠ける
            self.placeStrip(canvas, route: route, span: 300)
        }

        let written = try pixels(of: canvas)
        #expect(written[2, 32] == (255, 0, 0, 255))
        #expect(written[32, 32] == (255, 0, 0, 255))
        #expect(written[61, 32] == (255, 0, 0, 255))
    }

    // MARK: - 向き

    @Test("貼った絵は上下も左右も逆にならない")
    func thePastedImageKeepsItsOrientation() throws {
        let canvas = try makeCanvas()
        let size = 40
        try canvas.draw {
            canvas.background(self.black)
            guard let image = creating({ try self.makeQuadrants(canvas) }) else { return }
            canvas.texture(image)
            canvas.fill(self.white)
            canvas.noStroke()
            canvas.push()
            canvas.translate(32, 32, 0)
            canvas.plane(Float(size), Float(size))
            canvas.pop()
        }

        // 面の中心が (32, 32)。四隅の区画の真ん中を見る
        let drawn = try pixels(of: canvas)
        #expect(drawn[22, 22] == (255, 0, 0, 255))  // 左上 赤
        #expect(drawn[42, 22] == (0, 255, 0, 255))  // 右上 緑
        #expect(drawn[22, 42] == (0, 0, 255, 255))  // 左下 青
        #expect(drawn[42, 42] == (255, 255, 255, 255))  // 右下 白
    }

    @Test("平面の図形にも同じ向きで貼られる")
    func flatShapesArePastedTheSameWay() throws {
        let canvas = try makeCanvas()
        try canvas.draw {
            canvas.background(self.black)
            guard let image = creating({ try self.makeQuadrants(canvas) }) else { return }
            canvas.texture(image)
            canvas.fill(self.white)
            canvas.noStroke()
            canvas.rect(12, 12, 40, 40)
        }

        let drawn = try pixels(of: canvas)
        #expect(drawn[22, 22] == (255, 0, 0, 255))
        #expect(drawn[42, 22] == (0, 255, 0, 255))
        #expect(drawn[22, 42] == (0, 0, 255, 255))
        #expect(drawn[42, 42] == (255, 255, 255, 255))
    }

    @Test("塗りが色掛けになる")
    func theFillTintsThePastedImage() throws {
        let canvas = try makeCanvas()
        try canvas.draw {
            canvas.background(self.black)
            guard let image = creating({ try self.makeQuadrants(canvas) }) else { return }
            canvas.texture(image)
            // 右下の区画は白なので、掛けた色がそのまま出る
            canvas.fill(self.red)
            canvas.noStroke()
            canvas.rect(12, 12, 40, 40)
        }

        let drawn = try pixels(of: canvas)
        #expect(drawn[42, 42] == (255, 0, 0, 255))
        // 緑の区画に赤を掛ければ黒になる
        #expect(drawn[42, 22] == (0, 0, 0, 255))
    }
}
