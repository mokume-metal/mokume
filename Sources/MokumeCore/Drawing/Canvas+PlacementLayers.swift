// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import simd

// #2533 の案 1 (試作・merge しない): 区間が 2 つ以上の形を `shape(_:at:)` でまとめて置くとき、置き場所を
// 画面で重なる前の置き場所より後ろの層へ振り分ける。層ごとに区間を一巡して積めば、前後のある (重なる) 置き場所は
// 必ず別の層に入り、層の中は重ならないので、1 つずつ置いた絵と 1 ビットも変わらない。

/// 形自身の座標の外接 (立体を含む 3 次元) と、画面で足す余白 (画素) の控え。形 1 つに 1 つ。
final class PlacementBoundsCache {
    struct Bounds {
        var lower: SIMD3<Float>
        var upper: SIMD3<Float>
        /// 画面で足す余白 (描く画素)。縁を滑らかにする幅・半画素の寄せ・立体の線の太さ (画面の画素で太さが決まる)
        var pixelMargin: Float
    }

    private var measured = false
    private var bounds: Bounds?

    func bounds(of shape: Shape) -> Bounds? {
        if measured { return bounds }
        measured = true
        var lower = SIMD3<Float>(repeating: .infinity)
        var upper = SIMD3<Float>(repeating: -.infinity)
        func include(_ point: SIMD3<Float>) {
            guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { return }
            lower = simd_min(lower, point)
            upper = simd_max(upper, point)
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
        guard lower.x <= upper.x, lower.y <= upper.y, lower.z <= upper.z else { return nil }
        var strokeWeight: Float = 0
        for piece in shape.solidStrokes { strokeWeight = max(strokeWeight, piece.weight) }
        for stroke in shape.gpuStrokes { strokeWeight = max(strokeWeight, stroke.weight) }
        // 縁のにじみ (基本図形の余白 2 画素)・半画素の寄せ・ラスタライズの 1 画素を覆う 3 画素
        bounds = Bounds(lower: lower, upper: upper, pixelMargin: 3 + strokeWeight)
        return bounds
    }
}

extension Canvas {
    /// 升目の 1 辺 (描く画素)。
    static let placementLayerCell: Float = 8
    /// 1 つの置き場所がこれより多くの升目を覆うなら、升目を塗らずに「全部と重なる」とみなす。
    static let placementLayerCellLimit = 4096

    /// `placements` を重なりの層に分ける。層の番号は「自分より前に置かれて画面で重なるものの最大の層 + 1」で、
    /// 層の中は置き場所の順のまま。外接を画面へ写せない置き場所 (視点の後ろに回る・数でない) は全部と重なるとみなす。
    func placementLayers(of shape: Shape, at placements: [Placement]) -> [[Placement]] {
        guard let bounds = shape.placementBounds.bounds(of: shape) else { return placements.map { [$0] } }
        let cell = Self.placementLayerCell
        let width = Float(pixelWidth)
        let height = Float(pixelHeight)
        let columns = max(1, Int((width / cell).rounded(.up)))
        let rows = max(1, Int((height / cell).rounded(.up)))
        // 升目ごとに、そこを覆う置き場所の最大の層 + 1 (0 は誰も覆っていない)
        var grid = [Int32](repeating: 0, count: columns * rows)
        var layerOf: [Int32] = []
        layerOf.reserveCapacity(placements.count)
        var top: Int32 = -1
        // これより前の層へは入れない (全部と重なるとみなした置き場所の次の層)
        var floor: Int32 = 0
        let clip = flatViewProjection * transform.matrix
        let (lower, upper) = (bounds.lower, bounds.upper)
        let corners: [SIMD4<Float>] = [
            SIMD4(lower.x, lower.y, lower.z, 1), SIMD4(upper.x, lower.y, lower.z, 1),
            SIMD4(lower.x, upper.y, lower.z, 1), SIMD4(upper.x, upper.y, lower.z, 1),
            SIMD4(lower.x, lower.y, upper.z, 1), SIMD4(upper.x, lower.y, upper.z, 1),
            SIMD4(lower.x, upper.y, upper.z, 1), SIMD4(upper.x, upper.y, upper.z, 1),
        ]
        let margin = bounds.pixelMargin
        for placement in placements {
            let matrix = clip * placement.transform.matrix
            var minimum = SIMD2<Float>(repeating: .infinity)
            var maximum = SIMD2<Float>(repeating: -.infinity)
            var projected = true
            for corner in corners {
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
            var layer: Int32
            if projected {
                let firstColumn = Self.cellIndex(minimum.x - margin, cell: cell, count: columns)
                let lastColumn = Self.cellIndex(maximum.x + margin, cell: cell, count: columns)
                let firstRow = Self.cellIndex(minimum.y - margin, cell: cell, count: rows)
                let lastRow = Self.cellIndex(maximum.y + margin, cell: cell, count: rows)
                let covered = (lastColumn - firstColumn + 1) * (lastRow - firstRow + 1)
                projected = covered <= Self.placementLayerCellLimit
                if projected {
                    layer = floor
                    for row in firstRow...lastRow {
                        let base = row * columns
                        for column in firstColumn...lastColumn { layer = max(layer, grid[base + column]) }
                    }
                    for row in firstRow...lastRow {
                        let base = row * columns
                        for column in firstColumn...lastColumn { grid[base + column] = layer + 1 }
                    }
                    layerOf.append(layer)
                    top = max(top, layer)
                    continue
                }
            }
            layer = top + 1
            floor = layer + 1
            layerOf.append(layer)
            top = layer
        }
        var layers = [[Placement]](repeating: [], count: Int(top) + 1)
        for index in placements.indices { layers[Int(layerOf[index])].append(placements[index]) }
        return layers
    }

    /// 画素の座標 `value` が入る升目の番号 (面の外は端の升目へ寄せる)。
    private static func cellIndex(_ value: Float, cell: Float, count: Int) -> Int {
        guard value.isFinite else { return value > 0 ? count - 1 : 0 }
        let scaled = min(max((value / cell).rounded(.down), 0), Float(count - 1))
        return Int(scaled)
    }
}
