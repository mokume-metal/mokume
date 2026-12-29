#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 使い捨ての計測の本体 (#2427)。main とこの枝のプロセスを交互に走らせる。
#   run.sh <この枝の道具> <main の道具> <出力の置き場> <プロセスの繰り返し> <1 プロセスの組の数>
set -euo pipefail
branch=$1 baseline=$2 out=$3 processes=$4 rounds=$5
mkdir -p "$out"
: > "$out/samples.tsv"
for process in $(seq 1 "$processes"); do
  echo "process $process"
  # 1 回ごとに順番を入れ替える
  if [ $((process % 2)) -eq 1 ]; then first=$baseline second=$branch; else first=$branch second=$baseline; fi
  "$first" time "$process" "$rounds" >> "$out/samples.tsv"
  "$second" time "$process" "$rounds" >> "$out/samples.tsv"
done
for scene in forms clear add add-once split split-once stopped-after-effects stopped-after-effects-twice; do
  for tool in "$baseline" "$branch"; do "$tool" memory "$scene" >> "$out/samples.tsv"; done
done
