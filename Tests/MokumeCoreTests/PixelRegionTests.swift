// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCore

/// 矩形の画素の写し (#4252)。`Canvas.get` の描画先の写しと `Image.cropped` が共有する。GPU は要らない。
///
/// 規範は 1 画素ずつ位置を足して範囲を確かめる写し方で、範囲の外 (足して `Int` があふれる位置も) は透明。
@Suite("矩形の画素の写し")
struct PixelRegionTests {
    /// 1 画素ずつの規範。
    private func reference(
        _ source: [SIMD4<Float16>], width: Int, height: Int, stride: Int,
        x: Int, y: Int, columns: Int, rows: Int
    ) -> [SIMD4<Float16>] {
        var result = [SIMD4<Float16>](repeating: .zero, count: columns * rows)
        for row in 0..<rows {
            let (sourceY, rowOverflow) = y.addingReportingOverflow(row)
            guard !rowOverflow, sourceY >= 0, sourceY < height else { continue }
            for column in 0..<columns {
                let (sourceX, overflow) = x.addingReportingOverflow(column)
                guard !overflow, sourceX >= 0, sourceX < width else { continue }
                result[row * columns + column] = source[sourceY * stride + sourceX]
            }
        }
        return result
    }

    /// 半精度のビットの並び (`==` は NaN を等しいとせず、-0 と +0 を等しいとする)。
    private func bits(_ texels: [SIMD4<Float16>]) -> [UInt64] {
        texels.map { unsafeBitCast($0, to: UInt64.self) }
    }

    /// `width` × `height` の面。行の間隔は `stride` 画素で、行の余りには面の外を示す値を置く。成分ごとに
    /// 違うビット (NaN・-0・非正規化数を含む) を並べる。
    private func surface(width: Int, height: Int, stride: Int) -> [SIMD4<Float16>] {
        let specials: [Float16] = [.nan, -0.0, .leastNonzeroMagnitude, -.infinity, 65504]
        return (0..<(stride * height)).map { index in
            let (y, x) = index.quotientAndRemainder(dividingBy: stride)
            guard x < width else { return SIMD4(repeating: 7) }
            let seed = UInt16(truncatingIfNeeded: (index &* 2654435761) >> 7)
            if seed % 11 == 0 { return SIMD4(specials[index % specials.count], Float16(x), Float16(y), 1) }
            return SIMD4(
                Float16(bitPattern: seed & 0x7BFF), Float16(bitPattern: (seed &+ 1) & 0x7BFF),
                Float16(bitPattern: (seed &+ 2) & 0x7BFF), Float16(bitPattern: 0x3C00))
        }
    }

    private func copy(
        _ source: [SIMD4<Float16>], width: Int, height: Int, stride: Int,
        x: Int, y: Int, columns: Int, rows: Int
    ) -> [SIMD4<Float16>] {
        source.withUnsafeBytes { raw in
            PixelRegion.copy(
                from: raw.baseAddress!, width: width, height: height,
                bytesPerRow: stride * MemoryLayout<SIMD4<Float16>>.stride,
                x: x, y: y, columns: columns, rows: rows)
        }
    }

    @Test(
        "面の内・一部が面の外・全部が面の外・足して Int があふれる位置で、1 画素ずつの写しとビットまで同じ (行の間隔が幅より広い面も)",
        arguments: [
            // 面の内
            (2, 3, 5, 4), (0, 0, 13, 9),
            // 一部が面の外 (左上・右下・面より大きい)
            (-3, -2, 6, 5), (10, 7, 8, 6), (-4, -4, 21, 17), (12, 8, 1, 1),
            // 全部が面の外
            (13, 0, 4, 4), (0, 9, 4, 4), (-4, 0, 4, 4), (0, -9, 3, 9), (-100, -100, 5, 5),
            // 足して Int があふれる位置
            (Int.max - 2, 0, 5, 3), (0, Int.max - 1, 4, 4), (Int.max, Int.max, 2, 2),
            (Int.min, 0, 4, 4), (Int.min + 1, Int.min, 3, 3),
        ] as [(Int, Int, Int, Int)])
    func matchesThePixelByPixelCopy(region: (Int, Int, Int, Int)) {
        let (x, y, columns, rows) = region
        for (width, height, stride) in [(13, 9, 13), (13, 9, 16)] {
            let source = surface(width: width, height: height, stride: stride)
            let expected = reference(
                source, width: width, height: height, stride: stride, x: x, y: y, columns: columns, rows: rows)
            let actual = copy(
                source, width: width, height: height, stride: stride, x: x, y: y, columns: columns, rows: rows)
            #expect(bits(actual) == bits(expected), "幅 \(width)・行の間隔 \(stride)")
        }
    }

    @Test("面の外は透明で、面の内の画素はそのまま写る")
    func outsideIsTransparent() {
        let source = surface(width: 4, height: 3, stride: 4)
        let actual = copy(source, width: 4, height: 3, stride: 4, x: 3, y: 2, columns: 2, rows: 2)
        #expect(bits([actual[0]]) == bits([source[2 * 4 + 3]]))
        #expect(bits(Array(actual[1...])) == bits([SIMD4<Float16>](repeating: .zero, count: 3)))
    }

    @Test(
        "重なりの範囲: 端にちょうど触れる位置と、引き算があふれる位置",
        arguments: [
            (0, 4, 4, 0..<4), (-4, 4, 4, 0..<0), (-3, 4, 4, 3..<4), (4, 4, 4, 0..<0), (3, 4, 4, 0..<1),
            (Int.min, 4, 4, 0..<0), (Int.min, Int.max, 4, 0..<0), (Int.max, 4, 4, 0..<0), (-2, 10, 4, 2..<6),
        ] as [(Int, Int, Int, Range<Int>)])
    func overlap(origin: Int, length: Int, extent: Int, expected: Range<Int>) {
        #expect(PixelRegion.overlap(origin: origin, length: length, extent: extent) == expected)
    }
}
