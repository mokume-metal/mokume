// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT
//
// 三角形の経路を含む描き切りは 4x の memoryless の面に描き、描く先 (1 標本の正本) へ resolve する
// (ADR-0039 決定 3)。memoryless の面は前の内容を読み込めないので、描き足す描き切りはパスの頭で
// 正本の写しを全標本へ描き戻す。断片は画素ごとに 1 回走り、覆う標本すべてへ同じ値を書くので、
// resolve は描き戻した値をそのまま返す。
//
// Shapes.metal とは別のライブラリにする。同じライブラリへ関数を足すと、既存の頂点関数の組み上がり方が
// 変わりうる (UnitShape.metal の冒頭)。

#include <metal_stdlib>
using namespace metal;

// 頂点を渡さずに画面いっぱいの三角形を 1 枚作る (表示の段・効果と同じ形)。
vertex float4 drawBackVertex(uint index [[vertex_id]]) {
    const float2 corners[3] = { float2(-1, -3), float2(-1, 1), float2(3, 1) };
    return float4(corners[index], 0, 1);
}

// 正本の写しの同じ画素をそのまま返す。
fragment float4 drawBackFragment(
    float4 position [[position]],
    texture2d<float, access::read> picture [[texture(0)]]) {
    return picture.read(uint2(position.xy));
}

// CPU が書いた画素だけを、描く先とは別の面へ移す。移す先は、効果を通す前の絵の控え (#1524) と、次の描き切りへ
// 引き継ぐ標本ごとの色 (ADR-0039 決定 3) である。書き戻す前と後で値の違う画素が書いた画素で、覆う標本すべてへ
// 書いた値を置く。違わない画素は捨て、移す先の前の内容を残す — 画素の書き込みは値そのものを置く (下地と
// 混ぜない) ので、値の差がそのまま書いた画素になる。同じ値を書いた画素は、読んで書き戻しただけの画素と見分け
// られないので、書かなかった扱いになる。
//
// **ビットで比べる。** 値で比べると、数でない値は自分とも等しくないので、数でない値の画素がすべて「書いた画素」に
// なり、効果を通した値が控えへ写る。
fragment float4 drawBackChangedFragment(
    float4 position [[position]],
    texture2d<float, access::read> before [[texture(0)]],
    texture2d<float, access::read> after [[texture(1)]]) {
    const uint2 pixel = uint2(position.xy);
    const float4 written = after.read(pixel);
    if (all(as_type<uint4>(written) == as_type<uint4>(before.read(pixel)))) { discard_fragment(); }
    return written;
}
