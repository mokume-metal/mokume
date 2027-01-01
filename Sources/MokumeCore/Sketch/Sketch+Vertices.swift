// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// 直接呼べる描画のうち、頂点を並べて作る形。
extension SketchPart {
    /// 頂点を並べ始める。``vertex(_:_:)`` で点を置き、``endShape(_:)`` で描く。
    ///
    /// **同じ点の並びが、読み方 (``VertexKind``) で別の絵になる。** 下の 7 枚はどれも
    /// まったく同じ 6 点を渡していて、変えたのは `beginShape` の引数だけである。
    ///
    /// 既定の ``VertexKind/polygon`` は、置いた点を順に結んだ**周をなす 1 つの形**として
    /// 読む。**凹んでいても穴があってもよい**。
    ///
    /// **周が自分と交わる形や、穴が外周を跨ぐ形は、回り数が 0 でない所を塗る**
    /// (nonzero。p5.js・Processing と同じ)。5 点を 1 つ飛ばしに結んだ星は、中の
    /// 五角形まで塗られる。回り数が 2 以上の所も 1 度だけ塗るので、半透明の色でも重なった
    /// 所だけ濃くはならない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noStroke()
    ///     fill(89, 191, 242)
    ///     beginShape(.polygon)
    ///     vertex(50, 60)
    ///     vertex(230, 30)
    ///     vertex(350, 90)
    ///     vertex(340, 250)
    ///     vertex(150, 275)
    ///     vertex(60, 215)
    ///     endShape(.close)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 水色に塗られた、角が 6 つのいびつな面が 1 つ -->
    ///     ![水色に塗られた、角が 6 つのいびつな面が 1 つ](https://i.gyazo.com/63fb3ef26105f03777aa9f0bc145ad74.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ``VertexKind/points`` は 1 点ずつ独立した点として読む。塗りではなく**線の色と
    /// 太さ**で出るので、``noStroke()`` のままだと何も描かれない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     stroke(89, 191, 242)
    ///     strokeWeight(18)
    ///     beginShape(.points)
    ///     vertex(50, 60)
    ///     vertex(230, 30)
    ///     vertex(350, 90)
    ///     vertex(340, 250)
    ///     vertex(150, 275)
    ///     vertex(60, 215)
    ///     endShape()
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 水色の丸い点が 6 つ、輪を描くように散らばっている -->
    ///     ![水色の丸い点が 6 つ、輪を描くように散らばっている](https://i.gyazo.com/ad5fb93aeb137d0795ee6526272bae03.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ``VertexKind/lines`` は 2 点ずつ独立した線として読む。**繋がらない** — 6 点なら
    /// 3 本の線分になり、余った点は捨てられる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     stroke(89, 191, 242)
    ///     strokeWeight(8)
    ///     beginShape(.lines)
    ///     vertex(50, 60)
    ///     vertex(230, 30)
    ///     vertex(350, 90)
    ///     vertex(340, 250)
    ///     vertex(150, 275)
    ///     vertex(60, 215)
    ///     endShape()
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 水色の太い線分が 3 本、互いに繋がらず離れて並んでいる -->
    ///     ![水色の太い線分が 3 本、互いに繋がらず離れて並んでいる](https://i.gyazo.com/0d8706b40332f8735749dc92470d3de2.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ``VertexKind/triangles`` は 3 点ずつ独立した三角形として読む。こちらは塗られる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noStroke()
    ///     fill(89, 191, 242)
    ///     beginShape(.triangles)
    ///     vertex(50, 60)
    ///     vertex(230, 30)
    ///     vertex(350, 90)
    ///     vertex(340, 250)
    ///     vertex(150, 275)
    ///     vertex(60, 215)
    ///     endShape()
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 水色の平たい三角形が 2 つ、上と下に離れて並んでいる -->
    ///     ![水色の平たい三角形が 2 つ、上と下に離れて並んでいる](https://i.gyazo.com/69999dfccc690e125f027cbd19bcdece.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ``VertexKind/triangleStrip`` は**帯**として読む。3 つ目からは直前の 2 点を
    /// 使い回すので、6 点で 4 枚が繋がって出る。**同じ頂点を書き直さなくてよい** —
    /// `.triangles` で同じ絵を出すには 12 点を置くことになる。
    ///
    /// 下では**下地と同じ色の線**を引いて、1 枚ずつの切れ目を見せている。この 6 点は
    /// 輪をなすので、帯は輪の内側を左右に折り返しながら進む。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(89, 191, 242)
    ///     stroke(23, 26, 31)
    ///     strokeWeight(4)
    ///     beginShape(.triangleStrip)
    ///     vertex(50, 60)
    ///     vertex(230, 30)
    ///     vertex(350, 90)
    ///     vertex(340, 250)
    ///     vertex(150, 275)
    ///     vertex(60, 215)
    ///     endShape()
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 水色の三角形が 4 枚、辺を共有しながら左右へ折り返して繋がっている -->
    ///     ![水色の三角形が 4 枚、辺を共有しながら左右へ折り返して繋がっている](https://i.gyazo.com/1bc817ff00ab37403f233e0322c2eabc.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ``VertexKind/triangleFan`` は**扇**として読む。**最初の 1 点がすべての三角形の
    /// 要になる**ので、輪や円盤を要から開いていくときに使う。
    ///
    /// この 6 点は凸なので、**覆う面は ``VertexKind/polygon`` と同じ**になる。違うのは
    /// 中の分け方で、頂点ごとの色や立体の面の向きはそれに従う。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(89, 191, 242)
    ///     stroke(23, 26, 31)
    ///     strokeWeight(4)
    ///     beginShape(.triangleFan)
    ///     vertex(50, 60)
    ///     vertex(230, 30)
    ///     vertex(350, 90)
    ///     vertex(340, 250)
    ///     vertex(150, 275)
    ///     vertex(60, 215)
    ///     endShape()
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 水色の面が、左上の 1 点から放射状に伸びる暗い線で 4 枚に分かれている -->
    ///     ![水色の面が、左上の 1 点から放射状に伸びる暗い線で 4 枚に分かれている](https://i.gyazo.com/ca83092990be11f838a415dabbb83faf.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ``VertexKind/quads`` は 4 点ずつ独立した**四角**として読む。6 点なら 1 枚の四角が出て、
    /// 余りの 2 点は捨てられる。四角を三角形 2 枚に手で割って、6 点を置かなくてよい。
    ///
    /// **線は 4 辺の輪郭だけ**で、対角線は引かれない。下では**下地と同じ色の線**を引いているが、
    /// `.triangleStrip` や `.triangleFan` と違い、**中に切れ目が出ない**。
    ///
    /// 塗りは形に応じて 2 枚に割る。凸なら 1 つ目と 3 つ目を結ぶ対角線で、凹んでいれば凹んだ点から
    /// 引く対角線 (形の内側を通る) で割る。辺が交わる 4 点は `quad()` と同じ砂時計に塗る。
    /// 頂点ごとの色や読み取り位置は、この対角線を境に移る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     fill(89, 191, 242)
    ///     stroke(23, 26, 31)
    ///     strokeWeight(4)
    ///     beginShape(.quads)
    ///     vertex(50, 60)
    ///     vertex(230, 30)
    ///     vertex(350, 90)
    ///     vertex(340, 250)
    ///     vertex(150, 275)
    ///     vertex(60, 215)
    ///     endShape()
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 水色の四角が 1 枚。下地と同じ色の線は縁にだけあり、中に切れ目は無い -->
    ///     ![水色の四角が 1 枚。下地と同じ色の線は縁にだけあり、中に切れ目は無い](https://i.gyazo.com/a4f238478f646a8b53c2b4b0e45bc8df.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 奥行きを持たせる
    ///
    /// 頂点を ``vertex(_:_:_:)`` (奥行きつき) で置くと、その形は**立体**になる。
    /// 立体は奥行きを見て前後が決まり、光を受ける。**同じ API のまま**なので、穴も
    /// 輪郭も頂点ごとの色も平面と同じように効く。
    ///
    /// ```swift
    /// beginShape()
    /// vertex(-40, -40, 0)
    /// vertex(40, -40, 30)
    /// vertex(40, 40, 0)
    /// vertex(-40, 40, 30)
    /// endShape(.close)
    /// ```
    ///
    /// ## 半透明の立体は、奥の面から積む
    ///
    /// 立体は奥行きを書くので、**先に積んだ手前の面があると、後から積んだ奥の面は描かれない**。
    /// 塗りが半透明の閉じた立体では、奥の面が透けて見えるかは**頂点を積んだ順で決まる** (透過を含むテクスチャを
    /// `texture()` で貼ったときや、``blendMode(_:)`` を重ねる以外にしたときも同じ)。奥の面を
    /// 先に積めば奥の面も透けて見え、手前の面を先に積むと、その奥の面は絵に出ない。立体を
    /// 回すと奥と手前が入れ替わるので、同じ頂点の並びでも、形の前に ``rotateY(_:)`` で
    /// `Float.pi` 回しただけで透け方が変わる。
    ///
    /// **奥の面を先に積むのは、書く側の仕事である。** 立体の中の面も、立体どうしも並べ替えは
    /// せず、積んだ順・呼び出した順のまま重なる。組み込みの形 (``box(_:)``・
    /// ``sphere(_:detail:)`` など) は、向きで透け方が変わらないよう形の中で奥の面から
    /// 描かれるが、ここで並べた頂点はそうならない。
    ///
    /// ## 頂点ごとの色
    ///
    /// 頂点を置く前に ``fill(_:)-(Color)`` を変えると、**その頂点からの塗りが変わる** —
    /// 色は頂点の間でなめらかに移る。平面でも立体でも同じように効く。
    /// 線の色は形を閉じるときのものが使われる (頂点ごとには変わらない)。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noStroke()
    ///     beginShape()
    ///     fill(242, 115, 64)
    ///     vertex(200, 40)
    ///     fill(89, 191, 242)
    ///     vertex(350, 250)
    ///     fill(242, 217, 89)
    ///     vertex(60, 230)
    ///     endShape(.close)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙・水色・黄の 3 色が、1 つの三角形の中でなめらかに混ざっている -->
    ///     ![橙・水色・黄の 3 色が、1 つの三角形の中でなめらかに混ざっている](https://i.gyazo.com/07a36bfa15d6403a8885194e9675429f.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 同じ `draw()` の中で閉じる
    ///
    /// **構築中の形はフレームに属する** ([ADR-0021] 決定 4 の追補 (2026-09-27))。開いたら、
    /// 同じ ``Sketch/draw()`` の中で ``endShape(_:)`` まで書く。閉じないままフレームの境目を越えると、
    /// 形は描かれずに捨てられ、注意が 1 度だけ出る。次のフレームの ``vertex(_:_:)`` は形の外に
    /// なるので、前のフレームの形の続きとして積まれることはない。形を閉じないまま
    /// `beginShape()` をもう一度呼んだときも、前の形は描かれずに捨てられ、注意が 1 度だけ出る。
    ///
    /// [ADR-0021]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0021-solid-space-and-frame-assembly.md
    // shot: 1 snippet=445ca5af image=55fb325b04a88f16
    // shot: 2 snippet=c3c942c1 image=f457c2b83ad87326
    // shot: 3 snippet=603b8a4f image=673ed05f2fd48ceb
    // shot: 4 snippet=67509c80 image=142735a6af5d8bee
    // shot: 5 snippet=1ca6f605 image=085e6ddec4c6dc6a
    // shot: 6 snippet=6500dbc8 image=5356dfb04c4f5625
    // shot: 7 snippet=02f0807a image=cfa5a87f0f5d6402
    // shot: 8 snippet=1eefdc11 image=bbfaf101608d7690
    public func beginShape(_ kind: VertexKind = .polygon) { liveCanvas()?.beginShape(kind) }

    /// 頂点を 1 つ置く。
    ///
    /// **置いた順にそのまま結ばれる。** 周は凹んでいてもよく、へこみはへこみのまま塗られる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     beginShape()
    ///     vertex(60, 40)
    ///     vertex(340, 40)
    ///     vertex(340, 130)
    ///     vertex(200, 130)
    ///     vertex(200, 260)
    ///     vertex(60, 260)
    ///     endShape(.close)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 上が横いっぱいに広がり、そこから左半分だけが下へ伸びた橙色の面 -->
    ///     ![上が横いっぱいに広がり、そこから左半分だけが下へ伸びた橙色の面](https://i.gyazo.com/a02ef00e7ebb53a4db6d7c57c30f3d4f.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **順が違えば別の形になる。** 同じ 4 点でも、2 番目と 3 番目を入れ替えると周が
    /// 自分自身と交差する。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noFill()
    ///     stroke(89, 191, 242)
    ///     strokeWeight(5)
    ///     beginShape()
    ///     vertex(80, 60)
    ///     vertex(330, 250)
    ///     vertex(320, 70)
    ///     vertex(70, 240)
    ///     endShape(.close)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 水色の線が中央で交差し、左右に縦の辺を持つ蝶ネクタイのような形になっている -->
    ///     ![水色の線が中央で交差し、左右に縦の辺を持つ蝶ネクタイのような形になっている](https://i.gyazo.com/fe2fcaeebeda681b285c12751bf2a602.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=c25c6dcf image=fc9c6a7213abeb8f
    // shot: 2 snippet=be9944e2 image=a959cd421a6c9c86
    public func vertex(_ x: some ScalarConvertible, _ y: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (x, y) = (x.asFloat, y.asFloat)
        canvas.vertex(x, y)
    }

    /// 奥行きを持つ頂点を 1 つ置く。**この形は立体になる。**
    ///
    /// 1 つでもこの形で置けば、その形は最後まで立体として扱われる — 途中で
    /// ``vertex(_:_:)`` を混ぜてもよく、そちらは奥行き 0 の頂点になる。
    ///
    /// **立体は光を受け、平面は受けない。** 下は同じ三角形を ``lights()`` の下で 3 つ置いたもの。
    /// 左は ``vertex(_:_:)`` だけで置いた平面で、光を受けずに塗りの色のまま出る。中央は奥行きつきの
    /// 頂点だけで置いた立体で、光を受けるので左より少し暗く出る。右は 2 点を ``vertex(_:_:)``・
    /// 1 点を奥行きつきで置いたもので、混ぜても中央と同じ立体になる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///
    ///     beginShape()            // 平面
    ///     vertex(30, 210)
    ///     vertex(110, 210)
    ///     vertex(85, 90)
    ///     endShape(.close)
    ///
    ///     beginShape()            // 立体
    ///     vertex(160, 210, 0)
    ///     vertex(240, 210, 0)
    ///     vertex(215, 90, 0)
    ///     endShape(.close)
    ///
    ///     beginShape()            // 1 点だけ奥行きつき
    ///     vertex(290, 210)
    ///     vertex(370, 210)
    ///     vertex(345, 90, 0)
    ///     endShape(.close)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ形の橙の三角形が 3 つ。左は塗りの色のままの橙で、中央と右は光を受けて左より少し暗く、この 2 つは同じ明るさ -->
    ///     ![同じ形の橙の三角形が 3 つ。左は塗りの色のままの橙で、中央と右は光を受けて左より少し暗く、この 2 つは同じ明るさ](https://i.gyazo.com/76a082d576eee283a9f6ed4952d5ac5a.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **奥行きは手前が正で、視点は動かない。** 同じ (`x`, `y`) でも `z` が大きいほど手前に
    /// 来て大きく写り、`z` が 0 なら平面と同じ位置・大きさで出る。下は同じ 3 点を、`z` を
    /// 0・100・200 と変えて 3 度置いた輪郭である。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noFill()
    ///     strokeWeight(3)
    ///     translate(200, 150)         // 視点が見ている面の中心を原点にする
    ///     for z in [Float(0), 100, 200] {
    ///         stroke(89 + z * 0.6, 191, 242 - z * 0.6)
    ///         beginShape()
    ///         vertex(-25, 20, z)
    ///         vertex(25, 20, z)
    ///         vertex(10, -30, z)
    ///         endShape(.close)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 面の中心に、同じ形の三角形の輪郭が 3 つ入れ子になっている。内側ほど水色で小さく、外側ほど黄色に寄って大きい -->
    ///     ![面の中心に、同じ形の三角形の輪郭が 3 つ入れ子になっている。内側ほど水色で小さく、外側ほど黄色に寄って大きい](https://i.gyazo.com/b477c4ceca564f9ce2de10ef8ed0a345.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=b771c802 image=edbd3f4f6c407ba9
    // shot: 2 snippet=06bac7b6 image=561b70f9d6f7de15
    public func vertex(_ x: some ScalarConvertible, _ y: some ScalarConvertible, _ z: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (x, y, z) = (x.asFloat, y.asFloat, z.asFloat)
        canvas.vertex(x, y, z)
    }

    /// 読み取り位置つきで頂点を 1 つ置く。
    ///
    /// `u`・`v` は、``texture(_:)-(Image)`` で画像を束ねていれば**その画像の画素**で書く
    /// (``image(_:_:_:_:_:_:_:_:_:)-(Image,_,_,_,_,_,_,_,_)`` の切り出しと同じ単位)。
    /// テクスチャの画素数で割られて、テクスチャのどこを読むかになる。**グラフィックスを貼ったときは、グラフィックスの座標の大きさ**
    /// (``createGraphics(_:_:)`` に渡した幅と高さ) で読む — 書き出しの倍率 (`mokume render --scale`) の下でグラフィックスの画素が
    /// 増えても、同じ数を書けば同じ所を読む。
    ///
    /// **画像を束ねていなければ、書いた値が割られずにそのままシェーダの `in.uv` へ届く。**
    /// 形自身の座標 (帯の端から端・左から右、など) をシェーダへ渡す手段で、曲げた帯の上に
    /// 模様を留めたいときに使う。組み込みの塗りは色を変えないので、シェーダを付けなければ
    /// 絵は書かないときと同じである。**1 点も書かなくても、シェーダを当てていれば形の囲みの箱の 0…1 が
    /// `in.uv` へ届く** (組み込みの図形と同じ)。書くのは、箱とは違う位置を渡したいときである。
    ///
    /// **`u`・`v` の終わりが、貼る範囲の広さを決める。** 起点 (0, 0) はテクスチャの左上で、終わりを
    /// テクスチャの幅・高さにすればテクスチャの全体が、小さくすれば左上の狭い範囲だけが、同じ大きさの四角へ
    /// 引き伸ばされて出る。下は 20 画素の市松を並べた 120 画素四方のテクスチャ (左上の 1 マスだけ橙) を、
    /// 終わりを 120・60・30 の 3 通りで貼ったもの。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let checks: Canvas -->
    ///     ```swift
    ///     init() throws {
    ///         checks = try Self.createGraphics(120, 120)
    ///         checks.beginDraw()
    ///         checks.background(51, 71, 102)
    ///         checks.noStroke()
    ///         checks.fill(89, 191, 242)
    ///         for row in 0..<6 {
    ///             for column in 0..<6 where (row + column) % 2 == 0 {
    ///                 checks.rect(Float(column) * 20, Float(row) * 20, 20, 20)
    ///             }
    ///         }
    ///         checks.fill(242, 115, 64)
    ///         checks.rect(0, 0, 20, 20)
    ///         checks.endDraw()
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         texture(checks)
    ///         for (i, end) in [Float(120), 60, 30].enumerated() {
    ///             let x = 20 + Float(i) * 125
    ///             beginShape()
    ///             vertex(x, 80, 0, 0)                 // 絵の左上を、四角の左上へ
    ///             vertex(x + 110, 80, end, 0)
    ///             vertex(x + 110, 190, end, end)
    ///             vertex(x, 190, 0, end)
    ///             endShape(.close)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ大きさの四角が 3 つ。左は 6×6 の細かい市松、中央は 3×3、右は 1 マスと少しまで大きくなり、どれも左上の角が橙 -->
    ///     ![同じ大きさの四角が 3 つ。左は 6×6 の細かい市松、中央は 3×3、右は 1 マスと少しまで大きくなり、どれも左上の角が橙](https://i.gyazo.com/868c181847b4ae2e43491c88f1da0b18.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// <!-- example: 文脈 let stripes: Shader -->
    /// <!-- example: 文脈 init() throws { stripes = try Self.createShader("float4 paint(Fragment in, Values values) { return float4(in.color.rgb * step(0.5, fract(in.uv.x * 8.0)), in.color.a); }") } -->
    /// ```swift
    /// shader(stripes)                 // 断片は in.uv だけを見て縞を決める
    /// beginShape(.triangleStrip)
    /// for i in 0...10 {
    ///     let t = Float(i) / 10       // 帯の端から端を 0…1 で書く
    ///     let x = 40 + t * 400
    ///     let y = 120 + sin(t * 6) * 30
    ///     vertex(x, y - 20, t, 0)
    ///     vertex(x, y + 20, t, 1)
    /// }
    /// endShape()
    /// resetShader()
    /// ```
    // shot: 1 snippet=f79aec81 image=e629280198473791
    public func vertex(_ x: some ScalarConvertible, _ y: some ScalarConvertible, _ u: some ScalarConvertible, _ v: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (x, y, u, v) = (x.asFloat, y.asFloat, u.asFloat, v.asFloat)
        canvas.vertex(x, y, u, v)
    }

    /// 奥行きと読み取り位置を持つ頂点を 1 つ置く。**この形は立体になる。**
    ///
    /// 単位は ``vertex(_:_:_:_:)`` と同じ — 画像を束ねていればその画像の画素 (グラフィックスなら、その座標の大きさ)、
    /// 束ねていなければ割られずにそのままシェーダの `in.uv` へ届く。
    ///
    /// **書かなかった頂点は、形の囲みの箱から求まる** — 横と縦の広がりを 0…1 に対応させる。
    /// 一部にだけ書いた形では、書いた頂点だけがそのとおりに、残りが囲みの箱から
    /// 決まるので、混ぜて書くとテクスチャが捻れる。書くなら全部に書く。
    ///
    /// 下は、片側を手前へ倒した四角にテクスチャを貼ったもの。書いた `u`・`v` の終わりはどちらも 60 で、
    /// テクスチャの左上 3×3 マスを貼る。左は 4 つの頂点すべてに奥行きと読み取り位置を書いたので、3×3 の
    /// 市松が揃って貼られる。右は右上の 1 つだけ奥行きしか書かず、そこだけ `u`・`v` が囲みの箱から
    /// 決まる — 右上の角がテクスチャの全体 (6×6 マス) の端を読むので、テクスチャが引き伸ばされて捻れる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 let checks: Canvas -->
    ///     ```swift
    ///     init() throws {
    ///         checks = try Self.createGraphics(120, 120)
    ///         checks.beginDraw()
    ///         checks.background(51, 71, 102)
    ///         checks.noStroke()
    ///         checks.fill(89, 191, 242)
    ///         for row in 0..<6 {
    ///             for column in 0..<6 where (row + column) % 2 == 0 {
    ///                 checks.rect(Float(column) * 20, Float(row) * 20, 20, 20)
    ///             }
    ///         }
    ///         checks.fill(242, 115, 64)
    ///         checks.rect(0, 0, 20, 20)
    ///         checks.endDraw()
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         noStroke()
    ///         texture(checks)
    ///
    ///         // 左: 4 つとも奥行きと読み取り位置を書く。右の辺が手前
    ///         beginShape()
    ///         vertex(30, 60, 0, 0, 0)
    ///         vertex(170, 60, 80, 60, 0)
    ///         vertex(170, 240, 80, 60, 60)
    ///         vertex(30, 240, 0, 0, 60)
    ///         endShape(.close)
    ///
    ///         // 右: 3 つは同じ。残る 1 つ (右上) は読み取り位置を書かない
    ///         beginShape()
    ///         vertex(230, 60, 80, 0, 0)
    ///         vertex(370, 60, 0)
    ///         vertex(370, 240, 0, 60, 60)
    ///         vertex(230, 240, 80, 0, 60)
    ///         endShape(.close)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 手前へ倒した四角が左右に 1 つずつ。左は 3×3 の市松が揃って貼られ、右は右上の角へ向かって絵が引き伸ばされ、市松が捻れている -->
    ///     ![手前へ倒した四角が左右に 1 つずつ。左は 3×3 の市松が揃って貼られ、右は右上の角へ向かって絵が引き伸ばされ、市松が捻れている](https://i.gyazo.com/8abbbf8519c503d9ee7da4df0a1d0022.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=9ba221f1 image=0b3b0c606a32aac9
    public func vertex(_ x: some ScalarConvertible, _ y: some ScalarConvertible, _ z: some ScalarConvertible, _ u: some ScalarConvertible, _ v: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (x, y, z, u, v) = (x.asFloat, y.asFloat, z.asFloat, u.asFloat, v.asFloat)
        canvas.vertex(x, y, z, u, v)
    }

    /// これから置く頂点の面の向きを決める。
    ///
    /// 面の向きは、光がどれだけ当たるかを決めるもの。**書き換えるまで続き、
    /// ``beginShape(_:)`` で未指定へ戻る。**
    ///
    /// **``beginShape(_:)`` の後で書く。** 形の外で書いた向きは次の形へ持ち越されない
    /// ので、注意を出して捨てる。
    ///
    /// 下は、同じ三角形を ``lights()`` の下で 4 つ並べたもの。左から 3 つは `normal(0, 0, 1)`
    /// (画面の側を向く)・`normal(1, 0, 0)` (右を向く)・`normal(0, 0, -1)` (画面から離れる側を
    /// 向く) で、右端は向きを書いていない。**向きが光から背くほど暗くなり**、離れる側を向いた
    /// 3 つ目は底上げの光だけになる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     for i in 0..<4 {
    ///         let x = 52 + Float(i) * 99
    ///         beginShape(.triangles)
    ///         switch i {
    ///         case 0: normal(0, 0, 1)         // ここから置く頂点は、画面の側を向く
    ///         case 1: normal(1, 0, 0)
    ///         case 2: normal(0, 0, -1)
    ///         default: break                  // 書かなければ形から求まる
    ///         }
    ///         vertex(x - 40, 210, 0)
    ///         vertex(x + 40, 210, 0)
    ///         vertex(x + 15, 90, 0)
    ///         endShape()
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙の三角形が 4 つ並んでいる。左端がいちばん明るく、2 つ目は少し暗く、3 つ目はずっと暗い。右端は左端と同じ明るさに戻っている -->
    ///     ![橙の三角形が 4 つ並んでいる。左端がいちばん明るく、2 つ目は少し暗く、3 つ目はずっと暗い。右端は左端と同じ明るさに戻っている](https://i.gyazo.com/ace30237eb4d7a03b68511b921a69bde.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **書かなければ、形から求まる。** 頂点が属する三角形の向きを寄せ集めるので、
    /// 帯状に並べても扇状に並べても、置いた頂点すべてに向きが付く。書く必要が
    /// あるのは、隣り合う面をなめらかに繋ぎたいときや、形とは違う向きを与えたいとき。
    /// 上の右端は、直前の `normal(0, 0, -1)` を引き継がずに (``beginShape(_:)`` で未指定へ
    /// 戻る) 平らな三角形から向きが求まり、`normal(0, 0, 1)` と同じ明るさで出ている。
    ///
    /// 面は**どちらの側から見ても光を受ける**ので、向きの符号 (頂点を並べる向き) で
    /// 絵が真っ黒になることはない。下は同じ三角形を、左は反時計回り・右は時計回りに並べたもの
    /// (どちらも向きは書かない)。2 つは同じ明るさで出る。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     lights()
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///
    ///     beginShape()
    ///     vertex(60, 220, 0)
    ///     vertex(170, 220, 0)
    ///     vertex(120, 80, 0)
    ///     endShape(.close)
    ///
    ///     beginShape()            // 同じ三角形を、逆の順に並べる
    ///     vertex(230, 220, 0)
    ///     vertex(290, 80, 0)
    ///     vertex(340, 220, 0)
    ///     endShape(.close)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じ形の橙の三角形が左右に 1 つずつ。頂点を逆の順に並べているが、どちらも同じ明るさで塗られている -->
    ///     ![同じ形の橙の三角形が左右に 1 つずつ。頂点を逆の順に並べているが、どちらも同じ明るさで塗られている](https://i.gyazo.com/5dda101495d22fdafdb3098d2b910d62.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 数でない値・無限の値・長さ 0 の向きは向きにならないので、注意を出して「書かれて
    /// いない」状態にする。その後に置く頂点の向きは、書き直すまで形から求まる。
    // shot: 1 snippet=dce63edf image=c29c6d2c69ed6c54
    // shot: 2 snippet=1de4b1da image=07251d7f29a402ff
    public func normal(_ x: some ScalarConvertible, _ y: some ScalarConvertible, _ z: some ScalarConvertible) {
        guard let canvas = liveCanvas() else { return }
        let (x, y, z) = (x.asFloat, y.asFloat, z.asFloat)
        canvas.normal(x, y, z)
    }

    /// 穴を並べ始める。
    ///
    /// ``beginShape(_:)`` と ``endShape(_:)`` の間で開き、``endContour()`` で閉じる。
    /// 挟んだ頂点は外周ではなく**穴**になる。
    ///
    /// 穴を開いたままもう一度呼ぶと、開いていた穴を ``endShape(_:)`` と同じ規則で閉じて
    /// から次の穴を始める。閉じ忘れても、置いた穴は捨てられない。
    ///
    /// **穴の頂点は外周と逆回りに並べる。** 下の例では外周が時計回り、穴が反時計回り。
    /// 外周と同じ向きに並べると、そこは回り数 2 の所になって穴にならずに塗られる
    /// (半透明の色でも、外周の中と同じ濃さで 1 度だけ塗られる)。
    ///
    /// **穴は、頂点の座標が原点から 1e5 (10 万) 離れるところまで正しく抜ける。** 1e6 まで
    /// 離れると、穴の向きや位置を読み違えて塗りが欠けたり重なったりすることがある。保証の外なので、
    /// 大きな座標の地図などは ``translate(_:_:)`` で原点の近くへ寄せてから頂点を置く。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noStroke()
    ///     fill(89, 191, 242)
    ///     beginShape()
    ///     vertex(60, 50)
    ///     vertex(340, 40)
    ///     vertex(300, 265)
    ///     vertex(90, 240)
    ///     beginContour()
    ///     vertex(140, 200)
    ///     vertex(255, 195)
    ///     vertex(210, 110)
    ///     endContour()
    ///     endShape(.close)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 水色のいびつな四角形の中央に、三角形の穴が 1 つ開いている -->
    ///     ![水色のいびつな四角形の中央に、三角形の穴が 1 つ開いている](https://i.gyazo.com/8a35da2c2f4028a5c4d1e89019365f00.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=aefc2c81 image=588189b2c77d3186
    public func beginContour() { liveCanvas()?.beginContour() }

    /// 穴を並べ終える。
    ///
    /// **閉じてからもう一度 ``beginContour()`` を開けば、穴はいくつでも空けられる。**
    /// 頂点が 3 つに満たない穴は捨てられる (面にならないため)。閉じ忘れても
    /// ``endShape(_:)`` が閉じる。穴を開いていないのに呼ぶと、注意を出して何もしない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noStroke()
    ///     fill(242, 217, 89)
    ///     beginShape()
    ///     vertex(50, 45)
    ///     vertex(350, 60)
    ///     vertex(330, 265)
    ///     vertex(70, 250)
    ///     beginContour()
    ///     vertex(110, 190)
    ///     vertex(180, 185)
    ///     vertex(150, 110)
    ///     endContour()
    ///     beginContour()
    ///     vertex(230, 210)
    ///     vertex(300, 200)
    ///     vertex(265, 120)
    ///     endContour()
    ///     endShape(.close)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 黄色い面に、三角形の穴が 2 つ横に並んで開いている -->
    ///     ![黄色い面に、三角形の穴が 2 つ横に並んで開いている](https://i.gyazo.com/4427c3e75020d464f50d80980b4af7ad.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    // shot: 1 snippet=eac40026 image=e8145940d145bbb8
    public func endContour() { liveCanvas()?.endContour() }

    /// 並べ終えて描く。
    ///
    /// 既定の ``ShapeEnd/open`` は、最後の点から最初の点へ戻らない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noFill()
    ///     stroke(242, 115, 64)
    ///     strokeWeight(5)
    ///     beginShape()
    ///     vertex(70, 240)
    ///     vertex(120, 70)
    ///     vertex(230, 150)
    ///     vertex(300, 60)
    ///     vertex(345, 245)
    ///     endShape()
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の折れ線が 4 本つながってジグザグに走り、両端は結ばれていない -->
    ///     ![橙色の折れ線が 4 本つながってジグザグに走り、両端は結ばれていない](https://i.gyazo.com/5a40a3a0b075ccf0ae67e665025bff03.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ``ShapeEnd/close`` を渡すと戻る。**変わるのは線だけである** — 塗りは並べた点で
    /// 決まるので、どちらで閉じても同じ面が塗られる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noFill()
    ///     stroke(89, 191, 242)
    ///     strokeWeight(5)
    ///     beginShape()
    ///     vertex(70, 240)
    ///     vertex(120, 70)
    ///     vertex(230, 150)
    ///     vertex(300, 60)
    ///     vertex(345, 245)
    ///     endShape(.close)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 同じジグザグの両端が 1 本の辺で結ばれ、閉じた形になっている -->
    ///     ![同じジグザグの両端が 1 本の辺で結ばれ、閉じた形になっている](https://i.gyazo.com/cad738c697df0a9c8ca7a24ae9b95080.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ``beginShape(_:)`` で始めた形が無いまま呼ぶと (書き忘れ・二重呼び)、注意を出して
    /// 何もしない。**前のフレームで開いた形も、ここでは閉じられない** — 閉じないままフレームの
    /// 境目を越えた形は、そこで捨てられている。形は同じ ``Sketch/draw()`` の中で開いて閉じる。
    // shot: 1 snippet=ba1ee5bb image=762565e0277d4443
    // shot: 2 snippet=35422e2c image=9f58eadf6a10e243
    public func endShape(_ end: ShapeEnd = .open) { liveCanvas()?.endShape(end) }

    /// 置いた頂点を 1 つ、番号で選ぶ。
    ///
    /// **番号を 1 つでも書いたら、形は「置いた順」ではなく「番号の順」に読まれる。**
    /// 読み方 (``beginShape(_:)`` に渡す種類) はそのまま効く — `.triangles` なら番号を
    /// 3 つずつ、`.polygon` なら番号の順に周をなす、というように。番号は ``vertex(_:_:)``
    /// を呼んだ順に 0 から数える。
    ///
    /// **同じ点を何度でも指せる。** 隣り合う面が角を共有する形は、共有する点を 1 度だけ
    /// 置いて、面ごとに番号で指す。下の四角は 4 点で 2 枚の三角形を張っている —
    /// 番号が無ければ 6 つ置くことになる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noStroke()
    ///     fill(242, 115, 64)
    ///     beginShape(.triangles)
    ///     vertex(60, 60)      // 0
    ///     vertex(340, 60)     // 1
    ///     vertex(340, 240)    // 2
    ///     vertex(60, 240)     // 3
    ///     index(0); index(1); index(2)
    ///     index(0); index(2); index(3)
    ///     endShape()
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙色の長方形が 1 つ。4 点から 2 枚の三角形を張ったもので、継ぎ目は見えない | symmetric=xy -->
    ///     ![橙色の長方形が 1 つ。4 点から 2 枚の三角形を張ったもので、継ぎ目は見えない](https://i.gyazo.com/dbcb0a962886fdc9fb47c8a0d28740b1.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// **置いた点を全部使わなくてよい。** 番号は選ぶ手段でもあるので、同じ点の並びから
    /// 一部だけを読む形も書ける。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     ```swift
    ///     background(23, 26, 31)
    ///     noFill()
    ///     stroke(89, 191, 242)
    ///     strokeWeight(5)
    ///     beginShape()
    ///     vertex(200, 40)
    ///     vertex(340, 140)
    ///     vertex(290, 250)
    ///     vertex(110, 250)
    ///     vertex(60, 140)
    ///     index(0); index(2); index(4)
    ///     endShape(.close)
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 五角形の頂点のうち 1 つおきの 3 点を結んだ、水色の三角形 -->
    ///     ![五角形の頂点のうち 1 つおきの 3 点を結んだ、水色の三角形](https://i.gyazo.com/52593238e5bce4c6cfac0b066479a805.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ## 立体では、指した点そのものが共有される
    ///
    /// 奥行きを持つ形では、番号で共有した点は **GPU へも 1 度しか渡らない**。外で作った
    /// モデル (glTF・OBJ) は面と点を別々に持つのが普通なので、読み込んだ番号をそのまま
    /// 渡せば、点を面の数だけ書き出さずに済む。
    ///
    /// そのぶん、**1 つの点は 1 つの向き・1 つの読み取り位置しか持てない**。立方体の角の
    /// ように、同じ位置でも面ごとに違う向きが要るところは共有できないので、点を分けて
    /// 置く (外のモデルも同じ制約なので、読んだ番号はたいていそのまま使える)。
    ///
    /// ## 気をつけること
    ///
    /// - **指せるのは ``vertex(_:_:)`` で置いた点だけ。** ``beginContour()`` で置いた穴の
    ///   点は指せない — 穴は周とは別に数えられる
    /// - **置いていない番号を含む面は描かれない。** 1 つだけ削除すると `.triangles` の
    ///   3 つ組の区切りがずれて、それ以降の面が全部別の点を指すので、面ごと削除する
    /// - ``bezierVertex(_:_:_:_:_:_:)`` や ``curveVertex(_:_:)`` は ``curveDetail(_:)``
    ///   の数 (範囲 1…1024 へ丸めた後の数) だけ点を増やすので、**曲線と番号を混ぜると番号が
    ///   予測できない**
    // shot: 1 snippet=e91a5672 image=fdf865a15517715d
    // shot: 2 snippet=06887da2 image=b21bd2a980df27af
    public func index(_ number: Int) { liveCanvas()?.index(number) }
}
