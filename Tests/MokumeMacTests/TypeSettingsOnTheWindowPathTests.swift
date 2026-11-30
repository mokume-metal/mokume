// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCore
@testable import MokumeMac

/// ウィンドウの経路 (`SketchApplication`) とメニューバーの名乗り (`SketchPresence`) が、設定を型から 1 度だけ読み、
/// その値を持ち回る (#4182)。
///
/// ランタイムの組み立ての入口は `InstanceSettingsTests` が見る。ここはその外側で設定を引く 2 か所 (ウィンドウの題名・
/// 絵を渡すか、名乗りの題名) を見る。どちらも、インスタンスに残した `settings` へ戻すか、型を読み直すと赤になる。
@Suite(
    "ウィンドウの経路と名乗りが読む型の設定",
    .enabled(if: RenderDevice.isAvailable, "ランタイムを組む (Metal の装置が要る)"))
@MainActor
struct TypeSettingsOnTheWindowPathTests {
    /// 以前の書き方を残したスケッチ。型の設定とインスタンスの `settings` で、題名と絵を渡すかが違う。
    private final class LeftBehind: Sketch {
        init() {}
        static var settings: SketchSettings { .size(16, 16, title: "Type") }
        var settings: SketchSettings {
            var settings = SketchSettings.size(16, 16, title: "Instance")
            settings.sharesFrames = false
            return settings
        }
    }

    /// 読むたびに題名が変わる型の設定。何度読まれたかを数える。
    private final class Counting: Sketch {
        init() {}
        static var reads = 0
        static var settings: SketchSettings {
            reads += 1
            return .size(16, 16, title: "read \(reads)")
        }
    }

    @Test("ウィンドウの題名と絵を渡すかは、インスタンスに残した settings ではなく型の設定から採る")
    func theWindowPathUsesTheTypesSettings() throws {
        let application = try SketchApplication(sketch: LeftBehind(), gpu: RenderDevice(), render: nil)
        #expect(application.title == "Type")
        #expect(application.sharesFrames)
    }

    @Test("名乗りの題名は、インスタンスに残した settings ではなく型の設定から採る")
    func thePresenceUsesTheTypesTitle() throws {
        let runtime = try SketchRuntime(sketch: LeftBehind(), gpu: RenderDevice())
        defer { runtime.closePlugins() }
        #expect(SketchPresence(source: runtime).describe(runtime).title == "Type")
    }

    /// **1 つの実行は型の設定を 1 度だけ読む。** ウィンドウの経路が読んだ値をランタイムの組み立てへ渡し、名乗りは
    /// ランタイムが持つ値を読む。読み直すと、題名が「read 2」になるか、読んだ数が増える。
    @Test("ウィンドウの経路は型の設定を 1 度だけ読み、題名・組み立て・名乗りが同じ読みから来る")
    func theWindowPathReadsTheTypeOnce() throws {
        Counting.reads = 0
        let application = try SketchApplication(sketch: Counting(), gpu: RenderDevice(), render: nil)
        #expect(Counting.reads == 1)
        #expect(application.title == "read 1")

        Counting.reads = 0
        let runtime = try SketchRuntime(sketch: Counting(), gpu: RenderDevice())
        defer { runtime.closePlugins() }
        let presence = SketchPresence(source: runtime)
        #expect(presence.describe(runtime).title == "read 1")
        #expect(presence.describe(runtime).title == "read 1")
        #expect(Counting.reads == 1)
    }
}
