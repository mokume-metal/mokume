// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeDiagnostics
import Testing

@testable import MokumeCore

/// 設定は型から読み、`static` を付けずに残したインスタンスの `var settings` には移行を促す (#4182)。
///
/// `Sketch` の `settings` は `static var settings` になった。以前の書き方 (`var settings`) はコンパイルが通り、
/// 読まれないまま型の設定で起動するので、残した値が型の設定と違えば、起動のときに 1 度だけ警告する。
@Suite(
    "型の settings と、インスタンスに残した settings への警告",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct InstanceSettingsTests {
    // MARK: - 以前の書き方

    /// 以前の書き方 (計算型)。`static` を付けていない。
    private final class OldComputed: Sketch {
        var settings: SketchSettings { .size(800, 600) }
        func draw() { background(0) }
    }

    /// 以前の書き方 (格納型の `var`)。
    private final class OldStored: Sketch {
        var settings = SketchSettings(width: 64, height: 48, frameRate: 30)
        func draw() {}
    }

    /// 以前の書き方 (`let`)。
    private final class OldConstant: Sketch {
        let settings = SketchSettings(width: 64, height: 48, title: "Old")
        func draw() {}
    }

    /// 以前の書き方で、既定と同じ値を書いている。起動は書いたとおりになる。
    private final class OldButDefault: Sketch {
        var settings: SketchSettings { SketchSettings() }
        func draw() {}
    }

    // MARK: - いまの書き方

    private final class Moved: Sketch {
        static var settings: SketchSettings { .size(800, 600) }
        func draw() { background(0) }
    }

    private final class MovedStored: Sketch {
        static var settings = SketchSettings(width: 64, height: 48)
        func draw() {}
    }

    private final class Plain: Sketch {
        func draw() {}
    }

    /// 型に移したうえで、同じ値のインスタンスのプロパティも残している。
    private final class MovedAndKeptTheSame: Sketch {
        static var settings: SketchSettings { .size(320, 240) }
        var settings: SketchSettings { .size(320, 240) }
        func draw() {}
    }

    /// 型に移したが、違う値のインスタンスのプロパティが残っている。
    private final class MovedAndKeptAnother: Sketch {
        static var settings: SketchSettings { .size(320, 240) }
        var settings: SketchSettings { .size(800, 600) }
        func draw() {}
    }

    /// 読むたびに大きさが変わる型の設定。インスタンスの `settings` は書いていない。
    private final class Fickle: Sketch {
        static var reads = 0
        static var settings: SketchSettings {
            reads += 1
            return SketchSettings(width: 16 * reads, height: 16)
        }
        func draw() {}
    }

    /// 型の設定の中で、繋がっているディスプレイを読む (全画面の説明の例の形)。
    private final class ChoosesByDisplays: Sketch {
        static var settings: SketchSettings {
            displays.count >= 2 ? .fullScreen(2) : SketchSettings(width: 1280, height: 720)
        }
        func draw() {}
    }

    /// 組み立ての入口は 2 つある (公開の入口と、観測の入口を差し替える検査用の入口)。どちらも型から読み、
    /// どちらも残したインスタンスの `settings` に気付く。
    private func assemble(_ sketch: any Sketch, entry: Int) throws -> SketchRuntime {
        let gpu = try RenderDevice()
        switch entry {
        case 0: return try SketchRuntime(sketch: sketch, gpu: gpu, clock: nil)
        default: return try SketchRuntime(sketch: sketch, gpu: gpu, clock: nil, now: { 0 }, observer: nil)
        }
    }

    /// 組み立てて数枚進める間に、標準エラーへ出た警告。
    private func warningsWhileRunning(_ sketch: any Sketch, entry: Int, frames: Int = 3) throws -> [String] {
        try Diagnostics.$digest.withValue(WarningDigest()) {
            let runtime = try assemble(sketch, entry: entry)
            defer { runtime.closePlugins() }
            for _ in 0..<frames { try runtime.advance() }
            return Diagnostics.takeUnreported()
        }
    }

    // MARK: - 型から読む

    @Test("static var settings に書いた大きさで組み立てる", arguments: [0, 1])
    func theTypesSettingsAssembleTheRun(entry: Int) throws {
        let runtime = try assemble(Moved(), entry: entry)
        defer { runtime.closePlugins() }
        #expect(runtime.target.width == 800)
        #expect(runtime.target.height == 600)

        let stored = try assemble(MovedStored(), entry: entry)
        defer { stored.closePlugins() }
        #expect(stored.target.width == 64)
        #expect(stored.target.height == 48)
    }

    @Test("settings を書かないスケッチは既定の設定で組み立てる", arguments: [0, 1])
    func aSketchWithoutSettingsUsesTheDefaults(entry: Int) throws {
        #expect(Plain.settings == SketchSettings())
        let runtime = try assemble(Plain(), entry: entry)
        defer { runtime.closePlugins() }
        #expect(runtime.target.width == SketchSettings().width)
        #expect(runtime.target.height == SketchSettings().height)
    }

    /// **残した `var settings` は設定として読まない。** 800×600 と書いてあっても、型は何も宣言していないので
    /// 既定の大きさで組み立つ。
    @Test("インスタンスに残した settings は読まず、型の設定 (既定) で組み立てる", arguments: [0, 1])
    func instanceSettingsDoNotAssembleTheRun(entry: Int) throws {
        let runtime = try assemble(OldComputed(), entry: entry)
        defer { runtime.closePlugins() }
        #expect(runtime.target.width == SketchSettings().width)
        #expect(runtime.target.height == SketchSettings().height)
        #expect(runtime.declaredFrameRate == SketchSettings().frameRate)

        // 30 fps と書いた格納型も同じ。時計は既定の 60 fps で刻む
        let stored = try assemble(OldStored(), entry: entry)
        defer { stored.closePlugins() }
        #expect(stored.declaredFrameRate == SketchSettings().frameRate)
    }

    @Test("static var settings の中で displays を読める")
    func theTypesSettingsCanReadTheDisplays() {
        // 画面の読み口を差し込まない検査のプロセスでは一覧は空で、ウィンドウで開く側が選ばれる。
        // 2 枚以上繋がった機械で外枠が差し込んだ後なら、全画面の側になる
        let settings = ChoosesByDisplays.settings
        if ChoosesByDisplays.displays.count >= 2 {
            #expect(settings.fullScreenDisplay == 2)
        } else {
            #expect(settings == SketchSettings(width: 1280, height: 720))
        }
    }

    // MARK: - 残した書き方への警告

    @Test("以前の書き方 (計算型・格納型・let) は、起動のときに 1 度だけ警告する", arguments: [0, 1])
    func instanceSettingsWarnOnceAtLaunch(entry: Int) throws {
        let sketches: [(any Sketch, String)] = [
            (OldComputed(), "OldComputed"), (OldStored(), "OldStored"), (OldConstant(), "OldConstant"),
        ]
        for (sketch, name) in sketches {
            let said = try warningsWhileRunning(sketch, entry: entry).filter { $0.contains("static var settings") }
            #expect(said.count == 1, "\(name): \(said)")
            let message = try #require(said.first, "\(name) で警告が出なかった")
            #expect(message.contains(name), "どのスケッチかを名乗っていない: \(message)")
            #expect(message.contains("var settings"), "残した書き方を名乗っていない: \(message)")
            #expect(message.contains("Change var settings to static var settings"), "移し方を言っていない: \(message)")
        }
    }

    @Test("警告は、言った文面ごとランタイムの控えに残る", arguments: [0, 1])
    func theWarningIsRecordedOnTheRuntime(entry: Int) throws {
        let runtime = try assemble(OldComputed(), entry: entry)
        defer { runtime.closePlugins() }
        // 起動の組み立てで言う。1 枚も進めなくてよい
        let message = try #require(runtime.warnings.message(for: .instanceSettingsIgnored))
        #expect(message.contains("OldComputed"))
    }

    @Test("static に移したスケッチ・settings を書かないスケッチでは警告しない", arguments: [0, 1])
    func movedSketchesSayNothing(entry: Int) throws {
        for sketch: any Sketch in [Moved(), MovedStored(), Plain()] {
            let runtime = try assemble(sketch, entry: entry)
            defer { runtime.closePlugins() }
            try runtime.advance()
            #expect(!runtime.warnings.hasWarned(.instanceSettingsIgnored), "\(type(of: sketch))")
        }
        #expect(try warningsWhileRunning(Moved(), entry: entry).isEmpty)
    }

    /// **比べるのは値。** 残した値が型の設定と同じなら、起動は書いたとおりなので言わない。
    @Test("残した値が型の設定と同じなら警告しない", arguments: [0, 1])
    func theSameValueSaysNothing(entry: Int) throws {
        for sketch: any Sketch in [OldButDefault(), MovedAndKeptTheSame()] {
            let runtime = try assemble(sketch, entry: entry)
            defer { runtime.closePlugins() }
            #expect(!runtime.warnings.hasWarned(.instanceSettingsIgnored), "\(type(of: sketch))")
        }
    }

    @Test("型に移しても、違う値をインスタンスに残していれば警告し、型の設定で組み立てる", arguments: [0, 1])
    func aDifferentLeftoverWarnsEvenAfterMoving(entry: Int) throws {
        let runtime = try assemble(MovedAndKeptAnother(), entry: entry)
        defer { runtime.closePlugins() }
        #expect(runtime.warnings.hasWarned(.instanceSettingsIgnored))
        #expect(runtime.target.width == 320)
        #expect(runtime.target.height == 240)
    }

    /// **型の設定は、比べるために読み直さない。** 読むたびに値が変わる計算型の設定でも、インスタンスの
    /// `settings` を書いていなければ言わない。読むのは組み立ての 1 度だけである。
    @Test("読むたびに値が変わる型の設定は 1 度だけ読まれ、警告しない", arguments: [0, 1])
    func aFickleTypeSettingIsReadOnce(entry: Int) throws {
        Fickle.reads = 0
        let runtime = try assemble(Fickle(), entry: entry)
        defer { runtime.closePlugins() }
        #expect(Fickle.reads == 1)
        #expect(runtime.target.width == 16)
        #expect(!runtime.warnings.hasWarned(.instanceSettingsIgnored))
        // 比較の間だけ差し込んだ値は残さない (以後は型の設定をそのまま読む)
        #expect(InstanceSettings.comparing == nil)
    }
}
