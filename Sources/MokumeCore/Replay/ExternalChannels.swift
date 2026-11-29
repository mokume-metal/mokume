// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 記録・再生している実行の中で値を取り出された、外の入れ物 (``ExternalQueue``・``ExternalInput``) の台帳 (#3572)。
///
/// 記録する係 (``ReplayRecorder``) と流す係 (``ReplayPlayer``) が 1 つずつ持ち、同じ決め方で入れ物を見分ける。
/// 記録の 1 件を再生でどの入れ物へ返すかは、**入れ物の名前と、同じ名前の中でその実行が最初に値を取り出した順**
/// (``Key``) で決まる。取り出しは main actor の上・実行の中で起き、順は入り口を追加した順と `supply()` の中の順で
/// 決まるので、同じスケッチなら記録と再生で同じになる。入れ物を作った順を使わないのは、束 (`plugins`) の入り口の
/// 入れ物が、実行が始まる前に作られるため。
///
/// 1 つの回 (`advance()` の 1 回) の中で同じ入れ物を 2 度以上取り出す使い方では、何回目の取り出しかも控える
/// (``Taken/take``)。再生は同じ回の同じ取り出しへ返す。
final class ExternalChannels {
    /// 入れ物の値の扱い。**最初に取り出した時点で決め、以後は変えない。**
    enum Role: Equatable {
        /// 記録に載せ、再生では記録の値を返す (`Codable` の値)。
        case recorded
        /// 記録に載せない。再生でも、届いた値をそのまま渡す (`Codable` でない値・``UnrecordedSource`` の入り口)。
        case outside
        /// 記録に載せない。届く値がフレームの数え方だけで決まるので、名乗りもしない (``FrameDeterminedSource``)。
        case determinedByFrames
    }

    /// 入れ物の見分け (記録の `name` と `instance`)。
    struct Key: Hashable {
        let name: String
        /// 同じ名前の入れ物の中で、最初に取り出した順 (0 から)。
        let instance: Int
    }

    /// 取り出し 1 回の結果。
    struct Taken {
        let key: Key
        let role: Role
        /// この実行でこの入れ物から取り出すのが初めてか。
        let isNew: Bool
        /// 同じ回の中で、この入れ物を取り出した何回目か (0 から)。
        let take: Int
    }

    private struct Entry {
        let key: Key
        let role: Role
        /// 識別子 (``ObjectIdentifier``) が別の入れ物に使い回されないよう、実行の間は入れ物を持っておく。
        let container: AnyObject
        var step: Int?
        var takes = 0
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var instances: [String: Int] = [:]
    /// 追加されてから、まだ 1 度も供給されていない入り口 (``awaitFirstSupply(_:)``)。
    private var awaiting: [AnyObject] = []
    /// 供給中の入り口が決めた扱い。供給の外・扱いを決めない入り口では `nil` で、値の型で決める。
    private var supplyRole: Role?
    private(set) var isSupplying = false
    private var takesInSupply = 0
    private var outsideInSupply = false

    /// 取り出しを 1 回数える。初めての入れ物は、ここで見分けと扱いを決める。
    ///
    /// - Parameters:
    ///   - isCodable: 値の型が `Codable` か。
    ///   - step: 開いている回の通し番号。回の外なら `nil`。
    func take(from container: AnyObject, named name: String, isCodable: Bool, step: Int?) -> Taken {
        let id = ObjectIdentifier(container)
        var isNew = false
        var entry: Entry
        if let known = entries[id] {
            entry = known
        } else {
            isNew = true
            let instance = instances[name, default: 0]
            instances[name] = instance + 1
            let role = supplyRole ?? (isCodable ? .recorded : .outside)
            entry = Entry(key: Key(name: name, instance: instance), role: role, container: container)
        }
        if entry.step != step {
            entry.step = step
            entry.takes = 0
        }
        let take = entry.takes
        entry.takes += 1
        entries[id] = entry
        if isSupplying {
            takesInSupply += 1
            if entry.role == .outside { outsideInSupply = true }
        }
        return Taken(key: entry.key, role: entry.role, isNew: isNew, take: take)
    }

    // MARK: - 入り口の供給

    /// 追加された入り口を、最初の供給まで覚えておく。値を入れ物から取り出すかは、供給させるまで分からない。
    func awaitFirstSupply(_ inlet: AnyObject) {
        guard !awaiting.contains(where: { $0 === inlet }) else { return }
        awaiting.append(inlet)
    }

    /// 入り口の供給を始める。`role` は、その入り口の入れ物の扱いを入り口が決めるときに渡す。
    func beginSupply(role: Role?) {
        supplyRole = role
        isSupplying = true
        takesInSupply = 0
        outsideInSupply = false
    }

    /// 入り口の供給を終える。
    ///
    /// - Returns: 最初の供給だった入り口が、記録に載らない値を持ち込むか — 入れ物から 1 度も取り出さなかった
    ///   (値の出どころが分からない) か、記録に載せない入れ物から取り出した。2 度目からの供給と、
    ///   ``awaitFirstSupply(_:)`` に渡していない入り口では `false`。
    func endSupply(of inlet: AnyObject) -> Bool {
        defer {
            supplyRole = nil
            isSupplying = false
        }
        guard let index = awaiting.firstIndex(where: { $0 === inlet }) else { return false }
        awaiting.remove(at: index)
        return takesInSupply == 0 || outsideInSupply
    }
}

/// 外の入れ物の取り出しを受ける係 (#3572)。記録する係は値を控え、流す係は記録の値に差し替える。
///
/// 入れ物 (``ExternalQueue/take()``・``ExternalInput/take()``) は、記録か再生をしている実行の中で値を取り出すたびに
/// ここを通す。どちらもしていない実行では係が無く、取り出しは `nil` の判定 1 つで通り過ぎる。
protocol ExternalTaker: UnreproducibleSink {
    /// 入れ物の台帳。
    var externalChannels: ExternalChannels { get }

    /// 入れ物から値を取り出した。
    ///
    /// - Parameters:
    ///   - live: 入れ物に届いていた値 (届いた順)。``ExternalInput`` は 0 個か 1 個。
    ///   - frame: 取り出したフレームの番号。
    ///   - time: 取り出したフレームの作者の時計の秒。
    /// - Returns: 記録の値に差し替えるなら、その値 (`live` は捨てる)。差し替えないなら `nil`。
    func takeExternal<Value: Sendable>(
        _ live: [Value], from container: AnyObject, named name: String, frame: Int, time: Float
    ) -> [Value]?
}

/// 値を記録に載せない入り口の印 (#3572)。
///
/// 記録する実行は、入り口が ``ExternalQueue``・``ExternalInput`` から取り出した `Codable` な値を記録に載せ、再生で
/// 同じ回へ返す。この印を持つ入り口の値は載せず、``ReplayRecorder/Reason/outsideInput(_:)`` を名乗る —
/// カメラから作る値 (手の姿勢) のように出どころが記録の保証の外にあるものと、再生で実物のデバイスを開かない
/// 切り替えをまだ持たない入り口が持つ。
package protocol UnrecordedSource {}
