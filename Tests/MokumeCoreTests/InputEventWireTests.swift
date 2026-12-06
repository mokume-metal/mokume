// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import MokumeCore

/// 道具のウィンドウから子へ運ぶ 1 行。
///
/// **書く側と読む側が同じ綴りを使っているかを見る。** 割れると症状は「触っても効かない」
/// としか出ない — 道具は書けたと思い、子は知らない鍵として捨てるので、どちらも何も
/// 言わない ([ADR-0032](https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md) 決定 4)。
@Suite("ウィンドウから子へ運ぶ 1 行")
struct InputEventWireTests {
    private func roundTrip(_ event: InputEvent) throws -> InputEvent? {
        let line = event.wireLine
        #expect(line.hasSuffix("\n"), "1 行 1 件なので、改行で閉じる")
        let raw = try JSONDecoder().decode(
            RawInputEvent.self, from: Data(line.utf8))
        return raw.event
    }

    /// 種別 1 つぶんの代表値。
    ///
    /// **`default` を持たない。** 種別を足した人はここでコンパイルが止まり、代表値を
    /// 書くまで進めない — 手打ちの配列だった頃は、足しても検査が緑のままだった
    /// ([#803](https://github.com/mokume-metal/mokume/issues/803))。
    private func sample(of type: InputEventType) -> InputEvent {
        switch type {
        case .mouseDown: .mouseDown(x: 12.5, y: 30, button: .right)
        case .mouseUp: .mouseUp(x: 0, y: 0, button: .center)
        case .mouseMoved: .mouseMoved(x: -4.25, y: 719.5)
        case .mouseMovedBy: .mouseMovedBy(dx: -3.5, dy: 12.75)
        case .scrolled: .scrolled(dx: 1.5, dy: -2.25)
        case .pinched: .pinched(amount: -0.25)
        case .fileDropped: .fileDropped(paths: ["/tmp/a.png", "/tmp/b c.png"], x: 10, y: 20.5)
        case .fileSelected: .fileSelected(path: "/tmp/a b.csv", serial: 2)
        case .focusChanged: .focusChanged(focused: false)
        case .keyDown: .keyDown(code: .enter, characters: "a", isRepeat: true)
        case .keyUp: .keyUp(code: .escape)
        }
    }

    @Test(
        "どの種別も、書いて読み戻すと同じ出来事になる",
        arguments: InputEventType.allCases)
    func survivesTheRoundTrip(type: InputEventType) throws {
        let event = sample(of: type)
        #expect(event.wireType == type, "代表値がその種別のものになっている")
        #expect(try roundTrip(event) == event)
    }

    /// **入力された文字がそのまま入る。** 逃がさないと、`"` を 1 つ打っただけで行が壊れ、
    /// その 1 件どころか後続の解釈まで崩れる。
    @Test(
        "囲みを壊す文字が入っていても、行は壊れない",
        arguments: ["\"", "\\", "改\n行", "\t", "\u{01}", "あ"])
    func escapesTroublesomeCharacters(characters: String) throws {
        let event = InputEvent.keyDown(code: .s, characters: characters, isRepeat: false)
        #expect(try roundTrip(event) == event)
    }

    /// JSON に `nan` も `inf` も無い。そのまま書くと**行ごと**解けなくなる — 1 件が
    /// 丸ごと消えるのは、位置が 0 になるより分かりにくい。
    @Test("有限でない数は 0 にして、行を壊さない")
    func replacesNonFiniteNumbers() throws {
        let event = InputEvent.mouseMoved(x: .nan, y: .infinity)
        #expect(try roundTrip(event) == .mouseMoved(x: 0, y: 0))
    }

    /// 種別ごとの 1 行の綴り。押した回数・番号・取り消し・有限でない数・逃がす文字の枝も入れる。
    private static let spelledLines: [(event: InputEvent, line: String)] = [
        (.mouseDown(x: 12.5, y: 30, button: .right), #"{"type":"mouseDown","x":12.5,"y":30.0,"button":1}"#),
        (
            .mouseDown(x: 1, y: 2, button: .left, clickCount: 2),
            #"{"type":"mouseDown","x":1.0,"y":2.0,"button":0,"clickCount":2}"#
        ),
        (.mouseUp(x: 0, y: 0, button: .center), #"{"type":"mouseUp","x":0.0,"y":0.0,"button":2}"#),
        (.mouseMoved(x: -4.25, y: 719.5), #"{"type":"mouseMoved","x":-4.25,"y":719.5}"#),
        (.mouseMoved(x: 1e20, y: 1e-7), #"{"type":"mouseMoved","x":1e+20,"y":1e-07}"#),
        (.mouseMoved(x: .nan, y: -.infinity), #"{"type":"mouseMoved","x":0,"y":0}"#),
        (.mouseMovedBy(dx: -3.5, dy: 12.75), #"{"type":"mouseMovedBy","dx":-3.5,"dy":12.75}"#),
        (.scrolled(dx: 1.5, dy: -2.25), #"{"type":"scrolled","dx":1.5,"dy":-2.25}"#),
        (.pinched(amount: -0.25), #"{"type":"pinched","amount":-0.25}"#),
        (
            .fileDropped(paths: ["/tmp/a.png", "/tmp/b c.png"], x: 10, y: 20.5),
            #"{"type":"fileDropped","paths":["/tmp/a.png","/tmp/b c.png"],"x":10.0,"y":20.5}"#
        ),
        (.fileDropped(paths: [], x: 0, y: 0), #"{"type":"fileDropped","paths":[],"x":0.0,"y":0.0}"#),
        (
            .fileSelected(path: "/tmp/a b.csv", serial: 2),
            #"{"type":"fileSelected","paths":["/tmp/a b.csv"],"serial":2}"#
        ),
        (.fileSelected(path: nil, serial: nil), #"{"type":"fileSelected","paths":[]}"#),
        (.focusChanged(focused: false), #"{"type":"focusChanged","focused":false}"#),
        (.focusChanged(focused: true), #"{"type":"focusChanged","focused":true}"#),
        (
            .keyDown(code: .enter, characters: "a", isRepeat: true),
            #"{"type":"keyDown","code":36,"characters":"a","isRepeat":true}"#
        ),
        (
            .keyDown(code: .s, characters: "\"\\\n\r\t\u{01}\u{1F}あ", isRepeat: false),
            #"{"type":"keyDown","code":1,"characters":"\"\\\n\r\t\u0001\u001fあ","isRepeat":false}"#
        ),
        (.keyUp(code: .escape), #"{"type":"keyUp","code":53}"#),
    ]

    /// **1 行の綴りそのものを固定する** (#4255)。読み手が同じ出来事に戻せても、鍵の並び・数の書き方・
    /// 省略のしかたが変われば、外の道具や記録と突き合わせた綴りが崩れる。往復の検査では見えない差を見る。
    @Test("どの種別も、決まった綴りの 1 行になる")
    func spellsTheLine() {
        #expect(Set(Self.spelledLines.map(\.event.wireType)) == Set(InputEventType.allCases), "全種別を並べる")
        for (event, line) in Self.spelledLines {
            #expect(event.wireLine == line + "\n", "\(event)")
        }
    }
}
