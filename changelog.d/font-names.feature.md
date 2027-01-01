<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

この環境で使える書体の名前を返す `fontNames()` を追加した (Processing の `PFont.list()` に当たる)。`print(fontNames())` で、`textFont(_:)` に渡せるファミリー名が綴りの順に並ぶ。推測した名前を渡して警告で確かめなくてよくなる。太さと斜体は `textWeight(_:)` と `textStyle(_:)` で選ぶ。`loadFont(_:)` で読んだ書体は載らない。
