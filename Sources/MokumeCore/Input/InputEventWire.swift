// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 子の標準入力へ流す 1 行の大きさの上限。
package enum InputWire {
    /// 子が行の終わりを待って溜めてよい上限 (バイト)。**越えると子は溜めたぶんを全部捨てる**
    /// (``StandardInputEvents``)。書き手は、これを越える 1 行を管へ流さない。
    package static let lineLimit = 1 << 20
}

/// 出来事を 1 行にする。
///
/// ## なぜ書く側もここに置くのか
///
/// 道具のウィンドウが拾った出来事は、子の標準入力へ 1 行 1 件で渡る ([ADR-0032] 決定 4)。
/// **書く側と読む側の綴りが割れると、症状は「触っても効かない」としか出ない** — 道具は
/// 書けたと思い、子は知らない鍵として捨てるので、どちらも何も言わない。
///
/// だから読み手 (``RawInputEvent``) の**隣に置く**。道具はこの行を受け取って中身を見ずに
/// 転送するだけなので、形を知っているのはライブラリだけになる。
///
/// ## 外向きの面とは別物
///
/// `.mokume/input` の区画 ([ADR-0018] 決定 1) は**外から送る口**で、こちらは道具と子の
/// 内側の経路である。鍵の綴りを共有しているのは、読み手が 1 つで済むからであって、
/// 同じ面だからではない。
///
/// [ADR-0018]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0018-observation-and-control-surface.md
/// [ADR-0032]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md
extension InputEvent {
    /// そのまま子の標準入力へ書ける 1 行 (改行を含む)。
    ///
    /// **必ず作れる。** 送るのは自分が組み立てた出来事なので、組めない値は入ってこない。
    ///
    /// 1 本の文字に直に足して組む。鍵は特殊文字を含まない ASCII の固定の綴りなので、逃がさずに書く。
    /// **読み手が「省略の意味が無い」とした鍵は必ず載せる。**
    package var wireLine: String {
        var line = ""
        // よくある 1 行はこれに収まる。足していく途中で置き場を取り直さないように、先に取る
        line.reserveCapacity(96)
        line += "{\"type\":"
        Self.appendQuoted(wireType.rawValue, to: &line)
        switch self {
        case .mouseDown(let x, let y, let button, let clickCount):
            Self.append("x", number: x, to: &line)
            Self.append("y", number: y, to: &line)
            Self.append("button", literal: String(button.rawValue), to: &line)
            // **押した回数は単発 (1) なら載せない** — 省略が単発と読めるので、これまでの 1 行と同じになる
            if clickCount != 1 { Self.append("clickCount", literal: String(clickCount), to: &line) }
        case .mouseUp(let x, let y, let button):
            Self.append("x", number: x, to: &line)
            Self.append("y", number: y, to: &line)
            Self.append("button", literal: String(button.rawValue), to: &line)
        case .pinched(let amount):
            Self.append("amount", number: amount, to: &line)
        case .fileDropped(let paths, let x, let y):
            line += ",\"paths\":["
            for (index, path) in paths.enumerated() {
                if index > 0 { line += "," }
                Self.appendQuoted(path, to: &line)
            }
            line += "]"
            Self.append("x", number: x, to: &line)
            Self.append("y", number: y, to: &line)
        case .fileSelected(let path, let serial):
            // 取り消しは空の配列。鍵ごと省くと書き忘れと見分けが付かない。番号は載せるときだけ書く
            line += ",\"paths\":["
            if let path { Self.appendQuoted(path, to: &line) }
            line += "]"
            if let serial { Self.append("serial", literal: String(serial), to: &line) }
        case .focusChanged(let focused):
            Self.append("focused", literal: focused ? "true" : "false", to: &line)
        case .mouseMoved(let x, let y):
            Self.append("x", number: x, to: &line)
            Self.append("y", number: y, to: &line)
        case .mouseMovedBy(let dx, let dy), .scrolled(let dx, let dy):
            Self.append("dx", number: dx, to: &line)
            Self.append("dy", number: dy, to: &line)
        case .keyDown(let code, let characters, let isRepeat):
            Self.append("code", literal: String(code.rawValue), to: &line)
            line += ",\"characters\":"
            Self.appendQuoted(characters, to: &line)
            Self.append("isRepeat", literal: isRepeat ? "true" : "false", to: &line)
        case .keyUp(let code):
            Self.append("code", literal: String(code.rawValue), to: &line)
        }
        line += "}\n"
        return line
    }

    /// 種別の名前。**綴りの正典は ``InputEventType``** で、読み手も同じものを引く —
    /// 書けるのに読めない出来事は、この網羅 `switch` から先へ進めない。
    var wireType: InputEventType {
        switch self {
        case .mouseDown: .mouseDown
        case .mouseUp: .mouseUp
        case .mouseMoved: .mouseMoved
        case .mouseMovedBy: .mouseMovedBy
        case .scrolled: .scrolled
        case .pinched: .pinched
        case .fileDropped: .fileDropped
        case .fileSelected: .fileSelected
        case .focusChanged: .focusChanged
        case .keyDown: .keyDown
        case .keyUp: .keyUp
        }
    }

    /// `,"鍵":` と数。
    ///
    /// **有限でない値は 0 にする。** JSON に `nan` も `inf` も無いので、そのまま書くと
    /// 行ごと解けなくなる。
    ///
    /// **これはウィンドウからは届かない守りである** ([#2777](https://github.com/mokume-metal/mokume/issues/2777))。
    /// ウィンドウの位置と量は `SurfaceMapping` が写し、大きさのどれかが 0 なら送らないので、ここへ来る値は
    /// 有限である。届いたとしても、合流点 (``InputState``・[#2731](https://github.com/mokume-metal/mokume/issues/2731))
    /// とは扱いが違う — 合流点は移動とスクロールを捨て、押下・解放・ファイルの落としは位置だけを捨てて前の位置のままにするが、
    /// 線は 0 にして (0, 0) として当てる。行を壊さないことを優先して残してある。
    private static func append(_ key: String, number value: Float, to line: inout String) {
        append(key, literal: value.isFinite ? value.description : "0", to: &line)
    }

    /// `,"鍵":` と、書いたままの値。
    private static func append(_ key: String, literal value: String, to line: inout String) {
        line += ",\""
        line += key
        line += "\":"
        line += value
    }

    /// 文字列の囲み方。**入力された文字がそのまま入る**ので、引用符も改行も逃がす —
    /// 逃がさないと、`"` を 1 つ打っただけで行が壊れる。
    private static func appendQuoted(_ text: String, to out: inout String) {
        out += "\""
        for character in text.unicodeScalars {
            switch character {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if character.value < 0x20 {
                    out += String(format: "\\u%04x", character.value)
                } else {
                    out.unicodeScalars.append(character)
                }
            }
        }
        out += "\""
    }
}
