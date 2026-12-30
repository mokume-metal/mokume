#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 使い捨て (#4405)。run.sh <道具> <main の道具> <出力の置き場>
set -euo pipefail
tool=$1 main=$2 out=$3
mkdir -p "$out"; : > "$out/samples.tsv"
# smooth: false で、どの特化が効き、どれが遅くするかを切り分ける
for process in 1 2 3 4 5; do
  "$main" time "$process" 4 false none >> "$out/samples.tsv"
  for variant in both none white uniform; do "$tool" time "$process" 4 false "$variant" >> "$out/samples.tsv"; done
done
