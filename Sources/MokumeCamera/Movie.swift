// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore
import MokumeDiagnostics

/// 動画ファイルを流す入力ソース。``Sketch/createVideo(_:)`` が作り、実行中のスケッチへ追加する。
///
/// いま映っているコマは ``image`` に入り、普通の ``Image`` として描ける (貼る・エフェクトを通す・
/// 3D に貼る — [ADR-0028] 決定 5)。毎フレーム呼ぶ API は無い。`draw()` の前に、そのフレームの
/// 位置のコマが ``image`` へ書かれている。
///
/// 流さずに、マウスの横の位置で映すコマを選ぶ:
///
/// ```swift
/// final class Scrub: Sketch {
///     var clip: Movie?
///     func setup() throws { clip = try createVideo("assets/clip.mov") }
///     func draw() {
///         guard let clip else { return }
///         image(clip.image, 0, 0, width, height)
///         clip.jump(mouseX / width * clip.duration)
///     }
/// }
/// ```
///
/// ## 位置はスケッチの時刻で決まる
///
/// 流している間の位置は、流し始めてからスケッチの ``SketchPart/time`` が進んだぶん (に ``speed(_:)``
/// を掛けたぶん) だけ進む。実時間の再生時計は持たない。だから `mokume run` では実時間で流れ、`mokume render`
/// (固定の時計) で書き出すと**同じフレーム番号にはいつも同じコマが出る** ([ADR-0028] 決定 7)。
/// スケッチの時刻を止めれば (``SketchPart/pauseTime()``) 動画も止まる。
///
/// 位置に映るのは、表示の時刻がその位置以下で最も遅いコマである。コマの境目の手前 1 ms までは
/// 次のコマとみなす — スケッチの時刻は単精度なので、境目にちょうど乗るはずの時刻がわずかに
/// 割ることがあり、そのたびに前のコマが出るのを防ぐ。
///
/// **実時間の時計 (``Clock/wallClock``) で流している間は、数フレーム遅れて映ることがある。** 先の数コマを
/// 本体の外で復号して待たせておき、フレームではその中から位置のコマを選ぶだけにしている — ループの
/// つなぎ目や ``jump(_:)`` で描画を止めないためである ([#2523])。飛んだ先のコマがまだ復号できていない
/// フレームは、前のコマが映ったまま ``isNewFrame`` が `false` になり、届いたフレームで位置のコマに
/// 替わる。飛んだ先のコマが届く前に、次の位置へ飛んだときも、途中の位置のコマが遅れて映ることがある — 上の
/// `Scrub` のように毎フレーム飛び続けると少し前に要求した位置のコマが映り続け、止まればその位置のコマになる。フレームの時計 (`mokume render` の書き出し・``SketchSettings/ClockMode/frames`` のウィンドウ) と、
/// 時刻を指定した `observe` の 1 フレームでは遅れず、いつも位置のコマが出る。
///
/// **復号の速さには OS の上限がある** ([#2961])。大きな動画を何本も・速く (``speed(_:)``) 流すと、復号が
/// 追いつかないことがある。追いつかない間は、実時間の時計では前のコマが映ったまま (``isNewFrame`` が
/// `false`) で、フレームの時計では正しいコマが出るまでそのフレームが待つ。何本・何倍速まで追いつくかは
/// 機種で違うので、数は保証しない。
///
/// ## 操作
///
/// | Processing の `Movie` | ここ |
/// | --- | --- |
/// | `play()` | ``play()`` |
/// | `loop()` | ``loop()`` |
/// | `pause()` | ``pause()`` |
/// | `jump(where)` | ``jump(_:)`` |
/// | `speed(rate)` | ``speed(_:)`` |
/// | `time()` / `duration()` | ``time`` / ``duration`` |
/// | `volume(v)` | 持たない。同じファイルを `loadSound` で鳴らす (下の「音」・[#3452](https://github.com/mokume-metal/mokume/issues/3452)) |
/// | `available()` / `read()` | 要らない。`draw()` の前に ``image`` が書かれ、新しいコマかは ``isNewFrame`` |
///
/// ``play()``・``loop()``・``jump(_:)`` は次のフレームで効く (そのフレームに、始めた位置・
/// 飛んだ先のコマが出る。実時間の時計では、上のとおり遅れることがある)。``pause()`` はすぐ効き、いま映っているコマで止まる。音は鳴らさない (下の「音」)。
///
/// ## 音
///
/// `Movie` は音を鳴らさない。動画に音があれば、**同じファイルを `loadSound` でも開いて鳴らし**、`jump(_:)` で
/// 映像の位置へ合わせる。`loadSound` は動画のコンテナ (`.mov`・`.mp4`) の音声トラックを読める。
///
/// ```swift
/// final class Talk: Sketch {
///     var clip: Movie?
///     var song: SoundFile?
///     var lastTime: Float = 0
///     func setup() throws {
///         clip = try createVideo("assets/talk.mov")
///         // 音声トラックの無い動画は `loadSound` がエラーにする。`try?` なら nil のままで、映像だけ流す
///         song = try? loadSound("assets/talk.mov")
///         clip?.play()
///         song?.play()
///     }
///     func draw() {
///         guard let clip else { return }
///         image(clip.image, 0, 0, width, height)
///         // 映像が動いているときだけ、鳴っている音を合わせる。映像が止まっている間 (`clip.pause()`・
///         // `pauseTime()`) は位置が凍っていて、合わせると音を凍った位置へ引き戻し続ける
///         let moving = clip.time != lastTime
///         lastTime = clip.time
///         guard moving, let song, song.isPlaying else { return }
///         // 音が映像の位置から 0.1 秒より外れたら、音を合わせ直す。`jump` は次のフレームの頭で効くので、
///         // 飛び先は 1 フレーム先 (`deltaTime`)。鳴り終えた音 (位置は 0 へ戻る) には呼ばない (`isPlaying`)
///         if abs(song.position - clip.time) > 0.1 { song.jump(clip.time + deltaTime) }
///     }
///     func keyPressed() {
///         // 止めるときは両方を止める (映像だけ止めても、音は鳴り続ける)。止まっている間、上の合わせ直しは働かない
///         clip?.pause()
///         song?.pause()
///     }
/// }
/// ```
///
/// - **映像と音の同期はスケッチ側で行う。** `Movie` の位置は ``SketchPart/time`` に従い、音の位置はオーディオクロック (書き出しでは
///   フレームの区間) に従う。**``SketchPart/pauseTime()`` で止まるのは映像だけ**で、音は鳴り続ける。`clip.pause()` も
///   映像だけを止める — 止めるなら `song.pause()` も、流し直すなら `clip.play()` と `song.play()` を呼ぶ。映像が
///   止まっている間は `clip.time` が凍るので、上の例のように、動いているときだけ合わせる (止まった位置へ音を
///   引き戻し続けない)
/// - **``speed(_:)`` を 1 以外にすると、音は合わない。** 音の速さを変える API はまだ無い
///   ([#3473](https://github.com/mokume-metal/mokume/issues/3473))
/// - **`song.jump(_:)` は次のフレームの頭で効く**ので、`jump(clip.time)` で合わせると、飛んだ後の音は映像より 1 フレーム
///   (1 / fps 秒) 遅れる (30・60 fps で測った)。上の例のように `clip.time + deltaTime` へ飛べば揃う。合わせ直すしきい値
///   (例の 0.1 秒) は、`jump(clip.time)` で合わせる書き方では、この 1 フレームより大きく取る (fps が 10 以下だと
///   1 フレームが 0.1 秒に届き、遅れがしきい値を越えて合わせ直しが毎フレーム起きる)。例の `+ deltaTime` ではそうならない
///   が、**実時間のウィンドウでは `deltaTime` は前のフレームの値なので、フレームの間隔のぶれ (ジッタ) ぶんの誤差は残る** (書き出しでしか
///   測っていない)。`clip.jump(_:)` を呼んだフレームで合わせ直したときは、音が映像より 1 フレーム先へ出る — `clip.time` は
///   呼んだときから飛び先を返し、映像がそこへ着くのは次のフレームになる (30 fps の書き出しで測った)
/// - **音は鳴り終えると位置が 0 へ戻って止まる**ので、`song.isPlaying` で守らないと、止まった音へ飛ぶ命令を
///   毎フレーム出す。映像も終わりのコマで止まる (``play()``)
/// - **音声トラックの無い動画は、`loadSound` が `AudioFailure.unreadable` で失敗する** (`setup()` で `try` なら、
///   スケッチが始まらない)。**音声トラックが複数ある動画は、1 本目だけを読む** (確かめたのは、LPCM の 2 本で
///   1 本目だけが読まれること。1 本目が開けず 2 本目なら開ける動画は確かめていない)。macOS が音声として
///   開けないコーデックのトラックは確かめていない — 音声として開けなければ、コード上は同じく失敗する
/// - **音声トラックの開始が映像とずれている動画 (頭に空の編集区間がある動画など) は、`jump(clip.time)` でも
///   そのぶんずれる。** `Movie` は映像の時刻のとおりに映すが、`loadSound` は音声トラックの最初のサンプルから読み、
///   空の区間を無音として追加しない (0.5 秒遅れて始まる音を、頭から読むことを確かめた)
/// - **`loadSound` は音のサンプルを全部メモリに持ち、`setup()` の間に読み切る。** サンプルは 1 秒あたり 4 バイト ×
///   (チャンネル数 + 1) × サンプルレート (48 kHz のステレオで 1 分あたり約 35 MB) で、長い動画では大きく、読む間
///   `setup()` が止まる。待たずに読むなら、`Task` の中で読む `requestSound(_:)` を使う
/// - 固定の時計で書き出すと、音は `.mov` の音声トラックに載る。映像と音の頭の関係は、`play()` を呼ぶ場面で違う。
///   **`setup()` で `clip.play()` と `song.play()` を呼ぶと、書き出しの音の頭は映像の頭と揃う。** 最初の `draw()` など
///   **`draw()` の中で同じフレームに両方を呼ぶと、音の頭が映像の頭より 1 フレーム早い** — `play()` は次のフレームで
///   効く (映像) のに対し、音は呼んだフレームの区間の先頭から効く。揃えるなら、`draw()` で `song.play()` を 1 フレーム
///   遅らせる。測ったのは、30・60 fps (それ以外は測っていない) で、最初の `draw()` の中で `beginRecord` する書き方と、
///   `mokume render` と同じ最初のフレームより前に録り始める書き方の両方
/// - **この揃いは書き出しで測った話である。** ウィンドウに出して実時間で回すときは、`setup()` の `play()` はすぐ鳴り始め、
///   最初のコマが出るまでの準備の時間ぶん音が先に進みうる (ウィンドウの最初の数フレームは測っていない)。気になるなら、
///   書き出しで測った形に合わせて、最初の `draw()` の中で両方を始める
///
/// ## 向き
///
/// 縦に撮った動画など、ファイルが回転情報 (`preferredTransform`) を持っていれば、その向きを適用して
/// 映す。``width``・``height``・``image`` の大きさは、適用した後 (見えている向き) の値である。
/// 90° 単位の回転と左右・上下の反転を適用する。それ以外の変換 (斜めの回転など) は適用せず、
/// 記録された向きのまま映す。
///
/// ## スケッチの並行処理でスレッドが埋まったとき
///
/// フレームの時計と最初のフレームでは、コマを main で同期に読む。実時間の時計では、先読みのワーカーが読む。
/// スケッチが既定の優先度の処理をコア数ぶん以上、同期の待ちで塞ぐと、動画を読む待ちが返らない —
/// 同期に読む間はウィンドウごと止まり、先読みの間は映るコマが進まなくなることがある (本体の側では防げない
/// 限界。限界と避け方は ``Sketch/createVideo(_:)``、理由は [ADR-0010])。重い同期の処理は優先度を
/// 下げるか、待たずに分ける。
///
/// ## 取り外して追加し直す
///
/// ``SketchPart/detach(_:)-(Inlet)`` で外した動画は、``SketchPart/attach(_:)-(Inlet)`` で追加し直せる。追加し直すと
/// また ``image`` が書かれ、``state`` も ``SourceState/running`` に戻る (外している間は
/// ``SourceState/stopped``)。
///
/// **位置は時刻どおりに進む** ([#3152](https://github.com/mokume-metal/mokume/issues/3152))。流していれば、外していた
/// 間もスケッチの時刻は進んでいたものとして、外していた秒数だけ位置が先へ進んだコマが映る (外さずに回したときと
/// 同じコマ)。止めていれば (``pause()``)、止めた位置のまま。
///
/// ## 読めなくなったとき
///
/// 途中が壊れていて読めなくなっても、フレームの間は投げない ([ADR-0020] 決定 5)。読めないコマの位置へ
/// 着くと、最後に読めたコマが ``image`` に残り、``state`` が ``SourceState/disconnected`` になり、理由を
/// 1 度だけ警告する。手前へ戻る (ループのつなぎ目・``jump(_:)``) か、読めなくなった所から
/// 1 秒より先へ進むと読み直し、読めれば ``SourceState/running`` へ戻る。
///
/// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
/// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
/// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
/// [#2523]: https://github.com/mokume-metal/mokume/issues/2523
/// [#2961]: https://github.com/mokume-metal/mokume/issues/2961
public final class Movie: Inlet {
    /// いま映っているコマ。大きさは動画の大きさで、変わらない。
    public let image: Image
    /// このフレームで新しいコマが ``image`` に書かれたか。
    public private(set) var isNewFrame = false

    let input: ExternalInput<VideoFrame>
    private let reader: MovieReader
    private var playhead: Playhead
    @OwningSketch private var owner: (any Sketch)?
    private let warn: (String) -> Void
    private var warnedRead = false
    private var warnedJump = false
    private var warnedSpeed = false
    /// 実時間の時計で先読みしてよいか。**計測が、変更前の同期の読みを測るのに倒す。**
    var allowsPrefetch = true
    /// 先読みの係。実時間の時計で流し始めたフレームに作る。**検査が読む。**
    private(set) var prefetcher: MoviePrefetcher?
    /// 先読みの頼みの世代と何周目か。
    private var continuity = PlaybackContinuity()
    /// 前のフレームを先読みの列から出したか。
    private var prefetching = false
    /// 前のフレームで、先読みの位置のコマが届いたか (映っているコマと同じコマでも)。
    private var prefetchArrived = false
    /// 先読みの列から最後に出したコマ。同期の読み (観測の枚) から戻ったフレームで映し直す。
    private var lastPrefetched: VideoFrame?
    /// 1 枚でもコマを出したか。最初の 1 枚は同期に読む (作るときに読んだコマを変換するだけ)。
    private var hasShown = false

    init(
        image: Image, reader: MovieReader, name: String, owner: (any Sketch)?,
        warn: @escaping (String) -> Void = Diagnostics.warn
    ) {
        self.image = image
        self.reader = reader
        self.owner = owner
        self.warn = warn
        playhead = Playhead(duration: reader.duration)
        input = ExternalInput(name: name, state: .running)
    }

    /// 入力元の状態。読めている間は ``SourceState/running``。
    public var state: SourceState { input.state }
    /// 最後に新しいコマが届いたフレーム。まだ 1 枚も届いていなければ `nil`。
    public var lastArrival: Arrival? { input.lastArrival }
    /// 幅 (画素)。``image`` の幅と同じで、回転情報を適用した後の値 (縦に撮った動画では、記録された幅ではなく高さ)。
    public var width: Int { image.width }
    /// 高さ (画素)。``image`` の高さと同じで、回転情報を適用した後の値。
    public var height: Int { image.height }
    /// 長さ (秒)。
    public var duration: Float { Float(reader.duration) }
    /// いまの位置 (秒)。0 から ``duration`` まで。``jump(_:)`` を要求した後なら、その飛び先。
    ///
    /// **時刻を指定した `observe` の 1 フレームの `draw()` の中では、映しているコマの位置**を返す — そこで読む
    /// ``SketchPart/time`` が `observe` の秒なのと揃う。再生の状態はスケッチの時計に沿って進んでいて、
    /// `observe` の後のフレームはそこから続く ([#2357](https://github.com/mokume-metal/mokume/issues/2357))。
    public var time: Float {
        let shown = owner?.time ?? 0
        // 観測の枚の `draw()` の中だけ、見せる時刻と作者の時計の秒が違う。飛ぶよう頼んだ後は飛び先
        guard let owner, shown != owner.authorTime, playhead.reported == playhead.position else {
            return Float(playhead.reported)
        }
        return Float(playhead.position(at: Double(shown)))
    }

    /// 1 度だけ流す。終わりのコマで止まる。
    ///
    /// 止めた位置から流し、終わりまで映していたなら頭から流す。``jump(_:)`` で終わりへ飛ばした後も、
    /// 同じフレームで呼んでも頭から流す。``loop()`` で流していたなら、今回の終わりで止まる。
    public func play() {
        playhead.play()
    }

    /// 繰り返し流す。終わりまで行けば頭へ戻る。
    ///
    /// 止めた位置から流し、終わりまで映していたなら頭から流す。
    public func loop() {
        playhead.loop()
    }

    /// いま映っているコマで止める。``play()``・``loop()`` で同じ位置から流し直せる。
    public func pause() {
        playhead.pause()
    }

    /// `seconds` 秒の位置へ飛ぶ。次のフレームにその位置のコマが出る (実時間の時計では、復号できるまで数フレーム
    /// 遅れることがある)。
    ///
    /// 流している間なら、そこから流れ続ける。0 より前は頭、``duration`` より後は終わりへ
    /// クランプする (``duration`` を渡せば、長さが単精度で表せない値でも、終わりへ着く)。`.nan`・無限は位置を変えず、1 度だけ警告する。
    public func jump(_ seconds: Float) {
        guard playhead.jump(to: playhead.landing(seconds)) else {
            guard !warnedJump else { return }
            warnedJump = true
            return warn("jump(): \(seconds) is not a time, so the video stays where it is")
        }
    }

    /// 流す速さを `rate` 倍にする。1 が等倍 (最初の値)、2 なら倍速、0.5 なら半分、0 なら流れが止まる。
    ///
    /// 位置が進む速さだけを変える。流している間に変えても、位置は跳ばない (変えたフレームの位置から、
    /// 新しい速さで進み直す) ので、毎フレーム呼んでもよい。同じ値を渡し続けても位置は変わらない。
    /// スケッチの時刻を止めれば (``SketchPart/pauseTime()``) 動画も止まる点は変わらない。
    ///
    /// **`draw()` の中で変えたフレームの ``time`` は、変える前の速さで数えた値のまま** で、新しい速さは
    /// 次のフレームから効く。
    ///
    /// 0 以上の有限の値だけを受け付ける。**負 (逆再生)・NaN (`.nan`)・無限は受け付けず、速さを変えない**
    /// — 1 度だけ警告する。
    ///
    /// <!-- example: 文脈 let movie: Movie -->
    /// <!-- example: 文脈 init() throws { movie = try Self.createVideo("assets/clip.mov") } -->
    /// ```swift
    /// movie.speed(map(mouseX, 0, width, 0.25, 4))   // マウスの x 座標で 0.25 倍から 4 倍
    /// ```
    public func speed(_ rate: Float) {
        guard playhead.setSpeed(Double(rate)) else {
            guard !warnedSpeed else { return }
            warnedSpeed = true
            return warn("speed(): \(rate) is not a speed (0 or more), so the speed stays as it is")
        }
    }

    // MARK: - Inlet

    public func open() throws {
        // 足し直しでも呼ばれる (``close()`` の後の 2 度目)。外していた間の ``SourceState/stopped`` を戻す
        // (読み手は、止めた後でも次に読むときに開き直すので、ここでは何もしない)。読めなくなって
        // いた (``SourceState/disconnected``) のは、そのまま ``supply()`` が読み直して戻す
        if input.state == .stopped { input.setState(.running) }
    }

    public func supply() {
        // **状態は作者の時計の秒で進め、映すコマは観測の秒で決める** (#2357)。時刻を指定した観測の枚の
        // 指定秒を再生位置・起点として積むと、観測の後に動画が終わりで止まったまま・頭に貼り付く。
        // 観測でない枚では二つの秒は同じで、映す位置は進めた位置そのものである
        let shown = owner?.time ?? 0
        let author = owner?.authorTime ?? shown
        let jumps = playhead.jumps
        let advanced = playhead.advance(to: Double(author))
        let observing = shown != author
        let position = observing ? playhead.position(at: Double(shown)) : advanced
        do {
            if let picture = try picture(at: position, jumped: playhead.jumps != jumps, observing: observing) {
                input.send(picture)
                hasShown = true
            }
            // 読めなくなって、読み直しを試す位置にまだ届いていない間は、試さずに `nil` が返るだけで
            // 読めてはいない。戻すのは読み直して読めたフレームだけ (#2908)。先読みでも、飛んだ直後の `nil` は
            // まだ読めたか分からないだけなので、コマが届くまで戻さない
            if input.state == .disconnected, prefetching ? prefetchArrived : !reader.isWaitingToRetry {
                input.setState(.running)
            }
        } catch {
            // 読めない位置へコマを飛ばして着いたら、その手前で最後に読めたコマをここで映す
            if let last = prefetching ? prefetcher?.lastReadable : reader.lastReadableFrame() {
                if prefetching { lastPrefetched = last }
                input.send(last)
                hasShown = true
            }
            input.setState(.disconnected)
            noticeOnce(error, at: prefetching ? prefetcher?.failedAt ?? position : position)
        }
        if let picture = input.take() {
            picture.write(to: image)
            isNewFrame = true
        } else {
            isNewFrame = false
        }
    }

    public func close() {
        // 係を止めてから (期限つきで待つ) 読み手を閉じる。足し直したら、次に先読みへ移るフレームで係を作り直す
        prefetcher?.close()
        prefetcher = nil
        prefetching = false
        reader.close()
        input.setState(.stopped)
    }

    /// `position` 秒のコマ。前に渡したコマのままなら `nil`。
    ///
    /// **実時間の時計で流している間は、先読みの列から選び、待たない。** フレームの時計・時刻を指定した
    /// 観測の枚・最初の 1 枚・先読みの係が動画を開けなかったときは、この場で同期に読む。2 つの読み手は
    /// 別々に持ち、同時に触らない (同期に読む間、係は前の頼みのまま休んでいる)。
    private func picture(at position: Double, jumped: Bool, observing: Bool) throws(MovieReader.Failure)
        -> VideoFrame?
    {
        guard allowsPrefetch, hasShown, !observing, owner?.clock == .wallClock,
            let prefetcher = prefetcherIfUsable()
        else {
            prefetching = false
            return try reader.frame(at: position)
        }
        let returning = !prefetching
        if returning {
            // 同期の読みから移った。同期の読み手は休ませる (開いた読み手と 2 枚のコマを手放す)
            reader.park()
            prefetching = true
        }
        continuity.note(position: position, jumped: jumped, looping: playhead.isLooping, shown: prefetcher.shown)
        let delivered = try prefetcher.picture(
            at: position, generation: continuity.generation, lap: continuity.lap, looping: playhead.isLooping)
        prefetchArrived = delivered != nil || returning
        // 読み直して届いた、映っているのと同じコマは、新しいコマではない
        let picture = prefetcher.repeated ? nil : delivered
        if let picture { lastPrefetched = picture }
        // 観測の枚 (同期の読み) から戻ったフレームで、先読みの位置のコマを映し直す
        return picture ?? (returning ? lastPrefetched : nil)
    }

    /// 先読みの係。無ければ作る。係が動画を開けなかったなら `nil` (同期の読みに戻る)。
    private func prefetcherIfUsable() -> MoviePrefetcher? {
        if let prefetcher { return prefetcher.isBroken ? nil : prefetcher }
        let made = MoviePrefetcher(source: reader.source)
        prefetcher = made
        return made
    }

    public var report: SourceReport? { input.report }

    /// 読めなくなったことを 1 度だけ言う。毎フレーム走る経路なので投げない (ADR-0020 決定 5)。
    private func noticeOnce(_ failure: MovieReader.Failure, at position: Double) {
        guard !warnedRead else { return }
        warnedRead = true
        warn(
            "Could not read a frame of \"\(reader.path)\" at \(position) s (\(failure.reason)). "
                + "The last frame that was read stays on screen. It tries again when the video goes "
                + "back (a loop or jump()) or moves more than a second past this point")
    }
}
