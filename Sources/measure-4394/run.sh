#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 使い捨ての計測の本体 (#4394)。滑らかにしない側とする側のプロセスを交互に走らせる。
#   run.sh <道具> <出力の置き場> <プロセスの繰り返し> <1 プロセスの組の数>
set -euo pipefail
tool=$1 out=$2 processes=$3 rounds=$4
mkdir -p "$out"
: > "$out/samples.tsv"
for process in $(seq 1 "$processes"); do
  echo "process $process"
  # 1 回ごとに順番を入れ替える
  if [ $((process % 2)) -eq 1 ]; then first=false second=true; else first=true second=false; fi
  MEASURE_SMOOTH=$first "$tool" time "$process" "$rounds" >> "$out/samples.tsv"
  MEASURE_SMOOTH=$second "$tool" time "$process" "$rounds" >> "$out/samples.tsv"
done
for scene in forms clear add add-once split split-once stopped-after-effects stopped-after-effects-twice; do
  for smooth in false true; do MEASURE_SMOOTH=$smooth "$tool" memory "$scene" >> "$out/samples.tsv"; done
done
# 参考: 4x のまま、縁の画素の値を範囲に収める処理だけを外した組 (この分がシェーダの費用)
for process in 1 2; do MEASURE_PLAIN=1 MEASURE_SMOOTH=true "$tool" time "$process" "$rounds" >> "$out/plain.tsv"; done
