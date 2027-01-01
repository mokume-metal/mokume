// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Metal
import MokumeDiagnostics

/// CPU と GPU で分け合う数の並び。
///
/// 使い方は ``SketchPart/makeNumbers(count:)`` にある。
///
/// ## 読む方法は 1 つしかない
///
/// **この型に読む API は無い。** 値を取り出す方法は ``SketchPart/read(_:)`` だけで、そこは必ず
/// 計算の完了まで待つ。同じメモリを見ているので値は「読めて」しまうが、それが計算の前
/// なのか後なのかは呼んだ側に分からず、絵か音がおかしくなって初めて気付く形になる。
///
/// **読める時刻を型で表すことはできない** — 読めない `Float` は作れない。代わりに
/// 値へ届く経路を同期する 1 本だけにして、[ADR-0023] 決定 3 の「読める時刻が決まって
/// いない API を公開しない」を**到達経路**で守っている。
///
/// 書く向き (CPU → GPU) は、フレームの外でも中でも意味が変わらないのでここで開ける。
/// **書く API は待たない** — 値はバッファに積まれ、次のフラッシュか読み戻しが GPU 側へ届ける
/// ([#749])。
///
/// ## 読む側ごとに、効く時刻が違う
///
/// 書いた値を読むものは 2 つあり、**どの時点の中身を読むかが違う**。計算は要求した時点、図形は
/// フラッシュの時点である ([#1687]・[#1844])。
///
/// **計算には、要求した順に効く。** 書いた後に要求した計算は書いた値を、**書く前に要求した計算は
/// 書く前の中身を**読む。書く前に要求した計算がこの並びへ書いても、後から書いた値が残る。
/// ``SketchPart/read(_:)`` を挟んでも挟まなくても、グラフィックス (``SketchPart/createGraphics(_:_:)``) を
/// またいでも同じである。
///
/// 書く前に要求した計算がこの並びに触れるときだけ、書く API はその計算を先に GPU へ送る (完了は
/// 待たない)。1 フレームに 1 度だけ書いてから要求する書き方なら、送る回数も待ちも変わらない。
/// **同じ並びへの書き込みと計算の要求を 1 フレームに繰り返すと、2 回目からは書くたびに先の要求を送る** —
/// 送るたびにフレームのリングバッファを 1 つ進めるので、繰り返しがリングの深さを越えると、書く API が GPU を待つ。
/// 繰り返す値は、並びの別の番地へ書いて 1 度に要求するほうが速い。
///
/// **図形には、フラッシュの時点の中身が効く。** ``SketchPart/numbers(_:)`` で渡した並びを読む図形は、
/// 置いた順ではなく、それを置いたキャンバスがフラッシュされる時点の中身で描かれる。図形は並びの値をコピーせず
/// 並びそのものを持ち、書いた値はフラッシュが GPU 側のコピーで届けるので、**同じフレームで
/// 書き換えれば、先に置いた図形も後の値で描かれる**。``Image`` は、描いた後で書き換えても、その
/// フレームには書き換えた後の絵が出る。それと同じ理屈である ([#749])。
///
/// <!-- example: 文脈 let level: Numbers -->
/// <!-- example: 文脈 let paint: Shader -->
/// <!-- example: 文脈 init() throws { level = try Self.makeNumbers(count: 1); paint = try Self.createShader("float4 paint(Fragment in, Values values) { return float4(float3(in.numbers[0]), 1); }") } -->
/// ```swift
/// func draw() {
///     shader(paint)
///     numbers(level)
///     level.set(1, at: 0)
///     rect(0, 0, 80, 160)
///     level.set(0.25, at: 0)
///     rect(80, 0, 80, 160)  // 左も右も、0.25 で描かれる
/// }
/// ```
///
/// 途中でフラッシュを挟めば、その時点の中身でフラッシュされる。画素を読む API (``SketchPart/loadPixels()``・
/// ``SketchPart/get(_:_:)`` など) は、そこまでに置いた図形をその場でフラッシュするので、**挟む前に置いた
/// 図形は、挟んだ後に書いた値を読まない**。挟まなければ読む。フラッシュの時点が早まるだけで、理屈は
/// 同じである (``SketchPart/pixels`` の「いつの絵が読めるか」)。
///
/// **シェーダの値 (``Shader/set(_:_:)-(_,ShaderValue)``) とは向きが逆である。** あちらは置いた時点の
/// 値を持つので、変える前に置いた図形は変える前の値で描かれる。値を変えながら同じシェーダで描き分け
/// たいときは、並びを別に作って、図形ごとに ``SketchPart/numbers(_:)`` で渡す。
///
/// [#749]: https://github.com/mokume-metal/mokume/issues/749
/// [#1687]: https://github.com/mokume-metal/mokume/issues/1687
/// [#1844]: https://github.com/mokume-metal/mokume/issues/1844
///
/// [ADR-0023]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0023-frame-stages-and-outputs.md
// `isolated deinit` を持つ型は隔離を明示する。**理由は `RenderDevice` の冒頭が持つ**
// (release のテストビルドでは既定隔離が取り込み側から見失われる・#761)。
@MainActor public final class Numbers {
    /// 並びの長さ。
    public let count: Int

    /// 実体。**同じメモリを GPU も見る** (統一メモリの機械でしか成立しない)。
    let storage: any MTLBuffer

    /// 控えの登録先と、逃げ道で待つ相手。
    let gpu: RenderDevice

    private var warnedOutOfRange = false

    /// 取り出し先。**1 度だけ確保して詰め直す** ([ADR-0023] 決定 5 が「読み戻しの置き場」を
    /// 名指ししている — 毎フレーム走る経路がフレームごとに確保しない)。
    ///
    /// 読まれるまで確保しない。読まないスケッチはこの置き場を持たない。
    private var readback: [Float] = []

    /// 取り出し先を確保した回数。**読み続けても 1 のままであることを検査が見る。**
    private(set) var readbackAllocations = 0

    init(gpu: RenderDevice, count: Int) throws(RenderFailure) {
        // **1 を割る数は断る。黙って 1 個へ丸めない** (ADR-0020 決定 5・#1642)。確保の失敗
        // (`bufferUnavailable`) とは文面を分ける — こちらは頼み方の誤りで、減らしても直らない
        guard count >= 1 else { throw .invalidCount(count) }
        // **数え切れない指定は、確保の失敗として返す** (ADR-0020 決定 5 — 資源の生成は
        // 投げる・#1589)。掛け算が回り込むと、上限の検めより先にプロセスごと落ちる。
        // 粒の置き場もここを通るので、守りはこの 1 か所に置く
        let (byteCount, overflowed) = count.multipliedReportingOverflow(
            by: MemoryLayout<Float>.stride)
        guard !overflowed else { throw .bufferUnavailable(byteCount: Int.max) }
        self.count = count
        self.storage = try gpu.makeReadableBuffer(byteCount: byteCount)
        self.gpu = gpu
        // **置き場へ直に埋める。** いま確保したばかりの置き場を GPU はまだ知らないので、
        // 読み終わるのを待つ相手が居ない。書く口 (`fill(_:)`) は控えに積むだけなので、
        // 通すと影を確保し、最初の描き切りまで置き場が埋まらない
        let contents = self.contents
        for index in 0..<count { contents[index] = 0 }
    }

    /// **置き場を常駐から退かせる** ([#738])。常駐の集合が抱えている限り、並びを
    /// 手放しても解放されない。
    ///
    /// [#738]: https://github.com/mokume-metal/mokume/issues/738
    isolated deinit { gpu.retire(storage) }

    // MARK: 控え

    /// CPU の影。**書く口はここへ書き、GPU の置き場へは触らない** ([#749])。
    ///
    /// 描き切りは GPU の完了を待たずに返る (#727) ので、前のフレームの計算がまだこの
    /// 並びを読み書きしているかもしれない。その場で置き場へ書くには投入済みの全部を
    /// 待つしかなく、毎フレーム書くスケッチでは CPU と GPU の重なりが消えていた。影と
    /// 汚れ区間を控えにしておけば、描き切りが GPU 側のコピーで届けるので、書く口は待たない。
    ///
    /// **意味を持つのは汚れ区間の中だけ**である。区間の外は GPU の計算が書き換えている
    /// かもしれないので、影の値を届けてはならない。初めて書いたときに 1 度だけ確保する
    /// (毎フレーム走る経路で確保しない — [ADR-0023] 決定 5)。
    ///
    /// [#749]: https://github.com/mokume-metal/mokume/issues/749
    private var shadow: [Float] = []

    /// 影を確保した回数。**書き続けても 1 のままであることを検査が見る。**
    private(set) var shadowAllocations = 0

    /// まだ届けていない区間。**番号の順に並び、重なりも隣接もしない。**
    ///
    /// 重ならないことが要るのは、届けるコピーどうしの実行順に頼らないためである。同じ番地を
    /// 2 度書いたら、影の上で後の値が勝つ。
    private var dirty: [Range<Int>] = []

    /// 汚れ区間の上限。**超えたら、その場で待って直接書く** (``uploadDirectly()``)。
    ///
    /// 飛び飛びに書く形 (10 万個を散らして `set(_:at:)` する) では区間の数だけコピーが
    /// 積まれ、区間を畳む費用も増える。そういう書き方にだけ今までの形 (待ってから書く) を
    /// 残す。検査が差し替える。
    var dirtyRangeLimit = 256

    /// 投入に載せて届けた区間のうち、結末がまだ届いていないもの ([#2199])。投入ごとに
    /// ``inFlightRanges`` の `start` から `count` 本。**置き場は持ち回る** — 毎フレーム届ける並びで確保しない。
    ///
    /// [#2199]: https://github.com/mokume-metal/mokume/issues/2199
    private var inFlight: [(submission: UInt64, start: Int, count: Int)] = []
    private var inFlightRanges: [Range<Int>] = []
    /// 計算がこの並びへ書いた最後の投入の番号 ([#2199])。打ち切りの後に書いていれば届け直さない。
    private var lastGPUWrite: UInt64 = 0

    /// 書き込みの世代。書くたびに進む。
    private(set) var writeGeneration: UInt64 = 0

    var isQueuedForUpload = false

    /// 逃げ道で直接書いた回数。**検査が読む。**
    private(set) var directUploads = 0

    /// 未投入の計算の頼みが、この並びを名指ししているかもしれない。**立ちすぎる側にしか
    /// 間違えない印** ([#1687])。
    ///
    /// 頼む口 (`Canvas.compute`) が束ねる並びごとに立て、書く口が登録簿を引いて下ろす。下りて
    /// いる間の書き込みは登録簿を引かない — 書く口は 1 フレームに何万回も呼ばれうるので、
    /// 頼みに名指しされない並びへの書き込みは、印を 1 つ見るだけで抜ける。
    ///
    /// [#1687]: https://github.com/mokume-metal/mokume/issues/1687
    var mayBeNamedByPendingComputations = false

    /// 区間 `start..<(start + count)` を控えの上で書く。**書く口はすべてここを通す。**
    ///
    /// **`body` は区間を 1 つ残らず書く。** 書かなかった番地にも影の古い値が届き、GPU の
    /// 計算が書いた値を潰す。
    func write(
        at start: Int, count written: Int, _ body: (UnsafeMutableBufferPointer<Float>) -> Void
    ) {
        guard written > 0 else { return }
        // **影へ書く前に、書く前に頼んだ計算を先に送る** (#1687)。早い投入は、その時点の控えを
        // 計算より先に届けるので、送ってから影へ書けば、先の計算は書く前の中身を読む
        if mayBeNamedByPendingComputations { submitComputationsAskedBeforeWriting() }
        if shadow.count != count {
            shadow = Array(repeating: 0, count: count)
            shadowAllocations += 1
        }
        shadow.withUnsafeMutableBufferPointer { all in
            body(UnsafeMutableBufferPointer(rebasing: all[start..<(start + written)]))
        }
        markDirty(start..<(start + written))
        writeGeneration &+= 1
        gpu.pendingUploads.enqueue(self)
        // 細切れすぎる書き込みだけは、ここで待って届ける。待てなければ控えに残す (#934)
        if dirty.count > dirtyRangeLimit, let uploaded = uploadDirectly() {
            markUploaded(through: uploaded, by: nil)
        }
    }

    /// この並びに触れる未投入の計算を、どの面のものでも (書いた面のものも) いま投入する ([#1687])。
    ///
    /// 書き込みは「この並びへ書く頼み」として登録簿を引く — 先に読んだ計算も先に書いた計算も、
    /// 書く前に走らねばならない (``ComputeAccess/mustPrecede(_:)``)。描いていない面と、閉じ忘れて
    /// 捨てられる描き場所の頼みは、登録簿の答え (`pendingAccess`) が除く。
    ///
    /// **引いたら印を下ろす。** 当たった頼みは投入されたので、残る頼みはこの並びに触れない。投入に
    /// 失敗した面は溜めたまま残るが、そのフレームの間は試し直さない約束 (`submitPendingComputations()`)
    /// なので、引き直しても何もしない。
    ///
    /// [#1687]: https://github.com/mokume-metal/mokume/issues/1687
    private func submitComputationsAskedBeforeWriting() {
        mayBeNamedByPendingComputations = false
        for holder in gpu.pendingComputationHolders.holders(
            mustPrecede: ComputeAccess(writes: [ObjectIdentifier(self)]), except: nil)
        {
            holder.submitPendingComputations()
        }
    }

    /// 汚れ区間に `range` を足す。触れる区間 (重なる・隣接する) は 1 つに畳む。
    private func markDirty(_ range: Range<Int>) {
        // **末尾に続く形がいちばん多い** (先頭から順に書く・粒を環の順に置く)。末尾より
        // 前の区間は末尾の頭に届かないので、末尾だけを見れば足りる
        if let last = dirty.last, last.lowerBound <= range.lowerBound {
            if range.lowerBound <= last.upperBound {
                dirty[dirty.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                dirty.append(range)
            }
            return
        }
        // 触れうる最初の区間を二分探索で探し、そこから触れる区間を畳む
        var low = 0
        var high = dirty.count
        while low < high {
            let middle = (low + high) / 2
            if dirty[middle].upperBound < range.lowerBound { low = middle + 1 } else { high = middle }
        }
        var lower = range.lowerBound
        var upper = range.upperBound
        var end = low
        while end < dirty.count, dirty[end].lowerBound <= upper {
            lower = min(lower, dirty[end].lowerBound)
            upper = max(upper, dirty[end].upperBound)
            end += 1
        }
        dirty.replaceSubrange(low..<end, with: CollectionOfOne(lower..<upper))
    }

    /// 逃げ道の直前の待ち。**待てなければ書かない** ([#934])。待ちが期限切れになった
    /// ことは、GPU がこの並びを読み終えた証拠ではない — 書けば、走っているかもしれない
    /// 計算の足元で入力が変わる。書かなかった区間は控えに残る。
    ///
    /// [#934]: https://github.com/mokume-metal/mokume/issues/934
    private func settledBeforeWriting() -> Bool {
        gpu.settleBeforeWriting(
            orWarn: "Could not wait for the GPU before writing into a number array, so the "
                + "write was held back")
    }

    /// 1 つ書く。
    ///
    /// **並びの外は何もしない** ([ADR-0020] 決定 5 — フレームごとに呼ばれるものは
    /// 投げない)。初回だけ理由を報告する。
    ///
    /// **待たない。** 書いた値は、次のフラッシュ (か読み戻し) が GPU 側へ届ける。書く前に
    /// 要求した計算は書く前の中身を読み、書いた後に要求した計算は書いた値を読む。
    ///
    /// **図形はフラッシュの時点の中身を読む。** この並びを渡して先に置いた図形も、同じフレームの
    /// うちは書き換えた後の値で描かれる (``Image`` と同じで、置いた時点の値で描く
    /// ``Shader/set(_:_:)-(_,ShaderValue)`` とは逆向き。型の説明の「読む側ごとに、効く時刻が違う」
    /// が詳しい)。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    public func set(_ value: Float, at index: Int) {
        guard index >= 0, index < count else { return warnOutOfRange(index) }
        write(at: index, count: 1) { $0[0] = value }
    }

    /// 先頭から詰める。**入り切らないぶんは捨てる** (並びの外と同じ扱い)。
    ///
    /// 待たないことと、計算に呼んだ順に効くこと、図形にはフラッシュの時点の中身が効くことは
    /// ``set(_:at:)`` と同じ。
    public func set(_ values: [Float]) {
        if values.count > count { warnOutOfRange(values.count - 1) }
        let written = min(values.count, count)
        write(at: 0, count: written) { target in
            values.withUnsafeBufferPointer { source in
                _ = target.update(fromContentsOf: source.prefix(written))
            }
        }
    }

    /// 全部を同じ値にする。
    ///
    /// 待たないことと、計算に呼んだ順に効くこと、図形にはフラッシュの時点の中身が効くことは
    /// ``set(_:at:)`` と同じ。
    public func fill(_ value: Float) {
        write(at: 0, count: count) { $0.update(repeating: value) }
    }

    /// いまの中身を取り出す。**待つのは呼ぶ側の仕事**で、ここは写すだけ。
    ///
    /// だから内部にしてある — 外から呼べると、待たずに読む道ができてしまう。
    ///
    /// **届けていない控えは含まない。** 呼ぶ側 (`Canvas.read`) が先に控えを流してから
    /// 待つので、書いた直後に読んでも書いた値が返る。
    ///
    /// 返した並びを**持ち続けた**ときは、次に詰め直すところで写しが 1 度起きる
    /// (`Array` の写し取り)。それは受け取った側の選択で、機構としては 1 本で回る。
    func snapshot() -> [Float] {
        if readback.count != count {
            readback = Array(repeating: 0, count: count)
            readbackAllocations += 1
        }
        let contents = self.contents
        // 要素数は直前で count に揃えてあり、面も count 個の Float を持つ
        readback.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: contents, count: $0.count) }
        return readback
    }

    private var contents: UnsafeMutablePointer<Float> {
        storage.contents().assumingMemoryBound(to: Float.self)
    }

    private func copyDirty(to target: UnsafeMutableRawPointer, _ each: (Range<Int>, Int) -> Void) {
        let stride = MemoryLayout<Float>.stride
        shadow.withUnsafeBytes { source in
            guard let base = source.baseAddress else { return }
            var offset = 0
            for range in dirty {
                let byteCount = range.count * stride
                target.advanced(by: offset).copyMemory(
                    from: base.advanced(by: range.lowerBound * stride), byteCount: byteCount)
                each(range, offset)
                offset += byteCount
            }
        }
    }

    private func warnOutOfRange(_ index: Int) {
        guard !warnedOutOfRange else { return }
        warnedOutOfRange = true
        Diagnostics.warn(
            "The number array holds \(count), so index \(index) cannot be written. Ignored")
    }
}

extension Numbers: PendingUpload {
    var pendingUploadByteCount: Int {
        dirty.reduce(0) { $0 + $1.count } * MemoryLayout<Float>.stride
    }

    func stageUpload(
        into bytes: UnsafeMutableRawPointer, of staging: any MTLBuffer, at offset: Int,
        on encoder: any MTL4ComputeCommandEncoder
    ) -> UInt64 {
        let stride = MemoryLayout<Float>.stride
        copyDirty(to: bytes) { range, local in
            encoder.copy(
                sourceBuffer: staging, sourceOffset: offset + local, destinationBuffer: storage,
                destinationOffset: range.lowerBound * stride, size: range.count * stride)
        }
        return writeGeneration
    }

    func uploadDirectly() -> UInt64? {
        guard !dirty.isEmpty else { return writeGeneration }
        guard settledBeforeWriting() else { return nil }
        let stride = MemoryLayout<Float>.stride
        let target = storage.contents()
        shadow.withUnsafeBytes { source in
            guard let base = source.baseAddress else { return }
            for range in dirty {
                target.advanced(by: range.lowerBound * stride).copyMemory(
                    from: base.advanced(by: range.lowerBound * stride),
                    byteCount: range.count * stride)
            }
        }
        directUploads += 1
        return writeGeneration
    }

    @discardableResult
    func markUploaded(through generation: UInt64, by submission: UInt64?) -> Bool {
        guard generation == writeGeneration, !dirty.isEmpty else { return false }
        if let submission {
            // 運んだ区間を、結末が届くまで覚える。置き場は持ち回る (毎フレーム確保しない)
            inFlight.append((submission, inFlightRanges.count, dirty.count))
            inFlightRanges.append(contentsOf: dirty)
        }
        dirty.removeAll(keepingCapacity: true)
        return submission != nil
    }

    /// 投入 `submission` の中で、計算がこの並びへ書いた ([#2199])。計算を積んだ投入の後で呼ぶ。
    ///
    /// [#2199]: https://github.com/mokume-metal/mokume/issues/2199
    func noteWrittenByGPU(in submission: UInt64) {
        lastGPUWrite = max(lastGPUWrite, submission)
    }

    /// 届けた投入の結末が届いた。**打ち切られていたら、その投入が運んだ区間だけ**を汚れ区間へ戻す
    /// ([#2199])。区間の外は GPU の計算が書き換えているかもしれないので、届け直さない (``shadow`` の約束)。
    /// 影はその区間の値を持ったままである — 打ち切りの後で同じ番地を書いていれば、影は新しい値で、
    /// 区間は既に汚れている (畳まれて 1 つになる)。
    ///
    /// **打ち切りの後に、この並びへ GPU が書く投入 (計算) があれば届け直さない。** 届け直しは CPU が最後に
    /// 書いた値へ戻すので、その計算が書いた結果を潰す — 粒なら、打ち切りの後に進めた粒が生まれた位置へ
    /// 跳ね戻る (#2199 の反証 2・4)。そのときは届けた区間を取り戻さない側に置く。区間を読む計算は届いて
    /// いない入力を読んでおり、その結果も含めて打ち切られた回の計算と同じく失われる。
    ///
    /// [#2199]: https://github.com/mokume-metal/mokume/issues/2199
    package func submissionSettled(_ submission: UInt64, dropped: Bool) {
        guard let index = inFlight.firstIndex(where: { $0.submission == submission }) else { return }
        let record = inFlight[index]
        let ranges = record.start..<(record.start + record.count)
        if dropped, lastGPUWrite <= submission {
            for range in inFlightRanges[ranges] { markDirty(range) }
            writeGeneration &+= 1
            gpu.pendingUploads.enqueue(self)
        }
        // 運んだ区間を手放し、後ろの記録の位置を詰める
        inFlightRanges.removeSubrange(ranges)
        inFlight.remove(at: index)
        for later in index..<inFlight.count { inFlight[later].start -= record.count }
    }
}
