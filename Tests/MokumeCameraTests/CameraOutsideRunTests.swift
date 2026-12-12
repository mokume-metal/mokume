// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCamera
@testable import MokumeCore

/// 面を取れない所 (`setup()`・`draw()`・入力のコールバックの外) から、カメラと動画の口を呼ぶ ([#2683])。
///
/// **利用者が呼んだ口を名乗る。** 中で ``SketchPart/createImage(_:_:)`` を素で呼ぶと、
/// `notRunning(call:)` にも警告にも `"createImage(_:_:)"` が入っていた。``Sketch/createVideo(_:)`` は
/// 絵を作る失敗をまとめて大きさの失敗 (`unplaceable`) に言い換えていたので、面を取れないことが
/// 「辺は 1 以上の画素に」という大きさの話で届いていた。
///
/// 面を作らずに投げることを見るので、GPU は要らない。機材も開かない (絵を作る前に投げる)。
///
/// [#2683]: https://github.com/mokume-metal/mokume/issues/2683
@MainActor
@Suite("面を取れない所から呼んだカメラと動画の口")
struct CameraOutsideRunTests {
    final class Bare: Sketch {
        init() {}
        func draw() {}
    }

    @Test("createCapture の 2 つの形は、呼んだ形の名前で notRunning を投げ、その名前で警告する")
    func captureNamesItself() {
        let log = OutsideRun()
        OutsideRun.$current.withValue(log) {
            let sketch = Bare()
            #expect(throws: ImageFailure.notRunning(call: "createCapture(_:_:device:mirrored:)")) {
                try sketch.createCapture()
            }
            #expect(throws: ImageFailure.notRunning(call: "createCapture(frames:mirrored:)")) {
                try sketch.createCapture(frames: [])
            }
            #expect(log.message(for: "createCapture(_:_:device:mirrored:)") != nil)
            #expect(log.message(for: "createCapture(frames:mirrored:)") != nil)
            #expect(log.message(for: "createImage(_:_:)") == nil, "中で使った口の名前で言っている")
        }
    }

    /// GPU を作る検査は、GPU の条件を掛けた入れ子の `@Suite` に置く (`GPUGateTests` の規則)。
    @MainActor
    @Suite("走らせた後", .enabled(if: RenderDevice.isAvailable, "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする"))
    struct AfterARun {
        /// `setup()` で絵を流すカメラを足すスケッチ。走り終えた後に `stop()` を呼ぶ側が控える。
        final class Filming: Sketch {
            var capture: Capture?
            init() {}
            static var settings: SketchSettings { SketchSettings(width: 8, height: 8) }
            func setup() throws {
                let red = DisplayImage(width: 4, height: 4, bytes: Array(repeating: [255, 0, 0, 255], count: 16).flatMap { $0 })
                capture = try createCapture(frames: [red])
            }
            func draw() { background(0, 0, 0) }
        }

        /// 走っている実行の中で起こした `Task` から止める ([#2840])。`stop()` を呼ぶ側が実行を持たなくても、
        /// 足した実行が走っている間は効く。警告は出ない。
        ///
        /// [#2840]: https://github.com/mokume-metal/mokume/issues/2840
        @Test("走っている間は、Task から Capture の stop() を呼ぶと止まり、警告は出ない (#2840)")
        func stopFromATaskWhileRunning() async throws {
            let sketch = Filming()
            let runtime = try SketchRuntime(sketch: sketch, gpu: try RenderDevice())
            try runtime.advance()
            let capture = try #require(sketch.capture)
            #expect(capture.state != .stopped)
            let log = OutsideRun()
            await Task {
                OutsideRun.$current.withValue(log) { capture.stop() }
            }.value
            #expect(capture.state == .stopped, "Task から止まる")
            #expect(log.messages.isEmpty, "\(log.messages)")
            runtime.closePlugins()
        }

        /// `Capture` は面の絵を持つので、足せる所で作るには GPU を要する。外で呼ぶ側は何も使わない。
        ///
        /// 後片付け (`closePlugins()`) の後に呼ぶ。外の中でも、終わりの処理が既に閉じた後が文面の分かれ目になる。
        @Test("後片付けの後に Capture の stop() を呼ぶと、呼んでいない detach() ではなく Capture.stop() を名乗る (#2793)")
        func stopAfterTeardownNamesItself() throws {
            let sketch = Filming()
            let runtime = try SketchRuntime(sketch: sketch, gpu: try RenderDevice())
            try runtime.advance()
            let capture = try #require(sketch.capture)
            runtime.closePlugins()
            #expect(capture.state == .stopped, "終わりの処理が閉じている")
            let log = OutsideRun()
            OutsideRun.$current.withValue(log) {
                capture.stop()
                capture.stop()
            }
            #expect(log.messages.count == 1, "2 度呼んでも 1 行")
            let message = log.message(for: "Capture.stop()")
            #expect(message?.hasPrefix("Capture.stop() only works inside setup()") == true)
            #expect(message?.contains("so it did nothing") == true)
            #expect(log.message(for: "detach") == nil)
        }
    }

    /// 面は取れるが足せない所 — 走っている間のフレームの外 — から、面の上に作って足す口を呼ぶ ([#4229])。
    ///
    /// 資源の口は、スケッチ自身のメソッドならフレームの外でも自分の実行の面を取れ、部品も映しているスケッチが 1 つなら
    /// それの面を取れる (#3847)。足す所はフレームの中でしか足さない (``RunPurpose/attach``)。確かめを面だけで行うと、
    /// 確かめは通って足せず、投げずに足されていない入り口を返していた。**確かめが通れば足せる**ことを、作った回数と
    /// 入り口が開かれた回数で数えて見る。カメラの装置は開かない (`createCapture(frames:)` と、数える入り口を使う)。
    ///
    /// [#4229]: https://github.com/mokume-metal/mokume/issues/4229
    @MainActor
    @Suite(
        "走っている間にフレームの外から呼んだ、面の上に作って足す口",
        .enabled(if: RenderDevice.isAvailable, "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする"))
    struct OutsideTheFrameWhileRunning {
        /// 開かれた回数を数える入り口。
        final class Counted: Inlet {
            private(set) var opened = 0
            func open() throws { opened += 1 }
            func supply() {}
        }

        /// 作った回数。部品は値の型なので、数える所を参照で持つ。
        final class Tally {
            var made = 0
        }

        /// 道具が名乗る口の名前。道具は面の上に作って足す口の名前 (``OutsideRun/surfaceAttaches``) でしか呼ばれない。
        static let probeCall = "createCapture(frames:mirrored:)"

        /// 面の上に作って足す口の道具 (``SketchPart/attachedOnSurface(_:calledAs:making:)``) を、作った回数を数えて呼ぶ。
        @MainActor
        static func probe(from part: some SketchPart, counting tally: Tally) throws(ImageFailure) -> Counted {
            try part.attachedOnSurface(ImageFailure.self, calledAs: probeCall) { () throws(ImageFailure) -> Counted in
                tally.made += 1
                return Counted()
            }
        }

        /// `setup()` で 1 つ作って足すスケッチ。フレームの外からは、検査が同じメソッドを呼ぶ。
        final class Studio: Sketch {
            let tally = Tally()
            var fromSetup: Counted?
            init() {}
            static var settings: SketchSettings { SketchSettings(width: 8, height: 8) }
            func setup() throws { fromSetup = try probe() }
            func draw() {}
            func probe() throws(ImageFailure) -> Counted { try OutsideTheFrameWhileRunning.probe(from: self, counting: tally) }
            func film() throws(ImageFailure) -> Capture {
                let red = DisplayImage(width: 4, height: 4, bytes: Array(repeating: [255, 0, 0, 255], count: 16).flatMap { $0 })
                return try createCapture(frames: [red])
            }
            func play(_ path: String) throws(MovieFailure) -> Movie { try createVideo(path) }
        }

        /// 映しているスケッチから、フレームの外で呼ばれる部品。
        struct Part: SketchPart {
            let tally = Tally()
            func probe() throws(ImageFailure) -> Counted { try OutsideTheFrameWhileRunning.probe(from: self, counting: tally) }
        }

        /// 呼んで、投げたものを返す (投げなければ `nil`)。
        private static func failure<Failure: Error, Value>(_ body: () throws(Failure) -> Value) -> Failure? {
            do {
                _ = try body()
                return nil
            } catch {
                return error
            }
        }

        @Test("フレームの中で呼べば、作って足す (確かめが通れば足せる)")
        func insideTheFrameMakesAndAttaches() throws {
            let studio = Studio()
            let runtime = try SketchRuntime(sketch: studio, gpu: try RenderDevice())
            defer { runtime.closePlugins() }
            try runtime.advance()
            #expect(studio.tally.made == 1)
            #expect(studio.fromSetup?.opened == 1, "足されて開かれた")
        }

        @Test(
            "スケッチ自身のメソッドを Task から呼ぶと、作る前に notRunning を投げ、足す所の警告は出ない",
            arguments: [false, true])
        func sketchMethodFromATaskThrowsBeforeMaking(detached: Bool) async throws {
            let studio = Studio()
            let runtime = try SketchRuntime(sketch: studio, gpu: try RenderDevice())
            defer { runtime.closePlugins() }
            try runtime.advance()
            let log = OutsideRun()
            let call: @MainActor () -> ImageFailure? = {
                OutsideRun.$current.withValue(log) { Self.failure { () throws(ImageFailure) in try studio.probe() } }
            }
            let thrown = detached ? await Task.detached { await call() }.value : await Task { call() }.value
            #expect(thrown == .notRunning(call: Self.probeCall))
            #expect(studio.tally.made == 1, "フレームの外では作らない (setup() の 1 回だけ)")
            #expect(log.message(for: "attach") == nil, "確かめを通った後に足せない所は無い: \(log.messages)")
            #expect(log.messages.count == 1, "\(log.messages)")
            #expect(log.message(for: Self.probeCall)?.contains("has to join the running sketch") == true, "\(log.messages)")
            // 面は取れているので、投げた値も面の話をせず、足せないことを言う
            let text = try #require(thrown).description
            #expect(text.contains("has to join the running sketch"), "\(text)")
            #expect(!text.contains("surface"), "\(text)")
        }

        @Test("映しているスケッチが 1 つのとき、部品からフレームの外で呼ぶと、作る前に notRunning を投げる")
        func partWithTheSolePresentedRunThrowsBeforeMaking() throws {
            let runtime = try SketchRuntime(sketch: Studio(), gpu: try RenderDevice())
            defer { runtime.closePlugins() }
            try runtime.advance()
            let log = OutsideRun()
            log.present(runtime)
            let part = Part()
            let thrown = OutsideRun.$current.withValue(log) {
                Self.failure { () throws(ImageFailure) in try part.probe() }
            }
            #expect(thrown == .notRunning(call: Self.probeCall))
            #expect(part.tally.made == 0)
            #expect(log.message(for: "attach") == nil, "\(log.messages)")
            #expect(log.messages.count == 1, "\(log.messages)")
        }

        @Test("スケッチ自身のメソッドを Task から呼ぶと、createCapture(frames:) は足されていない Capture を返さずに notRunning を投げる")
        func captureFromATaskThrows() async throws {
            let studio = Studio()
            let runtime = try SketchRuntime(sketch: studio, gpu: try RenderDevice())
            defer { runtime.closePlugins() }
            try runtime.advance()
            let log = OutsideRun()
            let thrown = await Task {
                OutsideRun.$current.withValue(log) { Self.failure { () throws(ImageFailure) in try studio.film() } }
            }.value
            #expect(thrown == .notRunning(call: "createCapture(frames:mirrored:)"))
            #expect(log.message(for: "attach") == nil, "\(log.messages)")
        }

        @Test(
            "スケッチ自身のメソッドをホストのコードから呼ぶと、createVideo は足されていない Movie を返さずに notRunning を投げる",
            .enabled(if: TestMovie.canWrite, "この機械には H.264 の符号化器が無い"))
        func videoFromTheHostThrows() async throws {
            let url = try await TestMovie.write(frames: 2)
            let studio = Studio()
            let runtime = try SketchRuntime(sketch: studio, gpu: try RenderDevice())
            defer { runtime.closePlugins() }
            try runtime.advance()
            let log = OutsideRun()
            let thrown = OutsideRun.$current.withValue(log) {
                Self.failure { () throws(MovieFailure) in try studio.play(url.path) }
            }
            #expect(thrown == .notRunning(call: "createVideo(_:)"))
            #expect(log.message(for: "attach") == nil, "\(log.messages)")
            #expect(thrown?.description.contains("has to join the running sketch") == true)
        }
    }

    @Test(
        "読める動画でも、createVideo は大きさの失敗ではなく notRunning を投げる",
        .enabled(if: TestMovie.canWrite, "この機械には H.264 の符号化器が無い"))
    func videoSaysItCannotReachTheSurface() async throws {
        let url = try await TestMovie.write(frames: 2)
        let log = OutsideRun()
        OutsideRun.$current.withValue(log) {
            #expect(throws: MovieFailure.notRunning(call: "createVideo(_:)")) {
                try Bare().createVideo(url.path)
            }
            #expect(log.message(for: "createVideo(_:)") != nil)
            #expect(log.message(for: "createImage(_:_:)") == nil)
            // ファイルを開く前に断る — 無いファイルでも、探しに行かずに同じ場合で返る
            #expect(throws: MovieFailure.notRunning(call: "createVideo(_:)")) {
                try Bare().createVideo("no-such-clip.mov")
            }
        }
        // 文面は ImageFailure と同じ足す口の文面で、大きさの話をしない
        let text = MovieFailure.notRunning(call: "createVideo(_:)").description
        #expect(text == ImageFailure.notRunning(call: "createVideo(_:)").description)
        #expect(!text.contains("pixels"))
    }
}
