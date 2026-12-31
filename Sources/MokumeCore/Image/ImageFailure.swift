// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 画像を読む・作るときに起こりうる失敗。
///
/// 起こりうる失敗が列挙できるので typed throws で運ぶ ([ADR-0010] 決定 7)。
/// **読み込みは投げる** — 失敗したら別の方法を選ぶ判断が要るので、通知なしに既定へ
/// フォールバックしてはいけない ([ADR-0020] 決定 5)。
///
/// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
/// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
public enum ImageFailure: Error, Equatable, Sendable {
    /// その名前のアセットが見つからない。
    case notFound(path: String, searched: [String])
    /// 見つかったが、開けない。`location` は名前が解けた場所 (`..` を解決したもの)、`reason` は
    /// OS が返した開けなかった事情 (ディレクトリだった・読む権利が無い、など)。中身の形式とは
    /// 関係が無いので、直すのは `location` にあるものの場所か権利である
    /// (``DataFailure/unopenable(path:location:reason:)`` と同じ形・
    /// [#2358](https://github.com/mokume-metal/mokume/issues/2358))。
    ///
    /// **親のフォルダに入れず、在るかを確かめられない場合も、この case で運ぶ** — `location` は確かめられ
    /// なかった場所で、`reason` は `cannot tell whether it exists (Permission denied)` の形になる。説明は
    /// 「見つかった」と言わず、アセットの宣言の助言も出さない ([#2838](https://github.com/mokume-metal/mokume/issues/2838))。
    case unopenable(path: String, location: String, reason: String)
    /// 開けたが、画像として読めない。
    case undecodable(path: String)
    /// GPU 側へ置けない — 読めたがメモリが足りない、あるいは辺が 1 を割るかテクスチャの上限より大きい。
    ///
    /// **下の端も同じ case で運ぶ。** 呼ぶ側がすることは上限を越えたときと同じ (要求する大きさを
    /// 直す) で、分けても選び分ける先が無い (``RenderFailure/invalidSize(width:height:)`` と
    /// 同じ理由・[#1642](https://github.com/mokume-metal/mokume/issues/1642))。
    case unplaceable(width: Int, height: Int)
    /// 書き出せなかった。`path` は要求した行き先、`reason` は書けなかった事情 (ディレクトリが無い・書く権利が
    /// 無いなど)。``Image/save(_:)`` と、`.png` で終わらない URL を渡された `SketchRuntime.renderFrame(to:)` が投げる
    /// (``DataFailure/unwritable(path:reason:)`` と同じ形)。
    case unwritable(path: String, reason: String)
    /// URL から画像を受け取れなかった。`url` は渡された名前、`reason` は受け取れなかった事情 (繋がらない・
    /// 時間切れ・サーバが 2xx 以外の状態で答えた、など)。受け取った本文が画像として読めないときは、
    /// この case でなく ``undecodable(path:)`` で投げる (``DataFailure/unreachable(url:reason:)`` と
    /// 同じ形・[#3715](https://github.com/mokume-metal/mokume/issues/3715))。
    case unreachable(url: String, reason: String)
    /// 実行中のスケッチを取得できない所で、この型を投げるアセットを読む API を呼んだ。`call` は呼んだ API の名前
    /// (`"loadImage(_:)"` など)。返すものを実行中のスケッチからしか作れないので、`setup()` などから呼び直す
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
    ///
    /// **カメラの口 (MokumeCamera の `createCapture`) は、作ったものを走っている実行へ足すので、スケッチ自身のメソッドとして
    /// 呼んでも、`setup()`・`draw()`・入力のコールバックの外 (`Task`・`Task.detached`・ホストのコード) ではこの場合になる。**
    /// 文面も、足せないことを言う。
    case notRunning(call: String)
}

extension ImageFailure: CustomStringConvertible {
    public var description: String {
        switch self {
        case .notFound(let path, let searched):
            // **切り分けの言葉を必ず添える。** 資材が読めない不具合は、描画側が
            // 正しく動いているのに絵にならない形で現れるので、実装を疑うと当たりが
            // 外れる。宣言の抜けを先に確かめられるようにする
            return """
                Cannot find "\(path)".
                Looked in:
                \(searched.map { "  - \($0)" }.joined(separator: "\n"))
                If you did put it there, check that the package declares where its resources are \
                (`.executableTarget(..., resources: [.copy("assets")])`). \
                Without that declaration the build still passes quietly, and the file just cannot \
                be read at run time
                """
        case .unopenable(let path, let location, let reason):
            return AssetOpening.notice(path: path, location: location, reason: reason)
        case .undecodable(let path):
            return "\"\(path)\" cannot be read as an image. Check that the format is one mokume handles"
        case .unplaceable(let width, let height):
            return """
                Cannot place a \(width)x\(height) image on the GPU.
                A side has to be at least 1 and at most \(RenderDevice.maxTextureSide) pixels — \
                check that it is within that
                """
        case .unwritable(let path, let reason):
            return "Cannot write \"\(path)\": \(reason)"
        case .unreachable(let url, let reason):
            return "Cannot read \"\(url)\": \(reason)"
        case .notRunning(let call):
            return OutsideRun.notRunningNotice(call)
        }
    }
}
