#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# #2533 の一時の計測 (使い捨ての Draft PR の専用機でだけ走らせる・merge しない)。
# main と試作 2 本を release で組み、画素一致の検査と計測を 1 本ずつ走らせて bench-out/ へ書く。
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(pwd)"
out="$repo/bench-out"
mkdir -p "$out"
fold() { sed "s#$HOME#~#g"; }

main_sha="${BENCH_MAIN_SHA:?}"
git fetch --no-tags --quiet origin "+refs/heads/proto/2533-layers:refs/remotes/origin/proto/2533-layers" \
    "+refs/heads/proto/2533-single-draw:refs/remotes/origin/proto/2533-single-draw" "$main_sha"

variants=(main layers single-draw)
# bash 3.2 (macOS) には連想配列が無い
ref_of() {
    case "$1" in
        main) echo "$main_sha" ;;
        *) echo "refs/remotes/origin/proto/2533-$1" ;;
    esac
}

{
    echo "model: $(sysctl -n hw.model)"
    echo "chip: $(sysctl -n machdep.cpu.brand_string)"
    sw_vers | tr '\n' ' '; echo
    swift --version 2>&1 | head -1
} | fold > "$out/environment.txt"

for name in "${variants[@]}"; do
    dir="$RUNNER_TEMP/bench-2533-$name"
    git worktree remove --force "$dir" 2>/dev/null || rm -rf "$dir"
    git worktree add --detach --quiet "$dir" "$(ref_of "$name")"
    echo "$name $(git -C "$dir" rev-parse HEAD)" >> "$out/refs.txt"
    cp "$here/ShapeAtBenchmark2533Tests.swift" "$dir/Tests/MokumeCoreTests/"
    # main には画素一致の検査が無いので、試作の枝から持ってくる (main でも緑であることを見る)
    if [ ! -f "$dir/Tests/MokumeCoreTests/ShapeAtPlacementOrderTests.swift" ]; then
        git -C "$dir" show refs/remotes/origin/proto/2533-layers:Tests/MokumeCoreTests/ShapeAtPlacementOrderTests.swift \
            > "$dir/Tests/MokumeCoreTests/ShapeAtPlacementOrderTests.swift"
    fi
    start=$SECONDS
    (cd "$dir" && swift build -c release -Xswiftc -enable-testing --build-tests 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | fold | tail -3) \
        | tee "$out/build-$name.txt"
    echo "build $name: $((SECONDS - start)) s" >> "$out/durations.txt"
done

# 画素一致の検査 (既存の InstancingTests と、試作の枝に置いた ShapeAtPlacementOrderTests)
for name in "${variants[@]}"; do
    dir="$RUNNER_TEMP/bench-2533-$name"
    (cd "$dir" && swift test -c release -Xswiftc -enable-testing --skip-build \
        --filter 'InstancingTests|ShapeAtPlacementOrderTests|SceneLedgerTests' 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | fold) \
        > "$out/pixels-$name.txt" || echo "pixels $name: exit $?" >> "$out/durations.txt"
done

# 計測。条件を交互に 2 周して揺れを見る
for round in 1 2; do
    for name in "${variants[@]}"; do
        dir="$RUNNER_TEMP/bench-2533-$name"
        file="$out/bench-$name-round$round.tsv"
        : > "$file"
        start=$SECONDS
        (cd "$dir" && BENCH_2533_OUT="$file" swift test -c release -Xswiftc -enable-testing --skip-build \
            --filter 'ShapeAtBenchmark2533Tests' 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | fold | tail -5) \
            > "$out/bench-$name-round$round.log" || echo "bench $name round $round: exit $?" >> "$out/durations.txt"
        echo "bench $name round $round: $((SECONDS - start)) s" >> "$out/durations.txt"
    done
done

for name in "${variants[@]}"; do git worktree remove --force "$RUNNER_TEMP/bench-2533-$name" || true; done
