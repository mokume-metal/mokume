#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""`.github/workflows/pages.yml` の公開のやり直しの形の検査 (#4274)。

deploy-pages が GitHub 側の一時的な誤りで落ちても、同じ run の中で 1 回だけやり直し、
2 回とも落ちれば赤になる。ここで固定するのは:

  1. 公開の段は 2 つで、1 回目だけが continue-on-error を持つ (2 回目まで抜けると、2 回とも
     落ちても緑になる)。ジョブのほかの段も持たない
  2. 2 回目とその前の待ちは、1 回目が落ちたときだけ走る (1 回目の outcome だけを条件にする)
  3. 並びは 1 回目 → 待ち → 2 回目 → 公開先の照合で、照合と environment の URL は、やり直した
     ならやり直した公開のものを読む

本物の失敗はここでは起こせない — deploy は main への push でしか走らない。実行は make hooks-test。
"""

import re
import unittest
from pathlib import Path

import render_workflow_test as workflow

REPO = Path(__file__).resolve().parents[2]
PAGES = REPO / ".github" / "workflows" / "pages.yml"

FIRST = "公開する"
WAIT = "公開をやり直す前に待つ"
RETRY = "公開をやり直す"
VERIFY = "公開されたものを引いて確かめる"
FAILED_FIRST = "if: steps.deployment.outcome == 'failure'"
EITHER_URL = "steps.deployment.outputs.page_url || steps.deployment-retry.outputs.page_url"


def steps(job):
    """(段の名前 → 本文) を並びどおりに。名前の無い段 (`- uses:` だけ) は飛ばす。"""
    found = {}
    for m in re.finditer(r"(?ms)^    steps:\n(.*)", job):
        for chunk in re.split(r"(?m)^      - ", m.group(1))[1:]:
            name = re.match(r"name: (.*)", chunk)
            if name:
                found[name.group(1).strip()] = chunk
    return found


class PagesWorkflowTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        _, jobs = workflow.split(PAGES.read_text(encoding="utf-8"))
        cls.job = jobs["publish"]
        cls.steps = steps(cls.job)

    def test_公開の段は_2_つで_1_回目だけが失敗を抜ける(self):
        self.assertEqual(self.job.count("uses: actions/deploy-pages@"), 2)
        self.assertIn("uses: actions/deploy-pages@", self.steps[FIRST])
        self.assertIn("uses: actions/deploy-pages@", self.steps[RETRY])
        self.assertIn("continue-on-error: true", self.steps[FIRST])
        others = [name for name, body in self.steps.items()
                  if name != FIRST and "continue-on-error" in body]
        self.assertEqual(others, [], "1 回目のほかに失敗を抜ける段がある — 2 回とも落ちても緑になる")

    def test_やり直しと待ちは_1_回目が落ちたときだけ走る(self):
        self.assertIn("id: deployment\n", self.steps[FIRST])
        self.assertIn("id: deployment-retry\n", self.steps[RETRY])
        for name in (WAIT, RETRY):
            self.assertIn(FAILED_FIRST, self.steps[name], name)
        self.assertRegex(self.steps[WAIT], r"sleep \d+")

    def test_照合はやり直した後の公開に当たる(self):
        names = list(self.steps)
        self.assertEqual(
            [names.index(n) for n in (FIRST, WAIT, RETRY, VERIFY)],
            sorted(names.index(n) for n in (FIRST, WAIT, RETRY, VERIFY)),
            "1 回目 → 待ち → 2 回目 → 照合の並びになっていない")
        self.assertIn(f"PAGE_URL: ${{{{ {EITHER_URL} }}}}", self.steps[VERIFY])
        self.assertNotIn("if:", self.steps[VERIFY], "照合が条件で飛ぶと、公開できたことを確かめない回ができる")
        self.assertIn(f"url: ${{{{ {EITHER_URL} }}}}", self.job)

    def test_段の読み方(self):
        job = ("    steps:\n      - uses: actions/checkout@v7\n"
               "      - name: A\n        run: a\n      - name: B\n        if: x\n        run: b\n")
        self.assertEqual(steps(job), {"A": "name: A\n        run: a\n", "B": "name: B\n        if: x\n        run: b\n"})


if __name__ == "__main__":
    unittest.main()
