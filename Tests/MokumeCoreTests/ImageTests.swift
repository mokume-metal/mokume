// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import Metal
import MokumeTestSupport
import Testing
import UniformTypeIdentifiers

@testable import MokumeCore

/// 画像の検査。GPU を要する。
///
/// 元の絵は**検査の中で作る**。既知の色で作ってから読み直すので、期待値を保存された
/// 画像ではなく仕様から導ける ([ADR-0019] 決定 4)。
///
/// [ADR-0019]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0019-drawing-verification.md
@Suite(
    "画像",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct ImageTests {
    private let black = Color.linear(red: 0, green: 0, blue: 0)
    private let white = Color.linear(red: 1, green: 1, blue: 1)

    private func makeCanvas(width: Int = 64, height: Int = 64) throws -> Canvas {
        try CanvasFixture.make(gpu: RenderDevice(), width: width, height: height)
    }

    private func pixels(of canvas: Canvas) throws -> DisplayImage {
        try canvas.target.encodeForDisplay()
    }

    /// 既知の色で並べた PNG を書き出す。色は表示のエンコード値 (0…1)。
    ///
    /// **作業空間と同じ色域で書く。** 別の色域で書くと、読み込みが色を正しく
    /// 移した結果として値が動き、期待値を書けなくなる (それ自体は
    /// ``sourceColorSpaceIsHonoured()`` で別に見る)。
    private func writePNG(
        _ colors: [(red: Double, green: Double, blue: Double, alpha: Double)], width: Int,
        height: Int, space: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    ) throws -> URL {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (index, color) in colors.enumerated() {
            let x = index % width
            let y = index / width
            // **色は書き込む色域の成分として渡す。** 数を渡すだけの口は装置の色域と
            // して解釈され、そこから変換された値が書かれてしまう
            context.setFillColor(
                CGColor(
                    colorSpace: space,
                    components: [
                        CGFloat(color.red), CGFloat(color.green), CGFloat(color.blue),
                        CGFloat(color.alpha),
                    ])!)
            // 描く道具は下から上へ数えるので、上から数えた行に合わせて反転する
            context.fill(CGRect(x: x, y: height - 1 - y, width: 1, height: 1))
        }
        let made = context.makeImage()!
        let url = TestScratch.path("mokume-image", pathExtension: "png")
        let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, made, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    // MARK: - 読む

    @Test("読んだ絵を等倍で置くと、元の色がそのまま出る")
    func drawingAtNaturalSizeReproducesTheSource() throws {
        let url = try writePNG(
            [
                (1, 0, 0, 1), (0, 1, 0, 1),
                (0, 0, 1, 1), (1, 1, 1, 1),
            ], width: 2, height: 2)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        let image = try canvas.loadImage(url.path)
        #expect(image.width == 2)
        #expect(image.height == 2)

        try canvas.draw {
            canvas.background(black)
            canvas.image(image, 10, 10)
        }
        let drawn = try pixels(of: canvas)
        #expect(drawn[10, 10] == (255, 0, 0, 255))
        #expect(drawn[11, 10] == (0, 255, 0, 255))
        #expect(drawn[10, 11] == (0, 0, 255, 255))
        #expect(drawn[11, 11] == (255, 255, 255, 255))
    }

    @Test("見つからない絵は投げ、説明に探した場所と宣言の話が載る")
    func aMissingImageExplainsWhereItLooked() throws {
        let canvas = try makeCanvas()
        #expect(throws: ImageFailure.self) { try canvas.loadImage("nowhere/at/all.png") }
        do {
            _ = try canvas.loadImage("nowhere/at/all.png")
        } catch {
            let text = String(describing: error)
            #expect(text.contains("Looked in:"))
            #expect(text.contains("resources:"))
        }
    }

    @Test("画像として読めないものは、その旨を投げる")
    func anUndecodableFileSaysSo() throws {
        let url = TestScratch.path("mokume-not-an-image", pathExtension: "png")
        try "これは画像ではない".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        #expect(throws: ImageFailure.undecodable(path: url.path)) {
            try canvas.loadImage(url.path)
        }
    }

    @Test("待たない読み込みでも、同じ絵になる")
    func theNonBlockingLoadGivesTheSameImage() async throws {
        let url = try writePNG([(1, 0, 0, 1), (0, 0, 1, 1)], width: 2, height: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        let waited = try canvas.loadImage(url.path)
        let requested = try await canvas.requestImage(url.path)
        #expect(waited.width == requested.width)
        #expect(waited.get(0, 0) == requested.get(0, 0))
        #expect(waited.get(1, 0) == requested.get(1, 0))
    }

    // MARK: - 置き方

    @Test("4 つの数の読み方が置き場所を決める")
    func imageModeDecidesWhereItLands() throws {
        let url = try writePNG(Array(repeating: (1.0, 1.0, 1.0, 1.0), count: 4), width: 2, height: 2)
        defer { try? FileManager.default.removeItem(at: url) }

        let corner = try makeCanvas()
        let cornerImage = try corner.loadImage(url.path)
        try corner.draw {
            corner.background(black)
            corner.image(cornerImage, 10, 10, 20, 20)
        }
        let center = try makeCanvas()
        let centerImage = try center.loadImage(url.path)
        try center.draw {
            center.background(black)
            center.imageMode(.center)
            center.image(centerImage, 20, 20, 20, 20)
        }
        #expect(try pixels(of: corner).bytes == pixels(of: center).bytes)
    }

    // MARK: - 3 つの数で置く (#1531)

    /// 墨 (黒でない画素) の外接 `[左, 右) × [上, 下)` と、その数。何も無ければ `nil`。
    private func inkBox(_ image: DisplayImage) -> (
        left: Int, top: Int, right: Int, bottom: Int, count: Int
    )? {
        var (left, top, right, bottom, count) = (Int.max, Int.max, Int.min, Int.min, 0)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let pixel = image[x, y]
                guard pixel.red > 0 || pixel.green > 0 || pixel.blue > 0 else { continue }
                (left, top) = (min(left, x), min(top, y))
                (right, bottom) = (max(right, x + 1), max(bottom, y + 1))
                count += 1
            }
        }
        return count > 0 ? (left, top, right, bottom, count) : nil
    }

    /// 左半分が橙・右半分が青の絵。
    private func halves(on canvas: Canvas, width: Int, height: Int) throws -> Image {
        let image = try canvas.createImage(width, height)
        for y in 0..<height {
            for x in 0..<width {
                image.set(
                    x, y,
                    x < width / 2
                        ? .linear(red: 0.9, green: 0.45, blue: 0.1)
                        : .linear(red: 0.1, green: 0.2, blue: 0.8))
            }
        }
        return image
    }

    @Test(
        "3 つの数で置くと、どの読み方でも絵の画素数のまま置かれる",
        arguments: [
            (ShapeMode.corner, Float(90), Float(60)),
            (ShapeMode.corners, Float(90), Float(60)),
            (ShapeMode.center, Float(58), Float(28)),
            (ShapeMode.radius, Float(58), Float(28)),
        ])
    func threeNumbersPlaceAtNaturalSizeInEveryMode(
        _ mode: ShapeMode, _ cornerX: Float, _ cornerY: Float
    ) throws {
        let placed = try makeCanvas(width: 160, height: 160)
        let placedTile = try halves(on: placed, width: 64, height: 64)
        try placed.draw {
            placed.background(black)
            placed.imageMode(mode)
            placed.image(placedTile, 90, 60)
        }
        // 手本は、読み方で決まる左上の角から 64×64 へ置いた絵
        let expected = try makeCanvas(width: 160, height: 160)
        let expectedTile = try halves(on: expected, width: 64, height: 64)
        try expected.draw {
            expected.background(black)
            expected.image(expectedTile, cornerX, cornerY, 64, 64)
        }
        #expect(try pixels(of: placed).bytes == pixels(of: expected).bytes)
    }

    @Test(
        "縦横の違う絵も、3 つの数で置くと画素数のまま置かれる",
        arguments: [
            (ShapeMode.corner, 30, 50), (ShapeMode.corners, 30, 50),
            (ShapeMode.center, 10, 38), (ShapeMode.radius, 10, 38),
        ])
    func threeNumbersKeepTheAspectOfAnOblongImage(
        _ mode: ShapeMode, _ left: Int, _ top: Int
    ) throws {
        let canvas = try makeCanvas(width: 160, height: 160)
        let tile = try halves(on: canvas, width: 40, height: 24)
        try canvas.draw {
            canvas.background(black)
            canvas.imageMode(mode)
            canvas.image(tile, 30, 50)
        }
        let box = try #require(inkBox(pixels(of: canvas)))
        #expect(box.left == left && box.top == top)
        #expect(box.right == left + 40 && box.bottom == top + 24)
        #expect(box.count == 960)
    }

    @Test(
        "描き場所も、3 つの数で置くと画素数のまま置かれる",
        arguments: [
            (ShapeMode.corner, 40, 40), (ShapeMode.corners, 40, 40),
            (ShapeMode.center, 15, 25), (ShapeMode.radius, 15, 25),
        ])
    func threeNumbersPlaceAGraphicsAtNaturalSize(
        _ mode: ShapeMode, _ left: Int, _ top: Int
    ) throws {
        let canvas = try makeCanvas(width: 160, height: 160)
        let pad = try canvas.createGraphics(50, 30)
        pad.beginDraw()
        pad.background(.linear(red: 0.9, green: 0.45, blue: 0.1))
        pad.endDraw()
        try canvas.draw {
            canvas.background(black)
            canvas.imageMode(mode)
            canvas.image(pad, 40, 40)
        }
        let box = try #require(inkBox(pixels(of: canvas)))
        #expect(box.left == left && box.top == top)
        #expect(box.right == left + 50 && box.bottom == top + 30)
        #expect(box.count == 1500)
    }

    @Test("色掛けは掛け算で、白は何も変えない")
    func tintMultipliesAndWhiteChangesNothing() throws {
        let url = try writePNG(Array(repeating: (1.0, 1.0, 1.0, 1.0), count: 4), width: 2, height: 2)
        defer { try? FileManager.default.removeItem(at: url) }

        let plain = try makeCanvas()
        let plainImage = try plain.loadImage(url.path)
        try plain.draw {
            plain.background(black)
            plain.image(plainImage, 8, 8, 16, 16)
        }
        let tinted = try makeCanvas()
        let tintedImage = try tinted.loadImage(url.path)
        try tinted.draw {
            tinted.background(black)
            tinted.tint(white)
            tinted.image(tintedImage, 8, 8, 16, 16)
        }
        #expect(try pixels(of: plain).bytes == pixels(of: tinted).bytes)

        let red = try makeCanvas()
        let redImage = try red.loadImage(url.path)
        try red.draw {
            red.background(black)
            // 作業空間の原色で掛ける。白い絵に掛ければ純色のまま 255 / 0 に出る
            red.tint(.linear(red: 1, green: 0, blue: 0))
            red.image(redImage, 8, 8, 16, 16)
        }
        let sample = try pixels(of: red)[12, 12]
        #expect(sample.red == 255)
        #expect(sample.green == 0)
        #expect(sample.blue == 0)
    }

    @Test("切り出した部分だけが出る")
    func croppingShowsOnlyThatPart() throws {
        // 左が赤・右が青の 2x1
        let url = try writePNG([(1, 0, 0, 1), (0, 0, 1, 1)], width: 2, height: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        let image = try canvas.loadImage(url.path)
        try canvas.draw {
            canvas.background(black)
            // 右半分だけを 16x16 へ引き伸ばす
            canvas.image(image, 10, 10, 16, 16, 1, 0, 1, 1)
        }
        let drawn = try pixels(of: canvas)
        #expect(drawn[18, 18] == (0, 0, 255, 255))
    }

    @Test("切り出しが絵の外を指しても落ちない", arguments: [
        (Float(-10), Float(-10), Float(4), Float(4)),
        (Float(5), Float(5), Float(10), Float(10)),
        (Float(0), Float(0), Float(-4), Float(-4)),
    ])
    func croppingOutsideTheImageIsSafe(_ box: (Float, Float, Float, Float)) throws {
        let url = try writePNG(Array(repeating: (1.0, 1.0, 1.0, 1.0), count: 4), width: 2, height: 2)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        let image = try canvas.loadImage(url.path)
        try canvas.draw {
            canvas.background(black)
            canvas.image(image, 10, 10, 20, 20, box.0, box.1, box.2, box.3)
        }
        #expect(try pixels(of: canvas)[0, 0] == (0, 0, 0, 255))
    }

    // MARK: - はみ出す切り出し (#1532)

    /// 置き先 (前の 4 つ) と切り出し (後の 4 つ)。
    typealias Crop = (Float, Float, Float, Float, Float, Float, Float, Float)

    /// 左半分が橙・右半分が青の 64×64 を、160×160 の黒地へ `crop` で置いた絵。
    private func placedHalves(_ crop: Crop, mode: ShapeMode = .corner) throws -> DisplayImage {
        let url = try writePNG(
            (0..<(64 * 64)).map { $0 % 64 < 32 ? (0.95, 0.45, 0.25, 1) : (0.2, 0.35, 0.8, 1) },
            width: 64, height: 64)
        defer { try? FileManager.default.removeItem(at: url) }
        let canvas = try makeCanvas(width: 160, height: 160)
        let image = try canvas.loadImage(url.path)
        try canvas.draw {
            canvas.background(black)
            canvas.imageMode(mode)
            canvas.image(image, crop.0, crop.1, crop.2, crop.3, crop.4, crop.5, crop.6, crop.7)
        }
        return try pixels(of: canvas)
    }

    /// 左半分が赤・右半分が緑の 40×40 の描き場所を、160×160 の黒地へ `crop` で置いた絵。
    private func placedGraphicsHalves(_ crop: Crop) throws -> DisplayImage {
        let canvas = try makeCanvas(width: 160, height: 160)
        let pad = try canvas.createGraphics(40, 40)
        pad.beginDraw()
        pad.noStroke()
        pad.fill(.linear(red: 0.8, green: 0.1, blue: 0.1))
        pad.rect(0, 0, 20, 40)
        pad.fill(.linear(red: 0.1, green: 0.7, blue: 0.2))
        pad.rect(20, 0, 20, 40)
        pad.endDraw()
        try canvas.draw {
            canvas.background(black)
            canvas.image(pad, crop.0, crop.1, crop.2, crop.3, crop.4, crop.5, crop.6, crop.7)
        }
        return try pixels(of: canvas)
    }

    /// 2 枚の絵で、表示の形 (8 bit) が 1 つでも違う画素の数。
    private func differingPixels(_ a: DisplayImage, _ b: DisplayImage) -> Int {
        (0..<(a.width * a.height)).count { index in
            a.bytes[index * 4..<index * 4 + 4] != b.bytes[index * 4..<index * 4 + 4]
        }
    }

    @Test("切り出しが右へはみ出しても、重なった分が同じ倍率で指した場所に出る")
    func croppingPastTheRightEdgeKeepsTheScale() throws {
        let drawn = try placedHalves((0, 0, 128, 128, 32, 0, 64, 64))
        // 重なった分 (右半分の 32×64) を、同じ 2 倍で置いた絵
        let expected = try placedHalves((0, 0, 64, 128, 32, 0, 32, 64))
        #expect(differingPixels(drawn, expected) == 0)
        // 絵の外を指した所には何も置かれない
        #expect(drawn[100, 10] == (0, 0, 0, 255))
    }

    @Test("切り出しが左上へはみ出しても、重なった分が同じ倍率で指した場所に出る")
    func croppingPastTheTopLeftKeepsTheScale() throws {
        let drawn = try placedHalves((10, 10, 64, 64, -16, -16, 32, 32))
        let expected = try placedHalves((42, 42, 32, 32, 0, 0, 16, 16))
        #expect(differingPixels(drawn, expected) == 0)
        // 墨の外接は (42, 42)-(74, 74)
        #expect(drawn[41, 41] == (0, 0, 0, 255))
        #expect(drawn[42, 42] != (0, 0, 0, 255))
        #expect(drawn[73, 73] != (0, 0, 0, 255))
        #expect(drawn[74, 74] == (0, 0, 0, 255))
    }

    @Test("描き場所の切り出しがはみ出しても、重なった分が同じ倍率で出る")
    func croppingPastTheEdgeOfAGraphicsKeepsTheScale() throws {
        let drawn = try placedGraphicsHalves((0, 0, 80, 80, 20, 20, 40, 40))
        let expected = try placedGraphicsHalves((0, 0, 40, 40, 20, 20, 20, 20))
        #expect(differingPixels(drawn, expected) == 0)
    }

    @Test("読み方で読み替えた置き先でも、はみ出した切り出しは同じ倍率で出る")
    func croppingPastTheEdgeKeepsTheScaleInEveryMode() throws {
        let drawn = try placedHalves((80, 80, 128, 128, 32, 0, 64, 64), mode: .center)
        let expected = try placedHalves((16, 16, 64, 128, 32, 0, 32, 64))
        #expect(differingPixels(drawn, expected) == 0)
    }

    // MARK: - 色の規範

    @Test("数で書いた色と sRGB の絵から読んだ色は、同じ作業空間の値になる")
    func numericColorMatchesSRGBImage() throws {
        // **sRGB を明示して書く。** writePNG の既定 (Display P3) では、画像の側でも原色の
        // 変換が恒等になり、数値の入口が原色を移していなくても一致してしまう (#911)
        let url = try writePNG(
            [(204 / 255, 153 / 255, 0, 1)], width: 1, height: 1,
            space: CGColorSpace(name: CGColorSpace.sRGB)!)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        let loaded = try canvas.loadImage(url.path).get(0, 0)
        let written = color(204, 153, 0)
        // 画像は 16 bit 浮動小数で保たれるので、最下位の揺れだけを許す
        #expect(abs(loaded.premultipliedRed - written.premultipliedRed) < 2e-3)
        #expect(abs(loaded.premultipliedGreen - written.premultipliedGreen) < 2e-3)
        #expect(abs(loaded.premultipliedBlue - written.premultipliedBlue) < 2e-3)
    }

    @Test("元の絵が持つ色の記述が尊重される")
    func sourceColorSpaceIsHonoured() throws {
        let wide = try writePNG([(1, 0, 0, 1)], width: 1, height: 1)
        let narrow = try writePNG(
            [(1, 0, 0, 1)], width: 1, height: 1,
            space: CGColorSpace(name: CGColorSpace.sRGB)!)
        defer {
            try? FileManager.default.removeItem(at: wide)
            try? FileManager.default.removeItem(at: narrow)
        }

        func drawn(_ url: URL) throws -> DisplayImage {
            let canvas = try makeCanvas()
            let image = try canvas.loadImage(url.path)
            try canvas.draw {
                canvas.background(black)
                canvas.image(image, 8, 8, 16, 16)
            }
            return try pixels(of: canvas)
        }

        let fromWide = try drawn(wide)[16, 16]
        let fromNarrow = try drawn(narrow)[16, 16]
        // 同じ「赤」でも、狭い色域の赤は広い色域では**より控えめな赤**になる。
        // 記述を無視して数だけを運ぶと、この 2 つは同じ色になってしまう
        #expect(fromWide != fromNarrow)
        #expect(fromNarrow.red < fromWide.red)
        #expect(fromNarrow.green > fromWide.green)
    }

    @Test("半透明の絵を重ねても沈まない")
    func translucentImagesDoNotSinkWhenComposited() throws {
        // 半透明の白 1 画素
        let url = try writePNG([(1, 1, 1, 0.5)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let viaImage = try makeCanvas()
        let image = try viaImage.loadImage(url.path)
        try viaImage.draw {
            viaImage.background(.display(red: 0.2, green: 0.1, blue: 0.4))
            viaImage.image(image, 8, 8, 20, 20)
        }

        // 同じ色を図形として重ねたものと突き合わせる。**経路が違っても同じ絵になる**
        let viaShape = try makeCanvas()
        try viaShape.draw {
            viaShape.background(.display(red: 0.2, green: 0.1, blue: 0.4))
            viaShape.noStroke()
            viaShape.fill(.display(red: 1, green: 1, blue: 1, alpha: 0.5))
            viaShape.rect(8, 8, 20, 20)
        }

        let fromImage = try pixels(of: viaImage)[16, 16]
        let fromShape = try pixels(of: viaShape)[16, 16]
        // 元の絵は 8 bit で量子化されているので、1 段のずれまでは許す
        #expect(abs(Int(fromImage.red) - Int(fromShape.red)) <= 1)
        #expect(abs(Int(fromImage.green) - Int(fromShape.green)) <= 1)
        #expect(abs(Int(fromImage.blue) - Int(fromShape.blue)) <= 1)
    }

    // MARK: - 作る・書き換える

    /// 面の左上 1 画素の赤。**生の面を読む** — 描いた絵を読むと、送った画素かどうかと
    /// 描けたかどうかが混ざる。
    private func redOfFirstTexel(_ image: Image, on canvas: Canvas) throws -> Float {
        try canvas.gpu.settle()
        var texel = SIMD4<Float16>()
        withUnsafeMutableBytes(of: &texel) { bytes in
            image.texture.getBytes(
                bytes.baseAddress!, bytesPerRow: MemoryLayout<SIMD4<Float16>>.stride,
                from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
        }
        return Float(texel.x)
    }

    @Test("描き切りが待てなかったら、画像を面へ送らず、次の描き切りで送る")
    func doesNotUploadWhenTheWaitFails() throws {
        let canvas = try makeCanvas()
        let image = try canvas.createImage(2, 2)
        image.set(0, 0, .linear(red: 1, green: 0, blue: 0))
        #expect(image.needsUpload)

        // 置いたフレームの描き切りが、書く前の待ちで投げる
        canvas.failureForTesting = .timedOut(seconds: 5)
        #expect(throws: RenderFailure.self) { try canvas.draw { canvas.image(image, 0, 0) } }
        canvas.failureForTesting = nil

        // 旗が下りると、送っていない画素が「送り済み」になって二度と届かない
        #expect(image.needsUpload, "面へ送っていないのに、送り直しの旗が下りている")
        #expect(try redOfFirstTexel(image, on: canvas) == 0, "描き切りが投げたのに面へ書いている")

        // 置き直さなくても、控えに残っているので次の描き切りが届ける
        try canvas.draw { canvas.background(.display(red: 0, green: 0, blue: 0)) }
        #expect(!image.needsUpload, "待てるようになった後も送っていない")
        #expect(try redOfFirstTexel(image, on: canvas) == 1, "送ったはずの画素が面に無い")
    }

    @Test("大きすぎる画像は、描き切りの中で待ってから直接送る")
    func oversizedImagesAreSentDirectly() throws {
        let canvas = try makeCanvas()
        let image = try canvas.createImage(2, 2)
        canvas.uploadByteLimit = 0

        image.set(0, 0, .linear(red: 1, green: 0, blue: 0))
        canvas.gpu.failSettleForTesting = .timedOut(seconds: 5)
        try canvas.draw { canvas.image(image, 0, 0) }
        canvas.gpu.failSettleForTesting = nil
        // **待てなければ送らない** (#934)。旗は立ったまま
        #expect(image.directUploads == 0)
        #expect(image.needsUpload, "待てなかったのに、送り直しの旗が下りている")

        try canvas.draw { canvas.image(image, 0, 0) }
        #expect(image.directUploads == 1, "上限を超えた画像が直接送られていない")
        #expect(!image.needsUpload)
        #expect(canvas.uploadBarriersEncoded == 0, "直接送った画像のために、控えのコピーを積んでいる")
        #expect(try redOfFirstTexel(image, on: canvas) == 1, "直接送ったはずの画素が面に無い")
    }


    @Test("作った絵に書き込むと、送り直しを呼ばなくても描かれる")
    func writingToACreatedImageShowsUpWithoutAnExplicitUpload() throws {
        let canvas = try makeCanvas()
        let image = try canvas.createImage(2, 2)
        image.set(0, 0, .linear(red: 1, green: 0, blue: 0))
        image.set(1, 1, .linear(red: 0, green: 1, blue: 0))

        try canvas.draw {
            canvas.background(black)
            canvas.image(image, 10, 10)
        }
        let drawn = try pixels(of: canvas)
        #expect(drawn[10, 10] == (255, 0, 0, 255))
        #expect(drawn[11, 11] == (0, 255, 0, 255))
        // 書いていない画素は透明のまま
        #expect(drawn[11, 10] == (0, 0, 0, 255))
    }

    @Test("読んだ色をそのまま書き戻しても、絵は変わらない")
    func writingBackWhatWasReadIsIdentity() throws {
        let url = try writePNG(
            [(1, 0.25, 0, 1), (0, 0.5, 1, 0.5), (0.75, 0.75, 0.75, 1), (0, 0, 0, 0)],
            width: 2, height: 2)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        let image = try canvas.loadImage(url.path)
        let before = image.workingPixels
        for y in 0..<image.height {
            for x in 0..<image.width {
                image.set(x, y, image.get(x, y))
            }
        }
        #expect(image.workingPixels == before)
    }

    @Test("範囲の外は、読めば透明・書いても何も起きない")
    func outsideTheImageReadsTransparentAndIgnoresWrites() throws {
        let canvas = try makeCanvas()
        let image = try canvas.createImage(2, 2)
        #expect(image.get(-1, 0).alpha == 0)
        #expect(image.get(0, 5).alpha == 0)
        let before = image.workingPixels
        image.set(-1, 0, white)
        image.set(9, 9, white)
        #expect(image.workingPixels == before)
    }

    // MARK: - まとめて書き込む

    /// 表示できる形の絵を組み立てる。成分は 0…255 のまま渡す。
    private func makePicture(
        _ texels: [(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)], width: Int, height: Int
    ) -> DisplayImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for (index, texel) in texels.enumerated() {
            bytes[index * 4] = texel.red
            bytes[index * 4 + 1] = texel.green
            bytes[index * 4 + 2] = texel.blue
            bytes[index * 4 + 3] = texel.alpha
        }
        return DisplayImage(width: width, height: height, bytes: bytes)
    }

    @Test("まとめて書き込んだ絵を等倍で置くと、書き込んだ画素がそのまま出る")
    func aWrittenPictureIsDrawnBackByteForByte() throws {
        let canvas = try makeCanvas()
        let image = try canvas.createImage(2, 2)
        // 端 (0・255) だけでなく**曲線の途中**も入れる。表を引く実装が伝達関数と
        // 食い違っていれば、途中の値で先に出る
        image.write(
            makePicture(
                [
                    (255, 0, 0, 255), (0, 128, 64, 255),
                    (200, 200, 200, 255), (17, 96, 233, 255),
                ], width: 2, height: 2))

        try canvas.draw {
            canvas.background(black)
            canvas.image(image, 10, 10)
        }
        let drawn = try pixels(of: canvas)
        #expect(drawn[10, 10] == (255, 0, 0, 255))
        #expect(drawn[11, 10] == (0, 128, 64, 255))
        #expect(drawn[10, 11] == (200, 200, 200, 255))
        #expect(drawn[11, 11] == (17, 96, 233, 255))
    }

    @Test("出口が出した絵を書き戻すと、元の絵に戻る")
    func writingBackWhatTheOutletProducedRestoresTheImage() throws {
        let source = try makeCanvas(width: 32, height: 32)
        try source.draw {
            source.background(.display(red: 0.1, green: 0.2, blue: 0.4))
            source.noStroke()
            source.fill(.display(red: 0.95, green: 0.6, blue: 0.2))
            source.circle(16, 16, 20)
        }
        let produced = try pixels(of: source)

        let canvas = try makeCanvas(width: 32, height: 32)
        let image = try canvas.createImage(32, 32)
        image.write(produced)
        try canvas.draw {
            canvas.background(black)
            canvas.image(image, 0, 0)
        }
        #expect(try pixels(of: canvas) == produced)
    }

    @Test("まとめて書き込んだ画素は、CPU 側から読んでも同じ色になる")
    func aWrittenPictureReadsBackOnTheCPU() throws {
        let canvas = try makeCanvas()
        let image = try canvas.createImage(2, 1)
        image.write(makePicture([(255, 128, 0, 255), (64, 64, 64, 128)], width: 2, height: 1))

        // 不透明な画素は、指定した表示の値がそのまま線形へ戻る
        let opaque = image.get(0, 0)
        #expect(abs(opaque.premultipliedRed - 1) < 0.001)
        #expect(abs(opaque.premultipliedGreen - TransferFunction.decode(128.0 / 255)) < 0.001)
        #expect(opaque.premultipliedBlue == 0)
        #expect(opaque.alpha == 1)

        // 半透明の画素は**乗算済み**で入る (作業空間の不変条件)
        let translucent = image.get(1, 0)
        let straight = TransferFunction.decode(64.0 / 255)
        let alpha = Float(128) / 255
        #expect(abs(translucent.alpha - alpha) < 0.001)
        #expect(abs(translucent.premultipliedRed - straight * alpha) < 0.001)
    }

    @Test("まとめて書き込むと、前の中身は残らない")
    func writingReplacesEverythingThatWasThere() throws {
        let canvas = try makeCanvas()
        let image = try canvas.createImage(2, 1)
        image.fill(white)
        image.write(makePicture([(0, 0, 0, 255), (0, 0, 0, 255)], width: 2, height: 1))
        #expect(image.get(0, 0) == Color.linear(red: 0, green: 0, blue: 0))
        #expect(image.get(1, 0) == Color.linear(red: 0, green: 0, blue: 0))
    }

    @Test("大きさの違う絵を書き込んでも、絵は変わらない")
    func writingAPictureOfADifferentSizeChangesNothing() throws {
        let canvas = try makeCanvas()
        let image = try canvas.createImage(2, 2)
        image.fill(white)
        let before = image.workingPixels
        image.write(makePicture([(0, 0, 0, 255)], width: 1, height: 1))
        #expect(image.workingPixels == before)
        #expect(image.width == 2)
        #expect(image.height == 2)
    }

    // MARK: - 他の描画と混ざらない

    @Test("画像の後に置いた図形が、画像の面を読まない")
    func shapesAfterAnImageDoNotSampleIt() throws {
        let url = try writePNG(Array(repeating: (0.0, 0.0, 1.0, 1.0), count: 4), width: 2, height: 2)
        defer { try? FileManager.default.removeItem(at: url) }

        let mixed = try makeCanvas()
        let image = try mixed.loadImage(url.path)
        try mixed.draw {
            mixed.background(black)
            mixed.image(image, 0, 0, 16, 16)
            mixed.noStroke()
            mixed.fill(.linear(red: 1, green: 0, blue: 0))
            mixed.rect(32, 32, 16, 16)
        }

        // 画像を描かなかった場合と、四角の中身が一致する
        let alone = try makeCanvas()
        try alone.draw {
            alone.background(black)
            alone.noStroke()
            alone.fill(.linear(red: 1, green: 0, blue: 0))
            alone.rect(32, 32, 16, 16)
        }
        #expect(try pixels(of: mixed)[40, 40] == pixels(of: alone)[40, 40])
        #expect(try pixels(of: mixed)[40, 40] == (255, 0, 0, 255))
    }

    @Test("画像の後に置いた文字が、画像の面を読まない")
    func textAfterAnImageDoesNotSampleIt() throws {
        let url = try writePNG(Array(repeating: (0.0, 1.0, 0.0, 1.0), count: 4), width: 2, height: 2)
        defer { try? FileManager.default.removeItem(at: url) }

        let mixed = try makeCanvas(width: 160, height: 96)
        let image = try mixed.loadImage(url.path)
        try mixed.draw {
            mixed.background(black)
            mixed.image(image, 0, 0, 16, 16)
            mixed.fill(white)
            mixed.textFont("Helvetica")
            mixed.textSize(32)
            mixed.text("L", 60, 70)
        }
        let alone = try makeCanvas(width: 160, height: 96)
        try alone.draw {
            alone.background(black)
            alone.fill(white)
            alone.textFont("Helvetica")
            alone.textSize(32)
            alone.text("L", 60, 70)
        }
        // 文字の乗る領域だけを比べる
        let a = try pixels(of: mixed)
        let b = try pixels(of: alone)
        for y in 40..<80 {
            for x in 55..<90 {
                #expect(a[x, y] == b[x, y])
            }
        }
    }

    // MARK: - 大きすぎる指定は失敗として返る (#885)

    /// **落ちないことを見ている。** 守りが無いと Metal の検証層がアサーションで
    /// プロセスを終わらせるので、この検査は失敗ではなく SIGABRT で消える
    /// ([#885](https://github.com/mokume-metal/mokume/issues/885))。
    ///
    /// 画素を組む前に断るので、20000×20000 でも 3.2 GB は確保されない。
    @Test("大きすぎる絵を頼んでも、落ちずに失敗として返る")
    func rejectsOversizedImages() throws {
        let canvas = try makeCanvas()
        #expect(throws: ImageFailure.unplaceable(width: 20000, height: 20000)) {
            _ = try canvas.createImage(20000, 20000)
        }
    }

    @Test("上限ちょうどの絵は作れる")
    func acceptsImagesAtTheLimit() throws {
        let canvas = try makeCanvas()
        let image = try canvas.createImage(RenderDevice.maxTextureSide, 1)
        #expect(image.width == RenderDevice.maxTextureSide)
    }

    // MARK: - 控え ([#886](https://github.com/mokume-metal/mokume/issues/886))

    /// 更新時刻を確実に動かして書き直す。
    ///
    /// **同じ秒の中で書き換わると、控えが古いままかどうかを見分けられない。** ファイル
    /// システムの刻みに検査の判別力を預けないよう、時刻はこちらで指定する。
    private func rewritePNG(
        _ url: URL, _ colors: [(red: Double, green: Double, blue: Double, alpha: Double)],
        width: Int, height: Int
    ) throws {
        let stamp = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]
            as? Date
        let rewritten = try writePNG(colors, width: width, height: height)
        defer { try? FileManager.default.removeItem(at: rewritten) }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.copyItem(at: rewritten, to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: (stamp ?? Date()).addingTimeInterval(1)], ofItemAtPath: url.path)
    }

    @Test("同じ絵を二度読んでも、探して復号するのは一度だけ")
    func loadingTheSameImageTwiceDecodesOnce() throws {
        let url = try writePNG([(1, 0, 0, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        let first = try canvas.loadImage(url.path)
        let second = try canvas.loadImage(url.path)

        #expect(
            canvas.imagesDecoded == 1,
            """
            同じ絵を 2 回読んだのに \(canvas.imagesDecoded) 回復号した (1 回のはず)。

            `draw()` の中で `loadImage` を呼ぶ書き方は現に踏まれており、探索
            (`ImageFile.candidates` は包みの中まで走査する) と復号が毎フレーム走る。
            """)
        #expect(canvas.imageCache.count == 1)
        // **返る絵は別物である。** 同じものを配ると、読んで塗り替える書き方が
        // 2 フレーム目から元の絵を失う
        #expect(first !== second)
    }

    @Test("読んだ絵を塗り替えても、次に読んだ絵はファイルの中身のまま")
    func paintingOverALoadedImageDoesNotChangeTheNextLoad() throws {
        let url = try writePNG([(1, 0, 0, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        let first = try canvas.loadImage(url.path)
        first.fill(white)

        let second = try canvas.loadImage(url.path)
        #expect(second.get(0, 0).premultipliedRed > 0.9)
        #expect(second.get(0, 0).premultipliedGreen < 0.1)
        #expect(canvas.imagesDecoded == 1)
    }

    @Test("走らせたままファイルを差し替えると、次に読んだ絵に出る")
    func replacingTheFileShowsUpOnTheNextLoad() throws {
        let url = try writePNG([(1, 0, 0, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        let before = try canvas.loadImage(url.path)
        #expect(before.get(0, 0).premultipliedRed > 0.9)

        try rewritePNG(url, [(0, 0, 1, 1)], width: 1, height: 1)

        let after = try canvas.loadImage(url.path)
        #expect(
            after.get(0, 0).premultipliedBlue > 0.9,
            """
            走らせたまま絵を差し替えたのに、控えが古い中身を返した。

            名前だけを鍵にすると、いま毎フレーム読み直すことで成り立っている
            「差し替えたら出る」が黙って効かなくなる。
            """)
        #expect(canvas.imagesDecoded == 2)
    }

    /// 絶対パスでリンクを読み、**リンクの先だけ**を差し替える (#3994)。中身はリンクを辿って読むので、
    /// 控えの鮮度も同じ先の時刻で見る。
    @Test("リンクの先だけを差し替えても、次に読んだ絵に出る")
    func replacingTheTargetOfALinkShowsUpOnTheNextLoad() throws {
        let target = try writePNG([(1, 0, 0, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: target) }
        let link = TestScratch.path("mokume-image-link", pathExtension: "png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        defer { try? FileManager.default.removeItem(at: link) }

        let canvas = try makeCanvas()
        let before = try canvas.loadImage(link.path)
        #expect(before.get(0, 0).premultipliedRed > 0.9)

        try rewritePNG(target, [(0, 0, 1, 1)], width: 1, height: 1)

        let after = try canvas.loadImage(link.path)
        #expect(after.get(0, 0).premultipliedBlue > 0.9, "リンクの先を差し替えたのに、控えが古い中身を返した")
        #expect(canvas.imagesDecoded == 2)
    }

    /// リンクを、**更新時刻の同じ別の絵**へ付け替える (#4148)。時刻だけを控えると、付け替えを
    /// 見分けられず古い絵を返し続ける。
    @Test("リンクを時刻の同じ別の絵へ付け替えると、次に読んだ絵に出る")
    func repointingALinkToAnotherImageWithTheSameTimeShowsUpOnTheNextLoad() throws {
        let moment = Date(timeIntervalSince1970: 1_500_000_000)
        let red = try writePNG([(1, 0, 0, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: red) }
        let blue = try writePNG([(0, 0, 1, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: blue) }
        for url in [red, blue] {
            try FileManager.default.setAttributes([.modificationDate: moment], ofItemAtPath: url.path)
        }
        let link = TestScratch.path("mokume-image-link", pathExtension: "png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: red)
        defer { try? FileManager.default.removeItem(at: link) }

        let canvas = try makeCanvas()
        #expect(try canvas.loadImage(link.path).get(0, 0).premultipliedRed > 0.9)

        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: blue)

        let after = try canvas.loadImage(link.path)
        #expect(after.get(0, 0).premultipliedBlue > 0.9, "時刻の同じ別の絵へ付け替えたのに、控えが古い絵を返した")
        #expect(canvas.imagesDecoded == 2)
    }

    /// 時刻を保った写しを `rename` で置き換える (`cp -p b tmp && mv tmp a`・#4148)。名前は同じでも、
    /// 読む先は別のファイルである。
    @Test("時刻を保った写しを rename で置き換えると、次に読んだ絵に出る")
    func renamingACopyWithTheSameTimeOverTheImageShowsUpOnTheNextLoad() throws {
        let moment = Date(timeIntervalSince1970: 1_500_000_000)
        let file = try writePNG([(1, 0, 0, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: file) }
        let copy = try writePNG([(0, 0, 1, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: copy) }
        for url in [file, copy] {
            try FileManager.default.setAttributes([.modificationDate: moment], ofItemAtPath: url.path)
        }

        let canvas = try makeCanvas()
        #expect(try canvas.loadImage(file.path).get(0, 0).premultipliedRed > 0.9)

        #expect(rename(copy.path, file.path) == 0)

        let after = try canvas.loadImage(file.path)
        #expect(after.get(0, 0).premultipliedBlue > 0.9, "時刻の同じ写しで置き換えたのに、控えが古い絵を返した")
        #expect(canvas.imagesDecoded == 2)
    }

    /// リンクの先が消えたら、控えを当たりにせず読み直し、読めない失敗を返す (#3994)。
    @Test("リンクが切れたら、古い控えを返さず読み込みの失敗を返す")
    func aDanglingLinkDoesNotServeTheStaleCache() throws {
        let target = try writePNG([(1, 0, 0, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: target) }
        let link = TestScratch.path("mokume-image-link", pathExtension: "png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        defer { try? FileManager.default.removeItem(at: link) }

        let canvas = try makeCanvas()
        _ = try canvas.loadImage(link.path)
        try FileManager.default.removeItem(at: target)

        do {
            _ = try canvas.loadImage(link.path)
            Issue.record("切れたリンクから、控えの古い絵が返った")
        } catch {
            guard case .unopenable(_, let location, _) = error else {
                Issue.record("unopenable ではない: \(error)")
                return
            }
            #expect(location.hasSuffix(link.lastPathComponent), "\(location)")
        }
    }

    /// 1 色で塗った PNG を書き出す。**大きい絵を速く用意するための道具。**
    ///
    /// 画素ごとに置く ``writePNG(_:width:height:space:)`` は色を検査するためのもので、
    /// 1024 画素四方には向かない (100 万回の塗りになる)。ここは中身を見ないので 1 度で塗る。
    private func writeSolidPNG(red: Double, side: Int) throws -> URL {
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(
            CGColor(colorSpace: space, components: [CGFloat(red), 0.2, 0.3, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let url = TestScratch.path("mokume-solid", pathExtension: "png")
        let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test("控えが量の上限を超えたら、収まるまで古い順に捨てる")
    func theImageCacheDropsTheOldestUntilItFits() throws {
        // 1024 画素四方 1 枚が 8 MiB。上限を超えるだけの枚数を読む
        let side = 1024
        let each = side * side * MemoryLayout<SIMD4<Float16>>.stride
        let count = Canvas.imageCacheBudget / each + 1
        var urls: [URL] = []
        defer { for url in urls { try? FileManager.default.removeItem(at: url) } }

        let canvas = try makeCanvas()
        for index in 0..<count {
            let url = try writeSolidPNG(red: Double(index) / Double(count), side: side)
            urls.append(url)
            _ = try canvas.loadImage(url.path)
        }

        #expect(
            canvas.imageCacheBytes <= Canvas.imageCacheBudget,
            """
            \(count) 枚読んだあとの控えが \(canvas.imageCacheBytes) バイトで、
            上限 \(Canvas.imageCacheBudget) を超えている。

            名前を組み立てて読む書き方 (連番のコマ) で際限なく増えると、控えのほうが重くなる
            (ADR-0023 決定 5)。枚数ではなく量で切るのは、絵 1 枚の大きさが揃わないため。
            """)
        // 捨てられたのは古いほうで、最後に読んだものは残っている。
        // **真偽値にしてから渡す。** 控えの中身をそのまま `#expect` に渡すと、失敗した
        // ときの説明に画素が 100 万個並ぶ (実際に 42 MB 出た)
        let keptNewest = canvas.imageCache[ImageRequest(path: urls.last!.path)] != nil
        let droppedOldest = canvas.imageCache[ImageRequest(path: urls.first!.path)] == nil
        #expect(keptNewest)
        #expect(droppedOldest)
        #expect(canvas.imagesDecoded == count)
    }

    @Test("同じ絵を読み直しても、控えの量は二重に数えない")
    func rereadingAnImageDoesNotDoubleCountTheCache() throws {
        let url = try writePNG([(1, 0, 0, 1), (0, 1, 0, 1)], width: 2, height: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        _ = try canvas.loadImage(url.path)
        let once = canvas.imageCacheBytes
        #expect(once == 2 * MemoryLayout<SIMD4<Float16>>.stride)

        try rewritePNG(url, [(0, 0, 1, 1), (1, 1, 0, 1)], width: 2, height: 1)
        _ = try canvas.loadImage(url.path)

        #expect(canvas.imagesDecoded == 2)
        #expect(canvas.imageCacheBytes == once)
    }

    @Test("待たない読み込みも同じ控えを使い、当たれば別の仕事を起こさない")
    func theNonBlockingLoadSharesTheCache() async throws {
        let url = try writePNG([(0, 1, 0, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        _ = try canvas.loadImage(url.path)
        let requested = try await canvas.requestImage(url.path)

        #expect(canvas.imagesDecoded == 1)
        #expect(requested.get(0, 0).premultipliedGreen > 0.9)
    }

    @Test("待たない読み込みが先でも、あとの読み込みは復号し直さない")
    func theBlockingLoadReusesWhatTheNonBlockingOneRead() async throws {
        let url = try writePNG([(0, 1, 0, 1)], width: 1, height: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let canvas = try makeCanvas()
        _ = try await canvas.requestImage(url.path)
        _ = try canvas.loadImage(url.path)

        #expect(canvas.imagesDecoded == 1)
    }

    @Test("見つからない絵は控えない")
    func missingImagesAreNotRemembered() throws {
        let canvas = try makeCanvas()
        #expect(throws: ImageFailure.self) { try canvas.loadImage("nowhere/at/all.png") }
        #expect(throws: ImageFailure.self) { try canvas.loadImage("nowhere/at/all.png") }
        #expect(canvas.imageCache.isEmpty)
        #expect(canvas.imagesDecoded == 0)
    }
}
