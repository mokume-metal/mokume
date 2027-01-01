// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// モデル。
extension SketchPart {
    /// 外で作ったモデルを読む。読み終わるまで返らない。
    ///
    /// <!-- example: 文脈 var head: Model? -->
    /// ```swift
    /// func setup() throws {
    ///     head = try loadModel("assets/head.obj")
    /// }
    /// func draw() {
    ///     lights()
    ///     push {
    ///         translate(width / 2, height / 2, 0)
    ///         rotateY(time * 0.5)
    ///         if let head { model(head) }
    ///     }
    /// }
    /// ```
    ///
    /// 読むのは **OBJ (.obj)** と **STL (.stl)** で、拡張子で読み分ける (大文字小文字は
    /// 問わない)。どちらも形 (頂点・面・面の向き) と展開だけを読み、材質・テクスチャ・物体の
    /// 区切りは読み飛ばす (何を読み飛ばしたかは ``Model/skippedLines``)。**壊れた行 (読めない `v`・`vn`・
    /// `vt`・`f`・OBJ の仕様に無い語・STL の読み飛ばした面) があれば、読み込んだときにファイルにつき 1 度、何を・
    /// 何回・最初はどの行かを診断に出す。** `mtllib`・`usemtl` など意図して読まない行だけなら出ない。面の向きが書かれて
    /// いなければ**形から求める**ので、向きの無いモデルでも立体らしく光が付く。
    ///
    /// **OBJ の面の角で、読み取り位置 (`vt`) や向き (`vn`) の番号が数として読めない・範囲の
    /// 外のときは、その角にその番号を書いていないのと同じに読む。** 面は描き、読み飛ばした行
    /// には数えない (`f 1/x/1 2/2/1 3/3/1` の 1 つ目の角は、`f 1//1 2/2/1 3/3/1` と同じ形になる)。
    /// 向きの番号が読めない角は、向きを書かない角と同じく形から求めた向き (両面) になる。
    /// 壊れた番号は知らされない。
    ///
    /// **STL は 3D プリンタ向けに配られる形式で、文字の STL もバイナリの STL も読む。**
    /// OBJ と違うところが 2 つある:
    ///
    /// - **面ごとに平らに光る。** STL は点を共有しないので、隣の面と向きが均されない
    ///   (OBJ で向きを書かない形は、点を共有する面どうしで均される)。展開も持たないので、
    ///   貼るテクスチャは囲みの箱の位置で乗る
    /// - **縦軸の向きの規約が無い。** 3D プリンタ向けの STL は z を上に書くことが多いので、そのまま
    ///   置くと寝て見える。起こすなら `rotateX` で 4 分の 1 回す
    ///
    /// **座標が読めない面は、OBJ の読めない行と同じに読み飛ばし、``Model/skippedLines`` に面ごとに 1 数える。**
    /// 文字の STL では `vertex` の行の欄が、ちょうど 3 つの有限な 10 進の数でない面 (`0x10`・`nan`・`a`・
    /// 欄が 2 つなど)、バイナリの STL では座標が数でない面。読み込んだときに診断にも出る。`facet normal` の欄が
    /// 読めない文字の STL の面は残し、向きは書いていないのと同じ (形から求めた両面) になる。
    ///
    /// 読めない STL (壊れている・途中で切れた文字の STL・空のファイル・小文字の `solid` で始まらない
    /// 文字の STL) は ``ModelFailure/unreadable(path:)`` を投げる。面を 1 つも持たない STL は
    /// 投げない (下の Note)。**途中で切れたバイナリの STL は、揃っている面だけを読む** — 揃った面が
    /// 1 つも無ければ (最初の面の途中で切れた・面の数を 0 と書いて後ろに余りがある)、大きさによらず
    /// 投げずに空のモデルになる。**文字の STL は ASCII のものを読み、UTF-16 で書き出された文字の STL
    /// (PowerShell 5 のリダイレクト・メモ帳の「Unicode」保存) は読めない。**
    ///
    /// 見出し (先頭の 80 バイト) が `solid` で始まり `facet normal` を含むバイナリの STL は、見出しを除いたコピーを
    /// 一時のディレクトリ (`FileManager.default.temporaryDirectory`) に書いて読む (コピーは読み終えたら消す)。**そこへ
    /// 書けないと、ファイルが壊れていなくても** ``ModelFailure/unreadable(path:)`` を投げる。
    ///
    /// **既定では、置いたら見える大きさへ整える** (`normalize`)。整えるのは 3 つ —
    /// 中心を原点へ、いちばん長い辺をキャンバスの短いほうの半分へ (一様に。軸の比は変わらない)、
    /// 縦軸をこのキャンバスの規約 (下向き) へ。`false` を渡すと**ファイルの座標がそのまま**残る。
    ///
    /// 下の 2 枚は同じ 2 つのファイル — 底が正方形の角錐を、大きさだけ 30 倍変えて書いた
    /// OBJ — を、整えて読んだものと整えずに読んだものである。OBJ は文字のファイルなので、
    /// 例はその場で書き出してから読んでいる。灰色の横線が、置いた位置 (`translate` の先) の
    /// 高さを通る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var pyramids: [Model] = [] -->
    ///     ```swift
    ///     import Foundation
    ///
    ///     func setup() throws {
    ///         // 同じ角錐を、大きさだけ変えて 2 つの OBJ に書く (y が上向き)
    ///         for s in [1, 30] {
    ///             let obj = """
    ///                 v 0 \(3 * s) 0
    ///                 v \(-s) 0 \(-s)
    ///                 v \(s) 0 \(-s)
    ///                 v \(s) 0 \(s)
    ///                 v \(-s) 0 \(s)
    ///                 f 1 5 4
    ///                 f 1 4 3
    ///                 f 1 3 2
    ///                 f 1 2 5
    ///                 f 2 3 4 5
    ///                 """
    ///             let path = NSTemporaryDirectory() + "pyramid-\(s).obj"
    ///             try obj.write(toFile: path, atomically: true, encoding: .utf8)
    ///             pyramids.append(try loadModel(path))
    ///         }
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         stroke(90)
    ///         line(0, 150, 400, 150)
    ///         lights()
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         for (index, pyramid) in pyramids.enumerated() {
    ///             push {
    ///                 translate(110 + index * 180, 150, 0)
    ///                 rotateY(0.6)
    ///                 model(pyramid)
    ///             }
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 大きさが 30 倍違う 2 つのファイルから読んだ橙色の角錐が、同じ大きさで左右に並ぶ。どちらも頂点が上を向き、置いた高さを示す灰色の横線が形の途中を横切る -->
    ///     ![大きさが 30 倍違う 2 つのファイルから読んだ橙色の角錐が、同じ大きさで左右に並ぶ。どちらも頂点が上を向き、置いた高さを示す灰色の横線が形の途中を横切る](https://i.gyazo.com/2ed814ad0eed26cda63fe5391ad47390.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var pyramids: [Model] = [] -->
    ///     ```swift
    ///     import Foundation
    ///
    ///     func setup() throws {
    ///         // 同じ角錐を、大きさだけ変えて 2 つの OBJ に書く (y が上向き)
    ///         for s in [1, 30] {
    ///             let obj = """
    ///                 v 0 \(3 * s) 0
    ///                 v \(-s) 0 \(-s)
    ///                 v \(s) 0 \(-s)
    ///                 v \(s) 0 \(s)
    ///                 v \(-s) 0 \(s)
    ///                 f 1 5 4
    ///                 f 1 4 3
    ///                 f 1 3 2
    ///                 f 1 2 5
    ///                 f 2 3 4 5
    ///                 """
    ///             let path = NSTemporaryDirectory() + "pyramid-\(s).obj"
    ///             try obj.write(toFile: path, atomically: true, encoding: .utf8)
    ///             pyramids.append(try loadModel(path, normalize: false))
    ///         }
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         stroke(90)
    ///         line(0, 150, 400, 150)
    ///         lights()
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         for (index, pyramid) in pyramids.enumerated() {
    ///             push {
    ///                 translate(110 + index * 180, 150, 0)
    ///                 rotateY(0.6)
    ///                 model(pyramid)
    ///             }
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ 2 つのファイルを整えずに読むと、左は横線のすぐ下の 2 画素ほどの点にしかならず、右は頂点が下を向いて横線から垂れ下がる -->
    ///     ![同じ 2 つのファイルを整えずに読むと、左は横線のすぐ下の 2 画素ほどの点にしかならず、右は頂点が下を向いて横線から垂れ下がる](https://i.gyazo.com/c94b3d123abd773211e3644da9f6aefa.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **読み込みは投げる。** 失敗したときに別の方法を選ぶ判断が要るためで、見つからない
    /// ときの説明には**探した場所**が載る。同じ名前・同じ整え方なら、キャッシュに残っている
    /// 間は読み直さない (同じモデルが返る)。
    ///
    /// **読み直さないためのキャッシュには上限がある** (キャンバスごとに、見積もりで約 64 MB)。超えると、
    /// しばらく使っていないモデルから捨てて、次に読むときに読み直す。読み直したモデルは
    /// 前に返したものとは別のもので (``Model`` の `==` は同じ読み込みから来たものだけを
    /// 等しいとする)、そのときのファイルの中身を読む。動きを書き出した連番の OBJ を
    /// `draw()` の中で 1 枚ずつ読む書き方でも、キャッシュは上限を超えて増えない。ただし、
    /// 上限を超える長さの連番を繰り返し回すと毎回読み直すことになる。繰り返し回すなら、
    /// `setup()` で配列へ読んで持つ。
    ///
    /// - Note: 読めても面が 1 つも無いことがある (``Model/isEmpty``)。そのときは
    ///   投げずに、置いたときに警告する — 「読めなかった」と「読めたが見えない」は
    ///   別の話なので、区別できるようにしてある。
    ///
    /// - Note: **`normalize` の既定が p5.js と逆である。** p5.js の `loadModel(path, normalize)` は
    ///   整えないのが既定 (`false`) で、こちらは整えるのが既定 (`true`) になる。座標が画素のこのキャンバスでは、
    ///   整えないと 2 単位ほどのモデルがほぼ点になり、失敗ではないので原因に辿り着けないためである。
    ///   p5.js のコードをコピーして大きさがずれたら、`normalize: false` を渡す。ラベルが付くのは、p5.js の
    ///   側がバージョンで割れていて (1.x は 2 番目、2.x は 3 番目の位置引数か `options`)、どちらの位置にも
    ///   そのまま移せないからである ([ADR-0020] 決定 1)。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    /// - Throws: 見つからないとき・見つかったが開けないとき (ディレクトリだった・読む権利が無い。解けた
    ///   場所が載る ``ModelFailure/unopenable(path:location:reason:)``)・読めないとき・対応していない
    ///   形式のときに ``ModelFailure``。
    ///   実行中のスケッチを取得できない所 (実行の外で作ったスケッチの初期化子の中・後片付けの後など) で呼ぶと
    ///   ``ModelFailure/notRunning(call:)`` (プロセスは落ちない)。
    // shot: 1 snippet=15a796b3 image=172473c3a049fd1c
    // shot: 2 snippet=8e989fd9 image=a0443fbf8215c644
    public func loadModel(_ path: String, normalize: Bool = true) throws(ModelFailure) -> Model {
        noticeBlockingLoad("loadModel(_:normalize:)", instead: "requestModel(_:normalize:)")
        return try withReplayReceiver { () throws(ModelFailure) in
            try resourceCanvas(ModelFailure.self).loadModel(path, normalize: normalize)
        }
    }

    /// 外で作ったモデルを読む。**読んでいる間、他の仕事を止めない。**
    ///
    /// ファイルの解釈も、置ける形へ整える仕事 (全頂点の走査) も別の仕事として回すので、
    /// 大きなモデルを読んでもフレームが詰まらない。描画の側に残るのは、届いたモデルをキャッシュに
    /// 入れるところと、初めて置いたフレームで GPU へ送るところである。
    ///
    /// **`setup()` の中で `Task` を生成し、そこから呼ぶ。** 呼び方と届く前の扱いは
    /// ``requestImage(_:)`` と同じで、届くまでの ``Sketch/draw()`` はモデルが無いまま呼ばれ、
    /// 置くのは `draw()` の中である。
    ///
    /// **呼んだ `Task` を取り消しても、読み込みは止まらず、読み終えて返る。** スケッチが終わった
    /// 後に届いても落ちず、モデルはそのまま返る (``requestImage(_:)`` と同じ)。取消の扱いは
    /// [#2760] と合わせて決めるので、いまの振る舞いであって仕様上の保証ではない。
    ///
    /// <!-- example: 文脈 var head: Model? -->
    /// ```swift
    /// func setup() {
    ///     Task { head = try? await requestModel("assets/head.obj") }
    /// }
    ///
    /// func draw() {
    ///     lights()
    ///     translate(width / 2, height / 2, 0)
    ///     if let head { model(head) }
    /// }
    /// ```
    ///
    /// > Note: 届いたモデルの整え方と見え方は ``loadModel(_:normalize:)`` と同じなので、絵は
    /// > そちらを見ること。届くフレームは実行ごとに違うので、この API だけの絵は撮っていない。
    ///
    /// - Note: **`normalize` の既定は p5.js の `loadModel` と逆で、整えるのが既定である。**
    ///   理由と直し方は ``loadModel(_:normalize:)`` の 2 つ目の Note。
    ///
    /// - Throws: ``loadModel(_:normalize:)`` と同じ (``ModelFailure``)。
    ///   どの実行で読むかが決まらない所 (スケッチの `init` の中・後片付けの後など。``requestImage(_:)`` と同じ) で
    ///   呼ぶと ``ModelFailure/notRunning(call:)`` (プロセスは落ちない)。
    ///
    /// [#2760]: https://github.com/mokume-metal/mokume/issues/2760
    // shot: 参照 loadModel(_:normalize:)
    public func requestModel(_ path: String, normalize: Bool = true) async throws(ModelFailure)
        -> Model
    {
        let canvas = try loadingCanvas(ModelFailure.self)
        return try await withReplayReceiver { () async throws(ModelFailure) in
            try await canvas.requestModel(path, normalize: normalize)
        }
    }

    /// 読み込んだモデルを置く。
    ///
    /// いまの変換と塗りと線が効く。**続けて同じモデルを置いても描く回数は増えない** —
    /// 頂点は置き直されず、インスタンスだけが増える。線の引かれ方は組み込みの立体と同じで、
    /// 隣り合う面が折れているところと面の縁を通る (``box(_:)`` の但し書き)。光や材質の
    /// 効き方も組み込みの立体と同じである。
    ///
    /// 下の絵は、``loadModel(_:normalize:)`` の例と同じ角錐を 3 つ置き、塗りと線だけを
    /// 変えている。底が見えるように、手前へ傾けて下から見上げている。底の四角は 1 つの面と
    /// して書いてあり、置くときに三角形 2 枚へ割られるが、平らなので割った対角線に線は出ない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let pyramid: Model -->
    ///     ```swift
    ///     import Foundation
    ///
    ///     init() throws {
    ///         let obj = """
    ///             v 0 3 0
    ///             v -1 0 -1
    ///             v 1 0 -1
    ///             v 1 0 1
    ///             v -1 0 1
    ///             f 1 5 4
    ///             f 1 4 3
    ///             f 1 3 2
    ///             f 1 2 5
    ///             f 2 3 4 5
    ///             """
    ///         let path = NSTemporaryDirectory() + "pyramid.obj"
    ///         try obj.write(toFile: path, atomically: true, encoding: .utf8)
    ///         pyramid = try Self.loadModel(path)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         lights()
    ///         strokeWeight(2)
    ///         for column in 0..<3 {
    ///             push {
    ///                 translate(75 + column * 125, 150, 0)
    ///                 rotateY(0.6)
    ///                 rotateX(0.6)
    ///                 scale(0.5, 0.5, 0.5)
    ///                 if column == 2 { noFill() } else { fill(242, 115, 64) }
    ///                 if column == 0 { noStroke() } else { stroke(255) }
    ///                 model(pyramid)
    ///             }
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 下から見上げた同じ角錐が 3 つ並ぶ。左は橙色の塗りだけ、中は塗りに白い線、右は白い線だけ。線は角錐の稜線だけを通り、中にも右にも、底の四角を割る対角線は出ていない -->
    ///     ![下から見上げた同じ角錐が 3 つ並ぶ。左は橙色の塗りだけ、中は塗りに白い線、右は白い線だけ。線は角錐の稜線だけを通り、中にも右にも、底の四角を割る対角線は出ていない](https://i.gyazo.com/4210828318f8942f99a32979660a7e55.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=64b4eaac image=dade448ce712c53f
    // shot: 後で撮る
    public func model(_ model: Model) { liveCanvas()?.model(model) }
}
