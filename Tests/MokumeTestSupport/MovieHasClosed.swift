// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 動画が閉じ終えているか。**末尾のメタデータ (`moov`) が書かれているかで見る。**
///
/// `AVAssetWriter` の .mov は、最終化を終えるまで `moov` を書かない (書いている途中・
/// `finishWriting` を呼んだ直後・終えた後で手元で確かめた)。「閉じ終えた」と答えた瞬間に
/// 同期で見たいときに使う — 読み戻し (`RecordMovieTests` の `decodeMovie(_:)`) は `await` を挟むので、
/// その間に最終化が追いついてしまう。
public func movieHasClosed(_ path: String) -> Bool {
    guard let data = FileManager.default.contents(atPath: path) else { return false }
    return data.range(of: Data("moov".utf8)) != nil
}
