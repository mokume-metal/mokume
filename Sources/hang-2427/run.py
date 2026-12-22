#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""使い捨ての切り分けの本体 (#2427)。1 条件を 1 プロセスで 1 回だけ走らせ、間に健康診断を挟む。

    run.py <道具> <出力の置き場>
    run.py --plan          条件の並びだけを出す (何も走らせない)

止め方:
- 条件が落ちたら、同じ組 (置き場と頂点の出力) の残りは、個数がより多いので飛ばす
- memoryless は、落ちるのを 2 回見たら残りを全部飛ばす
- 健康診断が落ちたら、そこで全部やめる
- やり直しはしない
"""
import json, os, re, subprocess, sys, time
from pathlib import Path

COUNTS = [1000, 3000, 10000, 30000]
# (置き場, 頂点の出力)。安全な側から
GROUPS = [("private", "full"), ("memoryless", "slim"), ("memoryless", "full")]
# 道具の中の待ち (20 秒 + 知らせ 5 秒) より長く。ここに来たら殺す
KILL_AFTER = 45
REPORTS = Path("/Library/Logs/DiagnosticReports")
FAILURES_ALLOWED = 2


def plan():
    for storage, output in GROUPS:
        for count in COUNTS:
            yield {"storage": storage, "output": output, "count": count, "surfaces": 1}
            # ハングを見た検査は、10,000 個の面を 3 枚続けて投入していた
            if count == 10000 and output == "full":
                yield {"storage": storage, "output": output, "count": count, "surfaces": 3}


def clean(text):
    for private, shown in ((os.environ.get("GITHUB_WORKSPACE"), "<workspace>"), (os.path.expanduser("~"), "<home>"),
                           (os.uname().nodename, "<host>")):
        if private:
            text = text.replace(private, shown)
    return re.sub(r"/(?:Users|private|var)/\S+", "<path>", text)


def launch(tool, arguments, condition):
    environment = dict(os.environ, HANG_STORAGE=condition["storage"], HANG_OUTPUT=condition["output"], MTL_DEBUG_LAYER="1")
    began = time.monotonic()
    try:
        done = subprocess.run([tool, *arguments], env=environment, capture_output=True, text=True, timeout=KILL_AFTER)
        code, out, err = done.returncode, done.stdout, done.stderr
    except subprocess.TimeoutExpired as expired:
        code, out, err = "killed", expired.stdout or b"", expired.stderr or b""
        out, err = (x.decode(errors="replace") if isinstance(x, bytes) else x for x in (out, err))
    record = {}
    for line in out.splitlines():
        if line.startswith("{"):
            record = json.loads(line)
    record = {**condition, **record, "exit": code, "wallSeconds": round(time.monotonic() - began, 2)}
    if code != 0:
        record["stderr"] = err.strip().splitlines()[-6:]
    return json.loads(clean(json.dumps(record, ensure_ascii=False)))


def events(since):
    """走らせた後に増えた gpuEvent の理由だけを抜く。"""
    found = []
    try:
        paths = sorted(REPORTS.glob("gpuEvent-*.ips"))
    except OSError:
        return [{"unreadable": True}]
    for path in paths:
        try:
            if path.stat().st_mtime < since:
                continue
            text = path.read_text(errors="replace")
        except OSError:
            found.append({"unreadable": True})
            continue
        reason = re.search(r'"restart_reason_desc"\s*:\s*"([^"]*)"', text)
        found.append({"restart_reason_desc": reason.group(1) if reason else None})
    return found


def main():
    if sys.argv[1:] == ["--plan"]:
        for condition in plan():
            print(json.dumps(condition))
        return 0
    tool, place = sys.argv[1], Path(sys.argv[2])
    place.mkdir(parents=True, exist_ok=True)
    started = time.time()
    failed, stopped, broken = 0, set(), False
    with open(place / "results.jsonl", "w") as results:
        def write(record):
            line = json.dumps(record, ensure_ascii=False, sort_keys=True)
            results.write(line + "\n")
            results.flush()
            os.fsync(results.fileno())
            print(line, flush=True)

        def healthy(label):
            check = launch(tool, ["health"], {"storage": "memoryless", "output": "full"})
            check["after"] = label
            write(check)
            return check["exit"] == 0

        if not healthy("始める前"):
            return 1
        for condition in plan():
            group = (condition["storage"], condition["output"])
            if group in stopped or (condition["storage"] == "memoryless" and failed >= FAILURES_ALLOWED):
                write({**condition, "skipped": True})
                continue
            # 何の途中で機械が止まったかが残るように、始める前に書く
            write({**condition, "starting": True})
            record = launch(tool, ["arcs", str(condition["count"]), str(condition["surfaces"])], condition)
            write(record)
            if record["exit"] != 0:
                stopped.add(group)
                failed += condition["storage"] == "memoryless"
                time.sleep(3)
            if not healthy(condition):
                broken = True
                break
    # 報告が書かれるのは少し後
    time.sleep(10)
    (place / "gpu-events.json").write_text(json.dumps(events(started), ensure_ascii=False, indent=1))
    print((place / "gpu-events.json").read_text())
    # 条件が落ちるのは結果で、道具の失敗ではない。健康診断が落ちたときだけ赤にする
    return 1 if broken else 0


if __name__ == "__main__":
    sys.exit(main())
