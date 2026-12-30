# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""使い捨ての計測 (#4405) の標本を表にする: summarize.py <samples.tsv>"""

import statistics
import sys
from collections import defaultdict

times, startup, build = defaultdict(list), defaultdict(list), defaultdict(list)
for line in open(sys.argv[1]):
    kind, *row = line.rstrip("\n").split("\t")
    if kind == "time":
        _, scene, variant, smooth, _, ms, busy = row
        times[scene, variant, smooth].append((float(ms), float(busy)))
    elif kind == "startup":
        startup[row[1], row[2]].append(float(row[3]))
    elif kind == "build":
        build[row[1], row[2]].append(float(row[3]))
columns = [("main", "true"), ("both", "true"), ("none", "true"), ("white", "true"), ("uniform", "true"),
           ("main", "false"), ("both", "false"), ("none", "false"), ("white", "false"), ("uniform", "false")]
print("GPU 時間 (ms・中央値 [最小–最大]・仕事をしていた割合)\n")
print("| 場面 | " + " | ".join(f"{v} smooth={s}" for v, s in columns) + " |")
print("| --- |" + " ---: |" * len(columns))
for scene in dict.fromkeys(key[0] for key in times):
    cells = []
    for variant, smooth in columns:
        samples = times[scene, variant, smooth]
        if not samples:
            cells.append("—")
            continue
        ms = [sample[0] for sample in samples]
        busy = statistics.median(sample[1] for sample in samples)
        cells.append(f"{statistics.median(ms):.3f} [{min(ms):.3f}–{max(ms):.3f}] {busy:.0%}")
    print(f"| {scene} | " + " | ".join(cells) + " |")
print("\n起動・組む時間 (ms・プロセスの順。1 つ目だけが Metal のキャッシュなし)\n")
for name, table in (("startup", startup), ("build", build)):
    for key, values in table.items():
        print(f"- {name} {key[0]} smooth={key[1]}: " + " / ".join(f"{value:.1f}" for value in values))
