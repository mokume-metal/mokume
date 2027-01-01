<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

MIDI を受けるスレッドで、パケットごとに起きていた置き場の確保を無くし、`Delay` の 1 標本ごとの処理を速くした。届くメッセージと鳴る標本は変わらない (ビット一致) ([#4280](https://github.com/mokume-metal/mokume/issues/4280))。
