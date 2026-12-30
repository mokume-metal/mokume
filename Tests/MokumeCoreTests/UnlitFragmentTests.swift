// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCore

/// 光と周囲の分岐を外した断片を、どの頂点関数で組むかの検査 ([#1778])。GPU を要しない。
///
/// **絵では見分けられない退行を、ここで捕まえる。** 平面と立体の輪郭で分岐を残しても
/// 色は変わらない (分岐は必ず偽になる) — 変わるのは速さだけなので、台帳も画素の検査も
/// 黙る。逆に立体の塗りから分岐を外すと光も周囲も背景も消えるが、それは光の検査
/// (`LightTests` など) が絵で捕まえる。ここが見るのは前者の側である。
///
/// **見るのは、組み立てが特化に渡す値そのもの** (``ShapePipeline/fragmentConstants(vertexFunctionName:formFlags:)``)。
/// 表 (``ShapePipeline/shapeLit(forVertexFunction:)``) だけを見ていた頃は、組み立てが表を
/// 通さずに `true` を渡しても緑のままだった ([#2293])。
///
/// [#1778]: https://github.com/mokume-metal/mokume/issues/1778
/// [#2293]: https://github.com/mokume-metal/mokume/issues/2293
@Suite("光の分岐を外す断片")
struct UnlitFragmentTests {
    /// **平面と立体の輪郭は分岐を外す。** どちらも向きを 0 で出し、光も周囲も持たない列。
    @Test func flatAndSolidStrokeDropTheLightingBranches() {
        #expect(ShapePipeline.shapeLit(forVertexFunction: ShapePipeline.flatVertexFunctionName) == false)
        #expect(
            ShapePipeline.shapeLit(forVertexFunction: ShapePipeline.solidStrokeVertexFunctionName)
                == false)
    }

    /// **立体の塗りは分岐を残す** — 光・周囲・背景のすべてがこの頂点関数の列を通る。
    @Test func solidFillKeepsTheLightingBranches() {
        #expect(ShapePipeline.shapeLit(forVertexFunction: ShapePipeline.solidVertexFunctionName))
    }

    /// **知らない頂点関数は分岐を残す側に倒す。** 外してよいのは「必ず偽」と言える関数だけ
    /// なので、名前を足したときに黙って外れる形にしない。
    @Test func unknownVertexFunctionsKeepTheLightingBranches() {
        #expect(ShapePipeline.shapeLit(forVertexFunction: "someFutureVertexMain"))
    }

    /// **組み立てが特化に渡す値。** 三角形の経路の断片には光の有無だけを、基本図形の断片には
    /// 旗だけを渡す — 読まない値を渡す先は無い。
    @Test func theAssemblyPassesTheLightingDecisionThrough() {
        typealias Constants = ShapePipeline.FragmentConstants
        func constants(_ vertex: String, _ flags: UInt32? = nil, samples: Int = 4) -> Constants {
            ShapePipeline.fragmentConstants(vertexFunctionName: vertex, formFlags: flags, sampleCount: samples)
        }
        #expect(constants(ShapePipeline.flatVertexFunctionName) == Constants(lit: false, multisampled: true))
        #expect(constants(ShapePipeline.solidStrokeVertexFunctionName) == Constants(lit: false, multisampled: true))
        #expect(constants(ShapePipeline.solidVertexFunctionName) == Constants(lit: true, multisampled: true))
        #expect(constants("someFutureVertexMain") == Constants(lit: true, multisampled: true))
        // 1 標本の面では、縁の画素の値を範囲に収める処理を外す (#4394)
        #expect(
            constants(ShapePipeline.solidVertexFunctionName, samples: 1) == Constants(lit: true, multisampled: false))
        // 平面の特化した組は、列が読む面と色の事実も渡す (#4405)
        let white = ShapePipeline.FlatVariantKey(readsWhite: true, uniformColor: false, column: .blend)
        #expect(
            ShapePipeline.fragmentConstants(
                vertexFunctionName: ShapePipeline.flatVertexFunctionName, formFlags: nil, flatVariant: white,
                sampleCount: 4)
                == Constants(lit: false, multisampled: true, readsWhite: true, uniformColor: false))
        // 基本図形の断片は kShapeLitValue も kShapeMultisampledValue も読まない
        let flags = FormInstance.fillsFlag | FormInstance.strokesFlag
        #expect(
            constants(ShapePipeline.flatVertexFunctionName, flags)
                == Constants(formFlags: flags, lit: nil))
    }
}
