// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore

// ゲームパッド。**説明文の正本はこちら** ([ADR-0020] 決定 4)。
//
// 呼べば使える標準の機能である ([ADR-0041] の地図の「mokume の仕事 (標準)」)。`plugins` には
// 何も書かない — 一覧を返す口が、走っているスケッチへパッドごとの入り口を足す
// (``Sketch/attach(_:)-(Inlet)``)。
//
// 手本 (Processing / p5.js) の本体にゲームパッドは無いので、名前は Issue の作例の綴りに合わせ、
// Swift の慣行に従う ([ADR-0020] 決定 1)。記録を流す口の `create…` は、手本の作る口
// (`createCapture`) と揃える。
//
// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
// [ADR-0041]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0041-standard-scope-map.md
extension Sketch {

    /// 接続されたゲームパッドの一覧。スケッチの実行開始後に初めて接続された順に並ぶ。
    ///
    /// ```swift
    /// final class TwoPlayers: Sketch {
    ///     var pos: [Vector2] = [[300, 300], [900, 300]]
    ///     func draw() {
    ///         background(0)
    ///         for (i, pad) in gamepads().prefix(2).enumerated() {
    ///             pos[i] += pad.leftStick * 8
    ///             fill(pad.state == .running ? 255 : 80)
    ///             circle(pos[i].x, pos[i].y, pad.isPressed(.a) ? 120 : 60)
    ///         }
    ///     }
    /// }
    /// ```
    ///
    /// - **切断したパッドも配列に残る。** ``Gamepad/state`` が ``SourceState/disconnected`` を返し、
    ///   再接続すれば同じ ``Gamepad`` が ``SourceState/running`` に戻る。切断したものを配列から外すと
    ///   後ろのパッドが前へ詰まり、上の例では円とプレイヤーの対応が入れ替わる。接続中のものだけが
    ///   要るなら `state == .running` で絞り込む
    /// - **毎フレーム呼んでよい。** 同じパッドには同じ ``Gamepad`` を返す。後から接続したパッドは、
    ///   OS が接続を通知した後の呼び出しから配列の末尾に加わる
    /// - **左スティックとボタンを読めないデバイスは含まれない。** GameController が拡張ゲームパッド
    ///   (`extendedGamepad`) として扱うデバイスだけが対象で、汎用 HID として見えるものは含まれない。
    ///   パッドによっては、再接続の直後に別名の汎用 HID を一瞬だけ通知するが、配列の要素は増えない
    /// - 1 台を識別子 (``Gamepad/id``) で選ぶなら、配列から探す:
    ///   `gamepads().first { $0.id == "Xbox Wireless Controller #1" }`
    /// - **呼んだときに初めて監視を始める。** `import mokume` しただけでは、GameController に触れない
    /// - 許可は要らない。入力が届くのは、スケッチのウィンドウが前面にある間だけである
    /// - **実行の記録 (`mokume run --record`) には、一覧が変わった呼び出しの識別子の並びが載る。** 記録の再生
    ///   (`mokume replay`) では GameController に触れず、記録した実行の同じ呼び出しが見たパッドを返し、記録した実行が
    ///   受けた入力が同じフレームに届く (``Gamepad`` の「記録と再生」)
    ///
    /// `setup()`・`draw()`・入力のコールバックの中で呼ぶ。それ以外 (実行の外で作ったスケッチの初期化子の中・終了処理の後・`Task` の中) で呼ぶと、
    /// 返るパッドは実行中のスケッチに追加されず、値が入らない。接続中のパッドが 0 台でも、この関数の名前を添えて 1 度だけ警告する。
    public func gamepads() -> [Gamepad] {
        GamepadRoster.roster(for: self).gamepads(for: self, from: .shared, calledAs: #function)
    }

    /// 記録した入力の配列を、ゲームパッドの代わりに再生する。**実機を使わない。**
    ///
    /// `inputs[i]` が、作成から i 番目のフレームの入力になる。`nil` のフレームは切断されている
    /// (``Gamepad/state`` が ``SourceState/disconnected`` になり、押されていたボタンは離されたものとして扱う)。
    /// 末尾まで進むと先頭に戻る。どの入力が入るかはフレーム数だけで決まるので、同じ配列からは
    /// 何度実行しても同じ動きになる — パッドで操作するスケッチを実機の無い環境で確かめるときや、展示の
    /// 前に通しで試すときに使う ([ADR-0028] 決定 6・7)。
    ///
    /// **外して追加し直しても、i 番目のフレームには `inputs[i]` が入る** (外していた間の分は届かず、時刻どおりに進む・[#3152](https://github.com/mokume-metal/mokume/issues/3152))。
    ///
    /// ```swift
    /// final class Replay: Sketch {
    ///     var pad: Gamepad?
    ///     var x: Float = 100
    ///     func setup() {
    ///         // 60 フレーム右へ倒し、続く 30 フレームは A を押したまま止まる
    ///         let right = Array(repeating: GamepadInput(leftStick: [1, 0]), count: 60)
    ///         let held = Array(repeating: GamepadInput(pressed: [.a]), count: 30)
    ///         pad = createGamepad(inputs: right + held)
    ///     }
    ///     func draw() {
    ///         guard let pad else { return }
    ///         background(0)
    ///         x += pad.leftStick.x * 4
    ///         circle(x, height / 2, pad.isPressed(.a) ? 120 : 60)
    ///     }
    /// }
    /// ```
    ///
    /// 実機のパッドと同じ受信の仕組みを通る — スティックは最新の値を 1 つ、ボタンは前のフレームとの差分が
    /// 押下・解放のイベントとして取りこぼさないキューに入る。識別子は `"recorded #1"` の形になる。
    ///
    /// `setup()`・`draw()`・入力のコールバックの外 (実行の外で作ったスケッチの初期化子の中・終了処理の後・`Task` の中) で呼ぶと、実行中の
    /// スケッチに追加されず何も入らない ``Gamepad`` を返し、この関数の名前を添えて 1 度だけ警告する。
    ///
    /// - Parameter inputs: フレームごとの入力。切断されているフレームは `nil`。空なら
    ///   ``Gamepad/state`` が ``SourceState/unavailable`` のまま何も入らない。
    ///
    /// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
    public func createGamepad(inputs: [GamepadInput?]) -> Gamepad {
        GamepadRoster.roster(for: self).recorded(inputs, for: self, calledAs: #function)
    }
}

/// 1 つのスケッチに足したパッド。``Sketch/gamepads()`` が同じパッドに同じ物を返すためにある。
///
/// スケッチごとに 1 つで、**持ち主を弱く持つ** (``SynthStage`` と同じ形)。手放された後の同じ番地の
/// 別のスケッチが、前のパッドを引き継がないよう、持ち主も照らし合わせる。パッドも弱く持つ —
/// パッドを持つのは走っているスケッチ (入り口の並び) で、ここではない。
final class GamepadRoster {
    private static var rosters: [GamepadRoster] = []

    @OwningSketch private var owner: (any Sketch)?
    private var pads: [String: WeakPad] = [:]
    private var recordedCount = 0

    private struct WeakPad {
        weak var pad: Gamepad?
    }

    private init(owner: any Sketch) {
        self.owner = owner
    }

    /// `sketch` の一覧。まだ無ければ作る。
    static func roster(for sketch: any Sketch) -> GamepadRoster {
        rosters.removeAll { $0.owner == nil }
        let owner = sketch.asOwner
        if let found = rosters.first(where: { $0.owner === owner }) { return found }
        let roster = GamepadRoster(owner: sketch)
        rosters.append(roster)
        return roster
    }

    /// 係が振った識別子ごとのパッド。まだ無い・外されたものは作り、走っているスケッチへ足す。
    func gamepads(for sketch: any Sketch, from hub: GamepadHub, calledAs call: String) -> [Gamepad] {
        // 繋がっているパッドが 0 台でも、外なら 1 度言う。他の作る口と同じく、見張り始める前に確かめる
        _ = sketch.canAttach(calledAs: call, returning: Self.inertPads)
        // 記録の再生では GameController に触れず、記録の一覧のパッドを、何も入れない出どころで作る (#3572)
        let replaying = sketch.isReplayingQuietly
        let ids = sketch.deviceList("gamepads") { () -> [GamepadRecord] in
            hub.start()
            return hub.slots.known.map { GamepadRecord(id: $0) }
        }.map(\.id)
        return ids.map { id in
            if let pad = pads[id]?.pad, !pad.isClosed { return pad }
            let source: any GamepadSource = replaying ? ReplayedGamepadSource() : ControllerSource(id: id, hub: hub)
            let pad = Gamepad(id: id, name: "gamepad: \(id)", source: source)
            pad.roster = self
            // 走っていなければ足せない (上で言った)。次に呼ばれたとき作り直す
            if sketch.attach(pad, calledAs: call, returning: Self.inertPads) {
                pads[id] = WeakPad(pad: pad)
            }
            return pad
        }
    }

    /// 足し直されたパッド (``Gamepad/open()``) を、その機材の 1 台に戻す。
    ///
    /// **同じ機材のパッドは常に 1 台。** 外されている間に ``gamepads(for:from:calledAs:)`` を呼ぶと、外されたものの代わりを
    /// 同じ識別子で作って足す (既存の約束)。その後で元のパッドが足し直されると、2 台が生きて同じ入力を受ける。
    /// そこで足し直した側が 1 台に戻り、代わりに作ったものは外す。
    func reclaim(_ pad: Gamepad) {
        if let current = pads[pad.id]?.pad, current !== pad, !current.isClosed { owner?.detach(current) }
        pads[pad.id] = WeakPad(pad: pad)
    }

    /// 足されなかったときに返すものの綴り。
    private static let inertPads = "gamepads that never report anything"

    /// 記録した入力を流すパッドを作り、走っているスケッチへ足す。
    func recorded(_ inputs: [GamepadInput?], for sketch: any Sketch, calledAs call: String) -> Gamepad {
        // 番号は足せたときだけ進める。外で足せなかったパッドが番号を使うと、後の `setup()` のパッドが `recorded #2` から始まる
        let id = "recorded #\(recordedCount + 1)"
        let pad = Gamepad(id: id, name: "gamepad (\(id))", source: RecordedGamepadSource(inputs: inputs, owner: sketch))
        if sketch.attach(pad, calledAs: call, returning: "a gamepad that never reports anything") {
            recordedCount += 1
        }
        return pad
    }
}
