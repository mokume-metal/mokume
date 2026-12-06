<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

音の側の 1 標本ごとの処理 (`SoundFile` を `rate(_:)` で速さを変えて・率の違うファイルをエフェクトへ通して鳴らすときの読み出し、合成の音源・濾波器・リバーブ、マイクの入力、解析へ渡す標本の写し) から、標本ごとの剰余・クロージャの呼び出し・状態の読み書きを除いた。MIDI のコントロールチェンジは、受けるスレッドで 1 件ごとに起きていた約 2 KB の表の写しの確保が無くなった。鳴る標本は変わらない (ビット一致) ([#4254](https://github.com/mokume-metal/mokume/issues/4254))。
