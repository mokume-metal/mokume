// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 文字列・表・JSON・XML・SVG を読む・書くときに起こりうる失敗。
///
/// SVG (``SketchPart/loadShape(_:)``) は XML の文字なので同じ型で運ぶ。XML として壊れているときと、
/// ルート要素が `<svg>` でないときが ``malformed(path:line:reason:)`` になる。
///
/// 起こりうる失敗が列挙できるので typed throws で運ぶ ([ADR-0010] 決定 7)。
/// **読み込みと書き出しは投げる** — 失敗したら別の方法を選ぶ判断が要るので、通知なしにに既定へ
/// フォールバックしてはいけない ([ADR-0020] 決定 5)。読んだ表から値を取り出す関数 (``TableRow/getFloat(_:)-(String)``
/// など) は投げない。
///
/// **壊れたファイルは、壊れたまま読まない。** 閉じない引用符や列の数が合わない行を、
/// 詰めたり捨てたりして読み進めると、値が 1 つずつずれた表が通知なしに返る。どの行で
/// 壊れていたかを添えて投げる (``malformed(path:line:reason:)``)。URL から読んだ本文も
/// 同じで、届いたが壊れている本文はファイルと同じ case で投げる。
///
/// **ファイルを読めなかった事情は、どこで止まったかで分ける** — 直す所がそれぞれ違うため。
///
/// - 名前が在るファイルに解けない (``notFound(path:searched:)``): ファイルの配置を直す
/// - 解けたが開けない・入れずに在るかを確かめられない (``unopenable(path:location:reason:)``): ディレクトリ
///   だったなら配置を、読む権利が無い (親のフォルダに入る権利が無いことも含む) なら権利を直す
/// - 開けたが、中身が UTF-8 の文字でない (``unreadable(path:)``): UTF-8 で保存し直す
/// - 文字だが、形が壊れている (``malformed(path:line:reason:)``): 中身を直す
///
/// `path` は関数に渡した名前で、URL から読んだときはその URL である。
///
/// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
/// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
public enum DataFailure: Error, Equatable, Sendable {
    /// その名前のファイルが見つからない。`searched` は探した場所を、探した順に並べたもの。
    case notFound(path: String, searched: [String])
    /// 見つかったが、開けない。`location` は名前が解けた場所 (`..` を正規化したもの)、`reason` は
    /// OS が返した開けなかった事情 (ディレクトリだった・読む権利が無い、など)。中身の文字の
    /// 符号化とは関係が無いので、直すのは `location` にあるものの配置か権利である。
    ///
    /// 相対の名前は複数の場所を探して解く (``SketchPart/assetURL(_:)``) ので、渡した名前 (`path`)
    /// だけでは、どこにあるものを直せばよいかが分からない。説明には解けた場所が載る。
    ///
    /// **親のフォルダに入れず、在るかを確かめられない場合も、この case で運ぶ** — `location` は確かめられ
    /// なかった場所で、`reason` は `cannot tell whether it exists (Permission denied)` の形になる。説明は
    /// 「見つかった」と言わず、リソースの宣言についての助言も出さない ([#2838](https://github.com/mokume-metal/mokume/issues/2838))。
    case unopenable(path: String, location: String, reason: String)
    /// 中身 (開けたファイル・URL から受け取った本文) を、UTF-8 の文字として読めない。
    case unreadable(path: String)
    /// 文字としては読めたが、形が壊れている。`line` は壊れていた行で、1 から数える。
    case malformed(path: String, line: Int, reason: String)
    /// 書き出せなかった。`reason` は書けなかった事情 (ディレクトリが無い・書く権利が無いなど)。
    case unwritable(path: String, reason: String)
    /// URL から本文を受け取れなかった。`reason` は受け取れなかった事情 (繋がらない・
    /// 時間切れ・サーバが 2xx 以外の状態で答えた、など)。
    case unreachable(url: String, reason: String)
    /// 実行中のスケッチを取得できない場所で、この型を投げるリソース関数を呼んだ。`call` は呼んだ関数の名前
    /// (`"loadShape(_:)"` など)。返すものを実行中のスケッチからしか作れないので、`setup()` などから呼び直す
    /// ([#2683](https://github.com/mokume-metal/mokume/issues/2683))。
    ///
    /// 実行中のスケッチを取得できるのは、`setup()`・`draw()`・入力のコールバックの中と、``Sketch`` に準拠した
    /// スケッチ自身のメソッドとして呼んだとき (そのスケッチを走らせている実行が後片付けを終えるまでは、`Task` や
    /// `Task.detached` の中からも) である。部品 (``SketchPart`` に準拠した値の型) から外で呼んだときは、ウィンドウに
    /// 映しているスケッチがちょうど 1 つならそれを使う。待つ読み込み (`request…`) は、実行の中で生成した `Task`
    /// からなら実行が終わった後も取れる。取れないのは、実行が始まる前 (実行の外で作ったスケッチの初期化子の中など)・後片付けの後と、映しているスケッチが
    /// 無いか 2 つ以上のときの部品・スケッチの型 (`Self`) からである。**名前に反して、スケッチが走っている最中にも起こる** — 部品から、
    /// `draw()` で生成した `Task` の中で同期の API を呼び、ウィンドウに映しているスケッチがちょうど 1 つでない
    /// (ウィンドウを開かずに書き出している、など) とこの場合になる ([#1322](https://github.com/mokume-metal/mokume/issues/1322)
    /// と同じ事情)。
    case notRunning(call: String)
}

extension DataFailure: CustomStringConvertible {
    public var description: String {
        switch self {
        case .notFound(let path, let searched):
            AssetFailure.notFound(path: path, searched: searched).description
        case .unopenable(let path, let location, let reason):
            AssetOpening.notice(path: path, location: location, reason: reason)
        case .unreadable(let path):
            "\"\(path)\" cannot be read as UTF-8 text. Check that the file is saved as UTF-8"
        case .malformed(let path, let line, let reason):
            "\"\(path)\" is broken at line \(line): \(reason)"
        case .unwritable(let path, let reason):
            "Cannot write \"\(path)\": \(reason)"
        case .unreachable(let url, let reason):
            "Cannot read \"\(url)\": \(reason)"
        case .notRunning(let call):
            OutsideRun.notRunningNotice(call)
        }
    }
}
