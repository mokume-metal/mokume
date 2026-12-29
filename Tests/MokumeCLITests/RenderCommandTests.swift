// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing
import mokume

@testable import MokumeCLI

/// 固定の fps で動きを書き出す口 (`render`・[#1282])。
///
/// **ビルドの前に止まるべきものは、ビルドの前に止まる。** 引数の誤りを数分のビルドの後で
/// 知らせると、直して打ち直すたびにまたビルドを待つことになる。子がウィンドウを開かずに書き出す
/// ことは `SketchApplicationRenderTests` (MokumeMacTests) が本物の GPU で見る。
///
/// [#1282]: https://github.com/mokume-metal/mokume/issues/1282
@Suite("固定の fps で書き出す口", .signalStateKept)
struct RenderCommandTests {
    /// `--out` の相対パスを解く基準 (打った場所)。
    private static let typedFrom = URL(fileURLWithPath: "/tmp/typed-here", isDirectory: true)

    private func parse(_ arguments: [String]) throws(CommandFailure) -> RenderCommand.Options {
        try RenderCommand.parse(arguments, currentDirectory: Self.typedFrom)
    }

    /// 使い方の誤りとして止まったか。**文面に `needle` を含むこと**まで見る — 止まっても、
    /// 何を直せばよいかが書かれていなければ打ち直せない。
    private func expectUsage(
        _ arguments: [String], mentioning needle: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        expectUsage(arguments, mentioningAll: [needle], sourceLocation: sourceLocation)
    }

    /// 上と同じで、文面に `needles` を**全部**含むことまで見る。
    ///
    /// - Parameter typedFrom: 打った場所。
    private func expectUsage(
        _ arguments: [String], mentioningAll needles: [String],
        typedFrom: URL = RenderCommandTests.typedFrom,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        do {
            _ = try RenderCommand.parse(arguments, currentDirectory: typedFrom)
            Issue.record(
                "止まらなかった: 打った場所 \(typedFrom.path) で \(arguments)",
                sourceLocation: sourceLocation)
        } catch {
            guard case .usage(let text) = error else {
                Issue.record("使い方の誤りではない: \(error)", sourceLocation: sourceLocation)
                return
            }
            for needle in needles {
                #expect(
                    text.contains(needle), "文面に \(needle) が無い: \(text)",
                    sourceLocation: sourceLocation)
            }
        }
    }

    /// `--out` の形が断られたか。**文面の肝まで見る** — `--out` の名と、打った綴りと、番号の
    /// 場所がファイル名に要ること。`--out` とだけ言われても、`take#1/` の何が悪いのかは
    /// 分からない。
    private func expectOutRefused(
        _ out: String, typedFrom: URL = RenderCommandTests.typedFrom,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        expectUsage(
            ["--fps", "10", "--seconds", "0.5", "--out", out],
            mentioningAll: ["--out", "in the file name", ": \(out)"], typedFrom: typedFrom,
            sourceLocation: sourceLocation)
    }

    // MARK: - 倍率 ([#2441])

    /// `--scale N` (座標は変えず、出す画素を縦横 N 倍にする)。ビルドの前に解く。
    ///
    /// [#2441]: https://github.com/mokume-metal/mokume/issues/2441
    @Test("--scale は頼みに載り、書かなければ 1")
    func scaleReachesTheRequest() throws {
        let base = ["--fps", "30", "--seconds", "1", "--out", "out/f-####.png"]
        #expect(try parse(base).request.scale == 1)
        #expect(try parse(base + ["--scale", "2"]).request.scale == 2)
        #expect(try parse(base + ["--scale", "1"]).request == (try parse(base)).request)
        #expect(try parse(["--scale", "4"] + base).request.scale == 4)
        #expect(try parse(base + ["--scale", "16384"]).request.scale == 16384)
    }

    @Test(
        "--scale は 1 以上の整数だけ。0・負・小数・数でない・上限越えは、ビルドの前に使い方の誤りとして断る",
        arguments: ["0", "-1", "1.5", "2.0", "two", "", "16385", "99999999999999999999"])
    func badScalesAreRefusedBeforeTheBuild(_ value: String) {
        expectUsage(
            ["--fps", "30", "--seconds", "1", "--out", "out/f-####.png", "--scale", value],
            mentioningAll: ["--scale"])
    }

    @Test("--scale に値が無いと、何を書けばよいかを名乗って断る")
    func scaleNeedsAValue() {
        expectUsage(
            ["--fps", "30", "--seconds", "1", "--out", "out/f-####.png", "--scale"],
            mentioningAll: ["--scale", "whole number"])
    }

    @Test("倍率を掛けた書き出しの 1 行は、倍率を名乗る。1 倍は変わらない")
    func reportNamesTheScale() throws {
        let scaled = try #require(RenderRequest(frameRate: 30, frameCount: 4, scale: 2, destination: "/tmp/f-###.png"))
        #expect(RenderCommand.report(scaled).contains("2×"))
        let plain = try #require(RenderRequest(frameRate: 30, frameCount: 4, destination: "/tmp/f-###.png"))
        #expect(RenderCommand.report(plain) == "Wrote 4 frames at 30 fps to /tmp/f-###.png")
    }

    // MARK: - ファイル名の長さ ([#2774])

    /// `--out` のファイル名の長さを、ビルドの前に断る。FS には書かず `parse` を直に呼ぶ。
    /// 線は静止画 247・動画 255 (APFS の実測)。
    ///
    /// [#2774]: https://github.com/mokume-metal/mokume/issues/2774
    private func outName(_ length: Int, ending suffix: String) -> String {
        "out/" + String(repeating: "a", count: length - suffix.utf16.count) + suffix
    }

    @Test("連番のファイル名が作れない長さなら、長さと使える長さを名乗ってビルドの前に止まる")
    func aTooLongSeriesNameStopsBeforeTheBuild() throws {
        // 線ちょうど (247) は通る — 成功していた名前を失わない
        _ = try parse(["--fps", "10", "--seconds", "0.5", "--out", outName(247, ending: "-####.png")])
        // 248 は止まる。長さ・上限・名前が文面に載る
        let out = outName(248, ending: "-####.png")
        expectUsage(
            ["--fps", "10", "--seconds", "0.5", "--out", out],
            mentioningAll: ["--out", "248", "247", String(repeating: "a", count: 239) + "-0004.png"])
    }

    /// 0 枚目は 247 で書けるが、番号が桁に伸びる枚から 248 になる。`--fps × --seconds` から最後の枚が
    /// 分かるので、始める前に見つける。
    @Test("番号が桁に収まらず伸びた後の名前も、ビルドの前に見る")
    func aSeriesThatGrowsPastTheLineStopsBeforeTheBuild() throws {
        let out = outName(247, ending: "-##.png")
        // 96 枚 (番号 95 まで) は 2 桁に収まる
        _ = try parse(["--fps", "60", "--seconds", "1.6", "--out", out])
        // 120 枚は番号 100 から 3 桁になり、最後の枚 (番号 119) の名前が 248
        expectUsage(
            ["--fps", "60", "--seconds", "2", "--out", out],
            mentioningAll: ["--out", "frame number 119", "248", "247"])
    }

    /// 作るディレクトリの部品 1 つが 255 を越えると、`createDirectory` が子の中で落ちる。ビルドの前に止める。
    @Test("作るディレクトリの部品が長すぎる --out も、ビルドの前に止まる")
    func aTooLongDirectoryStopsBeforeTheBuild() throws {
        let fits = String(repeating: "d", count: 255)
        _ = try parse(["--fps", "10", "--seconds", "0.5", "--out", "\(fits)/f-####.png"])
        let over = String(repeating: "d", count: 256)
        expectUsage(
            ["--fps", "10", "--seconds", "0.5", "--out", "\(over)/f-####.png"],
            mentioningAll: ["--out", "directory name", "256", "255"])
        expectUsage(
            ["--fps", "10", "--seconds", "1", "--out", "a/\(over)/take.mov"],
            mentioningAll: ["--out", "directory name", "256"])
    }

    @Test("動画のファイル名は 255 まで通り、256 から止まる")
    func aMovieNameIsCheckedAgainstTheFileSystemLimit() throws {
        _ = try parse(["--fps", "10", "--seconds", "1", "--out", outName(255, ending: ".mov")])
        expectUsage(
            ["--fps", "10", "--seconds", "1", "--out", outName(256, ending: ".mov")],
            mentioningAll: ["--out", "256", "255"])
    }

    // MARK: - 配る形 (GIF・MP4・#2440)

    @Test("--out は .gif と .mp4 を受け、枚数と刻みは --fps と --seconds のとおりになる")
    func distributionFormsAreAccepted() throws {
        let gif = try parse(["--fps", "25", "--seconds", "4", "--out", "loop.gif"])
        #expect(gif.request.frameCount == 100 && gif.request.frameRate == 25)
        #expect(gif.request.destination == "/tmp/typed-here/loop.gif")
        let mp4 = try parse(["--fps", "60", "--seconds", "4", "--out", "loop.mp4"])
        #expect(mp4.request.frameCount == 240 && mp4.request.frameRate == 60)
        // 番号の場所を持たない GIF は、従来どおりアニメーション GIF。番号の場所を持つ `out/f-####.gif` は
        // PNG の連番なので断る (#3961・`aSeriesNotEndingInPNGStops`)
        let movie = try parse(["--fps", "10", "--seconds", "1", "--out", "out/movie.gif"])
        #expect(movie.request.destination == "/tmp/typed-here/out/movie.gif")
    }

    /// **連番は PNG の絵を書くので、`.png` で終わらない連番はビルドの前に断る** ([#3961])。断らないと、PNG の中身が
    /// `.jpg`・`.gif` の名前で並ぶ (子の警告 1 行はビルドの後にしか出ない)。文面は `.png` の名前を名指し、`.gif` なら
    /// 番号を付けないアニメーション GIF の名前も案内する。
    ///
    /// [#3961]: https://github.com/mokume-metal/mokume/issues/3961
    @Test(
        ".png で終わらない連番は、.png の名前を案内してビルドの前に止まる",
        arguments: [
            ("out/f-####.jpg", "out/f-####.png"), ("out/f-####.tif", "out/f-####.png"),
            ("out/f-####.gif", "out/f-####.png"), ("f-##.mp4", "f-##.png"), ("out/f-####", "out/f-####.png"),
            ("out/f-####.JPG", "out/f-####.png"), ("out/f-####.", "out/f-####.png"),
        ])
    func aSeriesNotEndingInPNGStops(out: String, suggested: String) {
        expectUsage(
            ["--fps", "10", "--seconds", "1", "--out", out], mentioningAll: ["--out", "PNG", suggested, ": \(out)"])
    }

    @Test("番号の場所を持つ .gif には、アニメーション GIF なら番号の無い名前にすることも案内する")
    func aGIFSeriesPointsToAnAnimatedGIF() {
        expectUsage(
            ["--fps", "10", "--seconds", "1", "--out", "out/f-####.gif"],
            mentioningAll: ["out/f-####.png", "animated GIF", "out/movie.gif"])
    }

    @Test("番号の場所を持つ .mp4 には、動画なら番号の無い名前にすることも案内する")
    func anMP4SeriesPointsToAMovie() {
        expectUsage(
            ["--fps", "10", "--seconds", "1", "--out", "out/f-####.mp4"],
            mentioningAll: ["out/f-####.png", "For a movie", "out/movie.mp4"])
    }

    @Test(
        ".png・.PNG で終わる連番と、番号の場所を持つ .mov・.MOV (動画) は、従来どおり受ける",
        arguments: ["out/f-####.png", "out/f-####.PNG", "out/f-####.mov", "out/f-####.MOV"])
    func aPNGSeriesIsAccepted(out: String) throws {
        let options = try parse(["--fps", "10", "--seconds", "1", "--out", out])
        #expect(options.request.destination == "/tmp/typed-here/" + out)
    }

    /// **GIF は 1/100 秒の整数倍にならない刻みを、書く前に断る。** 黙って遅延を丸めず、枚を間引かない。
    /// 文面は使える近い fps を名指す。断りを外すと赤になる。
    @Test("GIF で 1/100 秒の整数倍にならない fps は、使える近い fps を名指して止まる")
    func aGIFRateThatIsNotAWholeHundredthStops() {
        expectUsage(
            ["--fps", "60", "--seconds", "4", "--out", "loop.gif"],
            mentioningAll: ["--fps", "60", ".gif", "1/100", "50", "100"])
        expectUsage(
            ["--fps", "30", "--seconds", "4", "--out", "loop.gif"],
            mentioningAll: ["--fps", "30", ".gif", "25", "50"])
        // 割り切れる fps は通る (境目: 100 と 1)
        for fps in ["100", "50", "25", "20", "1"] {
            #expect(throws: Never.self, "fps \(fps)") {
                _ = try parse(["--fps", fps, "--seconds", "2", "--out", "loop.gif"])
            }
        }
        // MP4 は 60 fps を受ける (GIF の規則は MP4 に掛からない)
        #expect(throws: Never.self) {
            _ = try parse(["--fps", "60", "--seconds", "4", "--out", "loop.mp4"])
        }
    }

    @Test("MP4 の刻みの上限は、.mp4 と名乗って止まる")
    func anMP4RateAboveTheTimescaleNamesMP4() {
        expectUsage(
            ["--fps", "90001", "--seconds", "1", "--out", "loop.mp4"],
            mentioningAll: ["--fps", "90000", ".mp4"])
    }

    @Test("--out の綴りの誤りは、.gif と .mp4 も受けると名乗る")
    func aBadOutNamesTheFormsItTakes() {
        expectUsage(
            ["--fps", "10", "--seconds", "1", "--out", "loop.webm"],
            mentioningAll: ["--out", ".gif", ".mp4", ".mov"])
    }

    /// 書き終わりの 1 行: 配る形は、元にする形ではないことを名乗る。元にする形は名乗らない。
    @Test("配る形を書き終えると、画素の一致を約束しないことを名乗り、.mov と連番は名乗らない")
    func theReportNamesWhatADistributionFormDoesNotPromise() throws {
        for out in ["loop.gif", "loop.mp4"] {
            let request = try parse(["--fps", "25", "--seconds", "4", "--out", out]).request
            let report = RenderCommand.report(request)
            #expect(report.contains("Wrote 100 frames at 25 fps"), "\(report)")
            #expect(report.contains(RenderCommand.distributionNotice), "\(report)")
            #expect(report.contains("not promised to give the same pixels"), "\(report)")
            #expect(report.contains(".mov"), "元にする形を案内していない: \(report)")
        }
        for out in ["loop.mov", "out/f-####.png"] {
            let request = try parse(["--fps", "25", "--seconds", "4", "--out", out]).request
            #expect(!RenderCommand.report(request).contains("not promised"), "\(out)")
        }
    }

    // MARK: - 解ける形 (完了条件 1・2)

    @Test("場所・構成・置き場と、fps・秒数・行き先を受け、枚数は fps × 秒数になる")
    func takesEverythingAndCountsTheFrames() throws {
        let options = try parse([
            "Cast", "-c", "release", "--scratch-path", ".build", "--fps", "60", "--seconds",
            "48", "--out", "/tmp/cast.mov",
        ])
        #expect(
            options.invocation
                == Invocation(
                    place: "Cast", configuration: "release", scratchPath: ".build",
                    currentDirectory: Self.typedFrom))
        #expect(options.request.frameRate == 60)
        #expect(options.request.frameCount == 2880)
        #expect(options.request.destination == "/tmp/cast.mov")
    }

    /// **場所・置き場・行き先は、どれも打った場所から解く** (#2320・#2323 の判断・案 A)。
    /// 置き場だけがスケッチの場所から解かれていたので、`plain/` で
    /// `render ../probe --scratch-path sp --out o.mov` と打つと、書いたものは `plain/o.mov`
    /// なのに組み立ての置き場は `probe/sp` になっていた。
    @Test("場所・置き場・行き先は、どれも打った場所から解く")
    func everyPathIsResolvedFromWhereItWasTyped() throws {
        let plain = URL(fileURLWithPath: "/work/plain", isDirectory: true)
        let options = try RenderCommand.parse(
            [
                "../probe", "--scratch-path", "sp", "--fps", "10", "--seconds", "0.1", "--out",
                "o.mov",
            ], currentDirectory: plain)
        #expect(try options.invocation.directory.path == "/work/probe")
        #expect(try options.invocation.scratchDirectory?.path == "/work/plain/sp")
        #expect(options.request.destination == "/work/plain/o.mov")
    }

    /// **子の作業ディレクトリはスケッチの場所である。** 相対のまま渡すと、書いたものが
    /// スケッチの中に出来て、打った場所には何も無い。
    @Test("--out の相対パスは、打った場所から解いて絶対パスで渡す")
    func aRelativeOutIsResolvedFromWhereItWasTyped() throws {
        let movie = try parse(["--fps", "30", "--seconds", "2", "--out", "renders/a.mov"])
        #expect(movie.request.destination == "/tmp/typed-here/renders/a.mov")
        let series = try parse(["--fps", "30", "--seconds", "2", "--out", "../f-####.png"])
        #expect(series.request.destination == "/tmp/f-####.png")
    }

    /// 10 進で掛ける。2 進の浮動小数だと `100 × 1.1` が 110 にならず (110.00000000000001)、正しい組まで断る。
    @Test("秒数は小数でも受け、fps × 秒数が整数なら通す")
    func fractionalSecondsThatMakeWholeFramesPass() throws {
        func frames(_ fps: String, _ seconds: String) throws -> Int {
            try parse(["--fps", fps, "--seconds", seconds, "--out", "/a.mov"]).request.frameCount
        }
        #expect(try frames("30", "0.1") == 3)
        #expect(try frames("100", "1.1") == 110)
        #expect(try frames("24", "2.5") == 60)
        // 境目: 1 枚ちょうど
        #expect(try frames("1", "1") == 1)
    }

    // MARK: - ビルドの前に止まる (完了条件 1)

    @Test(
        "--fps・--seconds・--out のどれかが欠けたら、欠けたものを名指して止まる",
        arguments: [
            (["--seconds", "2", "--out", "/a.mov"], "--fps"),
            (["--fps", "30", "--out", "/a.mov"], "--seconds"),
            (["--fps", "30", "--seconds", "2"], "--out"),
        ])
    func aMissingFlagStopsWithItsName(arguments: [String], missing: String) {
        expectUsage(arguments, mentioning: missing)
    }

    /// **枚数は丸めない。** 丸めると、頼んだ長さと書き出した長さが黙って食い違う。
    @Test("fps × 秒数が整数にならない組は、丸めずに止まる")
    func aFractionalFrameCountIsRefused() {
        expectUsage(["--fps", "30", "--seconds", "0.05", "--out", "/a.mov"], mentioning: "1.5")
        expectUsage(
            ["--fps", "60", "--seconds", "0.001", "--out", "/a.mov"],
            mentioning: "not a whole number")
    }

    @Test(
        "fps は 1 以上の整数だけを受ける",
        arguments: ["0", "-30", "29.97", "abc", ""])
    func aBadFrameRateIsRefused(rate: String) {
        expectUsage(["--fps", rate, "--seconds", "2", "--out", "/a.mov"], mentioning: "--fps")
    }

    /// **`.mov` の時刻は 1/90 000 秒で数える** ([#2307])。それより速いと隣の枚が同じ時刻へ
    /// 丸まり、書く係が外れて開けない `.mov` が残っていた (`--fps 100000`)。走らせる前に、
    /// 上限を名乗って止まる。
    ///
    /// [#2307]: https://github.com/mokume-metal/mokume/issues/2307
    @Test("--fps が .mov の刻みを越えたら、上限を名乗ってビルドの前に止まる")
    func aFrameRateBeyondTheMovieTimescaleIsRefused() throws {
        expectUsage(
            ["--fps", "90001", "--seconds", "1", "--out", "/a.mov"],
            mentioningAll: ["--fps", "90000", ": 90001"])
        // 境目: 刻みちょうどは通る。連番は時刻を書かないので、刻みを越えても通る
        #expect(
            try parse(["--fps", "90000", "--seconds", "1", "--out", "/a.mov"]).request.frameRate
                == 90_000)
        #expect(
            try parse(["--fps", "90001", "--seconds", "1", "--out", "/f-####.png"]).request
                .frameRate == 90_001)
    }

    @Test(
        "秒数は 0 より大きい数だけを受ける",
        arguments: ["0", "-1", "abc", "2s", "inf", "nan", "0x10"])
    func aBadLengthIsRefused(seconds: String) {
        expectUsage(["--fps", "30", "--seconds", seconds, "--out", "/a.mov"], mentioning: "--seconds")
    }

    /// 形の規則は撮る係のもの。`.mov` か、番号の入る場所 (`#`) を持つ連番。
    @Test("行き先が動画でも連番でもなければ止まる", arguments: ["/a.png", "/a", "/a.webm"])
    func anUnrecordableOutIsRefused(out: String) {
        expectOutRefused(out)
    }

    /// `.svg` は受けず、黙らずに断る ([#3139])。作品の中の `save("x.svg")` へ案内する。
    ///
    /// [#3139]: https://github.com/mokume-metal/mokume/issues/3139
    @Test("行き先が .svg なら、作品の中の save() へ案内して止まる", arguments: ["/plot.svg", "plot.SVG", "out/plot.svg"])
    func anSVGOutIsRefusedAndPointsToSave(out: String) {
        expectUsage(
            ["--fps", "30", "--seconds", "1", "--out", out], mentioningAll: ["--out", ".svg", "save(", "draw()"])
    }

    /// **打った場所の名前の `#` は番号の場所ではない** ([#2313])。`--out` は打った場所から
    /// 絶対パスにしてから形を見るので、パス全体から `#` を探すと、`#` の無い `still.png` まで
    /// 連番として受け、断られずに 0 で終わる。書いたものは隣の `take01/`… にできる。
    ///
    /// [#2313]: https://github.com/mokume-metal/mokume/issues/2313
    @Test("打った場所の名前に # があっても、ファイル名に # の無い --out は止まる")
    func aHashInWhereItWasTypedDoesNotMakeASeries() throws {
        let typedFrom = URL(fileURLWithPath: "/tmp/take#1", isDirectory: true)
        expectOutRefused("still.png", typedFrom: typedFrom)

        // 同じ場所でも、ファイル名に `#` があれば連番として受け、置き場はそのまま
        let series = try RenderCommand.parse(
            ["--fps", "10", "--seconds", "0.5", "--out", "f-##.png"], currentDirectory: typedFrom)
        #expect(series.request.destination == "/tmp/take#1/f-##.png")
    }

    /// **形は打った綴りで見る** ([#2313] の反証)。絶対パスにすると末尾の `/` と `.`・`..` が
    /// 消え、番号の場所を探す最後の部品が打った綴りと変わる。`take#1/` (フォルダを指した
    /// つもり) が `<打った場所>/take#1` になり、`take#1` の `#` を番号にして、拡張子の無い
    /// `take01`・`take11`… を打った場所に並べて 0 で終わっていた。書く API の側
    /// (`beginRecord("take#1/")`) は断るので、同じ綴りで道具とスケッチの判定が食い違っていた。
    ///
    /// 打った場所は `#` の無い所にする (打った場所の `#` は上の検査が見る)。
    ///
    /// [#2313]: https://github.com/mokume-metal/mokume/issues/2313
    @Test(
        "--out がフォルダを指す綴り (末尾の /・. ・..) なら、名前に # や .mov があっても止まる",
        arguments: ["take#1/", "out-##/", "dir/", "motion.mov/", "take#1/.", "f-##.png/.."])
    func anOutThatNamesAFolderIsRefused(out: String) {
        expectOutRefused(out)
    }

    /// **`run` / `watch` の選択肢はそのまま効き、知らない選択肢は断る** (``Invocation`` と同じ規律)。
    @Test("知らない選択肢は、場所にせずに止まる")
    func anUnknownOptionIsRefused() {
        expectUsage(["--fps", "30", "--seconds", "2", "--out", "/a.mov", "-o", "x"], mentioning: "-o")
    }

    /// **構成の値も、組み立ての前に検める** ([#2316](https://github.com/mokume-metal/mokume/issues/2316))。
    /// 検めずに道具立てへ渡すと、組み立てを始めてから「Package.swift に実行ファイルが無い」と
    /// 名乗っていた。
    @Test("構成は debug / release だけを受け、それ以外は受け付ける値を名指して止まる")
    func anUnknownConfigurationIsRefused() throws {
        for configuration in ["bogus", "Release", "DEBUG"] {
            expectUsage(
                ["-c", configuration, "--fps", "10", "--seconds", "0.1", "--out", "/c.mov"],
                mentioningAll: ["debug", "release", ": \(configuration)"])
        }
        for configuration in ["debug", "release"] {
            let options = try parse(
                ["-c", configuration, "--fps", "10", "--seconds", "0.1", "--out", "/c.mov"])
            #expect(options.invocation.configuration == configuration)
        }
    }

    /// 解いた後にパッケージを探すので、`Package.swift` の無い場所でも使い方の誤りが先に出る。
    @Test("引数の誤りは、スケッチを探す前 (ビルドの前) に止まる")
    func argumentErrorsComeBeforeTheBuild() throws {
        let empty = try TestScratch.directory("mokume-render-empty")
        defer { try? FileManager.default.removeItem(at: empty) }

        let refused = #expect(throws: CommandFailure.self) {
            try RenderCommand.run([empty.path, "--fps", "30", "--out", "/a.mov"])
        }
        guard case .usage = refused else {
            Issue.record("使い方の誤りの前に、別の理由で止まった: \(String(describing: refused))")
            return
        }
        // 引数が揃えば、次はスケッチを探して無いと言う (ここでもビルドはしない)
        #expect(throws: CommandFailure.packageNotFound(path: empty.path)) {
            try RenderCommand.run([empty.path, "--fps", "30", "--seconds", "1", "--out", "/a.mov"])
        }
    }

    @Test("案内に render の行が並ぶ")
    func theUsageListsRender() {
        let usage = Command.usage("mokume")
        #expect(usage.contains("  render [<directory>]"))
        #expect(usage.contains("--fps <n> --seconds <s> --out <path> [--scale <n>]"))
        #expect(usage.contains("--scale <n> (a whole"))
        #expect(Command.Verb.named("render") == .render)
    }

    // MARK: - 子へ渡す合図 (完了条件 8)

    /// **子は同じ型で読む。** 道具が組んだ値を、子の側の読み手がそのまま戻せること。
    @Test("書き出しの頼みは、渡したときだけ子の環境に載り、子の読み手がそのまま戻せる")
    func theRequestLandsOnlyWhenGivenAndReadsBack() throws {
        let key = StartupReads.render.key
        #expect(RunCommand.childEnvironment([:], assetBundles: nil)[key] == nil)
        #expect(
            RunCommand.childEnvironment([:], reportingRate: "debug", confirmingCloseFor: "mokume run", assetBundles: nil)[key]
                == nil,
            "run が渡す組み合わせで書き出しの合図が載っている")

        let request = try #require(
            RenderRequest(frameRate: 30, frameCount: 90, destination: "/tmp/a:b/out.mov"))
        let carried = RunCommand.childEnvironment([:], rendering: request, assetBundles: nil)
        #expect(RenderRequest(environmentValue: try #require(carried[key])) == request)
        // ウィンドウを持たないので、× を確かめる合図も速さの名乗りも載せない
        #expect(carried[StartupReads.closeConfirmation.key] == nil)
        #expect(carried[StartupReads.frameRateNotice.key] == nil)
    }

    // MARK: - 終わり方 (完了条件 6)

    /// 環境を書き留めてから、指定した終了コードで終わる子。
    ///
    /// - Parameter signal: 渡されたら、終了コードではなくこの合図 (`TRAP` など) で自分を落とす。
    private func makeChild(exiting status: Int32, signalled signal: String? = nil) throws
        -> (executable: URL, seen: URL)
    {
        let directory = try TestScratch.directory("mokume-render")
        let seen = directory.appendingPathComponent("seen")
        let executable = directory.appendingPathComponent("sketch")
        try """
            #!/bin/sh
            printf '%s' "$\(StartupReads.render.key)" > '\(seen.path)'
            \(signal.map { "kill -s \($0) $$" } ?? "exit \(status)")
            """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return (executable, seen)
    }

    @Test("子が 0 で終われば何も投げず、子には頼みが渡っている")
    func aCleanChildIsQuietAndGotTheRequest() throws {
        let child = try makeChild(exiting: 0)
        let request = try #require(
            RenderRequest(frameRate: 24, frameCount: 48, destination: "/tmp/out.mov"))
        try RenderCommand.launch(
            child.executable, in: child.executable.deletingLastPathComponent(), request: request, assetBundles: nil)
        #expect(try String(contentsOf: child.seen, encoding: .utf8) == request.environmentValue)
    }

    /// **`render` の終了コードは「書けたか」である。** スケッチの成否として名乗ると、呼ぶ側は
    /// どこが欠けたかを読めない。
    @Test("子が 0 以外で終われば、書き出しが揃わなかったと名乗って 0 以外で終わる")
    func aFailingChildSaysTheRenderIsIncomplete() throws {
        let child = try makeChild(exiting: 1)
        let request = try #require(
            RenderRequest(frameRate: 24, frameCount: 48, destination: "/tmp/out.mov"))
        #expect(
            throws: CommandFailure.renderIncomplete(
                destination: "/tmp/out.mov", ending: .exited(1))
        ) {
            try RenderCommand.launch(
                child.executable, in: child.executable.deletingLastPathComponent(),
                request: request, assetBundles: nil)
        }
        let failure = CommandFailure.renderIncomplete(destination: "/tmp/out.mov", ending: .exited(1))
        #expect(failure.exitCode != 0)
        #expect(failure.message.contains("/tmp/out.mov"))
        #expect(failure.message.contains("it exited with code 1"))
    }

    /// **合図で落ちた子を「exited with code N」と名乗らない** ([#2315](https://github.com/mokume-metal/mokume/issues/2315))。
    /// `fatalError` の SIGTRAP は番号が 5 で、`terminationStatus` だけを読むと「code 5」になる。
    /// 終了コードは「書けたか」を言う値なので 1 のまま (#1282)。
    @Test("子が合図で落ちれば、合図の番号を名乗り、終了コードの形では言わない")
    func aSignalledChildIsNamedBySignal() throws {
        let child = try makeChild(exiting: 0, signalled: "TRAP")
        let request = try #require(
            RenderRequest(frameRate: 24, frameCount: 48, destination: "/tmp/out.mov"))
        let thrown = #expect(throws: CommandFailure.self) {
            try RenderCommand.launch(
                child.executable, in: child.executable.deletingLastPathComponent(),
                request: request, assetBundles: nil)
        }
        #expect(
            thrown == .renderIncomplete(destination: "/tmp/out.mov", ending: .signalled(SIGTRAP)))
        let failure = try #require(thrown)
        #expect(failure.exitCode == 1)
        #expect(failure.message.contains("signal 5 (SIGTRAP)"))
        #expect(!failure.message.contains("exited with code"))
    }

    // MARK: - 書き出し先の確かめ ([#2481])

    /// 与えた本文のシェルスクリプトを走らせる子。作業ディレクトリは一時ディレクトリ。
    ///
    /// [#2481]: https://github.com/mokume-metal/mokume/issues/2481
    private func makeScriptChild(_ body: String) throws -> (executable: URL, directory: URL) {
        let directory = try TestScratch.directory("mokume-render-out")
        let executable = directory.appendingPathComponent("sketch")
        try "#!/bin/sh\n\(body)\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return (executable, directory)
    }

    /// **頼みを読まずに 0 で終わる古い子** (道具と依存の版のずれ)。何も書かない。
    /// 終了コードは 0 なので、`launch` は通る。書き出し先を見て断るのが `render`。
    @Test("頼みを読まずに 0 で終わった子は、書き出し先に何も無いと名乗って 0 以外で終わる")
    func aChildThatIgnoresTheRequestIsCaught() throws {
        let child = try makeScriptChild("exit 0")
        defer { try? FileManager.default.removeItem(at: child.directory) }
        let movie = child.directory.appendingPathComponent("take.mov").path
        let request = try #require(RenderRequest(frameRate: 24, frameCount: 48, destination: movie))
        // 子の終わり方だけを見る口は通る — 確かめがここに無いことの確認でもある
        try RenderCommand.launch(child.executable, in: child.directory, request: request, assetBundles: nil)

        let thrown = #expect(throws: CommandFailure.self) {
            try RenderCommand.render(child.executable, in: child.directory, request: request, assetBundles: nil)
        }
        #expect(
            thrown == .renderOutputShort(destination: movie, expected: 48, shortfall: .notWritten))
        let failure = try #require(thrown)
        #expect(failure.exitCode != 0)
        #expect(failure.message.contains(movie))
        #expect(failure.message.contains("nothing was written"))
        // 何も書かれていない回は、版のずれを疑わせて doctor へ案内する。作り直しは勧めない
        // (render は走らせる前に必ず作り直す)
        #expect(failure.message.contains("mokume doctor"))
        #expect(!failure.message.contains("build it again"))
        // 道具は「書けた」と名乗る行を出さない — 名乗る側 (`run`) は `render` が戻った後でだけ出す
        #expect(!failure.message.contains("Wrote"))
    }

    /// 連番は「N 枚中 M 枚」を名乗る。
    @Test("連番が足りなければ、頼んだ枚数と揃った枚数を名乗って 0 以外で終わる")
    func aSeriesThatFallsShortNamesTheCounts() throws {
        let directory = try TestScratch.directory("mokume-render-series")
        defer { try? FileManager.default.removeItem(at: directory) }
        // 4 枚頼まれて 2 枚だけ書き、0 で終わる子
        let child = try makeScriptChild(
            "printf x > '\(directory.path)/f-0.png'; printf x > '\(directory.path)/f-1.png'")
        defer { try? FileManager.default.removeItem(at: child.directory) }
        let destination = directory.appendingPathComponent("f-#.png").path
        let request = try #require(
            RenderRequest(frameRate: 30, frameCount: 4, destination: destination))

        let thrown = #expect(throws: CommandFailure.self) {
            try RenderCommand.render(child.executable, in: child.directory, request: request, assetBundles: nil)
        }
        #expect(
            thrown
                == .renderOutputShort(
                    destination: destination, expected: 4, shortfall: .leadingFrames(found: 2)))
        let failure = try #require(thrown)
        #expect(failure.exitCode != 0)
        #expect(failure.message.contains("only the first 2 of 4 frames"))
        // 一部は書かれているので、版のずれの説明は当たらない
        #expect(!failure.message.contains("mokume doctor"))
    }

    /// 動画の行き先の空のファイルは、誰が作ったかを断定しない (#3223)。書き手が何も書かなかったのかもしれないし、
    /// 利用者が直前に置いた空のファイルと頼みを読まない古い版の子の組かもしれない。
    @Test("空のファイルは、書き手が書かなかった場合と版の食い違いの場合の両方を名乗り、どちらも主因として断定しない")
    func anEmptyFileNamesBothPossibilities() {
        let failure = CommandFailure.renderOutputShort(
            destination: "/tmp/take.mp4", expected: 5, shortfall: .empty)
        #expect(failure.exitCode != 0)
        #expect(failure.message.contains("is an empty file"))
        // 版の食い違いも、書き手が書かなかったことも名乗る
        #expect(failure.message.contains("mokume doctor"))
        #expect(failure.message.contains("the movie writer put nothing in the file it created"))
        // 子が書き損じを名乗っていれば、その理由が先に出ている
        #expect(failure.message.contains("If it named a reason"))
        // 「版が違わない」とは言い切らない
        #expect(!failure.message.contains("not on different versions"))
        // 書かれていない回の案内は、今までどおり
        let missing = CommandFailure.renderOutputShort(
            destination: "/tmp/take.mp4", expected: 5, shortfall: .notWritten)
        #expect(missing.message.contains("mokume doctor"))
    }

    /// **多すぎるのも頼みと違う。** 「N 枚中 M 枚 (M > N)」と言わず、多すぎると名乗る。
    @Test("頼んだより多い動画は、多すぎると名乗り、何も書かれていない回の説明を付けない")
    func tooManyFramesAreNamedAsTooMany() {
        let failure = CommandFailure.renderOutputShort(
            destination: "/tmp/take.mov", expected: 3, shortfall: .frames(found: 4))
        #expect(failure.exitCode != 0)
        #expect(failure.message.contains("holds 4 frames, but 3 were asked for"))
        #expect(!failure.message.contains("only 4 of 3"))
        #expect(!failure.message.contains("writes nothing"))
        // 足りない動画は「N 枚中 M 枚」のまま
        let short = CommandFailure.renderOutputShort(
            destination: "/tmp/take.mov", expected: 3, shortfall: .frames(found: 2))
        #expect(short.message.contains("only 2 of 3 frames"))
    }

    /// **シェルに残った値を子へ継がせない** (`viewportOwner` と同じ・#2481)。渡さない起動 (`run`・`watch`)
    /// へ読めない値が継がれると、子が毎回起動を断る。読める値が継がれると、ウィンドウを開かずに書き出す。
    @Test("書き出しの頼みを渡さない起動では、親の環境に残った合図を子へ継がせない")
    func aLeftoverRequestIsNotInherited() throws {
        let key = StartupReads.render.key
        for left in ["", "not a request", "24:48:/tmp/left.mov"] {
            #expect(
                RunCommand.childEnvironment([key: left], assetBundles: nil)[key] == nil,
                "親に残った \(left.debugDescription) が継がれている")
            #expect(
                RunCommand.childEnvironment(
                    [key: left], reportingRate: "debug", confirmingCloseFor: "mokume run", assetBundles: nil)[key]
                    == nil)
        }
        // 渡すときは、親の環境の値ではなく渡した頼みになる
        let request = try #require(
            RenderRequest(frameRate: 30, frameCount: 90, destination: "/tmp/a.mov"))
        let carried = RunCommand.childEnvironment([key: "stale"], rendering: request, assetBundles: nil)
        #expect(carried[key] == request.environmentValue)
    }

    @Test("頼んだ枚数がこの回に書かれていれば、何も投げない")
    func aChildThatWroteEverythingPasses() throws {
        let directory = try TestScratch.directory("mokume-render-done")
        defer { try? FileManager.default.removeItem(at: directory) }
        let writes = (0..<3).map { "printf x > '\(directory.path)/f-\($0).png'" }
        let child = try makeScriptChild(writes.joined(separator: "; "))
        defer { try? FileManager.default.removeItem(at: child.directory) }
        let request = try #require(
            RenderRequest(
                frameRate: 30, frameCount: 3,
                destination: directory.appendingPathComponent("f-#.png").path))
        try RenderCommand.render(child.executable, in: child.directory, request: request, assetBundles: nil)
    }

    /// **前の回の残りで通さない。** 同じ行き先へ撮り直す回に、古い子が何も書かずに終わっても、
    /// 前の回の連番が揃って見えてはならない。
    @Test("前の回の連番が残っているだけなら、この回は書けていないと名乗る")
    func leftoversFromAnEarlierRunDoNotPass() throws {
        let directory = try TestScratch.directory("mokume-render-left")
        defer { try? FileManager.default.removeItem(at: directory) }
        for number in 0..<3 {
            let file = directory.appendingPathComponent("f-\(number).png")
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: file.path)
        }
        let child = try makeScriptChild("exit 0")
        defer { try? FileManager.default.removeItem(at: child.directory) }
        let destination = directory.appendingPathComponent("f-#.png").path
        let request = try #require(
            RenderRequest(frameRate: 30, frameCount: 3, destination: destination))
        #expect(
            throws: CommandFailure.renderOutputShort(
                destination: destination, expected: 3, shortfall: .leadingFrames(found: 0))
        ) {
            try RenderCommand.render(child.executable, in: child.directory, request: request, assetBundles: nil)
        }
    }

    /// 子が 0 以外で終わった回は、書き出し先を見る前に子の失敗として断る (子が理由を名乗っている)。
    @Test("子が 0 以外で終わった回は、これまでどおり書き出しが揃わなかったと名乗る")
    func aFailingChildIsStillIncomplete() throws {
        let child = try makeScriptChild("exit 1")
        defer { try? FileManager.default.removeItem(at: child.directory) }
        let request = try #require(
            RenderRequest(frameRate: 24, frameCount: 48, destination: "/tmp/mokume-never.mov"))
        #expect(
            throws: CommandFailure.renderIncomplete(
                destination: "/tmp/mokume-never.mov", ending: .exited(1))
        ) {
            try RenderCommand.render(child.executable, in: child.directory, request: request, assetBundles: nil)
        }
    }

    // MARK: - 途中で止める (完了条件 7)

    /// **端末の Control + C は子へ届かない** — `Process` は子を別のプロセスグループに置くので、
    /// 前面のグループ (道具) にしか配られない。道具が受けて渡さないと、道具だけが消えて子は
    /// 書き出しを続ける。ここでは検査の走者を道具に見立て、**自分のプロセスへ** SIGINT を送る。
    ///
    /// **壊れた実装で走者ごと死なせない。** 受け口が置かれていなければ送らずに失敗を記録する。
    @Test("道具へ SIGINT が届いたら子を止め、止めたと名乗る")
    func aSigintToTheToolStopsTheChild() throws {
        /// 糸をまたいで結果を受け渡す箱。**触るのは終わりの合図の後だけ**なので鍵は要らない。
        nonisolated final class Sender: @unchecked Sendable {
            var failures: [String] = []
            var pid: pid_t?
            let done = DispatchSemaphore(value: 0)
        }
        let directory = try TestScratch.directory("mokume-render-sigint")
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appendingPathComponent("pid")
        let executable = directory.appendingPathComponent("sketch")
        // 子の寿命は番号を待つ期限 (30 秒) より長く取る — 合図が負荷で遅れても、子が先に終わらない (#4331)
        try """
            #!/bin/sh
            echo $$ > '\(marker.path).tmp' && mv '\(marker.path).tmp' '\(marker.path)'
            exec sleep 120
            """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executable.path)

        // **既定の受け口から始める。** 走者が無視で継いでいると、SIGINT を受けない側へ倒れる
        let kept = SignalState.current()
        defer { kept.restore() }
        signal(SIGINT, SIG_DFL)

        let sender = Sender()
        Thread.detachNewThread {
            defer { sender.done.signal() }
            let deadline = DispatchTime.now() + 30
            while DispatchTime.now() < deadline {
                if let text = try? String(contentsOf: marker, encoding: .utf8),
                    let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
                {
                    sender.pid = pid
                    break
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
            guard let pid = sender.pid else {
                sender.failures.append("子が起きない")
                return
            }
            var current = sigaction()
            sigaction(SIGINT, nil, &current)
            guard current.__sigaction_u.__sa_handler != nil else {
                sender.failures.append("書き出している間、SIGINT の受け口が置かれていない")
                kill(pid, SIGKILL)
                return
            }
            kill(getpid(), SIGINT)
            let gone = DispatchTime.now() + 10
            while kill(pid, 0) == 0, DispatchTime.now() < gone {
                Thread.sleep(forTimeInterval: 0.005)
            }
            if kill(pid, 0) == 0 {
                sender.failures.append("道具が SIGINT を受けたのに、子が残っている")
                kill(pid, SIGKILL)
            }
        }

        let request = try #require(
            RenderRequest(frameRate: 30, frameCount: 900, destination: "/tmp/stopped.mov"))
        #expect(throws: CommandFailure.stopped(signal: SIGINT)) {
            try RenderCommand.launch(executable, in: directory, request: request, assetBundles: nil)
        }
        #expect(sender.done.wait(timeout: .now() + 60) == .success, "合図を送る糸が戻らない")
        for failure in sender.failures { Issue.record(Comment(rawValue: failure)) }
        let pid = try #require(sender.pid)
        #expect(kill(pid, 0) != 0, "launch が戻った後も子が残っている")
        var after = sigaction()
        sigaction(SIGINT, nil, &after)
        #expect(after.__sigaction_u.__sa_handler == nil, "走り終えた後に、SIGINT の受け口を元へ戻していない")
    }

    @Test("書き終えたら、どこへ何枚書いたかを 1 行で名乗る")
    func theReportNamesTheCountAndThePlace() throws {
        let request = try #require(
            RenderRequest(frameRate: 60, frameCount: 2880, destination: "/tmp/cast.mov"))
        let line = RenderCommand.report(request)
        #expect(line == "Wrote 2880 frames at 60 fps to /tmp/cast.mov")
        #expect(!line.contains("\n"))
    }
}
