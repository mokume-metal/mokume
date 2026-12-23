#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""使い捨ての 2 つ目の切り分けの本体 (#2427)。merge しない。

    hang-2427b.py <main の作業ツリー> <出力の置き場>   このツリーで A・G、main のツリーで F
    hang-2427b.py --plan                               条件の並びだけを出す (何も走らせない)
    hang-2427b.py --judge <記録>...                    既にある記録を同じ判定で数える (何も走らせない)

同じ検査 (ArcClosureFoldingTests) を 1 回 1 プロセスで走らせ、GPU がハングしたかを数える。組むのは先に済ませておく。

- **A**: この枝の木。 **G**: A と同じ木で、手放された発行口を解放しない。 **F**: main の木
- どれも最大 10 回・最初のハングで止める。**A が 10 回とも落ちなければ、G と F は走らせない**
- 始める前・ハングの後・条件の間に健康診断を挟み、落ちたら全部やめる。期限で殺した回・判定できない回も、そこで全部やめる

ハングと数えるのは、打ち切りの知らせ (`NOTICE`) と gpuEvent の増加だけで、検査の赤は数えない (画素の違いでも赤になる)。
"""
import json, os, re, signal, struct, subprocess, sys, threading, time
from datetime import datetime
from pathlib import Path

ATTEMPTS = 10
SUITE = "ArcClosureFoldingTests"
HEALTH = "RenderTargetTests/(fillRoundTripsThroughTheWorkingSpace|keepsPreviousContentsWhenNotCleared)"
CONDITIONS = [("A", "この枝"), ("G", "この枝・発行口を解放しない"), ("F", "main")]
# 1 回は 15 秒ほどの見込み。ここに来たら、プロセスの組ごと殺す
KILL_AFTER = 90
# 全体の期限。新しい回を始めるかを決めるのに使う (workflow の段の期限より KILL_AFTER 以上短い)
BUDGET = 11 * 60
REPORTS = Path("/Library/Logs/DiagnosticReports")

ANSI = re.compile(r"\x1b\[[0-9;]*m")
KIND = r"kIOGPUCommandBufferCallbackError(Hang|InnocentVictim|PageFault|Timeout)"
# 投入の結末を受けた所が、土台 1 つにつき 1 度だけ出す行。検査が打ち切りを差し込んだときは出ない
NOTICE = re.compile(r"^mokume: The GPU dropped the work it had queued, so this frame was never finished: .*" + KIND)
MENTION = re.compile(KIND)
STARTED = re.compile(r'^\W*Test "(.+)" started\.')
ENDED = re.compile(r'^\W*Test "(.+)" (?:with \d+ test cases )?(passed|failed) after')


def judge(lines):
    """記録の行 (時刻つきでもよい) から、打ち切りの知らせと、そのとき走っていた検査を抜く。"""
    notices, mentions, failed, spans, running = [], 0, [], [], None
    for at, raw in lines:
        line = ANSI.sub("", raw)
        if match := STARTED.match(line):
            running = [match[1], at, None]
            spans.append(running)
        elif match := ENDED.match(line):
            if running and running[0] == match[1]:
                running[2], running = at, None
            if match[2] == "failed":
                failed.append(match[1])
        elif match := NOTICE.match(line):
            notices.append({"kind": match[1], "during": spans[-1][0] if spans else None, "at": at})
        elif MENTION.search(line):
            mentions += 1
    return {"notices": notices, "mentions": mentions, "failed": failed, "spans": spans}


def clean(text):
    for private, shown in ((os.environ.get("GITHUB_WORKSPACE"), "<workspace>"), (os.path.expanduser("~"), "<home>"),
                           (os.uname().nodename, "<host>")):
        if private:
            text = text.replace(private, shown)
    return re.sub(r"/(?:Users|private|var)/[^\s\"']+", "<path>", text)


def reports():
    """いまある gpuEvent の名前。置き場を読めなければ None (黙って 0 件にしない)。"""
    try:
        return {name for name in os.listdir(REPORTS) if name.startswith("gpuEvent-")}
    except OSError:
        return None


def reason(name):
    try:
        text = (REPORTS / name).read_text(errors="replace")
    except OSError:
        return "unreadable"
    found = re.search(r'"restart_reason_desc"\s*:\s*"([^"]*)"', text)
    return found[1] if found else None


def queue_record(base):
    """関所の記録 (Sources/MokumeCore/Rendering/CommandQueueGate.swift の QueueReleaseProbe)。何も手放さなかったプロセスには無い。"""
    events = []
    for path in sorted(base.parent.glob(base.name + ".*")):
        data = path.read_bytes()
        count = struct.unpack_from("<q", data)[0]
        events += [struct.unpack_from("<qqq", data, 8 + 24 * index) for index in range(count)]
        path.unlink()
    return events


def during(spans, at):
    for name, start, end in spans:
        if start <= at and (end is None or at <= end):
            return name
    return None


def launch(tree, tests, environment, place, label):
    """検査を 1 プロセスで走らせ、行ごとに読めた時刻を付けて残す。"""
    base = place / "queues"
    known = reports()
    began = time.monotonic()
    child = subprocess.Popen(
        ["swift", "test", "--skip-build", "--filter", tests], cwd=tree, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        env=dict(os.environ, MTL_DEBUG_LAYER="1", MTL_DEBUG_LAYER_WARNING_MODE="nslog", HANG_QUEUE_RECORD=str(base), **environment),
        start_new_session=True)
    lines = []

    def read():
        for raw in child.stdout:
            lines.append((time.time_ns(), raw.decode(errors="replace").rstrip("\n")))

    reader = threading.Thread(target=read, daemon=True)
    reader.start()
    killed = False
    try:
        code = child.wait(timeout=KILL_AFTER)
    except subprocess.TimeoutExpired:
        killed, code = True, None
    # 期限で殺すときも、終わった後に子が残っていたときも、自分が起こした組だけを止める
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    reader.join(timeout=10)
    lines = list(lines)
    seen = judge(lines)
    # 報告が書かれるのは少し後
    time.sleep(3 if seen["notices"] or killed else 1)
    now = reports()
    grown = sorted(now - known) if now is not None and known is not None else None
    queues = queue_record(base)
    retired = [event for event in queues if event[0] == 1]
    releases = [
        {"number": number, "whileRetiring": sum(event[0] == 1 for event in queues[:index]),
         "during": during(seen["spans"], at), "at": at}
        for index, (kind, number, at) in enumerate(queues) if kind == 2]
    for notice in seen["notices"]:
        # 知らせが読めた時点で、直前に解放した発行口と、そこからの間
        before = [release for release in releases if release["at"] <= notice["at"]]
        if before:
            notice["lastReleased"] = before[-1]["number"]
            notice["millisecondsSinceRelease"] = round((notice["at"] - before[-1]["at"]) / 1e6, 1)
    (place / f"{label}.log").write_text(
        "\n".join(f"{datetime.fromtimestamp(at / 1e9):%H:%M:%S.%f} {clean(ANSI.sub('', line))}" for at, line in lines) + "\n")
    (place / f"{label}.queues.json").write_text(json.dumps({"retired": retired, "releases": releases}, ensure_ascii=False))
    return {
        "exit": "killed" if killed else code, "wallSeconds": round(time.monotonic() - began, 1),
        "notices": seen["notices"], "otherMentions": seen["mentions"], "failedTests": seen["failed"],
        "gpuEvents": None if grown is None else [reason(name) for name in grown],
        "queuesRetired": len(retired), "queuesReleased": len(releases),
        # 弧の検査で最初に手放す 3 本が、10,000 個を描いた発行口
        "firstReleases": releases[:3]}


def verdict(record):
    if record["exit"] == "killed":
        return "killed"
    if record["notices"] or record["gpuEvents"]:
        return "hang"
    if record["queuesRetired"] == 0 or record["otherMentions"]:
        # GPU の検査が走らなかった・検査は打ち切りを受けたのに知らせの行が無い
        return "unclear"
    return "passed" if record["exit"] == 0 else "red"


def main():
    if sys.argv[1:] == ["--plan"]:
        for name, tree in CONDITIONS:
            print(f"{name}: {tree} — 最大 {ATTEMPTS} 回" + ("" if name == "A" else " (A がハングしたときだけ)"))
        return 0
    if sys.argv[1:2] == ["--judge"]:
        for path in sys.argv[2:]:
            seen = judge((0, line) for line in Path(path).read_text(errors="replace").splitlines())
            print(path, json.dumps({key: seen[key] for key in ("notices", "mentions")}, ensure_ascii=False, indent=1))
        return 0
    main_tree, place = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    here = Path(__file__).resolve().parent.parent
    place.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    with open(place / "results.jsonl", "w") as results:
        def write(record):
            line = clean(json.dumps(record, ensure_ascii=False))
            results.write(line + "\n")
            results.flush()
            os.fsync(results.fileno())
            print(line, flush=True)

        def healthy(label):
            write({"health": label, "starting": True})
            record = launch(here, HEALTH, {}, place, f"health-{label}")
            well = verdict(record) == "passed"
            write({"health": label, "ok": well, **record})
            return well

        write({"width": os.environ.get("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH"), "gpuEventsReadable": reports() is not None})
        if not healthy("start"):
            return 1
        for name, _ in CONDITIONS:
            hung = False
            for attempt in range(1, ATTEMPTS + 1):
                if time.monotonic() - started > BUDGET - KILL_AFTER:
                    write({"condition": name, "attempt": attempt, "stopped": "全体の期限"})
                    return 1
                # 何の途中で機械が止まったかが残るように、始める前に書く
                write({"condition": name, "attempt": attempt, "starting": True})
                record = launch(
                    main_tree if name == "F" else here, SUITE, {"HANG_KEEP_QUEUES": "1"} if name == "G" else {}, place,
                    f"{name}-{attempt:02}")
                outcome = verdict(record)
                write({"condition": name, "attempt": attempt, "verdict": outcome, **record})
                if outcome in ("killed", "unclear"):
                    return 1
                if outcome == "hang":
                    hung = True
                    break
            if not healthy(f"after-{name}"):
                return 1
            if name == "A" and not hung:
                write({"stopped": "A が落ちなかったので、G と F は走らせない"})
                return 0
    # 条件が落ちるのは結果で、道具の失敗ではない。途中でやめたときだけ赤にする
    return 0


if __name__ == "__main__":
    sys.exit(main())
