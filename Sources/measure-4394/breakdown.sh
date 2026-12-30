#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 使い捨て (#4394)。残る差の切り分け。breakdown.sh <道具> <4x の導入前の道具> <出力の置き場>
set -euo pipefail
tool=$1 baseline=$2 out=$3
export MEASURE_SCENES=small+covering/clear,leaves/clear,solids/clear
mkdir -p "$out"; : > "$out/breakdown.tsv"
one() { # <名前> <コマンド…>
  local name=$1; shift
  "$@" | awk -F'\t' -v name="$name" '$1 == "time" { print name "\t" $3 "\t" $6 }' >> "$out/breakdown.tsv"
}
for round in 1 2 3; do
  one before "$baseline" time "$round" 4
  one off env MEASURE_SMOOTH=false "$tool" time "$round" 4
  one off-color env MEASURE_SMOOTH=false MEASURE_SHADER=color "$tool" time "$round" 4
  one off-color-rest env MEASURE_SMOOTH=false MEASURE_SHADER=color,rest "$tool" time "$round" 4
  one off-color-rest-bounds env MEASURE_SMOOTH=false MEASURE_SHADER=color,rest,bounds "$tool" time "$round" 4
  one on "$tool" time "$round" 4
  one on-color env MEASURE_SHADER=color "$tool" time "$round" 4
  one on-bounds env MEASURE_SHADER=bounds "$tool" time "$round" 4
  one on-plain-color env MEASURE_PLAIN=1 MEASURE_SHADER=color,rest "$tool" time "$round" 4
done
