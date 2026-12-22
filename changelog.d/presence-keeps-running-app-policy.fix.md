<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

**ウィンドウで走っているスケッチが、メニューバーに印を出すときに Dock から消えることがあったのを直した。** 印を出すのは走り始めて 30 秒の後か、絵を渡す相手が繋がったときで、負荷の高い機械ではその瞬間に「Dock に並ばないアプリ」と読み違え、本当に並ばない側へ切り替えることがあった。アプリとして走っているプロセスでは、印を出すときに Dock への並び方を変えない。`HeadlessRun` を自分のアプリの中で回しているときも、`NSApp.stop` でウィンドウの実行から戻った後に回すときも同じ。

`NSApp` を自分で走らせるプログラムは、活動の方針も自分で据える (`NSApp.setActivationPolicy(.accessory)` など)。これまでは、方針を据えずに `NSApp` を走らせて `HeadlessRun` を回すと、印を出すときに mokume が `.accessory` へ上げていた。
