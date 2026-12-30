// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import mokume

/// 保存したら作り直して差し替える、その中身。
///
/// ループとシグナルの扱いは ``WatchCommand`` に置き、ここは判断だけを持つ —
/// 作り直しとプロセスの起動は差し替えられるようにしてあるので、検査は実際に
/// ビルドを走らせずに「何をどの順で決めるか」を確かめられる。
///
/// ## 所要時間を分けて測る
///
/// **合計だけを見ていると律速を推測で決めて外す。** 気付いてから始めるまで / 作り直し /
/// 差し替え / 新しい絵が出るまで の 4 つに分けて刻み、どの構成で測ったかも併せて出す。
/// 足し算と重なりは ``BuildReport/Timings`` が持つ。
@MainActor
final class WatchSession {
    /// 差し替えられる外側。
    struct Hooks {
        /// 作り直して、走らせるものの場所まで決める。
        ///
        /// **作り直しと解決を 1 本にしてある。** 別々の口にしていたときは、`live` が
        /// 一方にだけ構成や置き場を渡す形が書けてしまい、**名乗ったものと実際に起動する
        /// ものが食い違った** (#680 が構成で踏んだ形)。抱き合わせれば、その組み合わせを
        /// 書けなくできる。
        ///
        /// **待つのは main actor の外である。** 見張りは巡回の中からこれを呼ぶので、ここで
        /// 塞ぐと `swift build` のあいだ画面が凍る (#834)。
        ///
        /// **`@Sendable` にはしない。** 境界を越えるのは ``live(context:)`` の内側だけで、
        /// ここを送れる形にすると**検査の替え玉が main actor の数を数えられなくなる** —
        /// 外へ出す場所は 1 箇所に閉じておく。
        ///
        /// **起こせなければ投げる。** 記録の形へ直すのは ``WatchSession`` の側である —
        /// ここで直す形だった頃は、`try?` が理由を捨てて記録の `output` が空になった
        /// ([#1100](https://github.com/mokume-metal/mokume/issues/1100))。
        var rebuild: (URL) async throws(CommandFailure) -> RunCommand.Rebuilt
        /// 走らせる。世代の刻印と、速さの名乗り (一緒に出す構成の名前) を渡す。
        ///
        /// **起こせなければ投げる** (``rebuild`` と同じ)。記録の形へ直すのは ``WatchSession`` の
        /// 側である — `nil` を返す形だった頃は、`try?` が理由を捨て、記録には `launched: false`
        /// だけが残って `output` にも端末にも理由が出なかった
        /// ([#2521](https://github.com/mokume-metal/mokume/issues/2521))。
        var launch: (URL, URL, String?, String?) throws(CommandFailure) -> Process
        /// 時計の読み (秒)。**取るのは 2 つの読みの差だけである** — 記録に載るのは所要時間
        /// (`detect_ms` など) で、時刻そのものは書かない。
        ///
        /// **眠っている間は進まない時計で読む** (本番は `systemUptime`)。壁時計だと、眠りを
        /// 挟んだ所要時間が眠った分だけ膨らみ、時刻の巻き戻しで負になる — 記録の形
        /// (`Schemas/build-status.schema.json`) は 4 つの所要時間とも 0 以上を約束している
        /// ([#1940](https://github.com/mokume-metal/mokume/issues/1940))。
        var now: () -> Double
        /// 監視しているソースの世代。
        ///
        /// **待つのは main actor の外である** (``rebuild`` と同じ)。世代は資材の中身から導くので、
        /// 大きな資材を置いた・書き換えている間は 1 回に数百 ms かかる — main actor で取ると、
        /// そのあいだ道具のウィンドウが止まる ([#2518](https://github.com/mokume-metal/mokume/issues/2518))。
        /// `@Sendable` にしない理由も ``rebuild`` と同じで、外へ出すのは
        /// ``live(resolver:running:dependencies:stamps:keepTime:recording:progress:assetBundles:rebuilding:)`` の内側だけに閉じる。
        var stamp: (URL) async -> String?
        /// 走っている作り直しを止めると決め、いま走っている子を返す。**居なければ `nil`。**
        ///
        /// **撃つのは ``WatchSession`` である。** 期限つきで落とす判断はスケッチを止める
        /// 側と同じ 1 つを使う ([#1147](https://github.com/mokume-metal/mokume/issues/1147))。
        /// 既定は「何も走っていない」 — 替え玉の作り直しは子を起こさない。
        var stopRebuild: () -> Process? = { nil }
        /// 次に起こす子へ渡す、作者の時計のファイル (`--keep-time`) の場所と、その子が読むだけか (``ClockChoice``) を選ぶ
        /// (#3428・#4070)。
        ///
        /// **どの子にどの番号を渡すかは ``WatchSession`` が決める** (本番と試聴の場所・起こし直し)。起こす口 (``launch``) の
        /// 直前に呼ぶ。旗の無い見張りでは何もしない。
        var selectClock: (ClockChoice) -> Void = { _ in }

        /// 次に起こす子へ渡す時計 (``selectClock``)。
        struct ClockChoice: Equatable {
            /// 場所の番号。`0` は旗の場所、`n` は同じディレクトリの `<旗の場所>-n`。
            var place: Int
            /// 読むだけで書かないか (``StartupReads/keepTimeReadOnly``)。本番の場所を受ける試聴の子だけが立てる。
            var readsOnly = false
            /// 読むだけの子が従う本番の子の番号 (``StartupReads/keepTimeFollows``・#3566)。読むだけの子にだけ渡す。
            /// `0` は走っている本番が居なかった。
            var follows: Int32? = nil
        }

        /// 呼ばれ方から、導き手ごと組む。
        ///
        /// **見張りの口 (``WatchCommand``) はこれを使わない。** あちらは見張り始める前に
        /// 1 度導いて置き場を名乗る必要があるので、導き手を自分で組んで
        /// ``live(resolver:running:dependencies:stamps:keepTime:recording:progress:assetBundles:rebuilding:)`` へ渡す — 組むのを 2 度にすると、初回だけ `swift` が余分に起きる (#1067)。
        static func live(in directory: URL, invocation: Invocation) -> Hooks {
            // **1 つを作り直しと止める口で分け持つ。** 止めると決めたら二度と起こさない —
            // 止めるのは見張りが終わるときだけなので、それで足りる (#1147)
            let running = RunningBuild()
            return live(
                // **資材の宣言は見ない。** ここは見張りの口 (``WatchCommand``) を通らずに組む形で、
                // 資材の宣言を見るのは見張りの口が始める前に組む導き手 (``ResourceDeclaration/Once``)
                resolver: .live(
                    in: directory, invocation: invocation, running: running,
                    afterReading: { _ in }),
                running: running,
                dependencies: RunCommand.dependencyNotice(say: { WatchCommand.say($0) }))
        }

        /// - Parameter resolver: 宣言から土台と置き場を導く者。**宣言が変わるまで持ち回る** —
        ///   導くのに `swift` を 2 本起こすので、作り直しのたびに払うと保存から絵が変わるまでに
        ///   丸ごと乗る ([#1067](https://github.com/mokume-metal/mokume/issues/1067))。
        /// - Parameter running: 走っている `swift` を掴む先。**導き手と同じものを渡す** —
        ///   止めると決めた後に導き直しが `swift` を起こすと、それが新しく置き場の鍵を握る (#1147)。
        /// - Parameter dependencies: 作り直しのたびに道具と固定の版の食い違いを読み、変わったときだけ名乗る手 (#4074)。
        ///   **見張りは起動の行で読んだものと同じものを渡す。** 既定値は持たない — 渡し忘れた口を組めなくする。
        /// - Parameter keepTime: 作り直しをまたいで作者の時計を渡すファイルの絶対パス (`watch --keep-time`)。
        ///   起こす子ごとに環境変数で渡す (``StartupReads/keepTime``・#2414)。省けば渡さない。
        /// - Parameter recording: 記録の行き先の絶対パス (`watch --record`)。起こす子ごとに、世代の番号つきの
        ///   行き先を環境変数で渡す (``StartupReads/record``・``ReplayRequest/generation(of:number:)``・#3570)。
        ///   省けば渡さない。
        /// - Parameter stamps: 世代の読み手。**1 つを持ち回る** — 属性の変わらないファイルを
        ///   巡回のたびに読み直さないための控えを持つ (資材の置き場の大きなファイル・#2312)。
        ///   渡すのは検査だけである (要約を塞いで、待っている間に main が進むかを見る)。
        /// - Parameter progress: 作り直しの段数を読むたびに呼ぶ口 (#4121)。**作り直しの糸から呼ぶ** —
        ///   main actor へ届けるのは受け手 (``BuildProgressMailbox``) の仕事である。省けば読まない。
        /// - Parameter assetBundles: 子に渡す探してよい包みの持ち回り (``AssetScope/Carried``・#4038)。渡すのは検査だけである
        ///   (偽の問いを持たせる)。省けば本物の問いを、`running` に掴ませて期限つきで起こす (作り直しを止めると一緒に止まる)。
        /// - Parameter rebuilding: 作り直す手。**渡すのは検査だけである** (`swift build` を走らせずに、作り直しの後の段取りが
        ///   起こす子へ届くまでを通す)。省けば `RunCommand.rebuild`。
        /// - Parameter console: 状態欄を描く端末の持ち主 (#3423)。在れば子ごとに擬似端末を開いて出力を受け、子に答えを頼む。
        ///   開けなかった子は今までどおり端末を継ぐ。省けば継がせる。
        static func live(
            resolver: BuildResolver, running: RunningBuild,
            dependencies: DoctorCommand.MismatchNotice,
            stamps: SourceStamp.Reader = SourceStamp.Reader(), keepTime: String? = nil,
            recording: String? = nil, progress: (@Sendable (BuildProgress) -> Void)? = nil,
            assetBundles given: AssetScope.Carried? = nil,
            rebuilding: (@Sendable (URL, BuildResolution) -> Result<RunCommand.Rebuilt, CommandFailure>)? = nil,
            console: LiveConsole? = nil
        ) -> Hooks {
            // 起こした子の数。**作り直しは記録の切れ目**で、世代ごとに別の行き先を渡す (#3570)
            let generations = recording.map { RecordGenerations(destination: $0) }
            // 時計を渡す場所。起こす子ごとに見張りが選ぶ (``selectClock``・#3428)
            let clock = ClockPlace(keepTime)
            // 子に渡す探してよい包み (#4038)。建つたびに作り直しの糸で決め直し、子を起こす口が読む。
            // **問いは作り直しと同じ `running` に掴ませる** — 見張りが終わるときに作り直しを止めると、問いも止まり、
            // 置き場の鍵を握ったまま残らない (#1147)
            let assetBundles =
                given ?? AssetScope.Carried(asking: { BundleCommand.askSwiftPM($0, in: $1, running: running) })

            return Hooks(
                rebuild: { directory throws(CommandFailure) in
                    // **切り離して走らせる。** `RunCommand.rebuild` は隔離を外してあるので、
                    // ここで待っても main actor は空く — ADR-0010 決定 4 の「明示的に分離
                    // する」で、待ち行列は足していない (#834)
                    //
                    // **導き直しも同じ側で走らせる。** 宣言が変わった回に main actor で
                    // 導くと、そのあいだ画面が凍る (#1067)
                    //
                    // **誤りは `Result` に包んで持ち帰る。** `Task` の `value` は `any Error`
                    // を投げるので、そのまま投げると型が落ちる (ADR-0010 決定 7)
                    try await Task.detached(priority: .userInitiated) {
                        Result { () throws(CommandFailure) in
                            let resolved = try resolver.current()
                            let rebuilt: RunCommand.Rebuilt
                            if let rebuilding {
                                rebuilt = try rebuilding(directory, resolved).get()
                            } else {
                                rebuilt = try RunCommand.rebuild(
                                    in: directory, context: resolved.context, dependencies: dependencies,
                                    capturing: true,
                                    running: running, binPath: resolved.binPath, progress: progress)
                            }
                            // **いまの宣言に無い包みは、子に探させない** (#4038)。`run` と同じ口で決め、外す包みが
                            // 変わった回だけ 1 行名乗る
                            assetBundles.afterRebuild(
                                rebuilt, context: resolved.context, package: directory, say: { WatchCommand.say($0) })
                            return rebuilt
                        }
                    }.value.get()
                },
                launch: { executable, directory, stamp, rate throws(CommandFailure) in
                    // 置き場の元は導き手から取る。**資材の宣言の抜けだけは飲み込まない** (#3984) —
                    // ここで導き直しが走り、宣言が初めて読めた回の検査 (``ResourceDeclaration/Once``)
                    // が止めたら、子を起こさない。他の失敗は今までどおり「渡さない」へ倒す
                    let resolved: BuildResolution?
                    do throws(CommandFailure) {
                        resolved = try resolver.current()
                    } catch {
                        if case .resourcesNotDeclared = error { throw error }
                        resolved = nil
                    }
                    let process = Process()
                    process.executableURL = executable
                    process.currentDirectoryURL = directory
                    // **管を 1 本引く。** 道具のウィンドウが拾った出来事はここを通って子へ渡る
                    // ([ADR-0032] 決定 4)。継がずに親の標準入力を渡すと、書き込む先が
                    // 端末になってしまう
                    process.standardInput = Pipe()
                    // **端末なら子の出力を擬似端末で受け、状態欄の上に流す** (#3423)
                    let terminal = console?.openTerminal()
                    terminal?.attach(to: process)
                    // 観測は刻印を応答へそのまま載せる。読み手は刻印の変化で「保存した
                    // 内容が反映されたか」を待ち時間ではなく判定できる。組み立ては
                    // RunCommand が持つ — 子へ渡す環境の作り方を 2 通りにしない
                    //
                    // **ウィンドウの持ち主は自分だと伝える** (ADR-0032 決定 1)。子が共有面へ差し出し
                    // 上の管を読むのは、これと区画 `viewport` が揃ったときだけである。区画は
                    // ウィンドウを出せたときだけ置くので、出せなかった回の子は自分のウィンドウを開く (#2028)
                    process.environment = RunCommand.childEnvironment(
                        stamp: stamp, reportingRate: rate, viewportOwner: WatchSession.viewportOwnerName,
                        // **置き場の断片は元から読ませる** (#2517)。写しを読むと、元を保存しても
                        // 走らせたまま差し替わらない
                        assetOrigin: resolved?.context.assets.url?.path,
                        keepTime: clock.path, keepTimeReadOnly: clock.readsOnly, keepTimeFollows: clock.follows,
                        // 世代の名前は道具が作ったもので、子は記録でないものを置き換えない (#3999)
                        recording: generations?.next(), recordingGeneration: true,
                        assetBundles: assetBundles.current, terminalStatus: terminal != nil)
                    do {
                        try process.run()
                    } catch {
                        terminal?.abandon()
                        // **起こせなかった理由を捨てない** (#2521)。読み分けは `run` の口と同じ
                        // 1 つを使う — 場所が使えないのか・走らせるものが無いのか・在るのに
                        // 起こせないのか (#2314)
                        //
                        // **消えた、と名乗ってよいのは、渡される実行ファイルが作り直しの直後に建てた
                        // ものだけだから** (#2522・`RunCommand.launch` の前提と同じ)
                        throw RunCommand.launchFailure(
                            of: process, error: error,
                            executableMissing: .executableVanished(path: executable.path))
                    }
                    if let terminal {
                        terminal.launched(pid: process.processIdentifier)
                        console?.update { $0.launched(pid: process.processIdentifier) }
                    }
                    return process
                },
                now: { ProcessInfo.processInfo.systemUptime },
                stamp: { directory in
                    // **切り離して読む。** 読み手は錠で控えを守るので、どのスレッドから読んでも
                    // よい。待っている間 main actor は空く (#2518)
                    await Task.detached(priority: .userInitiated) {
                        stamps.current(for: directory)
                    }.value
                },
                stopRebuild: { running.stop() },
                selectClock: { clock.select($0) })
        }

        /// 作者の時計を渡すファイルの、次に起こす子へ渡す場所 (``selectClock``)。
        ///
        /// **同じディレクトリの中で名前を替える** (`clock` → `clock-1` → `clock-2` …)。見張りが終わるときは
        /// ディレクトリごと消す (``WatchCommand/removeKeepTimeFiles(_:)``) ので、替えた場所も置いていかない。
        final class ClockPlace {
            private let original: String?
            /// 次に起こす子へ渡す場所。旗の無い見張りでは `nil`。
            private(set) var path: String?
            /// 次に起こす子が読むだけか。
            private(set) var readsOnly = false
            /// 次に起こす読むだけの子が従う本番の子の番号。
            private(set) var follows: Int32?

            init(_ path: String?) {
                original = path
                self.path = path
            }

            /// 選んだ時計を、次に起こす子へ渡すものにする。場所の番号 `0` は旗の場所。
            func select(_ choice: ClockChoice) {
                path = original.map { choice.place == 0 ? $0 : $0 + "-\(choice.place)" }
                readsOnly = choice.readsOnly
                follows = choice.readsOnly ? choice.follows : nil
            }
        }
    }

    /// 子を止めた結果。
    nonisolated enum StopOutcome: Equatable, Sendable {
        /// 居なかった (まだ起こしていない・既に死んでいた)。
        case notRunning
        /// 頼んだら止まった。
        case terminated
        /// 頼んでも止まらないので、期限で強制的に落とした。
        case killed
        /// **強制終了しても消えなかった。** 置いていくしかない。
        ///
        /// `SIGKILL` は捕まえられないが、割り込めない待ち (GPU の中で固まった子など) に
        /// 入っているものは即座には消えない。**ここを `killed` と名乗ると「置いていかない」
        /// が黙って破れる**ので、別の結果として持つ (#732)。
        ///
        /// 番号を載せるのは、**残ったものを人が落とせるようにする**ためである
        /// (`scripts/orphan-processes.sh` が出すものと同じ数字)。
        case abandoned(pid: Int32)
    }

    /// 子が、道具の知らないところで消えたこと。
    ///
    /// **道具が止めた終わり方 (``StopOutcome``) とは別の出来事である。** あちらは道具が
    /// 起こした結果を名乗るもので、こちらは**誰も頼んでいないのに居なくなった**ことを言う。
    struct Departure: Equatable {
        /// 終了コード。合図で落ちたときは合図の番号。
        var status: Int32
        /// 落ちたのか (`true`)、自分から終わったのか (`false`)。
        ///
        /// **読む人が次にすることが変わる。** 落ちたのなら端末を遡る先があり、自分から
        /// 終わったのならスケッチの側にそう書いてある。
        var wasSignalled: Bool
        /// **最初の絵を出す前に**、失敗で (0 以外の終了コードか合図で) 終わったか
        /// ([#3172](https://github.com/mokume-metal/mokume/issues/3172))。
        ///
        /// 走っていた子が自分で消えたのとは別の出来事で、**起こせなかった**回として扱う。終了コード 0 で
        /// 終わった子は、絵を出す前でも含めない — 自分から終わるのは起動の失敗ではない。
        var failedToStart = false
        /// 起動できなかった回に、前の版を残して現役に戻したか。**戻したなら、前の版の頼みも台でそのまま効く。**
        var keptPrevious = false
        /// 起動できなかった回の記録 (`failedToStart` のときだけ)。**区画に書いたのと同じもの**で、端末とプレビューの
        /// 言葉はここから組む。手前に作り直しの失敗の記録が挟まっていたときは書かないが、言葉の材料としては持つ。
        var report: BuildReport?
        /// 起こし直す要求 (`restart`) で起こした子が最初の絵の前に終わった回の理由 (`failedToStart` のときだけ・
        /// #3428)。**この回は記録を書かない** (``report`` は `nil`) —
        /// 作り直していないので、区画 `build` の記録は前の作り直しのものである。端末とプレビューは起こし直しの失敗として名乗る。
        var restartFailure: String?
        /// 送った子 (#3566) が、作品のウィンドウがその子へ乗り換える前に終わり、前の本番を現役に戻したか。**1 枚目を出したか
        /// (プレビューが映したか) によらない** — 作品のウィンドウはまだ前の本番を映しているので、前の本番を止めない。
        /// 在れば ``keptPrevious`` も立ち、起動の失敗の記録は書かない。中身は、その後のプレビューの行き先。
        var sentWithdrawn: PreviewAfterWithdrawal?
    }

    /// 送った子を取り下げた後の、プレビューの行き先 (``withdrawSend(afterLosing:)``)。
    enum PreviewAfterWithdrawal {
        /// 試聴に居る。プレビューは試聴のもののまま (#3566)。
        case auditionGoesOn
        /// 試聴を出ている。プレビューも前の本番へ戻した (#4389)。
        case returned
        /// 試聴を出ていて、前の本番へ戻せない。出た時点のソースを本番として作り直す (``Left/rebuilds`` と同じ扱い)。
        case rebuilds
    }

    /// 止まるのを待つ上限 (秒)。
    ///
    /// **3 秒という値に意味があるのではなく、桁が離れていることに意味がある** — 素直に
    /// 終わるスケッチは数ミリ秒で消え、応えないものは永久に消えない。人が「固まった」と
    /// 感じる前に決着する側へ寄せる。
    nonisolated static let defaultStopTimeout: TimeInterval = 3

    /// 見張りを**終えるとき**に、止まるのを待つ上限 (秒)。
    ///
    /// **撮っていた動画を閉じ終えるまで待つ** ([#1219])。スケッチは `SIGTERM` を受けると
    /// 後始末 (動画を閉じる) を済ませてから終わるが、それは 3 秒に収まらない — 閉じる側の
    /// 期限 (``RecordingDeadline/longestFinishSeconds``) の上に、いつもの ``defaultStopTimeout``
    /// を足す。数字を写さないのは、閉じる側の期限が動いたときに黙って割れないためである。
    ///
    /// **延ばすのは終えるとき (``end()``) だけ。** 差し替えと作り直しの中断は保存のたびに
    /// 払う待ちなので ``defaultStopTimeout`` のまま置く — 応えないスケッチがあると、保存のたびにその分固まる
    /// ([#732](https://github.com/mokume-metal/mokume/issues/732))。差し替えで閉じきれなかった
    /// 動画は、次の世代が撮り直す。
    ///
    /// [#1219]: https://github.com/mokume-metal/mokume/issues/1219
    static let defaultFinishTimeout: TimeInterval =
        RecordingDeadline.longestFinishSeconds + defaultStopTimeout

    /// 強制終了した後に、消えるのを待つ上限 (秒)。
    ///
    /// **短く取る。** `SIGKILL` は届けば即座に効くので、ここで長く待って得るものが無い —
    /// この待ちは差し替えのたびにも払うので、最悪値をそのぶん押し上げる。
    nonisolated static let killGrace: TimeInterval = 0.5

    /// スケッチのパッケージの場所。ビルドと世代の判定はここで行う。
    let directory: URL
    /// 区画の基準。**パッケージの場所とは別の軸** — スケッチは `MOKUME_WORK_DIR` に従って
    /// 観測を書くので、作り直しの記録も同じ側へ置かないと読み手から見て割れる (#331)。
    let facetBase: URL
    /// 見張り始めたときの土台 (構成と置き場と product)。
    ///
    /// **構成だけを持っていた頃は、置き場を足したときに片方だけ渡す形が書けた。**
    /// 抱き合わせた値で持てば、作り直しと解決が必ず同じものから出る。
    ///
    /// **作り直しはこれを読まない。** 宣言は編集されうるので、作り直しが使う土台は
    /// ``BuildResolver`` が宣言の世代ごとに導く (#1067)。ここに残っているのは、
    /// 宣言によらないもの (構成の名乗り) と、**導く前に倒れた回**の置き場だけである。
    let context: BuildContext
    /// 名乗るときの構成の名前。選ばれていなければ既定の名前。
    var configurationName: String { context.configurationName }

    /// 子のウィンドウを持つ道具としての名乗り (`StartupReads.viewportOwner` の値)。
    nonisolated static let viewportOwnerName = "\(Command.name) \(Command.Verb.watch.rawValue)"
    private var hooks: Hooks

    /// いま走らせている子。
    ///
    /// **入れ替わったら、消えたことの名乗りは畳む。** 止めるのも差し替えるのもここを通る
    /// ので、印を下ろす場所はこの 1 つで足りる (``departed()``)。
    private(set) var child: Process? {
        didSet { hasNamedDeparture = false }
    }

    /// 止めている最中の ``child``。**死んでから ``child`` を外すまでの間、``departed()`` が
    /// 「勝手に消えた」と名乗らないための印である** ([#2576](https://github.com/mokume-metal/mokume/issues/2576))。
    private var stoppingChild: Process?

    /// 作り直し (`hooks.rebuild`) の中か。**止められる作り直しは、ここに居る間だけである。**
    ///
    /// ``isRebuilding`` は子の差し替えまで含めて立つので、差し替えの最中に作り直しを止めようと
    /// すると、走っている作り直しが無いのに「止めた」記録が建ち終えた回に付く。
    private var isBuilding = false

    /// 退役待ちの子。**画面が新しい世代へ入れ替わるまで、走らせておく。**
    ///
    /// 止めてから起こすと、新しい子が最初のフレームを焼くまで絵が途切れる (手元では
    /// **417 ms**・[#1142](https://github.com/mokume-metal/mokume/issues/1142))。順序を入れ替えて
    /// **重ねるのは 1 世代だけ**で、次の差し替えが来たときに残っていたらそこで必ず止める。
    ///
    /// **消えたことは名乗らない。** 止めるつもりで生かしているので、``departed()`` が見るのは
    /// ``child`` だけである。
    private(set) var outgoing: Process?

    /// 世代を重ねるか。**ウィンドウを出せた見張りだけが重ねる。**
    ///
    /// 入れ替わりの合図は道具のウィンドウから来るので ([ADR-0032] 決定 1)、ウィンドウが出せなかった実行では
    /// 誰も知らせてくれない — そこでは今までどおり、止めてから起こす。
    var overlapsGenerations = false

    /// 道具のウィンドウへ、「いま映している世代を手放した」と伝える口 ([#2983](https://github.com/mokume-metal/mokume/issues/2983))。
    ///
    /// 台は、畳まれた世代・もう居ない世代のカーソルの頼み (捕まえる・隠す) を、読み直す契機が来ないまま
    /// 持ち続ける。受け取れない世代の知らせ (#2928) は台が自分で気付くが、次の 3 つは台を通らないので、
    /// ここから伝える — 倒れた子 (``retireAfterFallback()``)・子の離脱 (``departed()``)・乗り換えの合図が来ない
    /// まま次の保存が来て映っている世代を畳んだ回 (``rebuild``)。ウィンドウを出せた見張りだけが繋ぐ
    /// (``WatchCommand``)。**頼みを下ろすだけで、最後の絵も入力の宛先も変えない。**
    ///
    /// **引数は、手放す世代の子の番号である** (#2982)。台は、いま映している世代の目録が名乗る番号と照合し、
    /// 手放す世代でなければ当てない (映っている生きた世代の頼みを手放させない)。まだ採っていない目録も、
    /// 手放した番号のものは生まれたときから手放した扱いにする (離脱の知らせが台の拍より先に来ても、死んだ子へ
    /// 乗り換えて頼みを読まない)。
    var relinquishesDisplay: ([Int32]) -> Void = { _ in }

    /// 道具のウィンドウへ、「この世代へは乗り換えない」と伝える口 ([#3172](https://github.com/mokume-metal/mokume/issues/3172))。
    ///
    /// 起動に失敗した新しい版を捨てて前の版を現役に戻した回(``departed()``)だけが呼ぶ。台は、失敗した子が
    /// 1 枚書いてから死ぬと、動いている前の版でなくその子の最後の絵へ乗り換える。引数は失敗した子の番号。
    var abandonsIncoming: ([Int32]) -> Void = { _ in }

    /// 道具のウィンドウへ、「新しい子を起こした」と伝える口 ([#3172](https://github.com/mokume-metal/mokume/issues/3172))。
    ///
    /// 引数は起こした子の番号。台は、乗り換えないと決めた世代 (``abandonsIncoming``) と手放した世代
    /// (``relinquishesDisplay``) の番号の覚えからこの番号を外す — 番号は使い回されるので、残すと同じ番号を得た
    /// 新しい子の目録を黙って捨て、その子の頼みを読まない。
    var expectsGeneration: ([Int32]) -> Void = { _ in }

    /// 世代の子の番号。居なければ空。
    private func generationPIDs(of process: Process?) -> [Int32] {
        process.map { [$0.processIdentifier] } ?? []
    }

    /// 新しい絵が出るまでを測っている、差し替えを始めた時刻。**測らない回は `nil`。**
    ///
    /// 置くのは ``finish(_:)`` の中だけで、どの記録を書いても置き直す — 起こした後に
    /// 作り直しの失敗や途中停止の記録で上書きされたら、待っていた数字の行き先はもう無い。
    private var firstFrameSince: Double?
    /// 最後に起こした世代が、まだ画面へ乗り換わっていないか。
    private var awaitingPromotion = false
    /// 乗り換えの合図を 1 度でも受けたか。
    ///
    /// **受けるまでの合図は、絵が出た時点を指さない。** 出している世代が無い台は 1 枚目を
    /// 待たずに乗り換える (`SharedFrameStage.promoteIfReady()`) ので、最初に目録を置いた
    /// 世代の合図は「絵が出た」ではなく「目録が読めた」になる。
    private var hasSeenPromotion = false

    // MARK: - 試聴 (#3565)

    /// 試聴に入っているか ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///
    /// **入っている間、保存はプレビューだけを新しい版にする。** 作品のウィンドウが映す本番の子 (``child`` と、乗り換えを
    /// 待つ間の ``outgoing``) は止めず、新しい版は ``auditionChild`` に起こす。入るのも出るのも、区画 `watch` の
    /// 要求である (``answerRequests()``)。**入らない見張りは、この分岐を 1 度も通らない。**
    private(set) var isAuditioning = false

    /// 試聴に入った回数。**入るたびに増やす** — 保存の役を、読んだ時点の試聴の 1 回に結び付ける
    /// ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。読みや作り直しの最中に出て入り直しても、前の試聴で
    /// 読んだ版を新しい試聴の版にしない。
    private var auditionCount = 0

    /// いま世代を読み始めたら、その読みが拾う保存に付ける役。試聴に入っていれば、その試聴の番号 (``auditionCount``)。
    /// 本番の版なら `nil`。
    ///
    /// **保存の役は、その保存を拾った読みを始めた時点で決める** ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。
    /// 役は保存ごとに決まる — 同じ中身へ戻した保存も、戻した保存を拾った読みが役を決める。作り直しの完了時には決めない —
    /// 決めると、試聴の中で保存してから出るまでの時刻で、同じ保存の役が変わる (作り直しの最中に出た回だけ本番になる)。
    /// 試聴の中で読み始めた保存は、読みの最中・作り直しの最中・作り直しの後のどこで出ても試聴の版として捨て、本番は
    /// 動かさない。本番のまま読み始めた保存は、その最中に試聴へ入っても本番の版になる。
    ///
    /// **読みの粒度ぶんの幅は残る** (2026-11-13 の決定) — 見張りがまだ読み始めていない保存は、出た後・入った後に読まれる
    /// ので、そのときの役になる。逆に、読みの最中に置いた保存は、走っている読みが拾えば、その読みを始めた時点の役になる
    /// (世代の読みは資材を読み終えてから値を返す)。作り直しの最中に読んだ保存も、その読みの役を控えて (``pending``)、
    /// 作り直しが済んだ後に控えた役のまま取りかかる。
    ///
    /// **例外は出る要求だけが作る** — 本番が居ない・プレビューを戻せないと決めた出る要求は、その試聴までの番号の版を
    /// 本番の版として作る (``sourceRebuildThrough``・``effectiveRole(_:)``)。
    private var readingRole: Int? { isAuditioning ? auditionCount : nil }

    /// 進行中の作り直しの、読んだ時点の役 (``readingRole``)。作り直していなければ、または本番の版なら `nil`。
    /// **いまの扱いは ``effectiveRole(_:)`` で読む** — 出る要求が本番の版として引き継いだかもしれない。
    private var rebuildingAudition: Int?
    /// 進行中の作り直しの世代。作り直していなければ `nil`。出る要求が引き継ぐとき、世代の控えをこの版へ合わせる
    /// (同じ版を 2 度作り直さない・#3796)。
    private var rebuildingVersion: ReadVersion?
    /// 進行中の作り直しが、作り直す要求 (`rebuild`) で起きたか (#3428)。
    /// 口の側が、作り直しの始まりの行 (``willRebuild``) を頼まれた作り直しの言葉にするのに読む。
    private(set) var rebuildingRequested = false

    /// 出る要求が「出た時点のソースを本番に作り直す」と決めた試聴の番号のうち、最も新しいもの (``Left/rebuilds``・
    /// ``Left/starts``)。**この番号までの試聴で読んだ版は、本番の版として作る** — 進行中の作り直しは本番の版として引き継ぎ、
    /// 控えた読み・読みの最中の版も本番の版として取りかかる (#3796)。本番の版の作り直しの最中に出た試聴 (``Left/building``)
    /// も、その作り直しが済んで本番が走っていなければ、ここへ足す (``auditionLeftWhileBuilding``)。
    private var sourceRebuildThrough = 0

    /// 本番の版の作り直しの最中に出た試聴の番号 (``Left/building``)。その作り直しが済んだときに、試聴の中で読んだ版の扱いを
    /// 決める: 本番が走っていれば捨てて名乗り、走っていなければ (作り直しの失敗・起こせない) 本番の版として作る (#3796)。
    private var auditionLeftWhileBuilding: Int?
    /// そのときプレビューを戻せなかったか。**その作り直しの版が本番にならないと決まったら、戻せるかを見直す**
    /// (``settleStuckPreview()``・#4388)。作り直しの版が映れば下りる。
    private var leftWithStuckPreview = false

    /// 役 `role` の版を、いまどう扱うか。試聴の版なら番号、本番の版なら `nil`。読んだ時点の役から、出る要求が本番の版へ
    /// 寄せた番号 (``sourceRebuildThrough``) だけを外す — **完了時に試聴に入っているかでは決めない。**
    private func effectiveRole(_ role: Int?) -> Int? {
        guard let role, role > sourceRebuildThrough else { return nil }
        return role
    }

    /// 試聴の子 — 試聴中に起こした最後の版。プレビューが映す。居なければ `nil`。
    ///
    /// **``child`` / ``outgoing`` の意味は変えない。** あれは作品のウィンドウに映る本番の側の枠で、入れ替わりの合図・
    /// 倒れた知らせ・子の離脱は本番だけを見る。試聴の子がこれらで終わっても本番を畳まないのは、そのためである。
    private(set) var auditionChild: Process?

    /// 試聴の子として起こした子の番号。**死んだ子を含む。** 作品のウィンドウが採らない目録を選ぶ (``windowAccepts(pid:)``)。
    /// 試聴を出た後、次の通常の差し替えで空にする。
    private(set) var auditionPIDs: Set<Int32> = []

    /// プレビューが映す試聴の世代の子の番号。試聴の子を起こすたびに更新し、試聴を出ると `nil` に戻す。
    /// 立っている間のプレビューは、この番号の目録だけを採る (``previewAccepts(pid:)``)。
    private(set) var previewFollowing: Int32?

    /// 試聴の子が消えたことを既に名乗ったか。**子を起こすと下りる。**
    private var hasNamedAuditionDeparture = false
    /// 止めている最中の ``auditionChild`` (``stoppingChild`` と同じ役)。
    private var stoppingAudition: Process?

    /// 起こした子ごとの、ソースの世代の刻印。応答 (``WatchReport``) が名乗る。生きている子のぶんだけ持つ。
    private var launchStamps: [Int32: String] = [:]
    /// 起こした子ごとの、その子を起こした実行ファイルを建てた作り直しの通し番号 (``buildCount``)。生きている子のぶんだけ持つ。
    /// 起こし直す要求は、これが置き場の版 (``built``) の番号と同じ子だけを起こし直す。
    private var launchBuilds: [Int32: Int] = [:]

    /// 本番の世代の目録を、プレビューの台に押し出させず覚えさせる口 (``returnsPreviewToGeneration`` の戻り先)。
    /// 空で外す。ウィンドウを出せた見張りだけが繋ぐ (``WatchCommand``)。
    var holdsPreviewGeneration: ([Int32]) -> Void = { _ in }

    /// 試聴を出るとき、プレビューを本番の世代へ戻す口。引数は本番の子の番号で、戻れたかを返す。
    var returnsPreviewToGeneration: (Int32) -> Bool = { _ in false }

    /// 送るとき、作品のウィンドウに試聴の子の目録を採らせる口 (#3566)。引数は試聴の子の番号で、採らせたか (もう映している・
    /// 控えた) を返す。乗り換えるのは台の普段の経路で、試聴の子が 1 枚書いていれば次のリフレッシュで映り、乗り換えの合図
    /// (``generationPromoted(pid:)``) が前の本番を止める。ウィンドウを出せた見張りだけが繋ぐ (``WatchCommand``)。
    var windowAdoptsGeneration: (Int32) -> Bool = { _ in false }

    /// 区画 `watch` の要求。**``serveRequests()`` を呼ぶまでは答えない。**
    private var requests: RequestFile<WatchRequest>?
    /// 要求に答えている最中か。**要求は 1 本ずつ処理する** (``answerRequests()``)。
    private var isAnswering = false

    /// 作品のウィンドウが映している世代の、目録が名乗る子の番号。映していない・番号を名乗らない子 (古いライブラリ) は `nil`。
    /// ウィンドウを出せた見張りだけが繋ぐ (``WatchCommand``)。**入る要求が、本番の子が番号を名乗るかを確かめるのに使う**
    /// (``WatchReport/Reason/unidentifiedGeneration``)。
    var windowShowsPID: () -> Int32? = { nil }

    /// 試聴の子の目録が番号を名乗らなかったか。**立ったら、巡回が試聴の子を止めて名乗る** (``stopUnidentifiedAudition()``)。
    private(set) var auditionIsUnidentified = false

    /// 本番が乗り換えの途中か。乗り換えを待つ世代が居る・乗り換えた後の前の世代がまだ止まりきっていない間は、
    /// 試聴の子を起こさない — 生きている子を「本番 + 試聴」の 2 つまでにする。
    private var isProductionSettling: Bool {
        (awaitingPromotion && child?.isRunning == true) || outgoing?.isRunning == true
    }

    /// 保留している試聴の作り直し — 本番が乗り換えを待っている間に着いた版 (``resumePendingAudition()``)。
    private struct PendingAudition {
        let executable: URL
        let stamp: String?
        /// `executable` を建てた作り直しの通し番号。
        let build: Int
        let buildOutput: String
        let detectMs: Double?
        let buildMs: Double
        /// 作り直す要求で起きた版か (#3428)。
        let requested: Bool
    }
    private var pendingAudition: PendingAudition?

    /// 試聴の中で最後に読んだ、ソースの世代 (試聴の版のもの)。試聴を出るときに控える。**ソースがこの世代のままの間は、作り直さない。**
    /// 出る要求は本番を動かさない — 世代の控えを本番の版へ戻した (``restoreProductionRecord()``) ので、そのままだと
    /// 次の拍が試聴の版を本番へ作り直してしまう。ソースが変わったら下ろす (``tick()``)。
    ///
    /// **控えるのは、見張りが試聴の中で読んだ版である** ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。
    /// 見張りがまだ読み始めていない保存は控えに入らない — 出た後に読むので本番の版になる (保存の役は、その保存を拾った読みを
    /// 始めた時点で決まる・``readingRole``)。読みや作り直しの最中に出た回は、その読んだ版を控える。試聴の中で読んだ版を、
    /// その試聴が終わった後で捨てるときも、その版へ寄せる (``discardAudition(saved:)``)。控えを下ろすのは、作り直しに取りかかる
    /// ときと、ソースが本番の版へ戻ったときである。
    ///
    /// **入り直しても下ろさない** — 下ろすと、入った拍の ``tick()`` が出た時点の版を試聴の子として起こす (入る要求は
    /// 何も起こさない約束・[#3794](https://github.com/mokume-metal/mokume/issues/3794))。中身を変えて保存すれば下りて、
    /// その版が試聴の子になる。
    private var unadoptedVersion: ReadVersion?

    /// 試聴に入っていない間に最後に書いた記録 — **本番の版の記録。** 試聴を出るとき、区画 `build` の記録をこれへ戻す。
    private var productionReport: BuildReport?
    /// 試聴の子ごとの、その子の版を起こした作り直しの記録 (#3566)。送ると、送った子の記録が本番の版の記録になる。起こし直した
    /// 試聴の子は同じ作り直しの成果物なので、前の子の記録を引き継ぐ。生きている子のぶんだけ持つ (``noteLaunched``)。
    private var auditionReports: [Int32: BuildReport] = [:]

    /// 送った子が、作品のウィンドウの乗り換えを待っている間の控え (#3566)。送る前の区画 `build` の記録を持ち、送った子が
    /// 乗り換えの前に終わったら戻す (``withdrawSend(afterLosing:)``)。**待っているかは ``isAwaitingSentWindow(_:)`` で読む**
    /// — 控えが残っていても、乗り換えが済んだ・本番の枠が入れ替わった後は待っていない。
    private struct SentHandover {
        /// 送った子。番号は使い回されるので、子そのもので比べる。
        let process: Process
        /// 送ったときの試聴の番号 (``auditionCount``)。出て入り直した試聴と見分ける。
        let audition: Int
        /// 送った子の版の記録。取り下げるとき、本番の記録がまだこれなら、送った後に本番の版を作り直していない。
        let sentReport: BuildReport
        let productionReport: BuildReport?
        let lastReport: BuildReport?
        /// 送る前の時計の場所 (``productionClock``・``auditionClock``)。
        let productionClock: Int
        let auditionClock: Int?
    }
    private var sentHandover: SentHandover? {
        didSet {
            // 待ちが解けたら、試聴を出た後も覚えさせていた前の本番 (``leaveAudition(_:into:)``) を外す
            if oldValue != nil, sentHandover == nil, !isAuditioning { holdsPreviewGeneration([]) }
        }
    }

    /// 1 枚目の絵を道具のウィンドウに出した世代の子の番号 ([#3172](https://github.com/mokume-metal/mokume/issues/3172))。
    ///
    /// **「絵を出す前に終わった」の根拠はこれである。** 乗り換えの合図 (``hasSeenPromotion``) は使えない —
    /// 出している世代が無い台は 1 枚目を待たずに乗り換えるので、最初の世代の合図は「目録が読めた」で、
    /// `setup()` の前に来る。起こした世代が生きている間だけ覚える (``generationShown(pid:)``・
    /// ``rebuildAndReplace(stamp:audition:initial:requested:saved:)``・
    /// ``launchAudition(executable:stamp:buildOutput:detectMs:buildMs:relaunchStarted:)``)。
    private var shownPIDs: Set<Int32> = []
    /// 道具のウィンドウが知らせてくれない世代として扱った子の番号 ([#3222](https://github.com/mokume-metal/mokume/issues/3222))。
    /// 自分のウィンドウへ倒れたと知らされた子 (``retireAfterFallback()``) と、道具のウィンドウが絵を受け取れないと知らされた子
    /// (``retireAfterUndeliverable(waiting:pid:)``) である。**この子は ``shownPIDs`` に入れない** — 台は何も言えない
    /// ので、1 枚目の前に終わったかは子の起動中の印で読む(``hasShownFirstFrame(_:)``)。倒れた目印
    /// (`.fell-back.<pid>`) は見た時に消すので、見たことをここへ控える。
    private var stageSilentPIDs: Set<Int32> = []
    /// 最後に起こした子の道具の名前。起動できなかった回の理由に使う。
    private var launchedTool: String?

    /// 消えたことを既に名乗ったか。**子が入れ替わると下りる。**
    private var hasNamedDeparture = false
    /// いま作り直しているか。
    ///
    /// **作り直しが main actor を塞がなくなったので、印が要る。** 巡回は 0.25 秒ごとに
    /// 来るので、これが無いと 1 つの変化に対して何本もの `swift build` が並ぶ (#834)。
    private(set) var isRebuilding = false
    /// 終われと言われたか。
    ///
    /// **作り直しを待っている間に、巡回が抜けうる。** 待ちが main actor の外へ出たので、
    /// 合図を受けた巡回はビルドの終わりを待たずに畳まれる (#834) — そこで子を起こすと、
    /// **誰も止めない子が残る** (#454 の孤児と同じ形)。
    ///
    /// 立てるのは口の側 (``WatchCommand/step(_:viewer:stopped:)``) である。**``stop()`` では
    /// 立てない** — あれは差し替えのたびにも通るので、終わりの意味を載せると保存のたびに立つ。
    private(set) var stopRequested = false
    /// 作り直しを途中で止めたときに書いた記録。**立っていたら、作り直しの続きは何も決めない。**
    ///
    /// 止めた作り直しも、いずれ終了コードを持って戻ってくる — そこで失敗として書き直すと、
    /// 「途中で止めた」が「壊れていた」に化ける (#1147)。
    private var stoppedReport: BuildReport?
    /// いまの作り直しを始めた時刻。止めた回の所要時間に使う。
    private var rebuildStartedAt: Double?
    /// 止まるのを待つ上限 (秒)。**検査から縮める** — 既定で待つと、期限を確かめる検査が
    /// そのぶん遅くなる。
    let stopTimeout: TimeInterval
    /// 見張りを終えるときに、止まるのを待つ上限 (秒)。**検査から縮める** (``stopTimeout`` と
    /// 同じ理由)。
    let finishTimeout: TimeInterval
    /// 強制終了した後に、消えるのを待つ上限 (秒)。**検査から渡す** — 回収の遅れで ``StopOutcome/abandoned`` に
    /// 倒れる検査が、負荷で赤にならないようにする。既定は ``killGrace`` (静的) のまま。
    let killGrace: TimeInterval
    /// 直前に子を止めたときの結果。**差し替えのときも入る。**
    ///
    /// 名乗るのは口の側である — このクラスは判断だけを持ち、出力を持たない。期限に
    /// 掛かったことは保存のたびにも起こりうるので、終わるときだけ見ても足りない (#732)。
    private(set) var lastStop: StopOutcome?
    /// 読んだソースの版。**無いことのある控えは `ReadVersion?` で持つ** — 外側の `nil` は「控えが無い」、``stamp`` の `nil` は
    /// 「監視するファイルが 1 つも無い版」で、混ぜると、ファイルが無い間の版を控えの無い状態と取り違える (#4328)。
    private struct ReadVersion: Equatable {
        /// ソースの世代 (``Hooks/stamp``)。監視するファイルが 1 つも無ければ `nil`。
        let stamp: String?
    }

    /// 最後に作り直した版。**始まりは、ファイルが無い版にする** — 最初の作り直しは ``start()`` の仕事で、拍は中身が変わるまで
    /// 作り直さない。同じ版でも作り直す回は、この控えを崩さずに控えの列へ積む (``Pending/Kind/leave``)。
    private var lastVersion = ReadVersion(stamp: nil)
    /// 最後に作り直したときのソースの世代。**名乗るためのもので、作り直すかは ``lastVersion`` で決める。**
    var lastStamp: String? { lastVersion.stamp }
    /// 直近の作り直しの結果。
    private(set) var lastReport: BuildReport?
    /// 変化に気付いた時刻。作り直しの直前に消す。
    private var noticedAt: Double?

    /// 速さを名乗らせるか。**既定は名乗らせない** — 人が見ている前でだけ足す付け足しで、
    /// 機械が読む経路 (MCP サーバ) の出力は 1 バイトも変えない ([ADR-0029] 決定 5 の 2 番目)。
    let reportsRate: Bool

    /// 作り直しを**始めるとき**に呼ばれる。`initial` は最初の 1 回か。
    ///
    /// **知らせるだけで、判断も出力もここではしない。** 何を言うかは口の側が決める。
    ///
    /// なぜ要るか: 作り直しは終わってからしか名乗らないので、その間**画面が 1 文字も
    /// 動かない**。使う側からは「見張れていない」と「作り直している」の区別が付かず、
    /// 実際にそう読まれた ([#695](https://github.com/mokume-metal/mokume/issues/695))。
    var willRebuild: (_ initial: Bool) -> Void = { _ in }

    /// 組み立ての段数が変わったとき (``receiveBuildProgress(_:)``) と、組み立てが終わったとき (`nil`) に
    /// 呼ばれる (#4121)。**知らせるだけで、出力は口の側が決める** (``willRebuild`` と同じ)。
    var buildProgressed: (BuildProgress?) -> Void = { _ in }

    /// 作り直しの糸が読んだ段数を受け取る。**組み立ての最中でなければ捨てる** — 終わった回の
    /// 段数が遅れて届いても、次の回や 1 枚目を待つ間の表示に持ち越さない。
    func receiveBuildProgress(_ progress: BuildProgress) {
        guard isBuilding else { return }
        buildProgressed(progress)
    }

    /// 見張りを終えるときに、子が ``stopTimeout`` を越えてもまだ終わっていないと呼ばれる。
    /// 引数はこの先さらに待つ上限 (秒)。**1 度だけ呼ぶ。**
    ///
    /// **知らせるだけで、出力は口の側が決める** (``willRebuild`` と同じ)。長く待つのは撮って
    /// いた動画を閉じているからで、黙っていると「固まった」と読まれる — ``defaultStopTimeout``
    /// が 3 秒で決着させていたのは、まさにその読まれ方を避けるためだった ([#1219])。
    ///
    /// [#1219]: https://github.com/mokume-metal/mokume/issues/1219
    var willWaitForFinish: (_ remaining: TimeInterval) -> Void = { _ in }

    /// - Parameter hooks: 差し替える外側。**渡さなければ、呼ばれ方から組む** —
    ///   既定引数では作れない (場所が決まるのは初期化の中である)。
    /// - Parameter invocation: 呼ばれ方。`hooks` を渡さないときだけ要る。
    init(
        directory: URL, context: BuildContext, facetBase: URL? = nil,
        reportsRate: Bool = false, hooks: Hooks? = nil,
        invocation: Invocation = Invocation(),
        stopTimeout: TimeInterval = WatchSession.defaultStopTimeout,
        finishTimeout: TimeInterval = WatchSession.defaultFinishTimeout,
        killGrace: TimeInterval = WatchSession.killGrace
    ) {
        self.directory = directory
        self.facetBase = facetBase ?? directory
        self.context = context
        self.reportsRate = reportsRate
        self.hooks = hooks ?? .live(in: directory, invocation: invocation)
        self.stopTimeout = stopTimeout
        self.finishTimeout = finishTimeout
        self.killGrace = killGrace
    }

    /// 見張りを終える手続き (``WatchCommand/finish(_:)``) がどこまで進んだか。
    ///
    /// **終わりの経路は 2 つある** (巡回を抜けるとき・道具立ての終了)。どちらからも、止める待ちを
    /// ウィンドウを開いたまま (main actor を塞がずに) 済ませてから抜けるので、2 度目の呼び手は
    /// 済んだことを知る必要がある ([#2576](https://github.com/mokume-metal/mokume/issues/2576))。
    enum FinishStage { case idle, running, done }
    var finishStage = FinishStage.idle

    /// 世代を待っているか。
    ///
    /// **世代を取る仕事が main actor を塞がなくなったので、印が要る** (#2518)。取るのに
    /// 巡回の間隔 (0.25 秒) より長くかかると、印が無ければ次の巡回が同じ読みを重ねて起こす —
    /// 大きな資材を書き換えている間は、読み終わる前に次の読みが積み上がる。
    private(set) var isStamping = false

    /// 1 巡する。変化が無ければ何もしない。
    ///
    /// **作り直している間に来た巡回は、何もせずに戻る。** 作り直しはもう main actor を
    /// 塞がないので、巡回は 0.25 秒ごとに来続ける — 印が無ければ同じ変化に対して
    /// 何本もの `swift build` が並ぶ (#834)。
    ///
    /// **その間に保存された内容は落ちない。** 世代の刻印を更新するのは作り直しの側なので、
    /// 作り直しが終わった次の巡回が新しい刻印を見つけ、もう 1 度だけ作り直す。
    ///
    /// **順番待ちは気付いた時刻に含める。** 印を見るのを「気付いた時刻」を置いた**後**に
    /// するのは、そうしないと順番待ちの時間が 3 つの数字のどこにも出ないためである —
    /// 保存から絵が変わるまでの説明が付かなくなる。
    ///
    /// **世代を待っている間に来た巡回も、何もせずに戻る** (#2518)。世代を取る仕事は main
    /// actor の外で走るので、待っている間も巡回は来続ける。
    ///
    /// **世代を待って戻ったら、終われと言われていないかを見直す。** 合図を見るのは口の側
    /// (``WatchCommand/step(_:viewer:stopped:)``) で、待っている間に来た合図はこの巡回を
    /// 止められない — 見直さないと、終われと言われた後に作り直しを始める (#834 の順序)。
    ///
    /// **保存の役 (本番の版か試聴の版か) は、その保存を拾った読みを始めた時点で決める** ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。
    /// 読みの最中・作り直しの最中に試聴を出入りしても、役は変わらない (``readingRole``)。作り直しの最中に読んだ保存は、
    /// 取りかかれないので役を控え (``pending``)、作り直しが済んだ後の拍が控えた役のまま取りかかる。控えた役の試聴が
    /// もう終わっていれば、その版は捨てて名乗る (本番にしない・``discardAudition(saved:)``)。ただし出る要求が本番の版へ寄せた
    /// 試聴の版は、本番の版として取りかかる (``effectiveRole(_:)``)。
    ///
    /// **作り直す要求 (`rebuild`)・起こし直す要求 (`restart`) も、同じ控えの列に頼みを読んだ順で並ぶ** (#3428)。
    /// 役は頼みを読んだ時点の ``readingRole``。控えは読んだ・頼みを読んだ順に 1 拍に 1 つずつ行い、**役の違う項目は互いを
    /// 消さない** (``Pending``)。起こし直しは読みより先に行う (作り直しの最中なら済んでから・``performRestart(_:)``)。
    @discardableResult
    func tick() async -> BuildReport? {
        guard !isStamping else { return nil }
        if !isRebuilding, !isRestarting {
            // **試聴の中で頼んだ起こし直しの試聴が終わっていれば、捨てて名乗る** (#3428 の決定 2)。行う順を待たない
            dropEndedRestarts()
            // **控えの先頭が起こし直しなら、読みより先に行う** (#3428)。1 拍に 1 つ。試聴の子を起こす起こし直しは、本番が
            // 乗り換えを待つ間は待つ (作り直しと同じ門・``isProductionSettling``)。待つ間も後ろの項目に追い越させない
            if let first = pending.first, first.kind == .restart, !restartMustWait(first) {
                pending.removeFirst()
                await performRestart(first)
                return nil
            }
        }
        let role = readingRole
        let order = nextOrder()
        let stamp = await takeStamp()
        guard !stopRequested else { return nil }
        noteRead(ReadVersion(stamp: stamp), role: role, order: order)
        // 作り直し・起こし直しの最中は控えたまま (#3428)
        guard !isRebuilding, !isRestarting else { return nil }
        dropEndedRestarts()
        // **試聴の中で読んだ版・頼んだ作り直しの試聴が、取りかかる前に終わった。** その版は捨てて名乗り、控えを寄せる — 次の拍が
        // 本番へ作り直さない。出る要求が本番の版へ寄せた試聴の版は、本番の版として取りかかる (``effectiveRole(_:)``)
        if pending.contains(where: { $0.kind != .restart && hasEnded($0.role) }) {
            return discardAudition()
        }
        guard let first = pending.first, first.kind != .restart else { return nil }
        // **続けて並ぶ同じ役の作り直し (保存・作り直す要求) は、1 回にまとめる** — 置き場の中身は 1 つなので、続けて作っても同じ版
        // になる。記録はまとめた中で最後に読んだものの回として書く: 頼みの後に読んだ中身の変わる保存は頼みを追い越して保存の回、
        // 保存の後に読んだ頼みは頼まれた作り直しの回 (`Schemas/build-status.schema.json` の `requested`)
        let group = pending.prefix(while: {
            $0.kind != .restart && effectiveRole($0.role) == effectiveRole(first.role)
        })
        // 出る要求が積んだ作り直しは、保存でも頼みでもないので数えない
        let requested = group.last(where: { !$0.isLeave })?.kind == .rebuild
        let saved = group.contains(where: \.isSave)
        pending.removeFirst(group.count)
        unadoptedVersion = nil
        if noticedAt == nil { noticedAt = hooks.now() }
        return await rebuildAndReplace(stamp: stamp, audition: first.role, requested: requested, saved: saved)
    }

    /// 世代を読んだ結果を、控えの列に写す。
    ///
    /// - 出た時点のソースのまま (``unadoptedVersion``)・最後に作り直した版 (``lastVersion``) へ戻ったら、控えた保存は捨てる (#3796)
    /// - 中身が変わったら、その保存を拾った読みの役で控える。**前の保存には役を問わず代わる** — 置き場の中身は 1 つしか無く、
    ///   前の中身はもう作れない (#3796 の 1 枠)。同じ中身が続く間は、それを拾った読みの役を保つ
    /// - **その保存より前に頼んだ・出る要求が約束した、役の違う作り直しは、捨てて名乗る** (#3428)。行えば、別の役で保存した
    ///   中身をその役に出す — 本番で頼んだ作り直しが、試聴の中で保存した版を作品のウィンドウに出す。終わった試聴の頼みは、
    ///   ここでは捨てない (``discardAudition(saved:)`` が名乗る)
    private func noteRead(_ version: ReadVersion, role: Int?, order: Int) {
        let wasHeld = unadoptedVersion != nil
        if let held = unadoptedVersion {
            if version == held {
                removeSave()
                return
            }
            if version == lastVersion { unadoptedVersion = nil }
        }
        // **試聴を出た後に本番の版の中身へ戻した保存は、その本番が消えていれば取りかかる** (#4390)。中身を変えて保存している
        // ので、案内 (``WatchCommand/startAgainHint``) どおりに起きる
        guard version != lastVersion || (wasHeld && role == nil && production == nil) else {
            removeSave()
            return
        }
        if noticedAt == nil { noticedAt = hooks.now() }
        if case .save(let held)? = pending.first(where: \.isSave)?.kind, held == version { return }
        removeSave()
        let saveRole = effectiveRole(role)
        let superseded = pending.filter {
            $0.losesItsSource(to: version) && $0.order < order && !hasEnded($0.role)
                && effectiveRole($0.role) != saveRole
        }
        if !superseded.isEmpty {
            pending.removeAll { item in superseded.contains { $0.order == item.order } }
            // 名乗りは頼みのいまの扱いで選ぶ — 出る要求が本番の版へ寄せた試聴の頼みは、作品のウィンドウの頼み
            // 出る要求の作り直しは、頼みと一緒に捨てたなら頼みの 1 行で足りる (同じウィンドウの 1 回の作り直し)
            let named = superseded.contains { !$0.isLeave } ? superseded.filter { !$0.isLeave } : superseded
            droppedRebuilds.append(contentsOf: named.map { effectiveRole($0.role) != nil })
        }
        let index = pending.firstIndex { $0.order > order } ?? pending.endIndex
        pending.insert(Pending(kind: .save(version), role: role, order: order), at: index)
    }

    /// 試聴の子を起こす起こし直しを、本番の乗り換えが決着するまで待つか (``isProductionSettling``・#3428)。
    /// 作り直しの後に試聴の子を起こす経路と同じ門で、生きている子を「本番 + 試聴」の 2 つまでにする。起こさない回 (試聴が
    /// 終わった・断る) は待たない。
    private func restartMustWait(_ restart: Pending) -> Bool {
        guard let role = restart.role, role == readingRole, isProductionSettling else { return false }
        return restartRefusal(for: role) == nil
    }

    /// 控えた保存を捨てる (名乗らない — 戻った先は取りかかる必要が無い)。
    private func removeSave() {
        pending.removeAll(where: \.isSave)
    }

    /// 役 `role` の項目の試聴が、もう終わったか。本番の項目・出る要求が本番の版へ寄せた試聴の項目は終わらない。
    private func hasEnded(_ role: Int?) -> Bool {
        effectiveRole(role).map { $0 != readingRole } ?? false
    }

    /// 試聴の中で頼んだ起こし直しのうち、その試聴が終わったものを捨てて名乗る (#3428 の決定 2)。
    private func dropEndedRestarts() {
        guard pending.contains(where: { $0.kind == .restart && $0.role.map { $0 != readingRole } == true })
        else { return }
        pending.removeAll { $0.kind == .restart && $0.role.map { $0 != readingRole } == true }
        restartOutcomes.append(.dropped)
    }

    /// 控えの列の通し番号を 1 つ進める。世代の読みを始めた時点と、要求を読んだ時点が同じ並びに入る。
    private func nextOrder() -> Int {
        orderCount += 1
        return orderCount
    }

    /// まだ取りかかっていない出来事 — 控えの列の 1 項目 (#3796・
    /// #3428)。
    ///
    /// | 種類 | 役 | 捨てる時 |
    /// | --- | --- | --- |
    /// | 保存 (中身の変わった読み) | 拾った読みを始めた時点 | より新しい中身の保存 (役を問わず)・前の版へ戻した・その試聴が終わった (名乗る) |
    /// | 作り直す要求 | 頼みを読んだ時点 | その試聴が終わった (名乗る)・後から役の違う保存が中身を変えた (名乗る) |
    /// | 起こし直す要求 | 頼みを読んだ時点 | その試聴が終わった (名乗る)・行う時点で断る理由がある (名乗る) |
    /// | 出る要求が約束した作り直し | 本番 | 後から役の違う保存が、出た時点の中身を変えた (名乗る) |
    ///
    /// **受けた頼みは黙って消えない。** 役の違う項目は互いを消さない (本番で読んだ保存の後に試聴で頼んだ作り直しは、本番の作り直しと
    /// 試聴の作り直しの 2 回)。同じ役の中では、後から来た保存が前の保存に代わり、続けて頼んだ同じ頼みは 1 つにまとめる。
    /// 続けて並ぶ同じ役の作り直しは 1 回で、記録は最後に読んだものの回 (最後が頼みなら `requested`)。
    private struct Pending {
        enum Kind: Equatable {
            /// 中身の変わった読み。読んだ版を持つ。
            case save(ReadVersion)
            case rebuild
            case restart
            /// 出る要求が約束した、出た時点のソースの作り直し (``Left/starts``・``Left/rebuilds``)。出た時点の版を持つ。
            case leave(ReadVersion)
        }
        let kind: Kind
        let role: Int?
        /// 読みを始めた・頼みを読んだ通し番号 (``nextOrder()``)。列はこの順に並ぶ。
        let order: Int

        var isSave: Bool {
            if case .save = kind { return true }
            return false
        }

        var isLeave: Bool {
            if case .leave = kind { return true }
            return false
        }

        /// 中身が `version` に変わったら、この作り直しは頼まれた中身を作れなくなるか。出る要求の作り直しは、出た時点の版の
        /// ままなら作れる。
        func losesItsSource(to version: ReadVersion) -> Bool {
            switch kind {
            case .rebuild: true
            case .leave(let source): source != version
            case .save, .restart: false
            }
        }
    }
    private var pending: [Pending] = []
    private var orderCount = 0

    /// 起こし直している最中か。**作り直しと重ねない** — 拍は読んだ保存を控え (``tick()``)、保留した試聴の子も起こさない。
    /// ``isRebuilding`` とは別の印にする — 出る要求はあれを「作り直しの最中に出た」 (``Left/building``) と読む。
    private var isRestarting = false

    /// 置き場に在る実行ファイルと、それを建てた作り直しの通し番号 (``buildCount``) とソースの世代 (#3428)。
    /// **分かっていなければ `nil`** で、起こし直す要求は ``WatchReport/Reason/notBuilt`` で断る。
    ///
    /// **本番の版も試聴の版も同じ置き場の同じ実行ファイルへ組む** ので、起こし直せるのは、最後に通った作り直しの成果物から
    /// 起こした子だけである。**ソースの世代では比べない** — 世代に入らない変化 (見張る範囲の外の資材・`Package.resolved`・
    /// ローカルの依存) を作り直す要求が拾うので、同じ世代でも中身の違う実行ファイルができる。比べるのは作り直しの通し番号で、
    /// 約束が及ぶのは見張りが自分で作った成果物についてだけ (置き場を見張りの外の誰かが書き換えたことは分からない)。
    /// 分かっているのは、最後の作り直しが通って実行ファイルがあり、その後に疑いが無いときだけ:
    ///
    /// | 出来事 | 置き場の版 |
    /// | --- | --- |
    /// | 見張りの起動の直後 (まだ作り直していない)・作り直しを始めた | 不明 |
    /// | 通って実行ファイルがある (捨てる試聴の版でも) | その版 |
    /// | 通らなかった・途中で止めた・実行ファイルが無い / 起こせない成果物 | 不明 |
    /// | 起こすときに実行ファイルが消えていた | 不明 |
    /// | 起こし直し (作り直さない) | そのまま |
    ///
    /// **通らなかった作り直しの後も不明にする** — SwiftPM は資材の束をコンパイルと別に組むので、コンパイルや繋ぎで止まっても
    /// 置き場は新しくなりうる。前の値へ戻すと、古い実行ファイルと新しい資材の組み合わせを、名乗った版として起こす。
    private var built: (build: Int, stamp: String?, executable: URL)?
    /// 通って実行ファイルを建てた作り直しの数 (作り直しの通し番号)。
    private var buildCount = 0

    /// 最初の 1 回。変化を待たずに作って走らせる。
    ///
    /// **最初の世代も main actor の外で取る** (#2518)。初回は控えが無いので、資材をすべて読む。
    ///
    /// **世代を待って戻ったら、終われと言われていないかを見直す** (``tick()`` と同じ)。最初の
    /// 世代を待つのはいちばん長い回で、その間に来た合図を見ないと、終われと言われた後に
    /// 作り直しを始めると名乗って `swift build` を起こす。始めなかったことは記録に書く —
    /// 書かないと区画には前の見張りの記録が残る (#1147 と同じ理由)。
    @discardableResult
    func start() async -> BuildReport {
        discardStaleNotStartedRecord()
        let stamp = await takeStamp()
        guard !stopRequested else {
            return finish(
                .failed(
                    status: 128 + SIGINT, output: Self.notStartedNotice, stamp: lastStamp,
                    configuration: configurationName,
                    timings: .init(detectMs: nil, buildMs: 0, relaunchMs: nil)),
                audition: false)
        }
        // 最初の 1 回は本番の版で、捨てられることは無い (``rebuildAndReplace(stamp:audition:initial:requested:saved:)`` が `nil` を
        // 返すのは試聴の版だけ)。型の上で残る `nil` は、起こさなかった回として書く
        return await rebuildAndReplace(stamp: stamp, audition: nil, initial: true)
            ?? finish(
                .notStarted(
                    reason: Self.stopRequestedNotice, buildOutput: "", stamp: stamp,
                    configuration: configurationName,
                    timings: .init(detectMs: nil, buildMs: 0, relaunchMs: nil)),
                audition: false)
    }

    /// 前の見張りが残した「起動できなかった」記録 (`ok: true`・`launched: false`) を、始めるときに消す
    /// ([#3169](https://github.com/mokume-metal/mokume/issues/3169))。
    ///
    /// 前の見張りが止まった後も記録は残る。新しい見張りは錠を持つので、最初の作り直し (cold build で数十秒) の間、
    /// MCP サーバは錠を見て前の回の理由で「直して保存せよ」と答えてしまう。**消せば記録の無い状態になり**、MCP サーバは
    /// 元の案内に、`build_status` と `doctor` は「まだ作り直しが無い」に倒れる (どちらも記録の無い状態を扱える)。
    /// 作り直しが通らなかった記録 (`ok: false`)・起こした記録は、この誤答を起こさないので残す。
    ///
    /// 同じ見張りの作り直しの最中に MCP サーバが「直して保存せよ」と言う小さなウィンドウ (子を起こせば `launched: true` に変わる)
    /// は、扱わない。
    private func discardStaleNotStartedRecord() {
        let url = BuildReport.statusURL(under: facetBase)
        guard let data = try? Data(contentsOf: url),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["ok"] as? Bool == true, object["launched"] as? Bool == false
        else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 最初の作り直しを始める前に終われと言われた回の記録の本文。**失敗とは違う言葉で始める**
    /// (``stoppedRebuildNotice`` と同じ理由)。
    static let notStartedNotice =
        "Nothing was built, because watching ended before the first build started — this is not "
        + "a build failure"

    /// 世代を取る。**取っている間は印を立てる** (``isStamping``)。
    ///
    /// - Returns: いまの世代。読めるファイルが 1 つも無ければ `nil`。
    private func takeStamp() async -> String? {
        isStamping = true
        defer { isStamping = false }
        return await hooks.stamp(directory)
    }

    /// 終われと言われたことを覚える。
    ///
    /// **合図を読むのは口の側で、ここは覚えるだけである。** 何を合図とするか (シグナル・
    /// ウィンドウの ×) を知っているのは ``WatchCommand`` で、このクラスは判断だけを持つ。
    func noteStopRequested() { stopRequested = true }

    /// 走らせている子へ 1 行渡す。
    ///
    /// **書けなくても何も起きない。** 見張りは子を頻繁に入れ替えるので、既に居ない相手へ
    /// 書くことは必ず起きる。溜めて後から流す形は採らない — 入力は古くなると意味が
    /// 変わる (どこを指していたかは、いまの絵に対してしか意味が無い)。
    ///
    /// 呼ぶ側は既定で `SIGPIPE` を無視しておく必要がある ([WatchCommand] が置く) —
    /// 無視しないと、畳まれた管へ書いた**こちらが死ぬ**。
    ///
    /// **塞がない。** ここは NSView の出来事から main で同期に呼ばれるので、待つと
    /// ウィンドウ・保存の検出・巡回がまとめて止まる。読まない子でも戻れるのは、迎えるときに
    /// 書き口へ印を立ててあるからである (``unblockWriting(to:)``)。
    ///
    /// ## 書き始めた 1 行は、書き切る
    ///
    /// 小さい 1 行 (キー・マウス・ピンチ) は PIPE_BUF (512 バイト) 以下で、非閉塞の管への書き込みは
    /// 「全部書く」か「EAGAIN で何も書かない」かのどちらかである。**ファイルの落とし (`fileDropped`) の
    /// 1 行は本数に比例して伸びる** ので、それを越えると、短く書けて**行の途中で止まる**ことがある。
    /// 書き残しを捨てると、改行の無い断片が子の溜まりに残り、**次の 1 行の頭に継ぎ足されて両方を壊す**
    /// ([#3061](https://github.com/mokume-metal/mokume/issues/3061))。だから短く書けたら**残りを持ち**、
    /// 管に空きができたとき (次の呼び出しと ``flushPendingInput()``) に続きを書く。続きが残っている間に
    /// 来た行は、割り込ませずに捨てる — 「溜めて後から流さない」ままで、続きを持つのは書き始めた 1 行だけである。
    ///
    /// **子の上限 (``InputWire/lineLimit``) を越える 1 行は管へ流さず、捨てて名乗る** (``onOversizedInput``)。
    /// 流すと子は溜めたぶんを全部捨て、残りは行の頭を失った断片として届く。
    ///
    /// ## 試聴の間は、ウィンドウごとに宛先を引く ([#3565](https://github.com/mokume-metal/mokume/issues/3565))
    ///
    /// 2 つのウィンドウが別の世代を映す。作品のウィンドウで触った出来事は本番へ (引数を省く)、プレビューで触った出来事は
    /// **プレビューが映している世代**へ送る — 引数にその台の ``SharedFrameWindow/displayedPID`` を渡す。試聴の子が
    /// 起きるまでは、プレビューはまだ本番を映しているので本番へ届く。映している世代が消えていれば、どこへも
    /// 送らない (止まった絵に触っても、別の版に届けない)。2 つのウィンドウが同じ世代を映す間は、引数は読まない
    /// (``sendTarget(shownBy:)``)。
    func send(_ line: String, shownBy shownPID: Int32? = nil) {
        // **画面に出ている世代へ送る。** 退役待ちが居る間は、まだ前の世代が映っている —
        // 入れ替わりと退役は同じ合図で起きるので、宛先は画面と一致する (#1142)
        let target = sendTarget(shownBy: shownPID)
        guard let target, target.standardInput is Pipe, let data = line.data(using: .utf8) else {
            return
        }
        // **書き残した続きを先に書く。** 行の途中に他の行を入れない。書き残しは、書き始めた子の管ごとに持つ
        // ので (下の ``unsent``)、別の子へ送る行は他の子の続きを割らない。畳まれた子の続きはここで捨てる
        flushPendingInput()
        guard unsent[ObjectIdentifier(target)] == nil else { return }
        guard data.count <= InputWire.lineLimit else {
            onOversizedInput?(data.count)
            return
        }
        // **失敗を握り潰す。** 相手が畳んだ (EPIPE)・管が一杯 (EAGAIN) のどちらでも、
        // することは同じ「この 1 件を捨てる」である (書き始めたものは、下で続きを持つ)
        let written = Self.write(data, to: target)
        if written > 0, written < data.count {
            unsent[ObjectIdentifier(target)] = (target, data.dropFirst(written))
        }
    }

    /// 入力の宛先。2 つのウィンドウが同じ世代を映していれば、画面に出ている本番 (``outgoing`` ?? ``child``)。
    ///
    /// **試聴を出た後でも、送った子が作品のウィンドウの乗り換えを待つ間は、プレビューだけが送った子を映す** (#4389)。
    private func sendTarget(shownBy shownPID: Int32?) -> Process? {
        guard isAuditioning || child.map(isAwaitingSentWindow(_:)) == true, let shownPID else { return outgoing ?? child }
        return [auditionChild, outgoing, child].lazy.compactMap { $0 }
            .first { $0.processIdentifier == shownPID }
    }

    /// 書き残した 1 行の続きを、書けるだけ書く。**塞がない。** 続きが無ければ何もしない。
    ///
    /// 見張りの巡回が刻みごとに呼ぶ (``WatchCommand/step(_:viewer:stopped:)``)。次の出来事が来なくても、
    /// 子が管を読み始めれば行は書き切られる。子が畳んだ・役を失ったときは続きを捨てる。
    ///
    /// **続きは子ごとに持つ** ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。試聴の間は宛先が 2 つ
    /// 生きるので、枠が 1 つだと、片方のウィンドウの途中の行が、もう片方への入力で捨てられて断片が残る (#3061 と同じ形)。
    func flushPendingInput() {
        let live = [outgoing, child, auditionChild].compactMap { $0 }
        for (key, pending) in unsent {
            guard live.contains(where: { $0 === pending.target }), pending.target.isRunning else {
                unsent[key] = nil
                continue
            }
            let written = Self.write(pending.rest, to: pending.target)
            if written < 0 {
                unsent[key] = nil
            } else if written >= pending.rest.count {
                unsent[key] = nil
            } else if written > 0 {
                unsent[key] = (pending.target, pending.rest.dropFirst(written))
            }
        }
    }

    /// 書き残している続きの長さ (バイト)。**検査から読む。** 子ごとの続きの合計。
    var unsentInputBytes: Int { unsent.values.reduce(0) { $0 + $1.rest.count } }

    /// 子ごとの、書き残している続きの長さ (バイト)。**検査から読む。**
    func unsentInputBytes(for process: Process) -> Int {
        unsent[ObjectIdentifier(process)]?.rest.count ?? 0
    }

    /// 子の管へ、書けるだけ書く。**塞がない** (書き口には ``unblockWriting(to:)`` が印を立ててある)。
    ///
    /// `FileHandle.write(contentsOf:)` は書けなかったぶんをどう扱うか (投げるか・回り続けるか) が内部に依る —
    /// 塞がらないことがここの要点なので、`write(2)` を呼んで戻り値の扱いを自分で持つ (#1296)。
    ///
    /// - Returns: 書けたバイト数。管が畳まれた (EPIPE) などで書けなくなったら `-1`。
    private static func write(_ data: Data, to process: Process) -> Int {
        guard let pipe = process.standardInput as? Pipe else { return -1 }
        let descriptor = pipe.fileHandleForWriting.fileDescriptor
        return data.withUnsafeBytes { buffer -> Int in
            var done = 0
            while done < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress! + done, buffer.count - done)
                if count > 0 {
                    done += count
                } else if count < 0, errno == EINTR {
                    continue
                } else if count < 0, errno == EAGAIN {
                    break
                } else {
                    return -1
                }
            }
            return done
        }
    }

    /// 書き残した 1 行の続きと、その宛先。**子ごとに 1 つ** (``flushPendingInput()``)。
    private var unsent: [ObjectIdentifier: (target: Process, rest: Data)] = [:]

    /// 子の上限 (``InputWire/lineLimit``) を越えるので管へ流さず捨てた 1 行の大きさ (バイト) を伝える先。
    /// 見張りの口 (``WatchCommand``) が、利用者へ名乗る。
    var onOversizedInput: ((Int) -> Void)?

    /// 迎えた子の**書き口**を、塞がない形にする。
    ///
    /// **子が読み口に立てた印は、ここに効かない。** 管の両端は別の open file description
    /// なので、`StandardInputEvents` の `O_NONBLOCK` が変えるのは子の `read` だけである。
    /// 親が立てないと、読まない子へ書き続けたとき管の容量 (64KB) が埋まった次の `write`
    /// が戻らず、**見張りの main が永久に塞がる** (#1296)。
    ///
    /// **起こす側ではなく、ここで立てる。** 管を引くのは ``Hooks/launch`` だが、書き口を
    /// 持つのは親である — 替え玉の外側で起こした子にも同じ不変条件が要る。
    private func unblockWriting(to process: Process?) {
        guard let pipe = process?.standardInput as? Pipe else { return }
        let descriptor = pipe.fileHandleForWriting.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        if flags >= 0 { _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) }
    }

    /// 子が、道具の知らないところで消えていたら 1 度だけ返す。
    ///
    /// **見張りは子の生死を見ていなかった。** 見ていたのは世代の刻印だけなので、走らせて
    /// いるスケッチが自分で終わっても落ちても、道具は何も言わずに回り続ける — ウィンドウは道具の
    /// ものなので画面には残り、止まった絵のまま次の保存を待つ
    /// ([#1103](https://github.com/mokume-metal/mokume/issues/1103))。
    ///
    /// **道具が自分で止めた回は返らない。** 終わるときも保存による差し替えも ``stop()``
    /// を通り、そこは止め終えたら ``child`` を `nil` にする。止めている最中 (待つあいだは
    /// 子が死んでも ``child`` が残る) は ``stoppingChild`` と止めている子の一覧で弾く。だから
    /// **「子は居るのに走っていない」だけが、誰も頼んでいない消え方**である。
    ///
    /// **1 度きりなのは、巡回が 0.25 秒ごとに回るからである。** 消えた状態はそのまま続く
    /// ので、印を持たないと同じ 1 行を毎秒 4 回出し続ける。印は子が入れ替われば下りる。
    ///
    /// **最初の絵を出す前に失敗で終わった子は、走っていた子が消えたのではなく、起こせなかった回である**
    /// ([#3172](https://github.com/mokume-metal/mokume/issues/3172))。根拠は「その子が 1 枚目を出したか」
    /// (``generationShown(pid:)``。ウィンドウの無い見張りと倒れた子は、子が区画に置く起動中の印・#3222) で、乗り換えの合図ではない。この回は前の版を現役に戻し
    /// (``Departure/keptPrevious``)、記録を起こせなかった回の形で書き直す。終了コード 0 の子は含めない。
    ///
    /// 名乗るのは口の側である — このクラスは判断だけを持ち、出力を持たない。
    func departed() -> Departure? {
        // **道具が止めている最中の子は、消えたと名乗らない。** 止める待ちが main actor を塞がなく
        // なったので、子が死んでから ``child`` を外すまでの間に巡回が来る (#2576)
        guard let gone = child, !gone.isRunning, !hasNamedDeparture, gone !== stoppingChild,
            !isBringingDown(gone)
        else { return nil }
        hasNamedDeparture = true
        var departure: Departure
        switch ChildEnding(of: gone) {
        case .exited(let status): departure = Departure(status: status, wasSignalled: false)
        case .signalled(let signal): departure = Departure(status: signal, wasSignalled: true)
        }
        // **子が自分で置いた理由を読む** ([#3169](https://github.com/mokume-metal/mokume/issues/3169))。置いた子は、
        // ウィンドウのある見張りでは起動できなかった回の確かな証拠になる (合図の推定より先に効く)
        let note = takeStartFailureNote(of: gone)
        // **最初の絵を出す前に、失敗で終わった子は、起こせなかった回である** (#3172)。終了コード 0 は
        // 自分から終わったので、絵を出す前でも含めない。**終われと言われた合図 (Ctrl-C など) で落ちた子も
        // 含めない** — 見張りが終わる合図は子にも届き、道具が `stopped()` を立てる前にここへ来うる
        let failed =
            departure.wasSignalled
            ? !Self.endingSignals.contains(departure.status) : departure.status != 0
        // 理由を置いた子は、ウィンドウの有る無しによらず確かに起動できなかった (#3222)
        // 起動中の印は、読んだら消す(理由と同じ)。死んだ pid の印を次の作り直しまで残さない
        let drewFirstFrame = hasShownFirstFrame(gone)
        try? FileManager.default.removeItem(
            at: WorkDirectory.startingURL(forProcess: gone.processIdentifier, under: buildFacet))
        // **送った子が、作品のウィンドウの乗り換えの前に終わった** (#3566)。プレビューが 1 枚目を映していても、作品の
        // ウィンドウは前の本番を映したままなので、前の本番を残す (起動の失敗の扱いより先に決める)
        if isAwaitingSentWindow(gone), let preview = withdrawSend(afterLosing: gone) {
            departure.sentWithdrawn = preview
            departure.keptPrevious = true
            return departure
        }
        guard note != nil || (!drewFirstFrame && failed) else {
            // 映っている世代が消えた回も、乗り換えを待つ世代が消えて前の世代を畳む回も、台は手放した世代の
            // 頼みを持ち続ける (#2983)。**消えた子の番号を渡す** — 台はまだ採っていないその子の目録も、
            // 生まれたときから手放した扱いにする (#2982)。畳まれる前の世代の番号も添える
            relinquishesDisplay([gone.processIdentifier] + generationPIDs(of: outgoing))
            return departure
        }
        departure.failedToStart = true
        departure.keptPrevious = restorePreviousGeneration(afterLosing: gone)
        if departure.keptPrevious { settleStuckPreview() }
        // **起こし直した子は、記録を書き換えない** (#3428 の決定 3)。作り直していないので、区画の記録は前の作り直しのもの
        if let reason = restartFailed(gone, departure, note: note) {
            departure.restartFailure = reason
            return departure
        }
        departure.report = recordFailedStart(of: gone, departure, note: note)
        return departure
    }

    /// その子が、1 枚目の絵を出したか。
    ///
    /// **ウィンドウのある見張りの、倒れていない子は、道具のウィンドウの知らせで読む** (``generationShown(pid:)``・#3172)。
    ///
    /// **道具のウィンドウが知らせてくれない子は、子が区画に置いた起動中の印で読む** ([#3222](https://github.com/mokume-metal/mokume/issues/3222))。
    /// ウィンドウの無い見張りの子と、自分のウィンドウへ倒れた子 (``WorkDirectory/fellBackURL(forProcess:under:)``) である。
    /// 子は `Sketch.main()` の頭に印を置き (``WorkDirectory/startingURL(forProcess:under:)``)、1 枚目を出したら消す —
    /// **印が残っているのは、1 枚目の前に終わった子である。** 印を置かない子 (別の版のライブラリ・印を置く前に
    /// 終わった子) は、出したものとして扱い、今までどおり「自分で消えた」と読む。
    ///
    /// **倒れた子の目印は、見つけて前の世代を畳むのが巡回の別の口** (``retireAfterFallback()``) なので、ここでは
    /// 倒れたかどうかを見分けるのに使うだけで、出した証拠にはしない。
    private func hasShownFirstFrame(_ process: Process) -> Bool {
        let pid = process.processIdentifier
        if overlapsGenerations {
            if shownPIDs.contains(pid) { return true }
            // 倒れた目印を巡回が見て消した後でも、見たことを控えてある(``stageSilentPIDs``)
            let marker = WorkDirectory.fellBackURL(
                forProcess: pid, under: WatchCommand.viewportFacet(under: facetBase))
            guard stageSilentPIDs.contains(pid) || FileManager.default.fileExists(atPath: marker.path)
            else { return false }
        }
        return !FileManager.default.fileExists(
            atPath: WorkDirectory.startingURL(forProcess: pid, under: buildFacet).path)
    }

    /// 見張りを終わらせる合図。**この合図で落ちた子は、起動に失敗したのではない。**
    private static let endingSignals = Set(WatchCommand.stopSignals)

    /// 道具のウィンドウが、世代の 1 枚目の絵を出した ([#3172](https://github.com/mokume-metal/mokume/issues/3172))。
    ///
    /// ウィンドウごとに知らせが来る (作品のウィンドウとプレビュー) ので、2 度呼ばれる。控えるだけで、冪等である。
    ///
    /// - Parameter pid: 1 枚目を出した世代の目録が名乗った子の番号。名乗らない子 (古いライブラリ) は
    ///   `nil` で、最後に起こした子のものと読む (他の合図の推定と同じ)。
    func generationShown(pid: Int32?) {
        guard let pid = pid ?? child?.processIdentifier else { return }
        shownPIDs.insert(pid)
    }

    /// 起こせなかった子の代わりに、映っていた前の世代を現役へ戻す。
    ///
    /// **戻せるのは、1 枚目を出していて、生きていて、道具が止めている最中でない前の世代だけである。** 1 枚も出して
    /// いない前の世代は、台が次の目録 (消えた子の目録) で控えを捨てていて、映せない。戻したときは**台へ手放すのは
    /// 消えた子だけ**にする — 前の版の `noCursor()` とポインタの捕まえは、そのまま効く。戻さないときは、今までどおり
    /// 前の世代の頼みも手放し、口の側が前の世代を畳む。
    ///
    /// - Returns: 前の版を残したか。
    private func restorePreviousGeneration(afterLosing gone: Process) -> Bool {
        guard let previous = outgoing, previous.isRunning, previous !== stoppingChild,
            !isBringingDown(previous), hasShownFirstFrame(previous)
        else {
            relinquishesDisplay([gone.processIdentifier] + generationPIDs(of: outgoing))
            return false
        }
        relinquishesDisplay([gone.processIdentifier])
        abandonsIncoming([gone.processIdentifier])
        child = previous
        outgoing = nil
        awaitingPromotion = false
        // 戻した子が後で消えたときは、また名乗る (``child`` が入れ替わると印は下りる)
        return true
    }

    /// 起動できなかった回を、作り直しが通って子を起こせなかった回 (``BuildReport/notStarted(reason:buildOutput:stamp:configuration:timings:)``)
    /// の形で書く ([#3172](https://github.com/mokume-metal/mokume/issues/3172))。
    ///
    /// **直前の記録が、その子を起こした回 (`ok`・`launched`) のときだけ上書きする。** その子を起こした後に
    /// 作り直しが通らなかった回の記録 (`ok: false`) は、直すべきものを本文に持つので消さない。
    ///
    /// - Returns: 端末とプレビューの言葉の材料にする記録。書かなかったときも、同じ形のものを返す。
    ///
    /// **記録に書かない回は、子の理由を記録に載せない。** 区画に在る記録 (`ok: false`) は直すべき作り直しの失敗を
    /// 持ち、子の理由で上書きすると直すものが隠れる。子の理由は読んだ時点で消してあり (次に残らない)、返す記録の
    /// 本文には載るので、端末の言葉の材料としては失われない。
    ///
    /// - Parameter note: 子が自分で置いた理由の全文 (``takeStartFailureNote(of:)``)。あれば、理由の 2 行目に頭の
    ///   1 行を載せ、全文を作り直しの出力の前に置く (#3169)。
    ///
    /// - Parameter forAudition: 試聴の子の記録か ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。試聴の子なら
    ///   直前の記録 (試聴の版) の上に、本番の子なら本番の版の記録 (``productionReport``) の上に書く — 試聴の間に本番が
    ///   起こせなかった回の記録を、試聴の版のものにしない。
    private func recordFailedStart(
        of gone: Process, _ departure: Departure, note: String?, forAudition: Bool = false
    ) -> BuildReport {
        let reason = failedStartText(departure, note: note)
        let account = note.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard let last = forAudition ? lastReport : (isAuditioning ? productionReport : lastReport),
            last.ok, last.launched
        else {
            var report = BuildReport.notStarted(
                reason: reason, buildOutput: account, stamp: lastStamp,
                configuration: configurationName,
                timings: .init(detectMs: nil, buildMs: 0, relaunchMs: nil))
            if forAudition { report.audition = true }
            report.requested = (forAudition ? lastReport : (isAuditioning ? productionReport : lastReport))?
                .requested
            return report
        }
        var timings = last.timings
        timings.firstFrameMs = nil
        return finish(
            .notStarted(
                reason: reason,
                buildOutput: account.isEmpty ? last.output : account + "\n\n" + last.output,
                stamp: last.stamp, configuration: last.configuration, timings: timings),
            audition: forAudition, requested: last.requested != nil)
    }

    /// 最初の絵の前に終わった子の理由の文 (``recordFailedStart(of:_:note:forAudition:)``・起こし直しの失敗の名乗り)。
    private func failedStartText(_ departure: Departure, note: String?) -> String {
        var reason = Self.failedStartReason(
            tool: launchedTool ?? context.product ?? "sketch", place: directory.path,
            departure: departure)
        // **子の言葉の頭の行には、見分ける頭を付ける** — MCP サーバは、この行が有るときだけ「子自身の言葉」を案内する。
        // 理由が改行で始まる子の言葉でも、頭の 1 行は最初の空でない行である
        if let head = note?.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty })
        {
            reason += "\n" + BuildReport.sketchReportedPrefix + head
        }
        return reason
    }

    /// 終わった子が自分で置いた、起動できなかった理由を読んで消す
    /// ([#3169](https://github.com/mokume-metal/mokume/issues/3169))。**無ければ `nil`。**
    ///
    /// 置き場は区画 `build` の ``WorkDirectory/startFailureURL(forProcess:under:)``。子の標準エラーは読まない —
    /// 理由は子が区画へ渡す。読んだら消す (次の子の理由と取り違えない・記録に移った)。
    private func takeStartFailureNote(of process: Process) -> String? {
        let url = WorkDirectory.startFailureURL(
            forProcess: process.processIdentifier, under: buildFacet)
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        try? FileManager.default.removeItem(at: url)
        return text
    }

    /// 作り直しの記録と、起動できなかった子の理由を置く区画 `build`。
    private var buildFacet: URL {
        WorkDirectory.facet(WorkDirectory.buildFacetName, under: facetBase)
    }

    /// 区画 `build` を子を起こす前に用意し、読まれずに残った理由を掃く。
    ///
    /// **区画を用意するのは見張りで、子は作らない** (``WorkDirectory/noteStartFailure(_:forProcess:under:owner:)``)。
    /// 最初の世代では区画は、子を起こした後の記録の書き込みで初めてできるので、用意しないと、速く落ちる子
    /// (組み立てが投げる・`setup()` が投げる) の理由は置き場が無く捨てられる。
    ///
    /// **新しい子を起こす前に掃く** — 見ずに残った理由 (道具の知らない世代・読む前に消えた子・止めている最中に
    /// 失敗した子) があると、あとで同じ pid を巡り当てた別の子が、起動できなかったと読まれる。見張りが終わる
    /// ときにも掃く (``WatchCommand/teardown(_:_:created:keepTimeFile:)``)。
    func prepareStartFailureNotes() {
        try? FileManager.default.createDirectory(at: buildFacet, withIntermediateDirectories: true)
        sweepStartFailureNotes(
            keepingStartingOf: generationPIDs(of: outgoing) + generationPIDs(of: child)
                + generationPIDs(of: auditionChild))
    }

    /// 区画 `build` の、読まれずに残った理由を掃く。
    ///
    /// **起動中の印も同じに掃く** (#3222)。止めた子・見ずに消えた子の印が残ると、あとで同じ pid を巡り当てた
    /// 別の子が、最初の絵の前に終わったと読まれる。
    ///
    /// - Parameter keeping: 掃かない子の番号の起動中の印。生きている世代がまだ起動中のときの、その子のもの。
    func sweepStartFailureNotes(keepingStartingOf pids: [Int32] = []) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: buildFacet.path)
        else { return }
        let failurePrefix = WorkDirectory.startFailureURL(forProcess: 0, under: buildFacet)
            .lastPathComponent.dropLast()  // `.start-failure.`
        let startingPrefix = WorkDirectory.startingURL(forProcess: 0, under: buildFacet)
            .lastPathComponent.dropLast()  // `.starting.`
        let kept = Set(
            pids.map { WorkDirectory.startingURL(forProcess: $0, under: buildFacet).lastPathComponent })
        for name in names
        where name.hasPrefix(failurePrefix) || (name.hasPrefix(startingPrefix) && !kept.contains(name)) {
            try? FileManager.default.removeItem(at: buildFacet.appendingPathComponent(name))
        }
    }

    /// 最初の絵を出す前に終わった子の、起こせなかった理由。
    ///
    /// **既存の「起こせなかった」と同じ頭で言う** (``CommandFailure/cannotLaunch(tool:place:reason:)``)。
    /// プレビューの短縮もこの頭を見る。子の標準エラーは親が読み解かない — どう終わったかだけを言い、
    /// 理由の全文は子が端末へ出している。
    static func failedStartReason(tool: String, place: String, departure: Departure) -> String {
        let how =
            departure.wasSignalled
            ? "it crashed (signal \(departure.status))" : "it exited with code \(departure.status)"
        return CommandFailure.cannotLaunch(
            tool: tool, place: place, reason: how + BuildReport.firstFrameSuffix
        ).message
    }

    /// 映っている前の世代 (``outgoing``) が自分で終わった・落ちたとき、台へその番号で伝える
    /// ([#2983](https://github.com/mokume-metal/mokume/issues/2983))。
    ///
    /// ``departed()`` は ``child`` だけを見る。乗り換えを待つ間に映っている前の世代が消えても、台は消えた
    /// 世代の頼みを持ち続ける。**1 世代につき 1 度だけ伝える。** 止めている最中の世代 (道具が畳む回) は
    /// 畳む側の口が伝えるので、ここでは見ない。
    func relinquishIfOutgoingDeparted() {
        guard let gone = outgoing, !gone.isRunning, gone !== stoppingChild, !isBringingDown(gone),
            gone !== relinquishedOutgoing
        else { return }
        relinquishedOutgoing = gone
        relinquishesDisplay([gone.processIdentifier])
    }

    /// 消えたことを台へ伝え済みの前の世代。
    private var relinquishedOutgoing: Process?

    /// 走らせているものを終わらせる。
    ///
    /// **期限を持つ。** 頼んで止まらなければ強制的に落とす — 子は人が書いたスケッチなので、
    /// `SIGTERM` を捕まえて戻らない形はいつでも作れる。期限が無いと**終われないだけでなく、
    /// 保存のたびに固まる**: 差し替えもこの経路を通るからである
    /// ([#732](https://github.com/mokume-metal/mokume/issues/732))。
    ///
    /// **待つあいだ main actor を塞がない** ([#2576](https://github.com/mokume-metal/mokume/issues/2576))。
    /// 応えない子では最大 3.5 秒かかるので、main の上で眠って待つと、保存のたびにウィンドウの描き直しも
    /// × の問いも止まる。**戻るのは止め終えてからである** — 止めてから次の子を起こす順序は
    /// 呼ぶ側が持つ。
    ///
    /// - Returns: 3 通りの結果。呼ぶ側はそれぞれを別の出来事として名乗れる。
    @discardableResult
    func stop() async -> StopOutcome { await stop(timeout: stopTimeout) }

    /// 見張りを**終えるときに**、走らせているものを終わらせる。
    ///
    /// ``stop()`` との違いは待つ長さだけで、撮っていた動画を閉じ終えるまで待つ
    /// (``finishTimeout``・[#1219])。**差し替えは ``stop()`` を通る** ので、延ばすのはこちらに
    /// 限る — 分けておかないと、ウィンドウを持たない見張りでは保存のたびに長く待つ。
    ///
    /// [#1219]: https://github.com/mokume-metal/mokume/issues/1219
    @discardableResult
    func end() async -> StopOutcome { await stop(timeout: finishTimeout) }

    private func stop(timeout: TimeInterval) async -> StopOutcome {
        // **退役待ちも置いていかない。** 入れ替わりの合図が来る前に終わることがある。子と並べて
        // 止める — 順に待つと、退役の子が応えないあいだ現役の子へ頼みが届かない
        let retiring = Task { await self.retireOutgoing() }
        // **試聴の子も置いていかない** (#3565)
        let retiringAudition = Task { await self.retireAudition() }
        // **止めている間に、持っている子が入れ替わりうる。** 待つあいだ main actor を手放すので、
        // 差し替えの途中に終わりが来ると同じ子を 2 つの口が止めに行く (止め方は 1 つに畳まれる)。
        // 後から戻ったほうが、先に起こされた次の子を手放さないように、止めた相手を覚えておく
        let leaving = child
        stoppingChild = leaving
        let outcome = await bringDown(leaving, timeout: timeout)
        if child === leaving { child = nil }
        if stoppingChild === leaving { stoppingChild = nil }
        lastStop = outcome
        _ = await retiring.value
        _ = await retiringAudition.value
        // **誰が始めた止めでも、済むまで戻らない。** 戻った後は置いていく子が居ない、が
        // 終えるときの約束である (#454)
        await settle()
        return outcome
    }

    /// 走っているものを、**待つあいだ main actor を塞いで**終わらせる。
    ///
    /// **プロセスが終わる直前の後始末だけが使う** (``WatchCommand/teardown(_:_:created:)``)。
    /// 通常の終わり方 (巡回を抜けるとき・Dock やログアウトの終了) は ``end()`` をウィンドウを開いた
    /// まま済ませてから抜けるので、ここへは来ない。それでも置いていかないために、残って
    /// いるものがあれば止め方は同じ手順 (``Shutdown``) で止める。検査の後始末にも使う。
    ///
    /// - Parameter timeout: 頼んでから強制終了へ進むまでの上限 (秒)。省けば ``stopTimeout``。
    @discardableResult
    func stopBlocking(timeout: TimeInterval? = nil) -> StopOutcome {
        if isRebuilding, let build = hooks.stopRebuild() {
            bringDownBlocking(build, timeout: stopTimeout, interrupting: true)
        }
        if let leaving = outgoing {
            outgoing = nil
            bringDownBlocking(leaving, timeout: stopTimeout)
        }
        if let leaving = auditionChild {
            auditionChild = nil
            bringDownBlocking(leaving, timeout: stopTimeout)
        }
        let outcome = bringDownBlocking(child, timeout: timeout ?? stopTimeout)
        child = nil
        lastStop = outcome
        return outcome
    }

    /// 走っている作り直しを、途中で止める。
    ///
    /// **見張りは作り直しを待たずに終われる** (#834) ので、止めないと `swift build` は
    /// launchd に付け替えられて残る。自分から消えるのは閉じた管へ次の 1 行を書いたとき
    /// なので、残る長さは出力が途切れている長さで決まり、その間 `.build` の鍵を握って
    /// **起こし直した見張りを待たせる** (手元で実測・[#1147](https://github.com/mokume-metal/mokume/issues/1147))。
    ///
    /// **止めたことを記録に書く。** 書かないと区画には前の回の記録が残り、読み手は
    /// 何が起きたかを読めない。失敗 (`ok: false`) として書くが、**本文の先頭で「途中で
    /// 止めた」と名乗る** — 建っていない回を `output` で名乗った #1066 と同じ形で、
    /// 読み手が要るのは分岐する欄ではなく「なぜ絵が変わらないか」の本文である。
    ///
    /// - Returns: 作り直していなければ `nil`。止めた子の結果は ``bringDown(_:timeout:interrupting:)`` と同じ
    ///   分け方で、**`.notRunning` は「止めると決めたが、その瞬間に走っている `swift` が
    ///   無かった」** (作り直しは `swift` を何度か呼ぶ) — 次の 1 本は起こされない。
    @discardableResult
    func stopRebuilding() async -> StopOutcome? {
        // **作り直しの中だけを止める。** 差し替えの最中 (作り直しは建ち終えている) に止めた記録を
        // 書くと、建ち終えた回が「途中で止めた」ことになる。そこは差し替えの側が、終われと言われた
        // ことを見て起こさずに抜ける (#2576)
        guard isRebuilding, isBuilding, stoppedReport == nil, rebuildStop == nil else { return nil }
        let running = hooks.stopRebuild()
        let role = rebuildingAudition
        let requested = rebuildingRequested
        // **止めている間に、作り直しが戻ってくる。** 止めた子は終了コードを持って戻るので、
        // 記録を書き終える前に作り直しの続きが走ると、止めた記録を失敗で書き直してしまう
        // (#1147)。待つあいだ main actor を手放すので、続きの側が ``rebuildStop`` を待てる形に
        // しておく ([#2576](https://github.com/mokume-metal/mokume/issues/2576))
        let stopping = Task { () -> StopOutcome in
            let outcome = await self.bringDown(
                running, timeout: self.stopTimeout, interrupting: true)
            // **終わっていない子の終了コードは読まない** (読むと例外で落ちる)。置いていった回と、
            // 走っている子が無かった回は、止めた合図の慣習の値で書く
            let status =
                running.flatMap { $0.isRunning ? nil : ChildEnding(of: $0).shellStatus }
                ?? (128 + SIGINT)
            let report = BuildReport.failed(
                status: status, output: Self.stoppedRebuildNotice, stamp: self.lastStamp,
                configuration: self.configurationName,
                timings: .init(
                    detectMs: nil,
                    buildMs: self.rebuildStartedAt.map { (self.hooks.now() - $0) * 1000 } ?? 0,
                    relaunchMs: nil))
            // 役は、止めた作り直しの版の役 (読んだ時点で決まる。出る要求が本番の版として引き継いだら本番・#3796)
            // **その試聴をもう出ていれば、記録は書かない** (#3796) — 出る要求が本番の版の記録へ戻している。書くと、
            // 試聴の版の止めた記録 (世代は戻した本番のもの) が最後の記録に残る
            let effective = self.effectiveRole(role)
            if let effective, effective != self.readingRole {
                self.stoppedReport = report
            } else {
                self.stoppedReport = self.finish(
                    report, audition: effective != nil, requested: requested)
            }
            return outcome
        }
        rebuildStop = stopping
        let outcome = await stopping.value
        rebuildStop = nil
        return outcome
    }

    /// 作り直しを途中で止めた回の記録の本文。**失敗とは違う言葉で始める。**
    ///
    /// 建たなかった回の本文は道具立ての出力で始まり、端末の要約は `Build failed:` で
    /// 始まる — そのどちらとも読み違えないように、止めたことと理由を先頭に置く (#1147)。
    static let stoppedRebuildNotice =
        "The rebuild was stopped partway because watching ended — this is not a build failure, "
        + "and nothing was found wrong with the source"

    /// 退役待ちを止める。
    ///
    /// **何度呼んでもよい。** 入れ替わりの合図はウィンドウごとに来る (作品のウィンドウとプレビューは独立に
    /// 見ている) ので、同じ入れ替えで 2 度呼ばれる。止めている最中に来た 2 度目は、同じ子を
    /// 重ねて止めずに、止め終わるのを待って戻る (名乗りは最初の 1 度だけ)。
    ///
    /// **待つあいだ main actor を塞がない** ([#2576](https://github.com/mokume-metal/mokume/issues/2576))。
    /// 合図はウィンドウの側から main に来るので、ここで眠るとウィンドウの描き直しがその間止まる。
    ///
    /// - Returns: 止めた結果。居なければ `nil` — **名乗るのは口の側**なので、期限に掛かった
    ///   ことを言うために返す (#732 の規律は差し替えの経路にも効く)。
    @discardableResult
    func retireOutgoing() async -> StopOutcome? {
        var outcome: StopOutcome?
        if let leaving = outgoing, !isBringingDown(leaving) {
            // **止め終えるまで ``outgoing`` を残す。** 外すと、待っている間の入力 (``send(_:)``) が
            // まだ画面に出ている世代ではなく、次の世代へ届く
            outcome = await bringDown(leaving, timeout: stopTimeout)
            if outgoing === leaving { outgoing = nil }
        }
        // 止めている最中の他の口があれば、それが済むまで待つ (戻った後は、畳むはずの世代が居ない)
        await settle()
        // 退役のたびに古い目印を掃く (#2350)。**乗り換えを待っている世代の目印は残す** — まだ見ていない
        sweepFellBackMarkers(keeping: awaitingPromotion ? child?.processIdentifier : nil)
        return outcome
    }

    // MARK: - 子を止める

    /// 止めている最中の子。**子ごとに 1 つの止め方に畳む。**
    ///
    /// 待つあいだ main actor を手放すので、同じ子を止める口が重なる — 差し替えの途中に終わりが
    /// 来る・入れ替わりの合図がウィンドウごとに 2 度来る。重ねて `SIGTERM` を撃つと、後始末の最中の子が
    /// もう 1 度後始末に入る。後から来た口は、先の止め方の結果を待つ。
    private var shutdowns: [ObjectIdentifier: Task<StopOutcome, Never>] = [:]

    /// 作り直しを止めている最中の仕事。**作り直しの続きは、これが済むまで結果を使わない。**
    private var rebuildStop: Task<StopOutcome, Never>?

    private func isBringingDown(_ process: Process) -> Bool {
        shutdowns[ObjectIdentifier(process)] != nil
    }

    /// 止めている最中の子がすべて止まるまで待つ。
    private func settle() async {
        while let pending = shutdowns.values.first { _ = await pending.value }
    }

    /// 1 つの子を落とす。**期限を持つ。**
    ///
    /// 呼び手が 3 つある (終わるとき・退役させるとき・作り直しを止めるとき) ので、判断は
    /// ここ 1 つに置く — 刻みの細かさも `StopOutcome` の分け方も、割れない。**期限だけは
    /// 呼び手が渡す** — 終わるときだけ、撮っていた動画を閉じ終えるまで待つ (#1219)。
    ///
    /// **待つのは main actor の外である** ([#2576](https://github.com/mokume-metal/mokume/issues/2576))。
    /// 頼む (合図を撃つ) のはここ、main actor の上で済ませ、期限を数えて待つ仕事は切り離して走らせる —
    /// main の上で眠ると、応えない子では最大 3.5 秒、ウィンドウの描き直しも × の問いも止まる。切り離す
    /// 側で待つので、期限は main の込み具合に左右されない (``Hooks/rebuild`` が作り直しを
    /// main の外で待つのと同じ分担)。
    ///
    /// **同じ子を止める口が重なったら、後から来た口は先の止め方に従う。** 先の期限で決着し、
    /// 結果も先のものを受け取る — 差し替えの ``stop()`` (3 秒) の最中に ``end()`` が来ても、
    /// 動画を閉じる分の延長は効かない。止める口が同期だった頃も、先の ``stop()`` が塞いでいる
    /// 間に ``end()`` は呼べなかったので、順に 3 秒待ってからの終わりになり、結果は同じである。
    ///
    /// - Parameter timeout: 頼んでから、強制終了へ進むまでの上限 (秒)。``stopTimeout`` を
    ///   越える分を待つときは、越えた時点で ``willWaitForFinish`` を 1 度呼ぶ。
    /// - Parameter interrupting: 頼むのに `SIGTERM` ではなく `SIGINT` を使うか。**作り直し
    ///   (`swift build`) だけが使う。** SwiftPM が畳みの処理を持つのは `SIGINT` の側で、
    ///   `SIGTERM` では本体だけが死んで `swift-driver` と `swift-frontend` が launchd に
    ///   付け替えられて残る。手元の実測では `SIGINT` は配下ごと 0.4 秒で消え、`SIGTERM` は
    ///   配下が 1〜4.5 秒残った ([#1147](https://github.com/mokume-metal/mokume/issues/1147))。
    ///   `SIGINT` でも残った配下 (宣言の評価など) は、``Shutdown`` が落とす (#4302)。
    private func bringDown(
        _ running: Process?, timeout: TimeInterval, interrupting: Bool = false
    ) async -> StopOutcome {
        guard let running, running.isRunning else { return .notRunning }
        let key = ObjectIdentifier(running)
        if let pending = shutdowns[key] { return await pending.value }
        // **頼むのは、ここで同期に済ませる。** 切り離す仕事が走り出すのを待つと、頼んだ後に
        // 呼び手へ制御が戻る前に、別の口が同じ子を止めに入れる
        let runner = ShutdownRunner(
            Shutdown(
                running, timeout: timeout, stopTimeout: stopTimeout, killGrace: killGrace,
                interrupting: interrupting))
        let task = Task { () -> StopOutcome in
            let outcome = await runner.run { remaining in
                Task { @MainActor in self.willWaitForFinish(remaining) }
            }
            // **値を返す前に外す。** 待っていた口が戻ったとき、もう居ないものを待ち続けない
            self.shutdowns[key] = nil
            return outcome
        }
        shutdowns[key] = task
        return await task.value
    }

    /// ``bringDown(_:timeout:interrupting:)`` の、main actor を塞ぐ版。
    ///
    /// **プロセスが終わる直前の後始末 (``stopBlocking(timeout:)``) だけが使う。** 手順は同じ
    /// ``Shutdown`` で、待ち方だけが違う。
    @discardableResult
    private func bringDownBlocking(
        _ running: Process?, timeout: TimeInterval, interrupting: Bool = false
    ) -> StopOutcome {
        guard let running, running.isRunning else { return .notRunning }
        var shutdown = Shutdown(
            running, timeout: timeout, stopTimeout: stopTimeout, killGrace: killGrace,
            interrupting: interrupting)
        return shutdown.run(extending: willWaitForFinish)
    }

    /// ``Shutdown`` を、main actor の外で最後まで進める。
    ///
    /// **専用の待ち行列と時計の刻みで進める。** `Task.sleep` で回す形は、async の仕事を回す
    /// 共有の枠 (協調スレッドプール) に載る — その枠が他の仕事で埋まっている間は刻みが遅れ、
    /// 期限を越えて待つことになる。期限は子を落とすための数字なので、他の仕事の込み具合に
    /// 左右されない足場に置く。
    ///
    /// **1 つの仕事だけが触る。** ``bringDown(_:timeout:interrupting:)`` が頼んだ手順を 1 度だけ
    /// 渡し、刻みの中でだけ進める — 値は 2 つの隔離を渡るが、同時に 2 か所から触られることは無い。
    private nonisolated final class ShutdownRunner: @unchecked Sendable {
        private var shutdown: Shutdown

        init(_ shutdown: Shutdown) { self.shutdown = shutdown }

        /// - Parameter extending: 最初の期限を越えて、さらに待つと決めたときに呼ぶ (1 度だけ)。
        ///   **待ち行列の上で呼ばれる** ので、main actor に用があれば呼ぶ側が渡す。
        func run(extending: @escaping @Sendable (TimeInterval) -> Void) async -> StopOutcome {
            await withCheckedContinuation { continuation in
                let queue = DispatchQueue(label: "mokume.watch.shutdown", qos: .userInitiated)
                let timer = DispatchSource.makeTimerSource(queue: queue)
                // **細かく刻む。** 差し替えのときもここを通るので、粗いと保存の反映が
                // そのぶん遅れて見える
                timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
                timer.setEventHandler {
                    switch self.shutdown.poll(now: DispatchTime.now()) {
                    case .finished(let outcome):
                        timer.cancel()
                        continuation.resume(returning: outcome)
                    case .extending(let remaining): extending(remaining)
                    case .waiting: break
                    }
                }
                timer.resume()
            }
        }
    }

    /// 子を止める手順。**待たずに進める。**
    ///
    /// 頼む → 期限まで待つ → (終えるときだけ) 後始末の分を延ばして待つ → 強制終了する →
    /// 消えるのを待つ、の順で、``poll(now:)`` を呼ぶたびに 1 歩だけ進める。**待ち方 (眠るか・
    /// 他の仕事へ手放すか) は呼ぶ側が決める** ので、同じ手順を main を塞ぐ版と塞がない版が
    /// 分け持つ ([#2576](https://github.com/mokume-metal/mokume/issues/2576))。
    ///
    /// **`SIGINT` で頼むときは、子孫を控えながら待つ** (#4302)。`SIGINT` を受けた `swift` は、宣言 (`Package.swift`)
    /// の評価や `swift-frontend` を残して自分だけ終わることがあり、残った者は launchd に付け替えられる。終わった
    /// 後では辿れないので、頼む前から ``poll(now:)`` のたびに控え、子が終わった後に残った者だけを `SIGKILL` で
    /// 落とす。`SIGTERM` で頼む子 (スケッチ) の子孫には触らない。
    ///
    /// **期限を越えたら、落とすのは子だけで、子孫には後始末をさせる。** 依存の取得の途中で `git` を `SIGKILL` で落とすと
    /// 作業コピーに錠が残り、共有の置き場での次の解決が失敗する。子孫を `SIGTERM`、続けて子を `SIGKILL` で撃ち、
    /// `killGrace` まで控え直しながら待って、残った者だけを `SIGKILL` で落とす。
    ///
    /// **消えるのを待つ猶予 (`killGrace`) は、撃ち終えてから数える。** 子孫を落とすときは、撃つ前に全員が止まるのを
    /// `killGrace` まで待つ — 撃つ前から数えると、撃った直後に猶予が切れ、消えかけの者を置いていくと名乗る。頼んで
    /// から決着までは、最長で期限 + `killGrace` × 4 (子孫に頼んで子を落とす・残りを落とす、のそれぞれで、止まるのと
    /// 終わるのを待つ。既定で 3 + 2 = 5 秒)。`SIGTERM` で頼む子は、期限 + `killGrace` のまま。
    ///
    /// **期限は、眠っている間は進まない時計 (`DispatchTime`) で測る。** 壁時計 (`Date`)
    /// は機械が眠っている間も進むので、待っている最中に蓋を閉じて開けると、起きた瞬間に
    /// 期限を越えたと読み、後始末の途中の子を `SIGKILL` で落とす ([#1940])。待つ相手の
    /// 時計も同じ種類である — 動画を閉じる側 (`MovieWriter`) も背圧の待ち (`Backpressure`)
    /// も `DispatchTime` で期限を置くので、``defaultFinishTimeout`` がそれを覆う関係は、
    /// 待つ側が同じ種類の時計で測ってはじめて眠りを挟んでも崩れない ([#1219])。
    ///
    /// **時計は ``Hooks`` に載せない。** 差し替えられた時計で測ると、期限が永久に来ないか
    /// 即座に来るかのどちらかになる (検査の時計は 0 を返す) — ここで見ているのは
    /// 「実際にどれだけ待ったか」であって、記録に載る所要時間 (``Hooks/now``) ではない。
    /// 本番では両方とも眠りで進まない時計だが、検査が差し替えるのは後者だけである。
    ///
    /// [#1940]: https://github.com/mokume-metal/mokume/issues/1940
    /// [#1219]: https://github.com/mokume-metal/mokume/issues/1219
    nonisolated struct Shutdown {
        /// 1 歩進めた結果。
        enum Poll: Equatable {
            /// まだ待つ。
            case waiting
            /// 最初の期限を越えたので、さらにこの秒数まで待つ。**1 度だけ返す。**
            case extending(TimeInterval)
            /// 決着した。
            case finished(StopOutcome)
        }

        private enum Phase {
            /// 頼んだ。期限まで待つ。
            case asked(until: DispatchTime)
            /// 後始末の分を延ばして待つ (終えるときだけ)。
            case extended(until: DispatchTime)
            /// 子孫に後始末を頼み、子を強制終了した。どちらも終わるのを待つ。
            case killed(until: DispatchTime, pid: Int32)
            /// 残った子孫を落とした。消えるのを待つ。
            case sweeping(until: DispatchTime, outcome: StopOutcome)
        }

        private let process: Process
        private let extra: TimeInterval
        private let killGrace: TimeInterval
        private var phase: Phase
        /// 控えた子孫。`SIGINT` で頼んだときだけ持つ。
        private var descendants: ProcessTree.Descendants?

        /// 頼む。**ここで合図を撃つ。**
        ///
        /// - Parameter system: 子孫を辿り、落とす口。**検査が偽のプロセスの表を渡せる形にしてある。**
        init(
            _ process: Process, timeout: TimeInterval, stopTimeout: TimeInterval,
            killGrace: TimeInterval, interrupting: Bool, now: DispatchTime = .now(),
            system: ProcessTree.System = .live
        ) {
            if interrupting {
                self.descendants = ProcessTree.Descendants(ofOwnChild: process.processIdentifier, system: system)
                process.interrupt()
            } else {
                process.terminate()
            }
            let first = min(timeout, stopTimeout)
            self.process = process
            self.extra = timeout > first ? timeout - first : 0
            self.killGrace = killGrace
            self.phase = .asked(until: now + first)
        }

        /// 1 歩進める。**消えたことは、期限より先に見る** — 期限の瞬間に終わった子を落とさない。
        mutating func poll(now: DispatchTime) -> Poll {
            switch phase {
            case .asked(let until):
                descendants?.note()
                if !process.isRunning { return sweep(now, outcome: .terminated) }
                guard now >= until else { return .waiting }
                guard extra > 0 else { return kill(now) }
                phase = .extended(until: now + extra)
                return .extending(extra)
            case .extended(let until):
                descendants?.note()
                if !process.isRunning { return sweep(now, outcome: .terminated) }
                guard now >= until else { return .waiting }
                return kill(now)
            case .killed(let until, let pid):
                // **消えたことを確かめる。** 捕まえられない合図でも、割り込めない待ちに入って
                // いるものは即座には消えない — 確かめずに名乗ると、置いていったものを
                // 「止めた」と言うことになる (#732)
                descendants?.note()
                if !process.isRunning, descendants?.remaining.isEmpty != false { return .finished(.killed) }
                guard now >= until else { return .waiting }
                guard descendants != nil else { return .finished(.abandoned(pid: pid)) }
                return sweep(now, outcome: .killed)
            case .sweeping(let until, let outcome):
                let running = process.isRunning ? process.processIdentifier : nil
                guard let left = running ?? descendants?.remaining.first else { return .finished(outcome) }
                guard now >= until else { return .waiting }
                return .finished(.abandoned(pid: left))
            }
        }

        /// 呼んだ糸を塞いで、決着まで進める。
        ///
        /// - Parameter extending: 最初の期限を越えて、さらに待つと決めたときに呼ぶ (1 度だけ)。
        @discardableResult
        mutating func run(extending: (TimeInterval) -> Void = { _ in }) -> StopOutcome {
            while true {
                switch poll(now: DispatchTime.now()) {
                case .finished(let outcome): return outcome
                case .extending(let remaining): extending(remaining)
                case .waiting: break
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }

        /// 残った子孫を落とす。子も子孫も残っていなければ、そのまま決着する。
        private mutating func sweep(_ now: DispatchTime, outcome: StopOutcome) -> Poll {
            let struck = striking(now) { $0?.strike(until: $1) }
            guard process.isRunning || descendants?.remaining.isEmpty == false else { return .finished(outcome) }
            phase = .sweeping(until: struck + killGrace, outcome: outcome)
            return .waiting
        }

        /// 控えた子孫に合図を撃ち、撃ち終えた時刻を返す (`now` に、撃つのに掛かった時間を足す)。`strike` は控えと、
        /// 止まるのを待つ上限を受ける。
        private mutating func striking(
            _ now: DispatchTime, _ strike: (inout ProcessTree.Descendants?, DispatchTime) -> Void
        ) -> DispatchTime {
            let began = DispatchTime.now()
            strike(&descendants, began + killGrace)
            return now + .nanoseconds(Int(DispatchTime.now().uptimeNanoseconds - began.uptimeNanoseconds))
        }

        private mutating func kill(_ now: DispatchTime) -> Poll {
            // **宛先を確かめてから撃つ。** 起動していない `Process` の番号は 0 で、
            // `kill(0, …)` は**自分のプロセスグループごと**落とす。呼ぶ側の guard が弾いている
            // 形だが、暗黙に頼らない
            let pid = process.processIdentifier
            var struck = now
            if descendants != nil {
                struck = striking(now) { $0?.killRootTerminatingOthers(until: $1) }
            } else if pid > 0, process.isRunning {
                Darwin.kill(pid, SIGKILL)
            }
            phase = .killed(until: struck + killGrace, pid: pid)
            return .waiting
        }
    }

    /// 作り直して差し替える。
    ///
    /// - Parameter audition: この版の役 — その保存を拾った読みを始めた時点の ``readingRole``。試聴の版なら、その試聴の番号。
    ///   **完了時に試聴に入っているかでは決めない** ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。いまの扱いは
    ///   ``effectiveRole(_:)`` で読む — 作り直しの最中に出る要求が「出た時点のソースを本番に作り直す」と決めたら、この版を
    ///   本番の版として引き継ぐ (同じ版を 2 度作り直さない)。
    /// - Parameter requested: 作り直す要求 (`rebuild`) で起きた回か (#3428)。
    ///   記録に `requested` を書く。
    /// - Parameter saved: まとめた作り直しに保存 (中身の変わった読み) が含まれるか。捨てるときの名乗りを選ぶ
    ///   (``discardAudition(saved:)``)。作り直す要求だけなら、保存した版ではなく頼みを捨てたと名乗る。
    /// - Returns: 記録。**試聴の版で、その試聴を作り直しの最中に出た回は `nil`** — 版は捨てて名乗り
    ///   (``discardAudition(saved:)``)、記録も書かない (出る要求が本番の版の記録へ戻している)。
    private func rebuildAndReplace(
        stamp: String?, audition: Int?, initial: Bool = false, requested: Bool = false, saved: Bool = true
    ) async -> BuildReport? {
        isRebuilding = true
        let buildsBefore = buildCount
        rebuildingAudition = audition
        let version = ReadVersion(stamp: stamp)
        rebuildingVersion = version
        rebuildingRequested = requested
        defer {
            isRebuilding = false
            rebuildingAudition = nil
            rebuildingVersion = nil
            rebuildingRequested = false
            // **本番の版の作り直しの最中に出た試聴の版は、この作り直しが済んでから扱いを決める** (#3796)。本番が走って
            // いなければ (作り直しの失敗・起こせない)、出た時点のソースを本番に作り直す例外 (``Left/starts``) と同じく、
            // その試聴で読んだ版を本番の版として作る。走っていれば、次の拍がその版を捨てて名乗る — ただし、この作り直しの
            // 版を起こせず、プレビューも戻せないなら、作る (``settleStuckPreview()``)
            if let left = auditionLeftWhileBuilding {
                auditionLeftWhileBuilding = nil
                let hasReplaced =
                    buildCount > buildsBefore
                    && child.map { launchBuilds[$0.processIdentifier] == buildCount } == true
                if production == nil {
                    leftWithStuckPreview = false
                    sourceRebuildThrough = max(sourceRebuildThrough, left)
                } else if !hasReplaced {
                    settleStuckPreview()
                }
            }
        }
        // 役は読んだ時点のもの。出る要求が本番の版として引き継いだら本番 (下の分岐はどれも、その時点の扱いで読む)
        var forAudition: Bool { effectiveRole(audition) != nil }
        // **試聴の版で、その試聴をもう出ていれば捨てる** (#3796)。本番にはしない
        var discarded: Bool { effectiveRole(audition).map { $0 != readingRole } ?? false }
        let detectMs = noticedAt.map { (hooks.now() - $0) * 1000 }
        noticedAt = nil
        // **前の巡回の止め方を持ち越さない。** 作り直しが通らなければこの回は子を止めない
        // ので、消さずにおくと**何も止めていない回に**「強制終了した」と名乗ることになる
        lastStop = nil

        // **始めることを、始める前に言う。** 作り直しはこの流れを塞ぐので、後から言うと
        // 待っている間が無言になる (#695)
        willRebuild(initial)

        // **始める前に置く。** 壊れたままのソースで作り直しを繰り返さないため (直したら
        // 世代が変わるので、そのとき次の作り直しが走る) であり、かつ**作り直しの最中に来た
        // 巡回が、いま作り直している世代を「変化」と読まない**ためである。
        //
        // 終わってから置いていた頃は、初回の作り直し (いちばん長い) の最中に来た巡回が
        // 変化だと読んで「気付いた時刻」を置き、それが次の保存まで残った — 記録の
        // `detect_ms` に、保存を待っていた時間がまるごと乗る (手元では 12 秒を実測)。
        // 作り直しが main actor を塞がなくなって、初めて巡回がそこへ来るようになった (#834)
        lastVersion = version

        let buildStarted = hooks.now()
        rebuildStartedAt = buildStarted
        let rebuilt: RunCommand.Rebuilt
        isBuilding = true
        // **置き場の実行ファイルは、作り直している間は誰の版とも言えない** (#3428)。通らなければ不明のまま (``built``)
        built = nil
        do throws(CommandFailure) {
            rebuilt = try await hooks.rebuild(directory)
        } catch {
            // **起こせなかったことを、作り直しの失敗と同じ顔にする。** 終了コードは 1 に
            // 倒し、**理由は本文に載せる** — 顔だけ揃えて理由を捨てていた頃は、記録の
            // `output` が空になり、読み手にも端末にも「失敗した」しか届かなかった (#1100)
            rebuilt = RunCommand.Rebuilt(
                status: 1, output: error.message, executable: nil,
                binPath: context.directory(under: directory), product: context.product)
        }
        let buildMs = (hooks.now() - buildStarted) * 1000
        isBuilding = false
        buildProgressed(nil)
        // 通ったなら、置き場の実行ファイルはこの版である — 捨てる試聴の版でも (起こし直す要求が見る・#3428)。通らなかった・
        // 途中で止めた回は不明のまま — 資材の束は組み立てと別に組まれるので、置き場は書き換わっているかもしれない
        if rebuilt.status == 0, rebuilt.executable != nil { buildCount += 1 }
        let build = buildCount
        if rebuilt.status == 0, stoppedReport == nil, rebuildStop == nil {
            built = rebuilt.executable.map { (build, stamp, $0) }
        }

        // **止めている最中なら、止め終えてから見る。** 止めた子は終了コードを持って戻るので、
        // 記録を書き終える前に下を読むと、止めた記録が失敗で書き直される (#1147)。止める待ちが
        // main actor を塞がなくなったので、続きが先に走りうる ([#2576](https://github.com/mokume-metal/mokume/issues/2576))
        _ = await rebuildStop?.value

        // **途中で止めた回は、戻ってきた結果で何も決めない。** 止めた子の終了コードで
        // 失敗を書き直すと、止めた記録が「壊れていた」に化ける。子も起こさない — 止めるのは
        // 見張りが終わるときだけである (#1147)
        if let stoppedReport { return stoppedReport }

        // **試聴の版で、その試聴を作り直しの最中に出た回は、結果で何も決めない** (#3796)。通っても起こさず、通らなくても
        // 記録を書かない — 区画 `build` の記録とソースの世代の控えは、出る要求が本番の版へ戻している
        // (``leaveAudition(_:into:)``)。本番は動かさない
        if discarded { return discardAudition(saved: saved) }

        // **在るのに起こせない成果物を「建っていない」と言わない** (#2521)。作り直しは実行
        // できるものだけを「建った」と返すので、実行ビットの無い成果物は下の「建っていない」へ
        // 落ちていた。通ったのに起こせない回として名乗り、走っているものは落とさない
        if rebuilt.status == 0, rebuilt.executable == nil, let product = rebuilt.product,
            let reason = RunCommand.unrunnableProduct(product, in: rebuilt.binPath)
        {
            let failure = CommandFailure.cannotLaunch(
                tool: product, place: directory.path, reason: reason)
            return finish(
                .notStarted(
                    reason: failure.message, buildOutput: rebuilt.output, stamp: stamp,
                    configuration: configurationName,
                    timings: .init(detectMs: detectMs, buildMs: buildMs, relaunchMs: nil)),
                audition: forAudition, requested: requested)
        }

        // **通ったことと、走らせるものが在ることは別である。** 置き場を他の誰かと
        // 共有していると、作り直しが「通った」のに実行ファイルが建っていないことが
        // 起きる (#1055)。そこを成功として記録すると、症状は「作り直したと出たのに
        // 絵が止まっている」になり、**記録のどこにも理由が出ない** (#1066)
        guard rebuilt.status == 0, let executable = rebuilt.executable else {
            // **走っているものは落とさない。** 直前の版が動き続けるのが、
            // 作り直しが失敗したときに最も助かる振る舞いである
            return finish(
                .failed(
                    status: rebuilt.status,
                    output: unbuiltNotice(rebuilt) ?? rebuilt.output, stamp: stamp,
                    configuration: configurationName,
                    timings: .init(detectMs: detectMs, buildMs: buildMs, relaunchMs: nil)),
                audition: forAudition, requested: requested)
        }

        // **終われと言われた後は、起こさない。** ここへ来るのは作り直しを待っている間に
        // 巡回が畳まれた回で、起こしても止める者がもう居ない (#834)。作り直し自体は通って
        // いるので、記録には通ったと書いて「起こしていない」だけを名乗る
        //
        // **起こさなかった理由を本文の頭で名乗る** (#2521)。`launched: false` だけでは、
        // 起こせなかった回と見分けが付かない
        func notStartedForStopping() -> BuildReport {
            finish(
                .notStarted(
                    reason: Self.stopRequestedNotice, buildOutput: rebuilt.output, stamp: stamp,
                    configuration: configurationName,
                    timings: .init(detectMs: detectMs, buildMs: buildMs, relaunchMs: nil)),
                audition: forAudition, requested: requested)
        }
        guard !stopRequested else { return notStartedForStopping() }

        // **試聴の版は、本番の世代に触れない** ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
        // 前の試聴の子を止めてから、新しい版を試聴の子として起こす (試聴の子は重ねない)。**止めている間に試聴を
        // 出た回は、版を捨てる** ([#3796](https://github.com/mokume-metal/mokume/issues/3796)) — 役は読んだ時点で
        // 決まっていて、出た時刻で本番の版に変わらない
        if overlapsGenerations, forAudition {
            let auditionStarted = hooks.now()
            let previousAudition = auditionChild
            // 期限に掛かったことは、通常の差し替えと同じ口 (``lastStop``) で口の側が名乗る
            if let stopped = await retireAudition() { lastStop = stopped }
            // **止めた試聴の子の頼み (カーソルの捕まえ・隠し) を下ろす** — プレビューは、次の試聴の子が絵を出すまで
            // その子の最後の絵を映す。止めた後に伝える (止めるまでに書く 1 枚で台が読み直す・``retireAfterFallback()``)
            if let previousAudition { relinquishesDisplay([previousAudition.processIdentifier]) }
            if let early = interruptedWhileStopping(notStarted: notStartedForStopping) {
                return early
            }
            if discarded { return discardAudition(saved: saved) }
            // 止めている間に出る要求がこの版を本番の版として引き継いだら、下の通常の差し替えへ続ける (#3796)
            if forAudition {
                // **本番が乗り換えを待っている間は、試聴の子を起こさない** (保留する)。前の本番 (``outgoing``) を
                // 畳んで試聴の子を起こすと、乗り換えを待つ新しい本番が 1 枚目の前に落ちたとき、戻る先 (前の本番) が
                // 無く、作品のウィンドウが凍る (``restorePreviousGeneration(afterLosing:)``)。乗り換えが決着してから
                // (映った・落ちて前の版に戻った) 起こす (``resumePendingAudition()``)。生きている子は 2 つまで
                if isProductionSettling {
                    pendingAudition = PendingAudition(
                        executable: executable, stamp: stamp, build: build, buildOutput: rebuilt.output,
                        detectMs: detectMs, buildMs: buildMs, requested: requested)
                    return finish(
                        .notStarted(
                            reason: BuildReport.auditionDeferredNotice, buildOutput: rebuilt.output,
                            stamp: stamp, configuration: configurationName,
                            timings: .init(detectMs: detectMs, buildMs: buildMs, relaunchMs: nil)),
                        audition: true, requested: requested)
                }
                pendingAudition = nil
                return launchAudition(
                    executable: executable, stamp: stamp, build: build, buildOutput: rebuilt.output,
                    detectMs: detectMs, buildMs: buildMs, relaunchStarted: auditionStarted,
                    requested: requested)
            }
        }

        guard
            let swap = await swapProduction(
                executable: executable, stamp: stamp, build: build, clock: productionClock)
        else {
            return interruptedWhileStopping(notStarted: notStartedForStopping) ?? notStartedForStopping()
        }
        let relaunchStarted = swap.relaunchStarted
        let relaunchMs = swap.relaunchMs
        let launchFailure = swap.launchFailure
        let launchedNew = launchFailure == nil
        let measuresFirstFrame = swap.measuresFirstFrame

        let timings = BuildReport.Timings(
            detectMs: detectMs, buildMs: buildMs, relaunchMs: relaunchMs)
        let report: BuildReport =
            if let launchFailure {
                .notStarted(
                    reason: launchFailure.message, buildOutput: rebuilt.output, stamp: stamp,
                    configuration: configurationName, timings: timings)
            } else {
                .launched(
                    output: rebuilt.output, stamp: stamp, configuration: configurationName,
                    timings: timings)
            }
        return finish(
            report, firstFrameSince: measuresFirstFrame && launchedNew ? relaunchStarted : nil,
            audition: false, requested: requested)
    }

    /// 本番の子を、新しく起こした子へ差し替える (#3428 で作り直しから切り出した)。
    ///
    /// **作り直しの後の差し替え (``rebuildAndReplace(stamp:audition:initial:requested:saved:)``) と、起こし直し
    /// (``performRestart(_:)``) が同じ手順を通る** — 前の世代を重ねる・起こせなかったら前の役へ戻す・台へ伝える、の規律を
    /// 2 か所に分けない。
    ///
    /// - Parameter build: `executable` を建てた作り直しの通し番号 (``launchBuilds``)。
    /// - Parameter clock: 新しい子へ渡す時計の場所の番号 (``Hooks/selectClock``)。
    /// - Returns: 差し替えた結果。**前の子を止めている間に、作り直しを止める・見張りを終える頼みが来たら `nil`**
    ///   (起こさずに抜ける・``interruptedWhileStopping(notStarted:)``)。
    private func swapProduction(
        executable: URL, stamp: String?, build: Int, clock: Int
    ) async -> ProductionSwap? {
        let relaunchStarted = hooks.now()
        // **起こせなかった回に、前の世代を元の役へ戻すための控え。** 重ねる見張りは、起こす前に
        // 走っている世代を `outgoing` へ回す (下)。その乗り換えの待ち印もここで控える
        var handedOver: (process: Process, wasAwaitingPromotion: Bool)?
        // **どの世代の合図か区別できる回だけ測る。** 前の世代がまだ乗り換わらずに生きて
        // いると、次の合図はそちらのものかもしれない。新しいライブラリの子は目録が子の番号を名乗り、
        // 合図は待っている世代のものだけを受ける (``generationPromoted(pid:)``・#2982) が、番号を
        // 名乗らない古いライブラリの子は印が無いので、ここでは区別できる回だけを測る
        let measuresFirstFrame =
            overlapsGenerations && hasSeenPromotion
            && !(awaitingPromotion && child?.isRunning == true)
        if overlapsGenerations {
            // **止めるのは、新しい世代が画面に出てからである** (#1142)。合図が来ないまま
            // 次の保存が来た回は、ここで必ず止める — 重ねるのは 1 世代だけである
            // **映っている世代が、まだ乗り換えを待っている回だけ。** 乗り換えの合図の後は、止め終えるまで
            // `outgoing` が残るが、台は既に新しい子へ映している — そこで伝えると、生きて映っている世代の
            // 頼みを手放させる (#2983)
            let displayedGenerationRetired = outgoing != nil && awaitingPromotion
            let retiredPIDs = generationPIDs(of: outgoing)
            await retireOutgoing()
            // **映っていた世代を、乗り換えの合図が来ないまま畳んだ回** — 台は畳まれた世代の頼みを持ち続け、
            // 読み直す契機も来ない (#2983)
            // **待った後にもう 1 度、乗り換えを待っているかを見る。** 止めている間に台が次の世代へ乗り換えて
            // (合図が走って待ちが下りて) いれば、映っているのは生きている新しい世代である。番号を名乗る世代は
            // 台が番号で外すが、名乗らない世代 (古いライブラリ) は、ここで外さないと手放させてしまう
            if displayedGenerationRetired && awaitingPromotion { relinquishesDisplay(retiredPIDs) }
            if stoppedReport != nil || stopRequested { return nil }
            handedOver = child.map { ($0, awaitingPromotion) }
            outgoing = child
            child = nil
        } else {
            await stop()
            if stoppedReport != nil || stopRequested { return nil }
        }
        // **起こせなかった理由は記録の本文の頭へ載せる** (#2521)。作り直しの出力はその後に
        // 続ける — 建っていない回 (``unbuiltNotice(_:)``) と同じ形で、読み手は頭の行で
        // 何が起きたかを読める
        // **新しい子を起こす前に、古い目印を掃く** (#2350)。後の子が同じ pid を巡り当てても、倒れたと読まれない
        //
        // **ただし、乗り換えを待っていた世代の目印は残す** — 起こせなかった回は、その世代を現役へ戻して待たせ続ける
        // (下)。巡回が読む前に消すと、倒れた子の合図を受けられない。起こせた回は後で掃く
        let keptMarker = handedOver.flatMap { $0.wasAwaitingPromotion ? $0.process.processIdentifier : nil }
        sweepFellBackMarkers(keeping: keptMarker)
        prepareStartFailureNotes()
        // **絵を出したと覚えるのは、生きている世代のぶんだけ。** 番号は使い回されるので、居なくなった世代の
        // 覚えを残すと、同じ番号の新しい子を、もう絵を出したと読む (#3172)
        let live = [child, outgoing, auditionChild].compactMap { $0?.processIdentifier }
        shownPIDs.formIntersection(live)
        stageSilentPIDs.formIntersection(live)
        launchedTool = executable.lastPathComponent
        var launchFailure: CommandFailure?
        hooks.selectClock(.init(place: clock))
        do throws(CommandFailure) {
            child = try hooks.launch(
                executable, directory, stamp, reportsRate ? configurationName : nil)
        } catch {
            child = nil
            launchFailure = error
            forgetBuiltIfVanished(error)
        }
        noteLaunched(child, stamp: stamp, build: build)
        // **試聴に入っていない通常の差し替えは、試聴の覚えを捨てる** (#3565)。子の番号は使い回されるので、
        // 残すと、同じ番号を得た本番の子の目録を作品のウィンドウが採らない
        // **試聴を出る要求が子を止めている最中に来た通常の保存でも、ここで止まりきらない試聴の子の番号を落とさない。**
        // 上の ``retireOutgoing()`` が止めている最中の子すべて (``settle()``) を待ってから戻るので、この行に来る
        // ときは試聴の子は止まり切っている (#3565)
        if !isAuditioning { auditionPIDs.removeAll() }
        // **書き口を塞がない形にしてから渡す。** 入力が来るのはウィンドウが出た後なので、ここで
        // 立てておけば「読まない子へ書いて固まる」回は作れない (#1296)
        unblockWriting(to: child)
        expectsGeneration(generationPIDs(of: child))
        let relaunchMs = (hooks.now() - relaunchStarted) * 1000
        let launchedNew = child != nil
        awaitingPromotion = overlapsGenerations && launchedNew
        // **起こせなかった回は、走っている世代の役を動かさない** ([#3481](https://github.com/mokume-metal/mokume/issues/3481))。
        // 前の世代は `outgoing` へ回したままだと、「前の版」と取り違えられる — 乗り換えを待っていた世代が
        // 待ちを忘れて、自分の番号の合図で畳まれる。映っていた世代が、次の保存で畳まれるのに台へ手放したと
        // 伝わらない。走っているものは落とさない (作り直しが通らない回と同じ顔)。回す前の役と待ち印へ戻す
        var restoredPrevious = false
        if !launchedNew, let handedOver, outgoing === handedOver.process, handedOver.process.isRunning {
            child = handedOver.process
            outgoing = nil
            awaitingPromotion = handedOver.wasAwaitingPromotion
            restoredPrevious = true
        }
        // **戻さなかった回は、残した目印を掃く。** 前の世代は退役待ちか居ないので、もう読む者が居ない。
        // 起こしたばかりの子の目印は、まだ置かれていなくても残す (置くのは子で、掃くと倒れた知らせを失う)
        if keptMarker != nil, !restoredPrevious { sweepFellBackMarkers(keeping: child?.processIdentifier) }
        // **本番のまま読んだ版を、試聴に入った後で起こした回は、出るときの戻り先を新しい本番に合わせる**
        // ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。入ったときに覚えさせた世代 (``enterAudition``) は
        // 乗り換えれば畳まれる — 合わせないと、出るときにプレビューが新しい本番へ戻れない
        if isAuditioning {
            holdsPreviewGeneration(
                [outgoing, child].compactMap { $0 }.filter(\.isRunning).map(\.processIdentifier))
        }
        return ProductionSwap(
            relaunchStarted: relaunchStarted, relaunchMs: relaunchMs, launchFailure: launchFailure,
            measuresFirstFrame: measuresFirstFrame)
    }

    /// 起こすときに実行ファイルが消えていたら、置き場の版を不明にする (``built``・#3428)。置き場が外から書き換えられた疑いがある。
    private func forgetBuiltIfVanished(_ failure: CommandFailure) {
        if case .executableVanished = failure { built = nil }
    }

    /// 本番の子を差し替えた結果 (``swapProduction(executable:stamp:build:clock:)``)。
    private struct ProductionSwap {
        /// 差し替えを始めた時刻。
        let relaunchStarted: Double
        /// 差し替えにかかった時間 (ミリ秒)。
        let relaunchMs: Double
        /// 起こせなかった理由。起こせたら `nil`。
        let launchFailure: CommandFailure?
        /// 新しい絵が出るまでを測れる回か (どの世代の合図か区別できる)。
        let measuresFirstFrame: Bool
    }

    /// 終わった試聴の版を捨てる ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。**捨てる経路はどれもここを通る** —
    /// 作り直しが済んだ後 (``rebuildAndReplace(stamp:audition:initial:requested:saved:)``) も、取りかかる前 (``tick()``) も。
    ///
    /// **捨てたことを名乗らせる** (``takeDiscardedAudition()``)。名乗らないと、作り直しの始まりを名乗った回は端末が
    /// 「作り直している」で止まってプレビューは回る印のまま残り、取りかかる前に捨てた回は、試聴の中で保存した版が黙って
    /// 消える。
    ///
    /// 終わった試聴の中で読んで控えた版と頼んだ作り直し (``pending``) も、ここで一緒に捨てる — 次の拍が同じ判断で捨てるので、
    /// 名乗りを 1 行にまとめる。控え (``unadoptedVersion``) は捨てた保存の版へ寄せ、次の拍が本番へ作り直さない。
    ///
    /// - Parameter saved: 進行中の作り直しを捨てる回で、その作り直しに保存が含まれていたか。取りかかる前に捨てる回は `false`
    ///   (控えの列の中身で決まる)。捨てたものに保存が 1 つも無ければ、頼んだ作り直しを捨てたと名乗る。
    private func discardAudition(saved: Bool = false) -> BuildReport? {
        let ended = { [self] (item: Pending) in item.kind != .restart && hasEnded(item.role) }
        let savedVersion = saved || pending.contains { ended($0) && $0.isSave }
        if case .save(let version)? = pending.first(where: { ended($0) && $0.isSave })?.kind {
            unadoptedVersion = version
        }
        if pending.contains(where: ended) {
            pending.removeAll(where: ended)
            noticedAt = nil
        }
        discardedAudition = DiscardedAudition(productionRunning: production != nil, savedVersion: savedVersion)
        return nil
    }

    /// 終わった試聴の版を捨てたこと。口の側が名乗る文を選ぶ材料。
    struct DiscardedAudition: Equatable {
        /// 捨てたときに作品のウィンドウで本番が走っていたか。**走っていなければ「本番はそのまま」と言わない。**
        let productionRunning: Bool
        /// 捨てたものに、試聴の中で保存した版があったか。無ければ捨てたのは作り直す要求だけで、「保存せよ」と案内しない。
        let savedVersion: Bool
    }

    /// 終わった試聴の版を捨てたか。**読むと下りる** — 口の側 (``WatchCommand/step(_:viewer:stopped:preview:)``) が 1 度だけ名乗る。
    func takeDiscardedAudition() -> DiscardedAudition? {
        defer { discardedAudition = nil }
        return discardedAudition
    }
    private var discardedAudition: DiscardedAudition?

    // MARK: - 試聴 (#3565)

    /// 区画 `watch`。
    var watchFacet: URL { WorkDirectory.facet(WorkDirectory.watchFacetName, under: facetBase) }

    /// 区画 `watch` を用意して、要求に答え始める ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///
    /// **前の見張りが残した要求と応答は引き継がない。** 置かれたままの要求は、いまの見張りに向けたものでは
    /// ない — 引き継ぐと、起動した直後に試聴へ入る。同じ場所に見張りは 1 本しか居ない
    /// (``WatchPlaceLock``) ので、残っているのは死んだ前任のものだけである。
    ///
    /// - Returns: 区画を作れなかったときの理由の 1 行。**作れなければ要求には答えない** — 黙っていると、置いた要求に
    ///   いつまでも応答が返らない。名乗るのは口の側である (``WatchCommand``)。作れれば `nil`。
    @discardableResult
    func serveRequests() -> String? {
        try? FileManager.default.removeItem(at: watchFacet)
        do {
            try FileManager.default.createDirectory(
                at: watchFacet, withIntermediateDirectories: true)
        } catch {
            requests = nil
            return error.localizedDescription
        }
        requests = RequestFile(facet: watchFacet, handover: .rereadsReport)
        return nil
    }

    /// 区画 `watch` の要求に答えているか。区画を作れなかった見張り (``serveRequests()`` が理由を返した) では `false` で、
    /// プレビューは要求を置くボタンを出さない — 置いても応答が返らない。
    var servesRequests: Bool { requests != nil }

    /// プレビューに書く試聴の状態 (#3567)。口の側 (``WatchCommand``) が拍ごとにプレビューへ押し込む。
    ///
    /// **区画 (観測・入力・つまみ) に応える子は、走っている本番が居れば本番である** — 権利は先に居る世代が消えるまで持つ
    /// (`FacetClaim`) ので、本番が自分で消えた後は試聴の子が引き継ぐ。どちらも走っていなければ応える子は居ない。
    var watchStatus: WatchStatus {
        guard isAuditioning else { return .notAuditioning }
        if production != nil { return .auditioning(facetsAnsweredBy: .production) }
        if auditionChild?.isRunning == true { return .auditioning(facetsAnsweredBy: .audition) }
        return .auditioning(facetsAnsweredBy: nil)
    }

    /// 要求に答えるのをやめ、区画を畳む。**見張りが終わるときに呼ぶ。**
    func closeRequests() {
        requests = nil
        try? FileManager.default.removeItem(at: watchFacet)
    }

    /// 要求に答えた結果のうち、口の側 (``WatchCommand``) が名乗るもの。
    struct Answered {
        /// 端末へ出す行。
        var lines: [String] = []
        /// 試聴の子を止めたなら、その結果 (期限に掛かったことを名乗る)。
        var stopped: StopOutcome?
        /// プレビューへも出す 1 行 (起こし直す要求を断った回・#3428)。端末へは ``lines`` が出す。
        var notice: String?
    }

    /// 区画 `watch` に、まだ応えていない要求があれば答える ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///
    /// **応えようとしたことは、待たずに記録する** (``RequestFile/markHandled(_:)``)。試聴を出る応答は子を止める
    /// 待ちを挟むので、その間に次の巡回が同じ要求を拾い直さない。**応答は必ず書く** — `id` が読めれば、
    /// 解けなかった要求にも断る理由を返す ([ADR-0018] 決定 3)。
    ///
    /// [ADR-0018]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0018-observation-and-control-surface.md
    ///
    /// - Returns: 要求が無ければ `nil`。
    ///
    /// ## 要求は 1 本ずつ処理する
    ///
    /// 巡回の拍は別々の `Task` で、試聴を出る応答は子を止める待ちで main actor を手放す。**その間に次の拍が来て
    /// 次の要求を読むと、2 つの要求が重なって走り**、応答が後勝ちで食い違う (出る応答が、直後に入った試聴の子を
    /// 名乗る)。前の要求の応答を書き終えるまで次を読まない — 置かれた要求は消えず、次の拍が拾う。
    ///
    /// ## 閉じた後は書かない
    ///
    /// 待っている間に見張りが終わる (``closeRequests()``) と、応答を書くと畳んだはずの区画 `watch` が復活する。
    /// 閉じた後は応答を書かない。
    func answerRequests() async -> Answered? {
        guard !isAnswering, let requests, let pending = requests.pending() else { return nil }
        isAnswering = true
        defer { isAnswering = false }
        requests.markHandled(pending.id)
        var answered = Answered()
        let report: WatchReport
        switch pending {
        case .unreadable(let id, let reason):
            report = refusal(id: id, action: nil, .unreadable, detail: reason)
        case .request(let request):
            switch request.known {
            case .audition?: report = enterAudition(request, into: &answered)
            case .leave?: report = await leaveAudition(request, into: &answered)
            case .send?: report = sendAudition(request, into: &answered)
            case .rebuild?: report = askRebuild(request)
            case .restart?: report = askRestart(request, into: &answered)
            case nil: report = refusal(id: request.id, action: request.action, .unknownAction)
            }
        }
        // **断った要求は、行の無いものも 1 行で名乗る** (#3567)。プレビューのボタンから置いた要求が、何も起きないように見えない
        if !report.accepted, answered.lines.isEmpty, let reason = report.reason {
            let line = Self.declinedLine(action: report.action, reason: reason, detail: report.detail)
            answered.lines = [line]
            answered.notice = line
        }
        // **待っている間に閉じられたら、応答は書かない** (書くと区画が復活する)
        if self.requests === requests {
            AtomicFile.publishJSON(report, to: requests.reportURL, "the watch reply")
        }
        return answered
    }

    /// 断った応答。**いまの役も載せる。**
    private func refusal(
        id: String, action: String?, _ reason: WatchReport.Reason, detail: String? = nil
    ) -> WatchReport {
        WatchReport(
            id: id, action: action, accepted: false, reason: reason, detail: detail,
            auditioning: isAuditioning, production: generation(of: production),
            audition: generation(of: auditionChild))
    }

    private func acceptance(_ request: WatchRequest) -> WatchReport {
        WatchReport(
            id: request.id, action: request.action, accepted: true, reason: nil, detail: nil,
            auditioning: isAuditioning, production: generation(of: production),
            audition: generation(of: auditionChild))
    }

    /// 走っている本番の子。乗り換えを待つ間は、まだ前の世代 (``outgoing``) が作品のウィンドウに映っている。
    ///
    /// **走っているほうを返す。** 前の世代が乗り換えを待つ間に自分で消えても、その後ろの子 (``child``) は
    /// 走っている — `outgoing ?? child` と引くと、消えたほうを本番と読んで「本番が居ない」と言う。
    private var production: Process? {
        [outgoing, child].lazy.compactMap { $0 }.first { $0.isRunning }
    }

    /// 生きている子の名乗り。**居ない・死んでいる子は名乗らない。**
    private func generation(of process: Process?) -> WatchReport.Generation? {
        guard let process, process.isRunning else { return nil }
        return WatchReport.Generation(
            pid: process.processIdentifier, stamp: launchStamps[process.processIdentifier])
    }

    /// 起こした子の刻印と作り直しの通し番号を控える。生きている子のぶんだけ持つ (番号は使い回される)。
    private func noteLaunched(_ process: Process?, stamp: String?, build: Int) {
        let live = Set([child, outgoing, auditionChild].compactMap { $0?.processIdentifier })
        launchStamps = launchStamps.filter { live.contains($0.key) }
        launchBuilds = launchBuilds.filter { live.contains($0.key) }
        auditionReports = auditionReports.filter { live.contains($0.key) }
        restartedChildren = restartedChildren.filter { live.contains($0.key) }
        guard let process else { return }
        launchStamps[process.processIdentifier] = stamp
        launchBuilds[process.processIdentifier] = build
    }

    /// 試聴に入る。
    ///
    /// **入っても、いま走っているものには何も触らない。** 以後に読んだ保存が、試聴の子を起こす。入る前に読んだ保存は、
    /// 読みや作り直しの最中に入っても本番の版である ([#3796](https://github.com/mokume-metal/mokume/issues/3796)・``readingRole``)。
    private func enterAudition(_ request: WatchRequest, into answered: inout Answered) -> WatchReport {
        // ウィンドウを出せなかった見張りは、子が自分のウィンドウを開く。プレビューが無いので、試聴の相手が居ない
        guard overlapsGenerations else {
            return refusal(id: request.id, action: request.action, .noPreview)
        }
        guard !isAuditioning else {
            return refusal(id: request.id, action: request.action, .alreadyAuditioning)
        }
        // 試聴は、走っている本番を守るためのもの。守る相手が居なければ、普通に起こせば足りる
        guard let production else {
            return refusal(id: request.id, action: request.action, .noProduction)
        }
        // **作品のウィンドウが、番号を名乗る本番を映していなければ入らない** (古いライブラリの子は番号を名乗らない)。
        // 試聴の版と本番を番号で区別できないので、入ると試聴の版が作品のウィンドウにも出て、ウィンドウの入力は本番へ届く
        // (絵と宛先が食い違う)。まだ何も映していないウィンドウでも断る — 映してから入り直せばよい
        guard windowShowsPID() != nil else {
            return refusal(id: request.id, action: request.action, .unidentifiedGeneration)
        }
        isAuditioning = true
        auditionCount += 1
        previewFollowing = nil
        auditionIsUnidentified = false
        // 出た時点のソースのままの控え (``unadoptedVersion``) は下ろさない。入っても何も起こさず、中身を変えた保存が試聴の子を起こす
        pendingAudition = nil
        hasNamedAuditionDeparture = false
        // 試聴の子が何度入れ替わっても、出るときの戻り先 (作品のウィンドウが映す本番。乗り換えを待つ間は 2 つ) を失わない
        holdsPreviewGeneration(
            [outgoing, child].compactMap { $0 }.filter(\.isRunning).map(\.processIdentifier))
        answered.lines = [Self.auditioningNotice]
        return acceptance(request)
    }

    /// 試聴を出る。試聴の子を止め、プレビューを本番の絵へ戻し、区画 `build` の記録を本番の版へ戻す。
    ///
    /// **戻る先は、作品のウィンドウが最終的に映す本番である。** 乗り換えを待っている間は、いまのウィンドウは前の世代
    /// (``outgoing``) を映すが、乗り換えれば前の世代は畳まれ、ウィンドウは新しい側 (``child``) を映す。前の世代へ戻すと、
    /// 畳まれた瞬間に最後の絵で凍り、入力は新しい側へ届く (絵と宛先が食い違う)。新しい側へ戻れなければ、前の世代へ。
    private func leaveAudition(
        _ request: WatchRequest, into answered: inout Answered
    ) async -> WatchReport {
        guard isAuditioning else {
            return refusal(id: request.id, action: request.action, .notAuditioning)
        }
        isAuditioning = false
        previewFollowing = nil
        auditionIsUnidentified = false
        pendingAudition = nil
        // 次の試聴の子は、また本番の時計を引き継ぐ (``auditionClock``・#3428)
        auditionClock = nil
        // **先にプレビューを戻す。** 試聴の子を止める待ちの間に、止まる子の最後の絵を映し続けない。本番が
        // 消えていれば戻り先が無く、プレビューは試聴の子の最後の絵のまま残る
        let hasProduction = [child, outgoing].contains { $0?.isRunning == true }
        let returned = returnPreviewToProduction()
        leftWithStuckPreview = false
        // 送った子が作品のウィンドウの乗り換えを待つ間は、前の本番を覚えさせておく — 乗り換えの前に送った子が終わると、
        // プレビューの戻り先になる (``withdrawSend(afterLosing:)``・#4389)
        let mayWithdraw = child.map(isAwaitingSentWindow(_:)) ?? false
        holdsPreviewGeneration(
            mayWithdraw ? [outgoing].compactMap { $0 }.filter(\.isRunning).map(\.processIdentifier) : [])
        // **区画 `build` の記録とソースの世代の控えは、出た後の本番に合わせる** ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
        // 試聴の版のままだと、状況を読む書き手は存在しない版を見て、控えが試聴の版の世代だと、本番の版へ戻した後の
        // ソースが作り直されない。出る要求は本番を作り直さない — **ただし次の 2 つは例外である**:
        // - 本番が居ない (試聴中に落ちた): 守る相手が居ない。出た時点のソースで本番を起こす
        // - 本番は居るがプレビューを戻せなかった: 絵が食い違うので、出た時点のソースを作り直して両方に出す
        //
        // **試聴の中で読んだ版は、出方ごとに 1 か所で扱いを決める** ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。
        // 「いま読んである・作り直している版」をどうするかは、この `left` だけで決まる:
        // - `.building` (う): 進行中の作り直しが本番の版 (入る前に読んだ版・前の出る要求が引き継いだ版) — その版が完了時に
        //   本番になる (控えも記録も、その作り直しのものが正しい)。この試聴で読んだ版の扱いは、その作り直しが済んでから
        //   決める (``auditionLeftWhileBuilding``)
        // - `.starts` / `.rebuilds` (い): 出た時点のソースを本番に作り直す。**進行中の作り直しは本番の版として引き継ぎ**、
        //   世代の控えをその版にする — 捨てたと名乗らず、同じ版を 2 度作り直さない。進行中の作り直しが無ければ、
        //   控えの列へ作り直しを積む。この試聴までに読んだ版も本番の版として作る (``rebuildForProduction(_:)``)
        // - `.kept` (あ): 本番は動かない。試聴の中で読んだ版は、作り直しの最中のものも、取りかかる前のものも捨てて名乗る
        //   (``discardAudition(saved:)``)。控えは進行中の版の世代 (作り直しが始めるときに置いた ``lastVersion``) で、捨てた版を
        //   次の拍が本番へ作り直さない
        let left: Left
        // 見張りが最後に読んだ、出た時点の版。前に出たときの控えが残っていれば、それから何も読んでいない
        let source = unadoptedVersion ?? lastVersion
        if isRebuilding, effectiveRole(rebuildingAudition) == nil {
            auditionLeftWhileBuilding = max(auditionLeftWhileBuilding ?? 0, auditionCount)
            leftWithStuckPreview = !returned
            left = .building(previewStuck: !returned)
        } else if !hasProduction {
            unadoptedVersion = nil
            rebuildForProduction(source)
            left = .starts
        } else if returned {
            restoreProductionRecord(holding: true)
            left = .kept
        } else {
            restoreProductionRecord(holding: false)
            rebuildForProduction(source)
            left = .rebuilds
        }
        let leaving = auditionChild
        answered.stopped = await retireAudition()
        // 戻れなかったときは、プレビューが試聴の子の頼み (カーソルの捕まえ) を持ったままになる
        if let leaving { relinquishesDisplay([leaving.processIdentifier]) }
        answered.lines = [Self.leftNotice(left)]
        return acceptance(request)
    }

    /// プレビューを、作品のウィンドウが最終的に映す本番へ戻す。戻れなければ、その前の世代へ (``leaveAudition(_:into:)``)。
    private func returnPreviewToProduction() -> Bool {
        [child, outgoing].lazy.compactMap { $0 }.filter(\.isRunning)
            .contains { returnsPreviewToGeneration($0.processIdentifier) }
    }

    /// 本番の版の作り直しの最中に、プレビューを戻せないまま試聴を出て、その作り直しの版が本番にならなかった (失敗・起こせない・
    /// 最初の絵の前に落ちた) 回の後始末 (#4388)。
    ///
    /// **戻せるかをここで見直す** — 出た時点では戻せなくても、本番が目録を置いた後なら戻せる。まだ戻せなければ、出た時点の
    /// ソースを本番として 1 回作り直し、両方のウィンドウに出す (``Left/rebuilds`` と同じ扱い)。入り直した試聴の中では本番を
    /// 動かさず、次に出る要求が決める。
    private func settleStuckPreview() {
        guard leftWithStuckPreview else { return }
        leftWithStuckPreview = false
        guard !isAuditioning, !returnPreviewToProduction() else { return }
        // 試聴の中で読んだ版がまだ控えの列に在れば、本番の版として作る。捨てた後なら、その版を約束し直す
        sourceRebuildThrough = auditionCount
        guard let dropped = unadoptedVersion else { return }
        unadoptedVersion = nil
        rebuildForProduction(dropped)
    }

    /// 出た時点のソース `source` を、本番の版として 1 回作り直す (``Left/starts``・``Left/rebuilds``)。
    ///
    /// **約束した作り直しは、本番の役で控えの列に積む** (#4386)。次の読みに任せると、ソースが本番の版と同じ回に「変化なし」と
    /// 読まれて走らず、読む前に入り直した回は試聴の版になる。進行中の作り直しは、本番の版として引き継ぐ。
    private func rebuildForProduction(_ source: ReadVersion) {
        sourceRebuildThrough = auditionCount
        if let rebuildingVersion {
            lastVersion = rebuildingVersion
        } else {
            pending.append(Pending(kind: .leave(source), role: nil, order: nextOrder()))
        }
    }

    // MARK: - 送る (#3566)

    /// 送る要求 (#3566)。**試聴の子を本番にして作品のウィンドウを乗り換え、前の本番を止める。送った後も試聴に居る。**
    ///
    /// 作品のウィンドウに試聴の子の目録を採らせ (``windowAdoptsGeneration``)、試聴の子を本番の枠 (``child``) へ、前の本番を
    /// ``outgoing`` へ移して乗り換えを待つ。台が試聴の子へ乗り換えると、その合図 (``generationPromoted(pid:)``) が前の本番を
    /// 止める — 保存の差し替えと同じ経路で、新しい通信路を作らない。頼み (大きさ・全画面) は、乗り換えのときに台が当てる。
    /// **前の本番が止まり終えるまで、次の試聴の子は起こさない** (``isProductionSettling`` の門で保留する) — 区画の権利は、
    /// 前の本番が消えて錠が外れてから次の世代が取る。
    ///
    /// 送る試聴の子が居ない回 — 入ってまだ保存していない・試聴の子が落ちた・作り直し (起こし直し) の最中 — と、本番が
    /// 乗り換えの途中の回は ``WatchReport/Reason/noTarget`` で断り、試聴に留まる。作り直しの完了を待ってから送ることはしない。
    /// 終われと言われた後も断る (止める手順が持っている子を入れ替えない)。控えの列 (``pending``) に頼みが在る間も、待たずに
    /// 同じ語で断る — 控えた起こし直しが当たる試聴の子を、送って奪わない。
    ///
    /// **本番の時計の場所 (``productionClock``) は、送った子の場所になる** (`--keep-time`)。送った子は前の本番が止まると
    /// 書き手になり (`ClockHandover`)、次の試聴の子はその場所を読むだけで受ける。乗り換えの前に送った子が終わったら戻す。
    ///
    /// **前の本番を止めるのは、作品のウィンドウの合図だけである** (``generationPromoted(pid:from:)``)。プレビューの合図・
    /// 知らせは送った子のものでも数えない。送った子が作品のウィンドウの乗り換えの前に終わったら、前の本番を残す
    /// (``departed()``・``withdrawSend(afterLosing:)``)。
    private func sendAudition(_ request: WatchRequest, into answered: inout Answered) -> WatchReport {
        guard isAuditioning else {
            return refusal(id: request.id, action: request.action, .notAuditioning)
        }
        // 本番の乗り換えの途中は、送る子が居ても断る (案内は分ける)
        guard !isProductionSettling else {
            answered.lines = [Self.sendSettlingLine]
            answered.notice = Self.sendSettlingLine
            return refusal(id: request.id, action: request.action, .noTarget)
        }
        // **控えた頼み (保存・作り直し・起こし直し) が先に在る間は、待たずに断る** — 先に送ると、控えた頼みが当たる試聴の子を
        // 失う (頼んだ順に行う・#3428)。控えずに答える要求なので、控えの列の後ろには並ばない
        guard pending.isEmpty else {
            answered.lines = [Self.sendQueuedLine]
            answered.notice = Self.sendQueuedLine
            return refusal(id: request.id, action: request.action, .noTarget)
        }
        // **作品のウィンドウに採らせるのは最後** — 採らせた後に断ると、台が採った目録を戻せない
        guard !stopRequested, let sent = auditionChild, sent.isRunning, sent !== stoppingAudition,
            !isBringingDown(sent), !auditionIsUnidentified, !isRebuilding, !isRestarting,
            var record = auditionReports[sent.processIdentifier],
            windowAdoptsGeneration(sent.processIdentifier)
        else {
            answered.lines = [Self.sendDeclinedLine]
            answered.notice = Self.sendDeclinedLine
            return refusal(id: request.id, action: request.action, .noTarget)
        }
        let pid = sent.processIdentifier
        // 試聴の子は本番になる: 作品のウィンドウが採り、乗り換えの合図を本番の入れ替わりとして受ける
        auditionPIDs.remove(pid)
        auditionChild = nil
        hasNamedAuditionDeparture = false
        // 起こし直した試聴の子だったなら、最初の絵の前に落ちても試聴の時計の場所は戻さない (もう試聴の子ではない)
        restartedChildren.removeValue(forKey: pid)
        record.audition = nil
        sentHandover = SentHandover(
            process: sent, audition: auditionCount, sentReport: record, productionReport: productionReport, lastReport: lastReport,
            productionClock: productionClock, auditionClock: auditionClock)
        // **本番の時計の場所は、送った子の場所になる** (値は渡さず、どの場所を本番と呼ぶかだけ)。送った子は読むだけで
        // 起きていても、前の本番が止まれば書き手になる (`ClockHandover`)。次の試聴の子はこの場所を読むだけで受け、送った子と
        // 同じ場所へ書かない
        productionClock = auditionClock ?? productionClock
        auditionClock = nil
        // 前の本番は乗り換えまで映り続け、作品のウィンドウの合図で止まる。プレビューは送った子を映したまま
        outgoing = child
        child = sent
        awaitingPromotion = true
        firstFrameSince = nil
        // 出るときの戻り先は、送った子 (いまの本番)。乗り換えの前に送った子が終わると前の本番へ戻るので、それも覚えさせる
        holdsPreviewGeneration(
            [child, outgoing].compactMap { $0 }.filter(\.isRunning).map(\.processIdentifier))
        // **区画 `build` の記録は、送った子の版の記録が本番の版の記録になる。** 出る要求は、この記録へ戻す
        productionReport = record
        lastReport = record
        write(record)
        answered.lines = [Self.sentNotice]
        return acceptance(request)
    }

    /// 送った子 `process` が、作品のウィンドウの乗り換えを待っているか (#3566)。
    private func isAwaitingSentWindow(_ process: Process) -> Bool {
        guard let handover = sentHandover, awaitingPromotion, process === child else { return false }
        return handover.process === process
    }

    /// 作品のウィンドウが乗り換える前に終わった送った子を捨て、前の本番を現役に戻す (#3566)。**作品のウィンドウはまだ前の本番を
    /// 映している** — 台には送った子へ乗り換えないと伝える。区画 `build` の記録は送る前のものへ戻す。
    ///
    /// **送った後に試聴を出ていたら、プレビューも前の本番へ戻す** (#4389)。出る要求は、その時点の本番 (送った子) へ戻して
    /// いる。記録とソースの世代の控えも前の本番に合わせ、戻せなければ、出た時点のソースを本番として 1 回作り直す — どちらも
    /// 出る要求の扱い (``leaveAudition(_:into:)``) と同じ。
    ///
    /// - Returns: 戻したなら、プレビューの行き先。前の本番が居ない・止めている最中なら `nil` で、普段の子の離脱として扱わせる。
    private func withdrawSend(afterLosing gone: Process) -> PreviewAfterWithdrawal? {
        guard let previous = outgoing, previous.isRunning, previous !== stoppingChild, !isBringingDown(previous),
            let handover = sentHandover
        else { return nil }
        relinquishesDisplay([gone.processIdentifier])
        abandonsIncoming([gone.processIdentifier])
        child = previous
        outgoing = nil
        awaitingPromotion = false
        // 時計の場所も送る前へ戻す。出た後なら試聴の場所は本番と同じのまま
        productionClock = handover.productionClock
        // **送ったときの試聴が続いているかで決める** — 出て入り直した試聴は別の回で、プレビューはまだ本番を映している
        guard isAuditioning, auditionCount == handover.audition else {
            return returnToProduction(previous, before: handover)
        }
        sentHandover = nil
        productionReport = handover.productionReport
        auditionClock = handover.auditionClock
        // 送った後に別の版の記録を書いていたら、そちらが新しい
        if lastReport == handover.sentReport, let restored = handover.lastReport {
            lastReport = restored
            write(restored)
        }
        return .auditionGoesOn
    }

    /// 送ったときの試聴を出た後に送った子を取り下げた回の、プレビュー・記録・ソースの世代の控えを、前の本番 `previous` に
    /// 合わせる (#4389)。**入り直した試聴の中でも通る** — 乗り換えを待つ間は次の試聴の子を起こさないので、プレビューが
    /// 映しているのは送った子である。
    private func returnToProduction(_ previous: Process, before handover: SentHandover) -> PreviewAfterWithdrawal {
        let returned = returnsPreviewToGeneration(previous.processIdentifier)
        // 覚えさせた戻り先は、戻した後に外れる
        sentHandover = nil
        let source = unadoptedVersion ?? lastVersion
        // **出た後に読んだ版を作り直していたら (進行中・済んだ)、区画の記録と世代の控えはその版のもの** — 前の本番のもので
        // 上書きしない。終わった試聴の版の作り直しは捨てられるので、数えない
        let hasNewerBuild =
            lastReport != handover.sentReport || (isRebuilding && !hasEnded(rebuildingAudition))
        if productionReport == handover.sentReport { productionReport = handover.productionReport }
        if !hasNewerBuild { restoreProductionRecord(holding: returned || isAuditioning) }
        if returned { return .returned }
        // 入り直した試聴の中では、本番を作り直さない。戻せないままなら、次に出る要求が決める
        if isAuditioning { return .auditionGoesOn }
        // 出る要求が既に約束した作り直しが控えに在れば、続けて並ぶ同じ役としてまとまる (``pending``)
        rebuildForProduction(source)
        return .rebuilds
    }

    /// 送ったことを名乗る行。
    static let sentNotice =
        "Sent: the work's window switches to the version under audition, and the version it had stops. "
        + "Still auditioning — saving changes only the preview"

    /// 断った要求のうち、理由ごとの行を持たないものを名乗る行 (#3567)。送る・起こし直す要求の断りは、それぞれの行
    /// (``sendDeclinedLine``・``restartLine(_:)``) が名乗る。
    static func declinedLine(action: String?, reason: WatchReport.Reason, detail: String?) -> String {
        switch (action.flatMap(WatchAction.init(rawValue:)), reason) {
        case (.audition?, .alreadyAuditioning):
            "Did not enter the audition — the watcher is already auditioning"
        case (.audition?, .noPreview):
            "Did not enter the audition — there is no preview to audition in (the sketch opened its own window)"
        case (.audition?, .noProduction):
            "Did not enter the audition — nothing is running in the work's window to keep. "
                + "Change the source and save, or ask for rebuild, to start it"
        case (.audition?, .unidentifiedGeneration):
            "Did not enter the audition — the sketch in the work's window does not name itself in the "
                + "shared-frame manifest (an older mokume library), so a version under audition could not be "
                + "told apart from it"
        case (.leave?, .notAuditioning):
            "Did not leave — the watcher is not auditioning"
        case (.send?, .notAuditioning):
            "Not sent — the watcher is not auditioning. Ask for audition, then change the source and save, then send"
        case (_, .unknownAction):
            "Declined a request to the watcher — it does not take the action \"\(action ?? "")\""
        case (_, .unreadable):
            "Declined a request to the watcher — it could not be read: \(detail ?? "no detail")"
        case (_, let reason):
            "Declined the \(action ?? "") request to the watcher (\(reason.rawValue))"
        }
    }

    /// 送る試聴の子が居ないので断ったことを名乗る行。
    static let sendDeclinedLine =
        "Not sent — no version under audition is running. Change the source and save, or ask for rebuild, "
        + "to start one, or send again once its build has finished"

    /// 本番の乗り換えの途中なので断ったことを名乗る行。
    static let sendSettlingLine =
        "Not sent — the work's window is still switching versions. Send again once the version it had "
        + "has stopped"

    /// 控えた頼みが先に在るので断ったことを名乗る行。
    static let sendQueuedLine =
        "Not sent — an earlier save, rebuild or restart is still waiting its turn. Send again once it has "
        + "been carried out"

    // MARK: - 作り直す・起こし直す (#3428)

    /// 作り直す要求 (#3428)。**いつも受ける。**
    ///
    /// 頼みは控えの列 (``pending``) に、頼みを読んだ順と役 (``readingRole``) で並ぶ。保存と同じ規則
    /// (#3796) に従う — 試聴の中で頼めば試聴の版で、最中に出れば捨てて
    /// 名乗る。本番で頼めば、最中に入っても本番の版。作り直しの最中に続けて頼んだら、済んだ後に 1 回だけ作り直す。
    private func askRebuild(_ request: WatchRequest) -> WatchReport {
        let role = readingRole
        if let last = pending.last, last.kind == .rebuild, last.role == role { return acceptance(request) }
        pending.append(Pending(kind: .rebuild, role: role, order: nextOrder()))
        return acceptance(request)
    }

    /// 起こし直す要求 (#3428)。
    ///
    /// **作り直さずに、いまの版を最初から起こし直す。** 当たる子は頼みを読んだ時点の試聴の状態で決める — 試聴中なら試聴の子、
    /// そうでなければ本番の子。当たる子が居なければ ``WatchReport/Reason/noTarget``、置き場の実行ファイルが当たる子を
    /// 起こした作り直しの成果物でなければ (``built``・作り直しの通し番号で比べる) ``WatchReport/Reason/notBuilt`` で断り、
    /// 何もしない。**作り直し・起こし直し・読みの最中か、
    /// 前に控えた項目があれば、その順を待って決める** (受けて控え、できなければ端末とプレビューで名乗る)。行うのは拍の頭である
    /// (``performRestart(_:)``)。
    private func askRestart(_ request: WatchRequest, into answered: inout Answered) -> WatchReport {
        let role = readingRole
        if !isRebuilding, !isRestarting, !isStamping, pending.isEmpty, let reason = restartRefusal(for: role) {
            let line = Self.restartLine(.declined(reason))
            answered.lines = [line]
            answered.notice = line
            return refusal(id: request.id, action: request.action, reason)
        }
        // 続けて頼んだ同じ役の起こし直しは 1 つ
        if let last = pending.last, last.kind == .restart, last.role == role { return acceptance(request) }
        pending.append(Pending(kind: .restart, role: role, order: nextOrder()))
        return acceptance(request)
    }

    /// 役 `role` の起こし直しが当たる子。試聴の版なら試聴の子、本番の版なら本番の子 (乗り換えを待つ新しい側が生きていれば
    /// それ)。生きていなければ `nil`。
    private func restartTarget(for role: Int?) -> Process? {
        if role != nil { return auditionChild?.isRunning == true ? auditionChild : nil }
        return [child, outgoing].lazy.compactMap { $0 }.first { $0.isRunning }
    }

    /// 役 `role` の起こし直しを断る理由。起こし直せるなら `nil`。**置き場の版と当たる子は、ソースの世代でなく作り直しの
    /// 通し番号で比べる** (``built``)。
    private func restartRefusal(for role: Int?) -> WatchReport.Reason? {
        guard let target = restartTarget(for: role) else { return .noTarget }
        guard let built, built.build == launchBuilds[target.processIdentifier] else { return .notBuilt }
        return nil
    }

    /// 受けた起こし直しを行う (#3428)。**拍の頭で、作り直しの最中でないときに
    /// 呼ぶ** (``tick()``)。
    ///
    /// 試聴の中で頼んだ起こし直しの試聴が終わっていれば (出た・入り直した。役は生の番号で比べる)、捨てて名乗る。本番で
    /// 頼んだ起こし直しは、その後に試聴に入っても本番の子へ当てる。当たる子が居ない・版の組み上がりが無いと分かったら、
    /// 何もせずに名乗る。**記録は書かない** — 作り直しではない。
    ///
    /// **時計は、起こした子だけを 0 から始める** (``productionClock``・``auditionClock``)。新しい場所の番号を渡し、子が起きて
    /// から、その役の場所をそれに替える。起こせなかったら替えない。
    private func performRestart(_ restart: Pending) async {
        // 前の拍の止め方を持ち越さない (止めた結果は口の側が名乗る)
        lastStop = nil
        if let role = restart.role, role != readingRole {
            restartOutcomes.append(.dropped)
            return
        }
        if let reason = restartRefusal(for: restart.role) {
            restartOutcomes.append(.declined(reason))
            return
        }
        guard let built else { return }
        isRestarting = true
        defer { isRestarting = false }
        let fresh = nextClock()
        if let role = restart.role {
            let previous = auditionChild
            // 起こし直した子は同じ作り直しの成果物なので、送ったときの記録は前の子のものを引き継ぐ (#3566)。止めると控えから落ちる
            let previousReport = previous.flatMap { auditionReports[$0.processIdentifier] }
            if let stopped = await retireAudition() { lastStop = stopped }
            // 止めた試聴の子の頼み (カーソルの捕まえ・隠し) を下ろす。プレビューは、起こし直した子が絵を出すまで最後の絵を映す
            if let previous { relinquishesDisplay([previous.processIdentifier]) }
            guard !stopRequested else { return }
            // 止めている間に出た (出る要求は答えの中で、この待ちの間に来うる)
            guard role == readingRole else {
                restartOutcomes.append(.dropped)
                return
            }
            if let failure = startAuditionChild(
                executable: built.executable, stamp: built.stamp, build: built.build, clock: fresh)
            {
                restartOutcomes.append(.failed(failure.message))
                return
            }
            if let started = auditionChild {
                restartedChildren[started.processIdentifier] = RestartedChild(
                    audition: true, clock: fresh, previousClock: auditionClock)
                auditionReports[started.processIdentifier] = previousReport
            }
            auditionClock = fresh
            restartOutcomes.append(.restarted(audition: true))
        } else {
            // 起こし直した子の絵は、作り直しの記録の測定に足さない (記録を書かない回)。直前の作り直しの子がまだ 1 枚目を
            // 出していなければ、その記録の `firstFrameMs` は空のまま残る — 測っていた子を、1 枚目の前に別の子へ差し替えた
            // (``generationPromoted(pid:)`` の「測らない回」)
            firstFrameSince = nil
            guard
                let swap = await swapProduction(
                    executable: built.executable, stamp: built.stamp, build: built.build, clock: fresh)
            else { return }
            if let failure = swap.launchFailure {
                restartOutcomes.append(.failed(failure.message))
                return
            }
            if let started = child {
                restartedChildren[started.processIdentifier] = RestartedChild(
                    audition: false, clock: fresh, previousClock: productionClock)
            }
            // **試聴の子は、本番の起こし直しの前の場所を書き続ける** — 次の試聴の作り直しが、本番の 0 からの時計を読まない
            if isAuditioning, auditionClock == nil { auditionClock = productionClock }
            productionClock = fresh
            restartOutcomes.append(.restarted(audition: false))
        }
    }

    // MARK: 時計の場所 (`--keep-time`・#3428)
    //
    // | 出来事 | 本番の場所 | 試聴の場所 | 起こす子が受ける | 以後の試聴の子 |
    // | --- | --- | --- | --- | --- |
    // | 見張りの起動 | 0 | 本番と同じ | 本番の場所 | 読むだけ |
    // | 保存・作り直す要求の子 | そのまま | そのまま | その役の場所 | そのまま |
    // | 試聴に入る・出る | そのまま | 本番と同じ | — | 読むだけ |
    // | 試聴の起こし直し: 子が起きた | そのまま | 新しい番号 | 新しい番号 (書く) | 書く |
    // | 本番の起こし直し: 子が起きた | 新しい番号 | 試聴中で本番と同じなら、前の本番の場所に留める | 新しい番号 | 試聴中なら書く |
    // | 起こし直しで起こせなかった | そのまま | そのまま | — | そのまま |
    // | 起こし直した子が最初の絵の前に落ちた | その役なら前へ戻す | その役なら前へ戻す | — | 場所が本番と同じに戻れば読むだけ |
    // | 送る (#3566) | 送った子の場所 | 本番と同じ | — | 読むだけ |
    // | 送った子が作品のウィンドウの乗り換えの前に終わった | 送る前へ戻す | 試聴中なら送る前へ戻す | — | 送る前のまま |
    //
    // 読むだけの子には、起こした時点で走っている本番の子の番号を添え、その子が居なくなったら書き手になる (`ClockHandover`)。
    // 送った子は前の本番が止まると書き始め、送った後に起きた試聴の子は送った子に従うので書かない。値は渡し直さない。
    //
    // 試聴の子が読むだけなのは、受ける場所が本番の場所と同じとき (本番の子と時計を分け持つとき) だけである。本番の子は
    // いつも書く。
    //
    // 起こし直さない限り、本番の子と試聴の子は 1 つの場所を共有する。**共有している間、試聴の子は読むだけ**で、書くのは本番の
    // 子だけ (`ClockHandover`・#4070)。試聴を捨てても、本番の次の版は本番の子の時計から始まる。

    /// 本番の子へ渡す時計の場所の番号 (``Hooks/selectClock``)。
    private var productionClock = 0
    /// 試聴の子へ渡す時計の場所の番号。`nil` なら本番と同じ場所。
    private var auditionClock: Int?
    /// 使った時計の場所の番号の最大。起こし直すたびに新しい番号を使う (起こせなかった回の番号も使い捨て)。
    private var clockCount = 0

    private func nextClock() -> Int {
        clockCount += 1
        return clockCount
    }

    /// 起こし直す要求で起こした子 — 最初の絵の前に落ちたら、記録を書かずに起こし直しの失敗として名乗り、時計の場所を戻す。
    private struct RestartedChild {
        let audition: Bool
        /// 起こした子に渡した場所の番号。
        let clock: Int
        /// 起こす前の、その役の場所の番号。
        let previousClock: Int?
    }
    private var restartedChildren: [Int32: RestartedChild] = [:]

    /// 起こし直した子が最初の絵の前に落ちたなら、その役の時計の場所を戻し、名乗る理由を返す (``Departure/restartFailure``)。
    /// 起こし直した子でなければ `nil`。
    private func restartFailed(_ gone: Process, _ departure: Departure, note: String?) -> String? {
        guard let restarted = restartedChildren.removeValue(forKey: gone.processIdentifier) else { return nil }
        if restarted.audition {
            if auditionClock == restarted.clock { auditionClock = restarted.previousClock }
        } else if productionClock == restarted.clock {
            productionClock = restarted.previousClock ?? 0
        }
        return failedStartText(departure, note: note)
    }

    /// 起こし直す要求の結末 (``takeRestarts()``)。口の側が名乗る文を選ぶ材料。
    enum RestartOutcome: Equatable {
        /// 起こし直した。`audition` は試聴の子か。
        case restarted(audition: Bool)
        /// 起こせなかった (理由の 1 行)。本番なら前の子が走り続ける。
        case failed(String)
        /// 試聴の中で頼んだが、行う前に試聴が終わったので捨てた。
        case dropped
        /// 受けた後、行う時点で起こし直せないと分かった (作り直しの最中に頼んだ回)。
        case declined(WatchReport.Reason)
    }

    /// 起こし直す要求を行った・行えなかった結末。**読むと下りる** — 口の側 (``WatchCommand/step(_:viewer:stopped:preview:)``)
    /// が 1 度ずつ名乗る。
    func takeRestarts() -> [RestartOutcome] {
        defer { restartOutcomes = [] }
        return restartOutcomes
    }
    private var restartOutcomes: [RestartOutcome] = []

    /// 後から役の違う保存が中身を変えたので捨てた、作り直す要求と出る要求の作り直し (``noteRead(_:role:order:)``)。
    /// 値は試聴の中で頼んだか。
    /// **読むと下りる** — 口の側が 1 度ずつ名乗る。
    func takeDroppedRebuilds() -> [Bool] {
        defer { droppedRebuilds = [] }
        return droppedRebuilds
    }
    private var droppedRebuilds: [Bool] = []

    /// 捨てた作り直す要求を名乗る行 (``takeDroppedRebuilds()``)。
    static func rebuildDroppedLine(audition: Bool) -> String {
        audition
            ? "Dropped the rebuild asked for during the audition — a save for the work's window changed the "
                + "source before it could start. Ask for rebuild again to build what is saved now"
            : "Dropped the rebuild asked for the work's window — a save during the audition changed the source "
                + "before it could start, so the work's window keeps the version it has. Ask for rebuild again "
                + "after leaving the audition"
    }

    /// 起こし直す要求の結末を名乗る行。断った応答の行 (``answerRequests()``) と同じ文を使う。
    static func restartLine(_ outcome: RestartOutcome) -> String {
        switch outcome {
        case .restarted(audition: false):
            "Restarted from the beginning — the work's window runs the same version again, with its time from 0"
        case .restarted(audition: true):
            "Restarted the version under audition from the beginning — only the preview shows it, with its time from 0"
        case .failed(let reason):
            "Could not restart it: \(reason)"
        case .dropped:
            "Dropped the restart asked for during the audition — the audition ended before it could start"
        case .declined(.notBuilt):
            "Not restarted — the last build left a different version than the one running, so it cannot be "
                + "started again without building. Ask for rebuild instead"
        case .declined:
            "Not restarted — nothing is running to start again. Change the source and save, or ask for rebuild, to build it"
        }
    }

    /// 区画 `build` の記録とソースの世代の控えを、本番の版へ戻す (``leaveAudition(_:into:)``)。
    ///
    /// **戻した世代は「本番が作られた版」である。** 出た後にソースを元に戻せば (試聴の版を捨てれば)、世代が一致して
    /// 作り直されず、別の版へ直せば作り直される。
    ///
    /// - Parameter holding: 出た時点のソースのままの間は作り直さないか (``unadoptedVersion``)。出る要求は本番を
    ///   動かさない約束のためで、中身から導く世代では「同じ中身を再び保存した」ことは見分けられない。**本番が生きていて
    ///   プレビューを戻せたときだけ立てる** — そうでなければ、出た時点のソースを作り直して本番に合わせる。
    private func restoreProductionRecord(holding: Bool) {
        guard let record = productionReport else { return }
        // **前に出たときの控えが残っていれば引き継ぐ** (#3796)。残っているのは、入り直してから試聴の中で何も読んで
        // いない回で、``lastVersion`` はもう本番の版である — 控えを本番の版へ書き換えると、前の試聴で読んだ版を次の拍が
        // 本番へ作り直す
        unadoptedVersion = holding ? (unadoptedVersion ?? lastVersion) : nil
        lastVersion = ReadVersion(stamp: record.stamp)
        lastReport = record
        firstFrameSince = nil
        write(record)
    }

    /// 出る要求の後の、本番とプレビューの形。
    enum Left {
        /// プレビューを本番へ戻した。本番は作り直さない。
        case kept
        /// 本番の版 (試聴に入る前に読んだ版) の作り直しが進行中で、その版が本番になる。試聴の中で読んだ版の作り直しは、
        /// 進行中でも本番にしない (#3796)。この試聴で読んだ版は、その作り直しが済んだ後に本番が走っていれば捨て、
        /// 走っていなければ本番の版として作る。`previewStuck` は、プレビューを戻せなかったか — その作り直しの版が本番に
        /// ならなければ、出た時点のソースを本番として作る (``settleStuckPreview()``)。
        case building(previewStuck: Bool)
        /// プレビューを戻せなかった。出た時点のソースを作り直して、両方のウィンドウに出す。試聴の版の作り直しが進行中なら、
        /// それを本番の版として引き継ぐ (#3796)。
        case rebuilds
        /// 本番が居ない。出た時点のソースで本番を起こす。試聴の版の作り直しが進行中なら、それを本番の版として引き継ぐ (#3796)。
        case starts
    }

    /// 試聴に入ったことを名乗る行。
    static let auditioningNotice =
        "Auditioning: saving now changes only the preview, and the work's window keeps running "
        + "the version it has"

    /// 試聴を出たことを名乗る行。
    static func leftNotice(_ left: Left) -> String {
        switch left {
        case .kept:
            "Left the audition — the preview shows the work's version again"
        case .building(previewStuck: true):
            "Left the audition — the preview could not go back to the work's version, so it keeps the last "
                + "picture it had until the version being built now replaces the work's version in both windows. "
                + "If that version cannot start, the source is rebuilt to show it in both windows"
        case .building(previewStuck: false):
            "Left the audition — the version being built now replaces the work's version in both windows"
        case .rebuilds:
            "Left the audition — the preview could not go back to the work's version, so it keeps "
                + "the last picture it had. The source is rebuilt to show it in both windows"
        case .starts:
            "Left the audition — nothing is running in the work's window, so the source is started there"
        }
    }

    /// 作品のウィンドウが、この目録を採るか ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///
    /// **試聴の子の目録は採らない。** 作品のウィンドウが映すのは本番で、試聴中に試聴の版が宣言を変えても (大きさ・
    /// 全画面の頼み)、作品のウィンドウに当てない。**番号を名乗らない目録は、試聴の間は採らない** — 試聴に入れるのは番号を
    /// 名乗る本番だけ (``WatchReport/Reason/unidentifiedGeneration``) なので、番号を名乗らない目録は試聴の子のもの
    /// (古いライブラリ) で、作品のウィンドウには出さない。試聴に入っていなければ、これまでどおり採る。
    func windowAccepts(pid: Int32?) -> Bool {
        guard let pid else { return !isAuditioning }
        return !auditionPIDs.contains(pid)
    }

    /// プレビューが、この目録を採るか ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///
    /// **試聴の子を起こした後は、その子の目録だけを採る。** 試聴中に本番が大きさを変えて目録を書き直しても、
    /// プレビューには採らない。試聴の子を起こす前は、試聴の子の目録だけを採らない (出た後に遅れて来るぶん)。
    ///
    /// **試聴の間に番号を名乗らない目録が来たら採らず、試聴の子が名乗らない版だったと控える** (古いライブラリの
    /// 試聴の子)。採ると、プレビューが映す世代を番号で引けず、プレビューで触った出来事が本番へ届く。控えた印は
    /// 巡回が見て、試聴の子を止めて名乗る (``stopUnidentifiedAudition()``)。
    func previewAccepts(pid: Int32?) -> Bool {
        guard let pid else {
            if isAuditioning {
                // **試聴の子が居るときだけ、その子が名乗らなかったと控える。** 居ない間 (保存の前・保留の間) に来た
                // 名乗らない目録は、試聴の子のものではない — 誤った案内を出さない
                if auditionChild?.isRunning == true { auditionIsUnidentified = true }
                return false
            }
            return true
        }
        if let following = previewFollowing { return pid == following }
        return !auditionPIDs.contains(pid)
    }

    /// 番号を名乗らない試聴の子を止めて、名乗るべきことを返す ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///
    /// 古いライブラリの試聴の子は、番号で本番と区別できない。作品のウィンドウにも出さず、プレビューも映せないので、
    /// 試聴の子を止める。**試聴は続く** (本番はそのまま・次の保存でまた試聴の子を起こす)。
    ///
    /// - Returns: 止めた結果 (期限に掛かったことを名乗る)。止める子が居なければ `nil`。
    @discardableResult
    func stopUnidentifiedAudition() async -> StopOutcome? {
        auditionIsUnidentified = false
        let leaving = auditionChild
        let outcome = await retireAudition()
        if let leaving { relinquishesDisplay([leaving.processIdentifier]) }
        return outcome
    }

    /// その番号は、試聴の子のものか。
    func isAuditionGeneration(pid: Int32?) -> Bool {
        guard let pid else { return false }
        return auditionPIDs.contains(pid)
    }

    /// ウィンドウ `pane` の合図・知らせを、本番の入れ替わりとして数えないか (#3565・#3566)。試聴の子の番号のもの (どちらの
    /// ウィンドウでも) と、送った子が作品のウィンドウの乗り換えを待つ間の**プレビューの**もの。プレビューは送る前から試聴の子を
    /// 映しているので、その合図は作品のウィンドウが前の本番を映し終えたことを指さない。
    func isAuditionSignal(pid: Int32?, from pane: FirstFrameWait.Pane) -> Bool {
        if isAuditionGeneration(pid: pid) { return true }
        guard pane == .preview, let waiting = child else { return false }
        return isAwaitingSentWindow(waiting)
    }

    /// 試聴の子を止める。**何度呼んでもよい** (``retireOutgoing()`` と同じ)。
    ///
    /// 止め終えるまで ``auditionChild`` を残す。外すと、待っている間の入力の宛先が引けなくなる。
    @discardableResult
    func retireAudition() async -> StopOutcome? {
        var outcome: StopOutcome?
        if let leaving = auditionChild, !isBringingDown(leaving) {
            stoppingAudition = leaving
            outcome = await bringDown(leaving, timeout: stopTimeout)
            if auditionChild === leaving { auditionChild = nil }
            if stoppingAudition === leaving { stoppingAudition = nil }
        }
        await settle()
        return outcome
    }

    /// 試聴の子を起こす。**本番の世代 (``child``・``outgoing``) には触れない。**
    ///
    /// 呼ぶ前に、前の試聴の子を止め終えている (試聴の子は重ねない)。記録は通常の回と同じ形で書くが、
    /// 新しい絵が出るまでは測らない (作品のウィンドウに出る絵ではない)。
    private func launchAudition(
        executable: URL, stamp: String?, build: Int, buildOutput: String, detectMs: Double?, buildMs: Double,
        relaunchStarted: Double, requested: Bool
    ) -> BuildReport {
        let launchFailure = startAuditionChild(
            executable: executable, stamp: stamp, build: build, clock: auditionClock ?? productionClock)
        let timings = BuildReport.Timings(
            detectMs: detectMs, buildMs: buildMs, relaunchMs: (hooks.now() - relaunchStarted) * 1000)
        let report: BuildReport =
            if let launchFailure {
                .notStarted(
                    reason: launchFailure.message, buildOutput: buildOutput, stamp: stamp,
                    configuration: configurationName, timings: timings)
            } else {
                .launched(
                    output: buildOutput, stamp: stamp, configuration: configurationName,
                    timings: timings)
            }
        let written = finish(report, audition: true, requested: requested)
        if launchFailure == nil, let started = auditionChild { auditionReports[started.processIdentifier] = written }
        return written
    }

    /// 試聴の子を起こす手順 (記録は書かない)。作り直しの後 (``launchAudition``) と起こし直し (``performRestart(_:)``) が通る。
    ///
    /// - Parameter build: `executable` を建てた作り直しの通し番号 (``launchBuilds``)。
    /// - Parameter clock: 子へ渡す時計の場所の番号 (``Hooks/selectClock``)。
    /// - Returns: 起こせなかった理由。起こせたら `nil`。
    private func startAuditionChild(
        executable: URL, stamp: String?, build: Int, clock: Int
    ) -> CommandFailure? {
        // 乗り換えを待つ本番の倒れた知らせの目印は残す (``sweepFellBackMarkers(keeping:)`` が試聴の子のぶんも残す)
        sweepFellBackMarkers(keeping: awaitingPromotion ? child?.processIdentifier : nil)
        prepareStartFailureNotes()
        let live = [child, outgoing].compactMap { $0?.processIdentifier }
        shownPIDs.formIntersection(live)
        stageSilentPIDs.formIntersection(live)
        launchedTool = executable.lastPathComponent
        var launchFailure: CommandFailure?
        // **本番の場所を受ける試聴の子は読むだけ** — 本番の時計は本番の子だけが進める (#4070)。起こし直して自分の場所を
        // 持った試聴の子は、本番と分け持たないので書く
        //
        // 読むだけの子には、いま走っている本番の子の番号を添える (#3566)。その子が居なくなったら書き手になる — 送ると前の本番が
        // 止まって送った子が書き始め、送った後に起きた試聴の子は送った子に従う。試聴の子を起こすのは本番が落ち着いた後
        // (``isProductionSettling``) なので、走っている本番の側は 1 つまで。居なければ `0` (すぐ書き手になる)
        let readsOnly = clock == productionClock
        let leader = [child, outgoing].lazy.compactMap { $0 }.first { $0.isRunning }?.processIdentifier ?? 0
        hooks.selectClock(.init(place: clock, readsOnly: readsOnly, follows: readsOnly ? leader : nil))
        do throws(CommandFailure) {
            auditionChild = try hooks.launch(
                executable, directory, stamp, reportsRate ? configurationName : nil)
        } catch {
            auditionChild = nil
            launchFailure = error
            forgetBuiltIfVanished(error)
        }
        hasNamedAuditionDeparture = false
        unblockWriting(to: auditionChild)
        if let started = auditionChild {
            auditionPIDs.insert(started.processIdentifier)
            // **プレビューは、この子の目録だけを採る。** 起こせなかった回は据え置く (止めた前の子の最後の絵のまま)
            previewFollowing = started.processIdentifier
        }
        noteLaunched(auditionChild, stamp: stamp, build: build)
        expectsGeneration(generationPIDs(of: auditionChild))
        return launchFailure
    }

    /// 保留していた試聴の子を、乗り換えが決着していれば起こす ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///
    /// 決着とは、本番が映った (``generationPromoted(pid:)``)・倒れた / 受け取れないで乗り換えたとみなした・落ちて前の版に
    /// 戻った (``restorePreviousGeneration(afterLosing:)``) のどれか — 乗り換えを待つ世代が居なくなったことである。
    /// 試聴を出た・終われと言われた回は、保留を捨てる。作り直しが進行中なら、そちらの結果が保留を置き換える。
    ///
    /// - Returns: 起こしたなら、その回の記録。
    func resumePendingAudition() -> BuildReport? {
        guard let pending = pendingAudition else { return nil }
        guard isAuditioning, !stopRequested else {
            pendingAudition = nil
            return nil
        }
        guard !isRebuilding, !isRestarting, !isProductionSettling else { return nil }
        pendingAudition = nil
        let started = hooks.now()
        return launchAudition(
            executable: pending.executable, stamp: pending.stamp, build: pending.build,
            buildOutput: pending.buildOutput,
            detectMs: pending.detectMs, buildMs: pending.buildMs, relaunchStarted: started,
            requested: pending.requested)
    }

    /// 試聴の子が、道具の知らないところで消えていたら 1 度だけ返す ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///
    /// ``departed()`` の試聴の側である。**本番は畳まない** — 試聴の版が落ちても、作品のウィンドウは本番の版のまま回り続ける。
    /// 試聴の子は外すだけで、プレビューは最後の絵のまま残る (面は子が消えても出せる)。最初の絵を出す前に
    /// 失敗で終わった子は、起こせなかった回として記録を書き直す。前の版 (本番) は走り続けているので、
    /// ``Departure/keptPrevious`` は本番が生きているかである。
    func auditionDeparted() -> Departure? {
        guard let gone = auditionChild, !gone.isRunning, !hasNamedAuditionDeparture,
            gone !== stoppingAudition, !isBringingDown(gone)
        else { return nil }
        hasNamedAuditionDeparture = true
        var departure: Departure
        switch ChildEnding(of: gone) {
        case .exited(let status): departure = Departure(status: status, wasSignalled: false)
        case .signalled(let signal): departure = Departure(status: signal, wasSignalled: true)
        }
        let note = takeStartFailureNote(of: gone)
        let failed =
            departure.wasSignalled
            ? !Self.endingSignals.contains(departure.status) : departure.status != 0
        let drewFirstFrame = hasShownFirstFrame(gone)
        try? FileManager.default.removeItem(
            at: WorkDirectory.startingURL(forProcess: gone.processIdentifier, under: buildFacet))
        auditionChild = nil
        // 止まった絵のカーソルの頼み (捕まえる・隠す) を下ろす。最後の絵は残す
        relinquishesDisplay([gone.processIdentifier])
        guard note != nil || (!drewFirstFrame && failed) else { return departure }
        departure.failedToStart = true
        departure.keptPrevious = production != nil
        // 起こし直した試聴の子は、記録を書き換えない (#3428 の決定 3・``departed()`` と同じ)
        if let reason = restartFailed(gone, departure, note: note) {
            departure.restartFailure = reason
            return departure
        }
        departure.report = recordFailedStart(of: gone, departure, note: note, forAudition: true)
        return departure
    }

    /// 試聴の子が共有面を作れず自分のウィンドウを開いたと知らされていたら、目印を読んで消し、`true` を返す。
    ///
    /// **何も畳まない** — 本番は作品のウィンドウに映ったままである。プレビューは目録を採れないので、最後の絵のまま残る。
    /// 目印は見たら消す (``retireAfterFallback()`` と同じ)。
    func auditionFellBack() -> Bool {
        guard let started = auditionChild, started.isRunning else { return false }
        let marker = WorkDirectory.fellBackURL(
            forProcess: started.processIdentifier, under: WatchCommand.viewportFacet(under: facetBase))
        guard FileManager.default.fileExists(atPath: marker.path) else { return false }
        try? FileManager.default.removeItem(at: marker)
        stageSilentPIDs.insert(started.processIdentifier)
        return true
    }

    /// 前の子を止めている間に、作り直しを止める・見張りを終える頼みが来ていないかを見る。
    ///
    /// **止める待ちが main actor を塞がなくなったので、その間に終わりが来うる**
    /// ([#2576](https://github.com/mokume-metal/mokume/issues/2576))。来ていたら次の子を起こさない —
    /// 起こしても止める者がもう居ない (#454 の孤児と同じ形)。
    ///
    /// - Returns: 起こさずに抜けるなら、その回の記録。続けてよければ `nil`。
    private func interruptedWhileStopping(notStarted: () -> BuildReport) -> BuildReport? {
        if let stoppedReport { return stoppedReport }
        return stopRequested ? notStarted() : nil
    }

    /// 次の世代が画面へ乗り換わった。**新しい絵が出るまでを記録へ足し、退役待ちを畳む。**
    ///
    /// 合図はウィンドウごとに来る (作品のウィンドウとプレビューは独立に見ている) ので、同じ入れ替えで
    /// 2 度呼ばれる。測るのは最初の 1 度だけで、退役は冪等である。
    ///
    /// **記録は書き直す。** 起こし終えた時点の記録は既に置いてあるので、同じ区画へ
    /// 丸ごと原子的に置き直す — 別のファイルへ書き足すと、読み手は形を 2 つ知ることになる。
    ///
    /// **測らない回** (``BuildReport/Timings/firstFrameMs`` が空になる):
    /// - ウィンドウを出せない実行 — そもそも合図が来ない
    /// - まだ 1 度も合図を受けていない間に起こした世代 (初回を含む) — 合図が絵を指さない
    ///   (``hasSeenPromotion``)
    /// - 前の世代が乗り換わらずに生きているうちに差し替えた回 — どちらの合図か分からない
    /// - 起こした後に別の記録で上書きされた回
    ///
    /// - Parameter pane: 合図を出したウィンドウ。送った子の乗り換えを待つ間は、作品のウィンドウの合図だけを受ける (#3566)。
    /// - Returns: 退役待ちを止めた結果。**名乗るのは口の側**である (``retireOutgoing()``)。
    @discardableResult
    func generationPromoted(pid: Int32? = nil, from pane: FirstFrameWait.Pane = .window) async -> StopOutcome? {
        // **試聴の子の合図は、本番の入れ替わりではない** ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
        // プレビューが試聴の子へ乗り換えても、待ちも前の世代も、記録の `firstFrameMs` も動かさない。送った子の乗り換えを
        // 待つ間のプレビューの合図も同じ (#3566)
        if isAuditionSignal(pid: pid, from: pane) { return nil }
        // **合図が名乗った子が、待っている世代でなければ受けない** ([#2982](https://github.com/mokume-metal/mokume/issues/2982))。
        // 保存を続けた回、前の世代 (C) が 1 枚焼いて乗り換えた合図は、待っている次の世代 (D) のものでは
        // ない。待ちを下ろして C を畳むと、D が倒れても受け取れなくても、見張りはもう待っていないので
        // 何もせず、道具のウィンドウには畳まれた C の絵が凍る。映る世代が変わっただけなので、待ちも前の世代も
        // そのままにする。番号を名乗らない合図 (古いライブラリの子) は今までの推定
        if let pid, awaitingPromotion, let waiting = child, pid != waiting.processIdentifier {
            return nil
        }
        // **時刻は退役より先に取る。** 退役は期限つきで子の終わりを待つので、後に取ると
        // 止める待ちが絵の出た時刻に乗る
        let now = hooks.now()
        hasSeenPromotion = true
        awaitingPromotion = false
        sentHandover = nil
        leftWithStuckPreview = false
        // **本番の昇格は、本番の版の記録に足す** (#3565)。試聴の間は区画の記録が試聴の版なので、書き換えず
        // (試聴を出るときに戻る) 控えだけを直す。試聴の作り直しの記録が、昇格を待つ測定を落とさない
        // **区画の最後の記録が本番の版のものなら、区画にも書く** (#3796)。試聴の中でも、入る前に読んだ版を起こした回は、
        // 区画の最後の記録が本番の版のままである — 控えだけを直すと、報告と区画の記録が食い違う
        if let since = firstFrameSince, var report = isAuditioning ? productionReport : lastReport {
            report.timings.firstFrameMs = (now - since) * 1000
            if isAuditioning, lastReport?.audition == true {
                productionReport = report
                firstFrameSince = nil
            } else {
                finish(report, audition: false)
            }
        }
        return await retireOutgoing()
    }

    /// 起こした子が共有面を作れず自分のウィンドウへ倒れたと知らされていたら、**乗り換えの合図を待たずに**
    /// 前の世代を退役させる ([#2350](https://github.com/mokume-metal/mokume/issues/2350))。
    ///
    /// 前の世代を畳むのは、道具のウィンドウが新しい世代の目録を採った合図 (``generationPromoted()``) だけ
    /// だった。倒れた子は目録を置かないので合図が来ず、前の世代 (道具のウィンドウに映る) と倒れた子 (自分の
    /// ウィンドウ) が次の保存か見張りの終わりまで並走し、道具のウィンドウが拾った出来事は前の世代へ送られ続けた。
    /// 倒れた子は「乗り換えた」とみなす — 保存した版を走らせるのが見張りの目的で、重ねるのは 1 世代
    /// だけという規律 (``outgoing``) とも合う。代償は、道具のウィンドウには絵が出ず (最後の絵が残る)、絵と
    /// 入力は子のウィンドウに移ること。
    ///
    /// **知らせは子が区画へ置く目印である** (``WorkDirectory/fellBackURL(forProcess:under:)``)。**乗り換え
    /// を待っている世代の pid のものだけを見る** — 前の世代や、死んだ世代の目印を新しい世代のものと
    /// 取り違えない。見た目印は消す。
    ///
    /// ``generationPromoted()`` とは別の口である。あちらは「新しい絵が出た」ことを記録へ足し
    /// (``hasSeenPromotion``)、こちらは絵が道具のウィンドウに出ていないので、足さない。
    ///
    /// - Returns: 知らされていなければ `nil`。知らされたなら、前の世代を畳んだかと、その結果
    ///   (**名乗るのは口の側**・``retireOutgoing()``)。
    func retireAfterFallback() async -> (previous: FallbackPrevious, outcome: StopOutcome?)? {
        guard awaitingPromotion, let waiting = child else { return nil }
        let facet = WatchCommand.viewportFacet(under: facetBase)
        let marker = WorkDirectory.fellBackURL(forProcess: waiting.processIdentifier, under: facet)
        guard FileManager.default.fileExists(atPath: marker.path) else { return nil }
        try? FileManager.default.removeItem(at: marker)
        // 倒れた子は目録を置かないので、台は前の世代 (畳まれる) を映したまま頼みを持ち続ける (#2983)。
        // **前の世代を止めた後に伝える** — 止める前に伝えると、止まるまでに書く 1 枚で台が読み直す
        // 倒れた子 (自分のウィンドウを開く) は目録を置かないので、台が採ることは無い。手放す世代に含めてよい
        return await retireAsPromoted(letGo: [waiting.processIdentifier])
    }

    /// 起こした子の絵を道具のウィンドウが受け取れないと知らされていたら、**乗り換えの合図を待たずに**
    /// 前の世代を退役させる ([#2928](https://github.com/mokume-metal/mokume/issues/2928))。
    ///
    /// 知らされる形は、目録が読めない・目録は読めたが番号の面を引けない (``UndeliverableGeneration``)
    /// の 2 つで、どちらも道具の側で決まる失敗である。同じ目録を読み直しても変わらない (目録の書き手は
    /// 原子的に置く) ので、時計は要らない。**1 枚も焼かない形はここへ来ない** — `setup()` が長いのと
    /// 固まったのとは時計なしに見分けられず、前の世代を畳むと絵が凍る (ADR-0032 決定 3)。
    /// 倒れた子 (``retireAfterFallback()``) と同じく、**乗り換えたとみなす**。代償は、道具のウィンドウには
    /// 最後の絵が残り、ウィンドウの入力は絵の出ない新しい子へ届くこと。
    ///
    /// **乗り換えを待っている、生きている世代のぶんだけ受ける。** 知らせは世代の印を持たないので、
    /// 待っていない回 (前の世代・次の世代・重ねない見張り) は何もしない。子が既に居ない回は
    /// 「子の離脱」の口 (``departed()``) が畳む — ここでも名乗ると二重になる。ウィンドウごとに知らせが来るので
    /// (作品のウィンドウとプレビューは独立に目録を読む)、2 度目は待ちが下りていて何もしない。
    ///
    /// - Parameter pid: 知らせが読めた目録の子の番号。**あれば、待っている世代でなければ受けない** (#2982)。
    /// - Returns: 受けなかったなら `nil`。受けたなら、前の世代を畳んだかと、その結果
    ///   (**名乗るのは口の側**・``retireOutgoing()``)。
    func retireAfterUndeliverable(
        waiting: Process?, pid: Int32? = nil, from pane: FirstFrameWait.Pane = .window
    ) async -> (previous: FallbackPrevious, outcome: StopOutcome?)? {
        // 試聴の子の知らせと、送った子の乗り換えを待つ間のプレビューの知らせは、作品のウィンドウのことを言わない (#3565・#3566)
        if isAuditionSignal(pid: pid, from: pane) { return nil }
        // **知らせを受けた時点の世代と、いまの世代が同じときだけ。** 知らせは世代の印を持たず、`Task` で
        // 遅れて捌かれる — 作り直しの続きが先に走ると、前の世代 (C) の知らせが次の世代 (D) に当たる
        // (``waitingGeneration``)。**止めている最中・終えている最中も受けない** (``departed()`` と同じ関所):
        // 見張りを終える間に名乗ったり畳んだりすると、止める順序を横から割る
        guard let waiting, waiting === child, awaitingPromotion, waiting.isRunning,
            !stopRequested, waiting !== stoppingChild, !isBringingDown(waiting)
        else { return nil }
        // **番号を名乗らない知らせ (読めない目録) は、試聴の間も本番のものとして受ける** ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
        // 乗り換えを待つ本番が居る間は試聴の子を起こさない (``resumePendingAudition()``) ので、試聴の子のものと
        // 取り違える相手が居ない — 待ちを解く契機を握りつぶさない
        // **目録が名乗った子が、待っている世代でなければ受けない** (#2982)。読めない目録・番号を名乗らない
        // 子 (古いライブラリ) は `nil` で、上の「知らせを受けた時点の世代」の照合だけに頼る
        if let pid, pid != waiting.processIdentifier { return nil }
        return await retireAsPromoted()
    }

    /// 乗り換えを待っている、最後に起こした世代。待っていなければ `nil`。
    ///
    /// **ウィンドウの知らせを受けた時点で、同期に控える** — 捌くのは `Task` で遅れるので、その間に世代が
    /// 入れ替わっても、知らせが出た世代を ``retireAfterUndeliverable(waiting:)`` が見分けられる。
    var waitingGeneration: Process? { awaitingPromotion ? child : nil }

    /// 乗り換えを待つ世代を、ウィンドウへ乗り換えたものとみなして、前の世代を畳む。
    ///
    /// ``retireAfterFallback()`` と ``retireAfterUndeliverable()`` の共通の尾。
    /// ``generationPromoted()`` とは違い、**新しい絵は出ていない**ので記録へは足さない
    /// (``hasSeenPromotion`` も立てない)。
    private func retireAsPromoted(letGo extraLetGo: [Int32] = []) async -> (
        previous: FallbackPrevious, outcome: StopOutcome?
    ) {
        awaitingPromotion = false
        sentHandover = nil
        // **乗り換えたとみなした子は、台が何も言えない子として控える** (#3172・#3222)。倒れた子は自分のウィンドウに描き、
        // 受け取れない世代は描いていても台の合図が来ない。絵を出した扱いにはせず、後で終わったときは
        // 子の起動中の印で読む(印が残っていれば、1 枚目の前に終わった子)
        if let waiting = child { stageSilentPIDs.insert(waiting.processIdentifier) }
        // **測らない。** 道具のウィンドウに新しい絵は出ないので、待っていた数字の行き先は無い
        firstFrameSince = nil
        let hadOutgoing = outgoing != nil
        let retiredPIDs = generationPIDs(of: outgoing)
        let outcome = await retireOutgoing()
        // **畳んだ前の世代を台へ伝える。** 台が畳んだ世代を映しているかもしれない (台は乗り換えを待たせた
        // 世代より先に、前の世代の次の世代へ乗り換えうる)。乗り換えを待っている世代は、これから書くので
        // 含めない (#2983)
        if hadOutgoing || !extraLetGo.isEmpty { relinquishesDisplay(extraLetGo + retiredPIDs) }
        // **畳んだ結果で言う。** 畳めずに置いていく (`abandoned`) ときに、止めたとは言えない
        let previous: FallbackPrevious =
            switch (hadOutgoing, outcome) {
            case (false, _): .none
            case (true, .abandoned?): .left
            case (true, _): .stopped
            }
        return (previous, outcome)
    }

    /// 倒れた子が出たとき、前の世代がどうなったか (``retireAfterFallback()``)。
    enum FallbackPrevious: Equatable {
        /// 前の世代は居なかった (最初の子)。
        case none
        /// 前の世代を畳んだ。
        case stopped
        /// 前の世代を畳めず、置いていく (``StopOutcome/abandoned(pid:)``)。
        case left
    }

    /// 区画 `viewport` の中の、倒れた知らせの目印を掃く ([#2350](https://github.com/mokume-metal/mokume/issues/2350))。
    ///
    /// **古い目印を残さない。** 目印は子の pid が名前で、見た目印は ``retireAfterFallback()`` が消す。
    /// 見ずに残った目印 (道具の知らない世代・見る前に消えた子) があると、あとで同じ pid を巡り当てた
    /// 健全な子が、倒れたと読まれて前の世代を畳まれる。**新しい子を起こす前**と**退役のとき**に掃く。
    ///
    /// - Parameter keeping: 掃かない pid。乗り換えを待っている世代の目印は、まだ見ていないので残す。
    private func sweepFellBackMarkers(keeping pid: Int32?) {
        let facet = WatchCommand.viewportFacet(under: facetBase)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: facet.path) else {
            return
        }
        // **試聴の子の目印も残す** ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。見る前に消すと、
        // 倒れたことが名乗られない
        let kept = Set(
            [pid, auditionChild?.processIdentifier].compactMap { $0 }.map {
                WorkDirectory.fellBackURL(forProcess: $0, under: facet).lastPathComponent
            })
        let prefix = WorkDirectory.fellBackURL(forProcess: 0, under: facet).lastPathComponent
            .dropLast()  // `.fell-back.`
        for name in names where name.hasPrefix(prefix) && !kept.contains(name) {
            try? FileManager.default.removeItem(at: facet.appendingPathComponent(name))
        }
    }

    /// 終われと言われた後に作り直しが通った回の、起こさなかった理由。
    ///
    /// **起こせなかった回と言葉を分ける** (#2521)。どちらも `ok: true, launched: false` で、
    /// 違いは理由にしか出ない。要約 (``BuildReport/summary``) もこの理由を見て言い分ける。
    static var stopRequestedNotice: String { BuildReport.stopRequestedNotice }

    /// 起こさなかった (起こせなかった) 理由を頭に置き、作り直しの出力を後に続ける。
    ///
    /// **理由を先に置き、最初の空行で区切る。** 作り直しの出力は長く、末尾に置いた理由は
    /// 読まれない。理由は空行を含まない (複数行のことはある・`placeUnusable` は 2 行) ので、
    /// 最初の空行までが理由になる (schema の `output` の説明)。**組むのは
    /// ``BuildReport/notStarted(reason:buildOutput:stamp:configuration:timings:)`` だけである。**
    static func notLaunched(_ reason: String, _ buildOutput: String) -> String {
        buildOutput.isEmpty ? reason : reason + "\n\n" + buildOutput
    }

    /// 直前に通った作り直しの子 (起動中を含む) か、退役待ちの子のどちらかが、まだ走っているか。
    /// **終われと言われた後は数えない。**
    ///
    /// 起こせなかった回に端末で「前の版のまま待つ」と名乗るかを決める (#2521)。ウィンドウのある見張り
    /// (``overlapsGenerations``) は前の世代を退役待ちに残してから起こすので、起こせなくても
    /// 前の版が走り続ける。ウィンドウの無い見張りは起こす前に止めるので、走っていない。在るのに
    /// 起こせない成果物の回は、差し替えに入らないので走り続ける。
    ///
    /// **どちらの枠に居るかでなく、生きているかで数える** (#3482)。退役待ちの世代が自分で終わった
    /// 後に次の世代が起動中のとき、`outgoing` (死んでいる) だけを見ると、走っている世代があるのに
    /// 「何も動いていない」と言う。入力の宛先 (``send(_:)``) は「画面に出ている世代」を問うので別である。
    var keepsPreviousRunning: Bool {
        !stopRequested && [outgoing, child, auditionChild].contains { $0?.isRunning == true }
    }

    /// 「通ったのに建っていない」ことを、記録の中で名乗る。
    ///
    /// **終了コードだけでは区別が付かない。** 作り直しが 0 で終わったのに実行ファイルが
    /// 無い回は、出力に `Build complete!` としか書かれていない — 読み手 (切り分けの口と
    /// MCP サーバ) がそれを見ても、何が起きたのか分からない。
    private func unbuiltNotice(_ rebuilt: RunCommand.Rebuilt) -> String? {
        guard rebuilt.status == 0, rebuilt.executable == nil else { return nil }
        // **この回が探した名前で名乗る。** 見張りは宣言が変わった回に導き直すので、
        // 始めたときの名前を持ち回ると、product を改名した回に**前の名前**で
        // 「建っていない」と言うことになる (#1067)
        guard let product = rebuilt.product else {
            // **読み直して分かった理由があれば、それを名乗る** (#2575)。道具立てが答えなかった回を
            // 「Package.swift を見よ」と言わない
            if let failure = rebuilt.declarationFailure {
                return "\(failure.message)\n\n\(rebuilt.output)"
            }
            return """
                Cannot find anything to run: \(directory.path)
                Check that Package.swift declares an executable in products

                \(rebuilt.output)
                """
        }
        return """
            The build succeeded, but \(product) was never built: \(rebuilt.binPath.path)
            A stale plan left in the build directory can do this — remove that directory
            and try again

            \(rebuilt.output)
            """
    }

    /// - Parameter firstFrameSince: この記録の世代について、新しい絵が出るまでを測るなら
    ///   差し替えを始めた時刻。**渡さなければ待ちを捨てる。**
    ///
    /// - Parameter audition: この記録が試聴の版のものか ([#3565](https://github.com/mokume-metal/mokume/issues/3565))。
    ///   **既定値は無い — 呼ぶ口ごとに本番か試聴かを渡す。** 作り直しの結果を書く口は、その版の保存を拾った読みを
    ///   始めた時点の役 (``readingRole``・出る要求が本番の版へ寄せたら本番・``effectiveRole(_:)``) を渡す
    ///   ([#3796](https://github.com/mokume-metal/mokume/issues/3796))。作り直しの途中で入った・出た回も、読みを始めた時点の
    ///   状態で決まる — 完了時の状態では決めない。
    ///   本番の昇格のように役が決まっている口は、その役を渡す。試聴の版の記録は欄 `audition: true` を持ち、
    ///   本番の記録は ``productionReport`` として控える (試聴を出るときの戻り先)。
    ///   **試聴の記録は、本番の昇格を待つ測定 (``firstFrameSince``) に触らない。**
    /// - Parameter requested: 作り直す要求 (`rebuild`) で起きた回か (#3428)。
    ///   立てると記録に `requested` を書く。**立てなければ、渡された記録の欄をそのまま残す** — 起こした後に足す口
    ///   (新しい絵が出るまでの時間・起こせなかった回の書き直し) は、同じ作り直しの記録を書き直す。
    @discardableResult
    private func finish(
        _ report: BuildReport, firstFrameSince: Double? = nil, audition: Bool, requested: Bool = false
    ) -> BuildReport {
        var report = report
        if requested { report.requested = .rebuild }
        if audition {
            report.audition = true
        } else {
            productionReport = report
            self.firstFrameSince = firstFrameSince
        }
        lastReport = report
        write(report)
        return report
    }

    /// 結果を区画へ置く。観測と同じ流儀 (原子的に書く)。
    private func write(_ report: BuildReport) {
        AtomicFile.publishJSON(report, to: BuildReport.statusURL(under: facetBase), "the build record")
    }
}
