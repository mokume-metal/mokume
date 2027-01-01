// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// 描く前の計算。
extension SketchPart {
    /// 数の並びを用意する。**CPU と GPU で同じものを見る。**
    ///
    /// 下は、長さ (`count`) を 4・8・16 と動かした並びを作り、`init` で CPU から明るさの段を
    /// 書いたもの。シェーダ (``createShader(_:name:values:surfaces:numbers:)``) は横の位置から升の番号を出し、
    /// ``numbers(_:)`` で渡した並びの値をそのまま明るさにする (升の両端は細く抜いて区切る)。
    /// 升は長さの数だけ出て、CPU が書いた値を GPU が読んでいる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var rows: [Numbers] = [] -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         // 長さを 4・8・16 と動かし、CPU から明るさの段を書く
    ///         for count in [4, 8, 16] {
    ///             let row = try Self.makeNumbers(count: count)
    ///             row.set((1...count).map { Float($0) / Float(count) })
    ///             rows.append(row)
    ///         }
    ///         // 横の位置から升の番号を出し、並びの値を明るさにする。
    ///         // 升の両端は細く抜き、升の数が見えるようにする
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 float cell = in.place.x * values.count;
    ///                 float inside = step(0.06, fract(cell)) * step(fract(cell), 0.94);
    ///                 return float4(float3(in.numbers[uint(cell)] * inside), 1);
    ///             }
    ///             """,
    ///             values: ["count": 4])
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         shader(paint)
    ///         for (i, row) in rows.enumerated() {
    ///             paint.set("count", .number(Float(row.count)))
    ///             numbers(row)
    ///             rect(0, 30 + Float(i) * 90, width, 60)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 横長の帯が 3 本。上から 4・8・16 の升に区切られ、どの帯も左の暗い灰色から右の白へ升ごとに明るくなる -->
    ///     ![横長の帯が 3 本。上から 4・8・16 の升に区切られ、どの帯も左の暗い灰色から右の白へ升ごとに明るくなる](https://i.gyazo.com/e899322015ed4c6627d6d1e41f4bc211.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 書くのは CPU から、読むのは 1 つの経路から
    ///
    /// 書くのはいつでもよい。値を渡す向き (CPU → GPU) はフレームの外でも中でも意味が
    /// 変わらないので、`setup()` で蒔いてから `draw()` で回してよい (上の例も `setup()` で書いている)。
    ///
    /// **読むときは ``read(_:)`` を通る。** この型に読む API は無く、そこは必ず計算の
    /// 完了まで待つ。同じメモリを見ているので値は「読めて」しまうが、それが計算の前なのか
    /// 後なのかは呼んだ側に分からず、**描画か音がおかしくなって初めて気付く**形になるため。
    ///
    /// - Throws: 領域を取れないときと、`count` が 1 を割るとき (``RenderFailure/invalidCount(_:)``。
    ///   1 個へ丸めない) に ``RenderFailure``。
    ///   実行中のスケッチを取得できない所 (実行の外で作ったスケッチの初期化子の中・後片付けの後など) で呼ぶと
    ///   ``RenderFailure/notRunning(call:)`` (プロセスは落ちない)。
    // shot: 1 snippet=9caf7cc3 image=f255becaa3c3169b
    public func makeNumbers(count: Int) throws(RenderFailure) -> Numbers {
        try resourceCanvas(RenderFailure.self).makeNumbers(count: count)
    }

    /// 文字列から計算を作る。保存の拾い直しは効かない (元のファイルが無いため)。
    ///
    /// ## エントリポイントの関数は名前と同じ
    ///
    /// `name` がそのままシェーダの中の `kernel void <name>(...)` になる。読み込む側
    /// (``loadComputation(_:values:)``) ではファイル名がその名前になる。
    ///
    /// 下は、エントリポイントを 2 つ (`rise` と `fall`) 書いた 1 つのシェーダから、`name` だけを変えて計算を 2 つ
    /// 作ったもの。上の帯の並びへ `rise`、下の帯の並びへ `fall` を実行すると、明るくなる向きが
    /// 逆になる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let rise: Computation -->
    ///     <!-- example: 文脈 let fall: Computation -->
    ///     <!-- example: 文脈 var rows: [Numbers] = [] -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         // 入口を 2 つ書いた 1 つの断片から、name で入口を選ぶ
    ///         let body = """
    ///             kernel void rise(device float *level [[buffer(0)]],
    ///                              uint id [[thread_position_in_grid]])
    ///             {
    ///                 level[id] = (float(id) + 1.0) / 16.0;
    ///             }
    ///
    ///             kernel void fall(device float *level [[buffer(0)]],
    ///                              uint id [[thread_position_in_grid]])
    ///             {
    ///                 level[id] = (16.0 - float(id)) / 16.0;
    ///             }
    ///             """
    ///         rise = try Self.makeComputation(body, name: "rise")
    ///         fall = try Self.makeComputation(body, name: "fall")
    ///         rows = [try Self.makeNumbers(count: 16), try Self.makeNumbers(count: 16)]
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 uint i = uint(in.place.x * values.count);
    ///                 return float4(float3(in.numbers[i]), 1);
    ///             }
    ///             """,
    ///             values: ["count": 16])
    ///     }
    ///
    ///     func draw() {
    ///         compute(rise, over: 16, writes: [rows[0]])
    ///         compute(fall, over: 16, writes: [rows[1]])
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         shader(paint)
    ///         numbers(rows[0])
    ///         rect(0, 50, width, 80)
    ///         numbers(rows[1])
    ///         rect(0, 170, width, 80)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 16 の升に分かれた帯が 2 本。上の帯は左の暗い灰色から右の白へ、下の帯は左の白から右の暗い灰色へ、段々に明るさが変わる -->
    ///     ![16 の升に分かれた帯が 2 本。上の帯は左の暗い灰色から右の白へ、下の帯は左の白から右の暗い灰色へ、段々に明るさが変わる](https://i.gyazo.com/8a51caa00c168570965888829a646f93.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## バインド先は呼ぶときに決まる
    ///
    /// ``compute(_:over:reads:writes:)`` に渡した `reads + writes` の並びが、そのまま
    /// `buffer(0)`, `buffer(1)`, … になる。渡した値は `MOKUME_VALUES` の API に載る
    /// (番号を書き写さずに済むよう名前で配ってある)。値は後から差し替えられる
    /// (``Computation/set(_:_:)-(_,ShaderValueConvertible)``)。
    ///
    /// 下は、山の数 (`peaks`) を `values` で宣言した計算を 1 つ作り、``Computation/set(_:_:)-(_,ShaderValueConvertible)`` で
    /// 1・2・3 と差し替えながら 3 本の並びへ呼んだもの。**呼んだ時点の値が効く**ので、同じ
    /// フレームの中で差し替えても、上の帯から順に山が 1 つ・2 つ・3 つになる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let hills: Computation -->
    ///     <!-- example: 文脈 var rows: [Numbers] = [] -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         // 山の数を values で宣言する。断片からは values.peaks で読める
    ///         hills = try Self.makeComputation(
    ///             """
    ///             kernel void hills(device float *level [[buffer(0)]],
    ///                               constant Values &values [[buffer(MOKUME_VALUES)]],
    ///                               uint id [[thread_position_in_grid]])
    ///             {
    ///                 float turn = (float(id) + 0.5) / 64.0 * values.peaks;
    ///                 level[id] = 0.5 - 0.5 * cos(turn * 6.2832);
    ///             }
    ///             """,
    ///             name: "hills", values: ["peaks": 1])
    ///         rows = try [Self.makeNumbers(count: 64), Self.makeNumbers(count: 64), Self.makeNumbers(count: 64)]
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 uint i = uint(in.place.x * values.count);
    ///                 return float4(float3(in.numbers[i]), 1);
    ///             }
    ///             """,
    ///             values: ["count": 64])
    ///     }
    ///
    ///     func draw() {
    ///         // 山の数を 1・2・3 と差し替えながら頼む
    ///         for (i, row) in rows.enumerated() {
    ///             hills.set("peaks", .number(Float(i + 1)))
    ///             compute(hills, over: 64, writes: [row])
    ///         }
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         shader(paint)
    ///         for (i, row) in rows.enumerated() {
    ///             numbers(row)
    ///             rect(0, 30 + Float(i) * 90, width, 60)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 横長の帯が 3 本。暗い所と明るい所が滑らかに入れ替わり、明るい山が上の帯に 1 つ、中の帯に 2 つ、下の帯に 3 つある | symmetric=x -->
    ///     ![横長の帯が 3 本。暗い所と明るい所が滑らかに入れ替わり、明るい山が上の帯に 1 つ、中の帯に 2 つ、下の帯に 3 つある](https://i.gyazo.com/ced22251a5f4945884c0aeb40294d266.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 時刻とノイズは `MOKUME_FRAME` から読む
    ///
    /// エントリポイントに `constant Frame &frame [[buffer(MOKUME_FRAME)]]` と書くと、`frame.time` (``time``) と
    /// `mokume_noise(frame, p)` (CPU で引く ``noise(_:_:_:_:)`` と同じ式のノイズ) が使える。
    /// **呼んだ時点の** ``time`` と ``noiseSeed(_:)``・``noiseDetail(_:_:)`` が届くので、時刻を `values` に
    /// 手で書き写さなくてよい。書かなければエントリポイントの署名は何も変わらない。
    ///
    /// ```metal
    /// kernel void drift(device float *level [[buffer(0)]],
    ///                   constant Frame &frame [[buffer(MOKUME_FRAME)]],
    ///                   uint id [[thread_position_in_grid]])
    /// {
    ///     level[id] = mokume_noise(frame, float2(float(id) * 0.1, frame.time));
    /// }
    /// ```
    ///
    /// ## 保存したら差し替わる
    ///
    /// 元のファイルがあるシェーダは保存を拾って作り直される。**構築に失敗しても計算は止まらない** —
    /// 前のシェーダがそのまま残り、失敗の理由は観測の警告に出る。
    ///
    /// - Throws: 構築できないときに ``ShaderFailure``。
    ///   実行中のスケッチを取得できない所 (実行の外で作ったスケッチの初期化子の中・後片付けの後など) で呼ぶと
    ///   ``ShaderFailure/notRunning(call:)`` (プロセスは落ちない)。
    // shot: 1 snippet=2c71cae9 image=1ac6f52015fe89a8
    // shot: 2 snippet=e26b465e image=16a5e9675e121c79
    public func makeComputation(
        _ body: String, name: String = "computation", values: [String: ShaderValue] = [:]
    ) throws(ShaderFailure) -> Computation {
        try resourceCanvas(ShaderFailure.self).makeComputation(body, name: name, values: values)
    }

    /// ファイルから計算を読み込む。**エントリポイントの関数の名前はファイル名**になる。
    ///
    /// シェーダの書き方と値の渡し方は ``makeComputation(_:name:values:)`` と同じで、例と画像も
    /// そちらにある。違うのは、エントリポイントの名前を `name` ではなくファイル名で決めること
    /// (`assets/step.metal` なら `kernel void step(...)`) と、元のファイルがあるので保存を拾って作り直される
    /// こと (``makeComputation(_:name:values:)`` の「保存したら差し替わる」) である。
    ///
    /// - Throws: 見つからないとき・見つかったが開けないとき (ディレクトリだった・読む権利が無い。解けた
    ///   場所が載る ``ShaderFailure/unopenable(path:location:reason:)``)・UTF-8 の文字として読めないとき
    ///   (``ShaderFailure/unreadable(path:)``)・構築できないときに ``ShaderFailure``。
    ///   実行中のスケッチを取得できない所 (実行の外で作ったスケッチの初期化子の中・後片付けの後など) で呼ぶと
    ///   ``ShaderFailure/notRunning(call:)`` (プロセスは落ちない)。
    // shot: 参照 makeComputation(_:name:values:)
    public func loadComputation(
        _ path: String, values: [String: ShaderValue] = [:]
    ) throws(ShaderFailure) -> Computation {
        try withReplayReceiver { () throws(ShaderFailure) in
            try resourceCanvas(ShaderFailure.self).loadComputation(path, values: values)
        }
    }

    /// 描く前に計算させる (1 次元)。
    ///
    /// `count` 本が実行され、シェーダは `uint id [[thread_position_in_grid]]` で自分の番号 (0 から
    /// `count - 1`) を受け取る。下は、実行された 1 本ごとにその番号の升を明るくする計算を、暗い灰色で
    /// 埋めた 16 升の並びへ、実行する数を 4・8・16 と動かして呼んだもの。明るくなるのは並びの
    /// 先頭からその数の升だけで、残りは CPU が埋めた値のまま残る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let light: Computation -->
    ///     <!-- example: 文脈 var rows: [Numbers] = [] -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         // 走った 1 本ごとに、その番号の升を明るくする
    ///         light = try Self.makeComputation(
    ///             """
    ///             kernel void light(device float *level [[buffer(0)]],
    ///                               uint id [[thread_position_in_grid]])
    ///             {
    ///                 level[id] = 1.0;
    ///             }
    ///             """,
    ///             name: "light")
    ///         // 16 升の並びを 3 本。CPU から暗い灰色で埋めておく
    ///         for _ in 0..<3 {
    ///             let row = try Self.makeNumbers(count: 16)
    ///             row.fill(0.1)
    ///             rows.append(row)
    ///         }
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 uint i = uint(in.place.x * values.count);
    ///                 return float4(float3(in.numbers[i]), 1);
    ///             }
    ///             """,
    ///             values: ["count": 16])
    ///     }
    ///
    ///     func draw() {
    ///         // 走らせる数を 4・8・16 と動かす
    ///         for (i, count) in [4, 8, 16].enumerated() {
    ///             compute(light, over: count, writes: [rows[i]])
    ///         }
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         shader(paint)
    ///         for (i, row) in rows.enumerated() {
    ///             numbers(row)
    ///             rect(0, 30 + Float(i) * 90, width, 60)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 横長の帯が 3 本。どれも左から白く、右は暗い灰色で、白い所は上の帯が 4 分の 1、中の帯が半分、下の帯が全部 -->
    ///     ![横長の帯が 3 本。どれも左から白く、右は暗い灰色で、白い所は上の帯が 4 分の 1、中の帯が半分、下の帯が全部](https://i.gyazo.com/8072cc380ecbc0b926798674f2487260.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 読むものと書くものを言う
    ///
    /// `reads` と `writes` は**バインド先であると同時に、依存の宣言**でもある。前に呼んだ
    /// 計算が書いた並びに触れる計算は、その計算が終わってから実行される — 触れない計算どうしは
    /// 並行に実行される。**順序は宣言から導かれる**ので、待つ仕掛けを自分で書くことはない。
    ///
    /// バインド先と宣言を 1 つにしてあるのは、2 つに分けると「バインドしたのに宣言し忘れた」
    /// 組み合わせが作れてしまうからである。
    ///
    /// 下は、読んだ並びに 0.3 を足して書く計算を、1 本目 → 2 本目、2 本目 → 3 本目とつないで
    /// 呼んだもの。読む並びが `buffer(0)`、書く並びが `buffer(1)` に来る。2 つ目の計算は 1 つ目が
    /// 書いた並びを読むので、1 つ目が終わってから実行され、帯は上から 1 段ずつ明るくなる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let add: Computation -->
    ///     <!-- example: 文脈 var rows: [Numbers] = [] -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         // reads の並びが buffer(0)、writes の並びが buffer(1) に来る
    ///         add = try Self.makeComputation(
    ///             """
    ///             kernel void add(device const float *from [[buffer(0)]],
    ///                             device float *to [[buffer(1)]],
    ///                             uint id [[thread_position_in_grid]])
    ///             {
    ///                 to[id] = from[id] + 0.3;
    ///             }
    ///             """,
    ///             name: "add")
    ///         rows = try [Self.makeNumbers(count: 16), Self.makeNumbers(count: 16), Self.makeNumbers(count: 16)]
    ///         // 1 本目にだけ、CPU から明るさの段を書く
    ///         rows[0].set((0..<16).map { 0.1 + Float($0) / 15 * 0.2 })
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 uint i = uint(in.place.x * values.count);
    ///                 return float4(float3(in.numbers[i]), 1);
    ///             }
    ///             """,
    ///             values: ["count": 16])
    ///     }
    ///
    ///     func draw() {
    ///         // 2 つ目は 1 つ目が書いた並びを読む。終わるのを待つ仕掛けは書かない
    ///         compute(add, over: 16, reads: [rows[0]], writes: [rows[1]])
    ///         compute(add, over: 16, reads: [rows[1]], writes: [rows[2]])
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         shader(paint)
    ///         for (i, row) in rows.enumerated() {
    ///             numbers(row)
    ///             rect(0, 30 + Float(i) * 90, width, 60)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 16 の升に分かれた帯が 3 本。どの帯も左から右へ少しずつ明るくなり、帯どうしでは上の暗い灰色から下の明るい灰色へ 1 段ずつ明るい -->
    ///     ![16 の升に分かれた帯が 3 本。どの帯も左から右へ少しずつ明るくなり、帯どうしでは上の暗い灰色から下の明るい灰色へ 1 段ずつ明るい](https://i.gyazo.com/d4b49c15810203fdd4ff267ecba8041b.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## グラフィックスをまたいでも、呼んだ順に効く
    ///
    /// 本体とグラフィックス (``createGraphics(_:_:)``) で同じ並びを使っても、計算は**呼んだ順**に
    /// 効く。本体で先に呼んだ計算が書いた並びを、グラフィックスで後から読む計算は、書かれた後の値を
    /// 読む。グラフィックスで先に呼んだなら、そちらが先に効く。グラフィックスの `endDraw()` が本体のフラッシュより
    /// 先に来ても、これは変わらない。使う並びが重ならない計算どうしは、今までどおり描画先ごとに流れる。
    ///
    /// 呼んだ順に効くのは**計算どうし**・``read(_:)``・数の並びへの書き込み (``Numbers/set(_:at:)``・
    /// ``Numbers/set(_:)``・``Numbers/fill(_:)``) の間である。書く前に呼んだ計算は書く前の中身を読み、
    /// 呼んだ後に書いた値は、その計算がその並びへ書いても残る。``numbers(_:)`` で渡した並びを読む
    /// 図形は、置いた順ではなく、それを置いた描画先がフラッシュされる時点の値で描かれる (計算は描画の前置き)。
    ///
    /// ## 計算と描画の間
    ///
    /// 計算が書いた並びを描画が読むときの同期も仕組みが入れる。**呼ばれていない
    /// フレームでは何も待たない**ので、計算を使わないスケッチが遅くなることはない。
    ///
    /// ## 組 (threadgroup) の幅は 32
    ///
    /// 1 次元の計算の組の幅は **32** (GPU の `threadExecutionWidth`) で、シェーダの
    /// `[[dispatch_threads_per_threadgroup]]` の x にその値が見える。`threadgroup` のメモリの配列を 32 で確保して
    /// 使ってよい。要素数やシェーダによって幅は変わらない。要素数が 32 で割り切れないときは、最後の組だけが端数の
    /// 数のスレッドになり、`[[threads_per_threadgroup]]` はその組でだけ端数の数を返す (割り切れるなら全部の組で 32)。
    /// ただし、シェーダが使うリソースが多く、GPU がそのシェーダに許す 1 組あたりのスレッド数
    /// (`maxTotalThreadsPerThreadgroup`) が 32 に満たないときは、その数に収まる。
    ///
    /// 2 次元の ``compute(_:over:by:reads:writes:)`` の組の大きさは**保証しない**。シェーダごとに変わりうるので、
    /// `[[dispatch_threads_per_threadgroup]]` で読んで使う (`[[threads_per_threadgroup]]` は端の組で端数になる)。
    ///
    /// ## 描くところで呼ぶ
    ///
    /// `draw()` の中だけで効く。`setup()` や初期化、止まっている間の入力のコールバックから
    /// 呼んだ計算はどのフレームにも属さないので、**無視して理由を警告する**。
    ///
    /// 下は、同じ計算を、上の帯の並びへは `setup()` で、下の帯の並びへは `draw()` で呼んだもの。
    /// `setup()` で呼んだほうは実行されず、上の帯は CPU が埋めた暗い灰色のまま残る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let light: Computation -->
    ///     <!-- example: 文脈 let early: Numbers -->
    ///     <!-- example: 文脈 let late: Numbers -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         light = try Self.makeComputation(
    ///             """
    ///             kernel void light(device float *level [[buffer(0)]],
    ///                               uint id [[thread_position_in_grid]])
    ///             {
    ///                 level[id] = 1.0;
    ///             }
    ///             """,
    ///             name: "light")
    ///         early = try Self.makeNumbers(count: 16)
    ///         early.fill(0.1)
    ///         late = try Self.makeNumbers(count: 16)
    ///         late.fill(0.1)
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 uint i = uint(in.place.x * values.count);
    ///                 return float4(float3(in.numbers[i]), 1);
    ///             }
    ///             """,
    ///             values: ["count": 16])
    ///     }
    ///
    ///     func setup() {
    ///         // setup() で頼んだ計算はどのフレームにも属さないので、走らない
    ///         compute(light, over: 16, writes: [early])
    ///     }
    ///
    ///     func draw() {
    ///         compute(light, over: 16, writes: [late])
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         shader(paint)
    ///         numbers(early)
    ///         rect(0, 50, width, 80)
    ///         numbers(late)
    ///         rect(0, 170, width, 80)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 横長の帯が 2 本。上の帯は一様な暗い灰色で、下の帯は一様に白い | symmetric=x -->
    ///     ![横長の帯が 2 本。上の帯は一様な暗い灰色で、下の帯は一様に白い](https://i.gyazo.com/0c226d41c5c8b51d68e682fe5a99f72f.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=1951e293 image=e11d5ad9307f773c
    // shot: 2 snippet=7f94c6a9 image=9af07534c850411e
    // shot: 3 snippet=84aaee58 image=c7c75fd6591eb743
    public func compute(
        _ computation: Computation, over count: Int,
        reads: [Numbers] = [], writes: [Numbers] = []
    ) {
        guard let canvas = liveCanvas() else { return }
        canvas.compute(computation, over: count, reads: reads, writes: writes)
    }

    /// これから描くものが、この並びを読む。
    ///
    /// シェーダからは `in.numbers[i]` で引ける。**計算が書いた値をそのまま描画に使う方法**で、
    /// 渡していないシェーダが読むと 1 個の 0 が返る (何もバインドしない状態は作らない)。
    ///
    /// **ここで渡せるのは 1 本だけである。** 1 つのシェーダで何本も読むなら、作るときに
    /// `numbers:` で名前を付けて渡し、シェーダの中で `numbers.名前[i]` と読む
    /// (``loadShader(_:values:surfaces:numbers:)`` の「数の並びも名前で渡せる」)。そうすれば、ここで
    /// 渡し替えなくてよい。
    ///
    /// 下は、中身の違う 3 本の並び (右へ明るい段・左へ明るい段・1 升おきに明るい) を、同じシェーダで
    /// 塗る帯ごとに渡し替えたもの。どの帯も、置く前に渡した並びを読む。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var rows: [Numbers] = [] -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         // 中身の違う 3 本: 右へ明るい段・左へ明るい段・1 升おきに明るい
    ///         let ramp = (1...16).map { Float($0) / 16 }
    ///         let stripes = (0..<16).map { Float($0 % 2) }
    ///         for values in [ramp, Array(ramp.reversed()), stripes] {
    ///             let row = try Self.makeNumbers(count: 16)
    ///             row.set(values)
    ///             rows.append(row)
    ///         }
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 uint i = uint(in.place.x * values.count);
    ///                 return float4(float3(in.numbers[i]), 1);
    ///             }
    ///             """,
    ///             values: ["count": 16])
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         shader(paint)
    ///         // 帯ごとに、読む並びを渡し替える
    ///         for (i, row) in rows.enumerated() {
    ///             numbers(row)
    ///             rect(0, 30 + Float(i) * 90, width, 60)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 16 の升に分かれた帯が 3 本。上の帯は右へ、中の帯は左へ段々に明るくなり、下の帯は黒と白の升が交互に並ぶ -->
    ///     ![16 の升に分かれた帯が 3 本。上の帯は右へ、中の帯は左へ段々に明るくなり、下の帯は黒と白の升が交互に並ぶ](https://i.gyazo.com/fd71a3c738b55b6cf130659524fa1c8a.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **保留中の図形はその場で区切られる**ので、これより前に置いた図形が後から
    /// 差し替わることはない。ただし、読む並びが差し替わらないということで、**中身は置いた
    /// 時点で固まらない** — 図形はフラッシュの時点の中身で描かれる (``Numbers`` の
    /// 「読む側ごとに、効く時刻が違う」)。長さは渡した側が知っているのでシェーダへは配らない。
    ///
    /// 下は、1 個の並びの値にシェーダの値 (`gain`) を掛けて塗るシェーダで、四角を 3 つずつ 2 段に置いたもの。
    /// 上の段は並びの中身を 1・0.6・0.25 と書き換えながら置き、3 つともフラッシュの時点の 0.25 で
    /// 描かれる。下の段はシェーダの値を同じく書き換えながら置き、こちらは置いた時点の値で描かれる
    /// (``Shader/set(_:_:)-(_,ShaderValue)`` とは向きが逆)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let level: Numbers -->
    ///     <!-- example: 文脈 let one: Numbers -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         level = try Self.makeNumbers(count: 1)
    ///         one = try Self.makeNumbers(count: 1)
    ///         one.set(1, at: 0)
    ///         // 並びの値に、断片の値 (gain) を掛けて明るさにする
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 return float4(float3(in.numbers[0] * values.gain), 1);
    ///             }
    ///             """,
    ///             values: ["gain": 1])
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         shader(paint)
    ///         let steps: [Float] = [1, 0.6, 0.25]
    ///         // 上の段: 並びの中身を書き換えながら置く。描き切りの時点の中身で描かれる
    ///         paint.set("gain", 1)
    ///         numbers(level)
    ///         for (i, value) in steps.enumerated() {
    ///             level.set(value, at: 0)
    ///             rect(40 + Float(i) * 120, 40, 80, 80)
    ///         }
    ///         // 下の段: 断片の値を書き換えながら置く。置いた時点の値で描かれる
    ///         numbers(one)
    ///         for (i, value) in steps.enumerated() {
    ///             paint.set("gain", .number(value))
    ///             rect(40 + Float(i) * 120, 180, 80, 80)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 灰色の四角が上下 2 段に 3 つずつ。上の段は 3 つとも同じ暗い灰色で、下の段は左の白から右の暗い灰色へ段々に暗くなる -->
    ///     ![灰色の四角が上下 2 段に 3 つずつ。上の段は 3 つとも同じ暗い灰色で、下の段は左の白から右の暗い灰色へ段々に暗くなる](https://i.gyazo.com/b0f3606b2d33bac9db177f9a3706b47f.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 渡すのは 1 度でよい。中身を ``Numbers/set(_:at:)`` で書き換えれば、次のフレームの
    /// シェーダもその値を読む — シェーダ (``shader(_:)``) と一組で残る。
    ///
    /// 下は、シェーダと並びを `setup()` で 1 度だけ渡し、`draw()` では並びの中身だけを書き換えたもの。
    /// 明るい升が 1 フレームに 1 升ずつ右へ進む。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let level: Numbers -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         level = try Self.makeNumbers(count: 16)
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 uint i = uint(in.place.x * values.count);
    ///                 return float4(float3(in.numbers[i]), 1);
    ///             }
    ///             """,
    ///             values: ["count": 16])
    ///     }
    ///
    ///     func setup() {
    ///         // 断片と並びは、1 度渡せばフレームを越えて残る
    ///         shader(paint)
    ///         numbers(level)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         // 中身だけを毎フレーム書き換える
    ///         let lit = (frameCount - 1) % 16
    ///         level.set((0..<16).map { $0 == lit ? 1 : 0.15 })
    ///         rect(0, 110, width, 80)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 暗い灰色の帯の中を、白い升が 1 つ、左から右へ 1 升ずつ進み、右端まで行くと左端へ戻る | frames=48 symmetric=y -->
    ///     ![暗い灰色の帯の中を、白い升が 1 つ、左から右へ 1 升ずつ進み、右端まで行くと左端へ戻る](https://i.gyazo.com/31c4fd2742de4e45ab07b43c44b1cf2b.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 並びは**フレームを越える**。一度書けば、書き換えるまで残る。
    // shot: 1 snippet=645dbb37 image=a4f1cbc0ae0fbcc6
    // shot: 2 snippet=ebb45554 image=53b409f886426883
    // shot: 3 snippet=dc59790d image=85daabea8174e2bd
    public func numbers(_ numbers: Numbers) { liveCanvas()?.numbers(numbers) }

    /// 並びを読まない状態へ戻す。
    ///
    /// 戻した後のシェーダが読むのは、渡していないときと同じ 1 個の 0 である。**並びの中身には
    /// 触らない** — もう一度 ``numbers(_:)`` で渡せば、同じ中身が読める。
    ///
    /// 下は、1 個の並び (中身は 0.8) を読むシェーダで四角を 3 つ置き、真ん中の四角の前で戻し、右の
    /// 四角の前で渡し直したもの。真ん中だけが 0 を読んで黒くなる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let level: Numbers -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         level = try Self.makeNumbers(count: 1)
    ///         level.set(0.8, at: 0)
    ///         // 渡していないときに読めるのは 1 個の 0 なので、0 番だけを読む
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 return float4(float3(in.numbers[0]), 1);
    ///             }
    ///             """)
    ///     }
    ///
    ///     func draw() {
    ///         background(89, 97, 115)
    ///         noStroke()
    ///         shader(paint)
    ///         numbers(level)
    ///         rect(30, 90, 100, 120)
    ///         // 読まない状態へ戻す。断片は 1 個の 0 を読む
    ///         resetNumbers()
    ///         rect(150, 90, 100, 120)
    ///         // 渡し直すと、同じ中身が読める
    ///         numbers(level)
    ///         rect(270, 90, 100, 120)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 青みの灰色の下地に四角が 3 つ。左と右は同じ明るい灰色で、真ん中だけが黒い | symmetric=xy -->
    ///     ![青みの灰色の下地に四角が 3 つ。左と右は同じ明るい灰色で、真ん中だけが黒い](https://i.gyazo.com/2134305a6d737d3575fd95f10822e60a.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 戻した状態も**フレームを越える**。下は、シェーダと並びを `setup()` で 1 度だけ渡し、毎フレーム
    /// 中身を書き換えながら、30 フレーム目で 1 度だけ戻したもの。戻した後は、中身を書き換え続けても
    /// 円は黒いままである。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let level: Numbers -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         level = try Self.makeNumbers(count: 1)
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 return float4(float3(in.numbers[0]), 1);
    ///             }
    ///             """)
    ///     }
    ///
    ///     func setup() {
    ///         shader(paint)
    ///         numbers(level)
    ///     }
    ///
    ///     func draw() {
    ///         background(89, 97, 115)
    ///         noStroke()
    ///         // 中身は毎フレーム書き換え続ける
    ///         level.set(0.5 + 0.4 * sin(Float(frameCount) * 0.4), at: 0)
    ///         // 30 フレーム目で 1 度だけ戻す。そのあとのフレームも戻したまま
    ///         if frameCount == 30 { resetNumbers() }
    ///         circle(200, 150, 160)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 青みの灰色の下地の真ん中の円が、明るくなったり暗くなったりを繰り返したあと黒くなり、そのまま黒い | frames=60 symmetric=xy -->
    ///     ![青みの灰色の下地の真ん中の円が、明るくなったり暗くなったりを繰り返したあと黒くなり、そのまま黒い](https://i.gyazo.com/4bacc73b084782bb3db3317f89e0da95.gif)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// - Note: 並びは**フレームを越える**。一度書けば、書き換えるまで残る。
    // shot: 1 snippet=e57d29e6 image=19129257dac0b3f4
    // shot: 2 snippet=2ab26bd0 image=97398fe5bfdd441d
    public func resetNumbers() { liveCanvas()?.resetNumbers() }

    /// 描く前に計算させる (2 次元)。
    ///
    /// シェーダは `uint2 at [[thread_position_in_grid]]` で位置を受け取る。ほかは 1 次元の
    /// ``compute(_:over:reads:writes:)`` と同じ。
    /// 組の大きさだけは違い、2 次元では保証しない (シェーダごとに変わりうる。全部の組で同じ値が読めるのは `[[dispatch_threads_per_threadgroup]]` で、
    /// `[[threads_per_threadgroup]]` は端の組で端数になる)。
    ///
    /// 下は、8 × 6 の升目 (CPU が市松に埋めたもの) を 3 枚用意し、実行された位置の升を白くする計算を、
    /// 基準の 4 × 3 から幅 (`width`) を 8 に、高さ (`height`) を 6 に 1 つずつ動かして呼んだもの。
    /// 白くなるのは、左上から幅 × 高さの升だけである。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let mark: Computation -->
    ///     <!-- example: 文脈 var grids: [Numbers] = [] -->
    ///     <!-- example: 文脈 let paint: Shader -->
    ///     ```swift
    ///     init() throws {
    ///         // 位置は uint2 で届く。8 × 6 の升目の、その位置を白くする
    ///         mark = try Self.makeComputation(
    ///             """
    ///             kernel void mark(device float *grid [[buffer(0)]],
    ///                              uint2 at [[thread_position_in_grid]])
    ///             {
    ///                 grid[at.y * 8 + at.x] = 1.0;
    ///             }
    ///             """,
    ///             name: "mark")
    ///         // 升目は CPU から市松に埋めておく
    ///         for _ in 0..<3 {
    ///             let grid = try Self.makeNumbers(count: 8 * 6)
    ///             grid.set((0..<48).map { ($0 % 8 + $0 / 8) % 2 == 0 ? 0.1 : 0.2 })
    ///             grids.append(grid)
    ///         }
    ///         // 板の左上 (origin) から 14 ずつの升で、並びの値を読む
    ///         paint = try Self.createShader(
    ///             """
    ///             float4 paint(Fragment in, Values values) {
    ///                 uint2 cell = uint2((in.position - values.origin) / 14.0);
    ///                 return float4(float3(in.numbers[cell.y * 8 + cell.x]), 1);
    ///             }
    ///             """,
    ///             values: ["origin": .pair(0, 0)])
    ///     }
    ///
    ///     func draw() {
    ///         // 基準の 4 × 3 から、幅を 8 に、高さを 6 に 1 つずつ動かす
    ///         let sizes = [(4, 3), (8, 3), (4, 6)]
    ///         for (i, size) in sizes.enumerated() {
    ///             compute(mark, over: size.0, by: size.1, writes: [grids[i]])
    ///         }
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         shader(paint)
    ///         for (i, grid) in grids.enumerated() {
    ///             let x = 20 + Float(i) * 125
    ///             paint.set("origin", .pair(x, 108))
    ///             numbers(grid)
    ///             rect(x, 108, 112, 84)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 暗い市松模様の升目の板が 3 枚。どれも左上から白い升が広がり、左の板は 4 × 3 升、真ん中は上半分の 8 × 3 升、右は左半分の 4 × 6 升が白い -->
    ///     ![暗い市松模様の升目の板が 3 枚。どれも左上から白い升が広がり、左の板は 4 × 3 升、真ん中は上半分の 8 × 3 升、右は左半分の 4 × 6 升が白い](https://i.gyazo.com/e31d399076425e181ee642d4dc2f6fe9.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=b953672d image=82e26c8f12bc3bff
    public func compute(
        _ computation: Computation, over width: Int, by height: Int,
        reads: [Numbers] = [], writes: [Numbers] = []
    ) {
        guard let canvas = liveCanvas() else { return }
        canvas.compute(computation, over: width, by: height, reads: reads, writes: writes)
    }

    /// 計算が書いた値を読む。**そのフレームの結果が返る。**
    ///
    /// GPU で集めた値を、音・通信・状態遷移といった CPU 側の仕事へ渡すための経路である。
    ///
    /// 下は、GPU が 12 個の高さを書き、CPU がそれを読んで円を置いたもの。円の位置を決めて
    /// いるのは、読み返した値だけである。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let wave: Computation -->
    ///     <!-- example: 文脈 let heights: Numbers -->
    ///     ```swift
    ///     init() throws {
    ///         // 12 個の高さを GPU で決める
    ///         wave = try Self.makeComputation(
    ///             """
    ///             kernel void wave(device float *heights [[buffer(0)]],
    ///                              uint id [[thread_position_in_grid]])
    ///             {
    ///                 heights[id] = 150.0 + 90.0 * sin(float(id) * 0.55);
    ///             }
    ///             """,
    ///             name: "wave")
    ///         heights = try Self.makeNumbers(count: 12)
    ///     }
    ///
    ///     func draw() {
    ///         compute(wave, over: 12, writes: [heights])
    ///         let ys = read(heights)      // ここで走らせて待つ
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         for (i, y) in ys.enumerated() {
    ///             circle(35 + Float(i) * 30, y, 16)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の小さな円が 12 個、左から右へ間を空けて並び、上下に波打っている -->
    ///     ![橙色の小さな円が 12 個、左から右へ間を空けて並び、上下に波打っている](https://i.gyazo.com/3d909f4f345e4cb24916c0f0eb79a840.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 読むと、そのフレームの続きが止まる
    ///
    /// 呼んだ計算がまだ実行されていなければ、**その場で実行して GPU の完了まで待つ**。
    /// 待っているあいだ、このフレームの続き (残りの図形を置くことも、フラッシュすることも)
    /// は進まない。毎フレーム読むと CPU と GPU が交互に動く形になり、重なって進めなく
    /// なる — **読むのは要るときだけ・まとめて 1 度**にする。
    ///
    /// 呼んだ計算が残っていなければ実行するものは無いが、前のフレームの GPU の仕事が
    /// まだ終わっていなければ、それは待つ。同じフレームで 2 度読んでも、待つのは 1 度きり。
    ///
    /// **書いた値も、読む前に届く。** 数の並びへの書き込みは待たずにキューへ積まれ、フラッシュ
    /// か読み戻しが GPU へ届けるので、書いた直後に読んでも書いた値が返る。
    ///
    /// ## GPU が仕事を打ち切った回
    ///
    /// **この API は投げない** ([ADR-0020] 決定 5)。GPU が計算の仕事を打ち切った回は、落ちずに
    /// **前の値を返しうる** — 打ち切られた計算の結果は並びへ届いていない。読んだ値からは区別が
    /// つかず、警告するのは土台が最初の打ち切りで標準エラーへ 1 度だけ出す 1 行だけである
    /// (``pixels`` の「GPU が仕事を打ち切った回」)。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    ///
    /// ## 別の描画先で呼んだ計算も、読む前に流れる
    ///
    /// 本体とグラフィックスのどちらで呼んだ計算でも、この並びを書くものは、読む前に実行される。
    /// グラフィックスの中から、本体で先に呼んだ計算の結果を読んでもよい。
    ///
    /// ## 保留中の図形には触らない
    ///
    /// 画素の読み戻し (``pixels``) は保留中の図形をフラッシュするが、こちらは計算だけを
    /// 流す。図形を 1 つも置いていないフレームでも読めるし、読んだあとに置いた図形が
    /// 消えることもない。**別の機能を有効にしたときだけ動く形にしない**ため、同期を
    /// ほかの経路の副作用に相乗りさせていない。
    ///
    /// ## 読んだ後にもう一度呼んでよい
    ///
    /// 読んだ時点でバッファは空になる。そのあと呼んだ計算は、いつもどおり描く前に流れる。
    /// 同じ計算が 2 度実行されることはない。
    ///
    /// 下は、CPU から 45 を書いた 1 個の並びに、倍にする計算を呼んでは読んで棒を置く、を 1 つの
    /// フレームで 3 回繰り返したもの。読むたびにそこまでに呼んだ計算の結果が返り、棒は 90・180・360 と
    /// 伸びる。先に置いた棒も、後の読み戻しで消えない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let twice: Computation -->
    ///     <!-- example: 文脈 let span: Numbers -->
    ///     ```swift
    ///     init() throws {
    ///         // 並びの値を倍にする
    ///         twice = try Self.makeComputation(
    ///             """
    ///             kernel void twice(device float *span [[buffer(0)]],
    ///                               uint id [[thread_position_in_grid]])
    ///             {
    ///                 span[id] = span[id] * 2.0;
    ///             }
    ///             """,
    ///             name: "twice")
    ///         span = try Self.makeNumbers(count: 1)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         fill(242, 115, 64)
    ///         span.set(45, at: 0)
    ///         // 頼む → 読む → 棒を置く、を 3 回
    ///         for row in 0..<3 {
    ///             compute(twice, over: 1, writes: [span])
    ///             let length = read(span)[0]
    ///             rect(20, 50 + Float(row) * 80, length, 40)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 左端から右へ伸びる橙色の棒が 3 本。上から下へ、1 本ごとに長さが倍になる -->
    ///     ![左端から右へ伸びる橙色の棒が 3 本。上から下へ、1 本ごとに長さが倍になる](https://i.gyazo.com/f978a9723ffef9401d92f61018cd03d1.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=c60d9c03 image=e31657524ba38f4b
    // shot: 2 snippet=c6bcfd2e image=1b6894c6d94290af
    public func read(_ numbers: Numbers) -> [Float] { liveCanvas(.read(returning: "[]"))?.read(numbers) ?? [] }
}
