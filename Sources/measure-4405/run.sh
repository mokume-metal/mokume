#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 使い捨て (#4405)。run.sh <道具> <main の道具> <出力の置き場>
set -euo pipefail
tool=$1 main=$2 out=$3
mkdir -p "$out"; : > "$out/samples.tsv"
for process in 1 2 3 4; do
  "$main" time "$process" 3 true none >> "$out/samples.tsv"
  for variant in both none white uniform; do "$tool" time "$process" 3 true "$variant" >> "$out/samples.tsv"; done
  "$main" time "$process" 3 false none >> "$out/samples.tsv"
  "$tool" time "$process" 3 false both >> "$out/samples.tsv"
done
