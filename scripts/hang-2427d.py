#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""使い捨ての 4 つ目の切り分けの本体 (#2427)。merge しない。

    hang-2427d.py 1a83f2e2 <作業ツリー> <出力の置き場>   1a83f2e2 と、ハングしたら P1・P2・P3
    hang-2427d.py dd63cdfa <作業ツリー> <出力の置き場>   dd63cdfa と、ハングしたら Q1・Q2・Q3
    hang-2427d.py --judge <記録>...                      既にある記録を同じ判定で数える (何も走らせない)

1 回 1 プロセスで `ArcClosureFoldingTests` を走らせ、GPU がハングしたかを数える。組むのは先に済ませておく。

まず手を入れない形 (`HANG_VARIANT` なし) を最大 5 回。ハングしたときだけ、同じバイナリで 1 つだけ手を入れた版を、
それぞれ最大 5 回走らせる。版は環境変数で選び、選ばれた版はプロセスが 1 行で名乗る (`VARIANT`)。名乗りが
頼んだ版と違えば判定できない回として扱う。

- P1: 1 標本のパスに、奥行きと型板のテクスチャを戻す
- P2: 引き継ぐテクスチャと絵の写しを、フレームの終わりに手放さない
- P3: 三角形の経路のパイプラインを先に 1 標本で組み、4 標本の組は使う描き切りの中で組む (39412399 の時機)
- Q1: `Shapes.metal` の立体の `if (frame.triangleStart != UINT_MAX)` を外す
- Q2: `Common.metal` の `mokume_readPosition` を 1a83f2e2 の形へ戻す
- Q3: `FlatFrame.triangleStart` を外す。読む所が無くなるので Q1 も外れる (条件名 `Q3-and-Q1`)

どの条件も最初のハングで止める。条件の間に健康診断を挟み、落ちたら全部やめる。殺した回・判定できない回でも全部やめる。
`HANG_AGAIN=1` なら、版を全部終えた後に手を入れない形をもう一度最大 5 回走らせる (既定では走らせない)。

ハングと数えるのは打ち切りの知らせ (`NOTICE`) だけで、検査の赤は数えない (画素の違いでも赤になる)。検査が全部
緑でも、知らせがあればハングである。

終わりの符号: 0 = ハングせずに終えた / 1 = 途中でやめた / 10 = 手を入れない形がハングし、版まで終えた
"""
import json, os, re, signal, subprocess, sys, threading, time
from pathlib import Path

SUITE = "ArcClosureFoldingTests"
HEALTH = "RenderTargetTests/(fillRoundTripsThroughTheWorkingSpace|keepsPreviousContentsWhenNotCleared)"
ATTEMPTS = 5
# 条件名の後ろと、HANG_VARIANT に渡す名前
VARIANTS = {
    "1a83f2e2": [("P1", "P1"), ("P2", "P2"), ("P3", "P3")],
    "dd63cdfa": [("Q1", "Q1"), ("Q2", "Q2"), ("Q3-and-Q1", "Q3")],
}
# 1 回は 15 秒ほど。ここに来たら、プロセスの組ごと殺す
KILL_AFTER = 90
# 1 つの木ぶんの全体の期限。新しい回を始めるかを決めるのに使う (workflow の段の期限より KILL_AFTER 以上短い)
BUDGET = 10 * 60
HUNG = 10

ANSI = re.compile(r"\x1b\[[0-9;]*m")
KIND = r"kIOGPUCommandBufferCallbackError(Hang|InnocentVictim|PageFault|Timeout)"
# 投入の結末を受けた所が、土台 1 つにつき 1 度だけ出す行。検査が打ち切りを差し込んだときは出ない
NOTICE = re.compile(r"^mokume: The GPU dropped the work it had queued, so this frame was never finished: .*" + KIND)
MENTION = re.compile(KIND)
# 選んだ版の名乗り (HangVariant.swift)。ほかの出力と同じ行に混ざっても読む
VARIANT = re.compile(r"mokume-hang: variant \[(\w*)\]")
ENDED = re.compile(r'^\W*Test "(.+)" (?:with \d+ test cases )?(passed|failed) after')
# 検査のプロセスが終わりまで走ったときだけ出る
FINISHED = re.compile(r"^\W*Test run with \d+ tests? .*(?:passed|failed) after")


def judge(text):
    """記録から、打ち切りの知らせと検査の結末を抜く。出力は終わりにまとめて届くので、時刻は読まない。"""
    seen = {"notices": [], "otherMentions": 0, "passed": 0, "failedTests": [], "finished": False,
            "variants": VARIANT.findall(ANSI.sub("", text))}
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


def verdict(record, variant):
    if record["exit"] == "killed":
        return "killed"
    if record["variants"] != [variant]:
        # 頼んだ版で走っていない
        return "unclear"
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


def launch(tree, tests, variant, place, label):
    """検査を 1 プロセスで走らせ、記録を残す。"""
    began = time.monotonic()
    child = subprocess.Popen(
        ["swift", "test", "--skip-build", "--filter", tests], cwd=tree, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        env=dict(os.environ, **{"MTL_DEBUG_LAYER": "1", "MTL_DEBUG_LAYER_WARNING_MODE": "nslog", "HANG_VARIANT": variant}),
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
    def __init__(self, place, tree):
        place.mkdir(parents=True, exist_ok=True)
        self.place, self.tree, self.started = place, tree, time.monotonic()

    def write(self, record):
        line = clean(json.dumps(record, ensure_ascii=False))
        with open(self.place / "results.jsonl", "a") as results:
            results.write(line + "\n")
            results.flush()
            os.fsync(results.fileno())
        print(line, flush=True)

    def once(self, condition, attempt, tests, variant=""):
        # 何の途中で機械が止まったかが残るように、始める前に書く
        self.write({"condition": condition, "attempt": attempt, "starting": True})
        record = launch(self.tree, tests, variant, self.place, f"{condition}-{attempt:02}")
        outcome = verdict(record, variant)
        self.write({"condition": condition, "attempt": attempt, "verdict": outcome, **record})
        return outcome

    def healthy(self, label):
        """健康診断は、手を入れない形で走らせる。"""
        return self.once(f"health-{label}", 1, HEALTH) == "passed"

    def repeat(self, condition, variant=""):
        """最初のハングで止め、健康診断まで済ませる。"hang" / "clear" / "stopped" (続けられない)。"""
        for attempt in range(1, ATTEMPTS + 1):
            if time.monotonic() - self.started > BUDGET - KILL_AFTER:
                self.write({"condition": condition, "attempt": attempt, "stopped": "全体の期限"})
                return "stopped"
            outcome = self.once(condition, attempt, SUITE, variant)
            if outcome in ("killed", "unclear"):
                return "stopped"
            if outcome == "hang":
                break
        if not self.healthy(f"after-{condition}"):
            return "stopped"
        return "hang" if outcome == "hang" else "clear"


def drill(run, commit):
    """手を入れない形がハングしたときだけ、版を順に走らせる。"""
    run.write({"commit": commit, "width": os.environ.get("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH")})
    if not run.healthy(f"before-{commit}"):
        return 1
    base = run.repeat(commit)
    if base == "stopped":
        return 1
    if base == "clear":
        return 0
    for name, variant in VARIANTS[commit]:
        if run.repeat(f"{commit}+{name}", variant) == "stopped":
            return 1
    if os.environ.get("HANG_AGAIN") == "1" and run.repeat(f"{commit}-again") == "stopped":
        return 1
    return HUNG


def main(arguments):
    if arguments[:1] == ["--judge"]:
        for path in arguments[1:]:
            print(path, json.dumps(judge(Path(path).read_text(errors="replace")), ensure_ascii=False))
        return 0
    if len(arguments) == 3 and arguments[0] in VARIANTS:
        return drill(Run(Path(arguments[2]).resolve(), Path(arguments[1]).resolve()), arguments[0])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
