#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""版の公開が途中で止まった回を発信する検査 (#4353・#4374・#4375)。

`scripts/report-release-publish.sh` が持つのは**固定タイトルと本文と鍵**だけで、起票の手続きは
`report-check-failure.sh` が 1 つ持つ (そちらは `report_check_failure_test.py` が留め、鍵の揺れは
同じファイルの `CallerKeysTest` が見る)。起こす条件は `release_workflow_test.py` が見る。
ここで固定するのは:

  1. 始まらなかった (`abandoned`) 回も、落ちた (`failure`) 回も、固定タイトルで起票し Bug が付く
  2. 本文に、版の名前・job ごとの結末・打ち直しのコマンドが載る
  3. どこまで進んだか (版が決まる前・release の途中・下書き・公開済み) を名乗る。下書きは起票の
     job の token からは「無い」と見えるので、それを「作られていない」と書かない。引けなくても
     起票は止まらない
  4. 同名の Issue が open なら二重に立てず追記する

実行は make hooks-test。
"""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

from dead_assets_test import FAKE_GH

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "report-release-publish.sh"

# report-release-publish.sh の TITLE と同じ文字列。ここがずれたら重複判定が壊れる
TITLE = "fix(release): 版の公開が途中で止まっている"

# 版の Release を引く gh api だけを足した偽 gh。FAKE_RELEASE が missing なら見えない版 (下書きも
# こう見える)、空なら引けなかった回を演じる
GH = FAKE_GH.replace(
    '  "issue edit") exit 0 ;;',
    '  "issue edit") exit 0 ;;\n'
    '  "api repos/"*/releases/tags/*)\n'
    '    [ "$FAKE_RELEASE" != missing ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }\n'
    '    [ -n "$FAKE_RELEASE" ] || { echo "HTTP 502" >&2; exit 1; }\n'
    '    json=$FAKE_RELEASE ;;',
)


PUBLISHED = '{"draft":false}'


class ReportReleasePublishTest(unittest.TestCase):
    def setUp(self):
        self.assertNotEqual(GH, FAKE_GH, "偽 gh に Release の照会を足せていない")
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.bin_dir = self.dir / "bin"
        self.bin_dir.mkdir()
        gh = self.bin_dir / "gh"
        gh.write_text(GH)
        gh.chmod(0o755)
        self.log = self.dir / "gh.log"
        self.log.write_text("")
        self.body = self.dir / "body.md"

    def report(self, own, cli, api, publish="skipped", version="v0.56.2", issue_list="[]", seen="missing"):
        env = dict(os.environ)
        env.update(
            {
                "PATH": f"{self.bin_dir}:{env['PATH']}",
                "FAKE_GH_LOG": str(self.log),
                "FAKE_ISSUE_LIST": issue_list,
                "FAKE_BODY_OUT": str(self.body),
                "FAKE_RELEASE": seen,
                "GITHUB_REPOSITORY": "mokume-metal/mokume",
                "GITHUB_RUN_ID": "48586701710",
            }
        )
        env.pop("GITHUB_SERVER_URL", None)
        return subprocess.run(
            ["/bin/bash", str(SCRIPT), version, own, cli, api, publish],
            capture_output=True, text=True, env=env, cwd=REPO, check=False,
        )

    def line(self, job):
        """本文の job の行。"""
        found = [ln for ln in self.body.read_text().splitlines() if ln.startswith(f"- `{job}`:")]
        self.assertEqual(len(found), 1, found)
        return found[0]

    def test_配布ファイルの_job_が始まらなかった回は_下書きのままだと名乗って起票する(self):
        r = self.report("success", "abandoned", "abandoned")
        self.assertEqual(r.returncode, 0, r.stderr)
        log = self.log.read_text()
        self.assertIn("issue create", log)
        self.assertIn(f"--title {TITLE}", log)
        self.assertIn("--type Bug", log)
        for job in ("cli", "api-surface"):
            line = self.line(job)
            self.assertIn("**`abandoned`**", line)
            self.assertIn("始まらなかった", line)
        self.assertIn("`skipped` — 前の job", self.line("publish"))
        body = self.body.read_text()
        self.assertIn("下書きのまま", body)
        self.assertNotIn("公開済みである", body)

    def test_落ちた回は_落ちたと名乗る(self):
        r = self.report("success", "failure", "success")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("issue create", self.log.read_text())
        self.assertIn("**`failure`** — 落ちた", self.line("cli"))
        self.assertIn("`success`", self.line("api-surface"))

    def test_release_自身が止まった回は_どこまで進んだかを名乗る(self):
        """#4374: 下書きまで進んだと決めつけない (タグの前か後かは、結末からは分からない)。"""
        for version, said in (("", "版の番号を決める前に止まった"), ("v0.56.2", "途中で止まった")):
            with self.subTest(said=said):
                self.log.write_text("")
                r = self.report("failure", "skipped", "skipped", version=version)
                self.assertEqual(r.returncode, 0, r.stderr)
                body = self.body.read_text()
                self.assertIn(said, body)
                self.assertNotIn("下書きのまま", body)
                self.assertIn("**`failure`** — 落ちた", self.line("release"))
                self.assertIn("gh run rerun 48586701710 --failed -R mokume-metal/mokume", body)
                self.assertNotIn("releases/tags", self.log.read_text())

    def test_公開だけが落ちた回と_公開した後に落ちた回を区別する(self):
        self.report("success", "success", "success", "failure")
        self.assertIn("下書きのまま", self.body.read_text())
        self.report("success", "success", "success", "failure", seen=PUBLISHED)
        self.assertIn("公開済みである", self.body.read_text())
        self.assertNotIn("下書きのまま", self.body.read_text())

    def test_本文に打ち直し方と解消の判定が載る(self):
        self.report("success", "abandoned", "success")
        body = self.body.read_text()
        self.assertIn("gh run rerun 48586701710 --failed -R mokume-metal/mokume", body)
        # 配布ファイル無しで公開する手順は、最新の印を付けない (付けると導入手順が 404 になる)
        self.assertIn("gh release edit v0.56.2 --draft=false --latest=false -R mokume-metal/mokume", body)
        self.assertIn("## 解消の判定", body)
        self.assertIn("解消したらこの Issue を閉じる", body)

    def test_Release_を引けなくても_状態を決めつけずに起票する(self):
        r = self.report("success", "abandoned", "abandoned", seen="")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("issue create", self.log.read_text())
        self.assertIn("下書きか公開済みかは分からない", self.body.read_text())

    def test_同じ_Issue_が_open_なら二重に立てずに追記する(self):
        r = self.report("success", "abandoned", "success", issue_list=f'[{{"number":42,"title":"{TITLE}"}}]')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("issue create", self.log.read_text())
        self.assertIn("issue comment 42", self.log.read_text())
        self.assertIn("v0.56.2", self.body.read_text())

    def test_release_の結末が空なら起票せずに落ちる(self):
        r = self.report("", "skipped", "skipped")
        self.assertEqual(r.returncode, 64)
        self.assertEqual(self.log.read_text(), "")


if __name__ == "__main__":
    unittest.main()
