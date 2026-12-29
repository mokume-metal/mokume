#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""版を出した後の配布ファイルの job の赤を発信する検査 (#4353)。

`scripts/report-release-assets.sh` が持つのは**固定タイトルと本文と鍵**だけで、起票の手続きは
`report-check-failure.sh` が 1 つ持つ (そちらは `report_check_failure_test.py` が留め、鍵の揺れは
同じファイルの `CallerKeysTest` が見る)。起こす条件は `release_workflow_test.py` が見る。
ここで固定するのは:

  1. 始まらなかった (`abandoned`) 回も、落ちた (`failure`) 回も、固定タイトルで起票し Bug が付く
  2. 本文に、版の名前・job ごとの結末・打ち直しのコマンドが載る
  3. 欠けているファイルは、付いている一覧と比べて挙げる。一覧を引けなくても起票は止まらない
  4. 同名の Issue が open なら二重に立てず追記する

実行は make hooks-test。
"""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

from dead_assets_test import FAKE_GH

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "report-release-assets.sh"

# report-release-assets.sh の TITLE と同じ文字列。ここがずれたら重複判定が壊れる
TITLE = "fix(release): 出した版に配布ファイルが付いていない"

CLI_ASSET = "mokume-macos-arm64.tar.gz"
API_ASSETS = ["mokume-api-v0.56.2.md", "mokume-api-details-v0.56.2.json"]

# release view だけを足した偽 gh。FAKE_ASSETS が無ければ引けなかった回を演じる
GH = FAKE_GH.replace(
    '  "issue edit") exit 0 ;;',
    '  "issue edit") exit 0 ;;\n  "release view") [ -n "$FAKE_ASSETS" ] || exit 1; json=$FAKE_ASSETS ;;',
)


class ReportReleaseAssetsTest(unittest.TestCase):
    def setUp(self):
        self.assertNotEqual(GH, FAKE_GH, "偽 gh に release view を足せていない")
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

    def report(self, cli, api, version="v0.56.2", issue_list="[]", assets='{"assets":[]}'):
        env = dict(os.environ)
        env.update(
            {
                "PATH": f"{self.bin_dir}:{env['PATH']}",
                "FAKE_GH_LOG": str(self.log),
                "FAKE_ISSUE_LIST": issue_list,
                "FAKE_BODY_OUT": str(self.body),
                "FAKE_ASSETS": assets,
                "GITHUB_REPOSITORY": "mokume-metal/mokume",
                "GITHUB_RUN_ID": "48586701710",
            }
        )
        env.pop("GITHUB_SERVER_URL", None)
        return subprocess.run(
            ["/bin/bash", str(SCRIPT), version, cli, api],
            capture_output=True, text=True, env=env, cwd=REPO, check=False,
        )

    def line(self, job):
        """本文の job の行。"""
        found = [ln for ln in self.body.read_text().splitlines() if ln.startswith(f"- `{job}`:")]
        self.assertEqual(len(found), 1, found)
        return found[0]

    def missing(self):
        """本文の「欠けているファイル」の節。"""
        return self.body.read_text().split("## 欠けているファイル\n")[1].split("## 対処")[0]

    def test_始まらなかった回は_走らなかったと名乗って起票する(self):
        """v0.56.2 の形: 2 つの job が step を 1 つも走らせずに終わった。"""
        r = self.report("abandoned", "abandoned")
        self.assertEqual(r.returncode, 0, r.stderr)
        log = self.log.read_text()
        self.assertIn("issue create", log)
        self.assertIn(f"--title {TITLE}", log)
        self.assertIn("--type Bug", log)
        for job in ("cli", "api-surface"):
            line = self.line(job)
            self.assertIn("**`abandoned`**", line)
            self.assertIn("始まらなかった", line)
        self.assertEqual(self.missing().split(), [w for n in [CLI_ASSET, *API_ASSETS] for w in ("-", f"`{n}`")])
        self.assertIn("(1 つも無い)", self.body.read_text())

    def test_落ちた回は_落ちたと名乗り_付いているファイルを欠けていると言わない(self):
        # api-surface は 2 つ上げる。1 つだけ付いて落ちた回も、欠けている側だけを挙げる
        for attached, missing in (
            (API_ASSETS, [CLI_ASSET]),
            ([CLI_ASSET, API_ASSETS[0]], [API_ASSETS[1]]),
            ([CLI_ASSET, *API_ASSETS], []),
        ):
            with self.subTest(attached=attached):
                r = self.report(
                    "failure", "success", assets=json.dumps({"assets": [{"name": n} for n in attached]})
                )
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertIn("issue create", self.log.read_text())
                self.assertIn("**`failure`** — 落ちた", self.line("cli"))
                self.assertIn("`success`", self.line("api-surface"))
                section = self.missing()
                for name in (CLI_ASSET, *API_ASSETS):
                    self.assertEqual(f"- `{name}`" in section, name in missing, section)
                self.assertEqual("3 つとも付いた" in section, not missing)
                self.assertIn(f"\n{attached[0]}\n", self.body.read_text())

    def test_本文に版と打ち直し方と解消の判定が載る(self):
        self.report("abandoned", "success")
        body = self.body.read_text()
        self.assertIn("releases/tag/v0.56.2", body)
        self.assertIn("gh run rerun 48586701710 --failed -R mokume-metal/mokume", body)
        self.assertIn("## 解消の判定", body)
        self.assertIn("解消したらこの Issue を閉じる", body)

    def test_付いているファイルを引けなくても起票する(self):
        r = self.report("abandoned", "abandoned", assets="")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("issue create", self.log.read_text())
        self.assertIn("分からない", self.missing())

    def test_同じ_Issue_が_open_なら二重に立てずに追記する(self):
        r = self.report("abandoned", "success", issue_list=f'[{{"number":42,"title":"{TITLE}"}}]')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("issue create", self.log.read_text())
        self.assertIn("issue comment 42", self.log.read_text())
        self.assertIn("v0.56.2", self.body.read_text())

    def test_版の名前が空なら起票せずに落ちる(self):
        r = self.report("abandoned", "abandoned", version="")
        self.assertEqual(r.returncode, 64)
        self.assertEqual(self.log.read_text(), "")


if __name__ == "__main__":
    unittest.main()
