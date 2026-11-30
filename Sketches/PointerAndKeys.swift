// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import mokume

/// ウィンドウを触った操作。**触って確かめるための参照スケッチ。**
///
/// 他の参照スケッチと違って、これは絵を書き出しても意味を持たない — 見たいのは
/// 「触ると効くか」で、静止した 1 枚には現れない。ウィンドウを開いて動かすためにある。
///
/// ウィンドウの大きさを変えても、読める座標は**描く解像度の座標系のまま**である。帯 (ウィンドウと
/// 縦横比が合わないときに出る余白) の上へカーソルを出すと、座標は面の外を指して
/// **範囲外の値になる** — 丸めていないので、面の外を面の外として表せる。
///
/// ## 状態と出来事の両方を出す
///
/// 左の列に出るのは**いまの状態** (`mouseX` / `pmouseX` / `isMousePressed` / `dragX` /
/// `scrollX` / `key` / `keyboard.isPressed(_:)` / `deltaTime`)、面に溜まるのは**起きた出来事** —
/// 押した点 (橙の塗り)・離した点 (水色の輪)・クリックした点 (白い点)・引きずった線・
/// 打った文字・最後に離したキー・押さずに動いた件数である。出来事はコールバックの中で
/// 記録していて、`draw()` は描くだけである。
///
/// 離した点とクリックした点はふつう重なる — 押下を伴う解放は必ずクリックになるからで、
/// 引きずってから離してもクリックに数える。**ずれるのは押下を伴わない解放だけ**で、
/// そのとき輪だけが増えて白い点は増えない (外から `mouseUp` だけを送ると作れる)。
///
/// ## キーで進行を止める
///
/// space で止める (`noLoop()`)・もう一度で再開する (`loop()`)。止まっている間は return で
/// 1 枚だけ進む (`redraw()`) — 左の列のフレーム番号が 1 つずつ増える。矢印を押している間は
/// 右の四角が動く (`keyboard.isPressed(_:)` を `draw()` で読み、`deltaTime` で積む)。止めて矢印を
/// 押したまま return を打つと、描いた 1 枚ごとに**回っているときの 1 枚ぶん**だけ進む —
/// 描き直しの 1 枚の `deltaTime` は、止めていた長さによらず目標の 1 フレームぶんだからで
/// (`redraw()` の説明)、左の列の Δt は約 16.7 ms を出す (60 fps のとき)。
///
/// **止まっている間のコールバックはフレームの外で呼ばれる** (`noLoop()` の説明)。
/// だからここのコールバックは記録だけをして描かない — そこで置いた図形は次に描く
/// フレームまで出ず、変換も効かない。止めたまま触ると件数は増え続けるが、画面は
/// return か space で描くまで変わらない。記録と描画を分けてあるので、描いた瞬間に
/// 溜まったぶんがまとめて出る。
///
/// **この違いは、状態からは作れない絵で分かる。** 1 フレームに押下と解放が収まると
/// `isMousePressed` は `false` のままだが、点はちゃんと 1 つ増える
/// ([#723](https://github.com/mokume-metal/mokume/issues/723))。ウィンドウを人が触るぶんには
/// 起きないので、確かめるには外から送る:
///
/// ```
/// {"id":"a1","events":[{"type":"mouseDown","x":480,"y":300},
///                      {"type":"mouseUp","x":480,"y":300}]}
/// ```
///
/// ## カーソルを捕まえて見回す
///
/// L で「見回す」に入る。入っている間は `draw()` が**毎フレーム** `requestPointerLock()` を
/// 呼び、面を押すとカーソルが隠れて捕まる ([#1144](https://github.com/mokume-metal/mokume/issues/1144))。
/// 捕まえている間は手を動かし続けても量が届き続け、右上の針が回る (`movedX` / `movedY` の
/// 積算)。十字と円 (`mouseX` / `mouseY`) は捕まえた点に留まる。
///
/// Escape で外れる。毎フレーム頼み続けていても、**面をもう一度押すまで捕まり直さない**。
/// Escape は普通のキーとしても届くので、左の列の「符号」が変わる。もう一度 L で
/// `exitPointerLock()` を呼んで見回すのをやめる。
///
/// ## 矢印を隠す
///
/// N で `noCursor()` ⇄ `cursor()` を切り替える ([#2439](https://github.com/mokume-metal/mokume/issues/2439))。
/// 隠れるのは**作品の面の上にポインタがあるあいだだけ**で、ウィンドウの枠や別のウィンドウへ出せば見える。L で
/// 捕まえている間も隠れ、N で `cursor()` に戻しても捕まえている間は隠れたまま、放した後に
/// 矢印が出る。**絵には出さない** — 触らずに書き出した絵 (台帳の 1 枚) は変えない。
///
/// ## ファイルを選ぶ
///
/// O でファイルを選ばせるダイアログを出す (`selectInput(_:)`・[#3062](https://github.com/mokume-metal/mokume/issues/3062))。
/// 選ぶ間もフレームは回り、選ぶと左の列にファイル名が、取り消すと「取り消した」が出る。選んでいる間に
/// もう一度 O を押すと、前の待ちは取り消しで終わる。外から結果を送るなら:
///
/// ```
/// {"id":"s1","events":[{"type":"fileSelected","paths":["/tmp/a.csv"]}]}
/// ```
///
/// ## ファイルを落とす
///
/// ファイルをウィンドウへ落とすと、落とした所に四角い枠が付き、左の列にファイル名が出る
/// (`fileDropped(_:)`・[#3061](https://github.com/mokume-metal/mokume/issues/3061))。落とした所へ
/// `mouseX` / `mouseY` も動く。何も落とさない間は何も出ないので、触らずに書き出した絵は変わらない。
/// 外から送るなら:
///
/// ```
/// {"id":"d1","events":[{"type":"fileDropped","paths":["/tmp/a.png"],"x":480,"y":300}]}
/// ```
///
/// ## 題名と前にあるか
///
/// 押すたびに、ウィンドウの題名へ押した数が出る (`windowTitle(_:)`・[#3709](https://github.com/mokume-metal/mokume/issues/3709))。
/// ⌘Tab でほかのアプリへ移ると、左の列に「前に無い」が出る (`focused`)。押していた矢印も離した扱いになり、
/// 四角が止まる。どちらも絵には出さないか、前に無い間だけ出すので、触らずに書き出した絵は変わらない
/// (書き出しにはウィンドウが無く、`focused` はいつも `true`)。外から送るなら:
///
/// ```
/// {"id":"w1","events":[{"type":"focusChanged","focused":false}]}
/// ```
///
/// 下の行の「動いた量」はフレームの合計 (`movedX`)、「1 件ずつの和」はそのフレームに
/// `mouseMoved(deltaX:deltaY:)` と `mouseDragged(deltaX:deltaY:)` へ渡った量の和で、2 つは
/// 一致する。針は見回している間だけ描く — 触らずに書き出した絵は変わらない。
final class PointerAndKeys: Sketch {
    static var settings: SketchSettings {
        SketchSettings(width: 960, height: 540, title: "pointer and keys")
    }

    /// スクロールで積み上がる大きさ。フレームを越える。
    var size: Float = 120

    /// 押された点。**出来事として溜める**ので、1 フレームに収まった押下も残る。
    var pressed: [(x: Float, y: Float)] = []
    /// 離された点。押下を伴わない解放でも増える。
    var released: [(x: Float, y: Float)] = []
    /// クリックした点。押下を伴う解放でだけ、``released`` の直後に増える。
    var clicked: [(x: Float, y: Float)] = []
    /// 押した回数の通し番号。題名に出す。
    var pressCount = 0
    /// 押さずに動いた件数。**1 フレームに何件届いても 1 件ずつ数える**。
    var movedCount = 0
    /// 引きずった線。1 件ぶんの量から、どこからどこへ動いたかを組み立てる。
    var dragged: [(fromX: Float, fromY: Float, toX: Float, toY: Float)] = []
    /// 打たれた文字。**打鍵だけが増やす**ので、矢印キーでは伸びない。
    var typed = ""
    /// 最後に動いたキーの符号。押しても離しても入れ替わる。
    var lastKeyCode: Int?
    /// 最後に離したキー。``lastKeyCode`` と違って押したときには入れ替わらない。
    var lastReleased: Key?
    /// 選ばせるダイアログの状態の文。**選ぶまで・選んだ後だけ出す** — 触らずに書き出した絵は変えない。
    var selection = ""
    /// 落とされたファイルの名前と、落とした点。**出来事として溜める**。
    var dropped: [(name: String, x: Float, y: Float)] = []

    /// 回しているか。**止めた・再開したを自分で覚える** — 進行の口は頼むだけで、
    /// いまの状態を読む口は無い。
    var looping = true

    /// 矢印で動かす四角の位置。押している間だけ、1 秒あたり ``shipSpeed`` 画素進む。
    var shipX: Float = 760
    var shipY: Float = 360
    static let shipSpeed: Float = 240

    /// 溜める上限。触り続けても際限なく伸びないようにする。
    static let keepAtMost = 40

    /// 矢印を隠しているか (N で切り替える)。**絵には出さない** — ウィンドウの上のカーソルを見て確かめる。
    var cursorHidden = false

    /// 見回しているか (L で切り替える)。入っている間は毎フレーム捕まえを頼む。
    var looking = false
    /// 見回した向き (ラジアン)。**フレーム合計 (`movedX` / `movedY`) を `draw()` で積む。**
    var yaw: Float = 0
    var pitch: Float = 0
    /// 動いた量 1 画素あたりに回す角度 (ラジアン)。
    static let turnPerPixel: Float = 0.005
    /// このフレームに、1 件ずつの口 (`mouseMoved(deltaX:deltaY:)` / `mouseDragged(deltaX:deltaY:)`)
    /// へ渡った量の和。`draw()` が出して 0 に戻す。
    var deliveredX: Float = 0
    var deliveredY: Float = 0

    func mousePressed() {
        pressed.append((mouseX, mouseY))
        if pressed.count > Self.keepAtMost { pressed.removeFirst() }
        // 題名は絵の外にある。押した数を出す (溜める上限で頭打ちにしない通し番号)
        pressCount += 1
        windowTitle("pointer and keys — 押した \(pressCount)")
    }

    func mouseReleased() {
        released.append((mouseX, mouseY))
        if released.count > Self.keepAtMost { released.removeFirst() }
    }

    /// 押して離した。``mouseReleased()`` の直後に呼ばれるので、位置は離した点と同じ。
    func mouseClicked() {
        clicked.append((mouseX, mouseY))
        if clicked.count > Self.keepAtMost { clicked.removeFirst() }
    }

    /// 押さずに動いた 1 件。押している間は ``mouseDragged(deltaX:deltaY:)`` のほうへ行く
    /// ので、引きずっている間はここが増えない。
    func mouseMoved() {
        movedCount += 1
    }

    /// 押さずに動いた 1 件の量。``mouseMoved()`` の直後に呼ばれる。**捕まえている間も届く** —
    /// 位置は動かないので、量はここで受け取る。
    func mouseMoved(deltaX: Float, deltaY: Float) {
        deliveredX += deltaX
        deliveredY += deltaY
    }

    /// 押したまま動いた 1 件を、線分として残す。
    ///
    /// **引数が「その 1 件で動いた量」なので、引き算で始点が出る** ([#807])。`dragX` は
    /// フレームの合計なので、ここから読むと部分累計になって線がつながらない。
    ///
    /// [#807]: https://github.com/mokume-metal/mokume/issues/807
    func mouseDragged(deltaX: Float, deltaY: Float) {
        dragged.append((mouseX - deltaX, mouseY - deltaY, mouseX, mouseY))
        if dragged.count > Self.keepAtMost { dragged.removeFirst() }
        deliveredX += deltaX
        deliveredY += deltaY
    }

    /// スクロールされた 1 件ぶんで大きさを積む。
    ///
    /// **`draw()` の中で `scrollY` を読む形から移した。** あちらはフレームの合計なので、
    /// 1 フレームに 3 件届くと部分累計を 3 回足し込むことになる ([#807]) — ウィンドウを人が
    /// 触るぶんには 1 フレームに 1 件しか入らないので、ここを間違えても気付けない。
    ///
    /// [#807]: https://github.com/mokume-metal/mokume/issues/807
    func mouseWheel(deltaX: Float, deltaY: Float) {
        size = constrain(size + deltaY, 20, 400)
    }

    /// ファイルが落とされた。渡るのは絶対パスだけなので、枠に出す名前は最後の要素を切り出す。
    /// 位置は呼ばれた中の `mouseX` / `mouseY` で、落とした所に動いている。
    func fileDropped(_ paths: [String]) {
        for path in paths {
            let name = path.split(separator: "/").last.map(String.init) ?? path
            dropped.append((name, mouseX, mouseY))
        }
        while dropped.count > Self.keepAtMost { dropped.removeFirst() }
    }

    /// **文字を生むキーだけが呼ぶ。** 矢印やファンクションキーではここへ来ない。
    func keyTyped() {
        typed.append(key)
        if typed.count > 24 { typed.removeFirst() }
    }

    /// どのキーが動いたかを覚え、space と return で進行を操る。**打った文字とは別の
    /// 問い**なので、矢印でも入る。
    ///
    /// 止まっている間はフレームの外で呼ばれる。ここでは頼むだけで、描くのは
    /// `draw()` に任せる。
    ///
    /// **押した 1 回だけ呼ばれる** — 押しっぱなしのキーリピートでは呼び直されないので、
    /// space や L を押したままにしても切り替わり続けない。押したままかの印は要らない。
    func keyPressed() {
        lastKeyCode = keyCode?.rawValue
        switch keyCode {
        case .space:
            if looping { noLoop() } else { loop() }
            looping.toggle()
        case .enter:
            // 回っている間は何もしない口なので、止まっているかを見ずに呼んでよい。
            // 押すたびに 1 枚進む
            redraw()
        case .l:
            looking.toggle()
            // 頼むのは `draw()` (毎フレーム)。やめるときはここで取り下げる
            if !looking { exitPointerLock() }
        case .o:
            // `Task` を起こして待つ。待つ間も `draw()` は回り続け、左の列が「選んでいる」を出す
            selection = "選んでいる…"
            Task {
                if let path = await selectInput("ファイルを選ぶ") {
                    selection = "選んだ \(path.split(separator: "/").last.map(String.init) ?? path)"
                } else {
                    selection = "取り消した"
                }
            }
        case .n:
            cursorHidden.toggle()
            if cursorHidden { noCursor() } else { cursor() }
        default:
            break
        }
    }

    /// 離したキーを覚える。**ウィンドウが前から退いたときも呼ばれる** — 押していたキーは離された
    /// 扱いになる (`keyboard` の説明)。
    func keyReleased() {
        lastReleased = keyCode
    }

    func draw() {
        background(15, 18, 23)

        // トラックパッドのピンチで大きさを変える。**開いた倍率の分だけ** (`pinch` は 0.1 で 1.1 倍)
        // — フレームの合計なので `draw()` から読む。ピンチが無ければ 0 で、触らずに書き出した絵は変えない
        // ([#2762](https://github.com/mokume-metal/mokume/issues/2762))
        size = constrain(size * (1 + pinch), 20, 400)

        // 矢印を押している間だけ四角が進む。**押しっぱなしは状態で読む** — `keyPressed()` は
        // 押した 1 回しか呼ばれない。押したまま ⌘Tab でウィンドウを離れると離した扱いになり、止まる。
        // 止めていたところから描く 1 枚 (return の描き直し・space の再開) の `deltaTime` は
        // 目標の 1 フレームぶんなので、止めていた時間ぶん飛ばず、止まったままにもならない
        let step = Self.shipSpeed * deltaTime
        if keyboard.isPressed(.arrowLeft) { shipX -= step }
        if keyboard.isPressed(.arrowRight) { shipX += step }
        if keyboard.isPressed(.arrowUp) { shipY -= step }
        if keyboard.isPressed(.arrowDown) { shipY += step }
        shipX = constrain(shipX, 0, width)
        shipY = constrain(shipY, 0, height)

        // 見回している間は毎フレーム頼む。**Escape で外れた後は、頼み続けていても面を押すまで
        // 捕まらない** — それを確かめるために、あえて 1 度ではなく毎フレーム呼ぶ。向きはフレーム
        // 合計で積む (1 件ずつ積むなら `mouseMoved(deltaX:deltaY:)` の中で引数を使う)
        if looking {
            requestPointerLock()
            yaw += movedX * Self.turnPerPixel
            pitch = constrain(pitch + movedY * Self.turnPerPixel, -1.2, 1.2)
        }

        // 描く解像度の縁。ウィンドウをどう変えてもここが動かないことが、座標系が
        // 独立していることの見え方になる
        noFill()
        stroke(76, 87, 107)
        strokeWeight(4)
        rect(2, 2, width - 4, height - 4)

        // 引きずった線。出来事 1 件が線分 1 本で、押したまま動いた道筋になる
        stroke(242, 217, 89, 179)
        strokeWeight(3)
        for segment in dragged {
            line(segment.fromX, segment.fromY, segment.toX, segment.toY)
        }

        // 押した点。1 フレームに収まった押下も、ここには残る
        noStroke()
        fill(242, 120, 89, 204)
        for point in pressed {
            circle(point.x, point.y, 14)
        }

        // 離した点は輪で、クリックした点はその中の白い点で出す。引きずってから離すと、
        // 橙の点から線をたどった先に輪が付く
        noFill()
        stroke(89, 217, 230, 220)
        strokeWeight(2)
        for point in released {
            circle(point.x, point.y, 26)
        }
        noStroke()
        fill(245, 245, 250, 230)
        for point in clicked {
            circle(point.x, point.y, 6)
        }

        // 落としたファイルの枠。**落とした間だけ、描き方を保って描く** — 塗りや線を変えたまま
        // 後の図形へ持ち越すと、触らずに書き出した絵 (台帳の 1 枚) まで変わる
        if !dropped.isEmpty {
            push {
                noFill()
                stroke(120, 230, 160, 200)
                strokeWeight(2)
                for drop in dropped {
                    square(drop.x - 20, drop.y - 20, 40)
                }
            }
        }

        // 矢印で動かす四角。押している矢印があれば明るくなる
        let steering = [Key.arrowLeft, .arrowRight, .arrowUp, .arrowDown].filter(keyboard.isPressed)
        fill(steering.isEmpty ? color(140, 120, 230, 180) : color(190, 170, 255, 240))
        square(shipX - 14, shipY - 14, 28)

        // 指した場所へ十字と円。押している間は色が変わる
        noStroke()
        fill(
            isMousePressed
                ? color(242, 217, 89, 230)
                : color(89, 191, 242, 153))
        circle(mouseX, mouseY, size)

        stroke(217, 230, 255, 128)
        strokeWeight(1)
        line(mouseX, 0, mouseX, height)
        line(0, mouseY, width, mouseY)

        // 前のフレームの位置からいまの位置へ。速く動かすほど長く伸びる
        stroke(255, 255, 255, 230)
        strokeWeight(3)
        line(pmouseX, pmouseY, mouseX, mouseY)

        // 見回した向き。**見回している間だけ描く** — 触らずに書き出した絵 (台帳の 1 枚) は
        // 変えない。横の向きは針の角度、縦の向きは針の先の点の上下で出す
        if looking {
            let centerX = width - 120
            let centerY: Float = 120
            noFill()
            stroke(120, 230, 160, 200)
            strokeWeight(3)
            circle(centerX, centerY, 160)
            let tipX = centerX + sin(yaw) * 70
            let tipY = centerY - cos(yaw) * 70
            line(centerX, centerY, tipX, tipY)
            noStroke()
            fill(120, 230, 160, 230)
            circle(tipX, tipY + pitch * 30, 12)
        }

        // 読めている値をそのまま出す。範囲外になったことも、ここに出る
        fill(230, 237, 255)
        noStroke()
        textSize(22)
        text("x \(Int(mouseX))   y \(Int(mouseY))   前 \(Int(pmouseX)), \(Int(pmouseY))", 24, 44)
        // ボタンは名前で出す。**番号 (macOS では 1 が右・2 が中) を数のまま見せない** — 手本や
        // ブラウザの番号とは並びが違い、読んだ数を写すと別のボタンになる
        text(
            "押している \(isMousePressed ? "はい (\(mouseButton.map(Self.name(of:)) ?? "—"))" : "いいえ")",
            24, 76)
        text("引きずった \(Int(dragX)), \(Int(dragY))", 24, 108)
        text(
            "スクロール \(String(format: "%.1f", scrollX)), \(String(format: "%.1f", scrollY))   大きさ \(Int(size))",
            24, 140)

        // 打った文字と、動いたキー。**別の問いなので別の行に出す** — 矢印キーでは
        // 左が伸びずに右だけ変わる
        text("キー \(key.isEmpty ? "—" : key)   符号 \(lastKeyCode.map(String.init) ?? "—")", 24, 172)
        text("打った \(typed.isEmpty ? "—" : typed)", 24, 204)
        text("離した \(lastReleased.map(Self.name(of:)) ?? "—")", 24, 236)
        // 修飾キーは押しているときだけ足す (左右どちらでも名前で問える)。触らずに書き出した
        // 絵は変えない
        let modifiers = [Key.shift, .control, .option, .command].filter(keyboard.isPressed)
        let held = (steering + modifiers).map(Self.name(of:)).joined(separator: " ")
        text("矢印 \(held.isEmpty ? "—" : held)", 24, 268)

        // 進行の状態。止めたフレームは描き切られてから止まるので、止まっている間は
        // 「止まっている」を出した絵のまま残る
        text(
            looping
                ? "回っている (space で止める)"
                : "止まっている (space で再開・return で 1 枚)",
            24, 300)
        text("Δt \(String(format: "%.1f", deltaTime * 1000)) ms   フレーム \(frameCount)", 24, 332)
        // 見回す。フレーム合計と 1 件ずつの和は一致する (`movedX` は 1 件ずつの口の中で読まない)
        text(
            looking
                ? "見回している (面を押すと捕まえる・esc で外す・L でやめる)   向き \(Int(yaw * 180 / .pi))°"
                : "L で見回す",
            24, 364)
        text(
            "動いた量 \(String(format: "%.1f", movedX)), \(String(format: "%.1f", movedY))   "
                + "1 件ずつの和 \(String(format: "%.1f", deliveredX)), \(String(format: "%.1f", deliveredY))",
            24, 396)
        deliveredX = 0
        deliveredY = 0
        // 最後に落としたファイルの名前。**落としたときだけ出す**
        if let last = dropped.last {
            text("落とした \(last.name)  (\(dropped.count) 件)", 24, 428)
        }

        if !selection.isEmpty {
            text(selection, 24, 460)
        }
        // ウィンドウが前に無い間だけ出す (書き出しには出ない)
        if !focused {
            text("前に無い (⌘Tab で戻る)", 24, 492)
        }

        // 溜まっている出来事の数。状態ではなく、起きたことの数である
        fill(150, 165, 190)
        textSize(18)
        text(
            "押した点 \(pressed.count)   離した点 \(released.count)   クリック \(clicked.count)   "
                + "引きずった線 \(dragged.count)   動いた \(movedCount)",
            24, height - 28)
    }

    /// ボタンを、画面に出せる短い綴りにする。知らないボタン (戻る・進むなど) は番号で出す。
    static func name(of button: MouseButton) -> String {
        switch button {
        case .left: "左のボタン"
        case .right: "右のボタン"
        case .center: "中のボタン"
        default: "ボタン \(button.rawValue)"
        }
    }

    /// 名前の付いたキーを、画面に出せる短い綴りにする。知らないキーは符号で出す。
    static func name(of key: Key) -> String {
        switch key {
        case .space: "space"
        case .enter: "return"
        case .escape: "esc"
        case .tab: "tab"
        case .backspace: "delete"
        case .arrowLeft: "←"
        case .arrowRight: "→"
        case .arrowUp: "↑"
        case .arrowDown: "↓"
        case .shift: "⇧"
        case .control: "⌃"
        case .option: "⌥"
        case .command: "⌘"
        default: "符号 \(key.rawValue)"
        }
    }
}
