// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 塞がずに見に来る待ちを、決着するまで繰り返し呼ぶ。
///
/// **上限を持つ。** 壊れて決着しなくなったときに検査ごと固まらせないためで、`.timeLimit` は
/// 使わない (上限は検査の走り出しから測られ、無関係な検査を赤くする・#564)。
///
/// - Parameters:
///   - seconds: これだけ経っても決着しなければ諦める。
///   - poll: 1 回見に来る。決着したら `true`。
/// - Returns: 決着したか。
public func pollUntilSettled(within seconds: Double, _ poll: () -> Bool) -> Bool {
    let deadline = DispatchTime.now() + seconds
    while !poll() {
        guard DispatchTime.now() < deadline else { return false }
        Thread.sleep(forTimeInterval: 0.002)
    }
    return true
}
