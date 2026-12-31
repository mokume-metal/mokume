<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`Vector2` と `Vector3` に、2 つの値のあいだの角度を返す `angle(to:)` を追加した (Processing の `PVector.angleBetween()` に当たる)。`if nose.angle(to: toMouse) < PI / 6 { … }` のように、向きの近さを角度で比べられる。返すのは 0〜π のラジアンで、どちら回りかは区別しない。長さ 0 の値とのあいだは 0 になり、`acos` を手で書いたときのように数でない値にならない。
