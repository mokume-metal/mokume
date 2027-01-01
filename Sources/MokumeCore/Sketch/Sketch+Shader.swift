// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// 利用者が書く塗り。
extension SketchPart {
    /// フラグメントシェーダを読み込む。
    ///
    /// `assets/waves.metal` に置くシェーダと、それを読む例:
    ///
    /// <!-- example: 資材 assets/waves.metal -->
    /// ```metal
    /// float4 paint(Fragment in, Values values) {
    ///     float wave = 0.5 + 0.5 * sin(in.place.x * 20 + in.time * values.speed);
    ///     return float4(values.tint.rgb * wave, 1);
    /// }
    /// ```
    /// <!-- example: 文脈 let waves: Shader -->
    /// ```swift
    /// init() throws {
    ///     // 組めなければ理由を名乗って投げる。行と桁は waves.metal の中で数える
    ///     waves = try Self.loadShader(
    ///         "assets/waves.metal",
    ///         values: ["speed": 2, "tint": .color(color(255, 128, 51))])
    /// }
    ///
    /// func draw() {
    ///     shader(waves)
    ///     rect(0, 0, width, height)
    /// }
    /// ```
    ///
    /// 文字列から作る ``createShader(_:name:values:surfaces:numbers:)`` も、ここに書いた規約のまま書ける。
    /// 値・サーフェス・平面と立体・秒数を 1 つずつ動かした例と絵は、そちらにある。
    ///
    /// ## 書くのは「その画素の色」だけ
    ///
    /// シェーダが用意するのは `paint` 1 本で、返すのはその画素の色である。下地との
    /// 混ぜ方 (``blendMode(_:)``) は書かなくてよい — 組み込みの塗りとまったく同じ
    /// 合成を通るので、**混ぜ方がシェーダによって食い違わない。**
    ///
    /// `Fragment` から読めるもの: キャンバス内の位置 (`position` は画素の中心・`place` は 0…1)・
    /// 読むサーフェスの位置 (`uv`)・図形の色 (`color`)・光を通す前の色 (`baseColor`)・読んだサーフェスの値 (`texel`)・
    /// 世界の座標での位置 (`worldPosition`。立体だけ)・秒数 (`time`)・キャンバスの大きさ (`resolution`)。
    ///
    /// **`uv` は形の中の位置で、`texture()` でテクスチャを貼っていなくても届く** — 平面の図形は囲みの箱の 0…1、
    /// 立体はメッシュの位置 (箱は面ごと・球は経緯) で、白い 1×1 のテクスチャを貼ったときと同じ値になる。
    /// `uv` から作った模様は形と一緒に動き、`circle` にも `rect` にも `box` にもテクスチャのように収まる。
    /// `place` から作った模様はキャンバスに留まり、形はウィンドウのように模様を覗く。
    ///
    /// **`color` と `texel` は線形・アルファ乗算済みで、返す色も乗算済みで返す。** 不透明度を
    /// 変えるなら 4 成分に同じ数を掛ける。`rgb` はそのままで α だけ書き換えると、乗算済みの
    /// 規約が崩れて下地を越えて光る (型では塞げない — GPU 側の規約である)。
    ///
    /// ```metal
    /// return float4(in.color.rgb, 0.3);  // 誤り: rgb が α を超え、下地を越えて光る
    /// return in.color * 0.3;             // 正しい: 4 成分を 0.3 倍にして、薄くする
    /// ```
    ///
    /// **`position` と `resolution` は、スケッチの座標と同じ出す画素で届く。**
    /// ``SketchSettings/pixelDensity`` を下げても、スケッチの座標で書いた値と比べられる。
    /// ピクセル密度 1 では `position` は整数 + 0.5 の値で、1 未満では描く画素の中心を出す画素へ
    /// 換算した値 (0.5 なら 1, 3, 5, …) になる。
    ///
    /// ## 渡す値は読み込むときに宣言する
    ///
    /// `values` に書いた名前が、シェーダから `values.名前` で読める。後から名前を増やすと
    /// シェーダごと再ビルドになるので、**名前は読み込むときに決め、値だけを後から変える**
    /// (``Shader/set(_:_:)-(_,ShaderValue)``)。
    ///
    /// 名前は文字か `_` で始まり、文字・数字・`_` が続くもの (`tint`・`_k1`・`波`) に限る。
    /// 空白や記号を含む名前 (`"tint color"`) や空の名前、Metal の予約語や型と同じ名前 (`half`) は、
    /// 読み込みの時点で名指しで拒否される (``ShaderFailure/notCompilable(path:reason:)``)。`surfaces` の
    /// 名前も同じ。
    ///
    /// 渡せるのは **float 換算で 64 個まで** (色は 4 個ぶん・2 つ組は 2 個ぶん) — 値は列
    /// ごとに 1 つの領域へ載せるので、上限は動かせない。超えた宣言は読み込みの時点で拒否される。
    ///
    /// ## サーフェスも名前で渡せる
    ///
    /// `surfaces` に書いた名前が、シェーダから `surfaces.名前` で読める。**渡せるのは
    /// 読み込んだ画像と、自分で描いたサーフェスの両方**である。
    ///
    /// `assets/blended.metal` に置くシェーダと、それを読む例:
    ///
    /// <!-- example: 資材 assets/blended.metal -->
    /// ```metal
    /// float4 paint(Fragment in, Values values, Surfaces surfaces) {
    ///     float4 wood = mokume_sample(surfaces.grain, in.uv);
    ///     float4 dirt = mokume_sample(surfaces.smudge, in.place);
    ///     return float4(wood.rgb * mix(1.0, dirt.r, values.amount), wood.a);
    /// }
    /// ```
    /// <!-- example: 文脈 let blended: Shader -->
    /// ```swift
    /// init() throws {
    ///     let bark = try Self.loadImage("assets/bark.png")
    ///     let smudge = try Self.createGraphics(256, 256)
    ///     blended = try Self.loadShader(
    ///         "assets/blended.metal",
    ///         values: ["amount": 0.7],
    ///         surfaces: ["grain": .image(bark), "smudge": .graphics(smudge)])
    /// }
    /// ```
    ///
    /// **サーフェスを宣言したシェーダだけ、受け取るものが 1 つ増える。** 宣言していないシェーダは
    /// `paint(Fragment, Values)` のままで、書き換えなくてよい。
    ///
    /// 渡せるのは **4 枚まで** — サーフェスは名前ごとにスロットを 1 つ使い、スロットの数はシェーダによらず
    /// 決まっている。超えた宣言は読み込みの時点で拒否される。値と同じく、**名前は
    /// 読み込むときに決め、サーフェスだけを後から差し替える** (``Shader/set(_:_:)-(_,ShaderSurface)``)。
    ///
    /// ## 数の並びも名前で渡せる
    ///
    /// `numbers` に書いた名前が、シェーダから `numbers.名前[i]` で読める。渡すのは ``makeNumbers(count:)``
    /// で作った並びで、計算 (``compute(_:over:reads:writes:)``) が書いた数も、CPU が書いた数も読める。
    ///
    /// `assets/levels.metal` に置くシェーダと、それを読む例:
    ///
    /// <!-- example: 資材 assets/levels.metal -->
    /// ```metal
    /// float4 paint(Fragment in, Values values, Numbers numbers) {
    ///     uint i = min(uint(in.place.x * 4.0), 3u);
    ///     float level = numbers.heights[i] * numbers.gains[i];
    ///     return in.color * step(1.0 - in.place.y, level);
    /// }
    /// ```
    /// <!-- example: 文脈 let levels: Shader -->
    /// ```swift
    /// init() throws {
    ///     let heights = try Self.makeNumbers(count: 4)
    ///     heights.set([0.2, 0.9, 0.5, 0.7])
    ///     let gains = try Self.makeNumbers(count: 4)
    ///     gains.fill(1)
    ///     levels = try Self.loadShader(
    ///         "assets/levels.metal", numbers: ["heights": heights, "gains": gains])
    /// }
    /// ```
    ///
    /// **並びを名前で宣言したシェーダだけ、受け取るものが 1 つ増える** (サーフェスと同じ)。サーフェスと並びの両方を
    /// 宣言したシェーダは `paint(Fragment, Values, Surfaces, Numbers)` と、サーフェス・並びの順に受け取る。
    /// 渡せるのは **4 本まで**で、名前は読み込むときに決め、並びだけを後から差し替える
    /// (``Shader/set(_:_:)-(_,Numbers)``)。並びの中身は、置いた時点ではなくフラッシュの時点のものが
    /// 届く (``Numbers`` の「読む側ごとに、効く時刻が違う」)。
    ///
    /// 1 本だけなら、名前を付けずに ``numbers(_:)`` で渡して `in.numbers[i]` で読む形も使える。
    ///
    /// ## 平面にも立体にも同じシェーダが効く
    ///
    /// **書き分けは要らない。** `rect` にも `box` にも同じシェーダが同じ規約で効く —
    /// 前置きの配り方も、渡す値も、バッファも同じである。立体では `Fragment` の
    /// `color` に**光と材質を通したあとの色**が入るので、`in.color` をそのまま
    /// 返せば組み込みの塗りと同じ絵になり、そこから変えていける。
    ///
    /// 光の当たり方そのものを書き直す (トゥーン・点光源風の陰影) なら、光を通す**前**の色 `in.baseColor` と、
    /// 世界の座標での位置 `in.worldPosition`・向き `in.worldNormal` を読む。`noLights()` で光を切らずに書ける:
    ///
    /// ```metal
    /// float4 paint(Fragment in, Values values) {
    ///     float n = max(dot(in.worldNormal, normalize(values.light)), 0.0);
    ///     float band = floor(n * values.bands) / values.bands;
    ///     return float4(in.baseColor.rgb * (0.3 + 0.7 * band), in.baseColor.a);
    /// }
    /// ```
    ///
    /// 平面の図形には光が当たらないので、`baseColor` は `color` と同じで、`worldPosition` は 0 である。
    ///
    /// シェーダが書けるのは**その画素の色だけ**で、頂点の扱い方は差し替えられない。
    /// まとめ描き (``shape(_:at:)``) は頂点の側の仕組みなので、**シェーダを使っても
    /// まとまり方は変わらない。**
    ///
    /// ## 保存したら差し替わる
    ///
    /// 在処のあるシェーダは保存を拾って再ビルドされる。**アセットのディレクトリ (`assets/`) のシェーダは、
    /// `mokume watch` の下なら元のファイル (`Sources/<target>/assets/…`) を読む** — 保存すると
    /// 作り直さずに次のフレームの頭で差し替わる。`mokume run` は `assets/` のシェーダをビルドが束へコピーした
    /// コピーから読むので、保存しても差し替わらない (実行し直す)。**ビルドに失敗しても絵は消えない** —
    /// 前のシェーダがそのまま残り、失敗の理由は観測の警告に出る。平面と立体の両方が
    /// ビルド済みになってはじめて差し替わるので、片方だけ古いシェーダが効くことはない。
    ///
    /// - Throws: 見つからないとき・見つかったが開けないとき (ディレクトリだった・読む権利が無い。解けた
    ///   場所が載る ``ShaderFailure/unopenable(path:location:reason:)``)・UTF-8 の文字として読めないとき
    ///   (``ShaderFailure/unreadable(path:)``)・ビルドできないとき・値やサーフェスや並びが多すぎるときに ``ShaderFailure``。
    ///   実行中のスケッチを取得できない所 (実行の外で作ったスケッチの初期化子の中・後片付けの後など) で呼ぶと
    ///   ``ShaderFailure/notRunning(call:)`` (プロセスは落ちない)。
    // shot: 参照 createShader(_:name:values:surfaces:numbers:)
    public func loadShader(
        _ path: String, values: [String: ShaderValue] = [:],
        surfaces: [String: ShaderSurface] = [:], numbers: [String: Numbers] = [:]
    ) throws(ShaderFailure) -> Shader {
        try withReplayReceiver { () throws(ShaderFailure) in
            try resourceCanvas(ShaderFailure.self).loadShader(
                path, values: values, surfaces: surfaces, numbers: numbers)
        }
    }

    /// 文字列からシェーダを作る。保存の拾い直しは効かない (在処が無いため)。
    ///
    /// 書き方の規約 (書くのは `paint` 1 本・値とサーフェスと並びは作るときに名前で宣言する・平面にも立体にも
    /// 同じシェーダが効く) は ``loadShader(_:values:surfaces:numbers:)`` と同じである。下の例はどれも、
    /// シェーダを `init` で 1 度だけ作り、`draw()` で ``shader(_:)`` を当ててから図形を置く。
    ///
    /// ## 値は名前を決めて渡し、後から変える
    ///
    /// 下は、縞の濃さを `values.amount` で決めるシェーダで、値を 0・0.5・1 と変えながら同じ橙色の
    /// 四角を 3 つ置いたもの。0 ではシェーダが図形の色 (`in.color`) をそのまま返すので、組み込みの
    /// 塗りと同じ一色になる。値を変えても、先に置いた四角は置いたときの値で描かれる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let stripes: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         // 16 画素ごとの縦縞。暗い側の濃さを values.amount で決める
    ///         stripes = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 float band = step(0.5, fract(in.position.x / 16.0));
    ///                 float shade = mix(1.0, 0.25, band * values.amount);
    ///                 return float4(in.color.rgb * shade, in.color.a);
    ///             }
    ///             """,
    ///             values: ["amount": 0])
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         shader(stripes)
    ///         // 名前は作るときに決めてあるので、値だけを変えて置いていく
    ///         let amounts: [Float] = [0, 0.5, 1]
    ///         for i in 0..<3 {
    ///             stripes.set("amount", .number(amounts[i]))
    ///             rect(30 + i * 125, 80, 90, 140)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ大きさの橙色の四角が 3 つ。左は一色で、中は淡い縦縞、右は濃い縦縞が入っている | symmetric=y -->
    ///     ![同じ大きさの橙色の四角が 3 つ。左は一色で、中は淡い縦縞、右は濃い縦縞が入っている](https://i.gyazo.com/5a77210c665bfd5bb8e39adf247936c0.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 平面にも立体にも
    ///
    /// 同じシェーダを、左の四角 (`rect`) と、光を当てた右の箱 (`box`) に当てたもの。縞の間隔は
    /// どちらも同じ 16 画素で、箱では `in.color` に光を通した後の色が入るので、面ごとの明るさの
    /// 違いの上に同じ比で縞が乗る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let stripes: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         stripes = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 float band = step(0.5, fract(in.position.x / 16.0));
    ///                 return float4(in.color.rgb * mix(1.0, 0.25, band), in.color.a);
    ///             }
    ///             """)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         lights()
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         shader(stripes)
    ///         rect(30, 90, 120, 120)
    ///         // 立体では、光を通した後の色が in.color に入る
    ///         push {
    ///             translate(280, 150, 0)
    ///             rotateX(-0.5)
    ///             rotateY(0.6)
    ///             box(120)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左に橙色の四角、右に傾けた橙色の箱があり、どちらにも同じ間隔の縦縞が入っている。箱は面ごとに明るさが違い、その上に縞が乗っている -->
    ///     ![左に橙色の四角、右に傾けた橙色の箱があり、どちらにも同じ間隔の縦縞が入っている。箱は面ごとに明るさが違い、その上に縞が乗っている](https://i.gyazo.com/32463086eb033415c9a44670d67859be.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## サーフェスを渡して読む
    ///
    /// `surfaces` には、自分で描いたサーフェス (``ShaderSurface/graphics(_:)``) も、画素から作った画像や
    /// 読み込んだ画像 (``ShaderSurface/image(_:)``) も渡せる。下は同じシェーダに、上の帯には 4 色の縦の
    /// 帯を描いたグラフィックスを、下の四角と円には市松の画像を渡したもの。シェーダはキャンバス内の位置
    /// (`in.place`) で読むので、キャンバスいっぱいに広げた 1 枚を形のウィンドウから覗いたように見え、市松は
    /// 四角と円にまたがって途切れずに続く。
    ///
    /// **前のフレームの絵**を読むなら ``ShaderSurface/previousFrame`` を渡す。残像やフィードバックが、グラフィックスを
    /// 入れ替えずに書ける。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let fromCanvas: Shader -->
    ///     <!-- example: 文脈 let fromImage: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         // 自分で描いた面: 4 色の縦の帯
    ///         let bands = try Self.createGraphics(100, 100)
    ///         bands.beginDraw()
    ///         bands.noStroke()
    ///         bands.fill(242, 115, 64)
    ///         bands.rect(0, 0, 25, 100)
    ///         bands.fill(242, 217, 89)
    ///         bands.rect(25, 0, 25, 100)
    ///         bands.fill(89, 191, 242)
    ///         bands.rect(50, 0, 25, 100)
    ///         bands.fill(140, 148, 166)
    ///         bands.rect(75, 0, 25, 100)
    ///         bands.endDraw()
    ///         // 画素から作った絵: 10 画素ごとの市松
    ///         let checks = try Self.createImage(80, 60)
    ///         for y in 0..<60 {
    ///             for x in 0..<80 {
    ///                 let odd = (x / 10 + y / 10) % 2 == 1
    ///                 checks.set(x, y, odd ? color(242, 217, 89) : color(51, 71, 102))
    ///             }
    ///         }
    ///         // 同じ断片に、面の名前を揃えて別々の面を渡す
    ///         let body = """
    ///             float4 paint(Fragment in, Values values, Surfaces surfaces) {
    ///                 return mokume_sample(surfaces.pattern, in.place);
    ///             }
    ///             """
    ///         fromCanvas = try Self.createShader(body, surfaces: ["pattern": .graphics(bands)])
    ///         fromImage = try Self.createShader(body, surfaces: ["pattern": .image(checks)])
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         shader(fromCanvas)
    ///         rect(20, 30, 360, 100)
    ///         shader(fromImage)
    ///         rect(20, 170, 160, 100)
    ///         circle(300, 220, 100)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 上に横長の帯、下に四角と円。上の帯は左から橙・黄・水色・灰の 4 色に分かれ、下の四角と円には黄と紺の市松が入り、市松の升目は四角と円にまたがって揃っている -->
    ///     ![上に横長の帯、下に四角と円。上の帯は左から橙・黄・水色・灰の 4 色に分かれ、下の四角と円には黄と紺の市松が入り、市松の升目は四角と円にまたがって揃っている](https://i.gyazo.com/00dfb5337608d3bf559325634448b1f7.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 秒数で動かす
    ///
    /// `in.time` はスケッチが始まってからの秒数で、フレームごとに進む。下は縞を `in.time` で
    /// 右へ流すシェーダで、上の帯は `speed` を 6、下の帯は 12 にして置いたもの。下の縞は上の 2 倍の
    /// 速さで流れる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let waves: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         waves = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 float wave = sin(in.position.x * 0.15 - in.time * values.speed);
    ///                 return float4(in.color.rgb * (0.6 + 0.4 * wave), in.color.a);
    ///             }
    ///             """,
    ///             values: ["speed": 6])
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         shader(waves)
    ///         waves.set("speed", 6)
    ///         rect(30, 40, 340, 90)
    ///         waves.set("speed", 12)
    ///         rect(30, 170, 340, 90)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 上下 2 本の橙色の帯に縦縞があり、どちらの縞も右へ流れていく。下の帯の縞は上の帯の 2 倍の速さで流れる | frames=60 -->
    ///     ![上下 2 本の橙色の帯に縦縞があり、どちらの縞も右へ流れていく。下の帯の縞は上の帯の 2 倍の速さで流れる](https://i.gyazo.com/49128c7d94d853adcdfb0f1777603c8f.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Throws: ビルドできないとき・値やサーフェスや並びが多すぎるときに ``ShaderFailure``。
    ///   実行中のスケッチを取得できない所 (実行の外で作ったスケッチの初期化子の中・後片付けの後など) で呼ぶと
    ///   ``ShaderFailure/notRunning(call:)`` (プロセスは落ちない)。
    // shot: 1 snippet=df6747bd image=77d937c8f3cf8656
    // shot: 2 snippet=a86d3099 image=02158df76a9197e6
    // shot: 3 snippet=92c40e23 image=22acde1074321d79
    // shot: 4 snippet=78d02a7b image=cb034c242a1e7cb5
    public func createShader(
        _ body: String, name: String = "shader", values: [String: ShaderValue] = [:],
        surfaces: [String: ShaderSurface] = [:], numbers: [String: Numbers] = [:]
    ) throws(ShaderFailure) -> Shader {
        try resourceCanvas(ShaderFailure.self).makeShader(
            body, name: name, values: values, surfaces: surfaces, numbers: numbers)
    }

    /// これから描くものを、このシェーダで塗る。
    ///
    /// **溜めている図形はその場で区切られる**ので、これより前に置いた図形が
    /// 後から差し替わることはない。
    ///
    /// 下は、同じ橙色の四角を 3 つ置き、2 つ目の前に縦縞のシェーダを、3 つ目の前に格子のシェーダを
    /// 当てたもの。当てる前に置いた左の四角は組み込みの塗りのまま一色で、それぞれの四角は
    /// 置いた時点のシェーダで塗られる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let stripes: Shader -->
    ///     <!-- example: 文脈 let checks: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         stripes = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 float band = step(0.5, fract(in.position.x / 16.0));
    ///                 return float4(in.color.rgb * mix(1.0, 0.25, band), in.color.a);
    ///             }
    ///             """)
    ///         checks = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 float2 cell = floor(in.position / 20.0);
    ///                 float odd = fmod(cell.x + cell.y, 2.0);
    ///                 return float4(in.color.rgb * mix(1.0, 0.25, odd), in.color.a);
    ///             }
    ///             """)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         rect(30, 80, 100, 140)
    ///         shader(stripes)
    ///         rect(150, 80, 100, 140)
    ///         shader(checks)
    ///         rect(270, 80, 100, 140)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ大きさの橙色の四角が 3 つ。左は一色、中は縦縞、右は市松の格子で塗られている | symmetric=y -->
    ///     ![同じ大きさの橙色の四角が 3 つ。左は一色、中は縦縞、右は市松の格子で塗られている](https://i.gyazo.com/703e3db2ac7585fde11e14ebd5640003.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 当てたシェーダは、``resetShader()`` か次の `shader(_:)` まで残る (下の Note)。下は、`setup()` で
    /// 1 度だけ当てたシェーダが、`draw()` で置いた四角と円を塗っているもの。`draw()` の中ではシェーダに
    /// 触れていない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let stripes: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         stripes = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 float band = step(0.5, fract(in.position.x / 16.0));
    ///                 return float4(in.color.rgb * mix(1.0, 0.25, band), in.color.a);
    ///             }
    ///             """)
    ///     }
    ///
    ///     func setup() {
    ///         // 当てるのは 1 度だけ
    ///         shader(stripes)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         rect(50, 80, 120, 140)
    ///         fill(89, 191, 242)
    ///         circle(290, 150, 140)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左に橙色の四角、右に水色の円があり、どちらも縦縞で塗られている | symmetric=y -->
    ///     ![左に橙色の四角、右に水色の円があり、どちらも縦縞で塗られている](https://i.gyazo.com/3630a2edea4f490f29cbfca4b215656e.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: シェーダは**フレームを越える**。一度書けば、書き換えるまで残る。
    // shot: 1 snippet=82f260e6 image=ff074805f22540f8
    // shot: 2 snippet=fe53a7c4 image=82450b5b24219417
    public func shader(_ shader: Shader) { liveCanvas()?.shader(shader) }

    /// 組み込みの塗りへ戻す。
    ///
    /// 下は、同じ橙色の四角を、シェーダを当てる前・当てた後・戻した後に 1 つずつ置いたもの。戻した
    /// 後の右の四角は、当てる前の左の四角と同じ一色に戻る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let stripes: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         stripes = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 float band = step(0.5, fract(in.position.x / 16.0));
    ///                 return float4(in.color.rgb * mix(1.0, 0.25, band), in.color.a);
    ///             }
    ///             """)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         rect(30, 80, 100, 140)
    ///         shader(stripes)
    ///         rect(150, 80, 100, 140)
    ///         resetShader()
    ///         rect(270, 80, 100, 140)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ大きさの橙色の四角が 3 つ。左と右は同じ一色で、中だけが縦縞で塗られている | symmetric=y -->
    ///     ![同じ大きさの橙色の四角が 3 つ。左と右は同じ一色で、中だけが縦縞で塗られている](https://i.gyazo.com/9c2ba34208cab397eb97cf253d15536c.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: シェーダは**フレームを越える**。一度書けば、書き換えるまで残る。
    // shot: 1 snippet=6d0549fa image=d59e56ac26086e1e
    public func resetShader() { liveCanvas()?.resetShader() }
}
