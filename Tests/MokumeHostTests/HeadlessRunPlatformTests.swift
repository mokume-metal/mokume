// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeHost
import Testing

@testable import MokumeCore
@testable import MokumeMac

/// ウィンドウを出さない口も、組む前に画面の一覧とメニューバーの名乗りを差し込む (#3804)。
///
/// MokumeCore は OS の UI 部品を知らないので、差し込まないと `displays` が空になり、全画面を頼むスケッチが
/// 組めず、長く走っても名乗らない。口を空に戻し、差し込む読み手を印の付いた 1 枚の画面に差し替えてから
/// `HeadlessRun` を組み、設定を読む前に差し込まれたことを見る (画面の無い実行環境でも見分けられる)。
@Suite(
    "HeadlessRun が差し込む画面の一覧と名乗り",
    .enabled(if: RenderDevice.isAvailable, "組み立てに Metal の装置が要る"),
    .serialized)
@MainActor
struct HeadlessRunPlatformTests {
    @Test("HeadlessRun を組むと、設定を読む前に画面の一覧と名乗りの係が差し込まれる")
    func headlessRunInstallsThePlatformHooks() throws {
        let reader = Display.screenReader
        let presence = SketchRuntime.makePresence
        let readings = MacPlatform.screenReadings
        defer {
            Display.screenReader = reader
            SketchRuntime.makePresence = presence
            MacPlatform.screenReadings = readings
        }
        Display.screenReader = { [] }
        SketchRuntime.makePresence = { _ in nil }
        let marked = Display.Reading(
            screenID: 42, name: "Marked", frame: CGRect(x: 0, y: 0, width: 100, height: 50),
            visibleFrame: CGRect(x: 0, y: 0, width: 100, height: 50), cameraHousing: 0, scale: 2)
        MacPlatform.screenReadings = { [marked] }

        ReadsDisplays.seenInSettings = nil
        let run = try HeadlessRun(ReadsDisplays())
        _ = run
        #expect(ReadsDisplays.seenInSettings == Display.list(from: [marked]), "設定を読んだ後に差し込んだ")
        let runtime = try SketchRuntime(sketch: ReadsDisplays(), gpu: RenderDevice())
        defer { runtime.closePlugins() }
        #expect(SketchRuntime.makePresence(runtime) is SketchPresence)
    }

    /// 設定の中で画面の一覧を読むスケッチ。**最初の読みだけを控える** — 組み立ては設定を何度か読むので、
    /// 最後の読みを見ると、最初の読みの後に差し込んでも通ってしまう。設定は型に書くので、読んだ一覧も型に控える。
    private final class ReadsDisplays: Sketch {
        init() {}
        static var seenInSettings: [Display]?
        static var settings: SketchSettings {
            if seenInSettings == nil { seenInSettings = displays }
            return SketchSettings(width: 16, height: 16)
        }
    }
}
