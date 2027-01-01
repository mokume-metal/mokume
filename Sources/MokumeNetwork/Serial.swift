// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore

/// シリアルポートから行を受信する入力ソース。``Sketch/createSerial(_:baudRate:)`` が作り、実行中の
/// スケッチへ追加する。
///
/// 毎フレーム呼ぶ API は無い。`draw()` の前に、前のフレームの後に届いた行が**全部**、届いた順に
/// ``lines`` へ入っている ([ADR-0024] 決定 6)。最新の 1 つだけではないので、1 フレームの間に
/// 何行届いても取りこぼさない ([ADR-0028] 決定 2 の取りこぼさないキュー (`ExternalQueue`))。
///
/// ```swift
/// final class Knob: Sketch {
///     var port: Serial?
///     var x: Float = 0
///     func setup() throws {
///         if let first = serialPorts().first { port = try createSerial(first, baudRate: 9600) }
///     }
///     func draw() {
///         background(0)
///         for line in port?.lines ?? [] {
///             if let value = Float(line) { x = value / 1023 * width }
///         }
///         circle(x, height / 2, 60)
///         if port?.state == .disconnected { text("切断", 10, 20) }
///     }
/// }
/// ```
///
/// Arduino には `Serial.begin(9600)` と `Serial.println(analogRead(A0))` を書き込んでおく。
/// ノブを回すと円が左右に動き、USB を切断すると円が止まって「切断」と出る。再接続すれば、また動く。
///
/// **Processing の `Serial` (`processing.serial`) に当たる。** 受信したものは、Processing の
/// `readStringUntil('\n')` / `bufferUntil` で引き出す形ではなく、フレームごとに ``lines`` で読む
/// ([ADR-0010] 決定 5 — 取りこぼすと意味が変わるイベントの列は、取りこぼさない列にバッファしてフレームで読む)。
/// 送る向き (Processing の `write`) は持たない。
///
/// ## 1 行
///
/// 改行 (`\n`) で切った 1 行が 1 つの文字列になる。`Serial.println` が送る `\r\n` の `\r` は取り除く
/// ので、`"512"` がそのまま `Float(line)` で読める。ルールは TCP の行 (``TCPServer``) と同じで、
/// UTF-8 として読めない行と 64 KiB を超える行は破棄して数え、バッファに入りきらずに破棄した数 (1 フレームに
/// 4096 行を超えて届いたとき) と合わせて、次のフレームで診断に出す。
///
/// - 開いた時点で相手が行の途中を送っていれば、最初の 1 行は途中から始まる。多くの Arduino は
///   開かれるとリセットされて始めから送るので、起きない
/// - 行の途中で切断されたら、その残りは渡さずに、読めなかった数に入れる。途中で切れた値
///   (`"1023"` の `"10"`) を通知なしに別の数として渡さないためである
///
/// ## 来ないことには理由がある
///
/// 届かないとき、``state`` がその理由を報告する。`observe` の応答の `inputs` にも同じものが載る
/// ([ADR-0028] 決定 4)。OS の許可は要らない。
///
/// | 状態 | いつ |
/// | --- | --- |
/// | ``SourceState/running`` | 受信している |
/// | ``SourceState/unavailable`` | 開く途中か、ポートが接続されていないか、他のアプリ (Arduino IDE のシリアルモニタなど) が使っている。接続されたら・空けば受信を始める |
/// | ``SourceState/disconnected`` | 受信していたポートが切断された。再接続すれば受信を始める |
/// | ``SourceState/stopped`` | ``stop()`` した (追加し直しても戻らない)。ランタイムが外した (``SketchPart/detach(_:)-(Inlet)``) だけなら、追加し直せば受信を始める |
///
/// 接続されていない・使用中・開けないときは、理由ごとに 1 度だけ診断に出す。受信を始めたら、
/// また出力できるように戻る。**デバイスがボーレートを受け付けないときだけは、開き直さない** — 開くたびに
/// 多くの Arduino がリセットされるからである。ボーレートを直して、スケッチを始め直す。
///
/// ## 記録と再生
///
/// 実行の記録 (`mokume run --record`) には、届いた行が、取り出したフレームの番号と時刻つきで載る。``Sketch/serialPorts()``
/// の一覧も、変わった呼び出しの分が載る。記録の再生 (`mokume replay`) では**繋がっているポートを調べず、ポートも
/// 開かない** — ``Sketch/serialPorts()`` は記録した実行が見た一覧を返し、記録した実行が受けた行が、同じフレームの
/// ``lines`` に入る。記録に載るポートの識別子と名前は、そのまま載る (人に渡す前に見る)。
///
/// ``state`` (``report`` の状態も) は、変わったフレームの分だけ載り、再生では
/// 同じフレームに同じ値を返す。そのため、**記録か再生をしている実行では、これらが変わるのはフレームの頭だけ**になる
/// (デバイスや相手の側で起きた変化が見えるのは、最大 1 フレーム遅れる)。``SketchPart/noLoop()`` で止めている間は、次に描く
/// フレームまで変わらない。``stop()`` した結果は、どの実行でもすぐ見える。
///
/// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
/// [ADR-0024]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0024-extension-seams.md
/// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
public final class Serial: Inlet, @MainActor StatefulInlet {
    /// このフレームの前に届いた行。届いた順。何も届いていなければ空。
    public private(set) var lines: [String] = []

    let input: ExternalQueue<String>
    let source: any MessageSource<String>
    @OwningSketch private var owner: (any Sketch)?
    /// 利用者が ``stop()`` を呼んだ。**足し直しの ``open()`` でも戻さない** (利用者の意思として粘る)。
    private var stoppedByUser = false
    /// 記録か再生をしている実行で、スケッチへ見せる状態。記録した行を流す出どころでは `nil`。
    package let recordedState: RecordedSourceState?

    /// - Parameters:
    ///   - input: 列。検査が知らせの行き先を差し替えるときに渡す。省けば `name` で作る。
    init(
        name: String, source: any MessageSource<String>, owner: (any Sketch)?,
        input: ExternalQueue<String>? = nil
    ) {
        self.source = source
        self.owner = owner
        self.input = input ?? ExternalQueue(name: name, state: .unavailable)
        recordedState = source is RecordedSource<String> ? nil : RecordedSourceState(name: name)
    }

    /// 入力元の状態。
    ///
    /// 実行の記録に載る。記録か再生をしている実行では、変わるのはフレームの頭だけになる (型の説明の「記録と再生」)。
    public var state: SourceState { recordedState?.status(live: liveStatus).state ?? input.state }

    package var liveStatus: SourceStatus { SourceStatus(state: input.state) }

    /// 最後に行が届いたフレーム。まだ 1 行も届いていなければ `nil`。
    public var lastArrival: Arrival? { input.lastArrival }

    /// 止める。ポートを閉じ、以後 ``lines`` は空のまま。閉じたポートは、他のアプリ (Arduino IDE の
    /// 書き込みなど) が開けるようになる。
    ///
    /// **利用者が止めたものは、追加し直しても止まったままである。** ``SketchPart/attach(_:)-(Inlet)`` で追加し直しても、
    /// ポートを開かず ``lines`` は空のままで、``state`` は ``SourceState/stopped`` のまま (止めたのは利用者の意思なので、
    /// 追加し直しで戻さない)。受信を始めるには、新しく作る。
    ///
    /// **ランタイムが外した場合は別である。** ``SketchPart/detach(_:)-(Inlet)`` で外しただけ (``stop()`` は呼んで
    /// いない) なら、``SketchPart/attach(_:)-(Inlet)`` で追加し直せば、また受信を始める。実行が終わったものは追加し直す先が無い。
    ///
    /// `setup()`・`draw()`・入力のコールバックの中から呼ぶ (``SketchPart/detach(_:)-(Inlet)`` と同じ)。
    /// 実行中のスケッチの中で開始した `Task` からも止まる。外 (実行の外で作ったスケッチの初期化子の中・終了処理の後) で呼ぶと何もせず、`Serial.stop()` のように型名を付けた名前で 1 度だけ警告する。
    public func stop() {
        // 印は、外す頼みが実行に届いたときだけ立てる。外で呼んで警告だけ出した回に立てると、走っているポートが止まる
        if owner?.detach(self, calledAs: "Serial.stop()") == true { stoppedByUser = true }
    }

    // MARK: - Inlet

    public func open() throws {
        // 足し直しでも呼ばれる (``close()`` の後の 2 度目)。利用者が ``stop()`` したものは開き直さない
        guard !stoppedByUser else { return }
        source.start(into: input)
    }

    public func supply() {
        source.pump(into: input)
        lines = input.take()
    }

    public func close() {
        source.stop()
        input.setState(.stopped)
        // 届いて読まれなかった行は捨てる。足し直した最初の ``supply()`` に、外す前のものを出さない
        input.discardWaiting()
        lines = []
        recordedState?.closed()
    }

    /// 入力元の名前と状態。
    ///
    /// 状態は ``state`` と同じ値 (記録か再生をしている実行では、変わるのはフレームの頭だけ)。
    public var report: SourceReport? { recordedState?.report(input.report) ?? input.report }
}
