#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""`.github/workflows/release.yml` の、版を出す前の関門の形の検査 (#2662)。

release でだけ出る赤は merge の前には止めない (merge queue から外した)。代わりに、版は
**下限 OS の release の検査 (`release-check`) と、並走する debug の全探索
(`geometry-exploration`・#3342) がどちらも緑の SHA にだけ**打つ。ここで固定するのは:

  1. release は release-check と geometry-exploration を needs に持ち、自分の `if:` を持たない —
     needs の暗黙の success() で、どちらかが赤・切れた・走らなかった回には版を出さない。release に
     `always()` などを書くと、赤のまま版が出る。release-check に `continue-on-error` を足しても
     同じ (赤が success に化ける)
  2. release-check は macos-26 (ADR-0009 の下限) で `make test-release` を走らせ、
     出すものが無い日も走る (版の判定より前に置く) — ホストの日次の検査を兼ねる。
     起動の可否 (release:now の PR だけ) は release-check の `if:` が持ち、geometry-exploration も
     同じ式を持つ (食い違うと、片方だけ走った回が skipped になり、版が出ないまま気付かれない)
  3. タグは release-check と geometry-exploration が検査した SHA に打ち、版にする HEAD と
     食い違えば打たない
  4. `issues: write` を持つのは起票のジョブ (release-check-report・release-publish-report) だけ。
     release-check-report は、どちらかの job が緑でも skipped でもないときだけ走る (枠が取れない
     回は `abandoned` で、`failure` と `cancelled` だけを拾う形は黙って抜けた・#4352)。`if:` は
     状態の関数を持つ — 無ければ暗黙の success() で、赤の回に skipped になる
  5. 版を出す run は release ジョブの concurrency で 1 本ずつ並ぶ (#2666)。日次と release:now が
     重なっても、待った側が先の版のタグを見てから版を決める (checkout と next-version が
     同じジョブの中にある)。走っている版を止めない (`cancel-in-progress: false`)。
     **ワークフロー単位にも release-check にも掛けない** — 保留は group に 1 本で新しい保留が
     古い保留を cancel するので、全 PR の closed で起きる run が待っている release:now を
     cancel する。共有の group に入るのは release-check と geometry-exploration がどちらも緑の run だけ
     (それ以外は run ごと)
  6. Release は下書きで作り、配布ファイルの job (cli・api-surface) が 2 つとも成功した後にだけ
     publish が公開する (#4375)
  7. release 自身が止まった回と、出した版が公開まで届かなかった回は、release-publish-report が
     起票する (#4353・#4374)。公開まで済んだ回・見送った回・保留を置き換えられた回には起票しない
  8. 打ち直しは、タグや下書きまで進んだ版の続きから進める (#4374)

ワークフローの読み手は render_workflow_test.py のものを使う。実行は make hooks-test。
"""

import json
import os
import re
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

import render_workflow_test as workflow

REPO = Path(__file__).resolve().parents[2]
RELEASE = REPO / ".github" / "workflows" / "release.yml"


class ReleaseWorkflowTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.top, cls.jobs = workflow.split(RELEASE.read_text(encoding="utf-8"))

    def test_release_は_release_check_の緑を待ち_自分の_if_を持たない(self):
        release = self.jobs["release"]
        self.assertEqual(workflow.needs(release), {"release-check", "geometry-exploration"})
        self.assertEqual(workflow.condition(release), "")

    def test_release_check_は下限_OS_で_make_test_release_を走らせる(self):
        check = self.jobs["release-check"]
        self.assertRegex(check, r"(?m)^    runs-on: macos-26\s*$")
        self.assertIn("make test-release", check)
        self.assertEqual(workflow.needs(check), set())
        # 版の判定 (release.py) より前に置く — 出すものが無い日も走る
        self.assertNotIn("release.py", check)

    def test_専用機の定期debugも全探索を維持する(self):
        _, jobs = workflow.split((REPO / ".github/workflows/render.yml").read_text(encoding="utf-8"))
        self.assertRegex(jobs["scheduled-debug"], r'(?m)^      MOKUME_GEOMETRY_EXPLORATION: "1"$')
        for job in ("render", "render-pr"):
            self.assertNotIn("MOKUME_GEOMETRY_EXPLORATION", jobs[job])

    def test_debug_全探索は_release_check_と並走する別_job_で走る(self):
        # 同じ job の中に直列で足すと、release のビルドの伸びとあわせて timeout で切れた (#3342)
        check = self.jobs["release-check"]
        exploration = self.jobs["geometry-exploration"]
        self.assertNotIn("make test-geometry-exploration", check)
        self.assertIn("make test-geometry-exploration", exploration)
        self.assertRegex(exploration, r"(?m)^    runs-on: macos-26\s*$")
        # 並走する — release-check を待たない (待つと直列に戻る)
        self.assertEqual(workflow.needs(exploration), set())
        self.assertEqual(workflow.needs(check), set())
        # 同じ run の中で走るので、起動の可否は同じ式でなければならない
        self.assertEqual(workflow.condition(exploration), workflow.condition(check))
        self.assertNotIn("continue-on-error", exploration)

    def test_各_job_の_timeout_は実測の余裕を持つ(self):
        # release-check は #3342 で 60。11-04 に 60 分で切れて 90 でつなぎ (#3743)、検査のターゲットの
        # WMO を外して (約 33 分) 60 へ戻した (#3750)。11-23 にまた 60 分で切れて 90 でつなぎ (#4171)、
        # ファイルをまとめて組む旗を足して 60 へ戻した (#4172)。全探索は debug のビルドを含め 8〜16 分 → 30。
        # 黙って下げて切れる回を作らない・黙って上げて症状だけ隠さない — 数字を変えるなら
        # 根拠 (release.yml の注釈) と一緒に変える
        def minutes(job):
            m = re.search(r"(?m)^    timeout-minutes:\s*(\d+)\s*$", self.jobs[job])
            self.assertIsNotNone(m, job)
            return int(m.group(1))

        self.assertEqual(minutes("release-check"), 60)
        self.assertEqual(minutes("geometry-exploration"), 30)

    def test_release_check_だけが検査のターゲットの_WMO_を外す(self):
        # 外さないと MokumeCoreTests の WMO の 1 本で 60 分に収まらない (#3743・#3750)。他の経路で
        # 立てると、Swift 6.4 の既定のビルド系 (swiftbuild) で組めなくなる (#2596・Package.swift の mokumeTests)
        flag = r'(?m)^          MOKUME_TESTS_WITHOUT_WMO: "1"$'
        self.assertRegex(self.jobs["release-check"], flag)
        self.assertNotIn("MOKUME_TESTS_WITHOUT_WMO", self.jobs["geometry-exploration"])
        manifest = (REPO / "Package.swift").read_text(encoding="utf-8")
        self.assertIn('Context.environment["MOKUME_TESTS_WITHOUT_WMO"] == "1"', manifest)
        self.assertIn('"-no-whole-module-optimization", "-enable-batch-mode"], .when(configuration: .release)', manifest)

    def test_図形探索は版と同じ_SHAで実行し記録と報告を残す(self):
        check = self.jobs["release-check"]
        exploration = self.jobs["geometry-exploration"]
        for name in ("test-results-release-swift-testing.xml", "geometry-release.md"):
            self.assertIn(name, check)
        for name in ("test-results-geometry-swift-testing.xml", "test-log-geometry.txt", "geometry-debug.md"):
            self.assertIn(name, exploration)
            self.assertNotIn(name, check)
        summary = exploration[exploration.index("- name: 全探索の記録をまとめる"):exploration.index("- uses: actions/upload-artifact")]
        self.assertIn("if: always()", summary)
        self.assertIn("--configuration debug --summary .build/geometry-debug.md", summary)
        check_summary = check[check.index("- name: 全探索の記録をまとめる"):check.index("- uses: actions/upload-artifact")]
        self.assertIn("if: always()", check_summary)
        self.assertIn("--configuration release --summary .build/geometry-release.md", check_summary)
        # 記録は赤の回にも上げる (落ちた回の起票が読む)
        for job in (check, exploration):
            self.assertRegex(job, r"(?m)^        if: always\(\)\s*$")
        self.assertIn("name: geometry-exploration-record", exploration)
        # 固定名の artifact は、失敗した job だけの再実行で前の attempt と衝突しないよう overwrite する
        for job, name in ((check, "release-check-record"), (exploration, "geometry-exploration-record")):
            self.assertRegex(job, rf"(?m)^          name: {name}\n          overwrite: true\s*$")
        report = self.jobs["release-check-report"]
        self.assertIn("name: geometry-exploration-record", report)
        self.assertIn("test-results-geometry-swift-testing.xml", report)
        self.assertIn("geometry-missing.xml", report)
        self.assertIn("GEOMETRY_RESULT: ${{ needs.geometry-exploration.result }}", report)
        makefile = (REPO / "Makefile").read_text()
        self.assertIn("env MOKUME_GEOMETRY_EXPLORATION=1 python3 scripts/gpu-slot.py -- swift test -c release", makefile)
        self.assertIn("env MOKUME_GEOMETRY_EXPLORATION=1 python3 scripts/gpu-slot.py -- swift test --skip-build --sanitize=thread", makefile)
        self.assertIn("scripts/check-geometry-record.py $(GEOMETRY_RECORD)", makefile)
        self.assertIn("scripts/check-geometry-record.py $(TEST_RECORD_RELEASE)", makefile)

    def test_release_check_の赤を緑に化かさない(self):
        # continue-on-error があると、検査が赤でも release-check が success になり、版が出る
        self.assertNotIn("continue-on-error", self.jobs["release-check"])

    def test_release_check_は_release_now_の_PR_のときだけ_PR_の契機で走る(self):
        cond = workflow.condition(self.jobs["release-check"])
        self.assertIn("github.event_name != 'pull_request'", cond)
        self.assertIn("github.event.pull_request.merged", cond)
        self.assertIn("'release:now'", cond)

    def test_タグは検査した_SHA_に打ち_食い違えば打たない(self):
        release = self.jobs["release"]
        self.assertIn("CHECKED_SHA: ${{ needs.release-check.outputs.sha }}", release)
        self.assertIn("GEOMETRY_SHA: ${{ needs.geometry-exploration.outputs.sha }}", release)
        self.assertIn('git tag "$VERSION" "$CHECKED_SHA"', release)
        self.assertRegex(release, r'"\$head" != "\$CHECKED_SHA"')
        # 別 job の checkout が別の SHA を取った回 (間に main が進んだ) も打たない
        self.assertRegex(release, r'"\$head" != "\$GEOMETRY_SHA"')
        self.assertIn("sha: ${{ steps.sha.outputs.sha }}", self.jobs["release-check"])
        self.assertIn("sha: ${{ steps.sha.outputs.sha }}", self.jobs["geometry-exploration"])

    def test_issues_write_は起票のジョブだけが持つ(self):
        holders = {name for name, body in self.jobs.items() if re.search(r"issues:\s*write", body)}
        self.assertEqual(holders, {"release-check-report", "release-publish-report"})

    def test_起票は緑でも_skipped_でもない回だけ走る(self):
        report = self.jobs["release-check-report"]
        self.assertEqual(workflow.needs(report), {"release-check", "geometry-exploration"})
        cond = workflow.condition(report)
        self.assertTrue(cond.startswith("always()"), cond)
        for job in ("release-check", "geometry-exploration"):
            self.assertIn(f"!contains(fromJSON('[\"success\", \"skipped\"]'), needs.{job}.result)", cond)
        self.assertIn("scripts/report-release-check.sh", report)

    def evaluate(self, cond, values):
        """`needs.<job>.<値>` を結末で置き換え、`if:` の式そのものを評価する。"""
        expr = cond
        for name, value in values.items():
            self.assertIn(name, expr)
            expr = expr.replace(name, repr(value))
        expr = re.sub(r"!(?!=)", " not ", expr).replace("&&", " and ").replace("||", " or ")
        scope = {
            "always": lambda: True,
            "fromJSON": json.loads,
            "contains": lambda values, value: value in values,
        }
        return bool(eval(" ".join(expr.split()), {"__builtins__": {}}, scope))  # 式はこのリポジトリのファイル

    def test_公開が止まった起票は_release_が止まったか_出した版が公開まで届かなかった回だけ走る(self):
        report = self.jobs["release-publish-report"]
        self.assertEqual(workflow.needs(report), {"release", "cli", "api-surface", "publish"})
        cond = workflow.condition(report)

        def runs(release, publish, skip="", version="v1.2.0"):
            return self.evaluate(cond, {
                "needs.release.outputs.skip": skip,
                "needs.release.outputs.version": version,
                "needs.release.result": release,
                "needs.publish.result": publish,
            })

        # 版を打つ job 自身が止まった (#4374)。枠が取れない abandoned も拾う
        for bad in ("failure", "abandoned"):
            self.assertTrue(runs(bad, "skipped", version=""), bad)
        # 版を決めた後に切れた (時間の上限・人の cancel)。タグだけが残りうる
        self.assertTrue(runs("cancelled", "skipped"))
        # 配布ファイルが揃わないと publish は skipped になる (#4353)。publish 自身の赤も拾う
        for bad in ("skipped", "failure", "cancelled", "abandoned"):
            self.assertTrue(runs("success", bad), bad)
        # 公開まで済んだ回・見送った回・関門が緑でなく来なかった回・保留を置き換えられた回
        self.assertFalse(runs("success", "success"))
        self.assertFalse(runs("success", "skipped", skip="true"))
        self.assertFalse(runs("skipped", "skipped"))
        self.assertFalse(runs("cancelled", "skipped", version=""))
        # 状態の関数が無いと暗黙の success() が足され、赤の回に走らない
        self.assertTrue(cond.startswith("always()"), cond)

    def test_Release_は下書きで作り_配布ファイルの_2_つの_job_が成功した後にだけ公開する(self):
        """#4375: 先に公開すると、配布ファイルの無い版が最新になり導入手順の URL が 404 になる。"""
        create = [ln for ln in self.jobs["release"].splitlines() if "gh release create" in ln]
        self.assertEqual(len(create), 1)
        self.assertIn(" --draft ", create[0])
        # タグが無いと gh が既定ブランチの先頭へ打つ。検査していない木に版が付く
        self.assertIn(" --verify-tag ", create[0])
        publish = self.jobs["publish"]
        self.assertEqual(workflow.needs(publish), {"release", "cli", "api-surface"})
        # 状態の関数を書くと暗黙の success() が消え、揃わない版を公開する
        self.assertEqual(workflow.condition(publish), "needs.release.outputs.skip != 'true'")
        self.assertNotIn("continue-on-error", publish + self.jobs["cli"] + self.jobs["api-surface"])
        self.assertIn("-F draft=false", publish)
        # 古い下書きを後から公開しても、最新の印が古い版へ戻らない
        self.assertIn("-f make_latest=legacy", publish)
        # 公開する場所はここだけ
        for name, job in self.jobs.items():
            if name != "publish":
                self.assertNotRegex(job, r"draft=false", name)

    def decide(self, next_version, unfinished, attempt=2):
        """「次の版を決める」の step を、release.py の返事を差し替えて走らせる。"""
        m = re.search(r"- name: 次の版を決める\n.*?        run: \|\n(.*?)\n\n", self.jobs["release"], re.DOTALL)
        self.assertIsNotNone(m)
        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp) / "python3"
            fake.write_text(
                "#!/bin/sh\ncase \"$2\" in\n"
                f"  next-version) echo '{next_version[0]}'; exit {next_version[1]} ;;\n"
                f"  unfinished-version) echo '{unfinished[0]}'; exit {unfinished[1]} ;;\n"
                "esac\nexit 99\n"
            )
            fake.chmod(0o755)
            out = Path(tmp) / "output"
            out.write_text("")
            r = subprocess.run(
                ["/bin/bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", textwrap.dedent(m.group(1))],
                env={**os.environ, "PATH": f"{tmp}:{os.environ['PATH']}", "GITHUB_OUTPUT": str(out),
                     "GITHUB_RUN_ATTEMPT": str(attempt)},
                capture_output=True, text=True, check=False,
            )
            return r.returncode, dict(ln.split("=", 1) for ln in out.read_text().splitlines())

    def test_打ち直しは_タグや下書きまで進んだ版の続きから進める(self):
        """#4374: いま押したタグを直前の版と読んで見送ると、Release の無い版が緑のまま残る。"""
        self.assertEqual(self.decide(("v1.2.0", 0), ("", 99)), (0, {"version": "v1.2.0", "state": "new"}))
        for state in ("missing", "draft"):
            self.assertEqual(
                self.decide(("", 2), (f"v1.2.0 {state}", 0)), (0, {"version": "v1.2.0", "state": state})
            )
        self.assertEqual(self.decide(("", 2), ("", 2)), (0, {"skip": "true"}))
        # 同じ木の別の run は、先の run が作っている最中の下書きを横取りしない
        self.assertEqual(self.decide(("", 2), ("v1.2.0 draft", 0), attempt=1), (0, {"skip": "true"}))
        # 読めなかった回を「見送り」に化かさない
        self.assertEqual(self.decide(("", 1), ("", 2)), (1, {}))
        self.assertEqual(self.decide(("", 2), ("", 1)), (1, {}))

    def test_済んだ段は打ち直しで繰り返さない(self):
        release = self.jobs["release"]

        def runs(step, state):
            m = re.search(rf"- name: {step}\n        if: (.+)\n", release)
            self.assertIsNotNone(m, step)
            return self.evaluate(m.group(1), {"steps.version.outputs.state": state})

        for state, notes, tag, create in (
            ("new", True, True, True),
            ("missing", True, False, True),
            ("draft", False, False, False),
            ("", False, False, False),  # 見送った回
        ):
            with self.subTest(state=state):
                self.assertEqual(runs("リリースノートを組む", state), notes)
                self.assertEqual(runs("タグを打つ", state), tag)
                self.assertEqual(runs("Release の下書きを作る", state), create)
        self.assertIn('python3 scripts/release.py notes "$VERSION"', release)

    def test_配布ファイルの_job_は_打ち直せて_上限を持つ(self):
        for name in ("cli", "api-surface"):
            job = self.jobs[name]
            # 途中まで上がって落ちた回の打ち直しが、同名の資産で落ちない
            uploads = [ln for ln in job.splitlines() if "gh release upload" in ln]
            self.assertEqual(len(uploads), 1, name)
            self.assertRegex(uploads[0], r" --clobber$")
            # 起票は両方の終了を待つ。既定の 360 分だと、固まった回の知らせがそこまで遅れる
            self.assertRegex(job, r"(?m)^    timeout-minutes: 30$")

    def test_公開が止まった起票に_版と_4_つの結末を渡す(self):
        report = self.jobs["release-publish-report"]
        self.assertIn("VERSION: ${{ needs.release.outputs.version }}", report)
        for name, job in (("RELEASE", "release"), ("CLI", "cli"), ("API", "api-surface"), ("PUBLISH", "publish")):
            self.assertIn(f"{name}_RESULT: ${{{{ needs.{job}.result }}}}", report)
        self.assertRegex(
            report,
            r'bash scripts/report-release-publish\.sh\s+'
            r'"\$VERSION" "\$RELEASE_RESULT" "\$CLI_RESULT" "\$API_RESULT" "\$PUBLISH_RESULT"',
        )

    def test_版を出すジョブだけが_concurrency_で並び_走っている版を止めない(self):
        release = self.jobs["release"]
        self.assertRegex(release, r"(?m)^    concurrency:\s*$")
        self.assertRegex(release, r"(?m)^      cancel-in-progress: false\s*$")
        # 版を決めるのも、タグを取ってくる checkout も、並んだ後 (同じジョブの中) にある
        self.assertIn("python3 scripts/release.py next-version", release)
        self.assertIn("fetch-depth: 0", release)

    def test_共有の_group_に入るのは_release_check_と全探索が緑の_run_だけ(self):
        # 緑でない run (全 PR の closed で起きる run を含む) が共有の group に入ると、待っている
        # release:now の保留を置き換えて cancel する。skipped のジョブが group に入るかに頼らない
        m = re.search(r"(?m)^      group:\s*(.+?)\s*$", self.jobs["release"])
        self.assertIsNotNone(m)
        self.assertEqual(
            m.group(1),
            "${{ needs.release-check.result == 'success'"
            " && needs.geometry-exploration.result == 'success' && 'release-tag'"
            " || format('release-tag-unused-{0}', github.run_id) }}",
        )

    def test_ワークフロー単位にも_release_check_にも_concurrency_を掛けない(self):
        self.assertNotIn("concurrency", self.top)
        holders = {name for name, body in self.jobs.items() if re.search(r"(?m)^    concurrency:", body)}
        self.assertEqual(holders, {"release"})


if __name__ == "__main__":
    unittest.main()
