#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""scripts/runner-job-started.sh — 専用機のジョブの始まりに作業ディレクトリを空にする (#878)。

守るのは 5 つ。

1. **作業ディレクトリの中身を、追跡外のもの (隠しファイル・ビルドの成果物) まで消す。**
   ディレクトリそのものは残す。まだ無ければ (初回のジョブ) 何もせずに緑
2. **runner の作業場所の形 (`_work/<名前>/<名前>`) でなければ、何も消さずに赤で終える。**
   GITHUB_WORKSPACE の渡し間違いで、ホームなどを消さないため
3. **消している最中に書き手がいても、期限内に止まれば打ち直して緑で終える** (#3616)。前の job の
   `swift build` が `.build` へ書き続けると、`rm -rf` は `Directory not empty` で落ちる。
   これまでは 1 回で落ち、PR と関係なく render が赤になって queue から外れていた
4. **期限を越えても空にならない・空にした後も書き手が残るなら、書き手を PID・ppid・経過・コマンドで
   名乗って赤にする。何も殺さない** (#3095 の `orphan-load` と同じ言い方)。値を変えずに
   待つ・握りつぶす緑は、前の job の成果物を持ち越す (ADR-0019 決定 7)
5. **lsof が落ちた回を「書き手が居ない」と読まない** (#4381)。打ち直し、期限まで続けば「確かめられない」と
   名乗って赤にする。lsof は「見つからなかった」でも 1 で終わるので、終了コードでは決めない

期限 (既定 60 秒) と打ち直しの間隔 (既定 2 秒) は JOB_STARTED_DEADLINE_SEC・JOB_STARTED_RETRY_SEC で縮める。
期限は打ち直しの間に眠る秒の合計 (= 打ち直しの回数 ceil(期限 / 間隔)) で数え、1 周にかかる時間を含めない。
壁時計の天井 (既定 300 秒、JOB_STARTED_CEILING_SEC) は 1 回以上打ち直した後でだけ見る。天井を見る検査は
天井 0 を渡すので、`$SECONDS` の秒の境目に依らない。他の検査は既定の天井に触れない。
合否は rm の回数と打ち直しの回数で決まり、ホストが遅くても変わらない (#4205)。
偽の rm・lsof・ps は PATH の先頭に置いた同名のスタブ (runner_preflight_test.py と同じ作法)。
本物の lsof と本物のプロセスで見る検査では、書き手の終わりを時間で決めない。フックが打ち直しに入ったときに
終わらせるか、フックの起動の期限 (HOOK_TIMEOUT_SEC) より長く生かす (#4331)。

実行は make hooks-test (CI もこれを呼ぶ)。
"""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "runner-job-started.sh"

# フックの起動 1 回を待つ期限 (秒)。越えたらフックを殺して赤にする
HOOK_TIMEOUT_SEC = 60


# FAKE_RM_FAILS 回目までは何も消さず、以後は本物の rm に渡す。負の数なら期限まで消さない。
# 消さない回は、既定では「Directory not empty」で落ち、FAKE_RM_MODE=noop なら 0 で終わる
# (rm は成功したのに中身が残る形。#3616 の反証)。呼ばれた回数は FAKE_RM_COUNT のファイルに数える。
# FAKE_RM_FIRST_SLEEP (秒) があれば、1 回目は呼ばれてからその秒数だけ眠ってから落ちる。起動が遅れても
# 1 周目は必ずその秒数より長くかかる。1 周目が期限より長くかかる形を作る (#4205)
FAKE_RM = """#!/bin/sh
n=$(cat "$FAKE_RM_COUNT" 2>/dev/null || echo 0)
n=$((n + 1))
echo "$n" > "$FAKE_RM_COUNT"
if [ "$n" -eq 1 ] && [ -n "${FAKE_RM_FIRST_SLEEP:-}" ]; then
  sleep "$FAKE_RM_FIRST_SLEEP"
fi
if [ "$FAKE_RM_FAILS" -lt 0 ] || [ "$n" -le "$FAKE_RM_FAILS" ]; then
  [ "$FAKE_RM_MODE" = "noop" ] && exit 0
  echo "rm: $FAKE_WORKSPACE/.build/out: Directory not empty" >&2
  exit 1
fi
exec /bin/rm "$@"
"""

# 開いているものの一覧 (`lsof -Fpn` の形)。作業場所の外 (名前が似た隣) の pid 777、作業場所を開いているフック自身 (親)、
# FAKE_WRITERS の pid を返す。FAKE_WRITERS_UNTIL があれば、rm が呼ばれた回数がそれ以下のあいだだけ
# 書き手が見える (途中で止まる形)。FAKE_LSOF_FAILS があれば、呼ばれた初めのその回数は何も返さず 1 で落ちる
FAKE_LSOF = """#!/bin/sh
n=$(cat "$FAKE_RM_COUNT" 2>/dev/null || echo 0)
if [ -n "${FAKE_LSOF_FAILS:-}" ]; then
  echo x >> "$FAKE_RM_COUNT.lsof"
  [ "$(wc -l < "$FAKE_RM_COUNT.lsof")" -gt "$FAKE_LSOF_FAILS" ] || exit 1
fi
ws=$(cd "$FAKE_WORKSPACE" && pwd -P)
printf 'p777\\nfcwd\\nn%sshop/x\\n' "$ws"
printf 'p%s\\nf9\\nn%s\\n' "$PPID" "$ws"
[ "$n" -le "${FAKE_WRITERS_UNTIL:-999999}" ] || exit 1
for pid in $FAKE_WRITERS; do
  printf 'p%s\\nfcwd\\nn%s\\n' "$pid" "$ws"
done
"""

FAKE_PS = """#!/bin/sh
printf '%s\\n' "$FAKE_PS"
"""

# フックが sleep を呼ぶのは打ち直しに入ったときだけなので、そこで書き手 (STOP_ON_RETRY の pid) を終わらせ、
# 本物の sleep に渡す。2 回目以降は終わった後の pid に撃つが、テストが wait するまで pid は使い回されない
STOPPING_SLEEP = """#!/bin/sh
kill "$STOP_ON_RETRY" 2>/dev/null
exec /bin/sleep "$@"
"""


class RunnerJobStartedTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def run_hook(self, workspace, **extra):
        env = {k: v for k, v in os.environ.items() if k != "GITHUB_WORKSPACE" and not k.startswith("FAKE_")}
        if workspace is not None:
            env["GITHUB_WORKSPACE"] = str(workspace)
        env.update(extra)
        return subprocess.run(["/bin/bash", str(SCRIPT)], env=env, capture_output=True, text=True, timeout=HOOK_TIMEOUT_SEC)

    def make_workspace(self):
        ws = self.root / "_work" / "mokume" / "mokume"
        (ws / ".build" / "out").mkdir(parents=True)
        (ws / ".build" / "out" / "leftover.o").write_text("x")
        (ws / "Sources").mkdir()
        return ws

    def start_writer(self, cwd, stdout=None):
        """cwd に作業ディレクトリを置く本物のプロセス。自分からはフックの期限より先に終わらない。
        Popen は子が作業ディレクトリを移して exec した後に返るので、返った時点で lsof から見える"""
        writer = subprocess.Popen(["/bin/sleep", str(HOOK_TIMEOUT_SEC * 2)], cwd=cwd, stdout=stdout)
        self.addCleanup(writer.wait)
        self.addCleanup(writer.terminate)
        return writer

    def run_with_stubs(
        self,
        ws,
        rm_fails,
        writers="",
        writers_until=None,
        ps="",
        rm_mode="fail",
        deadline=1,
        interval="0.2",
        ceiling=None,
        **extra,
    ):
        """偽の rm・lsof・ps を PATH の先頭に置いて走らせる。rm_fails は落ちる回数 (負なら落ち続ける)。
        deadline は期限の秒数、interval は打ち直しの間隔の秒数、ceiling は壁時計の天井の秒数 (None なら既定)"""
        bin_dir = self.root / "bin"
        bin_dir.mkdir(exist_ok=True)
        for name, body in (("rm", FAKE_RM), ("lsof", FAKE_LSOF), ("ps", FAKE_PS)):
            path = bin_dir / name
            path.write_text(body, encoding="utf-8")
            path.chmod(0o755)
        count = self.root / "rm-count"
        count.unlink(missing_ok=True)
        self.rm_count = count
        return self.run_hook(
            ws,
            PATH=f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            FAKE_RM_COUNT=str(count),
            FAKE_RM_FAILS=str(rm_fails),
            FAKE_RM_MODE=rm_mode,
            FAKE_WRITERS=writers,
            **({} if writers_until is None else {"FAKE_WRITERS_UNTIL": str(writers_until)}),
            FAKE_PS=ps,
            FAKE_WORKSPACE=str(ws),
            JOB_STARTED_DEADLINE_SEC=str(deadline),
            JOB_STARTED_RETRY_SEC=interval,
            **({} if ceiling is None else {"JOB_STARTED_CEILING_SEC": str(ceiling)}),
            **extra,
        )

    def test_empties_the_workspace_but_keeps_it(self):
        ws = self.root / "_work" / "mokume" / "mokume"
        (ws / ".build" / "debug").mkdir(parents=True)
        (ws / ".build" / "debug" / "leftover.o").write_text("x")
        (ws / ".hidden").write_text("x")
        (ws / "Sources").mkdir()
        proc = self.run_hook(ws)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertTrue(ws.is_dir())
        self.assertEqual(list(ws.iterdir()), [])
        # 書き手が居なければ、本物の lsof でも 1 周で終わる (自分が開いたものを書き手と数えない)
        self.assertNotIn("打ち直し", proc.stdout)

    def test_a_workspace_not_yet_made_is_fine(self):
        proc = self.run_hook(self.root / "_work" / "mokume" / "mokume")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("まだ無い", proc.stdout)

    def test_refuses_a_path_outside_the_work_folder(self):
        home = self.root / "home"
        home.mkdir()
        (home / "keep.txt").write_text("x")
        proc = self.run_hook(home)
        self.assertNotEqual(proc.returncode, 0)
        self.assertTrue((home / "keep.txt").exists())

    def test_refuses_an_empty_workspace_variable(self):
        proc = self.run_hook(None)
        self.assertNotEqual(proc.returncode, 0)
        proc = self.run_hook("")
        self.assertNotEqual(proc.returncode, 0)

    def test_retries_when_a_writer_makes_the_first_rm_fail(self):
        # 1 回目の rm が「Directory not empty」で落ち、書き手が止まった 2 回目に空になる (#3616 の再現)
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=1, deadline=10)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(list(ws.iterdir()), [])
        self.assertIn("打ち直し 1 回", proc.stdout)
        # 書き手が一度も見えなかった回は、そう書く
        self.assertIn("見えなかった", proc.stdout)

    def test_a_first_pass_longer_than_the_deadline_still_retries(self):
        # 1 周目 (rm・find・lsof) そのものが期限 1 秒より長くかかっても、1 度も眠っていないので打ち直して緑。
        # 1 周目の始まりからの壁時計で期限を数えると、負荷で 1 周が遅れただけで打ち直し 0 回の赤になり、
        # merge queue から無関係な PR を外した (#3798・#4205)。遅さは眠りの長さで作るが、合否は回数で決まる
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=1, FAKE_RM_FIRST_SLEEP="2.5")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(list(ws.iterdir()), [])
        self.assertIn("打ち直し 1 回", proc.stdout)

    def test_a_first_pass_longer_than_the_ceiling_still_retries_once(self):
        # 天井 (壁時計) は 1 回以上打ち直した後でだけ見る。天井 0 は 1 周目で必ず越えるが、打ち直して緑
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=1, ceiling=0)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(list(ws.iterdir()), [])
        self.assertIn("打ち直し 1 回", proc.stdout)

    def test_gives_up_at_the_ceiling_even_when_retries_remain(self):
        # 眠りの合計では打ち直しが 5 回残っていても、1 周目からの経過が天井に届いたら諦める。1 周が遅い回に
        # 終わりが延び続けないため。天井 0 なら `$SECONDS` の秒の境目に依らず打ち直しちょうど 1 回で赤
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=-1, ceiling=0)
        self.assertNotEqual(proc.returncode, 0)
        message = proc.stdout + proc.stderr
        self.assertIn("天井 0 秒に届いた・打ち直し 1 回", message)
        self.assertNotIn("期限", message)
        self.assertEqual(int(self.rm_count.read_text()), 2)
        self.assertTrue((ws / ".build").exists())

    def test_gives_up_after_the_retries_the_deadline_allows(self):
        # 期限は打ち直しの間に眠る秒の合計で数える。期限 1 秒・間隔 0.3 秒なら、眠りが期限に届くのは
        # 4 回目 (1.2 秒) なので、打ち直し 4 回・rm 5 回で赤
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=-1, interval="0.3")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("打ち直し 4 回で眠りの合計が期限 1 秒に届いた", proc.stdout + proc.stderr)
        self.assertEqual(int(self.rm_count.read_text()), 5)

    def test_refuses_a_retry_interval_that_is_not_positive(self):
        # 間隔が 0 以下・数でないと打ち直しの回数を決められない。指数・空白つきも弾く。何も消さずに赤
        for interval in ("0", "-1", "abc", "1e-1", " 1"):
            with self.subTest(interval=interval):
                ws = self.root / f"i{interval.strip()}" / "_work" / "mokume" / "mokume"
                (ws / ".build").mkdir(parents=True)
                proc = self.run_with_stubs(ws, rm_fails=0, interval=interval)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("JOB_STARTED_RETRY_SEC", proc.stderr)
                self.assertTrue((ws / ".build").exists(), "回数を決められないまま消していない")

    def test_refuses_a_deadline_or_ceiling_that_is_not_a_number(self):
        # 期限が数でない・負、天井が整数でない・負なら、打ち切りを決められない。何も消さずに赤
        for name, values in (("deadline", ("abc", "-1")), ("ceiling", ("abc", "-1", "1.5"))):
            for value in values:
                with self.subTest(name=name, value=value):
                    ws = self.root / f"{name}{value}" / "_work" / "mokume" / "mokume"
                    (ws / ".build").mkdir(parents=True)
                    proc = self.run_with_stubs(ws, rm_fails=0, **{name: value})
                    self.assertNotEqual(proc.returncode, 0)
                    variable = "JOB_STARTED_DEADLINE_SEC" if name == "deadline" else "JOB_STARTED_CEILING_SEC"
                    self.assertIn(f"{variable} ('{value}')", proc.stderr)
                    self.assertTrue((ws / ".build").exists(), "打ち切りを決められないまま消していない")

    def test_accepts_the_decimal_forms_sleep_takes(self):
        # sleep が受ける 10 進の形 (`.5`・`5.`) は受ける。期限 1 秒・間隔 .5 秒なら打ち直し 2 回・rm 3 回で赤
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=-1, interval=".5")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("打ち直し 2 回で眠りの合計が期限 1 秒に届いた", proc.stdout + proc.stderr)
        self.assertEqual(int(self.rm_count.read_text()), 3)
        # 期限 `1.`・間隔 `1.` は打ち直し 1 回。1 回目で空になるので眠らずに緑
        ws = self.root / "dot" / "_work" / "mokume" / "mokume"
        (ws / ".build").mkdir(parents=True)
        proc = self.run_with_stubs(ws, rm_fails=0, deadline="1.", interval="1.")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(list(ws.iterdir()), [])

    def test_names_the_writer_seen_while_retrying_even_when_it_stops(self):
        # 打ち直しの間に見えた書き手は、緑になった後の成功の行に名乗る。次に出た名前を #3616 に書くため
        ws = self.make_workspace()
        proc = self.run_with_stubs(
            ws,
            rm_fails=1,
            writers="4242",
            writers_until=1,
            ps="    1 00:09 /Library/Developer/swift-frontend",
            deadline=10,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(list(ws.iterdir()), [])
        self.assertIn("swift-frontend (pid 4242, ppid 1, 経過 00:09)", proc.stdout)
        self.assertNotIn("見えなかった", proc.stdout)

    def test_a_rm_that_succeeds_but_leaves_files_is_retried_until_empty(self):
        # rm が 0 で終わっても中身が残っていれば緑にしない (rm の終了コードだけを見ていない)
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=1, rm_mode="noop", deadline=10)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(list(ws.iterdir()), [])
        self.assertIn("打ち直し 1 回", proc.stdout)

    def test_a_rm_that_succeeds_but_leaves_files_goes_red_at_the_deadline(self):
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=-1, rm_mode="noop")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("作業場所を空にできなかった", proc.stdout + proc.stderr)
        self.assertTrue((ws / ".build").exists())

    def test_finds_lsof_in_the_fallback_place_when_path_has_none(self):
        # runner の PATH に /usr/sbin が無い形。PATH から引けなければ在処の既定 (/usr/sbin/lsof) に落ちる
        ws = self.make_workspace()
        fallback_dir = self.root / "sbin"
        fallback_dir.mkdir()
        fallback = fallback_dir / "lsof"
        fallback.write_text(FAKE_LSOF, encoding="utf-8")
        fallback.chmod(0o755)
        count = self.root / "rm-count"
        env = dict(
            PATH="/usr/bin:/bin",
            JOB_STARTED_LSOF_FALLBACK=str(fallback),
            FAKE_RM_COUNT=str(count),
            FAKE_WRITERS="4242",
            FAKE_WORKSPACE=str(ws),
            JOB_STARTED_DEADLINE_SEC="1",
            JOB_STARTED_RETRY_SEC="0.2",
        )
        proc = self.run_hook(ws, **env)
        self.assertNotEqual(proc.returncode, 0)
        message = proc.stdout + proc.stderr
        self.assertIn("pid 4242", message)
        self.assertNotIn("lsof が", message)

    def test_goes_red_without_cleaning_when_lsof_is_nowhere(self):
        ws = self.make_workspace()
        proc = self.run_hook(ws, PATH="/usr/bin:/bin", JOB_STARTED_LSOF_FALLBACK=str(self.root / "no-such-lsof"))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("lsof が", proc.stdout + proc.stderr)
        self.assertTrue((ws / ".build").exists(), "書き手を確かめられないまま消していない")

    def test_goes_red_when_lsof_keeps_failing_while_a_writer_stays(self):
        # 書き手が居るのに lsof が落ち続ける。「居ない」と読むと、前の job の書き手を残したまま緑になる (#4381)
        ws = self.make_workspace()
        writer = self.start_writer(ws)
        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        (bin_dir / "lsof").symlink_to("/usr/bin/false")
        proc = self.run_hook(
            ws,
            PATH=f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            JOB_STARTED_DEADLINE_SEC="1",
            JOB_STARTED_RETRY_SEC="0.5",
        )
        message = proc.stdout + proc.stderr
        self.assertNotEqual(proc.returncode, 0, message)
        self.assertIn("書き手が残っていないか確かめられない", message)
        self.assertIn("打ち直し 2 回で眠りの合計が期限 1 秒に届いた", message)
        self.assertNotIn("書き手は見つからなかった", message)
        self.assertEqual(list(ws.iterdir()), [])
        self.assertIsNone(writer.poll(), "書き手を止めてはならない")

    def test_does_not_claim_no_writer_when_neither_rm_nor_lsof_works(self):
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=-1, FAKE_LSOF_FAILS="999999")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("書き手が残っていないか確かめられない", proc.stderr)
        self.assertIn("作業場所も空にできていない", proc.stderr)
        self.assertNotIn("書き手は見つからなかった", proc.stderr)

    def test_retries_until_lsof_works_again(self):
        # 初めの 2 回だけ lsof が落ち、その後は働いて書き手も居ない
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=0, deadline=10, FAKE_LSOF_FAILS="2")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(list(ws.iterdir()), [])
        self.assertIn("打ち直し 2 回", proc.stdout)
        self.assertIn("lsof が働かなかった回 2", proc.stdout)

    def test_a_clean_first_try_does_not_mention_retries(self):
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=0, deadline=10)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(list(ws.iterdir()), [])
        self.assertNotIn("打ち直し", proc.stdout)

    def test_names_the_writer_and_goes_red_when_the_deadline_passes(self):
        # 期限まで空にならない。書き手を名乗って赤。作業場所の外は消さない。何も止めない
        ws = self.make_workspace()
        outside = self.root / "_work" / "mokume" / "keep.txt"
        outside.write_text("x")
        proc = self.run_with_stubs(
            ws,
            rm_fails=-1,
            writers="4242",
            ps="    1 01:12 /Library/Developer/swift-frontend",
        )
        self.assertNotEqual(proc.returncode, 0)
        message = proc.stdout + proc.stderr
        self.assertIn("swift-frontend", message)
        self.assertIn("pid 4242", message)
        self.assertIn("ppid 1", message)
        self.assertIn("01:12", message)
        self.assertIn("何も止めていない", message)
        self.assertTrue(outside.exists())
        self.assertGreaterEqual(int(self.rm_count.read_text()), 2, "期限まで打ち直していない")

    def test_goes_red_and_says_so_when_no_writer_is_found(self):
        ws = self.make_workspace()
        proc = self.run_with_stubs(ws, rm_fails=-1)
        self.assertNotEqual(proc.returncode, 0)
        message = proc.stdout + proc.stderr
        self.assertIn("書き手は見つからなかった", message)
        self.assertIn("何も止めていない", message)
        self.assertTrue((ws / ".build").exists(), "消せなかったものを消えたように見せていない")

    @unittest.skipUnless(shutil.which("lsof"), "lsof が無い")
    def test_a_real_process_that_stops_in_time_lets_the_hook_go_green(self):
        # 本物の lsof で、作業場所に作業ディレクトリを置く本物のプロセスが期限内に終わる回。書き手は
        # フックが 1 度見つけて打ち直しに入ったときに終わるので、フックの起動が遅れても先に終わらない (#4331)
        ws = self.make_workspace()
        writer = self.start_writer(ws)
        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        stub = bin_dir / "sleep"
        stub.write_text(STOPPING_SLEEP, encoding="utf-8")
        stub.chmod(0o755)
        proc = self.run_hook(
            ws,
            PATH=f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            STOP_ON_RETRY=str(writer.pid),
            JOB_STARTED_DEADLINE_SEC="20",
            JOB_STARTED_RETRY_SEC="0.2",
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(list(ws.iterdir()), [])
        self.assertIn("打ち直し", proc.stdout)
        self.assertIn(f"sleep (pid {writer.pid}", proc.stdout)

    @unittest.skipUnless(shutil.which("lsof"), "lsof が無い")
    def test_a_real_process_that_stays_is_named_and_not_killed(self):
        # rm は成功して空になっても、作業場所に作業ディレクトリを置く書き手が残れば赤。殺さない
        ws = self.make_workspace()
        writer = self.start_writer(ws)
        proc = self.run_hook(ws, JOB_STARTED_DEADLINE_SEC="1", JOB_STARTED_RETRY_SEC="0.2")
        self.assertNotEqual(proc.returncode, 0)
        message = proc.stdout + proc.stderr
        self.assertIn(f"pid {writer.pid}", message)
        self.assertIn("sleep", message)
        self.assertIn("何も止めていない", message)
        self.assertIsNone(writer.poll(), "書き手を止めてはならない")

    @unittest.skipUnless(shutil.which("lsof"), "lsof が無い")
    def test_a_real_process_left_in_a_deleted_subdirectory_is_named(self):
        # 書き手が居るのは作業場所の下位で、フックがそこを消す。残った木としか照合しないと、居ないと読む
        for name in ("cwd", "open-file"):
            with self.subTest(name):
                ws = self.root / name / "_work" / "mokume" / "mokume"
                (ws / "sub").mkdir(parents=True)
                if name == "cwd":
                    writer = self.start_writer(ws / "sub")
                else:
                    with open(ws / "sub" / "log", "w") as log:
                        writer = self.start_writer("/", stdout=log)
                proc = self.run_hook(ws, JOB_STARTED_DEADLINE_SEC="1", JOB_STARTED_RETRY_SEC="0.5")
                self.assertNotEqual(proc.returncode, 0, proc.stdout)
                self.assertIn(f"sleep (pid {writer.pid}", proc.stderr)
                self.assertEqual(list(ws.iterdir()), [])
                self.assertIsNone(writer.poll(), "書き手を止めてはならない")


if __name__ == "__main__":
    unittest.main()
