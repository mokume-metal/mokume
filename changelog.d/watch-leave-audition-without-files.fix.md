<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`mokume watch` で、`Package.swift`・`Sources/`・資材がどれも見つからない間に試聴を出ると、案内と違う動きをしていたのを直した。本番が終わっていれば「ソースをそこで起こす」と言いながら何もせず、失敗も知らせなかった。いまは作り直しを 1 回試み、通らなければ失敗を知らせる。本番が動いていれば、出ただけで作り直しが 1 回余分に走っていた。いまは走らない。
