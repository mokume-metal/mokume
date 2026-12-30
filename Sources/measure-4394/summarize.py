# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""使い捨ての計測 (#4394) の標本を表にする: summarize.py <samples.tsv>"""

import statistics
import sys
from collections import defaultdict

times = defaultdict(list)
passes = defaultdict(int)
memory = defaultdict(dict)
for line in open(sys.argv[1]):
    kind, *row = line.rstrip("\n").split("\t")
    if kind == "time":
        process, scene, variant, index, ms, busy = row
        times[scene, variant].append((process, float(ms), float(busy)))
    elif kind == "passes":
        _, scene, variant, count = row
        passes[scene, variant] += int(count)
    elif kind == "memory":
        scene, moment, variant, what, size = row
        memory[scene, moment][variant, what] = int(size)


def quartiles(values):
    low, middle, high = statistics.quantiles(values, n=4, method="inclusive")
    return low, middle, high


VARIANTS = ("main", "branch")
scenes = list(dict.fromkeys(scene for scene, _ in times))
medians = {}
print("### GPU 時間 (1 フレームあたり ms・中央値 [四分位])\n")
print("| 場面 | smooth: false | smooth: true | true / false | 隣り合うプロセスごとの比 | 4x のパス |")
print("| --- | ---: | ---: | ---: | --- | ---: |")
for scene in scenes:
    cells, per_process = [], {}
    for variant in VARIANTS:
        samples = times[scene, variant]
        low, middle, high = quartiles([ms for _, ms, _ in samples])
        medians[scene, variant] = middle
        cells.append(f"{middle:.3f} [{low:.3f}–{high:.3f}]")
        groups = defaultdict(list)
        for process, ms, _ in samples:
            groups[process].append(ms)
        per_process[variant] = {process: statistics.median(group) for process, group in groups.items()}
    ratio = medians[scene, "branch"] / medians[scene, "main"]
    each = " / ".join(f"{ms / per_process['main'][process]:.3f}" for process, ms in per_process["branch"].items())
    print(f"| {scene} | {' | '.join(cells)} | {ratio:.3f} | {each} | {passes[scene, 'branch']} |")

print("\n### 分けて描き切る費用 (分けないフレームとの差・ms・中央値どうし)\n")
print("| 場面 | smooth: false | smooth: true |")
print("| --- | ---: | ---: |")
for scene in ("solids/split-1", "solids/split-3", "solids/get-1"):
    cells = [f"{medians[scene, variant] - medians['solids/clear', variant]:+.3f}" for variant in VARIANTS]
    print(f"| {scene} | {' | '.join(cells)} |")

print("\n### 測っている間に GPU が仕事をしていた割合 (中央値)\n")
print("低いほど GPU の動作周波数が下がりうる。2 つで大きく違う場面の比は割り引いて読む。\n")
print("| 場面 | smooth: false | smooth: true |")
print("| --- | ---: | ---: |")
for scene in scenes:
    cells = [f"{statistics.median(busy for _, _, busy in times[scene, variant]):.0%}" for variant in VARIANTS]
    print(f"| {scene} | {' | '.join(cells)} |")

print("\n### 面の確保 (1920×1080・MiB)\n")
print("| 場面 | 時点 | GPU の確保の合計 false → true (差) | true の面の内訳 |")
print("| --- | --- | ---: | --- |")
for (scene, moment), entry in memory.items():
    before, after = (entry[variant, "device"] / 2**20 for variant in VARIANTS)
    parts = [
        f"{what} {size / 2**20:.1f}" for (variant, what), size in entry.items() if variant == "branch" and what != "device"
    ]
    print(f"| {scene} | {moment} | {before:.1f} → {after:.1f} ({after - before:+.1f}) | {'・'.join(parts) or 'なし'} |")
