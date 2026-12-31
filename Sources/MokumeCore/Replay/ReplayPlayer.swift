// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeDiagnostics

/// 記録を流して照らす係 (`mokume replay <記録>`・#3571)。
///
/// ## 誰が起こすか
///
/// **道具が決め、環境変数で子へ渡す** (``StartupReads/replay``・`MOKUME_RENDER` と同じ形)。値は記録のファイルの
/// 絶対パスで、子はウィンドウを開かず、観測・入力・つまみの区画も開かず (#1619)、画面を持たない全速の駆動
/// (``FullSpeedFrameDriver``) で回る。作品のコードは 1 行も変えない。
///
/// ## 何を当て、何を照らすか
///
/// 記録の単位は `advance()` の 1 回 (``ReplayRecorder``)。流す側も同じ単位で数え、入力を配る回 (記録の `step`) ごとに、
///
/// - **当てる**: その回に届いた入力 (届いた生の形のまま `InputState.enqueue` へ — 捨てる判定は同じ層で起きる)・
///   外から書かれたつまみの値・時刻を指定した観測の秒。開始の状態 (つまみの値・作者の時計の秒と止めているか) は
///   `setup()` の前に当てる
/// - **返す**: その回に外の入れ物 (``ExternalQueue``・``ExternalInput``) から取り出された値を、同じ入れ物の同じ
///   取り出しへ (#3572)。流している間に届いた生の値は捨てる。記録にあるのに取り出されなかった値と、記録の見分けの
///   事実 (最初に取り出したフレーム・値の型) が流した側の入れ物と合わない値は、その回の食い違いと名乗る
/// - **返す**: 機材の一覧 (`serialPorts()` など) の値を、同じ一覧の同じ呼び出しへ (#3572)。**実物の機材には触れない**
///   — 記録の値が無い呼び出しには直前の値 (初めは空) を返す。記録にあるのに呼ばれなかった変化は、その回 (開始の欄なら
///   開始) の食い違いと名乗る
/// - **返す**: 入り口の状態と相手の数を、記録で変わった同じ控えへ (#4230)。記録の値が無い控えには、いま見せている値を返す
/// - **照らす**: その回のフレーム番号・描いたか・`expose` の値・画素のハッシュ (記録に在る枚だけ) を、**記録時の値と**
///   (ADR-0045 決定 10。流したものどうしを比べない)。最後に描いた枚の番号とハッシュも照らす
///
/// 最初に食い違った回のフレーム番号を名乗り、結果を `.mokume/replay/report.json` (`Schemas/replay-report.schema.json`)
/// に書く。照合がすべて一致すれば 0、食い違った・流せなかったなら 0 以外で終わる (終わらせるのは ``SketchApplication``)。
///
/// ## 再現を保証しないもの (#3575)
///
/// 記録が名乗った理由を流す前に読み上げ、**流している間に自分でも見つける** (``UnreproducibleSink``・記録する係と同じ口)。
/// 記録が持たない理由 (前の版の記録・記録の後に作品が変わった) も名乗れる。結果の `unreproducible` は、記録の理由に
/// 流して見つけた理由を足したもので、照合の一致 (`matched`) は変えない。
///
/// ## 速さを測る
///
/// フレームごとに `advance()` 1 回の時間 (CPU の側。描いた枚の組み立てと投入まで) を残し、いちばん重いフレームを名乗る。
/// 全体の時間は、最初の枚の前から最後の枚の絵を読み戻し終える (GPU の完了) まで。
package final class ReplayPlayer: ExternalTaker {
    /// 結果のファイルの名前 (区画 `replay` の下)。
    static let reportName = "report.json"
    /// 結果の書式の版。
    static let reportVersion = 1
    /// 入力を配る回に届かないまま進めてよい `advance()` の数。越えたら流せないと名乗って止める。
    static let stallLimit = 10_000

    /// 照らした結果の 1 件 (最初に食い違ったもの)。
    struct Mismatch: Encodable, Equatable {
        /// 入力を配った回の通し番号 (記録の `step`)。開始の状態・最後の枚の食い違いでは `nil`。
        let step: Int?
        /// 記録のフレーム番号 (記録に無い回では流した側のフレーム番号)。
        let frame: Int
        /// 何が食い違ったか: `frame`・`drew`・`expose`・`pixelHash`・`step`・`last`・`params`・`external`。
        let what: String
        /// `expose` の名前・つまみの名前・外の入れ物の名前。
        let name: String?
        /// 記録の値と、流した値 (人に読む形)。無いものは `nil`。
        let recorded: String?
        let replayed: String?
    }

    /// フレームごとの時間。
    struct FrameTime: Encodable, Equatable {
        let frame: Int
        let seconds: Double
    }

    /// `.mokume/replay/report.json` の中身。
    package struct Report: Encodable {
        struct Timing: Encodable {
            /// 最初の枚の前から、最後の枚の絵を読み戻し終えるまで (秒)。
            let seconds: Double
            /// いちばん重いフレーム。1 枚も描かなければ無い。
            let heaviest: FrameTime?
            /// 描いたフレームごとの時間 (フレーム番号の順)。
            let frames: [FrameTime]
        }
        let schemaVersion: Int
        let record: String
        let id: String?
        package let matched: Bool
        let steps: Int
        let frames: Int
        /// 食い違った照合の数。記録の回ごと・開始のつまみ・最後の枚のそれぞれで高々 1。
        let mismatches: Int
        let firstMismatch: Mismatch?
        let unreproducible: [String]
        let problem: String?
        let timing: Timing
    }

    /// 打たれた記録の場所 (結果に載せる)。
    let source: String
    /// 読んだ記録。読めなければ `nil` で、``problem`` が理由を持つ。
    package let record: ReplayRecord?
    /// 結果を書く先。`nil` なら書かない (検査)。
    let reportURL: URL?
    /// 流せなかった理由 (記録が読めない・大きさが違う・途中で止まった)。
    private(set) var problem: String?

    private let byOrdinal: [Int: ReplayRecord.Step]
    private let lastOrdinal: Int
    /// 次に入力を配る回の通し番号。
    private(set) var nextOrdinal = 0
    private var openOrdinal: Int?
    private var exposed: [String: ExposedValue] = [:]
    /// ``exposed`` の置き場の番地 (辞書の格納は置き場への参照 1 語)。回をまたいで置き場が使い回され、
    /// 確保し直していないことを検査が確かめるための読み口。
    var exposedStorageAddress: UInt { unsafeBitCast(exposed, to: UInt.self) }
    private(set) var firstMismatch: Mismatch?
    private(set) var mismatches = 0
    private var advances = 0
    private var frameTimes: [FrameTime] = []
    private var began: Double?
    /// 流している間に見つけた、記録が名乗っていない再現を保証しない理由 (見つけた順)。
    private(set) var noticed: [String] = []
    /// 記録が名乗った理由と ``noticed`` の和。同じ理由を重ねないかを、並びを連結・走査せずに見る。
    private var named: Set<String> = []
    /// 流している間に名乗りを受けた資源の読みの数 (照らした数。検査が「名乗り終えた」を待つ)。
    private(set) var resourcesRead = 0
    /// ファイルを読み直して取ったハッシュの控え (流している間だけ)。
    let resourceDigests = ResourceDigests()
    /// 値を取り出された外の入れ物の台帳。
    let externalChannels = ExternalChannels()
    /// 開いている回の、まだ取り出されていない外の入れ物の値。取り出しごと (``ExternalTake``) に、取り出した順。
    private var pendingExternal: [ExternalTake: [ReplayRecord.Fragment]] = [:]
    /// ``pendingExternal`` の鍵を、記録に出てきた順に並べたもの (食い違いを名乗る入れ物を、辞書の順に任せない)。
    private var pendingExternalOrder: [ExternalTake] = []
    /// ``pendingExternal`` のうち、記録が入れ物の見分けの事実を書いた取り出し (入れ物ごとに最初の 1 件)。
    private var pendingIdentity: [ExternalTake: ExternalIdentity] = [:]
    /// 開いている回で、記録の見分けと流した側の入れ物が合わなかった最初のもの (回の終わりに食い違いと名乗る)。
    private var identityMismatch: (name: String, recorded: String, replayed: String)?
    /// 機材の一覧の呼び出しの数え方 (記録する係と同じ)。
    private var deviceCalls = PhasedCalls<String>()
    /// 開いている局面 (開始か回) の、まだ呼ばれていない一覧の変化 (記録の順)。
    private var pendingDevices: [ReplayRecord.DeviceList] = []
    /// 一覧ごとに、いま返す値 (読み直した一覧)。記録の変化を当てるまでは空の一覧を返す。
    private var deviceLists: [String: any Sendable] = [:]
    /// 入り口の状態の控えの数え方 (記録する係と同じ)。
    private var stateCalls = PhasedCalls<ExternalChannels.Key>()
    /// 開いている局面 (開始か回) の、まだ控えられていない状態の変化 (記録の順)。
    private var pendingStates: [ReplayRecord.State] = []
    /// 書いた結果。**1 度だけ書く。**
    package private(set) var report: Report?

    init(record: ReplayRecord, source: String, reportURL: URL?) {
        self.record = record
        self.source = source
        self.reportURL = reportURL
        var byOrdinal: [Int: ReplayRecord.Step] = [:]
        for step in record.steps { byOrdinal[step.step] = step }
        self.byOrdinal = byOrdinal
        self.lastOrdinal = record.steps.last?.step ?? -1
        self.named = Set(record.unreproducible)
        self.pendingDevices = record.startDevices
        self.pendingStates = record.startStates
    }

    /// 流せない頼み。最初の回の前に結果を書いて終わる。
    init(source: String, problem: String, reportURL: URL?) {
        self.record = nil
        self.source = source
        self.reportURL = reportURL
        self.problem = problem
        self.byOrdinal = [:]
        self.lastOrdinal = -1
    }

    /// 結果を書く既定の先 (`<区画の基準>/.mokume/replay/report.json`)。道具も同じ場所を読む。
    static var defaultReport: URL {
        WorkDirectory.facet("replay").appendingPathComponent(reportName)
    }

    // MARK: - 起動

    /// 起動の環境から読む。**無ければ `nil`。** 読んだら環境から消す (``ReplayRequest/startup(environment:unset:say:)``
    /// と同じ — 合図はこのプロセスのもので、スケッチが起こす子へ継がせない)。
    ///
    /// **在って読めない値・読めない記録も、`nil` にしない。** ウィンドウへ倒すと、`mokume replay` を打った人の前で
    /// 作品がふつうに走り出す。理由を持った係を返し、``SketchApplication`` が最初の回の前に結果を書いて 0 以外で終わる。
    ///
    /// **環境を読むのはここだけ** — 一覧 (``StartupReads``) が読み場所としてこのファイルを名指している。
    package static func startup(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        unset: (String) -> Void = { unsetenv($0) },
        reportURL: URL? = ReplayPlayer.defaultReport
    ) -> ReplayPlayer? {
        guard let given = environment[StartupReads.replay.key] else { return nil }
        unset(StartupReads.replay.key)
        guard given.hasPrefix("/"), given.count > 1 else {
            return ReplayPlayer(
                source: given,
                problem: "\(StartupReads.replay.key) is not the absolute path of a record (\(given)). "
                    + "Pass the record to mokume replay",
                reportURL: reportURL)
        }
        do {
            let record = try ReplayRecord.read(from: URL(fileURLWithPath: given))
            return ReplayPlayer(record: record, source: given, reportURL: reportURL)
        } catch {
            return ReplayPlayer(source: given, problem: error.reason, reportURL: reportURL)
        }
    }

    /// 作者の時計の開始を当てる口。**最初の枚の秒が 0 でないか止めている記録だけ** (`watch --keep-time` で作り直した
    /// 世代)。前の世代を外挿せず、記録の秒と止めているかをそのまま返す。書く先は持たない。
    package var clockStart: ClockHandover? {
        guard let record, record.startSeconds != 0 || record.startPaused else { return nil }
        let snapshot = ClockHandover.Snapshot(
            seconds: record.startSeconds, isHeld: record.startPaused, isStill: false, rate: nil, at: 0,
            writer: 0, generation: 0)
        return ClockHandover(
            read: { .found(snapshot) }, write: { _ in }, isAlive: { _ in false }, warn: { _ in })
    }

    /// 流す前に、記録と作品が噛み合うかを見る。**噛み合わなければ流さない** (``problem``)。
    func check(width: Int, height: Int) {
        guard let record, problem == nil else { return }
        if record.width != width || record.height != height {
            problem =
                "The record was taken at \(record.width)×\(record.height) and this sketch draws at "
                + "\(width)×\(height), so its pictures cannot match"
        }
    }

    /// 記録が名乗った再現を保証しない理由を、流す側でも 1 度ずつ名乗る。
    package func announceUnreproducible() {
        for reason in record?.unreproducible ?? [] {
            Diagnostics.warn("Replaying: the record says \(reason)")
        }
    }

    /// 再現を保証しない理由のすべて: 記録が名乗ったものに、流して見つけたものを足す (重ねない)。
    var unreproducible: [String] { (record?.unreproducible ?? []) + noticed }

    /// 流しているのがウィンドウで録った記録か。
    var soundRunsInRealTime: Bool { record?.window ?? false }

    /// 結果を書いたか (``report``)。書いた後の名乗りは捨てる。
    var hasEnded: Bool { report != nil }

    /// 流している間に、再現を保証しないものが使われた。**記録が既に名乗った理由と、同じ理由の 2 度目は名乗らない。**
    func noteUnreproducible(_ reason: String) {
        guard report == nil, named.insert(reason).inserted else { return }
        noticed.append(reason)
        Diagnostics.warn("Replaying: \(reason)")
    }

    /// 流している間に資源を読んだ (#4092)。**記録が同じ名前を控えていて、中身が違えば名乗る。** 記録に無い名前 (欄を
    /// 持たない記録・記録の実行が読まなかった名前) は照らさない。照合の一致 (`matched`) は変えない — 資源が違って絵が
    /// 割れれば、絵の照合が食い違いを名乗る。
    func noteResource(_ name: String, sha256: String) {
        resourcesRead += 1
        guard let recorded = record?.resources[name], recorded != sha256 else { return }
        noteUnreproducible(ReplayRecorder.Reason.resourceDiffers(name))
    }

    // MARK: - 外の入れ物

    /// 1 つの回の中の、入れ物 1 つの取り出し 1 回。
    private struct ExternalTake: Hashable {
        let key: ExternalChannels.Key
        let take: Int
    }

    /// 外の入れ物から値を取り出した。**記録に載る入れ物なら、届いていた値を捨てて、記録のこの回のこの取り出しの値を返す。**
    ///
    /// 回の外 (`setup()` の中・`Task` の続き) の取り出しには何も返さない — 記録する係は回の外の値を載せない。
    /// 記録の値を入れ物の型として読めなければ (記録の後にスケッチが変わった)、流せないと名乗って止める。
    func takeExternal<Value: Sendable>(
        _ live: [Value], from container: AnyObject, named name: String, frame: Int, time: Float
    ) -> [Value]? {
        guard report == nil else { return nil }
        let taken = externalChannels.take(
            from: container, named: name, isCodable: ReplayRecorder.isRecordable(Value.self), step: openOrdinal,
            frame: frame, valueType: String(describing: Value.self))
        switch taken.role {
        case .determinedByFrames:
            return nil
        case .outside:
            // 入り口が供給している間の名乗りは、入り口の名前で実行がする
            if taken.isNew, !externalChannels.isSupplying {
                noteUnreproducible(ReplayRecorder.Reason.outsideInput(name))
            }
            return nil
        case .recorded:
            break
        }
        // 記録する係と同じく、回の外で届いていた値は名乗る (返す値は無い)
        if openOrdinal == nil, !live.isEmpty { noteUnreproducible(ReplayRecorder.Reason.takenOutsideStep(name)) }
        guard let ordinal = openOrdinal, problem == nil else { return [] }
        let slot = ExternalTake(key: taken.key, take: taken.take)
        guard let fragments = pendingExternal.removeValue(forKey: slot) else { return [] }
        pendingExternalOrder.removeAll { $0 == slot }
        // 記録のこの見分けの入れ物と、流した側の入れ物が同じものか、記録が持つ事実で確かめる。違えば値を返さない
        if let fact = pendingIdentity.removeValue(forKey: slot), !fact.matches(taken) {
            if identityMismatch == nil {
                identityMismatch = (
                    name: name, recorded: fact.describe(),
                    replayed: ExternalIdentity(firstFrame: taken.firstFrame, type: taken.valueType).describe()
                )
            }
            return []
        }
        var values: [Value] = []
        values.reserveCapacity(fragments.count)
        for fragment in fragments {
            guard let value = Self.decodeExternal(fragment, as: Value.self) else {
                problem =
                    "The record holds a value for \(name) at step \(ordinal) that this sketch does not read as "
                    + "\(Value.self), so it cannot be replayed"
                return []
            }
            values.append(value)
        }
        return values
    }

    /// 記録の値 1 つを入れ物の値の型として読む。記録の形を持つ型 (``ExternalRecordable``) はその形で読んで戻す。
    private static func decodeExternal<Value>(_ fragment: ReplayRecord.Fragment, as _: Value.Type) -> Value? {
        if let recordable = Value.self as? any ExternalRecordable.Type {
            return (try? decodeOpened(recordable, fragment)) as? Value
        }
        guard let type = Value.self as? any Decodable.Type else { return nil }
        return (try? fragment.decoded(as: type)) as? Value
    }

    private static func decodeOpened<Recordable: ExternalRecordable>(
        _ type: Recordable.Type, _ fragment: ReplayRecord.Fragment
    ) throws -> Recordable {
        Recordable(externalRecord: try fragment.decoded(as: Recordable.Record.self))
    }

    /// 記録のこの回の外の値を、取り出しごとに並べて待たせる。
    private func loadExternal(of step: ReplayRecord.Step) {
        clearExternal()
        for entry in step.external {
            let slot = ExternalTake(
                key: ExternalChannels.Key(name: entry.name, instance: entry.instance), take: entry.take)
            if pendingExternal[slot] == nil { pendingExternalOrder.append(slot) }
            pendingExternal[slot, default: []].append(entry.value)
            if entry.firstFrame != nil || entry.type != nil {
                pendingIdentity[slot] = ExternalIdentity(firstFrame: entry.firstFrame, type: entry.type)
            }
        }
    }

    /// 開いている回の外の値と、その見分けの事実を捨てる。
    private func clearExternal() {
        pendingExternal.removeAll(keepingCapacity: true)
        pendingExternalOrder.removeAll(keepingCapacity: true)
        pendingIdentity.removeAll(keepingCapacity: true)
        identityMismatch = nil
    }

    /// 入れ物の見分けの事実 (記録の `firstFrame`・`type`)。記録が書いたものだけを照らす。
    private struct ExternalIdentity {
        let firstFrame: Int?
        let type: String?

        func matches(_ taken: ExternalChannels.Taken) -> Bool {
            (firstFrame.map { $0 == taken.firstFrame } ?? true) && (type.map { $0 == taken.valueType } ?? true)
        }

        /// 人に読む形 (食い違いの `recorded`・`replayed`)。
        func describe() -> String {
            var parts: [String] = []
            if let firstFrame { parts.append("first taken at frame \(firstFrame)") }
            if let type { parts.append("holds \(type)") }
            return parts.joined(separator: ", ")
        }
    }

    // MARK: - 機材の一覧

    /// 機材の一覧を引いた。**`live` は引かない** — 記録のこの呼び出しが値を変えていれば記録の値を、そうでなければ直前の
    /// 値 (初めは空) を返す。記録の値を一覧の型として読めなければ (記録の後にスケッチか mokume が変わった)、流せないと
    /// 名乗って止める。
    func takeDeviceList<Entry: Codable & Equatable & Sendable>(_ list: String, live: () -> [Entry]) -> [Entry] {
        if report == nil, problem == nil,
            let phase = ReplayPhase.current(openStep: openOrdinal, nextStep: nextOrdinal)
        {
            let take = deviceCalls.count(list, in: phase)
            if let index = pendingDevices.firstIndex(where: { $0.list == list && $0.take == take }) {
                let change = pendingDevices.remove(at: index)
                do {
                    deviceLists[list] = try change.value.decoded(as: [Entry].self)
                } catch {
                    problem =
                        "The record holds a list for \(list) that this sketch does not read as [\(Entry.self)], "
                        + "so it cannot be replayed"
                }
            }
        }
        return deviceLists[list] as? [Entry] ?? []
    }

    /// 開いている局面の、呼ばれなかった一覧の変化の最初のものを返し、変化を捨てる。
    private func takeUntakenDevices() -> ReplayRecord.DeviceList? {
        defer { pendingDevices.removeAll(keepingCapacity: true) }
        return pendingDevices.first
    }

    // MARK: - 入り口の状態

    /// 入り口の状態を控えた。**`live` は見ない** — 記録のこの控えで状態が変わっていれば記録の値を、そうでなければ
    /// いま見せている値を返す。
    func takeSourceState(_ live: SourceStatus, shown: SourceStatus, of key: ExternalChannels.Key) -> SourceStatus {
        guard report == nil, problem == nil,
            let phase = ReplayPhase.current(openStep: openOrdinal, nextStep: nextOrdinal)
        else { return shown }
        let take = stateCalls.count(key, in: phase)
        guard let index = pendingStates.firstIndex(where: { $0.key == key && $0.take == take }) else { return shown }
        return pendingStates.remove(at: index).status
    }

    /// 開いている局面の、控えられなかった状態の変化の最初のものを返し、変化を捨てる。
    private func takeUntakenStates() -> ReplayRecord.State? {
        defer { pendingStates.removeAll(keepingCapacity: true) }
        return pendingStates.first
    }

    /// 控えられなかった状態の変化の食い違い。流す側に、その入り口が無い (作らなくなった・足す時機が変わった)。
    private static func mismatch(untaken change: ReplayRecord.State, step: Int?, frame: Int) -> Mismatch {
        var became = "the input became \(change.status.state.rawValue)"
        if change.status.clients > 0 { became += " with \(change.status.clients) connected" }
        return Mismatch(
            step: step, frame: frame, what: "external", name: change.key.name, recorded: became,
            replayed: "no such input")
    }

    // MARK: - 当てる

    /// 開始のつまみの値を当てる。**保存を戻した後 (流す側は保存を持たない)・`setup()` の前。**
    ///
    /// 宣言の値が記録とビット列まで同じなら書かない (範囲の外に宣言した既定値を、書き込みで範囲へ収めない)。
    func applyStart(to registry: ParamRegistry) {
        guard let record, problem == nil else { return }
        for param in record.startParams {
            let current = registry.declarations.first { $0.name == param.name }?.value
            if let current, current.hasSameBits(as: param.value) { continue }
            let outcome = registry.write(param.value, to: param.name)
            guard outcome != .applied else { continue }
            differ(
                Mismatch(
                    step: nil, frame: 0, what: "params", name: param.name, recorded: Self.describe(param.value),
                    replayed: Self.describe(outcome)),
                at: .start)
        }
    }

    /// 次の回で時刻を指定した観測の枚を描くなら、その秒。
    var upcomingObserveTime: Float? {
        guard problem == nil else { return nil }
        return byOrdinal[nextOrdinal]?.observeTime
    }

    /// 入力を配る回が始まった。**記録のこの回のつまみの値を書き、入力を合流点へ積む。** 1 回の `advance()` で 1 度だけ。
    ///
    /// 記録が持つのは置かれた書き込み (収めた後の値) だけ (`ReplayRecorder.noteParam` は `ParamBox.write` が値を
    /// 置いた後にしか呼ばれない)。だから流す側では、そのまま置かれる (`.applied`) ほかは食い違いである — 名前が無い・
    /// 型が違う・候補の外・有限でない・範囲が変わって収め直された。
    func beginStep(input: InputState, registry: ParamRegistry) {
        guard openOrdinal == nil, problem == nil else { return }
        let ordinal = nextOrdinal
        // 開始 (束の `open()` と `setup()`) の一覧の変化を、流した側は呼ばなかった
        if ordinal == 0, let untaken = takeUntakenDevices() {
            differ(
                Mismatch(
                    step: nil, frame: 0, what: "external", name: untaken.list,
                    recorded: "the list changed (call \(untaken.take + 1) before the first frame)",
                    replayed: "not called"),
                at: .start)
        }
        if ordinal == 0, let untaken = takeUntakenStates() {
            differ(Self.mismatch(untaken: untaken, step: nil, frame: 0), at: .start)
        }
        openOrdinal = ordinal
        nextOrdinal += 1
        pendingDevices.removeAll(keepingCapacity: true)
        pendingStates.removeAll(keepingCapacity: true)
        guard let step = byOrdinal[ordinal] else { return }
        pendingDevices = step.devices
        pendingStates = step.states
        loadExternal(of: step)
        for param in step.params {
            let outcome = registry.write(param.value, to: param.name)
            guard outcome != .applied else { continue }
            differ(
                Mismatch(
                    step: ordinal, frame: step.frame, what: "params", name: param.name,
                    recorded: Self.describe(param.value), replayed: Self.describe(outcome)),
                at: .step(ordinal))
        }
        for event in step.inputs {
            // 記録はパスだけを持ち、中身は持たない (記録する側の名乗りと同じ)
            if event.carriesAFileByPath { noteUnreproducible(ReplayRecorder.Reason.fileByPath) }
            input.enqueue(event)
        }
    }

    /// `expose` された値。同じ名前は後のものが勝つ。
    func noteExposed(_ name: String, _ value: ExposedValue) {
        exposed[name] = value
    }

    /// フレームの頭で、差し出された値を捨てる (記録と同じ位置)。
    func clearExposed() { exposed.removeAll(keepingCapacity: true) }

    /// 回が終わった。**記録のこの回と照らす。**
    ///
    /// - Parameter hash: 画素のハッシュ。記録のこの回がハッシュを持つときだけ呼ぶ。
    func endStep(frame: Int, drew: Bool, drawFailed: Bool, hash: () -> String?) {
        guard let ordinal = openOrdinal else { return }
        openOrdinal = nil
        // 差し出された値を置き場ごと取り出す。回を閉じる間は値が差し出されないので、空にした置き場を戻して
        // 次の回も同じ置き場に入れる (置き場を共有したまま空にすると、容量ぶんを確保し直す)
        var values: [String: ExposedValue] = [:]
        swap(&values, &exposed)
        defer {
            values.removeAll(keepingCapacity: true)
            if exposed.isEmpty { swap(&values, &exposed) }
        }
        // 取り出されなかった外の値は、次の回へ持ち越さない
        let untaken = pendingExternalOrder.first.map { (slot: $0, count: pendingExternal[$0]?.count ?? 0) }
        let misidentified = identityMismatch
        clearExternal()
        let untakenDevices = takeUntakenDevices()
        let untakenStates = takeUntakenStates()
        guard problem == nil else { return }
        if drawFailed { Diagnostics.warn("Replaying: frame \(frame) failed to draw") }
        guard let expected = byOrdinal[ordinal] else {
            // 記録に無い回 (止めた作品で何も起きなかった回) に、流した側では何かが起きた
            if drew || drawFailed || !values.isEmpty {
                differ(
                    Mismatch(
                        step: ordinal, frame: frame, what: "step", name: nil, recorded: "nothing happened",
                        replayed: drew ? "drew frame \(frame)" : "exposed \(values.keys.sorted().joined(separator: ", "))"),
                    at: .step(ordinal))
            }
            return
        }
        if expected.frame != frame {
            return differ(
                Mismatch(
                    step: ordinal, frame: expected.frame, what: "frame", name: nil, recorded: "\(expected.frame)",
                    replayed: "\(frame)"),
                at: .step(ordinal))
        }
        if expected.drew != drew {
            return differ(
                Mismatch(
                    step: ordinal, frame: expected.frame, what: "drew", name: nil, recorded: "\(expected.drew)",
                    replayed: "\(drew)"),
                at: .step(ordinal))
        }
        // 記録の見分けの入れ物と、流した側で同じ見分けになった入れ物が違う (同じ名前の入れ物の順が入れ替わった・
        // 値の型が変わった)。値は返していない
        if let misidentified {
            return differ(
                Mismatch(
                    step: ordinal, frame: expected.frame, what: "external", name: misidentified.name,
                    recorded: misidentified.recorded, replayed: misidentified.replayed),
                at: .step(ordinal))
        }
        // 記録の実行で変わった一覧を、流した側は同じ回数だけ呼ばなかった
        if let untakenDevices {
            return differ(
                Mismatch(
                    step: ordinal, frame: expected.frame, what: "external", name: untakenDevices.list,
                    recorded: "the list changed (call \(untakenDevices.take + 1) in this step)",
                    replayed: "not called"),
                at: .step(ordinal))
        }
        // 記録の実行が取り出した値を、流した側は取り出さなかった (入り口を作らなくなった・供給の順が変わった)
        if let untaken {
            return differ(
                Mismatch(
                    step: ordinal, frame: expected.frame, what: "external", name: untaken.slot.key.name,
                    recorded: "\(untaken.count) value\(untaken.count == 1 ? "" : "s") taken",
                    replayed: "not taken"),
                at: .step(ordinal))
        }
        if let untakenStates {
            return differ(
                Self.mismatch(untaken: untakenStates, step: ordinal, frame: expected.frame), at: .step(ordinal))
        }
        for name in Set(expected.expose.keys).union(values.keys).sorted() {
            let recorded = expected.expose[name]
            let replayed = values[name]?.paramValue
            guard !Self.same(recorded, replayed) else { continue }
            return differ(
                Mismatch(
                    step: ordinal, frame: expected.frame, what: "expose", name: name,
                    recorded: recorded.map(Self.describe), replayed: replayed.map(Self.describe)),
                at: .step(ordinal))
        }
        if let recorded = expected.pixelHash {
            let replayed = hash()
            if replayed != recorded {
                return differ(
                    Mismatch(
                        step: ordinal, frame: expected.frame, what: "pixelHash", name: nil, recorded: recorded,
                        replayed: replayed ?? "could not be read back"),
                    at: .step(ordinal))
            }
        }
    }

    // MARK: - 進み

    /// `advance()` を 1 回始める。最初の 1 回の時刻が全体の時間の起点になる。
    package func beginAdvance(at time: Double) {
        if began == nil { began = time }
        advances += 1
        // 入力を配る回に届かないまま進み続ける (止まった・観測を待ち続ける) なら、流せないと名乗る
        if problem == nil, advances - nextOrdinal > Self.stallLimit {
            problem =
                "The replay stopped reaching the sketch's input: \(Self.stallLimit) frames passed without a step "
                + "(at step \(nextOrdinal) of \(lastOrdinal + 1))"
        }
    }

    /// 描いた枚の時間 (`advance()` 1 回ぶん)。
    package func noteFrameTime(frame: Int, seconds: Double) {
        frameTimes.append(FrameTime(frame: frame, seconds: seconds))
    }

    /// 記録の回をすべて流し終えたか、流せなくなったか。
    package var isFinished: Bool { problem != nil || (openOrdinal == nil && nextOrdinal > lastOrdinal) }

    /// 流し終えた。**最後の枚を照らし、結果を書く。** 2 度目からは何もしない。
    ///
    /// - Parameters:
    ///   - frame: 流した側が最後に描いた枚の番号。
    ///   - lastHash: 最後の枚の画素のハッシュ。記録が最後の枚を持つときだけ呼ぶ。
    ///   - now: いまの時刻 (全体の時間の終わり)。
    ///   - stoppedEarly: 終わりきる前に止められたなら、その理由。
    @discardableResult
    func finish(frame: Int, lastHash: () -> String?, now: Double, stoppedEarly: String? = nil) -> Report {
        if let report { return report }
        // 記録の終わりまで流していない結果を、一致と書かない。理由を渡されなければ、届かなかった回を名乗る
        if problem == nil, !isFinished {
            problem =
                stoppedEarly
                ?? "The replay did not reach the end of the record (it stopped at step \(nextOrdinal) of "
                + "\(lastOrdinal + 1))"
        }
        if problem == nil, let last = record?.last {
            if last.frame != frame {
                differ(
                    Mismatch(
                        step: nil, frame: last.frame, what: "last", name: nil, recorded: "frame \(last.frame)",
                        replayed: "frame \(frame)"),
                    at: .last)
            } else {
                let replayed = lastHash()
                if replayed != last.pixelHash {
                    differ(
                        Mismatch(
                            step: nil, frame: last.frame, what: "last", name: nil, recorded: last.pixelHash,
                            replayed: replayed ?? "could not be read back"),
                        at: .last)
                }
            }
        }
        let heaviest = frameTimes.max { $0.seconds < $1.seconds }
        let report = Report(
            schemaVersion: Self.reportVersion, record: source, id: record?.id,
            matched: problem == nil && mismatches == 0, steps: min(nextOrdinal, lastOrdinal + 1), frames: frame,
            mismatches: mismatches, firstMismatch: firstMismatch, unreproducible: unreproducible,
            problem: problem,
            timing: Report.Timing(
                seconds: max(0, now - (began ?? now)), heaviest: heaviest, frames: frameTimes))
        self.report = report
        write(report)
        return report
    }

    /// 結果を人へ 1 行で言う (道具の端末へ出る)。再現を保証しない理由があれば、後ろに並べる (#3575)。
    package static func summary(of report: Report) -> String {
        let place = report.record
        if let problem = report.problem { return "Could not replay \(place): \(problem)" + caveats(report) }
        let timing = report.timing
        let heaviest = timing.heaviest.map {
            "; the heaviest frame was \($0.frame) at \(Self.milliseconds($0.seconds))"
        }
        let seconds = String(format: "%.2f", timing.seconds)
        guard let first = report.firstMismatch else {
            return "Replayed \(report.frames) frames of \(place) in \(seconds) s\(heaviest ?? ""): every check matched the record"
                + caveats(report)
        }
        var what = first.what
        if let name = first.name { what += " \(name)" }
        let values = "recorded \(first.recorded ?? "nothing"), replayed \(first.replayed ?? "nothing")"
        return "The replay of \(place) first differed from the record at frame \(first.frame): \(what) (\(values)). "
            + "\(report.mismatches) check\(report.mismatches == 1 ? "" : "s") differed in all" + caveats(report)
    }

    /// 再現を保証しない理由を、1 行の後ろに足す形にする。無ければ空。
    private static func caveats(_ report: Report) -> String {
        report.unreproducible.isEmpty ? "" : ". " + report.unreproducible.joined(separator: ". ")
    }

    // MARK: - 内側

    /// 食い違いを数える単位。**単位ごとに高々 1 つ** (``Report/mismatches``)。
    private enum Check: Hashable {
        /// 開始のつまみの値。
        case start
        /// 記録の回 (`step`)。つまみの書き込みと回の終わりの照合を合わせて 1 つ。
        case step(Int)
        /// 最後の枚。
        case last
    }

    private var differed: Set<Check> = []

    private func differ(_ mismatch: Mismatch, at check: Check) {
        if firstMismatch == nil { firstMismatch = mismatch }
        if differed.insert(check).inserted { mismatches += 1 }
    }

    private func write(_ report: Report) {
        guard let reportURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AtomicFile.writeJSON(report, to: reportURL)
        } catch {
            Diagnostics.warn("Could not write the replay report to \(reportURL.path): \(Diagnostics.reason(error))")
        }
    }

    /// 値が同じか。**型と、数の成分のビット列まで比べる** — `==` は数として比べるので `-0.0` と `0` を同じと数えるが、
    /// `draw()` が読む値は違う (`ParamBox` が値の変化を数えるのと同じ見分け方)。同じビット列の NaN どうしは同じ。
    static func same(_ recorded: ParamValue?, _ replayed: ParamValue?) -> Bool {
        switch (recorded, replayed) {
        case (nil, nil): true
        case (let recorded?, let replayed?): recorded.hasSameBits(as: replayed)
        default: false
        }
    }

    /// 値を人に読む形にする: 型を名乗る `{"type", "value"}` の JSON (`.int(155)` と `.float(155)` を書き分ける)。
    static func describe(_ value: ParamValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        guard let data = try? encoder.encode(value) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// 流す側で、つまみの書き込みが置かれなかった (または収め直された) ことを人に読む形にする。
    static func describe(_ outcome: ParamOutcome?) -> String {
        switch outcome {
        case nil: "the sketch does not declare it"
        case .applied: "applied"
        case .clamped(_, let applied): "clamped to \(describe(applied))"
        case .typeMismatch: "refused: a different type from the declaration"
        case .notInChoices: "refused: outside the choices that are allowed"
        case .notFinite: "refused: not a finite number"
        }
    }

    private static func milliseconds(_ seconds: Double) -> String {
        String(format: "%.1f ms", seconds * 1000)
    }
}
