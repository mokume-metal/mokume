// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import mokume

/// ウィンドウなしでスケッチを走らせる口 `HeadlessRun` (ADR-0048 決定 3・#3870)。GPU を要する。
///
/// 確かめの半分は、`HostOnlyFile.swift` が `import MokumeHost` だけで組めることである。ここは組めた結果、
/// 進める・読む・注入するが働き、**後始末を書かなくても差込口が閉じる**ことを見る。
@Suite(
    "MokumeHost のウィンドウなしの実行",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする"),
    .serialized)
@MainActor
struct HeadlessRunTests {
    @Test("進める・読む・注入する・PNG に書くが、import MokumeHost だけのファイルから働く")
    func advancesReadsAndInjects() throws {
        HostProbeSketch.declared = []
        let reading = try readAroundSpace(HostProbeSketch())
        #expect(reading.frameCount == 3)
        // 再現する時計: 30 fps で 3 枚目の頭は 2/30 秒
        #expect(abs(reading.time - 2.0 / 30) < 1e-4)
        #expect(abs(reading.deltaTime - 1.0 / 30) < 1e-4)
        // 押す前は赤 (作業空間の値)、押した後は青 (表示に変換した値)。作業空間は sRGB の原色を
        // そのまま (1, 0, 0) には持たないので、どちらの成分が勝つかで読む
        let red = reading.before[16, 16]
        #expect(red.premultipliedRed > red.premultipliedBlue + 0.5, "押す前の絵が赤でない: \(red)")
        let blue = reading.after[16, 16]
        #expect(Int(blue.blue) > Int(blue.red) + 128, "押した後の絵が青でない: \(blue)")
        #expect(reading.pngBytes > 0)
    }

    /// 読み出した画素は、外のモジュールが main の外で読める (#4098)。組めることが確かめの半分で
    /// (`HostOnlyFile.swift` の `readOffMain(_:)`)、ここは読んだ値が main で読んだものと同じことを見る。
    @Test("読み出した画素は、外のモジュールが main の外で読め、main で読んだ値と同じ")
    func pixelsReadOffMainMatchMain() async throws {
        HostProbeSketch.declared = []
        let pixels = try readAroundSpace(HostProbeSketch()).before
        let offMain = await readOffMain(pixels)
        #expect(
            offMain
                == OffMainPixelReading(
                    width: pixels.width, height: pixels.height, componentCount: pixels.components.count,
                    equalsItself: true))
        #expect(offMain.width == 32 && offMain.componentCount == 32 * 32 * 4)
    }

    @Test("with を抜けたら、閉じる呼び出しを書かなくても差込口が 1 度だけ閉じる")
    func withClosesOnExit() throws {
        let outlet = CountingOutlet()
        HostProbeSketch.declared = [CountingPlugin(outlet: outlet)]
        defer { HostProbeSketch.declared = [] }
        _ = try readAroundSpace(HostProbeSketch())
        #expect(outlet.opened == 1)
        #expect(outlet.closed == 1)
    }

    @Test("with の外へ持ち出した参照が残っていても、抜けたときに閉じ、参照を手放しても 2 度は閉じない")
    func withClosesEvenIfEscaped() throws {
        let outlet = CountingOutlet()
        HostProbeSketch.declared = [CountingPlugin(outlet: outlet)]
        defer { HostProbeSketch.declared = [] }
        var escaped: AnyObject? = try escapeFromWith(HostProbeSketch())
        #expect(outlet.closed == 1)
        escaped = nil
        #expect(escaped == nil)
        #expect(outlet.closed == 1)
    }

    @Test("with の中で投げて抜けても、差込口が閉じる")
    func withClosesWhenBodyThrows() throws {
        let outlet = CountingOutlet()
        HostProbeSketch.declared = [CountingPlugin(outlet: outlet)]
        defer { HostProbeSketch.declared = [] }
        #expect(throws: DeliberateFailure.self) { try throwInside(HostProbeSketch()) }
        #expect(outlet.closed == 1)
    }

    @Test("持ち続けた実行は、参照を手放したら差込口が閉じる")
    func heldRunClosesWhenReleased() throws {
        let outlet = CountingOutlet()
        HostProbeSketch.declared = [CountingPlugin(outlet: outlet)]
        defer { HostProbeSketch.declared = [] }
        let viewer = try HostViewer(HostProbeSketch())
        try viewer.run?.advance()
        #expect(outlet.closed == 0)
        viewer.run = nil
        #expect(outlet.closed == 1)
    }

    // MARK: - 実体は実行の文脈の中で作る (#4183)

    @Test("HeadlessRun(Game()) の Game は実行の文脈の中で作られ、init の中の width が設定の幅になる")
    func theSketchIsMadeInsideTheRun() throws {
        InitReadsWidth.seen = nil
        try advanceInitReadsWidth()
        #expect(InitReadsWidth.seen == 48, "init の中の width が設定の幅でない: \(String(describing: InitReadsWidth.seen))")
    }

    @Test("init が投げたら、組み立ては投げず、最初のフレームが setup() と同じ形の失敗を投げ、draw() を呼ばない")
    func aThrowingInitFailsTheFirstFrame() throws {
        InitThrows.draws = 0
        let failure = try #require(try firstFailureOfInitThrows(), "init が投げたのに、フレームが進んだ")
        #expect(failure.hasPrefix("init() threw, so the sketch did not start: boom in init"), "\(failure)")
        #expect(InitThrows.draws == 0)
    }
}
