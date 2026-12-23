#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""使い捨ての 3 つ目の切り分けの本体 (#2427)。merge しない。

    hang-2427c.py now <出力の置き場>                        直しを入れた木 (D) と、直しを外した対照 (A)
    hang-2427c.py past <コミット> <作業ツリー> <出力の置き場>   D がハングしたときの、枝のさかのぼり 1 つぶん
    hang-2427c.py --judge <記録>...                         既にある記録を同じ判定で数える (何も走らせない)

1 回 1 プロセスで検査を走らせ、GPU がハングしたかを数える。組むのは先に済ませておく。

- **D**: このツリー (cc7fe4a4 + memoryless の面を、使うコマンドの完了まで持つ直し)。`ArcClosureFoldingTests` を最大 10 回
- **A**: 同じバイナリで直しだけを外す (`HANG_DROP_MEMORYLESS=1`)。D が 10 回とも通ったときだけ、最大 3 回
- 続けて D で `ThinFillVertexStageTests` を 5 回と、寿命の検査を直しのありなしで走らせる
- どの条件も最初のハングで止める。条件の間に健康診断を挟み、落ちたら全部やめる。殺した回・判定できない回でも全部やめる

ハングと数えるのは打ち切りの知らせ (`NOTICE`) だけで、検査の赤は数えない (画素の違いでも赤になる)。

終わりの符号: 0 = 決めたとおり終えた / 1 = 途中でやめた / 10 = ハングした (`now` では D・`past` ではそのコミット)
"""
import json, os, re, signal, subprocess, sys, threading, time
from pathlib import Path

SUITE = "ArcClosureFoldingTests"
THIN = "ThinFillVertexStageTests"
LIFETIME = "MemorylessSurfaceRetirementTests"
HEALTH = "RenderTargetTests/(fillRoundTripsThroughTheWorkingSpace|keepsPreviousContentsWhenNotCleared)"
DROP = {"HANG_DROP_MEMORYLESS": "1"}
# 1 回は 15 秒ほど。ここに来たら、プロセスの組ごと殺す
KILL_AFTER = 90
# now の全体の期限。新しい回を始めるかを決めるのに使う (workflow の段の期限より KILL_AFTER 以上短い)
BUDGET = 9 * 60
HUNG = 10

ANSI = re.compile(r"\x1b\[[0-9;]*m")
KIND = r"kIOGPUCommandBufferCallbackError(Hang|InnocentVictim|PageFault|Timeout)"
# 投入の結末を受けた所が、土台 1 つにつき 1 度だけ出す行。検査が打ち切りを差し込んだときは出ない
NOTICE = re.compile(r"^mokume: The GPU dropped the work it had queued, so this frame was never finished: .*" + KIND)
MENTION = re.compile(KIND)
ENDED = re.compile(r'^\W*Test "(.+)" (?:with \d+ test cases )?(passed|failed) after')
# 検査のプロセスが終わりまで走ったときだけ出る
FINISHED = re.compile(r"^\W*Test run with \d+ tests? .*(?:passed|failed) after")


def judge(text):
    """記録から、打ち切りの知らせと検査の結末を抜く。出力は終わりにまとめて届くので、時刻は読まない。"""
    seen = {"notices": [], "otherMentions": 0, "passed": 0, "failedTests": [], "finished": False}
    for raw in text.splitlines():
        line = ANSI.sub("", raw)
        if match := ENDED.match(line):
            if match[2] == "failed":
                seen["failedTests"].append(match[1])
            else:
                seen["passed"] += 1
        elif match := NOTICE.match(line):
            seen["notices"].append(match[1])
        elif MENTION.search(line):
            seen["otherMentions"] += 1
        elif FINISHED.match(line):
            seen["finished"] = True
    return seen


def verdict(record):
    if record["exit"] == "killed":
        return "killed"
    if record["notices"]:
        return "hang"
    if not record["finished"] or not record["passed"] + len(record["failedTests"]) or record["otherMentions"]:
        # 途中で落ちた・GPU の検査が走らなかった・検査は打ち切りを受けたのに知らせの行が無い
        return "unclear"
    return "passed" if record["exit"] == 0 else "red"


def clean(text):
    for private, shown in ((os.environ.get("GITHUB_WORKSPACE"), "<workspace>"), (os.path.expanduser("~"), "<home>"),
                           (os.uname().nodename, "<host>")):
        if private:
            text = text.replace(private, shown)
    return re.sub(r"/(?:Users|private|var)/[^\s\"']+", "<path>", text)


def launch(tree, tests, environment, place, label):
    """検査を 1 プロセスで走らせ、記録を残す。"""
    began = time.monotonic()
    child = subprocess.Popen(
        ["swift", "test", "--skip-build", "--filter", tests], cwd=tree, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        env=dict(os.environ, **{"MTL_DEBUG_LAYER": "1", "MTL_DEBUG_LAYER_WARNING_MODE": "nslog", **environment}),
        start_new_session=True)
    chunks = []

    def read():
        while chunk := child.stdout.read1(65536):
            chunks.append(chunk)

    reader = threading.Thread(target=read, daemon=True)
    reader.start()
    try:
        code = child.wait(timeout=KILL_AFTER)
    except subprocess.TimeoutExpired:
        code = "killed"
    # 期限で殺すときも、終わった後に子が残っていたときも、自分が起こした組だけを止める
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    reader.join(timeout=10)
    text = ANSI.sub("", b"".join(chunks).decode(errors="replace"))
    (place / f"{label}.log").write_text(clean(text))
    return {"exit": code, "wallSeconds": round(time.monotonic() - began, 1), **judge(text)}


class Run:
    def __init__(self, place, here):
        place.mkdir(parents=True, exist_ok=True)
        self.place, self.here, self.started = place, here, time.monotonic()

    def write(self, record):
        line = clean(json.dumps(record, ensure_ascii=False))
        with open(self.place / "results.jsonl", "a") as results:
            results.write(line + "\n")
            results.flush()
            os.fsync(results.fileno())
        print(line, flush=True)

    def once(self, condition, attempt, tree, tests, environment={}):
        # 何の途中で機械が止まったかが残るように、始める前に書く
        self.write({"condition": condition, "attempt": attempt, "starting": True})
        record = launch(tree, tests, environment, self.place, f"{condition}-{attempt:02}")
        outcome = verdict(record)
        self.write({"condition": condition, "attempt": attempt, "verdict": outcome, **record})
        return outcome

    def healthy(self, label):
        return self.once(f"health-{label}", 1, self.here, HEALTH) == "passed"

    def repeat(self, condition, attempts, tree, tests, environment={}):
        """最初のハングで止める。"hang" / "clear" / "stopped" (続けられない)。"""
        for attempt in range(1, attempts + 1):
            if time.monotonic() - self.started > BUDGET - KILL_AFTER:
                self.write({"condition": condition, "attempt": attempt, "stopped": "全体の期限"})
                return "stopped"
            outcome = self.once(condition, attempt, tree, tests, environment)
            if outcome in ("killed", "unclear"):
                return "stopped"
            if outcome == "hang":
                return "hang"
        return "clear"


def now(run):
    here = run.here
    run.write({"width": os.environ.get("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH")})
    if not run.healthy("start"):
        return 1
    fixed = run.repeat("D", 10, here, SUITE)
    if fixed == "stopped" or not run.healthy("after-D"):
        return 1
    if fixed == "hang":
        return HUNG
    if run.repeat("A", 3, here, SUITE, DROP) == "stopped" or not run.healthy("after-A"):
        return 1
    if run.repeat("D-thin", 5, here, THIN) == "stopped" or not run.healthy("after-thin"):
        return 1
    # 寿命の検査は GPU に面を使わせない。直しを外した回は赤が正しい。検証層が面を抱えて隠すかもしれないので、層なしでも走らせる
    for condition, environment in (
        ("life-D", {}), ("life-A", DROP), ("life-A-nolayer", {**DROP, "MTL_DEBUG_LAYER": "0"})):
        if run.once(condition, 1, here, LIFETIME, environment) not in ("passed", "red"):
            return 1
    return 0


def past(run, commit, tree):
    outcome = run.repeat(commit, 3, tree, SUITE)
    if outcome == "stopped" or not run.healthy(f"after-{commit}"):
        return 1
    return HUNG if outcome == "hang" else 0


def main(arguments):
    here = Path(__file__).resolve().parent.parent
    if arguments[:1] == ["--judge"]:
        for path in arguments[1:]:
            print(path, json.dumps(judge(Path(path).read_text(errors="replace")), ensure_ascii=False))
        return 0
    if arguments[:1] == ["now"] and len(arguments) == 2:
        return now(Run(Path(arguments[1]).resolve(), here))
    if arguments[:1] == ["past"] and len(arguments) == 4:
        return past(Run(Path(arguments[3]).resolve(), here), arguments[1], Path(arguments[2]).resolve())
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
