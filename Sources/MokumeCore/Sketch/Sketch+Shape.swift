// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// 保持した形。
extension SketchPart {
    /// 形を構築して保持する。**毎フレーム構築し直さずに済む。**
    ///
    /// 構築するのは `setup()` で 1 度だけ。`draw()` では、保持した形を ``shape(_:_:_:)-(Shape,_,_)`` で
    /// 置くだけでよい。下は 1 枚の葉を 1 度だけ構築して、3 行 × 6 列に置いたもの —
    /// 18 枚どれも、同じ形から出ている (置くときに回しているので、傾きは 1 枚ごとに違う)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var leaf: Shape! -->
    ///     ```swift
    ///     func setup() {
    ///         leaf = createShape {
    ///             noStroke()
    ///             fill(102, 204, 89)
    ///             beginShape()
    ///             vertex(0, -20)
    ///             bezierVertex(14, -14, 14, 14, 0, 20)
    ///             bezierVertex(-14, 14, -14, -14, 0, -20)
    ///             endShape(.close)
    ///         }
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         for i in 0..<18 {
    ///             push {
    ///                 translate(45 + Float(i % 6) * 62, 60 + Float(i / 6) * 90)
    ///                 rotate(Float(i) * 0.35)
    ///                 shape(leaf)
    ///             }
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ緑の葉が 3 行 × 6 列に並び、1 枚ずつ少しずつ傾きが違う -->
    ///     ![同じ緑の葉が 3 行 × 6 列に並び、1 枚ずつ少しずつ傾きが違う](https://i.gyazo.com/2f36292c95805b16b85e4c7d23d4eefb.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 色は形の中に焼き付く
    ///
    /// 中で呼んだ ``fill(_:)-(Color)`` や ``stroke(_:)`` は、構築した時点で頂点の色になる。
    /// **だから塗りや輪郭は形の中で決める** — 置くときに外から ``fill(_:)-(Color)`` を変えても
    /// 形の色は変わらない。構築するコードを読めば何色になるかが分かり、置く側の
    /// コードを読んでも分からない、という形にしてある。
    ///
    /// 下は、置く側で ``fill(_:)-(Color)`` を橙・水色・黄と替えながら、そのつど円と葉を並べたもの。
    /// 円は外の塗りの色に変わるが、葉は構築したときの緑のまま出る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var leaf: Shape! -->
    ///     ```swift
    ///     func setup() {
    ///         leaf = createShape {
    ///             noStroke()
    ///             fill(102, 204, 89)
    ///             beginShape()
    ///             vertex(0, -20)
    ///             bezierVertex(14, -14, 14, 14, 0, 20)
    ///             bezierVertex(-14, 14, -14, -14, 0, -20)
    ///             endShape(.close)
    ///         }
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         circle(70, 120, 60)
    ///         shape(leaf, 70, 200)
    ///         fill(89, 191, 242)
    ///         circle(200, 120, 60)
    ///         shape(leaf, 200, 200)
    ///         fill(242, 217, 89)
    ///         circle(330, 120, 60)
    ///         shape(leaf, 330, 200)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 上に橙・水色・黄の円が 1 つずつ、その下に同じ緑の葉が 1 枚ずつ並んでいる -->
    ///     ![上に橙・水色・黄の円が 1 つずつ、その下に同じ緑の葉が 1 枚ずつ並んでいる](https://i.gyazo.com/908e25a33a2a47f30fedb6b75e154b3d.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **焼き付くのは色だけではない。** 構築の間に効いていた ``shader(_:)`` と、
    /// そのとき渡していた値・描画先・数の並びも形が持ち歩く。置く前に ``resetShader()``
    /// しても、別のシェーダへ切り替えても、形は記録した塗りで出る。線の太さ
    /// (``strokeWeight(_:)``) も記録したものが残るが、立体の線は**置いたときの画面の
    /// 画素**で出る — 回して置いても、奥や手前へ置いても、拡大して置いても、その場で
    /// 描いた線と同じ太さと位置になる。
    ///
    /// 置く場所は別で、``translate(_:_:)`` や ``rotate(_:)`` は置くときに効く。
    /// 色は形のもので、場所は置き方のもの、という切り分けである。
    ///
    /// ## 中で触った設定は外へ残らない
    ///
    /// 構築の中で呼んだ ``fill(_:)-(Color)`` ・ ``stroke(_:)`` ・ ``blendMode(_:)`` ・
    /// ``shader(_:)`` ・ ``numbers(_:)`` ・ `texture()` などの描き方は、抜けると構築する前の
    /// 状態へ戻る。曲線の分割数とテンション (``curveDetail(_:)`` ・ ``curveTightness(_:)``) も同じである。
    /// 形に焼き付くだけで、そのあとに描くものには効かない — 中で ``curveDetail(_:)`` を下げて
    /// 構築した形は粗く分割され、外の曲線は元の分割数のまま出る。
    ///
    /// ノイズのシードと詳細度 (``noiseSeed(_:)`` ・ ``noiseDetail(_:_:)``) も抜けると戻るが、**形に
    /// 焼き付くのは、中で ``noise(_:_:_:_:)`` が返した値 (それで決めた位置や色) だけである。**
    /// シェーダの `mokume_noise` は置いたときのシードで引くので、中でシードを書いてシェーダで塗った形も、置いた
    /// ときのシードで出る。中で書き換えても、構築の前に置いたものは置いた時点のシードのまま描かれ、
    /// 形も中で描いたものを持つ (いつ書き換えてもよい)。
    ///
    /// 乱数のシード (``randomSeed(_:)``) も抜けると戻る。**中でシードを書くと、そこから抜けるまでは中で決めた
    /// 列で引き、抜けた後の列は最初に書く直前の状態から続く。** シードを書く前に中で ``random()`` を引いた
    /// 分と、シードを書かずに引いた分は、外で引いたのと同じく 1 本の列を進める。グラフィックス (``createGraphics(_:_:)``) の
    /// `createShape { }` でも、``Canvas`` を直に作った描画先 (``Canvas/init(target:gpu:)``) とそこから作った
    /// グラフィックスの `createShape { }` でも、`setup()` と ``Sketch/draw()`` のどちらで構築しても同じである。
    /// スケッチの API で書いたノイズのシードと詳細度も、どの描画先で構築しても同じく戻る。
    ///
    /// ```swift
    /// randomSeed(1)
    /// let petals = createShape {
    ///     randomSeed(42)
    ///     circle(random(100), 50, 10)
    /// }
    /// let next = random()  // シード 1 の列の 1 つ目。中で書いたシード 42 の続きではない
    /// ```
    ///
    /// 外でも同じシードを使い続けたいなら、構築した後で ``randomSeed(_:)`` を書き直す。
    ///
    /// **戻るのは、構築している描画先の状態と、スケッチの API で書いた状態だけである。** 別の描画先の API
    /// (`c.noiseSeed(_:)`・`c.noiseDetail(_:_:)`・`c.fill(_:)` など) で、その描画先自身の状態を書いても、
    /// 抜けた後も書いたままである。直に作った描画先 (``Canvas/init(target:gpu:)``) とそこから作った
    /// グラフィックスは、ノイズの状態を本体と共有しないので、`c.noiseSeed(_:)` は `c` のシードを書き、構築を
    /// 抜けても戻らない。本体から作ったグラフィックス (``createGraphics(_:_:)``) はノイズの状態を本体と共有するので、
    /// `pg.noiseSeed(_:)` は本体のシードを書き、スケッチの API と同じく戻る。
    ///
    /// <!-- example: 文脈 let c: Canvas -->
    /// <!-- example: 文脈 let pg: Canvas -->
    /// <!-- example: 文脈 init() throws { let gpu = try RenderDevice(); c = try Canvas(target: RenderTarget(gpu: gpu, width: 120, height: 120), gpu: gpu); pg = try Self.createGraphics(120, 120) } -->
    /// ```swift
    /// noiseSeed(1)
    /// c.noiseSeed(1)                // c は直に作った描画先
    /// let s = createShape {
    ///     c.noiseSeed(42)           // c のシードを書く。本体のシードではない
    ///     pg.noiseSeed(42)          // pg は本体から作ったグラフィックス。本体のシードを書く
    ///     circle(c.noise(0.3) * 100, 50, 10)   // シード 42 の値が形に焼き付く
    /// }
    /// let v = c.noise(0.3)          // シード 42 のまま。本体の `noise(0.3)` と `pg` はシード 1 に戻っている
    /// ```
    ///
    /// `c` の状態は、`c` のこれからの描画にも属している。`c` で描いた図形が形に記録されないのと同じく、
    /// 別の描画先の API で書いた設定は構築の終了時の対象ではない。
    ///
    /// **``push(fileID:line:)`` で積んだのと同じにはならない。** ``push(fileID:line:)`` はシェーダと数の並びを
    /// 積まないが、構築は 2 つとも戻す。戻し方も push / pop に頼らないので、
    /// `setup()` で構築しても同じように戻る。
    ///
    /// ## 中の push / pop は、中で閉じる
    ///
    /// 構築の中の ``push(fileID:line:)`` / ``pop(fileID:line:)`` は**構築の中だけで効く**。`setup()` で
    /// 構築しても効き方は変わらず、中で積んだまま抜けても、外の ``pop(fileID:line:)`` がそれを
    /// 拾うことはない。中の ``pop(fileID:line:)`` も、外で積んだ段には届かない。
    ///
    /// ## 中で呼んでも効かない API
    ///
    /// 形に焼き付く先が無い API は、構築の中では 1 度注意して何もしない。**`draw()` の中で
    /// 構築しても `setup()` で構築しても同じ**で、構築の後にも残らない。
    ///
    /// - ``background(_:)-(Color)`` (``background(_:)-(Surroundings)`` も): 塗り直しは描画先全体を描き直すことで、
    ///   形には持たせられない。構築の前か後で呼ぶ
    /// - 構築している描画先自身の画素の読み書き (``get(_:_:)``・``set(_:_:_:)``・``pixels``・``loadPixels()``):
    ///   構築したものはまだ描いていないので読めない。``get(_:_:)`` は透明を返し、``pixels`` は読み込み
    ///   直さずにいまのコピーを返す (このフレームでまだ読んでいなければ、前に読んだときの画像)。
    ///   どちらも状態は変えない。書き込みは書かれない。**別の描画先 (先に置いたグラフィックス) の画素は、読みも書きも
    ///   断らない** — 下の「中で描き換えても、形もフレームも崩れない」
    /// - シーンの記述 (視点と投影・``clip(_:_:_:_:)``・``effects(_:)``・光・``surroundings(_:)``・
    ///   影・材質・パーティクル・`compute()`): 形が持ち歩けるのは描き方と変換だけで、
    ///   どこへ置くか分からない形には光も視点も持たせられない。切り抜きは描画先の座標で効く。
    ///   構築の前か後で書く
    /// - ``exposure(_:)``・``toneMapping(_:)``: 描画先全体の明るさを決めるもので、形には焼き付かない
    /// - ``filter(_:)``: 呼んだ時点の画像へ効果を掛けてフラッシュするので、構築したものはまだ描いていない形には掛けられない。
    ///   注意して何もしない。構築の前か後で呼ぶ
    /// - 構築している描画先のフレームを始めること (グラフィックスの `createShape { }` の中の、そのグラフィックスの
    ///   `beginDraw()`・`draw { }`): 始めると、それまでに構築したものが捨てられる。`beginDraw()` は何も
    ///   せず (それと対の `endDraw()` も何もしない。構築の前に開いたフレームを閉じも、終了時まで待たせも
    ///   しない。開いているフレームへの重ね呼びの対も同じ)、`draw { }` はクロージャを構築の続きとして実行して
    ///   中で描いたものを形に入れる。対は後入れ先出しで取り、`beginDraw()` の後の `endDraw()` はその対になる
    ///   (外のフレームは、対の `beginDraw()` が無い `endDraw()` で閉じる)。対の `beginDraw()` が無い `endDraw()` は、
    ///   フレームの外なら `beginDraw()` より前だと注意する。
    ///   フレームは開かないので、フレームを開くのは構築の前か後にする。
    ///   構築の前に開いたフレームが続いているなら、`draw { }` はその続きとして走る
    ///
    /// ## 中で描き換えても、形もフレームも崩れない
    ///
    /// 次のことは構築の中でしてよい。形は中で描いたものを持ち、中で描いたものはそのフレームに
    /// 出ず、構築の前に置いたものは置いた時点のまま描かれる。
    ///
    /// - ノイズの設定 (``noiseSeed(_:)``・``noiseDetail(_:_:)``) を書き換える。構築の前に置いた
    ///   ものは置いた時点の設定で、中で置いたものは中の設定で描かれ、抜けると外の設定へ戻る
    /// - 同じフレームで先に置いたグラフィックスを、中で描き換える (`beginDraw()` から `endDraw()` まで)。
    ///   先に置いた所は描き換える前の画像で出る。形の中で置いたグラフィックスは、形を置いたときの画像を読む。
    ///   1 フレームに「置く → 描き換える」を 4 回より多く繰り返した分と、描き換える前の画像のコピーを用意できな
    ///   かった分 (置いた側はコピーを 4 枚まで持つ・``createGraphics(_:_:)``) は、先に置いた所をフラッシュして守る。
    ///   フラッシュするのは構築の前に置いたものだけで (そこで区切りが入る)、形は中で描いたものを持ち、中で
    ///   描いたものはフレームに出ない
    /// - 同じフレームで先に置いたグラフィックス (``createGraphics(_:_:)``) の画素を、中で読み書きする (``get(_:_:)``・
    ///   ``set(_:_:_:)``・``pixels``・``loadPixels()``。書くのはグラフィックスのフレームの中)。グラフィックスの色が読める。
    ///   読み込み直しが要るときは、描き換えと同じく置いた側が置いた時点の画像をコピーし (読んでも置いた画像は変わらない)、
    ///   コピーの上限とコピーの失敗のときも、フラッシュするのは構築の前に置いたものだけで、形は中で描いたものを持つ。
    ///   **拒否するのは、構築している描画先自身の画素の読み書きだけ**
    ///   ([#2203](https://github.com/mokume-metal/mokume/issues/2203))。**代償:** ピクセル密度 1 の描画先は、読むだけでも置いた側の
    ///   コピーを 1 枚使う。1 フレームにコピーの上限を越えて読むと、置いた側に区切りが入り、区切りより前の描画先は後から
    ///   置いた立体の影を受けない (形は残る)
    /// - グラフィックスの `createShape { }` の中で、構築の前に開いたそのグラフィックスのフレームを閉じる
    ///   (`endDraw()` を呼ぶ)。そこでは閉じず (1 度注意する)、構築の終了時 (入れ子なら一番外) で
    ///   フレームを閉じる。閉じた後に描いたものも形に入る。**終了時までは、そのグラフィックスはまだ描いている
    ///   扱いである** — 別の描画先へ置く (`image(pg)` など) と前の画像を読む。構築の残りで `beginDraw()` を
    ///   呼んでも、フレームを始め直さずに注意して何もしない (上の「中で呼んでも効かない API」)
    ///
    /// 開いたフレームを持つグラフィックスの `createShape { }` の中で、本体の描画先のフレームを始めても
    /// (`canvas.beginDraw()` を呼ぶか `canvas.draw { }` を開く)、形は空にならない。本体のフレームの始まりは、
    /// 構築中のグラフィックスの開いたフレームをその場では捨てず、構築の終了時まで待たせる
    /// ([#2509](https://github.com/mokume-metal/mokume/issues/2509))。形は中で描いたものを持ち、そのフレームは
    /// 終了時で、`endDraw()` を呼ばずに本体のフレームが進んだグラフィックスと同じく描かずに捨てる (注意する)。終了時の後の
    /// `endDraw()` は、既に捨てたと言って何もしない。構築の前にそのフレームへ置いたものは描かれない。
    ///
    /// ## 座標は形自身のもの
    ///
    /// 構築の間、変換はまとめられている。どこで構築しても同じ形になり、
    /// ``shape(_:_:_:)-(Shape,_,_)`` の与える位置がそのまま形の原点になる。
    ///
    /// **まとめられるのは構築に入る時点までで、中で書いた変換は形に焼き付く。**
    /// 下のように 1 つの形の中で配置を書き分けられ、`setup()` で構築しても
    /// `draw()` で構築しても同じ形になる。
    ///
    /// <!-- example: 文脈 var leaf: Shape! -->
    /// ```swift
    /// let cluster = Shape.group(
    ///     (0..<9).map { index in
    ///         createShape {
    ///             push {
    ///                 translate(Float(index % 3) * 46, Float(index / 3) * 46)
    ///                 rotate(Float(index) * 0.4)
    ///                 shape(leaf)
    ///             }
    ///         }
    ///     })
    /// ```
    ///
    /// ## 組にしても描く回数は増えない
    ///
    /// ``Shape/group(_:)`` と `+` は形を**1 本の頂点の並びへまとめる**。子の一覧を持って
    /// 1 つずつ描く作りではないので、「保持にしたのに速くならない」が起きない。
    ///
    /// ## 描画先を取れない所で呼ぶと空の形になる
    ///
    /// 形を記録する描画先が要るので、`setup()` か ``Sketch/draw()`` の中で呼ぶ。実行中のスケッチを取得できない所
    /// (実行の外で作ったスケッチの初期化子の中・後片付けの後など。場合は ``ImageFailure/notRunning(call:)`` と同じ) で呼ぶと、落ちずに空の形 (``Shape/empty``) を返し、
    /// 1 度だけ警告する。中身は呼ばれ、中の語彙も何もせずに警告する
    /// ([#2683](https://github.com/mokume-metal/mokume/issues/2683))。
    // shot: 1 snippet=f93591b4 image=986e24c0c0e0e8dd
    // shot: 2 snippet=77b00113 image=b80b89076b1f1b8b
    public func createShape(_ body: () -> Void) -> Shape {
        // 走っていなければ、形を記録する面が無い。投げない口なので止めずに空の形を返し、1 度だけ
        // 警告する (#2683・#2265 の決定)。中身は呼ぶ — 中の語彙も同じ控えへ言い、何を呼んでいたかが
        // 警告に残る
        guard let canvas = liveCanvas(.make(returning: "an empty shape")) else {
            body()
            return .empty
        }
        return canvas.createShape(body)
    }

    /// 保持した形を、**配置ぶんだけまとめて置く**。
    ///
    /// 同じ形をたくさん置くときは、これがいちばん速い。渡した配置は 1 つの列に並べて追加して描くので、
    /// 1 万個置いても**描く回数は 1 回**になる。
    ///
    /// **描く回数が 1 回なのは、下の `box(6)` のように ``Shape/drawCallCount`` が 1 の形である。**
    /// 三角形で構成する図形 (`triangle`・`beginShape()` など) と距離関数で描く図形 (`rect`・`circle`・
    /// `line` など) が混ざった形や、途中で混ぜ方・貼る画像・シェーダが変わる形のように、
    /// ``Shape/drawCallCount`` が 2 以上の形は、立体だけでできていても、配置ごとにその回数ずつ描く —
    /// 1 万か所に置けば 1 万倍になり、1 つずつ置いたときと同じ回数である。重なる配置の前後を、1 つずつ
    /// 置いたときと同じ配置の順に保つためである。
    ///
    /// そうした形に立体が含まれていると、立体の部分も配置ごとに置き直す (1 つずつ置いたときと同じ)。
    /// 立体の頂点を配置の数だけコピーし直す (コピーする量も、区間ごとに 1 度から区間 × 配置に増える) し、
    /// 半透明の所を持つ立体の裏 → 表の描き分けも配置ごとになる。区間が 1 つの立体の形なら、頂点は
    /// 1 度だけコピーして配置を並べる。
    ///
    /// ```swift
    /// let grain = createShape { box(6) }
    /// var places: [Placement] = []
    /// for _ in 0..<5000 {
    ///     places.append(
    ///         Placement(
    ///             x: random(width), y: random(height),
    ///             rotation: Vector3(0, random(2 * Float.pi), 0)))
    /// }
    /// shape(grain, at: places)
    /// ```
    ///
    /// **1 つずつ置いたときと同じ描画結果になる。** `push { translate(…) }` の
    /// 繰り返しで書いても、まとめて渡しても、経路は 1 本しかない。
    ///
    /// ``Placement/fill`` を渡すと、その配置の色に**掛かる** (渡さなければ何も
    /// 掛からない)。
    ///
    /// 下は、白で記録した葉を、位置・回転・大きさの違う 5 か所に置いたもの。上の段は
    /// まとめて渡し、中の段は `push { }` の中で `translate()` / `rotate()` / `scale()` して
    /// 1 つずつ置いている。2 つの段は同じ描画結果になる。下の段は、中の段と同じ配置に ``Placement/fill``
    /// を渡したもので、白に掛かって色がつく。5 つ目だけは塗りを渡していないので、記録した白のまま出る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var leaf: Shape! -->
    ///     ```swift
    ///     func setup() {
    ///         leaf = createShape {
    ///             noStroke()
    ///             fill(255)
    ///             beginShape()
    ///             vertex(0, -20)
    ///             bezierVertex(14, -14, 14, 14, 0, 20)
    ///             bezierVertex(-14, 14, -14, -14, 0, -20)
    ///             endShape(.close)
    ///         }
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         let colors: [Color?] = [
    ///             .display(red: 0.95, green: 0.45, blue: 0.25),
    ///             .display(red: 0.35, green: 0.75, blue: 0.95),
    ///             .display(red: 0.95, green: 0.85, blue: 0.35),
    ///             .display(red: 0.40, green: 0.80, blue: 0.35),
    ///             nil,
    ///         ]
    ///         var plain: [Placement] = []
    ///         var tinted: [Placement] = []
    ///         for i in 0..<5 {
    ///             let (x, size, turn) = (50 + Float(i) * 75, 0.8 + Float(i) * 0.2, Float(i) * 0.5)
    ///             plain.append(Placement(x: x, y: 50, scale: size, rotation: Vector3(0, 0, turn)))
    ///             tinted.append(Placement(x: x, y: 250, scale: size, rotation: Vector3(0, 0, turn), fill: colors[i]))
    ///         }
    ///         shape(leaf, at: plain)          // 上の段: まとめて
    ///         shape(leaf, at: tinted)         // 下の段: 塗りも渡す
    ///
    ///         for i in 0..<5 {                // 中の段: 1 つずつ
    ///             push {
    ///                 translate(50 + Float(i) * 75, 150)
    ///                 rotate(Float(i) * 0.5)
    ///                 scale(0.8 + Float(i) * 0.2, 0.8 + Float(i) * 0.2)
    ///                 shape(leaf)
    ///             }
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 白い葉が 5 枚ずつ 3 段。右へ行くほど大きく傾いていて、上と中の段は同じ。下の段は左から橙・水色・黄・緑・白に染まっている -->
    ///     ![白い葉が 5 枚ずつ 3 段。右へ行くほど大きく傾いていて、上と中の段は同じ。下の段は左から橙・水色・黄・緑・白に染まっている](https://i.gyazo.com/d1fc1cdd00ea21fb29f255f32b81ef98.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=d2c9f141 image=848906fffea770df
    public func shape(_ shape: Shape, at placements: [Placement]) {
        guard let canvas = liveCanvas() else { return }
        canvas.shape(shape, at: placements)
    }

    /// 計算が書いた数の並びを配置として読み、保持した形をまとめて置く。**GPU が書いた位置を、CPU に
    /// 読み戻さずに置く。**
    ///
    /// ``shape(_:at:)`` は配置を CPU の配列で受けるので、計算 (``compute(_:over:reads:writes:)``) が
    /// 動かした位置で置くには、毎フレーム ``Numbers`` を読み戻して (``read(_:)``) 配列を作る — 読み戻す間、
    /// そのフレームの続きが止まる。こちらは並びを GPU に置いたまま読み、読み戻しも待ちも無い。
    ///
    /// `.position` では、並びの 3 つが 1 か所の位置 (x・y・z) になる。3×N 個の並びが N か所で、
    /// 同じ位置の ``Placement`` の配列で置いた画像と画素まで一致する。
    ///
    /// `.positionAndHeading` では、並びの 6 つが 1 か所の位置 (x・y・z) と進む向き (x・y・z) になり、
    /// **形の +x 軸を進む向きへ向けて**置く。形の +y 軸は画面の平面 (x と y の平面) に留まり、進む向きの軸まわりには
    /// ひねらない。進む向きが画面の平面の中なら、`push()`・`translate(_:_:_:)`・`rotateZ(_:)`・`shape(_:)`・`pop()`
    /// と書いて置いたのと同じになる (向きの 0 が +x (右))。奥行きへ向かう向きは、続けて仰角の分だけ
    /// `rotateY(_:)` で回したのと同じである。向きの長さは問わないので、速度をそのまま書いてよい。長さ 0 の
    /// 向きは回さずに置く。形を作るときは、進ませたい側を +x へ向けておく。
    ///
    /// <!-- example: 文脈 var cube: Shape! -->
    /// <!-- example: 文脈 let positions: Numbers -->
    /// <!-- example: 文脈 init() throws { positions = try Self.makeNumbers(count: 72) } -->
    /// ```swift
    /// func draw() {
    ///     shape(cube, at: positions, layout: .position)
    /// }
    /// ```
    ///
    /// 下は、計算が 24 個の位置を円に並べて毎フレーム回し、その位置に立方体を置いたもの。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var cube: Shape! -->
    ///     <!-- example: 文脈 let carousel: Computation -->
    ///     <!-- example: 文脈 let positions: Numbers -->
    ///     ```swift
    ///     init() throws {
    ///         // 24 個の位置 (x, y, z) を、円に並べて turn だけ回す
    ///         carousel = try Self.makeComputation(
    ///             """
    ///             kernel void carousel(device float *position [[buffer(0)]],
    ///                                  constant Values &values [[buffer(MOKUME_VALUES)]],
    ///                                  uint id [[thread_position_in_grid]])
    ///             {
    ///                 float angle = float(id) / 24.0 * 6.2832 + values.turn;
    ///                 position[id * 3] = 200.0 + 110.0 * cos(angle);
    ///                 position[id * 3 + 1] = 150.0 + 110.0 * sin(angle);
    ///                 position[id * 3 + 2] = 0.0;
    ///             }
    ///             """,
    ///             name: "carousel", values: ["turn": 0])
    ///         positions = try Self.makeNumbers(count: 24 * 3)
    ///     }
    ///
    ///     func setup() {
    ///         cube = createShape {
    ///             noStroke()
    ///             fill(242, 115, 64)
    ///             box(20)
    ///         }
    ///     }
    ///
    ///     func draw() {
    ///         carousel.set("turn", .number(Float(frameCount) * 0.03))
    ///         compute(carousel, over: 24, writes: [positions])
    ///         background(23, 26, 31)
    ///         lights()
    ///         shape(cube, at: positions, layout: .position)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙の立方体 24 個が、円周に等間隔で並ぶ -->
    ///     ![橙の立方体 24 個が、円周に等間隔で並ぶ](https://i.gyazo.com/a334a5bb54b5d5779fc12409eae69936.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 下は、2 万匹の群れを計算が毎フレーム進め、1 匹ごとの位置と速度 (6 つ) をそのまま
    /// `.positionAndHeading` で読んで、進む向きを向いた細い三角錐を置いたもの。群れは中心のまわりに渦を巻く。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var dart: Shape! -->
    ///     <!-- example: 文脈 let flock: Computation -->
    ///     <!-- example: 文脈 let agents: Numbers -->
    ///     ```swift
    ///     init() throws {
    ///         // 1 匹 6 つ: 位置 (x, y, z) と速度 (x, y, z)。速度がそのまま進む向きになる
    ///         flock = try Self.makeComputation(
    ///             """
    ///             kernel void flock(device float *agent [[buffer(0)]],
    ///                               constant Values &values [[buffer(MOKUME_VALUES)]],
    ///                               uint id [[thread_position_in_grid]])
    ///             {
    ///                 device float *a = agent + id * 6;
    ///                 float3 p = float3(a[0], a[1], a[2]);
    ///                 float3 v = float3(a[3], a[4], a[5]);
    ///                 float2 away = p.xy - float2(200.0, 150.0);
    ///                 float r = max(length(away), 1.0);
    ///                 float ring = 24.0 + float(id % 113);          // 1 匹ずつ回る半径
    ///                 float2 around = float2(-away.y, away.x) / r;  // 渦の向き
    ///                 float2 pull = -away / r * (r - ring) * 0.03;  // 回る半径へ戻す
    ///                 float lift = sin(values.time * 2.0 + r * 0.05) * 1.5 - p.z * 0.02;
    ///                 v += (float3(around * 2.0 + pull, lift) - v) * 0.06;
    ///                 p += v;
    ///                 a[0] = p.x; a[1] = p.y; a[2] = p.z;
    ///                 a[3] = v.x; a[4] = v.y; a[5] = v.z;
    ///             }
    ///             """,
    ///             name: "flock", values: ["time": 0])
    ///         agents = try Self.makeNumbers(count: 20_000 * 6)
    ///     }
    ///
    ///     func setup() {
    ///         // 先 (円錐の頂) を +x へ向けた三角錐。進む向きへ向くのは +x
    ///         dart = createShape {
    ///             noStroke()
    ///             fill(120, 200, 255)
    ///             rotateZ(Float.pi / 2)
    ///             cone(1, 7, detail: 3)
    ///         }
    ///         var start: [Float] = []
    ///         for _ in 0..<20_000 {
    ///             let angle = random(2 * Float.pi)
    ///             let radius = random(24, 136)
    ///             start += [200 + radius * cos(angle), 150 + radius * sin(angle), random(-20, 20), 0, 0, 0]
    ///         }
    ///         agents.set(start)
    ///     }
    ///
    ///     func draw() {
    ///         flock.set("time", .number(time))
    ///         compute(flock, over: 20_000, writes: [agents])
    ///         background(12, 16, 24)
    ///         lights()
    ///         shape(dart, at: agents, layout: .positionAndHeading)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 紺の下地に、水色の細い三角錐 2 万個が輪になって渦を巻き、どれも回る向きの先を向いている | symmetric=xy -->
    ///     ![紺の下地に、水色の細い三角錐 2 万個が輪になって渦を巻き、どれも回る向きの先を向いている](https://i.gyazo.com/19c4aacba807cb24a9755d3c5523323c.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 置ける形
    ///
    /// **立体が 1 つだけで、輪郭の線を持たない形**だけが置ける (構築の中で `noStroke()` にした不透明な
    /// `box(_:)`・`cone(_:_:)` など)。位置が GPU にあるので、配置ごとに CPU で頂点を作り直す必要のある
    /// 形 — 立体の線を持つ形・平面や基本図形が混ざる形・区間が 2 つ以上の形・半透明の色や貼る画像、重ねる以外の
    /// 混ぜ方、シェーダで描いた形 (裏面を先に描き分ける) — は置けず、**1 度だけ理由を警告して描かない**。
    /// 配置ごとの塗りや倍率は付けられない。形に焼いた色のまま描く。
    ///
    /// ## 並びの読み方
    ///
    /// - 長さが 1 か所の数 (`.position` は 3・`.positionAndHeading` は 6) で割り切れないときは、`count / 3`
    ///   (`.positionAndHeading` は `count / 6`) の切り捨ての数だけ置き、端数があることを 1 度だけ警告する
    /// - 数でない値・無限を含む 1 か所 (`.positionAndHeading` では位置か向きのどれか) は置かれず、残りは並びの
    ///   順に置かれる
    /// - 並びは、計算を呼んだ同じフレームの値で読む (前のフレームの値ではない)。計算より先にこの API を呼ぶと、
    ///   その計算が書く前の値を読む
    /// - `createShape(_:)` の中で呼ぶと置かれず、1 度だけ警告する。構築は配置を頂点へ焼くが、
    ///   GPU が書いた位置は CPU に無いので焼けない
    /// - 計算は描くところ (`draw()`) の中だけで効く (``compute(_:over:reads:writes:)``)。外で呼ぶと置かれず、
    ///   1 度だけ警告する
    ///
    /// ## 費用
    ///
    /// 位置の数に比例したバッファとフラグ用のバッファを、並びと読み方ごとに 1 度だけ確保して使い回す (毎フレーム確保しない)。
    /// 1 か所あたり 128 バイトのバッファを持つ。同じフレームで何度呼んでも、呼び出しごとに別のバッファを使う。
    ///
    /// - **同じフレームで呼ぶ回数ぶんバッファを持ち、描画先が生きている間は縮まない。** 並びが大きいほど、
    ///   1 フレームで多く呼ぶほど重い (100 万か所の並びを 100 回呼ぶ描き方は、約 12.8GB のバッファを持つ)。
    ///   パーティクルと同じ性質である
    /// - **バッファは描画先ごとに持つ。** 同じ並びを本体とグラフィックス (`createGraphics`) の両方で置くと、それぞれの
    ///   描画先が自分のバッファを持つ (二重に持つ)
    /// - 並びを手放すと、バッファは次のフレームの頭で手放される (呼び出しの無いフレームでも)
    /// - バッファや計算の準備に失敗すると、その呼び出しは描かれず 1 度だけ警告する。失敗は一時的なことが
    ///   あるので、フレームを重ねながら間隔を延ばして (1・2・4…フレーム、上限 600 フレーム) 試し直す。
    ///   直れば、そのまま置かれるようになる
    // shot: 1 snippet=40a8afee image=7f42f1d697392b2b
    // shot: 2 snippet=c5279e60 image=752b8b90ad076a09
    public func shape(_ shape: Shape, at positions: Numbers, layout: Placement.Layout) {
        guard let canvas = liveCanvas() else { return }
        canvas.shape(shape, at: positions, layout: layout)
    }

    /// 保持した形を置く。
    ///
    /// 色は形が持っているものが使われ、置く場所といまの変換が効く。
    ///
    /// (`x`, `y`) は形の原点の位置で、省けば原点 (0, 0) になる。上の段は、(`x`, `y`) だけを
    /// 80・190・310 と動かして置いたもの。置く側の ``fill(_:)-(Color)`` は橙だが、葉の色は構築したときの
    /// 緑のままである (橙で塗られるのは、間に置いた円だけ)。下の段は、先に ``translate(_:_:)`` ・
    /// ``rotate(_:)`` ・ ``scale(_:_:)`` で原点を動かし、傾けて大きくしてから、位置を省いて置いたもの —
    /// いまの変換がそのまま効く。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var leaf: Shape! -->
    ///     ```swift
    ///     func setup() {
    ///         leaf = createShape {
    ///             noStroke()
    ///             fill(102, 204, 89)
    ///             beginShape()
    ///             vertex(0, -20)
    ///             bezierVertex(14, -14, 14, 14, 0, 20)
    ///             bezierVertex(-14, 14, -14, -14, 0, -20)
    ///             endShape(.close)
    ///         }
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)              // 置く側の塗り。葉の色には効かない
    ///         circle(200, 140, 30)
    ///         shape(leaf, 80, 80)
    ///         shape(leaf, 190, 80)
    ///         shape(leaf, 310, 80)
    ///
    ///         translate(150, 220)
    ///         rotate(Float.pi / 4)
    ///         scale(2, 2)
    ///         shape(leaf)                     // 位置を省けば、動かした原点に置かれる
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 上の段に緑の葉が 3 枚、間隔を変えて並ぶ。その下の中央に橙の小さな円、さらに下の左寄りに、斜めに傾いた大きな緑の葉が 1 枚 -->
    ///     ![上の段に緑の葉が 3 枚、間隔を変えて並ぶ。その下の中央に橙の小さな円、さらに下の左寄りに、斜めに傾いた大きな緑の葉が 1 枚](https://i.gyazo.com/1f0e15be9db82373891855c909a7787b.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **たくさん置くときは shape(_:at:) を使う。** こちらは 1 回ごとに頂点を
    /// 置き直すので、置く数だけ描く回数が増える。
    // shot: 1 snippet=73a8868f image=ae4ccd0717a1c283
    public func shape(_ shape: Shape, _ x: some ScalarConvertible = 0, _ y: some ScalarConvertible = 0) {
        guard let canvas = liveCanvas() else { return }
        let (x, y) = (x.asFloat, y.asFloat)
        canvas.shape(shape, x, y)
    }
}
