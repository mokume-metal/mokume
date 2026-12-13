<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`mokume run --record` の記録に OSC・シリアル・MIDI・ゲームパッドから届いた値と、`serialPorts()`・`midiDevices()`・`midiOutputs()`・`gamepads()` の一覧が載るようになり、`mokume replay` はそれらを実物のポートや機材を開かずに同じフレームへ返す。記録の形式は版 3 (`"schemaVersion": 3`) になり、前の版で録った記録は流せなくなった。

これまでは、これらの入り口を使った実行を「記録が持たない入力」と名乗り、再生でもポートや機材を実際に開いていた。いまは届いたメッセージ・行・コントロールチェンジの現在値・数えたビート・スティックとボタンが回ごとの `external` に、一覧は変わった呼び出しの分だけ開始と回の `devices` に載る。再生では IOKit・CoreMIDI・GameController に触れず、`createOSC(send:)`・`createMIDIOutput(_:)` から送っても何も出ない (1 度だけ警告する)。

入り口の `state`・`report` (MIDI の出力は `state`) は記録に載らず、記録か再生をしている実行で読むと「再現を保証しない」と理由つきで名乗る。`createMIDIOutput(_:)` の出力の `state` は、これまで記録中に読んでも何も名乗らなかったが、いまは記録でも再生でも名乗る (送れるかどうかは送る先の機材で決まり、記録が持たないため)。記録にはシリアルポートのパスと、MIDI 機器・ゲームパッドの名前がそのまま載るので、人に渡す前に見る。

移行: 版 2 の記録は `<記録> has version 2, and this mokume reads records of version 3` と理由を言って断られるので、同じスケッチを `mokume run --record <行き先>` で録り直す。記録を読む道具を自分で書いているなら、`Schemas/replay-record.schema.json` の `schemaVersion`・`start.devices`・`steps[].devices` を見る。
