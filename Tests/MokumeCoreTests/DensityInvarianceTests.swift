// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeProbe
import Testing
import simd

@testable import MokumeCore

/// **細かさ (`pixelDensity`) を変えても、出す画素で書いた値は出す画素で見て同じ結果になる**
/// ([#1686])。GPU を要する。
///
/// `SketchSettings.pixelDensity` の説明は「座標は出す細かさのままなので、スケッチのコードは
/// 1 行も変わらない」と言う ([ADR-0015] 決定 1)。この約束の破れは、物差しが経路を 1 つずつ
/// 突くたびに 1 件ずつ起票されてきた (#1488・#1477・#1545・#1637・#1639・#1641)。欠けていた
/// のは口の一覧とそれを回す検査で、ここがその 1 か所である。
///
/// ## 口の表
///
/// 出す画素で書いた値を描く面へ写す口を、下の 2 つの列挙 (``Amount``・``Outline``) に並べる。
/// **口を足したら、ここの列挙にも 1 行足す** — 換算を持たずに入った口は、どの検査も赤く
/// しないからである。表の正本は #1686 の「範囲」で、この列挙はその写しではなく、表の行を
/// 1 つずつ回す引数の一覧である。
///
/// | 口 | 列挙の行 | 比べ方 |
/// | --- | --- | --- |
/// | 座標 | ``Outline/fill`` | 形 |
/// | 線の半画素の寄せ | ``Outline/thickLine``・``Outline/thickQuad`` | 形 |
/// | 線・輪郭・点の太さ (距離関数の経路・#1488) | ``Amount/line``・``Amount/rectOutline``・``Amount/point`` | 量 |
/// | 細い塗り (距離関数の経路・#1477) | ``Amount/thinFill`` | 量 |
/// | 回した細い線・塗り・点 (距離関数の経路・#2226) | ``Amount/diagonalLine`` ほか、`diagonal` の行すべて | 量 |
/// | 斜めの縁・細い形の分岐の境目 (距離関数の経路・#2991) | `ExactEdgeCoverageTests` (回した輪郭・線を 16 通りの置き方で面積の 1 ± 0.03・境目の両側の差 0.01 以下) | 量 |
/// | 細い塗り (三角形の経路・#1934) | ``Amount/shaderFill`` ほか、三角形の経路の塗りの行すべて | 量 |
/// | 線・輪郭・点の太さ (三角形の経路・#1637) | ``Amount/quad`` ほか、三角形の経路の線の行すべて | 量 |
/// | 回した細い立体の線 (#3734) | ``Amount/diagonalSolidLine``・``Amount/diagonalRetainedSolid``・``Amount/diagonalBox`` | 量 |
/// | 丸い端の回した細い線 (#3748) | ``Amount/diagonalRoundShaderLine`` ほか、`diagonalRound` の行すべて | 量 |
/// | 大きさを振る小さい矩形の細い輪郭 (#3929) | ``Amount/smallShaderRect``・``Amount/smallRect`` | 量 (描く画素で短い辺が ``smallRectFloor`` 未満は約束の外) |
/// | 効果の半径 (#1545) | ``Outline/blur`` | 形 (2 つの濃さで切る) |
/// | 効果の断片の `position` / `size` (#1639) | ``Outline/effectPosition``・``Outline/effectSize`` | 形 |
/// | 塗りの断片の `position` / `resolution` (#1639) | ``Outline/paintPosition``・``Outline/paintResolution`` | 形 |
/// | 切り抜きの矩形 (#1641) | ``Outline/clip`` | 形 (同じ矩形の `rect` と比べる) |
/// | 字形 | ``Outline/text`` | 形 |
/// | 影の焼き付け | ``Outline/shadow`` | 形 |
/// | 粒の大きさ | ``Outline/particles`` | 形 |
/// | 画像の貼り方 | ``Outline/image`` | 形 |
///
/// ## 2 つの比べ方
///
/// - **量** (太さ・面積の口): 描く面 (`Canvas.target`) の線形の値を足す。線は、線を横切る列の
///   和が「太さ × 細かさ」の ±25%、点と軸に沿わない塗りは全体の和が「面積 × 細かさの 2 乗」の
///   ±25% (口によらない。目に見える明滅だけを捕まえ、性能を優先する — #3859)。太さ・細かさ・置く位置・
///   角度・縦横の倍率は **seed つきで生成し**、赤なら縮めた置き方を名乗る (#3216・``axes``)。
///   直した Bug の置き方は固定の例 (``FixedPose``) に名指しで残す (細かさ 1 の 1 画素より細い
///   線も、同じ式で見る — `strokeWeight` の説明は経路も細かさも限らない)
/// - **形** (位置・矩形の口): 出す面 (`Canvas.output`) を 50% で白黒にした形を、細かさ 1 の
///   同じ絵 (切り抜きは同じ細かさの `rect`) と比べる。縁のずれは描く画素の半分 (細かさ 1 で
///   0・0.5 で 1 出す画素) まで許す。比べる相手の値がちょうど半分に近い画素 (0.45…0.55) は、
///   どちらへ倒れても正しいので数えない
///
/// [#1686]: https://github.com/mokume-metal/mokume/issues/1686
/// [ADR-0015]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0015-metalfx-role.md
@Suite(
    "細かさを変えても、出す画素で書いた値は出す画素で見て同じ結果になる",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct DensityInvarianceTests {
    /// 出す面の大きさ (正方形)。
    static let size = 128

    /// 比べる細かさ。
    static let densities: [Float] = [1, 0.5]

    /// 出す大きさ `side` (既定 ``size``) の面を、細かさ `density` で作る。
    private static func makeCanvas(density: Float, side: Int = size) throws -> Canvas {
        let gpu = try RenderDevice()
        let output = try RenderTarget(gpu: gpu, width: side, height: side)
        return try Canvas(output: output, gpu: gpu, pixelDensity: density, upscale: .spatial)
    }

    // MARK: - 量の口

    /// 太さ・面積で比べる口。**口を足したら、ここに 1 行足す** (型の説明の表)。
    ///
    /// 線の口は、上の縁が y = 40 + ずらし の横線を引き、出す画素の x = 54…74 の列を見る
    /// (縦の辺・稜線と、端・角の形を避ける)。
    /// 点の口は (64 + ずらし, 64 + ずらし) に 1 つ置く。
    enum Amount: String, CaseIterable, Sendable {
        // 距離関数の経路 (#1488・#1477)
        case line = "line (距離関数)"
        case rectOutline = "rect の輪郭 (距離関数)"
        case point = "point (距離関数)"
        case thinFill = "細い塗り (距離関数)"
        // 回した細い形 (#2226)。置く位置と角度で光の量が振れないことを、回さない行より狭い幅で見る。
        // 角度は ``Pose/angle`` で生成する (π/4 は固定の例 ``FixedPose`` に残る)
        case diagonalLine = "rotate(θ) の細い line (距離関数)"
        case diagonalFill = "rotate(θ) の細い rect の塗り (距離関数)"
        case diagonalEllipseAcross = "rotate(θ) の細い ellipse の塗り・細い向きが y (距離関数)"
        case diagonalEllipseAlong = "rotate(θ) の細い ellipse の塗り・細い向きが x (距離関数)"
        case diagonalPoint = "rotate(θ) の point (距離関数)"
        // 三角形の経路 (#1637)
        case quad = "quad の輪郭 (三角形の経路)"
        case triangle = "triangle の輪郭 (三角形の経路)"
        case polygon = "beginShape の輪郭 (三角形の経路)"
        case shaderLine = "shader() の line (三角形の経路)"
        case shaderRect = "shader() の rect の輪郭 (三角形の経路)"
        case foldedRect = "shader() の rect を畳んだ雛形 (三角形の経路)"
        case shaderPoint = "shader() の point (三角形の経路)"
        case shaderSquarePoint = "shader() の四角い point (三角形の経路)"
        // 回した変換・縦横で倍率の違う変換の点。描く画素の軸に沿った正方形にして、面積で出す
        case rotatedShaderPoint = "rotate(θ) の shader() の point (三角形の経路)"
        // 回した細い線 (#2172)。帯は列 (行) が帯を切る長さを整数にして広げるので、45° でも置く位置で振れない
        case diagonalShaderLine = "rotate(θ) の shader() の line (三角形の経路)"
        case diagonalRetained = "rotate(θ) で置く保持した形の輪郭 (三角形の経路)"
        // 回した細い輪郭の雛形 (#3733)。相似な置き場所の矩形は、回した置き場所も 1 つの雛形に畳み、頂点段で広げ直す。
        // 角の形と矩形の寸法も生成する (``Pose/join``・``Pose/size``・#3862)
        case diagonalFoldedRect = "rotate(θ) の shader() の rect の輪郭を畳んだ雛形 (三角形の経路)"
        /// 回転をまたいで 1 つの雛形に畳む丸い周 (#3863)。生成する検査は、描く画素での短い径・縦横比・縦の倍率・1 つ目の
        /// 向きを、畳む境目 (``Canvas/foldsThinRingAcrossTurns(_:drawn:)``) のすぐ内側から振る (``Pose/Ring``)。固定の例は
        /// 64×40 の楕円で、細かさ 0.5〜1 で描く画素の短い径 20 以上・縦横比 0.625
        case diagonalFoldedRing = "rotate(θ) の shader() の ellipse の輪郭を回転をまたいで畳んだ雛形 (三角形の経路)"
        // 大きさを振る小さい矩形の細い輪郭 (#3929)。描く画素での短い辺を ``DensityInvarianceTests/smallRectFloor`` から
        // 振る (``DensityInvarianceTests/smallRectAxes``)。それ未満の形は約束の外 (``DensityInvarianceTests/measurement(_:_:ignoringFloor:)``)
        case smallShaderRect = "rotate(θ) の shader() の小さい rect の輪郭 (三角形の経路)"
        case smallRect = "rotate(θ) の小さい rect の輪郭 (距離関数)"
        // 回した細い立体の線 (#3734)。帯ごとに画面の向きで、列 (行) が帯を切る長さを整数にして広げる
        case diagonalSolidLine = "rotate(θ) の奥行きを持つ 2 点の beginShape (立体の線)"
        case diagonalRetainedSolid = "rotate(θ) で置く、奥行きを持つ 2 点を記録した保持した形 (立体の線)"
        case diagonalBox = "ortho() で rotate(θ) の noFill() の box の稜線 (立体の線・GPU で広げる骨)"
        // 丸い端 (既定の `.round`) の回した細い線 (#3748)。四角い端の同じ行と同じ置き方で、端の形だけを丸くする。
        // 光の量は帯に両端の半円 2 つ (直径が太さの円 1 つ) の面積を足した量 (``roundCaps``)
        case diagonalRoundShaderLine = "rotate(θ) の丸い端の shader() の line (三角形の経路)"
        case diagonalRoundRetained = "rotate(θ) で置く丸い端の保持した形の輪郭 (三角形の経路)"
        case diagonalRoundSolidLine = "rotate(θ) の丸い端の、奥行きを持つ 2 点の beginShape (立体の線)"
        case diagonalRoundRetainedSolid = "rotate(θ) で置く丸い端の、奥行きを持つ 2 点を記録した保持した形 (立体の線)"
        case squashedShaderPoint = "scale(1, s) の shader() の point (三角形の経路)"
        case retained = "保持した形を縮めて置く (三角形の経路)"
        case solidPolygon = "奥行きのある beginShape の輪郭 (立体の線)"
        case box = "noFill() の box の稜線 (立体の線)"
        // 縦と横で倍率の違う変換。細さは線の向きに垂直に測る (距離関数の経路が軸ごとに測るのと
        // 同じ測り方)。距離関数の経路の同じ行は置かない — 描く画素で 0.07 より細い線では 10% を
        // 越えて少なく出て (縁の遊び 1/256 によるとみられる)、この物差しの幅に収まらない
        // 倍率は ``Pose/squash`` で生成する (scale(4, 0.25)・scale(1, 0.1) は固定の例に残る)
        case stretchedQuad = "scale(1/s, s) の quad の輪郭 (三角形の経路)"
        case squashedQuad = "scale(1, s) の quad の輪郭 (三角形の経路)"
        // 被覆は断片の後で掛ける。断片が `in.color` を掛けなくても、`in.color.a` を読んでも同じ量
        case shaderOwnColor = "in.color を使わない shader() の quad の輪郭 (三角形の経路)"
        case shaderReadsAlpha = "in.color.a の 2 乗を返す shader() の quad の輪郭 (三角形の経路)"
        // 入れ子の記録で、半透明の色を掛けて置いた輪郭も、外側を置くときに細さを測る
        case nestedTranslucent = "半透明の色で入れ子に置いた保持した形 (三角形の経路)"
        // 三角形の経路の細い塗り (#1934)。`fill` の説明が名指す基本図形は、`shader()` /
        // `texture()` で三角形の経路へ落ちても、距離関数の経路 (``thinFill``) と同じく面積に
        // 比例した濃さで出る。太さの代わりに塗りの幅で書く
        case shaderFill = "shader() の細い rect の塗り (三角形の経路)"
        case textureFill = "texture() の細い rect の塗り (三角形の経路)"
        case foldedFill = "shader() の細い rect を畳んだ雛形 (三角形の経路)"
        case rotatedFill = "rotate(θ) の shader() の細い rect (三角形の経路)"
        case squashedFill = "scale(1, s) の shader() の細い rect (三角形の経路)"
        case retainedFill = "shader() で記録した rect を縮めて置く保持した形 (三角形の経路)"
        case shaderEllipse = "shader() の細長い ellipse の塗り (三角形の経路)"
        /// 回した細長い楕円の片 (#3793)。片の縁を列 (行) の向きの写しにしたので、45° 近くでも丸めで中心を 2 つ数えない
        case rotatedEllipse = "rotate(θ) の shader() の細長い ellipse の塗り (三角形の経路)"

        /// 線を横切る列の和に、線の太さが何本ぶん入るか。点は 0 (全体の和で見る)。
        ///
        /// 閉じた四角の輪郭は上と下の辺の 2 本、箱は正面と背面の上下の稜線の 4 本が見る列を
        /// 横切る。三角形は上の辺と斜めの辺の 2 本で、斜めの辺は列で測ると太さの 1 / cos 倍になる。
        ///
        /// 縦横で倍率の違う変換の行は、横の辺の太さが縦の倍率 `squash` ぶん細る。半透明の色
        /// (不透明度 0.5) で置いた行は、光の量も半分になる。
        func crossings(squash: Float) -> Double {
            switch self {
            case .point, .shaderPoint, .shaderSquarePoint, .rotatedShaderPoint, .squashedShaderPoint,
                .diagonalPoint:
                0
            case .line, .thinFill, .shaderLine, .shaderFill, .textureFill, .foldedFill, .squashedFill,
                .retainedFill:
                1
            case .triangle: 1 + (1 + Double(60 * 60) / Double(88 * 88)).squareRoot()
            case .box: 4
            case .stretchedQuad, .squashedQuad: 2 * Double(squash)
            case .nestedTranslucent: 2 * 0.5
            default: 2
            }
        }

        /// 見る列の外に縦の稜を持つか。箱は背面の左の縦の稜が、見る列の左端のすぐ外 (出す画素で x ≈ 49〜51) に
        /// あり、細かさが低いと列の左端が出す画素の 54 より左へ出てそれを数える (#3385・``columnSum(_:density:keepsInside:)``)。
        /// 他の口は x = 20…108 の横の線で、縦の線は x = 20・108 だけ。
        var hasVerticalEdges: Bool { self == .box }

        /// 距離関数の経路の口か (縁を面積で数え、描く画素で 1 以上の太さでも量が保たれる)。
        var isDistanceField: Bool { rawValue.hasSuffix("(距離関数)") }

        /// 生成する太さの上限 (出す画素)。理由は ``DensityInvarianceTests/axes(for:)`` の注釈。
        /// 点は描く画素で 1 以上を見ないので、距離関数の経路でも 1 まで。
        /// 小さい矩形の輪郭は、どちらの経路も細い輪郭 (描く画素で 1 以下) だけを見る。
        var maxWeight: Double { isDistanceField && crossings(squash: 1) != 0 && !isSmallRect ? 4 : 1 }

        /// 大きさを振る小さい矩形の輪郭の口か (#3929)。
        var isSmallRect: Bool { self == .smallShaderRect || self == .smallRect }

        /// 光の量が面積を約束より **多く** 出してよい広げ幅 (期待に対する比の上乗せ)。0 なら広げない (±``tolerance`` のまま)。
        ///
        /// **#3242 は直さない既知の限界で、約束の外に置く。** 45° の細い楕円は、太さが行ノルムの 1 を越えても、
        /// 画素の法線向きの幅 (√2) より細い間は両縁が 1 つの画素に入り、縁 1 本の式が数えすぎて、光が最大 ×1.288 多く出る。
        /// 無くすには境目を直線並みの法線向きの幅へ移すことになり、円が回すだけで境目が動く (メンテナの決定で、
        /// 曲線の縁は行ノルム・#2991。同じ現象を ``ExactEdgeCoverageTests`` の `thinEllipseLightKeepsContinuous` も限界と書く)。
        /// そこで **記録した範囲だけ許容を広げ、範囲の外は ±``tolerance`` で見る** (口の名前だけでは広げない)。
        /// 少なく出る側は広げない。広げるのは次の条件のとき (広げ幅は大きいほう):
        ///
        /// | 条件 | 根拠 |
        /// | --- | --- |
        /// | 楕円の 2 口 | #3242 の `diagonalEllipseAcross`・`diagonalEllipseAlong` |
        /// | **幅の形**: 描く画素での太さが 0.985〜2.2 で、期待の `1 + 0.35 × min(1, (2.2 − 太さ) / 1.2)` まで | 「描く画素で幅 1 の近く」の行。下の測り直しで、0.99 までは ×1.03〜×1.05 の近似の上振れだけで、0.992 から段差で ×1.06〜×1.29 になり、太さが増すほど戻って 2.0 で ×1.05 に収まる。見積もりは測った最大 (太さ 1 で ×1.288・1.5 で ×1.10・1.9 で ×1.063) を太さの一次式で上から押さえる |
        /// | **短い形**: 描く画素での長さ (40 × 細かさ) が 18 以下で、期待の `1 + 1.2 / 長さ` まで | 「細かさを下げた短い楕円」の行。上振れは長さに反比例し、測った `(比 − 1) × 長さ` は 0.74〜1.08 (長さ 10〜32)。±6% を越えるのは長さ 17 以下 |
        /// | 2 つの形の両方に当たるときは、見積もりの大きいほう | 重なる置き方 (細かさ 0.25〜0.4・太さ 1 の近く) の最大は幅の形だけの最大と同じで、足し合わさらない |
        ///
        /// 発見の記録は seed 0x616304c188a0c9b6・0x38b3332de597de2f (``DensityInvarianceTests/amountKeepsItsWeight(_:)``)。
        ///
        /// 許容を口によらず ±25% にした後 (#3859) は、短い形の広げ幅 (生成する長さ 10 以上で最大 0.12) は
        /// ±25% の内に収まって効かない。±25% を越えて効くのは、幅の形の広げ幅 (最大 0.35) だけである。
        ///
        /// **測り直し** (一時の検査・`dx` と細かさを連続に振った。数字の追記は #3242 の
        /// [issuecomment-6433901302](https://github.com/mokume-metal/mokume/issues/3242#issuecomment-6433901302))。
        /// 楕円の 2 口を、次の 4 つの格子で測った。
        ///
        /// 1. 下端: 描く画素での太さ 0.9〜1.0・細かさ 0.25〜1 (1/128 刻み)・ずらし (x, y) 各 [0, 2)・角度 [0, π/2) の乱数 300 件
        /// 2. 上端: 太さ 1〜4・同じ範囲の乱数 300 件
        /// 3. 短い形: 太さ 0.07〜0.9・細かさ 0.25〜0.8・同じ範囲の乱数 500 件 (長さ 10〜32)
        /// 4. 最大: 太さ {0.993, 0.995, 0.997, 1.0, 1.02, 1.05} × 細かさ {0.25, 0.3, 0.35, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1} ×
        ///    角度 {0, π/4, 1.2} × ずらし x {0, 0.7, 1.4} × ずらし y {0, 0.5, 1.2} (3,240 件)
        ///
        /// 結果: (1) 細かさ 0.5 以上で、太さ 0.9910 までは収まり、0.9933 から ×1.06 を越える (細かさ 0.25〜0.4 は
        /// 長さ 10〜16 の短い形で太さによらず越える)。下端は 0.985 に置いた。(2) 太さ 1.0〜1.2 の最大 ×1.159・1.4〜1.6 で ×1.101・
        /// 1.8〜2.0 で ×1.063・2.0 以上は ×1.052 以下。(3) `(比 − 1) × 長さ` の最大は長さ 10〜12 で 0.95・12〜14 で 0.98・
        /// 14〜16 で 0.99・16〜18 で 0.99・20〜24 で 1.03・24〜32 で 1.08。長さ 16〜18 の最大は ×1.0600 で、±6% を
        /// 越える置き方は長さ 16 までに限られる (境界は 18 に置いた)。(4) 最大は ×1.288 (太さ 0.993・細かさ 0.7・角度 0)。
        /// 見積もりの余裕は、幅の形で 1.35 / 1.288、短い形で `1.2 / 1.08` (約 11%)。
        ///
        /// 限界の退行 (広げ幅を越えて多く出る・少なく出る) は、``DensityInvarianceTests/amountKeepsItsWeight(_:)`` と
        /// ``DensityInvarianceTests/fixedPosesKeepTheirWeight(_:)`` が赤で名乗る。広げ幅の中での悪化は
        /// ``DensityInvarianceTests/overshootOf3242StaysWithinItsLimit()`` が決定的な 1 例で見る。
        /// #3242 が直っても広げた許容が残るだけで、検査は緑のまま (直したら、この広げ幅を消す)。
        func overshootAllowance(_ pose: Pose) -> Double {
            guard self == .diagonalEllipseAcross || self == .diagonalEllipseAlong else { return 0 }
            let drawnWeight = Double(pose.weight * pose.density)
            let drawnLength = 40 * Double(pose.density)
            var allowance = 0.0
            if (0.985...2.2).contains(drawnWeight) { allowance = 0.35 * min(1, (2.2 - drawnWeight) / 1.2) }
            if drawnLength <= 18 { allowance = max(allowance, 1.2 / drawnLength) }
            return allowance
        }

        /// 回転を持つ口か (``Pose/angle`` を使う)。
        var rotates: Bool {
            switch self {
            case .diagonalLine, .diagonalFill, .diagonalEllipseAcross, .diagonalEllipseAlong, .diagonalPoint,
                .rotatedShaderPoint, .rotatedFill, .rotatedEllipse, .diagonalShaderLine, .diagonalRetained, .diagonalFoldedRect,
                .diagonalFoldedRing, .diagonalSolidLine, .diagonalRetainedSolid, .diagonalBox:
                true
            case .diagonalRoundShaderLine, .diagonalRoundRetained, .diagonalRoundSolidLine, .diagonalRoundRetainedSolid:
                true
            case .smallShaderRect, .smallRect: true
            default: false
            }
        }

        /// 開いた端を丸くする口か (#3748)。光の量に両端の半円 2 つぶん、直径が描く画素での太さの円 1 つの面積
        /// (π × 太さ² / 4) を足す (``DensityInvarianceTests/thinCapsKeepTheirArea(_:_:)`` と同じ端の面積)。
        var roundCaps: Bool {
            switch self {
            case .diagonalRoundShaderLine, .diagonalRoundRetained, .diagonalRoundSolidLine, .diagonalRoundRetainedSolid:
                true
            default: false
            }
        }

        /// 縦横で倍率の違う変換を持つ口か (``Pose/squash`` を使う)。
        var squashes: Bool {
            switch self {
            case .stretchedQuad, .squashedQuad, .squashedShaderPoint, .squashedFill: true
            default: false
            }
        }

        /// 点の面積が理想の何倍になるか (縦横で倍率の違う変換の点は、縦の倍率ぶん縮む)。
        func areaFactor(squash: Float) -> Double { self == .squashedShaderPoint ? Double(squash) : 1 }

        /// 塗りで量を出す口か (線の太さの代わりに塗りの幅で書く)。
        var isFill: Bool {
            switch self {
            case .thinFill, .shaderFill, .textureFill, .foldedFill, .rotatedFill, .squashedFill,
                .retainedFill, .shaderEllipse, .rotatedEllipse, .diagonalFill, .diagonalEllipseAcross, .diagonalEllipseAlong:
                true
            default: false
            }
        }

        /// 光の量が理想の量から外れてよい割合。口によらず ±25% ([#3859])。
        ///
        /// 見ているのは、細い形を動かしたときに目に見えて明滅するかである。#2172 の 45° の細い線
        /// (置く位置で ×0.71〜×1.41) は越えて赤になる。それより小さい外れは、性能を優先して直さない
        /// (メンテナの決定・ADR-0039 決定 6)。以前は口ごとに ±5%・±6%・±10% で見ており、限られた
        /// 条件が重なったときだけの +11〜18% を 1 件ずつ直していた (#3745・#3748・#3763・#3788)。
        ///
        /// [#3859]: https://github.com/mokume-metal/mokume/issues/3859
        var tolerance: Double { 0.25 }

        /// 固定の例 (``FixedPose``) で置く位置のずらし (描く画素ではなく、出す画素で見た y の向き)。
        /// 生成する検査は ``Pose/offset`` を連続の範囲から作る。
        ///
        /// 45° の形は y を 1 ずらすと画素の格子の 1 周期ぶん動いて元に戻る。位相を一巡するには、
        /// 0.25 刻みで 1 周期より先まで見る。
        var offsets: [Float] {
            switch self {
            case .diagonalLine, .diagonalFill, .diagonalEllipseAcross, .diagonalEllipseAlong, .diagonalPoint,
                .diagonalShaderLine, .diagonalRetained, .diagonalFoldedRect, .diagonalFoldedRing, .diagonalSolidLine,
                .diagonalRetainedSolid, .diagonalBox:
                [0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75]
            case .diagonalRoundShaderLine, .diagonalRoundRetained, .diagonalRoundSolidLine, .diagonalRoundRetainedSolid,
                .smallShaderRect, .smallRect:
                [0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75]
            default: [0, 0.5, 1, 1.5]
            }
        }

        /// 面全体の和で見る塗りの、幅 1 のときの面積 (出す画素)。`nil` なら列か点で見る。
        ///
        /// 軸に沿わない帯 (回した `rect`) と、列ごとの幅が形に沿って変わる楕円は、列の和では
        /// 量が決まらないので面全体で見る。**描く画素で幅が 1 以上の行は見ない** — 三角形の経路の
        /// 縁には AA が無く、1 画素以上の塗りは描く画素の格子で丸まる (ADR-0039 決定 3)。
        var fillArea: Double? {
            switch self {
            case .rotatedFill: 60
            case .shaderEllipse, .rotatedEllipse: Double.pi / 4 * 88
            // 回した細い形 (#2226)。長さ 40 の帯と、長さ 40 の楕円 (面積は π/4 × 長さ × 太さ)
            case .diagonalLine, .diagonalFill: 40
            // 回した細い線 (#2172)。長さ 40 の帯 (四角い端は長さちょうどで切る)
            case .diagonalShaderLine, .diagonalRetained: 40
            // 回した細い立体の線 (#3734)。2 点の線は長さ 40 (四角い端は長さちょうどで切る)。平行投影の箱は、
            // 正面と背面の稜が画面で重なる 1 辺 40 の正方形で、輪郭の面積は周 160 × 太さ
            case .diagonalSolidLine, .diagonalRetainedSolid: 40
            case .diagonalBox: 160
            // 丸い端の回した細い線 (#3748)。帯は長さ 40 で、両端の丸い片は ``roundCaps`` が足す
            case .diagonalRoundShaderLine, .diagonalRoundRetained, .diagonalRoundSolidLine, .diagonalRoundRetainedSolid:
                40
            // 矩形の輪郭。額縁の面積は周の長さ × 太さ (既定の 40×20 で 120)。周と面取りの角は置き方から出す
            // (``DensityInvarianceTests/measurement(_:_:)``・``Pose/framePerimeter``)
            case .diagonalFoldedRect: 120
            // 楕円の輪郭。量は置き方で決まる (``Pose/ringArea``)。ここでは面全体で見る印だけを持つ
            case .diagonalFoldedRing: 0
            case .diagonalEllipseAcross, .diagonalEllipseAlong: Double.pi / 4 * 40
            default: nil
            }
        }

        @MainActor
        func draw(on canvas: Canvas, _ pose: Pose) throws {
            let (weight, offset, angle, squash) = (pose.weight, pose.offset.y, pose.angle, pose.squash)
            let y = 40 + offset
            // x のずらしは形ごと動かす。線の口が見る列 (x = 54…74) は形の端から離れている
            canvas.translate(pose.offset.x, 0)
            canvas.strokeWeight(weight)
            switch self {
            case .line: canvas.line(20, y, 108, y)
            case .rectOutline: canvas.rect(20, y, 88, 40)
            case .point: canvas.point(64 + offset, 64 + offset)
            case .thinFill:
                canvas.noStroke()
                canvas.fill(255)
                canvas.rect(20, y, 88, weight)
            case .diagonalLine, .diagonalFill, .diagonalEllipseAcross, .diagonalEllipseAlong, .diagonalPoint:
                // 帯の中心を (64, 64 + ずらし) に置き、`angle` だけ回す
                canvas.translate(64, 64 + offset)
                canvas.rotate(angle)
                switch self {
                case .diagonalLine:
                    canvas.strokeCap(.square)
                    canvas.line(-20, 0, 20, 0)
                case .diagonalFill:
                    canvas.noStroke()
                    canvas.fill(255)
                    canvas.rect(-20, -weight / 2, 40, weight)
                case .diagonalEllipseAcross:
                    canvas.noStroke()
                    canvas.fill(255)
                    canvas.ellipse(0, 0, 40, weight)
                case .diagonalEllipseAlong:
                    canvas.noStroke()
                    canvas.fill(255)
                    canvas.ellipse(0, 0, weight, 40)
                default:
                    canvas.point(0, 0)
                }
            case .quad: canvas.quad(20, y, 108, y, 108, y + 40, 20, y + 40)
            case .triangle: canvas.triangle(20, y, 108, y, 20, y + 60)
            case .polygon:
                canvas.beginShape()
                canvas.vertex(20, y)
                canvas.vertex(108, y)
                canvas.vertex(108, y + 40)
                canvas.vertex(20, y + 40)
                canvas.endShape(.close)
            case .shaderLine:
                canvas.shader(try Self.plainShader(canvas))
                canvas.line(20, y, 108, y)
            case .shaderRect:
                canvas.shader(try Self.plainShader(canvas))
                canvas.rect(20, y, 88, 40)
            case .foldedRect:
                // 同じ形が 2 つ続くと 2 つ目で雛形を開く (``Canvas/draw(folding:at:outline:)``)。
                // 1 つ目は面の外へ置き、見るのは雛形から置いた 2 つ目である
                canvas.shader(try Self.plainShader(canvas))
                canvas.rect(20, y - 400, 88, 40)
                canvas.rect(20, y, 88, 40)
            case .shaderPoint:
                canvas.shader(try Self.plainShader(canvas))
                canvas.point(64 + offset, 64 + offset)
            case .rotatedShaderPoint, .squashedShaderPoint:
                canvas.shader(try Self.plainShader(canvas))
                canvas.translate(64 + offset, 64 + offset)
                if self == .rotatedShaderPoint { canvas.rotate(angle) } else { canvas.scale(1, squash) }
                canvas.point(0, 0)
            case .diagonalFoldedRect:
                // 同じ形が 2 つ続くと 2 つ目で雛形を開く。1 つ目は面の外へ**回さずに**置き、見るのは雛形から
                // 置いた 2 つ目である (``foldedRect`` と同じ)。雛形は回さない向きで組まれるので、2 つ目は頂点段で
                // 置き場所の向きに広げ直す (#3733)
                canvas.shader(try Self.plainShader(canvas))
                canvas.strokeJoin(pose.join)
                let size = pose.size
                let before = canvas.flatInstances.count
                var kinds: [FrameKind] = []
                for (anchor, turn) in [(SIMD2<Float>(64, 64 + offset - 400), Float(0)), (SIMD2(64, 64 + offset), angle)] {
                    canvas.pushMatrix()
                    canvas.translate(anchor.x, anchor.y)
                    canvas.rotate(turn)
                    kinds.append(
                        FrameKind(
                            canvas.drawnLinear(canvas.flatTransform.matrix), weight: weight, size: size, join: pose.join))
                    canvas.rect(-size.x / 2, -size.y / 2, size.x, size.y)
                    canvas.popMatrix()
                }
                // 2 つ目が 1 つ目の雛形に畳まれていなければ、この口は畳んだ雛形を見ていない。鍵の丸めの境目をまたぐ
                // 置き方も畳まれる (#3932)。畳みを求めるのは、2 つとも額縁で組める細い矩形か、2 つとも細くない矩形のときだけ
                // (``FrameKind``)。境目の帯の中は求めない
                let placed = canvas.flatInstances.count - before
                if placed < 2, kinds[0] == kinds[1], kinds[0] != .undecided {
                    throw NotFolded(description: "矩形の輪郭の 2 つ目が雛形に畳まれていない (置き場所 \(placed)): \(pose)")
                }
            case .diagonalFoldedRing:
                // 1 つ目は面の外へ `first` の向きで置き、見るのは雛形から回して置いた 2 つ目である (``diagonalFoldedRect``
                // と同じ)。雛形は線に垂直に広げてあるので、回して置いても広げ方は変わらない (#3863)。縦の倍率は回転の内側に
                // 掛ける — 外側だと回転ごとに描く画素の形が違い、畳まない
                let ring = pose.ringShape
                canvas.shader(try Self.plainShader(canvas))
                let before = canvas.flatInstances.count
                for (anchor, turn) in [(SIMD2<Float>(64, 64 + offset - 400), ring.first), (SIMD2(64, 64 + offset), angle)] {
                    canvas.pushMatrix()
                    canvas.translate(anchor.x, anchor.y)
                    canvas.rotate(turn)
                    canvas.scale(1, ring.squash)
                    canvas.ellipse(0, 0, ring.width, ring.height)
                    canvas.popMatrix()
                }
                // 2 つ目が 1 つ目の雛形に畳まれていなければ、この口は畳んだ雛形を見ていない (置き方の作り損ない)。
                // 鍵の丸めの境目をまたぐ置き方も畳まれる (#3932)
                let placed = canvas.flatInstances.count - before
                if placed < 2 {
                    throw NotFolded(description: "丸い周の 2 つ目が雛形に畳まれていない (置き場所 \(placed)): \(pose)")
                }
            case .smallShaderRect, .smallRect:
                // 矩形の中心を (64, 64 + ずらし) に置き、`angle` だけ回してから `scale` を掛ける。1 つだけ置く (畳む相手を置かない)
                if self == .smallShaderRect { canvas.shader(try Self.plainShader(canvas)) }
                canvas.strokeJoin(pose.join)
                canvas.translate(64, 64 + offset)
                canvas.rotate(angle)
                canvas.scale(pose.scale)
                canvas.rect(-pose.size.x / 2, -pose.size.y / 2, pose.size.x, pose.size.y)
            case .diagonalSolidLine, .diagonalRetainedSolid, .diagonalBox:
                // 帯の中心を (64, 64 + ずらし) に置き、`angle` だけ回す (``diagonalLine`` と同じ置き方)
                canvas.strokeCap(.square)
                switch self {
                case .diagonalSolidLine:
                    canvas.translate(64, 64 + offset)
                    canvas.rotate(angle)
                    canvas.beginShape()
                    canvas.vertex(-20, 0, 0)
                    canvas.vertex(20, 0, 0)
                    canvas.endShape()
                case .diagonalRetainedSolid:
                    // 奥行きを持つ 2 点を記録し、回して置く。立体の線は置くときに組み直す (``Canvas/rebuiltSolidStroke(_:)``)
                    let shape = canvas.createShape {
                        canvas.beginShape()
                        canvas.vertex(-20, 0, 0)
                        canvas.vertex(20, 0, 0)
                        canvas.endShape()
                    }
                    canvas.translate(64, 64 + offset)
                    canvas.rotate(angle)
                    canvas.shape(shape)
                default:
                    // 平行投影なので、正面と背面の稜が画面で重なり、奥行きの向きの稜は点に潰れる
                    canvas.ortho()
                    canvas.translate(64, 64 + offset)
                    canvas.rotate(angle)
                    canvas.box(40)
                }
            case .diagonalShaderLine, .diagonalRetained:
                // 帯の中心を (64, 64 + ずらし) に置き、`angle` だけ回す (``diagonalLine`` と同じ置き方)
                canvas.strokeCap(.square)
                if self == .diagonalShaderLine {
                    canvas.shader(try Self.plainShader(canvas))
                    canvas.translate(64, 64 + offset)
                    canvas.rotate(angle)
                    canvas.line(-20, 0, 20, 0)
                } else {
                    // 2 点の開いた形を記録し、回して置く。細さは置くときに測る (``Canvas/thinVertices``)
                    let shape = canvas.createShape {
                        canvas.beginShape()
                        canvas.vertex(-20, 0)
                        canvas.vertex(20, 0)
                        canvas.endShape()
                    }
                    canvas.translate(64, 64 + offset)
                    canvas.rotate(angle)
                    canvas.shape(shape)
                }
            case .diagonalRoundShaderLine, .diagonalRoundRetained, .diagonalRoundSolidLine, .diagonalRoundRetainedSolid:
                // 丸い端の行 (#3748)。四角い端の同じ行 (``diagonalShaderLine``・``diagonalRetained``・``diagonalSolidLine``・
                // ``diagonalRetainedSolid``) と同じ置き方で、端の形だけを丸くする
                canvas.strokeCap(.round)
                let solid = self == .diagonalRoundSolidLine || self == .diagonalRoundRetainedSolid
                func segment() {
                    canvas.beginShape()
                    if solid {
                        canvas.vertex(-20, 0, 0)
                        canvas.vertex(20, 0, 0)
                    } else {
                        canvas.vertex(-20, 0)
                        canvas.vertex(20, 0)
                    }
                    canvas.endShape()
                }
                let shape =
                    self == .diagonalRoundRetained || self == .diagonalRoundRetainedSolid
                    ? canvas.createShape { segment() } : nil
                if self == .diagonalRoundShaderLine { canvas.shader(try Self.plainShader(canvas)) }
                canvas.translate(64, 64 + offset)
                canvas.rotate(angle)
                if let shape {
                    canvas.shape(shape)
                } else if self == .diagonalRoundShaderLine {
                    canvas.line(-20, 0, 20, 0)
                } else {
                    segment()
                }
            case .shaderSquarePoint:
                canvas.shader(try Self.plainShader(canvas))
                canvas.strokeCap(.project)
                canvas.point(64 + offset, 64 + offset)
            case .retained:
                // 太さを倍で記録し、半分に縮めて置く。置いた後の太さが `weight` になる
                canvas.strokeWeight(weight * 2)
                let shape = canvas.createShape {
                    canvas.quad(0, 0, 176, 0, 176, 80, 0, 80)
                }
                canvas.translate(20, y)
                canvas.scale(0.5, 0.5)
                canvas.shape(shape)
            case .solidPolygon:
                canvas.beginShape()
                canvas.vertex(20, y, 0)
                canvas.vertex(108, y, 0)
                canvas.vertex(108, y + 40, 0)
                canvas.vertex(20, y + 40, 0)
                canvas.endShape(.close)
            case .box:
                canvas.translate(64, 64 + offset, -20)
                canvas.box(40)
            case .stretchedQuad, .squashedQuad:
                let (sx, sy): (Float, Float) = self == .squashedQuad ? (1, squash) : (1 / squash, squash)
                canvas.translate(20, y)
                canvas.scale(sx, sy)
                canvas.quad(0, 0, 88 / sx, 0, 88 / sx, 40 / sy, 0, 40 / sy)
            case .shaderOwnColor, .shaderReadsAlpha:
                let body =
                    self == .shaderOwnColor
                    ? "float4 paint(Fragment in, Values values) { return float4(1, 1, 1, 1); }"
                    // `stroke()` の不透明度 1 がそのまま届くなら、2 乗しても 1 のまま
                    : "float4 paint(Fragment in, Values values) { return float4(in.color.a * in.color.a); }"
                canvas.shader(try canvas.makeShader(body))
                canvas.quad(20, y, 108, y, 108, y + 40, 20, y + 40)
            case .nestedTranslucent:
                let inner = canvas.createShape {
                    canvas.quad(0, 0, 88, 0, 88, 40, 0, 40)
                }
                let outer = canvas.createShape {
                    canvas.shape(
                        inner,
                        at: [Placement(fill: Color(premultipliedRed: 0.5, green: 0.5, blue: 0.5, alpha: 0.5))])
                }
                canvas.translate(20, y)
                canvas.shape(outer)
            case .shaderFill, .textureFill, .foldedFill, .rotatedFill, .squashedFill, .retainedFill,
                .shaderEllipse, .rotatedEllipse:
                try drawFill(on: canvas, weight: weight, offset: offset, angle: angle, squash: squash)
            }
        }

        /// 三角形の経路の細い塗りの行 (#1934)。白で塗り、輪郭は持たない。
        @MainActor
        private func drawFill(on canvas: Canvas, weight: Float, offset: Float, angle: Float, squash: Float) throws {
            let y = 40 + offset
            canvas.noStroke()
            canvas.fill(255)
            if self == .textureFill {
                let sheet = try canvas.createImage(2, 2)
                sheet.fill(.linear(red: 1, green: 1, blue: 1))
                canvas.texture(sheet)
            } else {
                canvas.shader(try Self.plainShader(canvas))
            }
            switch self {
            case .foldedFill:
                // 1 つ目は面の外へ置き、見るのは雛形から置いた 2 つ目である (``foldedRect`` と同じ)
                canvas.rect(20, y - 400, 88, weight)
                canvas.rect(20, y, 88, weight)
            case .rotatedFill:
                canvas.translate(64 + offset, 64 + offset)
                canvas.rotate(angle)
                canvas.rect(-30, -weight / 2, 60, weight)
            case .squashedFill:
                // 縦の倍率 `squash` で、描く画素での幅が `weight × 細かさ` になる
                canvas.translate(20, y)
                canvas.scale(1, squash)
                canvas.rect(0, 0, 88, weight / squash)
            case .retainedFill:
                // 幅を倍で記録し、半分に縮めて置く。置いた後の幅が `weight` になる。記録の中で
                // 効いている断片が形に焼き付く (三角形の経路で記録する)
                let shape = canvas.createShape { canvas.rect(0, 0, 176, weight * 2) }
                canvas.resetShader()
                canvas.translate(20, y)
                canvas.scale(0.5, 0.5)
                canvas.shape(shape)
            case .shaderEllipse:
                canvas.ellipse(64, y, 88, weight)
            case .rotatedEllipse:
                canvas.translate(64 + offset, 64 + offset)
                canvas.rotate(angle)
                canvas.ellipse(0, 0, 88, weight)
            default:
                canvas.rect(20, y, 88, weight)
            }
        }

        /// 色をそのまま返す断片。三角形の経路へ落とすためだけに使う。
        @MainActor
        static func plainShader(_ canvas: Canvas) throws -> Shader {
            try canvas.makeShader("float4 paint(Fragment in, Values values) { return in.color; }")
        }
    }

    /// 描く面の、出す画素の x = 54…74 にあたる列の和の平均。
    ///
    /// - Parameter keepsInside: 最初の列を **切り上げ** で取り、見る列が出す画素の [54, 74] の中に収まるようにする
    ///   (#3385)。切り捨てると、細かさが 0.36 以下のとき最初の列の左端が出す画素の 54 より最大 1 / 細かさ だけ
    ///   左へ出て (細かさ 33/128 で 50.42)、箱の背面の左の縦の稜を数える。見る列に入ってよいのは横切る稜
    ///   (``Amount/crossings(squash:)``) だけである。**縦の稜を持つ口 (``Amount/hasVerticalEdges``) だけが立てる** —
    ///   他の口は列を減らすだけで利が無く、三角形の輪郭は斜めの辺を数える列が 1 本減ると、格子の丸めで ±10% を
    ///   越える細かさがある (細かさ 34/128・ずらし 0.57 で ×1.13。切り捨てなら 5 列で収まる)。
    private static func columnSum(_ pixels: PixelBuffer, density: Float, keepsInside: Bool = false) -> Double {
        let first = Int((54 * density).rounded(keepsInside ? .up : .down))
        let last = Int((74 * density).rounded(.down))
        var total = 0.0
        for x in first..<last {
            for y in 0..<pixels.height { total += Double(pixels[x, y].premultipliedRed) }
        }
        return total / Double(last - first)
    }

    private static func totalSum(_ pixels: PixelBuffer) -> Double {
        var total = 0.0
        for y in 0..<pixels.height {
            for x in 0..<pixels.width { total += Double(pixels[x, y].premultipliedRed) }
        }
        return total
    }

    /// 量の口を置く置き方。生成する検査は座標ごとに範囲から作り、固定の例は ``FixedPose`` が作る。
    struct Pose: Sendable, CustomStringConvertible {
        /// 太さ (塗りの口は幅)。出す画素で書く。
        var weight: Float
        /// 細かさ (`pixelDensity`)。
        var density: Float
        /// 置く位置のずらし。出す画素で書く。
        var offset: SIMD2<Float>
        /// 回転を持つ口 (``Amount/rotates``) の角度。
        var angle: Float
        /// 縦横で倍率の違う変換を持つ口 (``Amount/squashes``) の縦の倍率。
        var squash: Float
        /// 丸い周の口 (``Amount/diagonalFoldedRing``) の形。`nil` なら 64×40 の楕円を倍率なしで置き、1 つ目は回さない
        /// (固定の例)。
        var ring: Ring? = nil

        /// 丸い周の口の形 (#3863)。描く画素で書く。
        struct Ring: Sendable {
            /// 楕円の短い径 (直径)。
            var minor: Float
            /// 短い径 / 長い径。
            var aspect: Float
            /// 回転の内側に掛ける縦の倍率。
            var squash: Float
            /// 雛形を組む 1 つ目の向き。
            var first: Float
        }

        /// 丸い周の口が置く楕円 (出す画素の幅と高さ)・回転の内側の縦の倍率・1 つ目の向き。描く画素の楕円は、
        /// 長い径が横 (幅 × 細かさ)、短い径が縦 (高さ × 倍率 × 細かさ) になる。
        var ringShape: (width: Float, height: Float, squash: Float, first: Float) {
            guard let ring else { return (64, 40, 1, 0) }
            return (ring.minor / (ring.aspect * density), ring.minor / (ring.squash * density), ring.squash, ring.first)
        }

        /// 丸い周の口の、太さ 1 あたりの輪郭の面積 (出す画素)。細い帯の面積は形自身の座標の周 × 太さで、置き場所の
        /// 2x2 がそれを行列式 (縦の倍率) 倍にする。周は Ramanujan の近似
        var ringArea: Double {
            let shape = ringShape
            let (a, b) = (Double(shape.width) / 2, Double(shape.height) / 2)
            return Double(shape.squash) * Double.pi * (3 * (a + b) - ((3 * a + b) * (a + 3 * b)).squareRoot())
        }

        /// 矩形の輪郭の口 (``Amount/diagonalFoldedRect``) の角の形。
        var join: StrokeJoin = .miter
        /// 矩形の輪郭の口 (``Amount/diagonalFoldedRect``・``Amount/smallShaderRect``・``Amount/smallRect``) の幅と高さ (出す画素)。
        var size = SIMD2<Float>(40, 20)
        /// 小さい矩形の輪郭の口 (``Amount/smallShaderRect``・``Amount/smallRect``) が回した後に掛ける縦横同率の `scale`。
        /// ほかの口は 1 のまま置く。
        var scale: Float = 1

        /// 矩形の周の長さ (出す画素)。
        var framePerimeter: Double { 2 * Double(size.x + size.y) }

        var description: String {
            let frame =
                join == .miter && size == SIMD2(40, 20) && scale == 1
                ? "" : "・角 \(join)・矩形 \(size.x)×\(size.y)" + (scale == 1 ? "" : "・scale \(scale)")
            let base = "太さ \(weight)・細かさ \(density)・ずらし (\(offset.x), \(offset.y))・角度 \(angle)・倍率 \(squash)" + frame
            guard let ring else { return base }
            return base + "・周 (短い径 \(ring.minor)・縦横比 \(ring.aspect)・縦の倍率 \(ring.squash)・1 つ目 \(ring.first))"
        }
    }

    /// 矩形の輪郭の口 (``Amount/diagonalFoldedRect``) の置き場所が、回転をまたいで畳まれるはずの種類か (#3932 の反証)。
    /// **実装の判定 (`Canvas.framesThinRect`・`Canvas.thinnestDrawnWeight`) を呼ばずに、検査の側の式で決める** — 呼ぶと
    /// 期待が実装の写しになり、実装が誤って「額縁で組めない」と答える範囲が広がっても検査は何も求めない。
    ///
    /// 描く画素の 2x2 が相似 (2 つの列の長さが相対 10⁻³ の内で等しく、直交) なときだけ決める。描く画素での太さ (太さ ×
    /// 列の長さ) が 1 − 10⁻³ 以下で、角が丸くなく、短い辺が描く画素で 4 (1 + 10⁻³) 以上なら額縁で組む細い矩形、
    /// 1 + 10⁻³ 以上なら細くない矩形。どちらの境目からも相対 10⁻³ の帯の中 (実装の 1 − 10⁻⁴ の丸め・細さを測る 2 つの式の
    /// ulp の食い違い・``frameBoundaryRect``) は決めない。
    enum FrameKind: Equatable {
        case framedThin
        case notThin
        case undecided

        init(_ drawn: simd_float2x2, weight: Float, size: SIMD2<Float>, join: StrokeJoin) {
            let margin: Float = 1e-3
            let (first, second) = (drawn.columns.0, drawn.columns.1)
            let (lengthX, lengthY) = (simd_length(first), simd_length(second))
            let scale = (lengthX * lengthY).squareRoot()
            guard scale > 0, scale.isFinite, abs(lengthX - lengthY) <= margin * scale,
                abs(simd_dot(first, second)) <= margin * scale * scale
            else {
                self = .undecided
                return
            }
            let drawnWeight = weight * scale
            if drawnWeight >= 1 + margin {
                self = .notThin
            } else if drawnWeight <= 1 - margin, join != .round, min(size.x, size.y) * scale >= 4 * (1 + margin) {
                self = .framedThin
            } else {
                self = .undecided
            }
        }
    }

    /// 丸い周の口 (#3863) と矩形の輪郭の口 (#3733) の 2 つ目が、1 つ目の雛形に畳まれなかった。置き方を畳む境目の内側に
    /// 作り損ねたか、回転だけが違う置き場所の鍵が分かれた (#3932)。
    nonisolated struct NotFolded: Error, CustomStringConvertible {
        let description: String
    }

    /// 生成する座標と範囲 (#3216 の条件 2)。**範囲は口の説明が約束している範囲そのもの** で、狭めた
    /// 所は理由をここに書く。
    ///
    /// - 太さ: `strokeWeight` の説明は経路も細かさも限らない。ただし描く画素で 0.07 より細い線は、
    ///   縁の遊び (1/256) で 10% を越えて少なく出ることが分かっていて、この物差しの幅の約束の外に
    ///   置いている (``Amount/stretchedQuad`` の注釈)。そこで太さは描く画素で 0.07 以上を見る
    ///   (下回った入力は ``Probe/Outcome/skip``)。上は口の経路で分ける (``Amount/maxWeight``):
    ///   三角形の経路の縁には AA が無く、描く画素で 1 以上の太さは格子で丸まる (ADR-0039 決定 3)
    ///   ので出す画素で 1 まで。距離関数の経路の線と塗りは縁を面積で数えるので 4 まで見る —
    ///   回した形の縁 1 本の式 (#2991) は、描く画素で 1 に近い太さから先でしか通らない
    /// - 細かさ: `pixelDensity` は `(0, 1]` を受ける (`Canvas.swift` の検め)。出す面 128 が描く画素の
    ///   整数になる 1/128 刻みで選ぶ。0.25 より細かくない面は描く面が 32 画素未満になり、線の口が
    ///   見る列 (x = 54…74) が 5 列を切るので見ない
    ///   (縦の稜を持つ口は最初の列を切り上げるので、細かさ 0.25 で 4 列。#3385)
    /// - ずらし: 出す画素で `[0, 2)` の 2 次元。描く画素の格子の位相を、細かさ 0.5 でも 1 周期より先まで回る
    /// - 角度: `[0, π/2)`。正方形の格子は π/2 で元に戻る
    /// - 倍率: `[0.1, 1)`。固定の例の 0.1 と 0.25 を含む。0.1 未満は ``Amount/stretchedQuad`` の
    ///   縦の辺が出す面 (128) を越える
    /// - 矩形の輪郭の口 (``Amount/diagonalFoldedRect``) だけ、角の形 (`join`: 0 が `miter`・1 が `bevel`) と矩形の
    ///   幅 `[16, 120)`・高さ `[16, 40)` も振る (#3862)。額縁の外れは角の数え誤差と、縁が画素の中心とほぼ重なる行の数で
    ///   決まり、どちらも周の長さに対する割合が寸法で変わる。下端 16 は、細かさ 0.25 でも描く画素で辺が 4 以上
    ///   (額縁で組む下限・``Canvas/framesThinRect(width:height:weight:join:drawn:)``) になる長さ。上端は、45° に回しても
    ///   回さなくても形が出す面 (128) に収まる長さ。`round` の角は額縁で組まない (一般の細い輪郭の帯で組む) ので振らない
    /// - 丸い周の口 (``Amount/diagonalFoldedRing``・#3863) だけが、形の座標を足す (``ringAxes``)
    /// - 小さい矩形の輪郭の口 (``Amount/smallShaderRect``・``Amount/smallRect``・#3929) は、描く画素での短い辺・縦横比・
    ///   角の形・縦横同率の `scale` を足す (``smallRectAxes``)。短い辺は約束の下限 (``smallRectFloor``) から振る
    static func axes(for mouth: Amount) -> [ProbeAxis] {
        var axes = [
            ProbeAxis("weight", 0.07..<(mouth.maxWeight + 0.0001), simplest: 1),
            ProbeAxis("density", 0.25..<1.0001, simplest: 1, step: 1.0 / 128),
            ProbeAxis("dx", 0..<2, simplest: 0),
            ProbeAxis("dy", 0..<2, simplest: 0),
            ProbeAxis("angle", 0..<(Double.pi / 2), simplest: 0),
            ProbeAxis("squash", 0.1..<1, simplest: 0.5),
        ]
        if mouth == .diagonalFoldedRect {
            axes += [
                ProbeAxis("join", 0..<2, simplest: 0, step: 1),
                ProbeAxis("width", 16..<120, simplest: 40),
                ProbeAxis("height", 16..<40, simplest: 20),
            ]
        }
        if mouth == .diagonalFoldedRing { axes += ringAxes }
        if mouth.isSmallRect { axes += smallRectAxes }
        return axes
    }

    /// 小さい矩形の輪郭の口 (#3929) の形の座標。
    ///
    /// - 短い辺: `side` の [0, 1) から描く画素の短い辺を作る (``smallRectSide(_:)``)
    /// - 縦横比 (長い辺 / 短い辺): `[1, 2)`
    /// - 角の形 (`join`: 0 が `miter`・1 が `bevel`・2 が `round`)
    /// - 回した後に掛ける縦横同率の `scale`: `[0.5, 3)`。短い辺と太さは描く画素で同じ分布から選ぶ (出す画素の値を
    ///   `scale` で割って置く・``smallRectPose(_:)``)。縦横で倍率の違う変換と剪断は振らない
    static let smallRectAxes: [ProbeAxis] = [
        ProbeAxis("side", 0..<1, simplest: 0),
        ProbeAxis("aspect", 1..<2, simplest: 1.5),
        ProbeAxis("join", 0..<3, simplest: 0, step: 1),
        ProbeAxis("scale", 0.5..<3, simplest: 1),
    ]

    /// 生成した座標から、小さい矩形の輪郭の口の置き方を作る (``smallRectAxes``)。
    static func smallRectPose(_ input: ProbeInput) -> Pose {
        let density = input.float("density")
        var pose = Pose(
            weight: input.float("weight"), density: density, offset: SIMD2(input.float("dx"), input.float("dy")),
            angle: input.float("angle"), squash: 1)
        pose.join = [StrokeJoin.miter, .bevel, .round][Int(input["join"])]
        pose.scale = input.float("scale")
        pose.size =
            smallRectSize(side: smallRectSide(input.float("side")), aspect: input.float("aspect"), density: density)
            / pose.scale
        pose.weight /= pose.scale
        return pose
    }

    /// `side` の座標 `unit` ([0, 1)) から作る、描く画素での短い辺。
    ///
    /// - 半分 (`unit` < 0.5) は下限のすぐ上から 4 まで。額縁 (描く画素で辺 4 以上・
    ///   ``Canvas/framesThinRect(width:height:weight:join:drawn:)``) を通らず一般の細い輪郭の帯で組む区間で、
    ///   4 以上は ``Amount/diagonalFoldedRect`` も見る
    /// - 残りの半分は 4 から 10 まで。上端は、細かさ 0.25 でも長い辺 (縦横比 2 未満) が出す画素で 80 未満になり、
    ///   回しても形が出す面 (128) に収まる長さ
    /// - 下端は ``smallRectFloor`` より 0.01 だけ内側から始める。下限ちょうどは、出す画素へ割って描く画素へ掛け戻す
    ///   単精度の丸めで下限のすぐ下へ落ちうる (``isBelowSmallRectFloor(_:)``)
    static func smallRectSide(_ unit: Float) -> Float {
        let low = smallRectFloor + 0.01
        let knee = max(low, 4)
        return unit < 0.5 ? low + unit * 2 * (knee - low) : knee + (unit - 0.5) * 2 * (10 - knee)
    }

    /// 描く画素での短い辺 `side`・縦横比 `aspect` の矩形を、細かさ `density` で置く出す画素の幅と高さ。
    static func smallRectSize(side: Float, aspect: Float, density: Float) -> SIMD2<Float> {
        SIMD2(side * aspect, side) / density
    }

    /// 小さい矩形の輪郭の約束の下限 (描く画素での短い辺)。これ未満の形は約束の外 (#3929・ADR-0039 決定 6)。
    ///
    /// 値は ``smallRectTable()`` の表から読む (根拠の数は ADR-0039 決定 6)。2 つの経路で同じ値にするのは、経路は
    /// `shader()` の有無で切り替わり、書き手が選ぶものではないからである。額縁の下限 (描く画素で辺 4・
    /// ``Canvas/framesThinRect(width:height:weight:join:drawn:)``) とは別の値である。
    ///
    /// 定期の検査がこの値以上の形で ±25% を越えたら、値を上げずに Bug として起票する (ADR-0039 決定 6)。
    static let smallRectFloor: Float = 3

    /// 置き方 `pose` の矩形が、小さい矩形の輪郭の約束の下限 (``smallRectFloor``) 未満か。
    ///
    /// 量は名乗りの文 (ADR-0039 決定 6・`strokeWeight(_:)` の説明) と同じで、輪郭の中心線 (`rect` に渡した幅と高さ) の
    /// 短い方に `scale` と細かさを掛けた描く画素の長さ。太さは含めず、回転では変わらない。
    static func isBelowSmallRectFloor(_ pose: Pose) -> Bool {
        pose.size.min() * pose.scale * pose.density < smallRectFloor
    }

    /// 丸い周の口の形の座標 (#3863)。畳む境目 (描く画素で短い径 8・縦横比 0.5。``Canvas/ringFoldMinimumDiameter``・
    /// ``Canvas/ringFoldMinimumAspect``) のすぐ内側から振る。
    ///
    /// - 短い径: 描く画素で 8.02 から、出す画素の長い径が 100 (面 128 に収まる) か描く画素の短い径が 40 になるまでを、
    ///   `ringMinor` の [0, 1) で線形に選ぶ (``ringPose(_:density:)``)。境目の 8 ちょうどは単精度の特異値が境目の外へ
    ///   落ちうるので、0.02 だけ内側から始める
    /// - 縦横比: 0.502 から 1。同じ理由で 0.002 だけ内側から
    /// - 縦の倍率: 回転の内側に掛ける (``Amount/diagonalFoldedRing``)。0.5 から 1。描く画素で最も細い帯は太さ × 細かさ ×
    ///   倍率で、0.07 を割る置き方は見ない (``measurement(_:_:)``)。**小さい倍率 (0.01〜0.25) は生成で振らず、固定の例で
    ///   見る** (``squashedRingPoses``・鍵の検査 `rotationFreeKeyIgnoresOnlyTurns`)。0.01 まで振ると約束の外で飛ばす置き方が
    ///   約 1/3 に増え、見る件数が減るうえ、飛ばしすぎを止める門に seed しだいで掛かる (#3932 の 2 回目の反証)
    /// - 1 つ目の向き: `[0, π/2)`
    static let ringAxes: [ProbeAxis] = [
        ProbeAxis("ringMinor", 0..<1, simplest: 0),
        ProbeAxis("ringAspect", 0.502..<1.0001, simplest: 1),
        ProbeAxis("ringSquash", 0.5..<1.0001, simplest: 1),
        ProbeAxis("ringFirst", 0..<(Double.pi / 2), simplest: 0),
    ]

    /// 生成した座標から、丸い周の口の形を作る (``ringAxes``)。
    static func ringPose(_ input: ProbeInput, density: Float) -> Pose.Ring {
        let aspect = input.float("ringAspect")
        let largest = min(40, 100 * aspect * density)
        return Pose.Ring(
            minor: 8.02 + input.float("ringMinor") * (largest - 8.02), aspect: aspect,
            squash: input.float("ringSquash"), first: input.float("ringFirst"))
    }

    /// PR・queue で口ごとに回す件数 (固定の seed)。定期の検査は `MOKUME_PROBE_SCALE` で増やす。
    ///
    /// 生成に置き換える前の格子は、口ごとに太さ 3 × 細かさ 2 × ずらし 4 (回した口は 8) の 24〜48 回を
    /// 描いていた。同じ程度に収める (#3216 の条件 5)。
    static let generatedCases = 32

    /// 許容に収まるかを見る。許容は ±``Amount/tolerance`` で、多く出る側だけ #3242 の限界の範囲
    /// (``Amount/overshootAllowance(_:)``) まで広げる。
    static func judge(_ mouth: Amount, _ pose: Pose, measured: Double, expected: Double) -> Probe.Outcome {
        let over = max(mouth.tolerance, mouth.overshootAllowance(pose))
        if measured - expected > over * expected || expected - measured > mouth.tolerance * expected {
            return .fail("光の量 \(measured) (期待 \(expected)・許容 ±\(mouth.tolerance))")
        }
        return .pass
    }

    /// 判定の許容は ±25% で、#2172 の 45° の細い線の外れ (置く位置で ×0.71〜×1.41。動かすと目に見えて
    /// 明滅する) は赤に、±20% の外れは緑にする (#3859)。GPU を使わず、判定の関数だけを見る。
    /// 楕円の口も、#3242 の広げ幅が掛からない置き方 (描く画素での太さ 0.5・長さ 40) では同じ許容で見る。
    @Test("光の量の判定は ±25% で、#2172 の 45° の外れ (×0.71・×1.41) を赤にし、±20% は通す (#3859)")
    func judgeCatchesTheVisibleFlickerOf2172() {
        let pose = Pose(weight: 0.5, density: 1, offset: .zero, angle: .pi / 4, squash: 1)
        let cases: [(ratio: Double, passes: Bool)] = [(1.41, false), (0.71, false), (1.2, true), (0.8, true)]
        for mouth in [Amount.diagonalShaderLine, .diagonalLine, .diagonalEllipseAcross] {
            for (ratio, passes) in cases {
                let outcome = Self.judge(mouth, pose, measured: 10 * ratio, expected: 10)
                #expect((outcome == .pass) == passes, "\(mouth.rawValue): 期待の ×\(ratio) → \(outcome)")
            }
        }
    }

    /// 量の口を置き方 `pose` で描いて約束と比べる。生成する検査も固定の例も、ここを通る。
    @MainActor
    static func measure(_ mouth: Amount, _ pose: Pose) throws -> Probe.Outcome {
        guard let (measured, expected) = try measurement(mouth, pose) else { return .skip }
        return judge(mouth, pose, measured: measured, expected: expected)
    }

    /// #3242 の限界の退行を見る。**直さない限界なので、「直ったら知らせる」ではなく、限界より悪くならないことだけを見る**
    /// (``ExactEdgeCoverageTests`` の `thinEllipseLightKeepsContinuous` が、境目の跳びを main の値 0.26 より小さい 0.23 で
    /// 退行だけ見るのと同じ考え)。決定的な 1 例 (45° に回した太さ 1・細かさ 1・ずらし 0 の楕円。Across・Along とも
    /// 光の量は期待の ×1.227) が、広げ幅 (×1.35) の中で、さらに ×1.25 を越えない。×1.25 は広げ幅の中の悪化を拾う上限。
    @Test("#3242 の限界: 回した細い楕円の光の量は、いまの ×1.227 より悪くならない (上限 ×1.25)")
    func overshootOf3242StaysWithinItsLimit() throws {
        let pose = Pose(weight: 1, density: 1, offset: .zero, angle: .pi / 4, squash: 1)
        for mouth in [Amount.diagonalEllipseAcross, .diagonalEllipseAlong] {
            let (measured, expected) = try #require(try Self.measurement(mouth, pose))
            #expect(
                Self.judge(mouth, pose, measured: measured, expected: expected) == .pass,
                "\(mouth.rawValue): 光の量 \(measured) (期待 \(expected))")
            #expect(
                measured <= expected * 1.25,
                "\(mouth.rawValue): 光の量 \(measured) は期待 \(expected) の \(measured / expected) 倍 (上限 ×1.25)")
        }
    }

    /// 量の口を置き方 `pose` で描いて測った光の量と、約束の量。`nil` なら置き方が約束の外で、見ない。
    ///
    /// - Parameter ignoringFloor: 小さい矩形の輪郭の口で、約束の下限 (``smallRectFloor``) 未満の形も測る (表と、約束の外の
    ///   再現が描画を変えていないことを見るときだけ)
    @MainActor
    static func measurement(
        _ mouth: Amount, _ pose: Pose, ignoringFloor: Bool = false
    ) throws -> (measured: Double, expected: Double)? {
        let (weight, density) = (pose.weight, pose.density)
        // 描く画素での太さ。`scale` は小さい矩形の輪郭の口だけが 1 以外にする (``Pose/scale``)
        let drawn = Double(weight * pose.scale * density)
        // 描く画素で 0.07 より細い線は約束の外 (``axes`` の注釈)。丸い周の口は、縦の倍率で最も細る帯で測る
        if drawn * Double(pose.ring?.squash ?? 1) < 0.07 { return nil }
        // 描く画素で短い辺が下限未満の矩形の輪郭は約束の外 (``isBelowSmallRectFloor(_:)``)
        if mouth.isSmallRect, !ignoringFloor, Self.isBelowSmallRectFloor(pose) { return nil }
        // 点は描く画素で 1 画素より小さいときだけ見る。1 画素以上の点の形は経路ごとの
        // 量子化で、この約束の外 (ADR-0039 決定 3)。縦横で倍率の違う点は、面積の倍率で縮む
        let areaFactor = mouth.areaFactor(squash: pose.squash)
        let crossings = mouth.crossings(squash: pose.squash)
        if crossings == 0, drawn * areaFactor.squareRoot() >= 1 { return nil }
        // 三角形の経路の面全体で見る塗りも、描く画素で幅が 1 より細いときだけ見る (``Amount/fillArea``)。
        // 距離関数の経路の塗りは縁を面積で数えるので、太くても見る
        if mouth.fillArea != nil, !mouth.isDistanceField, drawn >= 1 { return nil }
        let canvas = try makeCanvas(density: density)
        try draw(on: canvas) {
            canvas.background(0)
            canvas.noFill()
            canvas.stroke(255)
            try mouth.draw(on: canvas, pose)
        }
        let pixels = try canvas.target.readPixels()
        if mouth == .diagonalFoldedRect || mouth.isSmallRect {
            // 額縁は周 × 太さ (どちらも `scale` を掛けた描く画素)。外の角は、面取りなら直角二等辺三角形 4 つ (太さ² / 2)、
            // 丸めなら 1 辺 太さ / 2 の正方形と 4 分円の差 4 つ (太さ² × (1 − π/4)) だけ欠ける
            let corners =
                switch pose.join {
                case .bevel: drawn * drawn / 2
                case .round: drawn * drawn * (1 - Double.pi / 4)
                default: 0.0
                }
            return (totalSum(pixels), pose.framePerimeter * Double(pose.scale * density) * drawn - corners)
        }
        if var area = mouth.fillArea {
            if mouth == .diagonalFoldedRing { area = pose.ringArea }
            let caps = mouth.roundCaps ? Double.pi * drawn * drawn / 4 : 0
            return (totalSum(pixels), area * drawn * Double(density) + caps)
        } else if crossings == 0 {
            return (totalSum(pixels), drawn * drawn * areaFactor)
        } else {
            return (
                columnSum(pixels, density: density, keepsInside: mouth.hasVerticalEdges), drawn * crossings)
        }
    }

    /// 太さ・面積の口が、細かさ・置く位置・角度・倍率によらず、描く画素での太さ (面積) ぶんの濃さで出る。
    ///
    /// 置き方は seed つきで生成する (#3216)。赤なら、縮めた置き方と seed を `[density seed=…]` で名乗る。
    /// 同じ赤は `MOKUME_PROBE_SEED=<その seed>` と `--filter` で、その 1 件だけを走らせて再現する。
    /// **±25% (``Amount/tolerance``) を越えたら Bug として起票する。それより小さい外れは追わない**
    /// (#3859)。#3242 の限界と同じ根で記録の範囲だけが狭かったときは、測り直して
    /// ``Amount/overshootAllowance(_:)`` の範囲を改訂し、根拠を `///` に足す。
    @Test(
        "太さ・面積の口は、細かさ・置く位置・角度・倍率によらず描く画素での太さ (面積) ぶんの濃さで出る",
        arguments: Amount.allCases)
    func amountKeepsItsWeight(_ mouth: Amount) throws {
        let report = try Probe.run(
            "density", suite: "DensityInvarianceTests", key: "amount/\(mouth)", axes: Self.axes(for: mouth),
            cases: Self.generatedCases
        ) { input in
            var pose = Pose(
                weight: input.float("weight"), density: input.float("density"),
                offset: SIMD2(input.float("dx"), input.float("dy")),
                angle: mouth.rotates ? input.float("angle") : 0,
                squash: mouth.squashes ? input.float("squash") : 1,
                ring: mouth == .diagonalFoldedRing ? Self.ringPose(input, density: input.float("density")) : nil)
            if mouth == .diagonalFoldedRect {
                pose.join = input["join"] >= 1 ? .bevel : .miter
                pose.size = SIMD2(input.float("width"), input.float("height"))
            }
            if mouth.isSmallRect { pose = Self.smallRectPose(input) }
            return try Self.measure(mouth, pose)
        }
        #expect(report.failure == nil, "\(mouth.rawValue): \(report.failure ?? "")")
        // 生成した置き方の大半が約束の外へ落ちると、探したと名乗りながら何も見ない
        #expect(report.ran * 2 >= report.ran + report.skipped, "\(mouth.rawValue): 見たのは \(report.ran) 件・約束の外 \(report.skipped) 件")
    }

    /// 固定の例: Bug を名乗る置き方の格子 (#3216 の条件 6)。
    ///
    /// 生成に置き換える前に、角度と倍率を固定の値で回していた行である。生成の範囲に含まれるが、
    /// 直した Bug の入力として名指しで残す。格子は置き換える前と同じ (太さ 3 × 細かさ 2 × ずらし)。
    struct FixedPose: Sendable, CustomTestStringConvertible {
        let mouth: Amount
        let angle: Float
        let squash: Float
        /// この置き方を直した Bug。
        let issue: Int

        var testDescription: String { "#\(issue) \(mouth.rawValue)・角度 \(angle)・倍率 \(squash)" }

        nonisolated static let all: [FixedPose] =
            [Amount.diagonalLine, .diagonalFill, .diagonalEllipseAcross, .diagonalEllipseAlong, .diagonalPoint].map {
                FixedPose(mouth: $0, angle: .pi / 4, squash: 1, issue: 2226)
            } + [
                FixedPose(mouth: .rotatedShaderPoint, angle: .pi / 4, squash: 1, issue: 1637),
                FixedPose(mouth: .diagonalShaderLine, angle: .pi / 4, squash: 1, issue: 2172),
                FixedPose(mouth: .diagonalRetained, angle: .pi / 4, squash: 1, issue: 2172),
                FixedPose(mouth: .diagonalFoldedRect, angle: .pi / 4, squash: 1, issue: 3733),
                FixedPose(mouth: .diagonalFoldedRing, angle: .pi / 4, squash: 1, issue: 3863),
                FixedPose(mouth: .diagonalSolidLine, angle: .pi / 4, squash: 1, issue: 3734),
                FixedPose(mouth: .diagonalRetainedSolid, angle: .pi / 4, squash: 1, issue: 3734),
                FixedPose(mouth: .diagonalBox, angle: .pi / 4, squash: 1, issue: 3734),
                FixedPose(mouth: .squashedShaderPoint, angle: 0, squash: 0.1, issue: 1637),
                FixedPose(mouth: .stretchedQuad, angle: 0, squash: 0.25, issue: 1637),
                FixedPose(mouth: .squashedQuad, angle: 0, squash: 0.1, issue: 1637),
                FixedPose(mouth: .rotatedFill, angle: .pi / 4, squash: 1, issue: 1934),
                FixedPose(mouth: .squashedFill, angle: 0, squash: 0.1, issue: 1934),
            ]
    }

    @Test("固定の例: 直した Bug の置き方の格子でも、描く画素での太さ (面積) ぶんの濃さで出る", arguments: FixedPose.all)
    func fixedPosesKeepTheirWeight(_ row: FixedPose) throws {
        var broken: [String] = []
        for weight in [Float(1), 0.5, 0.2] {
            for density in Self.densities {
                for offset in row.mouth.offsets {
                    let pose = Pose(
                        weight: weight, density: density, offset: SIMD2(0, offset), angle: row.angle, squash: row.squash)
                    if case .fail(let text) = try Self.measure(row.mouth, pose) {
                        broken.append("\(pose): \(text)")
                    }
                }
            }
        }
        #expect(broken.isEmpty, "\(row.testDescription): \(broken.joined(separator: " / "))")
    }

    /// 固定の例: #3745 の開いた端の位相。**同じ角度・細かさの帯で、縦のずらしを 1 周期ぶん振る。**
    ///
    /// 開いた端 (`.square`) を線に垂直に切っていた頃は、端の列が拾う画素の中心が置く位置で 0 か 1 個に振れ、描く画素で
    /// 短い線 (長さ 40 × 細かさ) では ±1 個が光の量の ±10% を越えた。行は #3745 の調査の表の 3 つ (定期の render が
    /// 見つけた 2 つの seed の角度・細かさと、45°・細かさ 0.25)。調査のモデルで、いまの組み方は ×1.105・×0.956・×1.131
    /// まで外れていた。太さ 1・横のずらし 0 で、ずらしは 0〜2.75 を 0.25 刻みに見る (細かさ 0.25 で描く画素の 1 周期を
    /// 越える)。
    nonisolated static let endPhaseRows: [(mouth: Amount, angle: Float, density: Float)] =
        [Amount.diagonalShaderLine, .diagonalRetained, .diagonalSolidLine, .diagonalRetainedSolid].flatMap { mouth in
            [
                (mouth, Float(0.81), Float(0.34375)), (mouth, Float(0.3556817963340136), Float(0.390625)),
                (mouth, Float.pi / 4, Float(0.25)),
            ]
        }

    @Test(
        "固定の例: 開いた四角い端の細い斜めの線は、縦のずらしを 1 周期振っても太さぶんの濃さで出る (#3745)",
        arguments: endPhaseRows)
    func openEndsKeepTheirWeightOverOnePhase(_ row: (mouth: Amount, angle: Float, density: Float)) throws {
        var broken: [String] = []
        for step in 0..<12 {
            let pose = Pose(
                weight: 1, density: row.density, offset: SIMD2(0, Float(step) * 0.25), angle: row.angle, squash: 1)
            if case .fail(let text) = try Self.measure(row.mouth, pose) { broken.append("\(pose): \(text)") }
        }
        #expect(broken.isEmpty, "\(row.mouth.rawValue): \(broken.joined(separator: " / "))")
    }

    /// 固定の例: #3748 の丸い端。**生成の検査 (`MOKUME_PROBE_FRESH=1`) が赤にした置き方を縮めたもの 4 つと、位相の格子。**
    ///
    /// 丸い端の片を線に垂直に切って置いていた頃は、片が拾う画素の中心が置く位置で 0〜2 個に振れ、縮めた置き方は
    /// ×1.100・×1.110・×0.870・×0.887 (並びの順) まで外れていた。4 つとも根は同じ (平面と立体の線が同じ切り方を
    /// 使う) なので、どの行にも 4 つ全部を置く。格子は太さ 1・横のずらし 0 で、縦のずらしを 0〜2.75 を 0.25 刻みに
    /// 振る (``endPhaseRows`` と同じ角度・細かさに π/4・0.5 を足した。π/4・0.25 は ×0.971 と ×1.109 の間を振れていた)。
    nonisolated static let roundEndPoses: [Pose] =
        [
            Pose(weight: 0.5380647, density: 0.2890625, offset: SIMD2(0.8241615, 1.0878799), angle: 0.68, squash: 1),
            Pose(weight: 1, density: 0.453125, offset: SIMD2(1.455342, 0), angle: 0.75088205, squash: 1),
            Pose(weight: 1, density: 0.34375, offset: SIMD2(0.81986403, 1.0226884), angle: 0.7411767, squash: 1),
            Pose(weight: 1, density: 0.2890625, offset: SIMD2(0.65769587, 0), angle: 0.7, squash: 1),
        ]
        + [
            (Float(0.81), Float(0.34375)), (0.3556817963340136, 0.390625), (.pi / 4, 0.25), (.pi / 4, 0.5),
        ].flatMap { angle, density in
            (0..<12).map {
                Pose(weight: 1, density: density, offset: SIMD2(0, Float($0) * 0.25), angle: angle, squash: 1)
            }
        }

    @Test(
        "固定の例: 丸い端の細い斜めの線も、置く位置によらず太さと丸い端の面積ぶんの濃さで出る (#3748)",
        arguments: [Amount.diagonalRoundShaderLine, .diagonalRoundRetained, .diagonalRoundSolidLine, .diagonalRoundRetainedSolid])
    func roundEndsKeepTheirWeight(_ mouth: Amount) throws {
        var broken: [String] = []
        for pose in Self.roundEndPoses {
            if case .fail(let text) = try Self.measure(mouth, pose) { broken.append("\(pose): \(text)") }
        }
        #expect(broken.isEmpty, "\(mouth.rawValue): \(broken.joined(separator: " / "))")
    }

    /// 固定の例: #3932 の鍵の丸めの境目。**PR #3931 の生成の検査が見つけた置き方 (細かさ 69/128 ≈ 0.539・回転の内側の縦の
    /// 倍率 ≈ 0.711) で、1 つ目を回さず、2 つ目を 1.279272 だけ回す。** 鍵を 1/4096 の格子に丸めていた頃は、大きさの対数
    /// (4096 倍) が 1 つ目で -4886.5、2 つ目で -4886.4995 と格子の境目の両側に落ち、2 つ目が畳まれずに直に組まれた
    /// (``NotFolded``)。縦の倍率は、1 つ目の対数がちょうど境目に来るよう二分法で選んだ値である。
    nonisolated static let roundingBoundaryRing = Pose(
        weight: 1, density: 69.0 / 128, offset: .zero, angle: 1.279272, squash: 1,
        ring: Pose.Ring(minor: 20, aspect: 0.8, squash: 0.7107762, first: 0))

    /// 固定の例: 回転の内側の縦の倍率が小さい細い丸い周 (#3932 の 2 回目の反証)。生成の範囲 (0.5〜1・``ringAxes``) の外の
    /// 0.1 と 0.25 で、約束の内 (描く画素で太さ × 細かさ < 1、最も細い帯 = 太さ × 細かさ × 倍率 ≥ 0.07) に入る
    /// 太さ 0.9・細かさ 1 で置く。2 つ目は 1 つ目の雛形に畳まれ (``NotFolded`` を投げない)、光の量は約束どおりに出る。
    /// 0.01 は約束の内に入る太さが描く画素で 1 を越えるので、鍵の検査 (`rotationFreeKeyIgnoresOnlyTurns`・
    /// `squashedRingsOfDifferentShapeDoNotFold`) だけで見る。
    nonisolated static let squashedRingPoses: [Pose] = [Float(0.1), 0.25].map {
        Pose(
            weight: 0.9, density: 1, offset: SIMD2(0.3, 0.7), angle: 0.7, squash: 1,
            ring: Pose.Ring(minor: 20, aspect: 0.8, squash: $0, first: 0.3))
    }

    @Test("固定の例: 縦の倍率が小さい細い丸い周も、回して置くと 1 つの雛形に畳まれ、約束どおりの光の量で出る (#3932)")
    func squashedRingsFoldAndKeepTheirWeight() throws {
        for pose in Self.squashedRingPoses {
            #expect(try Self.measure(.diagonalFoldedRing, pose) == .pass, "\(pose)")
        }
    }

    @Test("固定の例: 鍵の丸めの境目をまたぐ向きに置いた細い丸い周も、1 つの雛形に畳まれる (#3932)")
    func ringAcrossTheRoundingBoundaryFolds() throws {
        let pose = Self.roundingBoundaryRing
        #expect(try Self.measure(.diagonalFoldedRing, pose) == .pass, "\(pose)")
    }

    /// 回転だけが違う置き場所の畳みの鍵 (#3932)。``roundingBoundaryRing`` と同じ細かさで、回転の内側の縦の倍率 s を
    /// 0.01 から 1 まで 6 通りに振る。各 s で 2 つ目の向きを `[0, π/2)` に 256 通り振り、どの向きも 1 つ目と同じ鍵になる
    /// (完了条件 1)。
    ///
    /// 大きさ・縦の倍率を、同じ形とみなす幅 ε (``Canvas/rotationFreeKeyTolerance``) の 1.5 倍だけ変えた置き場所は別の鍵、
    /// 0.5 倍だけ変えた置き場所は同じ鍵になる (完了条件 2)。幅の 1.5 倍で見るので、幅を 2 倍に広げると赤になる。
    /// s = 0.01 は、成分ごとの絶対の差で比べていた頃に縦の倍率が数十 % 違っても同じ鍵になった所 (#3932 の反証) で、
    /// 格子に丸めていた頃も s∈[0.0092, 0.011) が同じ升に入っていた。
    @Test(
        "回転だけが違う置き場所は向きによらず同じ畳みの鍵になり、大きさ・縦横比が幅の外で違えば別の鍵のまま (#3932)",
        arguments: [Float(0.01), 0.1, 0.25, 0.5, 0.7107762, 1])
    func rotationFreeKeyIgnoresOnlyTurns(_ squash: Float) throws {
        let canvas = try Self.makeCanvas(density: Self.roundingBoundaryRing.density)
        // 幅は実装の定数を読まず、注釈が根拠を書いた値 (2⁻¹²) で持つ。定数を読むと、幅を広げても緑のまま
        let tolerance: Float = 1.0 / 4096
        try Self.draw(on: canvas) {
            @MainActor func fold(turn: Float, scale: Float = 1, squash: Float) -> Canvas.ThinFold {
                canvas.pushMatrix()
                canvas.rotate(turn)
                canvas.scale(scale, scale * squash)
                let drawn = canvas.drawnLinear(canvas.flatTransform.matrix)
                canvas.popMatrix()
                return Canvas.ThinFold(key: Canvas.rotationFreeKey(drawn), linear: .zero, widensAcrossTheLine: true)
            }
            let first = fold(turn: 0, squash: squash)
            let split = (0..<256).map { Float($0) * .pi / 512 }.filter { fold(turn: $0, squash: squash) != first }
            #expect(split.isEmpty, "縦の倍率 \(squash): 1 つ目と鍵が分かれた向き: \(split)")
            let (outside, inside) = (1 + 1.5 * tolerance, 1 + 0.5 * tolerance)
            #expect(fold(turn: 1.279272, scale: outside, squash: squash) != first, "縦の倍率 \(squash): 大きさを 1.5ε 変えても同じ鍵")
            #expect(fold(turn: 1.279272, squash: squash * outside) != first, "縦の倍率 \(squash): 縦の倍率を 1.5ε 変えても同じ鍵")
            #expect(fold(turn: 1.279272, scale: inside, squash: squash) == first, "縦の倍率 \(squash): 大きさを 0.5ε 変えると別の鍵")
            #expect(fold(turn: 1.279272, squash: squash * inside) == first, "縦の倍率 \(squash): 縦の倍率を 0.5ε 変えると別の鍵")
        }
    }

    /// 固定の例: 矩形の輪郭の口の、細いかの境目 (#3932 の反証)。**細かさ 0.5・太さ 1.9997998 (描く画素で 1 − 10⁻⁴ の
    /// すぐ下) の 40×20 の矩形を、1 つ目は回さず、2 つ目を 0.5292233 だけ回す。** 2 つ目は、最小の特異値で測ると
    /// 細くない (``Canvas/thinnestDrawnWeight(_:by:)`` が 1 に丸める) のに、行列式の平方根で測ると額縁で組める
    /// (``Canvas/framesThinRect(width:height:weight:join:drawn:)``)。鍵は 1 つ目が回転に依らない部分、2 つ目が無しに
    /// 分かれ、畳まれないのが実装どおりである。口の畳みの判定はこの置き方で畳みを求めない (求めると誤って赤になる)。
    nonisolated static let frameBoundaryRect = Pose(
        weight: 1.9997998, density: 0.5, offset: .zero, angle: 0.5292233, squash: 1)

    @Test("固定の例: 細いかの境目で 2 つ目だけ細くない矩形の輪郭は、畳まれなくても誤って赤にしない (#3932)")
    func rectOnTheThinBoundaryIsNotRequiredToFold() throws {
        let pose = Self.frameBoundaryRect
        #expect(try Self.measure(.diagonalFoldedRect, pose) == .pass, "\(pose)")
    }

    /// 固定の例: #3929 の再現。**細かさ 0.3203125 (描く面 41 画素) で、太さ 0.435512 の 6×4 の矩形の輪郭を、
    /// (64 + 1.397402, 64 + 1.3661197) に置いて 0.3848478 回す。** 描く画素で 1.92×1.28 の矩形で、短い辺が約束の下限
    /// (``smallRectFloor``) より短い。光の量は `shader()` を掛けた矩形 (三角形の経路) で期待の ×0.673、掛けない矩形
    /// (距離関数の経路) で ×1.291 と ±25% を越えるが、約束の外に置き、描画は変えない (#3929)。
    nonisolated static let smallRectOf3929 = Pose(
        weight: 0.435512, density: 0.3203125, offset: SIMD2(1.397402, 1.3661197), angle: 0.3848478, squash: 1,
        size: SIMD2(6, 4))

    @Test(
        "固定の例: #3929 の再現 (描く画素で 1.92×1.28 の矩形の細い輪郭) は約束の外で、光の量は ×0.673・×1.291 のまま",
        arguments: [Amount.smallShaderRect, .smallRect])
    func smallRectOf3929IsOutsideThePromise(_ mouth: Amount) throws {
        let pose = Self.smallRectOf3929
        #expect(try Self.measure(mouth, pose) == .skip, "\(mouth.rawValue): \(pose) が約束の内で判定された")
        // 描画を変えていないこと。直して光の量が揃ったら、この期待と ``smallRectFloor`` の見直しを同じ PR で行う
        let (measured, expected) = try #require(try Self.measurement(mouth, pose, ignoringFloor: true))
        let recorded = mouth == .smallShaderRect ? 0.673 : 1.291
        #expect(abs(measured / expected - recorded) < 0.005, "\(mouth.rawValue): 光の量は期待の ×\(measured / expected) (記録は ×\(recorded))")
    }

    /// 約束の下限 (``smallRectFloor``) の境目: 描く画素で短い辺が下限のすぐ下の矩形は測らず (約束の外)、下限ちょうどの
    /// 矩形は測って判定する。
    @Test("小さい矩形の輪郭は、描く画素で短い辺が下限未満なら約束の外、下限ちょうどなら約束の内で判定する (#3929)")
    func smallRectFloorSeparatesThePromise() throws {
        let floor = Self.smallRectFloor
        for mouth in [Amount.smallShaderRect, .smallRect] {
            var pose = Pose(weight: 0.5, density: 0.5, offset: SIMD2(0.3, 0.7), angle: 0.4, squash: 1)
            pose.size = Self.smallRectSize(side: floor.nextDown, aspect: 1.5, density: pose.density)
            #expect(try Self.measure(mouth, pose) == .skip, "\(mouth.rawValue): 下限のすぐ下 \(pose) を判定した")
            pose.size = Self.smallRectSize(side: floor, aspect: 1.5, density: pose.density)
            #expect(try Self.measure(mouth, pose) == .pass, "\(mouth.rawValue): 下限ちょうど \(pose) が約束の内で通らない")
        }
    }

    /// 約束の下限の値そのもの: ``smallRectFloor`` から導かず、名乗りの文 (ADR-0039 決定 6・`strokeWeight(_:)` の説明・
    /// changelog) の数をリテラルで書く。下限を動かすと、名乗りの文と同時にここを直すことになる。細かさ 1 で置くので、
    /// 出す画素と描く画素の行き来に丸めが入らない。
    @Test("小さい矩形の輪郭の約束の下限は、描く画素で短い辺 3 (2.99 は約束の外、3 は約束の内で判定する) (#3929)")
    func smallRectFloorIsThreeDrawnPixels() throws {
        for mouth in [Amount.smallShaderRect, .smallRect] {
            var pose = Pose(weight: 0.5, density: 1, offset: SIMD2(0.3, 0.7), angle: 0.4, squash: 1)
            pose.size = SIMD2(4.5, 2.99)
            #expect(try Self.measure(mouth, pose) == .skip, "\(mouth.rawValue): 短い辺 2.99 の \(pose) を判定した")
            pose.size = SIMD2(4.5, 3)
            #expect(try Self.measure(mouth, pose) == .pass, "\(mouth.rawValue): 短い辺 3 の \(pose) が約束の内で通らない")
        }
    }

    /// 生成する短い辺 (``smallRectSide(_:)``) は、どの細かさでも下端が約束の下限から落ちず、半分を下限から 4 までの
    /// 区間 (額縁を通らない小さい矩形) に置く。GPU を使わず、生成の式と下限の判定だけを見る。
    @Test("小さい矩形の口の生成は、下端が下限から落ちず、半分を下限〜4 に置く (#3929)")
    func smallRectSidesStartAboveTheFloorAndLeanBelowFour() {
        let low = Self.smallRectSide(0)
        for step in 32...128 {
            let density = Float(step) / 128
            for aspect: Float in [1, 1.5, 1.999] {
                for scale: Float in [0.5, 1, 1.7, 2.999] {
                    // ``smallRectPose(_:)`` と同じ置き方
                    var pose = Pose(weight: 0.5, density: density, offset: .zero, angle: 0, squash: 1)
                    pose.scale = scale
                    pose.size = Self.smallRectSize(side: low, aspect: aspect, density: density) / scale
                    #expect(!Self.isBelowSmallRectFloor(pose), "生成の下端 \(low) が下限の外へ落ちた: \(pose)")
                }
            }
        }
        for unit: Float in [0, 0.1, 0.25, 0.4, 0.499] {
            let side = Self.smallRectSide(unit)
            #expect(side >= Self.smallRectFloor && side < 4, "side=\(unit) → \(side) が下限〜4 の外")
        }
        for unit: Float in [0.5, 0.75, 0.999] {
            let side = Self.smallRectSide(unit)
            #expect(side >= 4 && side < 10, "side=\(unit) → \(side) が 4〜10 の外")
        }
    }

    /// 表: 小さい矩形の細い輪郭の光の量 (期待との比) を、描く画素での短い辺の区間ごとに測る (#3929)。
    /// **`MOKUME_SMALL_RECT_TABLE=1` のときだけ走り、表を `MOKUME_SMALL_RECT_TABLE_OUT` のファイルへ書く** (区間 × 件数ぶん
    /// 描くので、PR・queue では回さない)。
    ///
    /// 区間ごとに、短い辺を区間から、縦横比を `[1, 2)`、太さ (出す画素) を `[0.07, 1)`、細かさを 0.25〜1 (1/128 刻み)、
    /// 角度を `[0, π/2)`、ずらしを `[0, 2)²` から選び、`MOKUME_SMALL_RECT_SAMPLES` 件 (既定 100) を測る。描く画素での太さが
    /// 0.07 未満の置き方は選び直す。区間の端は `MOKUME_SMALL_RECT_EDGES` (`2,2.5,3` の形) で替えられる。seed は固定で、
    /// `MOKUME_PROBE_FRESH=1` なら実行ごとに新しい。区間ごとの最小と最大の比と、その置き方を出す。``smallRectFloor`` は
    /// この表から読む。
    ///
    /// 角の形は `MOKUME_SMALL_RECT_JOIN` (`miter`・`bevel`・`round`。既定 `miter`) で、回した後に掛ける縦横同率の
    /// `scale` は `MOKUME_SMALL_RECT_SCALE` (`0.5,3` の形の範囲。既定 1) で替えられる。`scale` を掛けても、短い辺と
    /// 太さは描く画素で同じ分布から選ぶ (出す画素の値を `scale` で割って置く)。
    @Test(
        "表: 小さい矩形の細い輪郭の光の量を、描く画素での短い辺ごとに測る (#3929)",
        .enabled(if: ProcessInfo.processInfo.environment["MOKUME_SMALL_RECT_TABLE"] == "1", "表を出すときだけ走る"))
    func smallRectTable() throws {
        let environment = ProcessInfo.processInfo.environment
        // 端末の出力は検査の出力と混ざって切れうるので、ファイルへ書く。描く前に書き先を確かめる
        let path = try #require(environment["MOKUME_SMALL_RECT_TABLE_OUT"], "表を書くファイルを MOKUME_SMALL_RECT_TABLE_OUT で渡す")
        let samples = environment["MOKUME_SMALL_RECT_SAMPLES"].flatMap { Int($0) } ?? 100
        let seed: UInt64 = environment["MOKUME_PROBE_FRESH"] == "1" ? .random(in: .min ... .max) : 0x3929
        let edges =
            environment["MOKUME_SMALL_RECT_EDGES"].map { $0.split(separator: ",").compactMap { Float($0) } }
            ?? [1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 2.75, 3, 3.5, 4, 6, 10]
        let join: StrokeJoin =
            switch environment["MOKUME_SMALL_RECT_JOIN"] {
            case "bevel": .bevel
            case "round": .round
            default: .miter
            }
        let scales = environment["MOKUME_SMALL_RECT_SCALE"].map { $0.split(separator: ",").compactMap { Float($0) } }
        let scale = try scales.map { bounds in
            try #require(bounds.count == 2 && 0 < bounds[0] && bounds[0] < bounds[1], "MOKUME_SMALL_RECT_SCALE は `下端,上端`")
            return bounds[0]..<bounds[1]
        }
        // 2 つの口を 1 つの検査で順に測り、表を 1 つのファイルへ 1 度に書く
        var lines: [String] = []
        for mouth in [Amount.smallShaderRect, .smallRect] {
            lines += try Self.smallRectRows(mouth, edges: edges, samples: samples, seed: seed, join: join, scale: scale)
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// ``smallRectTable()`` の 1 つの口の表。`scale` が `nil` なら `scale` を掛けない。
    @MainActor
    static func smallRectRows(
        _ mouth: Amount, edges: [Float], samples: Int, seed: UInt64, join: StrokeJoin = .miter,
        scale: Range<Float>? = nil
    ) throws -> [String] {
        var random = ProbeRandom(seed: seed)
        func unit() -> Float { Float(random.nextUnit()) }
        let scaleText = scale.map { "・scale [\($0.lowerBound), \($0.upperBound))" } ?? ""
        var lines = ["\(mouth.rawValue)・角 \(join)\(scaleText)・seed 0x\(String(seed, radix: 16))・区間ごと \(samples) 件"]
        for (low, high) in zip(edges, edges.dropFirst()) {
            var (lowest, highest) = (Double.infinity, -Double.infinity)
            var (lowestPose, highestPose) = ("", "")
            var over = 0
            for _ in 0..<samples {
                var pose: Pose
                repeat {
                    let density = (32 + Float(Int(unit() * 97))) / 128
                    pose = Pose(
                        weight: 0.07 + unit() * 0.93, density: density, offset: SIMD2(unit() * 2, unit() * 2),
                        angle: unit() * .pi / 2, squash: 1)
                } while pose.weight * pose.density < 0.07
                pose.join = join
                pose.size = Self.smallRectSize(side: low + unit() * (high - low), aspect: 1 + unit(), density: pose.density)
                if let scale {
                    pose.scale = scale.lowerBound + unit() * (scale.upperBound - scale.lowerBound)
                    pose.weight /= pose.scale
                    pose.size /= pose.scale
                }
                let (measured, expected) = try #require(try Self.measurement(mouth, pose, ignoringFloor: true))
                let ratio = measured / expected
                if abs(ratio - 1) > mouth.tolerance { over += 1 }
                if ratio < lowest { (lowest, lowestPose) = (ratio, "\(pose)") }
                if ratio > highest { (highest, highestPose) = (ratio, "\(pose)") }
            }
            lines.append(
                "[\(low), \(high))\t×\(String(format: "%.3f", lowest))\t×\(String(format: "%.3f", highest))\t±25% 越え \(over)/\(samples)"
                    + "\t最小: \(lowestPose)\t最大: \(highestPose)")
        }
        return lines
    }

    /// 矩形のほかの小さい閉じた輪郭 (#4078)。どれも一般の細い輪郭の帯 (`thinCarving`) を通る。
    enum SmallClosedShape: String, CaseIterable, Sendable {
        case ellipse
        case triangle
        case quad
        /// `beginShape` の閉じた 5 角形
        case polygon
        /// 4 つの角を同じ半径で丸めた `rect`
        case roundedRect
    }

    /// 小さい閉じた輪郭の置き方 (#4078)。大きさは描く画素で選び、出す画素へは細かさで割って置く。
    struct SmallClosedPose: Sendable, CustomStringConvertible {
        var shape: SmallClosedShape
        /// 太さ・細かさ・ずらし・角度・角の形 (``Pose`` の同じ名前の値)
        var base: Pose
        /// 囲む矩形 (回す前) の短い辺 (描く画素)。楕円は短い径
        var side: Float
        /// 囲む矩形の長い辺 / 短い辺 (`[1, 2)`)
        var aspect: Float
        /// 三角形の頂点の横の位置・平行四辺形のずれ (`[-0.5, 0.5)`)
        var skew: Float
        /// 角丸の半径 / 短い辺の半分 (`[0.1, 1)`)
        var round: Float

        var description: String {
            "\(shape)・短い辺 \(side)・縦横比 \(aspect)・ずれ \(skew)・角丸 \(round)・\(base)"
        }

        /// 出す画素での幅と高さ (囲む矩形)。
        var size: SIMD2<Float> { SIMD2(side * aspect, side) / base.density }

        /// 多角形の頂点 (出す画素・中心が原点・回す前)。曲線の形は `nil`。
        var vertices: [SIMD2<Float>]? {
            let (w, h) = (size.x, size.y)
            switch shape {
            case .triangle:
                return [SIMD2(-w / 2, h / 2), SIMD2(w / 2, h / 2), SIMD2(skew * w, -h / 2)]
            case .quad:
                // 囲む矩形にちょうど収まる平行四辺形
                let t = abs(skew) * w / 2
                return [SIMD2(-w / 2 + t, -h / 2), SIMD2(w / 2, -h / 2), SIMD2(w / 2 - t, h / 2), SIMD2(-w / 2, h / 2)]
            case .polygon:
                // 正 5 角形を、囲む矩形にちょうど収まるよう縦横に伸ばす
                let unit = (0..<5).map { k -> SIMD2<Float> in
                    let a = 2 * Float.pi * Float(k) / 5 - .pi / 2
                    return SIMD2(cos(a), sin(a))
                }
                let (lo, hi) = (unit.reduce(unit[0], simd_min), unit.reduce(unit[0], simd_max))
                return unit.map { ($0 - (lo + hi) / 2) / (hi - lo) * SIMD2(w, h) }
            case .ellipse, .roundedRect:
                return nil
            }
        }

        /// 中心線の周の長さ (出す画素)。
        var perimeter: Double {
            let (w, h) = (Double(size.x), Double(size.y))
            switch shape {
            case .ellipse:
                let (a, b) = (w / 2, h / 2)
                return Double.pi * (3 * (a + b) - ((3 * a + b) * (a + 3 * b)).squareRoot())
            case .roundedRect:
                let r = Double(round) * h / 2
                return 2 * (w + h) - 8 * r + 2 * Double.pi * r
            default:
                let points = vertices ?? []
                return zip(points, points.dropFirst() + points.prefix(1)).reduce(0) {
                    $0 + Double(simd_length($1.1 - $1.0))
                }
            }
        }

        /// 期待する光の量 (描く画素の和)。周 × 太さから、多角形の角の外側が尖りより欠ける分を引く。
        ///
        /// 外角 φ の角で、外側の縁を延ばした尖り (面積 h² tan(φ/2)・h は半分の太さ) に対し、`bevel` は三角形
        /// (h² sin φ / 2)、`round` は扇 (h² φ / 2)、`miter` は尖りが角から太さ × √2 / 2 より先へ出る (φ > π/2) とき
        /// その位置で切った分だけ欠ける (`strokeJoin(_:)` の説明)。内側の重なりは数えない (矩形の表 ``smallRectRows`` と同じ)。
        var expected: Double {
            let drawn = Double(base.weight * base.density)
            var total = perimeter * Double(base.density) * drawn
            guard let points = vertices else { return total }
            let h = drawn / 2
            for index in points.indices {
                let previous = points[(index + points.count - 1) % points.count]
                let next = points[(index + 1) % points.count]
                let (a, b) = (simd_normalize(points[index] - previous), simd_normalize(next - points[index]))
                let phi = Double(acos(max(-1, min(1, simd_dot(a, b)))))
                let spike = h * h * tan(phi / 2)
                let kept: Double
                switch base.join {
                case .bevel: kept = h * h * sin(phi) / 2
                case .round: kept = h * h * phi / 2
                default:
                    if phi <= Double.pi / 2 {
                        kept = spike
                    } else {
                        // 二等分線を x 軸に、尖り (h / cos(φ/2), 0) の手前 L = √2 h で切る。切り落とすのは 2 つの小さい三角形
                        let (c, s) = (cos(phi / 2), sin(phi / 2))
                        let (tip, cut, ax, ay) = (h / c, 2.0.squareRoot() * h, h * c, h * s)
                        kept = spike - (tip - cut) * (tip - cut) * ay / (tip - ax)
                    }
                }
                total -= spike - kept
            }
            return total
        }

        @MainActor
        func draw(on canvas: Canvas, shaded: Bool) throws {
            if shaded { canvas.shader(try Amount.plainShader(canvas)) }
            canvas.strokeWeight(base.weight)
            canvas.strokeJoin(base.join)
            canvas.translate(base.offset.x, 0)
            canvas.translate(64, 64 + base.offset.y)
            canvas.rotate(base.angle)
            let (w, h) = (size.x, size.y)
            switch shape {
            case .ellipse: canvas.ellipse(0, 0, w, h)
            case .roundedRect: canvas.rect(-w / 2, -h / 2, w, h, round * h / 2)
            case .triangle:
                let p = vertices!
                canvas.triangle(p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y)
            case .quad:
                let p = vertices!
                canvas.quad(p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y, p[3].x, p[3].y)
            case .polygon:
                canvas.beginShape()
                for p in vertices! { canvas.vertex(p.x, p.y) }
                canvas.endShape(.close)
            }
        }
    }

    /// 表: 矩形のほかの小さい閉じた輪郭の細い輪郭の光の量 (期待との比) を、描く画素での短い辺 (短い径) の区間ごとに測る
    /// (#4078)。**`MOKUME_SMALL_CLOSED_TABLE=1` のときだけ走り、表を `MOKUME_SMALL_CLOSED_TABLE_OUT` のファイルへ書く**。
    ///
    /// 置き方は ``smallClosedKeepsItsWeight(_:shaded:)`` と同じ座標 (``smallClosedAxes``) から引き、短い辺だけを区間の中で
    /// 選ぶ。約束の下限 (``smallClosedFloor(_:)``) は、この表の裾から決める。裾は 1 つの seed の数百件には出ないので、
    /// 独立した seed を並べて (`MOKUME_SMALL_CLOSED_SEEDS`。既定 4) 区間・seed ごとに `MOKUME_SMALL_CLOSED_SAMPLES` 件
    /// (既定 1,000) を引く。`MOKUME_PROBE_FRESH=1` なら実行ごとに新しい seed になる。形は `MOKUME_SMALL_CLOSED_SHAPES` に
    /// `ellipse,triangle` の形で、区間の端は `MOKUME_SMALL_CLOSED_EDGES` で絞れる。
    @Test(
        "表: 矩形のほかの小さい閉じた輪郭の細い輪郭の光の量を、描く画素での短い辺ごとに測る (#4078)",
        .enabled(if: ProcessInfo.processInfo.environment["MOKUME_SMALL_CLOSED_TABLE"] == "1", "表を出すときだけ走る"))
    func smallClosedTable() throws {
        let environment = ProcessInfo.processInfo.environment
        let path = try #require(
            environment["MOKUME_SMALL_CLOSED_TABLE_OUT"], "表を書くファイルを MOKUME_SMALL_CLOSED_TABLE_OUT で渡す")
        let samples = environment["MOKUME_SMALL_CLOSED_SAMPLES"].flatMap { Int($0) } ?? 1000
        let seeds = environment["MOKUME_SMALL_CLOSED_SEEDS"].flatMap { Int($0) } ?? 4
        let edges =
            environment["MOKUME_SMALL_CLOSED_EDGES"].map { $0.split(separator: ",").compactMap { Float($0) } }
            ?? [3, 3.5, 4, 4.5, 5, 5.5, 6, 8, 10]
        let shapes =
            environment["MOKUME_SMALL_CLOSED_SHAPES"].map { $0.split(separator: ",").compactMap { SmallClosedShape(rawValue: String($0)) } }
            ?? SmallClosedShape.allCases
        var lines: [String] = []
        for shape in shapes {
            for shaded in [true, false] {
                lines += try Self.smallClosedRows(shape, shaded: shaded, edges: edges, seeds: seeds, samples: samples)
                try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
    }

    /// ``smallClosedTable()`` の 1 つの形と経路の表。
    @MainActor
    static func smallClosedRows(
        _ shape: SmallClosedShape, shaded: Bool, edges: [Float], seeds: Int, samples: Int
    ) throws -> [String] {
        let fresh = ProcessInfo.processInfo.environment["MOKUME_PROBE_FRESH"] == "1"
        var lines = [
            "\(shape)・\(shaded ? "shader() あり" : "shader() なし")・\(fresh ? "新しい" : "固定の") seed \(seeds) 個・区間と seed ごとに \(samples) 件"
        ]
        for (low, high) in zip(edges, edges.dropFirst()) {
            var poses: [SmallClosedPose] = []
            var ends: [Int] = []
            for seed in 0..<seeds {
                _ = Probe.run(
                    "density", suite: "DensityInvarianceTests", key: "smallClosedTable/\(shape)/\(low)/\(seed)",
                    axes: smallClosedAxes, cases: samples, environment: fresh ? ["MOKUME_PROBE_FRESH": "1"] : [:]
                ) { input in
                    var pose = smallClosedPose(shape, input)
                    pose.side = low + input.float("side") * (high - low)
                    guard pose.base.weight * pose.base.density >= 0.07 else { return .skip }
                    poses.append(pose)
                    return .pass
                }
                ends.append(poses.count)
            }
            let ratios = try smallClosedRatios(poses, shaded: shaded)
            let over = ratios.indices.filter { abs(ratios[$0] - 1) > 0.25 }
            let perSeed = zip([0] + ends, ends).map { start, end in over.count { (start..<end).contains($0) } }
            let largest = over.map { poses[$0].side }.max().map { "\($0)" } ?? "なし"
            let lowest = try #require(ratios.indices.min { ratios[$0] < ratios[$1] })
            let highest = try #require(ratios.indices.max { ratios[$0] < ratios[$1] })
            lines.append(
                "[\(low), \(high))\t×\(String(format: "%.3f", ratios[lowest]))\t×\(String(format: "%.3f", ratios[highest]))"
                    + "\t±25% 越え \(over.count)/\(poses.count) (seed ごとに \(perSeed)・越えた短い辺の最大 \(largest))"
                    + "\t最小: \(poses[lowest])\t最大: \(poses[highest])")
        }
        return lines
    }

    /// 置き方ごとの光の量の、約束の量に対する比 (`poses` と同じ順)。
    ///
    /// 細かさの同じ置き方を、1 枚の面に出す画素 ``size`` 四方の区画で並べて描く。細かさは 1/``size`` 刻み
    /// (``smallClosedAxes``) なので、区画の原点は描く画素の格子に乗り、1 つずつ描いたとき (``smallClosedMeasurement``) と
    /// 格子の位相が同じになる。ただし区画の原点を足した座標は単精度で丸まるので、画素の境目に乗った縁は隣の画素へ移りうる。
    /// 1 つの置き方の値を記録するときは、1 つずつ描いて測り直す。
    @MainActor
    static func smallClosedRatios(_ poses: [SmallClosedPose], shaded: Bool) throws -> [Double] {
        let columns = 8
        let gpu = try RenderDevice()
        var ratios = [Double](repeating: 0, count: poses.count)
        for (density, indices) in Dictionary(grouping: poses.indices, by: { poses[$0].base.density }) {
            for start in stride(from: 0, to: indices.count, by: columns * columns) {
                let chunk = indices[start..<min(start + columns * columns, indices.count)]
                // 面を 1 枚ごとに手放す。まとめて測ると、手放すまでの面が数 GB まで溜まる
                try autoreleasepool {
                    let output = try RenderTarget(gpu: gpu, width: size * columns, height: size * columns)
                    let canvas = try Canvas(output: output, gpu: gpu, pixelDensity: density, upscale: .spatial)
                    try draw(on: canvas) {
                        canvas.background(0)
                        canvas.noFill()
                        canvas.stroke(255)
                        for (cell, index) in chunk.enumerated() {
                            canvas.pushMatrix()
                            canvas.translate(Float(cell % columns * size), Float(cell / columns * size))
                            try poses[index].draw(on: canvas, shaded: shaded)
                            canvas.popMatrix()
                        }
                    }
                    let pixels = try canvas.target.readPixels()
                    let side = Int(Float(size) * density)
                    for (cell, index) in chunk.enumerated() {
                        let (left, top) = (cell % columns * side, cell / columns * side)
                        var total = 0.0
                        for y in top..<(top + side) {
                            for x in left..<(left + side) { total += Double(pixels.components[(y * pixels.width + x) * 4]) }
                        }
                        ratios[index] = total / poses[index].expected
                    }
                }
            }
        }
        return ratios
    }

    /// 1 枚の面に並べて描いた光の量 (``smallClosedRatios(_:shaded:)``) は、1 つずつ描いた光の量と、画素の境目に乗った縁を
    /// 除いて同じになる。区画の位置や格子の位相を取り違えると、大半の置き方で値が離れる。
    @Test(
        "小さい閉じた輪郭の表は、並べて描いても、1 つずつ描いたときと同じ光の量を測る",
        arguments: SmallClosedShape.allCases, [true, false])
    func smallClosedRatiosMatchSingleDrawing(_ shape: SmallClosedShape, shaded: Bool) throws {
        var poses: [SmallClosedPose] = []
        _ = Probe.run(
            "density", suite: "DensityInvarianceTests", key: "smallClosedRatios/\(shape)", axes: Self.smallClosedAxes, cases: 12
        ) { input in
            var pose = Self.smallClosedPose(shape, input)
            // 同じ面に並ぶように、細かさを 2 通りに揃える
            pose.base.density = input["density"] < 0.625 ? 0.3359375 : 0.7265625
            pose.base.weight = max(pose.base.weight, 0.3)
            poses.append(pose)
            return .pass
        }
        var gaps: [Double] = []
        for (pose, ratio) in zip(poses, try Self.smallClosedRatios(poses, shaded: shaded)) {
            let (measured, expected) = try #require(try Self.smallClosedMeasurement(pose, shaded: shaded, ignoringFloor: true))
            gaps.append(abs(ratio - measured / expected))
            #expect(gaps.last! < 0.05, "\(pose): 並べて ×\(ratio)・1 つで ×\(measured / expected)")
        }
        #expect(gaps.count { $0 < 0.005 } * 4 >= gaps.count * 3, "1 つずつ描いた値と離れた置き方が多い: \(gaps)")
    }

    /// 小さい閉じた輪郭の約束の下限 (描く画素での短い辺・``SmallClosedPose/side``)。これ未満の形は約束の外
    /// (#4105・#4207・ADR-0039 決定 6)。`shader()` のあり・なしは同じ値にする (``smallRectFloor`` と同じ理由)。
    ///
    /// 値は ``smallClosedTable()`` を複数の seed で測った裾から決める。三角形の短い辺は囲む矩形 (回す前) の短い辺で、
    /// 尖った三角形の実際の幅はそれより細い。
    ///
    /// 測った値は、これ以上の形が必ず ±25% に収まることの証明ではない。定期の検査がこの値以上の形で ±25% を越えたら、
    /// 値を上げて赤を消さずに Bug として起票する。値を上げるか描き方を直すかは、測った値を見てメンテナが決める。
    static func smallClosedFloor(_ shape: SmallClosedShape) -> Float {
        shape == .triangle ? 5.5 : 4.5
    }

    /// 小さい閉じた輪郭の生成の座標 (#4105)。太さ・細かさ・ずらし・角度は ``axes(for:)`` と同じ範囲。
    ///
    /// - 短い辺: `side` の [0, 1) から、形の下限のすぐ上から 10 までを、下限の近くを濃く作る (``smallClosedSide(_:floor:)``)
    /// - 縦横比 `[1, 2)`・三角形の頂点と平行四辺形のずれ `[-0.5, 0.5)`・角丸の半径 (短い辺の半分の `[0.1, 1)`)・
    ///   角の形 (0 が `miter`・1 が `bevel`・2 が `round`)。表 (``smallClosedRows``) と同じ範囲
    static let smallClosedAxes: [ProbeAxis] = [
        ProbeAxis("weight", 0.07..<1.0001, simplest: 1),
        ProbeAxis("density", 0.25..<1.0001, simplest: 1, step: 1.0 / 128),
        ProbeAxis("dx", 0..<2, simplest: 0),
        ProbeAxis("dy", 0..<2, simplest: 0),
        ProbeAxis("angle", 0..<(Double.pi / 2), simplest: 0),
        ProbeAxis("side", 0..<1, simplest: 0),
        ProbeAxis("aspect", 1..<2, simplest: 1.5),
        ProbeAxis("skew", -0.5..<0.5, simplest: 0),
        ProbeAxis("round", 0.1..<1, simplest: 0.5),
        ProbeAxis("join", 0..<3, simplest: 0, step: 1),
    ]

    /// `side` の座標 `unit` ([0, 1)) から作る、描く画素での短い辺。半分を下限のすぐ上の 1 画素の幅に、残りをそこから 10 までに
    /// 割り当てる。約束を割る置き方は下限の近くに集まるので、下限の値によらず同じ幅を濃く見る。下端は下限の 0.01 内側から
    /// 始める。
    static func smallClosedSide(_ unit: Float, floor: Float) -> Float {
        let low = floor + 0.01
        let knee = floor + 1
        return unit < 0.5 ? low + unit * 2 * (knee - low) : knee + (unit - 0.5) * 2 * (10 - knee)
    }

    /// 生成した座標から、小さい閉じた輪郭の置き方を作る (``smallClosedAxes``)。
    static func smallClosedPose(_ shape: SmallClosedShape, _ input: ProbeInput) -> SmallClosedPose {
        var base = Pose(
            weight: input.float("weight"), density: input.float("density"),
            offset: SIMD2(input.float("dx"), input.float("dy")), angle: input.float("angle"), squash: 1)
        base.join = [StrokeJoin.miter, .bevel, .round][Int(input["join"])]
        return SmallClosedPose(
            shape: shape, base: base, side: smallClosedSide(input.float("side"), floor: smallClosedFloor(shape)),
            aspect: input.float("aspect"), skew: input.float("skew"), round: input.float("round"))
    }

    /// 小さい閉じた輪郭を置き方 `pose` で描いて測った光の量と、約束の量 (``SmallClosedPose/expected``)。`nil` なら置き方が
    /// 約束の外で、見ない: 描く画素での太さが 0.07 未満 (``axes(for:)`` の注釈) か、短い辺が形の下限 (``smallClosedFloor(_:)``)
    /// 未満 (`ignoringFloor` なら測る)。
    @MainActor
    static func smallClosedMeasurement(
        _ pose: SmallClosedPose, shaded: Bool, ignoringFloor: Bool = false
    ) throws -> (measured: Double, expected: Double)? {
        if pose.base.weight * pose.base.density < 0.07 { return nil }
        if !ignoringFloor, pose.side < smallClosedFloor(pose.shape) { return nil }
        let canvas = try makeCanvas(density: pose.base.density)
        try draw(on: canvas) {
            canvas.background(0)
            canvas.noFill()
            canvas.stroke(255)
            try pose.draw(on: canvas, shaded: shaded)
        }
        return (totalSum(try canvas.target.readPixels()), pose.expected)
    }

    /// 小さい閉じた輪郭を置き方 `pose` で描いて、約束 (±25%) と比べる。
    @MainActor
    static func measureSmallClosed(_ pose: SmallClosedPose, shaded: Bool) throws -> Probe.Outcome {
        guard let (measured, expected) = try smallClosedMeasurement(pose, shaded: shaded) else { return .skip }
        if abs(measured - expected) > 0.25 * expected {
            return .fail("光の量 \(measured) (期待 \(expected)・許容 ±0.25)")
        }
        return .pass
    }

    /// 矩形のほかの小さい閉じた輪郭 (``SmallClosedShape``) の細い輪郭も、形の下限 (``smallClosedFloor(_:)``) 以上の大きさでは、
    /// 細かさ・置く位置・角度・角の形によらず周 × 太さぶんの光の量 (±25%) で出る (#4105・ADR-0039 決定 6)。
    /// 赤の読み方と再現は ``amountKeepsItsWeight(_:)`` と同じ。
    @Test(
        "小さい閉じた輪郭の細い輪郭は、形の下限 (三角形 5.5・ほか 4.5) 以上の短い辺で、周 × 太さぶんの濃さで出る",
        arguments: SmallClosedShape.allCases, [true, false])
    func smallClosedKeepsItsWeight(_ shape: SmallClosedShape, shaded: Bool) throws {
        let report = try Probe.run(
            "density", suite: "DensityInvarianceTests", key: "smallClosed/\(shape)/\(shaded ? "shaded" : "plain")",
            axes: Self.smallClosedAxes, cases: Self.generatedCases
        ) { input in
            try Self.measureSmallClosed(Self.smallClosedPose(shape, input), shaded: shaded)
        }
        #expect(report.failure == nil, "\(shape)・shader() \(shaded): \(report.failure ?? "")")
        #expect(report.ran * 2 >= report.ran + report.skipped, "\(shape): 見たのは \(report.ran) 件・約束の外 \(report.skipped) 件")
    }

    /// 光の量が ±25% を割った小さい閉じた輪郭と、その光の量の比の記録。
    struct SmallClosedCounterexample: Sendable, CustomTestStringConvertible {
        var pose: SmallClosedPose
        var shaded: Bool
        /// 約束の量に対する光の量の比の記録
        var ratio: Double

        nonisolated init(
            _ shape: SmallClosedShape, shaded: Bool, ratio: Double, side: Float, weight: Float, density: Float,
            offset: SIMD2<Float>, angle: Float, aspect: Float, skew: Float = 0, round: Float = 0.5, join: StrokeJoin = .miter
        ) {
            var base = Pose(weight: weight, density: density, offset: offset, angle: angle, squash: 1)
            base.join = join
            pose = SmallClosedPose(shape: shape, base: base, side: side, aspect: aspect, skew: skew, round: round)
            (self.shaded, self.ratio) = (shaded, ratio)
        }

        var testDescription: String { "\(pose.shape)・短い辺 \(pose.side)・shader() \(shaded)・×\(ratio)" }
    }

    /// 約束の下限を決めた反例。前半は #4105 の再現と、下限が三角形 3.5・ほか 3 だったときに生成の検査がその内で見つけた
    /// もの (#4202・#4207。縮めた後の置き方)。後半は ``smallClosedTable()`` で見つけた、形ごとに短い辺がいちばん長いもの。
    nonisolated static let smallClosedCounterexamples: [SmallClosedCounterexample] = [
        .init(
            .triangle, shaded: true, ratio: 0.721, side: 3.2747, weight: 0.2617, density: 0.3125,
            offset: SIMD2(0.835, 0.996), angle: 0.7037, aspect: 1.114, skew: -0.183),
        .init(
            .triangle, shaded: true, ratio: 0.740, side: 3.51, weight: 1, density: 0.7109375,
            offset: SIMD2(1.3216344, 1.2219199), angle: 0.7820532, aspect: 1.2121593, skew: -0.48851475),
        .init(
            .triangle, shaded: false, ratio: 0.736, side: 3.7756432, weight: 1, density: 0.7265625,
            offset: SIMD2(0.05597409, 1.4564515), angle: 0.054905625, aspect: 1.1006726, skew: 0.42172397),
        .init(
            .triangle, shaded: true, ratio: 0.724, side: 3.6559296, weight: 0.79340747, density: 0.9140625,
            offset: SIMD2(1.6313897, 1.04), angle: 0.14530038, aspect: 1.1965102, skew: -0.48363378),
        .init(
            .ellipse, shaded: true, ratio: 0.701, side: 3.2197144, weight: 1, density: 0.5703125,
            offset: SIMD2(1.2960309, 1.4263202), angle: 0, aspect: 1.1334897),
        .init(
            .triangle, shaded: true, ratio: 0.743, side: 3.5131698, weight: 1, density: 0.3359375,
            offset: SIMD2(0.68, 0.06684559), angle: 1.5287906, aspect: 1.7116478, skew: 0.38264755, join: .bevel),
        .init(
            .ellipse, shaded: true, ratio: 0.737, side: 3.2916086, weight: 1, density: 0.765625,
            offset: SIMD2(1.6023936, 0.11313013), angle: 0.44288697, aspect: 1.0482035),
        .init(
            .triangle, shaded: false, ratio: 0.737, side: 3.51, weight: 0.7839107, density: 0.921875,
            offset: SIMD2(0.6392952, 0.40675548), angle: 0.35361046, aspect: 1.0881904, skew: -0.29471898),
        .init(
            .ellipse, shaded: true, ratio: 0.698, side: 3.01, weight: 1, density: 0.703125,
            offset: SIMD2(1.59375, 0.19025857), angle: 0, aspect: 1.2680817),
        .init(
            .triangle, shaded: true, ratio: 0.749, side: 3.6831607, weight: 0.3043472, density: 0.546875,
            offset: SIMD2(1.5350858, 0.3362158), angle: 0.96, aspect: 1.005589, skew: -0.187200255, join: .round),
        .init(
            .triangle, shaded: true, ratio: 0.747, side: 5.181649, weight: 0.119651325, density: 0.6171875,
            offset: SIMD2(1.3179759, 0.92442), angle: 1.5686111, aspect: 1.0135882, skew: 0.476428, join: .round),
        .init(
            .ellipse, shaded: true, ratio: 0.748, side: 4.020004, weight: 0.3578599, density: 0.796875,
            offset: SIMD2(0.11489236, 0.79709435), angle: 0.8574905, aspect: 1.0599469, join: .round),
        .init(
            .polygon, shaded: true, ratio: 0.742, side: 3.800058, weight: 0.13996857, density: 0.7265625,
            offset: SIMD2(1.7725441, 0.29003084), angle: 1.177473, aspect: 1.1987435, join: .bevel),
        .init(
            .roundedRect, shaded: true, ratio: 1.269, side: 4.0469465, weight: 0.99970347, density: 0.96875,
            offset: SIMD2(1.4841013, 0.54188627), angle: 0.56645674, aspect: 1.0587983, round: 0.7776009, join: .bevel),
        .init(
            .quad, shaded: true, ratio: 0.747, side: 4.2495565, weight: 0.324219, density: 0.265625,
            offset: SIMD2(1.4371899, 1.316522), angle: 0.70098704, aspect: 1.2357731, skew: 0.3917101, join: .bevel),
    ]

    /// 下限を反例の短い辺より下へ下げると、その例が約束の内で判定されて赤になる。
    @Test(
        "固定の例: 光の量が ±25% を割った小さい閉じた輪郭は約束の外で、光の量は記録のまま",
        arguments: smallClosedCounterexamples)
    func smallClosedCounterexampleIsOutsideThePromise(_ example: SmallClosedCounterexample) throws {
        let (pose, shaded) = (example.pose, example.shaded)
        #expect(try Self.measureSmallClosed(pose, shaded: shaded) == .skip, "\(pose) が約束の内で判定された")
        // 描画を変えていないこと。直して光の量が揃ったら、この期待と ``smallClosedFloor(_:)`` の見直しを同じ PR で行う
        let (measured, expected) = try #require(try Self.smallClosedMeasurement(pose, shaded: shaded, ignoringFloor: true))
        #expect(abs(measured / expected - example.ratio) < 0.005, "光の量は期待の ×\(measured / expected) (記録は ×\(example.ratio))")
        #expect(abs(measured / expected - 1) > 0.25, "再現が ±25% の内へ入った: ×\(measured / expected)")
    }

    /// 3 点の `beginShape` の閉じた形は `triangle` と同じ光の量で出る。名乗りの文は、この形を三角形の下限に入れている。
    @Test(
        "3 点の beginShape の細い輪郭は、triangle と同じ光の量で出る",
        arguments: smallClosedCounterexamples.filter { $0.pose.shape == .triangle })
    func threePointShapeMatchesTriangle(_ example: SmallClosedCounterexample) throws {
        let pose = example.pose
        let canvas = try Self.makeCanvas(density: pose.base.density)
        try Self.draw(on: canvas) {
            canvas.background(0)
            canvas.noFill()
            canvas.stroke(255)
            if example.shaded { canvas.shader(try Amount.plainShader(canvas)) }
            canvas.strokeWeight(pose.base.weight)
            canvas.strokeJoin(pose.base.join)
            canvas.translate(pose.base.offset.x, 0)
            canvas.translate(64, 64 + pose.base.offset.y)
            canvas.rotate(pose.base.angle)
            canvas.beginShape()
            for point in try #require(pose.vertices) { canvas.vertex(point.x, point.y) }
            canvas.endShape(.close)
        }
        let (measured, _) = try #require(
            try Self.smallClosedMeasurement(pose, shaded: example.shaded, ignoringFloor: true))
        #expect(Self.totalSum(try canvas.target.readPixels()) == measured, "\(pose)")
    }

    /// 生成する短い辺 (``smallClosedSide(_:floor:)``) は、下端が形の下限から落ちず、半分を下限のすぐ上の 1 画素の幅に
    /// 置く。GPU を使わず、生成の式だけを見る。
    @Test("小さい閉じた輪郭の生成は、下端が下限から落ちず、半分を下限のすぐ上の 1 画素に置く", arguments: SmallClosedShape.allCases)
    func smallClosedSidesLeanAboveTheFloor(_ shape: SmallClosedShape) {
        let floor = Self.smallClosedFloor(shape)
        for unit: Float in [0, 0.1, 0.25, 0.4, 0.499] {
            let side = Self.smallClosedSide(unit, floor: floor)
            #expect(side >= floor && side < floor + 1, "side=\(unit) → \(side) が下限 \(floor) のすぐ上 1 画素の外")
        }
        #expect(Self.smallClosedSide(0.4, floor: floor) > floor + 0.75, "下限のすぐ上の 1 画素を端まで見ていない")
        for unit: Float in [0.5, 0.75, 0.999] {
            let side = Self.smallClosedSide(unit, floor: floor)
            #expect(side >= floor + 1 && side < 10, "side=\(unit) → \(side) が残りの区間の外")
        }
    }

    /// 約束の下限の値そのもの: ``smallClosedFloor(_:)`` から導かず、名乗りの文 (ADR-0039 決定 6・`strokeWeight(_:)` の説明・
    /// changelog) の数をリテラルで書く。細かさ 1 で置くので、描く画素の短い辺が渡した値のままになる。
    @Test(
        "小さい閉じた輪郭の約束の下限は、三角形が短い辺 5.5、ほかの 4 形が 4.5 (すぐ下は約束の外、ちょうどは約束の内で判定する)",
        arguments: SmallClosedShape.allCases)
    func smallClosedFloorIsPerShape(_ shape: SmallClosedShape) throws {
        let floor: Float = shape == .triangle ? 5.5 : 4.5
        var base = Pose(weight: 0.5, density: 1, offset: SIMD2(0.3, 0.7), angle: 0.4, squash: 1)
        base.join = .miter
        var pose = SmallClosedPose(shape: shape, base: base, side: floor - 0.01, aspect: 1.5, skew: 0, round: 0.5)
        #expect(try Self.measureSmallClosed(pose, shaded: true) == .skip, "\(shape): 短い辺 \(pose.side) を判定した")
        pose.side = floor
        #expect(try Self.measureSmallClosed(pose, shaded: true) == .pass, "\(shape): 短い辺 \(pose.side) が約束の内で通らない")
    }

    /// 潰れた・有限でない 2x2 の回転に依らない鍵 (#3932)。対角の和が 0 以下・有限でない 2x2 は 0 の鍵、潰れた 2x2
    /// (行列式 0) は数でない値を持たず、比が決まらないのでビット列で比べる。
    @Test("潰れた・有限でない 2x2 の畳みの鍵は 0 か有限の値で、潰れた鍵はビット列で比べる (#3932)")
    func rotationFreeKeyOfCollapsedLinear() {
        let zero = SIMD4<Float>(repeating: 0)
        #expect(Canvas.rotationFreeKey(simd_float2x2(0)) == zero)
        #expect(Canvas.rotationFreeKey(simd_float2x2(diagonal: SIMD2(.infinity, 1))) == zero)
        #expect(Canvas.rotationFreeKey(simd_float2x2(diagonal: SIMD2(.nan, 1))) == zero)
        let flat = Canvas.rotationFreeKey(simd_float2x2(diagonal: SIMD2(1, 0)))
        #expect(flat == SIMD4(1, 0, 0, 0))
        #expect(Canvas.sameRotationFreeKey(flat, flat))
        #expect(!Canvas.sameRotationFreeKey(flat, Canvas.rotationFreeKey(simd_float2x2(diagonal: SIMD2(1.0001, 0)))))
        #expect(!Canvas.sameRotationFreeKey(flat, Canvas.rotationFreeKey(simd_float2x2(diagonal: SIMD2(1, 0.001)))))
        #expect(Canvas.sameRotationFreeKey(zero, zero))
    }

    /// 固定の例: #3932 の反証。**`ellipse(0, 0, 20, 2000)` を `scale(1, 0.01)` と `scale(1, 0.015)` で置く。** 描く画素では
    /// どちらも細い丸い周 (20×20 と 20×30) で、回転だけでは移り合わない。成分ごとの絶対の差で鍵を比べていた頃は同じ
    /// 雛形に畳まれ、2 つ目の上下の帯が 1 つ目の 2x2 で広げた幅 (直に描いた絵の 1.5 倍) で出た。
    @Test("固定の例: 潰した変換で縦の倍率だけが違う細い丸い周は、同じ雛形に畳まれない (#3932)")
    func squashedRingsOfDifferentShapeDoNotFold() throws {
        let canvas = try Self.makeCanvas(density: 1)
        var placed = -1
        try Self.draw(on: canvas) {
            canvas.background(0)
            canvas.noFill()
            canvas.stroke(255)
            canvas.shader(try Amount.plainShader(canvas))
            let before = canvas.flatInstances.count
            for (y, squash) in [(Float(64 - 400), Float(0.01)), (64, 0.015)] {
                canvas.pushMatrix()
                canvas.translate(64, y)
                canvas.scale(1, squash)
                canvas.ellipse(0, 0, 20, 2000)
                canvas.popMatrix()
            }
            placed = canvas.flatInstances.count - before
        }
        #expect(placed < 2, "縦の倍率 0.015 の周が 0.01 の雛形に畳まれた (置き場所 \(placed))")
    }

    /// 丸い端の保持した形の、置き場所の位相をまたいだ控えの使い回し (#3864) で試す形。
    enum RoundRetainedShape: Int, CaseIterable, Sendable {
        /// 2 点の開いた線 (長さ ``RoundRetainedForm/length``)
        case line
        /// 3 点の開いた折れ線 (長さ ``RoundRetainedForm/length`` の 2 本を ``RoundRetainedForm/bend`` 曲げる)
        case bent
        /// 閉じた正方形 (位相を鍵に足さない輪郭)
        case closed
        /// 回した後に縦に潰した 2 点の線 (倍率 0.5)
        case squashed
        /// 両端だけ ``RoundRetainedForm/tiny`` の長さで ``RoundRetainedForm/bend`` 曲がる 4 点の折れ線。端の線分が
        /// 端の列より短く、端の列の中で曲がる (``ThinEndCut/staysStraight(_:)`` が位相で変わる・#3864 の反証の 2)
        case tinyEnds
        /// 半径 ``RoundRetainedForm/radius`` の開いた弧 (`arc`・長さ ``RoundRetainedForm/length``)。小さい半径では
        /// 端の列の中で曲がる
        case arc
        /// `curveVertex` の S 字 (幅 ``RoundRetainedForm/length``)
        case curve
    }

    /// 丸い端の保持した形の寸法 (出す画素)。
    struct RoundRetainedForm: Sendable {
        var kind: RoundRetainedShape
        var length: Float
        var bend: Float
        /// ``RoundRetainedShape/tinyEnds`` の端の線分の長さ
        var tiny: Float = 0.3
        /// ``RoundRetainedShape/arc`` の半径
        var radius: Float = 3
        /// 回す前に掛ける縦の倍率 (`scale(1, skew)` → `rotate`。1 でなければ描く画素へ写す 2x2 がせん断を含む)
        var skew: Float = 1

        /// 形を描く (保持した形の記録と、その場で引く線で同じ呼び出し)。
        @MainActor
        func draw(on canvas: Canvas) {
            switch kind {
            case .line, .squashed:
                canvas.beginShape()
                canvas.vertex(-length / 2, 0)
                canvas.vertex(length / 2, 0)
                canvas.endShape()
            case .bent:
                canvas.beginShape()
                canvas.vertex(-length, 0)
                canvas.vertex(0, 0)
                canvas.vertex(length * cos(bend), length * sin(bend))
                canvas.endShape()
            case .closed:
                canvas.beginShape()
                canvas.vertex(-length / 2, -length / 2)
                canvas.vertex(length / 2, -length / 2)
                canvas.vertex(length / 2, length / 2)
                canvas.vertex(-length / 2, length / 2)
                canvas.endShape(.close)
            case .tinyEnds:
                let reach = SIMD2(cos(bend), sin(bend)) * tiny
                canvas.beginShape()
                canvas.vertex(-length / 2 + reach.x, reach.y)
                canvas.vertex(-length / 2, 0)
                canvas.vertex(length / 2, 0)
                canvas.vertex(length / 2 - reach.x, -reach.y)
                canvas.endShape()
            case .arc:
                let sweep = min(length / radius, 2 * .pi - 0.1)
                canvas.arc(0, 0, 2 * radius, 2 * radius, -sweep / 2, sweep / 2)
            case .curve:
                let (step, lift) = (length / 3, length * 0.3 * sin(bend))
                canvas.beginShape()
                canvas.curveVertex(-1.5 * step, lift)
                canvas.curveVertex(-1.5 * step, 0)
                canvas.curveVertex(-0.5 * step, lift)
                canvas.curveVertex(0.5 * step, -lift)
                canvas.curveVertex(1.5 * step, 0)
                canvas.curveVertex(1.5 * step, -lift)
                canvas.endShape()
            }
        }
    }

    /// 端の形 `cap` (既定は丸い端) の形 `form` を `pose` に置いて光の量を測る。`immediate` ならその場で引いた線、そうでなければ
    /// 保持した形を 1 つ作って置く。`prime` があれば、保持した形をまずその位相で 1 フレーム置いてから (控えを作ってから) `pose` で
    /// 置き直す。出す面は 1 辺 `side` で、形は面の中心に置く。`join` は角の形、`mirror` なら回す前に左右を返す
    /// (`scale(-1, 1)`)。
    @MainActor
    static func roundRetainedInk(
        _ form: RoundRetainedForm, pose: Pose, prime: Pose?, immediate: Bool = false, side: Int = size,
        cap: StrokeCap = .round, join: StrokeJoin = .miter, mirror: Bool = false
    ) throws -> Double {
        let canvas = try makeCanvas(density: pose.density, side: side)
        let center = Float(side) / 2
        var held: Shape?
        func place(_ at: Pose) {
            canvas.background(0)
            canvas.noFill()
            canvas.stroke(255)
            canvas.strokeCap(cap)
            canvas.strokeJoin(join)
            canvas.strokeWeight(at.weight)
            // 記録は置き場所の変換を掛ける前に (記録のときの変換は形が持つ)
            if !immediate, held == nil { held = canvas.createShape { form.draw(on: canvas) } }
            canvas.translate(center + at.offset.x, center + at.offset.y)
            if mirror { canvas.scale(-1, 1) }
            if form.skew != 1 { canvas.scale(1, form.skew) }
            canvas.rotate(at.angle)
            if form.kind == .squashed { canvas.scale(1, 0.5) }
            if immediate { form.draw(on: canvas) } else { canvas.shape(held!) }
        }
        if let prime, !immediate { try draw(on: canvas) { place(prime) } }
        try draw(on: canvas) { place(pose) }
        return totalSum(try canvas.target.readPixels())
    }

    /// 長さ・半径は描く画素で振り、出す画素へは細かさで割って直す (位相を残す線引き
    /// ``ThinStrokeRecipe/phaseFreeMinimumLength`` の両側を同じ割合で踏む)。出す面は 1 辺 256 で、細かさ 0.4 でも
    /// 描く画素で長さ 72 の線が収まる。
    nonisolated static let roundReuseAxes: [ProbeAxis] = [
        ProbeAxis("kind", 0..<Double(RoundRetainedShape.allCases.count), simplest: 0, step: 1),
        ProbeAxis("weight", 0.2..<1.0001, simplest: 1),
        ProbeAxis("density", 0.4..<1.0001, simplest: 1, step: 1.0 / 128),
        ProbeAxis("length", 4..<72, simplest: 40),
        ProbeAxis("bend", 0.3..<2.8, simplest: 1),
        ProbeAxis("tiny", 0.05..<1.2, simplest: 0.3),
        ProbeAxis("radius", 2..<12, simplest: 3),
        ProbeAxis("skew", 0.4..<1.0001, simplest: 1),
        ProbeAxis("angle", 0..<(Double.pi), simplest: 0),
        ProbeAxis("dx", 0..<2, simplest: 0), ProbeAxis("dy", 0..<2, simplest: 0),
        ProbeAxis("px", 0..<2, simplest: 0), ProbeAxis("py", 0..<2, simplest: 0),
    ]

    /// 丸い端の保持した形は、別の位相で置いた控えを使い回しても、**その場で引いた線**の光の量の ±25% (#3859) に収まる (#3864)。
    ///
    /// **この検査が ±25% の門である** (``ThinEndCutTests`` の `retainedEndsReuseAcrossPhases` の光の量の上限は、
    /// 環境差に余裕を持たせた粗い見張り)。控えを使い回したかどうかは見ない (戻した条件を拾うのは同じ検査の組み直しの回数と、
    /// 線引きの両側を踏む `retainedEndsPhaseFreeBoundary`)。四角い端・延ばす端は ``flatRetainedReusedAcrossPhases()`` が見る。控えを作る位相 (`px`・`py`) は測る位相 (`dx`・`dy`) と
    /// 独立に生成する。形 (端だけ短く曲がる折れ線・小さい半径の弧・`curveVertex` を含む)・長さ・折れ角・向き・回す前の
    /// 縦の倍率 (せん断) も振る。比べる基準は #3859 の物差しどおり、その場で引いた同じ線である。
    @Test("丸い端の保持した形は、別の位相で置いた控えを使い回しても、その場で引いた線の光の量の ±25% に収まる (#3864)")
    func roundRetainedReusedAcrossPhases() throws {
        let report = try Probe.run(
            "density", suite: "DensityInvarianceTests", key: "reuse/round", axes: Self.roundReuseAxes,
            cases: Self.generatedCases * 4
        ) { input in
            let density = input.float("density")
            let form = RoundRetainedForm(
                kind: RoundRetainedShape(rawValue: Int(input["kind"])) ?? .line,
                length: input.float("length") / density, bend: input.float("bend"),
                tiny: input.float("tiny") / density, radius: input.float("radius") / density,
                skew: input.float("skew"))
            let pose = Pose(
                weight: input.float("weight"), density: density,
                offset: SIMD2(input.float("dx"), input.float("dy")), angle: input.float("angle"), squash: 1)
            if pose.weight * pose.density * form.skew * (form.kind == .squashed ? 0.5 : 1) < 0.07 { return .skip }
            var prime = pose
            prime.offset = SIMD2(input.float("px"), input.float("py"))
            let direct = try Self.roundRetainedInk(form, pose: pose, prime: nil, immediate: true, side: 256)
            let reused = try Self.roundRetainedInk(form, pose: pose, prime: prime, side: 256)
            if abs(reused - direct) > 0.25 * direct {
                return .fail("光の量 \(reused) (その場で引いた線 \(direct)・\(form.kind))")
            }
            return .pass
        }
        #expect(report.failure == nil, "\(report.failure ?? "")")
    }

    /// ``roundRetainedReusedAcrossPhases()`` の軸に、端の形 (0 = `.square`・1 = `.project`)・角の形 (0 = `miter`・1 = `bevel`・
    /// 2 = `round`)・左右の鏡映 (1 なら回す前に `scale(-1, 1)`) を足したもの。
    nonisolated static let flatReuseAxes: [ProbeAxis] =
        roundReuseAxes + [
            ProbeAxis("cap", 0..<2, simplest: 0, step: 1),
            ProbeAxis("join", 0..<3, simplest: 0, step: 1),
            ProbeAxis("mirror", 0..<2, simplest: 0, step: 1),
        ]

    /// 四角い端・延ばす端の保持した形も、別の位相で置いた控えを使い回して、**その場で引いた線**の光の量の ±25% (#3859) に
    /// 収まる (#3903)。形・置き方の振り方と、この検査が ±25% の門であることは ``roundRetainedReusedAcrossPhases()`` と同じ。
    @Test("四角い端・延ばす端の保持した形は、別の位相で置いた控えを使い回しても、その場で引いた線の光の量の ±25% に収まる (#3903)")
    func flatRetainedReusedAcrossPhases() throws {
        let report = try Probe.run(
            "density", suite: "DensityInvarianceTests", key: "reuse/flat", axes: Self.flatReuseAxes,
            cases: Self.generatedCases * 4
        ) { input in
            let density = input.float("density")
            let cap: StrokeCap = input["cap"] < 1 ? .square : .project
            let join = [StrokeJoin.miter, .bevel, .round][Int(input["join"])]
            let mirror = input["mirror"] >= 1
            let form = RoundRetainedForm(
                kind: RoundRetainedShape(rawValue: Int(input["kind"])) ?? .line,
                length: input.float("length") / density, bend: input.float("bend"),
                tiny: input.float("tiny") / density, radius: input.float("radius") / density,
                skew: input.float("skew"))
            let pose = Pose(
                weight: input.float("weight"), density: density,
                offset: SIMD2(input.float("dx"), input.float("dy")), angle: input.float("angle"), squash: 1)
            if pose.weight * pose.density * form.skew * (form.kind == .squashed ? 0.5 : 1) < 0.07 { return .skip }
            var prime = pose
            prime.offset = SIMD2(input.float("px"), input.float("py"))
            let direct = try Self.roundRetainedInk(
                form, pose: pose, prime: nil, immediate: true, side: 256, cap: cap, join: join, mirror: mirror)
            let reused = try Self.roundRetainedInk(
                form, pose: pose, prime: prime, side: 256, cap: cap, join: join, mirror: mirror)
            if abs(reused - direct) > 0.25 * direct {
                return .fail("光の量 \(reused) (その場で引いた線 \(direct)・\(form.kind)・\(cap)・\(join)・鏡映 \(mirror))")
            }
            return .pass
        }
        #expect(report.failure == nil, "\(report.failure ?? "")")
    }

    /// 固定の例: 四角い端・延ばす端の**長い** (描く画素で長さ 40) 線の保持した形を、別の位相で控えを作ってから置き直す (#3903 の
    /// 反証 4)。端が列の境目をまたぐ置き直し (横の線を x = 0.95 で控え、1.05 に置く)・45°・描く画素で太さ 0.99 と 0.07・
    /// 細かさ 0.25 を、角の形 3 つ・鏡映のあり・なしで置き、その場で引いた線の光の量の ±25% に収まる。
    nonisolated static let longFlatRetainedPoses: [(pose: Pose, prime: SIMD2<Float>)] = [
        (Pose(weight: 0.6, density: 0.5, offset: SIMD2(1.05, 0.3), angle: 0, squash: 1), SIMD2(0.95, 0.3)),
        (Pose(weight: 0.6, density: 0.5, offset: SIMD2(0.4, 1.3), angle: .pi / 4, squash: 1), SIMD2(1.1, 0.2)),
        (Pose(weight: 0.99 / 0.75, density: 0.75, offset: SIMD2(0.7, 0.9), angle: 0.6, squash: 1), SIMD2(0.1, 1.6)),
        (Pose(weight: 0.07 / 0.75, density: 0.75, offset: SIMD2(1.3, 0.2), angle: 1.1, squash: 1), SIMD2(0.5, 0.5)),
        (Pose(weight: 1, density: 0.25, offset: SIMD2(1.5, 0.75), angle: 0.81, squash: 1), SIMD2(0.25, 1.9)),
    ]

    @Test(
        "固定の例: 四角い端・延ばす端の長い線の保持した形は、列の境目・45°・太さの両端・細かさ 0.25 で控えを使い回しても ±25% に収まる (#3903)",
        arguments: [StrokeCap.square, .project], [StrokeJoin.miter, .bevel, .round])
    func longFlatRetainedStaysWithinTolerance(cap: StrokeCap, join: StrokeJoin) throws {
        var broken: [String] = []
        for (pose, primeOffset) in Self.longFlatRetainedPoses {
            for mirror in [false, true] {
                for kind in [RoundRetainedShape.line, .bent] {
                    // 描く画素で長さ 40 (折れ線は 2 本で 40)
                    let form = RoundRetainedForm(
                        kind: kind, length: (kind == .line ? 40 : 20) / pose.density, bend: 1.2)
                    var prime = pose
                    prime.offset = primeOffset
                    let fresh = try Self.roundRetainedInk(
                        form, pose: pose, prime: nil, immediate: true, side: 256, cap: cap, join: join, mirror: mirror)
                    let reused = try Self.roundRetainedInk(
                        form, pose: pose, prime: prime, side: 256, cap: cap, join: join, mirror: mirror)
                    if abs(reused - fresh) > 0.25 * fresh {
                        broken.append("\(kind)・鏡映 \(mirror)・\(pose): 光の量 \(reused) (その場で \(fresh))")
                    }
                }
            }
        }
        #expect(broken.isEmpty, "\(cap)・\(join): \(broken.joined(separator: " / "))")
    }

    /// 固定の例: 長さの線引き (描く画素で 32・``ThinStrokeRecipe/phaseFreeMinimumLength``) のちょうど・すぐ手前・すぐ先と、その
    /// すぐ上の区間 (33・36) の四角い端・延ばす端の線を、別の位相で控えを作ってから置き直す (#3903 の反証 3)。形は直線と、
    /// 端だけ描く画素で 0.3 曲がる 4 点の折れ線 (端を切るかどうかが位相で変わる形)。長さは記録する周の長さ (折れ線は端の
    /// 線分を含む)。その場で引いた線の光の量の ±25% に収まる。
    @Test(
        "固定の例: 長さの線引きの近く (31.9・32・32.1・33・36) の四角い端・延ばす端の保持した形も ±25% に収まる (#3903)",
        arguments: [StrokeCap.square, .project], [Float(31.9), 32, 32.1, 33, 36])
    func flatRetainedNearTheLengthFloor(cap: StrokeCap, drawnLength: Float) throws {
        var broken: [String] = []
        for (density, angle) in [(Float(0.5), Float(0.81)), (0.4, 2.9), (1, 1.3)] {
            let pose = Pose(weight: 0.8 / density, density: density, offset: SIMD2(1.3, 0.4), angle: angle, squash: 1)
            var prime = pose
            prime.offset = SIMD2(0.35, 1.7)
            let tiny: Float = 0.3
            for form in [
                RoundRetainedForm(kind: .line, length: drawnLength / density, bend: 0),
                RoundRetainedForm(kind: .tinyEnds, length: (drawnLength - 2 * tiny) / density, bend: 1.7, tiny: tiny / density),
            ] {
                let fresh = try Self.roundRetainedInk(form, pose: pose, prime: nil, immediate: true, side: 256, cap: cap)
                let reused = try Self.roundRetainedInk(form, pose: pose, prime: prime, side: 256, cap: cap)
                if abs(reused - fresh) > 0.25 * fresh {
                    broken.append("\(form.kind)・\(pose): 光の量 \(reused) (その場で \(fresh))")
                }
            }
        }
        #expect(broken.isEmpty, "\(cap)・長さ \(drawnLength): \(broken.joined(separator: " / "))")
    }

    /// 固定の例: 控えの使い回しが短い折れ線で ×1.26 になった置き方 (#3864 の生成の検査が見つけた入力)。描く画素で長さ 1.8 の線分 2 本
    /// を約 100° に折った形は、端を切るかどうかが位相で変わる (``Canvas/thinEnds(_:outline:thin:offset:)`` の両端の片の重なり)。
    /// 十分に長い線だけ控えを使い回す (``ThinStrokeRecipe/endsAreFreeOfPhase(drawnBy:)``) と収まる。
    @Test("固定の例: 短い折れ線の丸い端は、別の位相で置いた控えを使い回さず、その場で組んだ光の量の ±25% に収まる (#3864)")
    func shortBentRoundRetainedStaysWithinTolerance() throws {
        let pose = Pose(
            weight: 1, density: 0.3359375, offset: SIMD2(1.8640598, 1.3252786), angle: 2.5, squash: 1)
        var prime = pose
        prime.offset = SIMD2(0.34997286, 0.90107313)
        let form = RoundRetainedForm(kind: .bent, length: 5.338, bend: 1.7879679)
        let fresh = try Self.roundRetainedInk(form, pose: pose, prime: nil)
        let reused = try Self.roundRetainedInk(form, pose: pose, prime: prime)
        #expect(abs(reused - fresh) <= 0.25 * fresh, "光の量 \(reused) (その場で \(fresh))")
    }

    /// 固定の例: ``shortBentRoundRetainedStaysWithinTolerance()`` と同じ置き方を、四角い端・延ばす端で (#3903)。
    @Test(
        "固定の例: 短い折れ線の四角い端・延ばす端も、別の位相で置いた控えを使い回さず、その場で組んだ光の量の ±25% に収まる (#3903)",
        arguments: [StrokeCap.square, .project])
    func shortBentFlatRetainedStaysWithinTolerance(_ cap: StrokeCap) throws {
        let pose = Pose(
            weight: 1, density: 0.3359375, offset: SIMD2(1.8640598, 1.3252786), angle: 2.5, squash: 1)
        var prime = pose
        prime.offset = SIMD2(0.34997286, 0.90107313)
        let form = RoundRetainedForm(kind: .bent, length: 5.338, bend: 1.7879679)
        let fresh = try Self.roundRetainedInk(form, pose: pose, prime: nil, cap: cap)
        let reused = try Self.roundRetainedInk(form, pose: pose, prime: prime, cap: cap)
        #expect(abs(reused - fresh) <= 0.25 * fresh, "\(cap): 光の量 \(reused) (その場で \(fresh))")
    }

    /// 固定の例: #3385 で落ちた box の稜線の置き方 (専用機の定期の回が生成した入力を縮めたもの。#2251 の追記)。
    ///
    /// 細かさ 0.36 以下で横のずらしが特定の位相のとき、見る列の最初の列が出す画素の 54 より左へ出て、
    /// 背面の左の縦の稜を数え、光の量が期待の約 1.3 倍に読めた。描画は約束どおりで、物差し
    /// (``columnSum(_:density:keepsInside:)``) の取り方の誤りだった。いずれも太さ 1・縦のずらし 0。
    nonisolated static let boxEdgePoses: [Pose] = [
        Pose(weight: 1, density: 0.3515625, offset: SIMD2(1.92, 0), angle: 0, squash: 1),
        Pose(weight: 1, density: 0.3515625, offset: SIMD2(1.91, 0), angle: 0, squash: 1),
        Pose(weight: 1, density: 0.2578125, offset: SIMD2(0.862, 0), angle: 0, squash: 1),
        Pose(weight: 1, density: 0.2578125, offset: SIMD2(0.9, 0), angle: 0, squash: 1),
    ]

    @Test("固定の例: 細かさが低く横のずらしが特定の位相の box の稜線も、見る列に縦の稜を数えず太さぶんの濃さで出る (#3385)", arguments: boxEdgePoses)
    func boxEdgeKeepsItsWeightAtThePhaseOf3385(_ pose: Pose) throws {
        let (measured, expected) = try #require(try Self.measurement(.box, pose))
        #expect(
            Self.judge(.box, pose, measured: measured, expected: expected) == .pass,
            "#3385 box の稜線の列の和: \(measured) (期待 \(expected))・\(pose)")
    }

    /// 固定の例: #3788 で落ちた、45° 近くに回した細い輪郭の矩形の置き方 (専用機の定期の回が生成した入力)。
    ///
    /// 帯は線に垂直な長方形で組むので、2 つの外れが重なる。(1) 角を列の境目で切っていないので、角 1 つで
    /// 画素の中心を ±1 個多く (少なく) 数える。(2) 帯の 2 本の縁は行の向きにちょうど n 離れているが、頂点が別々に
    /// 1/256 画素へ丸められるので、縁が画素の中心とほぼ重なる行で中心を 2 つ数える。45° 近くでは縁が格子に沿って
    /// 何行も続く。縮めた置き方 (太さ 1) で光の量 14.48 (期待 12.31・+17.6%)、縮める前 (太さ 0.5138) で +13.9%。
    /// 縦のずらしは、同じ角度・細かさで 1 周期ぶん (1/32 刻み) も振る (1 つが +21% になる位相を含む)。
    ///
    /// #3834 は (2) を縁の写しの平行四辺形で直したが、額縁 1 つの頂点が 24 から 120 になり、#3859 の許容 ±25% の下で
    /// 戻した (#3862)。この例は、戻した組み方の外れ (最大 ×1.21) が ±25% の内に留まることを見る。戻した木で角の形
    /// (`miter`・`bevel`) と寸法 (12×8〜160×40) を振って測った外れの最大も、この置き方の ×1.21 だった。
    nonisolated static let diagonalFrameRectPoses: [Pose] =
        [
            Pose(weight: 1, density: 0.3203125, offset: SIMD2(1.87, 1.95), angle: 0.7859946616474819, squash: 1),
            Pose(
                weight: 0.513813123155979, density: 0.3203125, offset: SIMD2(1.870843861676978, 1.945885737661104),
                angle: 0.7859946616474819, squash: 1),
        ]
        + (0..<64).map {
            Pose(
                weight: 1, density: 0.3203125, offset: SIMD2(1.87, Float($0) / 32), angle: 0.7859946616474819,
                squash: 1)
        }

    @Test("固定の例: 45° 近くに回した細い輪郭の矩形は、角と縁の位相によらず太さぶんの濃さで出る (#3788)")
    func diagonalFrameRectKeepsItsWeight() throws {
        var broken: [String] = []
        for pose in Self.diagonalFrameRectPoses {
            if case .fail(let text) = try Self.measure(.diagonalFoldedRect, pose) { broken.append("\(pose): \(text)") }
        }
        #expect(broken.isEmpty, "\(Amount.diagonalFoldedRect.rawValue): \(broken.joined(separator: " / "))")
    }

    /// 固定の例: #3763 で落ちた、回した細い rect の塗り (`shader()`・``Amount/rotatedFill``) の置き方。
    ///
    /// 帯を線に垂直な長方形で組んでいた頃は、2 つの外れがあった。(1) 帯の 2 本の縁を別々の頂点で置いたので、GPU が
    /// 頂点を 1/256 画素へ丸めると、縁が画素の中心とほぼ重なる列で中心を 2 つ数えた (専用機の定期の回の seed
    /// `0x48c3b77a6a45a277` を縮めた 1 行目で +11.5%)。(2) 端が帯に垂直なので、両端の傾いた区間が同じ向きに振れると
    /// 1 列を越えて振れた (CPU の模型で 2 行目 +11.8%・3 行目 −12.3%。丸めが無くても出る)。どの行も、同じ角度・
    /// 細かさで縦のずらしを 1 周期 (出す画素 4・1/16 刻み) 振る。模型では、どの行の周期にも直す前に越える位相がある。
    nonisolated static let rotatedFillPoses: [Pose] = [
        (Float(1), Float(0.2578125), Float(1.717), Float(1.636), Float(0.516)),
        (0.9045701, 0.2734375, 1.8624225, 1.6510859, 0.78265345),
        (0.90378995, 0.2578125, 0.017172789, 1.8671753, 0.74167108),
    ].flatMap { weight, density, dx, dy, angle in
        [Pose(weight: weight, density: density, offset: SIMD2(dx, dy), angle: angle, squash: 1)]
            + (0..<64).map {
                Pose(weight: weight, density: density, offset: SIMD2(dx, Float($0) / 16), angle: angle, squash: 1)
            }
    }

    @Test("固定の例: 回した細い rect の塗りは、縁と端の位相によらず面積ぶんの濃さで出る (#3763)")
    func rotatedFillKeepsItsAreaOverOnePhase() throws {
        var broken: [String] = []
        for pose in Self.rotatedFillPoses {
            if case .fail(let text) = try Self.measure(.rotatedFill, pose) { broken.append("\(pose): \(text)") }
        }
        #expect(broken.isEmpty, "\(Amount.rotatedFill.rawValue): \(broken.count) 件: \(broken.joined(separator: " / "))")
    }

    /// 固定の例: 回した細長い楕円の塗り (`shader()`・``Amount/rotatedEllipse``) の片の縁の丸め (#3793)。
    ///
    /// 片の 2 本の縁を長軸に垂直に離した別々の頂点で置いていた頃は、45° 近くで縁が画素の中心とほぼ重なる列で中心を
    /// 2 つ数えた (CPU の模型で、1 行目の周期の 6 位相が最大 +13%・2 行目の 3 位相が最大 +17%)。同じ角度・細かさで
    /// 縦のずらしを 1 周期 (出す画素 4・1/8 刻み) 振る。
    nonisolated static let rotatedEllipsePoses: [Pose] = [
        (Float(0.5825365), Float(0.3359375), Float(1.598195), Float(0.78134087)),
        (0.8672863, 0.2578125, 1.9342227, 0.78803865),
    ].flatMap { weight, density, dx, angle in
        (0..<32).map {
            Pose(weight: weight, density: density, offset: SIMD2(dx, Float($0) / 8), angle: angle, squash: 1)
        }
    }

    @Test("固定の例: 回した細長い楕円の塗りは、縁の位相によらず面積ぶんの濃さで出る (#3793)")
    func rotatedEllipseKeepsItsAreaOverOnePhase() throws {
        var broken: [String] = []
        for pose in Self.rotatedEllipsePoses {
            if case .fail(let text) = try Self.measure(.rotatedEllipse, pose) { broken.append("\(pose): \(text)") }
        }
        #expect(
            broken.isEmpty, "\(Amount.rotatedEllipse.rawValue): \(broken.count) 件: \(broken.joined(separator: " / "))")
    }

    /// #1637 の本文の再現 (`ThinOutline`)。軸に沿った `quad` の太さ 1 の輪郭を、上辺 y = 10 と 11
    /// に置き、**出す面**の赤の総和 (線の光の量) を細かさ 1 の y = 10 と比べる。直す前は細かさ 0.5
    /// で y = 10 が 0・y = 11 が 351 (細かさ 1 は 280) だった。±20% は拡大の段が総光量を少し
    /// 増やす分を見込んだ幅 (本文と同じ)。
    @Test("細かさ 0.5 の quad の太さ 1 の輪郭は、上辺の偶奇によらず細かさ 1 と同じ光の量で出る (#1637)")
    func thinQuadOutlineKeepsItsLight() throws {
        func light(y: Float, density: Float) throws -> Double {
            let gpu = try RenderDevice()
            let output = try RenderTarget(gpu: gpu, width: 100, height: 100)
            let canvas = try Canvas(output: output, gpu: gpu, pixelDensity: density, upscale: .spatial)
            try canvas.draw {
                canvas.background(0)
                canvas.noFill()
                canvas.stroke(255)
                canvas.strokeWeight(1)
                canvas.quad(10, y, 90, y, 90, y + 60, 10, y + 60)
            }
            return Self.totalSum(try canvas.output.readPixels())
        }
        let reference = try light(y: 10, density: 1)
        for y: Float in [10, 11] {
            let low = try light(y: y, density: 0.5)
            #expect(
                abs(low - reference) < reference * 0.2,
                "細かさ 0.5・上辺 y = \(y) の光の量 \(low) (細かさ 1 は \(reference))")
        }
    }

    /// **1 画素より小さい円は、`shader()` で三角形の経路へ落ちても、置く位置によらず外接する
    /// 正方形の面積ぶんで出る** (#1934 完了条件 2)。置き方は距離関数の経路の同じ約束
    /// (`FormShapeTests.subpixelCirclesKeepTheirBoundingSquare`・#1477 の判断 1 A) と同じで、
    /// 同じ位置の `shader()` 無しの円とも ±10% で揃う。
    ///
    /// 直す前は、半径 0.25 以下の円が三角形 1 枚の多角形になり、画素の中心を含めば満濃度の
    /// 1 画素、含まなければ何も出なかった。
    @Test(
        "1 画素より小さい shader() の円は、置く位置によらず外接する正方形の面積ぶんで出る (#1934)",
        arguments: [Float(0.2), 0.5])
    func subpixelShaderCirclesKeepTheirBoundingSquare(_ diameter: Float) throws {
        let centers: [(Float, Float)] = [(20, 20), (20.25, 20), (20.5, 20.5), (20.3, 20.7)]
        let expected = Double(diameter * diameter)
        func light(at x: Float, _ y: Float, shaded: Bool) throws -> Double {
            let canvas = try Self.makeCanvas(density: 1)
            try Self.draw(on: canvas) {
                canvas.background(0)
                canvas.noStroke()
                canvas.fill(255)
                if shaded {
                    canvas.shader(
                        try canvas.makeShader(
                            "float4 paint(Fragment in, Values values) { return in.color; }"))
                }
                canvas.circle(x, y, diameter)
            }
            return Self.totalSum(try canvas.target.readPixels())
        }
        var broken: [String] = []
        for (x, y) in centers {
            let shaded = try light(at: x, y, shaded: true)
            let plain = try light(at: x, y, shaded: false)
            if abs(shaded - expected) > 0.1 * expected {
                broken.append("中心 (\(x), \(y)): \(shaded) (期待 \(expected))")
            }
            if abs(shaded - plain) > 0.1 * plain {
                broken.append("中心 (\(x), \(y)): shader() 無しの円の和 \(plain) と食い違う (\(shaded))")
            }
        }
        #expect(broken.isEmpty, "直径 \(diameter) の shader() の円: \(broken.joined(separator: " / "))")
    }

    /// **長い向きが数画素しかない細い塗りも、置く位置によらず距離関数の経路と同じ量で出る**
    /// (#1934 の反証 2)。細い向きを広げるだけでは、長い向きの端が列 (行) の中心を跨ぐかどうかで
    /// 量が振れる — 細かさ 1 の `shader()` の `rect(x, …, 1.5, 0.5)` は、x が 10.4 なら 2 列ぶん
    /// (1.0)、10.6 なら 1 列ぶん (0.5) で出ていた。距離関数の経路は長い向きも箱フィルタで数える
    /// ので、置く位置にほぼ依らない。
    ///
    /// 長さ 1〜10 を、長い向きに 5 通りずらして置き、横長と縦長の両方で見る。`rect` は面積とも
    /// 比べ (回したものも)、楕円は同じ位置の `shader()` 無しの楕円と比べる (距離関数の経路も画素の
    /// 中のいちばん太い弦を取るので、短い楕円は面積より多めに出る)。
    @Test(
        "長い向きが短い細い shader() の塗りも、置く位置によらず距離関数の経路と同じ量で出る (#1934)",
        arguments: [false, true])
    func shortThinFillsKeepTheirLight(_ isEllipse: Bool) throws {
        let lengths: [Float] = [1, 1.5, 2, 3, 4.5, 7, 9.5, 10]
        let shifts: [Float] = [0, 0.25, 0.4, 0.6, 0.75]
        let thin: Float = isEllipse ? 0.4 : 0.5
        enum Pose: CaseIterable { case wide, tall, tilted }
        func light(_ pose: Pose, length: Float, shift: Float, shaded: Bool) throws -> Double {
            let canvas = try Self.makeCanvas(density: 1)
            try Self.draw(on: canvas) {
                canvas.background(0)
                canvas.noStroke()
                canvas.fill(255)
                if shaded {
                    canvas.shader(
                        try canvas.makeShader(
                            "float4 paint(Fragment in, Values values) { return in.color; }"))
                }
                // 長い向きの位置だけをずらす。細い向きは画素の中ほどに置く
                let along = 40 + shift
                switch (pose, isEllipse) {
                case (.wide, false): canvas.rect(along, 30.25, length, thin)
                case (.tall, false): canvas.rect(30.25, along, thin, length)
                case (.wide, true): canvas.ellipse(along, 30.5, length, thin)
                case (.tall, true): canvas.ellipse(30.5, along, thin, length)
                case (.tilted, _):
                    canvas.translate(along, 64 + shift)
                    canvas.rotate(0.3)
                    if isEllipse {
                        canvas.ellipse(0, 0, length, thin)
                    } else {
                        canvas.rect(-length / 2, -thin / 2, length, thin)
                    }
                }
            }
            return Self.totalSum(try canvas.target.readPixels())
        }
        var broken: [String] = []
        for pose in Pose.allCases {
            // 回した楕円は距離関数の経路も近似なので、回した形は rect だけを面積と比べる
            if pose == .tilted, isEllipse { continue }
            for length in lengths {
                for shift in shifts {
                    let shaded = try light(pose, length: length, shift: shift, shaded: true)
                    let label = "\(pose)・長さ \(length)・ずらし \(shift)"
                    if isEllipse || pose != .tilted {
                        let plain = try light(pose, length: length, shift: shift, shaded: false)
                        if abs(shaded - plain) > 0.1 * plain {
                            broken.append("\(label): \(shaded) (shader() 無し \(plain))")
                        }
                    }
                    if !isEllipse {
                        let area = Double(length * thin)
                        if abs(shaded - area) > 0.1 * area {
                            broken.append("\(label): \(shaded) (面積 \(area))")
                        }
                    }
                }
            }
        }
        #expect(
            broken.isEmpty,
            "\(isEllipse ? "楕円" : "rect"): \(broken.count) 件 — \(broken.prefix(8).joined(separator: " / "))")
    }

    /// **長い向きが 10 画素以上の細い塗りは、置く位置による揺れが 12% に収まる** (#1934 の 2 回目の
    /// 反証 2)。長い形は端の列 (楕円は中心の片) の数が置く位置で 1 つ振れるので、揺れは rect で
    /// 1 / 長さ、楕円で 4 / (π 長さ) ほど残る (長さ 10 で 10%・12.7% が上限)。`fill(_:)` の説明が
    /// 言う「1 割ほど」を、長さ 10 の少し上で縛る。
    @Test(
        "長い向きが 10 画素以上の細い shader() の塗りは、置く位置による揺れが 12% に収まる (#1934)",
        arguments: [false, true])
    func longThinFillsStayWithinTheirBound(_ isEllipse: Bool) throws {
        let lengths: [Float] = [10.01, 10.5, 11]
        let shifts: [Float] = [0, 0.1, 0.25, 0.4, 0.5, 0.75]
        let thin: Float = 0.5
        func light(tall: Bool, length: Float, shift: Float, shaded: Bool) throws -> Double {
            let canvas = try Self.makeCanvas(density: 1)
            try Self.draw(on: canvas) {
                canvas.background(0)
                canvas.noStroke()
                canvas.fill(255)
                if shaded {
                    canvas.shader(
                        try canvas.makeShader(
                            "float4 paint(Fragment in, Values values) { return in.color; }"))
                }
                let along = 40 + shift
                switch (tall, isEllipse) {
                case (false, false): canvas.rect(along, 30.25, length, thin)
                case (true, false): canvas.rect(30.25, along, thin, length)
                case (false, true): canvas.ellipse(along, 30.5, length, thin)
                case (true, true): canvas.ellipse(30.5, along, thin, length)
                }
            }
            return Self.totalSum(try canvas.target.readPixels())
        }
        var broken: [String] = []
        var worst = 0.0
        for tall in [false, true] {
            for length in lengths {
                for shift in shifts {
                    let shaded = try light(tall: tall, length: length, shift: shift, shaded: true)
                    // rect は面積と、楕円は同じ位置の距離関数の経路と比べる
                    let reference =
                        isEllipse
                        ? try light(tall: tall, length: length, shift: shift, shaded: false)
                        : Double(length * thin)
                    let deviation = abs(shaded - reference) / reference
                    worst = max(worst, deviation)
                    if deviation > 0.12 {
                        broken.append("\(tall ? "縦" : "横")・長さ \(length)・ずらし \(shift): \(shaded) (比べる相手 \(reference))")
                    }
                }
            }
        }
        #expect(
            broken.isEmpty,
            "\(isEllipse ? "楕円" : "rect") (最大のずれ \(worst)): \(broken.prefix(8).joined(separator: " / "))")
    }

    /// **どの向きも描く画素で細いが形としては長い `rect` と、剪断で弦が辺の隔たりに縛られる `rect` は
    /// 補わず、三角形のまま描く** (#1934 の 2 回目の反証 1)。回した後に縦横で倍率の違う拡大や剪断を
    /// 掛けると、2 組の辺の隔たりがどちらも 1 を割ったまま形は長くなる。そこへ「小さい形」や「帯」の
    /// 手当てを当てると形が壊れる — `scale(1, 0.05)` の下で 45° 回した 4×4 の `rect` (幅 5.66 の細い
    /// 菱形) が描く画素 1 つの正方形に潰れ、10×10 は幅 14.1 が 8 列に縮み、`scale(1, 0.02)` の
    /// 20×20 と `shearX(atan(20))` の 10×0.9 は弦が辺の隔たりに縛られて暗くなり、横へ伸びていた。
    /// 補いの手当てが正しいと言えない形は、補わない側へ倒す (直す前より悪くはしない)。
    ///
    /// 補わないことは、同じ 4 隅の `quad` (名指しの基本図形ではないので補わない・同じ割り方) と画素が
    /// 一致することで見る。あわせて、小さい形 (回した 0.8×0.8) はこれまでどおり面積で出ることを見る。
    @Test("どの向きも細い長い rect と剪断で弦が縛られる rect は補わず、三角形のまま描く (#1934)")
    func longRectsThinBothWaysAreNotCollapsed() throws {
        typealias Case = (label: String, place: (Canvas) -> Void, size: SIMD2<Float>)
        let cases: [Case] = [
            ("scale(1, 0.05)・rotate(π/4)・4×4", { $0.scale(1, 0.05); $0.rotate(Float.pi / 4) }, SIMD2(4, 4)),
            ("scale(1, 0.05)・rotate(π/4)・10×10", { $0.scale(1, 0.05); $0.rotate(Float.pi / 4) }, SIMD2(10, 10)),
            ("scale(1, 0.02)・rotate(π/4)・20×20", { $0.scale(1, 0.02); $0.rotate(Float.pi / 4) }, SIMD2(20, 20)),
            ("shearX(atan(20))・10×0.9", { $0.shearX(atan(Float(20))) }, SIMD2(10, 0.9)),
        ]
        func render(_ shape: Case, shift: Float, asQuad: Bool) throws -> PixelBuffer {
            let canvas = try Self.makeCanvas(density: 1)
            try Self.draw(on: canvas) {
                canvas.background(0)
                canvas.noStroke()
                canvas.fill(255)
                canvas.shader(
                    try canvas.makeShader(
                        "float4 paint(Fragment in, Values values) { return in.color; }"))
                canvas.translate(30 + shift, 60 + shift * 0.7)
                shape.place(canvas)
                let (w, h) = (shape.size.x, shape.size.y)
                if asQuad {
                    canvas.quad(0, 0, w, 0, w, h, 0, h)
                } else {
                    canvas.rect(0, 0, w, h)
                }
            }
            return try canvas.target.readPixels()
        }
        var broken: [String] = []
        for shape in cases {
            for shift: Float in [0, 0.3, 0.5] {
                let rect = try render(shape, shift: shift, asQuad: false)
                let quad = try render(shape, shift: shift, asQuad: true)
                var differing = 0
                for y in 0..<rect.height {
                    for x in 0..<rect.width where rect[x, y].premultipliedRed != quad[x, y].premultipliedRed { differing += 1 }
                }
                if differing > 0 { broken.append("\(shape.label)・ずらし \(shift): \(differing) 画素") }
            }
        }
        #expect(broken.isEmpty, "補ってしまった: \(broken.joined(separator: " / "))")
        // 小さい形は補い続ける: 回した 0.8×0.8 の正方形は面積 0.64 の光で出る
        var small: [String] = []
        for shift: Float in [0, 0.25, 0.3, 0.5] {
            let canvas = try Self.makeCanvas(density: 1)
            try Self.draw(on: canvas) {
                canvas.background(0)
                canvas.noStroke()
                canvas.fill(255)
                canvas.shader(
                    try canvas.makeShader(
                        "float4 paint(Fragment in, Values values) { return in.color; }"))
                canvas.translate(30 + shift, 30 + shift * 0.7)
                canvas.rotate(Float.pi / 4)
                canvas.rect(-0.4, -0.4, 0.8, 0.8)
            }
            let light = Self.totalSum(try canvas.target.readPixels())
            if abs(light - 0.64) > 0.064 { small.append("ずらし \(shift): \(light)") }
        }
        #expect(small.isEmpty, "回した小さい正方形 (期待 0.64): \(small.joined(separator: " / "))")
    }

    /// **寸法や置き方が極端な細い塗りでも落ちない** (#1934 の反証 1)。細長い楕円の片の数を
    /// 整数へ直す前に有限か確かめ、上限で切る。直径が数でない・無限の楕円は補わず、これまでどおり
    /// 周から三角形に割る (距離関数の経路も有限でない半径は置かずに断る)。直す前は、直径 1e20 の
    /// 楕円で片の数を `Int` へ直すところで実行時に落ちていた。
    @Test("寸法や置き方が極端な細い shader() の楕円でも落ちない (#1934)")
    func extremeThinEllipsesDoNotTrap() throws {
        let canvas = try Self.makeCanvas(density: 1)
        let plain = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return in.color; }")
        try canvas.draw {
            canvas.background(0)
            canvas.noStroke()
            canvas.fill(255)
            canvas.shader(plain)
            canvas.ellipse(0, 0, 1e20, 0.5)
            canvas.ellipse(0, 0, Float.infinity, 0.5)
            // 同じ形を続けて置くと、2 つ目で雛形を組む (雛形の口も通す)
            canvas.ellipse(0, 0, 1e20, 0.5)
            canvas.ellipse(0, 0, 1e20, 0.5)
            // 保持した形を、極端な拡大で置く
            let shape = canvas.createShape { canvas.ellipse(0, 0, 40, 0.5) }
            canvas.pushMatrix()
            canvas.scale(1e19, 1)
            canvas.shape(shape)
            canvas.popMatrix()
        }
        // 落ちずに描き終え、面が読める
        let pixels = try canvas.target.readPixels()
        #expect(pixels.width == canvas.pixelWidth)
    }

    /// **立体の線は、置く面の細かさで補う** (#1637)。細かさ 0.5 の本体で記録した `box` の稜線を
    /// 描き場所 (細かさ 1) へ置くと、太さ 1 のまま出る。逆に描き場所で記録して本体へ置くと、
    /// 本体の細かさで補う。保持した線を GPU で組む経路 (#1756) と CPU の帯の両方で見る。
    ///
    /// 直す前は、記録した面の細かさで補いが焼き付いていた (描き場所で太さ 2・半分の濃さ)。
    @Test(
        "保持した立体の線は、置く面の細かさで補う (#1637)",
        arguments: [true, false], [true, false])
    func retainedSolidStrokesFollowTheSurfaceTheyArePlacedOn(
        _ recordOnMain: Bool, _ onGPU: Bool
    ) throws {
        let canvas = try Self.makeCanvas(density: 0.5)
        canvas.placesRetainedStrokesOnGPU = onGPU
        let pad = try canvas.createGraphics(Self.size, Self.size)
        pad.placesRetainedStrokesOnGPU = onGPU
        func record(on surface: Canvas) -> Shape {
            surface.createShape {
                surface.noFill()
                surface.stroke(255)
                surface.strokeWeight(1)
                surface.box(40)
            }
        }
        func place(_ shape: Shape, on surface: Canvas) {
            surface.background(0)
            surface.translate(64, 64, -20)
            surface.shape(shape)
        }
        try canvas.draw {
            pad.beginDraw()
            let shape = recordOnMain ? record(on: canvas) : record(on: pad)
            if recordOnMain { place(shape, on: pad) } else { place(shape, on: canvas) }
            pad.endDraw()
            if recordOnMain { canvas.background(0) }
        }
        let (surface, density): (Canvas, Float) = recordOnMain ? (pad, 1) : (canvas, 0.5)
        let pixels = try surface.target.readPixels()
        let measured = Self.columnSum(pixels, density: density, keepsInside: Amount.box.hasVerticalEdges)
        let expected = 4 * Double(density)
        let route = recordOnMain ? "本体で記録して描き場所" : "描き場所で記録して本体"
        #expect(
            abs(measured - expected) <= 0.1 * expected,
            "\(route)へ置いた box の稜線の列の和: \(measured) (期待 \(expected))")
        // 光の量だけでなく太さも見る。細かさ 1 の面では太さ 1 の満濃度の線で、記録した面の補い
        // (太さ 2・半分の濃さ) が焼き付いていれば、列のいちばん明るい画素が 0.5 になる
        if recordOnMain {
            let column = Int(64 * density)
            let brightest = (0..<pixels.height).map { pixels[column, $0].premultipliedRed }.max() ?? 0
            #expect(brightest > 0.9, "\(route)へ置いた box の稜線のいちばん明るい画素: \(brightest)")
        }
    }

    /// **補っても速い経路から外れない** (#1637)。細かさ 0.5 では既定の太さ 1 がいつも細い側に
    /// 入るので、補いが速い経路を外すと、細かさを下げたスケッチがかえって遅くなる。
    ///
    /// - 組み込みの立体の稜線は GPU で広げる (#1756)。補いは置き場所が持つ (太さと被覆)
    /// - `shader()` の `rect` は、同じ変換の置き場所どうしで畳む
    /// - 保持した形の細い輪郭は、同じ大きさ・向きで置き続けるかぎり 1 度しか組み直さない。回した向きでは
    ///   組み直す — 細い帯の広げ方が向きで変わるため (#2172 の完了条件 3。#2208 の R1 と同じ絞り方)
    @Test("細かさ 0.5 の細い線も、GPU の稜線・畳み・組み直しの控えの速い経路を通る (#1637)")
    func thinStrokesKeepTheFastRoutes() throws {
        let canvas = try Self.makeCanvas(density: 0.5)
        let plain = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return in.color; }")
        var shape = Shape.empty
        for frame in 0..<2 {
            try canvas.draw {
                canvas.background(0)
                canvas.noFill()
                canvas.stroke(255)
                canvas.strokeWeight(1)
                canvas.pushMatrix()
                canvas.translate(64, 64, -20)
                canvas.box(40)
                canvas.popMatrix()
                canvas.closeBatch()
                #expect(
                    canvas.batches.compactMap(\.strokeGeometry).count == 1,
                    "細かさ 0.5 の box の稜線が GPU で広げる経路に入らない")
                canvas.shader(plain)
                // 置き場所ごとに回しても、大きさが同じなら同じ雛形に畳む
                for index in 0..<4 {
                    canvas.pushMatrix()
                    canvas.translate(16 + Float(index) * 20, 16)
                    canvas.rotate(Float(index) * 0.3)
                    canvas.rect(-6, -6, 12, 12)
                    canvas.popMatrix()
                }
                // 1 つ目は畳む相手を待って置き、2 つ目から雛形を開いて置き場所を足す
                #expect(canvas.openFlat != nil, "細い輪郭の rect が畳まれない")
                #expect(canvas.flatInstances.count == 5, "畳んだ置き場所の数: \(canvas.flatInstances.count)")
                canvas.resetShader()
                if frame == 0 { shape = canvas.createShape { canvas.quad(0, 0, 40, 0, 40, 20, 0, 20) } }
                // 同じ大きさ・向きで置き続けるかぎり、組み直すのは 1 度
                for index in 0..<3 {
                    canvas.pushMatrix()
                    canvas.translate(10 + Float(index) * 30, 80)
                    canvas.rotate(0.4)
                    canvas.scale(0.5, 0.5)
                    canvas.shape(shape)
                    canvas.popMatrix()
                }
                // 回した向きでは組み直す (2 フレーム目に 1 度だけ置く)
                if frame == 1 {
                    canvas.pushMatrix()
                    canvas.translate(100, 80)
                    canvas.rotate(0.8)
                    canvas.scale(0.5, 0.5)
                    canvas.shape(shape)
                    canvas.popMatrix()
                }
            }
        }
        #expect(canvas.thinStrokesRebuilt == 2, "組み直した回数: \(canvas.thinStrokesRebuilt)")
    }

    /// **細い塗りを補っても、同じ 2x2 の置き場所どうしは畳み、保持した形は同じ大きさ・向きで
    /// 置き続けるかぎり 1 度しか組み直さない** (#1934)。細かさ 0.5 では高さ 1 の `rect` がいつも細い
    /// 側に入るので、補いが速い経路を外すと、`texture()` の小さな `rect` を並べる絵がかえって遅くなる。
    ///
    /// 畳んだ置き場所は、広げ方を置き場所ごとの記述で頂点段へ渡すので、平行移動だけでなく回転だけが
    /// 違う置き場所も同じ雛形に畳む (#2208)。保持した形は頂点を CPU が置き場所ごとに写して積むので、
    /// 同じ大きさ・向きで置き続けるかぎり 1 度しか組み直さない (向きを変えれば向きごとに 1 度)。
    @Test("細かさ 0.5 の細い塗りも、畳み・組み直しの控えの速い経路を通る (#1934・#2208)")
    func thinFillsKeepTheFastRoutes() throws {
        let canvas = try Self.makeCanvas(density: 0.5)
        let plain = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return in.color; }")
        var shape = Shape.empty
        for frame in 0..<2 {
            try canvas.draw {
                canvas.background(0)
                canvas.noStroke()
                canvas.fill(255)
                canvas.shader(plain)
                for index in 0..<4 { canvas.rect(16 + Float(index) * 20, 16, 12, 1) }
                // 1 つ目は畳む相手を待って置き、2 つ目から雛形を開いて置き場所を足す
                #expect(canvas.openFlat != nil, "細い塗りの rect が畳まれない")
                #expect(canvas.flatInstances.count == 5, "畳んだ置き場所の数: \(canvas.flatInstances.count)")
                // 回転だけが違う置き場所も、同じ雛形に畳む (#2208)
                for index in 0..<4 {
                    canvas.pushMatrix()
                    canvas.translate(16 + Float(index) * 20, 40)
                    canvas.rotate(Float(index) * 0.4 + 0.1)
                    canvas.rect(0, 0, 12, 1)
                    canvas.popMatrix()
                }
                #expect(canvas.flatInstances.count == 9, "回した置き場所を畳んでいない: \(canvas.flatInstances.count)")
                #expect(canvas.thinFillSpans.count == 8)
                if frame == 0 { shape = canvas.createShape { canvas.rect(0, 0, 40, 1) } }
                canvas.resetShader()
                for index in 0..<3 { canvas.shape(shape, 10 + Float(index) * 30, 80) }
            }
        }
        #expect(shape.thinCache.fillsThinned == 1, "組み直した回数: \(shape.thinCache.fillsThinned)")
    }

    /// **記録のときに周を落とした矩形の素材も、貼る絵の読み取り位置を矩形の箱から作る** (#1934 の
    /// 反証 7)。矩形の素材は細さを測る形だけを持ち、周の点を持たない。周の点から箱を作ると箱が
    /// 空になり、広げた片の読み取り位置がどれも 0 (絵の角の 1 画素) になる。
    @Test("周を落とした矩形の素材も、貼る絵の読み取り位置を矩形の箱から作る (#1934)")
    func slimRectRecipesKeepTheirPictureBox() throws {
        let named = Canvas.Outline.NamedFill(
            isEllipse: false, center: SIMD2(10, 20), half: SIMD2(8, 0.25))
        let recipe = RingFillRecipe(
            outline: Canvas.Outline(points: [], isClosed: true, namedFill: named),
            color: Color(premultipliedRed: 1, green: 1, blue: 1, alpha: 1), hasPicture: true,
            transform: .identity, uv: SIMD2(0, 0))
        let pieces = try #require(Canvas.thinFillPieces(named, by: matrix_identity_float2x2))
        let built = Canvas.thinFillVertices(pieces, recipe: recipe)
        let across = built.vertices.map(\.uv.x)
        let along = built.vertices.map(\.uv.y)
        #expect(across.min() == 0 && across.max() == 1, "横の読み取り位置: \(across)")
        #expect(along.min() == 0 && along.max() == 1, "縦の読み取り位置: \(along)")
    }

    /// **保持した形の細い塗りの控えは、頂点の総量の上限を越えず、古いものから捨てる** (#1934 の
    /// 反証 5)。鍵は描く画素へ写す 2x2 そのものなので、回して置き続ける形は塗りの数 × 置いた向きの
    /// 数だけ鍵が増え、細長い楕円は 1 件が数百頂点になる。件数では切れないので、刻み直した頂点の
    /// 控え (`rescaledCacheStaysWithinItsBudget`) と同じく頂点の総量で切る。
    @Test("保持した形の細い塗りの控えは、頂点の総量の上限を越えず、古いものから捨てる (#1934)")
    func thinFillCacheStaysWithinItsBudget() throws {
        let canvas = try Self.makeCanvas(density: 1)
        let plain = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return in.color; }")
        var retained: Shape?
        try canvas.draw {
            canvas.background(0)
            canvas.noStroke()
            canvas.fill(255)
            canvas.shader(plain)
            // 長さ 40・高さ 0.5 の楕円は、片 40 個 (240 頂点) で組む
            retained = canvas.createShape {
                for index in 0..<4 { canvas.ellipse(Float(index) * 30, 0, 40, 0.5) }
            }
            canvas.resetShader()
        }
        let shape = try #require(retained)
        let budget = 2_000
        shape.thinCache.thinFillBudget = budget
        var largest = 0
        func place(angle: Float) throws {
            try canvas.draw {
                canvas.background(0)
                canvas.translate(64, 64)
                canvas.rotate(angle)
                canvas.shape(shape)
            }
            largest = max(largest, shape.thinCache.thinFillVertexTotal)
        }
        // 置くたびに向きを変える (回る形)。どの回でも、控えている頂点の数は予算に収まる
        let angles = (0..<30).map { Float($0) * 0.05 }
        for angle in angles { try place(angle: angle) }
        #expect(largest <= budget, "控えた頂点は最大 \(largest) 個 (予算 \(budget))")
        #expect(shape.thinCache.thinFillVertexTotal > 0)
        // 古いものは捨てられている — 最初の向きへ戻ると、組み直す
        let before = shape.thinCache.fillsThinned
        try place(angle: angles[0])
        #expect(shape.thinCache.fillsThinned > before, "古い控えが残っている")
        // 予算を広げれば、同じ向きへ戻っても組み直さない
        shape.thinCache.thinFillBudget = ThinStrokeCache.defaultScaledBudget
        try place(angle: angles[0])
        let settled = shape.thinCache.fillsThinned
        try place(angle: angles[0])
        #expect(shape.thinCache.fillsThinned == settled)
    }

    /// **細くならない答えも、実体の大きさで控えの予算に数える** (#1934 の 2 回目の反証 9)。形の中で
    /// 最も細い塗りの見積もりが 1 を割ると塗りを走査し、細くならなかった塗りも「細くない」と控える。
    /// 1 件は鍵・項目・使った順の記録で 200 バイトほどあるので、重さ 1 (頂点 1 つ・32 バイト) で
    /// 数えると、回して置き続ける形 1 つで答えだけが予算の 6 倍ほど溜まる。
    @Test("細くならない答えも、実体の大きさで控えの予算に数える (#1934)")
    func thinFillCacheWeighsItsAnswers() throws {
        let canvas = try Self.makeCanvas(density: 1)
        let plain = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return in.color; }")
        var retained: Shape?
        try canvas.draw {
            canvas.background(0)
            canvas.noStroke()
            canvas.fill(255)
            canvas.shader(plain)
            retained = canvas.createShape { canvas.rect(0, 0, 40, 2) }
            canvas.resetShader()
        }
        let shape = try #require(retained)
        let budget = 60
        shape.thinCache.thinFillBudget = budget
        // `scale(0.4, 1)` の下の 40×2 は、見積もり (短い辺 2 × 0.4 = 0.8) では細くなりうるが、
        // 実際は描く画素で 16×2 で細くない。向きを変えるたびに「細くない」の答えが 1 件増える
        for index in 0..<50 {
            try canvas.draw {
                canvas.background(0)
                canvas.translate(64, 64)
                canvas.rotate(Float(index) * 0.05)
                canvas.scale(0.4, 1)
                canvas.shape(shape)
            }
        }
        let held = shape.thinCache.thinFillEntryCount
        #expect(held >= 1, "細くないの答えを控えていない")
        #expect(
            held * ThinStrokeCache.thinFillEntryOverhead <= budget,
            "答えを \(held) 件控えた (1 件 \(ThinStrokeCache.thinFillEntryOverhead) 頂点ぶん・予算 \(budget))")
    }

    /// **細い線の端は、線に沿っては元の太さの半分だけ出る** (#1637)。
    ///
    /// 帯を描く画素 1 つへ広げても、端は広げない向き (線に沿う向き) に元の太さで出す。端まで
    /// 広げた幅で丸めると、端の光が元の 1 / 太さ 倍になる (細かさ 0.5 の太さ 1 で約 2 倍)。
    /// 短い横線を置く位置を描く画素の 1/16 ずつ 16 通りにずらし、描いた画素の和の平均を、描く
    /// 画素での元の面積 (帯 + 両端) と比べる。三角形の経路は縁に AA が無いので 1 回ごとの和は
    /// 画素の中心を拾う数で揺れるが、ずらして平均すると面積に近づく。
    @Test(
        "細い線の端は、置く位置を均すと描く画素での元の面積ぶんの光で出る (#1637)",
        arguments: [StrokeCap.round, .project], [(Float(0.5), Float(1)), (Float(1), Float(0.5))])
    func thinCapsKeepTheirArea(_ cap: StrokeCap, _ case: (density: Float, weight: Float)) throws {
        let (density, weight) = `case`
        let length: Float = 2
        var total = 0.0
        let steps = 16
        for step in 0..<steps {
            let shift = Float(step) / Float(steps) / density
            let canvas = try Self.makeCanvas(density: density)
            let plain = try canvas.makeShader(
                "float4 paint(Fragment in, Values values) { return in.color; }")
            try canvas.draw {
                canvas.background(0)
                canvas.stroke(255)
                canvas.strokeWeight(weight)
                canvas.strokeCap(cap)
                canvas.shader(plain)
                canvas.line(40 + shift, 40 + shift * 0.6, 40 + length + shift, 40 + shift * 0.6)
            }
            total += Self.totalSum(try canvas.target.readPixels())
        }
        let average = total / Double(steps)
        let drawn = Double(weight * density)
        let ends = cap == .round ? Double.pi * drawn * drawn / 4 : drawn * drawn
        let expected = drawn * Double(length * density) + ends
        #expect(
            abs(average - expected) <= 0.1 * expected,
            "細かさ \(density)・太さ \(weight)・\(cap) の短い線の光の平均: \(average) (期待 \(expected))")
    }

    /// **縦と横で倍率の違う変換で、細い辺に合わせた端と角が描く画素ではみ出さない** (#1637)。
    ///
    /// `scale(4, 0.25)` の `quad` の角は、縦の辺 (描く画素で太い) の外の縁より外へ出ない。
    /// `scale(1, 0.1)` の横の `line` の丸い端は、線の端から元の太さの半分より先へ出ない。
    /// 端と角の大きさを形自身の座標で等方的に決めていた頃は、角が横へ 8 画素、端が約 4.5 画素
    /// はみ出した。
    @Test("縦横で倍率の違う変換の細い線の端と角は、描く画素ではみ出さない (#1637)")
    func stretchedCapsAndJoinsStayInside() throws {
        let canvas = try Self.makeCanvas(density: 1)
        let plain = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return in.color; }")
        try canvas.draw {
            canvas.background(0)
            canvas.noFill()
            canvas.stroke(255)
            canvas.strokeWeight(1)
            canvas.shader(plain)
            canvas.pushMatrix()
            canvas.translate(30, 20)
            canvas.scale(4, 0.25)
            canvas.quad(0, 0, 16, 0, 16, 120, 0, 120)
            canvas.popMatrix()
            canvas.pushMatrix()
            canvas.translate(30, 100)
            canvas.scale(1, 0.1)
            canvas.line(0, 0, 60, 0)
            canvas.popMatrix()
        }
        let pixels = try canvas.target.readPixels()
        func lit(_ columns: Range<Int>, _ rows: Range<Int>) -> Double {
            var sum = 0.0
            for y in rows { for x in columns { sum += Double(pixels[x, y].premultipliedRed) } }
            return sum
        }
        // quad: 左の縦の辺は描く画素で x = 30 ± 2 (+0.5 の寄せ)。その外 (x < 28) に光は無い
        #expect(lit(18..<28, 10..<60) == 0, "quad の角が縦の辺の外へはみ出した: \(lit(18..<28, 10..<60))")
        // line: 端は x = 30 と 90 (+0.5)。丸い端は元の太さの半分 (0.5) まで。その先 (x ≥ 92・x < 29) に光は無い
        #expect(lit(92..<100, 95..<106) == 0, "線の右の端がはみ出した: \(lit(92..<100, 95..<106))")
        #expect(lit(20..<29, 95..<106) == 0, "線の左の端がはみ出した: \(lit(20..<29, 95..<106))")
    }

    /// **置き換える混ぜ方でも、細い輪郭の帯の下の塗りは残る** (#1637)。
    ///
    /// 広げた帯は覆う割合 (被覆) だけを置き換え、残りは下地を残す (`S·c + D·(1 − c)`)。塗りの上に
    /// 置いた輪郭では、帯の下の塗りが見える — 距離関数の経路の置き換え (`S·s + F·(f − o)`・
    /// #1867 決定 1) と同じ向きである。被覆をそのまま置き換えていた頃は、帯の画素が `S·c` に
    /// 置き換わって塗りが消え、不透明度 `c` の穴になった。
    @Test("置き換える混ぜ方の細い輪郭は、帯の下の塗りを消さない (#1637)", arguments: [false, true])
    func replacingThinOutlinesKeepTheFillUnderneath(_ solid: Bool) throws {
        let canvas = try Self.makeCanvas(density: 0.5)
        let plain = try canvas.makeShader(
            "float4 paint(Fragment in, Values values) { return in.color; }")
        try canvas.draw {
            canvas.background(0)
            canvas.blendMode(.replace)
            canvas.fill(255)
            canvas.stroke(0)
            canvas.strokeWeight(1)
            canvas.shader(plain)
            if solid {
                canvas.beginShape()
                canvas.vertex(20, 20, 0)
                canvas.vertex(100, 20, 0)
                canvas.vertex(100, 100, 0)
                canvas.vertex(20, 100, 0)
                canvas.endShape(.close)
            } else {
                canvas.rect(20, 20, 80, 80)
            }
        }
        let pixels = try canvas.target.readPixels()
        // 不透明な塗りと不透明な輪郭なので、置いた所はどこも不透明のまま
        var holes = 0
        for y in 0..<pixels.height {
            for x in 0..<pixels.width where pixels[x, y].alpha < 0.99 { holes += 1 }
        }
        #expect(holes == 0, "\(solid ? "立体" : "平面")の置き換える輪郭が開けた穴: \(holes) 画素")
        // 上の辺の帯の行 (描く画素で y = 10) の真ん中は、塗りが半分透けて見える (帯の被覆 0.5)
        let band = pixels[30, 10].premultipliedRed
        #expect(band > 0.25, "帯の下の塗りが消えた: \(band)")
    }

    // MARK: - 形の口

    /// 位置・矩形で比べる口。**口を足したら、ここに 1 行足す** (型の説明の表)。
    enum Outline: String, CaseIterable, Sendable {
        case fill = "塗りの位置"
        case thickLine = "太い line の位置 (距離関数)"
        case thickQuad = "太い quad の輪郭の位置 (三角形の経路)"
        case blur = "効果の半径 (blur)"
        case effectPosition = "効果の断片の position"
        case effectSize = "効果の断片の size"
        case paintPosition = "塗りの断片の position"
        case paintResolution = "塗りの断片の resolution"
        case clip = "切り抜きの矩形"
        case text = "字形"
        case shadow = "影の焼き付け"
        case particles = "粒の大きさ"
        case image = "画像の貼り方"

        /// 置く位置のずらし (出す画素)。切り抜きは縁を整数から 0.1…0.9 ずらす (#1641 完了条件 4)。
        var offsets: [Float] {
            switch self {
            case .clip: [0, 0.1, 0.25, 0.5, 0.75, 0.9]
            case .effectPosition, .effectSize, .paintPosition, .paintResolution, .particles: [0]
            default: [0, 0.5, 1, 1.5]
            }
        }

        /// 白黒にする濃さ。効果の半径は、ぼけの裾と肩の 2 か所で切る (どちらも半径で動く)。
        var thresholds: [Float] { self == .blur ? [0.25, 0.75] : [0.5] }

        /// 細かさ 1 の同じ絵ではなく、同じ細かさの別の絵と比べるか。
        var hasReference: Bool { self == .clip }

        @MainActor
        func draw(on canvas: Canvas, offset o: Float, reference: Bool) throws {
            canvas.background(0)
            canvas.noStroke()
            canvas.fill(255)
            switch self {
            case .fill:
                canvas.rect(20.5 + o, 30.25 + o, 50, 40)
            case .thickLine:
                canvas.stroke(255)
                canvas.strokeWeight(6)
                canvas.line(20 + o, 30 + o, 100 + o, 90 + o)
            case .thickQuad:
                canvas.noFill()
                canvas.stroke(255)
                canvas.strokeWeight(6)
                canvas.quad(20 + o, 30 + o, 100 + o, 24 + o, 96 + o, 100 + o, 30 + o, 90 + o)
            case .blur:
                canvas.rect(40 + o, 40 + o, 48, 48)
                canvas.effects([.blur(radius: 6)])
            case .effectPosition:
                canvas.effects([.custom(try canvas.makeEffect(Self.checker("in.position")))])
            case .effectSize:
                canvas.effects([.custom(try canvas.makeEffect(Self.checker("in.place * in.size")))])
            case .paintPosition:
                canvas.shader(try canvas.makeShader(Self.paintChecker("in.position")))
                canvas.rect(0, 0, 128, 128)
            case .paintResolution:
                canvas.shader(try canvas.makeShader(Self.paintChecker("in.place * in.resolution")))
                canvas.rect(0, 0, 128, 128)
            case .clip:
                let (x, y, w, h) = (20 + o, 30 + o, 51, 40.5 - o)
                if reference {
                    canvas.rect(x, y, w, h)
                } else {
                    canvas.clip(x, y, w, h)
                    canvas.rect(0, 0, 128, 128)
                    canvas.noClip()
                }
            case .text:
                canvas.textSize(56)
                canvas.text("Hm", 16 + o, 90 + o)
            case .shadow:
                canvas.ambientLight(80)
                canvas.directionalLight(.linear(red: 1, green: 1, blue: 1), 0.5, 0.4, -1)
                canvas.shadows(true)
                canvas.fill(255)
                canvas.pushMatrix()
                canvas.translate(64, 64, 0)
                canvas.plane(128, 128)
                canvas.popMatrix()
                canvas.translate(52 + o, 52 + o, 30)
                canvas.box(24)
            case .particles:
                let dust = try canvas.makeParticles(count: 4)
                var randomness = Randomness(seed: 1686)
                canvas.emit(
                    dust, from: .point(64.5, 60.25), toward: .plane(0...0),
                    rate: (4 / canvas.deltaTime).nextUp, speed: 0...0, life: 100...100,
                    size: 20...20, color: .linear(red: 1, green: 1, blue: 1), using: &randomness)
                canvas.particles(dust)
            case .image:
                let picture = try canvas.createImage(8, 8)
                for y in 0..<8 {
                    for x in 0..<8 where (x / 2 + y / 2) % 2 == 0 {
                        picture.set(x, y, .linear(red: 1, green: 1, blue: 1))
                    }
                }
                canvas.image(picture, 20.5 + o, 30.5 + o, 64, 64)
            }
        }

        /// `floor(座標 / 8)` の市松を出す効果。
        static func checker(_ coordinate: String) -> String {
            """
            float4 effect(Pixel in, Values values) {
                float2 cell = floor((\(coordinate)) / 8.0);
                return fmod(cell.x + cell.y, 2.0) < 0.5 ? float4(1, 1, 1, 1) : float4(0, 0, 0, 1);
            }
            """
        }

        /// `floor(座標 / 8)` の市松で塗る断片。
        static func paintChecker(_ coordinate: String) -> String {
            """
            float4 paint(Fragment in, Values values) {
                float2 cell = floor((\(coordinate)) / 8.0);
                return fmod(cell.x + cell.y, 2.0) < 0.5 ? float4(1, 1, 1, 1) : float4(0, 0, 0, 1);
            }
            """
        }
    }

    /// 出す面を描いて読む。
    @MainActor
    private static func output(
        _ mouth: Outline, density: Float, offset: Float, reference: Bool = false
    ) throws -> PixelBuffer {
        let canvas = try makeCanvas(density: density)
        try draw(on: canvas) { try mouth.draw(on: canvas, offset: offset, reference: reference) }
        return try canvas.output.readPixels()
    }

    /// 1 フレーム描く。描く中で投げた失敗 (断片の組み立てなど) は、描き終えてから投げ直す。
    @MainActor
    private static func draw(on canvas: Canvas, _ body: () throws -> Void) throws {
        var failure: (any Error)?
        try canvas.draw {
            do { try body() } catch { failure = error }
        }
        if let failure { throw failure }
    }

    /// `candidate` を `threshold` で白黒にした形が、`reference` の形から `reach` 画素より
    /// 遠くずれている画素の数と、最初のいくつかの場所。
    ///
    /// `reference` の値がちょうど半分に近い画素は、どちらへ倒れても正しいので数えない。
    static func displaced(
        _ candidate: PixelBuffer, from reference: PixelBuffer, threshold: Float, reach: Int
    ) -> (count: Int, examples: [String]) {
        func white(_ buffer: PixelBuffer, _ x: Int, _ y: Int) -> Bool { buffer[x, y].premultipliedRed > threshold }
        var count = 0
        var examples: [String] = []
        for y in 0..<reference.height {
            for x in 0..<reference.width {
                let value = reference[x, y].premultipliedRed
                guard abs(value - threshold) > 0.05 else { continue }
                let wanted = white(candidate, x, y)
                guard wanted != (value > threshold) else { continue }
                // 近くの `reach` 画素以内に、比べる相手の同じ色があればずれの内
                var near = false
                for dy in -reach...reach {
                    for dx in -reach...reach {
                        let (nx, ny) = (x + dx, y + dy)
                        guard nx >= 0, ny >= 0, nx < reference.width, ny < reference.height else {
                            continue
                        }
                        if white(reference, nx, ny) == wanted { near = true }
                    }
                }
                if !near {
                    count += 1
                    if examples.count < 4 { examples.append("(\(x), \(y))") }
                }
            }
        }
        return (count, examples)
    }

    /// 位置・矩形の口が、細かさによらず出す画素で見て同じ形に出る。
    @Test("位置・矩形の口は、細かさによらず出す画素で見て同じ形に出る", arguments: Outline.allCases)
    func outlineStaysInPlace(_ mouth: Outline) throws {
        var broken: [String] = []
        for offset in mouth.offsets {
            let full = try Self.output(mouth, density: 1, offset: offset)
            // 何も描かれない絵どうしを比べて緑にしない
            let whites = full.components.enumerated().filter { $0.offset % 4 == 0 && $0.element > 0.5 }.count
            try #require(
                whites > 0 && whites < Self.size * Self.size,
                "\(mouth.rawValue): 細かさ 1 の絵が白黒に分かれない (白 \(whites) 画素)")
            for density in Self.densities {
                let candidate =
                    density == 1 ? full : try Self.output(mouth, density: density, offset: offset)
                let reference =
                    mouth.hasReference
                    ? try Self.output(mouth, density: density, offset: offset, reference: true)
                    : full
                // 描く画素の半分を、出す画素へ直したもの (細かさ 1 で 0・0.5 で 1)
                let reach = Int((0.5 / density).rounded(.down))
                for threshold in mouth.thresholds {
                    let (count, examples) = Self.displaced(
                        candidate, from: reference, threshold: threshold, reach: reach)
                    if count > 0 {
                        broken.append(
                            "細かさ \(density)・ずらし \(offset)・濃さ \(threshold): \(count) 画素"
                                + " (\(examples.joined(separator: " ")))")
                    }
                }
            }
        }
        #expect(broken.isEmpty, "\(mouth.rawValue): \(broken.joined(separator: " / "))")
    }
}
