// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CoreGraphics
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

    // MARK: - 継いだ型・ジェネリックな型

    /// 設定を宣言しない親。子が書いた設定は要件を満たす実装にならない。
    private class SilentBase: Sketch {
        required init() {}
        func draw() {}
    }

    /// 親が宣言しないまま、子が `static var settings` を書いた。
    private final class ChildOfSilentBase: SilentBase {
        static var settings: SketchSettings { .size(800, 600) }
    }

    /// 親が `class var settings` を宣言し、子が差し替える (説明文が案内する形)。
    private class BaseWithClassSettings: Sketch {
        required init() {}
        class var settings: SketchSettings { .size(320, 240) }
        func draw() {}
    }

    private final class ChildOverridingSettings: BaseWithClassSettings {
        override class var settings: SketchSettings { .size(800, 600) }
    }

    /// ジェネリックな型は格納型の `static` を持てないので、計算型で書く。
    private final class Generic<Element>: Sketch {
        static var settings: SketchSettings { .size(800, 600) }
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

    @Test("ジェネリックなスケッチの static var settings で組み立て、警告しない", arguments: [0, 1])
    func aGenericSketchUsesItsTypesSettings(entry: Int) throws {
        let runtime = try assemble(Generic<Int>(), entry: entry)
        defer { runtime.closePlugins() }
        #expect(runtime.target.width == 800)
        #expect(runtime.target.height == 600)
        #expect(!runtime.warnings.hasWarned(.instanceSettingsIgnored))
    }

    /// 親が `class var settings` を宣言していれば、子の `override class var` が読まれる。**親が宣言しないまま子が書いた
    /// 設定は読まれず、警告も出ない** (要件を満たすのは親の適合の既定の実装なので、実行時に見分けられない)。
    /// 説明文 (`Sketch.settings`・ADR-0051・移行の断片) はこの制約を書き、親に `class var` を置く形を案内する。
    @Test("継いだ型は、親が class var で宣言した設定だけを差し替えられる", arguments: [0, 1])
    func subclassesOverrideOnlyWhatTheParentDeclares(entry: Int) throws {
        let overriding = try assemble(ChildOverridingSettings(), entry: entry)
        defer { overriding.closePlugins() }
        #expect(overriding.target.width == 800)
        #expect(overriding.target.height == 600)

        let silent = try assemble(ChildOfSilentBase(), entry: entry)
        defer { silent.closePlugins() }
        #expect(silent.target.width == SketchSettings().width)
        #expect(!silent.warnings.hasWarned(.instanceSettingsIgnored))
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

    /// 画面の読み口へ差し込む読み。番号は並びの順に 1 から振られる。
    private static func readings(_ count: Int) -> [Display.Reading] {
        (0..<count).map { index in
            let frame = CGRect(x: CGFloat(index) * 100, y: 0, width: 100, height: 50)
            return Display.Reading(
                screenID: UInt32(40 + index), name: "Screen \(index + 1)", frame: frame,
                visibleFrame: frame, cameraHousing: 0, scale: 2)
        }
    }

    /// **型の `displays` は、差し込んだ一覧そのものを返し、スケッチの中の `displays` と同じ中身である。** 型の設定の中で
    /// 読むと、繋がっている数で開き方が変わる (全画面の説明の例の形)。
    @Test("static var settings の中で読む displays は、差し込んだ一覧とインスタンスの displays と同じ", arguments: [1, 2])
    func theTypesSettingsCanReadTheDisplays(count: Int) {
        let reader = Display.screenReader
        defer { Display.screenReader = reader }
        let readings = Self.readings(count)
        Display.screenReader = { readings }
        let injected = Display.list(from: readings)

        #expect(ChoosesByDisplays.displays == injected)
        #expect(ChoosesByDisplays().displays == injected)
        let settings = ChoosesByDisplays.settings
        if count >= 2 {
            #expect(settings.fullScreenDisplay == 2)
        } else {
            #expect(settings == SketchSettings(width: 1280, height: 720))
        }
    }

    // MARK: - 残した書き方への警告

    /// **「1 度」は 1 つの実行 (ランタイム) につき 1 度。** 何フレーム進めても繰り返さない。プロセスで 1 度ではない
    /// (次の検査)。
    @Test("以前の書き方 (計算型・格納型・let) は、1 つの実行で何フレーム進めても 1 度だけ警告する", arguments: [0, 1])
    func instanceSettingsWarnOnceAtLaunch(entry: Int) throws {
        let sketches: [(any Sketch, String)] = [
            (OldComputed(), "OldComputed"), (OldStored(), "OldStored"), (OldConstant(), "OldConstant"),
        ]
        for (sketch, name) in sketches {
            let said = try warningsWhileRunning(sketch, entry: entry, frames: 5)
                .filter { $0.contains("static var settings") }
            #expect(said.count == 1, "\(name): \(said)")
            let message = try #require(said.first, "\(name) で警告が出なかった")
            #expect(message.contains(name), "どのスケッチかを名乗っていない: \(message)")
            #expect(message.contains("var settings"), "残した書き方を名乗っていない: \(message)")
            #expect(message.contains("Change var settings to static var settings"), "移し方を言っていない: \(message)")
        }
    }

    /// 同じプロセスで同じ型の実行を 2 つ作れば (`SketchView` の作り直し・`HeadlessRun` を 2 つ)、それぞれが 1 度ずつ言う。
    /// 実行ごとに標準エラーを読む利用者と検査に見えるようにするためで、他の 1 度だけの注意と同じ単位である。
    @Test("同じ型の実行を 2 つ作れば、それぞれの実行が 1 度ずつ警告する", arguments: [0, 1])
    func eachRunWarnsOnce(entry: Int) throws {
        let said = try Diagnostics.$digest.withValue(WarningDigest()) {
            for _ in 0..<2 {
                let runtime = try assemble(OldComputed(), entry: entry)
                defer { runtime.closePlugins() }
                for _ in 0..<3 { try runtime.advance() }
            }
            return Diagnostics.takeUnreported().filter { $0.contains("static var settings") }
        }
        #expect(said.count == 2, "\(said)")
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
