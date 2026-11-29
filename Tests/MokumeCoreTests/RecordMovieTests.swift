// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AVFoundation
import Foundation
import Testing
import VideoToolbox

@testable import MokumeCore

/// 決まった時間で回す — 時刻がフレーム番号から決まること。GPU を要さない。
@Suite("決まった時間で回す")
struct FixedTimestepTests {

    @Test("フレーム番号から時刻が一意に決まる")
    func theFrameNumberDecidesTheTime() {
        // 実時間はでたらめに飛ぶ。それでも時刻が動かないことを見る
        var jumps = [0.0, 3.0, 3.001, 90.0, 91.5, 400.0].makeIterator()
        let timing = FrameTiming(clock: .frameIndex(frameRate: 60), now: { jumps.next() ?? 0 })

        var times: [Float] = []
        for _ in 0..<5 {
            timing.advance()
            times.append(timing.time)
        }
        let expected: [Float] = (0..<5).map { Float($0) / 60 }
        #expect(times == expected)
        #expect(timing.deltaTime == Float(1) / 60)
    }

    @Test("実時間の時計を選ぶと、同じ番号でも時刻が変わる")
    func theWallClockMakesTheSameNumberDifferentTimes() {
        var jumps = [0.0, 3.0, 3.001].makeIterator()
        let timing = FrameTiming(clock: .wallClock, now: { jumps.next() ?? 0 })
        timing.advance()
        timing.advance()
        // 同じ 2 枚目でも、フレーム番号から導けば 1/60 秒。実時間なら最初の枚 (3 秒) から
        // 流れたぶん
        #expect(timing.time == Float(0.001))
        #expect(timing.deltaTime == Float(0.001))
    }
}

/// 動きをファイルにする係。**GPU を要さない** — 出口が受け取る絵を直接渡して測る。
@Suite(
    "動きの書き出し",
    .enabled(
        if: MovieFile.isAvailable,
        "この機械には ProRes 4444 の符号化器が無い")
)
struct MovieWriterTests {

    /// 一色で塗った 1 枚。
    private func image(_ level: UInt8, width: Int = 64, height: Int = 48) -> DisplayImage {
        DisplayImage(
            width: width, height: height,
            bytes: [UInt8](repeating: level, count: width * height * 4))
    }

    @Test("落ちたフレームは番号の穴として残り、残った絵の時刻は動かない")
    func aMissingFrameLeavesAHoleRatherThanShiftingTheRest() async throws {
        try await withTemporaryDirectory("mokume-movie-hole") { directory in
            let path = directory.appendingPathComponent("holes.mov").path
            let writer = MovieWriter(path: path, frameRate: 60)
            // 4 枚目と 5 枚目が描けなかったフレーム。出口へは届かない
            for frame in [1, 2, 3, 6, 7] {
                writer.write(
                    image(UInt8(frame * 20)), frame: frame, time: Double(frame - 1) / 60)
            }
            writer.finish()

            #expect(writer.acceptedFrames == 5)
            // 数える機構を持たず、最初と最後の番号の幅から導く
            #expect(writer.droppedFrames == 2)

            let movie = try await decodeMovie(path)
            #expect(movie.times.count == 5)
            // **詰めていない。** 詰めると 4 枚目以降が 2 コマぶん早く映る
            let expected = [0, 1, 2, 5, 6].map { Double($0) / 60 }
            for (got, want) in zip(movie.times, expected) {
                #expect(abs(got - want) < 1e-6)
            }
        }
    }

    /// **届かなくなった後の末尾も、番号の幅に入る** ([#1626])。
    ///
    /// 受け取った最後の番号で幅を閉じると、撮る係が途中で外れた後の末尾は幅の外になり、
    /// 1 枚も落ちていないことになる。止めた側が教えた番号まで幅を伸ばす。
    ///
    /// [#1626]: https://github.com/mokume-metal/mokume/issues/1626
    @Test("止めたところまでを教えると、届かなくなった後の末尾も落ちた数に入る")
    func theTailAfterTheLastFrameCountsAsDropped() async throws {
        try await withTemporaryDirectory("mokume-movie-tail") { directory in
            let path = directory.appendingPathComponent("tail.mov").path
            let writer = MovieWriter(path: path, frameRate: 60)
            // 4 枚目が描けず、7 枚目から先は届かないまま 10 枚目で止めた
            for frame in [1, 2, 3, 5, 6] {
                writer.write(image(UInt8(frame * 20)), frame: frame, time: Double(frame - 1) / 60)
            }
            writer.expectFrames(through: 10)
            writer.finish()

            #expect(writer.acceptedFrames == 5)
            #expect(writer.droppedFrames == 5, "4 枚目の穴と、7…10 枚目の末尾")

            // 受け取った番号より手前を教えられても、幅は縮まない
            let early = MovieWriter(path: directory.appendingPathComponent("early.mov").path, frameRate: 60)
            for frame in 1...3 {
                early.write(image(UInt8(frame * 20)), frame: frame, time: Double(frame - 1) / 60)
            }
            early.expectFrames(through: 2)
            early.finish()
            #expect(early.droppedFrames == 0)
        }
    }

    @Test("長く撮っても、抱える枚数が上限を超えない")
    func theQueueNeverGrowsBeyondTheLimit() async throws {
        try await withTemporaryDirectory("mokume-movie-backpressure") { directory in
            let path = directory.appendingPathComponent("long.mov").path
            let writer = MovieWriter(path: path, frameRate: 60, limit: 2)
            for frame in 1...180 {
                writer.write(
                    image(UInt8(frame % 256), width: 256, height: 192),
                    frame: frame, time: Double(frame - 1) / 60)
                // 頼んだ時点で上限を超えていない = 待たされている
                #expect(writer.outstanding <= writer.limit)
            }
            writer.finish()
            // 上限まで抱えた = 背圧が実際に効いた (効かないなら 180 枚が積まれる)
            #expect(writer.peakOutstanding == writer.limit)
            #expect(writer.acceptedFrames == 180)
        }
    }

    @Test("止めた時点で、ファイルは閉じていて全部入っている")
    func finishReturnsOnlyAfterTheFileIsClosed() async throws {
        try await withTemporaryDirectory("mokume-movie-drain") { directory in
            let path = directory.appendingPathComponent("closed.mov").path
            let writer = MovieWriter(path: path, frameRate: 60)
            for frame in 1...12 {
                writer.write(image(UInt8(frame * 8)), frame: frame, time: Double(frame - 1) / 60)
            }
            writer.finish()

            // **待っていない。** ここで揃っていなければ、止めた直後にプロセスを
            // 終えた人は動画そのものを失う
            let movie = try await decodeMovie(path)
            #expect(movie.frames.count == 12)
        }
    }

    /// **塞がずに見に来る閉じ方も、閉じ終えたと答えた時点で全部入っている** ([#978])。
    ///
    /// 終わりの経路はこの答えを見て AppKit へ「終わってよい」と返す。閉じる前に `true` を
    /// 返せば、返事の直後にプロセスが消えて、再生できないファイルが残る。
    ///
    /// [#978]: https://github.com/mokume-metal/mokume/issues/978
    @Test("塞がずに見に来て閉じ終えたと答えた時点で、ファイルは閉じていて全部入っている")
    func peekingReportsClosedOnlyAfterTheFileIsClosed() async throws {
        try await withTemporaryDirectory("mokume-movie-peek") { directory in
            let path = directory.appendingPathComponent("peeked.mov").path
            let writer = MovieWriter(path: path, frameRate: 60)
            for frame in 1...12 {
                writer.write(image(UInt8(frame * 8)), frame: frame, time: Double(frame - 1) / 60)
            }
            // **符号化を済ませてから閉じ始める。** 見に来る間隔 (2 ms) の間に残りの符号化と
            // 最終化 (手元で最短約 3 ms) が両方済むと、閉じた合図を見ずに答えていても閉じ終えて
            // 見える (実測)。符号化が済んでいれば、最初に見に来た同じ呼び出しの中で閉じる段へ
            // 進むので、合図を見ずに答えれば最終化より前になる
            try await Task.sleep(for: .milliseconds(300))

            // **答えた瞬間に見る。** 読み戻し (`decodeMovie`) は `await` を挟むので、その間に
            // 最終化が追いつき、閉じる前に答えていても揃って見える
            var closedWhenAnswered: Bool?
            try #require(
                pollUntilSettled(within: MovieWriter.closeLimitSeconds + 10) {
                    guard writer.finish(.peek) else { return false }
                    closedWhenAnswered = movieHasClosed(path)
                    return true
                },
                "閉じる期限を過ぎても決着しない")
            #expect(closedWhenAnswered == true, "閉じ終える前に、閉じ終えたと答えた")

            let movie = try await decodeMovie(path)
            #expect(movie.frames.count == 12)
            // 決着した後に呼んでも、もう一度閉じようとしない
            #expect(writer.finish(.peek))
        }
    }

    @Test("作業空間と同じ色を名乗る")
    func theMovieDeclaresTheWorkingColourSpace() async throws {
        try await withTemporaryDirectory("mokume-movie-colour") { directory in
            let path = directory.appendingPathComponent("colour.mov").path
            let writer = MovieWriter(path: path, frameRate: 60)
            writer.write(image(200), frame: 1, time: 0)
            writer.finish()

            let movie = try await decodeMovie(path)
            #expect(movie.colorPrimaries == (AVVideoColorPrimaries_P3_D65 as String))
        }
    }

    /// **転んだ符号化器へ書き足した枚は、符号化器の言った理由で書き損じになる** ([#1299])。
    ///
    /// 転んだ writer は画素の器を手放す (macOS 27 で実測)。`status` を見ずに器を借りに行くと
    /// 「器を借りられない」(`bufferUnavailable`) として決着し、ディスクが埋まった (`Disk Full`)
    /// のような本当の理由が落ちる。差込口を外すときに名乗るのは最後に決着した枚の理由なので、
    /// 落ちた理由はどこにも出ない。
    ///
    /// 決着は隔離の外で走るので、**待つ側が期限を持って**、1 枚ずつ決着を見てから次を書く
    /// (``writeAndSettle(_:_:frame:time:)``)。
    ///
    /// [#1299]: https://github.com/mokume-metal/mokume/issues/1299
    @Test("転んだ符号化器へ書き足した枚は、1 枚ずつ符号化器の理由で書き損じになる")
    func framesWrittenToAFailedEncoderCarryItsReason() async throws {
        try await withTemporaryDirectory("mokume-movie-reason-after-failure") { directory in
            let path = directory.appendingPathComponent("broken.mov").path
            let writer = MovieWriter(path: path, frameRate: 60)
            defer { writer.finish() }

            #expect(try writeAndSettle(writer, image(80), frame: 1, time: 0) == .succeeded)
            #expect(try writeAndSettle(writer, image(120), frame: 2, time: 1.0 / 60) == .succeeded)
            // 時刻が戻るフレーム。この 1 枚は受け付けられ、符号化器は後から転ぶ (実測)。
            // どちらに決着するかは見ない
            _ = try writeAndSettle(writer, image(160), frame: 3, time: -1)

            // **転ぶ前に受け付けられた枚は数えない** — 直後の枚は、符号化器が転ぶ前に受け付け
            // られることがある (実測)。転んだ後に書けたことになる枚は無い。上限が枚数でなく時間
            // である理由は ``writeUntilFailed(_:_:after:reasons:within:)`` にある (#2771)
            let written = try writeUntilFailed(writer, image(200), after: 3, reasons: 3)
            // 1 つで止める。後の「3 枚転ばない」は、ここで抜けた結果の連鎖である
            try #require(
                written.succeededAfterFailure == nil,
                "\(written.succeededAfterFailure ?? 0) 枚目: 転んだ後に書けたことになった")
            try #require(
                written.reasons.count == 3,
                "\(written.elapsedText) 秒書き足し続けても 3 枚転ばない (\(written.lastFrame - 3) 枚書き足し・転んだのは \(written.reasons.count) 枚) — この入り方が効いていない"
            )
            let reasons = written.reasons
            for reason in reasons {
                #expect(reason.contains("writeFailed"), "\(reason)")
                #expect(!reason.contains("bufferUnavailable"), "符号化器の理由を落とした: \(reason)")
            }
        }
    }

    /// **色の細かい絵に一様でない不透明度が重なっても、録りは断られない** ([#1813])。
    ///
    /// 出口が受け取った 1 枚は、動画にもそのまま入る (ADR-0023 決定 2・4)。ところが ProRes 4444 の
    /// 専用回路の符号化器 (M3 Max・macOS 27) は、色が細かく乱れた絵に一様でない alpha が重なると、
    /// 640×360 以上で `Cannot Encode` と断り、**書き手ごと止まって録り全体を失った**。色が一色・
    /// 滑らかな絵は alpha が乱数でも通る。断られるかは絵の中身で決まるので、絵柄ごとに見る。
    ///
    /// **この検査が名乗る範囲は、ここに並べた 4 絵柄 × 3 つの大きさ (奇数の寸法を含む) と、
    /// 下の 3840×2160 である。** 専用回路を使わない指定 (``MovieFile/encoderSpecification()``) は、
    /// 断られる条件を避けるだけで、他の理由で writer が転べば録り全体は今も失われる。絵の中身に
    /// よらない約束としては名乗らない。
    ///
    /// **この検査は、既定の符号化器が専用回路である機械でだけ走る** (``DefaultProResEncoder``・
    /// `.onAHardwareProResMachine`)。専用回路のある 2 台 (M3 Max・Mac mini M4) で、指定なしは
    /// `Cannot Encode` で赤、指定ありは緑と測った。GitHub のホストの VM では、指定の有無によらず
    /// 色の細かい絵が別のエラーで落ちるので飛ばす。この退行を捕まえるのは、専用回路のある機械での
    /// 実行である。機械によらず見られるのは、書き手へ指定を渡したこと
    /// (``theWriterIsHandedTheEncoderSpecification()``) までである。この検査は、色が乱れた絵の色の差を見ない (ProRes 4444 の色は非可逆で、砂嵐は
    /// 大きくずれる)。見るのは、断られないことと、不透明度が入力と一致することである。色は
    /// ``theColourOfAHalfTransparentBlockPictureSurvives(_:)`` が、一様な塊の内側で見る。
    ///
    /// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
    @Test(
        "色の細かい絵に一様でない不透明度が重なっても、録りは断られず、不透明度は入力と一致する",
        .onAHardwareProResMachine,
        arguments: BusyTexture.allCases, BusySize.all)
    func aBusyPictureWithUnevenOpacityIsNotRefused(
        _ texture: BusyTexture, _ size: BusySize
    ) async throws {
        try await withTemporaryDirectory("mokume-movie-busy") { directory in
            let path = directory.appendingPathComponent("busy.mov").path
            let picture = busyPicture(texture, width: size.width, height: size.height)

            // 断られたなら、ここで理由 (`Cannot Encode`) を名乗って止める。読み戻せるファイルは無い
            let failure = writeMovie(Array(repeating: picture, count: 5), to: path)
            try #require(failure == nil, "断られた: \(failure ?? "")")

            // 5 枚とも読み戻せて、どの枚も不透明度が入力と一致する
            let differences = try await decodeAlphaDifferences(
                path, against: Array(repeating: picture, count: 5))
            #expect(differences.count == 5)
            #expect(differences.allSatisfy { $0 == 0 }, "不透明度が入力と食い違う: 差の最大 \(differences)")
        }
    }

    /// **専用回路が断った最大の場所 (3840×2160 の RGBA が乱数) も、断られない** ([#1813])。
    ///
    /// Issue の表で断られていた最大の大きさである。debug では 1 枚 33 MB を回すのが重いので、
    /// 2 枚に絞る。
    ///
    /// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
    @Test("3840×2160 の RGBA が乱数の絵も、断られず、不透明度は入力と一致する", .onAHardwareProResMachine)
    func theLargestRefusedPictureIsNotRefused() async throws {
        try await withTemporaryDirectory("mokume-movie-busy-4k") { directory in
            let path = directory.appendingPathComponent("largest.mov").path
            let picture = busyPicture(.noiseInEveryChannel, width: 3840, height: 2160)

            let failure = writeMovie([picture, picture], to: path)
            try #require(failure == nil, "断られた: \(failure ?? "")")

            let differences = try await decodeAlphaDifferences(path, against: [picture, picture])
            #expect(differences.count == 2)
            #expect(differences.allSatisfy { $0 == 0 }, "不透明度が入力と食い違う: 差の最大 \(differences)")
        }
    }

    /// **1 枚だけ乱れた絵を挟んでも、録り全体が残る** ([#1813])。
    ///
    /// 断られるのはその 1 枚ではなく書き手ごとなので、一色の 6 枚の 3 枚目だけを乱れた絵にした
    /// だけで、残りの 5 枚も入らず、ファイルはトラックを読めなかった (1920×1080)。
    ///
    /// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
    @Test("1 枚だけ乱れた絵を挟んでも、6 枚とも読み戻せる", .onAHardwareProResMachine)
    func oneBusyPictureDoesNotCostTheWholeRecording() async throws {
        try await withTemporaryDirectory("mokume-movie-busy-one") { directory in
            let path = directory.appendingPathComponent("one.mov").path
            // 一色の 6 枚の 3 枚目だけを乱れた絵にする
            let pictures = (1...6).map { frame in
                frame == 3
                    ? busyPicture(.noiseInEveryChannel, width: 1920, height: 1080)
                    : image(UInt8(frame * 30), width: 1920, height: 1080)
            }

            let failure = writeMovie(pictures, to: path)
            try #require(failure == nil, "断られた: \(failure ?? "")")

            let differences = try await decodeAlphaDifferences(path, against: pictures)
            #expect(differences.count == 6)
            #expect(differences.allSatisfy { $0 == 0 }, "不透明度が入力と食い違う: 差の最大 \(differences)")
        }
    }

    /// **専用回路を使わない指定のままでも、同じ入力を 2 回書くと、復号した画素と時刻が全画素で
    /// 一致する** ([#1813]・[ADR-0025] の水準 3)。
    ///
    /// 専用回路を使わない符号化器は、複数のスレッドで画面の帯を並列に符号化する。並べる順や
    /// スレッドの割り当てで結果が変わりうるので、大きさごと・絵柄ごとに 2 回書いて突き合わせる。
    /// 突き合わせるのは復号した BGRA の全バイトで、ファイルのバイトではない (容れ物の時刻の秒が
    /// 違う・[#1628])。
    ///
    /// **測った範囲は、ここに並べた 4 絵柄 × 3 つの大きさである。**
    ///
    /// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
    /// [#1628]: https://github.com/mokume-metal/mokume/issues/1628
    /// [ADR-0025]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0025-determinism-levels.md
    @Test(
        "色の細かい絵に一様でない不透明度が重なった絵も、同じ入力から同じ動きが出る",
        .onAHardwareProResMachine,
        arguments: BusyTexture.allCases, BusySize.all)
    func aBusyPictureWritesTheSameMotionTwice(
        _ texture: BusyTexture, _ size: BusySize
    ) async throws {
        try await withTemporaryDirectory("mokume-movie-busy-twice") { directory in
            let picture = busyPicture(texture, width: size.width, height: size.height)
            var decoded: [(frames: [[UInt8]], times: [Double])] = []
            for name in ["first", "second"] {
                let path = directory.appendingPathComponent("\(name).mov").path
                let failure = writeMovie(Array(repeating: picture, count: 3), to: path)
                try #require(failure == nil, "断られた: \(failure ?? "")")
                let movie = try await decodeSamples(path, copyBytes)
                decoded.append((movie.frames, movie.times))
            }
            let (first, second) = (decoded[0], decoded[1])

            #expect(first.frames.count == 3 && second.frames.count == 3)
            #expect(first.times == second.times, "時刻が食い違う")
            let differing = zip(first.frames, second.frames).filter { !sameBytes($0, $1) }.count
            #expect(differing == 0, "3 枚のうち \(differing) 枚で、復号した画素が食い違う")
        }
    }

    /// **半透明で色の細かい絵の色が、乗算されずに残る** ([#1813])。
    ///
    /// 不透明度だけを見る検査では、straight (乗算前) と乗算済みの違いに気付けない。乗算済みとして
    /// 書かれれば、半透明の画素の色は不透明度のぶんだけ黒へ寄る (255 → 128 など)。絵の上の 4 分の 3 は
    /// 色が乱数で、専用回路の符号化器を断らせる。下の 4 分の 1 は色ごとに違う大きな塊で、不透明度は
    /// どちらも一様でなく変わる (``blockPicture(width:height:)``)。**塊の内側の半透明な画素**の色を、
    /// 入力と突き合わせる。塊の縁は ProRes 4444 の非可逆な符号化でにじむので見ない。許容は既存の
    /// 「書き出した動きが、量子化点を通った絵と一致する」(`theMovieHoldsWhatCameThroughTheQuantisationPoint`)
    /// と同じ最大 2 (測った差は最大 1)。
    ///
    /// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
    @Test("半透明で色の細かい絵の色が、乗算されずに残る", .onAHardwareProResMachine, arguments: BusySize.all)
    func theColourOfAHalfTransparentBlockPictureSurvives(_ size: BusySize) async throws {
        try await withTemporaryDirectory("mokume-movie-busy-colour") { directory in
            let path = directory.appendingPathComponent("colour.mov").path
            let picture = blockPicture(width: size.width, height: size.height)

            let failure = writeMovie(Array(repeating: picture, count: 3), to: path)
            try #require(failure == nil, "断られた: \(failure ?? "")")

            let movie = try await decodeSamples(path) { buffer in
                blockInteriorColourDifference(of: buffer, against: picture)
            }
            #expect(movie.frames.count == 3)
            for (worst, checked) in movie.frames {
                // 何も見ていない検査で緑にならない
                #expect(checked > 1000, "見た画素が少なすぎる: \(checked)")
                #expect(worst <= 2, "半透明の画素の色が入力からずれた: 最大 \(worst)")
            }
        }
    }

    /// **書き手へ、符号化器の指定を渡している** ([#1813])。機械によらず赤になる。
    ///
    /// 専用回路の無い機械 (GitHub のホストの VM) では、指定の有無によらず同じ結果になるので、
    /// 書き上がりからは退行が見えない。出力設定を直接見れば、どの機械でも「指定を外した」ことが
    /// 赤になる。
    /// **見るのは指定の値ではなく、書き手へ渡る指定が ``MovieFile/encoderSpecification()`` と同じ
    /// ことである** — Apple 側が直って指定を空にして戻すとき、この検査は赤にならない。
    ///
    /// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
    @Test("書き手へ渡る出力設定に、符号化器の指定が入っている")
    func theWriterIsHandedTheEncoderSpecification() {
        let settings = MovieFile.outputSettings(width: 64, height: 48, compression: [:])
        let handed = settings[AVVideoEncoderSpecificationKey] as? NSDictionary
        #expect(handed != nil, "出力設定に AVVideoEncoderSpecificationKey が無い")
        #expect(handed == (MovieFile.encoderSpecification() as NSDictionary))
    }

    /// **専用回路のある機械では、書き上がった動画が専用回路の符号化器のものではない** ([#1813])。
    ///
    /// 指定が書き手に渡っても、AVFoundation が守るとは限らない。断られる絵を書かなくても、
    /// 書き上がった動画の形式記述が符号化器の実装を教える (macOS 27.0.1 で確かめた印):
    /// 専用回路のものは `CVFieldCount` を持ち `Vendor` を持たず、専用回路を使わないものは
    /// `Vendor` (`appl`) を持ち `CVFieldCount` を持たない。**未公開の印なので、OS が変わって
    /// 食い違ったら、印のほうを疑って見直す。**
    ///
    /// 専用回路の無い機械では飛ばす (ここが赤になれるのは専用回路のある機械だけ)。専用機の
    /// Mac mini M4 では飛ばずに通った。**Apple 側が直って指定を外して戻すときは、この検査も外す。**
    ///
    /// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
    @Test(
        "専用回路のある機械では、書き上がった動画が専用回路の符号化器のものではない",
        .onAHardwareProResMachine)
    func theMovieIsNotWrittenByTheHardwareEncoder() async throws {
        try await withTemporaryDirectory("mokume-movie-encoder-mark") { directory in
            let path = directory.appendingPathComponent("mark.mov").path
            let failure = writeMovie((1...3).map { image(UInt8($0 * 60)) }, to: path)
            try #require(failure == nil, "断られた: \(failure ?? "")")

            let marks = try await formatExtensions(path)
            #expect(marks["Vendor"] as? String == "appl", "専用回路を使わない符号化器の印 (Vendor) が無い")
            #expect(marks["CVFieldCount"] == nil, "専用回路の符号化器の印 (CVFieldCount) がある")
        }
    }
}

/// 撮り終わりに分かった失敗が、人へ届くか ([#789])。**GPU を要さない。**
///
/// 見ているのは 5 つ — 閉じられなかったことを ``FrameRecorder/endRecord()`` が言う・
/// 転んだ符号化器へ書き足しても抱えものを残さずに返る・書き込み先が読み取り専用でも
/// 黙らない・静止画と動画の**両方**の理由が載る・2 本目の録りが 1 本目のせいで黙らない。
///
/// **どれも撮り終わりでしか見られない。** 動画は閉じた時点で手放すので、そこで
/// 読まなかった書き損じは ``FrameRecorder/receive(_:)`` からも読めない。
///
/// [#789]: https://github.com/mokume-metal/mokume/issues/789
@Suite(
    "撮り終わりの失敗",
    .enabled(
        if: MovieFile.isAvailable,
        "この機械には ProRes 4444 の符号化器が無い")
)
struct RecordingFailureTests {

    /// 一色で塗った 1 枚。
    private func image(_ level: UInt8, width: Int = 64, height: Int = 48) -> DisplayImage {
        DisplayImage(
            width: width, height: height,
            bytes: [UInt8](repeating: level, count: width * height * 4))
    }

    @Test("閉じられなかったことを、endRecord() の後に言う")
    func endRecordSpeaksWhenTheMovieCouldNotBeClosed() async throws {
        try await withTemporaryDirectory("mokume-movie-close-failure") { directory in
            let path = directory.appendingPathComponent("broken.mov").path
            let recorder = FrameRecorder(frameRate: 60)
            recorder.beginRecord(path, at: 1)
            let movie = try #require(recorder.recordingMovie)

            movie.write(image(80), frame: 1, time: 0)
            movie.write(image(120), frame: 2, time: 1.0 / 60)
            // **時刻が戻るフレーム。** 符号化器はこれを受けた時点で失敗状態に入り、
            // 閉じるところまで立ち直らない (手元で実測)。読み取り専用の書き込み先は
            // ここでは効かない — 開いた後の fd への書き込みは権限に縛られないので、
            // 閉じるほうは成功してしまう
            movie.write(image(160), frame: 3, time: -1)

            recorder.endRecord()

            // 動画はもう手放されているので、ここで言わなければ誰も読まない
            let said = try #require(
                recorder.warnings.message(for: .movieFailure),
                "閉じられなかったことが誰にも読まれていない")
            #expect(said.contains(path))
            #expect(said.contains("Could not close"))
        }
    }

    /// **転んだ符号化器へ書き足しても、待ちが固まらない** ([#1299])。
    ///
    /// 起票時の見立ては「転んだ writer の用意が戻らず、書き足した 1 枚が永久に待つ」だった。
    /// macOS 27 では用意が戻るので、`status` を見ない姿でもこの検査は緑になる — 見張って
    /// いるのは、用意のフラグがどう振る舞っても `endRecord()` が抱えものを残さずに返ることで
    /// ある。固まる姿では、転んだ後に書き足した 1 枚が決着しない (決着を見る枚なら 10 秒で、
    /// 見ない最後の 1 枚なら `endRecord()` が閉じる側の期限まで待ち切って、赤になる)。
    ///
    /// [#1299]: https://github.com/mokume-metal/mokume/issues/1299
    @Test("転んだ符号化器へ書き足しても、endRecord() が抱えものを残さずに返る")
    func endRecordLeavesNothingBehindAfterWritingToAFailedEncoder() async throws {
        try await withTemporaryDirectory("mokume-movie-write-after-failure") { directory in
            let path = directory.appendingPathComponent("broken.mov").path
            let recorder = FrameRecorder(frameRate: 60)
            recorder.beginRecord(path, at: 1)
            let movie = try #require(recorder.recordingMovie)

            // 時刻が戻るフレームで転ばせる (上の検査と同じ入り方)
            _ = try writeAndSettle(movie, image(80), frame: 1, time: 0)
            _ = try writeAndSettle(movie, image(120), frame: 2, time: 1.0 / 60)
            _ = try writeAndSettle(movie, image(160), frame: 3, time: -1)
            // **転んだと分かってから書き足す。** 理由は ``writeUntilFailed(_:_:after:reasons:within:)``
            let written = try writeUntilFailed(movie, image(200), after: 3, reasons: 1)
            try #require(
                written.reasons.count == 1,
                "\(written.elapsedText) 秒書き足し続けても符号化器が転ばない (\(written.lastFrame - 3) 枚) — この入り方が効いていない"
            )
            var frame = written.lastFrame

            // 転んだ符号化器へもう 1 枚。**この決着は待たない** — 待つのは endRecord() の期限である
            frame += 1
            movie.write(image(220), frame: frame, time: Double(frame - 1) / 60)
            recorder.endRecord()

            #expect(movie.outstanding == 0, "書き足した 1 枚が決着しないまま、待つのを諦めた")
            let said = try #require(
                recorder.warnings.message(for: .movieFailure),
                "転んだことが誰にも読まれていない")
            #expect(said.contains(path))
        }
    }

    @Test("書き込み先が読み取り専用でも、endRecord() は黙らない")
    func endRecordSpeaksWhenTheDestinationIsReadOnly() async throws {
        try await withTemporaryDirectory("mokume-movie-readonly") { directory in
            let locked = directory.appendingPathComponent("locked")
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o500], ofItemAtPath: locked.path)
            // **戻してから抜ける。** 読み取り専用のまま残すと、この検査の後片付けも
            // 同じ場所を使う後続の検査も転ぶ
            defer {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o755], ofItemAtPath: locked.path)
            }

            let path = locked.appendingPathComponent("still.mov").path
            let recorder = FrameRecorder(frameRate: 60)
            recorder.beginRecord(path, at: 1)
            try #require(recorder.recordingMovie).write(image(120), frame: 1, time: 0)

            recorder.endRecord()

            let said = try #require(
                recorder.warnings.message(for: .movieFailure),
                "書き込み先が開けなかったことが誰にも読まれていない")
            #expect(said.contains(path))
        }
    }

    @Test("静止画と動画が同じフレームで転んだら、理由は両方載る")
    func bothReasonsSurviveTheSameFrame() async throws {
        try await withTemporaryDirectory("mokume-both-failures") { directory in
            // 書き先の親をファイルにしておく。ディレクトリを作ることも書くこともできない
            let blocker = directory.appendingPathComponent("blocker")
            try Data("not a directory".utf8).write(to: blocker)

            let recorder = FrameRecorder(frameRate: 60)
            // **撮り始めてから転ばせる。** 暇なうちに決着した知らせは、頼まれ始めた時点で
            // 仕切り直しとして捨てられる (#1272)
            recorder.beginRecord(blocker.appendingPathComponent("motion.mov").path, at: 1)
            let movie = try #require(recorder.recordingMovie)
            recorder.writer.write(
                image(10, width: 8, height: 8),
                to: blocker.appendingPathComponent("still.png").path)
            recorder.writer.drain()
            // **背圧を使って待つ。** 抱える枚数の上限を超えて頼めば、頼んだ側は空くまで
            // 返らない = 少なくとも 2 枚は符号化の側を通っていて、書き損じは置かれている
            for frame in 1...(movie.limit + 2) {
                movie.write(image(20), frame: frame, time: Double(frame - 1) / 60)
            }

            // **`??` で繋ぐと、ここで動画の理由が落ちる。** 左が非 nil なら右を評価しない
            recorder.absorbOutcomes()
            let both = try #require(recorder.failure)
            #expect(both.contains("still.png"))
            #expect(both.contains("motion.mov"), "動画の書き損じが落ちている")

            // どちらの口にも新しい知らせが無いフレーム。片方の「まだ決着していない」で
            // 理由を消すと、数えがそこで 0 に戻る (#1272)。`recorder.writer` へ直に書いた
            // 静止画は連番の器 (流れ) へ決着するので保たれる
            recorder.absorbOutcomes()
            let stillBoth = try #require(recorder.failure, "知らせが無いだけで直ったことになっている")
            #expect(stillBoth.contains("still.png"))
            #expect(stillBoth.contains("motion.mov"))

            recorder.close()
        }
    }

    /// **撮る係が録りの途中で外れても、入らなかった末尾を名乗る** ([#1626])。
    ///
    /// 続けて転んだ撮る係は差込口から外れ (ADR-0024 決定 7)、以後の絵は届かない。止める側が
    /// 録りの幅を教えないと、落ちた数は受け取った最後の番号で閉じ、末尾の欠けを名乗らない。
    /// 止め方は 2 つ — `endRecord()` (頼まれたフレームの手前まで) と、終わりの経路の `close`
    /// (最後に描いたフレームまで) — で、どちらも同じ 1 本 (``FrameRecorder/finishMovie(_:through:)``)
    /// を通る。
    ///
    /// [#1626]: https://github.com/mokume-metal/mokume/issues/1626
    @Test("撮る係が途中で外れても、入らなかった末尾を名乗る", arguments: ["endRecord", "close"])
    func theTailAfterDetachingIsSpoken(_ how: String) async throws {
        try await withTemporaryDirectory("mokume-movie-detached-tail") { directory in
            let path = directory.appendingPathComponent("cut.mov").path
            let recorder = FrameRecorder(frameRate: 60)
            recorder.beginRecord(path, at: 1)
            let movie = try #require(recorder.recordingMovie)
            // 3 枚目までを受け取った後に外れ、4 枚目から先は届かない
            for frame in 1...3 {
                movie.write(image(UInt8(frame * 40)), frame: frame, time: Double(frame - 1) / 60)
            }

            // どちらも 10 枚目までが録りの幅 (10 枚目まで描き終えたところで止めた・閉じた)
            switch how {
            case "endRecord": recorder.endRecord(through: 10)
            default: recorder.close(.block, through: 10)
            }

            let said = try #require(
                recorder.warnings.message(for: .droppedFrames), "外れた後の末尾の欠けを名乗っていない")
            #expect(said.contains("wrote 3 frames. 7 did not reach it"), "\(said)")
        }
    }

    /// **動画の書き損じも、並びへ戻るときに持ち越さない** ([#1626] の反証 7)。動画の書き損じで
    /// 外された後に `save()` で戻ると、保っていた書き損じが新しい健康状態で 1 回ぶん数えられた。
    /// 捨てる前に名乗り、書き出しの穴としては残す。
    ///
    /// [#1626]: https://github.com/mokume-metal/mokume/issues/1626
    @Test("並びへ戻るとき、動画の書き損じも持ち越さない")
    func rejoiningDropsTheMovieFailureToo() async throws {
        try await withTemporaryDirectory("mokume-movie-rejoin") { directory in
            // 書き先の親をファイルにしておく。動画を開けない
            let blocker = directory.appendingPathComponent("blocker")
            try Data("not a directory".utf8).write(to: blocker)
            let recorder = FrameRecorder(frameRate: 60)
            recorder.beginRecord(blocker.appendingPathComponent("motion.mov").path, at: 1)
            let movie = try #require(recorder.recordingMovie)
            movie.write(image(80), frame: 1, time: 0)
            try #require(
                pollUntilSettled(within: 10) {
                    recorder.absorbOutcomes()
                    return recorder.failure != nil
                },
                "動画の書き損じが 10 秒待っても決着しない")
            // 外れている間にもう 1 枚転ぶ (口に残る)
            movie.write(image(90), frame: 2, time: 1.0 / 60)
            _ = movie.outstanding

            recorder.save(directory.appendingPathComponent("still.png").path, at: 3)
            recorder.startAfresh()
            #expect(recorder.failure == nil, "動画の書き損じを持ち越している")
            #expect(recorder.hasFailedToWrite)
            recorder.close()
        }
    }

    @Test("2 本目の録りが転んでも、1 本目で言ったからと黙らない")
    func aSecondRecordingIsNotSilencedByTheFirst() async throws {
        try await withTemporaryDirectory("mokume-second-recording") { directory in
            // 書き先の親をファイルにしておく。どちらの録りも開けない
            let blocker = directory.appendingPathComponent("blocker")
            try Data("not a directory".utf8).write(to: blocker)

            let recorder = FrameRecorder(frameRate: 60)
            for name in ["first.mov", "second.mov"] {
                recorder.beginRecord(blocker.appendingPathComponent(name).path, at: 1)
                try #require(recorder.recordingMovie).write(image(60), frame: 1, time: 0)
                recorder.endRecord()

                // 控えを録りごとに戻さないと、2 周目はここで 1 本目の名前を返す
                let said = try #require(recorder.warnings.message(for: .movieFailure))
                #expect(said.contains(name))
            }
        }
    }
}

/// スケッチから動きをファイルにする経路。GPU を要する。
@Suite(
    "動きをファイルにする",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする"),
    .enabled(
        if: MovieFile.isAvailable,
        "この機械には ProRes 4444 の符号化器が無い")
)
struct RecordMovieTests {

    final class MovingSketch: Sketch {
        nonisolated(unsafe) static var body: (MovingSketch) -> Void = { _ in }

        static var settings: SketchSettings { SketchSettings(width: 64, height: 48, frameRate: 60) }
        func draw() { Self.body(self) }
    }

    private func makeRuntime(
        _ body: @escaping (MovingSketch) -> Void
    ) throws -> SketchRuntime {
        MovingSketch.body = body
        // **名乗りの実時間の時計は止める** (#3120)。閉じるのを最大 40 秒待つ検査は、公開の初期化子で組むと
        // 実時間が猶予 (30 秒) を越えて名乗りうる。名乗るとプロセス全体の状態が変わり、同じプロセスの
        // ウィンドウの検査の run loop を止める
        return try SketchRuntime(
            sketch: MovingSketch(), gpu: try RenderDevice(), clock: nil,
            now: { CACurrentMediaTime() }, presenceClock: { 0 })
    }

    /// 動きのあるスケッチを 1 本撮って、量子化点の絵も一緒に持ち帰る。
    ///
    /// **止めたフレームは入らない。** `endRecord()` を呼ぶ時点でそのフレームはまだ
    /// 描き終えておらず、出口へは渡らないためである (連番と同じ)。
    private func record(to path: String, frames: Int) throws -> [DisplayImage] {
        let runtime = try makeRuntime { sketch in
            sketch.background(.display(red: 0.06, green: 0.06, blue: 0.09))
            sketch.noStroke()
            sketch.fill(.display(red: 1, green: 0.45, blue: 0.15))
            sketch.circle(Float(sketch.frameCount) * 4, 24, 20)
            if sketch.frameCount == 1 { sketch.beginRecord(path) }
            if sketch.frameCount == frames + 1 { sketch.endRecord() }
        }
        var fromTheRoad: [DisplayImage] = []
        for _ in 0..<frames {
            try runtime.advance()
            // **配るのを持ち越した前のフレームの置き場へは組まない** (#2743)。置き場を選ばずに組むと、
            // 撮っている動画へ前のフレームとして渡る絵が、いまの絵に書き換わる
            fromTheRoad.append(try runtime.encodePictureForReading().read())
        }
        try runtime.advance()
        runtime.closePlugins()
        return fromTheRoad
    }

    /// **撮っている最中に終わっても、最後の 1 枚まで入る** ([#978])。
    ///
    /// 終わりの経路は `endRecord()` を通らず、差込口を閉じながら塞がずに見に来る。控えの
    /// 1 枚 (#927) を配る前に撮る係を閉じたり、閉じ終える前に手放したりすると、枚数が
    /// 欠けるかファイルが開けなくなる。
    ///
    /// [#978]: https://github.com/mokume-metal/mokume/issues/978
    @Test("撮っている最中に塞がずに閉じても、最後の 1 枚まで入っている")
    func closingWithoutBlockingKeepsEveryFrame() async throws {
        try await withTemporaryDirectory("mokume-movie-quit") { directory in
            let path = directory.appendingPathComponent("quit.mov").path
            let runtime = try makeRuntime { sketch in
                sketch.background(.display(red: 0.06, green: 0.06, blue: 0.09))
                sketch.circle(Float(sketch.frameCount) * 4, 24, 20)
                if sketch.frameCount == 1 { sketch.beginRecord(path) }
            }
            for _ in 0..<10 { try runtime.advance() }

            try #require(
                pollUntilSettled(within: MovieWriter.closeLimitSeconds + 10) {
                    runtime.closePlugins(.peek)
                },
                "閉じる期限を過ぎても決着しない")

            // 撮り始めたフレームから 10 枚目まで。10 枚目は閉じるときに配られる (#927)
            let movie = try await decodeMovie(path)
            #expect(movie.frames.count == 10)
        }
    }

    /// **閉じ終えるのを待っている間は、フレームを進めない** ([#978])。
    ///
    /// 待ちは塞がずに見に来る形なので、その間も駆動源は `advance()` を呼んでくる。進めると
    /// `draw()` が新しい録りを始め、それは誰にも閉じられないまま終わる。
    ///
    /// **最初に見に来た時点で「まだ」になることに寄りかかっている。** 見に来るのは
    /// `continuation.finish()` と同じ呼び出しの中で、その間は数 µs しかない。対して閉じた
    /// 合図までは、配ったばかりの 1 枚の符号化に加えて最終化が要る — 符号化を済ませた
    /// 64x48 の動画でも最終化だけで最短約 3 ms かかり、この検査の経路では閉じ終えるまで
    /// 0.13 秒前後だった (手元でそれぞれ 5 回)。
    ///
    /// [#978]: https://github.com/mokume-metal/mokume/issues/978
    @Test("閉じ終えるのを待っている間は、advance() してもスケッチが描かれない")
    func framesDoNotAdvanceWhileClosing() async throws {
        try await withTemporaryDirectory("mokume-movie-quit-frozen") { directory in
            let path = directory.appendingPathComponent("frozen.mov").path
            var draws = 0
            let runtime = try makeRuntime { sketch in
                draws += 1
                sketch.background(.display(red: 0.06, green: 0.06, blue: 0.09))
                if sketch.frameCount == 1 { sketch.beginRecord(path) }
            }
            for _ in 0..<3 { try runtime.advance() }

            try #require(!runtime.closePlugins(.peek), "最初に見に来た時点で閉じ終えていた")
            let drawsBeforeWaiting = draws
            try runtime.advance()
            #expect(draws == drawsBeforeWaiting, "閉じ終えるのを待っている間にスケッチが描かれた")

            try #require(
                pollUntilSettled(within: MovieWriter.closeLimitSeconds + 10) {
                    runtime.closePlugins(.peek)
                },
                "閉じる期限を過ぎても決着しない")
            // 閉じ終えたら、また進む
            try runtime.advance()
            #expect(draws == drawsBeforeWaiting + 1)
        }
    }

    /// **録りの最中に `save()` が 1 度転んでも、動画は 1 枚も欠けない** ([#1626])。
    ///
    /// 撮る係は静止画と動画を 1 つの差込口に束ねている。静止画の書き損じは次に静止画が
    /// 書けるまで保たれていた (#1272) ので、動画だけを撮っている間は 1 度の書き損じが以後の
    /// フレームすべてで数えられ、3 フレームで撮る係ごと外れて、動画がそこで途切れた
    /// (直す前は 40 枚中 13 枚)。**1 度きりの書き損じは、その 1 枚の失敗として名乗って
    /// 終わる** — 閉じた後にも「書き損じた」ことは残る (`mokume render` の終了コード・#1282)。
    ///
    /// [#1626]: https://github.com/mokume-metal/mokume/issues/1626
    @Test("録りの最中に save() が 1 度転んでも、動画は欠けず、転んだことは閉じた後に残る")
    func aSingleFailedSaveDoesNotCutTheMovie() async throws {
        try await withTemporaryDirectory("mokume-movie-save-failure") { directory in
            // 書き先の親をファイルにしておく。ディレクトリを作ることも書くこともできない
            let blocker = directory.appendingPathComponent("blocker")
            try Data("not a directory".utf8).write(to: blocker)
            let still = blocker.appendingPathComponent("still.png").path
            let path = directory.appendingPathComponent("motion.mov").path
            let runtime = try makeRuntime { sketch in
                sketch.background(.display(red: 0.06, green: 0.06, blue: 0.09))
                sketch.circle(Float(sketch.frameCount % 16) * 4, 24, 20)
                if sketch.frameCount == 3 { sketch.beginRecord(path) }
                if sketch.frameCount == 10 { sketch.save(still) }
                if sketch.frameCount == 43 { sketch.endRecord() }
            }
            for _ in 1...45 { try runtime.advance() }
            runtime.closePlugins()

            let movie = try await decodeMovie(path)
            #expect(movie.frames.count == 40, "3…42 枚目の 40 枚のはず")
            #expect(runtime.recordingFailed, "1 度書き損じたことが、閉じた後に残っていない")
        }
    }

    @Test("同じ入力から 2 回書き出した動きが一致する")
    func theSameInputWritesTheSameMotionTwice() async throws {
        try await withTemporaryDirectory("mokume-movie-twice") { directory in
            let first = directory.appendingPathComponent("first.mov").path
            let second = directory.appendingPathComponent("second.mov").path
            _ = try record(to: first, frames: 10)
            _ = try record(to: second, frames: 10)

            let a = try await decodeMovie(first)
            let b = try await decodeMovie(second)
            #expect(a.frames.count == 10)
            #expect(a.frames == b.frames)
            #expect(a.times == b.times)
        }
    }

    @Test("書き出した動きが、出力段の量子化点を通った絵と一致する")
    func theMovieHoldsWhatCameThroughTheQuantisationPoint() async throws {
        try await withTemporaryDirectory("mokume-movie-matches") { directory in
            let path = directory.appendingPathComponent("motion.mov").path
            let fromTheRoad = try record(to: path, frames: 6)

            let movie = try await decodeMovie(path)
            #expect(movie.frames.count == fromTheRoad.count)
            // 符号化は可逆ではないので、差が残るなら**測って名乗る** (ADR-0025 決定 3)。
            // 縁がくっきりしていた頃は最大 1 階調だった。基本図形の縁が滑らかになって
            // (#752) 中間の値を持つ画素が並ぶようになり、ProRes 4444 の差は最大 2 階調 (実測)
            var worst = 0
            for (written, expected) in zip(movie.frames, fromTheRoad) {
                #expect(written.width == expected.width)
                #expect(written.height == expected.height)
                for index in written.bytes.indices {
                    worst = max(worst, abs(Int(written.bytes[index]) - Int(expected.bytes[index])))
                }
            }
            #expect(worst <= 2)
        }
    }

    @Test(
        "透けたところは、動きにも透けたまま残る",
        .enabled(
            if: MovieFile.keepsStraightAlpha,
            "この機械の符号化器は乗算前のアルファを受けない"))
    func transparencySurvivesTheTripToTheMovie() async throws {
        try await withTemporaryDirectory("mokume-movie-alpha") { directory in
            let path = directory.appendingPathComponent("clear.mov").path
            let runtime = try makeRuntime { sketch in
                sketch.background(.transparent)
                sketch.noStroke()
                // **半分だけ透ける白。** 乗算して渡していないことは、透明な下地では
                // 見えない (どちらでも 0 になる) ので、半透明の色で見る
                sketch.fill(.display(red: 1, green: 1, blue: 1, alpha: 0.5))
                sketch.circle(32, 24, 24)
                if sketch.frameCount == 1 { sketch.beginRecord(path) }
                if sketch.frameCount == 5 { sketch.endRecord() }
            }
            for _ in 0..<5 { try runtime.advance() }
            runtime.closePlugins()

            let movie = try await decodeMovie(path)
            let frame = try #require(movie.frames.first)
            let expected = try runtime.target.encodeToImage().read()
            #expect(frame[0, 0].alpha == 0)
            #expect(frame[63, 47].alpha == 0)
            // 半透明のまま残る。**乗算して渡していれば色が黒へ寄る** (255 → 128)
            let middle = frame[32, 24]
            #expect(middle.alpha == expected[32, 24].alpha)
            #expect(abs(Int(middle.red) - Int(expected[32, 24].red)) <= 1)
            #expect(middle.red >= 250)
        }
    }

    @Test("動画でも連番でもない名前は撮り始めない")
    func aNameThatIsNeitherMovieNorSequenceNeverStarts() async throws {
        try await withTemporaryDirectory("mokume-movie-refused") { directory in
            let path = directory.appendingPathComponent("motion.mp4").path
            let runtime = try makeRuntime { sketch in
                sketch.background(.display(red: 0, green: 0, blue: 0))
                if sketch.frameCount == 1 { sketch.beginRecord(path) }
            }
            for _ in 0..<4 { try runtime.advance() }
            runtime.closePlugins()

            #expect(!FileManager.default.fileExists(atPath: path))
            // 撮っていないので、絵を取り出す道も 1 回も通らない (ADR-0023 決定 5)
            #expect(runtime.target.encodePassCount == 0)
        }
    }
}

// MARK: - 共通の道具

/// 色の細かい絵に一様でない不透明度が重なる絵柄 ([#1813])。**専用回路の符号化器が断った 4 つ**で、
/// 断られるかは絵の中身で決まる (色が一色・滑らかな絵は、alpha が乱数でも通る)。
///
/// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
nonisolated enum BusyTexture: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// RGBA の 4 チャンネルとも一様乱数。
    case noiseInEveryChannel = "RGBA の 4 チャンネルとも一様乱数"
    /// RGB は一様乱数で、alpha は `x + y`。
    case noiseColourSlopingAlpha = "RGB は乱数・alpha は x + y"
    /// RGB は一様乱数で、alpha は 254 と 255 の市松。
    case noiseColourCheckerAlpha = "RGB は乱数・alpha は 254 と 255 の市松"
    /// `(x*3) ^ (y*7) + c*50` (alpha も同じ式)。
    case xorPattern = "(x*3) ^ (y*7) + c*50"

    var testDescription: String { rawValue }
}

/// 専用回路の符号化器が断った大きさのうち、いちばん小さい 640×360 と、よく使う 1920×1080。
/// それに奇数の寸法 (641×361) を 1 つ足してある。
nonisolated struct BusySize: Sendable, CustomTestStringConvertible {
    let width: Int
    let height: Int

    var testDescription: String { "\(width)×\(height)" }

    static let all = [
        BusySize(width: 640, height: 360), BusySize(width: 641, height: 361),
        BusySize(width: 1920, height: 1080),
    ]
}

/// この機械の既定の ProRes 4444 の符号化器が、専用回路のものか ([#1813])。**指定を渡さずに聞く。**
///
/// 断られていた絵を書く検査は、この機械でだけ走らせる (`.onAHardwareProResMachine`)。専用回路の
/// ある 2 台 (M3 Max・Mac mini M4) では、指定なしが `Cannot Encode`・指定ありが緑と測った。
/// GitHub のホストの VM (`macos-26-arm64`) では、指定の有無によらず色の細かい絵が
/// `NSOSStatusErrorDomain -17913` で落ちる (run ごとに落ちるセルが違う・#1919 の実測) ので、
/// 指定が効いたかを見られない。
///
/// **仮想化された機械は、問い合わせが専用回路の名前を返しても専用回路として数えない。** 上の実測の
/// VM がどちらを返すかは見ていないので、仮想化されているかも併せて見て、どちらでも飛ばす。
///
/// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
nonisolated enum DefaultProResEncoder {
    static var isHardware: Bool { namesHardware && !isVirtualMachine }

    /// 指定なしで問い合わせた符号化器の名前が、専用回路のものか。
    private static var namesHardware: Bool {
        var encoder: CFString?
        var properties: CFDictionary?
        let status = VTCopySupportedPropertyDictionaryForEncoder(
            width: 640, height: 360, codecType: kCMVideoCodecType_AppleProRes4444,
            encoderSpecification: nil, encoderIDOut: &encoder, supportedPropertiesOut: &properties)
        return status == noErr && (encoder as String?)?.contains("hw") == true
    }

    /// 仮想化された機械か (`kern.hv_vmm_present`)。読めなければ仮想化されていないとして扱う。
    private static var isVirtualMachine: Bool {
        var present: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present != 0
    }
}

extension Trait where Self == ConditionTrait {
    /// 断られていた絵を書く検査を、既定の符号化器が専用回路である機械でだけ走らせる。
    /// **これを付ける条件は 1 つにしてある** — 付け忘れた検査が、ホストの VM で赤になる。
    nonisolated static var onAHardwareProResMachine: Self {
        .enabled(
            if: DefaultProResEncoder.isHardware,
            """
            既定の ProRes 4444 の符号化器が専用回路ではない (仮想化された機械を含む)。\
            GitHub のホストの VM では、指定の有無によらず色の細かい絵が -17913 で落ちる (#1919 の実測)
            """)
    }
}

/// 固定の種から決まる、`BusyTexture` の絵。**落ちたときに同じ絵で調べ直せる。**
private func busyPicture(_ texture: BusyTexture, width: Int, height: Int) -> DisplayImage {
    let count = width * height * 4
    let bytes = [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
        for y in 0..<height {
            for x in 0..<width {
                let pixel = y * width + x
                let random = scramble(UInt64(pixel) &+ 1813)
                let at = pixel * 4
                for channel in 0..<4 {
                    let noise = UInt8(truncatingIfNeeded: random >> UInt64(channel * 8))
                    let value: UInt8
                    switch texture {
                    case .noiseInEveryChannel:
                        value = noise
                    case .noiseColourSlopingAlpha:
                        value = channel == 3 ? UInt8(truncatingIfNeeded: x + y) : noise
                    case .noiseColourCheckerAlpha:
                        value = channel == 3 ? ((x + y) % 2 == 0 ? 254 : 255) : noise
                    case .xorPattern:
                        value = UInt8(truncatingIfNeeded: ((x * 3) ^ (y * 7)) + channel * 50)
                    }
                    buffer[at + channel] = value
                }
            }
        }
        filled = count
    }
    return DisplayImage(width: width, height: height, bytes: bytes)
}

/// 64 ビットの値を散らす (SplitMix64 の仕上げ)。画素の番号から、決まった乱数を引く。
private func scramble(_ value: UInt64) -> UInt64 {
    var z = value &+ 0x9E37_79B9_7F4A_7C15
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
}

/// 上の 4 分の 3 は RGB が乱数、下の 4 分の 1 は色ごとに違う 32 画素四方の塊で、どちらも不透明度は `x + y` で
/// 一様でなく変わる絵 ([#1813])。色は固定の種から決まる乱数である。
///
/// **上の 4 分の 3 が、専用回路の符号化器を断らせる** (色が細かく乱れて、不透明度が一様でない)。
/// **下の 4 分の 1 が、色を突き合わせる場所である** — 乱数の色は非可逆な符号化で大きくずれるが、
/// 一様な塊の内側は入力に近いまま残る。両者は符号化の単位 (画面の帯) を分けて置く: 境目を 32 の
/// 倍数の行にしてあり、上の乱れが下の量子化を荒らさない。
///
/// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
private func blockPicture(width: Int, height: Int) -> DisplayImage {
    let count = width * height * 4
    let noisyRows = noisyRowCount(height: height)
    let bytes = [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
        for y in 0..<height {
            for x in 0..<width {
                let random =
                    y < noisyRows
                    ? scramble(UInt64(y * width + x) &+ 1813)
                    : scramble(UInt64((y / blockSide) * 4096 + x / blockSide) &+ 1813)
                let at = (y * width + x) * 4
                buffer[at] = UInt8(truncatingIfNeeded: random)
                buffer[at + 1] = UInt8(truncatingIfNeeded: random >> 8)
                buffer[at + 2] = UInt8(truncatingIfNeeded: random >> 16)
                buffer[at + 3] = UInt8(truncatingIfNeeded: x + y)
            }
        }
        filled = count
    }
    return DisplayImage(width: width, height: height, bytes: bytes)
}

/// ``blockPicture(width:height:)`` の塊の一辺。
private let blockSide = 32

/// ``blockPicture(width:height:)`` の上の 4 分の 3 の行数。塊の一辺の倍数に切り下げる。
private func noisyRowCount(height: Int) -> Int { height * 3 / 4 / blockSide * blockSide }

/// 読み戻した 1 枚 (BGRA) の、**下の 4 分の 1 の塊の内側で半透明な画素**の色と、渡した絵 (RGBA) の色の差の
/// 最大と、見た画素の数。内側は塊の中央の半分、半透明は不透明度が 32…224 のところである。
private func blockInteriorColourDifference(
    of buffer: CVPixelBuffer, against image: DisplayImage
) -> (worst: Int, checked: Int) {
    guard CVPixelBufferGetWidth(buffer) == image.width, CVPixelBufferGetHeight(buffer) == image.height
    else { return (Int.max, 0) }
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self)
    else { return (Int.max, 0) }
    let middle = blockSide / 4..<blockSide * 3 / 4
    var worst = 0
    var checked = 0
    image.bytes.withUnsafeBufferPointer { expected in
        for y in noisyRowCount(height: image.height)..<image.height where middle.contains(y % blockSide) {
            for x in 0..<image.width where middle.contains(x % blockSide) {
                let given = (y * image.width + x) * 4
                guard (32...224).contains(Int(expected[given + 3])) else { continue }
                let written = y * stride + x * 4
                checked += 1
                worst = max(
                    worst,
                    abs(Int(base[written + 2]) - Int(expected[given])),
                    abs(Int(base[written + 1]) - Int(expected[given + 1])),
                    abs(Int(base[written]) - Int(expected[given + 2])))
            }
        }
    }
    return (worst, checked)
}

/// 絵を順に書いて閉じ、書き損じの理由 (無ければ `nil`) を返す。**閉じてから取り出す**ので、
/// 閉じる段で断られた理由も拾う。
private func writeMovie(_ pictures: [DisplayImage], to path: String, frameRate: Int = 30) -> String? {
    let writer = MovieWriter(path: path, frameRate: frameRate)
    for (index, picture) in pictures.enumerated() {
        writer.write(picture, frame: index + 1, time: Double(index) / Double(frameRate))
    }
    writer.finish()
    return writer.takeFailure()
}

/// 読み戻した 1 枚 (BGRA) を、行の詰め物を落として、そのままのバイトで取り出す。
private func copyBytes(_ buffer: CVPixelBuffer) -> [UInt8] {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBufferPointer { destination in
        for y in 0..<height {
            memcpy(destination.baseAddress! + y * width * 4, base + y * stride, width * 4)
        }
    }
    return bytes
}

/// 2 つのバイト列が全バイトで一致するか。**配列どうしの `==` を debug で回さない。**
private func sameBytes(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    guard !a.isEmpty else { return true }
    return a.withUnsafeBytes { left in
        b.withUnsafeBytes { right in memcmp(left.baseAddress!, right.baseAddress!, a.count) == 0 }
    }
}

/// 動画の映像トラックの形式記述に付いた拡張。符号化器の実装によって付くものが違う。
private func formatExtensions(_ path: String) async throws -> [String: Any] {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let track = try #require(tracks.first)
    let descriptions = try await track.load(.formatDescriptions)
    let description = try #require(descriptions.first)
    return CMFormatDescriptionGetExtensions(description) as? [String: Any] ?? [:]
}

/// 読み戻した 1 枚 (BGRA) と、渡した絵 (RGBA) の、不透明度 (alpha) の差の最大。**色は見ない。**
private func maxAlphaDifference(of buffer: CVPixelBuffer, against image: DisplayImage) -> Int {
    guard CVPixelBufferGetWidth(buffer) == image.width, CVPixelBufferGetHeight(buffer) == image.height
    else { return Int.max }
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self)
    else { return Int.max }
    var worst = 0
    image.bytes.withUnsafeBufferPointer { expected in
        for y in 0..<image.height {
            for x in 0..<image.width {
                let written = Int(base[y * stride + x * 4 + 3])
                let given = Int(expected[(y * image.width + x) * 4 + 3])
                worst = max(worst, abs(written - given))
            }
        }
    }
    return worst
}

/// 検査のあいだだけ使う一時ディレクトリ。
private func withTemporaryDirectory(
    _ name: String, _ body: (URL) async throws -> Void
) async throws {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("\(name)-\(ProcessInfo.processInfo.processIdentifier)")
    try? FileManager.default.removeItem(at: directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(directory)
}

/// 1 枚を書き、その決着を待って取り出す。**待つ側が期限を持つ** (`.timeLimit` は使わない)。
///
/// 決着を見てから次を書く理由は 2 つある。知らせの器は最後の 1 つしか持たない
/// (``MovieWriter/takeOutcome()``) ので、続けて書くとどの枚の決着か分からない。もう 1 つは、
/// 時刻が戻る 1 枚の直後に続けて書くと、次の枚は符号化器が転ぶ前に受け付けられ、転んだ後の
/// 待ちを通らないことである (手元で実測 — 待ちを固まる姿にしても検査が緑のままだった)。
@MainActor
private func writeAndSettle(
    _ writer: MovieWriter, _ image: DisplayImage, frame: Int, time: Double
) throws -> WriteOutcome {
    writer.write(image, frame: frame, time: time)
    var outcome: WriteOutcome?
    try #require(
        pollUntilSettled(within: 10) {
            outcome = writer.takeOutcome()
            return outcome != nil
        },
        "\(frame) 枚目が 10 秒待っても決着しない")
    return try #require(outcome)
}

/// ``writeUntilFailed(_:_:after:reasons:within:)`` の結果。
private struct FailedWrites {
    /// 転んだ枚の理由。転んだ順。
    var reasons: [String] = []
    /// 最後に書いた枚の番号。
    var lastFrame: Int
    /// 転んだ後に書けたことになった最初の枚の番号。無ければ `nil`。
    var succeededAfterFailure: Int?
    /// 書き足し始めてから実際に経過した秒数。**最後の 1 枚の決着待ちを含む** ので、期限より延びうる。
    var elapsed: Double

    var elapsedText: String { String(format: "%.1f", elapsed) }
}

/// 時刻が戻る 1 枚の後、符号化器が転んで `reasons` 枚が書き損じになるまで、1 枚ずつ書き足す。
///
/// 符号化器の失敗は非同期で、時刻が戻る 1 枚を受けてから writer が止まるまでの間は、後の枚も
/// 受け付けられる。何枚目で転ぶか・何枚が転ぶまでに書けるかは負荷で揺れる (#1825: 3 枚の上限、
/// #2771: 5 枚の上限は、混んだ機械で足りなかった)。**だから上限は枚数ではなく時間** — 1 枚の
/// 決着と同じ 10 秒の期限で持ち、待つ側が期限を越えたら殺す (`.timeLimit` は使わない)。1 枚ごとに
/// 2 ms 空けるのは、止まる前に書いた枚を積み上げないためである (空けると直後の枚で転び、空けないと
/// 6〜8 枚目までずれる。#1813 の測定)。塞いで待つ (`await` で譲ると、並んで走る他の検査が前提を
/// 作る途中に割り込む)。
///
/// **転んだ後に書けたことになる枚が出たら、そこで抜ける** — 期限まで同じ退行を出し続けない。
/// 見つけた枚は ``FailedWrites/succeededAfterFailure`` に残るので、呼ぶ側が名乗る。
///
/// - Parameters:
///   - picture: 書き足す絵。
///   - lastFrame: すでに書いた最後の枚の番号。次はその次から書く。
///   - wanted: 揃えたい理由の数。1 なら、1 枚転べば抜ける。
@MainActor
private func writeUntilFailed(
    _ writer: MovieWriter, _ picture: DisplayImage, after lastFrame: Int, reasons wanted: Int,
    within seconds: Double = 10
) throws -> FailedWrites {
    var result = FailedWrites(lastFrame: lastFrame, elapsed: 0)
    let start = DispatchTime.now()
    let deadline = start + seconds
    while result.reasons.count < wanted, DispatchTime.now() < deadline {
        result.lastFrame += 1
        let frame = result.lastFrame
        let outcome = try writeAndSettle(
            writer, picture, frame: frame, time: Double(frame - 1) / 60)
        if let reason = outcome.failure {
            result.reasons.append(reason)
        } else if !result.reasons.isEmpty {
            result.succeededAfterFailure = frame
            break
        } else {
            usleep(2_000)
        }
    }
    result.elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
    return result
}

/// 動画が閉じ終えているか。**末尾のメタデータ (`moov`) が書かれているかで見る。**
///
/// `AVAssetWriter` の .mov は、最終化を終えるまで `moov` を書かない (書いている途中・
/// `finishWriting` を呼んだ直後・終えた後で手元で確かめた)。「閉じ終えた」と答えた瞬間に
/// 同期で見たいときに使う — 読み戻し (``decodeMovie(_:)``) は `await` を挟むので、その間に
/// 最終化が追いついてしまう。
func movieHasClosed(_ path: String) -> Bool {
    guard let data = FileManager.default.contents(atPath: path) else { return false }
    return data.range(of: Data("moov".utf8)) != nil
}

/// 読み戻した動画。
private struct DecodedMovie {
    let frames: [DisplayImage]
    let times: [Double]
    let colorPrimaries: String?
}

/// 書き出した動画を読み戻す。**符号化を通った実物を見る** — 渡した絵ではなく。
private func decodeMovie(_ path: String) async throws -> DecodedMovie {
    let decoded = try await decodeSamples(path, read)
    return DecodedMovie(
        frames: decoded.frames, times: decoded.times, colorPrimaries: decoded.colorPrimaries)
}

/// 書き出した動画を読み戻し、**枚ごとの不透明度の差の最大**を返す ([#1813])。色は見ない。
///
/// 全画素を絵に起こす ``decodeMovie(_:)`` は、debug では 1920×1080 の 1 枚に 0.3 秒ほどかかる。
/// 見たいのが不透明度だけなら、その 1 チャンネルだけを読む。`expected` の何枚目かと、読み戻した
/// 何枚目かを突き合わせる。読み戻した枚数が多ければ、余った枚の差は `Int.max` になる。
///
/// [#1813]: https://github.com/mokume-metal/mokume/issues/1813
private func decodeAlphaDifferences(
    _ path: String, against expected: [DisplayImage]
) async throws -> [Int] {
    var index = 0
    let decoded = try await decodeSamples(path) { buffer -> Int in
        defer { index += 1 }
        guard index < expected.count else { return Int.max }
        return maxAlphaDifference(of: buffer, against: expected[index])
    }
    return decoded.frames
}

/// 動画の映像トラックを 1 枚ずつ読み、`transform` で取り出したものを並べる。
private func decodeSamples<Frame>(
    _ path: String, _ transform: (CVPixelBuffer) -> Frame
) async throws -> (frames: [Frame], times: [Double], colorPrimaries: String?) {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let track = try #require(tracks.first)
    let descriptions = try await track.load(.formatDescriptions)
    let primaries = descriptions.first.flatMap {
        CMFormatDescriptionGetExtension(
            $0, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
    }

    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(output)
    reader.startReading()

    var frames: [Frame] = []
    var times: [Double] = []
    while let sample = output.copyNextSampleBuffer() {
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
        times.append(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)))
        frames.append(transform(buffer))
    }
    return (frames, times, primaries)
}

/// 符号化器が返す並び (BGRA) を、表示できる形 (RGBA) へ直す。
private func read(_ buffer: CVPixelBuffer) -> DisplayImage {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let from = y * stride + x * 4
            let to = (y * width + x) * 4
            bytes[to] = base[from + 2]
            bytes[to + 1] = base[from + 1]
            bytes[to + 2] = base[from]
            bytes[to + 3] = base[from + 3]
        }
    }
    return DisplayImage(width: width, height: height, bytes: bytes)
}
