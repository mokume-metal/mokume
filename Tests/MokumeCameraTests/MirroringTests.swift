// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCamera
import MokumeCore

/// `mirrored: true` のカメラが届いた 1 枚に当てる左右の反転。GPU も機材も要らない。
@Suite("鏡に映した絵")
nonisolated struct MirroringTests {
    /// 画素ごとに 4 バイトとも違う値を持つ絵。
    private func sample(width: Int, height: Int) -> DisplayImage {
        var bytes: [UInt8] = []
        for index in 0..<width * height {
            let base = UInt8(index * 10 % 250)
            bytes += [base, base + 1, base + 2, UInt8(255 - index)]
        }
        return DisplayImage(width: width, height: height, bytes: bytes)
    }

    /// 比べる相手: 行ごとに画素 (4 バイトの組) の並びを逆にしたもの。
    private func reversedRows(_ image: DisplayImage) -> [UInt8] {
        var bytes: [UInt8] = []
        for y in 0..<image.height {
            for x in (0..<image.width).reversed() {
                let from = (y * image.width + x) * 4
                bytes += image.bytes[from..<(from + 4)]
            }
        }
        return bytes
    }

    @Test("行ごとに画素の並びを左右で入れ替え、色と大きさは変えない。元の絵は書き換えない", arguments: [(5, 3), (1, 4), (6, 1)])
    func reflectsEachRow(width: Int, height: Int) {
        let image = sample(width: width, height: height)
        let before = image.bytes
        let reflected = image.horizontallyReflected()
        #expect((reflected.width, reflected.height) == (width, height))
        #expect(reflected.bytes == reversedRows(image))
        #expect(image.bytes == before)
    }

    @Test("2 度当てると元の絵に戻る")
    func reflectingTwiceRestores() {
        let image = sample(width: 7, height: 2)
        #expect(image.horizontallyReflected().horizontallyReflected() == image)
    }
}
