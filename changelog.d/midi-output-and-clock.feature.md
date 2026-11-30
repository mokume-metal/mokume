<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

MIDI を送れるようになった。`midiOutputs()` で出力先を選んで `createMIDIOutput(_:)` で作り、`send(_:)` でノートやコントロールチェンジを送る。`startClock(bpm:)` で MIDI クロックを送ると、DAW を mokume のテンポに追従させられる。クロックはフレームの間隔に縛られず等間隔に届き、`bpm` を変えればテンポもついてくる。スケッチが終わるときは、押したままのノートを離してクロックを止める。
