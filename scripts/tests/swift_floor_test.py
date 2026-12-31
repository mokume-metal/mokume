#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""宣言した下限の Swift で本体を組む検査と、その赤の発信 (#4279)。

`scripts/build-with-floor-swift.sh`:

  1. 下限の Xcode が無ければ、既定の Xcode で組まずに「下限の Xcode が無い」と名乗って赤
  2. 選んだ Swift が、Package.swift の swift-tools-version の版でなければ、組まずに赤
  3. 下限の版なら、その Xcode を DEVELOPER_DIR で選んで組み、組み立ての結末を返す

`scripts/report-swift-floor.sh`:

  4. 固定タイトルで起票し、誤りの行と結末 (始まらなかった・切れた) を本文に載せる
  5. 同じ誤りが続く間はコメントせず、誤りが変われば追記する (#2708)

偽の swift は PATH の先頭に置く。偽 gh は report_check_failure_test.py のもの。
実行は make hooks-test (CI もこれを呼ぶ)。
"""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

from report_check_failure_test import FAKE_GH

REPO = Path(__file__).resolve().parents[2]
BUILD = REPO / "scripts" / "build-with-floor-swift.sh"
REPORT = REPO / "scripts" / "report-swift-floor.sh"
TITLE = "fix(build): 宣言した下限の Swift で本体を組む定期の検査が落ちた"

FAKE_SWIFT = """#!/bin/sh
echo "$DEVELOPER_DIR|${TOOLCHAINS:-}|$*" >> "$FAKE_SWIFT_LOG"
case "$1" in
  --version) echo "swift-driver version: 1.127.14.1 Apple Swift version $FAKE_SWIFT_VERSION (swiftlang-6.2.0.19.9)" ;;
  build) exit "${FAKE_BUILD_STATUS:-0}" ;;
esac
"""


def executable(path, body):
    path.write_text(body, encoding="utf-8")
    path.chmod(0o755)


class BuildWithFloorSwiftTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        executable(self.dir / "swift", FAKE_SWIFT)
        self.calls = self.dir / "swift.log"
        self.calls.write_text("")
        self.xcode = self.dir / "Xcode_floor.app"
        (self.xcode / "Contents" / "Developer").mkdir(parents=True)

    def build(self, version="6.2", xcode=None, **extra):
        env = dict(
            os.environ,
            PATH=f"{self.dir}{os.pathsep}{os.environ['PATH']}",
            FLOOR_XCODE=str(xcode or self.xcode),
            FAKE_SWIFT_LOG=str(self.calls),
            FAKE_SWIFT_VERSION=version,
            **extra,
        )
        return subprocess.run(["/bin/bash", str(BUILD)], env=env, capture_output=True, text=True, timeout=60)

    def builds(self):
        return [line for line in self.calls.read_text().splitlines() if "|build" in line]

    def test_下限の_Xcode_が無ければ組まずに赤(self):
        r = self.build(xcode=self.dir / "Xcode_gone.app")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("下限の Xcode が無い", r.stderr)
        self.assertIn("Xcode_floor.app", r.stderr, "在る Xcode を挙げる")
        self.assertEqual(self.calls.read_text(), "", "既定の Xcode の swift を呼んでいない")

    def test_選んだ_Swift_が下限でなければ組まずに赤(self):
        for version in ("6.3.3", "6.20", "5.6.2", "6.1"):
            with self.subTest(version):
                r = self.build(version)
                self.assertNotEqual(r.returncode, 0)
                self.assertIn("宣言した下限 6.2 でない", r.stderr)
                self.assertIn(version, r.stdout, "選んだ版を記録に出す")
                self.assertEqual(self.builds(), [])

    def test_下限の_Swift_ならその_Xcode_で組む(self):
        for version in ("6.2", "6.2.1"):
            with self.subTest(version):
                self.calls.write_text("")
                r = self.build(version, TOOLCHAINS="org.swift.other")
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(
                    self.builds(), [f"{self.xcode}/Contents/Developer||build --scratch-path .build/swift-floor"])

    def test_組めなければ赤(self):
        r = self.build(FAKE_BUILD_STATUS="1")
        self.assertNotEqual(r.returncode, 0)
        self.assertNotIn("組めた", r.stdout)


class ReportSwiftFloorTest(unittest.TestCase):
    LOG = "\n".join(
        [
            "Apple Swift version 6.2 (swiftlang-6.2.0.19.9)",
            "[12/345] Compiling MokumeCore A.swift",
            "/w/Sources/MokumeCore/A.swift:3:1: error: unknown attribute 'c'",
            "/w/Sources/MokumeCore/A.swift:3:1: error: unknown attribute 'c'",
            "  |  `- error: unknown attribute 'c'",
            "error: fatalError",
            "",
        ]
    )

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        executable(self.dir / "gh", FAKE_GH)
        self.gh_log = self.dir / "gh.log"
        self.body = self.dir / "body.md"
        self.issue_body = self.dir / "issue.md"

    def report(self, result="failure", log=LOG, issue_list="[]"):
        self.gh_log.write_text("")
        path = self.dir / "floor.txt"
        path.unlink(missing_ok=True)
        if log is not None:
            path.write_text(log, encoding="utf-8")
        env = {k: v for k, v in os.environ.items() if k not in ("GITHUB_RUN_ID", "GITHUB_SERVER_URL")}
        env.update(
            PATH=f"{self.dir}{os.pathsep}{env['PATH']}",
            FAKE_GH_LOG=str(self.gh_log),
            FAKE_ISSUE_LIST=issue_list,
            FAKE_BODY_OUT=str(self.body),
            FAKE_EDIT_OUT=str(self.dir / "edited.md"),
            FAKE_ISSUE_BODY=str(self.issue_body),
            GITHUB_REPOSITORY="mokume-metal/mokume",
        )
        r = subprocess.run(["/bin/bash", str(REPORT), result, str(path)], env=env, cwd=REPO, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return self.gh_log.read_text()

    def test_赤なら固定タイトルで起票し_誤りの行を畳んで載せる(self):
        calls = self.report()
        self.assertIn("issue create", calls)
        self.assertIn(f"--title {TITLE}", calls)
        self.assertIn("--type Bug", calls)
        errors = self.body.read_text().split("## 誤りの行")[1].split("## 対処")[0]
        self.assertEqual(errors.count("unknown attribute 'c'"), 1, errors)
        self.assertIn("error: fatalError", errors)

    def test_始まらなかった回と切れた回も起票し_結末を名乗る(self):
        for result, words in (("abandoned", "組み立ては始まらなかった"), ("cancelled", "timeout")):
            with self.subTest(result):
                self.assertIn("issue create", self.report(result, log=None))
                body = self.body.read_text()
                self.assertIn(f"結論: `{result}`", body)
                self.assertIn(words, body)
                self.assertIn("端末出力が無い", body)

    def test_同じ誤りが続く間はコメントせず_誤りが変われば追記する(self):
        self.report()
        self.issue_body.write_text(self.body.read_text())
        issue_list = f'[{{"number":42,"title":"{TITLE}"}}]'
        # 組み立ての順と進みの数だけが違う回
        calls = self.report(log="[7/345] Compiling B.swift\n" + self.LOG, issue_list=issue_list)
        self.assertNotIn("issue comment", calls)
        self.assertIn("issue edit 42", calls)
        calls = self.report(log=self.LOG.replace("A.swift:3", "B.swift:9"), issue_list=issue_list)
        self.assertIn("issue comment 42", calls)

    def test_引数が足りなければ_64_で返る(self):
        r = subprocess.run(["/bin/bash", str(REPORT), "failure"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 64)


if __name__ == "__main__":
    unittest.main()
