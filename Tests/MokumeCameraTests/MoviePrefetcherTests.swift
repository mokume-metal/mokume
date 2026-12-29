// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization
import Testing

@testable import MokumeCamera
@testable import MokumeCore

/// 実時間の時計の先読みの係 (#2523)。GPU は要らない。動画は検査の中で作る。
///
/// 係は main actor の外で読むので、検査は係が列を埋め終えるのを ``MoviePrefetcher/isSettled`` で
/// 待ってから見る (待つ側が期限を持ち、越えたら落とす)。
@Suite(
    "動画の先読みの係",
    .enabled(if: TestMovie.canWrite, "この機械には H.264 の符号化器が無い")
)
struct MoviePrefetcherTests {
    /// 3 秒・30 fps・鍵のコマ 30 枚ごとの動画。
    private func movie() async throws -> URL {
        try await TestMovie.write(frames: 90, width: 128, height: 96, keyFrameInterval: 30, paint: TestMovie.stripe)
    }

    private func source(_ url: URL, width: Int = 128, height: Int = 96) -> MovieSource {
        MovieSource(
            url: url, path: url.lastPathComponent, indexesKeyFrames: true, width: width, height: height,
            orientation: .identity)
    }

    /// 係が列を埋め終えるまで待つ。期限 (60 秒) を越えたら落とす。期限は、係が最初のコマで面の色の表を作る (debug で数秒・#2962) 間を含む。
    private func settle(_ prefetcher: MoviePrefetcher) async throws {
        try await PrefetcherSettle.wait(prefetcher)
    }

    @Test("待ち切れの説明に載せる係の状態は、休み・見た頼みと最新の頼み・列のコマ数・最後に進んでからの経過を名乗る")
    func diagnosisNamesTheWorkerState() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let prefetcher = MoviePrefetcher(source: source(url))
        defer { prefetcher.close() }
        _ = try prefetcher.picture(at: 0, generation: 0, lap: 0, looping: false)
        _ = try prefetcher.picture(at: 0.1, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        let first = prefetcher.lastStep
        let text = prefetcher.diagnosis
        #expect(text.contains("started=true idle=true seen=2 request=2 frames="), "\(text)")
        #expect(text.contains("failure=false ended=false broken=false stopping=false exited=false lastStep="), "\(text)")
        #expect(prefetcher.isSettled)
        // 係が走り出す前と後で印が変わる (状態で見る。走り出す前の係は State の初期値で作る)
        var before = PrefetchMailbox.State()
        #expect(before.describe(requested: 1, now: .now).hasPrefix("started=false idle=false seen=0 request=1"))
        before.started = true
        #expect(before.describe(requested: 1, now: .now).hasPrefix("started=true "))
        #expect(prefetcher.hasStarted)
        // 係が進めば「最後に進んだ時刻」が更新される (時間の大小ではなく、更新されたかを見る)
        _ = try prefetcher.picture(at: 0.5, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        #expect(prefetcher.lastStep > first, "頼みに答えても最後に進んだ時刻が動かない: \(prefetcher.diagnosis)")
    }

    @Test("埋まった列から、頼んだ位置のコマを待たずに選ぶ")
    func picksFromTheQueueWithoutWaiting() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url)
        let prefetcher = MoviePrefetcher(source: source(url))
        defer { prefetcher.close() }
        _ = try prefetcher.picture(at: 0, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        for frame in 0..<89 {
            let picture = try prefetcher.picture(at: Double(frame) / 30, generation: 0, lap: 0, looping: false)?.picture
            #expect(picture == expected[frame].picture, "\(frame) 枚目")
            try await settle(prefetcher)
        }
        #expect(prefetcher.restarts == 0, "流している間は読み直さない")
    }

    @Test("飛んだそのフレームは nil で、係が届けた後のフレームで飛び先のコマになる")
    func jumpGivesNothingUntilTheWorkerDelivers() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url)
        let prefetcher = MoviePrefetcher(source: source(url))
        defer { prefetcher.close() }
        _ = try prefetcher.picture(at: 0.5, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        #expect(try prefetcher.picture(at: 0.5, generation: 0, lap: 0, looping: false)?.picture == expected[15].picture)
        // 世代が進んだ頼みは、前の世代の列から選ばない (頼みと選びが同じ錠の中なので、係は割り込めない)
        #expect(try prefetcher.picture(at: 2.5, generation: 1, lap: 0, looping: false)?.picture == nil)
        try await settle(prefetcher)
        #expect(try prefetcher.picture(at: 2.5, generation: 1, lap: 0, looping: false)?.picture == expected[75].picture)
        #expect(try prefetcher.picture(at: 2.5 + 1.0 / 30, generation: 1, lap: 0, looping: false)?.picture == expected[76].picture)
    }

    @Test("渡す前に次の飛びに追い越された飛び先のコマは、遅れて渡す。渡した後の飛びでは、先読みのコマを渡さない (#4361)")
    func overtakenLandingIsDeliveredLate() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url)
        let prefetcher = MoviePrefetcher(source: source(url))
        defer { prefetcher.close() }
        _ = try prefetcher.picture(at: 0.5, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        // 飛ぶ前に流していた位置のコマ (15〜18) は、まだ 1 枚も渡していなくても、飛び先のコマではない
        #expect(try prefetcher.picture(at: 1, generation: 1, lap: 0, looping: false)?.picture == nil)
        try await settle(prefetcher)
        // 30 コマ目が届いたが、渡す前に次へ飛んだ
        #expect(try prefetcher.picture(at: 2, generation: 2, lap: 0, looping: false)?.picture == expected[30].picture)
        try await settle(prefetcher)
        #expect(try prefetcher.picture(at: 2, generation: 2, lap: 0, looping: false)?.picture == expected[60].picture)
        try await settle(prefetcher)
        // いまの飛び先まで渡し終えた。列にあるのは先読みのコマ (61〜63) だけなので、次の飛びでは何も渡さない
        #expect(try prefetcher.picture(at: 0.2, generation: 3, lap: 0, looping: false)?.picture == nil)
        try await settle(prefetcher)
        #expect(try prefetcher.picture(at: 0.2, generation: 3, lap: 0, looping: false)?.picture == expected[6].picture)
    }

    @Test("復号が 1 フレームより長くかかり、係が読む間にいつも次の飛びが来ても、飛び先のコマが遅れて出続ける (#4361)")
    func landingsSurviveWhenEveryReadIsOvertaken() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url)
        let worker = SteppedWorker()
        let prefetcher = MoviePrefetcher(source: source(url)) { worker.pause() }
        defer {
            worker.release()
            prefetcher.close()
        }
        _ = try prefetcher.picture(at: 0, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        worker.hold()
        // 係は 1 つ前の頼みを見たところで塞がっている。次の飛びを頼んでから 1 歩だけ進ませる
        _ = try prefetcher.picture(at: 0.5, generation: 1, lap: 0, looping: false)
        try await worker.waitUntilHeld(1, prefetcher)
        for generation in 2..<12 {
            let picture = try prefetcher.picture(
                at: Double(generation * 5 + 10) / 30, generation: generation, lap: 0, looping: false)?.picture
            if generation == 2 {
                #expect(picture == nil)
            } else {
                #expect(picture == expected[(generation - 2) * 5 + 10].picture, "\(generation) 度目の飛び")
            }
            worker.step()
            try await worker.waitUntilHeld(generation, prefetcher)
        }
    }

    @Test("届いた飛び先のコマは、次の飛び先が読めなくても捨てずに渡し、その後で投げる (#4361)")
    func landingSurvivesAFailedNextJump() async throws {
        let broken = try await brokenMovie()
        defer { try? FileManager.default.removeItem(at: broken) }
        let worker = SteppedWorker()
        let prefetcher = MoviePrefetcher(source: source(broken, width: 64, height: 48)) { worker.pause() }
        defer {
            worker.release()
            prefetcher.close()
        }
        _ = try prefetcher.picture(at: 0, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        worker.hold()
        _ = try prefetcher.picture(at: 8.0 / 30, generation: 1, lap: 0, looping: false)
        try await worker.waitUntilHeld(1, prefetcher)
        _ = try prefetcher.picture(at: 32.0 / 30, generation: 2, lap: 0, looping: false)
        worker.release()
        try await settle(prefetcher)
        #expect(try prefetcher.picture(at: 31.0 / 30, generation: 3, lap: 0, looping: false) != nil, "8 コマ目が消えた")
        #expect(throws: MovieFrames.Failure.self) {
            try prefetcher.picture(at: 31.0 / 30, generation: 3, lap: 0, looping: false)
        }
    }

    @Test("飛び先は読めて、その先の先読みだけが読めなかったときは、次の飛びで投げない (#4361)")
    func readAheadFailureIsNotTheNextJumpsFailure() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        var source = source(url)
        source.damage = 15.5 / 30...49.5 / 30
        for frame in 13...15 {
            let prefetcher = MoviePrefetcher(source: source)
            defer { prefetcher.close() }
            _ = try prefetcher.picture(at: 0, generation: 0, lap: 0, looping: false)
            try await settle(prefetcher)
            _ = try prefetcher.picture(at: Double(frame) / 30, generation: 1, lap: 0, looping: false)
            try await settle(prefetcher)
            try #require(prefetcher.queued > 0 && prefetcher.diagnosis.contains("failure=true"), "前提: 先読みだけが読めない")
            #expect(try prefetcher.picture(at: 0, generation: 2, lap: 0, looping: false) != nil, "\(frame) コマ目")
            // 係がまだ読めなかった印を下ろしていなくても、投げない
            #expect(throws: Never.self, "\(frame) コマ目") {
                try prefetcher.picture(at: 1.0 / 30, generation: 3, lap: 0, looping: false)
            }
        }
    }

    @Test("終わりのコマを渡す前に同じ位置へ飛び直しても、そのコマが出る")
    func jumpToTheUndeliveredLastFrameStillDelivers() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url)
        let prefetcher = MoviePrefetcher(source: source(url))
        defer { prefetcher.close() }
        _ = try prefetcher.picture(at: 3, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        // 係は終わりのコマを積んだが、まだ渡していない。飛ぶと列ごと捨てられる
        _ = try prefetcher.picture(at: 3, generation: 1, lap: 0, looping: false)
        try await settle(prefetcher)
        #expect(try prefetcher.picture(at: 3, generation: 1, lap: 0, looping: false)?.picture == expected[89].picture)
    }

    @Test("ループで流すと、継ぎ目の先のコマは継ぎ目に着く前に列に入っている")
    func loopSeamIsReadyBeforeTheSeam() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url)
        let prefetcher = MoviePrefetcher(source: source(url))
        defer { prefetcher.close() }
        // 終わりの手前まで流す
        _ = try prefetcher.picture(at: 2.5, generation: 0, lap: 0, looping: true)
        try await settle(prefetcher)
        for frame in 76..<90 {
            _ = try prefetcher.picture(at: Double(frame) / 30, generation: 0, lap: 0, looping: true)
            try await settle(prefetcher)
        }
        // 継ぎ目のフレームで、待たずに頭のコマが出る
        #expect(try prefetcher.picture(at: 0, generation: 0, lap: 1, looping: true)?.picture == expected[0].picture)
        #expect(try prefetcher.picture(at: 1.0 / 30, generation: 0, lap: 1, looping: true)?.picture == expected[1].picture)
    }

    @Test("ループでなければ終わりのコマで止まり、列を埋めようとしない")
    func endStopsWithoutLooping() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url)
        let prefetcher = MoviePrefetcher(source: source(url))
        defer { prefetcher.close() }
        _ = try prefetcher.picture(at: 2.9, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        _ = try prefetcher.picture(at: 2.9, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        #expect(try prefetcher.picture(at: 3, generation: 0, lap: 0, looping: false)?.picture == expected[89].picture)
        try await settle(prefetcher)
        #expect(try prefetcher.picture(at: 3.5, generation: 0, lap: 0, looping: false)?.picture == nil, "同じ終わりのコマは渡さない")
    }

    @Test("閉じると係が止まり、期限の内に返る")
    func closeStopsTheWorkerInTime() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let prefetcher = MoviePrefetcher(source: source(url))
        _ = try prefetcher.picture(at: 0, generation: 0, lap: 0, looping: true)
        try await settle(prefetcher)
        let started = ContinuousClock.now
        prefetcher.close()
        #expect(!prefetcher.stopTimedOut)
        #expect(ContinuousClock.now - started < .seconds(MoviePrefetcher.stopLimit))
        prefetcher.close()  // 2 度目は何もしない
    }

    @Test("係が塞がっていても、閉じる側は期限で返り、係は塞ぎが解けた後に自分で抜ける")
    func closeGivesUpAtTheLimit() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let gate = DispatchSemaphore(value: 0)
        let blocking = Switch()
        let entered = Switch()
        let prefetcher = MoviePrefetcher(source: source(url)) {
            if blocking.isOn {
                entered.isOn = true
                gate.wait()
            }
        }
        _ = try prefetcher.picture(at: 0, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        blocking.isOn = true
        // 飛んで係を起こし、1 枚目の手前で塞がせる
        _ = try prefetcher.picture(at: 2, generation: 1, lap: 0, looping: false)
        // 係が塞がるのを見てから閉じる (起こしの遅さを秒で見込まない。待つ側が期限を持つ)
        let deadline = ContinuousClock.now + PrefetcherSettle.limit
        while !entered.isOn {
            try #require(ContinuousClock.now < deadline, "係が塞がらない: \(prefetcher.diagnosis)")
            try await Task.sleep(for: .milliseconds(1))
        }
        // `close()` は同期で main を塞ぐので、戻ったかは main の外のスレッドが期限つきで見る。期限を越えても戻らなければ
        // 失敗を記録し、塞ぎを解いて係を抜けさせる (検査が止まり続けない)
        let closed = Switch()
        DispatchQueue.global().async {
            let limit = ContinuousClock.now + .seconds(10)
            while !closed.isOn, ContinuousClock.now < limit { Thread.sleep(forTimeInterval: 0.01) }
            if !closed.isOn {
                Issue.record("close() が期限で諦めずに戻らない")
                gate.signal()
            }
        }
        prefetcher.close()
        closed.isOn = true
        #expect(prefetcher.stopTimedOut, "期限を越えて諦めたと名乗る")
        gate.signal()
        #expect(prefetcher.waitUntilStopped(5), "塞ぎが解けた後、係が抜けない")
    }

    @Test("途中が壊れた動画は、読めなくなった後は渡せるコマが無いかぎり毎フレーム投げ、手前へ飛べば戻る")
    func damagedMiddleKeepsFailingUntilJumpBack() async throws {
        let url = try await TestMovie.write(frames: 60, width: 64, height: 48, pixel: TestMovie.noise)
        let broken = try TestMovie.damaged(url, from: 0.3, to: 0.6)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: broken)
        }
        let expected = try await TestMovie.reference(url)
        let prefetcher = MoviePrefetcher(source: source(broken, width: 64, height: 48))
        defer { prefetcher.close() }
        var failedAt: Int?
        for frame in 0..<60 {
            do {
                _ = try prefetcher.picture(at: Double(frame) / 30, generation: 0, lap: 0, looping: false)
            } catch {
                failedAt = frame
                break
            }
            try await settle(prefetcher)
        }
        let failed = try #require(failedAt, "壊した範囲を読んでも投げなかった")
        try await settle(prefetcher)
        // 少し先へ進んでも投げ続ける (読めたふりをしない)
        #expect(throws: MovieFrames.Failure.self) {
            try prefetcher.picture(at: Double(failed + 2) / 30, generation: 0, lap: 0, looping: false)
        }
        // 頭へ飛べば (新しい世代) 読み直して戻る
        _ = try? prefetcher.picture(at: 0, generation: 1, lap: 0, looping: false)
        try await settle(prefetcher)
        #expect(try prefetcher.picture(at: 0, generation: 1, lap: 0, looping: false)?.picture == expected[0].picture)
    }

    @Test("16 コマ目が読めない動画を頭から流すと、15 コマ目まで渡り、16 コマ目の位置で投げ続け、手前へ飛べば戻る (#4363)", arguments: [false, true])
    func damagedMovieDeliversTheLastReadableFrame(looping: Bool) async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url)
        var source = source(url)
        source.damage = 15.5 / 30...49.5 / 30
        let prefetcher = MoviePrefetcher(source: source)
        defer { prefetcher.close() }
        _ = try prefetcher.picture(at: 0, generation: 0, lap: 0, looping: looping)
        try await settle(prefetcher, restartsWithin: 0, "頭")
        for frame in 0...15 {
            let picture = try prefetcher.picture(at: Double(frame) / 30, generation: 0, lap: 0, looping: looping)?.picture
            #expect(picture == expected[frame].picture, "\(frame) コマ目")
            try await settle(prefetcher, restartsWithin: 0, "\(frame) コマ目")
        }
        // 最後のコマが映る範囲は、読めないコマの手前まで (その先へ飛んだのを、同じコマの中とみなさない)
        let end = try #require(prefetcher.shown?.end)
        #expect(abs(end - 16.0 / 30) < 1e-4, "\(end)")
        for _ in 0..<3 {
            #expect(throws: MovieFrames.Failure.self) {
                try prefetcher.picture(at: 16.0 / 30, generation: 0, lap: 0, looping: looping)
            }
            try await settle(prefetcher, restartsWithin: 0, "読めないコマに留まる")
        }
        // 読めないコマの 1 つ手前へ飛び直しても、そのコマは読める
        _ = try? prefetcher.picture(at: 15.0 / 30, generation: 1, lap: 0, looping: looping)
        try await settle(prefetcher, restartsWithin: 1, "手前へ飛ぶ")
        #expect(try prefetcher.picture(at: 15.0 / 30, generation: 1, lap: 0, looping: looping)?.picture == expected[15].picture)
    }

    @Test("コマを飛ばして読めない位置へ着いたら投げ、最後に読めたコマも 1 度だけ渡す。係が追いついていないときも同じ (#4363)", arguments: [false, true])
    func skippedLastReadableFrameIsStillDelivered(lagging: Bool) async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url)
        var source = source(url)
        source.damage = 15.5 / 30...49.5 / 30
        let prefetcher = MoviePrefetcher(source: source)
        defer { prefetcher.close() }
        _ = try prefetcher.picture(at: 0, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        if lagging {
            // 列にあるのは 3 コマ目まで。係は頼みの位置へ読み進める途中で読めなくなる
            _ = try prefetcher.picture(at: 17.0 / 30, generation: 0, lap: 0, looping: false)
        } else {
            for frame in [3, 6, 9, 12, 14] {
                #expect(try prefetcher.picture(at: Double(frame) / 30, generation: 0, lap: 0, looping: false)?.picture == expected[frame].picture)
                try await settle(prefetcher)
            }
        }
        try await settle(prefetcher)
        for stay in 0..<3 {
            #expect(throws: MovieFrames.Failure.self) {
                try prefetcher.picture(at: 17.0 / 30, generation: 0, lap: 0, looping: false)
            }
            #expect(prefetcher.lastReadable?.picture == (stay == 0 ? expected[15].picture : nil), "\(stay) 枚目")
            try await settle(prefetcher)
        }
        let end = try #require(prefetcher.shown?.end)
        #expect(abs(end - 16.0 / 30) < 1e-4, "\(end)")
    }

    @Test("変換できないコマに留まる間は毎フレーム投げ、係は 1 フレームに高々 1 回だけ試し、変換できるコマへ進めば渡る (#4362)", arguments: [false, true])
    func unconvertibleFrameKeepsFailing(jumping: Bool) async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url).map(\.picture)
        let bad = 10
        let refused = expected[bad]
        let attempts = Counter()
        let prefetcher = MoviePrefetcher(
            source: source(url),
            conversion: { buffer throws(FrameConverter.Failure) in
                let picture = try FrameConverter(width: 128, height: 96, alpha: .straight).convert(buffer)
                guard picture != refused else {
                    attempts.add()
                    throw .unsupportedFormat(0)
                }
                return picture
            })
        defer { prefetcher.close() }
        /// `frame` コマ目を頼み、係が休むまで待つ。**空回りは秒ではなく、試した回数で見つける。**
        func ask(_ frame: Int, generation: Int) async throws -> Result<DisplayImage?, any Error> {
            let before = attempts.count
            let answer = Result<DisplayImage?, any Error> {
                try prefetcher.picture(
                    at: Double(frame) / 30, generation: generation, lap: 0, looping: false)?.picture
            }
            let deadline = ContinuousClock.now + PrefetcherSettle.limit
            while !prefetcher.isSettled {
                try #require(attempts.count <= before + 1, "変換を試し続ける: \(prefetcher.diagnosis)")
                try #require(ContinuousClock.now < deadline, "係が休まない: \(prefetcher.diagnosis)")
                try await Task.sleep(for: .milliseconds(1))
            }
            #expect(attempts.count <= before + 1, "\(frame) コマ目")
            return answer
        }
        _ = try await ask(0, generation: 0).get()
        if jumping {
            // 飛んだそのフレームは、まだ読めたか分からない
            #expect(try await ask(bad, generation: 1).get() == nil)
        } else {
            for frame in 0..<bad { #expect(try await ask(frame, generation: 0).get() == expected[frame], "\(frame) コマ目") }
        }
        let generation = jumping ? 1 : 0
        for stay in 0..<5 {
            let answer = try await ask(bad, generation: generation)
            #expect(throws: MovieFrames.Failure.self, "留まって \(stay) 枚目") { try answer.get() }
        }
        #expect(attempts.count >= 5, "留まる間、試し直していない")
        // 進んだそのフレームは、まだ届いていない
        _ = try await ask(bad + 1, generation: generation)
        #expect(try await ask(bad + 1, generation: generation).get() == expected[bad + 1])
        #expect(try await ask(bad + 2, generation: generation).get() == expected[bad + 2])
    }

    @Test("変換できなかったコマも、留まる間に変換できるようになれば渡る (#4362)")
    func unconvertibleFrameIsDeliveredOnceItConverts() async throws {
        let url = try await movie()
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try await TestMovie.reference(url).map(\.picture)
        let failing = Switch()
        failing.isOn = true
        let prefetcher = MoviePrefetcher(
            source: source(url),
            conversion: { buffer throws(FrameConverter.Failure) in
                if failing.isOn { throw .unsupportedFormat(0) }
                return try FrameConverter(width: 128, height: 96, alpha: .straight).convert(buffer)
            })
        defer { prefetcher.close() }
        _ = try prefetcher.picture(at: 0, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher)
        _ = try? prefetcher.picture(at: 0.5, generation: 1, lap: 0, looping: false)
        try await settle(prefetcher)
        #expect(throws: MovieFrames.Failure.self) {
            try prefetcher.picture(at: 0.5, generation: 1, lap: 0, looping: false)
        }
        try await settle(prefetcher)
        failing.isOn = false
        // 失敗は、変換が通るまで下りない
        #expect(throws: MovieFrames.Failure.self) {
            try prefetcher.picture(at: 0.5, generation: 1, lap: 0, looping: false)
        }
        try await settle(prefetcher)
        // 飛び先のコマなので、渡す前に次の飛びに追い越されても遅れて渡る (#4361)
        #expect(try prefetcher.picture(at: 2, generation: 2, lap: 0, looping: false)?.picture == expected[15])
        try await settle(prefetcher)
        #expect(try prefetcher.picture(at: 2, generation: 2, lap: 0, looping: false)?.picture == expected[60])
        #expect(prefetcher.diagnosis.contains("failure=false"), "\(prefetcher.diagnosis)")
    }

    /// 途中 (ファイルの 3〜6 割) が壊れた 60 コマの動画。読めなくなるコマは復号器に依る。
    private func brokenMovie() async throws -> URL {
        let url = try await TestMovie.write(frames: 60, width: 64, height: 48, pixel: TestMovie.noise)
        defer { try? FileManager.default.removeItem(at: url) }
        return try TestMovie.damaged(url, from: 0.3, to: 0.6)
    }

    /// 係が休むまで待つ。**空回りは秒ではなく、読み直した回数が `limit` を越えたことで見つける。**
    private func settle(_ prefetcher: MoviePrefetcher, restartsWithin limit: Int, _ what: String) async throws {
        let deadline = ContinuousClock.now + PrefetcherSettle.limit
        while !prefetcher.isSettled {
            try #require(prefetcher.restarts <= limit, "\(what): 読み直しを繰り返す: \(prefetcher.diagnosis)")
            try #require(ContinuousClock.now < deadline, "\(what): 係が休まない: \(prefetcher.diagnosis)")
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(prefetcher.restarts <= limit, "\(what)")
    }

    @Test("途中が壊れた動画のどの位置に留まっても、係は読み直しを高々 1 回で休み、読めた位置では投げない", arguments: [false, true])
    func restsAtEveryPositionOfADamagedMovie(looping: Bool) async throws {
        let broken = try await brokenMovie()
        defer { try? FileManager.default.removeItem(at: broken) }
        var shown = 0
        var failing: [Int] = []
        var failedAgain: [Int] = []
        for frame in 0..<60 {
            let position = Double(frame) / 30
            let prefetcher = MoviePrefetcher(source: source(broken, width: 64, height: 48))
            defer { prefetcher.close() }
            _ = try? prefetcher.picture(at: position, generation: 0, lap: 0, looping: looping)
            // 継ぎ目の先を用意する読み直しが 1 回足される
            try await settle(prefetcher, restartsWithin: looping ? 2 : 1, "\(frame) コマ目")
            // 位置のコマ 1 枚と、先のコマ
            #expect(prefetcher.queued <= MoviePrefetcher.depth + 1, "\(frame) コマ目: \(prefetcher.diagnosis)")
            // 留まり続ける 3 フレーム。読めた位置では 1 度だけ渡して投げず、読めない位置では毎フレーム投げる
            var delivered = 0
            var thrown = 0
            for _ in 0..<3 {
                do {
                    if try prefetcher.picture(at: position, generation: 0, lap: 0, looping: looping) != nil { delivered += 1 }
                } catch {
                    thrown += 1
                }
                try await settle(prefetcher, restartsWithin: looping ? 2 : 1, "\(frame) コマ目に留まる")
            }
            #expect((delivered, thrown) == (1, 0) || (delivered, thrown) == (0, 3), "\(frame) コマ目: \(delivered)・\(thrown)")
            // 同じ位置へ飛び直せば、読めた位置では読み直してもう 1 度渡し、読めない位置では投げ続ける
            _ = try? prefetcher.picture(at: position, generation: 1, lap: 0, looping: looping)
            try await settle(prefetcher, restartsWithin: looping ? 4 : 2, "\(frame) コマ目へ飛び直す")
            do {
                let picture = try prefetcher.picture(at: position, generation: 1, lap: 0, looping: looping)
                #expect(picture != nil, "\(frame) コマ目へ飛び直すと、投げもせず出もしない")
            } catch {
                failedAgain.append(frame)
            }
            if thrown > 0 { failing.append(frame) }
            shown += delivered
        }
        let first = try #require(failing.first, "読めない位置を通っていない")
        #expect(shown > 0, "読める位置を通っていない")
        // 壊れた所の直前の 2 枚は、読み直すと復号器が読めないことがあるので見ない
        #expect(!failedAgain.contains { $0 < first - 2 }, "読めていた位置へ飛び直すと投げる: \(failedAgain)・\(first)")
    }

    @Test("壊れた所へ飛んで読めなくなった後、手前へ飛べば読み直し、飛び先のコマが出る")
    func jumpBackAfterFailingToSeekReadsAgain() async throws {
        let broken = try await brokenMovie()
        defer { try? FileManager.default.removeItem(at: broken) }
        let healthy = MoviePrefetcher(source: source(broken, width: 64, height: 48))
        defer { healthy.close() }
        _ = try healthy.picture(at: 8.0 / 30, generation: 0, lap: 0, looping: false)
        try await settle(healthy)
        let expected = try #require(try healthy.picture(at: 8.0 / 30, generation: 0, lap: 0, looping: false)?.picture)

        let prefetcher = MoviePrefetcher(source: source(broken, width: 64, height: 48))
        defer { prefetcher.close() }
        // 1 秒より先なので、読み進めずに読み直して失敗する (持っているコマは頭のまま)
        _ = try? prefetcher.picture(at: 32.0 / 30, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher, restartsWithin: 1, "壊れた所")
        #expect(throws: MovieFrames.Failure.self) {
            try prefetcher.picture(at: 32.0 / 30, generation: 0, lap: 0, looping: false)
        }
        _ = try? prefetcher.picture(at: 8.0 / 30, generation: 1, lap: 0, looping: false)
        try await settle(prefetcher, restartsWithin: 2, "手前")
        #expect(prefetcher.restarts == 2, "手前へ飛んだのに読み直さない")
        #expect(try prefetcher.picture(at: 8.0 / 30, generation: 1, lap: 0, looping: false)?.picture == expected)
    }

    @Test("壊れた所から 1 秒より近い先の壊れた所へ飛んでも、持っていたコマを飛び先のコマとして渡さず、投げ続ける")
    func jumpWithinTheDamageKeepsFailing() async throws {
        let broken = try await brokenMovie()
        defer { try? FileManager.default.removeItem(at: broken) }
        let prefetcher = MoviePrefetcher(source: source(broken, width: 64, height: 48))
        defer { prefetcher.close() }
        _ = try? prefetcher.picture(at: 24.0 / 30, generation: 0, lap: 0, looping: false)
        try await settle(prefetcher, restartsWithin: 1, "24 コマ目")
        let restarts = prefetcher.restarts
        // 毎フレーム飛び続けても (マウスで位置を選ぶ作品)、1 秒より近い先なら読み直しを試さない
        for (generation, frame) in [27, 27, 28, 28].enumerated() {
            let position = Double(frame) / 30
            _ = try? prefetcher.picture(at: position, generation: generation + 1, lap: 0, looping: false)
            try await settle(prefetcher, restartsWithin: restarts, "\(frame) コマ目")
            #expect(prefetcher.queued == 0, "\(frame) コマ目: 読めていないコマを積んだ")
            #expect(throws: MovieFrames.Failure.self, "\(frame) コマ目") {
                try prefetcher.picture(at: position, generation: generation + 1, lap: 0, looping: false)
            }
            try await settle(prefetcher, restartsWithin: restarts, "\(frame) コマ目に留まる")
        }
    }

    @Test("1 コマだけの動画をループで流しても、継ぎ目を回り続けずに係が休む")
    func singleFrameLoopRests() async throws {
        let url = try await TestMovie.write(frames: 1, width: 64, height: 48, paint: TestMovie.stripe)
        defer { try? FileManager.default.removeItem(at: url) }
        let steps = Counter()
        let prefetcher = MoviePrefetcher(source: source(url, width: 64, height: 48)) { steps.add() }
        defer { prefetcher.close() }
        var delivered = 0
        for lap in 0..<5 {
            if try prefetcher.picture(at: 0, generation: 0, lap: lap, looping: true) != nil { delivered += 1 }
            let deadline = ContinuousClock.now + PrefetcherSettle.limit
            while !prefetcher.isSettled {
                try #require(steps.count <= 5 * (lap + 1), "\(lap) 周目: 係が休まない: \(prefetcher.diagnosis)")
                try #require(ContinuousClock.now < deadline, "\(prefetcher.diagnosis)")
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        #expect(steps.count <= 25)
        #expect(delivered == 1, "同じコマは 1 度だけ渡す")
    }

    // MARK: - 世代と何周目か

    @Test("飛ぶと世代が進み、ループの継ぎ目では何周目かが進み、ループでないのに戻ると世代が進む")
    func continuityCountsGenerationsAndLaps() {
        var continuity = PlaybackContinuity()
        continuity.note(position: 0, jumped: false, looping: true)
        continuity.note(position: 1.5, jumped: false, looping: true)
        #expect(continuity.generation == 0 && continuity.lap == 0)
        continuity.note(position: 0.1, jumped: false, looping: true)
        #expect(continuity.generation == 0 && continuity.lap == 1, "継ぎ目")
        continuity.note(position: 2.5, jumped: true, looping: true)
        #expect(continuity.generation == 1 && continuity.lap == 0, "飛んだ")
        continuity.note(position: 0.2, jumped: false, looping: false)
        #expect(continuity.generation == 2 && continuity.lap == 0, "ループでないのに戻った")
        continuity.note(position: 0.2, jumped: false, looping: false)
        #expect(continuity.generation == 2, "止まっている")
        continuity.note(position: 0.2, jumped: true, looping: false)
        #expect(continuity.generation == 2, "いまの位置へ飛んだ (#4361)")
        continuity.note(position: 0.2005, jumped: true, looping: false)
        #expect(continuity.generation == 3, "コマの境目の余裕より近くても、違う位置へ飛んだ")
        continuity.cut()
        continuity.note(position: 1, jumped: false, looping: false)
        #expect(continuity.generation == 4 && continuity.lap == 0, "続きを切った")
    }

    @Test("映っているコマの中で飛んだら続きで、外へ飛んで届く前に戻ったら続きではない (#4361)")
    func continuityIgnoresJumpsWithinTheShownFrame() {
        let shown = FrameSpan(time: 1, end: 1.1)
        var continuity = PlaybackContinuity()
        continuity.note(position: 1.05, jumped: false, looping: false, shown: shown)
        continuity.note(position: 1.02, jumped: true, looping: false, shown: shown)
        continuity.note(position: 1.0, jumped: true, looping: false, shown: shown)
        #expect(continuity.generation == 0, "映っているコマの中")
        continuity.note(position: 1.0995, jumped: true, looping: false, shown: shown)
        #expect(continuity.generation == 1, "境目の余裕の中は次のコマ")
        continuity.note(position: 1.05, jumped: true, looping: false, shown: shown)
        #expect(continuity.generation == 2, "届く前に戻った")
    }

    @Test("ループの何周目かにいまの位置へ飛んでも、何周目かは変わらない (#4361)")
    func continuityKeepsTheLapWhenJumpingInPlace() {
        var continuity = PlaybackContinuity()
        continuity.note(position: 2.9, jumped: false, looping: true)
        continuity.note(position: 0.1, jumped: false, looping: true)
        continuity.note(position: 0.1, jumped: true, looping: true)
        #expect(continuity.generation == 0 && continuity.lap == 1)
    }
}

/// 係が 1 歩ごとに数える。
nonisolated private final class Counter: Sendable {
    private let state = Mutex(0)
    var count: Int { state.withLock { $0 } }
    func add() { state.withLock { $0 += 1 } }
}

/// 係を 1 歩ずつ進ませる。塞いでいる間、係は頼みを見た直後・読む直前で止まる。
nonisolated private final class SteppedWorker: Sendable {
    private let gate = DispatchSemaphore(value: 0)
    private let state = Mutex((holding: false, held: 0))

    /// 係が 1 歩ごとに呼ぶ。
    func pause() {
        let holding = state.withLock { state in
            if state.holding { state.held += 1 }
            return state.holding
        }
        if holding { gate.wait() }
    }

    func hold() { state.withLock { $0.holding = true } }
    func step() { gate.signal() }
    /// 塞ぐのをやめ、止まっている係を進ませる。
    func release() {
        state.withLock { $0.holding = false }
        gate.signal()
    }

    /// 係が `count` 度目に止まるまで待つ。期限を越えたら落とす。
    @MainActor func waitUntilHeld(_ count: Int, _ prefetcher: MoviePrefetcher) async throws {
        let deadline = ContinuousClock.now + PrefetcherSettle.limit
        while state.withLock({ $0.held }) < count {
            try #require(ContinuousClock.now < deadline, "係が \(count) 度目に止まらない: \(prefetcher.diagnosis)")
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}

/// 係と検査の間で渡す旗。
nonisolated private final class Switch: Sendable {
    private let state = Mutex(false)
    var isOn: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

extension VideoFrame {
    /// 比べるための 8 bit の絵。面なら表を CPU で引く (GPU で引いた結果と bit が同じ — #2962)。
    var picture: DisplayImage {
        switch self {
        case .converted(let picture): picture
        case .surface(let surface): surface.converted()
        }
    }
}
