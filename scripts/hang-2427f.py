#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""使い捨ての 6 つ目の切り分けの本体 (#2427)。merge しない。

    hang-2427f.py <作業ツリー> <出力の置き場>   B0 と、ハングしたら `HANG_ORDER` の版を順に
    hang-2427f.py --judge <記録>...             既にある記録を同じ判定で数える (何も走らせない)

1 回 1 プロセスで `ArcClosureFoldingTests` を走らせ、GPU がハングしたかを数える。組むのは先に済ませておく。

どの条件も最初のハングで止める。まず手を入れない形 (B0) を最大 3 回。**B0 が 1 度もハングしなければ、版は走らせない。**
版は最大 5 回。版は環境変数で選び、選ばれた版はプロセスが 1 行で名乗る (`VARIANT`)。

どの版も、描き切りの投入が終わるまで抱える物を足すだけで、CPU は GPU を待たない。

- T1: canvas の引数表だけ
- T2: 拡大の段だけ (`UpscaleStage` と、拡大が使う表と組を持つ `EffectPipeline`)
- T3: canvas ごと
- T4: T2 のうち、組み込みの効果の組 (`MTLRenderPipelineState`) だけ

T3 は T1・T2 を、T2 は T4 を含む。広いほうがハングしたら、含まれる版は走らせない (`WIDER`)。

条件の間に健康診断を挟み、落ちたら全部やめる。殺した回・判定できない回・GPU の待ちが期限を越えた回でも全部やめる。

ハングと数えるのは打ち切りの知らせ (`NOTICE`) だけで、検査の赤は数えない。検査が全部緑でも、知らせがあればハングである。
投入ごとの控え (`HangProbe.swift`) は `<条件>-<回>.jsonl` に残し、誤りで終わった投入と、GPU 時間の長い投入を結果へ畳む。

終わりの符号: 0 = 最後まで終えた (B0 がハングしなかったときも) / 1 = 途中でやめた
"""
import json, os, re, signal, subprocess, sys, threading, time
from pathlib import Path

SUITE = "ArcClosureFoldingTests"
HEALTH = "RenderTargetTests/(fillRoundTripsThroughTheWorkingSpace|keepsPreviousContentsWhenNotCleared)"
BASE = "B0"
VARIANTS = ("T1", "T2", "T3", "T4")
# 最大の回数。版は、効いていないのに通る見込みを下げるため多めに回す
ATTEMPTS = {BASE: 3} | dict.fromkeys(VARIANTS, 5)
# その版が抱える物を全部含む版
WIDER = {"T1": ("T3",), "T2": ("T3",), "T4": ("T2", "T3")}
# 1 回は 15 秒ほど。ここに来たら、プロセスの組ごと殺す
KILL_AFTER = 90
# 全体の期限。新しい回を始めるかを決めるのに使う (workflow の段の期限より KILL_AFTER 以上短い)
BUDGET = 10 * 60

ANSI = re.compile(r"\x1b\[[0-9;]*m")
KIND = r"kIOGPUCommandBufferCallbackError(Hang|InnocentVictim|PageFault|Timeout)"
# 投入の結末を受けた所が、土台 1 つにつき 1 度だけ出す行。検査が打ち切りを差し込んだときは出ない
NOTICE = re.compile(r"^mokume: The GPU dropped the work it had queued, so this frame was never finished: .*" + KIND)
MENTION = re.compile(KIND)
# 投入の控えが、誤りで終わった投入をその場で出す行 (HangProbe.swift)
FAILED = re.compile(r"mokume-hang: failed \{")
# GPU の待ちが期限を越えたときの警告
WAITED = re.compile(r"Waited \d+ seconds for ")
# 選んだ版の名乗り (HangVariant.swift)。ほかの出力と同じ行に混ざっても読む
VARIANT = re.compile(r"mokume-hang: variant \[(\w*)\]")
ENDED = re.compile(r'^\W*Test "(.+)" (?:with \d+ test cases )?(passed|failed) after')
# 検査のプロセスが終わりまで走ったときだけ出る
FINISHED = re.compile(r"^\W*Test run with \d+ tests? .*(?:passed|failed) after")


def judge(text):
    """記録から、打ち切りの知らせと検査の結末を抜く。出力は終わりにまとめて届くので、時刻は読まない。"""
    seen = {"notices": [], "otherMentions": 0, "passed": 0, "failedTests": [], "finished": False, "failedSubmissions": 0, "waitedOut": 0,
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
        elif FAILED.search(line):
            seen["failedSubmissions"] += 1
        elif WAITED.search(line):
            seen["waitedOut"] += 1
        elif MENTION.search(line):
            seen["otherMentions"] += 1
        elif FINISHED.match(line):
            seen["finished"] = True
    return seen


def fold(submission):
    """投入 1 本を 1 行に畳む。描く命令は、頂点の数がいちばん多い 1 つと合計だけ。"""
    draws = submission["draws"]
    most = max(draws, key=lambda draw: draw["vertices"] * draw["instances"], default=None)
    spent = (submission["end"] - submission["start"]) * 1000 if submission.get("end") is not None else None
    return {
        "device": submission["device"], "submission": submission["submission"], "canvas": submission.get("canvas"),
        "draws": len(draws), "vertices": sum(draw["vertices"] * draw["instances"] for draw in draws), "most": most,
        "committed": round(submission["committed"], 4),
        "start": round(submission["start"], 4) if submission.get("start") is not None else None,
        "gpuMilliseconds": round(spent, 3) if spent is not None else None, "error": submission.get("error")}


def submissions(path):
    """投入の控えから、誤りで終わった投入・結末の届かなかった投入・GPU 時間の長い投入を抜く。"""
    if not path.exists():
        return None
    every = [fold(json.loads(line)) for line in path.read_text().splitlines()]
    answered = [one for one in every if one["gpuMilliseconds"] is not None and not one["error"]]
    return {
        "count": len(every), "failed": [one for one in every if one["error"]][:12],
        "unanswered": [one for one in every if one["gpuMilliseconds"] is None][:12],
        "slowest": sorted(answered, key=lambda one: -one["gpuMilliseconds"])[:4],
        # 頂点のいちばん多い 3 本 = 10,000 個の検査の 3 つの canvas
        "heaviest": sorted(every, key=lambda one: -one["vertices"])[:3]}


def verdict(record, variant):
    if record["exit"] == "killed":
        return "killed"
    if record["variants"] != [variant]:
        # 頼んだ版で走っていない
        return "unclear"
    if record["waitedOut"]:
        return "deadline"
    if record["notices"]:
        return "hang"
    if not record["finished"] or not record["passed"] + len(record["failedTests"]) or record["otherMentions"] \
            or record["failedSubmissions"]:
        # 途中で落ちた・GPU の検査が走らなかった・打ち切りを受けたのに知らせの行が無い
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
    probe = place / f"{label}.jsonl"
    child = subprocess.Popen(
        ["swift", "test", "--skip-build", "--filter", tests], cwd=tree, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        env=dict(os.environ, **{"MTL_DEBUG_LAYER": "1", "MTL_DEBUG_LAYER_WARNING_MODE": "nslog", "HANG_VARIANT": variant,
                                "HANG_RECORD": str(probe)}),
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
    return {"exit": code, "wallSeconds": round(time.monotonic() - began, 1), **judge(text),
            "submissions": submissions(probe)}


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
        for attempt in range(1, ATTEMPTS[condition] + 1):
            if time.monotonic() - self.started > BUDGET - KILL_AFTER:
                self.write({"condition": condition, "attempt": attempt, "stopped": "全体の期限"})
                return "stopped"
            outcome = self.once(condition, attempt, SUITE, variant)
            if outcome in ("killed", "unclear", "deadline"):
                return "stopped"
            if outcome == "hang":
                break
        if not self.healthy(f"after-{condition}"):
            return "stopped"
        return "hang" if outcome == "hang" else "clear"


def drill(run, order):
    """B0 がハングしたときだけ、版を順に走らせる。"""
    run.write({"order": order, "width": os.environ.get("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH")})
    if not run.healthy(f"before-{BASE}"):
        return 1
    base = run.repeat(BASE)
    if base == "stopped":
        return 1
    if base == "clear":
        run.write({"condition": BASE, "stopped": "再現しないので、版は走らせない"})
        return 0
    hung = set()
    for variant in order:
        if wider := hung.intersection(WIDER.get(variant, ())):
            run.write({"condition": variant, "skipped": f"これを含む {min(wider)} がハングした"})
            continue
        outcome = run.repeat(variant, variant)
        if outcome == "stopped":
            return 1
        if outcome == "hang":
            hung.add(variant)
    return 0


def main(arguments):
    if arguments[:1] == ["--judge"]:
        for path in arguments[1:]:
            print(path, json.dumps(judge(Path(path).read_text(errors="replace")), ensure_ascii=False))
        return 0
    order = os.environ.get("HANG_ORDER", "T3 T1 T2 T4").split()
    if len(arguments) == 2 and set(order) <= set(VARIANTS):
        return drill(Run(Path(arguments[1]).resolve(), Path(arguments[0]).resolve()), order)
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
