// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 使い捨ての確かめの版 (#4349)。環境変数 `HANG_VARIANT` で選び、無ければ直しのまま振る舞う。
///
/// 選んだ版を標準エラーへ 1 行で名乗る。知らない名前は止める (綴りの誤りで直しのままを走らせない)。
nonisolated enum HangVariant: String {
    /// ``KeptForGPU`` が、手放すときに中身を土台へ預けない。ほかは直しのまま。
    case off = "OFF"

    static let current: HangVariant? = {
        let name = ProcessInfo.processInfo.environment["HANG_VARIANT"] ?? ""
        FileHandle.standardError.write(Data("mokume-hang: variant [\(name)]\n".utf8))
        guard !name.isEmpty else { return nil }
        guard let variant = HangVariant(rawValue: name) else { fatalError("unknown HANG_VARIANT \(name)") }
        return variant
    }()
}
