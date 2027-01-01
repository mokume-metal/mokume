// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// 効果。
extension SketchPart {
    /// このフレームの絵にかける効果を決める。
    ///
    /// 下は、描き終えた絵に、ぼかし → にじみ → 周辺減光の順で掛けたもの。にじむのは明るい
    /// ところ (白い円) だけで、橙の円と水色の四角はぼけるだけである。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(51, 71, 102)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     circle(150, 150, 140)
    ///     fill(255)
    ///     circle(270, 110, 60)
    ///     fill(89, 191, 242)
    ///     rect(230, 190, 120, 50)
    ///     // 描き終えた絵に、並べた順で掛かる
    ///     effects([.blur(radius: 4), .bloom(amount: 0.6), .vignette(amount: 0.5)])
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 紺の地に、橙色の円・白い円・水色の四角。どれも縁がぼけ、白い円のまわりだけが明るくにじみ、四隅が暗く落ちている -->
    ///     ![紺の地に、橙色の円・白い円・水色の四角。どれも縁がぼけ、白い円のまわりだけが明るくにじみ、四隅が暗く落ちている](https://i.gyazo.com/9b4e54521e955328b0ce8900b492877f.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 並びがそのまま順番
    ///
    /// 前から順にかかる。**並びは値なので、並べ替えても差し替えても同じように効く** —
    /// 効果ごとの呼び出し API (`blur()` のようなもの) は置いていない。置いた時点で
    /// 「並び」を持てなくなり、後から段を差し込む先が無くなるためである。
    ///
    /// 下は同じ場面に、周辺減光を 1 つだけ掛けたもの・周辺減光 → 反転の順で掛けたもの・
    /// 反転 → 周辺減光の順で掛けたもの。周辺減光だけなら四隅が暗くなる。後から反転すると、
    /// 暗くした四隅が反転されて明るくなる。先に反転すると、反転した絵の四隅が暗くなる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(140, 160, 191)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     circle(150, 150, 140)
    ///     fill(255)
    ///     circle(270, 110, 60)
    ///     fill(38, 46, 61)
    ///     rect(230, 190, 120, 50)
    ///     effects([.vignette(amount: 0.8)])
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 青灰色の地に、橙色の円・白い円・紺の四角。四隅だけが暗く落ちている -->
    ///     ![青灰色の地に、橙色の円・白い円・紺の四角。四隅だけが暗く落ちている](https://i.gyazo.com/df5d222d78db97b5cf5646d031cf18f7.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(140, 160, 191)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     circle(150, 150, 140)
    ///     fill(255)
    ///     circle(270, 110, 60)
    ///     fill(38, 46, 61)
    ///     rect(230, 190, 120, 50)
    ///     // 周辺減光の後に反転
    ///     effects([.vignette(amount: 0.8), .invert()])
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 色が反転した絵。ベージュの地に、水色の円・黒い円・白に近い四角があり、四隅だけが白っぽく明るい -->
    ///     ![色が反転した絵。ベージュの地に、水色の円・黒い円・白に近い四角があり、四隅だけが白っぽく明るい](https://i.gyazo.com/af08af286f1de8fc439db0bfd20ff798.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(140, 160, 191)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     circle(150, 150, 140)
    ///     fill(255)
    ///     circle(270, 110, 60)
    ///     fill(38, 46, 61)
    ///     rect(230, 190, 120, 50)
    ///     // 反転の後に周辺減光
    ///     effects([.invert(), .vignette(amount: 0.8)])
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 色が反転した絵。ベージュの地に、水色の円・黒い円・白に近い四角があり、四隅だけが暗く落ちている -->
    ///     ![色が反転した絵。ベージュの地に、水色の円・黒い円・白に近い四角があり、四隅だけが暗く落ちている](https://i.gyazo.com/7ebc8aec1c54c557ba313d71bd42a9bf.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## フレームを越えない
    ///
    /// 光や視点と同じで、`draw()` のたびに書き直す。書かなかったフレームには
    /// 何もかからない (塗りや線のような**描き方**は逆に越える)。`setup()` や止まっている
    /// 間の入力のコールバックで書いた並びはどのフレームにも属さないので、警告して無視される。
    ///
    /// **効果のかかった絵も、次のフレームへは持ち越さない。** `background()` を 1 枚目だけ
    /// 呼んで描き足していくスケッチでも、次のフレームが描き足す先は効果を通す前の絵で、
    /// 効果はどのフレームにも 1 回ぶんだけかかる (重なって濃くなっていかない)。
    /// 呼んだ時点の絵へその場で掛けて持ち越したいときは ``filter(_:)`` を使う。
    ///
    /// 下は、`background()` を 1 枚目だけ呼び、右へ動く円を描き足しながら、毎フレーム同じ
    /// ぼかしを掛けたもの。最初に描いた円の縁も、最後に描いた円の縁と同じ幅のぼけのままで、
    /// フレームを重ねても広がっていかない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     // 下地を塗るのは 1 枚目だけ。あとは前の絵に描き足していく
    ///     if frameCount == 1 {
    ///         background(23, 26, 31)
    ///     }
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     circle(40 + Float(frameCount) * 10, 150, 40)
    ///     effects([.blur(radius: 6)])
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の円が左から右へ描き足されて帯になっていく。帯の縁は、描き始めの左端も描き足した右端も同じ幅でぼけている | frames=30 symmetric=y -->
    ///     ![橙色の円が左から右へ描き足されて帯になっていく。帯の縁は、描き始めの左端も描き足した右端も同じ幅でぼけている](https://i.gyazo.com/06e6af015977c2816bcdb61688b82a3c.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 数の意味
    ///
    /// **`amount` は 0…1 で、0 なら効かない。** 寸法は名前で示す (`radius` は画素)。
    /// 画素は座標や線の太さと同じ**出す画素**で、``SketchSettings/pixelDensity`` を下げても
    /// ぼけ・にじみの幅は変わらない。詳しくは ``Effect``。
    ///
    /// 数でない値 (NaN)・無限を持つ効果は掛けずに、初回だけ警告する (並びの他の効果は
    /// 掛かる)。`amount` は 0…1 の外なら端へ締め、締めたときも 1 度だけ警告する。
    ///
    /// ## 画素を読むときとの前後
    ///
    /// 効果はフレームの終わりに立つ段なので、``pixels`` のようにフレームの途中で読む
    /// 画素には**まだ効いていない**。次のフレームで読む画素も効果を通す前の絵である。
    /// 画面・書き出し・観測はいずれも効果を通した同じ 1 枚を受け取る (`draw()` の外で
    /// 読む画素も、この 1 枚である)。
    ///
    /// 下は、反転を頼んだ後に円の中の画素を ``get(_:_:)`` で読み、その色で右に四角を置いたもの。
    /// 読んだのは反転する前の橙色なので、四角も円と一緒にフレームの終わりで反転され、円と
    /// 同じ色に出る (読んだ値に反転が入っていれば、四角は 2 度反転されて橙色に戻る)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(140, 160, 191)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     circle(120, 150, 160)
    ///     effects([.invert()])
    ///     // 効果はフレームの終わりに掛かるので、ここで読む画素にはまだ効いていない
    ///     let picked = get(120, 150)
    ///     fill(picked)
    ///     rect(250, 90, 120, 120)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 色が反転したベージュの地に、左の水色の円と、右の同じ水色の四角が並んでいる | symmetric=y -->
    ///     ![色が反転したベージュの地に、左の水色の円と、右の同じ水色の四角が並んでいる](https://i.gyazo.com/4c12b797e7b4fd08b4d73df181bb3510.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **止まっている間の入力のコールバックで変えたものは、次のフレームでは効果を通す前の絵の
    /// 上に載る。** 書いた画素も、置いた図形・絵・背景も、そのまま次のフレームへ持ち越され、
    /// 効果が焼き込まれることも消えることもない。縁のなめらかさ・半透明・加算の混ぜ方のように
    /// 下地と混ざるものも、効果を通す前の絵と混ざる — 途中で ``get(_:_:)`` などにフラッシュさせた
    /// かどうかで、次のフレームの絵は変わらない (立体の前後も同じで、フラッシュさせた立体は、次の
    /// フレームで置いた立体と前後を比べられる)。止まっている間の画面 (ウィンドウ)・
    /// 書き出し・観測には、効果を通した絵の上に変えた分が載って出る (コールバックを配った直後に、
    /// 書いた画素を描く先へ戻し、描くピクセル密度 ``SketchSettings/pixelDensity`` を下げたキャンバスでは出す
    /// ピクセル密度へ広げ直す)。気を付けるのは 2 つである:
    ///
    /// - そこで読む画素は効果を通した絵なので、**読んだ値を元に書いた値には効果が入っている**
    ///   (たとえば読んだ色を少し明るくして書き戻すと、周辺減光の暗さごと次のフレームへ載る)
    /// - 書いた画素 (``set(_:_:_:)``・``pixels``) は値で見分ける。**効果を通した絵と同じ値
    ///   (同じビット) を書いた画素は、書かなかった扱いになる** — 読んだ値をそのまま書き戻すのと見分けられない
    ///   ためで、次のフレームではその画素は効果を通す前の値に戻る
    // shot: 1 snippet=b6efb968 image=2feaf8905162ebce
    // shot: 2 snippet=d16153fb image=403f899ada3017ff
    // shot: 3 snippet=7d97214f image=6c009fe683653a45
    // shot: 4 snippet=d6f7db6c image=9b55974684764e9b
    // shot: 5 snippet=4e94538e image=c38f0df3bae0c26c
    // shot: 6 snippet=d2be289c image=5f612173f32930ec
    public func effects(_ effects: [Effect]) { liveCanvas()?.effects(effects) }

    /// 呼んだ時点までに描いた絵に、効果を**その場で**掛ける。Processing の `filter()` に当たる。
    ///
    /// ``effects(_:)`` はフレームの終わりに、そのフレームの絵ぜんぶへ掛ける。こちらは呼んだ所で掛かるので、
    /// **呼んだ後に描くものには掛からない。** ぼかした場面の上に、くっきりした計器や字を置ける。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(51, 71, 102)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     circle(150, 150, 140)
    ///     fill(255)
    ///     circle(270, 110, 60)
    ///     // ここまでの絵にだけ掛かる
    ///     filter([.blur(radius: 4), .bloom(amount: 0.6)])
    ///     fill(255)
    ///     textSize(28)
    ///     text("score 120", 20, 40)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 紺の地に、橙色の円と白い円がぼけてにじんでいる。左上の白い文字 score 120 だけはぼけず、くっきりしている -->
    ///     ![紺の地に、橙色の円と白い円がぼけてにじんでいる。左上の白い文字 score 120 だけはぼけず、くっきりしている](https://i.gyazo.com/c56a9e0df55a0871f938a2e0dcd76708.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## `effects()` との違い
    ///
    /// - **掛かる範囲**: `filter()` は呼んだ時点までの絵、`effects()` はそのフレームの絵ぜんぶ
    /// - **持ち越し**: `filter()` で掛けた絵は**次のフレームへ持ち越す** (Processing と同じ)。`background()` を
    ///   1 枚目だけ呼んで描き足すスケッチで毎フレーム `filter([.blur(radius: 2)])` を掛けると、跡が回ごとに
    ///   広がって煙のように溶ける。`effects()` は効果を通す前の絵に戻すので、どのフレームも 1 回ぶんだけ掛かる
    /// - **費用**: `filter()` を呼んだ所は途中のフラッシュ (区切り) になり、効果を通した絵を描く先へ書き戻す
    ///   (全面のコピー 1 回)。``loadPixels()`` と同じ扱いで、影は区切りより前に置いた立体からしか落ちない
    ///   (ADR-0021 決定 3)。毎フレーム何度も呼ぶより、まとめた並びで 1 回呼ぶほうが安い
    ///
    /// フレームの終わりの `effects()` は、`filter()` を呼んだ後でも書ける。そちらは `filter()` で掛けた絵も
    /// 含めて、フレームの終わりに掛かる。
    ///
    /// ## 画像ごとに掛けるとき
    ///
    /// 読み込んだ画像やカメラの画像に掛けるなら ``Image/filtered(_:)`` で、新しい画像を返す。画素を書き換える API
    /// (``set(_:_:_:)``・``Pixels/update(_:)``) は自分を変える命令形、画像ごとに効果を掛ける API は新しい画像を返す。
    ///
    /// ## どこで呼べるか — 掛けた絵は置いたものの側
    ///
    /// **掛けた絵は次のフレームへ残るので、`filter()` の寿命は図形・絵・背景・画素の書き込みと同じ「置いたもの」
    /// の側にある** (`effects()` のようにフレームの中だけではない)。`draw()` の中のほか、`setup()` と
    /// 止まっている間 (``noLoop()``) の入力のコールバックでも掛けられる:
    ///
    /// <!-- example: 文脈 let photo: Image -->
    /// <!-- example: 文脈 init() throws { photo = try Self.createImage(64, 64) } -->
    /// ```swift
    /// func setup() {
    ///     image(photo, 0, 0)
    ///     filter([.blur(radius: 6)])   // 1 度だけ掛けた絵が残る
    ///     noLoop()
    /// }
    /// ```
    ///
    /// 止まっている間に、効果を通した前のフレームの絵が画面に残っているときは、掛けるのは次のフレームの入りに
    /// なる効果を通す前の絵で、画面の絵は、そこから最後のフレームの `effects()` を通し直して作る。何も描き足さずに
    /// `redraw()` しても、画面の絵は変わらない (`effects([.threshold])` と `filter([.blur])` のように、順を
    /// 入れ替えると絵が変わる組み合わせでも)。グラフィックスでは ``Canvas/beginDraw()`` と ``Canvas/endDraw()`` の間で
    /// 掛けられる。**それ以外 (グラフィックスの対の外・`Task` の続き) と、形の構築 (``createShape(_:)``) の中では、
    /// 1 度だけ警告して何もしない。**
    ///
    /// ## 数の意味・失敗
    ///
    /// 並びは ``effects(_:)`` と同じ ``Effect`` の値で、数でない値・無限や範囲の外の扱いも同じである。
    /// 効果を通せなかったときは、絵はそのままで、理由を 1 度だけ警告する。
    // shot: 1 snippet=a9c77d08 image=2fb459cb256fffcf
    public func filter(_ effects: [Effect]) { liveCanvas()?.filter(effects) }

    /// 文字列から効果を作る。保存の拾い直しは効かない (在処が無いため)。
    ///
    /// 下は、縦の線を引いた絵を、行ごとに横へずらして読む効果。ずれは行の高さと秒数で決まる
    /// 正弦で、`values.depth` が振れ幅を決める。時間とともに揺れが上へ流れていく。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let ripple: EffectShader -->
    ///     ```swift
    ///     init() throws {
    ///         ripple = try Self.makeEffect(
    ///             """
    ///             float4 effect(Pixel in, Values values) {
    ///                 float wave = sin(in.place.y * 60.0 + in.time * 4.0) * values.depth;
    ///                 return mokume_at(in, in.place + float2(wave, 0.0));
    ///             }
    ///             """,
    ///             values: ["depth": 0.01])
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         stroke(242, 115, 64)
    ///         strokeWeight(4)
    ///         for i in 0..<7 {
    ///             line(50 + i * 50, 20, 50 + i * 50, 280)
    ///         }
    ///         // 使うときは Effect.custom として並びへ入れる
    ///         effects([.custom(ripple)])
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 等間隔に並んだ 7 本の橙色の縦線が、どれも同じ形に細かく波打ち、その波が上へ流れていく | frames=60 -->
    ///     ![等間隔に並んだ 7 本の橙色の縦線が、どれも同じ形に細かく波打ち、その波が上へ流れていく](https://i.gyazo.com/71d57aa098ddbcd6c5140b23454d1990.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 渡す値を変えると、同じシェーダのまま効き方が変わる。下は上と同じ絵の 1 枚目 (秒数 0) を、
    /// `depth` を 0.01 と 0.03 にして撮ったもの。0.03 では波の振れ幅が 3 倍になる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let ripple: EffectShader -->
    ///     ```swift
    ///     init() throws {
    ///         ripple = try Self.makeEffect(
    ///             """
    ///             float4 effect(Pixel in, Values values) {
    ///                 float wave = sin(in.place.y * 60.0 + in.time * 4.0) * values.depth;
    ///                 return mokume_at(in, in.place + float2(wave, 0.0));
    ///             }
    ///             """,
    ///             values: ["depth": 0.01])
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         stroke(242, 115, 64)
    ///         strokeWeight(4)
    ///         for i in 0..<7 {
    ///             line(50 + i * 50, 20, 50 + i * 50, 280)
    ///         }
    ///         effects([.custom(ripple)])
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 等間隔に並んだ 7 本の橙色の縦線が、どれも同じ形に小さく波打っている | symmetric=y -->
    ///     ![等間隔に並んだ 7 本の橙色の縦線が、どれも同じ形に小さく波打っている](https://i.gyazo.com/efafc0e64aa84ad0599f942385f1aef2.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let ripple: EffectShader -->
    ///     ```swift
    ///     init() throws {
    ///         ripple = try Self.makeEffect(
    ///             """
    ///             float4 effect(Pixel in, Values values) {
    ///                 float wave = sin(in.place.y * 60.0 + in.time * 4.0) * values.depth;
    ///                 return mokume_at(in, in.place + float2(wave, 0.0));
    ///             }
    ///             """,
    ///             values: ["depth": 0.03])
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         stroke(242, 115, 64)
    ///         strokeWeight(4)
    ///         for i in 0..<7 {
    ///             line(50 + i * 50, 20, 50 + i * 50, 280)
    ///         }
    ///         effects([.custom(ripple)])
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 等間隔に並んだ 7 本の橙色の縦線が、どれも同じ形に大きく波打っている | symmetric=y -->
    ///     ![等間隔に並んだ 7 本の橙色の縦線が、どれも同じ形に大きく波打っている](https://i.gyazo.com/369838cb1441f641de4031f030e13770.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 平面・立体の塗りと同じ規約
    ///
    /// 前置きは自動で足されるので、書くのは `float4 effect(Pixel in, Values values)`
    /// 1 本だけ。`in.color` がこの画素、`mokume_at` でほかの場所を読める。渡した値は
    /// `values` から名前で引ける。**組み込みの効果も同じ規約で書いてある。**
    ///
    /// **`in.color` は線形・アルファ乗算済みで、返す色も乗算済みで返す。** 不透明度を変えるなら
    /// 4 成分に同じ数を掛ける。`rgb` はそのままで α だけ書き換えると、乗算済みの規約が崩れて
    /// 下地を越えて光る (型では塞げない — GPU 側の規約である)。
    ///
    /// ```metal
    /// return float4(in.color.rgb, 0.3);  // 誤り: rgb が α を超え、下地を越えて光る
    /// return in.color * 0.3;             // 正しい: 4 成分を 0.3 倍にして、薄くする
    /// ```
    ///
    /// `in.position` (描画先の中の位置) と `in.size` (描画先の大きさ) は、スケッチの座標と同じ
    /// **出す画素**で届く。``SketchSettings/pixelDensity`` を下げても、位置で刻んだ模様は
    /// 同じ大きさのまま出る。`pixelDensity` が 1 未満では、`in.position` は描く画素の中心を出す画素へ
    /// 換算した値 (0.5 なら 1, 3, 5, …) になる。
    ///
    /// `in.time` は ``time`` と同じ秒数で、`mokume_noise(in, p)` は CPU で引く ``noise(_:_:_:_:)`` と
    /// 同じ式のノイズ (0…1) を返す。**シードとディテールは効果を積んだ時点 (``effects(_:)``・``filter(_:)`` を呼んだ
    /// 時点) の ``noiseSeed(_:)``・``noiseDetail(_:_:)`` が届く**ので、配線は要らない。
    ///
    /// ```metal
    /// float g = mokume_noise(in, in.place * 8.0);   // float2・float3・float4 の座標が取れる
    /// ```
    ///
    /// 使うときは ``Effect/custom(_:)`` として並びへ入れる。
    ///
    /// - Throws: ビルドできないときに ``ShaderFailure``。
    ///   実行中のスケッチを取得できない所 (実行の外で作ったスケッチの初期化子の中・後片付けの後など) で呼ぶと
    ///   ``ShaderFailure/notRunning(call:)`` (プロセスは落ちない)。
    // shot: 1 snippet=94ae77a1 image=7588e92691594a4b
    // shot: 2 snippet=d6b5bd28 image=277b207670d82326
    // shot: 3 snippet=6ef07faa image=76c01a7d5a7e5509
    public func makeEffect(
        _ body: String, name: String = "effect", values: [String: ShaderValue] = [:]
    ) throws(ShaderFailure) -> EffectShader {
        try resourceCanvas(ShaderFailure.self).makeEffect(body, name: name, values: values)
    }

    /// ファイルから効果を読み込む。
    ///
    /// **保存したら差し替わる。** ビルドに失敗しても絵は止まらない — 前の効果が
    /// そのまま残り、失敗の理由は観測の警告に出る。
    ///
    /// 書き方は文字列から作る ``makeEffect(_:name:values:)`` と同じで、例と絵はそちらにある。
    ///
    /// - Throws: 見つからないとき・見つかったが開けないとき (ディレクトリだった・読む権利が無い。解けた
    ///   場所が載る ``ShaderFailure/unopenable(path:location:reason:)``)・UTF-8 の文字として読めないとき
    ///   (``ShaderFailure/unreadable(path:)``)・ビルドできないときに ``ShaderFailure``。
    ///   実行中のスケッチを取得できない所 (実行の外で作ったスケッチの初期化子の中・後片付けの後など) で呼ぶと
    ///   ``ShaderFailure/notRunning(call:)`` (プロセスは落ちない)。
    // shot: 参照 makeEffect(_:name:values:)
    public func loadEffect(
        _ path: String, values: [String: ShaderValue] = [:]
    ) throws(ShaderFailure) -> EffectShader {
        try withReplayReceiver { () throws(ShaderFailure) in
            try resourceCanvas(ShaderFailure.self).loadEffect(path, values: values)
        }
    }
}
