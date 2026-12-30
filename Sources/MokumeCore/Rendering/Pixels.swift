// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

/// 画素のビュー — 描画先のコピーの画素を読み書きする。
///
/// 読むときにコピーは作られず、書き換えは次に GPU が描画先へ触る前に自動で戻される
/// (送り直しの手順は無い)。使い方と、そう作った理由は ``SketchPart/pixels`` にある。
///
/// ## 行の間隔
///
/// 位置から場所を求めるのに `bytesPerRow` を使う。いまは幅ぶんそのままだが、
/// バッファの都合で広くなりうる値なので `y * width + x` では届かない形にしてある。
///
public struct Pixels {
    /// 横の画素数。
    public let width: Int
    /// 縦の画素数。
    public let height: Int

    let base: UnsafeMutableRawPointer
    /// 1 行あたりのバイト数。
    let bytesPerRow: Int
    /// 書いたことを知らせる先。**書く口はすべてここへ知らせる** (``PixelMirror/noteCPUWrite()``) —
    /// 知らせ忘れると、書いた画素が描画先へ戻らず、止まっている間はウィンドウにも出口にも出ない。
    let mirror: PixelMirror?
    /// 書いてよいかを尋ねる先。**書く口はすべて、書く前にここを通る** ([#1672])。
    ///
    /// 答えるのはビューを渡した面 (``Canvas/pixels``) で、だめなら面がそのわけを 1 度言う。ビューは
    /// プロパティに取っておけるので、取った時点ではなく書く時点で尋ねる。`nil` なら尋ねない
    /// (面を通さずに取ったビュー)。
    ///
    /// [#1672]: https://github.com/mokume-metal/mokume/issues/1672
    let admitsWrite: (() -> Bool)?
    /// このビューが ``Image`` の画素へのビューのとき、その絵 (``Image/pixels``)。
    ///
    /// 絵の画素は GPU と共有する写しではなく `Image` が持つ並びなので、読み書きは絵の口
    /// (`get`・`set`・`fill`・`transformPixels`) へ渡す。`base` は使わない。
    let image: Image?

    init(
        base: UnsafeMutableRawPointer, width: Int, height: Int, bytesPerRow: Int,
        mirror: PixelMirror?, admitsWrite: (() -> Bool)? = nil
    ) {
        self.base = base
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.mirror = mirror
        self.admitsWrite = admitsWrite
        self.image = nil
    }

    /// 絵の画素へのビュー。書く前に尋ねる先は無い (絵は置いてよい区間を持たない)。
    init(image: Image) {
        self.base = Self.unavailableBase
        self.width = image.width
        self.height = image.height
        self.bytesPerRow = 0
        self.mirror = nil
        self.admitsWrite = nil
        self.image = image
    }

    /// 書く前に `admits` へ尋ねるビュー。中身は同じ写しを指す。
    func asking(_ admits: @escaping () -> Bool) -> Pixels {
        Pixels(
            base: base, width: width, height: height, bytesPerRow: bytesPerRow, mirror: mirror,
            admitsWrite: admits)
    }

    /// 大きさ 0 のビュー。写しを用意できなかったときに返す — 読むと透明、書いても何も起きない。
    static let unavailable = Pixels(
        base: unavailableBase, width: 0, height: 0, bytesPerRow: 0, mirror: nil)
    /// 大きさ 0 のビューが指す先。大きさが 0 なので触られることはない。
    private static let unavailableBase = UnsafeMutableRawPointer.allocate(
        byteCount: 8, alignment: 8)

    /// 画素の総数。
    public var count: Int { width * height }

    /// 指定した位置の色。原点は左上。
    ///
    /// **読む値も書く値も、線形・アルファ乗算済みの ``Color`` である** ([ADR-0011] 決定 4)。
    /// 変換が挟まらないので、読んだ値をそのまま書き戻しても、塗りの色 (`fill(_:)`) へ
    /// 渡しても色は沈まない。0–255 の乗算していない数で読むときは ``red(_:)`` ほかを通す。
    ///
    /// 範囲の外を読むと透明が返り、範囲の外へ書くと何も起きない
    /// (**読み取りは決して落ちない** — [ADR-0020] 決定 5)。書けるのは、置いてよい区間
    /// (フレームの中と、本体の `setup()`・止まっている間のコールバック) だけで、外で書くと
    /// 1 度注意して何もしない (``fill(_:)`` も同じ)。
    ///
    /// 書く色は検証せずに描画先へ移す。数でない成分・無限の成分もそのまま書き (図形を描く経路が描画先へ
    /// 移すときと同じ)、有限の成分は描画先が表せる ±65504 で止まる (``fill(_:)`` も同じ)。ただし、`triangle` や
    /// 立体など三角形で描く図形があるフレームでは、数でない成分は 0 になる (``SketchPart/set(_:_:_:)``)。
    ///
    /// [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    public subscript(x: Int, y: Int) -> Color {
        get {
            if let image { return image.get(x, y) }
            guard contains(x, y) else { return .transparent }
            let texel = address(x, y).pointee
            return Color(
                premultipliedRed: Float(texel.x), green: Float(texel.y),
                blue: Float(texel.z), alpha: Float(texel.w))
        }
        nonmutating set {
            if let image {
                image.set(x, y, newValue)
                return
            }
            guard admitsWrite?() ?? true, contains(x, y) else { return }
            address(x, y).pointee = HalfSurface.texel(newValue)
            mirror?.noteCPUWrite()
        }
    }

    /// 全体を 1 色で埋める。色は添字で書くときと同じく、検証せずに描画先へ移す。
    public func fill(_ color: Color) {
        if let image {
            image.fill(color)
            return
        }
        guard admitsWrite?() ?? true else { return }
        let texel = HalfSurface.texel(color)
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow)
                .assumingMemoryBound(to: SIMD4<Float16>.self)
            for x in 0..<width { row[x] = texel }
        }
        if count > 0 { mirror?.noteCPUWrite() }
    }

    /// 全画素を、位置と元の色から決めた色で書き換える。Processing の `loadPixels()` と 2 重ループと
    /// `updatePixels()` に当たる。
    ///
    /// 閉包へ渡すのは、画素の位置 `x`・`y` (原点は左上で、添字と同じ向き) と、その画素の
    /// いまの色。返した色がその画素に書かれる。**走査は上の行から、左から右へ** 1 度ずつ
    /// 全画素に進む。
    ///
    /// ```swift
    /// pixels.update { x, y, c in
    ///     brightness(c) > 50 ? color(255) : color(0)   // 明るさで 2 値にする
    /// }
    /// ```
    ///
    /// **書いてよいかの判定と、GPU の仕事の決着は、呼び出しの冒頭で 1 回だけ行う。** 添字で全画素を書く
    /// 2 重ループは画素ごとに許可を尋ねるので、同じ処理でもこちらが速い。意味は添字と同じで、
    /// 置いてよい区間の外 (``Canvas/pixels``) と形の構築の中では、閉包を 1 度も呼ばずに
    /// 1 度注意して何もしない。範囲の外へ書くことはない。
    ///
    /// 読む値も書く値も、添字と同じ**線形・アルファ乗算済みの ``Color``** である。書く色は
    /// 検証せずに描画先へ移し、有限の成分は描画先が表せる ±65504 で止まる。
    ///
    /// **閉包の中で同じ描画先を読み書きしない。** 同じ描画先の別の画素を読むと、書き換え済みの値と
    /// 呼ぶ前の値のどちらが読めるかは決まっていない (描画先ごとに違う)。必要なら、呼ぶ前に別の
    /// 並びへ読んでおく。
    ///
    /// ``Image/pixels`` から取ったビューなら、その絵の画素を書き換える。**絵ごとに効果を掛けて新しい絵を
    /// 返す API (``Image/filtered(_:)``) とは違い、この API は自分を変える** — ``subscript(_:_:)``・
    /// ``fill(_:)`` と同じである。
    public func update(_ transform: (_ x: Int, _ y: Int, _ color: Color) -> Color) {
        if let image {
            image.transformPixels(transform)
            return
        }
        guard admitsWrite?() ?? true, count > 0 else { return }
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow)
                .assumingMemoryBound(to: SIMD4<Float16>.self)
            for x in 0..<width {
                let texel = row[x]
                let color = Color(
                    premultipliedRed: Float(texel.x), green: Float(texel.y),
                    blue: Float(texel.z), alpha: Float(texel.w))
                row[x] = HalfSurface.texel(transform(x, y, color))
            }
        }
        mirror?.noteCPUWrite()
    }

    /// (`x`, `y`) を左上とする `columns` × `rows` の画素を、行を上から並べて写す。**範囲の外は透明** (添字で
    /// 読むのと同じ)。値は面の半精度のまま写し、``Color`` を経由しない。描き場所の領域を絵にする
    /// ``Canvas/get(_:_:_:_:)`` が読む ([#3714])。
    ///
    /// [#3714]: https://github.com/mokume-metal/mokume/issues/3714
    func texels(x: Int, y: Int, columns: Int, rows: Int) -> [SIMD4<Float16>] {
        guard let image else {
            return PixelRegion.copy(
                from: base, width: width, height: height, bytesPerRow: bytesPerRow,
                x: x, y: y, columns: columns, rows: rows)
        }
        var result = [SIMD4<Float16>](repeating: .zero, count: columns * rows)
        for row in 0..<rows {
            // 足して桁が溢れる位置は、面の外 (透明) である
            let (sourceY, rowOverflow) = y.addingReportingOverflow(row)
            guard !rowOverflow, sourceY >= 0, sourceY < height else { continue }
            for column in 0..<columns {
                let (sourceX, overflow) = x.addingReportingOverflow(column)
                guard !overflow, sourceX >= 0, sourceX < width else { continue }
                result[row * columns + column] = HalfSurface.texel(image.get(sourceX, sourceY))
            }
        }
        return result
    }

    private func contains(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height
    }

    private func address(_ x: Int, _ y: Int) -> UnsafeMutablePointer<SIMD4<Float16>> {
        base.advanced(by: y * bytesPerRow)
            .assumingMemoryBound(to: SIMD4<Float16>.self)
            .advanced(by: x)
    }
}

/// 半精度 RGBA の面から矩形を写す。描画先の写し (``Pixels``) と ``Image/cropped(x:y:width:height:)`` が使う。
///
/// **範囲の外は透明** (`.zero`)。足して `Int` があふれる位置も範囲の外である。重なりは行と列ごとに 1 度だけ
/// 求め、重なる行だけを行ごとに一括で写す。
nonisolated enum PixelRegion {
    /// `origin` から並ぶ `length` 個の位置のうち、`0..<extent` に入るものの範囲 (先頭から数えた番号)。
    /// 入るものが無ければ空。
    static func overlap(origin: Int, length: Int, extent: Int) -> Range<Int> {
        guard length > 0, extent > 0, origin < extent else { return 0..<0 }
        // origin + i >= 0 ⇔ i >= -origin。-Int.min はあふれるので大きさで数える
        let start = origin >= 0 ? 0 : Int(clamping: origin.magnitude)
        // origin + i < extent ⇔ i < extent - origin。引き算があふれるなら、どの i もこれを満たす
        let (limit, overflow) = extent.subtractingReportingOverflow(origin)
        let end = overflow ? length : min(length, limit)
        return start < end ? start..<end : 0..<0
    }

    /// `source` (`width` × `height`・行の間隔 `bytesPerRow` バイト) の、(`x`, `y`) を左上とする
    /// `columns` × `rows` を、行を上から並べて写す。
    ///
    /// - Precondition: `bytesPerRow` が 1 行の画素のバイト数以上で、`source` から `height` 行が読めること。
    static func copy(
        from source: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int,
        x: Int, y: Int, columns: Int, rows: Int
    ) -> [SIMD4<Float16>] {
        precondition(bytesPerRow >= width * MemoryLayout<SIMD4<Float16>>.stride)
        var result = [SIMD4<Float16>](repeating: .zero, count: columns * rows)
        let across = overlap(origin: x, length: columns, extent: width)
        let down = overlap(origin: y, length: rows, extent: height)
        guard !across.isEmpty, !down.isEmpty else { return result }
        // 重なりの内では x + 列・y + 行が 0..<width・0..<height に入り、足してもあふれない
        let sourceX = x + across.lowerBound
        result.withUnsafeMutableBufferPointer { destination in
            let base = destination.baseAddress!
            for row in down {
                let from = source.advanced(by: (y + row) * bytesPerRow)
                    .assumingMemoryBound(to: SIMD4<Float16>.self) + sourceX
                (base + (row * columns + across.lowerBound)).update(from: from, count: across.count)
            }
        }
        return result
    }
}
