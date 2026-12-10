#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""公開の追随 (publication の freshness) の赤を発信する検査 (#4275)。

`scripts/report-stale-publication.sh` が持つのは**固定タイトルと本文と鍵**だけで、起票の
手続きは `report-check-failure.sh` が 1 つ持つ (そちらは `report_check_failure_test.py` が
留め、鍵の揺れは同じファイルの `CallerKeysTest` が見る)。ここで固定するのは:

  1. 固定タイトルが `fix(` で始まり、Bug が付く
  2. 本文に解消の判定と「解消したら閉じる・追記された分も確かめる」が載る
  3. 本文の公開先は `check-publication.py --print-site` から引く (綴りを写さない)
  4. 公開の印を古いコミットに置いた木で、本物の `check-publication.py` が落ち、その出力が
     起票の本文まで届く (#4275 の完了条件の例)
  5. ワークフローの freshness が、赤のときだけ起票の段を呼び、起票の後に赤で終わる

偽 gh は `dead_assets_test.py` のものを使う。実行は make hooks-test。
"""

import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

import render_workflow_test as workflow
from dead_assets_test import FAKE_GH

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "report-stale-publication.sh"
CHECK = REPO / "scripts" / "check-publication.py"
PUBLICATION = REPO / ".github" / "workflows" / "publication.yml"

# report-stale-publication.sh の TITLE と同じ文字列。ここがずれたら重複判定が壊れる
TITLE = "fix(pages): 公開が main に追随していない"

STALE_LOG = """公開が追随していない:
  公開が 3 コミットぶん古い (公開: 0123456789ab / main: 89abcdef0123)。いちばん古い未公開のコミットは fedcba987654 で、120 分前に入っている
"""


class ReportStalePublicationTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.bin_dir = self.dir / "bin"
        self.bin_dir.mkdir()
        gh = self.bin_dir / "gh"
        gh.write_text(FAKE_GH)
        gh.chmod(0o755)
        self.log = self.dir / "gh.log"
        self.log.write_text("")
        self.body = self.dir / "body.md"

    def report(self, text=STALE_LOG, issue_list="[]"):
        log_file = self.dir / "freshness.log"
        log_file.write_text(text, encoding="utf-8")
        env = dict(os.environ)
        env.update(
            {
                "PATH": f"{self.bin_dir}:{env['PATH']}",
                "FAKE_GH_LOG": str(self.log),
                "FAKE_ISSUE_LIST": issue_list,
                "FAKE_BODY_OUT": str(self.body),
                "GITHUB_REPOSITORY": "mokume-metal/mokume",
            }
        )
        for key in ("GITHUB_RUN_ID", "GITHUB_SERVER_URL"):
            env.pop(key, None)
        return subprocess.run(
            ["/bin/bash", str(SCRIPT), str(log_file)],
            capture_output=True, text=True, env=env, cwd=REPO, check=False,
        )

    def test_落ちたら固定タイトルで起票し_Bug_が付く(self):
        r = self.report()
        self.assertEqual(r.returncode, 0, r.stderr)
        log = self.log.read_text()
        self.assertIn("issue create", log)
        self.assertIn(f"--title {TITLE}", log)
        self.assertIn("--type Bug", log)

    def test_本文に解消の判定と閉じ方が載る(self):
        self.report()
        body = self.body.read_text()
        self.assertIn("## 解消の判定", body)
        self.assertIn("check-publication.py", body)
        self.assertIn("解消したらこの Issue を閉じる", body)
        self.assertIn("この Issue へ追記される", body)
        self.assertIn("追記された分も同じ直しで解けたか", body)
        # 公開の段の一時的な誤り (#4274) を先に疑えるように
        self.assertIn("workflow_dispatch", body)

    def test_本文の公開先は正典から引く(self):
        site = subprocess.run(
            ["python3", str(CHECK), "--print-site"], capture_output=True, text=True, check=True
        ).stdout.strip()
        self.report()
        self.assertIn(site, self.body.read_text())
        self.assertNotIn("mokume.org", SCRIPT.read_text(encoding="utf-8"), "公開先の綴りを写している")

    def test_本文に検査の出力が載る(self):
        self.report()
        self.assertIn("公開が 3 コミットぶん古い", self.body.read_text())

    def test_同じ_Issue_が_open_なら二重に立てずに追記する(self):
        r = self.report(issue_list=f'[{{"number":42,"title":"{TITLE}"}}]')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("issue create", self.log.read_text())
        self.assertIn("issue comment 42", self.log.read_text())

    def test_出力のファイルが無ければ落ちる(self):
        env = dict(os.environ)
        env.update({"PATH": f"{self.bin_dir}:{env['PATH']}", "FAKE_GH_LOG": str(self.log)})
        r = subprocess.run(
            ["/bin/bash", str(SCRIPT), str(self.dir / "missing.log")],
            capture_output=True, text=True, env=env, cwd=REPO, check=False,
        )
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("freshness の検査の出力ファイルが無い", r.stderr)

    def test_印が猶予より古いコミットに留まった木で_本物の検査の赤が起票まで届く(self):
        """#4275 の完了条件の例: 公開の印を古いコミットに置き、未公開のコミットが猶予を越えた木。"""
        work = self.dir / "work"
        work.mkdir()

        def git(*args, date=None):
            env = dict(os.environ)
            if date:
                env.update({"GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date})
            subprocess.run(["git", *args], cwd=work, check=True, env=env, capture_output=True)

        git("init", "-q")
        # 使い捨てのリポジトリは手元の署名設定を継ぐ。継がせない (#344)
        git("config", "commit.gpgsign", "false")
        git("config", "user.email", "test@example.com")
        git("config", "user.name", "test")
        git("commit", "-q", "--allow-empty", "-m", "公開したもの", date="2026-01-01T00:00:00Z")
        published = subprocess.run(
            ["git", "rev-parse", "HEAD"], cwd=work, capture_output=True, text=True, check=True
        ).stdout.strip()
        # 猶予 (45 分) より古い未公開のコミット
        git("commit", "-q", "--allow-empty", "-m", "未公開", date="2026-01-02T00:00:00Z")
        site = self.dir / "site"
        site.mkdir()
        subprocess.run(
            ["python3", str(CHECK), "--write-stamp", str(site), "--commit", published],
            check=True, capture_output=True,
        )
        check = subprocess.run(
            ["python3", str(CHECK), "--site", str(site), "--skip-domain"],
            cwd=work, capture_output=True, text=True,
        )
        self.assertEqual(check.returncode, 1, check.stdout + check.stderr)
        output = check.stdout + check.stderr
        self.assertIn("1 コミットぶん古い", output)

        r = self.report(text=output)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("issue create", self.log.read_text())
        self.assertIn(published[:12], self.body.read_text())


class PublicationWorkflowTest(unittest.TestCase):
    """freshness が、赤のときだけ起票の段を呼ぶ (#4275)。"""

    @classmethod
    def setUpClass(cls):
        _, jobs = workflow.split(PUBLICATION.read_text(encoding="utf-8"))
        cls.job = jobs["freshness"]

    def step(self, name):
        m = re.search(rf"- name: {re.escape(name)}\n(.*?)(?=\n      - |\Z)", self.job, re.S)
        self.assertIsNotNone(m, f"段「{name}」が無い")
        return m.group(1)

    def test_起票できる権限を持つ(self):
        self.assertRegex(self.job, r"(?m)^      issues: write\b")

    def test_検査の段は落ちても抜けて_結論を_status_で渡す(self):
        for name, writes in (("公開が追随しているかを見る", "tee freshness.log"),
                             ("公開された面が手元のカタログと合っているかを見る", "tee -a freshness.log")):
            body = self.step(name)
            self.assertIn(writes, body)
            self.assertIn("${PIPESTATUS[0]}", body)
            self.assertIn('echo "status=$status" >> "$GITHUB_OUTPUT"', body)

    def test_起票の段は赤のときだけ走る(self):
        body = self.step("追随していないことを発信する")
        condition = re.search(r"if: (.*)", body).group(1)
        # always() を持つと緑の日にも走る。status の比較と、前の段の誤り (failure()) だけで起こす
        self.assertNotIn("always()", condition)
        self.assertIn("failure()", condition)
        self.assertIn("steps.fresh.outputs.status != '0'", condition)
        self.assertIn("steps.surface.outputs.status != '0'", condition)
        self.assertIn("bash scripts/report-stale-publication.sh freshness.log", body)

    def test_起票の後に赤で終わる(self):
        steps = re.findall(r"- name: (\S+)", self.job)
        self.assertLess(steps.index("追随していないことを発信する"), steps.index("追随の結果"))
        body = self.step("追随の結果")
        self.assertIn("if: always()", body)
        self.assertIn('"$FRESH" != "0"', body)
        self.assertIn('"$SURFACE" != "0"', body)
        self.assertIn("exit 1", body)


if __name__ == "__main__":
    unittest.main()
