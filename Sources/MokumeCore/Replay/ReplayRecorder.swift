// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import MokumeDiagnostics

/// フレームの時計のスケッチの実行を、頭から終わりまで 1 本のファイルにする係 ([#3570])。
///
/// ## 何を残すか (ADR-0045 決定 10)
///
/// 同じ機械で、何フレーム目の絵もバイト単位で一致させるのに要るもの — 開始の状態 (乱数の種・開始時の
/// `@Param`・作者の時計の開始の秒と止めているか) と、`advance()` 1 回ごとの入力の束・つまみの変更・時刻を
/// 指定した観測・外の入れ物 (``ExternalQueue``・``ExternalInput``) から取り出した `Codable` な値。加えて、記録を
/// 流した側が照らす値として、毎フレームの `expose` の値と、60 フレームごと + 最後の 1 枚の画素のハッシュを残す。
///
/// ## 記録の単位は `advance()` の 1 回
///
/// 入力は ``InputState`` の `beginFrame` 1 回ぶんの束で持ち、**同じフレーム番号の束を畳まない**。`beginFrame` は
/// 呼ぶたびに `scrollY`・`dragX` ほかを 0 に戻し、`noLoop()` で止めた作品は回ごとに束を配るので、2 つの束を
/// 畳むと流したときに量が変わる。回には通し番号 (`step`) を付け、何も起きなかった止めた回は載せない (番号の欠けで表す)。
///
/// 入力は `InputState.enqueue` に入った時点の**生の形**で、注入の道と同じ `wireLine` の 1 行を JSON の
/// 値としてそのまま載せる (2026-10-23 の決定)。当てる前の姿なので、溢れて先に当てた 1 件も、和が溢れて
/// 捨てる 1 件も落とさない — 捨てる判定は流す側でも同じ層で起きる。
///
/// ## 終わり方
///
/// 書き途中は `<行き先>.<プロセス番号>.partial` で、``finish(last:)`` が `"complete": true` を書き、同期
/// (`fsync`) して閉じてから行き先へ改名する (電源が落ちても、改名した後の完成品が空にならない)。
/// **落ちた回は `.partial` のまま残り、行き先は作られない** — 完成として読まれない。`setup()` が投げて
/// 終わった実行も完成と呼ばない (``abandon(because:)``)。
///
/// 同じ行き先へ書く実行は、行き先の隣の錠 (`<行き先>.lock`・``ReplayClaim``) で 1 つに絞る。取れなければ
/// 記録を始めない。錠を取った実行は、前の回が同じ行き先に残した完成品と `.partial` を消す (今回の回が
/// 落ちたとき、古い完成品を今回のものと取り違えない)。**消すのは、実時間の時計で記録を始めない回も同じ**
/// (``ReplayClaim/discardPrevious()``)。`watch` の世代の行き先では、行き先に在る記録でないものは消さずに
/// その回を記録せず、書き終えた記録も行き先に置かれたものを上書きしない (``finish(last:)``)。
///
/// ## 外の入れ物の値 (#3572)
///
/// 入れ物の値は、**スケッチへ渡した時点** (``ExternalQueue/take()``・``ExternalInput/take()``) で控える。上限で捨てた
/// 後・最新の 1 つに畳んだ後の、スケッチが実際に受け取った並びである。1 件ごとに、入れ物の見分け
/// (``ExternalChannels/Key``) と、取り出したフレームの番号と作者の時計の秒 (``Arrival`` の `frame`・`time`) を持つ。
/// 届いた瞬間の host time は、機械ごとの起点に依るので載せない。回の外 (`setup()` の中・`Task` の続き) で
/// 取り出した値は、返す回を決められないので載せず、そう名乗る。
///
/// ## 機材の一覧 (#3572)
///
/// 機材の一覧 (`serialPorts()`・`midiDevices()`・`midiOutputs()`・`gamepads()`) を引いた結果も、外から届く値として
/// 載せる。一覧ごとに、**前に控えた値と変わった呼び出しだけ**を、最初の回の前 (束の `open()` と `setup()`) なら
/// 開始の `devices` に、回の中ならその回の `devices` に、何回目の呼び出しか (``PhasedCalls``) と値の全体で控える。
/// 最初の値は空の一覧と比べる。回と回の間 (`Task` の続き) で変わった値は、返す呼び出しを決められないので載せず、
/// そう名乗る。
///
/// ## 入り口の状態 (#4230)
///
/// mokume の入り口の状態と、サーバの相手の数は、実行が控えた値 (``RecordedSourceState``) を、機材の一覧と同じ数え方で
/// 載せる。**見せている値から変わった控えだけ**を、開始か回の `states` に書く。
///
/// ## 形は足せる向きにだけ変える
///
/// 版は ``schemaVersion``。流す側が当てるべきものを足す変更で上げる (`Schemas/replay-record.schema.json`)。
/// 版 2 は、回に外の入れ物の値 (`external`) を足した。版 3 は、開始と回に機材の一覧 (`devices`) を足した。
/// 版 4 は、開始と回に入り口の状態 (`states`) を足した。
///
/// [#3570]: https://github.com/mokume-metal/mokume/issues/3570
package final class ReplayRecorder: ExternalTaker {
    /// 記録の書式の版。
    static let schemaVersion = 4
    /// 画素のハッシュを取るフレーム番号の間隔。**そのフレーム番号が 60 の倍数のとき**に取る。
    static let hashInterval = 60
    /// 書き途中のファイルの名前の末尾。
    static let partialSuffix = ReplayClaim.partialSuffix
    /// 1 回の束に溜める入力の上限。**越えたら残りは載せず、再現を保証しないと書く。**
    private static let pendingInputLimit = 65_536
    /// 理由の文面 (記録に書く・英語)。
    ///
    /// 「再現を保証しない」ものは、記録の `unreproducible` に**種類ごとに 1 度**書く。保証の外にあるものを使った
    /// 実行が、黙って保証の内と名乗らないために、使われた時点でここへ書く。
    enum Reason {
        static let nonFiniteInput = "Replay is not guaranteed (non-finite input)"
        static let tooManyInputs = "Replay is not guaranteed (too many inputs between two frames)"
        /// ファイルのドロップと `selectInput`。パスだけを持ち、中身は持たない (`WebFile` の取得も同じ)。
        static let fileByPath =
            "Replay is not guaranteed (a dropped or chosen file is recorded by its path, not its contents)"
        static let webFile =
            "Replay is not guaranteed (a file fetched from a URL is not recorded, and its contents can change)"
        /// 画素のハッシュを取るために絵を読み戻せなかった。その枚は照らせない。
        static let pictureUnreadable =
            "Replay cannot be checked against every picture (a picture could not be read back to hash it)"
        static let drawFailed = "Replay is not guaranteed (a frame failed to draw)"
        /// 値を記録に載せない入り口 (マイク・カメラ・動画・手の姿勢) か、`Codable` でない値の入れ物から値が届く。
        static func outsideInput(_ name: String) -> String {
            "Replay is not guaranteed (input from outside the sketch, which the record does not hold: \(name))"
        }
        /// 記録に載せる入れ物の値を、回の外 (`setup()` の中・`Task` の続き) で取り出した。機材の一覧の値か入り口の状態が、
        /// 回と回の間 (`Task` の続き) で変わった。返す回を決められないので載せない (#3572)。
        static func takenOutsideStep(_ name: String) -> String {
            "Replay is not guaranteed (a value from outside the sketch was taken outside the delivery of a frame, "
                + "so the record cannot place it: \(name))"
        }
        /// 音の解析の値を読んだ (ウィンドウで録った記録だけ)。ウィンドウでは音が実時間で鳴り、ウィンドウなしで流すときは数で
        /// 進むので、解析の値は割れうる。鳴らすだけの音は名乗らない (#3575)。
        static func soundAnalysis(_ kind: String) -> String {
            "Replay is not guaranteed (the analysis of a sound was read, such as its level, spectrum, waveform or beat; "
                + "in a window sound plays in real time, and a replay counts frames: \(kind))"
        }
        /// 音の時計に依る値 (`soundTime`・`SoundFile.position`・`SoundFile.isPlaying`) を読んだ (ウィンドウで録った記録だけ)。
        /// ウィンドウでは音が実際に作った標本の数で、ウィンドウなしで流すときはフレームの数で進むので、値は割れうる (#4096)。
        static func soundClock(_ reader: String) -> String {
            "Replay is not guaranteed (a value that follows the clock of a sound was read, such as soundTime, or "
                + "the position or isPlaying of a sound file; in a window sound plays in real time, and a replay "
                + "counts frames: \(reader))"
        }
        /// 記録の実行の途中で、同じ名前の資源の中身が変わった (2 度目に読んだハッシュが 1 度目と違う・#4092)。
        static func resourceChanged(_ name: String) -> String {
            "Replay is not guaranteed (a resource changed while the sketch ran: \(name))"
        }
        /// 流す側で読んだ資源のハッシュが、記録が控えたものと違う (#4092)。
        static func resourceDiffers(_ name: String) -> String {
            "Replay is not guaranteed (a resource is not the one the record read, its hash differs: \(name))"
        }
        /// 資源を読めたが、ハッシュを取るためにもう 1 度読めなかった (#4092)。記録はその資源を控えず、流す側は照らせない。
        static func resourceUnhashed(_ name: String) -> String {
            "Replay is not guaranteed (a resource was read, but could not be read again to hash it: \(name))"
        }
        /// 待つ読み込み (`request…`) を使った。届くフレームは記録に無い (#3575)。
        static let waitingLoad =
            "Replay is not guaranteed (a request… load was used, and the frame its result arrives at depends on how "
            + "long it takes, which the record does not hold)"
        /// 走らせたまま、`.metal` の断片を差し替えた (#3575)。
        static func fragmentSwapped(_ name: String) -> String {
            "Replay is not guaranteed (a shader fragment was swapped in while the sketch ran: \(name))"
        }
    }

    /// 記録の識別子。**この記録を指す** (#2618 の観測 1 枚と条件の組)。
    let id: String
    /// 記録の行き先。
    let destination: URL
    /// 書き途中のファイル (`<行き先>.<プロセス番号>.partial`)。
    let partial: URL
    /// 終わりで、行き先に在るものを置き換えないか (`watch` の世代の行き先・``ReplayClaim/isGeneration``・#3999)。
    private let keepsWhatIsThere: Bool

    /// 行き先の錠。閉じる (終わり・書けなくなった・手放す) まで握る。
    private var claim: ReplayClaim?
    private var handle: FileHandle?
    private var buffer = ""
    private var failed = false
    private(set) var isFinished = false
    private var wroteHeader = false
    private var stepsWritten = 0
    private var stepsSinceFlush = 0

    private var start: Start?
    private var startClock: (seconds: Double, paused: Bool)?
    private var pendingInputs: [String] = []
    private var pendingParams: [NamedParamValue] = []
    private var pendingObserveTime: Float?
    private var exposed: [String: ExposedValue] = [:]
    /// ``exposed`` の置き場の番地 (辞書の格納は置き場への参照 1 語)。回をまたいで置き場が使い回され、
    /// 確保し直していないことを検査が確かめるための読み口。
    var exposedStorageAddress: UInt { unsafeBitCast(exposed, to: UInt.self) }
    private var notes: [Note] = []
    /// ``notes`` の理由。同じ理由を書き重ねないかを、並びを走査せずに見る。
    private var notedReasons: Set<String> = []
    private var openStep: Open?
    private var nextOrdinal = 0
    /// 読んだ資源 (読んだ順・#4092)。名前ごとに最初に読んだ中身のハッシュを持つ。
    private(set) var resources: [Resource] = []
    /// ``resources`` の名前からハッシュ。2 度目の読みを並びを走査せずに照らす。
    private var resourceHashes: [String: String] = [:]
    /// ファイルを読み直して取ったハッシュの控え (この記録の間だけ)。
    let resourceDigests = ResourceDigests()
    /// 値を取り出された外の入れ物の台帳。
    let externalChannels = ExternalChannels()
    /// 記録に見分けの事実 (`firstFrame`・`type`) を書き終えた入れ物。入れ物ごとに最初の 1 件にだけ書く。
    private var describedChannels: Set<ExternalChannels.Key> = []
    /// 機材の一覧の呼び出しの数え方。
    private var deviceCalls = PhasedCalls<String>()
    /// 一覧ごとに、最後に控えた値。控えていない一覧は空の一覧と比べる。
    private var deviceLists: [String: any Sendable] = [:]
    /// 開始の局面で控えた一覧 (記録の `start.devices` の 1 項目ずつ)。
    private var startDevices: [String] = []
    /// 入り口の状態の控えの数え方。
    private var stateCalls = PhasedCalls<ExternalChannels.Key>()
    /// 開始の局面で変わった入り口の状態 (記録の `start.states` の 1 項目ずつ)。
    private var startStates: [String] = []
    /// 記録の値を JSON に書く道具。**1 つを使い回す** — 外の入れ物の値は毎フレーム書くので、値ごとに作らない。
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }()

    /// 開始の状態。
    private struct Start {
        var seed: Int
        var params: [NamedParamValue]
        var frameRate: Int
        var width: Int
        var height: Int
        /// ウィンドウに出しながら回したか。
        var window: Bool
    }

    /// 1 回の `advance()` が、入力を配った時点で持ち込んだもの。
    private struct Open {
        var ordinal: Int
        var inputs: [String]
        var params: [NamedParamValue]
        var observeTime: Float?
        /// この回に外の入れ物から取り出した値 (取り出した順)。1 件が JSON の 1 項目。
        var external: [String] = []
        /// この回に変わった機材の一覧 (呼んだ順)。1 件が JSON の 1 項目。
        var devices: [String] = []
        /// この回に変わった入り口の状態 (控えた順)。1 件が JSON の 1 項目。
        var states: [String] = []
    }

    /// 読んだ資源 1 件 (記録の `resources` の 1 項目)。
    struct Resource: Codable, Equatable {
        var name: String
        var sha256: String
    }

    /// 再現を保証しない理由 1 件。
    private struct Note {
        var step: Int
        var reason: String
    }

    /// 錠を取り、前の回の残りを消して、開く。**開けなければ `nil`** で、理由を `failure` に載せる。
    ///
    /// - Parameter generation: 行き先が道具の作った `watch` の世代の名前か (``ReplayClaim/take(destination:generation:)``)。
    static func open(destination: URL, generation: Bool) -> (recorder: ReplayRecorder?, failure: String?) {
        let taken = ReplayClaim.take(destination: destination, generation: generation)
        guard let claim = taken.claim else { return (nil, taken.failure) }
        if let failure = claim.discardPrevious() { return (nil, failure) }
        return open(claim: claim)
    }

    /// 取った錠のもとで、書き途中のファイルを作る。**錠は記録が握り、終わりで手放す。**
    ///
    /// 書き途中のファイルは**新しく作れたときだけ**使う (`O_EXCL`)。前の回の `.partial` は ``ReplayClaim/discardPrevious()``
    /// が先に消しているので、在るのはその後に置かれたもので、置き換えずに理由を返す。
    static func open(claim: ReplayClaim) -> (recorder: ReplayRecorder?, failure: String?) {
        let partial = URL(
            fileURLWithPath: claim.destination.path + ".\(getpid())" + partialSuffix)
        let descriptor = Darwin.open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            let code = errno
            // 同じ名前のフォルダは記録が作ったものではないので消さず、それが理由だと名指す (#3943)
            if AtomicFile.isDirectory(partial, following: true) {
                return (nil, "\(partial.path) is a directory, not a file")
            }
            if code == EEXIST {
                return (nil, "\(partial.path) is already there, and it is left as it is")
            }
            return (nil, "Could not create \(partial.path): \(String(cString: strerror(code)))")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return (ReplayRecorder(claim: claim, partial: partial, handle: handle), nil)
    }

    private init(claim: ReplayClaim, partial: URL, handle: FileHandle) {
        self.id = UUID().uuidString.lowercased()
        self.destination = claim.destination
        self.keepsWhatIsThere = claim.isGeneration
        self.partial = partial
        self.claim = claim
        self.handle = handle
    }

    // MARK: - 開始の状態

    /// 開始の状態を控える。**`setup()` の前に呼ぶ** — 保存から戻した `@Param` の値を含む。
    ///
    /// 乱数の種は、作者が `randomSeed` を呼ぶまで常に 0 (`Randomness()`) なので、開始の種は 0 である。
    ///
    /// `window` は、ウィンドウに出しながら回したか。ウィンドウでは音が実時間で鳴り、拡大した字の焼きを次のフレームへ送る経路も
    /// ウィンドウのものなので、流す側が「ウィンドウで録った記録」と知っておくために残す。
    func noteStart(
        seed: Int, params: [NamedParamValue], frameRate: Int, width: Int, height: Int, window: Bool = false
    ) {
        start = Start(
            seed: seed, params: params, frameRate: frameRate, width: width, height: height, window: window)
    }

    /// 最初の枚が実際に使った、作者の時計の開始の秒と止めているか。**1 度だけ。**
    func noteStartClock(seconds: Double, paused: Bool) {
        guard startClock == nil else { return }
        startClock = (seconds, paused)
    }

    // MARK: - 溜める

    /// 入力の出来事が `InputState.enqueue` に入った。
    func noteInput(_ event: InputEvent) {
        guard !isFinished, !failed else { return }
        if pendingInputs.count >= Self.pendingInputLimit {
            noteUnreproducible(Self.Reason.tooManyInputs)
            return
        }
        // 1 行の末尾の改行は JSON の値に要らない
        var line = event.wireLine
        if line.hasSuffix("\n") { line.removeLast() }
        pendingInputs.append(line)
        if event.hasNonFiniteNumber { noteUnreproducible(Self.Reason.nonFiniteInput) }
        // 届いたパスの先の中身は持たない。届いた回に名乗る
        if event.carriesAFileByPath { noteUnreproducible(Self.Reason.fileByPath) }
    }

    /// 外から来た `@Param` の書き込みが入った (ウィンドウのつまみ・区画)。**収めた後の値**を残す。
    func noteParam(_ name: String, _ value: ParamValue) {
        guard !isFinished, !failed else { return }
        pendingParams.append(NamedParamValue(name: name, value: value))
    }

    /// 時刻を指定した観測の枚を描く。
    func noteTimedObservation(_ time: Float) {
        guard !isFinished, !failed else { return }
        pendingObserveTime = time
    }

    /// `expose` された値。同じ名前は後のものが勝つ。
    func noteExposed(_ name: String, _ value: ExposedValue) {
        guard !isFinished, !failed else { return }
        exposed[name] = value
    }

    /// フレームの頭で、差し出された値を捨てる (観測の `exposedValues` と同じ位置)。
    func clearExposed() { exposed.removeAll(keepingCapacity: true) }

    /// ウィンドウに出しながら録っているか (``noteStart(seed:params:frameRate:width:height:window:)`` の `window`)。
    /// 開始の状態を受け取る前 (`init` の中) は ``isWindowed`` で答える。
    var soundRunsInRealTime: Bool { start?.window ?? isWindowed }
    /// ウィンドウに出す実行か。記録を始めたときに実行が入れる。
    var isWindowed = false

    /// 書き終えたか (``isFinished``)。
    var hasEnded: Bool { isFinished }

    /// 再現を保証しないものが使われた。**同じ理由は 1 度だけ書く。**
    func noteUnreproducible(_ reason: String) {
        guard !isFinished, !failed, notedReasons.insert(reason).inserted else { return }
        notes.append(Note(step: openStep?.ordinal ?? nextOrdinal, reason: reason))
        Diagnostics.warn("Recording: \(reason). The record says so")
    }

    /// 資源を読んだ (#4092)。**最初に読んだ中身を控え**、同じ名前で中身が違えば、実行中に変わったと名乗る。
    func noteResource(_ name: String, sha256: String) {
        guard !isFinished, !failed else { return }
        guard let first = resourceHashes[name] else {
            resourceHashes[name] = sha256
            resources.append(Resource(name: name, sha256: sha256))
            return
        }
        if first != sha256 { noteUnreproducible(Self.Reason.resourceChanged(name)) }
    }

    // MARK: - 外の入れ物

    /// 外の入れ物から値を取り出した。**記録に載せる入れ物なら、開いている回へ控える。** 差し替えはしない (`nil`)。
    func takeExternal<Value: Sendable>(
        _ live: [Value], from container: AnyObject, named name: String, frame: Int, time: Float
    ) -> [Value]? {
        guard !isFinished, !failed else { return nil }
        let taken = externalChannels.take(
            from: container, named: name, isCodable: Self.isRecordable(Value.self), step: openStep?.ordinal,
            frame: frame, valueType: String(describing: Value.self))
        switch taken.role {
        case .determinedByFrames:
            return nil
        case .outside:
            // 入り口が供給している間の名乗りは、入り口の名前で実行がする
            if taken.isNew, !externalChannels.isSupplying { noteUnreproducible(Reason.outsideInput(name)) }
            return nil
        case .recorded:
            break
        }
        guard !live.isEmpty else { return nil }
        guard openStep != nil else {
            noteUnreproducible(Reason.takenOutsideStep(name))
            return nil
        }
        guard let head = encode(name), let seconds = encode(time) else { return nil }
        var prefix = "{\"name\":\(head)"
        if taken.key.instance > 0 { prefix += ",\"instance\":\(taken.key.instance)" }
        if taken.take > 0 { prefix += ",\"take\":\(taken.take)" }
        prefix += ",\"frame\":\(frame),\"time\":\(seconds)"
        // 入れ物の最初の 1 件にだけ、再生が見分けを確かめる事実を書く
        var description = ""
        if !describedChannels.contains(taken.key) {
            guard let type = encode(taken.valueType) else { return nil }
            description = ",\"firstFrame\":\(taken.firstFrame),\"type\":\(type)"
        }
        for value in live {
            guard let json = encodeExternal(value) else { return nil }
            openStep?.external.append(prefix + description + ",\"value\":" + json + "}")
            description = ""
        }
        describedChannels.insert(taken.key)
        return nil
    }

    /// 値の型を記録に載せられるか。`Codable` か、記録の形を持つ (``ExternalRecordable``) 型。
    static func isRecordable<Value>(_ type: Value.Type) -> Bool {
        type is any ExternalRecordable.Type || type is any Codable.Type
    }

    /// 外の入れ物の値 1 つを JSON にする。記録の形を持つ型はその形で、ほかは `Codable` のまま書く。
    private func encodeExternal<Value>(_ value: Value) -> String? {
        if let recordable = value as? any ExternalRecordable { return encodeRecord(recordable) }
        guard let encodable = value as? any Encodable else { return nil }
        return encode(encodable)
    }

    private func encodeRecord<Recordable: ExternalRecordable>(_ value: Recordable) -> String? {
        encode(value.externalRecord)
    }

    /// 機材の一覧を引いた。**値が変わっていれば控える。** 実物の一覧をそのまま返す。
    func takeDeviceList<Entry: Codable & Equatable & Sendable>(_ list: String, live: () -> [Entry]) -> [Entry] {
        let value = live()
        guard !isFinished, !failed else { return value }
        // 毎フレーム呼ばれうるので、値で比べ、変わったときだけ JSON にする
        let changed = value != (deviceLists[list] as? [Entry] ?? [])
        guard let phase = ReplayPhase.current(openStep: openStep?.ordinal, nextStep: nextOrdinal) else {
            // 回と回の間で変わった値は、返す呼び出しを決められない。控えずに名乗り、次に回の中で引いたときに控える
            if changed { noteUnreproducible(Reason.takenOutsideStep(list)) }
            return value
        }
        let take = deviceCalls.count(list, in: phase)
        guard changed, let name = encode(list), let json = encode(value) else { return value }
        deviceLists[list] = value
        var item = "{\"list\":\(name)"
        if take > 0 { item += ",\"take\":\(take)" }
        item += ",\"value\":\(json)}"
        if phase == ReplayPhase.start {
            startDevices.append(item)
        } else {
            openStep?.devices.append(item)
        }
        return value
    }

    /// 入り口の状態を控えた。**見せている値から変わっていれば書く。** いまの状態をそのまま見せる。
    func takeSourceState(_ live: SourceStatus, shown: SourceStatus, of key: ExternalChannels.Key) -> SourceStatus {
        guard !isFinished, !failed else { return live }
        let changed = live != shown
        guard let phase = ReplayPhase.current(openStep: openStep?.ordinal, nextStep: nextOrdinal) else {
            if changed { noteUnreproducible(Reason.takenOutsideStep(key.name)) }
            return live
        }
        let take = stateCalls.count(key, in: phase)
        guard changed, let name = encode(key.name), let state = encode(live.state) else { return live }
        var item = "{\"name\":\(name)"
        if key.instance > 0 { item += ",\"instance\":\(key.instance)" }
        if take > 0 { item += ",\"take\":\(take)" }
        item += ",\"state\":\(state)"
        if live.clients > 0 { item += ",\"clients\":\(live.clients)" }
        item += "}"
        if phase == ReplayPhase.start {
            startStates.append(item)
        } else {
            openStep?.states.append(item)
        }
        return live
    }

    // MARK: - 回

    /// 入力の束を配る回が始まった。**溜めたものをこの回へ持ち込む。** 1 回の `advance()` で 1 度だけ。
    func beginStep() {
        guard !isFinished, !failed, openStep == nil else { return }
        openStep = Open(
            ordinal: nextOrdinal, inputs: pendingInputs, params: pendingParams,
            observeTime: pendingObserveTime)
        nextOrdinal += 1
        pendingInputs.removeAll(keepingCapacity: true)
        pendingParams.removeAll(keepingCapacity: true)
        pendingObserveTime = nil
    }

    /// 回が終わった。何も起きなかった止めた回は載せない。
    ///
    /// - Parameters:
    ///   - frame: その回の終わりのフレーム番号。
    ///   - drew: フレームを**描けたか**。描けなかった枚 (止めた作品の回・描くのに失敗した枚) は偽で、ハッシュを取らない。
    ///   - drawFailed: 描こうとして失敗した枚か (`drew` は偽)。再現を保証しないと書く。
    ///   - hash: 画素のハッシュ。**描いた回で、フレーム番号が間隔の倍数のときだけ呼ぶ。** 読み戻せなければ
    ///     `nil` を返し、その枚は照らせないと記録に書く。
    func endStep(frame: Int, drew: Bool, drawFailed: Bool = false, hash: () -> String?) {
        guard let step = openStep else { return }
        openStep = nil
        // 差し出された値を置き場ごと取り出す。回を閉じる間は値が差し出されないので、空にした置き場を戻して
        // 次の回も同じ置き場に入れる (置き場を共有したまま空にすると、容量ぶんを確保し直す)
        var values: [String: ExposedValue] = [:]
        swap(&values, &exposed)
        defer {
            values.removeAll(keepingCapacity: true)
            if exposed.isEmpty { swap(&values, &exposed) }
        }
        guard !isFinished, !failed else { return }
        let hasContent =
            drew || drawFailed || !step.inputs.isEmpty || !step.params.isEmpty || step.observeTime != nil
            || !values.isEmpty || !step.external.isEmpty || !step.devices.isEmpty || !step.states.isEmpty
        guard hasContent else { return }
        if drawFailed { noteUnreproducible(Self.Reason.drawFailed) }
        var line = "{\"step\":\(step.ordinal),\"frame\":\(frame),\"drew\":\(drew)"
        if !step.inputs.isEmpty { line += ",\"inputs\":[" + step.inputs.joined(separator: ",") + "]" }
        if !step.params.isEmpty {
            guard let json = encode(step.params) else { return }
            line += ",\"params\":" + json
        }
        if let time = step.observeTime {
            guard let json = encode(Double(time)) else { return }
            line += ",\"observe\":{\"time\":" + json + "}"
        }
        if !step.devices.isEmpty { line += ",\"devices\":[" + step.devices.joined(separator: ",") + "]" }
        if !step.states.isEmpty { line += ",\"states\":[" + step.states.joined(separator: ",") + "]" }
        if !step.external.isEmpty { line += ",\"external\":[" + step.external.joined(separator: ",") + "]" }
        if !values.isEmpty {
            guard let json = encode(values) else { return }
            line += ",\"expose\":" + json
        }
        if drew, frame % Self.hashInterval == 0 {
            if let hash = hash(), let json = encode(hash) {
                line += ",\"pixelHash\":" + json
            } else if !failed {
                // 読み戻せなかった枚は、欠けたまま黙らない
                noteUnreproducible(Self.Reason.pictureUnreadable)
            }
        }
        line += "}"
        writeHeaderIfNeeded()
        guard !failed else { return }
        buffer += (stepsWritten == 0 ? "" : ",") + line
        stepsWritten += 1
        stepsSinceFlush += 1
        if stepsSinceFlush >= Self.hashInterval || buffer.utf8.count > 32_768 { flush() }
    }

    // MARK: - 終わり

    /// 最後まで書いて閉じ、行き先へ改名する。**2 度目からは何もしない。**
    ///
    /// 閉じる前に同期する (`fsync`)。改名の後に電源が落ちても、行き先が空のまま残らない。
    ///
    /// **`watch` の世代の行き先では、行き先に在るものを置き換えない** (#3999)。開いたときに行き先を空けてあるので、
    /// 在ればこの記録のものではない (記録している間に利用者が置いた)。`renamex_np(2)` の `RENAME_EXCL` で
    /// 「無ければ置く」を 1 回で行い、在れば書き終えた記録を ``keptAside`` の名前へ移して在処を言う (移せなければ
    /// `.partial` に残す)。`RENAME_EXCL` を受けないファイルシステムでは在るかを見てから改名するので、見てから
    /// 改名するまでの間に置かれたものは上書きされうる。
    /// 世代でない行き先 (`run --record`) は、利用者が名指した行き先なので置き換える。
    ///
    /// - Parameter last: 最後に描いたフレームの番号と画素のハッシュ。1 枚も描いていなければ `nil`。
    ///   描いたのに読み戻せなかった枚は ``noteUnreproducible(_:)`` で名乗ってから呼ぶ。
    func finish(last: (frame: Int, hash: String)?) {
        guard !isFinished else { return }
        isFinished = true
        guard !failed else { return }
        writeHeaderIfNeeded()
        guard !failed else { return }
        buffer += "]"
        if !notes.isEmpty {
            var items: [String] = []
            for note in notes {
                guard let reason = encode(note.reason) else { return }
                items.append("{\"step\":\(note.step),\"reason\":\(reason)}")
            }
            buffer += ",\"unreproducible\":[" + items.joined(separator: ",") + "]"
        }
        if !resources.isEmpty {
            guard let json = encode(resources) else { return }
            buffer += ",\"resources\":" + json
        }
        if let last {
            guard let hash = encode(last.hash) else { return }
            buffer += ",\"last\":{\"frame\":\(last.frame),\"pixelHash\":\(hash)}"
        }
        buffer += ",\"complete\":true}\n"
        flush()
        guard !failed, let handle else { return }
        do {
            try handle.synchronize()
            try handle.close()
            self.handle = nil
            let code =
                keepsWhatIsThere
                ? Self.placeWithoutReplacing(partial, at: destination) : Self.place(partial, at: destination)
            if keepsWhatIsThere, code == EEXIST {
                failed = true
                claim?.release()
                claim = nil
                keepAside()
                return
            }
            if let code { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        } catch {
            fail("Could not finish \(destination.path): \(Diagnostics.reason(error))")
            return
        }
        claim?.release()
        claim = nil
    }

    /// 世代の行き先が塞がれていたとき、書き終えた記録を ``keptAside`` の名前へ移して、在処を言う (#3999)。
    ///
    /// `.partial` の名前のままにすると、次の `watch --record` の始まり (``ReplayRequest/discardGenerations(of:)``) が
    /// 落ちた回の残りとして消すので、掃除の当たらない名前へ移す。移せなければ `.partial` に残し、移せなかった理由
    /// (その名前に既に何か在る・それ以外の失敗の理由) と、次の `watch --record` が片付けることを言う。
    ///
    /// - Parameter exclusive: 在れば断る改名 (``placeWithoutReplacing(_:at:exclusive:)``)。**差し替えるのは検査だけ。**
    func keepAside(exclusive: (URL, URL) -> Int32? = renameExclusive) {
        let kept = keptAside
        let reason =
            "Recording stopped: \(destination.path) was not replaced, because something that is not this record "
            + "was placed there while it was recorded"
        let notice: String
        if let code = Self.placeWithoutReplacing(partial, at: kept, exclusive: exclusive) {
            let why =
                code == EEXIST
                ? "\(kept.path) is already there"
                : "it could not be moved to \(kept.path): \(String(cString: strerror(code)))"
            notice =
                "\(reason). The record is left at \(partial.path), because \(why). The next mokume watch --record "
                + "clears it, so move it if you need it"
        } else {
            notice = "\(reason). The record is kept at \(kept.path)"
        }
        keepAsideNotice = notice
        Diagnostics.warn(notice)
    }

    /// ``keepAside(exclusive:)`` が言った 1 行。**読むのは検査だけ。**
    private(set) var keepAsideNotice: String?

    /// 世代の行き先が塞がれていたときに記録を移す名前 (`take-3.json` → `take-3.kept-<識別子の頭 8 字>.json`)。
    /// 世代の並び (`<stem>-<番号>.<ext>`) にも `.partial` の形にも当たらないので、番号を選ぶ側と掃除の側に触れられない。
    var keptAside: URL {
        let ext = destination.pathExtension
        let stem = destination.deletingPathExtension().lastPathComponent
        let name = "\(stem).kept-\(id.prefix(8))" + (ext.isEmpty ? "" : "." + ext)
        return destination.deletingLastPathComponent().appendingPathComponent(name)
    }

    /// 書き終えた `.partial` を行き先へ改名し、在るものを置き換える。
    ///
    /// - Returns: 改名できなかった理由の `errno`。改名できたら `nil`。
    private static func place(_ partial: URL, at destination: URL) -> Int32? {
        rename(partial.path, destination.path) == 0 ? nil : errno
    }

    /// 書き終えた `.partial` を、行き先に何も無いときだけ改名する (#3999)。
    ///
    /// `RENAME_EXCL` を受けないボリューム (``AtomicFile/renameFlagsUnsupported(_:)``) では、在るかを見てから改名する。
    ///
    /// - Parameter exclusive: 在れば断る改名。**差し替えるのは検査だけ** (受けないボリュームを演じる)。
    ///   断った・失敗した理由の `errno` を返し、置けたら `nil`。
    /// - Returns: 改名できなかった理由の `errno`。行き先に何か在れば `EEXIST`。改名できたら `nil`。
    static func placeWithoutReplacing(
        _ partial: URL, at destination: URL, exclusive: (URL, URL) -> Int32? = renameExclusive
    ) -> Int32? {
        guard let code = exclusive(partial, destination) else { return nil }
        guard AtomicFile.renameFlagsUnsupported(code) else { return code }
        // 見てから改名するまでの隙間は残る
        var status = stat()
        if lstat(destination.path, &status) == 0 { return EEXIST }
        return place(partial, at: destination)
    }

    /// `renamex_np(2)` の `RENAME_EXCL`。置けたら `nil`、断った・失敗した理由の `errno`。
    nonisolated static func renameExclusive(_ from: URL, _ to: URL) -> Int32? {
        renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 ? nil : errno
    }

    /// 完成と呼べない終わり方をした。**行き先は作らず、`.partial` を残す** — `setup()` が投げて終わった
    /// 実行は、1 枚も描いておらず、再生の土台にならない。理由を 1 度言う。2 度目からは何もしない。
    func abandon(because reason: String) {
        guard !isFinished else { return }
        fail(reason)
    }

    // MARK: - 書く

    private func writeHeaderIfNeeded() {
        guard !wroteHeader, !failed else { return }
        wroteHeader = true
        let start =
            start ?? Start(seed: 0, params: [], frameRate: 0, width: 0, height: 0, window: false)
        let clock = startClock ?? (0, false)
        guard let identifier = encode(id), let seconds = encode(clock.seconds), let params = encode(start.params)
        else { return }
        buffer += "{\"schemaVersion\":\(Self.schemaVersion),\"id\":\(identifier)"
        buffer += ",\"clock\":{\"kind\":\"frames\",\"frameRate\":\(start.frameRate)}"
        buffer += ",\"size\":{\"width\":\(start.width),\"height\":\(start.height)}"
        buffer += ",\"window\":\(start.window)"
        buffer += ",\"start\":{\"seed\":\(start.seed),\"seconds\":\(seconds)"
        buffer += ",\"paused\":\(clock.paused),\"params\":\(params)"
        if !startDevices.isEmpty { buffer += ",\"devices\":[" + startDevices.joined(separator: ",") + "]" }
        if !startStates.isEmpty { buffer += ",\"states\":[" + startStates.joined(separator: ",") + "]" }
        buffer += "}"
        buffer += ",\"steps\":["
    }

    private func flush() {
        stepsSinceFlush = 0
        guard !buffer.isEmpty, let handle, !failed else { return }
        do {
            try handle.write(contentsOf: Data(buffer.utf8))
            buffer.removeAll(keepingCapacity: true)
        } catch {
            fail("Could not write \(partial.path): \(Diagnostics.reason(error))")
        }
    }

    /// 書けなくなった・完成と呼べなくなった。**1 度だけ言い、以後は何も書かない。** 書き途中のファイルは
    /// 完成として読まれない形で残る。
    private func fail(_ message: String) {
        guard !failed else { return }
        failed = true
        isFinished = true
        buffer.removeAll()
        try? handle?.close()
        handle = nil
        claim?.release()
        claim = nil
        Diagnostics.warn("Recording stopped: \(message). The record is left unfinished at \(partial.path)")
    }

    /// 値を JSON にする。**キーを並べ直して、同じ値から同じ文字を出す。** 有限でない数 (`@Param` の既定値が
    /// `.nan` など) は、数としては書けないので文字列 `"nan"`・`"inf"`・`"-inf"` にする。
    ///
    /// **書けなければ黙って `null` にせず、記録を止める** — `null` はスキーマに無い形で、そのまま完成品に
    /// なれば、読み手が壊れた記録を正しいものとして受け取る。
    private func encode<Value: Encodable>(_ value: Value) -> String? {
        do {
            return String(decoding: try encoder.encode(value), as: UTF8.self)
        } catch {
            fail("Could not write a value of the record: \(Diagnostics.reason(error))")
            return nil
        }
    }

    /// 画素のバイト列のハッシュ (SHA-256・16 進)。**出口が受け取るのと同じ道の絵**(``DisplayImage``) を渡す。
    static func hash(of image: DisplayImage) -> String {
        SHA256.hash(data: image.bytes).map { String(format: "%02x", $0) }.joined()
    }
}

extension InputEvent {
    /// パスだけを持つ出来事か (ドロップした先・`selectInput` で選んだ先)。**中身は記録に持たない。**
    /// パスの無い落とし・取り消し (`path` が `nil`) は含めない。
    var carriesAFileByPath: Bool {
        switch self {
        case .fileDropped(let paths, _, _): !paths.isEmpty
        case .fileSelected(let path, _): path != nil
        default: false
        }
    }

    /// 数のどれかが有限でないか。**線は有限でない数を 0 で書く** (``wireLine``) ので、記録の中で 0 になり、
    /// 流すと食い違う — 記録は「再現を保証しない」と理由を書く。
    var hasNonFiniteNumber: Bool {
        switch self {
        case .mouseDown(let x, let y, _, _), .mouseUp(let x, let y, _), .mouseMoved(let x, let y):
            !x.isFinite || !y.isFinite
        case .mouseMovedBy(let dx, let dy), .scrolled(let dx, let dy):
            !dx.isFinite || !dy.isFinite
        case .pinched(let amount):
            !amount.isFinite
        case .fileDropped(_, let x, let y):
            !x.isFinite || !y.isFinite
        case .fileSelected, .focusChanged, .keyDown, .keyUp:
            false
        }
    }
}
