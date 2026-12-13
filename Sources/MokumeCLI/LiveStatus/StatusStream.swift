// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeCore

/// 子の出力から、状態欄への答え (``TerminalStatusRecord`` の OSC) を抜き取る。
///
/// **断片の境目で割れた答えも拾う。** 読んだ断片の末尾が答えの頭の途中なら、続きが来るまで持つ。
/// 答えでない制御列 (色・作品が書いた別の OSC) はそのまま通す。終わりの無いまま長すぎる答え
/// (``limit`` を越える) は捨てる — 作品の出力をいつまでも止めない。
nonisolated struct StatusStream {
    /// 抜き取った後の 1 片。
    enum Piece: Equatable {
        /// 端末へ流す出力。
        case text(Data)
        /// 読めた答え。
        case record(TerminalStatusRecord)
    }

    /// 答えの中身の上限。実際の答えは 150 バイトほど。
    static let limit = 4096

    private static let introducer = TerminalStatusRecord.introducer

    /// 答えの頭の途中か、答えの中にいるときに持っている分。
    private var held: [UInt8] = []
    /// 答えの中にいるか (頭を読み終えた)。
    private var inside = false

    /// 断片を足し、流す出力と答えを順に返す。
    mutating func feed(_ chunk: Data) -> [Piece] {
        var pieces: [Piece] = []
        var text: [UInt8] = []
        func flushText() {
            if !text.isEmpty { pieces.append(.text(Data(text))) }
            text = []
        }
        for byte in chunk {
            if inside {
                if byte == TerminalStatusRecord.terminator {
                    flushText()
                    if let record = TerminalStatusRecord.decode(held) { pieces.append(.record(record)) }
                    held = []
                    inside = false
                } else if held.count >= Self.limit {
                    // 終わらない答えは捨て、以後は素の出力として扱う
                    held = []
                    inside = false
                    text.append(byte)
                } else {
                    held.append(byte)
                }
                continue
            }
            if !held.isEmpty || byte == Self.introducer[0] {
                held.append(byte)
                if held.count == Self.introducer.count, held == Self.introducer {
                    held = []
                    inside = true
                } else if !Self.introducer.starts(with: held) {
                    // 答えの頭ではなかった。持っていた分を流し、最後の 1 バイトから見直す
                    let last = held.removeLast()
                    text.append(contentsOf: held)
                    held = []
                    if last == Self.introducer[0] { held = [last] } else { text.append(last) }
                }
                continue
            }
            text.append(byte)
        }
        flushText()
        return pieces
    }

    /// 終わりに持っていた、答えにならなかった頭の途中。答えの中で終わったものは捨てる。
    mutating func finish() -> Data? {
        defer {
            held = []
            inside = false
        }
        return inside || held.isEmpty ? nil : Data(held)
    }
}
