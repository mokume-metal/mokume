// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Metal
import MokumeDiagnostics
import Synchronization

/// コマンドの発行口 (`MTL4CommandQueue`) を作る関所。**GPU が一度答えなくなったプロセスでは、もう作らない**
/// ([#2052])。
///
/// ## なぜ要るか
///
/// 発行口を作る場所は 2 つある — ``RenderDevice`` の初期化子と、``RenderDevice/isAvailable`` の
/// 使い捨てである。どちらも、GPU が答えていなくても作れてしまう。#2052 では、GPU が詰まった後も
/// 検査が次の手順を約 5 分繰り返した。
///
/// 1. 待ちを期限 (``RenderDevice/waitLimitSeconds``) で打ち切る
/// 2. 土台を畳む
/// 3. 次の検査が新しい土台を作る
///
/// これで止まった発行口が溜まり (カーネルの中で止まった発行のスレッドが約 37 本)、画面の描画
/// (WindowServer) ごと機械が止まって、カーネルパニックになった (推定・確度は中〜高)。並列の幅を 1 に
/// しても、直列に溜まった。
///
/// ## 何をするか
///
/// **印は一方向で、一度立てたら下ろさない。** 立てるのは、合図の待ちが期限を越えたとき
/// (`RenderDevice` の `signalReached(_:while:)` — GPU の待ち 4 つがすべて通る 1 本) である。
/// 印が立つと、``makeQueue(on:)`` は作らずに ``RenderFailure/gpuNotResponding`` で断る。
/// 回復したかを見て下ろす形は採らない。GPU が答えるようになったかを確かめるには、発行口に仕事を
/// 積んで待つほかなく、それ自体が答えない GPU へ積み増す側に回るからである。プロセスを起こし直せば、
/// 印も消える。
///
/// **重い 1 フレームでも印は立つ。** 期限を越えた待ちからは、「1 フレームが描きすぎた」(``RenderFailure/timedOut(seconds:)``
/// が名乗る側) と「GPU が答えなくなった」を見分けられない。見分けずに立てる代償は、そのプロセスで
/// 新しい土台を作れなくなることである。製品の経路で 1 プロセスが作る土台は 1 つなので、効くのは
/// 土台を作り直し続ける道具と検査だけになる。だから文面 (印を立てた時の警告と
/// ``RenderFailure/gpuNotResponding``) は、どちらの場合もあると名乗り、起こし直すよう促す。
/// 描きすぎの側だけを名乗ると、読んだ人は減らせば済むと考えて、同じプロセスで作り直しを続ける
/// (#2052 の反証)。
///
/// **最初に印を立てた待ちを控える** (``closure``)。検査は全 suite を 1 つのプロセスで走らせるので、
/// 印が立つと以後の GPU の検査がすべて ``RenderFailure/gpuNotResponding`` で赤になる。期限切れが
/// 土台を畳む時 (`deinit`・投げない) なら、原因の検査は記録の上で緑のまま残る。最初の赤から原因を
/// 辿れるように、待ちの種類・期限・時刻を文面に添える (#2052 の反証)。
///
/// 既にある土台は止めない。その待ちは、自分の期限で今までどおり打ち切られる。
///
/// **プロセスで 1 つ** (``process``) が本物である。検査だけが自前の関所を土台へ渡す。そうすれば、
/// 印を立てる検査が同じプロセスの他の検査を巻き添えにしない。
///
/// ## 手放した発行口の解放を遅らせる ([#2054])
///
/// **土台が手放した発行口は、すぐには解放しない。** 後から ``retiredQueueLimit`` 本が手放される
/// まで、関所が持っておく (``retire(_:pastDeadline:)``)。
///
/// 発行口を解放した直後 (50〜200ms) に、同じプロセスが別の土台へ投入した仕事が、GPU の hang
/// (`kIOGPUCommandBufferCallbackErrorHang`) か page fault で打ち切られる。土台が待ちを済ませてから
/// 手放しても起きる。
///
/// 専用機で全検査を幅 1 で回した計測では、次のとおりだった。
///
/// - 基準: 6 回中 4 回で打ち切られた
/// - 解放を 8 本後まで遅らせた形: 5 回中 0 回 (集合を外す形と合わせて)
/// - キューを解放しない対照: 3 回中 0 回
/// - 解放の前に投入の結末を待つ形・常駐の集合を外すだけの形: 消えなかった
///
/// **これは根を直すのではなく、引き金をずらす対処である。** 打ち切りの根は Metal の側にあって、
/// こちらからは見えない。見えるのは「解放が引き金になる」ことだけなので、解放を後ろへずらす。
/// 解放しない対照でも、幅 16 の `EffectArgumentTests` では 30 回中 1 回が残った。だから、別の根が
/// あるかもしれない。
///
/// **遅らせ方は時間ではなく本数で決める。** 計測したのはこの形で、時間で待つ形 (解放の後に 200ms
/// 待つ) は検査 1 回の所要を 2.8 秒から 10.6 秒に延ばしたので採らなかった (#2054)。
///
/// **一度も投入していない発行口は通さない。** ``RenderDevice/isAvailable`` の使い捨てや、初期化子が
/// 途中で投げたときの発行口がそれに当たる。`isAvailable` の結果を控えても打ち切りは減らなかった
/// (#2054 の起票時の計測)。環に通すと、本物の発行口を押し出して早く解放させる。
///
/// 製品の経路では、1 プロセスが作る土台は 1 つなので、持つのは高々 1 本である。土台を作っては
/// 捨てる道具と検査でも、持つのは ``retiredQueueLimit`` 本で頭打ちになる。待ちを済ませて手放された
/// 発行口は、常駐の集合を外した後のもの (`RenderDevice` の `deinit`) なので、前の土台の資源までは
/// 生かさない。**待ちが期限を越えて手放されたものだけは、集合を付けたまま持つ** — 実行中のコマンドが
/// 踏む集合は外せないからである。そのプロセスでは以後、新しい土台を作らない (上の「何をするか」)。
///
/// **期限切れで手放したものは、環に入れず、プロセスの終わりまで持つ** ([#2235])。環に入れると、
/// 後から ``retiredQueueLimit`` 本が手放されたときに押し出され、実行中の仕事を載せたまま集合ごと
/// 解放される。それは `RenderDevice` の「実行中のものが終わる前に土台を畳まない」の約束を、期限切れの
/// 分岐だけが破る形になる。印が立った後は新しい土台を作らないので、持つ本数は増え続けない (印の前から
/// 在った土台のうち、期限を越えて手放されたものだけ)。
///
/// ## プロセスの外の記録 ([#2235])
///
/// 印はプロセスの中にしか無いので、`scripts/gpu-slot.py` の下で走っているときは、最初に印を立てた
/// ときに ``ExpiryRecord`` を 1 つ書く。`gpu-slot.py` は、記録があれば次の検査・計測を起こさない。
/// **書くのは ``process`` だけ**で、検査が自前で作る関所は書かない (検査の差し込みの期限切れで、機械の
/// 検査が止まってはならない)。検査の差し込み (答えの来ない投入) が ``process`` を通っても、
/// 知らせを黙らせるのと同じ条件で書かない (``close(after:limit:at:writesRecord:)``)。
///
/// **記録は読みもする。** `gpu-slot.py` が記録を読むのは起こすときだけなので、包んだ実行の中で後から
/// 起きるプロセス (exit test の子・`mokume watch` の世代) と、既に走っている別の枠の検査は、起こすときの
/// 検めを通らない。``process`` は、発行口を作る前に記録の有無を見て (`stat` 1 回)、あれば印が立って
/// いるのと同じに扱う (``isClosed``)。記録を持たない関所は何も読まない。
///
/// Metal 側の糸からは触らないが、``RenderDevice/isAvailable`` が隔離の外から呼ぶので、錠で
/// 守る (``CoalescedNotices`` と同じ作法)。
///
/// [#2052]: https://github.com/mokume-metal/mokume/issues/2052
/// [#2054]: https://github.com/mokume-metal/mokume/issues/2054
/// [#2235]: https://github.com/mokume-metal/mokume/issues/2235
package nonisolated final class CommandQueueGate: Sendable {
    /// 期限を越えた待ちの種類。GPU の待ちは 4 つで、どれも `RenderDevice` の `signalReached(_:while:)` を通る。
    enum Wait: Sendable, Equatable {
        /// 土台を畳む前の待ち (`deinit`)。**投げない**ので、待った検査は緑のまま残りうる
        case takingDown
        /// 投入済みの全部を待つ (`settle()`)
        case finishing
        /// 置き場が空くのを待つ (`waitForSlot`)
        case allocator
        /// 名指しの投入を待つ (`waitForSubmission`)
        case frameSlot

        /// 文面に入れる句 (`while …` に続く)。
        var phrase: String {
            switch self {
            case .takingDown: "taking down a drawing foundation"
            case .finishing: "waiting for the GPU to finish"
            case .allocator: "waiting for a command allocator to free up"
            case .frameSlot: "waiting for a frame slot to free up"
            }
        }
    }

    /// 最初に印を立てた待ち。
    package struct Closure: Sendable, Equatable {
        let wait: Wait
        /// その待ちの期限
        let limit: Duration
        /// 印を立てた時刻
        let date: Date

        /// 文面に添える句。時刻は手元の時間帯の ISO 8601 で、検査の記録 (`.build/test-log.txt`) や
        /// gpu-slot の起動元の記録と突き合わせられる形にする。
        var summary: String {
            "the first was while \(wait.phrase), past \(limit), at \(date.formatted(Date.ISO8601FormatStyle(timeZone: .current)))"
        }
    }

    private struct State {
        var closure: Closure?
        var queuesMade = 0
        /// 手放されて、解放を待っている発行口 (古い順)
        var retired: [any MTL4CommandQueue] = []
        /// 待ちが期限を越えて手放された発行口。**押し出さず、プロセスの終わりまで持つ** (#2235)
        var held: [any MTL4CommandQueue] = []
    }

    /// 手放された発行口を、解放せずに持っておく本数。計測 (#2054) では 8 本で打ち切りが消えた。
    /// 2 本では 30 回中 1〜2 回残った (#2007 の調査ログ 5)
    static let retiredQueueLimit = 8

    private let state = Mutex(State())

    /// 最初に印を立てたときに書く、プロセスの外の記録 (#2235)。持たなければ書かない。
    private let expiryRecord: ExpiryRecord?

    /// - Parameter expiryRecord: 最初に印を立てたときに書く記録。**既定は持たない** — 検査が自前で作る
    ///   関所は書かない。
    init(expiryRecord: ExpiryRecord? = nil) {
        self.expiryRecord = expiryRecord
    }

    /// プロセスで 1 つの関所。製品の経路と、自前の関所を渡さない検査はここを通る。
    /// **`gpu-slot.py` の下で走っていれば、期限切れの記録を書き、読みもする** (``ExpiryRecord``)。
    static let process = forProcess()

    /// プロセスの関所の作り方。**環境から記録をつなぐ配線は、ここ 1 箇所にある** — 外すと `gpu-slot.py` の
    /// 下でも記録を書かず読まない関所になる (検査が `process` と環境を突き合わせて見る)。
    ///
    /// - Parameter environment: 検査が差す環境。`nil` なら、このプロセスの環境を読む (読み場所は
    ///   ``ExpiryRecord/fromEnvironment(_:)`` の 1 箇所)。
    static func forProcess(environment: [String: String]? = nil) -> CommandQueueGate {
        CommandQueueGate(expiryRecord: .fromEnvironment(environment))
    }

    /// 発行口を作る。**印が立っていれば作らずに断る。**
    ///
    /// **作る間は錠を握らない。** 詰まった GPU では作る呼び出しそのものがドライバの中で待たされうる
    /// (#2052 では `RenderDevice.init` が WindowServer を待って止まっていた)。握ったまま待つと、印を
    /// 立てる側 (main actor) まで錠で止まる。見てから作るまでの間に別の糸が印を立てれば 1 本は
    /// 作られうるが、溜まり続ける形にはならない。
    func makeQueue(on device: any MTLDevice) throws(RenderFailure) -> any MTL4CommandQueue {
        guard !isClosed else { throw .gpuNotResponding }
        guard let queue = device.makeMTL4CommandQueue() else { throw .commandQueueUnavailable }
        state.withLock { $0.queuesMade += 1 }
        return queue
    }

    /// 合図の待ちが期限を越えた。**印を立てる。** 今回立てたなら `true` を返す (既に立っていれば
    /// `false`)。呼ぶ側は、`true` のときだけ人へ伝える。控えるのは最初の 1 回だけである。
    ///
    /// - Parameter writesRecord: 最初の印のとき、記録 (``ExpiryRecord``) を書くか。**検査の差し込み
    ///   (答えの来ない投入) の期限切れでは `false` を渡す** — 知らせを黙らせているのと同じ条件で、
    ///   本物の置き場へ書いて機械の検査を止めない (#2235)。書けなかったときは、1 度だけ名乗る。
    func close(
        after wait: Wait, limit: Duration, at date: Date = Date(), writesRecord: Bool = true
    ) -> Bool {
        let first = state.withLock { state in
            guard state.closure == nil else { return false }
            state.closure = Closure(wait: wait, limit: limit, date: date)
            return true
        }
        // 書くのは錠の外で、最初の 1 回だけ (#2235)。書けなくても投げず、1 度名乗る
        if first, writesRecord, let record = expiryRecord {
            if case .failed(let reason, let createdFile) = record.write(after: wait, limit: limit, at: date) {
                Diagnostics.warn(
                    Self.recordFailureNotice(at: record.path, reason: reason, createdFile: createdFile))
            }
        }
        return first
    }

    /// 記録を書けなかったときに 1 度出す 1 行。**実際に合わせて 2 通りを言い分ける。**
    ///
    /// - 記録のファイルを作れなかった: 記録が無いので、次の検査・計測は止まらない。
    /// - 作った後に書き損ねた (`createdFile`): 空か途中までのファイルが残り、`gpu-slot.py` は読めない記録として
    ///   止める。人が GPU の答えを確かめて消すまで止まる。
    static func recordFailureNotice(at path: URL, reason: String, createdFile: Bool = false) -> String {
        if createdFile {
            return "Could not finish writing the record of the GPU wait that went past its limit (\(path.path): \(reason)),"
                + " so an unreadable one is left there. gpu-slot.py stops the next test or measurement on it until a person"
                + " checks that the GPU answers and deletes it"
        }
        return "Could not write the record of the GPU wait that went past its limit (\(path.path): \(reason)), so the next"
            + " test or measurement started by gpu-slot.py will not be stopped by it — check that the GPU answers"
            + " before starting one"
    }

    /// 印が立っているか。**記録を持つ関所では、記録が在ることも印と同じに数える** (別のプロセスが期限を
    /// 越えた — 上の「プロセスの外の記録」)。`stat` 1 回で、記録を持たない関所は何も読まない。
    var isClosed: Bool { closure != nil || expiryRecordExists }

    /// 記録を持つ関所で、記録が在るか。
    var expiryRecordExists: Bool { expiryRecord?.exists ?? false }

    /// **別のプロセス (または前の回) の記録だけがあって、このプロセスは印を立てていない**か。
    /// ``RenderDevice/isAvailable`` が、装置の有無と記録の有無を分けるために読む。
    var onlyAnotherRunsRecord: Bool { closure == nil && expiryRecordExists }

    /// 記録の置き場。持たなければ `nil`。
    var expiryRecordPath: URL? { expiryRecord?.path }

    /// 最初に印を立てた待ち。立っていなければ `nil`。
    package var closure: Closure? { state.withLock { $0.closure } }

    /// 土台が手放した発行口を引き取る。**すぐには解放せず、後から ``retiredQueueLimit`` 本が手放された
    /// ときに解放する** (#2054。上の「手放した発行口の解放を遅らせる」)。
    ///
    /// 渡す前に、常駐の集合を発行口から外しておくこと。付けたままだと、集合が抱える前の土台の資源まで
    /// 生き延びる。
    ///
    /// - Parameter pastDeadline: **待ちが期限を越えて手放したものなら `true`。** 環に入れず、押し出されない
    ///   場所へ入れ、プロセスの終わりまで持つ (#2235。上の「手放した発行口の解放を遅らせる」)。
    ///   この場合は集合を外さずに渡す。
    func retire(_ queue: sending any MTL4CommandQueue, pastDeadline: Bool = false) {
        guard !pastDeadline else {
            state.withLock { $0.held.append(queue) }
            return
        }
        // 解放は錠の外で起こす (溢れた 1 本を外へ持ち出してから捨てる)
        let released: (any MTL4CommandQueue)? = state.withLock { state in
            state.retired.append(queue)
            let number = QueueReleaseProbe.noteRetired()
            guard state.retired.count > Self.retiredQueueLimit, !QueueReleaseProbe.keepsQueues else { return nil }
            QueueReleaseProbe.noteReleasing(number - Self.retiredQueueLimit)
            return state.retired.removeFirst()
        }
        _ = released
    }

    /// 診断: 手放されて、解放を待っている発行口の数。
    var retiredQueueCount: Int { state.withLock { $0.retired.count } }

    /// 診断: 待ちが期限を越えて手放され、プロセスの終わりまで持つ発行口の数 (#2235)。
    var heldQueueCount: Int { state.withLock { $0.held.count } }

    /// 診断: この関所を通って作った発行口の数。
    ///
    /// 検査は、印が立った後にこれが増えないことを見る。投げたことだけを見ると、作ってから投げる
    /// 形に崩れても気付けない。
    var queuesMade: Int { state.withLock { $0.queuesMade } }
}

/// 使い捨ての切り分け (#2427)。merge しない。**どちらの環境変数も無ければ何もしない。**
///
/// - `HANG_KEEP_QUEUES=1`: 手放された発行口を押し出さず、プロセスの終わりまで持つ
/// - `HANG_QUEUE_RECORD=<パス>`: 手放した時刻と解放する直前の時刻を、`<パス>.<pid>` へ書く。64 ビットの整数の並びで、
///   先頭が件数、続けて 1 件が 3 つ (種類 1 = 手放した・2 = 解放する直前 / 何本目か / 1970 年からのナノ秒)
///
/// 呼ぶのは関所の錠の中だけ。書き先はメモリへ写したファイルで、書くのは数個の代入で済む (殺されても残る)。
nonisolated enum QueueReleaseProbe {
    static let keepsQueues = ProcessInfo.processInfo.environment["HANG_KEEP_QUEUES"] == "1"

    private static let capacity = 5_000
    /// 錠の中からしか触らない
    nonisolated(unsafe) private static let words: UnsafeMutablePointer<Int64>? = {
        guard let path = ProcessInfo.processInfo.environment["HANG_QUEUE_RECORD"], !path.isEmpty else { return nil }
        let bytes = (1 + capacity * 3) * MemoryLayout<Int64>.stride
        let file = open("\(path).\(getpid())", O_RDWR | O_CREAT | O_TRUNC, 0o644)
        guard file >= 0 else { return nil }
        defer { close(file) }
        guard ftruncate(file, off_t(bytes)) == 0,
            let mapped = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0), mapped != MAP_FAILED
        else { return nil }
        // 最初の書き込みの頁の割り当てを、ここで済ませる
        memset(mapped, 0, bytes)
        return mapped.bindMemory(to: Int64.self, capacity: bytes / MemoryLayout<Int64>.stride)
    }()
    nonisolated(unsafe) private static var retiredSoFar = 0

    /// 何本目に手放したかを返す (1 から)。
    static func noteRetired() -> Int {
        retiredSoFar += 1
        note(1, retiredSoFar)
        return retiredSoFar
    }

    static func noteReleasing(_ number: Int) { note(2, number) }

    private static func note(_ kind: Int64, _ number: Int) {
        guard let words, words[0] < capacity else { return }
        let slot = 1 + Int(words[0]) * 3
        words[slot] = kind
        words[slot + 1] = Int64(number)
        words[slot + 2] = Int64(clock_gettime_nsec_np(CLOCK_REALTIME))
        words[0] += 1
    }
}
