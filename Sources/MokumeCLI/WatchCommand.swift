// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import Synchronization
import mokume

/// 終わりの合図を受けたか。
///
/// **シグナルのハンドラでは、この 1 バイトを立てるだけにする。** ハンドラの中で安全に
/// できることは限られており (再入しうる)、出力も後始末もそこでは行わない。実際に終える
/// のは巡回の側で、印を見て抜ける。
///
/// `private` にしないのは検査から読むため。合図は 1 プロセスに 1 つしかないので、
/// 置き場も 1 つにする。
nonisolated var watchStopRequested: Int32 {
    get { watchStopRequestedCell.load(ordering: .relaxed) }
    set { watchStopRequestedCell.store(newValue, ordering: .relaxed) }
}

/// ``watchStopRequested`` の実体。受け口 (任意のスレッドで走る) が書き、巡回が読む (#4416)。受け口はこの実体を直に触る。
nonisolated let watchStopRequestedCell = Atomic<Int32>(0)

/// 保存したら作り直して差し替える。
enum WatchCommand {
    /// 見に行く間隔。**素朴に見に行く形で始める** — 監視の仕組みを先に入れると、
    /// それが要るのかどうかを確かめないまま持つことになる (ADR-0008)。分解した
    /// 所要時間に検出の時間が出るので、足りなければ実測を根拠に差し替えられる。
    static let interval: TimeInterval = 0.25

    /// 作り直しをまたいで作者の時計を渡す旗 (値を取らない)。**`watch` だけが受ける** — `run`・`render` は
    /// 知らない選択肢として断る。
    static let keepTimeFlag = "--keep-time"

    /// `watch` が足す選択肢 (走らせる部分の選択肢 ``Invocation/options`` に足して解く)。
    @MainActor static var options: [Arguments.Option] {
        [
            Arguments.Option([keepTimeFlag], isSwitch: true) {
                "\($0) takes no value"
            }
        ] + RecordOption.options + RemoteOption.options + PlainOption.options
    }

    /// 世代をまたいで作者の時計を渡すファイルの場所。見張り 1 本ごとに別 (プロセス番号で分ける)。
    ///
    /// **専用の小さなディレクトリの中に置く。** 書く側 (`AtomicFile`) は、落とされた書き手が残した一時ファイルを
    /// 探すために、最初に置くときファイルの隣を 1 度だけ引く — 一時ディレクトリの直下に置くと、物が溜まった
    /// 一時ディレクトリ (実測で 14 万件) を最初の枚の中で引いて、ウィンドウの枚が 1 秒詰まった。錠のファイルと
    /// 書きかけの一時ファイルも同じディレクトリに入るので、後始末はディレクトリごと消すだけで済む。
    static func keepTimeFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(keepTimeFilePrefix)\(getpid())", isDirectory: true)
            .appendingPathComponent("clock", isDirectory: false)
    }

    /// 時計を渡すディレクトリの名前の前置き (`keepTimeFile()` が見張りの pid を続ける)。
    private static let keepTimeFilePrefix = "mokume-keep-time-"

    /// 時計を渡すファイルと、それに付いてくるもの (書く側が隣に持つ錠のファイルと、書いている途中に落とされた子が
    /// 残した一時ファイル) を、専用のディレクトリごと消す。
    ///
    /// **無ければ何もしない・2 度消しても害は無い** (終わりの経路が 2 つある — `run` の戻りと `teardown`)。
    /// 消すのは名前が前置きで始まるディレクトリだけ — 場所の取り違えで一時ディレクトリそのものを消さない。
    static func removeKeepTimeFiles(_ file: URL) {
        let directory = file.deletingLastPathComponent()
        guard directory.lastPathComponent.hasPrefix(keepTimeFilePrefix) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    /// 終わりの合図として受けるもの。
    ///
    /// **端末が消える形 (SIGHUP) がいちばん多い。** 見張りを起こした端末やセッションが
    /// 終わると、既定ではその場で親だけが消え、子が離れる — [#454](https://github.com/mokume-metal/mokume/issues/454)
    /// が記録した孤児はこの形をしている ([#691](https://github.com/mokume-metal/mokume/issues/691))。
    ///
    /// **時間切れで畳む形 (SIGALRM) も受ける。** `perl -e 'alarm 120; exec …'` のように期限を
    /// 付けて見張りを起こすと、期限で届くのはこれである。受けないと既定の動作でその場で消え、
    /// 子も作り直し中の `swift build` も置いていく ([#1427](https://github.com/mokume-metal/mokume/issues/1427))。
    ///
    /// **端末の Control + \ (SIGQUIT) も受ける** (#4400)。Control + C に応えないときに人が押すもので、道具だけが
    /// 終わるとスケッチが残る。受けるので、スケッチが動いている間は、この合図で道具のコアダンプは取れない。
    /// 既定で終わる合図はほかにもあるが (SIGUSR1 など)、踏まれていないので足さない (ADR-0008)。
    ///
    /// **捕まえられないものは、子の側が拾う。** 強制終了 (SIGKILL) と、親ごと消える終わり方は
    /// ここでは受け取れない ([#681](https://github.com/mokume-metal/mokume/issues/681))。そこで
    /// 見張りが消えると子への管が畳まれるので、子はそれを見て自分で終わる (#1427)。
    /// 作り直し中の `swift build` は拾えない (#1147 の残り)。
    nonisolated static let stopSignals: [Int32] = [SIGINT, SIGTERM, SIGHUP, SIGALRM, SIGQUIT]

    /// - Parameter watching: 巡回のしかた。**検査から差し替える** — 既定は合図が来るまで
    ///   回り続けるので、始める前に止まることを確かめる検査がここで固まらないようにする。
    /// - Parameter claiming: 場所の錠を取る口。**検査から差し替える** — 取った錠の持ち主を検査が生かして
    ///   おけば、手放す (`release()`) 呼び出しの効果を、持ち主が消えたこと (`deinit`) と見分けて見られる。
    static func run(
        _ arguments: [String],
        watching: (WatchSession, Viewer?) -> Void = { watch($0, viewer: $1) },
        claiming: (URL) throws(CommandFailure) -> WatchPlaceLock = { try WatchPlaceLock.claim(under: $0) }
    ) throws(CommandFailure) {
        let (invocation, values) = try Invocation.parse(
            arguments, adding: options, defaultConfiguration: RunCommand.defaultConfiguration)
        let keepsTime = values[keepTimeFlag] != nil
        // **ビルドの前に解く** (#3570)。作り直すたびに世代の番号つきの行き先を子へ渡す
        let recording = try RecordOption.destination(in: values, from: invocation.currentDirectory)
        let directory = try invocation.directory
        guard FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("Package.swift").path)
        else {
            throw .packageNotFound(path: directory.path)
        }

        // **見張り始める前に見る。** 宣言の抜けはビルドを通ってしまうので、後では
        // 「作り直しは通ったのに絵が出ない」形になる。`run` と同じ検査を、同じく宣言を読んだ
        // 直後に見る (下の初回の導き)
        //
        // **見るのは宣言が読めた最初の 1 度きりで、作り直しのたびには見ない** (#682)。毎回見る形は
        // 「走っているものは落とさない」という作り直しの失敗の扱いへ合流させることになり、
        // 作り直しの記録が運ぶ終了コードにビルド以外のものが混じる。踏まれてから足す
        // (ADR-0008) — 見張ったまま資材を足して絵にならない理由へ辿れなかった実例が出た日に。
        // **始めに宣言が読めなかった回だけは、作り直しで初めて読めた回に見る** (#3984・``ResourceDeclaration/Once``)
        let resources = ResourceDeclaration.Once(in: directory)

        // **置き場は見張り始める前に 1 度だけ決める。** 作り直しのたびに決め直すと、
        // 途中で先客が現れたときに作り直しと解決が別の置き場を指しうる (#1055)
        //
        // **導き手は 1 つを分け持つ。** ここで導いたものを作り直しがそのまま使うので、
        // 宣言が変わるまで `swift` は 1 本も起きない — 別々に組むと、初回だけ
        // `dump-package` と `--show-bin-path` が二重に走る (#1067)
        let running = RunningBuild()
        let resolver = BuildResolver.live(
            in: directory, invocation: invocation, running: running,
            announce: { say($0) }, afterReading: resources.check)
        // **自分の受け口を置く前に起こす `swift` は、合図を受けたら子孫ごと止める** (#4330)。受け口
        // (``installStopHandlers()``) は、受けた合図を見る巡回が始まる直前にしか置けない
        let context = try EarlyStop.covering(running) { () throws(CommandFailure) in try resolver.current().context }

        // **場所を 1 本のものとして取る。区画に触れる前に** ([#2093](https://github.com/mokume-metal/mokume/issues/2093))。
        // 見張りは場所の区画を自分 1 本のものとして作り直し・畳むので、同じ場所に 2 本目が居ると
        // 1 本目のウィンドウが 2 本目の子を映し、止めると 1 本目の次の世代が自分のウィンドウを開く。先客が居ればここで
        // 断って終わる — 区画も、子の起動も、何も始めない。錠は終わりまで持つ (後始末の後に手放す)。
        // **宣言の検査より後に置く** — 宣言の不備で始まらない回に `.mokume` を作らない。区画の基準は
        // 環境変数が決める (走らせるスケッチは親の環境を引き継ぐので、記録をパッケージの場所へ置くと
        // 観測とだけ場所が割れる・#331)。**計算は 1 つ** (#791)
        let facetBase = try invocation.facetBase()
        let place = try claiming(facetBase)
        defer { place.release() }

        // **世代をまたいで時計を渡すファイル** (`--keep-time`・#2414)。始める前に消す (前の見張りの時計から
        // 始めない) し、終わりでも消す。旗の無い見張りは何も作らず、子にも渡さない
        let keepTimeFile = keepsTime ? Self.keepTimeFile() : nil
        if let keepTimeFile { Self.removeKeepTimeFiles(keepTimeFile) }
        // **終わる経路は 2 つある。** ここは巡回を抜けて戻る道で、Dock の「終了」・ログアウト・システム終了は
        // `run()` から戻らず `teardown` だけを通る — 消す処理はそちらにも載せてある (2 度消しても害は無い)
        defer { if let keepTimeFile { Self.removeKeepTimeFiles(keepTimeFile) } }

        // **端末なら、ログの下に状態欄を置く** (#3423)。ここから後の行は持ち主を通る (``say(_:isTerminal:)``)
        let console = LiveConsole.start(
            verb: .watch, configuration: context.configurationName, plain: PlainOption.requested(in: values))
        defer { console?.close() }
        // 作り直しの糸が読んだ段数を main actor へ運ぶ (#4121)。受け手は見張りができてから据える
        let progress = BuildProgressMailbox()
        // 道具と固定の版の食い違いを名乗る手 (#4074)。起動の行と作り直しで 1 つを分け持つ
        let dependencies = RunCommand.dependencyNotice(say: { say($0) })
        let session = WatchSession(
            directory: directory, context: context, facetBase: facetBase,
            reportsRate: true,
            hooks: .live(
                resolver: resolver, running: running, dependencies: dependencies,
                keepTime: keepTimeFile?.path, recording: recording,
                progress: { progress.post($0) }, console: console))
        progress.deliver = { [weak session] in session?.receiveBuildProgress($0) }
        say("Watching: \(directory.path)")
        if let recording {
            // 1 から振り直すので、前の見張りが残した同じ並び (take-1.json, take-2.json, …) は先に消す。
            // 残すと、前回の take-3 が今回の記録に混ざる (`run` が前回の完成品を消すのと同じ扱い)
            let removed = ReplayRequest.discardGenerations(of: recording)
            if !removed.isEmpty {
                say("Removed the records of the previous watch: \(removed.joined(separator: ", "))")
            }
            say(
                "Recording: each build gets its own file, "
                    + "\(ReplayRequest.generation(of: recording, number: 1)), "
                    + "\(ReplayRequest.generation(of: recording, number: 2)), … "
                    + "(a number whose name holds something other than a record is skipped)")
        }
        if let notice = context.place.notice { say(notice) }
        // **決められなかったときは黙らない** (#2517)。置き場の断片を元から読めないので、保存しても
        // 走らせたまま差し替わらない
        if let notice = assetsNotice(context: context, in: directory) { say(notice) }
        // どの道具で見張っているかを名乗る。**いちばん長く見ている画面に無いと、手元
        // ビルドと配布版の取り違えに気付けない** (#633 が実際にそうなった・#684)
        say("Tool: \(ToolVersion.describe())")
        // **依存の版と食い違えば、同じ画面で名乗る** (#4074)。固定は上の置き場を決める解決の後に読み、
        // 作り直しのたびにも読む (同じ手を作り直しに渡してあるので、変わったときだけ言う)
        // (fork から引くスケッチでは、版を読むのに宣言の評価を待つ)
        EarlyStop.covering { dependencies.check(in: directory) }
        // **常に名乗る。** 以前は基準がスケッチの場所と違うときだけ出していたが、それだと
        // MCP サーバの側にだけ MOKUME_WORK_DIR が効いている向きで比べる材料が出ない (#380)
        say(
            StartupReadsReport.baseLine(
                base: session.facetBase, given: WorkDirectory.given != nil))
        // **作り直している間も、状態が読めるようにする。** 作り直しは終わってからしか
        // 名乗らないので、これが無いと待っている間は画面が 1 文字も動かない (#695)
        //
        // **端末が正で、プレビューはそれを映す。** 同じ 1 本の文言を両方へ渡すので、
        // 二か所で別のことを言う形にはならない (#705 の未決だったところ)
        var viewer: Viewer?
        // スマホのつまみの受け口 (`--remote`・#4126)。区画とウィンドウを置いてから開く
        var remote: RemoteSession?
        session.willRebuild = { initial in
            // 頼まれた作り直しは、頼まれて作り直していると言う (#3428)。保存による作り直しの行は変えない
            let line =
                initial ? startingLine : session.rebuildingRequested ? requestedRebuildingLine : rebuildingLine
            say(line)
            console?.update { $0.beginBuild() }
            // **作り直しが始まったら、前の子の 1 枚目を待たない。** 遅れて来た合図がこの行を畳む
            viewer?.firstFrame.settle()
            viewer?.preview.report(line, spinning: true)
            // 作り直しの間はスマホのつまみを止める (次の版が起きたら、そちらの宣言で並べ直す)
            remote?.server.setState(.rebuilding)
        }
        // **段数は窓と状態欄に添える** (#4121・#3423)。ログの行にはしない
        session.buildProgressed = { progress in
            console?.update { $0.buildProgressed(progress) }
            if let progress {
                viewer?.preview.reportProgress(done: progress.done, total: progress.total)
            } else {
                viewer?.preview.clearProgress()
                // 組み立てが終わった。通らなければ前の版が走り続けるので、どちらでもつまみを戻す
                remote?.server.setState(.running)
            }
        }
        // **長く待つ間を無言にしない。** 終えるときは撮っていた動画を閉じ終えるまで待つので
        // (#1219)、黙っていると固まったと読まれる
        session.willWaitForFinish = { say(finishWaitLine(remaining: $0)) }

        // **MCP サーバが使う区画は、ウィンドウより先に置く。** ウィンドウが出せるかどうかと関係が無いうえ、
        // 置き損ねると道具ごとに 1 回ずつ起動し直させることになる (#464)
        let prepared = prepareFacets(under: session.facetBase)
        // **見張りが答える区画は、見張り自身が作る** ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
        // 前の見張りの要求は引き継がず、終わるときに畳む (``teardown(_:_:created:keepTimeFile:)``)
        // **作れなかったら、1 度だけ名乗る** — 黙っていると、置いた要求にいつまでも応答が返らない
        if let failure = session.serveRequests() { say(requestFacetFailedLine(reason: failure)) }

        // **ウィンドウを先に出す。** 出せたときだけ区画ができ、子はウィンドウを持たずに走る
        // ([ADR-0032] 決定 1)。子を起こしてからでは間に合わない — 区画は起動の瞬間に
        // しか読まれない
        //
        // [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
        viewer = openViewer(for: session)
        if RemoteOption.requested(in: values) {
            remote = openRemote(for: session)
        }
        // **窓とスマホで動かしたつまみを、時刻付きの 1 行で端末へ書く** (#4130)。窓を出せなかった回は、
        // 子が自分の窓でつまみを持ち面の要求を通らないので、見張っても書くものが無い
        let knobLog = viewer == nil ? nil : KnobChangeWatcher.start(facet: paramsFacet(for: session))

        // 子を起こす前に受け口を置く。起こした後だと、その隙間に来た合図で
        // 既定の振る舞い (親だけが即座に終わる) に落ちて子が残る
        installStopHandlers()

        // **最初の作り直しも巡回の中で始める。** ここで直に呼ぶと、ウィンドウが画面に出るのは
        // 作り直しが終わってからになる — いちばん長く待つのが初回なのに、待っている間
        // だけ状態がどこにも出ない (#695 が端末で直したことが、ウィンドウでは直らない)
        // **道具立ての終わり方も受ける。** Dock からの終了・ログアウト・システム終了は
        // ウィンドウを閉じる経路を通らない (`windowShouldClose` も巡回も通らない) ので、受けないと
        // 子と区画が置き去りになる — ウィンドウを持つ道具は `.regular` なので Dock に出ている
        // ([#826](https://github.com/mokume-metal/mokume/issues/826))
        let delegate = ApplicationDelegate(
            stopRequested: {
                requestStop()
                session.noteStopRequested()
            },
            isFinished: { session.finishStage == .done },
            teardown: {
                remote?.stop()
                knobLog?.stop()
                teardown(session, viewer, created: prepared, keepTimeFile: keepTimeFile)
                console?.close()
            })
        NSApplication.shared.delegate = delegate

        // **巡回に入る前に断る。** ウィンドウが覆われてから立てるのでは遅い — App Nap は
        // 起動から 30〜60 秒で入る (#1199)
        refuseThrottling()
        watching(session, viewer)
        remote?.stop()
        knobLog?.stop()
        teardown(session, viewer, created: prepared, keepTimeFile: keepTimeFile)
    }

    /// スマホのつまみの受け口を開き、端末に QR を出す (#4126)。窓には出さない — 絵を覆わない (#4154)。
    ///
    /// 区画 `.mokume/params` は ``prepareFacets(under:)`` が置く。人が消していた・置けなかったなら、開かずに理由を言う。
    static func openRemote(for session: WatchSession) -> RemoteSession? {
        let facet = paramsFacet(for: session)
        guard WorkDirectory.directoryExists(at: facet) else {
            say("Remote knobs are off: the knobs' exchange folder is missing (\(facet.path))")
            return nil
        }
        return RemoteSession.open(facet: facet, say: { say($0) })
    }

    /// 置き場の断片を元から読ませる先を決められなかったときに名乗る 1 行 ([#2517](https://github.com/mokume-metal/mokume/issues/2517))。
    ///
    /// 決められた (束に写される置き場が 1 つ) か、束に写されない構成 (資材の宣言の検査が見る) なら
    /// 言わない。**宣言が読めない・置き場が複数あって決まらない**ときだけ、置き場に断片が在れば、保存しても
    /// 走らせたまま差し替わらないことを言う。断片が無ければ言うことが無い。
    static func assetsNotice(context: BuildContext, in directory: URL) -> String? {
        guard context.assets == .undecided else { return nil }
        let sources = directory.appendingPathComponent("Sources", isDirectory: true)
        guard
            let targets = try? FileManager.default.contentsOfDirectory(
                atPath: sources.path)
        else { return nil }
        for target in targets.sorted() {
            let assets = sources.appendingPathComponent(target, isDirectory: true)
                .appendingPathComponent(ResourceDeclaration.directoryName, isDirectory: true)
            guard
                let walker = FileManager.default.enumerator(
                    at: assets, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            else { continue }
            for case let url as URL in walker where url.pathExtension.lowercased() == "metal" {
                return "Could not tell which directory of assets goes into the running sketch "
                    + "(is Package.swift readable, and does one target copy it?), so saving a shader "
                    + "fragment under \(assets.path) will not swap it in while it runs — "
                    + "save a .swift file to rebuild"
            }
        }
        return nil
    }

    /// MCP サーバが使う区画を、子を起こす前に置く。**ウィンドウも GPU も要さない。**
    ///
    /// 区画が在るかどうかを見るのは起動の瞬間だけなので、誰も置かないと MCP サーバの道具は
    /// 初めて呼んだ回に必ず空振りし、道具ごとに 1 回ずつ起動し直すことになる ([#464])。
    /// 置くのは要求を置く側 (`Facets.exchange`) だが、それでは間に合わない。
    ///
    /// **`viewport` は入れない。** 見張りの子はあれが在るとウィンドウを開かず共有面へ差し出すので、
    /// ウィンドウが出せなかった回に置くと絵がどこにも出ない ([ADR-0032] 決定 1)。置く場所は
    /// `openViewer` の中が正しい。
    ///
    /// - Returns: **こちらが作ったものだけ。** 元から在ったものは含めない — 人が置いた
    ///   区画を後始末で畳まないためである。
    ///
    /// [#464]: https://github.com/mokume-metal/mokume/issues/464
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    static func prepareFacets(under base: URL) -> [URL] {
        var created: [URL] = []
        for entry in StartupReads.all
        where entry.origin == .facet && entry.key != StartupReads.viewport.key {
            let facet = WorkDirectory.facet(entry.key, under: base)
            guard !WorkDirectory.directoryExists(at: facet) else { continue }
            guard
                (try? FileManager.default.createDirectory(
                    at: facet, withIntermediateDirectories: true)) != nil
            else { continue }
            created.append(facet)
        }
        return created
    }

    /// 後始末。**走らせていたものも、置いた区画も残さない。**
    ///
    /// **2 度通っても、言うことは 1 度きり。** 巡回を抜けた後と、道具立てが終わるとき
    /// (Dock・ログアウト) の両方から呼ばれうるので、片方だけを正しい順序にしても足りない。
    ///
    /// - Parameter created: `prepareFacets(under:)` が置いた区画。**畳むのはこれだけ** —
    ///   人が置いたものは残す。
    /// - Parameter keepTimeFile: `--keep-time` の時計のファイル。置いていかない。
    static func teardown(
        _ session: WatchSession, _ viewer: Viewer?, created: [URL] = [], keepTimeFile: URL? = nil
    ) {
        guard !teardownDone else { return }
        teardownDone = true
        // **断りを返す。** 終わりの経路は 2 つある (巡回が抜けた / 道具立てが終わらせた)
        // が、どちらもここを通る
        allowThrottling()
        // **待つ手続きは、ウィンドウを開いたまま済んでいる。** ここはウィンドウを閉じる前の取りこぼしを拾うだけで、
        // 通常は何もしない (``finishBlocking(_:)``)
        finishBlocking(session)
        // **止めている最中に失敗した子の理由も残さない** (#3169)。巡回が読む前に見張りが終わった子の分
        session.sweepStartFailureNotes()
        viewer?.close()
        // **見張りが答える区画も置いていかない** ([#3565](https://github.com/mokume-metal/mokume/issues/3565))
        session.closeRequests()
        // **置いていかない。** 区画は面の番号を置く場所で、置いた見張りが居なくなれば
        // 指す先も無い (同じ場所に別の見張りは居ない — ``WatchPlaceLock`` が断っている・#2093)。残っても居合わせた実行はウィンドウを開くが、開くたびに「区画が在るのに
        // ウィンドウの持ち主から起こされていない」と名乗らせることになる (#2028)
        if viewer != nil { try? FileManager.default.removeItem(at: viewportFacet(for: session)) }
        for facet in created { try? FileManager.default.removeItem(at: facet) }
        // **時計を渡すファイルも置いていかない** (`--keep-time`・#2414)。Dock の「終了」・ログアウト・システム終了は
        // `run()` の `defer` を通らない。子は `finishBlocking` が止め終えているので、もう書く者は居ない
        if let keepTimeFile { removeKeepTimeFiles(keepTimeFile) }
    }

    /// 後始末を済ませたか。**印は 1 プロセスに 1 つ** (終わりの合図と同じ扱い)。
    static var teardownDone = false

    // MARK: - 間引きを断る (#1199)

    /// 間引きを断っている宣言。**見張っている間だけ持つ。**
    private static var throttleRefusal: (any NSObjectProtocol)?

    /// いま断っているか。**検査から読む** — 宣言そのものは外から見えない。
    static var refusesThrottling: Bool { throttleRefusal != nil }

    /// 省電力の間引きを断る。
    ///
    /// **ウィンドウが覆われて前面から降りると、道具は App Nap に入る。** そこでは実行ループの
    /// タイマーの断り (`PreventTimerThrottleTier0`) だけでなく、CPU の優先度の断り
    /// (`PreventSuppressedCPU` / `PreventLowPriorirtyCPU`) も外れる — 機械が混んでいると
    /// **走れる状態のまま順番が回ってこない** (`pri` が 46 から 4 へ落ちる)。入れ替わり
    /// (`SharedFrameStage.displayLinkFired` → `promoteIfReady`)・保存の検出・終わりの
    /// 合図は同じ実行ループに載っているので、揃って数秒途切れる
    /// ([#1199](https://github.com/mokume-metal/mokume/issues/1199) に交互の実測)。
    ///
    /// **スケッチの宣言 ([ADR-0012] 決定 5・`SketchApplication.run()`) とは強さを分ける。**
    /// あちらは `[.userInitiated, .latencyCritical]` で、絵を出し続けるために機械を
    /// 寝かせないことまで引き受けている。こちらは**間引きを断るだけで足りる** —
    /// 実測では弱い宣言でも App Nap に入らず、遅れは 0 だった。道具が「機械を寝かせない」
    /// という約束を足さないので、ビルドが失敗したまま置いた見張りが夜通し機械を
    /// 起こし続けることもない。走っているスケッチが在る間は、子の側の宣言がその役を持つ。
    ///
    /// [ADR-0012]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0012-view-layer.md
    static func refuseThrottling() {
        guard throttleRefusal == nil else { return }
        throttleRefusal = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "keeping the watch loop and generation swaps on time")
    }

    /// 断りを返す。**何度呼んでもよい** (後始末の経路は 2 つある)。
    static func allowThrottling() {
        guard let refusal = throttleRefusal else { return }
        ProcessInfo.processInfo.endActivity(refusal)
        throttleRefusal = nil
    }

    /// 道具立ての終わり方を受ける。
    ///
    /// **ウィンドウを閉じる経路を通らない終わり方がある。** `NSApplication` を終わらせる経路
    /// (Dock の「終了」・ログアウト・システム終了) は `windowShouldClose` を問わず、
    /// `run()` からも戻らない — 後始末はここでしか通れない。
    final class ApplicationDelegate: NSObject, NSApplicationDelegate {
        private let stopRequested: () -> Void
        private let isFinished: () -> Bool
        private let teardown: () -> Void
        private let reply: (Bool) -> Void
        /// 子を止め終えるのを見に来る Timer。**待たせているときだけ持つ。**
        private var poll: Timer?

        /// 見に来る間隔 (秒)。
        static let pollInterval: TimeInterval = 0.1

        /// - Parameter stopRequested: 終われと言われたことを、ウィンドウの × と同じ印で伝える
        ///   (``requestStop()`` と ``WatchSession/noteStopRequested()``)。**返事より先に呼ぶ** —
        ///   止めている間も巡回は回り続けるので、覚えさせないと新しい作り直しを始める。
        /// - Parameter isFinished: 走らせていたものを止め終えたか (``WatchSession/finishStage``)。
        /// - Parameter teardown: ウィンドウを閉じる・区画を片付ける。
        /// - Parameter reply: 終わってよいと返す。**検査が差し替える** — 実際に返すと、走者ごと終わる。
        init(
            stopRequested: @escaping () -> Void, isFinished: @escaping () -> Bool,
            teardown: @escaping () -> Void,
            reply: @escaping (Bool) -> Void = {
                NSApplication.shared.reply(toApplicationShouldTerminate: $0)
            }
        ) {
            self.stopRequested = stopRequested
            self.isFinished = isFinished
            self.teardown = teardown
            self.reply = reply
            super.init()
        }

        /// **子を止め終えてから終わると返す。** 同期の `applicationWillTerminate` で眠って待つと、
        /// 撮っていた動画を閉じ終えるまで (最大 38 秒) ウィンドウが開いたまま止まる
        /// ([#2576](https://github.com/mokume-metal/mokume/issues/2576))。
        ///
        /// **止める仕事はここでは起こさず、ウィンドウの × と同じ道に任せる。** 印を立てれば、巡回が抜けて
        /// (`finish` で子を止め、`leave` する) 道が既にある。**main actor の仕事 (`Task`) で待たない**
        /// — `terminate(_:)` が main actor の仕事から呼ばれると、`await` の続きが永久に来ず終わりが
        /// 保留されたまま固まる (実測・`SketchApplicationDelegate.shouldTerminate` と同じ作法)。
        /// 済んだかは `.common` の Timer から見に来る。
        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            stopRequested()
            guard !isFinished() else { return .terminateNow }
            // **返事は 1 回だけ。** 既に待たせているなら、見に来る仕掛けがそのまま返す
            guard poll == nil else { return .terminateLater }
            let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollFinish() }
            }
            RunLoop.main.add(timer, forMode: .common)
            poll = timer
            return .terminateLater
        }

        /// 止め終えたかを 1 回だけ見に来る。**塞がない。** 済んでいたら「終わってよい」と返す。
        ///
        /// 待たせていなければ何もしない。検査は run loop を回さないので、Timer に代わってここを
        /// 直に呼ぶ。
        func pollFinish() {
            guard let timer = poll, isFinished() else { return }
            timer.invalidate()
            poll = nil
            reply(true)
        }

        /// 待たせているか。**検査から読む。**
        var isWaitingToTerminate: Bool { poll != nil }

        func applicationWillTerminate(_ notification: Notification) {
            teardown()
        }
    }

    /// 作品のウィンドウを出し、絵を渡す区画を置く。
    ///
    /// **順序に意味がある。** 区画を先に作ると、ウィンドウを出せなかったときに子もウィンドウを開かず、
    /// **どこにも絵が出ない実行**になる。出せたときだけ区画を作るので、失敗はいままでの
    /// 振る舞い (スケッチが自分のウィンドウを開く) に落ちる。
    ///
    /// ウィンドウには**道具の都合を何も載せない** ([ADR-0032] 決定 1)。つまみも作り直しの状態も
    /// 回っている印も、別に立てるプレビューの仕事である。
    ///
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    static func openViewer(for session: WatchSession) -> Viewer? {
        NSApplication.shared.setActivationPolicy(.regular)
        let facet = viewportFacet(for: session)
        // **前の見張りが残したものを引き継がない。** 置かれている番号は死んだ面を指す
        //
        // **居るのは死んだ前任だけだと、錠で確かめてある** (#2093)。同じ場所を見張る生きた先客が居れば、
        // ``run(_:watching:)`` が ``WatchPlaceLock`` で断っていて、ここへは来ない。後始末を通らずに消えた
        // 前任 (`SIGKILL`) の錠はカーネルが外しているので、残った区画は作り直してよい
        try? FileManager.default.removeItem(at: facet)
        // つまみの区画は `prepareFacets(under:)` が既に置いている (#464)。走らせている子は
        // 区画が在るときだけ宣言を差し出すので ([ADR-0030] 決定 2)、無いとプレビューに
        // 並べるものが何も来ない
        let params = paramsFacet(for: session)

        let name = session.directory.lastPathComponent
        guard let gpu = try? RenderDevice(),
            let window = try? SharedFrameWindow(gpu: gpu, facet: facet, title: name),
            // 見張りへの操作のボタンは、区画 `watch` に答えている見張りでだけ出す (#3567)。置いても応答が返らない
            let preview = try? SharedFramePreview(
                gpu: gpu, facet: facet, params: params,
                watch: session.servesRequests ? session.watchFacet : nil, title: "\(name) — Preview"),
            (try? FileManager.default.createDirectory(
                at: facet, withIntermediateDirectories: true)) != nil
        else {
            say("No window can open here, so the sketch will open its own")
            return nil
        }
        // **どちらのウィンドウで触っても、同じ作品へ届く。** 送る前にキャンバスの座標へ写して
        // あるので、ウィンドウの大きさの違いはそこで吸収されている — 指は 1 本しかないので、
        // 2 つのウィンドウが「いまの値」を同時に持つことにはならない ([ADR-0032] 決定 4)
        // **試聴の間だけ、ウィンドウごとに宛先が変わる** (#3565)。プレビューで触った出来事は、プレビューが映している世代へ届く
        window.onInput = { [weak session] in session?.send($0) }
        preview.onInput = { [weak session, weak preview] line in
            session?.send(line, shownBy: preview?.displayedPID)
        }
        connectAudition(session, window: window, preview: preview)
        // **子の上限を越える 1 行は管へ流さない** (`WatchSession.send(_:)`)。1 度だけ名乗る
        var saidOversized = false
        session.onOversizedInput = { bytes in
            guard !saidOversized else { return }
            saidOversized = true
            say(
                "Dropped an input event of \(bytes) bytes: the sketch reads at most "
                    + "\(InputWire.lineLimit) bytes for one (for example, far too many files dropped at once)")
        }
        // **ウィンドウが出せたときだけ世代を重ねる。** 前の世代を畳む合図はこのウィンドウから来るので、
        // 出せなかった実行で重ねると、止める者の居ない子が残る (#1142)
        session.overlapsGenerations = true
        // **畳んだ・居なくなった世代の頼みを、両方の台で下ろす** (#2983)。台の知らせを通らない 3 つの口
        // (倒れた子・子の離脱・合図の来ないまま次の保存) から ``WatchSession`` が呼ぶ
        session.relinquishesDisplay = { [weak window, weak preview] pids in
            window?.relinquishGeneration(pids: pids)
            preview?.relinquishGeneration(pids: pids)
        }
        // **起動に失敗した版を捨てて前の版を戻した回は、台がその子の絵へ乗り換えない** (#3172)
        session.abandonsIncoming = { [weak window, weak preview] pids in
            window?.abandonGeneration(pids: pids)
            preview?.abandonGeneration(pids: pids)
        }
        // **新しい子を起こしたら、その番号を乗り換えない世代から外す** (#3172)。番号は使い回される
        session.expectsGeneration = { [weak window, weak preview] pids in
            window?.expectGeneration(pids: pids)
            preview?.expectGeneration(pids: pids)
        }
        // **2 つのウィンドウは独立に入れ替わりを見る**ので合図は 2 度来る。退役は冪等である
        //
        // **止める待ちは main actor を塞がない** ([#2576](https://github.com/mokume-metal/mokume/issues/2576))。
        // 合図はウィンドウの側の同期の呼び出しなので、待つ仕事は `Task` へ渡す
        let viewer = Viewer(
            window: window, preview: preview,
            listing: WatchFrameListing(
                identity: FrameListing.identity(ofPackageAt: session.directory), gpu: window.gpu))
        // **作品のウィンドウが映す世代の子に従って名乗る** ([ADR-0049] 決定 2)。プレビューは試聴の子を映すことが
        // あるので見ない。子は断っていなければ作品名と題を絵に載せている。受け手へは、作品のウィンドウが映す世代の絵を
        // 道具の GPU で写す (#3920)。ウィンドウが見えなくても渡す
        viewer.listing.attach(to: window)
        // **相手は道具が出す** (ADR-0049 決定 6・#3921)。受け手と繋がっているのは道具なので、端末に 1 行ずつ言い、
        // プレビューの題に添える。子のメニューバーの名乗りは変えない
        viewer.listing.say = { say($0) }
        viewer.listing.onReceiversChanged = { [weak preview] names in preview?.showReceivers(names) }
        let firstFrame = viewer.firstFrame
        // **合図が名乗った子の番号を渡す** ([#2982](https://github.com/mokume-metal/mokume/issues/2982))。
        // 見張りは、待っている世代のものだけを受ける
        window.onGenerationPromoted = { [weak session] pid in
            firstFrame.promoted(.window)
            Task { @MainActor in await retire(after: session, pid: pid) }
        }
        // **プレビューの合図はプレビューの合図として渡す** — 送った子の乗り換えを待つ間、前の本番を止めるのは作品のウィンドウの
        // 合図だけである (#3566)
        preview.onGenerationPromoted = { [weak session] pid in
            firstFrame.promoted(.preview)
            Task { @MainActor in await retire(after: session, pid: pid, from: .preview) }
        }
        // **乗り換えの合図が来ない 2 つの形** (目録が読めない・面を引けない) は、道具のウィンドウだけが知る
        // ([#2928](https://github.com/mokume-metal/mokume/issues/2928))。名乗って、乗り換えたとみなす。
        // ウィンドウごとに来るので、畳むのは 1 度である (``WatchSession/retireAfterUndeliverable()``)
        //
        // **知らせを受けた時点で、待っている世代を同期に控える。** 捌くのは `Task` で遅れ、知らせは世代の
        // 印を持たないので、作り直しの続きが先に走ると前の世代の知らせが次の世代に当たる
        window.onGenerationUndeliverable = { [weak session] cause, pid in
            let waiting = session?.waitingGeneration
            Task { @MainActor in
                await retireUndeliverable(
                    cause, session: session, waiting: waiting, pid: pid, viewer: viewer)
            }
        }
        preview.onGenerationUndeliverable = { [weak session] cause, pid in
            let waiting = session?.waitingGeneration
            Task { @MainActor in
                await retireUndeliverable(
                    cause, session: session, waiting: waiting, pid: pid, from: .preview, viewer: viewer)
            }
        }
        // **どちらのウィンドウが先に出しても畳む。** 2 つのウィンドウは独立に 1 枚目を出すので合図は 2 度来るが、
        // 畳むのは待っている間の 1 度だけである (``FirstFrameWait/shown(_:)``)
        //
        // **見張りへも、1 枚目を出した子の番号で伝える** ([#3172](https://github.com/mokume-metal/mokume/issues/3172))。
        // 子が絵を出す前に終わったかは、乗り換えの合図ではなくこの知らせで読む
        window.onGenerationShown = { [weak preview, weak session] pid in
            session?.generationShown(pid: pid)
            if firstFrame.shown(.window) { preview?.report(nil, spinning: false) }
        }
        preview.onGenerationShown = { [weak preview, weak session] pid in
            session?.generationShown(pid: pid)
            if firstFrame.shown(.preview) { preview?.report(nil, spinning: false) }
        }
        // **出す前に繋ぐ。** 出してから繋ぐと、その隙間に閉じられたぶんが素通りする
        // (ウィンドウの中身を繋ぐ順序と同じ理由)
        askBeforeClosing(viewer)
        // **プレビューを先に出す。** 後に出すと作品のウィンドウの上に重なるので、本番へ送る
        // ほうを掴み直す手間がいちばん最初に生まれる
        preview.open()
        window.open()
        return viewer
    }

    /// 試聴の間、2 つのウィンドウが別の世代を映すための口を、見張りと繋ぐ ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///
    /// 目録は 1 枚で、最後に書いた子のもので上書きされる。**置き方は変えず、読み手のウィンドウが子の番号で採る目録を
    /// 選ぶ** (``WatchSession/windowAccepts(pid:)``・``WatchSession/previewAccepts(pid:)``)。プレビューには、試聴を
    /// 出るときの戻り先 (本番の目録) を押し出さずに覚えさせる。
    static func connectAudition(
        _ session: WatchSession, window: SharedFrameWindow, preview: SharedFramePreview
    ) {
        window.acceptsGeneration = { [weak session] pid in session?.windowAccepts(pid: pid) ?? true }
        preview.acceptsGeneration = { [weak session] pid in session?.previewAccepts(pid: pid) ?? true }
        session.holdsPreviewGeneration = { [weak preview] pids in preview?.holdGeneration(pids: pids) }
        session.returnsPreviewToGeneration = { [weak preview] pid in
            preview?.returnToGeneration(pid: pid) ?? false
        }
        // 入る要求が、作品のウィンドウが番号を名乗る本番を映しているかを問う口
        session.windowShowsPID = { [weak window] in window?.displayedPID }
        // 送る要求が、作品のウィンドウに試聴の子の目録を採らせる口 (関所は通らない・#3566)
        session.windowAdoptsGeneration = { [weak window] pid in window?.returnToGeneration(pid: pid) ?? false }
    }

    /// 絵を渡す区画の場所。**見張っているスケッチの側の基準へ置く** — 道具自身の作業
    /// ディレクトリへ置くと、子と別の区画を見ることになる (#331)。
    static func viewportFacet(for session: WatchSession) -> URL {
        viewportFacet(under: session.facetBase)
    }

    /// 与えた基準の下の、絵を渡す区画の場所。
    ///
    /// **綴りはここ 1 つ。** 区画の基準を取り違えると、子は見張りと別の場所を見る
    /// ([#791](https://github.com/mokume-metal/mokume/issues/791))。
    static func viewportFacet(under base: URL) -> URL {
        WorkDirectory.facet(StartupReads.viewport.key, under: base)
    }

    /// つまみの区画の場所。**絵を渡す区画と同じ基準へ置く** — 走らせている子が書く先と
    /// 揃っていないと、宣言が 1 つも見えない (#331)。
    static func paramsFacet(for session: WatchSession) -> URL {
        WorkDirectory.facet(StartupReads.params.key, under: session.facetBase)
    }

    /// ウィンドウから終わりを頼まれた。
    ///
    /// **合図の置き場を増やさない。** シグナルと同じ印を立てるだけなので、この後は既に
    /// ある道 (巡回が抜ける → 子を止める → ウィンドウを畳む → 区画を片付ける) がそのまま通る。
    /// ウィンドウを閉じるのもここではない — 順序は `run` の後始末が持っている ([#826])。
    ///
    /// [#826]: https://github.com/mokume-metal/mokume/issues/826
    static func requestStop() {
        watchStopRequested = 1
    }

    /// ウィンドウの × を押した人に問うことを、2 つのウィンドウへ同じように繋ぐ。
    ///
    /// **作品のウィンドウとプレビューで意味を分けない** ([ADR-0032] 決定 7)。プレビューだけが
    /// 消える形は、決定 7 が作らないと決めた「既定を外す口」そのものである。
    ///
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    static func askBeforeClosing(_ viewer: Viewer) {
        viewer.window.askBeforeClosing(
            message: closeMessage, detail: closeDetail, confirm: closeConfirm,
            cancel: closeCancel, then: { requestStop() })
        viewer.preview.askBeforeClosing(
            message: closeMessage, detail: closeDetail, confirm: closeConfirm,
            cancel: closeCancel, then: { requestStop() })
    }

    /// 入れ替わりを知らせ、後ろの世代を畳み、期限に掛かったことがあれば名乗る。
    ///
    /// **名乗るのは口の側である** — ``WatchSession`` は判断だけを持ち、出力を持たない
    /// (#732 が終わり方について定めた分担を、差し替えの側でもそのまま使う)。新しい絵が
    /// 出るまでの記録もこの合図で足される (#930)。
    ///
    /// - Parameter pid: 合図が名乗った子の番号 ([#2982](https://github.com/mokume-metal/mokume/issues/2982))。
    ///   名乗らない子の合図は `nil` で、今までどおり待っている世代のものと読む。
    /// - Parameter pane: 合図を出したウィンドウ (#3566)。
    static func retire(
        after session: WatchSession?, pid: Int32? = nil, from pane: FirstFrameWait.Pane = .window
    ) async {
        announce(await session?.generationPromoted(pid: pid, from: pane))
    }

    /// 道具のウィンドウが新しい世代の絵を受け取れないと知らされたとき、前の世代を畳み、端末とプレビューへ名乗る
    /// ([#2928](https://github.com/mokume-metal/mokume/issues/2928))。
    ///
    /// **乗り換えを待っている、生きている世代のときだけ動く** (``WatchSession/retireAfterUndeliverable()``)。
    /// ウィンドウごとに呼ばれるので、2 度目以降は何もしない。名乗るのも 1 度である。
    ///
    /// - Parameter waiting: 知らせを受けた時点で乗り換えを待っていた世代 (``WatchSession/waitingGeneration``)。
    /// - Parameter pid: 知らせが読めた目録の子の番号 (#2982)。待っている世代でなければ何もしない。
    ///   読めない目録・番号を名乗らない子なら `nil` で、今までの推定。
    /// - Parameter pane: 知らせを出したウィンドウ (#3566)。
    /// - Parameter preview: プレビューへ出す口。検査から差し替える (``step(_:viewer:stopped:preview:)`` と同じ)。
    static func retireUndeliverable(
        _ cause: UndeliverableGeneration, session: WatchSession?, waiting: Process?,
        pid: Int32? = nil, from pane: FirstFrameWait.Pane = .window, viewer: Viewer? = nil,
        preview: ((String?, Bool) -> Void)? = nil
    ) async {
        let showInPreview = preview ?? { line, spinning in viewer?.preview.report(line, spinning: spinning) }
        // **試聴の子の絵をプレビューが受け取れない回は、本番を畳まない** (#3565)。送った子が作品のウィンドウの乗り換えを
        // 待つ間のプレビューの知らせも同じ (#3566)。名乗って、本番はそのまま
        if let session, session.isAuditionSignal(pid: pid, from: pane) {
            say(auditionUndeliverableLine)
            viewer?.firstFrame.settle()
            showInPreview(auditionUndeliverableLine, false)
            return
        }
        guard let session,
            let undelivered = await session.retireAfterUndeliverable(waiting: waiting, pid: pid, from: pane)
        else { return }
        announce(undelivered.outcome)
        say(undeliverableLine(previous: undelivered.previous, cause: cause, inTerminal: true))
        viewer?.firstFrame.settle()
        showInPreview(
            undeliverableLine(previous: undelivered.previous, cause: cause, inTerminal: false), false)
    }

    /// 道具のウィンドウが新しい世代の絵を受け取れないとき、見張りが名乗る行 (#2928)。
    ///
    /// **理由の候補は、版のずれの可能性を断定せずに挙げる** (ADR-0018 決定 6)。目録が読めない形では、
    /// 台が理由と同じ候補を端末へ名乗り済み (#2889) なので、**端末の行は候補を繰り返さず**そちらを指す。
    /// プレビューには端末が見えないので、どちらの形でも候補を言う。
    static func undeliverableLine(
        previous: WatchSession.FallbackPrevious, cause: UndeliverableGeneration, inTerminal: Bool
    ) -> String {
        var line =
            (previous == .none ? "The sketch" : "The new version")
            + " is running, but this window could not receive its frames"
        switch previous {
        case .none: break
        case .stopped:
            line += " — the previous version is stopped, so its last picture stays here "
                + "and input goes to the new version"
        case .left:
            line += " — the previous version could not be stopped and keeps running"
        }
        // 台が理由を端末へ名乗り済みの形 (読めない目録) では、端末の行は理由を繰り返さずそちらを指す
        if inTerminal, cause != .noSurface, cause != .unusableSurface {
            return line + " (the reason is above)"
        }
        switch cause {
        case .unreadableManifest:
            return line + ": its manifest could not be read. The sketch may depend on a different "
                + "version of mokume than this tool — try `mokume doctor <sketch directory>`"
        case .unreadableFile:
            // 版の形とは関係が無い (権限・置き場) ので、版の案内は付けない
            return line + ": its manifest file could not be read (see the terminal for the reason)"
        case .noSurface:
            return line + ": none of the surfaces it names could be looked up. The sketch may depend "
                + "on a different version of mokume than this tool — try `mokume doctor <sketch directory>`"
        case .unusableSurface:
            // 面は引けたので、版の形とは関係が無い (道具の GPU の事情)
            return line + ": the surfaces it names were found, but this tool's GPU could not turn "
                + "them into pictures"
        }
    }

    /// 前の世代を畳んだ結果のうち、人が知るべきもの (期限に掛かった) だけを名乗る。
    private static func announce(_ outcome: WatchSession.StopOutcome?) {
        switch outcome {
        case .killed: say(killedLine)
        case .abandoned(let pid): say(abandonedLine(pid: pid))
        default: break
        }
    }

    /// 作り直した子が共有面を作れず自分のウィンドウを開いたとき、見張りが名乗る行 (#2350)。
    ///
    /// **子が名乗る理由** (`Could not place …` / `Could not make …`) は端末に既に出ているので、
    /// ここは見張りの側で起きたこと — 絵と入力が子のウィンドウへ移り、前の世代を畳んだこと — を言う。
    /// 前の世代が居なかった回 (最初の子) は畳んでいないので、言わない。
    static func fellBackLine(previous: WatchSession.FallbackPrevious) -> String {
        let head = "could not hand its frames to this window, so it opened its own"
        switch previous {
        case .none: return "The sketch " + head
        case .stopped: return "The new version " + head + " — the previous version is stopped"
        case .left:
            return "The new version " + head
                + " — the previous version could not be stopped and keeps running"
        }
    }

    /// 終わりの合図の受け口を置く。
    ///
    /// **印を 0 に書いてから置く。** 置いた後の最初の書き込みがハンドラからだと、
    /// 変数の初期化がハンドラの中で起きうる。
    static func installStopHandlers() {
        // **畳まれた管へ書いても死なないようにする。** 道具はウィンドウが拾った出来事を子へ
        // 書くが、子は保存のたびに入れ替わる — 既定のままだと、入れ替えの隙間に触った
        // だけで**見張りごと消える** ([ADR-0032] 決定 4)
        signal(SIGPIPE, SIG_IGN)
        watchStopRequested = 0
        // 無視で継いだ合図は受け流す (`nohup` と背面の起動の約束。`run` と同じ規則)
        // `@Sendable` を外すと受け口が main actor に縛られ、ほかのスレッドで走ったときに道具ごと落ちる (#4416)
        for number in RunCommand.stopSignals() {
            signal(number, { @Sendable _ in watchStopRequestedCell.store(1, ordering: .relaxed) })
        }
    }

    /// 1 巡ぶんの判断。**駆動のしかたから切り離してある。**
    ///
    /// 合図を別のキューで受けて `WatchSession` を触る形は採らない — main actor 既定
    /// ([ADR-0010]) の上で隔離を跨ぐことになる。印を見て抜けるだけなら、終わらせる処理は
    /// 巡回と同じところに残る。遅れは間隔 (`interval`) の範囲に収まる。
    ///
    /// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
    ///
    /// **作り直しの最中でも、抜けるのは即座である。** 作り直しは main actor の外で走る
    /// ようになったので (#834)、ここで終わりを待つと「押したのに終わらない」時間が
    /// ビルドの長さぶん残る — いちばん長いのは冷えた初回で、そこがまさに #834 が直した
    /// 場面である。代わりに**終われと言われたことを ``WatchSession`` へ覚えさせ**、
    /// 走っている作り直しが終わっても子を起こさないようにする。
    ///
    /// - Parameters:
    ///   - stopped: 終わりの合図が来たか。検査から差し替える。
    ///   - status: プレビューへ試聴の状態を押し込む口 (#3567)。検査から差し替える。
    ///   - aside: 要求に答えた結末の行 (断った理由など) をプレビューへ出す口 (#3567)。回っている行が出ていれば印と段数を
    ///     残したかを返す。検査から差し替える。渡さず `preview` を渡した検査では、`preview` へ回らない行として出す。
    /// - Returns: 続けるなら `true`。**合図を見てからは作り直さない** — 見ないと、
    ///   終われと言われた後に 1 回だけ作り直して子を起こすことになる。
    @discardableResult
    static func step(
        _ session: WatchSession, viewer: Viewer? = nil,
        stopped: () -> Bool = { watchStopRequested != 0 },
        preview: ((String?, Bool) -> Void)? = nil,
        status: ((WatchStatus) -> Void)? = nil,
        aside: ((String) -> Bool)? = nil
    ) async -> Bool {
        // プレビューへ出す口。**検査はウィンドウを作らずに、出した行を見られる**ように差し替える
        let showInPreview = preview ?? { line, spinning in viewer?.preview.report(line, spinning: spinning) }
        // **拍の終わりに、試聴の状態をプレビューへ押し込む** (#3567)。役を決めるのは見張りで、プレビューは描くだけである。
        // 要求に答えた拍・子が消えた拍・作り直した拍のどれで変わっても、同じ拍のうちに欄と題が追い付く
        let showStatus = status ?? { viewer?.preview.showWatch($0) }
        defer { showStatus(session.watchStatus) }
        // **要求の結末の行は、作り直しの印を止めずに出す** (#3567)。作り直しや起動の最中に断った要求を名乗っても、印と段数は
        // 続いている作業のものとして残す
        let showAside: (String) -> Bool =
            aside
            ?? { line in
                guard let preview else { return viewer?.preview.reportAside(line) ?? false }
                preview(line, false)
                return false
            }
        if stopped() {
            session.noteStopRequested()
            return false
        }
        // **区画 `watch` の要求に答える** ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
        // 作り直しの契機より先に見る — 試聴に入る要求を置いてから保存した回は、その保存が試聴の版になる
        if let answered = await session.answerRequests() {
            for line in answered.lines { say(line) }
            announce(answered.stopped)
            // 断った要求は、プレビューにも出す (#3428・#3567)。回っている印を残したなら、1 枚目の待ちも残す — 待っている
            // 子の 1 枚目が、この行ごと畳む
            if let notice = answered.notice, !showAside(notice) {
                viewer?.firstFrame.settle()
            }
            // **答えた拍のうちに状態を押し込む** — この拍が続けて作り直しを待つと、拍の終わりまで欄が古いままになる
            showStatus(session.watchStatus)
        }
        // **作り直しの契機より先に見る。** 保存と同時に消えた回では、後に置くと新しい子が
        // 起きて印が下り、消えたことを見逃す。名乗った行は作り直しが始まれば
        // `willRebuild` が上書きする (#1103)
        // **映っている前の世代が自分で消えた回も、台へ伝える** (#2983)。`departed()` は起こした子だけを見る
        session.relinquishIfOutgoingDeparted()
        // **書き残した入力の続きを、管に空きができたら書き切る** (`WatchSession.send(_:)`)
        session.flushPendingInput()
        if let departure = session.departed() {
            if let preview = departure.sentWithdrawn {
                // **送った子が作品のウィンドウの乗り換えの前に終わった回は、前の本番を残す** (#3566)。作品のウィンドウは
                // 前の本番を映したまま回り続ける
                let line = sentWithdrawnLine(departure, preview: preview)
                say(line)
                viewer?.firstFrame.settle()
                showInPreview(line, false)
            } else if departure.failedToStart, let reason = departure.restartFailure {
                // **起こし直した子が最初の絵の前に落ちた回は、起こし直しの失敗として名乗る** (#3428)。記録は書いていない
                // (作り直していない)。前の版を残せなかった回だけ畳む
                if !departure.keptPrevious { await retire(after: session) }
                LiveConsole.current?.update { $0.startFailed() }
                let line = WatchSession.restartLine(.failed(reason))
                say(line)
                viewer?.firstFrame.settle()
                showInPreview(line, false)
            } else if departure.failedToStart, let report = departure.report {
                // **最初の絵を出す前に失敗で終わった子は、起こせなかった回である** (#3172)。作り直しが通らなかった
                // 回と同じ言葉で言う。前の版を残せた回は、そのまま走らせ続ける — 畳むのは、残せなかった回だけ
                if !departure.keptPrevious { await retire(after: session) }
                LiveConsole.current?.update { $0.startFailed() }
                for line in failedStartLines(departure) { say(line) }
                viewer?.firstFrame.settle()
                showInPreview(notice(for: report, holdingPrevious: departure.keptPrevious), false)
            } else {
                // **絵を出さずに消えた世代の後ろで、前の世代を待たせたままにしない。** 入れ替わりの
                // 合図はもう来ないので、ここで畳む (#1142)
                await retire(after: session)
                // 試聴の間に本番が消えた回は、保存しても本番は起きない (試聴の子が起きる) ので、別の言葉で言う (#3565)
                let line =
                    session.isAuditioning
                    ? productionDepartedInAuditionLine(departure) : departedLine(departure)
                say(line)
                viewer?.firstFrame.settle()
                showInPreview(line, false)
            }
        }
        // **試聴の子が消えた・倒れた回は、本番を畳まない** ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
        // 名乗るだけで、作品のウィンドウは本番の版のまま回り続け、プレビューは最後の絵のまま残る
        if let departure = session.auditionDeparted() {
            let lines =
                departure.failedToStart && departure.restartFailure != nil
                ? [WatchSession.restartLine(.failed(departure.restartFailure ?? ""))]
                : departure.failedToStart && departure.report != nil
                    ? failedStartLines(departure) : [auditionDepartedLine(departure)]
            for line in lines { say(line) }
            viewer?.firstFrame.settle()
            if departure.failedToStart, let report = departure.report {
                showInPreview(notice(for: report, holdingPrevious: departure.keptPrevious), false)
            } else {
                showInPreview(lines.last, false)
            }
        }
        // **番号を名乗らない版を試聴の子として起こした回は、止めて名乗る** (#3565)。本番と番号で区別できず、
        // 作品のウィンドウにも出せない・プレビューで触った出来事の宛先も引けない。試聴は続く
        if session.auditionIsUnidentified {
            announce(await session.stopUnidentifiedAudition())
            say(auditionUnidentifiedLine)
            viewer?.firstFrame.settle()
            showInPreview(auditionUnidentifiedLine, false)
        }
        if session.auditionFellBack() {
            say(auditionFellBackLine)
            viewer?.firstFrame.settle()
            showInPreview(auditionFellBackLine, false)
        }
        // **倒れた子は、乗り換えの合図が来ないので、ここで見つける** (#2350)。作り直した子が共有面を
        // 作れず自分のウィンドウを開いた回は、前の世代が道具のウィンドウに映ったまま並走する
        if let fallen = await session.retireAfterFallback() {
            // **倒れた子が自分のウィンドウで名乗るので、道具は下ろす** ([ADR-0049] 決定 2)
            viewer?.listing.fellBack()
            announce(fallen.outcome)
            let line = fellBackLine(previous: fallen.previous)
            say(line)
            viewer?.firstFrame.settle()
            showInPreview(line, false)
        }
        // **保留していた試聴の子は、本番の乗り換えが決着したら起こす** (#3565)
        let resumed = session.resumePendingAudition()
        if let outcome = resumed != nil ? resumed : await session.tick() {
            // **終われと言われた後に戻ってきた結果は名乗らない** (最初の 1 回と同じ規律)。どう
            // 終えたかは ``finish(_:)`` が名乗る — ここで名乗ると、止めた作り直しを「直して保存
            // し直せ」と案内することになる (#2875 の反証)
            guard !session.stopRequested else { return true }
            report(outcome, holdingPrevious: session.keepsPreviousRunning, on: viewer)
            // **試聴の版を起こした回は、作品のウィンドウがまだ前の版であることを添える** (#3565)。「Rebuilt」だけだと、
            // 両方のウィンドウが入れ替わったと読める
            for line in auditionLines(for: outcome) { say(line) }
            // **差し替えで期限に掛かったことも名乗る。** 止め方は終わるときと同じ経路を
            // 通るので、保存のたびにも起こりうる (#732)
            switch session.lastStop {
            case .killed: say(killedLine)
            case .abandoned(let pid): say(abandonedLine(pid: pid))
            default: break
            }
        } else if let discarded = session.takeDiscardedAudition() {
            // **終わった試聴の版を捨てた回は、捨てたことを名乗り、プレビューの回る印を止める** (#3796)。作り直しの始まりを
            // 名乗った回も、取りかかる前に捨てた回も同じ行
            guard !session.stopRequested else { return true }
            // 捨てたのが作り直す要求だけなら、保存した版を捨てたと言わない (#3428)
            let line =
                discarded.savedVersion
                ? auditionDiscardedLine(productionRunning: discarded.productionRunning)
                : auditionRebuildDiscardedLine(productionRunning: discarded.productionRunning)
            say(line)
            viewer?.firstFrame.settle()
            showInPreview(line, false)
        }
        // **後から役の違う保存が中身を変えたので捨てた作り直す要求は名乗る** (#3428)。受けた頼みを黙って消さない
        for audition in session.takeDroppedRebuilds() where !session.stopRequested {
            let line = WatchSession.rebuildDroppedLine(audition: audition)
            say(line)
            viewer?.firstFrame.settle()
            showInPreview(line, false)
        }
        // **起こし直す要求を行った・行えなかった回は名乗る** (#3428)。拍の頭で行うので、上の結果とは別に見る
        let restarts = session.takeRestarts()
        for restart in restarts where !session.stopRequested {
            let line = WatchSession.restartLine(restart)
            say(line)
            viewer?.firstFrame.settle()
            showInPreview(line, false)
        }
        // 起こし直しで子を止めるのに期限が掛かったことも名乗る (作り直しの差し替えと同じ・#732)
        let stoppedForRestart = restarts.contains {
            switch $0 {
            case .restarted, .failed: true
            case .dropped, .declined: false
            }
        }
        if stoppedForRestart, !session.stopRequested {
            switch session.lastStop {
            case .killed: say(killedLine)
            case .abandoned(let pid): say(abandonedLine(pid: pid))
            default: break
            }
        }
        return true
    }

    /// 巡回が持つ印。
    ///
    /// **1 拍を `Task` へ渡すので、手続きの中の `var` では持てない** (送れる値ではない)。
    /// どちらも 1 度きりの出来事を表す — 最初の作り直しを始めたか、抜ける手続きに入ったか。
    @MainActor
    final class LoopState {
        /// 最初の作り直しを始めたか。
        var started = false
        /// 抜ける手続きに入ったか。**合図が立った後も拍は来続ける。**
        var leaving = false
    }

    /// 巡回する。**終わりの合図が来るまで回り、来たら抜ける。**
    ///
    /// 眠って回るのではなく**アプリケーションの巡回に乗る**のは、道具がウィンドウを持つように
    /// なったからである ([ADR-0032] 決定 1)。ウィンドウの描き直しも画面の切り替えも AppKit の
    /// 巡回の上で起きるので、そこを止めて眠るとウィンドウが固まる。
    ///
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    static func watch(_ session: WatchSession, viewer: Viewer? = nil) {
        let application = NSApplication.shared
        // **最初の 1 拍で子を起こす。** 巡回に入る前に起こすと、ウィンドウが出るのは初回の
        // 作り直しが終わってからになる
        let state = LoopState()
        // **`.common` へ載せる。** `Timer.scheduledTimer` は `.default` にしか載らず、
        // ウィンドウを掴んで動かしている間や大きさを変えている間は巡回が**止まる** — その間に
        // 保存しても作り直されない
        let timer = loopTimer { _ in
            MainActor.assumeIsolated { () -> Void in
                // **1 拍を `Task` へ渡す。** 作り直しを待つのはこの中で、待っている間
                // main actor は空く — ウィンドウの描き直しも × の問いもそこで捌かれる (#834)。
                // 待っている間に来た拍は `WatchSession` の印が弾く
                Task<Void, Never> {
                    if !state.started {
                        state.started = true
                        let outcome = await session.start()
                        // **終われと言われた後に戻ってきた最初の結果は名乗らない。** どう
                        // 終えたかは抜ける側 (``finish(_:)``) が名乗る — ここでも言うと、
                        // 始めなかった・止めた作り直しを「Build failed」と言うことになる
                        guard !session.stopRequested else { return }
                        report(outcome, holdingPrevious: session.keepsPreviousRunning, on: viewer)
                        observeStatus(session, viewer: viewer)
                        return
                    }
                    defer { observeStatus(session, viewer: viewer) }
                    if await step(session, viewer: viewer) { return }
                    guard !state.leaving else { return }
                    state.leaving = true
                    // **ウィンドウを開いたまま、走らせていたものを止める。** 実行ループを抜けてから
                    // 止めると、撮っていた動画を閉じ終えるまで (最大 38 秒) ウィンドウが固まって見える。
                    // 待つあいだ main actor は空く ([#2576](https://github.com/mokume-metal/mokume/issues/2576))
                    await finish(session)
                    leave(application)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        application.run()
        timer.invalidate()
    }

    /// 巡回の拍を刻むタイマー。**最初の拍は巡回に入った直後に来る** ([#1789])。
    ///
    /// `Timer(timeInterval:repeats:block:)` の最初の発火は「作った時刻 + 間隔」で、初回の
    /// 作り直しは最初の拍で始まるので、ウィンドウが出てから必ず 1 拍 (0.25 秒) 空で待っていた。
    /// 発火の時刻を今にしておけば、`application.run()` の最初の周回で拍が来る。作り直し
    /// は拍の中から `Task` へ渡すので、巡回はすぐ空く — ウィンドウを先に出す順序は変わらない。
    ///
    /// [#1789]: https://github.com/mokume-metal/mokume/issues/1789
    static func loopTimer(_ tick: @escaping @Sendable (Timer) -> Void) -> Timer {
        Timer(fire: Date(), interval: interval, repeats: true, block: tick)
    }

    /// アプリケーションの巡回を抜けさせる。
    ///
    /// **空のイベントを 1 つ投げる。** `stop(_:)` は次のイベントを処理したときに効くので、
    /// 何も起きていない画面では合図を出しただけでは終わらない。
    private static func leave(_ application: NSApplication) {
        application.stop(nil)
        guard
            let wake = NSEvent.otherEvent(
                with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)
        else { return }
        application.postEvent(wake, atStart: true)
    }

    /// 終わる。**走らせていたものを置いていかない。**
    ///
    /// どう止まったかを名乗る — 既に死んでいた・頼んで止まった・期限で落とした の 3 つは
    /// 別の出来事である。とくに 3 つ目は子の側の事情なので、黙って終わると
    /// 「止めた」と見分けが付かない (#732)。
    ///
    /// **待つあいだ main actor を塞がない** ([#2576](https://github.com/mokume-metal/mokume/issues/2576))。
    /// 撮っていた動画を閉じ終えるまで最大 38 秒かかり、ウィンドウを閉じるのはこの後なので、塞ぐと
    /// その間はウィンドウが開いたまま止まって見える。**ウィンドウを閉じる前に済ませる順序は変えない** —
    /// 呼ぶ側 (巡回を抜けるとき・道具立ての終了) が、ウィンドウを開いたままこれを待ってからウィンドウを畳む。
    ///
    /// **2 度呼ばれても、止めて名乗るのは 1 度きり。** 終わりの経路は 2 つあり (巡回を抜けた・
    /// 道具立てが終わらせた)、後から来た呼び手は、先の手続きが済むまで待って戻る。
    static func finish(_ session: WatchSession) async {
        switch session.finishStage {
        case .done: return
        case .running:
            while session.finishStage == .running { try? await Task.sleep(for: .milliseconds(5)) }
            return
        case .idle: session.finishStage = .running
        }
        // **終わりの意味を先に立てる。** 待つあいだ巡回は回り続けるので、立てないと新しい作り直しを
        // 始めて子を起こす (起こしても、止める者がもう居ない — #454)
        session.noteStopRequested()
        // **作り直しを先に止める。** 見張りは作り直しを待たずに終われるので、止めないと
        // `swift build` が残って `.build` の鍵を握り、起こし直した見張りを待たせる (#1147)
        if let line = stoppedRebuildLine(await session.stopRebuilding()) { say(line) }
        say(stoppedWatchingLine(await session.end()))
        session.finishStage = .done
    }

    /// ``finish(_:)`` の、main actor を塞ぐ版。**プロセスが終わる直前の後始末だけが使う。**
    ///
    /// 通常の終わり方は ``finish(_:)`` をウィンドウを開いたまま済ませてから抜けるので、ここへ来るのは
    /// 先に済んでいない場合 (検査が見張りの口だけを通した・想定外の経路) だけである。それでも
    /// 置いていかないために、残っているものを同じ手順で止める。
    static func finishBlocking(_ session: WatchSession) {
        guard session.finishStage != .done else { return }
        session.finishStage = .done
        session.noteStopRequested()
        say(stoppedWatchingLine(session.stopBlocking(timeout: session.finishTimeout)))
    }

    /// 終えたときの、子の止まり方の名乗り。
    static func stoppedWatchingLine(_ outcome: WatchSession.StopOutcome) -> String {
        switch outcome {
        case .notRunning: "Stopped watching"
        case .terminated: "Stopped watching (the running sketch was stopped)"
        case .killed: "Stopped watching (a sketch that would not stop was killed)"
        // **置いていくことを言う。** 黙って終わると「止めた」と見分けが付かず、残ったものが
        // #454 の孤児として次の人に渡る
        case .abandoned(let pid): "Stopped watching — " + abandonedLine(pid: pid)
        }
    }

    /// 作り直しを途中で止めたことを名乗る行。**作り直していなければ `nil`。**
    ///
    /// **スケッチを止めた言葉を使い回さない。** 期限に掛かった回も「スケッチ」と言うと、
    /// 落としたのが何だったかを読み違える (#732 の規律を作り直しにも効かせる)。
    ///
    /// - Parameter outcome: ``WatchSession/stopRebuilding()`` の結果。
    static func stoppedRebuildLine(_ outcome: WatchSession.StopOutcome?) -> String? {
        switch outcome {
        case nil: nil
        case .notRunning, .terminated: WatchSession.stoppedRebuildNotice
        case .killed:
            WatchSession.stoppedRebuildNotice + " (it did not answer SIGINT and was killed)"
        case .abandoned(let pid):
            WatchSession.stoppedRebuildNotice
                + " — but the build outlived being killed (PID \(pid)) and has to be brought down by hand"
        }
    }

    private static func report(
        _ outcome: BuildReport, holdingPrevious: Bool, on viewer: Viewer?
    ) {
        for line in reportLines(outcome, holdingPrevious: holdingPrevious) { say(line) }
        guard let viewer else { return }
        // **起こせた回は、新しい子の 1 枚目が出るまで畳まない** ([#2875])。子の起動と
        // `setup()` の間は長いことがあり (初回はとくに)、ここで畳むと作品のウィンドウもプレビューも
        // 何も言わない時間ができる。畳むのはウィンドウが 1 枚目を出した合図 (``Viewer/firstFrame``)
        //
        // [#2875]: https://github.com/mokume-metal/mokume/issues/2875
        if outcome.ok && outcome.launched {
            viewer.firstFrame.wait()
            viewer.preview.report(startingSketchLine, spinning: true)
            return
        }
        viewer.firstFrame.settle()
        // **回っている印は止める。** 作り直しは終わっているので、回り続ける印は
        // 「まだ待たされている」と読める
        viewer.preview.report(
            notice(for: outcome, holdingPrevious: holdingPrevious), spinning: false)
    }

    /// 1 回の作り直しの結果として端末に出す行。
    ///
    /// **起こさなかった回も理由を出す** ([#2521](https://github.com/mokume-metal/mokume/issues/2521))。
    /// 作り直しが通って子を起こせなかった回 (`ok: true, launched: false`) は、要約が
    /// `Rebuilt, but could not start it` と言うだけで、理由は記録の本文の頭にしか無い —
    /// 通らなかった回だけ本文を出していた頃は、端末には理由が 1 行も出なかった。
    ///
    /// **出すのは理由 (本文の最初の空行まで) だけである。** 作り直しは通っているので、その
    /// 出力 (`[n/m] Compiling…` の行) を端末へ流しても読む人のすることは変わらない。全文は
    /// 記録 (`status.json`) に在る。
    ///
    /// - Parameter holdingPrevious: 何かの世代が生きているか — 前の版が走り続けているか、起動中の新しい世代があるか
    ///   (``WatchSession/keepsPreviousRunning``)。
    ///   起こせなかった回に、そうであるときだけ ``holdingLine`` を名乗る — ウィンドウのある見張りは前の
    ///   世代を残してから起こし、ウィンドウの無い見張りは起こす前に止める。**通らなかった回も同じ口で
    ///   分ける** ([#2875](https://github.com/mokume-metal/mokume/issues/2875)) — 最初の 1 回と、
    ///   子が自分で消えた後の回には前の版が居ないので、``holdingLine`` は偽になる。
    static func reportLines(_ outcome: BuildReport, holdingPrevious: Bool) -> [String] {
        var lines = [outcome.summary]
        guard !outcome.output.isEmpty else { return lines }
        if !outcome.ok {
            lines.append(outcome.output)
            lines.append(holdingPrevious ? holdingLine : nothingRunningLine)
        } else if let reason = outcome.notStartedReason {
            lines.append(reason)
            if holdingPrevious { lines.append(holdingLine) }
        }
        return lines
    }

    /// 最初の絵を出す前に終わった子 (起こせなかった回) を、端末に出す行 ([#3172](https://github.com/mokume-metal/mokume/issues/3172))。
    ///
    /// **作り直しが通らなかった回と同じ言葉で終える。** 前の版を残したなら ``holdingLine``、居なければ
    /// ``nothingRunningLine`` — 前の版が居ない最初の子が起動できなかった回は、後者で「次の一手」まで言う。
    /// 子の標準エラーに理由の全文があるので、ここは終わり方だけを言う。
    static func failedStartLines(_ departure: WatchSession.Departure) -> [String] {
        guard let report = departure.report else { return [] }
        var lines = reportLines(report, holdingPrevious: departure.keptPrevious)
        if !departure.keptPrevious { lines.append(nothingRunningLine) }
        return lines
    }

    /// 作り直しが通らなかったとき、走り続けているものを名乗る行。
    static let holdingLine = "still running the version from before, and waiting"
    /// 作り直しが通らなかったとき、走っている版が無いことを名乗る行 (#2875)。**次の一手まで
    /// 言う** — 何も走っていないとだけ言うと、もう一度起こし直す必要があると読める。
    static let nothingRunningLine = "nothing is running yet — fix it and save, or ask for rebuild"

    /// ウィンドウを閉じようとした人に問う言葉。
    ///
    /// **ウィンドウに出る言葉も、端末に出ている言葉と同じ側で持つ** (#695 が `startingLine` で
    /// 定めた規律)。ウィンドウの側 (`SharedFrame*`) は出し方だけを持ち、何と言うかは決めない。
    static let closeMessage = "Stop watching?"
    /// 押した後どうなるか。**両方のウィンドウが畳まれることを言う** — 押した人が閉じようとしたのは
    /// 片方だが、終わるのは見張りごとである。
    static let closeDetail = "The running sketch stops too, and both the work's window and the preview close."
    /// 終わる側の押しどころ。
    static let closeConfirm = "Stop"
    /// 続ける側の押しどころ。**「キャンセル」と言わない** — 押した人が取り消すのは「閉じる」
    /// ことであって、走っているものは続く。
    static let closeCancel = "Keep going"

    /// 差し替えのときに、頼んでも止まらない子を強制終了したと名乗る行。
    ///
    /// **終わるときだけの話ではない。** 止め方は終わるときと同じ経路なので、期限に
    /// 掛かったことは保存のたびにも起こりうる
    /// ([#732](https://github.com/mokume-metal/mokume/issues/732))。
    static let killedLine = "Killed a sketch that would not stop (it does not answer SIGTERM)"

    /// 終えるときに、子が閉じ終えるのを待っていると名乗る行
    /// ([#1219](https://github.com/mokume-metal/mokume/issues/1219))。
    ///
    /// **何を待っているかと、いつまで待つかを言う。** 待っているのは後始末 (撮っていた動画を
    /// 閉じる) で、越えたら強制終了する — 押した人がもう一度押すべきかを読めるように。
    static func finishWaitLine(remaining: TimeInterval) -> String {
        "Waiting for the sketch to finish writing (up to \(Int(remaining.rounded(.up))) more seconds, "
            + "then it is killed)"
    }

    /// 走っているものが居ないときの次の一手。
    ///
    /// **「保存すれば」とだけ言わない** — 見張りは中身で変化を見るので、中身を変えない保存では何も起きない (#4390)。
    /// 変えずに起こすのは作り直す要求 (`rebuild`) である。
    static let startAgainHint =
        "Change the source and save to start it again, or ask for rebuild to build the source as it is"

    /// 走らせていたスケッチが、誰も頼んでいないのに消えたことを名乗る行。
    ///
    /// **道具が止めた終わり方とは別の言葉にする。** ここに来るのは道具が何もしていない回で、
    /// 起きたことはスケッチの側にしかない — 混ぜると、押した人は「道具が止めたのか」を
    /// 読み取れない ([#1103](https://github.com/mokume-metal/mokume/issues/1103))。
    ///
    /// **終わり方と数字を載せる。** 落ちたのなら端末を遡る先があり、自分から終わったのなら
    /// スケッチの側にそう書いてある — 読む人が次にすることが変わる。
    ///
    /// **次の一手まで言う。** 起こし直しはしないと決めてあるので (#1103)、黙って名乗るだけ
    /// では「もう戻らない」と読める (``startAgainHint``)。
    static func departedLine(_ departure: WatchSession.Departure) -> String {
        // **どちらも完全な文で持つ。** 文の途中で語を選ぶ形は、語順の違う言語で
        // 組み替えられなくなる (ADR-0038 決定 3)
        return departure.wasSignalled
            ? "The running sketch crashed (signal \(departure.status)) — the drawing is "
                + "frozen where it stopped. " + startAgainHint
            : "The running sketch exited on its own (code \(departure.status)) — the drawing "
                + "is frozen where it stopped. " + startAgainHint
    }

    /// 試聴の版が、誰も頼んでいないのに消えたことを名乗る行 ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///
    /// ``departedLine(_:)`` と同じく、終わり方と数字を載せる。違うのは、**作品のウィンドウが止まっていない**ことと、
    /// 次の一手 — 新しい版はまたプレビューで試される。
    static func auditionDepartedLine(_ departure: WatchSession.Departure) -> String {
        departure.wasSignalled
            ? "The version under audition crashed (signal \(departure.status)) — the preview is frozen "
                + "where it stopped, and the work's window keeps running the version it had. "
                + "Change the source and save, or ask for rebuild, to try it in the preview again"
            : "The version under audition exited on its own (code \(departure.status)) — the preview is "
                + "frozen where it stopped, and the work's window keeps running the version it had. "
                + "Change the source and save, or ask for rebuild, to try it in the preview again"
    }

    /// 送った版が、作品のウィンドウが乗り換える前に終わったことを名乗る行 (#3566)。前の本番は残っている。
    static func sentWithdrawnLine(
        _ departure: WatchSession.Departure, preview: WatchSession.PreviewAfterWithdrawal
    ) -> String {
        let how =
            departure.wasSignalled
            ? "crashed (signal \(departure.status))" : "exited on its own (code \(departure.status))"
        let kept =
            "The version sent to the work's window \(how) before the window switched to it — the work's "
            + "window keeps running the version it had"
        return switch preview {
        case .auditionGoesOn: kept + ", and the audition goes on in the preview"
        case .returned: kept + ", and the preview shows it again"
        case .rebuilds:
            kept + ". The preview could not go back to it, so the source is rebuilt to show it in both windows"
        }
    }

    /// 試聴の間に、作品のウィンドウが映していた版が消えたことを名乗る行 (#3565)。
    ///
    /// **「保存すれば起こし直す」とは言わない** — 試聴の間の保存は試聴の版しか起こさない。作品のウィンドウは最後の絵のまま
    /// 残り、試聴は続く。
    static func productionDepartedInAuditionLine(_ departure: WatchSession.Departure) -> String {
        let how =
            departure.wasSignalled
            ? "crashed (signal \(departure.status))" : "exited on its own (code \(departure.status))"
        return "The sketch in the work's window \(how) — the window keeps its last picture, and the "
            + "audition goes on in the preview"
    }

    /// 作り直しの結果の要約の次に出す、試聴の行 (#3565)。
    ///
    /// **試聴の版の記録で見る** — 見張りが試聴に入っているかでは見ない。試聴に入る前に読んだ版は、入った後に起きても
    /// 本番の版である ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。
    static func auditionLines(for outcome: BuildReport) -> [String] {
        outcome.audition == true && outcome.ok && outcome.launched ? [auditionStartedLine] : []
    }

    /// 試聴の中で読んだ版を、その試聴を出た後に捨てたことを名乗る行 ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。
    /// 作り直しの始まりの行 (``rebuildingLine``) の後にも、取りかかる前に捨てた回にも出る。
    ///
    /// **本番が走っていないときは「作品のウィンドウは今の版のまま」と言わない** — 走っている版が無い。
    static func auditionDiscardedLine(productionRunning: Bool) -> String {
        productionRunning
            ? "Dropped the version saved during an audition that has ended — the work's window keeps the "
                + "version it has. Change the source and save to show it there"
            : "Dropped the version saved during an audition that has ended — nothing is running in the "
                + "work's window. Change the source and save to start it there"
    }

    /// 試聴の中で頼んだ作り直し (`rebuild`) を、その試聴が終わったので捨てたことを名乗る行 (#3428)。捨てたものに保存した版が
    /// 無い回だけに出す (あれば ``auditionDiscardedLine(productionRunning:)``)。案内は保存でなく、要れば頼み直すこと。
    static func auditionRebuildDiscardedLine(productionRunning: Bool) -> String {
        productionRunning
            ? "Dropped the rebuild asked for during an audition that has ended — the work's window keeps the "
                + "version it has. Ask for rebuild again to rebuild it there"
            : "Dropped the rebuild asked for during an audition that has ended — nothing is running in the "
                + "work's window. Ask for rebuild again to start it there"
    }

    /// 試聴の版を起こしたことを名乗る行 (#3565)。端末の要約 (`Rebuilt: …`) の次に出す。
    static let auditionStartedLine =
        "Started under audition — only the preview shows it, and the work's window still runs "
        + "the version it had"

    /// 区画 `watch` を作れなかったことを名乗る行 (#3565)。
    static func requestFacetFailedLine(reason: String) -> String {
        "Could not set up the place for requests to the watcher (\(reason)) — auditioning cannot be "
            + "requested in this run"
    }

    /// 試聴の版が目録で自分の番号を名乗らなかったので止めたことを名乗る行 (#3565)。
    static let auditionUnidentifiedLine =
        "Stopped the version under audition — it does not name itself in the shared-frame manifest "
        + "(an older mokume library), so it cannot be told apart from the work's version. The "
        + "work's window keeps running the version it had"

    /// 試聴の版が共有面を作れず自分のウィンドウを開いたことを名乗る行 (#3565)。
    static let auditionFellBackLine =
        "The version under audition could not hand its frames to the preview, so it opened its own "
        + "window — the work's window keeps running the version it had"

    /// 試聴の版の絵をプレビューが受け取れないことを名乗る行 (#3565)。本番は畳まない。
    static let auditionUndeliverableLine =
        "The preview could not receive the frames of the version under audition — the work's window "
        + "keeps running the version it had"

    /// 強制終了しても消えなかったことを名乗る行。
    ///
    /// **番号を出す。** ここまで来ると道具にできることは無いので、落とすのは人である —
    /// 番号は `scripts/orphan-processes.sh` が出すものと同じ (#454)。
    static func abandonedLine(pid: Int32) -> String {
        "A sketch outlived being killed (PID \(pid)) — it has to be brought down by hand"
    }

    /// プレビューへ重ねる 1 行。**端末に出ている言葉だけで組む** — プレビューは端末の
    /// 代わりではないので、ここだけで名乗る事実を作らない。
    ///
    /// - Parameter holdingPrevious: 何かの世代が生きているか (``reportLines(_:holdingPrevious:)``
    ///   と同じ口)。
    /// - Returns: 通って起こせたら `nil` (``startingSketchLine`` は出し手の ``report`` が置く)。通らなかったら**出したままにする行** — 消すと
    ///   「保存したのに絵が変わらない」が「変えた結果が同じだった」と見分けられない。
    ///   **通って起こせなかった回も同じ理由で出す** — 畳むと、ウィンドウの側では「保存した → 絵が
    ///   止まっている → 何も出ない」になる ([#2574](https://github.com/mokume-metal/mokume/issues/2574))。
    static func notice(for outcome: BuildReport, holdingPrevious: Bool) -> String? {
        guard outcome.ok else {
            let line = "The build failed — " + (holdingPrevious ? holdingLine : nothingRunningLine)
            // **直す場所が分かる最初の `error:` の行を、2 行目に添える** (#3087)。無い失敗 (リンクの失敗など) は
            // 今の行のまま
            guard let error = outcome.firstErrorLine else { return line }
            return line + "\n" + error
        }
        return outcome.notStartedNotice
    }

    /// 道具が出すウィンドウ。
    ///
    /// **作品のウィンドウとプレビューは兄弟**で、同じ区画を独立に見る ([ADR-0032] 決定 1)。
    /// 親子にしないのは、作品がウィンドウを持たない日 (Syphon で外へ流すなど) にプレビューだけを
    /// 出せる形にしておくためである。
    ///
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    struct Viewer {
        /// 作品のウィンドウ。**道具の都合を何も載せない。**
        let window: SharedFrameWindow
        /// 制作を助けるウィンドウ。状態と印とつまみが載る。
        let preview: SharedFramePreview
        /// 起こした子の 1 枚目を待っているか (#2875)。
        let firstFrame = FirstFrameWait()
        /// 作品のウィンドウの持ち主としての、目録への名乗り ([#3919](https://github.com/mokume-metal/mokume/issues/3919))。
        let listing: WatchFrameListing

        func close() {
            listing.withdraw()
            window.close()
            preview.close()
        }
    }

    /// 最初の 1 回を始めるときの行。**いちばん長く待つのはここ**である (冷えた状態では
    /// 依存の解決から走る)。
    static let startingLine = "Building… (the first one takes a while)"

    /// 作り直しが通って子を起こし、その 1 枚目を待つ間にプレビューへ出す行 (#2875)。
    ///
    /// **端末の要約 (`Rebuilt: …`) と同じ事実だけを言う。** 起こしたことは要約の頭が名乗って
    /// おり、ここが足すのは「絵はまだ出ていない」ことで、それは作品のウィンドウを見れば分かる。
    static let startingSketchLine = "Rebuilt — starting the sketch…"

    /// 変化を見つけて作り直すときの行。
    static let rebuildingLine = "Change spotted — rebuilding…"

    /// 作り直す要求 (`rebuild`) で作り直すときの行 (#3428)。保存で気付いた
    /// 回の行 (``rebuildingLine``) と言い分ける — 中身を変えていないのに「変化を見つけた」と言わない。
    static let requestedRebuildingLine = "Rebuild asked for — rebuilding…"

    /// 見張りが自分の行を書く。
    ///
    /// **端末では、速さの行を消してから書く。** 走らせているスケッチは同じ 1 行を書き換え
    /// 続けているので (`FrameRateNotice`)、消さずに書くと作り直しの記録がその行の**途中から
    /// 続く**形になり読めなくなる ([#685](https://github.com/mokume-metal/mokume/issues/685))。
    ///
    /// **隔離を持たない。** 導き直しは作り直しの糸 (main actor の外) から依存の解決を名乗る (#3427)。
    ///
    /// **状態欄を描いている間は、その持ち主を通す** (#3423)。持ち主が状態欄を消してから書き、描き直す。
    nonisolated static func say(_ text: String, isTerminal: Bool = isatty(STDOUT_FILENO) != 0) {
        if let console = LiveConsole.current {
            console.say(text)
            return
        }
        print(line(text, isTerminal: isTerminal))
    }

    /// 見張りの様子を状態欄へ写す (#3423)。拍ごとに呼ぶ。状態欄を描いていなければ何もしない。
    static func observeStatus(_ session: WatchSession, viewer: Viewer?) {
        guard let console = LiveConsole.current else { return }
        let live = { (process: Process?) -> Int32? in
            guard let process, process.isRunning else { return nil }
            return process.processIdentifier
        }
        var glance = StatusBoard.WatchGlance()
        glance.running = Set([session.outgoing, session.child, session.auditionChild].compactMap(live))
        glance.child = live(session.child)
        glance.audition = live(session.auditionChild)
        glance.waiting = live(session.waitingGeneration)
        glance.hasViewer = viewer != nil
        glance.windowPID = viewer == nil ? nil : session.windowShowsPID()
        glance.rebuilding = session.isRebuilding
        glance.lastBuildFailed = session.lastReport.map { !$0.ok } ?? false
        glance.stopping = session.stopRequested
        console.update { $0.observe(glance) }
    }

    /// 書く 1 行。
    ///
    /// ライブラリ側にも同じ綴りがあるが、道具からは使えない (外へ出していない)。
    /// 規約は文章で共有し、実装はそれぞれが持つ — 出すべきかどうかは、外から使う人が
    /// 現れてから決める。**同じ扱いだった `AtomicWrite` は、道具の側に使い手が 3 人
    /// 現れた時点で畳んだ** ([#989](https://github.com/mokume-metal/mokume/issues/989))。
    ///
    /// **行ごとに消す** (#2521)。理由のように複数行を 1 度に書くと、先頭の行しか消さない形では
    /// 2 行目以降に速さの行の残りが重なる。
    ///
    /// **消すのは 1 物理行だけでよい** (#3536)。速さの行は幅に収め、収まらなくても書く間だけ端末の
    /// 自動折り返しを切って書くので (`FrameRateNotice.rewriting`)、折り返して複数の物理行に
    /// ならない。**この側の行には折り返しを切る印を付けない** — 作り直しの記録や失敗の理由は
    /// 残る出力で、右で切ると読めなくなる。
    nonisolated static func line(_ text: String, isTerminal: Bool) -> String {
        guard isTerminal else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "\r\u{1B}[2K" + $0 }.joined(separator: "\n")
    }
}

/// 起こした子の 1 枚目を待っているか ([#2875](https://github.com/mokume-metal/mokume/issues/2875))。
///
/// **畳むのは、待ちを置いた後にそのウィンドウが乗り換えた世代の 1 枚目だけである。** ウィンドウの 1 枚目の合図は
/// 世代の印を持たない (目録も同じ)。最初の世代は絵が来る前に採用されるので、`setup()` の最中に
/// 保存すると、前の子が遅れて出した 1 枚目の合図が、新しい子を待っている間に来る。待ちを置いた後の
/// 乗り換えをウィンドウごとに見ていれば、それは新しい子の世代である — 子を起こしてから待ちを置くまでの
/// 間に中断点は無く、新しい子の目録がそれより先に採用されることはない。
///
/// 作り直しが始まった後に前の子の合図が遅れて来ても畳まない。畳むと、作り直しの行が消える。
@MainActor
final class FirstFrameWait {
    /// 合図を出すウィンドウ。2 つのウィンドウは独立に世代を乗り換える。
    enum Pane: Hashable { case window, preview }

    private(set) var waiting = false
    /// 待ちを置いた後に世代を乗り換えたウィンドウ。
    private var promoted: Set<Pane> = []

    /// 子を起こした。1 枚目が出るまで、起こしている行を残す。
    func wait() {
        waiting = true
        promoted = []
    }

    /// 別の行が上書きした (作り直しが始まった・結果を名乗った・子が消えた)。もう待たない。
    func settle() { waiting = false }

    /// ウィンドウが出す世代を乗り換えた。
    func promoted(_ pane: Pane) {
        if waiting { promoted.insert(pane) }
    }

    /// ウィンドウが 1 枚目を出した。**待ちを置いた後にそのウィンドウが乗り換えた世代のときだけ `true`** を返し、
    /// 待ちを下ろす。
    func shown(_ pane: Pane) -> Bool {
        guard waiting, promoted.contains(pane) else { return false }
        waiting = false
        return true
    }
}
