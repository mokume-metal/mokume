// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeDiagnostics

// 走っているスケッチへ差込口を足す・外す。**説明文の正本はこちら** ([ADR-0020] 決定 4)。
//
// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
extension SketchPart {

    /// ``Inlet`` を、走っているスケッチへ追加する。
    ///
    /// **呼べば使える機能を作るための API である** ([ADR-0042] 決定 2)。カメラのような機能は、
    /// 利用者に ``Sketch/plugins`` へ書かせず、機能を作る関数の中でこれを呼ぶ。外のパッケージも、その関数の中で
    /// これを呼べば同じ形を作れる — 呼べば入る手軽さは、組み込みだけのものではない (違いは下の段落)。
    ///
    /// ```swift
    /// final class Ticker: Inlet {
    ///     private(set) var count = 0
    ///     func supply() { count += 1 }
    /// }
    ///
    /// final class Counting: Sketch {
    ///     let ticker = Ticker()
    ///     func setup() { attach(ticker) }
    ///     func draw() { text("\(ticker.count)", 20, 40) }
    /// }
    /// ```
    ///
    /// 機能を作る側は、同じ呼び出しを機能を作る関数の中に置く。**返す `false` を捨てない** — 走っている実行の外から
    /// 呼ばれると追加されず、捨てた関数は生きていない Inlet を何も通知せずに返す。追加できたかを見て、できなければ機能を作る関数が
    /// 自分の名前で拒否する。このリポジトリのパッケージの機能を作る関数は、確かめて追加するまでを 1 回で行う内部の関数を通り、
    /// 素の `attach` を呼ばない (#2794)。その関数 (走っていない所で型付きの失敗を投げ、呼ばれた関数の名前で
    /// 通知する) は、外のパッケージには見えない ([ADR-0042] 決定 3)。
    ///
    /// - 呼んだ時点で ``Inlet/open()`` する。投げたら診断に出して `false` を返す
    ///   ([ADR-0024] 決定 7)
    /// - `setup()` や入力のコールバックの中で足せば、そのフレームの `draw()` の前から
    ///   ``Inlet/supply()`` が呼ばれる。`draw()` の中で足せば、次のフレームから
    /// - 同じものを 2 度追加しても 1 つのまま (開き直さない)
    /// - ``detach(_:)-(Inlet)`` で外した Inlet を追加し直せば、``Inlet/open()`` がもう 1 度呼ばれて、また ``Inlet/supply()`` が
    ///   呼ばれる (Inlet は ``Inlet/close()`` を最後と思い込まない規約である)
    /// - ``Inlet/supply()`` の中から要求したときは、その巡回が終わってから開いて追加する
    ///   (戻り値は `true`。開けなければ診断に出る)
    /// - ``Sketch/plugins`` で宣言したものと同じ並びに入る。閉じるのは ``detach(_:)-(Inlet)`` か、
    ///   スケッチの終わり
    ///
    /// 下の例は、呼ばれた回数を数える Inlet を 3 つ追加し、数を棒の長さにしている。上の 2 つは
    /// `setup()` で追加し (中の 1 つは 2 度追加する)、下の 1 つは 30 フレーム目の `draw()` で追加する。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let early = Ticker()
    ///     let twice = Ticker()
    ///     let late = Ticker()
    ///
    ///     func setup() {
    ///         attach(early)
    ///         attach(twice)
    ///         attach(twice)
    ///     }
    ///
    ///     func draw() {
    ///         if frameCount == 30 { attach(late) }
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         rect(20, 20, early.count * 6, 30)
    ///         fill(89, 166, 242)
    ///         rect(20, 60, twice.count * 6, 30)
    ///         fill(242, 217, 89)
    ///         rect(20, 100, late.count * 6, 30)
    ///     }
    ///
    ///     final class Ticker: Inlet {
    ///         private(set) var count = 0
    ///         func supply() { count += 1 }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 上から橙・水色・黄色の棒。橙と水色は同じ速さで伸びて最後まで同じ長さのままで、2 度足した水色も速くならない。黄色は 30 フレーム目に足された後、次のフレームから遅れて伸び始める | size=400x150 frames=60 -->
    ///     ![上から橙・水色・黄色の棒。橙と水色は同じ速さで伸びて最後まで同じ長さのままで、2 度足した水色も速くならない。黄色は 30 フレーム目に足された後、次のフレームから遅れて伸び始める](https://i.gyazo.com/42a568b99fd062dbb0370d220886ecb4.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// `setup()`・`draw()`・入力のコールバックの外 (中で生成した `Task` を含む) からは
    /// 要求できない。要求しても追加せずに診断に出し、`false` を返す。
    ///
    /// - Returns: 並びに居るか。
    ///
    /// [ADR-0024]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0024-extension-seams.md
    /// [ADR-0042]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0042-camera-and-audio-standard.md
    // shot: 1 snippet=5e96e124 image=bbde8c211323d361
    @discardableResult
    public func attach(_ inlet: any Inlet) -> Bool {
        guard let runtime = activeRun(for: .act) else {
            OutsideRun.log.warn(.attach)
            return false
        }
        return runtime.attach(inlet)
    }

    /// ``Outlet`` を、走っているスケッチへ追加する。
    ///
    /// 決まりは ``attach(_:)-(Inlet)`` と同じ。**受け取るのは、追加したフレームから後に描いた
    /// 絵だけである** — 追加する前に描かれた絵は渡さない。
    ///
    /// 下の例は、受け取ったフレームの番号を記録する Outlet を 20 フレーム目に追加し、描いたフレーム
    /// (上の列) と Outlet が受け取ったフレーム (下の列) を、番号の位置に 1 本ずつ並べている。
    /// Outlet が絵を受け取るのはそのフレームを描き終えた後なので、`draw()` から見ると下の列は
    /// 上の列より遅れて伸びる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let tape = Tape()
    ///
    ///     func draw() {
    ///         if frameCount == 20 { attach(tape) }
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(90)
    ///         for frame in 1...frameCount { rect(14 + frame * 6, 30, 4, 30) }
    ///         fill(242, 115, 64)
    ///         for frame in tape.frames { rect(14 + frame * 6, 80, 4, 30) }
    ///     }
    ///
    ///     final class Tape: Outlet {
    ///         private(set) var frames: [Int] = []
    ///         func receive(_ frame: OutputFrame) { frames.append(frame.frame) }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の目盛りは描いたフレーム、橙色の目盛りは出口が受け取ったフレームで、同じ番号は同じ横の位置に並ぶ。橙は 20 フレーム目の位置から始まって左が空いたままになり、灰色より少し遅れて伸びる | size=400x150 frames=60 -->
    ///     ![灰色の目盛りは描いたフレーム、橙色の目盛りは出口が受け取ったフレームで、同じ番号は同じ横の位置に並ぶ。橙は 20 フレーム目の位置から始まって左が空いたままになり、灰色より少し遅れて伸びる](https://i.gyazo.com/a33bf44b12d9a99320d04c68b2e5a143.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Returns: 並びに居るか。
    // shot: 1 snippet=88bc7e3f image=3a7dad9f71b54a6e
    @discardableResult
    public func attach(_ outlet: any Outlet) -> Bool {
        guard let runtime = activeRun(for: .act) else {
            OutsideRun.log.warn(.attach)
            return false
        }
        return runtime.attach(outlet)
    }

    /// ``Inlet`` を外して閉じる。
    ///
    /// ``Inlet/close()`` を 1 度だけ呼び、以後 ``Inlet/supply()`` は呼ばれない。外した Inlet は
    /// ``attach(_:)-(Inlet)`` で追加し直せ、追加し直せば ``Inlet/open()`` がもう 1 度呼ばれる。並びに
    /// 居なければ何もしない。``Inlet/supply()`` の中から要求したときは、その巡回が終わって
    /// から外す。
    ///
    /// **走っている実行の中で生成した `Task` の続きからも外せる** (`Task.detached` からも)。追加した実行を
    /// 取り付けのときに記録してあるので、実行が走っている間は、呼んだ場所によらず外れる。`setup()`・`draw()`・
    /// 入力のコールバックの外でも効くのは、**追加した実行が走っている間だけ**である。追加していない Inlet と、
    /// スケッチが終わった後 (終わりの処理が既に閉じている) は何もせず、そのことを診断に出す。
    ///
    /// 下の例は、呼ばれた回数を数える Inlet を `setup()` で追加し、30 フレーム目の `draw()` で
    /// 外している。上の灰色の棒はフレームの数、下の棒は Inlet が数えた回数で、閉じた Inlet は
    /// 色を変える。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let ticker = Ticker()
    ///
    ///     func setup() {
    ///         attach(ticker)
    ///     }
    ///
    ///     func draw() {
    ///         if frameCount == 30 { detach(ticker) }
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(90)
    ///         rect(20, 30, frameCount * 6, 30)
    ///         if ticker.isClosed { fill(89, 166, 242) } else { fill(242, 115, 64) }
    ///         rect(20, 80, ticker.count * 6, 30)
    ///     }
    ///
    ///     final class Ticker: Inlet {
    ///         private(set) var count = 0
    ///         private(set) var isClosed = false
    ///         func supply() { count += 1 }
    ///         func open() { isClosed = false }
    ///         func close() { isClosed = true }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 上の灰色の棒は最後まで伸び続ける。下の橙色の棒は同じ速さで伸びるが、30 フレーム目で外されるとそこで止まり、閉じたので水色に変わる | size=400x150 frames=60 -->
    ///     ![上の灰色の棒は最後まで伸び続ける。下の橙色の棒は同じ速さで伸びるが、30 フレーム目で外されるとそこで止まり、閉じたので水色に変わる](https://i.gyazo.com/f30714e3f641c3797bab6ae218c67192.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=56e84096 image=1c14820de6c5582f
    public func detach(_ inlet: any Inlet) {
        guard let runtime = activeRun(for: .release(inlet)) else {
            return OutsideRun.log.warn(.detach)
        }
        runtime.detach(inlet)
    }

    /// ``Outlet`` を外して閉じる。決まりは ``detach(_:)-(Inlet)`` と同じ。
    ///
    /// 下の例は、受け取ったフレームの番号を記録する Outlet を `setup()` で追加し、40 フレーム目の
    /// `draw()` で外している。上の列は描いたフレーム、下の列は Outlet が受け取ったフレームで、
    /// 閉じた Outlet は色を変える。
    ///
    /// **外す直前に描き終えた絵は、外す Outlet に渡してから閉じる。** Outlet へは、描き終えた絵が 1 枚遅れて
    /// 渡る (次のフレームの終わりか、スケッチの終わりで届く) ので、そのまま閉じると最後の 1 枚が
    /// 届かない。下の例で 40 フレーム目に外すと、Outlet は 39 フレーム目までを受け取ってから閉じる
    /// (連番を書き出す Outlet なら、最後の 1 枚が欠けない)。渡すのは外す Outlet だけで、ほかの Outlet は今までどおり
    /// 次のフレームの終わりで同じ絵を受け取る。追加したフレームより前に描いた絵は、外すときにも渡さない
    /// (``attach(_:)-(Outlet)``)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let tape = Tape()
    ///
    ///     func setup() {
    ///         attach(tape)
    ///     }
    ///
    ///     func draw() {
    ///         if frameCount == 40 { detach(tape) }
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(90)
    ///         for frame in 1...frameCount { rect(14 + frame * 6, 30, 4, 30) }
    ///         if tape.isClosed { fill(89, 166, 242) } else { fill(242, 115, 64) }
    ///         for frame in tape.frames { rect(14 + frame * 6, 80, 4, 30) }
    ///     }
    ///
    ///     final class Tape: Outlet {
    ///         private(set) var frames: [Int] = []
    ///         private(set) var isClosed = false
    ///         func receive(_ frame: OutputFrame) { frames.append(frame.frame) }
    ///         func open() { isClosed = false }
    ///         func close() { isClosed = true }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 上の灰色の目盛りは最後まで増え続ける。下の橙色の目盛りは少し遅れて増えるが、40 フレーム目で外されると増えなくなり、閉じたので水色に変わる | size=400x150 frames=60 -->
    ///     ![上の灰色の目盛りは最後まで増え続ける。下の橙色の目盛りは少し遅れて増えるが、40 フレーム目で外されると増えなくなり、閉じたので水色に変わる](https://i.gyazo.com/cba7e7599b00ba48938f1d828fa20631.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=463f1630 image=77ec5b6d6615e7e8
    public func detach(_ outlet: any Outlet) {
        guard let runtime = activeRun(for: .release(outlet)) else {
            return OutsideRun.log.warn(.detach)
        }
        runtime.detach(outlet)
    }
}

// 外のモジュールの作る口 (MokumeAudio・MokumeNetwork の `loadSound`・`createTCPServer` など) が使う入口 ([#2740])。
//
// **呼んだ口の名前で言う。** 公開の ``SketchPart/attach(_:)-(Inlet)`` を素で呼ぶと、足せない所での警告が
// 利用者の呼んでいない `attach()` を名乗り、投げる口も黙って生きていないものを返す。
//
// [#2740]: https://github.com/mokume-metal/mokume/issues/2740
extension SketchPart {
    /// 走っている実行へ入り口を足せる所から呼ばれたかを確かめる (投げる作る口)。足せなければ、`call` の名前で
    /// 1 度だけ警告して `notRunning(call:)` を投げる (文面は ``OutsideRun/notAttachedNotice(_:)``)。
    ///
    /// ファイルを読む・ポートを開く前に呼ぶ。**作る口が直に呼ぶのではなく、確かめて足すまでを 1 回で行う
    /// ``attached(_:calledAs:making:)``・``attachedOnSurface(_:calledAs:making:)`` が呼ぶ** (確かめと足すを分けると、足した結果の `false` を捨てる古い形を写す・#2794)。
    /// #2683 の ``requireSurface(_:calledAs:)`` と同じ形で、理由が面でないことだけが違う。
    ///
    /// - Returns: 足す先の実行。**道具は、確かめで引いたこの実行へそのまま足す** — 足す所で実行を引き直すと、確かめと
    ///   足す所の引き方がずれたときに、確かめは通って足せない入り口を返す (#4229)。
    @discardableResult
    package func requireAttachable<Failure: NotRunningFailure>(
        _ failure: Failure.Type, calledAs call: String
    ) throws(Failure) -> SketchRuntime {
        guard let runtime = activeRun(for: .attach) else {
            // 投げるだけでは `try?` で受けた側に何も残らないので、口ごとに 1 度言う
            OutsideRun.log.warn(call, .thrownUnattached)
            throw Failure.notRunning(call: call)
        }
        return runtime
    }

    /// **確かめて、作って、足すまでを 1 回で行う** (投げる作る口・[#2794])。足せなければ、作る前に ``requireAttachable(_:calledAs:)`` と
    /// 同じく `call` の名前で 1 度だけ警告して `notRunning(call:)` を投げる。足せる所なら `make` で入り口を作り、足して返す。
    ///
    /// **作る口は、公開の ``attach(_:)-(Inlet)`` を素で呼ばず、これを通る。** 素の `attach` は足せなかったとき
    /// (`false`) を返すだけで、呼ぶ側が捨てると黙って生きていない入り口を返す。確かめるのと足すのが 2 回の呼びに
    /// 分かれると、新しい口が古い形を写す (#2297・#2295)。写しは `scripts/check-attach-result.py` が `ci-static` で赤くする。
    ///
    /// 足した結果の `false` は、ここで 1 か所だけ捨てる (`attachAfterCheck(_:to:)`)。`false` になるのは、閉じた後で断られたとき
    /// (入り口の `state` は変わらず、診断に 1 行だけ出る) と、`open()` が投げたとき (入り口の `state` が言う。ポートが
    /// 使用中なら `unavailable` など) で、どちらも作る口は作ったものをそのまま返す。
    ///
    /// - Parameters:
    ///   - failure: 投げる型。呼ぶ口の `throws` の型を渡す。
    ///   - call: エラーと警告に載せる口の名前。呼ぶ側の `#function` が入る。
    ///   - make: 入り口を作る。ファイルを読む・ポートを開く仕事は、確かめた後のここに置く。
    ///
    /// [#2794]: https://github.com/mokume-metal/mokume/issues/2794
    package func attached<Failure: NotRunningFailure, Part: Inlet>(
        _ failure: Failure.Type, calledAs call: String, making make: () throws(Failure) -> Part
    ) throws(Failure) -> Part {
        let runtime = try requireAttachable(failure, calledAs: call)
        return attachAfterCheck(try make(), to: runtime)
    }

    /// ``attached(_:calledAs:making:)`` の、**待って返す口** (``SketchPart/requestSound(_:)``・[#3398]) の版。
    ///
    /// 待って返す口は、走っている実行の中で起こした `Task` の続きから呼ばれる。そこでは ``runningSketch`` が外れているので、
    /// 素の ``attached(_:calledAs:making:)`` は断る。代わりに、`Task` へ持ち越した受付 (``AttachRequests``・
    /// ``LaunchingSketch``) へ足すことを頼み、**実行がフレームの頭で足し終えてから**返る。足す者は実行で、
    /// `Task` から直に足さない ([ADR-0010])。
    ///
    /// 順は ``attached(_:calledAs:making:)`` と同じ。**頼める所かを `make` の前に確かめ** (頼めなければ、作る前に
    /// `call` の名前で 1 度だけ警告して `notRunning(call:)` を投げる。`Task.detached`・`init`・後片付けの後)、`make` で
    /// 作り、足してもらう。待っている最中に実行が終われば、作ったものは足されないので同じく投げる (足された後、`Task` に番が回る前に畳まれたときも同じ)。足した結果の
    /// `false` は実行が 1 か所 (`serveAttachRequests()`) で捨てる。
    ///
    /// **`make` は呼んだ `Task` の上 (main actor) で走る。** ファイルを読むなど重い仕事は、`make` の中で
    /// `Task.detached` へ出し、入り口を作る所だけを main actor に戻す。
    ///
    /// [#3398]: https://github.com/mokume-metal/mokume/issues/3398
    /// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
    package func attachedWaiting<Failure: NotRunningFailure, Part: Inlet>(
        _ failure: Failure.Type, calledAs call: String, making make: () async throws(Failure) -> Part
    ) async throws(Failure) -> Part {
        let requests = LaunchingSketch.attachments
        guard activeRun(for: .attach) != nil || requests?.isEnded == false else {
            OutsideRun.log.warn(call, .thrownUnattached)
            throw Failure.notRunning(call: call)
        }
        let part = try await make()
        // 走っている実行の中ならそのまま足す (`Task` の続きでは外れているので、ふつうは下の受付を通る)
        if let runtime = activeRun(for: .attach) { return attachAfterCheck(part, to: runtime) }
        guard let requests, await requests.request(part), !requests.isEnded else {
            // 頼む前か待っている間に実行が終わった。足されなかったものを、足されたと偽って返さない。
            // **`request` が `true` を返した後でも、`Task` が戻る前に畳まれうる** — 実行が頼みを当てて待ちを終えてから、
            // 呼んだ `Task` に番が回るまでの間に `closePlugins` が走ると、足した入り口は閉じられている。受付は畳まれた
            // ときに終わる (``AttachRequests/end()``) ので、戻った後にもう 1 度見て、閉じられたものを成功として返さない
            OutsideRun.log.warn(call, .thrownUnattached)
            throw Failure.notRunning(call: call)
        }
        return part
    }

    /// ``attached(_:calledAs:making:)`` の、作るのが投げない口。足せない所で投げるのは確かめだけ。
    package func attached<Failure: NotRunningFailure, Part: Inlet>(
        _ failure: Failure.Type, calledAs call: String, making make: () -> Part
    ) throws(Failure) -> Part {
        let runtime = try requireAttachable(failure, calledAs: call)
        return attachAfterCheck(make(), to: runtime)
    }

    /// ``attached(_:calledAs:making:)`` の、**絵の置き場 (面) の上に作る入り口** (``Capture``・``Movie``) の版 (投げる作る口・[#2794])。
    ///
    /// 確かめるのは足せるか (``requireAttachable(_:calledAs:)``) だけである。足せる所 (差している実行がある所) なら、`make` が
    /// 絵を作る面もその実行から取れる。**面を取れるか (``requireSurface(_:calledAs:)``) では確かめない** — スケッチの実体の
    /// メソッドをフレームの外 (`Task`・ホストのコード) から呼ぶと、面は自分の実行から引ける (``RunPurpose/make``) が足せない
    /// (``RunPurpose/attach``) ので、確かめは通って足されていない入り口を返す (#4229)。確かめは `make` の前に断るので、
    /// ファイルを開くなどの重い仕事は走らない。
    ///
    /// 投げる値と警告の文面は、足す口の文面 (``OutsideRun/notAttachedNotice(_:)``) である。`call` は
    /// ``OutsideRun/surfaceAttaches`` に載せる (面の上に作る入り口の型 (``ImageFailure`` など) の `notRunning(call:)` も、
    /// それで足す口の文面になる)。
    ///
    /// [#2794]: https://github.com/mokume-metal/mokume/issues/2794
    package func attachedOnSurface<Failure: NotRunningFailure, Part: Inlet>(
        _ failure: Failure.Type, calledAs call: String, making make: () throws(Failure) -> Part
    ) throws(Failure) -> Part {
        assert(OutsideRun.surfaceAttaches.contains(call), "\(call) must be listed in OutsideRun.surfaceAttaches")
        let runtime = try requireAttachable(failure, calledAs: call)
        return attachAfterCheck(try make(), to: runtime)
    }

    /// 確かめで引いた実行へ、作った入り口を足す。**足せなかった結果 (`false`) を捨てるのは、作る口の道具のうちここだけ**で、
    /// ``attached(_:calledAs:making:)`` の系統だけが呼ぶ。確かめで引いた実行へそのまま足すので、実行を引き直さない。
    private func attachAfterCheck<Part: Inlet>(_ part: Part, to runtime: SketchRuntime) -> Part {
        _ = runtime.attach(part)
        return part
    }

    /// 走っている実行へ入り口を足せる所から呼ばれたかを確かめる (投げない作る口)。足せなければ、`call` の名前で
    /// 1 度だけ警告して `false` を返す。`value` は、代わりに返すものの人が読む綴り。
    ///
    /// 返すものが 0 個かもしれない口 (`gamepads()` は繋がっているパッドの数だけ足す) が、数に依らず外なら 1 度言うために、
    /// 先に呼ぶ。足すのはその後の ``attach(_:calledAs:returning:)`` で、同じ口の名前・同じ綴りなら重ねて言わない。
    package func canAttach(calledAs call: String, returning value: String) -> Bool {
        guard activeRun(for: .attach) != nil else {
            OutsideRun.log.warn(call, .make(returning: value))
            return false
        }
        return true
    }

    /// 入り口を、走っている実行へ足す (投げない作る口)。足せない所から呼ばれたら、`attach()` ではなく `call` の
    /// 名前で 1 度だけ警告し、`false` を返す。`value` は、代わりに返したものの人が読む綴り
    /// (`a sound that is never heard` など)。
    @discardableResult
    package func attach(_ inlet: any Inlet, calledAs call: String, returning value: String) -> Bool {
        guard let runtime = activeRun(for: .attach) else {
            OutsideRun.log.warn(call, .make(returning: value))
            return false
        }
        return runtime.attach(inlet)
    }

    /// 入り口を、走っている実行から外す (止める口 `stop()`)。外から呼ばれたら、利用者が呼んでいない `detach()` ではなく
    /// `call` の名前で 1 度だけ警告し、何もしない ([#2793])。
    ///
    /// 走っている実行が足した入り口なら、`Task` の中からでも外れる (``detach(_:)-(Inlet)`` と同じ)。外で断るのは、足していない入り口と
    /// 後片付けの後だけで、変わるのは名乗りだけである。`call` は型を付けた口の名前
    /// (`AudioIn.stop()` など)。型を付けるのは、``OutsideRun`` が口の名前ごとに 1 度だけ言うので、`Task` の中で
    /// `mic.stop(); camera.stop()` と続けて呼んだとき、先に言った型が後の型を黙らせないためである
    /// (`Countdown.restart()` と同じ)。警告は「何もしなかった」と言う (``OutsideRun/Use/act``) ので、呼んだ場所が `Task` の中でも、
    /// スケッチが終わった後 (終わりの処理が既に閉じている) でも事実である。
    ///
    /// 戻り値は、外す頼みが**並びに居る入り口を外したか** (外から呼んで警告だけ出して何もしなかった・並びに居ない入り口だった
    /// ら `false`)。利用者が呼ぶ `stop()` が、実際に止めたときだけ「利用者が止めた」印を立てるために使う。印を無条件に立てると、
    /// 外で呼んで何も止まらなかった回にも印が立ち、足していない入り口に呼んだ `stop()` が、後で足したその入り口を止めたままにする
    /// (#3122)。外す頼みが巡回の最中で後回しになった場合も、頼んだ時点で並びに居れば `true`。
    ///
    /// [#2793]: https://github.com/mokume-metal/mokume/issues/2793
    @discardableResult
    package func detach(_ inlet: any Inlet, calledAs call: String) -> Bool {
        guard let runtime = activeRun(for: .release(inlet)) else {
            OutsideRun.log.warn(call, .act)
            return false
        }
        let wasAttached = runtime.isAttached(inlet)
        runtime.detach(inlet)
        return wasAttached
    }
}
