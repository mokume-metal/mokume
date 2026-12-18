// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCamera
@testable import MokumeCore

/// 何もしない出どころ。状態だけを始まりに置き、絵は 1 枚も入れない。
final class SilentSource: CaptureSource {
    let initial: SourceState
    private(set) var stopped = 0
    init(_ initial: SourceState) { self.initial = initial }
    func start(into input: ExternalInput<VideoFrame>) { input.setState(initial) }
    func pump(into input: ExternalInput<VideoFrame>) {}
    func stop() { stopped += 1 }
}

/// `setup()` と `draw()` で、検査が渡した手続きを走らせるスケッチ。
final class CaptureSketch: Sketch {
    nonisolated(unsafe) static var onSetup: (CaptureSketch) throws -> Void = { _ in }
    nonisolated(unsafe) static var onDraw: (CaptureSketch) -> Void = { _ in }
    init() {}
    static var settings: SketchSettings { SketchSettings(width: 8, height: 8) }
    func setup() throws { try Self.onSetup(self) }
    func draw() {
        background(0, 0, 0)
        Self.onDraw(self)
    }
}

/// 1 色で埋めた 4x4。
private func solid(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> DisplayImage {
    DisplayImage(
        width: 4, height: 4,
        bytes: Array(repeating: [red, green, blue, 255], count: 16).flatMap { $0 })
}

/// カメラの入り口 (#1977)。走っているスケッチの中で回すので GPU を要する。
@Suite(
    "カメラの入り口",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct CaptureTests {
    private func run(
        frames: Int, setup: @escaping (CaptureSketch) throws -> Void,
        draw: @escaping (CaptureSketch) -> Void = { _ in }
    ) throws -> SketchRuntime {
        CaptureSketch.onSetup = setup
        CaptureSketch.onDraw = draw
        let runtime = try SketchRuntime(sketch: CaptureSketch(), gpu: try RenderDevice())
        for _ in 0..<frames { try runtime.advance() }
        return runtime
    }

    /// 注入の道 (ADR-0028 決定 6)。同じ列からは同じ絵が同じフレームに出る (決定 7)。
    @Test("記録した列が、フレームごとに 1 枚ずつ順に image へ入る")
    func framesArriveInOrder() throws {
        var camera: Capture?
        var seen: [Float] = []
        var arrivals: [Int?] = []
        let runtime = try run(
            frames: 4,
            setup: { sketch in
                camera = try sketch.createCapture(frames: [solid(255, 0, 0), solid(0, 0, 255)])
            },
            draw: { sketch in
                guard let camera else { return }
                #expect(camera.isNewFrame)
                seen.append(camera.image.get(0, 0).premultipliedRed)
                arrivals.append(camera.lastArrival?.frame)
            })
        // 赤 → 青 → 赤 → 青 (線形の値で赤は 1、青の赤成分は 0)
        #expect(seen == [1, 0, 1, 0])
        // 届いた絵は、取り出したフレームに割り当てられる
        #expect(arrivals == [1, 2, 3, 4])
        #expect(camera?.state == .running)
        #expect(camera?.report?.name == "camera (frames)")
        runtime.closePlugins()
        #expect(camera?.state == .stopped)
    }

    @Test("同じ列を 2 度回すと、同じフレームに同じ絵が出る")
    func sameFramesSameResult() throws {
        func record() throws -> [Float] {
            var camera: Capture?
            var seen: [Float] = []
            let runtime = try run(
                frames: 5,
                setup: { camera = try $0.createCapture(frames: [solid(255, 0, 0), solid(0, 255, 0), solid(0, 0, 255)]) },
                draw: { _ in seen.append(camera?.image.get(0, 0).premultipliedGreen ?? -1) })
            runtime.closePlugins()
            return seen
        }
        #expect(try record() == record())
    }

    @Test("列が空なら作れない")
    func emptyFramesThrow() throws {
        var failure: (any Error)?
        let runtime = try run(frames: 1, setup: { sketch in
            do { _ = try sketch.createCapture(frames: []) } catch { failure = error }
        })
        #expect(failure is ImageFailure)
        runtime.closePlugins()
    }

    @Test("stop() で閉じ、以後は絵が変わらない")
    func stopCloses() throws {
        var camera: Capture?
        var seen: [Float] = []
        let runtime = try run(
            frames: 4,
            setup: { camera = try $0.createCapture(frames: [solid(255, 0, 0), solid(0, 0, 255)]) },
            draw: { sketch in
                seen.append(camera?.image.get(0, 0).premultipliedRed ?? -1)
                if sketch.frameCount == 2 { camera?.stop() }
            })
        // 3 と 4 では供給されないので、2 の青のまま
        #expect(seen == [1, 0, 0, 0])
        #expect(camera?.state == .stopped)
        runtime.closePlugins()
    }

    @Test("外して足し直したカメラの入り口は、外す前に届いて読まれなかった絵を、足し直した最初のフレームに出さない (#3122)")
    func reattachedCaptureDoesNotShowThePictureThatWaitedBeforeDetach() throws {
        var camera: Capture?
        var seen: [(new: Bool, red: Float)] = []
        let runtime = try run(
            frames: 4,
            setup: { sketch in
                let made = Capture(
                    image: try sketch.createImage(4, 4), device: nil, name: "camera",
                    source: SilentSource(.running), owner: sketch)
                sketch.attach(made)
                camera = made
            },
            draw: { sketch in
                guard let camera else { return }
                switch sketch.frameCount {
                case 1:
                    // 届いたが、まだ読まれていない赤い絵を残したまま外す
                    camera.input.send(.converted(solid(255, 0, 0)))
                    sketch.detach(camera)
                case 2:
                    sketch.attach(camera)
                default:
                    seen.append((camera.isNewFrame, camera.image.get(0, 0).premultipliedRed))
                }
            })
        #expect(seen.count == 2)
        #expect(seen.allSatisfy { !$0.new && $0.red == 0 }, "外す前の絵が出た: \(seen)")
        runtime.closePlugins()
    }

    @Test("外して足し直した記録のカメラは、外さずに回したときと同じ絵を、足し直した後のフレームで受け取る (時刻どおり・#3152)")
    func reattachedRecordedCameraKeepsTheTimeline() throws {
        // 要素ごとに違う絵 (赤の値)。6 枚で、10 フレームまで回すと最後まで行って最初に戻る
        let frames = (0..<6).map { solid(UInt8(40 * ($0 + 1)), 0, 0) }
        func record(leaveAt: Int?, returnAt: Int?) throws -> [Float] {
            var camera: Capture?
            var seen: [Float] = []
            let runtime = try run(
                frames: 10,
                setup: { camera = try $0.createCapture(frames: frames) },
                draw: { sketch in
                    guard let camera else { return }
                    if sketch.frameCount == leaveAt { sketch.detach(camera) }
                    if sketch.frameCount == returnAt { sketch.attach(camera) }
                    seen.append(camera.image.get(0, 0).premultipliedRed)
                })
            runtime.closePlugins()
            return seen
        }
        let straight = try record(leaveAt: nil, returnAt: nil)
        let reattached = try record(leaveAt: 2, returnAt: 4)
        #expect(Set(straight).count == 6, "絵が要素ごとに違う: \(straight)")
        // 外していた間 (3・4 フレーム目) は外す前の絵のまま、足し直した後 (5 フレーム目から) は外さない実行と同じ絵
        #expect(reattached[2] == reattached[1] && reattached[3] == reattached[1])
        #expect(Array(reattached[4...]) == Array(straight[4...]), "\(reattached)")
    }

    /// 足し直した後の 2 フレーム (3・4 フレーム目) の `(state, isNewFrame)`。1 フレーム目に `leave` で外し、2 フレーム目に
    /// 足し直す。記録した絵は毎フレーム届く。
    private func afterReattach(
        leaving leave: @escaping (CaptureSketch, Capture) -> Void
    ) throws -> [(state: SourceState, new: Bool)] {
        var camera: Capture?
        var seen: [(state: SourceState, new: Bool)] = []
        let runtime = try run(
            frames: 4,
            setup: { camera = try $0.createCapture(frames: [solid(255, 0, 0)]) },
            draw: { sketch in
                guard let camera else { return }
                switch sketch.frameCount {
                case 1: leave(sketch, camera)
                case 2: sketch.attach(camera)
                default: seen.append((camera.state, camera.isNewFrame))
                }
            })
        runtime.closePlugins()
        return seen
    }

    @Test("ランタイムが外しただけのカメラの入り口は、足し直せばまた受け取る。利用者が stop() したものは、足し直しても受け取らない (#3122)")
    func userStopSticksButRuntimeDetachDoesNot() throws {
        let detached = try afterReattach { sketch, camera in sketch.detach(camera) }
        #expect(detached.count == 2)
        #expect(detached.allSatisfy { $0.state == .running && $0.new }, "\(detached)")

        let stopped = try afterReattach { _, camera in camera.stop() }
        #expect(stopped.count == 2)
        #expect(stopped.allSatisfy { $0.state == .stopped && !$0.new }, "足し直しても戻らない: \(stopped)")
    }

    @Test("実行の外・足していない入り口への stop() は何も止めず、利用者が止めた印も立てない (#3122)")
    func stopOutsideTheRunDoesNotStick() throws {
        var camera: Capture?
        let runtime = try run(
            frames: 1,
            setup: { sketch in
                // 足さずに持つ。走っている最中に呼んだ `stop()` も、並びに居ないので何も外さず、印を立てない
                camera = Capture(
                    image: try sketch.createImage(4, 4), device: nil, name: "camera",
                    source: SilentSource(.running), owner: sketch)
                camera?.stop()
            })
        let loose = try #require(camera)
        let log = OutsideRun()
        OutsideRun.$current.withValue(log) { loose.stop() }
        #expect(log.message(for: "Capture.stop()") != nil, "外で呼ぶと警告する: \(log.messages)")

        // 印が立っていなければ、開けば受け始める
        try loose.open()
        #expect(loose.state == .running)
        runtime.closePlugins()
    }

    // MARK: - 鏡像 (#2453)

    /// 左半分が赤、右半分が青の 4x4。
    private func halves() -> DisplayImage {
        var bytes: [UInt8] = []
        for _ in 0..<4 {
            for x in 0..<4 { bytes += x < 2 ? [255, 0, 0, 255] : [0, 0, 255, 255] }
        }
        return DisplayImage(width: 4, height: 4, bytes: bytes)
    }

    @Test("mirrored: true で、左半分が赤の絵が右半分に赤く読める (左右が入れ替わる)")
    func mirroredSwapsLeftAndRight() throws {
        var camera: Capture?
        var reds: [Float] = []
        let runtime = try run(
            frames: 1,
            setup: { camera = try $0.createCapture(frames: [halves()], mirrored: true) },
            draw: { _ in
                guard let camera else { return }
                reds = (0..<4).map { camera.image.get($0, 1).premultipliedRed }
            })
        // 左の 2 列が青 (赤成分 0)、右の 2 列が赤 (赤成分 1)
        #expect(reds == [0, 0, 1, 1])
        runtime.closePlugins()
    }

    @Test("既定 (mirrored: false) は左右を入れ替えない。1 列ごとに違う値で、完全な左右反転であること")
    func notMirroredByDefaultAndMirroringIsAnExactReflection() throws {
        // 1 列ごとに赤の強さが違う絵: 左から 0・85・170・255
        var bytes: [UInt8] = []
        for _ in 0..<2 {
            for x in 0..<4 { bytes += [UInt8(x * 85), UInt8(10 + x), 0, 255] }
        }
        let ramp = DisplayImage(width: 4, height: 2, bytes: bytes)
        func readRed(mirrored: Bool?) throws -> [Float] {
            var camera: Capture?
            var reds: [Float] = []
            let runtime = try run(
                frames: 1,
                setup: {
                    camera =
                        if let mirrored { try $0.createCapture(frames: [ramp], mirrored: mirrored) }
                        else { try $0.createCapture(frames: [ramp]) }
                },
                draw: { _ in reds = (0..<4).map { camera?.image.get($0, 0).premultipliedRed ?? -1 } })
            runtime.closePlugins()
            return reds
        }
        let plain = try readRed(mirrored: nil)
        #expect(try readRed(mirrored: false) == plain)
        #expect(plain == plain.sorted(), "左から右へ強くなる")
        #expect(plain[0] < plain[3])
        #expect(try readRed(mirrored: true) == plain.reversed())
    }

    @Test("鏡像でも、同じ列を回せば同じフレームに同じ絵が出る (決定性)")
    func mirroredFramesAreDeterministic() throws {
        func record() throws -> [Float] {
            var camera: Capture?
            var seen: [Float] = []
            let runtime = try run(
                frames: 4,
                setup: { camera = try $0.createCapture(frames: [halves(), solid(0, 255, 0)], mirrored: true) },
                draw: { _ in seen.append(camera?.image.get(3, 0).premultipliedRed ?? -1) })
            runtime.closePlugins()
            return seen
        }
        let first = try record()
        // 鏡像で右端が赤になる絵と、赤を含まない絵が交互に出る
        #expect(first == [1, 0, 1, 0])
        #expect(try record() == first)
    }

    // MARK: - 来ないときの知らせ

    /// 時計と知らせを差し替えた入り口を、`setup()` で足す。
    private func stuck(
        _ state: SourceState, clock: @escaping () -> Double, notices: @escaping (String) -> Void
    ) -> (CaptureSketch) throws -> Void {
        { sketch in
            let capture = Capture(
                image: try sketch.createImage(4, 4), device: nil, name: "camera",
                source: SilentSource(state), owner: sketch, now: clock, warn: notices)
            sketch.attach(capture)
        }
    }

    @Test("許可を待ったまま 3 秒経っても来なければ、どのアプリの許可かを 1 度だけ言う")
    func waitingTooLongIsNoticedOnce() throws {
        var now = 0.0
        var notices: [String] = []
        let runtime = try run(
            frames: 5, setup: stuck(.waitingForPermission, clock: { now }, notices: { notices.append($0) }),
            draw: { sketch in now = Double(sketch.frameCount) * 1.5 })
        // 開いたのは 0 秒。1.5・3.0 秒目の供給はまだ (3.0 は draw の後に進む)、4.5 秒目で言う
        #expect(notices.count == 1)
        #expect(notices.first?.contains("System Settings > Privacy & Security > Camera") == true)
        runtime.closePlugins()
    }

    @Test("3 秒経つ前には言わない")
    func waitingBrieflyIsQuiet() throws {
        var notices: [String] = []
        let runtime = try run(
            frames: 5, setup: stuck(.waitingForPermission, clock: { 2.9 }, notices: { notices.append($0) }))
        #expect(notices.isEmpty)
        runtime.closePlugins()
    }

    @Test("拒まれていれば、すぐに 1 度だけ言う")
    func deniedIsNoticedOnce() throws {
        var notices: [String] = []
        let runtime = try run(
            frames: 3, setup: stuck(.denied, clock: { 0 }, notices: { notices.append($0) }))
        #expect(notices.count == 1)
        #expect(notices.first?.contains("denied") == true)
        runtime.closePlugins()
    }
}

/// 許可を問われるアプリの名指し。GPU は要らない。
@Suite("許可を問われるアプリ")
struct ResponsibleAppTests {
    @Test("束ねた .app ならそれ自身、端末からなら起動したアプリ、それも無ければ端末の名前")
    func namesTheAppThatIsAsked() {
        #expect(Capture.responsibleApp(bundle: "org.example.sketch", environment: [:]) == "org.example.sketch")
        #expect(
            Capture.responsibleApp(
                bundle: nil,
                environment: ["__CFBundleIdentifier": "com.apple.Terminal", "TERM_PROGRAM": "Apple_Terminal"])
                == "com.apple.Terminal")
        #expect(Capture.responsibleApp(bundle: nil, environment: ["TERM_PROGRAM": "vscode"]) == "vscode")
        #expect(Capture.responsibleApp(bundle: nil, environment: [:]) == "the app that started this sketch")
    }
}
