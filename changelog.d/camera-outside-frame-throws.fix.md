<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

**`createCapture` と `createVideo` を `setup()`・`draw()`・入力のコールバックの外から呼ぶと、映らない `Capture` / `Movie` を黙って返さず、`notRunning` を投げるようになった。** スケッチ自身のメソッドとして `Task`・`Task.detached`・ホストのコード (`SketchView` の隣のボタンの処理など) から呼んだとき、または部品から映しているスケッチが 1 つのときに外から呼んだときに、投げずにスケッチへ足されていない入り口を返していた (カメラも動画も流れず、`attach()` を名乗る警告だけが出た)。いまはカメラ・ファイルを開く前に `ImageFailure.notRunning` / `MovieFailure.notRunning` を投げ、呼んだ口の名前で 1 度だけ警告する。説明どおり、`setup()` などの中で呼べば作れる。
