// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import mokume

/// スケッチを作り、固定の fps で動きを書き出す (`render`・[#1282])。
///
/// ## なぜ `run` の引数ではなく口を分けるのか
///
/// **寿命が違う。** `run` はウィンドウを閉じるまで走るが、こちらは決めた枚数を描いたら自分で終わり、
/// 終了コードが「書けたか」を意味する。加えて `run` と `watch` は同じ ``Invocation`` を解く
/// ので、`run` に足した選択肢は `watch` にも届き、断る分岐が要る。
///
/// ## 子がすること
///
/// ウィンドウを開かず、時刻をフレーム番号から導き (`time = (frameCount - 1) / fps`)、最初のフレームの
/// 前から撮る係へ渡し、決めた枚数で終わる — 読み手は `SketchApplication` で、合図は
/// `StartupReads.render` の環境変数 1 つである。作品のコードは 1 行も変えない。
///
/// **全速で回す。** 子は画面のリフレッシュに繋がず、画面を持たない全速の駆動 (`FullSpeedFrameDriver`) で
/// 進めるので、1 枚を描く速さは描画・符号化・書き込みと書き手の背圧だけで決まり、作品が宣言した
/// `frameRate` にも画面にも縛られない ([#3474]・ADR-0032 決定 1「書き出す起こし方」の改訂 2026-11-04)。
/// 時刻はフレーム番号から導くので、速さが変わっても絵は変わらない。全速を選ぶ引数は無い (常に全速)。
///
/// ## 倍率 (`--scale N`)
///
/// 座標を変えずに、出す画素だけを縦横 N 倍にして書き出す ([#2441])。`width` / `height` は作品の宣言のまま
/// で、画素の口 (`pixelWidth`・`pixels`) だけが N 倍になる。線の太さ・効果の半径・`clip`・断片の位置と
/// 大きさ・字は倍率を掛けて描かれる。倍率ごとに決定論 (同じ引数から同じ画素) で、倍率 1 と 2 の画素は
/// 一致しない。倍率が 1 以上の整数でないもの・倍率だけで面の上限を越えるものは、ビルドの前に断る。
/// 作品の大きさを掛けて上限を越える組は、作品の大きさがコードの中にあるので、子が最初のフレームを描く前に
/// 断る。**`createGraphics` の描き場所も同じ倍率で作られ (座標は頼んだまま・画素だけ N 倍・[#3453])、同じ上限に
/// 当たる。** それも作品の中でしか分からないので、描き場所を作る `setup()` (や `draw()`) の中で、倍率を名指す失敗で
/// 断られる (倍率 1 で描けた本体より大きい描き場所は、倍率 N で止まりうる)。
///
/// [#2441]: https://github.com/mokume-metal/mokume/issues/2441
/// [#3453]: https://github.com/mokume-metal/mokume/issues/3453
/// [#3474]: https://github.com/mokume-metal/mokume/issues/3474
/// [#1282]: https://github.com/mokume-metal/mokume/issues/1282
enum RenderCommand {
    /// 解いた引数。
    struct Options: Equatable {
        /// 走らせる部分 (場所・構成・置き場)。`run` と同じ解き方で解く。
        var invocation: Invocation
        /// 子へ渡す頼み。**行き先は既に絶対パスになっている。**
        var request: RenderRequest
        /// 状態欄を出さない (``PlainOption``)。
        var plain = false
    }

    static let frameRateFlags = ["--fps"]
    static let secondsFlags = ["--seconds"]
    static let outFlags = ["--out"]
    static let scaleFlags = ["--scale"]

    /// 書き出しの選択肢の宣言 (`run` の選択肢に足すぶん)。``Command/valueOptions`` が `doctor` に
    /// 同じ宣言を渡す。
    static var options: [Arguments.Option] {
        [
            Arguments.Option(frameRateFlags) {
                "\($0) needs a frame rate after it (frames per second, a whole number)"
            },
            Arguments.Option(secondsFlags) { "\($0) needs a length after it (in seconds)" },
            Arguments.Option(outFlags, takesPlace: true) {
                "\($0) needs somewhere to write after it (a .mov, .mp4 or .gif, or out/frame-####.png)"
            },
            Arguments.Option(scaleFlags) {
                "\($0) needs a whole number after it (2 writes twice the pixels each way)"
            },
        ]
    }

    /// `render` だけが受ける旗 (値を取らない)。値を取る選択肢 (``options``) は `doctor` にも渡すので分けておく。
    static var switches: [Arguments.Option] { PlainOption.options }

    static func run(_ arguments: [String]) throws(CommandFailure) {
        // **ビルドの前に解く。** 引数の誤りを、数分のビルドの後で知らせない
        let options = try parse(arguments)
        let directory = try options.invocation.directory
        let package = directory.appendingPathComponent("Package.swift")
        guard FileManager.default.fileExists(atPath: package.path) else {
            throw .packageNotFound(path: directory.path)
        }
        print("Tool: \(ToolVersion.describe())")
        // スケッチを起こすまでの `swift` は、終わりの合図で子孫ごと止める (`run` と同じ・#4330)
        let prepared = try EarlyStop.covering { () throws(CommandFailure) in
            // 資材の宣言は、宣言を読んだ直後・ビルドの前に見る (`run` と同じ・#3984)
            let context = try RunCommand.context(
                in: directory, invocation: options.invocation,
                afterReading: ResourceDeclaration.checking(in: directory))
            if let notice = context.place.notice { print(notice) }
            // いまの宣言に無い包みは、子に探させない。道具と固定の版の食い違いを名乗る (`run` と同じ口・#4038・#4074)
            return try RunCommand.prepare(
                in: directory, context: context, dependencies: RunCommand.dependencyNotice(say: { print($0) }))
        }
        // **端末なら、書き出す間は状態欄にフレームの数を出す** (#3423)。終わったら畳んでから結果を書く
        let console = LiveConsole.start(verb: .render, configuration: nil, plain: options.plain)
        console?.update { $0.renderTotal = options.request.frameCount }
        defer { console?.close() }
        try render(
            prepared.executable, in: directory, request: options.request, assetBundles: prepared.assetBundles,
            console: console)
        console?.close()
        print(report(options.request))
    }

    /// 走らせて、書き出し先に頼んだものが揃ったことまで確かめる。**``report(_:)`` はこの後でだけ出す。**
    ///
    /// 子の終了コードは「子が自分を終えた」としか言わない。頼みを読まずにウィンドウを開いて 0 で終わる古い版の
    /// 子 (道具と依存の版のずれ) は、何も書かずに 0 で終わる。書き出し先を事後に見て、足りなければ
    /// 名乗って 0 以外で終わる ([#2481](https://github.com/mokume-metal/mokume/issues/2481))。
    ///
    /// - Parameter assetBundles: 子に探させてよい包み (``AssetScope``)。`nil` なら渡さない。
    static func render(
        _ executable: URL, in directory: URL, request: RenderRequest, assetBundles: AssetBundles.Allowance?,
        console: LiveConsole? = nil
    ) throws(CommandFailure) {
        // 子を起こす前の時刻。前の回が同じ行き先に残したファイルを、この回のものと取り違えない
        let start = Date()
        try launch(executable, in: directory, request: request, assetBundles: assetBundles, console: console)
        if let shortfall = request.inspectOutput(since: start) {
            throw .renderOutputShort(
                destination: request.destination, expected: request.frameCount,
                shortfall: shortfall)
        }
    }

    /// 走らせて、書き終えるまで待つ。
    ///
    /// **待ち方と合図の運び方は `run` と同じ 1 本を通る** (``RunCommand/launch(_:in:environment:forwarding:)``)。
    /// 受ける合図も同じで、端末の Control + C を含む (``RunCommand/stopSignals(current:)``)。
    /// 受けた終わりの合図は子へ SIGTERM として渡り、子は終わりの経路で撮る係を閉じる —
    /// それまでの枚が入った開けるファイルが残り、道具は子が閉じ終えるのを待ってから終わる。
    ///
    /// 子が 0 以外で終わったら、揃わなかったと名乗る。理由は子が既に名乗っている。
    /// 0 で終わった後の書き出し先の確かめは、呼び出し側 (``render(_:in:request:)``) が持つ。
    static func launch(
        _ executable: URL, in directory: URL, request: RenderRequest, assetBundles: AssetBundles.Allowance?,
        console: LiveConsole? = nil
    ) throws(CommandFailure) {
        do {
            try RunCommand.launch(
                executable, in: directory,
                environment: RunCommand.childEnvironment(
                    rendering: request, assetBundles: assetBundles),
                console: console)
        } catch {
            // **合図で落ちた回も揃わなかった回である** (#2315)。名乗るのは終わり方そのもの
            switch error {
            case .sketchExited(let status):
                throw .renderIncomplete(destination: request.destination, ending: .exited(status))
            case .sketchSignalled(let signal):
                throw .renderIncomplete(
                    destination: request.destination, ending: .signalled(signal))
            default:
                throw error
            }
        }
    }

    /// 書き終えたときの 1 行。**どこへ何枚書いたか**を名乗る。
    ///
    /// **配る形 (GIF・MP4) は、元にする形ではないことも名乗る** ([#2440])。同じ引数から書いても画素が
    /// 一致するとは約束しない (減色や符号化の器は OS のもので、版で変わりうる)。元にするなら `.mov` か
    /// PNG 連番。
    ///
    /// [#2440]: https://github.com/mokume-metal/mokume/issues/2440
    static func report(_ request: RenderRequest) -> String {
        let scaled = request.scale > 1 ? " at \(request.scale)× the pixels" : ""
        let wrote =
            "Wrote \(request.frameCount) frames at \(request.frameRate) fps\(scaled) to \(request.destination)"
        guard RenderRequest.isDistribution(destination: request.destination) else { return wrote }
        return wrote + "\n" + distributionNotice
    }

    /// 配る形を書き終えたときの 1 行 ([#2440])。
    static let distributionNotice =
        "This is a form for sharing, not for keeping: writing it again from the same arguments is not "
        + "promised to give the same pixels (to keep the motion, write a .mov or a numbered series)"

    // MARK: - 引数

    /// 引数を解く。
    ///
    /// **枚数は丸めない。** `fps × seconds` が整数にならない組は使い方の誤りとして断る —
    /// 丸めると、頼んだ長さと書き出した長さが黙って食い違う。
    ///
    /// - Parameter currentDirectory: 相対パスを解く基準。**打った場所である** — 子の作業
    ///   ディレクトリはスケッチの場所なので、`--out` は渡す前に絶対パスにする。場所と
    ///   `--scratch-path` も同じ基準で解く (#2320 — `--scratch-path` だけがスケッチの場所から
    ///   解かれ、隣に並ぶ `--out` と基準が割れていた)。
    static func parse(
        _ arguments: [String], currentDirectory: URL? = GivenPath.currentDirectory
    ) throws(CommandFailure) -> Options {
        let (invocation, values) = try Invocation.parse(
            arguments, adding: options + switches, from: currentDirectory)

        guard let rateText = values[frameRateFlags[0]], let secondsText = values[secondsFlags[0]],
            let out = values[outFlags[0]]
        else {
            let missing = [frameRateFlags[0], secondsFlags[0], outFlags[0]].filter {
                values[$0] == nil
            }
            throw .usage(
                "\(Command.name) \(Command.Verb.render.rawValue) needs "
                    + "\(missing.joined(separator: ", ")) — pass all three:\n"
                    + "  \(Command.name) \(Command.Verb.render.rawValue) --fps 60 --seconds 4"
                    + " --out motion.mov")
        }
        let frameRate = try parseFrameRate(rateText)
        let frameCount = try parseFrameCount(seconds: secondsText, frameRate: frameRate)
        let scale = try values[scaleFlags[0]].map(parseScale) ?? 1
        let destination = try GivenPath.resolve(out, from: currentDirectory, isDirectory: false).path
        // **形は打った綴りでも見る** (#2313)。絶対パスにすると末尾の `/` と `.`・`..` が消え、
        // 最後の部品が変わる — `take#1/` (フォルダ) が `…/take#1` になり、`take#1` の `#` を
        // 番号にして連番として通ってしまう。書く API は `take#1/` を断るので、道具だけが通すと
        // 同じ綴りで判定が食い違う
        //
        // **`.mov` へは刻みより速く書けない** (#2307)。形が通る行き先でだけ見て、形の誤りは
        // 下の `--out` の文面で名乗る
        //
        // **GIF は 1/100 秒の整数倍にならない刻みを断る** ([#2440])。黙って遅延を丸めず、枚を間引かない。
        // 使える近い fps を名指す
        if RenderRequest.isGIF(destination: out), RenderRequest.accepts(destination: out),
            !RenderRequest.accepts(destination: out, frameRate: frameRate)
        {
            throw .usage(
                "\(frameRateFlags[0]) \(rateText) cannot be written to a .gif: "
                    + RenderRequest.gifRateReason(frameRate: frameRate))
        }
        if RenderRequest.accepts(destination: out),
            !RenderRequest.accepts(destination: out, frameRate: frameRate)
        {
            let kind = out.lowercased().hasSuffix(".mp4") ? ".mp4" : ".mov"
            throw .usage(
                "\(frameRateFlags[0]) takes at most \(RenderRequest.movieFrameRateLimit) frames per"
                    + " second when writing a \(kind) (its time is counted in"
                    + " 1/\(RenderRequest.movieFrameRateLimit) of a second, which cannot hold a"
                    + " shorter frame, so frames would be lost): \(rateText)")
        }
        // **`.svg` は受けず、黙らずに断る** (#3139)。SVG は 1 回の `draw()` の線で、動きを 1 枚ずつ書く
        // この口の形ではない。作品の中で `save("x.svg")` を呼べば、`render` で走らせても書かれる
        if out.lowercased().hasSuffix(".svg") {
            throw .usage(
                "\(outFlags[0]) cannot write an .svg: a vector is the lines of one draw(), not a frame of a"
                    + " movie. Call save(\"plot.svg\") inside the sketch (it is written when the sketch runs,"
                    + " with render too), and give \(outFlags[0]) a .mov, .mp4 or .gif, or a numbered series"
                    + " (out/frame-####.png): \(out)")
        }
        // **`.png` で終わらない連番も、ビルドの前に断る** (#3961)。連番は PNG の絵を書くので、受けると PNG の中身が
        // `.jpg`・`.gif` の名前で並ぶ (子の警告はビルドの後にしか出ない)。頼みの型も組まないので、ここで理由を
        // 名乗る。文面は子が環境変数の頼みを断るときと同じ 1 つで、打った綴りから名前を案内する
        if let reason = RenderRequest.seriesNotPNGReason(destination: out) {
            throw .usage("\(outFlags[0]): \(reason): \(out)")
        }
        guard RenderRequest.accepts(destination: out),
            let request = RenderRequest(
                frameRate: frameRate, frameCount: frameCount, scale: scale, destination: destination)
        else {
            throw .usage(
                "\(outFlags[0]) takes a movie ending in .mov, .mp4 or .gif, or a numbered series with a"
                    + " run of # in the file name where the number goes (out/frame-####.png): \(out)")
        }
        // **ファイル名の長さも、ビルドの前に見る** (#2774)。子の中で落ちると、ビルドの後に、長さが理由
        // だと言われずに分かる。連番は番号が桁に収まらずに伸びた後の、最後の枚の名前で見る
        if let long = RenderRequest.nameTooLong(destination: destination, frameCount: frameCount) {
            throw .usage("\(outFlags[0]): \(RenderRequest.tooLongReason(long))")
        }
        return Options(invocation: invocation, request: request, plain: PlainOption.requested(in: values))
    }

    /// `--fps` の値。**1 以上の整数だけ** — 時計がフレーム番号から導く刻みは整数である。
    static func parseFrameRate(_ text: String) throws(CommandFailure) -> Int {
        guard let rate = Int(text), rate > 0 else {
            throw .usage(
                "\(frameRateFlags[0]) takes a whole number of frames per second above 0: \(text)")
        }
        return rate
    }

    /// `--scale` の値。**1 以上の整数だけ** ([#2441])。座標は変えず、出す画素を縦横それぞれ何倍にするか。
    /// 小数は断る (画素の格子へ丸めると、頼んだ倍率と書いた倍率が黙って食い違う)。
    ///
    /// 倍率だけで面の一辺の上限 (16384 画素) を越えるものも、ビルドの前に断る。**作品の大きさを掛けた
    /// 後の上限は、ここでは見られない** (作品の大きさはコードの中にある) ので、子が最初のフレームを
    /// 描く前に、掛けた大きさを名乗って断る。**`createGraphics` の描き場所も同じ上限に当たる**
    /// ので、`setup()` の中で (作った時点で) 倍率を名指して断られる ([#3453])。
    ///
    /// [#3453]: https://github.com/mokume-metal/mokume/issues/3453
    /// [#2441]: https://github.com/mokume-metal/mokume/issues/2441
    static func parseScale(_ text: String) throws(CommandFailure) -> Int {
        guard let scale = Int(text), RenderRequest.scales.contains(scale) else {
            throw .usage(
                "\(scaleFlags[0]) takes a whole number from 1 up to \(RenderRequest.scales.upperBound)"
                    + " (the sketch's width and height times it must fit in \(RenderRequest.scales.upperBound)"
                    + " pixels): \(text)")
        }
        return scale
    }

    /// 書く枚数。**`fps × seconds` が整数になるときだけ。**
    ///
    /// 掛け算は 10 進で行う。`100 × 1.1` を 2 進の浮動小数で掛けると 110 にならず、丸めない
    /// 規則が正しい組まで断る。
    static func parseFrameCount(seconds text: String, frameRate: Int) throws(CommandFailure)
        -> Int
    {
        // 形は浮動小数で確かめる — 10 進の読み取りは頭の数字だけを拾って残りを黙って捨てる
        guard let approximate = Double(text), approximate.isFinite, approximate > 0,
            let seconds = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
            seconds > 0
        else {
            throw .usage("\(secondsFlags[0]) takes a length in seconds above 0: \(text)")
        }
        var product = Decimal(frameRate) * seconds
        var whole = Decimal()
        NSDecimalRound(&whole, &product, 0, .plain)
        guard whole == product else {
            throw .usage(
                "\(frameRateFlags[0]) \(frameRate) × \(secondsFlags[0]) \(text) is \(product) frames,"
                    + " not a whole number. Pick a length that makes whole frames"
                    + " (the count is not rounded)")
        }
        guard whole <= Decimal(Int(Int32.max)) else {
            throw .usage("That is too many frames to write: \(whole)")
        }
        return NSDecimalNumber(decimal: whole).intValue
    }
}
