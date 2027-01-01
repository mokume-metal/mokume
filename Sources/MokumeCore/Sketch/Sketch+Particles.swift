// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// 粒。
extension SketchPart {
    /// パーティクルを用意する。**同時に持てる数をここで決める。**
    ///
    /// <!-- example: 文脈 let dust: Particles -->
    /// ```swift
    /// init() throws {
    ///     dust = try Self.makeParticles(count: 20000)
    /// }
    /// ```
    ///
    /// ## 混ぜ方と塗りは、作った瞬間に決まる
    ///
    /// パーティクルの板は保持した形 (``createShape(_:)``) なので、**これを呼んだ瞬間の混ぜ方と塗りが
    /// パーティクルに焼き付く。** 塗りとは、貼った画像 (``texture(_:)-(Image)``) と当てたシェーダ
    /// (``shader(_:)``) である。`draw()` で後から ``blendMode(_:)`` / `texture()` /
    /// `shader()` を呼んでも、パーティクルには効かない — 貼ったまま・当てたまま ``particles(_:)`` を
    /// 呼んでも、パーティクルは作った瞬間の塗りで出る。
    /// 色は焼き付かない — パーティクルごとに ``emit(_:from:toward:rate:speed:life:size:color:)`` が渡す。
    ///
    /// **シェーダに渡した値も、作った瞬間のものが残る。** 作った後でシェーダの値を変えても、パーティクルは
    /// 動かない (保持した形と同じ)。パーティクルの塗りをフレームごとに動かすなら、作る前にシェーダと
    /// 数の並び (``numbers(_:)``) を置き、シェーダはその並びを読むように書く。パーティクルが持ち歩くのは
    /// 並びそのものなので、作った後に並びへ書いた値 (``Numbers/set(_:at:)``) は次に描くパーティクルに
    /// 出る。
    ///
    /// 加算で光らせるなら、作る前に混ぜ方を置く。作ったあとは戻してよい — パーティクルが持ち歩く
    /// のは作った瞬間の値で、外の状態は作る前と変わらない。下は同じパーティクルを出す 2 つの群で、
    /// 左は加算にしてから作り、右はふつうに作って `draw()` で加算にしたもの。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     var glow: Particles!
    ///     var flat: Particles!
    ///
    ///     func setup() throws {
    ///         blendMode(.add)
    ///         glow = try makeParticles(count: 3000)
    ///         blendMode(.blend)
    ///         flat = try makeParticles(count: 3000)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64, 90)
    ///         // 後から加算にしても、右の群には効かない
    ///         blendMode(.add)
    ///         emit(glow, from: .circle(110, 150, radius: 60),
    ///              rate: 1500, speed: 0...10, size: 12...12)
    ///         emit(flat, from: .circle(290, 150, radius: 60),
    ///              rate: 1500, speed: 0...10, size: 12...12)
    ///         particles(glow)
    ///         particles(flat)
    ///         blendMode(.blend)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 半透明の橙色のパーティクルが 2 つの円盤に溜まっていく。左は重なるほど明るく黄色く光り、右は重なっても橙色より明るくならない | frames=30 -->
    ///     ![半透明の橙色のパーティクルが 2 つの円盤に溜まっていく。左は重なるほど明るく黄色く光り、右は重なっても橙色より明るくならない](https://i.gyazo.com/5b82e497a21a3d3c3c85f70b7c24a59e.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## パーティクルは奥行きを読むが、順に依らない混ぜ方では書かない
    ///
    /// 加算 (``BlendMode/add``)・``BlendMode/subtract``・``BlendMode/multiply``・
    /// ``BlendMode/screen`` で作ったパーティクルは、奥行きを**読むが書かない**。パーティクルは GPU がスロットの順に並べて描く
    /// ので、スケッチ側から奥のパーティクルを先に描くことができない。奥行きを書くと、丸く柔らかいパーティクルの透明な角が奥に
    /// あるパーティクルを切り、`.wander` や `.sphere` で奥行きへ散らした加算の煙に四角い欠けが出て暗くなる。
    /// 書かなければ、どの順に描いても同じ重なりになり、欠けは出ない。
    ///
    /// **パーティクルより前に描いた立体の奥にあるパーティクルは、今までどおり隠れる** (奥行きは読む)。先に描いた板の
    /// 透明な角も奥行きを書くので (``BlendMode/blend`` のパーティクルや、透過した画像を貼った板)、その奥のパーティクルは
    /// 切られる。代わりに、**パーティクルの後に描いた奥の立体は、パーティクルの上に出る** — パーティクルが奥行きを書かないので、
    /// 後の立体はパーティクルに隠されない。立体を先に描いてから ``particles(_:)`` を呼ぶ。
    ///
    /// ``BlendMode/blend`` など、順に依る混ぜ方で作ったパーティクルは、今までどおり奥行きを書く (手前のパーティクルが奥の
    /// パーティクルを隠す)。
    ///
    /// ## 寿命に沿って薄くする (`in.particle.age`)
    ///
    /// パーティクルの塗りのシェーダは、そのパーティクルの年齢 `in.particle.age` を読める。出して最初に描かれる
    /// フレームで 0、寿命が尽きる直前に 1 へ近づく (0…1 の外へは出ない)。`1.0 - in.particle.age`
    /// を色に掛ければ、寿命の終わりへ向けて薄くなって溶ける。`in.color` は線形・アルファ乗算済みなので、
    /// 下の例のように 4 成分にそのまま掛ける (`rgb` を残して α だけ変えると下地を越えて光る)。
    /// **シェーダは作る前に当てる**ので、
    /// 年齢はパーティクルごとにシェーダへ届く値で、シェーダの値を変える必要は無い。パーティクルでない形 (平面・立体) に同じ
    /// シェーダを当てたときは、`in.particle.age` は 0 として読める。
    ///
    /// 丸く柔らかいパーティクルは、板の中の位置から作る。`in.uv` は板の 0…1、`in.shapePosition` は `plane(1, 1)` の
    /// 板で ±0.5 で、どちらから作ってもよい。
    ///
    /// ```swift
    /// var smoke: Particles!
    ///
    /// func setup() throws {
    ///     let soft = try createShader("""
    ///         float4 paint(Fragment in, Values values) {
    ///             float r = length(in.shapePosition.xy) * 2.0;
    ///             return in.color * (1.0 - smoothstep(0.0, 1.0, r)) * (1.0 - in.particle.age);
    ///         }
    ///         """)
    ///     shader(soft)
    ///     blendMode(.add)
    ///     smoke = try makeParticles(count: 12_000)
    ///     blendMode(.blend)
    ///     resetShader()
    /// }
    ///
    /// func draw() {
    ///     background(23, 26, 31)
    ///     noStroke()
    ///     emit(smoke, from: .line(80, 250, 400, 250),
    ///          toward: .plane((-.pi / 2 - 0.3)...(-.pi / 2 + 0.3)),
    ///          rate: 500, speed: 50...90, life: 3...5, size: 24...48,
    ///          color: color(200, 220, 255, 30))
    ///     force(smoke, .gravity(0, -50), .drag(0.8))
    ///     particles(smoke)
    /// }
    /// ```
    ///
    /// ## スロットはリング状に回る
    ///
    /// 出したパーティクルは空いているスロットへ順に入り、末尾まで行くと先頭へ戻る。**まだ生きているパーティクルを
    /// 上書きしたときは理由を警告する** — 出す数 (`rate`) × 寿命 (`life`) がここで決めた
    /// 数より多いと起きるので、どれかを変える。
    ///
    /// 下は毎秒 600 個・寿命 1 秒のエミッター を 3 つ並べ、`count` だけを 100 / 300 / 900 と
    /// 変えたもの。生きているパーティクルは 600 個まで増えるので、左の 2 つはスロットが足りず、古いパーティクル
    /// (柱の上のほう) から上書きされて消える。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     var jets: [Particles] = []
    ///
    ///     func setup() throws {
    ///         for count in [100, 300, 900] {
    ///             try jets.append(makeParticles(count: count))
    ///         }
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         let up = Heading.plane((-Float.pi * 0.53)...(-Float.pi * 0.47))
    ///         for (index, jet) in jets.enumerated() {
    ///             let x = Float(80 + 120 * index)
    ///             emit(jet, from: .point(x, 270), toward: up,
    ///                  rate: 600, speed: 200...200, life: 1...1, size: 3...3)
    ///             particles(jet)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 下から真上へ噴き上がる橙色の柱が 3 本。右ほど高く、左の 2 本は途中で切れて短い | frames=90 -->
    ///     ![下から真上へ噴き上がる橙色の柱が 3 本。右ほど高く、左の 2 本は途中で切れて短い](https://i.gyazo.com/5cc417509334cb978abf70d804899083.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 大きすぎる数・1 を割る数
    ///
    /// バッファを確保できない数は**確保の失敗として返る**。途中まで作って止まることはない。
    /// 0 以下は 1 個へ丸めずに拒否する。
    ///
    /// - Throws: バッファを確保できないときと、`count` が 1 を割るとき
    ///   (``RenderFailure/invalidCount(_:)``) に ``RenderFailure``。
    ///   実行中のスケッチを取得できない所 (実行の外で作ったスケッチの初期化子の中・後片付けの後など) で呼ぶと
    ///   ``RenderFailure/notRunning(call:)`` (プロセスは落ちない)。
    // shot: 1 snippet=0e79847d image=9ff98238ae045453
    // shot: 2 snippet=a7e250e1 image=ba57ec2097aad264
    public func makeParticles(count: Int) throws(RenderFailure) -> Particles {
        try resourceCanvas(RenderFailure.self).makeParticles(count: count)
    }

    /// パーティクルを出す。
    ///
    /// <!-- example: 文脈 let dust: Particles -->
    /// <!-- example: 文脈 init() throws { dust = try Self.makeParticles(count: 20000) } -->
    /// ```swift
    /// func draw() {
    ///     emit(dust, from: .point(width / 2, 40), rate: 600, life: 1...2.5)
    ///     force(dust, .gravity(0, 90), .drag(0.4))
    ///     particles(dust)
    /// }
    /// ```
    ///
    /// ## 低いレートでも、長い目で見て呼んだ数が出る
    ///
    /// `rate` は**毎秒**の数で、1 フレームぶんに割ると端数が出る。端数は捨てずに繰り越す
    /// ので、毎秒 1 個未満でもいつかは出る。捨てる作りにすると、**低いレートで 1 個も
    /// 出ない**が起き、しかも 1 枚の画像では見えない。
    ///
    /// **1 つのパーティクルへ何か所から出しても、それぞれが呼んだ数を出す。** 繰り越しは、その
    /// フレームで**何回目の呼び出しか**で分けて持つ — ループの 1 行から何度呼んでも
    /// 分かれる。そのため、呼ぶ順や回数がフレームごとに変わる (条件付きで出すエミッター が
    /// ある) と、1 個未満の端数が別のエミッター へ移ることがある。
    ///
    /// 下は 1 つの群へ 3 か所から、`rate` だけを 6 / 60 / 600 と変えて出したもの。毎秒 6 個は
    /// 60 fps で 1 フレームに 0.1 個だが、端数を繰り越すので 10 枚ごとに 1 個ずつ出る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let dust: Particles
    ///
    ///     init() throws {
    ///         dust = try Self.makeParticles(count: 2000)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         emit(dust, from: .point(70, 150), rate: 6)
    ///         emit(dust, from: .point(200, 150), rate: 60)
    ///         emit(dust, from: .point(330, 150), rate: 600)
    ///         particles(dust)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 3 か所から橙色のパーティクルが広がる。右は数百個、中は数十個で、左もまばらながら 1 個ずつ増えていく | frames=60 -->
    ///     ![3 か所から橙色のパーティクルが広がる。右は数百個、中は数十個で、左もまばらながら 1 個ずつ増えていく](https://i.gyazo.com/9666de648fbb7d6e481c8f7d917b66d3.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 出したパーティクルは、次に進めるときから出る
    ///
    /// 出したパーティクルは、その後の ``particles(_:)`` で 1 刻み進んで描かれる。``particles(_:)`` の後に
    /// 出したパーティクルは、そのフレームには描かれず、次の呼び出しから出る ([#1687])。
    ///
    /// [#1687]: https://github.com/mokume-metal/mokume/issues/1687
    ///
    /// ## 出る場所と飛ぶ向きは別
    ///
    /// `from` が出る場所 (``Emitter``) を、`toward` が飛ぶ向き (``Heading``) を決める。形を
    /// 差し替えても向きは変わらない。`toward` を省くと、画面の面内のどの向きへも飛ぶ
    /// (`.plane(0...(2 * Float.pi))`) ので、視点を真横へ回すとパーティクルは 1 本の線に並ぶ。1 点から
    /// 奥行きも含めた全方位へ吹き出させるなら `.sphere` を渡す — 視点を回しても
    /// (``orbitControl(_:_:_:)``)、どこから見ても丸く広がる。
    ///
    /// 下は飛ぶ向きを真上に揃えて、出る場所だけを点・線・円にしたもの。どのパーティクルもまっすぐ
    /// 上へ飛び、横へは広がらない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let dust: Particles
    ///
    ///     init() throws {
    ///         dust = try Self.makeParticles(count: 2000)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         let up = Heading.plane((-Float.pi / 2)...(-Float.pi / 2))
    ///         emit(dust, from: .point(60, 260), toward: up,
    ///              rate: 200, speed: 80...80)
    ///         emit(dust, from: .line(120, 260, 220, 260), toward: up,
    ///              rate: 200, speed: 80...80)
    ///         emit(dust, from: .circle(310, 230, radius: 40), toward: up,
    ///              rate: 200, speed: 80...80)
    ///         particles(dust)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色のパーティクルが、左は 1 本の縦線、中は横に広い幕、右は円の幅の柱になって、どれも真上へ昇っていく | frames=60 -->
    ///     ![橙色のパーティクルが、左は 1 本の縦線、中は横に広い幕、右は円の幅の柱になって、どれも真上へ昇っていく](https://i.gyazo.com/3a012fd545436dbd49cedb7cb637b81c.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 次は 1 点から出す 2 か所を、真横から見たもの。上の橙色は `toward` を省き、下の水色は
    /// `.sphere` を渡している。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let dust: Particles
    ///
    ///     init() throws {
    ///         dust = try Self.makeParticles(count: 2000)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         // 右の真横から見る
    ///         camera(500, 150, 0, 200, 150, 0, 0, 1, 0)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         emit(dust, from: .point(200, 70), rate: 300)
    ///         fill(89, 191, 242)
    ///         emit(dust, from: .point(200, 230), toward: .sphere, rate: 300)
    ///         particles(dust)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 真横から見ると、上の橙色のパーティクルは縦 1 本の線に並び、下の水色のパーティクルは丸く広がっていく | frames=60 symmetric=x -->
    ///     ![真横から見ると、上の橙色のパーティクルは縦 1 本の線に並び、下の水色のパーティクルは丸く広がっていく](https://i.gyazo.com/0f749fe63102ef59464ba0178e301337.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 何もかも幅で指定する
    ///
    /// `speed` / `life` / `size` と、面内の向き (`toward: .plane(…)`) の角度は幅で渡す。1 つに
    /// 決めたいときは `2...2` のように書く。`color` を省くと、そのときの塗りで出る。
    ///
    /// 下の 3 枚は、1 つの群へ 3 か所から出し、`speed` / `life` / `size` を 1 つずつ変えたもの。
    /// 速さを 1 つに決めると、1 秒たった最後の枚で円盤の半径が速さと同じ数になる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let dust: Particles
    ///
    ///     init() throws {
    ///         dust = try Self.makeParticles(count: 2000)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         emit(dust, from: .point(60, 150), rate: 300, speed: 15...15)
    ///         emit(dust, from: .point(160, 150), rate: 300, speed: 30...30)
    ///         emit(dust, from: .point(300, 150), rate: 300, speed: 60...60)
    ///         particles(dust)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色のパーティクルの円盤が 3 つ広がっていく。左から右へ広がる速さが倍々で、右がいちばん大きい | frames=60 -->
    ///     ![橙色のパーティクルの円盤が 3 つ広がっていく。左から右へ広がる速さが倍々で、右がいちばん大きい](https://i.gyazo.com/25077d34b3f2449dc0b54df84c14fe67.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 寿命を 1 つに決めると、円盤は寿命のぶん広がったところで大きさを止める
    /// (寿命の尽きたパーティクルから消える)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let dust: Particles
    ///
    ///     init() throws {
    ///         dust = try Self.makeParticles(count: 2000)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         emit(dust, from: .point(60, 150), rate: 300,
    ///              speed: 50...50, life: 0.25...0.25)
    ///         emit(dust, from: .point(160, 150), rate: 300,
    ///              speed: 50...50, life: 0.5...0.5)
    ///         emit(dust, from: .point(300, 150), rate: 300,
    ///              speed: 50...50, life: 1...1)
    ///         particles(dust)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色のパーティクルの円盤が 3 つ、同じ速さで広がり、左から順に小さいところで広がるのを止める。右は左の 4 倍の大きさで止まる | frames=90 -->
    ///     ![橙色のパーティクルの円盤が 3 つ、同じ速さで広がり、左から順に小さいところで広がるのを止める。右は左の 4 倍の大きさで止まる](https://i.gyazo.com/ba0f715cca928bcc327725cae1f2cc9e.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let dust: Particles
    ///
    ///     init() throws {
    ///         dust = try Self.makeParticles(count: 2000)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         emit(dust, from: .point(70, 150), rate: 30, size: 2...2)
    ///         emit(dust, from: .point(200, 150), rate: 30, size: 6...6)
    ///         emit(dust, from: .point(330, 150), rate: 30, size: 12...12)
    ///         particles(dust)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 3 か所から橙色の四角いパーティクルが広がる。左は点のように小さく、中はその 3 倍、右はさらに倍の大きさ | frames=60 -->
    ///     ![3 か所から橙色の四角いパーティクルが広がる。左は点のように小さく、中はその 3 倍、右はさらに倍の大きさ](https://i.gyazo.com/5617e0a417ec95adb368fe8d738b9e5a.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **幅は Swift の `...` で作るので、端が数でない値 (NaN) か、下端が上端を越えると、
    /// `emit` に届く前に Swift がプロセスごと止める。** `speed: Float.nan...1` も
    /// `speed: 60...20` も、止まるのは幅を作る作者の行で、mokume は値を検証できない
    /// (下の「数でない値・無限は、注意して出さない」はここに届かない)。無限の端は止まらずに
    /// 届き、その呼び出しで 1 個も出さない。
    ///
    /// 計算した値を端に使うときは、幅を作る前に値を確かめる (`if lo.isFinite && hi.isFinite
    /// && lo <= hi { … }`)。`min(a, b)...max(a, b)` は逆順は防ぐが NaN は防がない —
    /// `a` が NaN なら止まり、`b` が NaN なら通知なしに `a...a` になる。
    ///
    /// 出たパーティクルの値は**シードから決まる乱数** (``random()`` と同じ 1 本の流れ) で引くので、
    /// ``randomSeed(_:)`` を決めれば何度実行しても同じパーティクルが出る。
    ///
    /// ## 数でない値・無限は、注意して出さない
    ///
    /// `rate`・`from` の座標や半径・`color` の成分のどれかが数でない値 (NaN) か無限なら、
    /// また幅の端が無限なら、**その呼び出しでは 1 個も出さず**、どの引数だったかを 1 度
    /// だけ警告する (幅の端の NaN は、上のとおり `emit` に届く前に止まる)。
    /// `color` を省いたときは塗りを見る。すでに生きているパーティクルと、同じパーティクルへ出している他の
    /// 呼び出しには効かない。
    ///
    /// 値が有限でも、出る所が `Float` で表せないほど遠いパーティクル (中心と半径の和が溢れる円や球)
    /// は出さずに警告する。
    ///
    /// ## 負の `rate`・`life`・`size`・半径は、注意して丸める
    ///
    /// どれも 0 以上の量である。負の `rate` は 0 (出さない) として、`life`・`size` は引いた
    /// 値の 0 より下を 0 として、`from` の円・球の負の半径は絶対値として扱い、引数ごとに
    /// 1 度だけ警告する。
    // shot: 1 snippet=fc02064b image=49d99953330c1c20
    // shot: 2 snippet=01e3dcda image=ff8af5ba846596cd
    // shot: 3 snippet=c1b54efc image=bd2cbef9deb71492
    // shot: 4 snippet=e738638f image=7a65a1ebeb753144
    // shot: 5 snippet=566968e8 image=1568e0fe0f941f3b
    // shot: 6 snippet=4a3071ae image=a7c2424833f65a28
    public func emit(
        _ particles: Particles, from source: Emitter,
        toward heading: Heading = .plane(0...(2 * Float.pi)),
        rate: some ScalarConvertible,
        speed: ClosedRange<Float> = 20...60,
        life: ClosedRange<Float> = 1...2,
        size: ClosedRange<Float> = 2...6,
        color: Color? = nil
    ) {
        guard let runtime = liveRuntime() else { return }
        runtime.activeCanvas.emit(
            particles, from: source, toward: heading, rate: rate.asFloat, speed: speed, life: life,
            size: size, color: color, frame: runtime.frameCount, using: &runtime.randomness)
    }

    /// パーティクルに力を効かせる。
    ///
    /// <!-- example: 文脈 let dust: Particles -->
    /// <!-- example: 文脈 init() throws { dust = try Self.makeParticles(count: 20000) } -->
    /// ```swift
    /// force(dust, .gravity(0, 90), .swirl(width / 2, height / 2, strength: 40), .drag(0.6))
    /// ```
    ///
    /// **積んだぶんが、次に進めるときにまとめて効く。** ``particles(_:)`` を呼ぶと空に
    /// なるので、毎フレーム書いてよい。1 回に効かせられるのは 8 個までで、超えたぶんは
    /// 理由を添えて捨てる。
    ///
    /// 下は同じエミッター を 3 つ並べ、効かせる力だけを変えたもの。左は力なし、中は重力、右は
    /// 重力に横向きの重力 (風) を加えている。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let plain: Particles
    ///     let falling: Particles
    ///     let blown: Particles
    ///
    ///     init() throws {
    ///         plain = try Self.makeParticles(count: 1000)
    ///         falling = try Self.makeParticles(count: 1000)
    ///         blown = try Self.makeParticles(count: 1000)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         let up = Heading.plane((-Float.pi * 0.55)...(-Float.pi * 0.45))
    ///         emit(plain, from: .point(70, 230), toward: up,
    ///              rate: 120, speed: 110...110)
    ///         emit(falling, from: .point(180, 230), toward: up,
    ///              rate: 120, speed: 110...110)
    ///         emit(blown, from: .point(280, 230), toward: up,
    ///              rate: 120, speed: 110...110)
    ///         force(falling, .gravity(0, 160))
    ///         force(blown, .gravity(0, 160), .gravity(80, 0))
    ///         particles(plain)
    ///         particles(falling)
    ///         particles(blown)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 3 つのエミッターから橙色のパーティクルが真上へ出る。左はまっすぐ昇り続け、中は低い弧を描いて落ち、右は同じ弧が右へ流される | frames=90 -->
    ///     ![3 つのエミッターから橙色のパーティクルが真上へ出る。左はまっすぐ昇り続け、中は低い弧を描いて落ち、右は同じ弧が右へ流される](https://i.gyazo.com/943b66821ca6724c626dab5a78281453.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 積んだ力は 1 刻みで使い切られる。下の水色の群には 1 枚目にだけ重力を積んだので、
    /// 2 枚目からは効かずにまっすぐ飛ぶ。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let every: Particles
    ///     let once: Particles
    ///
    ///     init() throws {
    ///         every = try Self.makeParticles(count: 1000)
    ///         once = try Self.makeParticles(count: 1000)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         let right = Heading.plane(0...0)
    ///         fill(242, 115, 64)
    ///         emit(every, from: .point(30, 50), toward: right,
    ///              rate: 120, speed: 150...150)
    ///         fill(89, 191, 242)
    ///         emit(once, from: .point(30, 210), toward: right,
    ///              rate: 120, speed: 150...150)
    ///         force(every, .gravity(0, 150))
    ///         if frameCount == 1 {
    ///             force(once, .gravity(0, 150))
    ///         }
    ///         particles(every)
    ///         particles(once)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左から右へ 2 本のパーティクルの流れ。上の橙色は弧を描いて下へ曲がり、下の水色はまっすぐ横へ伸びる | frames=72 -->
    ///     ![左から右へ 2 本のパーティクルの流れ。上の橙色は弧を描いて下へ曲がり、下の水色はまっすぐ横へ伸びる](https://i.gyazo.com/0aee4979d1d6fb3c864546dd60935063.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 引く力 (``Force/attract(_:_:_:strength:weakeningBeyond:)``) は強さを負にすると
    /// 押す力になる。読みやすさのために ``Force/repel(_:_:_:strength:weakeningBeyond:)`` も
    /// 置いてあるが、**計算は同じ 1 本**である。
    ///
    /// ## 数でない値・無限は、注意して効かせない
    ///
    /// 成分 (座標・`strength`・`amount`) のどれかが数でない値 (NaN) か無限の力は、**その力
    /// だけを積まず**、1 度だけ警告する。同じ呼び出しに並べた他の力は今までどおり効き、
    /// すでに生きているパーティクルも壊れない。弱まり始める距離 (`weakeningBeyond`) だけは扱いが
    /// 違い、力ごと断らずに距離を外して、弱まらない力として効かせる。減速 (``Force/drag(_:)``)
    /// の負の `amount` も、速さを増やしてしまうので同じく警告して効かせない。
    ///
    /// 有限の力でも、足し合わせや積分が `Float` で溢れるほど大きければ、**溢れるフレームは
    /// パーティクルを動かさない** — パーティクルの位置と速度が数でなくなることは無い。
    // shot: 1 snippet=eec9cba1 image=845f3bff4e045453
    // shot: 2 snippet=cb9da262 image=47bb2f5b0b8caaa1
    public func force(_ particles: Particles, _ forces: Force...) {
        guard let canvas = liveCanvas() else { return }
        canvas.force(particles, forces)
    }

    /// パーティクルを 1 フレーム進めて描く。
    ///
    /// **呼ばなければ進まない。** 進めるのと描くのを分けていないのは、「進めたのに
    /// 描いていないパーティクル」と「描いたのに進んでいないパーティクル」という 2 つの状態を作らないため。
    ///
    /// ## 寿命が尽きたパーティクルは描かれない
    ///
    /// 描く個数は GPU が数える。生きているパーティクルだけをスロットの番号順に詰めて描くので、スロットを
    /// 大きく取っても、払うのは生きているパーティクルのぶんだけである。
    ///
    /// 時計をフレーム番号から導く実行方法 (ヘッドレスの書き出し) では、**寿命 `life` 秒のパーティクルは
    /// ⌊`life` × fps⌋ 枚描かれる** (毎フレーム 1 回呼ぶとき)。**出したフレームを 1 枚目**として
    /// ⌊`life` × fps⌋ 枚目まで描かれ、その次の枚には描かれない — 24 fps の `life: 1...1` なら
    /// 1〜24 枚目に描かれ、25 枚目で消える。60 fps の `life: 1...1` なら 60 枚、60 fps の
    /// `life: 0.25...0.25` なら 15 枚。
    /// 枚数は `life` と fps の比だけで決まり、fps によって 1 枚ずれることは無い。`life` は
    /// 書いた 10 進の値ではなく `Float` の値そのもので数えるので、`0.05` (`Float` では 0.05
    /// よりわずかに大きい) は 60 fps で 3 枚になる。枚数で数えるのは 2^24 − 1 枚 (60 fps で
    /// 約 77 時間) までで、それより長い寿命はそこで尽きる。
    ///
    /// **1 つの群は、1 つの時計で進める。** 寿命の数え方は時計で違い、フレーム番号の時計では
    /// 枚数、実時間の時計では秒で持つ。スケッチの本体とグラフィックス (``createGraphics(_:_:)``) は
    /// 同じ時計を読むので気にしなくてよいが、直に作った描画先 (`Canvas(target:gpu:)`) は自分の時計
    /// (秒の刻み) を持つ。フレーム番号の時計で出したパーティクルをそういう描画先で進めると、寿命が fps 倍ほど
    /// 長くなる (逆なら短くなる)。
    ///
    /// ## 1 回で進むのは 1 フレームぶん
    ///
    /// 進む量は ``deltaTime`` (秒) で決まる。時計をフレーム番号から導く実行方法 (ヘッドレスの
    /// 書き出し) なら刻みが一定なので、**同じ入力から何度実行しても同じ動き**が出る。
    ///
    /// 積んだ力を足し合わせた加速度で**先に速度を**進め、減速を掛けてから、**その速度で
    /// 位置を**進め、寿命を 1 フレームぶん (``deltaTime`` 秒) 減らす。フレーム番号から導く時計では、
    /// 寿命は単精度の ``deltaTime`` を引き続けずに枚数で数える (上の ⌊`life` × fps⌋)。
    /// 力の式と進め方は ``Force`` にある。
    ///
    /// ## 同じフレームに何度呼んでも、呼ぶたびに進んで描かれる
    ///
    /// 1 フレームに同じ群を 2 回呼べば 2 刻み進み、それぞれの呼び出しが**呼んだ時点の変換**で
    /// 描く。それまでに積んだ力は、その呼び出しの 1 刻みに効く。グラフィックス
    /// (``createGraphics(_:_:)``) と本体で 1 つの群を使い分けても、どちらの描画先にも呼んだ時点の
    /// 変換で出て、群は**呼んだ順に**、呼んだ回数だけ進む。本体で先に呼んでグラフィックスで後に呼べば、
    /// 本体は 1 刻み後・グラフィックスは 2 刻み後の状態を描く (グラフィックスが先にフラッシュされても同じ)。
    ///
    /// 同じ雲を 2 か所に置くために 2 回呼ぶと、パーティクルは 2 倍の速さで動き、寿命も 2 倍の速さで
    /// 減る。2 刻みとも同じフレーム番号で進むので、``Force/wander(strength:)`` の揺れは 2 刻みとも
    /// 同じ向きになる (別々のフレームを 2 つ進めたのとは動きが違う)。番号は**本体のフレームの番号**で、
    /// グラフィックスで呼んでも同じである — グラフィックスを何フレーム目から描き始めたか・描かなかった
    /// フレームがあるかに依らず、同じ本体のフレームの中なら本体の呼び出しと同じ向きに揺れる
    /// ([#1909](https://github.com/mokume-metal/mokume/issues/1909))。
    ///
    /// 下の左は毎フレーム 1 回呼ぶ群、右の 2 つは同じ群を 2 か所に置くために 2 回呼んだもの。
    /// どちらも同じ速さ・寿命 1 秒で出している。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let once: Particles
    ///     let twice: Particles
    ///
    ///     init() throws {
    ///         once = try Self.makeParticles(count: 1000)
    ///         twice = try Self.makeParticles(count: 1000)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         emit(once, from: .point(110, 150), rate: 300,
    ///              speed: 60...60, life: 1...1)
    ///         particles(once)
    ///         fill(89, 191, 242)
    ///         emit(twice, from: .point(0, 0), rate: 300,
    ///              speed: 60...60, life: 1...1)
    ///         // 同じ群を 2 か所に置く。呼ぶたびに 1 刻み進む
    ///         push {
    ///             translate(290, 80)
    ///             particles(twice)
    ///         }
    ///         push {
    ///             translate(290, 220)
    ///             particles(twice)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左の橙色の円盤 1 つと、右の水色の円盤 2 つが広がる。水色は橙色の倍の速さで広がって先に止まり、パーティクルもまばら | frames=75 -->
    ///     ![左の橙色の円盤 1 つと、右の水色の円盤 2 つが広がる。水色は橙色の倍の速さで広がって先に止まり、パーティクルもまばら](https://i.gyazo.com/a295a7dba75ee027f90e74abae6240a8.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 呼び出しごとに分かれるのは、積んだ力と、配置・描く引数である。**2 回の呼び出しの
    /// 間で ``emit(_:from:toward:rate:speed:life:size:color:)`` したパーティクルは、2 回目の雲から出る** — 出したパーティクルは、
    /// 呼んだ順に効く ([#1687])。配置は呼んだ回数の最多まで群が持ち
    /// 続けるので、大きな群を 1 フレームに K 回置くと、配置の確保も K 倍になる。
    ///
    /// [#1687]: https://github.com/mokume-metal/mokume/issues/1687
    ///
    /// ## パーティクルは、どこから見ても画面に正対する
    ///
    /// パーティクル 1 つは四角い板で、**板は常に画面の面と平行に置かれる。** ``orbitControl(_:_:_:)``
    /// や ``camera(_:_:_:_:_:_:_:_:_:)`` で視点を真横へ回しても、``rotateY(_:)`` で雲ごと
    /// 回しても、パーティクルは横を向いて痩せない。
    ///
    /// 位置には変換がそのまま効く。変換から板が受け取るのは**倍率だけ**で、回転は板の向きに
    /// 効かない — 平面で ``rotate(_:)`` してから描いても、パーティクルの位置は回るが四角は傾かない。
    ///
    /// 下は斜めに並べた 3 つのパーティクルを、面内で回した枠・縦の軸で回した枠・2 倍に拡げた枠の
    /// 中に描いたもの (同じ群を 3 回呼んでいる。速さが 0 なので刻みが進んでも動かない)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     let dots: Particles
    ///
    ///     init() throws {
    ///         dots = try Self.makeParticles(count: 100)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         for d in [Float(-25), 0, 25] {
    ///             emit(dots, from: .point(d, d), rate: 60,
    ///                  speed: 0...0, size: 12...12)
    ///         }
    ///         noFill()
    ///         stroke(89, 191, 242)
    ///         push {
    ///             translate(75, 150)
    ///             rotate(0.6)
    ///             square(-40, -40, 80)
    ///             particles(dots)
    ///         }
    ///         push {
    ///             translate(185, 150)
    ///             rotateY(1.2)
    ///             square(-40, -40, 80)
    ///             particles(dots)
    ///         }
    ///         push {
    ///             translate(305, 150)
    ///             scale(2, 2)
    ///             square(-40, -40, 80)
    ///             particles(dots)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 水色の枠が 3 つ。左は傾き、中は縦の軸で回って横に縮み、遠近で片側が大きい台形になり、右は 2 倍に大きい。枠の中の橙色の四角いパーティクルは 3 つずつで、どれも傾かず痩せず、右だけが 2 倍の大きさ -->
    ///     ![水色の枠が 3 つ。左は傾き、中は縦の軸で回って横に縮み、遠近で片側が大きい台形になり、右は 2 倍に大きい。枠の中の橙色の四角いパーティクルは 3 つずつで、どれも傾かず痩せず、右だけが 2 倍の大きさ](https://i.gyazo.com/01310e7dd4ab56832ee0f049c0e82107.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=ae870210 image=c0428ea96f92368f
    // shot: 2 snippet=9c0a0d3b image=925cfe6f78c847d3
    public func particles(_ particles: Particles) { liveCanvas()?.particles(particles) }
}
