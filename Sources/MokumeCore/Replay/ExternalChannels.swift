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
/// 見分けが記録と合っているかは、入れ物ごとの事実 (``Taken/firstFrame``・``Taken/valueType``) で確かめる。同じ名前の
/// 入れ物どうしが、同じフレームで最初に取り出され、値の型も同じなら、順が入れ替わっても見分けられない。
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
        /// この実行がこの入れ物から最初に取り出したフレームの番号。
        let firstFrame: Int
        /// 入れ物の値の型の名前。
        let valueType: String
    }

    private struct Entry {
        let key: Key
        let role: Role
        let firstFrame: Int
        let valueType: String
        /// 入れ物。**弱く持つ** — 台帳が入れ物 (と溜まった値) を実行の終わりまで生かさない。消えていれば、同じ識別子
        /// (``ObjectIdentifier``) は別の入れ物に使い回されているので、初めての入れ物として数え直す。
        weak var container: AnyObject?
        var step: Int?
        var takes = 0
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var instances: [String: Int] = [:]
    private var stateInstances: [String: Int] = [:]
    /// 供給のたびに、値を入れ物から取り出したかを見る入り口 (``watch(_:)``)。値はもう名乗ったか。
    ///
    /// 足されている入り口は実行の並びが持っているので、識別子は外す (``forget(_:)``) まで使い回されない。
    private var watched: [ObjectIdentifier: Bool] = [:]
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
    ///   - frame: 取り出したフレームの番号。
    ///   - valueType: 値の型の名前。初めての入れ物でだけ読む。
    func take(
        from container: AnyObject, named name: String, isCodable: Bool, step: Int?, frame: Int,
        valueType: @autoclosure () -> String
    ) -> Taken {
        let id = ObjectIdentifier(container)
        var isNew = false
        var entry: Entry
        if let known = entries[id], known.container === container {
            entry = known
        } else {
            isNew = true
            let instance = instances[name, default: 0]
            instances[name] = instance + 1
            let role = supplyRole ?? (isCodable ? .recorded : .outside)
            entry = Entry(
                key: Key(name: name, instance: instance), role: role, firstFrame: frame, valueType: valueType(),
                container: container)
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
        return Taken(
            key: entry.key, role: entry.role, isNew: isNew, take: take, firstFrame: entry.firstFrame,
            valueType: entry.valueType)
    }

    /// 状態を記録に載せる入り口 (``RecordedSourceState``) に見分けを振る。同じ名前の入り口の中で、この実行が最初に状態を
    /// 控えた順 (= 足した順)。**入れ物の見分け (``take(from:named:isCodable:step:frame:valueType:)``) とは別に数える** —
    /// 1 つの入り口が同じ名前の入れ物を複数持つことがある (MIDI・ゲームパッド)。
    func stateKey(named name: String) -> Key {
        let instance = stateInstances[name, default: 0]
        stateInstances[name] = instance + 1
        return Key(name: name, instance: instance)
    }

    // MARK: - 入り口の供給

    /// 足された入り口を、供給のたびに見る。値を入れ物から取り出すかは、供給させるまで分からない。
    func watch(_ inlet: AnyObject) {
        let id = ObjectIdentifier(inlet)
        if watched[id] == nil { watched[id] = false }
    }

    /// 外された入り口を、見るのをやめる。**1 度も供給されずに外された入り口は名乗らない** — `Inlet` は値を
    /// `supply()` で渡すので、供給されなかった入り口は何も持ち込んでいない。
    func forget(_ inlet: AnyObject) {
        watched[ObjectIdentifier(inlet)] = nil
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
    /// - Returns: 見ている入り口が、この供給で記録に載らない値を持ち込みうるか — 入れ物から 1 度も取り出さなかった
    ///   (値の出どころが分からない) か、記録に載せない入れ物から取り出した。**入り口ごとに 1 度だけ `true`**。
    ///   ``watch(_:)`` に渡していない入り口では `false`。
    func endSupply(of inlet: AnyObject) -> Bool {
        defer {
            supplyRole = nil
            isSupplying = false
        }
        let id = ObjectIdentifier(inlet)
        guard watched[id] == false, takesInSupply == 0 || outsideInSupply else { return false }
        watched[id] = true
        return true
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

    /// 機材の一覧 (`serialPorts()`・`midiDevices()`・`midiOutputs()`・`gamepads()`) を引いた。
    ///
    /// 記録する係は `live` を引き、前に控えた値と変わっていれば控えてそのまま返す。流す係は `live` を**引かず**
    /// (実物の機材に触れない)、記録の同じ呼び出しの値か、直前の値 (初めは空) を返す。
    ///
    /// - Parameters:
    ///   - list: 一覧の名前 (記録の `list`)。
    ///   - live: 実物の一覧を引く。
    func takeDeviceList<Entry: Codable & Equatable & Sendable>(_ list: String, live: () -> [Entry]) -> [Entry]

    /// 入り口の状態を控える (``RecordedSourceState/latch(_:)``・#4230)。
    ///
    /// 記録する係は `live` が `shown` と違えば控え、`live` を返す。流す係は `live` を見ず、記録の同じ控えの値か、
    /// 無ければ `shown` を返す。
    ///
    /// - Parameters:
    ///   - live: 出どころの、いまの状態。
    ///   - shown: いまスケッチへ見せている状態。
    ///   - key: 入り口の見分け (``ExternalChannels/stateKey(named:)``)。
    /// - Returns: これから見せる状態。
    func takeSourceState(_ live: SourceStatus, shown: SourceStatus, of key: ExternalChannels.Key) -> SourceStatus
}

/// 記録の局面。最初の回の前 (開始) か、開いている回。
enum ReplayPhase {
    /// 開始の局面 (最初の回の前。束の `open()` と `setup()` の中)。
    static let start = -1

    /// いまの局面。開いている回があればその通し番号、最初の回の前なら ``start``、回と回の間 (`Task` の続き) なら `nil`。
    static func current(openStep: Int?, nextStep: Int) -> Int? {
        if let openStep { return openStep }
        return nextStep == 0 ? start : nil
    }
}

/// 機材の一覧の呼び出し (#3572) と入り口の状態の控え (#4230) を、対象ごとに数える。記録する係と流す係が同じ数え方で、
/// 同じ呼び出しを見分ける。
///
/// 数えるのは局面 (``ReplayPhase``) の中の何回目かで、局面が変われば 0 から数え直す。
struct PhasedCalls<Subject: Hashable> {
    private var counts: [Subject: (phase: Int, calls: Int)] = [:]

    /// 呼び出し 1 回を数え、その局面の中の何回目か (0 から) を返す。
    ///
    /// - Parameter phase: 開いている回の通し番号か ``ReplayPhase/start``。
    mutating func count(_ subject: Subject, in phase: Int) -> Int {
        var entry = counts[subject] ?? (phase, 0)
        if entry.phase != phase { entry = (phase, 0) }
        let take = entry.calls
        entry.calls += 1
        counts[subject] = entry
        return take
    }
}

/// 公開の型に `Codable` を足さずに、外の入れ物の値を記録に載せる準拠 (#3572)。
///
/// 記録する係は値を ``externalRecord`` (`Codable` な記録の形) へ写して書き、流す係は記録の形を読んで
/// ``init(externalRecord:)`` で戻す。公開の型に `Codable` を足すと、利用者が書いた同じ準拠と衝突し、JSON の形も
/// 公開の約束になるので、記録の形は非公開の型に持たせる。準拠が `package` なので、外の利用者からは見えない。
/// 両方を持つ型は、こちらで書く。
package protocol ExternalRecordable: Sendable {
    /// 記録に書く形。
    associatedtype Record: Codable
    /// 記録に書く形へ写した値。
    var externalRecord: Record { get }
    /// 記録の形から戻す。
    init(externalRecord: Record)
}

/// 値を記録に載せない入り口の印 (#3572)。
///
/// 記録する実行は、入り口が ``ExternalQueue``・``ExternalInput`` から取り出した `Codable` な値を記録に載せ、再生で
/// 同じ回へ返す。この印を持つ入り口の値は載せず、``ReplayRecorder/Reason/outsideInput(_:)`` を名乗る —
/// カメラから作る値 (手の姿勢) のように、出どころが記録の保証の外にある入り口が持つ。
package protocol UnrecordedSource {}
