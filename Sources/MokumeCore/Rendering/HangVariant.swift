// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 使い捨ての切り分けの版 (#2427)。環境変数 `HANG_VARIANT` で 1 つだけ選び、無ければ元の木と同じに振る舞う。
///
/// 選んだ版を標準エラーへ 1 行で名乗る。知らない名前は止める (綴りの誤りで元の木を走らせない)。
nonisolated enum HangVariant: String {
    /// 1 標本のパスに、奥行きと型板のテクスチャを戻す。
    case p1 = "P1"
    /// 引き継ぐテクスチャと絵の写しを、フレームの終わりに手放さない。
    case p2 = "P2"
    /// 三角形の経路のパイプラインを先に 1 標本で組み、4 標本の組は使う描き切りの中で組む。
    case p3 = "P3"
    /// 立体の頂点関数が、三角形の 3 頂点から読み取りの範囲を作る所を外す。
    case q1 = "Q1"
    /// `mokume_readPosition` を `1a83f2e2` の形へ戻す。
    case q2 = "Q2"
    /// `FlatFrame.triangleStart` を外す (読む所が無くなるので Q1 も含む)。
    case q3 = "Q3"

    static let current: HangVariant? = {
        let name = ProcessInfo.processInfo.environment["HANG_VARIANT"] ?? ""
        FileHandle.standardError.write(Data("mokume-hang: variant [\(name)]\n".utf8))
        guard !name.isEmpty else { return nil }
        guard let variant = HangVariant(rawValue: name) else { fatalError("unknown HANG_VARIANT \(name)") }
        return variant
    }()
}
