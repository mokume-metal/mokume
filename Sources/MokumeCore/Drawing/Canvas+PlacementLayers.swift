// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

/// 形自身の座標の外接 (立体を含む 3 次元) の控え。形 1 つに 1 つ。
///
/// 外接は、置いた形が描く画素をすべて覆わなければならない (``Canvas/placementLayers(of:at:)`` が層の中は
/// 重ならないとみなす根拠)。記録した頂点だけでなく、置くときに組み直す幾何も含める:
///
/// - 拡大して置くと刻み直す楕円・弧の周 (``RingFillRecipe``・``ThinStrokeRecipe``)。記録した多角形は周に内接
///   するので、刻み直した周は記録した頂点の外へ出る。周の中心 (``Canvas/Outline/unmoved`` のずれ) に置いた
///   楕円の箱で覆う
/// - 刻み直す輪郭の帯と円板。周の点から、継ぎ目と四角い端は太さの半分 × √2 (``Canvas/joinRim(toward:_:half:join:)``)、
///   丸い端と継ぎ目は太さの半分までしか出ないので、点の箱を太さぶん広げて覆う
///
/// 置き場所の拡大によらず画面で太さの決まる立体の線は、ここでは覆わず、太さだけを持つ (置くときに描く画素へ直す)。
final class PlacementBoundsCache {
    struct Bounds {
        var lower: SIMD3<Float>
        var upper: SIMD3<Float>
        /// 立体の線のいちばん太い太さ (キャンバスの単位)。線が無ければ 0。
        var solidStrokeWeight: Float
        /// 置いた後に細くなると組み直す、開いた端を持つ輪郭があるか (``ThinStrokeRecipe/cutsEndsAtColumns``)。
        var hasOpenThinStrokes: Bool
    }

    private var measured = false
    private var bounds: Bounds?

    /// `shape` の外接。数の点が 1 つも無ければ `nil`。
    func bounds(of shape: Shape) -> Bounds? {
        if measured { return bounds }
        measured = true
        bounds = Self.measure(shape)
        return bounds
    }

    private static func measure(_ shape: Shape) -> Bounds? {
        var lower = SIMD3<Float>(repeating: .infinity)
        var upper = SIMD3<Float>(repeating: -.infinity)
        func include(_ point: SIMD3<Float>) {
            guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { return }
            lower = simd_min(lower, point)
            upper = simd_max(upper, point)
        }
        /// 形自身の座標の平面の箱 `low`…`high` を `matrix` で写した 4 隅。
        func include(low: SIMD2<Float>, high: SIMD2<Float>, by matrix: simd_float4x4) {
            for corner in [low, SIMD2(high.x, low.y), high, SIMD2(low.x, high.y)] {
                let placed = matrix * SIMD4(corner.x, corner.y, 0, 1)
                include(SIMD3(placed.x, placed.y, placed.z))
            }
        }
        // 平面の頂点 (輪郭の帯を含む)
        for vertex in shape.vertices { include(SIMD3(vertex.position, 0)) }
        // 基本図形。輪郭の太さの半分と、端の形が出っ張るぶん (`formVertexMain` と同じ 1.5 倍) を足す
        for form in shape.forms {
            let halfWeight = form.size.z * 1.5
            let half =
                form.meta.x == FormInstance.Kind.line.rawValue
                ? SIMD2(form.size.x + halfWeight, halfWeight)
                : SIMD2(form.size.x + halfWeight, form.size.y + halfWeight)
            let origin = SIMD2(form.offset.x, form.offset.y)
            let columnU = SIMD2(form.linear.x, form.linear.y)
            let columnV = SIMD2(form.linear.z, form.linear.w)
            for (u, v) in [(-half.x, -half.y), (half.x, -half.y), (half.x, half.y), (-half.x, half.y)] {
                include(SIMD3(origin + columnU * u + columnV * v, 0))
            }
        }
        // 立体の頂点 (線の帯を含む)
        for vertex in shape.solidVertices { include(vertex.position) }
        // 拡大して置くと刻み直す塗りの周
        for fill in shape.fillRanges {
            let outline = fill.recipe.outline
            guard let ring = outline.ring else { continue }
            let center = outline.unmoved?.offset ?? .zero
            let radius = SIMD2(abs(ring.radiusX), abs(ring.radiusY))
            include(low: center - radius, high: center + radius, by: fill.recipe.transform.matrix)
        }
        // 拡大して置くと刻み直す輪郭
        for stroke in shape.strokeRanges {
            guard let recipe = stroke.thin, recipe.mayRescale else { continue }
            var low = SIMD2<Float>(repeating: .infinity)
            var high = SIMD2<Float>(repeating: -.infinity)
            if let ring = recipe.outline.ring {
                let center = recipe.outline.unmoved?.offset ?? .zero
                let radius = SIMD2(abs(ring.radiusX), abs(ring.radiusY))
                low = center - radius
                high = center + radius
            }
            for point in recipe.outline.points where point.x.isFinite && point.y.isFinite {
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
            guard low.x <= high.x, low.y <= high.y else { continue }
            let reach = SIMD2<Float>(repeating: abs(recipe.weight))
            include(low: low - reach, high: high + reach, by: recipe.transform.matrix)
        }
        guard lower.x <= upper.x, lower.y <= upper.y, lower.z <= upper.z else { return nil }
        var strokeWeight: Float = 0
        for piece in shape.solidStrokes { strokeWeight = max(strokeWeight, piece.weight) }
        for stroke in shape.gpuStrokes { strokeWeight = max(strokeWeight, stroke.weight) }
        let hasOpenThinStrokes = shape.strokeRanges.contains { $0.thin?.cutsEndsAtColumns ?? false }
        return Bounds(
            lower: lower, upper: upper, solidStrokeWeight: strokeWeight, hasOpenThinStrokes: hasOpenThinStrokes)
    }
}

extension Canvas {
    /// 升目の 1 辺 (描く画素)。
    static let placementLayerCell: Float = 8
    /// 1 つの置き場所がこれより多くの升目を覆うなら、升目を塗らずに「全部と重なる」とみなす。
    static let placementLayerCellLimit = 4096
    /// 外接に寝かせた面の上で足す余白のうち、描く画素で決まるぶん。基本図形の縁を滑らかにする 2 画素と、置いた後に
    /// 細くなった線と塗りを 1 画素へ広げる片側の 0.5 画素。どちらも寝かせた面の単位 (``unitsPerDrawnPixel``) で
    /// 測って視点を通るので、視点が画面を拡大すれば画面でも拡大される。
    static let placementLayerDrawnMargin: Float = 2.5
    /// 外接に寝かせた面の上で足す余白のうち、座標の単位で決まるぶん (平面の輪郭と基本図形の半画素の寄せ)。
    static let placementLayerUnitMargin: Float = 0.5

    /// `placements` を重なりの層に分ける。
    ///
    /// 層の番号は「自分より前に置かれて画面で重なるものの最大の層 + 1」で、層の中は置き場所の順のまま。**画面で
    /// 重なる 2 つの置き場所は必ず別の層に入り、前に置いたものが前の層に入る。** 同じ層の置き場所は画面で重ならない
    /// ので、層ごとに区間を一巡して積んでも、1 つずつ置いた絵と画素が変わらない。
    ///
    /// 重なりは、形の外接 (``PlacementBoundsCache``) を寝かせた面の上の余白で広げ、8 隅を置き場所の変換と視点で
    /// 画面へ写した矩形に立体の線の太さを足して、8 画素の升目で見る。外接を画面へ写せない置き場所 (視点の後ろに
    /// 回る・数でない・面積の無い変換) と、升目を ``placementLayerCellLimit`` より多く覆う置き場所は、前後の
    /// すべての置き場所と重なるとみなす。
    ///
    /// 開いた端を持つ細い線は、同じ 2x2 の置き場所どうしで、最初に組んだ置き場所の位相の頂点を使い回す
    /// (``thinVertices(_:placedBy:cache:stroke:)``)。層の順に積むと組む置き場所が変わるので、そうした線が
    /// 細くなる置き場所を含むときは層に分けず、置き場所ごとに 1 層にする。
    func placementLayers(of shape: Shape, at placements: [Placement]) -> [[Placement]] {
        let alone = placements.map { [$0] }
        guard let bounds = shape.placementBounds.bounds(of: shape) else { return alone }
        if bounds.hasOpenThinStrokes {
            for placement in placements {
                let placing = flatView(of: transform.matrix * placement.transform.matrix).placing.matrix
                if Self.thinnestDrawnWeight(shape.thinnestRecordedWeight, by: drawnLinear(placing)) < 1 {
                    return alone
                }
            }
        }
        let cell = Self.placementLayerCell
        let width = Float(pixelWidth)
        let height = Float(pixelHeight)
        let columns = max(1, Int((width / cell).rounded(.up)))
        let rows = max(1, Int((height / cell).rounded(.up)))
        let units = unitsPerDrawnPixel
        // 寝かせた面の上の余白 (座標の単位)。寝かせた面から世界へは回転と平行移動だけ (``laidFlat(_:)``) なので、
        // 世界でもこの長さである
        let planeMargin = Self.placementLayerDrawnMargin * max(units.x, units.y) + Self.placementLayerUnitMargin
        // 立体の線は画面で太さが決まり、描く画素で「太さ ÷ 描く画素 1 つの単位」の幅になる。片側に幅ぶん
        // (太さの半分 × √2 の端と継ぎ目を覆う) を足す
        let solidStroke = bounds.solidStrokeWeight / max(min(units.x, units.y), .leastNormalMagnitude)
        let screenMargin = solidStroke.isFinite ? solidStroke : .infinity
        let clip = flatViewProjection * transform.matrix

        // 置き場所ごとに覆う升目の範囲。`nil` は全部と重なるとみなす置き場所
        var spans: [(columns: ClosedRange<Int>, rows: ClosedRange<Int>)?] = []
        spans.reserveCapacity(placements.count)
        var used: (columns: ClosedRange<Int>, rows: ClosedRange<Int>)?
        for placement in placements {
            let world = transform.matrix * placement.transform.matrix
            guard screenMargin.isFinite,
                let spread = Self.planeSpread(planeMargin, placedBy: world)
            else {
                spans.append(nil)
                continue
            }
            let lower = SIMD3(bounds.lower.x - spread, bounds.lower.y - spread, bounds.lower.z)
            let upper = SIMD3(bounds.upper.x + spread, bounds.upper.y + spread, bounds.upper.z)
            let matrix = clip * placement.transform.matrix
            var minimum = SIMD2<Float>(repeating: .infinity)
            var maximum = SIMD2<Float>(repeating: -.infinity)
            var projected = true
            for index in 0..<8 where projected {
                let corner = SIMD4(
                    index & 1 == 0 ? lower.x : upper.x, index & 2 == 0 ? lower.y : upper.y,
                    index & 4 == 0 ? lower.z : upper.z, 1)
                let point = matrix * corner
                guard point.w > 1e-6, point.x.isFinite, point.y.isFinite, point.w.isFinite else {
                    projected = false
                    break
                }
                let pixel = SIMD2(
                    (point.x / point.w * 0.5 + 0.5) * width, (point.y / point.w * 0.5 + 0.5) * height)
                minimum = simd_min(minimum, pixel)
                maximum = simd_max(maximum, pixel)
            }
            guard projected else {
                spans.append(nil)
                continue
            }
            let spanColumns =
                Self.cellIndex(minimum.x - screenMargin, cell: cell, count: columns)...Self.cellIndex(
                    maximum.x + screenMargin, cell: cell, count: columns)
            let spanRows =
                Self.cellIndex(minimum.y - screenMargin, cell: cell, count: rows)...Self.cellIndex(
                    maximum.y + screenMargin, cell: cell, count: rows)
            guard spanColumns.count * spanRows.count <= Self.placementLayerCellLimit else {
                spans.append(nil)
                continue
            }
            spans.append((spanColumns, spanRows))
            used =
                used.map {
                    (min($0.columns.lowerBound, spanColumns.lowerBound)...max(
                        $0.columns.upperBound, spanColumns.upperBound),
                        min($0.rows.lowerBound, spanRows.lowerBound)...max($0.rows.upperBound, spanRows.upperBound))
                } ?? (spanColumns, spanRows)
        }

        // 升目は置き場所の覆う範囲だけ持つ。升目ごとに、そこを覆う置き場所の最大の層 + 1 (0 は誰も覆っていない)
        let origin = (column: used?.columns.lowerBound ?? 0, row: used?.rows.lowerBound ?? 0)
        let stride = used?.columns.count ?? 0
        var grid = [Int32](repeating: 0, count: stride * (used?.rows.count ?? 0))
        var layerOf: [Int32] = []
        layerOf.reserveCapacity(placements.count)
        var top: Int32 = -1
        // これより前の層へは入れない (全部と重なるとみなした置き場所の次の層)
        var floor: Int32 = 0
        for span in spans {
            guard let span else {
                let layer = top + 1
                floor = layer + 1
                layerOf.append(layer)
                top = layer
                continue
            }
            var layer = floor
            for row in span.rows {
                let base = (row - origin.row) * stride - origin.column
                for column in span.columns { layer = max(layer, grid[base + column]) }
            }
            for row in span.rows {
                let base = (row - origin.row) * stride - origin.column
                for column in span.columns { grid[base + column] = layer + 1 }
            }
            layerOf.append(layer)
            top = max(top, layer)
        }
        var layers = [[Placement]](repeating: [], count: Int(top) + 1)
        for index in placements.indices { layers[Int(layerOf[index])].append(placements[index]) }
        return layers
    }

    /// 寝かせた面の上の長さ `margin` を覆う、形自身の座標の平面 (x・y) の広がり。`world` の 2 本の列 (形の平面の
    /// x・y が世界で向かう先) の最小の特異値で割る。面積の無い・数でない変換は `nil`。
    private static func planeSpread(_ margin: Float, placedBy world: simd_float4x4) -> Float? {
        let u = SIMD3(world.columns.0.x, world.columns.0.y, world.columns.0.z)
        let v = SIMD3(world.columns.1.x, world.columns.1.y, world.columns.1.z)
        let (a, b, c) = (Double(simd_dot(u, u)), Double(simd_dot(u, v)), Double(simd_dot(v, v)))
        // 2x2 のグラム行列の小さいほうの固有値。打ち消しを避けて、行列式 ÷ 大きいほうの固有値で求める
        let larger = (a + c) / 2 + (((a - c) / 2) * ((a - c) / 2) + b * b).squareRoot()
        let determinant = a * c - b * b
        guard larger.isFinite, larger > 0, determinant.isFinite, determinant > 0 else { return nil }
        let smallest = (determinant / larger).squareRoot()
        let spread = Float(Double(margin) / smallest)
        return spread.isFinite ? spread : nil
    }

    /// 描く画素の座標 `value` が入る升目の番号 (面の外は端の升目へ寄せる)。
    private static func cellIndex(_ value: Float, cell: Float, count: Int) -> Int {
        guard value.isFinite else { return value > 0 ? count - 1 : 0 }
        let scaled = min(max((value / cell).rounded(.down), 0), Float(count - 1))
        return Int(scaled)
    }
}
