#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""scripts/queue-sweep.sh と、それを起こす queue-sweep.yml の検査 (#1265 / #1951)。

固定したいのは十二。

1. **ref が消えたグループの run は cancel する。** merge queue は捨てたグループの run を
   cancel しないので、放っておくと macOS の枠を使い続ける (#1265)
2. **ref が同名で作り直されていたら cancel する。** 名前だけ見ると、別のグループを
   今のグループと取り違える
3. **今のグループの run は cancel しない。** cancel されると PR が queue から外れ、
   人手で入れ直すことになる
4. **ref を読めなかったら cancel せず、非 0 で終える。** 判定できないものは生きている側に倒す
5. **--dry-run は cancel を打たない。** 手元で様子を見るために打っただけで run が止まると困る
6. **cancel の前に終わっていた run (409) では赤くしない。** 判定と cancel の間の競合で、
   捨てたかった run が既に居ないだけである
7. **まだ終わっていない run はどの status でも拾う。** queued だけを見ると、走り出した
   macOS ジョブ (in_progress) が止まらない — #1265 の 2 件目はそちらだった
8. **グループの ref の形をしていない run には触らない。** 読み違いを cancel に繋げない
9. **dequeued は pull_request_target で受ける。** pull_request で受けると、merge queue が
   外した PR の run は起動者が github-merge-queue[bot] になり、外部の人の承認の関門で
   止まって掃除が走らない (#1951)。関門はジョブより前にあるので、ワークフローの起動条件
   そのものを見る
10. **今のグループがある間、専用機でまだ拾われていない render-pr の run は cancel する。**
    門番 (render-turn.sh の yield) の判定は積む前の 1 回だけで、queue が空いている間に
    積まれた render-pr は、後からできた先頭の render と専用機を取り合う (#2064)。走っている
    render-pr と、門番の中・門番の後 (render-pr の job がまだ一覧に無い) の run には触らない
11. **render.yml の今のグループの run が無ければ render-pr に触らない。jobs を読めなければ
    触らず、非 0 で終える。** 待たせる相手が居ないのに退かせても失うだけで (ci.yml だけが
    残る group では門番も render-pr を通す)、判定できないものは生きている側に倒す
12. **runner の枠 (RENDER_TURN_SLOTS) の内の render-pr は残し、越える分だけ cancel する** (#4018)。
    門番は group があっても空いた枠で render-pr を通すので、10 をそのまま当てると門番が正しく
    通した render-pr を退かせる。**枠は門番の実装 (render-turn.sh slots) で数える** — 今の group に、
    走っている render-pr・定期の job・門番の中と門番の後の run・jobs を読めなかった run を足す
    (yield と同じ種類)。待っている job だけの定期の run は数えない。N=1 では 10 と同じ結論になる。
    render.yml の run の一覧は実物と同じく merge_group の run も返す

gh は PATH の先頭に置いた偽物へ差し替える。偽物は **--jq を実際に適用する**ので、
検査は絞り込みそのものを踏む (stall_watch_test.py と同じ理由)。
実行は make ci-check (CI もこれを呼ぶ)。
"""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SWEEP = REPO / "scripts" / "queue-sweep.sh"
WORKFLOW = REPO / ".github" / "workflows" / "queue-sweep.yml"

# 応答は $DATA の中の JSON から読む。ref の照会はブランチ名の / を _ にしたファイルへ振る
FAKE_GH = """#!/bin/bash
printf '%s\\n' "$*" >> "$GH_CALLS"

filter=""
prev=""
for a in "$@"; do
  if [ "$prev" = "--jq" ]; then filter=$a; fi
  prev=$a
done

emit() { # $1=JSON ファイル
  [ -f "$1" ] || { echo '{"workflow_runs":[]}' | jq -r "$filter"; return 0; }
  if [ -n "$filter" ]; then jq -r "$filter" < "$1"; else cat "$1"; fi
}

# **展開は $all から取る。** ${*#…} は引数ごとに当たるので、1 本の文字列として切り出せない
all="$*"

case "$all" in
  *"/actions/runs?event=merge_group&status="*)
    status=${all#*status=}; status=${status%%&*}
    emit "$DATA/runs-$status.json"; exit 0 ;;
  *"/git/matching-refs/heads/"*)
    branch=${all#*/git/matching-refs/heads/}; branch=${branch%% *}
    [ -z "${REFS_FAIL:-}" ] || { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
    file="$DATA/refs-${branch//\\//_}.json"
    if [ -f "$file" ]; then jq -r "$filter" < "$file"; else echo '[]' | jq -r "$filter"; fi
    exit 0 ;;
  *"/actions/workflows/render.yml/runs?status="*)
    # 門番 (render-turn.sh slots) が引く render.yml の run の一覧。実物と同じく、どの event の run も返す
    [ -z "${RENDER_RUNS_FAIL:-}" ] || { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
    status=${all#*status=}; status=${status%%&*}
    emit "$DATA/render-runs-$status.json"; exit 0 ;;
  *"/jobs?"*)
    id=${all%/jobs\?*}; id=${id##*/}
    [ -z "${JOBS_FAIL:-}" ] || { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
    [ ! -f "$DATA/jobs-fail-$id" ] || { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
    file="$DATA/jobs-$id.json"
    if [ -f "$file" ]; then jq -r "$filter" < "$file"; else echo '{"jobs":[]}' | jq -r "$filter"; fi
    exit 0 ;;
  *"/cancel"*)
    id=${all%/cancel*}; id=${id##*/}
    [ ! -f "$DATA/cancel-409-$id" ] || { echo "gh: Cannot cancel a workflow run that is completed. (HTTP 409)" >&2; exit 1; }
    exit 0 ;;
esac

echo "偽 gh が知らない呼び出し: $*" >&2
exit 1
"""

RUNNER = ["self-hosted", "mokume-render"]
HOSTED = ["ubuntu-latest"]
LIVE = "gh-readonly-queue/main/pr-1257-354c03f3f696172be44123d56c4cdfc90d536bb6"
GONE = "gh-readonly-queue/main/pr-1260-c3af40e4d7db9d77266c48b3d84a98f30f8e9daf"


class QueueSweepTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)

        self.bin_dir = root / "bin"
        self.bin_dir.mkdir()
        gh = self.bin_dir / "gh"
        gh.write_text(FAKE_GH, encoding="utf-8")
        gh.chmod(0o755)

        self.data = root / "data"
        self.data.mkdir()
        self.calls = root / "gh-calls.txt"
        self.calls.write_text("", encoding="utf-8")

    @staticmethod
    def append_run(path, run):
        payload = {"workflow_runs": []}
        if path.exists():
            payload = json.loads(path.read_text(encoding="utf-8"))
        payload["workflow_runs"].append(run)
        path.write_text(json.dumps(payload), encoding="utf-8")

    def add_jobs(self, run_id, jobs):
        """jobs は (名前, status, 専用機か) の並び。job は掃除より前に走り出している (started_at)。"""
        listed = [
            {"name": n, "status": s, "labels": RUNNER if on_runner else HOSTED,
             "started_at": "2000-01-01T00:00:00Z"}
            for n, s, on_runner in jobs
        ]
        (self.data / f"jobs-{run_id}.json").write_text(
            json.dumps({"jobs": listed}), encoding="utf-8"
        )

    def add_run(self, run_id, branch, sha, status="in_progress", workflow="ci.yml"):
        self.append_run(
            self.data / f"runs-{status}.json",
            {
                "id": run_id,
                "head_branch": branch,
                "head_sha": sha,
                "path": f".github/workflows/{workflow}",
            },
        )
        # render.yml の merge_group の run は、門番が引く render.yml の run の一覧にも出る。専用機の
        # render が走っている (枠を数える側が event で絞っていなければ、ここで数え過ぎる)
        if workflow == "render.yml" and status in ("queued", "in_progress"):
            self.append_run(
                self.data / f"render-runs-{status}.json",
                {"id": run_id, "head_branch": branch, "event": "merge_group"},
            )
            self.add_jobs(run_id, [("render-turn", "completed", False), ("render", "in_progress", True)])

    def add_render_run(self, run_id, branch, event, jobs, status="in_progress"):
        """render.yml の pull_request / schedule の run と、その jobs を置く。"""
        self.append_run(
            self.data / f"render-runs-{status}.json",
            {"id": run_id, "head_branch": branch, "event": event},
        )
        self.add_jobs(run_id, jobs)

    def add_pr_run(self, run_id, branch, render_pr, status="in_progress"):
        """render.yml の pull_request の run と、その jobs を置く。render_pr=None は門番の後で
        render-pr の job がまだ一覧に無い run。"""
        jobs = [("render-turn", "completed", False)]
        if render_pr is not None:
            jobs.append(("render-pr", render_pr, True))
        self.add_render_run(run_id, branch, "pull_request", jobs, status=status)

    def live_group(self):
        """render.yml の今のグループの run を置く (門番が見送りに使うのと同じ範囲)。"""
        self.add_run(100, LIVE, "tip", status="queued", workflow="render.yml")
        self.add_ref(LIVE, "tip")

    def add_ref(self, branch, sha):
        """ref を置く。matching-refs は前方一致なので、名前が伸びた別の ref も並べて返す。"""
        name = branch.replace("/", "_")
        refs = [
            {"ref": f"refs/heads/{branch}", "object": {"sha": sha}},
            {"ref": f"refs/heads/{branch}0", "object": {"sha": "other"}},
        ]
        (self.data / f"refs-{name}.json").write_text(json.dumps(refs), encoding="utf-8")

    def run_sweep(self, *args, **extra):
        env = dict(os.environ)
        env["PATH"] = f"{self.bin_dir}:{env['PATH']}"
        env["GH_CALLS"] = str(self.calls)
        env["DATA"] = str(self.data)
        env.pop("GITHUB_REPOSITORY", None)
        env.pop("RENDER_TURN_SLOTS", None)
        env.pop("GITHUB_RUN_ID", None)
        env.update({k: str(v) for k, v in extra.items()})
        return subprocess.run(
            ["/bin/bash", str(SWEEP), *args],
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )

    def cancels(self):
        return [
            line
            for line in self.calls.read_text(encoding="utf-8").splitlines()
            if "/cancel" in line
        ]

    def test_cancels_run_whose_group_ref_is_gone(self):
        self.add_run(101, GONE, "aaa")
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"101 cancel {GONE}", result.stdout)
        self.assertEqual(len(self.cancels()), 1)
        self.assertIn("actions/runs/101/cancel", self.cancels()[0])

    def test_cancels_run_whose_group_ref_was_rebuilt(self):
        self.add_run(102, LIVE, "old")
        self.add_ref(LIVE, "new")
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"102 cancel {LIVE}", result.stdout)
        self.assertEqual(len(self.cancels()), 1)

    def test_keeps_run_of_current_group(self):
        self.add_run(103, LIVE, "tip", status="queued")
        self.add_ref(LIVE, "tip")
        self.add_run(104, GONE, "aaa", status="queued")
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"103 keep {LIVE}", result.stdout)
        self.assertEqual(len(self.cancels()), 1)
        self.assertIn("actions/runs/104/cancel", self.cancels()[0])

    def test_reads_every_active_status(self):
        # queued だけでなく、走っている run も待っている run も拾う
        for i, status in enumerate(["queued", "in_progress", "waiting", "pending", "requested"]):
            self.add_run(200 + i, f"{GONE}{i}", "aaa", status=status)
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.cancels()), 5)

    def test_does_not_cancel_when_ref_cannot_be_read(self):
        self.add_run(105, LIVE, "tip")
        result = self.run_sweep(REFS_FAIL=1)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"105 unknown {LIVE}", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_does_not_cancel_run_without_group_ref_shape(self):
        self.add_run(106, "main", "tip")
        result = self.run_sweep()
        self.assertEqual(result.returncode, 1)
        self.assertIn("106 unknown main", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_dry_run_does_not_cancel(self):
        self.add_run(107, GONE, "aaa")
        result = self.run_sweep("--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"107 cancel {GONE}", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_run_finished_before_cancel_is_not_a_failure(self):
        self.add_run(108, GONE, "aaa")
        (self.data / "cancel-409-108").write_text("", encoding="utf-8")
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"108 done {GONE}", result.stdout)

    def test_no_active_runs_does_nothing(self):
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertEqual(self.cancels(), [])

    def test_cancels_render_pr_still_queued_on_the_runner(self):
        # 2026-10-04 の形: queue が空いている間に門番を通った render-pr が専用機で待っている
        self.live_group()
        self.add_pr_run(301, "test/parallelization-width-guard", "queued")
        self.add_pr_run(302, "chore/compact", "queued", status="queued")
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("301 cancel test/parallelization-width-guard", result.stdout)
        self.assertIn("302 cancel chore/compact", result.stdout)
        self.assertEqual(
            sorted(c.split("/")[-2] for c in self.cancels()), ["301", "302"]
        )

    def test_cancels_render_pr_waiting_in_any_unstarted_state(self):
        # concurrency で待つ job は pending になる。拾われていなければどれも退かせる
        self.live_group()
        for i, state in enumerate(["pending", "waiting", "requested"]):
            self.add_pr_run(310 + i, f"b{i}", state)
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.cancels()), 3)

    def test_keeps_render_pr_already_running(self):
        self.live_group()
        self.add_pr_run(303, "feat/running", "in_progress")
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("303 keep feat/running", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_does_not_cancel_runs_in_or_just_after_the_gate(self):
        # 門番 (render-turn) の中の run は、門番が merge_group の run を見て見送る。門番の後で render-pr の
        # job がまだ一覧に無い run は退かせようが無い。どちらも枠は取っていると数える
        self.live_group()
        self.add_render_run(304, "fix/at-gate", "pull_request", [("render-turn", "in_progress", False)])
        self.add_pr_run(305, "fix/after-gate", None)
        self.add_render_run(
            306, "fix/finished", "pull_request",
            [("render-turn", "completed", False), ("render-pr", "completed", True),
             ("render-pr-report", "in_progress", False)])
        result = self.run_sweep(RENDER_TURN_SLOTS=3)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("304 keep fix/at-gate 専用機の枠を取っている (門番の中)", result.stdout)
        self.assertIn("305 keep fix/after-gate 専用機の枠を取っている (門番の後)", result.stdout)
        self.assertNotIn("306", result.stdout)
        self.assertEqual(self.cancels(), [])

    # --- 門番と同じ数え方 (render-turn.sh slots・反証 2 回目の #1・#3・#4) ------------

    def test_counts_running_scheduled_job_like_the_gate(self):
        """N=2・group 1 本・定期の job 1 本: yield なら見送る render-pr を残さない (#1)。"""
        for state in ("in_progress", "queued"):
            with self.subTest(state=state):
                self.setUp()
                self.live_group()
                self.add_render_run(
                    501, "main", "schedule",
                    [("render-turn", "completed", False), ("scheduled-debug", state, True)])
                self.add_pr_run(502, "feat/queued", "queued")
                result = self.run_sweep(RENDER_TURN_SLOTS=2)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("501 keep main 専用機の枠を取っている (scheduled-debug", result.stdout)
                self.assertEqual(self.cancelled_ids(), ["502"])
        # runner が 3 本なら枠の内
        self.setUp()
        self.live_group()
        self.add_render_run(
            501, "main", "schedule",
            [("render-turn", "completed", False), ("scheduled-debug", "in_progress", True)])
        self.add_pr_run(502, "feat/queued", "queued")
        result = self.run_sweep(RENDER_TURN_SLOTS=3)
        self.assertIn("502 keep feat/queued", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_scheduled_run_waiting_at_its_gate_takes_no_slot(self):
        """定期の門番 (wait) だけが走り、後ろの専用機の job が pending で並ぶ run は枠を取らない (#3)。"""
        self.live_group()
        self.add_render_run(
            501, "main", "schedule",
            [("render-turn", "in_progress", False), ("scheduled-debug", "pending", True),
             ("scheduled-release", "pending", True)])
        self.add_pr_run(502, "feat/queued", "queued")
        result = self.run_sweep(RENDER_TURN_SLOTS=2)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("502 keep feat/queued", result.stdout)
        self.assertNotIn("501", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_runs_in_or_just_after_the_gate_take_a_slot(self):
        """門番の中・門番の後の pull_request の run は、門番と同じく 1 本と数える (#4・#2)。"""
        for at_gate in (True, False):
            with self.subTest(at_gate=at_gate):
                self.setUp()
                self.live_group()
                if at_gate:
                    self.add_render_run(503, "fix/gate", "pull_request", [("render-turn", "in_progress", False)])
                else:
                    self.add_pr_run(503, "fix/gate", None)
                self.add_pr_run(504, "feat/queued", "queued")
                result = self.run_sweep(RENDER_TURN_SLOTS=2)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.cancelled_ids(), ["504"])

    def test_does_not_touch_render_pr_when_render_runs_cannot_be_read(self):
        self.live_group()
        self.add_pr_run(505, "feat/queued", "queued")
        result = self.run_sweep(RENDER_RUNS_FAIL=1)
        self.assertEqual(result.returncode, 1)
        self.assertIn("専用機の枠を読めなかった", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_leaves_render_pr_alone_without_a_live_group(self):
        # 後ろにグループが居ない PR が外れた dequeued: 待たせる相手が居ない
        self.add_run(106, GONE, "aaa")
        self.add_pr_run(306, "feat/queued", "queued")
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("306", result.stdout)
        self.assertEqual(len(self.cancels()), 1)
        self.assertIn("actions/runs/106/cancel", self.cancels()[0])

    def test_leaves_render_pr_alone_when_only_ci_runs_of_the_group_remain(self):
        # group の render は終わり、ci.yml だけが走っている間は、門番も render-pr を通す
        self.add_run(110, LIVE, "tip", workflow="ci.yml")
        self.add_ref(LIVE, "tip")
        self.add_pr_run(311, "feat/queued", "queued")
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"110 keep {LIVE}", result.stdout)
        self.assertNotIn("311", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_does_not_cancel_render_pr_when_jobs_cannot_be_read(self):
        self.live_group()
        self.add_pr_run(307, "feat/unreadable", "queued")
        result = self.run_sweep(JOBS_FAIL=1)
        self.assertEqual(result.returncode, 1)
        self.assertIn("307 unknown feat/unreadable", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_dry_run_does_not_cancel_render_pr(self):
        self.live_group()
        self.add_pr_run(308, "feat/queued", "queued")
        result = self.run_sweep("--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("308 cancel feat/queued", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_render_pr_finished_before_cancel_is_not_a_failure(self):
        self.live_group()
        self.add_pr_run(309, "feat/queued", "queued")
        (self.data / "cancel-409-309").write_text("", encoding="utf-8")
        result = self.run_sweep()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("309 done feat/queued", result.stdout)

    # --- runner の枠の内の render-pr は残す (#4018) -----------------------------

    def cancelled_ids(self):
        return sorted(c.split("/")[-2] for c in self.cancels())

    def test_keeps_queued_render_pr_within_the_runner_slots(self):
        """N=2・group 1 本・queued の render-pr 1 本: 門番 (yield) が正しく通した render-pr。"""
        self.live_group()
        self.add_pr_run(401, "feat/within", "queued")
        result = self.run_sweep(RENDER_TURN_SLOTS=2)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("401 keep feat/within", result.stdout)
        self.assertEqual(self.cancels(), [])

    def test_cancels_queued_render_pr_beyond_the_runner_slots(self):
        """N=2 で枠が埋まっている組: 走っている render-pr 1 本・group 2 本。"""
        with self.subTest("group 1 + running render-pr 1"):
            self.live_group()
            self.add_pr_run(402, "feat/running", "in_progress")
            self.add_pr_run(403, "feat/queued", "queued")
            result = self.run_sweep(RENDER_TURN_SLOTS=2)
            self.assertIn("403 cancel feat/queued", result.stdout)
            self.assertEqual(self.cancelled_ids(), ["403"])
        self.setUp()
        with self.subTest("group 2"):
            self.live_group()
            other = "gh-readonly-queue/main/pr-1261-0a1b2c3d4e5f60718293a4b5c6d7e8f901234567"
            self.add_run(120, other, "tip2", workflow="render.yml")
            self.add_ref(other, "tip2")
            self.add_pr_run(404, "feat/queued", "queued")
            result = self.run_sweep(RENDER_TURN_SLOTS=2)
            self.assertIn("404 cancel feat/queued", result.stdout)
            self.assertEqual(self.cancelled_ids(), ["404"])
        self.setUp()
        with self.subTest("group 3 (runner の数を越えて組まれた・#4224)"):
            self.live_group()
            for run_id, n in ((120, 1261), (121, 1262)):
                other = f"gh-readonly-queue/main/pr-{n}-0a1b2c3d4e5f60718293a4b5c6d7e8f901234567"
                self.add_run(run_id, other, f"tip{n}", workflow="render.yml")
                self.add_ref(other, f"tip{n}")
            self.add_pr_run(405, "feat/queued", "queued")
            result = self.run_sweep(RENDER_TURN_SLOTS=2)
            self.assertIn("405 cancel feat/queued", result.stdout)
            self.assertEqual(self.cancelled_ids(), ["405"])

    def test_keeps_the_oldest_queued_render_pr_and_cancels_the_rest(self):
        """#2064 の形を N=2 で: group の無い間に 2 本積まれ、group ができた。枠は 1 本だけ残る。"""
        self.live_group()
        self.add_pr_run(406, "feat/newer", "queued")
        self.add_pr_run(405, "feat/older", "queued", status="queued")
        result = self.run_sweep(RENDER_TURN_SLOTS=2)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("405 keep feat/older", result.stdout)
        self.assertEqual(self.cancelled_ids(), ["406"])

    def test_unreadable_render_pr_run_takes_a_slot(self):
        """jobs を読めなかった run は走っているかもしれない。枠を取っていると数え、他を残し過ぎない。"""
        self.live_group()
        self.add_pr_run(407, "feat/unreadable", "in_progress")
        (self.data / "jobs-fail-407").write_text("", encoding="utf-8")
        self.add_pr_run(409, "feat/queued", "queued")
        result = self.run_sweep(RENDER_TURN_SLOTS=2)
        self.assertEqual(result.returncode, 1)
        self.assertIn("407 unknown feat/unreadable", result.stdout)
        self.assertEqual(self.cancelled_ids(), ["409"])

    def test_does_not_touch_render_pr_when_slots_are_malformed(self):
        self.live_group()
        self.add_pr_run(408, "feat/queued", "queued")
        for bad in ("0", "two", "02"):
            with self.subTest(bad=bad):
                result = self.run_sweep(RENDER_TURN_SLOTS=bad)
                self.assertEqual(result.returncode, 1)
                self.assertIn("RENDER_TURN_SLOTS", result.stdout)
                self.assertEqual(self.cancels(), [])

    def test_workflow_passes_the_runner_slots(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("RENDER_TURN_SLOTS: ${{ vars.RENDER_TURN_SLOTS }}", text)

    def test_rejects_unknown_argument(self):
        result = self.run_sweep("--apply")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.cancels(), [])



class QueueSweepTriggerTest(unittest.TestCase):
    """起動条件の検査 (9.)。YAML は読まず、トップレベルの on: の行だけを見る。"""

    def triggers(self):
        lines = WORKFLOW.read_text(encoding="utf-8").splitlines()
        start = lines.index("on:") + 1
        block = []
        for line in lines[start:]:
            if line and not line.startswith(" "):
                break
            block.append(line)
        return block

    def test_dequeued_is_received_by_pull_request_target(self):
        block = self.triggers()
        self.assertIn("  pull_request_target:", block)
        at = block.index("  pull_request_target:")
        self.assertEqual(block[at + 1].strip(), "types: [dequeued]")

    def test_does_not_receive_pull_request(self):
        self.assertNotIn("  pull_request:", self.triggers())


if __name__ == "__main__":
    unittest.main()
