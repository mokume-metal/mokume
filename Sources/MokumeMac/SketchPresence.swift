// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import MokumeCore

/// 走っているスケッチが、自分の存在をメニューバーで名乗る。
///
/// ## なぜ要るか
///
/// スケッチはセッションのシェルから起動され、シェルが終わっても launchd に再親付けされて
/// 生き残る。並行セッションが常態なので、後から見た人には**どれが誰のものか**が残らない
/// ([#454](https://github.com/mokume-metal/mokume/issues/454) の実測では、証跡採取のために
/// 建てられた `evidence` が 4 本・1.5〜2.5 時間ぶん残っていた)。
///
/// 孤児の一覧 (`scripts/orphan-processes.sh`) は #454 で入ったが、**打たないと見えない**。
/// 走っている側が名乗れば、打つ前に気づける
/// ([#473](https://github.com/mokume-metal/mokume/issues/473))。
///
/// ## Dock では名乗れない
///
/// 名乗り先の候補は Dock とメニューバーの 2 つで、**Dock は使えない**。バンドルを持たない
/// 実行ファイルを `.regular` にすると LaunchServices には登録されるが、**表示名は実行ファイル
/// 名のまま**で、`ProcessInfo.processName` を書き換えても変わらない (実測)。`evidence` が 4 本
/// 並んでいたときに何なのか分からなかったのは、まさにこれである。
///
/// `NSStatusItem` はバンドルが無くても出て、見せるものを完全にこちらで決められる。
/// だから名乗りはメニューバーへ置く。
///
/// ## 密なレンダループとの折り合い
///
/// フレームを進めるループは run loop へ戻らないので、素朴に置くと名乗りは描かれない。
/// 実測で分かった性質が 3 つあり、この型の作りはそこから出ている:
///
/// - **立ち上げの一瞬だけ run loop が要る** (実測 39〜42 ms・初回のみ 517 ms)。
///   `CFRunLoopRunInMode(_:0, true)` を毎フレーム回すだけでは**永久に出ない**
/// - **一度出た後は、run loop を 1 度も回さなくても出たまま**である (裏地は window server が持つ)
/// - 出た後に**応答**させる (メニューを開ける) 費用は 0 秒 pump で 0.65 µs/フレーム
///
/// したがって「出すときだけ短く回し、以後は 0 秒で撫でる」。
///
/// ## 誰が run loop を回すかは経路で違う
///
/// ウィンドウを開く経路 (``SketchApplication``) では AppKit が `NSApp.run()` の中で回しているので、
/// **こちらから 1 度も触ってはならない** — 触れば AppKit の event loop へ再入する。
/// オフスクリーンの経路には回す人が居ないので、自分で回す。見分けは `NSApp.isRunning`。
///
/// **`NSApp` が走っていなくても、main の run loop を別の誰かが回していることがある** (async main の
/// 最上段で `CFRunLoopRun()` が回る検査のプロセスと、`SketchRuntime` を async main の上で回す使い手)。
/// そこで出来事を汲み出すと、プロセスが `exit(0)` で終わる ([#3120])。見分けは `NSApp.isRunning` に
/// 加えて、main の run loop が走っているか (``shouldDriveRunLoop(appIsRunning:mainRunLoopIsRunning:)``)。
///
/// [#3120]: https://github.com/mokume-metal/mokume/issues/3120
///
/// ## 短命な実行は名乗らない
///
/// 絵を書き出すだけの一括処理 (`make reference-shots`) が名乗りのせいで遅くなってはならない
/// (#473 完了条件 4)。走り出してから ``grace`` 秒経つまで名乗らないので、**短命な実行は
/// 名乗る前に終わる** — 実測で `make reference-shots` はランタイム 1 本あたり 1 秒未満である。
/// 仮に越えても払うのは 1 度の ~40 ms だけで、`.accessory` は前面を奪わない。
@MainActor
final class SketchPresence: PresenceAnnouncing {
    /// 名乗るまでに走り続ける必要のある時間 (秒)。
    ///
    /// 短命な一括処理と、人が離れて忘れうる実行との境目。**30 秒という値に意味があるのでは
    /// なく、その 2 つが桁で離れていることに意味がある** — 実測で `make reference-shots` は
    /// 10 スケッチ合わせて 10 秒弱、#454 で残っていた孤児は 1.5〜2.5 時間だった。
    ///
    /// **短めに取ると測れる遅さになる。** 3 秒で試したときは重い参照スケッチが境目を越えて
    /// 名乗り、一括処理が 9.8 秒から 10.2 秒へ延びた (実測の A/B・約 4%)。名乗り 1 回の
    /// 立ち上げに ~40 ms 掛かるためで、越える本数だけ積み上がる。桁を空ければこれは 0 になる。
    static let grace: Double = 30

    /// 名乗り始めるべきか。
    ///
    /// **AppKit を 1 つも触らない純関数**にしてある。名乗りの判断は検査したいが、検査から
    /// メニューバーへ物を出したくはない (走らせるたびに増える)。
    ///
    /// **「もう名乗ったか」は見ない。** かつては `announced` を受け取って `!announced &&` を
    /// 掛けていたが、唯一の呼び出し側が直前の `guard isAnnounced` で同じ判定を済ませており、
    /// **本番から渡るのは常に `false`** だった。`true` を通していたのは検査だけで、その検査は
    /// 二度名乗らないことではなく**その引数**を確かめていた
    /// ([#960](https://github.com/mokume-metal/mokume/issues/960) の 7)。
    ///
    /// **絵を渡している間 (`connected`) は猶予を待たない** ([ADR-0049] 決定 6)。
    ///
    /// [ADR-0049]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0049-share-frames-to-other-processes.md
    static func shouldAnnounce(runningFor elapsed: Double, connected: Bool = false) -> Bool {
        // **絵を渡している間は猶予を待たない** ([ADR-0049] 決定 6・#3921)。最初の 30 秒に絵を渡していることが
        // 見えないと、ADR-0024 決定 5 が「書いてあれば効く」で守っていた「変わったことが分かる」が欠ける
        connected || elapsed >= grace
    }

    /// 名乗りが、自分で run loop を回す (``pump()``) べきか。
    ///
    /// **AppKit を 1 つも触らない純関数**にしてある。回す人が別に居るかの判断は検査したいが、
    /// 検査から本物の run loop や `NSApp` を動かしたくはない。
    ///
    /// 回すのは、**回す人が誰も居ないときだけ**である。居るのは 2 通り:
    /// - `NSApp.run()` の中 (ウィンドウを開く経路・``SketchApplication``)。こちらから触れば AppKit の event loop へ再入する
    /// - **main の run loop を別の誰かが回している** (async main の最上段で `CFRunLoopRun()` が回る
    ///   プロセス — 検査のプロセスと、`SketchRuntime` を async main の上で直に回す使い手・[#3120])。
    ///   そこで `nextEvent` を呼ぶと、以後は出来事が届くたびに AppKit が main の run loop を止めるブロックを
    ///   積み、run loop が戻ったプロセスは `exit(0)` で終わる (実測)
    ///
    /// 代償: 後者の形では、**メニューは押せず、プレビューも動かない** (出来事を取り出す人が居ない)。
    /// **`await` を挟まず run loop へ戻らない密なループ (main actor 上の `for { advance() }`) では、
    /// 印も描かれない** — 出るまで回す待ち (``announce()``) も飛ばすので、ループが run loop へ戻るまで
    /// 出ない (実測: 名乗って 10 秒後も `NSStatusBarWindow` は不可視で、`await` で run loop へ戻すと 0.5 秒で
    /// 可視になった)。プロセスが消えるよりよい。run loop へ戻るたび (フレームの間に `await` を挟む形) には出る。
    ///
    /// [#3120]: https://github.com/mokume-metal/mokume/issues/3120
    static func shouldDriveRunLoop(appIsRunning: Bool, mainRunLoopIsRunning: Bool) -> Bool {
        !appIsRunning && !mainRunLoopIsRunning
    }

    /// いま、自分で run loop を回すべきか (`NSApp` と main の run loop の、その場の状態から)。
    ///
    /// 純関数の ``shouldDriveRunLoop(appIsRunning:mainRunLoopIsRunning:)`` へ、本物の状態を渡したもの。
    /// ``announce()`` と、毎フレームの ``advanced(runningFor:)`` が同じ判定を使う。
    static var drivesRunLoopNow: Bool {
        shouldDriveRunLoop(
            appIsRunning: NSApplication.shared.isRunning, mainRunLoopIsRunning: mainRunLoopIsRunning)
    }

    /// main の run loop がいま走っているか (回している人が誰であれ)。
    ///
    /// 走っていれば現在のモードの名前が返る。**こちらが回している最中には読まない** (``announce()`` の
    /// 待ちの中・``pump()`` の中で読むと、自分が回しているのを「別の誰か」と取り違える)。読むのは
    /// 回す前だけである。
    static var mainRunLoopIsRunning: Bool {
        CFRunLoopCopyCurrentMode(CFRunLoopGetMain()) != nil
    }

    /// 名乗りの中身を組み立てる係。**ここも AppKit を触らない。**
    struct Description: Equatable {
        /// メニューの見出し。スケッチの題名 (``SketchSettings/title``)。
        var title: String
        /// 素性の行。どのプロセスなのかを、落とすかどうかの判断に足るだけ並べる。
        var identity: String
        /// 出所の行。どの作業ディレクトリから起動されたか。
        var origin: String
        /// 絵を渡している相手の行。**渡していなければ `nil`** で、メニューに出さない (#3921)。
        var receivers: String? = nil
    }

    /// 絵を渡している相手の行を組む。相手が居なければ `nil`。
    static func receiversLine(_ names: [String]) -> String? {
        names.isEmpty ? nil : "Frames to \(names.joined(separator: ", "))"
    }

    /// 経過を「1:23:45」「12:34」の形にする。
    ///
    /// **時間まで出す。** #454 で問題になったのは 1.5〜2.5 時間ぶん残っていたもので、
    /// 分だけで表すと 3 桁になって読みにくい。
    static func elapsedText(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        let (hours, minutes, remainder) = (total / 3600, (total % 3600) / 60, total % 60)
        guard hours > 0 else { return String(format: "%d:%02d", minutes, remainder) }
        return String(format: "%d:%02d:%02d", hours, minutes, remainder)
    }

    /// メニューに並べる文言を組む。
    ///
    /// - Parameters:
    ///   - title: スケッチの題名。
    ///   - executable: 実行ファイル名。**題名だけでは見分けが付かない**ので添える —
    ///     既定の題名は全スケッチ共通の `mokume` で、#454 で並んでいたのは同じ
    ///     `evidence` が 4 本だった。
    ///   - pid: プロセス番号。落とすと決めた人がそのまま `kill` に渡せる。
    ///     `scripts/orphan-processes.sh` が出すものと同じ数字である。
    ///   - directory: 作業ディレクトリ。どの worktree のものかがここに出る。
    ///   - home: 畳む対象のホームディレクトリ。
    ///   - elapsed: 走り続けている時間 (秒)。
    static func describe(
        title: String, executable: String, pid: Int32, directory: String, home: String,
        elapsed: Double
    ) -> Description {
        Description(
            title: title.isEmpty ? executable : title,
            identity: "\(executable) · PID \(pid) · up \(elapsedText(elapsed))",
            origin: shorten(directory, home: home))
    }

    /// 出所の行が長くなりすぎないよう畳む。
    ///
    /// **メニューの幅は一番長い行が決める。** worktree の置き場は深いことがあり、素で出すと
    /// メニューが画面の端まで伸びて、肝心のプレビューが押しやられる (実測)。
    ///
    /// 畳み方は 2 段。ホームを `~` にし、それでも長ければ**末尾を残す** — どの worktree かは
    /// 末尾に出るので、頭から削るほうが情報が残る。
    static func shorten(_ path: String, home: String, limit: Int = 44) -> String {
        var text = path
        if !home.isEmpty, text == home || text.hasPrefix(home + "/") {
            text = "~" + text.dropFirst(home.count)
        }
        guard text.count > limit else { return text }
        return "…" + text.suffix(limit - 1)
    }

    /// 名乗りの中身を引く先。**弱く持つ** — 名乗りはランタイムに所有されているので、
    /// 強く持ち返すと輪になる。
    private weak var source: SketchRuntime?

    /// メニューバーに出したもの。名乗る前は `nil`。
    private var item: NSStatusItem?
    /// メニューの出来事を受ける先。AppKit は delegate を弱く参照するので、寿命をここで持つ。
    private var menuDelegate: SketchPresenceMenu?
    /// プレビューを出している面。開いている間だけ入る。
    private var previewView: NSImageView?
    /// 素性の行。経過時間を書き替えるために持つ。
    private var identityItem: NSMenuItem?
    /// メニューが開いている間だけ回る駆動源。
    private var liveTimer: Timer?

    /// プレビューを描き替える間隔 (秒)。
    ///
    /// **絵のフレームレートには合わせない。** ここは「動いていることが分かる」ためのもので、
    /// 上げるほど絵を取り出す費用 (読み戻しと縮小) を毎回払う。30 fps で足りる。
    private static let liveInterval: Double = 1.0 / 30

    /// 名乗っているか。
    var isAnnounced: Bool { item != nil }

    /// 絵を渡している相手 (受け手が名乗った名前)。**空でなければ、猶予を待たずに次のフレームで名乗る** (#3921)。
    /// 開いているメニューにも、すぐ反映する。
    var receivers: [String] = [] {
        didSet {
            if let menu = item?.menu { refresh(menu) }
        }
    }

    init(source: SketchRuntime) {
        self.source = source
    }

    /// フレームが 1 つ進んだことを伝える。**毎フレーム呼ばれる。**
    ///
    /// - Parameter elapsed: 最初のフレームからの経過 (秒)。
    func advanced(runningFor elapsed: Double) {
        // **二度名乗らないのはこの `guard` だけが守っている。** 印が毎フレーム増えるのが
        // 破れたときの姿である。検査では覆えない — 覆うには実際に名乗らせるしかなく、
        // 走らせるたびにメニューバーへ物が増える
        guard isAnnounced else {
            if Self.shouldAnnounce(runningFor: elapsed, connected: !receivers.isEmpty) { announce() }
            return
        }
        // 出た後は撫でるだけ。**回す人が別に居るなら触らない** (AppKit の event loop への再入)
        // **回す人が別に居るかは、毎回その場で読む** (``drivesRunLoopNow``)。名乗った時点の答えを覚えて
        // おくと、あとから main の run loop を別の誰かが回し始めたとき (名乗った後で async の最上段へ
        // 入る使い手など) に、古い答えで汲み出して `exit(0)` になる (#3120)
        guard Self.drivesRunLoopNow else { return }
        pump()
    }

    /// 溜まった出来事を 1 回ぶん捌く。
    ///
    /// **run loop を回すだけでは足りない。** 名乗りは出るが**押せない** — アプリに届いた
    /// マウスの出来事を取り出すのは `NSApplication.run()` の中の
    /// `nextEvent(matching:until:inMode:dequeue:)` であって run loop ではないので、
    /// `run()` を通らないこの経路では誰も取り出さない (実測: クリックしても何も起きなかった)。
    /// だから**自分で取り出して送る**。
    ///
    /// `until: nil` は「無ければすぐ返る」なので、待ちは 1 度も入らない。メニューが開けば
    /// `sendEvent` の中で AppKit が自前の追跡ループへ入り、閉じるまで戻らない — その間
    /// フレームは進まないが、見ている人が開けている間だけである。
    ///
    /// ## ここから走っているスケッチへ戻ってくる
    ///
    /// **`sendEvent` は返らないことがある**、というのが上の段落だが、返らない間に何も
    /// 起きないわけではない。メニューが開くと ``liveTimer`` が回り始め、プレビューを
    /// 動かすために**走っているスケッチのフレームを進めさせる**
    /// (`SketchRuntime.advanceForPresence()`)。つまりこの 1 行は、**AppKit の追跡ループを
    /// 挟んで自分を呼んだ側へ戻る**経路を開いている。
    ///
    /// 二重に進めないようにしているのは向こう側の 2 つで、こちらには何も無い:
    ///
    /// | 守り | 何を止めるか |
    /// | --- | --- |
    /// | `SketchRuntime.isAdvancingFrame` | フレームを描いている最中に入れ子で描き始めるのを止める |
    /// | `SketchRuntime.presenceStallThreshold` | ウィンドウの駆動源が進め続けているとき (`.common` モードなので追跡ループ中も止まらない) に、こちらが二重に進めるのを止める |
    ///
    /// **契約がこちらに書かれていなかった** ([#960](https://github.com/mokume-metal/mokume/issues/960) の 6)。
    /// 危ないのはこの行で、守っているのは別ファイルの 2 つの目印である — 片方を「使われて
    /// いない」と読んで外すと、**メニューを開けている間だけ絵が倍の速さで動く**。
    private func pump() {
        let app = NSApplication.shared
        while let event = app.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true)
        {
            app.sendEvent(event)
        }
        // 描き直し (CA のトランザクション) はこちらで進む
        CFRunLoopRunInMode(.defaultMode, 0, true)
    }

    /// 名乗る前に、活動の方針を `.accessory` へ上げるべきか。
    ///
    /// **方針を誰かが決めたと分かっていれば、読んだ方針によらず触れない。** `activationPolicy()` はプロセスの外
    /// (LaunchServices) の状態で、負荷の高い機械では、据えた値によらず数 ms だけ `.prohibited` と読める。それを信じて据えると、
    /// `.regular` のスケッチが `.accessory` へ下がったまま Dock から消える。分かるのは次の 2 つで、どちらもプロセスの中の値
    /// なので揺れない:
    ///
    /// - `NSApp` が走っている (`isRunning`)。方針は走らせた側 (``SketchApplication/run()`` かホストのアプリ) が決める
    /// - ``SketchApplication/run()`` が方針を据えた。`NSApp.stop` で戻った後も、据えた方針は残る
    ///
    /// どちらでもなければ、読んだ方針に従う (バンドルを持たない実行ファイルの既定は `.prohibited`)。**`NSApp` を走らせずに
    /// 自分で方針を据えたプログラムは見分けられない** — 揺れた瞬間に名乗れば、ここが上書きする。
    ///
    /// - Parameters:
    ///   - appIsRunning: `NSApp` が走っているか。
    ///   - setByRun: ``SketchApplication/run()`` が方針を据えたか。
    ///   - policy: 読んだ方針。
    static func raisesPolicy(
        appIsRunning: Bool, setByRun: Bool, policy: NSApplication.ActivationPolicy
    ) -> Bool {
        !appIsRunning && !setByRun && policy == .prohibited
    }

    /// メニューバーへ出す。
    private func announce() {
        let app = NSApplication.shared
        if Self.raisesPolicy(
            appIsRunning: app.isRunning, setByRun: SketchApplication.hasSetActivationPolicy,
            policy: app.activationPolicy())
        {
            _ = app.setActivationPolicy(.accessory)
        }
        // **`finishLaunching()` は呼ばない。** 名乗りに要らないことを実測で確かめてある。
        // ウィンドウ経路では AppKit が既に呼んでおり、二度目は
        // `applicationDidFinishLaunching` をもう一度流してウィンドウを 2 枚開かせうる
        //
        // **回す人が別に居るかは、名乗る前に読む** (``mainRunLoopIsRunning``)。ウィンドウを開かず async main の
        // 上で直に回す形では、`nextEvent` で出来事を汲み出さない (#3120)
        let drivesRunLoop = Self.drivesRunLoopNow

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = Self.mark()
        let menu = NSMenu()
        let delegate = SketchPresenceMenu(presence: self)
        menu.delegate = delegate
        item.menu = menu
        self.item = item
        self.menuDelegate = delegate
        refresh(menu)

        guard drivesRunLoop else { return }
        // **出るまで回す。** 0 秒の pump では永久に出ないので、ここだけは待つ。
        // 実測 39〜42 ms (初回のみ 517 ms) なので、上限は余裕を見て 1 秒
        //
        // 上限は眠っている間は進まない時計 (`DispatchTime`) で測る — 壁時計だと、待っている
        // 最中に眠ると起きた瞬間に上限を越えて、印が出る前に回すのをやめる (#1940)
        let deadline = DispatchTime.now() + 1
        while DispatchTime.now() < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.002, false)
            if item.button?.window?.occlusionState.contains(.visible) == true { break }
        }
    }

    /// メニューの中身を組み直す。**開かれるたびに呼ばれる。**
    fileprivate func refresh(_ menu: NSMenu) {
        menu.removeAllItems()
        previewView = nil
        identityItem = nil
        // **AppKit の自動判定を切る。** 既定では「動作を持たない項目」を勝手に無効にして
        // 沈ませるので、読ませたい題名まで薄くなる。有効・無効はこちらで決める
        menu.autoenablesItems = false
        guard let source else { return }
        let description = describe(source)

        // 題名だけ濃く出す。**最初に読ませたいのがこれ**で、残りは判断のための添え物である
        menu.addItem(Self.label(description.title, prominent: true))
        menu.addItem(.separator())
        let identity = Self.label(description.identity, prominent: false)
        menu.addItem(identity)
        menu.addItem(Self.label(description.origin, prominent: false))
        if let receivers = description.receivers { menu.addItem(Self.label(receivers, prominent: false)) }
        identityItem = identity
        // **落とす項目は置かない。** 片付けるかどうかは人が決める、が #454 / #473 の
        // どちらでも範囲の外に置かれた線である (ADR-0008)

        // **文字を並べ終えてから幅を訊く。** メニューの幅は一番長い行が決めるので、
        // 先に組めば `size` がその幅を答える — 余白の取り方を推測して書かずに済む。
        // 絵をその幅ちょうどで作れば、右に余りの出ないプレビューになる
        let width = menu.size.width
        guard let preview = previewItem(source, width: width) else { return }
        menu.insertItem(preview, at: 1)
    }

    /// いま出すべき文言。**題名は組み立てで読んだ設定から採る** (``SketchRuntime/settings``)。型の設定を読み直すと、
    /// 計算型の設定ではウィンドウと別の題名になりうる (#4182)。
    func describe(_ source: SketchRuntime) -> Description {
        var description = Self.describe(
            title: source.settings.title,
            executable: (CommandLine.arguments.first as NSString?)?.lastPathComponent
                ?? ProcessInfo.processInfo.processName,
            pid: ProcessInfo.processInfo.processIdentifier,
            directory: FileManager.default.currentDirectoryPath,
            home: NSHomeDirectory(),
            elapsed: source.presenceElapsed)
        description.receivers = Self.receiversLine(receivers)
        return description
    }

    // MARK: - 開いている間、絵を動かす

    /// メニューが開いた。**プレビューを動かし始める。**
    ///
    /// 開くと `NSApp.sendEvent` の中で AppKit が自前の追跡ループへ入り、閉じるまで戻らない
    /// — ウィンドウを開かない経路ではその `sendEvent` が ``pump()`` の中、つまり `advance()` の
    /// 途中にあるので、**放っておくとプレビューはそこで止まった 1 枚になる**。
    ///
    /// だから追跡ループの中でも回る駆動源を置く。`.common` に登録するのが肝で、既定の
    /// `.default` だけでは追跡中に 1 度も呼ばれない。
    fileprivate func menuOpened() {
        liveTimer?.invalidate()
        let timer = Timer(timeInterval: Self.liveInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        liveTimer = timer
    }

    /// メニューが閉じた。**駆動源を畳む。**
    ///
    /// 畳まないと、閉じた後もフレームを取り出し続ける (見えない絵のために毎秒 30 回)。
    fileprivate func menuClosed() {
        liveTimer?.invalidate()
        liveTimer = nil
        previewView = nil
        identityItem = nil
    }

    /// 開いている間の 1 拍。絵と経過を新しくする。
    private func tick() {
        guard let source else { return }
        // 誰も進めていなければ、ここが進める (ウィンドウを開かない経路)。進んでいれば何もしない
        source.advanceForPresence()

        if let previewView {
            let size = previewView.frame.size
            if let image = source.presencePreview(maxWidth: Self.previewPixels(for: size.width)),
                let cgImage = Self.makeCGImage(image)
            {
                previewView.image = NSImage(cgImage: cgImage, size: size)
            }
        }
        // 経過も止めない。**プレビューだけ動いて数字が固まっている**のは、見ている人には
        // どちらが本当なのか分からない
        if let identityItem {
            identityItem.attributedTitle = Self.attributed(
                describe(source).identity, prominent: false)
        }
    }

    /// 読ませるだけの行。**動作を持たない**ので、押しても何も起きない。
    private static func label(_ text: String, prominent: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = prominent
        item.attributedTitle = attributed(text, prominent: prominent)
        return item
    }

    /// 行の書き方。濃く出すものと添え物で、大きさも色も変える。
    private static func attributed(_ text: String, prominent: Bool) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(
                    ofSize: prominent ? NSFont.systemFontSize : NSFont.smallSystemFontSize,
                    weight: prominent ? .semibold : .regular),
                .foregroundColor: prominent ? NSColor.labelColor : NSColor.secondaryLabelColor,
            ])
    }

    /// いま描いている絵。**これが「どのウィンドウが誰のものか」に最も直接答える。**
    ///
    /// 幅はメニューに合わせて渡され、高さは絵の縦横比から出す。**絵の側の大きさに
    /// 合わせない** — スケッチごとに絵の大きさが違うので、合わせるとメニューの幅が
    /// スケッチごとに変わってしまう。
    private func previewItem(_ source: SketchRuntime, width: CGFloat) -> NSMenuItem? {
        guard width > 0,
            let image = source.presencePreview(maxWidth: Self.previewPixels(for: width)),
            let cgImage = Self.makeCGImage(image)
        else { return nil }
        let height = (width * CGFloat(image.height) / CGFloat(image.width)).rounded()
        let view = NSImageView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.imageScaling = .scaleAxesIndependently
        view.image = NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
        previewView = view
        let item = NSMenuItem()
        item.view = view
        return item
    }

    /// 幅 (点) に対して、絵を何画素で貰うか。
    ///
    /// **点ではなく画素で頼む。** Retina では 1 点が 2 画素なので、点のまま貰うと
    /// メニューの中で 2 倍に引き伸ばされてぼやける。
    private static func previewPixels(for width: CGFloat) -> Int {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        return Int((width * scale).rounded())
    }

    /// 表示できる形の絵を `CGImage` にする。
    ///
    /// ``DisplayImage`` は出力段を通った後の 8 bit・アルファ非乗算 (straight)・行優先で、
    /// これは `CGImage` がそのまま受け取れる形である。**画素の計算は 1 つも要らない。**
    /// 原色は Display P3 なので ([ADR-0011] 決定 6)、``DisplayImage`` の色空間を名乗る。
    /// DeviceRGB と名乗ると、P3 ではない画面で彩度がずれる (#3683)。
    ///
    /// 検査が直に突くため、`private` にしていない。
    ///
    /// [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
    static func makeCGImage(_ image: DisplayImage) -> CGImage? {
        guard image.width > 0, image.height > 0,
            let provider = CGDataProvider(data: Data(image.bytes) as CFData)
        else { return nil }
        return CGImage(
            width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: image.width * 4, space: DisplayImage.colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// メニューバーに出す印。
    ///
    /// **コードで描く。** 画像はこのリポジトリにコミットできず (`no-binaries`)、SF Symbols の
    /// 汎用の記号では「mokume のものだ」と分からない。木目 (入れ子の弧) をその場で引く。
    ///
    /// テンプレート画像にすると、メニューバーの明暗にも選択状態にも AppKit が自動で
    /// 追随させる — 明るい壁紙と暗い壁紙で 2 枚用意する話が消える。
    private static func mark() -> NSImage {
        let side: CGFloat = 18
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            NSColor.black.setStroke()
            // 木目: 中心を左へ寄せた弧を入れ子に引く。年輪が片側へ寄って見える。
            // **弧ごとに新しい経路にする** — 1 本に継ぐと、弧と弧の間が線で繋がる
            for index in 0..<4 {
                let path = NSBezierPath()
                path.appendArc(
                    withCenter: NSPoint(x: side / 2 - 4, y: side / 2),
                    radius: 3 + CGFloat(index) * 2.3, startAngle: -66, endAngle: 66)
                path.lineWidth = 1.4
                path.lineCapStyle = .round
                path.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// メニューバーから取り下げる。
    ///
    /// **解放するだけでは消えない** (実測。ステータスバーが持ち続ける)。取り下げは
    /// `removeStatusItem(_:)` を呼ぶことでしか起きない。
    func withdraw() {
        menuClosed()
        guard let item else { return }
        NSStatusBar.system.removeStatusItem(item)
        self.item = nil
        self.menuDelegate = nil
    }

    /// ランタイムが畳まれたら名乗りも下ろす。
    ///
    /// **プロセスが終われば OS が片付ける**ので、普段はここへ来ない。効くのは 1 つの
    /// プロセスがランタイムを次々に作る形 (`Sketches/main.swift --render` が 10 本作る) で、
    /// 下ろさないと終わったスケッチの印がメニューバーに溜まっていく。
    isolated deinit {
        withdraw()
    }
}

// MARK: - メニューの出来事を受ける

/// 名乗りのメニューが開かれたことを受けて、中身を組み直す。
///
/// **``SketchPresence`` に直接 `NSMenuDelegate` を持たせない。** 準拠すると `menuNeedsUpdate`
/// が型の面に並ぶ — 呼ぶのは AppKit であって誰も呼ばないのに、呼んでよい顔で載る
/// ([ADR-0020] 決定 6)。``SketchApplicationDelegate`` を分けてあるのと同じ理由である。
///
/// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
@MainActor
final class SketchPresenceMenu: NSObject, NSMenuDelegate {
    private unowned let presence: SketchPresence

    init(presence: SketchPresence) {
        self.presence = presence
        super.init()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        presence.refresh(menu)
    }

    func menuWillOpen(_ menu: NSMenu) {
        presence.menuOpened()
    }

    func menuDidClose(_ menu: NSMenu) {
        presence.menuClosed()
    }
}
