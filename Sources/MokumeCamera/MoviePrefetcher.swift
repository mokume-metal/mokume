// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AVFoundation
import Foundation
import MokumeCore
import Synchronization

/// 動画の先の数コマを、main actor の外の仕事 (係) で復号して待たせておく ([#2523])。**実時間の時計
/// (``Clock/wallClock``) で流しているときだけ** ``Movie`` が使う。
///
/// main は毎フレーム、錠を 1 度だけ取って位置を頼み、列から位置のコマを選ぶだけで、待たない。
/// 位置のコマがまだ列に無ければ `nil` を返し、``Movie`` は前のコマを映したままにする — ループの
/// 継ぎ目と `jump()` で、読み手を作り直す間 main を止めないためである。
///
/// ## 係
///
/// - 係は自分の読み進めの核 (``MovieFrames``、自分の `AVAssetReader`) を、動画ファイルの場所から開き直して
///   持つ。main の読み手 (``MovieReader``) とは共有しない ([ADR-0042] 決定 7 の改訂 (2026-10-31))
/// - 境界を越えるのは、頼み (位置・世代・何周目か) と、用意したコマ (``VideoFrame`` — 変換と向きを済ませた
///   `DisplayImage` か、面のまま GPU で色を変換する `PixelSurface`) だけで、`CVPixelBuffer` などの OS の型は越えない
///   (`PixelSurface` は面を包んだ自前の `Sendable` な値 — ADR-0042 決定 5 の改訂 (2026-11-01))
/// - 列の長さは ``depth`` 枚。ループで流していれば、終わりの後に頭から読み続け、継ぎ目の先を
///   先に用意する
/// - 並列は `Task` で分ける (ADR-0010 決定 4。`DispatchQueue` は足さない)。復号の間は協調スレッドを
///   1 本塞ぐ
/// - **係の優先度は既定より下げる (`.utility`)。** `copyNextSampleBuffer()` は AVFoundation が GCD の既定の
///   キューに出す仕事を待つ。既定の優先度の同期の待ちが協調プールを埋めると、その仕事が走れずに止まる
///   (#3396 の実測)。係は動画 1 本につき 1 本その待ちを持つので、作品の仕事の側へ寄せない
///
/// ## 世代と何周目か
///
/// 頼みの**世代**は、位置が続かなくなる (``Movie/jump(_:)``・ループでないのに戻る) たびに 1 つ進み、
/// 係は先読みのコマを捨てて飛び先から読む。**何周目か** (lap) は、ループの継ぎ目で 1 つ進む。列のコマは
/// (何周目か, 表示の時刻) の順に並び、main は頼んだ位置以下で最も遅いコマを選ぶ。
///
/// ## 追い越された飛び先のコマ
///
/// 毎フレーム飛ぶと、係が用意したコマはいつも 1 つ以上前の世代になる。世代の違うコマを全部捨てると
/// 1 枚も渡せないので、**飛び先のコマ (その世代で最初に積んだコマ) だけは、渡す前に次の飛びに
/// 追い越されても残し、遅れて渡す** (#4361)。範囲は、まだ飛び先のコマを渡せていない飛びの並び
/// (``overtaken``) に限る。飛ぶ前に流していた位置のコマと、飛び先より先の先読みのコマは、次の飛びの
/// コマとして渡さない。飛び先が読めなかったことも、同じ範囲で伝える。
///
/// [ADR-0042]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0042-camera-and-audio-standard.md
/// [#2523]: https://github.com/mokume-metal/mokume/issues/2523
final class MoviePrefetcher {
    /// 列に待たせておく先のコマの数。
    nonisolated static let depth = 3
    /// 閉じるときに、係が止まるのを待つ期限 (秒)。4K の読み直しの最悪 (約 150 ms) の 3 倍強。
    /// 越えたら待たずに返り、係は次に止めを見たところで自分の読み手を閉じて抜ける。
    static let stopLimit = 0.5

    private let mailbox = PrefetchMailbox()
    private let wakes: AsyncStream<Void>.Continuation
    /// 係が抜けた合図。
    private let stopped = DispatchSemaphore(value: 0)
    private var serial = 0
    /// 最後に頼んだ世代。
    private var requested: Int?
    /// まだ飛び先のコマを渡せていない飛びの並びの、最初の世代。いまの世代のコマを渡し終えていれば `nil`。
    private var overtaken: Int?
    /// 最後に渡したコマが映る範囲。まだ 1 枚も渡していなければ `nil`。
    private(set) var shown: FrameSpan?
    /// 最後に渡したコマが、その前に渡したコマと同じコマか。飛んだ先が同じコマなら、読み直したコマが届く。
    private(set) var repeated = false
    /// 最後に投げた失敗の、読めなくなった位置 (秒)。追い越された飛び先の失敗では、いまの位置と違う。
    private(set) var failedAt: Double?
    /// ``picture(at:generation:lap:looping:)`` が投げたとき、読めない位置の手前で最後に読めたコマ。渡し済みなら `nil`。
    private(set) var lastReadable: VideoFrame?
    private var closed = false
    /// 閉じるときに期限を越えたか。**検査が読む。**
    private(set) var stopTimedOut = false

    /// 係を起こす。
    ///
    /// - Parameters:
    ///   - source: 開き直す動画ファイル。
    ///   - pause: 係が 1 枚ごとに呼ぶ (検査が係を塞ぐのに使う)。
    ///   - conversion: コマの変換。既定は係の変換器 (検査が、変換できない動画を作らずに失敗を差し込む)。
    init(source: MovieSource, pause: (@Sendable () -> Void)? = nil, conversion: PrefetchWorker.Conversion? = nil) {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wakes = continuation
        let mailbox = mailbox
        let stopped = stopped
        // 係は self も Movie も握らない (循環しない)
        Task.detached(priority: .utility) {
            await Self.run(source: source, mailbox: mailbox, wakes: stream, pause: pause, conversion: conversion)
            mailbox.state.withLock { $0.exited = true }
            stopped.signal()
        }
    }

    /// 捨てられたら止めを伝える。待たない (係は自分の読み手を閉じて抜ける)。
    deinit {
        mailbox.state.withLock {
            $0.stopping = true
            $0.frames.removeAll()
        }
        wakes.finish()
    }

    /// `position` 秒 (`lap` 周目、世代 `generation`) のコマを列から選ぶ。**待たない。**
    ///
    /// 位置のコマがまだ列に無ければ、追い越された飛びのうち最も新しい飛び先のコマを返し、それも無いか、
    /// 前に渡したコマのままなら `nil`。位置が係の読めなくなった所へ届いているか、追い越された飛び先が
    /// 読めなかったときは投げる。その手前で最後に読めたコマがまだ列にあれば、``lastReadable`` に置く。
    func picture(at position: Double, generation: Int, lap: Int, looping: Bool) throws(MovieFrames.Failure)
        -> VideoFrame?
    {
        lastReadable = nil
        serial += 1
        let request = PrefetchRequest(
            serial: serial, generation: generation, lap: lap, position: position, looping: looping)
        // 最初の頼みは飛びではない。そのコマは、次に飛んだら捨てる
        if let requested, requested != generation, overtaken == nil { overtaken = generation }
        requested = generation
        let oldest = overtaken ?? generation
        let (chosen, failed) = mailbox.state.withLock { state -> (PrefetchedFrame?, (Double, MovieFrames.Failure)?) in
            state.request = request
            state.frames.removeAll { $0.generation != generation && !($0.isLanding && $0.generation >= oldest) }
            let limit = PrefetchKey(lap: lap, time: position + Playhead.tolerance)
            var chosen: PrefetchedFrame?
            // 追い越された飛び先のコマは、いまの世代のコマより前に並ぶ
            if let index = state.frames.lastIndex(where: { $0.generation == generation && $0.key <= limit })
                ?? state.frames.lastIndex(where: { $0.generation != generation })
            {
                chosen = state.frames[index]
                state.frames.removeFirst(index + 1)
            }
            // 係は頼みの先を読むので、読めなくなった所へ着くまでは投げない。追い越された世代の失敗は、
            // 飛び先が読めなかったもの — 飛び先が読めた世代なら、そのコマを先に渡して範囲から外れている
            let failed = state.failure.flatMap {
                ($0.generation == generation ? $0.key <= limit : $0.generation >= oldest)
                    ? ($0.key.time, $0.failure) : nil
            }
            guard let chosen else { return (nil, failed) }
            // 選んだコマが頼みの位置のコマではなく、読めない所の手前のコマなら、読めなかったことも伝える。
            // 追い越された飛び先のコマは、その先の先読みが読めなかっただけなら、そのまま渡す
            return (chosen, chosen.stopped ?? (chosen.generation == generation ? failed : nil))
        }
        wakes.yield()
        if let chosen {
            // 同じコマかは終わりで比べる。コマの途中から読み直すと、始まりはその位置に切り詰められて届く
            repeated = shown?.end == chosen.end
            let time = repeated ? min(shown?.time ?? chosen.time, chosen.time) : chosen.time
            shown = FrameSpan(time: time, end: chosen.end)
            if let (position, failure) = failed {
                failedAt = position
                lastReadable = repeated ? nil : chosen.image
                throw failure
            }
            // 渡した飛びより前へは戻らない。読めなかったときは進めない — 係が次に読めるまで投げ続ける
            overtaken = chosen.generation == generation ? nil : chosen.generation + 1
            return chosen.image
        }
        if let (position, failure) = failed {
            failedAt = position
            throw failure
        }
        return nil
    }

    /// 係が最新の頼みを見て、列を埋め終えた (か、終わり・失敗で止まった) か。**検査が待つのに使う。**
    var isSettled: Bool {
        mailbox.state.withLock { $0.idle && $0.seen == serial }
    }

    /// 係が最後に頼みを見て 1 歩に取りかかった時刻。**検査が読む。**
    var lastStep: ContinuousClock.Instant {
        mailbox.state.withLock { $0.progressed }
    }

    /// 係が走り出したか (動画を開く前の印)。**検査が読む。**
    var hasStarted: Bool {
        mailbox.state.withLock { $0.started }
    }

    /// 係の今の状態を 1 行にしたもの。**検査が待ち切れの説明に載せる** — 係が進んでいるのに遅い (遅れ) のか、
    /// 頼みが新しいのに休んでいる (取りこぼし) のかを、記録 1 回で読み分けるため。
    ///
    /// 読み方:
    /// - `started=false`: 係の仕事がまだ走り出していない (協調プールの `.utility` が混んでいる)
    /// - `started=true idle=false seen=0`: 走り出したが、動画を開いている最中
    /// - `idle=true` で `seen` が `request` より小さい: 取りこぼし (頼みが新しいのに休んでいる)
    /// - `idle=false`: 1 歩の最中。`lastStep` は 1 歩に取りかかってからの経過なので、大きければ長い 1 歩
    ///   (復号が遅い) であり、取りこぼしの印ではない。`idle=true` のときの `lastStep` は休んでからの長さを含む
    var diagnosis: String {
        mailbox.state.withLock { $0.describe(requested: serial, now: .now) }
    }

    /// 係が動画を開けなかったか。開けなければ ``Movie`` は同期の読みに戻る。
    var isBroken: Bool {
        mailbox.state.withLock { $0.broken }
    }

    /// 係が自分の読み手を閉じて抜けたか。**検査が読む。**
    var hasExited: Bool {
        mailbox.state.withLock { $0.exited }
    }

    /// 係の読み手が読み直した回数。**検査が読む。**
    var restarts: Int {
        mailbox.state.withLock { $0.restarts }
    }

    /// 列に待たせているコマの数。**検査が読む。**
    var queued: Int {
        mailbox.state.withLock { $0.frames.count }
    }

    /// 係が抜けるのを `seconds` 秒まで待つ。抜けていれば `true`。**検査が使う** (``close()`` が期限を
    /// 越えた後に、係が自分で抜けることを確かめる)。
    func waitUntilStopped(_ seconds: Double) -> Bool {
        stopped.wait(timeout: .now() + seconds) == .success
    }

    /// 係を止め、期限 (``stopLimit``) まで抜けるのを待つ。2 度目からは何もしない。
    func close() {
        guard !closed else { return }
        stopWorker()
        if stopped.wait(timeout: .now() + Self.stopLimit) == .timedOut { stopTimedOut = true }
    }

    /// 止めを立てて、起こす合図を閉じる。待たない。
    private func stopWorker() {
        closed = true
        mailbox.state.withLock {
            $0.stopping = true
            $0.frames.removeAll()
        }
        wakes.finish()
    }

    // MARK: - 係

    /// 係の本体。起こされるたびに、頼みに合わせて列を埋める。
    private nonisolated static func run(
        source: MovieSource, mailbox: PrefetchMailbox, wakes: AsyncStream<Void>, pause: (@Sendable () -> Void)?,
        conversion: PrefetchWorker.Conversion?
    ) async {
        mailbox.state.withLock { $0.started = true }
        guard let frames = open(source) else {
            mailbox.state.withLock {
                $0.broken = true
                $0.idle = true
            }
            return
        }
        defer { frames.close() }
        var worker = PrefetchWorker(
            frames: frames,
            converter: FrameConverter(width: source.width, height: source.height, alpha: .straight),
            orientation: source.orientation, mailbox: mailbox, pause: pause, conversion: conversion)
        for await _ in wakes {
            guard worker.fill() else { break }
        }
    }

    /// 係の読み進めの核を、動画ファイルから開き直す。開けなければ `nil`。
    private nonisolated static func open(_ source: MovieSource) -> MovieFrames? {
        let asset = AVURLAsset(url: source.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let (track, range, canProvideSampleCursors, _) = try? MovieReader.inspect(asset, path: source.path)
        else { return nil }
        let keyFrames =
            source.indexesKeyFrames
            ? KeyFrameIndex(track: track, start: range.start, canProvideSampleCursors: canProvideSampleCursors)
            : nil
        return try? MovieFrames(
            asset: asset, track: track, start: range.start, duration: range.duration.seconds, keyFrames: keyFrames,
            damage: source.damage)
    }
}

/// 係が開き直す動画ファイルと、main の読み手が作るときに決めたこと。
nonisolated struct MovieSource: Sendable {
    let url: URL
    /// 失敗の説明に載せる名前。
    let path: String
    /// 鍵のコマの位置を引くか (``MovieReader/KeyFrameLookup/track``)。
    let indexesKeyFrames: Bool
    /// 記録された幅 (画素。回転の印を当てる前)。
    let width: Int
    /// 記録された高さ (画素。回転の印を当てる前)。
    let height: Int
    /// 1 枚ごとに当てる向き。
    let orientation: VideoOrientation
    /// 読めないとみなすコマの表示の時刻の範囲 (検査だけが渡す)。
    var damage: ClosedRange<Double>?
}

/// 列のコマの並びの鍵 (何周目か, 表示の時刻)。
nonisolated struct PrefetchKey: Comparable, Sendable {
    let lap: Int
    let time: Double

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.lap != rhs.lap ? lhs.lap < rhs.lap : lhs.time < rhs.time
    }
}

/// main の頼み。
nonisolated struct PrefetchRequest: Sendable {
    /// 頼んだ順の番号。
    let serial: Int
    let generation: Int
    let lap: Int
    let position: Double
    let looping: Bool
}

/// 1 枚のコマが映る範囲 (秒)。
nonisolated struct FrameSpan: Equatable, Sendable {
    /// 映ると分かっている最も早い位置。コマの途中から読み直したときは、表示の時刻より遅い。
    let time: Double
    /// 次のコマの表示の時刻。次が無ければ無限。
    let end: Double

    /// `position` 秒に映るのがこのコマか (コマの境目の余裕を含む)。
    func covers(_ position: Double) -> Bool {
        let limit = position + Playhead.tolerance
        return time <= limit && limit < end
    }
}

/// 係が用意したコマ。**`CVPixelBuffer`・`CMSampleBuffer` を持たない** — 変換した絵か、面の値 (``PixelSurface``。
/// 面を包んだ自前の `Sendable` な値で、ADR-0042 決定 7 の条件 2 の「OS の型」に当たらない — 決定 5 の改訂
/// (2026-11-01))。
nonisolated struct PrefetchedFrame: Sendable {
    let generation: Int
    let lap: Int
    let time: Double
    /// 次のコマの表示の時刻 (秒)。次が無ければ無限。
    let end: Double
    /// その世代で最初に用意したコマか (飛んだ世代なら、飛び先のコマ)。
    let isLanding: Bool
    /// 頼まれた位置が読めず、その手前で最後に読めたコマなら、その位置と理由。
    let stopped: (position: Double, failure: MovieFrames.Failure)?
    let image: VideoFrame

    var key: PrefetchKey { PrefetchKey(lap: lap, time: time) }
}

/// main と係の間の受け渡し。錠 1 つで守る。
nonisolated final class PrefetchMailbox: Sendable {
    struct State: Sendable {
        /// 最新の頼み。
        var request: PrefetchRequest?
        /// 係が見た最新の頼みの番号。
        var seen = 0
        /// 係が仕事を終えて、次に起こされるのを待っているか。
        var idle = false
        /// 待たせているコマ (世代、並びの鍵の順)。最新の頼みと違う世代のコマは、飛び先のコマ 1 枚まで。
        var frames: [PrefetchedFrame] = []
        /// ループでないまま終わりまで読んだか、ループでも先に用意するコマが無い (今の世代で)。
        var ended = false
        /// 読めなくなった世代と所と理由。所は、頼みより先のことがある。
        var failure: (generation: Int, key: PrefetchKey, failure: MovieFrames.Failure)?
        /// 係が動画を開けなかった。
        var broken = false
        var stopping = false
        /// 係が読み手を閉じて抜けた。
        var exited = false
        var restarts = 0
        /// 係の仕事が走り出した (動画を開く前)。
        var started = false
        /// 係が最後に頼みを見て 1 歩に取りかかった時刻。
        var progressed = ContinuousClock.now

        /// 待ち切れの説明に載せる 1 行。`requested` は main が最後に出した頼みの番号。
        func describe(requested: Int, now: ContinuousClock.Instant) -> String {
            "started=\(started) idle=\(idle) seen=\(seen) request=\(requested) frames=\(frames.count) "
                + "failure=\(failure != nil) ended=\(ended) broken=\(broken) stopping=\(stopping) exited=\(exited) "
                + "lastStep=\(now - progressed) ago"
        }
    }

    let state = Mutex(State())
}

/// 係の仕事の中身。係の仕事の上にだけ居る (``MovieFrames`` と変換器を持つので送れない)。
nonisolated struct PrefetchWorker {
    typealias Conversion = @Sendable (CVPixelBuffer) throws(FrameConverter.Failure) -> DisplayImage

    let frames: MovieFrames
    let converter: FrameConverter
    let orientation: VideoOrientation
    let mailbox: PrefetchMailbox
    let pause: (@Sendable () -> Void)?
    /// ``MovieReader/conversion`` と同じ、変換の差し込み口。
    let conversion: Conversion?
    /// 列に積んでいる世代と何周目か。
    private var generation = -1
    private var lap = 0
    /// 読めなくなったか、変換できなかった所と理由。読めている間は `nil`。**頼みがここへ届くまでは試し直さない** — 届く前の
    /// 頼みは読み手より手前に居るだけで、戻ったのではない (#4354)。
    private var failed: (key: PrefetchKey, reason: MovieFrames.Failure)?
    /// いまの世代で最後に積んだコマの番号 (``MovieFrames/Decoded/serial``)。
    private var published: Int?
    /// いまの世代の最初のコマを積んだか。変換できなければ立てない — 係はそのコマに留まり、先を読まない。
    private var landed = false

    init(
        frames: MovieFrames, converter: FrameConverter, orientation: VideoOrientation, mailbox: PrefetchMailbox,
        pause: (@Sendable () -> Void)?, conversion: Conversion?
    ) {
        self.frames = frames
        self.converter = converter
        self.orientation = orientation
        self.mailbox = mailbox
        self.pause = pause
        self.conversion = conversion
    }

    /// 頼みに合わせて、列が埋まるか止まるまで読む。止めを見たら `false`。
    mutating func fill() -> Bool {
        while true {
            let snapshot = mailbox.state.withLock { state -> (PrefetchRequest, Int, Bool)? in
                guard !state.stopping, let request = state.request else { return nil }
                state.seen = request.serial
                state.idle = false
                state.progressed = .now
                let limit = PrefetchKey(lap: request.lap, time: request.position + Playhead.tolerance)
                let ahead = state.frames.count(where: { $0.generation == request.generation && $0.key > limit })
                return (request, ahead, state.ended)
            }
            guard let (request, ahead, ended) = snapshot else {
                return mailbox.state.withLock { state in
                    state.idle = true
                    return !state.stopping
                }
            }
            pause?()
            guard step(request: request, ahead: ahead, ended: ended) else {
                // することが無い。頼みが変わっていなければ休む (変わっていれば、もう 1 周見る)
                let rest = mailbox.state.withLock { state -> Bool in
                    guard state.request?.serial == request.serial || state.stopping else { return false }
                    state.idle = true
                    return true
                }
                if rest { return mailbox.state.withLock { !$0.stopping } }
                continue
            }
        }
    }

    /// 1 歩進める。することが無いか、コマを変換できなければ `false`。**`true` を返すのは、読み手か列か失敗の印が進んだときだけ** —
    /// 進まないのに返すと、``fill()`` が休まずに回り続ける (#4354)。
    private mutating func step(request: PrefetchRequest, ahead: Int, ended: Bool) -> Bool {
        let limit = PrefetchKey(lap: request.lap, time: request.position + Playhead.tolerance)
        // これから読む所。読めなければ、ここを読めなくなった所にする
        var reading = PrefetchKey(lap: request.lap, time: request.position)
        do {
            if request.generation != generation {
                // 飛んだ。先読みのコマを捨てて飛び先から読む。まだ渡していない飛び先のコマは、次の飛び先の
                // コマを積むまで残す (読むのに 1 フレームより長くかかると、いつもここで追い越されている)
                generation = request.generation
                lap = request.lap
                // 前の世代で積んだコマは渡らないことがあるので、飛び先が同じコマでも積み直す
                published = nil
                landed = false
                mailbox.state.withLock {
                    $0.frames.removeAll { !$0.isLanding }
                    $0.ended = false
                }
                return try move(to: request)
            } else if request.lap > lap {
                // main が先に継ぎ目を越えた (列が追いつかなかったか、継ぎ目の手前で読めなくなっていた)
                lap = request.lap
                mailbox.state.withLock { $0.ended = false }
                return try move(to: request)
            } else if let failed {
                // 読めなくなった後。頼みがそこへ届き、読み手の規則 (1 秒より先) を満たすまでは試さない
                guard failed.key <= limit else { return false }
                return try move(to: request)
            } else if request.lap == lap, let upcoming = frames.upcoming, upcoming.time <= limit.time {
                // 列が位置に追いついていない。読み手の判定で読み進めるか読み直す
                try frames.advance(to: request.position)
                return publish()
            } else if ahead < MoviePrefetcher.depth, !ended {
                if let next = frames.nextTime {
                    reading = PrefetchKey(lap: lap, time: next)
                    try frames.step()
                } else {
                    guard request.looping else {
                        mailbox.state.withLock { $0.ended = true }
                        return false
                    }
                    // 継ぎ目の先を先に用意する
                    lap += 1
                    reading = PrefetchKey(lap: lap, time: 0)
                    try frames.advance(to: 0)
                    // 1 コマだけの動画は、頭へ戻っても同じコマのまま。次の周も用意するものが無い
                    if frames.current?.serial == published {
                        mailbox.state.withLock { $0.ended = true }
                        return false
                    }
                }
                return publish()
            } else {
                return false
            }
        } catch {
            // 頼まれた位置へ読み進める途中で読めなくなった。その手前で最後に読めたコマは渡す
            if let end = frames.lastReadableEnd { publish(endingAt: end, stopped: (reading.time, error)) }
            fail(at: reading, error)
        }
        return true
    }

    /// `key` で読めなくなったと覚え、main に伝える。
    private mutating func fail(at key: PrefetchKey, _ failure: MovieFrames.Failure) {
        failed = (key, failure)
        mailbox.state.withLock { [generation] in
            $0.failure = (generation, key, failure)
            $0.restarts = frames.restarts
        }
    }

    /// 頼まれた位置へ読み手を動かす。読めなくなった後で、読み手の規則 (手前へ戻る・1 秒より先) が
    /// 試さないと答えたら、前の失敗をこの位置のものとして main に伝え、`false` を返す。
    private mutating func move(to request: PrefetchRequest) throws(MovieFrames.Failure) -> Bool {
        guard try frames.advance(to: request.position) else {
            if let failed { fail(at: PrefetchKey(lap: request.lap, time: request.position), failed.reason) }
            return false
        }
        return publish()
    }

    /// 読み手のいまのコマを変換して列に積み、main に伝えていた失敗を下ろす。同じコマは 2 度積まない。
    ///
    /// 変換できなければ main に伝え、`false` を返す。**積んだ印は変換が通った後に書き、失敗も通るまで
    /// 下ろさない** — そのコマに留まる間、main は投げ続け、係は次の頼みで 1 回だけ試し直す (#4362)。
    ///
    /// - Parameters:
    ///   - end: コマが映る範囲の終わり。省けば、次のコマの表示の時刻。
    ///   - stopped: 頼まれた位置が読めず、その手前のコマを積むなら、その位置と理由。
    @discardableResult
    private mutating func publish(
        endingAt end: Double? = nil, stopped: (position: Double, failure: MovieFrames.Failure)? = nil
    ) -> Bool {
        defer { mailbox.state.withLock { $0.restarts = frames.restarts } }
        guard let frame = frames.current, frame.serial != published else {
            failed = nil
            mailbox.state.withLock { $0.failure = nil }
            return true
        }
        let image: VideoFrame
        // 面のまま渡せるなら面で (#2962)。色の表が無ければ、係の上で作る (main では作らない)。
        // 記録の大きさと違うコマ (途中で大きさが変わる動画) は、変換器が縮めるので面に乗せない (#3690)
        if case .success(let surface) = SurfaceRoute.surface(
            for: frame.buffer, alpha: .straight, reshaped: orientation != .identity || conversion != nil,
            expecting: (converter.width, converter.height), builds: true)
        {
            image = .surface(surface)
        } else {
            do {
                image = .converted(try convert(frame.buffer).oriented(orientation))
            } catch {
                fail(at: PrefetchKey(lap: lap, time: frame.time), MovieFrames.Failure(reason: error.description))
                return false
            }
        }
        published = frame.serial
        failed = nil
        let isLanding = !landed
        landed = true
        let prefetched = PrefetchedFrame(
            generation: generation, lap: lap, time: frame.time, end: end ?? frames.nextTime ?? .infinity,
            isLanding: isLanding, stopped: stopped, image: image)
        mailbox.state.withLock { state in
            state.failure = nil
            // 変換の間に飛んでいれば、飛び先のコマだけを積む
            guard state.request?.generation == prefetched.generation || prefetched.isLanding, !state.stopping
            else { return }
            // 前の飛び先のコマは、新しい飛び先のコマが届いたら要らない
            if prefetched.isLanding { state.frames.removeAll() }
            state.frames.append(prefetched)
        }
        return true
    }

    private func convert(_ buffer: CVPixelBuffer) throws(FrameConverter.Failure) -> DisplayImage {
        if let conversion { return try conversion(buffer) }
        return try converter.convert(buffer)
    }
}

/// 実時間の時計で流す位置の並びから、先読みの頼みの世代と何周目かを数える ([#2523])。
///
/// - 飛ぶよう頼まれた (``Movie/jump(_:)``) フレームで世代が進み、何周目かは 0 に戻る。**いまの位置と同じ
///   位置か、映っているコマの中と分かっている位置へ飛んだフレームは続きとみなし、どちらも変えない** —
///   同じ所や、1 コマに満たない幅で毎フレーム飛ぶ作品で、係が同じコマを読み直し続けないため (#4361)
/// - 位置が戻ったとき、ループで流していれば継ぎ目として何周目かが進み、そうでなければ (終わりから
///   流し直した、など) 世代が進む
///
/// ループで流している間に手前へ飛ぶと、`jump` は世代を進めるので取り違えない。
///
/// [#2523]: https://github.com/mokume-metal/mokume/issues/2523
nonisolated struct PlaybackContinuity: Equatable {
    private(set) var generation = 0
    private(set) var lap = 0
    private var last: Double?

    /// このフレームの位置を受けて数え直す。
    ///
    /// - Parameters:
    ///   - position: 映す位置 (秒)。
    ///   - jumped: このフレームで、飛ぶよう頼まれた位置へ移ったか。
    ///   - looping: ループで流しているか。
    ///   - shown: 映っているコマの範囲。
    mutating func note(position: Double, jumped: Bool, looping: Bool, shown: FrameSpan? = nil) {
        defer { last = position }
        guard let last else { return }
        if jumped {
            // 前の位置も見る。映っているコマの外へ飛んで、まだ届かないうちに戻ったなら、続きではない
            if position == last { return }
            if let shown, shown.covers(last), shown.covers(position) { return }
            generation += 1
            lap = 0
        } else if position < last - Playhead.tolerance {
            if looping {
                lap += 1
            } else {
                generation += 1
                lap = 0
            }
        }
    }

    /// 続きを切る (同期の読みから先読みへ戻ったとき)。次の位置から新しい世代で数える。
    mutating func cut() {
        generation += 1
        lap = 0
        last = nil
    }
}
