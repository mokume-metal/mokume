// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 使い捨ての切り分けの版 (#2427)。環境変数 `HANG_VARIANT` で 1 つだけ選び、無ければ元の木と同じに振る舞う。
///
/// 選んだ版を標準エラーへ 1 行で名乗る。知らない名前は止める (綴りの誤りで元の木を走らせない)。
nonisolated enum HangVariant: String {
    /// `mokume_readPosition` を前の形 (select だけ) にして、`uvBeyondUnit` の補間を読ませる。
    case r1 = "R1"
    /// `mokume_readPosition` を新しい形 (分岐つき) のまま、`uvBeyondUnit` を読ませない。
    case r2 = "R2"
    /// 4x の色・型板・奥行きを private で作る。
    case s1 = "S1"
    /// 10,000 個の検査で、canvas を手放す前に GPU の完了を待つ (検査の側で読む)。
    case s2 = "S2"
    /// `mokume_readPosition` を前の形へ戻し、10,000 個の検査の断片に `in.uv` を読ませる (断片は検査の側で替える)。
    case u1 = "U1"

    static let current: HangVariant? = {
        let name = ProcessInfo.processInfo.environment["HANG_VARIANT"] ?? ""
        FileHandle.standardError.write(Data("mokume-hang: variant [\(name)]\n".utf8))
        guard !name.isEmpty else { return nil }
        guard let variant = HangVariant(rawValue: name) else { fatalError("unknown HANG_VARIANT \(name)") }
        return variant
    }()
}

extension HangVariant {
    /// 組む前の原文に、選んだ版の手入れを当てる。元の文がちょうど 1 か所に無ければ止める。
    static func edit(_ source: String, of name: String) -> String {
        guard name == "Common", let current else { return source }
        let body: String
        switch current {
        case .r1:
            // `uvBeyondUnit` は 0…1 なので、最後の条件はいつも真。組む側は範囲を知らないので、読みは残る
            body = """
                    return select(
                        in.texelUV, in.uv,
                        in.uv >= in.readBounds.xy && in.uv <= in.readBounds.zw && in.uvBeyondUnit <= 2.0);

                """
        case .r2:
            body = """
                    const bool wholePicture = in.readBounds.x > in.readBounds.z;
                    const float4 bounds = wholePicture ? float4(0.0, 0.0, 1.0, 1.0) : in.readBounds;
                    return select(in.texelUV, in.uv, in.uv >= bounds.xy && in.uv <= bounds.zw);

                """
        case .u1:
            body = """
                    return select(in.texelUV, in.uv, in.uv >= in.readBounds.xy && in.uv <= in.readBounds.zw);

                """
        case .s1, .s2:
            return source
        }
        let pieces = source.components(
            separatedBy: """
                    const bool wholePicture = in.readBounds.x > in.readBounds.z && in.uvBeyondUnit == 0.0;
                    const float4 bounds = wholePicture ? float4(0.0, 0.0, 1.0, 1.0) : in.readBounds;
                    return select(in.texelUV, in.uv, in.uv >= bounds.xy && in.uv <= bounds.zw);

                """)
        guard pieces.count == 2 else {
            fatalError("HANG_VARIANT \(current.rawValue): \(pieces.count - 1) matches in \(name)")
        }
        return pieces.joined(separator: body)
    }
}
