// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore

/// ゲームパッド 1 台からの入力。``Sketch/gamepads()`` が接続されたパッドごとに作り、実行中の
/// スケッチへ追加する。
///
/// 毎フレーム呼ぶメソッドは無い。`draw()` の前に、その時点のスティックの傾きが ``leftStick`` に入り、
/// 前のフレームの後に届いたボタンの押下・解放が**すべて、届いた順に**反映されている ([ADR-0028] 決定 2 の
/// 「イベントを取りこぼさないキュー」)。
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
/// ## 切断を検出できる
///
/// 切断されると ``state`` が ``SourceState/disconnected`` になり、``leftStick`` は 0 に、押されていた
/// ボタンは離されたものとして扱う。再接続すれば同じインスタンスが ``SourceState/running`` に戻る。
/// `observe` の応答の `inputs` にも、パッドごとに同じ状態が載る ([ADR-0028] 決定 4)。
///
/// | 状態 | いつ |
/// | --- | --- |
/// | ``SourceState/running`` | 接続されている |
/// | ``SourceState/disconnected`` | 切断された。再接続すれば戻る |
/// | ``SourceState/unavailable`` | 実行中でないスケッチから作った・記録した入力の配列が空 |
/// | ``SourceState/stopped`` | スケッチから外した (``SketchPart/detach(_:)-(Inlet)``)。追加し直せば戻る |
///
/// 許可は要らない。**入力が届くのは、スケッチのウィンドウが前面にある間だけ**である (GameController の
/// 既定の挙動。ウィンドウのキーボードやマウスの入力と同じ)。
///
/// 振動・ライト・傾きの検出は持たない。
///
/// ## 記録と再生
///
/// 実行の記録 (`mokume run --record`) には、スティックの傾きとボタンの押し離しが、取り出したフレームの番号と時刻つきで
/// 載る。``Sketch/gamepads()`` の一覧も、変わった呼び出しの分が載る。記録の再生 (`mokume replay`) では
/// **GameController に触れない** — ``Sketch/gamepads()`` は記録した実行が見たパッドを返し、記録した実行が受けた入力が
/// 同じフレームに届く。記録に載るパッドの識別子 (機種名) は、そのまま載る。
///
/// ``state`` (``report`` の状態も) は、変わったフレームの分だけ載り、再生では
/// 同じフレームに同じ値を返す。そのため、**記録か再生をしている実行では、これらが変わるのはフレームの頭だけ**になる
/// (デバイスや相手の側で起きた変化が見えるのは、最大 1 フレーム遅れる)。``SketchPart/noLoop()`` で止めている間は、次に描く
/// フレームまで変わらない。
///
/// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
public final class Gamepad: Inlet, @MainActor StatefulInlet {
    /// 識別子。``Sketch/gamepads()`` が「機種名 #番号」の形で割り当てる (`"Xbox Wireless Controller #1"`)。
    ///
    /// **再接続しても同じ値になる。** 再接続したパッドには、同じ機種名で切断中の番号のうち
    /// 最も小さいものが割り当てられる。番号は、同じ機種名のパッドが初めて接続された順に 1 から振る。
    ///
    /// **同じ機種の 2 台を両方切断し、逆の順に接続すると入れ替わる。** GameController がデバイスごとの
    /// 識別子を持たないためで、1 台ずつの抜き差しや、機種の異なるパッドどうしでは入れ替わらない。
    ///
    /// 記録した入力を再生するパッド (``Sketch/createGamepad(inputs:)``) は `"recorded #1"` の形になる。
    public let id: String

    /// 左スティックの傾き。各軸 -1〜1 で、倒していなければ 0。
    ///
    /// **縦軸は下向き**で、手前に倒すと正になる (``SketchPart/mouseY`` と同じ座標系)。そのため
    /// `pos += pad.leftStick * 8` で、倒した向きへ画面上の点が動く。
    public private(set) var leftStick: Vector2 = Vector2(0, 0)

    let inbox: GamepadInbox
    private let source: any GamepadSource
    private var pressed: Set<GamepadButton> = []
    /// 外されている (``close()`` の後で、まだ足し直されていない)。``Sketch/gamepads()`` は外されているものを
    /// 返さず、作り直す。**足し直せば (``open()``) 戻る** ので、外して足し直したパッドは一覧に同じ物のまま居て、
    /// 同じ機材が 2 台にならない (#3122)。
    private(set) var isClosed = false
    /// このパッドを一覧に載せている係 (``Sketch/gamepads()`` が作ったパッドだけ。記録のパッドは一覧に載らない)。
    /// 足し直されたとき (``open()``)、外されている間に一覧が代わりに作ったパッドを外して、同じ機材を 1 台に戻す。
    weak var roster: GamepadRoster?
    /// 記録か再生をしている実行で、スケッチへ見せる状態。記録した入力を流す出どころでは `nil`。
    package let recordedState: RecordedSourceState?

    init(id: String, name: String, source: any GamepadSource) {
        self.id = id
        self.source = source
        inbox = GamepadInbox(name: name, state: .unavailable)
        recordedState = source is RecordedGamepadSource ? nil : RecordedSourceState(name: name)
    }

    /// 入力ソースの状態。
    ///
    /// 実行の記録に載る。記録か再生をしている実行では、変わるのはフレームの頭だけになる (型の説明の「記録と再生」)。
    public var state: SourceState { recordedState?.status(live: liveStatus).state ?? inbox.state }

    package var liveStatus: SourceStatus { SourceStatus(state: inbox.state) }

    /// 指定したボタンが押されているか。
    ///
    /// <!-- example: 文脈 let pad: Gamepad -->
    /// <!-- example: 文脈 init() { pad = Self.createGamepad(inputs: []) } -->
    /// ```swift
    /// circle(width / 2, height / 2, pad.isPressed(.a) ? 120 : 60)
    /// ```
    ///
    /// フレームの開始時点の状態を返す。前のフレームの後に押して離したボタンは、離した後なので `false` になる。
    /// 切断されている間は、どのボタンも `false`。
    public func isPressed(_ button: GamepadButton) -> Bool {
        pressed.contains(button)
    }

    // MARK: - Inlet

    public func open() throws {
        // 足し直しでも呼ばれる (``close()`` の後の 2 度目)。外されていた印を戻す
        isClosed = false
        source.start(into: inbox)
        // 外されている間に一覧を呼んでいれば、同じ識別子の代わりが作られている。足し直した側を 1 台に戻す
        roster?.reclaim(self)
    }

    public func supply() {
        source.pump(into: inbox)
        if let tilt = inbox.stick.take() { leftStick = Vector2(tilt) }
        for change in inbox.changes.take() {
            switch change {
            case .pressed(let button): pressed.insert(button)
            case .released(let button): pressed.remove(button)
            case .releasedAll: pressed.removeAll()
            }
        }
    }

    public func close() {
        isClosed = true
        source.stop()
        inbox.setState(.stopped)
        // 届いて読まれなかったボタンと傾きは捨てる。足し直した最初の ``supply()`` に、外す前のものを当てない
        inbox.discardWaiting()
        leftStick = Vector2(0, 0)
        pressed.removeAll()
        recordedState?.closed()
    }

    /// 入力ソースの名前と状態。
    ///
    /// 状態は ``state`` と同じ値 (記録か再生をしている実行では、変わるのはフレームの頭だけ)。
    public var report: SourceReport? { recordedState?.report(inbox.report) ?? inbox.report }
}
