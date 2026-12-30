#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 使い捨て (#4394)。実装を 1 か所ずつ壊し、SmoothSettingTests が赤くなるのを確かめる。
set -uo pipefail
check() { # <名前> <ファイル> <原文> <置き換え>
  cp "$2" .build/mutant-original
  if ! python3 -I - "$2" "$3" "$4" <<'P'
import sys
path, find, new = sys.argv[1:]
text = open(path).read()
assert text.count(find) == 1, (find, text.count(find))
open(path, "w").write(text.replace(find, new))
P
  then echo "| $1 | 当たらない |"; return; fi
  if ! swift build --build-tests > .build/mutant-build.txt 2>&1; then result="組めない"
  elif python3 scripts/gpu-slot.py -- swift test --skip-build --filter SmoothSettingTests > .build/mutant-test.txt 2>&1; then result="**緑のまま**"
  else result="赤 ($(sed $'s/\x1b\\[[0-9;]*m//g' .build/mutant-test.txt | grep -c 'recorded an issue') 件)"; fi
  cp .build/mutant-original "$2"
  echo "| $1 | $result |"
}
D=Sources/MokumeCore
echo "| 壊した所 | SmoothSettingTests |"
echo "| --- | --- |"
check "スケッチが設定を読まない" $D/Sketch/SketchRuntime.swift "outputScale: outputScale, smooth: settings.smooth" "outputScale: outputScale, smooth: true"
check "createGraphics が引き継がない" "$D/Drawing/Canvas+Graphics.swift" "smooth: isSmooth, defersStorage" "smooth: true, defersStorage"
check "filtered の作業の面が従わない" "$D/Image/Image+Filtered.swift" "main?.isSmooth ?? true" "true"
check "1 標本で奥行きを引き継がない" $D/Drawing/Canvas.swift "depth: continuesDepth || drawsTriangles, color:" "depth: continuesDepth || multisampled, color:"
check "既定を滑らかでなくする" $D/Sketch/Sketch.swift "clock: ClockMode = .wallClock, smooth: Bool = true" "clock: ClockMode = .wallClock, smooth: Bool = false"
swift build --build-tests > /dev/null 2>&1
if python3 scripts/gpu-slot.py -- swift test --skip-build --filter SmoothSettingTests > .build/mutant-test.txt 2>&1; then echo "| 壊さない | 緑 |"; else echo "| 壊さない | **赤** |"; tail -30 .build/mutant-test.txt >&2; exit 1; fi
