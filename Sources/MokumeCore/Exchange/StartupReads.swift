// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 起動の瞬間にだけ読むもの。
///
/// ここに並ぶものは**プロセスが立ち上がる一瞬**に決まり、走っている間は動かない。後から
/// 変えても走っているプロセスは拾わないので、踏んだ人には「設定したのに効かない」としか
/// 見えず、実装を読むまで原因に辿り着けない ([#227](https://github.com/mokume-metal/mokume/issues/227))。
///
/// **一覧をここ 1 箇所に置く**のは、読む場所が増えるたびに案内へ文面を書き足す形をやめる
/// ためである ([#380](https://github.com/mokume-metal/mokume/issues/380))。読み手は自分の
/// 鍵をこの一覧から取り、応えないときの案内はこの一覧をそのまま出す。**一覧に載せずに読む
/// 経路は残さない** — 載っていない読み手が居ないことは検査が見る。
///
/// **main actor には置かない。** 見張りの作り直しは巡回とは別の糸から進むので、
/// そこから辿るものが隔離されていると待ちが main actor へ戻ってしまう
/// ([#1067](https://github.com/mokume-metal/mokume/issues/1067)・ADR-0010 決定 4)。
nonisolated package enum StartupReads {
    /// 何から読むか。
    public enum Origin: String, Sendable {
        /// 環境変数。
        case environment
        /// 区画 (`.mokume/<名前>`) が在るかどうか。
        case facet
    }

    /// 誰が決めるか。
    ///
    /// **順序を間違えうるのは利用者が決めるものだけ**である。道具が決めるものは子プロセスへ
    /// 注入されるので、「起動した後に設定して効かない」という踏み方をしない — 代わりに
    /// **走らせる側と読む側で食い違う**という踏み方をする。
    public enum Decider: String, Sendable {
        /// 利用者。**在ることが利用者の意図を表す。**
        ///
        /// 見張り (`watch`) は空振りを避けるために先回りして置くことがあるが ([#464])、
        /// それは「使いたくなったときに在る」ようにするだけで、在っても振る舞いは
        /// 変わらない。置くかどうかで何かが決まるのは道具が決めるもの (下) である。
        ///
        /// [#464]: https://github.com/mokume-metal/mokume/issues/464
        case user
        /// 道具。子プロセスへ環境変数として渡す。
        case tool
    }

    /// 起動の瞬間に読むもの 1 件。
    public struct Entry: Sendable, Equatable {
        /// 案内に出す名前。
        public let name: String
        /// 何から読むか。
        public let origin: Origin
        /// 環境変数の名前、または区画の名前。
        public let key: String
        /// 誰が決めるか。
        public let decidedBy: Decider
        /// 何が決まるのか。案内はこれをそのまま出す。
        public let note: String
        /// この読みが実際に起きるファイル (リポジトリからの相対)。
        ///
        /// **読むのは検査だけ**なので公開しない。一覧から漏れた読み手を見つけるには、
        /// 一覧の側が「どこで読むか」まで名乗っている必要がある。
        let readSite: String

        /// この面の仕様の名前 (`Schemas/<これ>.schema.json`)。
        ///
        /// **既定は `<key>-report`。** 要求に応える面はみなその形をしている。一方通行の
        /// 面は応答を持たないので、自分の綴りを名乗る — 依存が持つ面を数える読み手
        /// (`DependencyFacets`) が、実在しない名前を探して「持たない」と誤って断定
        /// しないため ([#703](https://github.com/mokume-metal/mokume/issues/703))。
        public let schemaName: String

        init(
            name: String, origin: Origin, key: String, decidedBy: Decider, note: String,
            readSite: String, schemaName: String? = nil
        ) {
            self.name = name
            self.origin = origin
            self.key = key
            self.decidedBy = decidedBy
            self.note = note
            self.readSite = readSite
            self.schemaName = schemaName ?? "\(key)-report"
        }
    }

    /// やりとりのファイルを置く親。
    public static let workDirectory = Entry(
        name: "Facet base", origin: .environment, key: "MOKUME_WORK_DIR", decidedBy: .tool,
        note: "The parent that exchange files go under. If the runner and the reader "
            + "disagree on it, the two look at different facets",
        readSite: "Sources/MokumeCore/Exchange/WorkDirectory.swift")

    /// この実行を生んだ入力の世代。
    public static let sourceStamp = Entry(
        name: "Source stamp", origin: .environment, key: "MOKUME_SOURCE_STAMP", decidedBy: .tool,
        note: "Which generation of the source produced this run. Observation puts it "
            + "into its reply as is",
        readSite: "Sources/MokumeCore/Observation/SourceStamp.swift")

    /// 観測の区画。
    public static let observe = Entry(
        name: "Observation facet", origin: .facet, key: "observe", decidedBy: .user,
        note: "Present at launch turns observation on. Creating it while the sketch runs "
            + "has no effect. A sketch that render starts does not open it",
        readSite: "Sources/MokumeCore/Observation/FrameObserver.swift")

    /// 入力の区画。
    public static let input = Entry(
        name: "Input facet", origin: .facet, key: "input", decidedBy: .user,
        note: "Present at launch lets input reach the sketch. Creating it while the sketch "
            + "runs has no effect. A sketch that render starts does not open it, so input "
            + "never mixes into what it writes",
        readSite: "Sources/MokumeCore/Input/InputInbox.swift")

    /// つまみの区画。
    public static let params = Entry(
        name: "Knob facet", origin: .facet, key: "params", decidedBy: .user,
        note: "Present at launch lets declared values be read and written from outside. "
            + "Creating it while the sketch runs has no effect. A sketch that render starts "
            + "does not open it (saved values are still restored, as they do not go through it). "
            + "Only the run that holds the facet writes the catalogue (report.json). A run started "
            + "by hand where watch is running (swift run, run) is outside the promise: while the "
            + "watcher's generations swap, it may take over the requests of any of the three facets",
        readSite: "Sources/MokumeCore/Parameters/ParamSurface.swift")

    /// 絵を渡す面の区画。
    ///
    /// **在ることの意味を道具が決める区画は、これだけである。** 画面の出口をどこに置くかは、
    /// 子を起こした側にしか決められないからで、見張り (`watch`) はウィンドウを出せたときだけこれを
    /// 作る ([ADR-0032] 決定 1)。
    ///
    /// **ただし、在るだけでは決まらない。** 区画は同じ場所の誰からも見えるので、在ることは
    /// 「誰が起こしたか」を表さない — 居合わせた別の実行までウィンドウを開かずに走っていた
    /// ([#2028])。起こし方は ``viewportOwner`` が環境変数で子へ伝え、区画は面の番号を置く
    /// 場所の役目に戻った。共有面へ差し出すのは、両方が揃ったときだけである。
    ///
    /// 見張りは MCP サーバが使う区画 (`observe` / `input` / `params`) も子を起こす前に置くが
    /// ([#464])、あれは初めて呼んだ回に空振りさせないための先回りで、**在っても振る舞いは
    /// 変わらない**。
    ///
    /// [#464]: https://github.com/mokume-metal/mokume/issues/464
    /// [#2028]: https://github.com/mokume-metal/mokume/issues/2028
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    public static let viewport = Entry(
        name: "Viewport facet", origin: .facet, key: "viewport", decidedBy: .tool,
        note: "Where the tool that owns the window takes the frames from. Present at launch "
            + "together with \(viewportOwnerKey), it hands baked frames to a shared surface "
            + "instead of opening a window. Without that variable the sketch opens its own "
            + "window and says so. Creating it while the sketch runs has no effect",
        readSite: "Sources/MokumeCore/Display/SharedFrameSurface.swift",
        // 一方通行の面なので応答を持たない。仕様が名乗るのは置いた面の番号である
        schemaName: "viewport-surface")

    /// ウィンドウを持つ道具に起こされたか — 画面の出口と、標準入力の管の持ち主。
    ///
    /// **起こし方は、起こした道具にしか分からない** ([ADR-0032] 決定 1)。見張り (`watch`) は
    /// 子を起こすときにだけこれを渡す。受け取った子は、区画 ``viewport`` も在ればウィンドウを
    /// 開かずに共有面へ差し出し、道具のウィンドウが拾った出来事を標準入力の管から受ける。
    /// 渡されていない実行 — 直に走らせる・`run`・`render`・ウィンドウを持たない `SketchRuntime` —
    /// は、区画が在っても自分のウィンドウを開き、標準入力にも目録にも触らない ([#2028])。
    ///
    /// 値は**渡した道具の名乗り**である (``closeConfirmation`` と同じ形)。空白だけの値は
    /// 渡されていないものとして扱う。**受け取った子は読んだ時点で自分の環境から消す** —
    /// 合図はその子 1 つのもので、スケッチがさらに起こすプロセスへは継がせない。
    ///
    /// [#2028]: https://github.com/mokume-metal/mokume/issues/2028
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    public static let viewportOwner = Entry(
        name: "Viewport owner", origin: .environment, key: viewportOwnerKey, decidedBy: .tool,
        note: "Says the tool that started the sketch owns its window: with the viewport facet "
            + "present, frames go to a shared surface and the tool's events arrive on standard "
            + "input. The value is the name of that tool, and the tool passes it only for watch",
        readSite: "Sources/MokumeCore/Display/SharedFrameSurface.swift")

    /// ``viewportOwner`` の綴り。``viewport`` の説明からも名指すので、1 つに置く。
    private static let viewportOwnerKey = "MOKUME_VIEWPORT_OWNER"

    /// 資材の置き場の元 — 見張りの下で、置き場の断片を元のファイルから読ませる。
    ///
    /// 見張りの子は作業ディレクトリがスケッチの根なので、断片を探すとビルドが束へ写した写しに解け、
    /// 置き場の元を保存しても走らせたまま差し替わらない ([#2517])。**元の在処は見張りにしか分からない**
    /// ので子へ渡す。値は `Sources/<target>/assets` の絶対パスで、渡すのは `watch` だけ
    /// (``viewportOwner`` と同じく、渡さなければ親の環境に在っても落とす)。**受け取った子は読んだ時点で自分の
    /// 環境から消す** — 合図はその子 1 つのもので、スケッチがさらに起こすプロセスへは継がせない。断片の口だけが
    /// 読み、画像など他の資材の在処は変えない。束にも写されている断片だけが対象である。
    ///
    /// [#2517]: https://github.com/mokume-metal/mokume/issues/2517
    public static let assetOrigin = Entry(
        name: "Asset origin", origin: .environment, key: "MOKUME_ASSET_ORIGIN", decidedBy: .tool,
        note: "Where the asset directory of the sketch's sources is, so a saved shader fragment "
            + "under it is read from there and swapped in while the sketch runs, instead of from "
            + "the copy the build made. The value is that directory's absolute path, and the tool "
            + "passes it only for watch, and the sketch takes it out of its own environment once read",
        readSite: "Sources/MokumeCore/Drawing/ShaderOrigin.swift")

    /// 資材を探すときに見てよい、実行ファイルの隣の包み (#4038)。
    ///
    /// ビルドの置き場は共有なので、隣にはいまの宣言に無い包み (改名する前のパッケージ名・消した target・外した依存・
    /// テストの target・別のスケッチ) も並び、後からも増える。**どれがいまの宣言のものかは道具にしか分からない**ので、
    /// 道具が探してよい包みを子へ渡す (``AssetBundles/Allowance``): 実行 product の閉包の target の包みの名前
    /// (`.bundle` で終わる項) と、依存のパッケージの名前の頭 (`_` で終わる項) を `/` で区切る。渡すのは `run`・`watch`・
    /// `render`・`replay` で、宣言を読めて、依存の木が要る回はそれも読めた回だけ (渡さなければ親の環境に在っても
    /// 落とし、子は隣の包みを全部探す)。**読めない項が 1 つでもあれば、渡されていないものとして読む。** 受け取った
    /// 子は起動の組み立て (`setup()` より前) で読み、自分の環境から消す。
    public static let assetBundles = Entry(
        name: "Asset bundles", origin: .environment, key: "MOKUME_ASSET_BUNDLES", decidedBy: .tool,
        note: "Resource bundles beside the executable that the sketch looks in for assets: the bundles of the "
            + "targets of its executable product (items ending in .bundle) and the bundles whose names start "
            + "with a dependency's name (items ending in _), separated by /. Other bundles there (left in the "
            + "build folder, or another sketch's) are not looked in. The tool passes it for run, watch, render "
            + "and replay when it could read the package and its dependencies. Without it, or with an item it "
            + "cannot read, every bundle there is looked in. The sketch takes it out of its own environment once read",
        readSite: "Sources/MokumeCore/Image/AssetBundles.swift")

    /// 作り直しをまたいで、作者の時計を渡すファイル — `mokume watch --keep-time` ([#2414])。
    ///
    /// 見張りは旗 `--keep-time` のときだけ、世代をまたいで 1 つの場所を子へ渡す。受けた子は、最初の枚の前に
    /// そのファイルから前の世代の作者の時計 (秒と、止めているか) を読み、毎枚ではなく必要なときに自分のを書く
    /// (``ClockHandover``)。値は絶対パスで、渡すのは `watch` の旗のときだけ (``viewportOwner`` と同じく、
    /// 渡さなければ親の環境に在っても落とす)。**受け取った子は読んだ時点で自分の環境から消す** — 合図は
    /// その子 1 つのもので、スケッチがさらに起こすプロセスへは継がせない。
    ///
    /// [#2414]: https://github.com/mokume-metal/mokume/issues/2414
    public static let keepTime = Entry(
        name: "Keep time", origin: .environment, key: "MOKUME_KEEP_TIME", decidedBy: .tool,
        note: "Where to hand the author's clock (seconds, and whether it is paused) from one "
            + "generation of the sketch to the next, so a rebuild does not send time back to 0. "
            + "The value is a file's absolute path, and the tool passes it only for watch "
            + "--keep-time, and the sketch takes it out of its own environment once read",
        readSite: "Sources/MokumeCore/Sketch/ClockHandover.swift")

    /// ``keepTime`` の時計を読むだけで書かないか — 見張りの試聴の子 (#4070)。
    ///
    /// 試聴の子は本番の子と同じ場所を受けて本番の時計から始まるが、**本番の時計は本番の子だけが進める**。在ると、
    /// 子は前の世代の時計を読んで始め、自分の時計は書かない (試聴を捨てても、試聴の中で進めた・止めた秒は本番へ残らない)。
    /// 値は `1` で、渡すのは `watch --keep-time` が試聴の子を本番と同じ場所で起こすときだけ (``keepTime`` と同じく、
    /// 渡さなければ親の環境に在っても落とす)。**受け取った子は読んだ時点で自分の環境から消す。**
    public static let keepTimeReadOnly = Entry(
        name: "Keep time read-only", origin: .environment, key: "MOKUME_KEEP_TIME_READ_ONLY",
        decidedBy: .tool,
        note: "Makes the sketch only read the clock of Keep time and never write it, so a version under "
            + "audition starts from the production clock without moving it. The value is 1, and the tool "
            + "passes it only for watch --keep-time when it starts a version under audition, and the sketch "
            + "takes it out of its own environment once read",
        readSite: "Sources/MokumeCore/Sketch/ClockHandover.swift")

    /// ``keepTimeReadOnly`` で起きた子が従う、起きた時点の本番の子の番号 — 見張りの試聴の子 (#3566)。
    ///
    /// 読むだけの子は、この番号の子が居なくなったら時計を書き始める (試聴の版を作品のウィンドウへ送ると、前の本番が止まり、
    /// 送った子が本番の時計を進める)。値は 10 進の番号で、`0` は従う本番が居なかった。渡すのは ``keepTimeReadOnly`` と
    /// 一緒にだけ (渡さなければ親の環境に在っても落とす)。無い・読めなければ、読むだけの子は書き始めない。
    /// **受け取った子は読んだ時点で自分の環境から消す。**
    public static let keepTimeFollows = Entry(
        name: "Keep time follows", origin: .environment, key: "MOKUME_KEEP_TIME_FOLLOWS", decidedBy: .tool,
        note: "The process id of the version in the work's window when a read-only version under audition "
            + "started (0 when none was running). Once that process has gone, for example after the version "
            + "under audition was sent to the work's window, the read-only version starts writing the clock "
            + "of Keep time. The tool passes it only together with Keep time read-only, and the sketch takes "
            + "it out of its own environment once read",
        readSite: "Sources/MokumeCore/Sketch/ClockHandover.swift")

    /// 走っている速さの名乗り。
    public static let frameRateNotice = Entry(
        name: "Frame rate notice", origin: .environment, key: "MOKUME_REPORT_RATE", decidedBy: .tool,
        note: "Says how fast it is running, once a second. The value is the configuration "
            + "name shown alongside, and the tool passes it only for run and watch",
        readSite: "Sources/MokumeMac/FrameRateNotice.swift")

    /// 道具の端末の状態欄へ答えるか (#3423)。
    ///
    /// **在ると、速さの行 (``frameRateNotice``) を自分で書かず、1 秒ごとの答え (``TerminalStatusRecord``) を
    /// 標準出力へ書く。** 値は `1` で、道具が子の出力を擬似端末で受けて状態欄を描くときだけ渡す。
    public static let terminalStatus = Entry(
        name: "Terminal status", origin: .environment, key: "MOKUME_TERMINAL_STATUS", decidedBy: .tool,
        note: "Makes the sketch answer the tool's status area once a second (frames drawn and how fast) "
            + "instead of writing the rate line itself. The value is 1, and the tool passes it only when it "
            + "draws the status area in a terminal",
        readSite: "Sources/MokumeMac/TerminalStatusReport.swift",
        schemaName: "terminal-status")

    /// ウィンドウの × を押した人に確かめるか。
    ///
    /// **道具が起こしたときだけ確かめる。** 直に走らせたスケッチと束ねた `.app` には渡ら
    /// ないので、そちらの × はいままでどおり作品を終わらせる — 制作を助ける道具の都合を、
    /// 配った作品の終わり方に持ち込まないためである ([ADR-0032] 決定 1)。
    ///
    /// 値は**渡した道具の名乗り**で、押した後どうなるかを言う文面へそのまま入る。
    ///
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    public static let closeConfirmation = Entry(
        name: "Close confirmation", origin: .environment, key: "MOKUME_CONFIRM_CLOSE",
        decidedBy: .tool,
        note: "Asks before the window's close button ends the sketch. The value is the name "
            + "of the tool that started it, and the tool passes it only for run",
        readSite: "Sources/MokumeMac/CloseConfirmation.swift")

    /// 決めた枚数を、決めた速さの時刻で書き出すか (`mokume render`)。
    ///
    /// **在るとウィンドウを開かない。** 画面の出口を持たず、撮る係だけを出口にして、決めた枚数を
    /// 描いたら自分で終わる。時刻はフレーム番号から導く ([ADR-0032] 決定 1 の表の `render`
    /// の行)。値の形は読み手 (`RenderRequest`) が持ち、道具も同じ型で組む。
    ///
    /// **利用者の区画 (`observe` / `input` / `params`) も、在っても開かない** ([#1619])。外から届く
    /// 入力とつまみの値が書き出しに混ざると、同じ引数から同じ動きが出ない (水準 2)。保存された値は
    /// 区画と別の口なので、これまでどおり戻る。
    ///
    /// [#1619]: https://github.com/mokume-metal/mokume/issues/1619
    /// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
    public static let render = Entry(
        name: "Render", origin: .environment, key: "MOKUME_RENDER", decidedBy: .tool,
        note: "Writes a fixed number of frames at a fixed frame rate and then ends, with no "
            + "window. The value is the frame rate, the frame count and where to write, and "
            + "the tool passes it only for render. It does not open the observation, input "
            + "or knob facets even when they are present",
        readSite: "Sources/MokumeCore/Display/RenderRequest.swift")

    /// 実行を頭から終わりまで 1 本の記録にするか (`mokume run --record <path>`・`mokume watch --record <path>`・[#3570])。
    ///
    /// **記録の行き先は旗が必ず指す** (既定の行き先は持たない)。値は行き先のファイルの絶対パスで、道具が子へ
    /// 渡す (``viewportOwner`` と同じく、渡さなければ親の環境に在っても落とす — `render` の子や旗の無い実行へ継がせない)。
    /// `watch` は世代ごとに別の行き先を渡す。**受け取った子は読んだ時点で自分の環境から消す** — 合図はその子 1 つの
    /// もので、スケッチがさらに起こすプロセスへは継がせない。フレームの時計のスケッチだけを記録し、実時間の時計なら
    /// 記録を始めず理由を言って走り続ける。
    ///
    /// [#3570]: https://github.com/mokume-metal/mokume/issues/3570
    public static let record = Entry(
        name: "Record", origin: .environment, key: "MOKUME_RECORD", decidedBy: .tool,
        note: "Records the run from its first frame to its end into one file, so it can be replayed. "
            + "The value is the absolute path of that file, and the tool passes it only for run --record "
            + "and watch --record (a generation of watch gets its own file). Only a sketch on the frame "
            + "clock is recorded; on the wall clock it says why and keeps running. The sketch takes it "
            + "out of its own environment once read",
        readSite: "Sources/MokumeCore/Replay/ReplayRequest.swift",
        // 一方通行の面で、応答を持たない。仕様が名乗るのは記録そのもの
        schemaName: "replay-record")

    /// ``record`` の行き先が、道具の作った `watch` の世代の名前か (#3999)。
    ///
    /// 世代の名前 (`take-3.json`) は利用者が名指していないので、**そこに在る記録でないものは置き換えない**。在ると、子は
    /// 前の回の記録 (記録の頭で始まる通常ファイル) だけを消し、記録でないものが在ればその回は記録せず理由を言い、
    /// 書き終えた記録も、行き先に何かが置かれていれば上書きしない。無い子 (`run --record`) は、頼まれた行き先を
    /// 置き換える。値は `1` で、渡すのは `watch --record` が世代の行き先と一緒にだけ (渡さなければ親の環境に在っても
    /// 落とす)。**受け取った子は読んだ時点で自分の環境から消す。**
    public static let recordGeneration = Entry(
        name: "Record generation", origin: .environment, key: "MOKUME_RECORD_GENERATION", decidedBy: .tool,
        note: "Says the destination of Record is a name the tool made for a generation of watch, not one the "
            + "user gave, so nothing there that is not a record is removed or replaced: if something else is "
            + "there the run is not recorded and says why. The value is 1, and the tool passes it only together "
            + "with Record for watch --record, and the sketch takes it out of its own environment once read",
        readSite: "Sources/MokumeCore/Replay/ReplayRequest.swift")

    /// 記録を流して照らすか (`mokume replay <記録>`・[#3571])。
    ///
    /// **在るとウィンドウを開かない。** 値は記録のファイルの絶対パスで、道具が `replay` の子にだけ渡す (渡さなければ親の
    /// 環境に在っても落とす)。子はウィンドウも利用者の区画 (`observe` / `input` / `params`) も開かず、つまみの保存も
    /// 読まずに、画面を持たない全速の駆動で記録の回を流し、結果を `.mokume/replay/report.json` に書いて終わる。
    /// 照合がすべて一致すれば 0、食い違った・流せなかったなら 0 以外で終わる。**受け取った子は読んだ時点で自分の環境から消す。**
    ///
    /// [#3571]: https://github.com/mokume-metal/mokume/issues/3571
    public static let replay = Entry(
        name: "Replay", origin: .environment, key: "MOKUME_REPLAY", decidedBy: .tool,
        note: "Plays a record back with no window, at full speed, and checks it against the values the "
            + "record holds. The value is the absolute path of the record, and the tool passes it only for "
            + "replay. It does not open the observation, input or knob facets, does not read the saved knob "
            + "values, writes .mokume/replay/report.json and ends with 0 only when every check matched. "
            + "The sketch takes it out of its own environment once read",
        readSite: "Sources/MokumeCore/Replay/ReplayPlayer.swift",
        schemaName: "replay-report")

    /// 全部。**案内も検査もここを読む。**
    public static let all: [Entry] = [
        workDirectory, sourceStamp, frameRateNotice, terminalStatus, closeConfirmation, render, viewportOwner,
        assetOrigin, assetBundles, keepTime, keepTimeReadOnly, keepTimeFollows, record, recordGeneration, replay,
        observe, input, params,
        viewport,
    ]
}
