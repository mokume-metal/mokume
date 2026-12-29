// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AVFoundation
import CoreMedia

/// 動画の映像のトラックを表示順に読み進め、頼まれた位置に映っているコマを持つ、読み進めの核。
///
/// ``MovieReader`` から、`AVAssetReader` を開いて読み進め・読み直す部分だけを切り出したもの
/// ([#2523])。読み方 (読み進めるか・読み直すか・読めなくなった後にいつ試すか) は ``MovieReader`` の
/// 説明のとおりで、ここはその中身を持つ。変換と向き、同じコマを 2 度渡さない印は ``MovieReader`` に残る。
///
/// **`Sendable` にしない。** 1 つの核を触るのは 1 本の流れだけで、この型はその上に閉じている。
/// 隔離を持たないのは、main actor の外 (先読みの係) でも同じ核を持てるようにするためである。
///
/// [#2523]: https://github.com/mokume-metal/mokume/issues/2523
nonisolated final class MovieFrames {
    /// 読めなかった理由。人が読む 1 文。
    struct Failure: Error, Equatable, Sendable {
        let reason: String
    }

    /// 届いた 1 枚。
    struct Decoded {
        /// 表示時刻 (秒)。トラックの始まりを 0 とする。
        let time: Double
        let buffer: CVPixelBuffer
        /// 届いた順の番号。同じコマを 2 度渡さないための印。
        let serial: Int
    }

    /// これより先へ飛ぶときは、読み進めずに読み直す (秒)。
    ///
    /// 読み進めると、飛んだ間のコマを全部復号して変換する。読み直すと、その位置の手前の鍵のコマから
    /// 復号し直すが、飛び先より前のコマは変換しない。普通の動画の鍵のコマの間隔 (1〜2 秒) と同じ桁に
    /// 置く。**鍵のコマの位置を引けても縮めない** — 間に鍵のコマが無くても、遠い先は読み直すほうが
    /// 速い ([#2764] の実測: 4K で 75 コマ先へ読み進めると 257 ms、読み直すと 141 ms)。
    ///
    /// [#2764]: https://github.com/mokume-metal/mokume/issues/2764
    static let seekAhead = 1.0

    /// ``seekAhead`` より近い先へ鍵のコマを跨いで読み直すのは、飛び先の手前の鍵のコマが次のコマより
    /// これ以上先にあるときだけ (秒)。
    ///
    /// 読み直しは開く費用を払う (4K で 13〜17 ms)。すぐ先の鍵のコマのために読み直すと、読み進める
    /// より遅い。全部が鍵のコマの動画 (ProRes など) を 1 コマ飛ばしで流すと、毎フレーム読み直しにも
    /// なる。
    static let restartMargin = 0.2

    /// 読めなくなった後、読み直しを試すまでに先へ進む長さ (秒)。``Movie`` の説明文の「1 秒より先へ
    /// 進むと読み直し」がこれである。
    static let retryDistance = 1.0

    /// 長さ (秒)。
    let duration: Double

    private let asset: AVURLAsset
    private let track: AVAssetTrack
    /// トラックの始まり (アセットの時間軸の上)。
    private let start: CMTime
    /// 鍵のコマの位置。引けない動画では `nil`。
    private let keyFrames: KeyFrameIndex?
    /// 読めないとみなすコマの表示の時刻の範囲。**検査だけが渡す** — 本当に壊した動画は、読めるコマの数が復号の
    /// たびに揺れる。
    private let damage: ClosedRange<Double>?

    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    /// いま映しているコマ。
    private(set) var current: Decoded?
    /// 次のコマ (読み終えているか、読めなければ `nil`)。
    private(set) var upcoming: Decoded?
    /// 次のコマが読めなかったこと。**``current`` は読めているので、この位置へ着くまでは投げない** (#4363)。
    private var unreadable: (time: Double, failure: Failure)?
    /// 最後の ``advance(to:)`` が投げたとき、読めないコマの手前まで ``current`` を進めていたなら、``current`` が
    /// 映る範囲の終わり (秒)。**頼まれた位置のコマではないが、最後に読めたコマなので、呼び出し側が渡す。**
    private(set) var lastReadableEnd: Double?
    /// 最後に続けて読めた 2 コマの間隔 (秒)。まだ 1 コマしか読んでいなければ `nil`。
    private var interval: Double?
    private var serial = 0
    /// 読めなくなったときに頼まれていた位置 (秒)。これより手前を頼まれたら「戻った」として読み直す。
    ///
    /// **``current`` の時刻とは比べない** (#4354)。``current`` は頼まれた位置に居るとは限らない — ``step()``
    /// では先に居て、読み直しに失敗したときは飛ぶ前のコマのまま残る。
    private var failedAt = 0.0
    /// 読めなくなった後、読み直しを試してよい位置 (秒)。
    private var retryAfter = 0.0
    /// 読み直した回数 (作るときに開いた分は数えない)。**検査が読む。**
    private(set) var restarts = 0
    /// 読めなくなって止まっていて、読み直しを試す位置にまだ届いていないか。``MovieReader`` の同名の
    /// 値の説明を見る。
    private(set) var isWaitingToRetry = false

    /// 次のコマの表示の時刻 (秒)。読めないコマなら、その位置。読み終えていれば `nil`。
    var nextTime: Double? { upcoming?.time ?? unreadable?.time }

    /// 開いて、最初のコマと次のコマまで読む。最初のコマが読めなければ投げる。
    ///
    /// - Parameters:
    ///   - asset: 動画。
    ///   - track: 読む映像のトラック。
    ///   - start: トラックの始まり (アセットの時間軸の上)。
    ///   - duration: 長さ (秒)。
    ///   - keyFrames: 鍵のコマの位置。引かないなら `nil` (``seekAhead`` で分ける)。
    ///   - damage: 読めないとみなすコマの表示の時刻の範囲 (検査だけが渡す)。
    init(
        asset: AVURLAsset, track: AVAssetTrack, start: CMTime, duration: Double, keyFrames: KeyFrameIndex?,
        damage: ClosedRange<Double>? = nil
    ) throws(Failure) {
        self.asset = asset
        self.track = track
        self.start = start
        self.duration = duration
        self.keyFrames = keyFrames
        self.damage = damage
        guard let opened = try Self.open(asset: asset, track: track, from: start) else {
            throw Failure(reason: "no frame")
        }
        (reader, output) = opened
        guard let first = try readNext() else { throw Failure(reason: "no frame") }
        show(first)
    }

    /// ``current`` を `position` 秒に映っているコマへ進める。読めなくなった後で、まだ試さなかったなら
    /// `false` を返す (``current`` は動かない)。
    ///
    /// 範囲の外は端のコマになる。読めないコマの位置へ着いたら投げ、最後に読めたコマを持ったまま止まる。
    /// 止まった後は、頼まれた位置が手前へ戻るか ``retryDistance`` より先へ進んだときに読み直す。
    ///
    /// **試さなかったときの ``current`` は渡さない。** 読み進める途中で投げると、``current`` は渡す前の
    /// コマまで進んでいることがある (``lastReadableEnd``。渡すなら、投げたそのときに渡す)。試さない間にそれを
    /// 渡すと、読めていないのに新しいコマが届いて見える。
    @discardableResult
    func advance(to position: Double) throws(Failure) -> Bool {
        let target = position + Playhead.tolerance
        let before = current?.serial
        lastReadableEnd = nil
        do throws(Failure) {
            if reader == nil {
                // 読めなくなった後。手前へ戻るか、十分先へ進むまでは試さない (``isWaitingToRetry`` は
                // 投げたときに立てたまま。ここでは下ろさない)
                if current != nil, target >= failedAt, target < retryAfter { return false }
                try restart(at: position)
            } else if needsRestart(to: target) {
                try restart(at: position)
            }
            while let next = upcoming, next.time <= target { show(next) }
            if let unreadable, unreadable.time <= target {
                if current?.serial != before { lastReadableEnd = unreadable.time }
                throw unreadable.failure
            }
        } catch {
            stop(failedAt: position, retryingAfter: target + Self.retryDistance)
            throw error
        }
        // 投げずにここへ来たのは、読めている (読み直して読めた) とき
        isWaitingToRetry = false
        return true
    }

    /// 次のコマへ 1 枚進める (``upcoming`` を ``current`` に)。読み終えていれば何もしない。
    ///
    /// 次のコマが読めなければ投げ、``advance(to:)`` でそのコマの位置を頼まれたときと同じく止まる。
    /// 先読みの係が、列を 1 枚ずつ埋めるのに使う。
    func step() throws(Failure) {
        if let unreadable {
            stop(
                failedAt: unreadable.time,
                retryingAfter: unreadable.time + Playhead.tolerance + Self.retryDistance)
            throw unreadable.failure
        }
        if let next = upcoming { show(next) }
    }

    /// 読み手と持っているコマを手放す。次の ``advance(to:)`` は、頼まれた位置から読み直す。
    ///
    /// ``close()`` と違い、映していたコマも手放す (4K で 2 枚・約 63 MiB)。実時間の時計で先読みに移った
    /// main の読み手を休ませるのに使う。
    func park() {
        close()
        current = nil
    }

    /// 読むのをやめる。
    func close() {
        reader?.cancelReading()
        reader = nil
        output = nil
        upcoming = nil
        unreadable = nil
        // **読み直しを試してよい位置も戻す** (#3122)。読めなくなって止まっていた動画を外して足し直すと、
        // 戻さない限り「まだ試さない」が続き、読めていないのに ``Movie`` が running と名乗る。
        // 足し直した最初のフレームで読み直し、読めなければ改めて disconnected になる
        failedAt = 0
        retryAfter = 0
        isWaitingToRetry = false
    }

    // MARK: - 読む

    /// 読めなくなったところで止まる。最後に読めたコマは ``current`` に残し、`failed` 秒より手前へ戻るか
    /// `position` 秒より先へ進むまで読み直しを試さない。
    private func stop(failedAt failed: Double, retryingAfter position: Double) {
        reader?.cancelReading()
        reader = nil
        output = nil
        upcoming = nil
        unreadable = nil
        failedAt = failed
        retryAfter = position
        isWaitingToRetry = true
    }

    /// `target` 秒のコマを、読み進めずに読み直して得るか。
    private func needsRestart(to target: Double) -> Bool {
        guard let current else { return true }
        // 後ろへ戻る
        if target < current.time { return true }
        // 終わりまで読み終えていれば、先はどこも終わりのコマなので読み直さない
        guard nextTime != nil else { return false }
        // 遠い先は、間に鍵のコマが無くても読み直すほうが速い。次のコマが読めないときも、読み直しを試す
        if target > current.time + Self.seekAhead { return true }
        guard let upcoming else { return false }
        // 余裕より近い先は、間に鍵のコマがあってもすぐ先なので読み進める (目録を引くまでもない)
        guard target >= upcoming.time + Self.restartMargin else { return false }
        return keyFrames?.answer(after: upcoming.time, upTo: target, margin: Self.restartMargin) == .restart
    }

    /// `position` 秒から読み直す。届いた最初のコマがその位置に映っているコマになる。
    private func restart(at position: Double) throws(Failure) {
        restarts += 1
        reader?.cancelReading()
        reader = nil
        output = nil
        upcoming = nil
        unreadable = nil
        // 終わりちょうどから読むと 1 枚も届かない。終わりのコマを映すため、終わりの 1 µs 手前から読む
        let end = CMTimeAdd(start, CMTime(seconds: duration, preferredTimescale: Self.timescale))
        var from = CMTimeAdd(start, CMTime(seconds: max(0, position), preferredTimescale: Self.timescale))
        if CMTimeCompare(from, end) >= 0 {
            from = CMTimeSubtract(end, CMTime(value: 1, timescale: Self.timescale))
        }
        guard let opened = try Self.open(asset: asset, track: track, from: from) else {
            throw Failure(reason: "the reader could not start")
        }
        (reader, output) = opened
        // 読めなければ、いま映しているコマは残す
        guard let first = try readNext() else { throw Failure(reason: "no frame at \(position) s") }
        // 飛ぶ前のコマとの差を、コマの間隔に数えない
        current = nil
        show(first)
    }

    /// `frame` を ``current`` にして、その次の 1 枚を読んでおく。次が読めなくても `frame` は読めているので、
    /// 投げずに ``unreadable`` に控える。
    private func show(_ frame: Decoded) {
        if let current { interval = frame.time - current.time }
        current = frame
        do {
            upcoming = try readNext()
        } catch {
            upcoming = nil
            unreadable = (timeAfter(frame), error)
        }
    }

    /// `frame` の次のコマの表示の時刻 (秒)。**届いた標本は長さを持たない**ので、トラックの目録から引く。
    /// 目録を引けなければ、それまでのコマの間隔が続くとみなす。それも無ければ `frame` の直後とみなす
    /// (`frame` の時刻を頼まれている間は渡せるように、境目の余裕より先に置く)。
    private func timeAfter(_ frame: Decoded) -> Double {
        keyFrames?.nextTime(after: frame.time) ?? frame.time + (interval ?? 2 * Playhead.tolerance)
    }

    /// 次の 1 枚。読み終えていれば `nil`。
    private func readNext() throws(Failure) -> Decoded? {
        guard let output, let sample = try Self.next(from: output, reader: reader) else { return nil }
        let time = CMTimeSubtract(sample.time, start).seconds
        if let damage, damage.contains(time) { throw Failure(reason: "damaged for a test") }
        serial += 1
        return Decoded(time: time, buffer: sample.buffer, serial: serial)
    }

    /// 位置を表す刻み (1 µs)。
    private static let timescale: CMTimeScale = 1_000_000

    /// `from` から読む読み手を開く。開けなければ `nil`。
    private static func open(
        asset: AVURLAsset, track: AVAssetTrack, from: CMTime
    ) throws(Failure) -> (reader: AVAssetReader, output: AVAssetReaderTrackOutput)? {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw Failure(reason: error.localizedDescription)
        }
        // **画素の形式は 32BGRA を頼む** — YpCbCr から RGB へは AVFoundation に変換させる
        // (``FrameConverter`` は BGRA だけを受ける。カメラと同じ理由)。面 (IOSurface) の裏付きで Metal が
        // 読める形も頼む — 面のまま絵へ渡す道 (``SurfaceRoute``・#2962) が要る
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
        // 書き換えないので写さない
        output.alwaysCopiesSampleData = false
        reader.timeRange = CMTimeRange(start: from, duration: .positiveInfinity)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else {
            throw Failure(reason: reader.error?.localizedDescription ?? "the reader could not start")
        }
        return (reader, output)
    }

    /// 読み手から次の 1 枚 (表示時刻と画素)。読み終えていれば `nil`、読めなくなったら投げる。
    private static func next(
        from output: AVAssetReaderTrackOutput, reader: AVAssetReader?
    ) throws(Failure) -> (time: CMTime, buffer: CVPixelBuffer)? {
        while true {
            guard let sample = output.copyNextSampleBuffer() else {
                if let reader, reader.status == .failed {
                    throw Failure(reason: reader.error?.localizedDescription ?? "the reader failed")
                }
                return nil
            }
            // 画素を持たない標本 (区切りの印など) は飛ばす
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            return (CMSampleBufferGetPresentationTimeStamp(sample), buffer)
        }
    }
}
