// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

// SVG を読んで、保持した形にする。**説明文の正本はこちら** ([ADR-0020] 決定 4)。
//
// 読み解きは ``SVGFile``、形にするのは面 (``Canvas``) の記録で、どちらも公開しない。
//
// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
extension SketchPart {
    /// SVG のファイルを読み、保持した形 (``Shape``) にする。読み終わるまで返らない。
    ///
    /// <!-- example: 文脈 var logo: Shape? -->
    /// ```swift
    /// func setup() throws {
    ///     logo = try loadShape("assets/logo.svg")
    /// }
    ///
    /// func draw() {
    ///     background(23, 26, 31)
    ///     guard let logo else { return }
    ///     shape(logo, 40, 40)
    ///     push {
    ///         translate(200, 40)
    ///         scale(3, 3)
    ///         shape(logo)
    ///     }
    ///     shape(logo, at: [Placement(x: 40, y: 220, fill: color(255, 140, 60))])
    /// }
    /// ```
    ///
    /// Illustrator や Figma で描いたロゴや図案を、**画素ではなく形として**読む。画像に焼いて
    /// ``loadImage(_:)`` で貼ると、拡大すれば粗くなり、色も変えられない。読んだ形は
    /// ``createShape(_:)`` で構築した形と同じもので、同じ API で置く。
    ///
    /// - **位置**: ``shape(_:_:_:)-(Shape,_,_)`` に渡した位置が、SVG の原点 (`viewBox` の左上) になる
    /// - **大きさ**: SVG の 1 単位 (`px`) が 1 画素。`width` / `height` と `viewBox` が
    ///   書いてあれば、その大きさに合わせた形になる (ルートの `width` / `height` は属性でも CSS の
    ///   `style` 属性・`<style>` でも書け、重なれば CSS が勝つ。`auto` は書いていないのと同じで、
    ///   読めない値は書いていないものとして読み、捨てたものとして通知する。0 は何も描かず、負の値も何も描かないうえに
    ///   捨てたものとして通知する)。片方だけなら、もう片方は `viewBox` の
    ///   縦横比から決まる (片方を長さで書いた SVG は、ブラウザで開いたときと同じ大きさになる。
    ///   ルートの割合 `50%` は `viewBox` の大きさに対して読む)。変えるには ``scale(_:_:)`` か
    ///   ``Placement/scale``。**拡大しても滑らかに出る** — 矩形・円・楕円は距離関数で描き、
    ///   曲線は 20 倍に拡大しても折れ目が見えない細かさで分割する
    /// - **色**: SVG に書いた塗りと線の色が形に焼き付く (``createShape(_:)`` と同じ)。
    ///   置く前の ``fill(_:)-(Color)`` も ``fill(_:)-(Gradient)`` も効かない (読んだ SVG は
    ///   記録した塗りで出る)。配置ごとに変えるなら ``Placement/fill`` で
    ///   **色を掛ける**。色を丸ごと差し替えたいなら、白で描いた SVG を読んで掛ける色を渡す —
    ///   白に掛けた色はそのまま出る。SVG に書いた `<linearGradient>`・`<radialGradient>` で塗った
    ///   要素は、その勾配で出る ([#3031]。読む範囲は下の「読むもの」)
    ///
    /// 下の 4 枚は、例がその場で書き出した SVG — 80×50 の `viewBox` に、橙の正方形と水色の円を
    /// 1 つずつ描いたもの — を読んで置いたもので、1 枚ごとに SVG の中身か置き方を 1 か所だけ
    /// 変えてある。このリポジトリは SVG のファイルを持たないので、読む先は例が自分で作っている。
    ///
    /// まず等倍で 2 か所に置く。白い点が、``shape(_:_:_:)-(Shape,_,_)`` に渡した位置である。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var mark: Shape? -->
    ///     ```swift
    ///     import Foundation
    ///
    ///     func setup() throws {
    ///         let svg = """
    ///             <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 80 50">
    ///               <rect x="0" y="0" width="50" height="50" fill="#f27340"/>
    ///               <circle cx="65" cy="15" r="15" fill="#59c2e6"/>
    ///             </svg>
    ///             """
    ///         let path = NSTemporaryDirectory() + "mark.svg"
    ///         try svg.write(toFile: path, atomically: true, encoding: .utf8)
    ///         mark = try loadShape(path)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         guard let mark else { return }
    ///         shape(mark, 40, 40)
    ///         shape(mark, 220, 150)
    ///         noStroke()
    ///         fill(242, 242, 242)
    ///         circle(40, 40, 8)
    ///         circle(220, 150, 8)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 橙の正方形と水色の円の図案が、等倍で 2 か所に置かれている。どちらも白い点 (置いた位置) が図案の左上の角に来る -->
    ///     ![橙の正方形と水色の円の図案が、等倍で 2 か所に置かれている。どちらも白い点 (置いた位置) が図案の左上の角に来る](https://i.gyazo.com/d19553e685d6b212c30523284316e642.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// SVG の `width` と `height` を `viewBox` の 2 倍にすると、同じ図案が 2 倍の大きさで置かれる。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var mark: Shape? -->
    ///     ```swift
    ///     import Foundation
    ///
    ///     func setup() throws {
    ///         let svg = """
    ///             <svg xmlns="http://www.w3.org/2000/svg" width="160" height="100" viewBox="0 0 80 50">
    ///               <rect x="0" y="0" width="50" height="50" fill="#f27340"/>
    ///               <circle cx="65" cy="15" r="15" fill="#59c2e6"/>
    ///             </svg>
    ///             """
    ///         let path = NSTemporaryDirectory() + "mark-160x100.svg"
    ///         try svg.write(toFile: path, atomically: true, encoding: .utf8)
    ///         mark = try loadShape(path)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         guard let mark else { return }
    ///         shape(mark, 40, 40)
    ///         noStroke()
    ///         fill(242, 242, 242)
    ///         circle(40, 40, 8)
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: width と height を viewBox の 2 倍にした SVG は、同じ図案が縦横 2 倍で置かれる。白い点 (置いた位置) は左上の角のまま -->
    ///     ![width と height を viewBox の 2 倍にした SVG は、同じ図案が縦横 2 倍で置かれる。白い点 (置いた位置) は左上の角のまま](https://i.gyazo.com/5290a86233ae8cfc2c7dbc5e806894af.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// ``scale(_:_:)`` で 3 倍にしても、縁は粗くならない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var mark: Shape? -->
    ///     ```swift
    ///     import Foundation
    ///
    ///     func setup() throws {
    ///         let svg = """
    ///             <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 80 50">
    ///               <rect x="0" y="0" width="50" height="50" fill="#f27340"/>
    ///               <circle cx="65" cy="15" r="15" fill="#59c2e6"/>
    ///             </svg>
    ///             """
    ///         let path = NSTemporaryDirectory() + "mark.svg"
    ///         try svg.write(toFile: path, atomically: true, encoding: .utf8)
    ///         mark = try loadShape(path)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         guard let mark else { return }
    ///         push {
    ///             translate(40, 40)
    ///             scale(3, 3)
    ///             shape(mark)
    ///         }
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: scale(3, 3) で 3 倍に置いた図案。円の縁は、同じ大きさで circle() を描いたときと同じく滑らか -->
    ///     ![scale(3, 3) で 3 倍に置いた図案。円の縁は、同じ大きさで circle() を描いたときと同じく滑らか](https://i.gyazo.com/fccc62c786bae8b3f4e12b38119134a6.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 白で描いた SVG なら、配置ごとに色を渡して染められる。置く前の ``fill(_:)-(Color)`` や ``fill(_:)-(Gradient)`` は効かない。
    ///
    /// @Row {
    ///   @Column(size: 3) {
    ///     <!-- example: 文脈 var mark: Shape? -->
    ///     ```swift
    ///     import Foundation
    ///
    ///     func setup() throws {
    ///         let svg = """
    ///             <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 80 50">
    ///               <rect x="0" y="0" width="50" height="50" fill="white"/>
    ///               <circle cx="65" cy="15" r="15" fill="white"/>
    ///             </svg>
    ///             """
    ///         let path = NSTemporaryDirectory() + "mark-white.svg"
    ///         try svg.write(toFile: path, atomically: true, encoding: .utf8)
    ///         mark = try loadShape(path)
    ///     }
    ///
    ///     func draw() {
    ///         background(23, 26, 31)
    ///         guard let mark else { return }
    ///         fill(242, 115, 64)              // 置く側の塗り。図案の色には効かない
    ///         shape(mark, at: [Placement(x: 40, y: 100, scale: 2)])
    ///         shape(mark, at: [Placement(x: 220, y: 100, scale: 2, fill: color(242, 115, 64))])
    ///     }
    ///     ```
    ///   }
    ///   @Column {
    ///     <!-- shot: 白で描いた図案が 2 つ。左は置く前に fill で橙を選んでも白のまま、右は置くときに橙を渡したので、正方形も円も橙に染まる -->
    ///     ![白で描いた図案が 2 つ。左は置く前に fill で橙を選んでも白のまま、右は置くときに橙を渡したので、正方形も円も橙に染まる](https://i.gyazo.com/6ece90babe0ee924a5c088f934b49fd4.png)
    ///     <!-- /shot -->
    ///   }
    /// }
    ///
    /// 呼んだときの描き方 (``fill(_:)-(Color)``・``blendMode(_:)``・``shader(_:)``・``texture(_:)-(Image)`` など)
    /// には左右されない。同じファイルからは、いつ読んでも同じ形ができる。
    ///
    /// ## 読むもの
    ///
    /// - 形: `path` (`d` の命令すべて — 相対の座標・省略した書き方・弧を含む)・`rect`
    ///   (角丸を含む)・`circle`・`ellipse`・`line`・`polyline`・`polygon`。形の寸法の負の値は SVG 2
    ///   では無効で、`rect` の `width` / `height` と `circle` の `r` が負なら何も描かず、`rect` の
    ///   `rx` / `ry` と `ellipse` の `rx` / `ry` が負なら書いていないものとして読む (もう片方があればその値になる)。
    ///   どれも、捨てたものとして通知する
    /// - 入れ物: `g`・`a`・入れ子の `svg`・`switch` (拡張を求めない最初の子)。`transform`
    ///   (`matrix` / `translate` / `scale` / `rotate` / `skewX` / `skewY`)・`viewBox`・
    ///   `preserveAspectRatio` が効く (`preserveAspectRatio` の値は SVG のとおり大文字小文字を区別し、
    ///   `XMINYMID` のような表記は読めない値として通知し、書いていないとき (`xMidYMid meet`) と同じに扱う)
    /// - 塗りと線: 色 (`#rgb` / `#rrggbb` と不透明度つきの形・`rgb()` / `rgba()`・名前の色・
    ///   `currentColor`)・`fill-opacity` / `stroke-opacity` / `opacity`・`stroke-width`・
    ///   `stroke-linecap`・`stroke-linejoin`・`fill-rule`
    /// - 塗りの勾配: `fill="url(#…)"` が指す `<linearGradient>`・`<radialGradient>`。`stop` の `offset`・`stop-color`・
    ///   `stop-opacity` (属性・`style` 属性・`<style>`)・`x1`〜`y2`・`cx`・`cy`・`r`・`gradientTransform`・`gradientUnits`
    ///   (既定の `objectBoundingBox` は形の外接矩形の割合、`userSpaceOnUse` は形の座標)・`href` (`xlink:href`) で
    ///   指した勾配からの区切りの引き継ぎを読む。`stop-color` の `currentColor` は区切りに効いている `color` (区切り・
    ///   勾配の要素・その祖先の順に受け継ぐ) で、`inherit` は勾配の要素の値で読む。勾配はファイルのどこに書いてもよく、
    ///   同じ `id` が 2 つあれば文書で先の要素を指す。区切りが 1 つ・2 点が同じ・半径 0 の勾配は 1 色で、区切りの無い
    ///   勾配と、`objectBoundingBox` の勾配で塗る形のうち外接矩形の幅か高さが 0 のもの (水平な `polyline` など) は
    ///   塗らない (どれも SVG のとおりで、通知しない)
    /// - 書き方: 属性・`style` 属性・`<style>` の規則 (`*`・要素名 1 つ・クラス 1 つのセレクタ。
    ///   Illustrator の書き出しの既定がこの形)。優先の順は CSS のとおりで、属性 < `*` の規則 <
    ///   要素名の規則 < クラスの規則 < `style` 属性。`!important` を付けた宣言はそれらすべてより上で、
    ///   その中でも同じ順
    ///
    /// ## 描けないものは捨てて、通知する
    ///
    /// 字 (`text`)・画像 (`image`)・`use`・線の勾配 (`stroke="url(#…)"`)・パターンの塗り・
    /// 切り抜き (`clip-path`)・`mask`・`filter`・矢じり (`marker`)・破線 (`stroke-dasharray`)・
    /// アニメーション、読めない値と CSS の規則は描かない。**捨てたものは、そのファイルにつき
    /// 1 度、何を何回・最初に出た行を添えて通知する。** 描ける部分は描く — 字が 1 つ混ざって
    /// いるだけで、ロゴ全体が読めなくなることはない。塗りの `url(#a)` が勾配を指していない
    /// (無い・パターン・ほかのファイル) とき、`url(#a) red` のように代わりの色を持っていれば、その色で塗る。
    ///
    /// 勾配の書き方のうち描けないものも通知する (勾配ごとに 1 度): `spreadMethod` の `reflect`・`repeat`
    /// (端の外は端の色のまま伸ばす `pad` で描く)・中心と違う焦点 (`fx`・`fy`) と 0 でない `fr` (中心を焦点として
    /// 描く)・`href` で指した勾配の属性 (区切りだけを引き継ぎ、`gradientTransform` などは引き継がない)・11 個目からの
    /// 区切り (使わない)・読めない `offset`・`stop-color` などの値・勾配と区切りの中のアニメーション (`<animate>` など。
    /// 書いた値のまま描く)。`href` の指す先が無い・循環する勾配と、`gradientTransform` がつぶれた勾配・半径が負の勾配は
    /// 塗らずに通知する。
    ///
    /// **読まない性質のうち、形の大きさ・位置が通知なしに変わるものも通知する。** CSS (`style` 属性・`<style>`) で
    /// 書いた幾何の性質 (`rect` の `width` / `height` / `x` / `y` / `rx` / `ry`・`circle` の `cx` / `cy` / `r`・
    /// `ellipse` の `cx` / `cy` / `rx` / `ry`・`path` の `d`・入れ子の `<svg>` の `x` / `y`) は、属性の値で描き、
    /// `CSS property "width"` の形で通知する。CSS の変換 (`transform`・`translate`・`rotate`・`scale`) は掛けずに
    /// 通知し、`transform` 属性を掛ける要素の `transform-origin` / `transform-box` (属性でも CSS でも) と、
    /// `<svg>` の `transform` 属性も通知する (変換は掛けない)。描き方だけを変える性質 (`paint-order` など) は
    /// 通知しない。
    ///
    /// CSS の全体キーワード (`inherit`・`initial`・`unset`・`revert`・`revert-layer`) は、勝てば、属性・`style` 属性・
    /// `<style>` のどこに書いても CSS のとおり効く。`initial` は性質の初めの値 (`fill` なら黒)、`unset` は受け継ぐ
    /// 性質なら親の値・そうでなければ初めの値で、`revert`・`revert-layer` は `unset` と同じに読む (SVG には UA の
    /// 値も層も無い)。`marker-start` などは、SVG では受け継ぐ性質だが、描けない効果として要素ごとに数えるので受け
    /// 継がない側に置く。形の長さの属性では、`auto` を取る属性 (`width`・`rx` など) は `auto`、取らない属性
    /// (`x`・`cx`・`r` など) は 0 と読む。
    ///
    /// 描くものが 1 つも無いファイルは空の形 (``Shape/isEmpty``) になり、同じく通知する。
    ///
    /// **群と要素の `opacity` は、SVG のとおり、ひとまとめに描いてから 1 度だけ掛ける。** 重なる円を 2 つ持つ
    /// `<g opacity="0.5">` は、重なった所も 1 つの円だけの所も不透明度 0.5 になる。塗りと線を両方持つ要素の
    /// `opacity` も、線が塗りに重なる帯を濃くしない。部分パスが 2 つ以上の `<path>` の半透明の線は、部分パス
    /// どうしが重なっても 1 つの線として 1 度だけ混ぜる。`fill-opacity` / `stroke-opacity` は SVG と同じく塗りと線に
    /// 別々に掛かる。
    ///
    /// ひとまとめに描くのは、中の描くものの外接矩形が重なる半透明の群と、塗りと線を両方持つ半透明の要素だけで、
    /// 置くたびに外接の大きさの中間の描画先を 1 枚使う。重ならない群は子の色に掛けても同じ絵なので、中間の描画先を使わない。
    /// **置く所が中間の描画先を使えない** (`camera()`・`perspective()`・`ortho()` などで既定と違う視点を決めた下・
    /// 奥行きのある変換で置く・``SketchSettings/pixelDensity`` が 1 未満) ときは、子の色ごとに掛けて描き (重なった所が
    /// SVG より濃く出る)、そのことを 1 度通知する。置く側の混ぜ方 (``BlendMode/replace`` を含む) は読まず、ほかの区間と
    /// 同じく読み込んだときの描き方で描く。
    ///
    /// **入れ子の `<svg>` は、SVG のとおり表示枠で切り抜く** (`overflow` の既定は `hidden`)。`overflow` が `hidden`・
    /// `scroll`・`clip` の入れ子は枠の外を描かず、`visible`・`auto` (属性でも CSS でも) の入れ子は切らない。`overflow` に
    /// 2 つの値 (`visible hidden`) を書いたときと、CSS の `overflow-x` / `overflow-y` は、ブラウザと同じく最初の値
    /// (= `overflow-x`) で両方の軸を切るか決める (枠の切り抜きは軸ごとに分かれない)。入れ子の中の
    /// 入れ子は、両方の枠の交わりの中だけを描く。形は枠を印として持ち、置くたびに、置く変換 (`translate()`・`rotate()`・
    /// ``shape(_:_:_:)-(Shape,_,_)`` の位置・``shape(_:at:)`` の置き場所) で写した枠で切る。
    /// ``clip(_:_:_:_:)``・``clip(_:)-(()->Void)`` の下で置けば、その切り抜きとも交わる。切るのは中身が枠を
    /// はみ出しうる入れ子だけで、枠に収まる入れ子は描く回数も変わらない。
    ///
    /// 枠で切るには、``clip(_:)-(()->Void)`` の入れ子と同じ段を 1 枠につき 1 段使う。``clip(_:)-(()->Void)`` の
    /// 入れ子と合わせて 127 段を越える所に置くと、越えた枠は切らずに描き、そのことを 1 度通知する。
    ///
    /// 枠で切る形は、置き場所ごとに描く。``shape(_:at:)`` で並べると、``Shape/drawCallCount`` が 1 の形でも置き場所の
    /// 数だけ描き、置き場所ごとに枠を切り抜きとして描く回数も増える。
    ///
    /// SVG と見え方が違う所:
    ///
    /// - 中間の描画先を使えない所 (既定と違う視点・奥行きのある変換・``SketchSettings/pixelDensity`` が 1 未満)
    ///   に置くと、群と要素の `opacity` を子の色ひとつずつに掛ける。子どうしが重なった所は SVG より濃く出る (通知する)
    /// - `camera()`・`perspective()`・`ortho()` などで既定と違う視点を決めた下や、奥行きのある変換で置くと、入れ子の
    ///   `<svg>` を表示枠で切らずに描く (通知する)。枠の切り抜きは ``clip(_:_:_:_:)`` と同じく面の上の範囲で、視点を
    ///   通った形とは重ならない
    /// - 切り抜きの段が 127 段を越える所に置くと、越えた入れ子の `<svg>` は表示枠で切らずに描く (通知する)
    /// - 表示枠の縁は画素の中心で切る硬い境で、ブラウザのように縁の画素を半ば塗ることはしない (``clip(_:)-(()->Void)``
    ///   と同じ。通知しない)
    /// - ルートの `<svg>` の表示枠でも切り抜かない。ブラウザは画像の枠で切るが、mokume は形を枠の無い図形として置くので、
    ///   縁にまたがる線もそのまま描く (通知しない)
    /// - 尖った角が切られる長さは ``StrokeJoin/miter`` のもので、`stroke-miterlimit` は読まない
    /// - 不透明な線の部分パスは、部分パスごとに別の図形として引く。1 画素より細い線の部分パスどうしが重なる所は
    ///   重ねて混ぜるので、SVG より濃く出る (``createPath(_:)`` のパスは 1 つの図形で、重なる所の濃さは
    ///   ``strokeWeight(_:)`` のとおり)
    /// - 勾配の色は線形の空間で、乗算済みの値で混ぜる (``fill(_:)-(Gradient)`` と同じ)。SVG の既定
    ///   (`color-interpolation: sRGB`) は符号化した値で混ぜるので、赤と青の真ん中はブラウザより明るく出る (通知しない)
    /// - 勾配で塗る矩形・円・楕円は、距離関数ではなく三角形で描く (``fill(_:)-(Gradient)`` と同じ)。縁の滑らかさは
    ///   図形の縁と同じマルチサンプリングで、拡大すると色で塗ったものより縁が粗く見えうる (通知しない)
    /// - ルートと入れ子の `<svg>` の `width` / `height` を CSS で負の値に書くと、何も描かず通知する。
    ///   ブラウザは CSS の負の宣言を無効として捨て、属性か `auto` の大きさで描く
    ///
    /// ## 読めないときは投げる
    ///
    /// 読めなかったときに別の方法を選ぶ判断が要るので、通知なしに空の形へフォールバックしない。
    ///
    /// - ファイルが見つからない: ``DataFailure/notFound(path:searched:)`` (探した場所が載る)
    /// - 見つかったが開けない (ディレクトリだった・読む権利が無い):
    ///   ``DataFailure/unopenable(path:location:reason:)`` (解けた場所が載る)
    /// - UTF-8 の文字として読めない: ``DataFailure/unreadable(path:)``。UTF-8 として読めたファイルは、
    ///   XML 宣言の `encoding` が何を宣言していても UTF-8 として読む (値が名前の形のとき。
    ///   `encoding=""` など名前の形でない宣言は `malformed`)
    /// - XML として壊れている・ルートが `<svg>` でない: ``DataFailure/malformed(path:line:reason:)``
    ///   (壊れていた行が載る。行の終わりは LF・CRLF・CR のどれでもよく、捨てたものに添える行も同じ数え方)
    /// - 実行中のスケッチを取得できない所 (実行の外で作ったスケッチの初期化子の中・後片付けの後など)で呼んだ:
    ///   ``DataFailure/notRunning(call:)``。ファイルを読んでから形を記録するキャンバスを取るので、読めない
    ///   ファイルなら上のどれかが先に投げられる
    ///
    /// 探す場所は ``loadImage(_:)`` と同じ (``assetURL(_:)``)。URL からは読まない。
    ///
    /// **形を記録するキャンバスが要るので、`setup()` か ``Sketch/draw()`` の中で呼ぶ。** 同じ名前を読み直すと、
    /// ファイルをもう一度読む。毎フレーム呼ばず、`setup()` で読んで持ち回る。
    ///
    /// - Throws: 上のどれか (``DataFailure``)。
    ///
    /// [#3031]: https://github.com/mokume-metal/mokume/issues/3031
    // shot: 1 snippet=0a647cc6 image=5d0d58cceab68a9b
    // shot: 2 snippet=2487b4f6 image=b0fa94b50ad3c54c
    // shot: 3 snippet=00572852 image=f055521d170c0498
    // shot: 4 snippet=114b62b5 image=4765c75795e03dde
    public func loadShape(_ path: String) throws(DataFailure) -> Shape {
        noticeBlockingLoad("loadShape(_:)", instead: "requestShape(_:)")
        return try withReplayReceiver { () throws(DataFailure) in
            let url = try dataURL(path)
            let data = try TextFile.readData(url, path: path)
            // 記録・再生しているときだけ中身のハッシュを取る (#4092)
            ReplayNotice.readResource(path, data: data)
            let drawing = try SVGFile.parse(try TextFile.text(of: data, path: path), path: path)
            return try resourceCanvas(DataFailure.self).shape(of: drawing, readFrom: path)
        }
    }

    /// SVG のファイルを読み、保持した形にする。**読んでいる間、他の仕事を止めない。**
    ///
    /// <!-- example: 文脈 var logo: Shape? -->
    /// ```swift
    /// func setup() {
    ///     Task { logo = try? await requestShape("assets/logo.svg") }
    /// }
    ///
    /// func draw() {
    ///     background(23, 26, 31)
    ///     if let logo { shape(logo, 40, 40) }
    /// }
    /// ```
    ///
    /// ファイルを読んで解く仕事を別の仕事として回すので、大きな SVG を読んでもフレームが詰まらない。
    /// 形にするのは届いた後、フレームとフレームの間である。読み方・通知の方法・失敗は
    /// ``loadShape(_:)`` と同じ。
    ///
    /// 呼び方と届く前の扱いは ``requestImage(_:)`` と同じで、**`setup()` の中で `Task` を生成し、
    /// そこから呼ぶ。** 届くまでの ``Sketch/draw()`` は形が無いまま呼ばれ、置くのは `draw()` の中である。
    ///
    /// **呼んだ `Task` を取り消しても、読み込みは止まらず、読み終えて返る。** スケッチが終わった
    /// 後に届いても落ちず、形はそのまま返る (``requestImage(_:)`` と同じ)。取消の扱いは
    /// [#2760] と合わせて決めるので、いまの振る舞いであって仕様上の保証ではない。
    ///
    /// > Note: 届いた形の見え方は ``loadShape(_:)`` と同じなので、絵はそちらを見ること。
    /// > 何枚目のフレームで届くかは SVG の大きさとフレームの間隔で変わり、同じ条件でも実行ごとに
    /// > ずれうるので、この API だけの絵は撮っていない。
    ///
    /// - Throws: ``loadShape(_:)`` と同じ (``DataFailure``)。どの実行で読むかが決まらない所 (スケッチの
    ///   `init` の中・後片付けの後など。``requestImage(_:)`` と同じ) で呼ぶと、ファイルを読む前に
    ///   ``DataFailure/notRunning(call:)`` を投げる (プロセスは落ちない)。
    ///
    /// [#2760]: https://github.com/mokume-metal/mokume/issues/2760
    // shot: 参照 loadShape(_:)
    public func requestShape(_ path: String) async throws(DataFailure) -> Shape {
        let surface = try loadingCanvas(DataFailure.self)
        return try await withReplayReceiver { () async throws(DataFailure) in
            // 届くフレームは記録に無い (#3575)
            ReplayNotice.waitingLoad()
            let url = try dataURL(path)
            // ハッシュは裏で取り、受け手の引けるここで名乗る (#4092)。記録・再生していなければ取らない
            let hasher = ReplayNotice.resourceHasher
            let (drawing, digest) = try await Self.readAway { () throws(DataFailure) in
                let data = try TextFile.readData(url, path: path)
                return (
                    try SVGFile.parse(try TextFile.text(of: data, path: path), path: path),
                    hasher?.sha256(of: data, name: path)
                )
            }
            ReplayNotice.readResource(path, sha256: digest)
            return surface.shape(of: drawing, readFrom: path)
        }
    }
}
