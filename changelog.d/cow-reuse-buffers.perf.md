<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

入力の流し込み・TCP とシリアルの行切り・記録と再生の差し出された値で、毎フレーム (行ごと) に溜める置き場を確保し直さなくなった。`pixels.update { }`・鏡に映したカメラ・縦に撮った動画では、毎フレームの画像全体の余分な写しと 0 埋めがなくなった。描く絵と読む値は変わらない。
