// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// ログの下に置く状態欄の、端末へ書く列を組み立てる。**端末に触らない** — 返した文字列を
/// 書くのは持ち主 (``LiveConsole``) で、ここは消し方と描き方だけを決める。
///
/// ## 形
///
/// 状態欄は画面の最下部にあり、カーソルは最後の行の末尾に置いたままにする。ログを書くときは
/// 「状態欄を消す → ログの完結した行を書く → 状態欄を描き直す」を 1 回の書き込みにまとめる。
/// ログはスクロールバックに残り、状態欄は残らない。
///
/// - **端末のモードを持ち越さない。** 自動折り返しを切るのは描く間だけで、同じ書き込みの中で
///   戻す。カーソルを隠さず、代替画面にも入らない — 途中で落ちても戻すものが無い
/// - 状態欄の行は表示幅を `桁数 - 1` に収める (最後の桁まで埋めると、端末によっては次の文字で
///   折り返す待ちに入る)。曖昧幅の文字を全角で描く設定で越えても、折り返しを切っているので右で切れる
/// - 幅が変わったら、前に描いた行が新しい幅で何行に折り返ったか (端末が行を詰め直す前提) を数えて消す
///
/// ## 改行の無い断片
///
/// 子が改行を付けずに書いたもの (入力の促し・古いライブラリが書き換え続ける速さの行) は
/// そのまま出し、**改行が来るまで状態欄を描かない**。古いライブラリの子はこれで、自分の速さの行を
/// 書き換え続ける今までの表示になる。別の書き手が書くときは、書き換えの行 (`\r` を含む) なら消し、
/// そうでなければ改行で閉じてから書く。
///
/// 書き手の出力はバイトのまま扱う。UTF-8 として読み直さない (不正な列を U+FFFD に変えない) し、
/// `\r\n` を 1 つの文字にまとめて改行を数え損ねることもない。
nonisolated struct LiveRegion {
    /// 書き手。道具自身と、子ごとの擬似端末。
    enum Source: Hashable {
        case tool
        case child(Int32)
    }

    /// 描いている行のセル幅。描いていなければ空。
    private(set) var drawn: [Int] = []
    /// 改行の無い断片を書いた書き手。
    private(set) var partialOwner: Source?
    /// その断片が書き換えの行か (`\r` を含む)。
    private var partialRewrites = false

    static let wrapOff = "\u{1B}[?7l"
    static let wrapOn = "\u{1B}[?7h"
    /// 行頭へ戻り、カーソルから画面の終わりまでを消す。
    static let eraseBelow = "\r\u{1B}[J"
    static let eraseLine = "\r\u{1B}[2K"

    /// 状態欄を描いているか。
    var isDrawn: Bool { !drawn.isEmpty }

    /// 描いた状態欄を、消さずに忘れる。端末の上で別のものが書かれた後 (止められて再開した後の
    /// シェルの行) に、その上を消さないため。改行の無い断片も、もう続きではないので手放す。
    mutating func forget() {
        drawn = []
        partialOwner = nil
        partialRewrites = false
    }

    /// 描いている状態欄を消す列。桁数は**いまの**幅。
    mutating func erase(columns: Int) -> String {
        guard !drawn.isEmpty else { return "" }
        let width = max(1, columns)
        // 端末が行を詰め直すと、幅を越えた行は複数の物理行になる
        let rows = drawn.reduce(0) { $0 + max(1, ($1 + width - 1) / width) }
        drawn = []
        let up = rows - 1
        return (up > 0 ? "\r\u{1B}[\(up)A" : "") + Self.eraseBelow
    }

    /// 状態欄を描く列。改行の無い断片が出ている間は描かない。
    ///
    /// - Parameter lines: 描く行 (色の制御列を含んでよい)。幅は `cells` が持つ。
    mutating func draw(_ lines: [(text: String, cells: Int)], columns: Int) -> String {
        guard partialOwner == nil, !lines.isEmpty else { return "" }
        var out = erase(columns: columns)
        out += Self.wrapOff + lines.map(\.text).joined(separator: "\n") + Self.wrapOn
        drawn = lines.map { min($0.cells, max(1, columns - 1)) }
        return out
    }

    /// 書き手の出力を書く列 (状態欄は消すだけで描き直さない — 呼び手が続けて ``draw(_:columns:)``)。
    ///
    /// 改行で終わらない残りは改行の無い断片として持つ。道具の行は呼び手が改行で閉じて渡す。
    mutating func write(_ bytes: [UInt8], from source: Source, columns: Int) -> [UInt8] {
        guard !bytes.isEmpty else { return [] }
        var out = Array(erase(columns: columns).utf8)
        if let owner = partialOwner, owner != source {
            out += Array((partialRewrites ? Self.eraseLine : "\n").utf8)
            partialOwner = nil
            partialRewrites = false
        }
        out += bytes
        if let lastNewline = bytes.lastIndex(of: Self.lineFeed) {
            let rest = bytes[(lastNewline + 1)...]
            if rest.isEmpty {
                partialOwner = nil
                partialRewrites = false
            } else {
                partialOwner = source
                partialRewrites = rest.contains(Self.carriageReturn)
            }
        } else {
            if partialOwner == nil { partialRewrites = false }
            partialOwner = source
            partialRewrites = partialRewrites || bytes.contains(Self.carriageReturn)
        }
        return out
    }

    /// ``write(_:from:columns:)`` を文字列で。道具の行と検査が使う。
    mutating func write(_ text: String, from source: Source, columns: Int) -> String {
        String(decoding: write(Array(text.utf8), from: source, columns: columns), as: UTF8.self)
    }

    static let lineFeed = UInt8(ascii: "\n")
    static let carriageReturn = UInt8(ascii: "\r")

    /// 終わる列。状態欄を消し、改行の無い断片が残っていれば改行で閉じる (書き換えの行なら消す)。
    mutating func close(columns: Int) -> String {
        var out = erase(columns: columns)
        if partialOwner != nil {
            out += partialRewrites ? Self.eraseLine : "\n"
        }
        partialOwner = nil
        partialRewrites = false
        return out
    }
}
