<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`mokume run --record` の記録の形式が版 2 (`"schemaVersion": 2`) になり、前の版で録った記録は `mokume replay` で流せなくなった。

版 2 は、スケッチの外から届いた値を回ごとの `external` に持つ。`mokume replay` は読める版を 1 つに絞っているので、版 1 の記録には `<記録> has version 1, and this mokume reads records of version 2` と理由を言って断り、0 以外で終わる。

移行: 取っておいた記録は、同じスケッチを `mokume run --record <行き先>` で録り直す。記録を読む道具を自分で書いているなら、`Schemas/replay-record.schema.json` の `schemaVersion` と `steps[].external` を見る。
