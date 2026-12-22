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

// 標本ごとの色を引き継ぐ面へ、CPU が書いた画素だけを移す。書き戻す前と後で値の違う画素が書いた画素で、
// 全標本へ書いた値を置く。違わない画素は捨て、前の描き切りの標本ごとの色を残す。
fragment float4 drawBackChangedFragment(
    float4 position [[position]],
    texture2d<float, access::read> before [[texture(0)]],
    texture2d<float, access::read> after [[texture(1)]]) {
    const uint2 pixel = uint2(position.xy);
    const float4 written = after.read(pixel);
    if (all(written == before.read(pixel))) { discard_fragment(); }
    return written;
}
