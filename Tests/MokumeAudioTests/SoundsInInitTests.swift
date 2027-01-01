// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import MokumeAudio
@testable import MokumeCore

/// `init` で型の側から作った音は、`setup()` で作った音と同じステージに入り、同じに聞こえる (#4417)。GPU を要する。
///
/// 固定の時計で回すので、出力の機材には出さない。
@Suite(
    "init で作った音",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct SoundsInInitTests {
    /// 読むファイル。
    nonisolated(unsafe) static var path = ""

    /// 発振器とファイルを `init` で、エフェクトを `setup()` で作るスケッチ。
    final class InInit: Sketch {
        static var settings: SketchSettings { .size(8, 8) }
        let osc: SinOsc
        let file: SoundFile
        /// `init` の後半で、インスタンスの側から作る音。
        private(set) var late: SinOsc?
        private(set) var filter: LowPass?
        private(set) var heard: [[Float]] = []

        init() throws {
            osc = Self.createSinOsc()
            file = try Self.loadSound(SoundsInInitTests.path)
            late = createSinOsc()
        }

        func setup() {
            let filter = createLowPass()
            filter.process(osc)
            self.filter = filter
            osc.play(440, 0.4)
            file.play()
        }

        func draw() { heard.append([filter?.rms ?? -1, file.rms, file.position]) }
    }

    /// 同じ音を、全部 `setup()` で作るスケッチ。
    final class InSetup: Sketch {
        static var settings: SketchSettings { .size(8, 8) }
        private(set) var osc: SinOsc?
        private(set) var file: SoundFile?
        private(set) var filter: LowPass?
        private(set) var heard: [[Float]] = []

        init() {}

        func setup() throws {
            let osc = createSinOsc()
            let file = try loadSound(SoundsInInitTests.path)
            _ = createSinOsc()
            let filter = createLowPass()
            filter.process(osc)
            osc.play(440, 0.4)
            file.play()
            (self.osc, self.file, self.filter) = (osc, file, filter)
        }

        func draw() { heard.append([filter?.rms ?? -1, file?.rms ?? -1, file?.position ?? -1]) }
    }

    private func run<S: Sketch>(_ make: @autoclosure () throws -> S) throws -> (sketch: S, runtime: SketchRuntime) {
        let runtime = try SketchRuntime(
            sketchType: S.self, making: make, gpu: RenderDevice(), clock: .frameIndex(frameRate: 60),
            persistsParams: false)
        for _ in 0..<6 { try runtime.advance() }
        return (try #require(runtime.sketch as? S), runtime)
    }

    @Test("init・init の後半・setup() で作った音は 1 つのステージに入り、全部 setup() で作ったときと同じ値になる")
    func soundsMadeInInitShareTheStage() throws {
        let url = try writeWAV(chord, sampleRate: 48_000)
        defer { try? FileManager.default.removeItem(at: url) }
        Self.path = url.path
        let early = try run(InInit())
        let sketch = early.sketch
        #expect(sketch.osc.stage.owner === sketch)
        #expect(sketch.late?.stage === sketch.osc.stage)
        #expect(sketch.filter?.stage === sketch.osc.stage)
        #expect(SynthStage.existing(for: sketch) === sketch.osc.stage)

        let late = try run(InSetup())
        #expect(sketch.heard == late.sketch.heard)
        #expect((sketch.heard.last?[0] ?? 0) > 0.01, "エフェクトの出力が無音のまま: \(sketch.heard)")
        #expect((sketch.heard.last?[1] ?? 0) > 0.01, "ファイルの音が無音のまま: \(sketch.heard)")

        #expect(!sketch.osc.stage.isClosed)
        early.runtime.closePlugins()
        late.runtime.closePlugins()
        #expect(sketch.osc.stage.isClosed)
        #expect(!sketch.file.isPlaying)
    }
}
