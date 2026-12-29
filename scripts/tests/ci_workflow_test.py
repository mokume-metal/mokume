#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""`.github/workflows/ci.yml` の必須の集約の形と、段の振り分けの検査 (#2589・#2662・#2612)。

release の検査 (`make test-release`) は ci.yml に置かない。merge queue の必須だった頃は
group ごとに約 12 分のホストの macOS を使い、queue の律速の 63% を占めた。いまは版を出す
前の `release.yml` の `release-check` が、版にする SHA そのものを検査する (形の固定は
release_workflow_test.py)。ここで固定するのは次の 2 つ:

  1. ci.yml に test-release が戻っていない — 戻すと、PR か merge_group で macOS の枠を
     また取り合う (2026-10-13 は PR の ci-check が走り出すまで約 1 時間待った)
  2. ci-gate (scripts/ci-gate.sh) が通すのは needs の success と、merge_group の run の skipped だけで、
     知らない値も赤にする (枠が取れない回の abandoned を通していた・#4352)。pull_request の run の
     skipped も素通しにせず赤にする (#2690 の穴)。同じ head SHA の検査の結論を待って読む形
     (#2690) には戻さない — 本文を編集するたびに待つ ci-gate が重なって runner の枠を削った
     (#2718)。gh は PATH の先の代役で、呼ばれたら記録して落ちる (API を 1 度も呼ばない)。
     stall-watch.sh が PR の rollup から名前で引く前提として、ci-check・ci-static という job 名は
     ほかのワークフローに無い

**段の振り分け (#2612)。** CI は `make ci-check` の段を、macOS の ci-check と ubuntu の ci-static に
分けて走らせる (どちらも `make ci-check` を呼び、`CI_CHECK_HOST` で自分の段を選ぶ)。手元の
`make ci-check` は全段のままなので、2 つが合わせて全段にちょうど一致しないと、手元と CI が黙って
食い違う (ADR-0001 原則 8)。ここで固定するのは次の 4 つ:

  3. PR と merge_group のそれぞれで、2 つのジョブの段を合わせると手元の並び (merge_group は
     ci-check が CI_CHECK_SKIP で外す段を除く) にちょうど一致する — 抜けも二重も無い
  4. ビルドの成果物を要する段 (build・test・examples・shaders・params・api・reference) は
     ubuntu へ出ず、合流後の木に当てる 5 段は merge_group の macOS に居る。hooks-test も
     macOS に居る — 検査がスクリプトを /bin/bash (3.2) で起こすことの保証 (#702)
  5. ci-static は ubuntu で走り、ci-check と同じく `if:` を持たずにどの起動でも走って、ci-gate が
     両方を待つ
  6. 段を走らせるジョブは `make ci-check` を呼ぶだけで (段の並びを ci.yml に持たない)、
     `CI_CHECK_HOST` の綴りを誤ると全段や 0 段に落ちずに make が止まる

あわせて ci-static の足回りを 2 つ固定する:

  7. 道具は照合値の無いものを 1 つも入れない (ToolPinsTest の冒頭)
  8. ubuntu へ出したシェルの段のスクリプトには、macOS の hooks-test に `/bin/bash` で起こす
     検査がある (StaticShellStepsTest の冒頭)

段の集合は Makefile を正本にして、**ci-check のレシピをそのまま走らせて**読む。レシピは
`bash scripts/ci-check.sh <段…>` なので、PATH の先に置いた代役の `bash` が受け取った引数を
書き出して抜ける (駆動役も段も走らない)。各ジョブの `CI_CHECK_HOST` と `CI_CHECK_SKIP` は
ci.yml から読む。並びの写しをここに持たない。

**作法の検査は ci.yml に居ない (#2611・#2669)。** タイトル・マージ判定・絵は pr-gate.yml の
必須チェック pr-gate が持つ。ここで固定するのは次の 3 つ:

  9. ci.yml は作法のためのイベント (labeled・unlabeled・pull_request_review) でも、本文・タイトル・
     base の編集 (edited) でも起きない (#2718)。edited を戻すと、編集のたびに段を走らせない run と
     その ci-gate が立つ
  10. 段を走らせる 2 つのジョブは `if:` を持たず、opened / synchronize / reopened・merge_group の
      どれでも走る
  11. ci-gate はコードの検査だけを待ち、ペイロードの可変な欄 (title / body / labels) を読む
      ジョブが ci.yml に無い — 戻すと、直す前の run の赤い ci-gate が同じコミットに残る (#2134)

ワークフローの読み手 (split / needs / condition) は render_workflow_test.py のものを使う
(写しを持たない)。実行は make hooks-test (CI もこれを呼ぶ)。
"""

import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import render_workflow_test as workflow

REPO = Path(__file__).resolve().parents[2]
CI = REPO / ".github" / "workflows" / "ci.yml"
MAKE = shutil.which("make")

# 組み上げの成果物を要する段。ubuntu (Swift も Metal も無い) では走らない
NEEDS_BUILD = {"build", "test", "examples", "shaders", "params", "api", "reference"}
# merge_group の合流後の木に当てる段 (#2612 完了条件 5)。render が見ない検査で、合流して初めて
# 赤になる組み合わせを拾うのは merge queue の役目である (ci.yml の ci-check のコメント)
AFTER_MERGE = {"examples", "shaders", "params", "api", "reference"}

# 代役の bash。レシピの `bash scripts/ci-check.sh <段…>` を受け、引数を 1 行ずつ出す
STUB_BASH = '#!/bin/sh\nfor a in "$@"; do printf \'%s\\n\' "$a"; done\n'

# 外の make と CI のジョブから継ぐ指定。hooks-test は CI の ci-check の中で走り、そこでは
# CI_CHECK_HOST が macos で、merge_group では CI_CHECK_SKIP が `build test` で立っている
INHERITED = ("MAKEFLAGS", "MFLAGS", "MAKELEVEL", "MAKEOVERRIDES", "CI_CHECK_SKIP", "CI_CHECK_HOST")


def run_ci_check(host: str, skip: str) -> subprocess.CompletedProcess:
    """`make ci-check CI_CHECK_HOST=<host> CI_CHECK_SKIP=<skip>` を、代役の bash の下で走らせる。"""
    with tempfile.TemporaryDirectory() as tmp:
        stub = Path(tmp) / "bash"
        stub.write_text(STUB_BASH)
        stub.chmod(0o755)
        env = {k: v for k, v in os.environ.items() if k not in INHERITED}
        env["PATH"] = f"{tmp}{os.pathsep}{env.get('PATH', '')}"
        return subprocess.run(
            [MAKE, "--no-print-directory", "-s", "ci-check",
             f"CI_CHECK_HOST={host}", f"CI_CHECK_SKIP={skip}"],
            cwd=REPO, env=env, capture_output=True, text=True, timeout=60,
        )


def planned_steps(host: str, skip: str) -> list[str]:
    """`make ci-check` が CI_CHECK_HOST=<host>・CI_CHECK_SKIP=<skip> で駆動役へ渡す段の並び。"""
    result = run_ci_check(host, skip)
    if result.returncode != 0:
        raise AssertionError(f"make ci-check (CI_CHECK_HOST={host!r}) が落ちた: {result.stderr}")
    lines = result.stdout.split()
    if not lines or lines[0] != "scripts/ci-check.sh":
        raise AssertionError(
            f"make ci-check が駆動役 (scripts/ci-check.sh) を呼んでいない: {result.stdout!r}"
        )
    return lines[1:]


def host_of(body: str) -> str:
    """ジョブが make ci-check へ渡す CI_CHECK_HOST。無ければ空 (= 全段)。"""
    m = re.search(r"(?m)^\s+CI_CHECK_HOST: (\S+)\s*$", body)
    return m.group(1) if m else ""


def skip_of(body: str, event: str) -> str:
    """ジョブがその event で make ci-check へ渡す CI_CHECK_SKIP。無ければ空。"""
    m = re.search(r"(?m)^\s+CI_CHECK_SKIP: (.+?)\s*$", body)
    if not m:
        return ""
    q = re.fullmatch(
        r"\$\{\{ github\.event_name == 'merge_group' && '([^']*)' \|\| '' \}\}", m.group(1)
    )
    if not q:
        raise AssertionError(f"CI_CHECK_SKIP の形を読めない: {m.group(1)}")
    return q.group(1) if event == "merge_group" else ""


class CiWorkflowTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        _, cls.jobs = workflow.split(CI.read_text(encoding="utf-8"))

    def test_test_release_は_ci_yml_に無い(self):
        self.assertNotIn("test-release", self.jobs)
        self.assertNotIn("test-release", workflow.needs(self.jobs["ci-gate"]))
        for name, body in self.jobs.items():
            with self.subTest(job=name):
                self.assertNotIn("make test-release", body)

    def test_ci_gate_は判定を_ci_gate_sh_に任せ_API_を読まない(self):
        gate = self.jobs["ci-gate"]
        self.assertRegex(gate, r"(?m)^        run: bash scripts/ci-gate\.sh\s*$")
        self.assertRegex(gate, r"(?m)^          RESULTS: \$\{\{ toJSON\(needs\) \}\}\s*$")
        self.assertRegex(gate, r"(?m)^          EVENT_NAME: \$\{\{ github\.event_name \}\}\s*$")
        self.assertRegex(gate, r"(?m)^          sparse-checkout: scripts/ci-gate\.sh\s*$")
        # 同じ SHA の検査の結論を待って読む形 (#2690) は外した (#2718)。token を渡すと戻せてしまう
        self.assertNotIn("GH_TOKEN", gate)

    def test_段を走らせる_job_の名前はほかのワークフローに無い(self):
        # scripts/stall-watch.sh (gate_state・normalize_checks) は PR の rollup から、名前だけで ci-check・
        # ci-static の最新を選ぶ。job に name: があると rollup の名前が job のキーとずれ、同じ名前の job が
        # ほかのワークフローにあると、その結論が masked などの判定に混ざる
        names = workflow.needs(self.jobs["ci-gate"])
        for name in names:
            with self.subTest(job=name):
                self.assertNotRegex(self.jobs[name], r"(?m)^    name:")
        for path in sorted(CI.parent.glob("*.yml")):
            if path == CI:
                continue
            _, jobs = workflow.split(path.read_text(encoding="utf-8"))
            with self.subTest(workflow=path.name):
                self.assertEqual(set(jobs) & names, set())
                for body in jobs.values():
                    m = re.search(r"(?m)^    name: *['\"]?([^'\"\n]+?)['\"]?\s*$", body)
                    self.assertNotIn(m.group(1) if m else None, names)

    def test_ci_static_は_ubuntu_で_make_ci_check_を呼ぶだけ(self):
        body = self.jobs["ci-static"]
        self.assertRegex(body, r"(?m)^    runs-on: ubuntu-")
        self.assertEqual(re.findall(r"make [a-z-]+", body), ["make ci-check"])
        self.assertEqual(host_of(body), "ubuntu")

    def test_ci_check_は_macOS_で_make_ci_check_を呼ぶだけ(self):
        body = self.jobs["ci-check"]
        self.assertRegex(body, r"(?m)^    runs-on: macos-")
        self.assertEqual(re.findall(r"make [a-z-]+", body), ["make ci-check"])
        self.assertEqual(host_of(body), "macos")

    def test_段を走らせる_2_つのジョブはどの起動でも走る(self):
        # if: で起動を選ぶと、選ばなかった event の run では skipped になる。pull_request の run では
        # ci-gate.sh がそれを赤にする (#2690 の穴を開けない) ので、選ぶ理由の無い if: を置かない。
        # 片方だけが走らない event があると、その event の段が抜ける
        for name in ("ci-check", "ci-static"):
            with self.subTest(job=name):
                self.assertEqual(workflow.condition(self.jobs[name]), "")

    def test_ci_gate_は段を走らせる_2_つのジョブを待つ(self):
        self.assertTrue({"ci-check", "ci-static"} <= workflow.needs(self.jobs["ci-gate"]))

    # --- 作法の検査も本文の編集も ci.yml を起こさない (#2669・#2718) -----------

    def test_作法と本文の編集のためのイベントでは起きない(self):
        top, _ = workflow.split(CI.read_text(encoding="utf-8"))
        triggers = set(re.findall(r"^  ([a-z_]+):", top["on"], re.M))
        self.assertEqual(triggers, {"pull_request", "merge_group"})
        types = re.search(r"(?m)^    types: \[(.*)\]\s*$", top["on"]).group(1)
        # edited を戻すと、本文・タイトルを直すたびに段を走らせない run と ci-gate が立つ (#2718)
        self.assertEqual({s.strip() for s in types.split(",")}, {"opened", "synchronize", "reopened"})

    def test_ci_gate_はコードの検査だけを待つ(self):
        self.assertEqual(workflow.needs(self.jobs["ci-gate"]), {"ci-check", "ci-static"})
        for gone in ("pr-title", "review-gate", "drawing-evidence"):
            self.assertNotIn(gone, self.jobs)

    def test_ペイロードの可変な欄を読むジョブが無い(self):
        text = CI.read_text(encoding="utf-8")
        body = "\n".join(ln for ln in text.splitlines() if not ln.lstrip().startswith("#"))
        for field in ("title", "body", "labels"):
            self.assertNotIn(f"github.event.pull_request.{field}", body, field)


GATE = REPO / "scripts" / "ci-gate.sh"

# gh の代役。呼ばれたら引数を $GH_CALLS に書いて落ちる。ci-gate.sh は API を 1 度も呼ばない —
# 同じ head SHA の検査の結論を待って読む形 (#2690) は外した (#2718)
FAKE_GH = """#!/bin/bash
printf '%s\\n' "$*" >> "$GH_CALLS"
echo "ci-gate.sh は gh を呼ばない (#2718): $*" >&2
exit 2
"""

RAN = {"ci-check": {"result": "success"}, "ci-static": {"result": "success"}}


def needs_json(results: dict) -> str:
    """toJSON(needs) の形。Actions は 2 空白で字下げし、`"result": "..."` と書く。"""
    return json.dumps(
        {k: {"result": v["result"], "outputs": {}} for k, v in results.items()}, indent=2
    )


class CiGateScriptTest(unittest.TestCase):
    """scripts/ci-gate.sh の判定 (#2690・#2718)。"""

    def run_gate(self, results: dict, *, event="pull_request", env_extra=None):
        """(returncode, 出力, gh の呼び出し) を返す。"""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            gh = tmp / "bin" / "gh"
            gh.parent.mkdir()
            gh.write_text(FAKE_GH)
            gh.chmod(0o755)
            calls = tmp / "calls"
            calls.write_text("")
            env = {
                "PATH": f"{gh.parent}{os.pathsep}{os.environ.get('PATH', '')}",
                "RESULTS": needs_json(results),
                "EVENT_NAME": event,
                "GH_CALLS": str(calls),
                **(env_extra or {}),
            }
            env = {k: v for k, v in env.items() if v is not None}
            proc = subprocess.run(
                ["/bin/bash", str(GATE)], env=env, capture_output=True, text=True, timeout=30
            )
            return proc.returncode, proc.stdout + proc.stderr, calls.read_text().splitlines()

    def test_検査が走った_run_は_needs_の結論を返す(self):
        for results, want in (
            (RAN, 0),
            ({"ci-check": {"result": "failure"}, "ci-static": {"result": "success"}}, 1),
            ({"ci-check": {"result": "success"}, "ci-static": {"result": "cancelled"}}, 1),
        ):
            for event in ("pull_request", "merge_group"):
                with self.subTest(results=results, event=event):
                    code, out, calls = self.run_gate(results, event=event)
                    self.assertEqual(code, want, out)
                    self.assertEqual(calls, [])

    def test_success_でも_skipped_でもない結末は_知らない値も赤にする(self):
        """枠が取れず ci-check が 1 度も走らない回の needs は abandoned で、failure・cancelled だけを
        赤にする形はそれを緑で通した (#4352)。通す値の側を並べ、知らない値は閉じる側に倒す。"""
        for result in ("abandoned", "neutral", "", None):
            for event in ("pull_request", "merge_group"):
                with self.subTest(result=result, event=event):
                    results = {"ci-check": {"result": result}, "ci-static": {"result": "success"}}
                    code, out, calls = self.run_gate(results, event=event)
                    self.assertEqual(code, 1, out)
                    self.assertIn("ci-check: ", out)
                    self.assertNotIn("ci-static: ", out)
                    self.assertEqual(calls, [])

    def test_赤の文面は_落ちたのか走らなかったのかを分ける(self):
        def message(result, event="pull_request"):
            _, out, _ = self.run_gate({**RAN, "ci-check": {"result": result}}, event=event)
            return next(line for line in out.splitlines() if line.startswith("ci-check: "))

        self.assertIn("落ちた", message("failure"))
        self.assertIn("切れた", message("cancelled"))
        abandoned = message("abandoned")
        self.assertIn("走らなかった", abandoned)
        self.assertIn("gh run rerun", abandoned)
        # queue の run は、打ち直しても PR が queue に戻らない
        self.assertIn("queue に入れ直す", message("abandoned", "merge_group"))
        self.assertNotIn("gh run rerun", message("abandoned", "merge_group"))
        self.assertNotIn("落ちた", abandoned)
        # 知らない値は、原因を決めつけずに値をそのまま名乗る
        self.assertIn("`neutral`", message("neutral"))

    def test_needs_の形が読めなければ赤(self):
        # 段が 1 つも無い・JSON でないものを、「落ちた段が無い」と読まない
        for results in ("{}", "null", "[]", "壊れた"):
            for event in ("pull_request", "merge_group"):
                with self.subTest(results=results, event=event):
                    code, out, _ = self.run_gate(RAN, event=event, env_extra={"RESULTS": results})
                    self.assertNotEqual(code, 0, out)

    def test_merge_group_の_skipped_は通す(self):
        code, out, _ = self.run_gate({**RAN, "ci-static": {"result": "skipped"}}, event="merge_group")
        self.assertEqual(code, 0, out)

    def test_pull_request_の_run_で_skipped_の段は赤(self):
        """#2690 の穴を開け直さない。ci.yml は本文・タイトルの編集で起きず (#2718)、段を走らせる
        2 つは if: を持たないので、pull_request の run では必ず走る。skipped が来たら、通すと検査して
        いない run の緑の ci-gate が必須を満たす。同じ SHA の結論を読みに行かずに、その場で赤にする。"""
        for results in (
            {"ci-check": {"result": "skipped"}, "ci-static": {"result": "skipped"}},
            # 境界: 片方だけが skipped でも、もう片方の緑で通さない
            {"ci-check": {"result": "success"}, "ci-static": {"result": "skipped"}},
        ):
            with self.subTest(results=results):
                code, out, calls = self.run_gate(results)
                self.assertEqual(code, 1, out)
                skipped = [k for k, v in results.items() if v["result"] == "skipped"]
                for name in skipped:
                    self.assertIn(f"{name}: この run では skipped", out)
                self.assertEqual(calls, [], "同じ SHA の結論を読みに行っている (待ちが戻った・#2718)")

    def test_event_が無いか知らなければ赤(self):
        # 開く側に倒れると、ci.yml の渡し忘れひとつで素通しに戻る
        for event in (None, "push"):
            with self.subTest(event=event):
                code, out, calls = self.run_gate(RAN, env_extra={"EVENT_NAME": event})
                self.assertEqual(code, 1, out)
                self.assertEqual(calls, [])


@unittest.skipUnless(MAKE, "make が PATH に無い")
class StepPartitionTest(unittest.TestCase):
    """手元の全段を、CI の 2 つのジョブが抜けも二重も無く分け持つ (#2612)。"""

    @classmethod
    def setUpClass(cls):
        _, jobs = workflow.split(CI.read_text(encoding="utf-8"))
        macos, static = jobs["ci-check"], jobs["ci-static"]
        # merge_group で外す段は ci-check の CI_CHECK_SKIP が決める (#1985)
        cls.events = {event: skip_of(macos, event) for event in ("pull_request", "merge_group")}
        cls.local = planned_steps("", "")
        cls.plans = {
            event: (
                planned_steps(host_of(macos), skip_of(macos, event)),
                planned_steps(host_of(static), skip_of(static, event)),
            )
            for event in cls.events
        }

    def test_手元の_ci_check_は全段を走らせる(self):
        # 段名の正本は Makefile。ここでは並びに重複が無く、ビルドを要する段を含むことだけを見る
        self.assertEqual(len(self.local), len(set(self.local)), self.local)
        self.assertTrue(NEEDS_BUILD <= set(self.local), self.local)

    def test_2_つのジョブを合わせると手元の並びにちょうど一致する(self):
        for event, skip in self.events.items():
            with self.subTest(event=event):
                macos, static = self.plans[event]
                expected = [s for s in self.local if s not in skip.split()]
                self.assertEqual(sorted(set(macos) & set(static)), [], f"{event}: 二重に走る段")
                missing = [s for s in expected if s not in macos and s not in static]
                self.assertEqual(missing, [], f"{event}: どちらのジョブでも走らない段")
                extra = [s for s in macos + static if s not in expected]
                self.assertEqual(extra, [], f"{event}: 手元の並びに無い段")
                # 並びの順も崩さない (落ちたらそこで止まる並びの意味は Makefile が持つ)
                self.assertEqual(macos, [s for s in expected if s in macos])
                self.assertEqual(static, [s for s in expected if s in static])

    def test_ビルドを要する段は_ubuntu_へ出ない(self):
        for event in self.events:
            with self.subTest(event=event):
                _, static = self.plans[event]
                self.assertEqual(sorted(NEEDS_BUILD & set(static)), [])

    def test_合流後の木に当てる段は_merge_group_の_macOS_に居る(self):
        macos, _ = self.plans["merge_group"]
        self.assertEqual(sorted(AFTER_MERGE - set(macos)), [])

    def test_hooks_test_は_macOS_に居る(self):
        # 検査がスクリプトを /bin/bash (3.2) で起こすことの保証 (#702) は macOS でしか成り立たない
        for event in self.events:
            with self.subTest(event=event):
                macos, _ = self.plans[event]
                self.assertIn("hooks-test", macos)

    def test_merge_group_で外すのは_build_と_test_だけ(self):
        # 外す段が増えると、合流後の木で誰も走らせない段が黙って生まれる
        self.assertEqual(sorted(self.events["merge_group"].split()), ["build", "test"])

    def test_CI_CHECK_HOST_の綴りを誤ると止まる(self):
        # 全段や 0 段へ黙って落ちると、そのジョブの段が抜けるか二重になる
        result = run_ci_check("linux", "")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("CI_CHECK_HOST", result.stderr)
        self.assertNotIn("scripts/ci-check.sh", result.stdout)


def requirements(path: Path) -> tuple[list[str], dict[str, list[str]]]:
    """requirements の (指定の行, 名前==版 → 照合値の並び)。継続行 (`\\`) は 1 つに畳む。"""
    text = re.sub(r"\\\n", " ", path.read_text(encoding="utf-8"))
    options, pins = [], {}
    for line in text.splitlines():
        line = line.split(" #", 1)[0].strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("--"):
            options.append(" ".join(line.split()))
            continue
        name = line.split()[0]
        pins[name] = re.findall(r"--hash=sha256:([0-9a-f]{64})", line)
    return options, pins


class ToolPinsTest(unittest.TestCase):
    """ci-static は照合値の無いものを 1 つも入れない (#2612)。

    `--require-hashes` は build 依存に効かない。sdist を組むと、組む道具 (build-system の
    requires) が版も照合値も無しに隔離環境へ入る。だからホイールだけを許し (`--only-binary
    :all:`)、合うホイールの無い reuse だけを例外にして、組む道具は照合値つきで先に入れて
    `--no-build-isolation` で使わせる。
    """

    TOOLS = REPO / "scripts" / "ci-tools.txt"
    BUILD = REPO / "scripts" / "ci-tools-build.txt"

    @classmethod
    def setUpClass(cls):
        _, jobs = workflow.split(CI.read_text(encoding="utf-8"))
        cls.installs = re.findall(r"(?m)^\s+(\S*pip\"? install .+)$", jobs["ci-static"])

    def test_全部の版に照合値がある(self):
        for path in (self.TOOLS, self.BUILD):
            options, pins = requirements(path)
            with self.subTest(file=path.name):
                self.assertTrue(pins)
                for name, hashes in pins.items():
                    self.assertRegex(name, r"^[A-Za-z0-9._-]+==\S+$", "版を == で固定する")
                    self.assertTrue(hashes, f"{name} に照合値が無い")
                self.assertIn("--require-hashes", options)
                self.assertIn("--only-binary :all:", options)

    def test_sdist_から組むのは_reuse_だけ(self):
        tools, _ = requirements(self.TOOLS)
        self.assertEqual([o for o in tools if o.startswith("--no-binary")], ["--no-binary reuse"])
        build, _ = requirements(self.BUILD)
        self.assertEqual([o for o in build if o.startswith("--no-binary")], [])

    def test_ci_static_は組む道具を先に入れ_隔離せずに組む(self):
        self.assertEqual(len(self.installs), 2, self.installs)
        first, second = self.installs
        self.assertIn("-r scripts/ci-tools-build.txt", first)
        self.assertIn("-r scripts/ci-tools.txt", second)
        self.assertIn("--no-build-isolation", second)
        for line in self.installs:
            self.assertIn("--require-hashes", line)


class ToolsCacheTest(unittest.TestCase):
    """道具の cache は ci-static と、main で温める warm-tools-cache.yml で同じ path・key を使う (#3885)。

    片方だけ鍵がずれると、main の cache を ci-static が当てられず、PR の初回と merge queue の run が
    また GitHub Releases から取りに行く (外れても落ちないので、ずれは黙って効かなくなる)。
    """

    WARM = REPO / ".github" / "workflows" / "warm-tools-cache.yml"
    SCRIPT = REPO / "scripts" / "check-workflows.sh"

    @staticmethod
    def cache_step(body):
        """cache の step の (path, key)。step が 1 つだけであることも見る。"""
        found = re.findall(
            r"uses: actions/cache@\S+\s+with:\s+path: (.+)\s+key: (.+)", body
        )
        assert len(found) == 1, found
        return found[0][0].strip(), found[0][1].strip()

    @classmethod
    def setUpClass(cls):
        _, jobs = workflow.split(CI.read_text(encoding="utf-8"))
        cls.static = jobs["ci-static"]
        _, warm = workflow.split(cls.WARM.read_text(encoding="utf-8"))
        cls.warm = warm["warm"]

    def test_2_つの_cache_の_path_と_key_が同じ文字列(self):
        self.assertEqual(self.cache_step(self.static), self.cache_step(self.warm))

    def test_path_は_check_workflows_の_TOOLS_DIR(self):
        path, _ = self.cache_step(self.static)
        m = re.search(r'(?m)^TOOLS_DIR="([^"]+)"', self.SCRIPT.read_text(encoding="utf-8"))
        self.assertEqual(path, m.group(1))

    def test_key_は_check_workflows_を_hashFiles_する(self):
        for body in (self.static, self.warm):
            _, key = self.cache_step(body)
            self.assertIn("hashFiles('scripts/check-workflows.sh')", key)

    def test_ci_static_の_cache_は_checkout_の後で_make_ci_check_の前(self):
        order = [self.static.index(s) for s in ("actions/checkout", "actions/cache", "make ci-check")]
        self.assertEqual(order, sorted(order))

    def test_cache_を温めるワークフローは_main_への_push_で走り_権限と_token_を持たない(self):
        text = self.WARM.read_text(encoding="utf-8")
        self.assertRegex(text, r"(?m)^  push:\n    branches: \[main\]$")
        self.assertRegex(text, r"(?m)^permissions:\n  contents: read$")
        self.assertNotRegex(re.sub(r"(?m)^\s*#.*$", "", text), r"GH_TOKEN|GITHUB_TOKEN|secrets\.")

    def test_ci_yml_は_push_で走らせない(self):
        top, _ = workflow.split(CI.read_text(encoding="utf-8"))
        self.assertNotRegex(top["on"], r"(?m)^  push:")


@unittest.skipUnless(MAKE, "make が PATH に無い")
class StaticShellStepsTest(unittest.TestCase):
    """ubuntu へ出したシェルの段は、macOS の hooks-test が `/bin/bash` で起こす (#2612・#702)。

    CI ではこれらの段が ubuntu の bash 5 と GNU の道具で走る。手元とエージェントが走らせる
    `/bin/bash` (3.2) と BSD の道具での動きは、macOS に残る hooks-test の検査だけが持つ。
    段のレシピが起こす `scripts/*.sh` ごとに、そのスクリプトを名指しし `/bin/bash` を起こす
    検査が scripts/tests に在ることを見る (Makefile の CI_STATIC_STEPS の注釈の約束)。
    """

    def test_ubuntu_のシェルの段には_bin_bash_の検査がある(self):
        static = planned_steps("ubuntu", "")
        env = {k: v for k, v in os.environ.items() if k not in INHERITED}
        tests = {
            p.name: p.read_text(encoding="utf-8")
            for p in (REPO / "scripts" / "tests").glob("*_test.py")
        }
        scripts = set()
        for step in static:
            recipe = subprocess.run(
                [MAKE, "--no-print-directory", "-n", step],
                cwd=REPO, env=env, capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(recipe.returncode, 0, recipe.stderr)
            scripts |= set(re.findall(r"scripts/([\w.-]+\.sh)\b", recipe.stdout))
        self.assertTrue(scripts, "ubuntu の段にシェルのスクリプトが 1 つも無い (読み方が壊れている)")
        uncovered = sorted(
            s for s in scripts
            if not any(s in text and '"/bin/bash"' in text for text in tests.values())
        )
        self.assertEqual(uncovered, [], "ubuntu へ出したのに /bin/bash で起こす検査の無いスクリプト")


if __name__ == "__main__":
    unittest.main()
