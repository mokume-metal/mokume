#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""make test の、検査のプロセスが要約を残さずに消えた回の名乗りと材料の検査 (#1526)。

`make ci-check` の test 段で、本体の検査のプロセス (`swiftpm-testing-helper`) が要約も
記録も残さずに消えた回が 3 度あった。そのとき出ていたのは「test で止まった」だけで、
打ち直すと `.build/test-log.txt` も記録も消え、原因 (#1527) を調べる材料が何も残らなかった。

守るのは 3 つ。

1. **消えた回だけを名乗る。** `swift test` が非 0 で終わり、記録が無い / 読めない / 失敗を
   1 件も持たない回と、0 で終わったのに記録が無い / 読めない (見出しだけで閉じていない) 回
   である (#1688)。普通の赤 (記録に失敗がある)・ビルドで止まった回・0 で終わり記録が閉じて
   いる回には名乗らない。**判定に console を使わない** (#1056 — console は緑の回でも要約を
   落とす)。偽の console は、失敗 0 件の回に要約を出し、失敗 1 件の回に出さない。console を
   読む実装ならこの 2 つで逆に倒れる
2. **材料を、次の実行で上書きされない置き場へ残す。** 採れなかった項目はそう名乗って続ける
3. **test 段の終了コードは非 0 のまま変えない。** 0 で終わって名乗った回だけ、段を赤にする

同じ駆動で、`make test TEST_FILTER=…` の絞り込みも見る (#4334): 門の検査 (TEST_GATES) をいつも
足し、検証層を外さず、渡さなければ全段を走らせる。門の検査の名前が `Tests/` に実在することも見る。

`swift` と、材料を採る道具 (`log` / `sysctl` / `vm_stat` / `uptime` / `ps`) は PATH の
先頭に置いた偽物へ差し替え、本物の Makefile を一時ディレクトリで走らせる
(`ci_check_test.py` が偽の make を置くのと同じ流儀)。Swift も GPU も要らない。
実行は make hooks-test (CI もこれを呼ぶ)。
"""

import datetime
import fcntl
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
MAKEFILE = REPO / "Makefile"
READER = REPO / "scripts" / "read-test-record.py"

RECORD = ".build/test-results-swift-testing.xml"
VANISHED = "検査のプロセスが要約を残さずに終わった"


def _record(*cases):
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n<testsuites>\n'
        '  <testsuite name="TestResults" tests="%d">\n%s  </testsuite>\n</testsuites>\n'
        % (len(cases), "".join(cases))
    )


PASSED_CASE = '    <testcase classname="MokumeCoreTests.CanvasTests" name="draws()" time="0.1" />\n'
FAILED_CASE = (
    '    <testcase classname="MokumeCoreTests.CanvasTests" name="clears()" time="0.1">\n'
    '      <failure message="色が違う" />\n    </testcase>\n'
)
ERROR_CASE = (
    '    <testcase classname="MokumeCoreTests.CanvasTests" name="throws()" time="0.1">\n'
    '      <error message="投げた" />\n    </testcase>\n'
)

RECORD_ALL_PASSED = _record(PASSED_CASE, PASSED_CASE)
RECORD_ONE_FAILED = _record(PASSED_CASE, FAILED_CASE)
RECORD_ONE_ERROR = _record(PASSED_CASE, ERROR_CASE)
# 本物の helper を kill -9 したときに残った形 (#1526 の本物での確かめ)。宣言と根の開きだけ。
# swift test が 0 で終わった回にも、同じ 52 バイトが残っていた (#1688)
RECORD_TRUNCATED = '<?xml version="1.0" encoding="UTF-8"?>\n<testsuites>\n'
# 検査は書かれているが、根が閉じる前に切れた形
RECORD_UNCLOSED = RECORD_ALL_PASSED.rsplit("</testsuites>", 1)[0]

# 偽の swift。build は FAKE_BUILD_EXIT で終わる。test は --xunit-output の名前に
# SwiftPM と同じく -swift-testing を挟んだ先へ FAKE_RECORD を写し、FAKE_CONSOLE を出し、
# FAKE_TEST_EXIT で終わる。--event-stream-output-path の先へは FAKE_EVENTS を写す。直す前の Makefile は build を分けずに swift test でビルドまで
# するので、そちらでビルドの誤りを作るときは test も FAKE_BUILD_EXIT で止める
FAKE_SWIFT = r"""#!/bin/bash
printf '%s\n' "$*" >> "$FAKE_CALLS"
sub=$1
skip_build=0
base=
events=
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-build) skip_build=1 ;;
    --xunit-output) base=$2; shift ;;
    --event-stream-output-path) events=$2; shift ;;
  esac
  shift
done
if [ "$sub" = build ] || [ "$skip_build" -eq 0 ]; then
  if [ "${FAKE_BUILD_EXIT:-0}" -ne 0 ]; then
    echo "error: 組めなかった"
    exit "$FAKE_BUILD_EXIT"
  fi
  [ "$sub" = build ] && { echo "Build complete!"; exit 0; }
fi
[ -n "${FAKE_NEW_REPORT:-}" ] && : > "$FAKE_NEW_REPORT"
# クラッシュレポートは、プロセスが落ちた後に別のプロセスが書く。FAKE_REPORT_DELAY 秒だけ遅らせる
if [ -n "${FAKE_REPORT:-}" ]; then
  if [ -n "${FAKE_REPORT_DELAY:-}" ]; then
    (sleep "$FAKE_REPORT_DELAY"; cp "$FAKE_REPORT" "$FAKE_REPORT_TO") </dev/null >/dev/null 2>&1 &
  else
    cp "$FAKE_REPORT" "$FAKE_REPORT_TO"
  fi
fi
[ -n "${FAKE_RECORD:-}" ] && cp "$FAKE_RECORD" "${base%.xml}-swift-testing.xml"
[ -n "${FAKE_EVENTS:-}" ] && [ -n "$events" ] && cp "$FAKE_EVENTS" "$events"
printf '%s\n' "${FAKE_CONSOLE:-}"
exit "${FAKE_TEST_EXIT:-0}"
"""

# 材料を採る道具の偽物。FAKE_FAIL に自分の名前があれば、何も出さずに 1 で終わる
FAKE_TOOL = r"""#!/bin/bash
me=$(basename "$0")
case " ${FAKE_FAIL:-} " in *" $me "*) exit 1 ;; esac
printf 'fake-%s %s\n' "$me" "$*"
"""


class ReadFailuresTest(unittest.TestCase):
    """`read-test-record.py --failures` — 記録全体の失敗の数を返す口。"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def read(self, content):
        path = self.root / "record.xml"
        if content is not None:
            path.write_text(content, encoding="utf-8")
        proc = subprocess.run(
            ["python3", str(READER), "--failures", str(path)],
            capture_output=True, text=True,
        )
        # 呼ぶ側 (test-vanished.sh・gpu-ran) との約束 — 終了コードは常に 0
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc.stdout.strip()

    def test_counts_failures_and_errors(self):
        self.assertEqual(self.read(RECORD_ALL_PASSED), "failures 0")
        self.assertEqual(self.read(RECORD_ONE_FAILED), "failures 1")
        self.assertEqual(self.read(RECORD_ONE_ERROR), "failures 1")

    def test_tells_missing_from_unreadable(self):
        self.assertEqual(self.read(None), "missing")
        self.assertEqual(self.read(""), "missing")
        self.assertEqual(self.read(RECORD_TRUNCATED), "unreadable")

    def test_the_existing_mouth_is_unchanged(self):
        """gpu-ran が呼ぶ口 (<記録> <classname>) はそのまま。"""
        path = self.root / "record.xml"
        path.write_text(RECORD_ONE_FAILED, encoding="utf-8")
        proc = subprocess.run(
            ["python3", str(READER), str(path), "MokumeCoreTests.CanvasTests"],
            capture_output=True, text=True,
        )
        self.assertEqual((proc.returncode, proc.stdout.strip()), (0, "failed 0"))


DIGEST = "ab" * 32
# 関所が閉じた後の文面 (RenderFailure.notResponding の本物の形・#2074 の実測から)
GATE_CLOSED_MESSAGE = (
    "A wait for the GPU went past its limit earlier in this process, so no new drawing foundation"
    " is set up in it (the first was while waiting for the GPU to finish, past 5.0 seconds, at"
    " 2026-10-14T15:42:56+0900). That can be one frame drawing too much or a GPU that stopped"
    " answering, and the two look the same from here."
)


def _failed(classname, name, message):
    esc = message.replace("&", "&amp;").replace('"', "&quot;").replace("<", "&lt;").replace("\n", "&#10;")
    return (
        '    <testcase classname="%s" name="%s" time="0.1">\n'
        '      <failure message="%s" />\n    </testcase>\n' % (classname, name, esc)
    )


# 台帳の「絵が変わった」の文面の形 (SceneLedgerTests.compare)。行は 4 字下げで名乗られる
LEDGER_FAILED = _failed(
    "MokumeCoreTests.SceneLedgerTests", "sceneMatchesLedger(_:)",
    "Issue recorded (error): シーン disc の絵が変わった。\n\n"
    "意図した変更なら、行を次へ書き換える:\n\n    disc %s\n\nbefore / after を載せる" % DIGEST,
)
LEDGER_FAILED_OS = _failed(
    "MokumeCoreTests.SceneLedgerTests", "glyphSceneMatchesLedger(_:)",
    "Issue recorded (error): シーン text の絵が変わった。\n\n    text %s os=27\n" % DIGEST,
)


class ReadFailureMessagesTest(unittest.TestCase):
    """`read-test-record.py --failure-messages` — 専用機の赤を run の要約へ残す口 (#1773)。"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def read(self, content):
        path = self.root / "record.xml"
        if content is not None:
            path.write_text(content, encoding="utf-8")
        proc = subprocess.run(
            ["python3", str(READER), "--failure-messages", str(path)],
            capture_output=True, text=True,
        )
        # 呼ぶ側 (render.yml の要約の step) との約束 — 終了コードは常に 0
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc.stdout

    def test_collects_the_ledger_lines_first(self):
        out = self.read(_record(PASSED_CASE, LEDGER_FAILED, LEDGER_FAILED_OS, FAILED_CASE))
        self.assertIn("落ちた検査 (3 件)", out)
        block = out.split("台帳の書き換え後の行")[1].split("####")[0]
        self.assertIn("disc %s\ntext %s os=27\n" % (DIGEST, DIGEST), block)
        # 絵の置き場の既定は render / render-pr の artifact の名前 (定期の起票は別の名前を渡す)
        self.assertIn("artifact の `ledger-shots` にある", out)
        # 文面そのものも、台帳以外の失敗も載る
        self.assertIn("シーン disc の絵が変わった", out)
        self.assertIn("色が違う", out)

    def test_reads_raw_newlines_as_the_runner_writes_them(self):
        """専用機 (macOS 27) の SwiftPM は、文面の改行を生のまま属性へ書く (#1773)。

        XML の仕様どおりに読むと改行が空白へ潰れ、台帳の行を拾えなかった。
        """
        raw = LEDGER_FAILED.replace("&#10;", "\n")
        self.assertIn('message="Issue recorded (error): シーン disc の絵が変わった。\n', raw)
        out = self.read(_record(raw))
        block = out.split("台帳の書き換え後の行")[1].split("####")[0]
        self.assertIn("disc %s\n" % DIGEST, block)
        self.assertIn("シーン disc の絵が変わった。\n\n意図した変更なら", out)

    def test_does_not_take_lines_from_other_tests(self):
        """台帳の外の検査が同じ形の行を名乗っても、台帳の案には入れない。"""
        other = _failed("MokumeCoreTests.CanvasTests", "hashes()", "期待:\n\n    disc %s" % DIGEST)
        out = self.read(_record(other))
        self.assertNotIn("台帳の書き換え後の行", out)
        self.assertIn("hashes()", out)

    def test_fence_outlives_backticks_in_the_message(self):
        out = self.read(_record(_failed("A", "b()", "```swift\nfoo()\n```")))
        self.assertIn("````text\n```swift", out)

    def test_caps_the_messages_under_the_summary_limit(self):
        """要約は 1 step あたり 1 MiB まで。切ったことと残りの数を名乗る。"""
        out = self.read(_record(*[FAILED_CASE] * 81))
        self.assertIn("落ちた検査 (81 件)", out)
        self.assertEqual(out.count("色が違う"), 80)
        self.assertIn("ほか 1 件", out)

    def test_folds_the_gate_closed_failures_and_names_the_environment(self):
        """GPU の待ちが期限を越えた回は、関所の巻き込みを畳み、本物の赤を先に載せる (#2662)。

        2026-10-13 09:20Z の専用機の release は 2,108 件が関所で落ち、先頭 80 件が巻き込みで
        埋まって、引き金も release 固有の赤も載らなかった。
        """
        gate = _failed(
            "MokumeNetworkTests.OSCSketchTests", "stopEndsDelivery()",
            "Caught error: " + GATE_CLOSED_MESSAGE + " (error)",
        )
        trigger = _failed(
            "MokumeCoreTests.RecordMovieTests", "records()",
            "Caught error: Waited 5 seconds for the GPU and it never finished. (error)",
        )
        out = self.read(_record(*[gate] * 100, trigger, FAILED_CASE))
        self.assertIn("落ちた検査 (102 件)", out)
        self.assertIn("環境で成り立たなかった回", out)
        self.assertIn("102 件のうち 100 件", out)
        self.assertIn("次に走らせ直すまで", out)
        self.assertIn("最初の期限切れ: the first was while waiting for the GPU to finish", out)
        # 本物の赤 (引き金と、それ以外) は 80 件の枠に押し出されない
        self.assertIn("records()", out)
        self.assertIn("色が違う", out)
        self.assertLess(out.index("色が違う"), out.index("関所が閉じた後の失敗"))
        # 関所の分は 1 例に畳む
        self.assertEqual(out.count("stopEndsDelivery()"), 1)
        self.assertNotIn("ほか", out)

    def test_does_not_name_the_environment_without_the_gate(self):
        out = self.read(_record(FAILED_CASE))
        self.assertNotIn("環境で成り立たなかった", out)
        self.assertNotIn("関所", out)

    def test_does_not_sweep_the_suites_that_check_the_gate_wording(self):
        """関所の文面を検査する Suite の赤は本物の赤で、環境の停止と名乗らない (#2665 の反証 1)。"""
        own = _failed(
            "MokumeMacTests.CommandQueueGateWordingTests", "theRefusalNamesTheFirstWait()",
            "Expectation failed: headline.contains(...) " + GATE_CLOSED_MESSAGE,
        )
        out = self.read(_record(own))
        self.assertNotIn("環境で成り立たなかった", out)
        self.assertIn("theRefusalNamesTheFirstWait()", out)

    def test_the_wording_suites_are_all_listed(self):
        """Tests/ で関所の文面を扱う Suite が、畳まない一覧に揃っている。"""
        reader = READER.read_text(encoding="utf-8")
        found = set()
        for path in (REPO / "Tests").rglob("*.swift"):
            text = path.read_text(encoding="utf-8")
            if "notResponding" not in text and "went past its limit" not in text:
                continue
            # 修飾子は一覧で持たない — 一覧に無い `nonisolated struct` の suite は、揃っているかを見ずに緑になる (#4341)
            for name in re.findall(r"(?m)^(?:@\w+(?:\([^)\n]*\))?\s+|(?!import\b)[a-z]\w*[ \t]+)*(?:struct|class)\s+(\w+)", text):
                found.add("%s.%s" % (path.parent.name, name))
        self.assertTrue(found)
        for suite in sorted(found):
            with self.subTest(suite=suite):
                self.assertIn('"%s"' % suite, reader)

    def test_the_gate_marker_matches_the_real_message(self):
        """畳む目印は Swift の文面の写しなので、本物から外れたら黙って畳まなくなる。"""
        swift = (REPO / "Sources" / "MokumeCore" / "Rendering" / "RenderFailure.swift").read_text(encoding="utf-8")
        reader = READER.read_text(encoding="utf-8")
        marker = 'GATE_CLOSED_OWN = "A wait for the GPU went past its limit earlier in this process"'
        self.assertIn(marker, reader)
        self.assertIn("A wait for the GPU went past its limit earlier in this process", swift)
        # gpu-slot の記録で止まった別の回の断り (#2235)。畳む目印は 2 つ目の句
        record_marker = 'GATE_CLOSED_RECORD = "A wait for the GPU went past its limit in another run under gpu-slot.py"'
        self.assertIn(record_marker, reader)
        self.assertIn("A wait for the GPU went past its limit \\(origin)", swift)
        self.assertIn('"in another run under gpu-slot.py (record: \\(record))"', swift)
        self.assertIn("(the first was ", GATE_CLOSED_MESSAGE)
        self.assertIn("first = closure.map { \" (\\($0.summary))\" }", swift)

    def test_folds_the_record_refusals_and_names_the_record(self):
        """gpu-slot の記録で止まった断り (別の回・自分の回) も、関所が閉じた後として畳み、記録が残ることを言う (#2235)。"""
        other = (
            "A wait for the GPU went past its limit in another run under gpu-slot.py (record: /slots/wait-expired.json),"
            " so no new drawing foundation is set up.\nA person checks that the GPU answers, and then deletes that record;"
            " starting this process again does not remove it."
        )
        own = (
            "A wait for the GPU went past its limit earlier in this process (the first was while waiting for the GPU to"
            " finish, past 5.0 seconds, at 2026-10-22T09:00:00+0900), and gpu-slot.py's record (/slots/wait-expired.json)"
            " stops later runs too, so no new drawing foundation is set up."
        )
        out = self.read(
            _record(
                _failed("MokumeCoreTests.CanvasTests", "a()", other),
                _failed("MokumeCoreTests.CanvasTests", "b()", own),
                FAILED_CASE,
            )
        )
        self.assertIn("環境で成り立たなかった回", out)
        self.assertIn("落ちた 3 件のうち 2 件", out)
        self.assertIn("gpu-slot の期限切れの記録が残っている", out)
        self.assertIn("人が GPU の答えを確かめて記録を消すまで", out)
        # 自分の印だけの回 (記録を持たない) には、記録の一文を足さない
        plain = self.read(_record(_failed("MokumeCoreTests.CanvasTests", "a()", GATE_CLOSED_MESSAGE), FAILED_CASE))
        self.assertIn("環境で成り立たなかった回", plain)
        self.assertNotIn("gpu-slot の期限切れの記録が残っている", plain)

    def test_names_green_missing_and_unreadable(self):
        # 無い記録を先に見る (read は同じ置き場へ書くので、後に回すと前の記録が残る)
        self.assertIn("記録が無い", self.read(None))
        self.assertIn("記録が無い", self.read(""))
        self.assertEqual(self.read(RECORD_ALL_PASSED).strip(), "記録に落ちた検査は無い")
        self.assertIn("記録を読めなかった", self.read(RECORD_TRUNCATED))


def _timed(name, seconds, classname="MokumeCoreTests.CanvasTests"):
    return '    <testcase classname="%s" name="%s" time="%s" />\n' % (classname, name, seconds)


SLOW_TITLE = "1 本 5 秒以上の検査"


class ReadSlowTest(unittest.TestCase):
    """`read-test-record.py --slow` — 1 本で長い検査を長い順に名乗る口 (#3194)。"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.summary = self.root / "summary.md"

    def read(self, content, *threshold, summary=True):
        path = self.root / "record.xml"
        if content is not None:
            path.write_text(content, encoding="utf-8")
        env = dict(os.environ)
        env.pop("GITHUB_STEP_SUMMARY", None)
        if summary:
            env["GITHUB_STEP_SUMMARY"] = str(self.summary)
        proc = subprocess.run(
            ["python3", str(READER), "--slow", str(path), *threshold],
            capture_output=True, text=True, env=env,
        )
        # 呼ぶ側 (make test) との約束 — 警告だけで、段の終了コードを変えない
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc.stdout

    def written(self):
        return self.summary.read_text(encoding="utf-8") if self.summary.exists() else ""

    def test_lists_the_slow_ones_longest_first(self):
        out = self.read(_record(
            _timed("quick()", "0.2"),
            _timed("ledger()", "63.18", "MokumeCoreTests.SceneLedgerTests"),
            _timed("edge()", "5"),
            _timed("bundle()", "145.5", "MokumeCLITests.TemplateBuildTests"),
            _timed("under()", "4.99"),
        ))
        lines = out.splitlines()
        self.assertIn(SLOW_TITLE + " (3 件", lines[0])
        # 合計と、記録の検査時間に占める割合 (213.68 / 218.87)
        self.assertIn("合計 213.7 秒 = 記録の検査時間 218.9 秒の 98%", lines[0])
        self.assertEqual(
            [l.split()[1] for l in lines[1:]],
            [
                "MokumeCLITests.TemplateBuildTests/bundle()",
                "MokumeCoreTests.SceneLedgerTests/ledger()",
                "MokumeCoreTests.CanvasTests/edge()",
            ],
        )
        self.assertEqual(lines[1].split()[0], "145.5s")
        # ちょうど閾値は入り、届かないものは入らない
        self.assertNotIn("under()", out)
        self.assertNotIn("quick()", out)

    def test_writes_the_same_list_to_the_job_summary(self):
        self.read(_record(_timed("bundle()", "145.5"), _timed("quick()", "0.1")))
        md = self.written()
        self.assertIn("### " + SLOW_TITLE + " (1 件)", md)
        self.assertIn("| 145.5 | `MokumeCoreTests.CanvasTests` / `bundle()` |", md)
        self.assertNotIn("quick()", md)
        # 前の step が書いたものを消さずに足す
        self.read(_record(_timed("again()", "9")))
        md = self.written()
        self.assertIn("bundle()", md)
        self.assertIn("again()", md)

    def test_does_not_touch_a_summary_outside_github(self):
        out = self.read(_record(_timed("bundle()", "145.5")), summary=False)
        self.assertIn("bundle()", out)
        self.assertFalse(self.summary.exists())

    def test_the_threshold_is_given_in_seconds(self):
        out = self.read(_record(_timed("a()", "2.5"), _timed("b()", "1.5")), "2")
        self.assertIn("1 本 2 秒以上の検査 (1 件", out)
        self.assertIn("a()", out)
        self.assertNotIn("b()", out)
        # 数でない閾値は、黙って既定へ落とさずに名乗る
        out = self.read(_record(_timed("a()", "9")), "five")
        self.assertIn("閾値は 0 以上の秒数で渡す: 'five'", out)
        self.assertNotIn("a()", out)

    def test_says_none_when_nothing_is_slow(self):
        out = self.read(_record(_timed("a()", "0.1"), _timed("b()", "0.3")))
        self.assertEqual(out.strip(), SLOW_TITLE + "は無い (記録の検査 2 件・合計 0.4 秒)")
        self.assertIn("無い (記録の検査 2 件", self.written())

    def test_names_a_record_it_cannot_read(self):
        """記録が無い・壊れている・中身が無いときに、黙って「長い検査は無い」を出さない。"""
        cases = [
            ("無い", None, "記録が無い"),
            ("空", "", "記録が無い"),
            ("見出しだけ", RECORD_TRUNCATED, "記録が壊れている"),
            ("閉じていない", RECORD_UNCLOSED, "記録が壊れている"),
            ("検査が無い", _record(), "記録に検査が 1 件も無い"),
            # time の綴りが変わった日 (飛ばした検査は今も time を持たない)
            ("time が無い", _record('    <testcase classname="A" name="b()" duration="9" />\n'),
             "記録の検査 1 件のどれも時間 (time) を持たない"),
        ]
        for label, content, reason in cases:
            with self.subTest(label):
                self.summary.unlink(missing_ok=True)
                (self.root / "record.xml").unlink(missing_ok=True)
                out = self.read(content)
                self.assertIn(SLOW_TITLE + "を読めない: " + reason, out)
                self.assertNotIn("は無い", out)
                self.assertIn("読めない: " + reason, self.written())

    def test_skipped_cases_without_time_do_not_hide_the_rest(self):
        skipped = '    <testcase classname="A" name="skipped()">\n      <skipped />\n    </testcase>\n'
        out = self.read(_record(skipped, _timed("slow()", "7")))
        self.assertIn("slow()", out)
        self.assertIn("(1 件", out)

    def test_caps_the_list(self):
        out = self.read(_record(*[_timed("t%d()" % i, str(6 + i)) for i in range(53)]))
        self.assertIn("(53 件", out)
        self.assertIn("ほか 3 件は記録を読む", out)
        self.assertEqual(out.count("s  MokumeCoreTests.CanvasTests/"), 50)
        self.assertIn("ほか 3 件は記録を読む", self.written())

    def test_table_cells_survive_pipes_and_backticks(self):
        self.read(_record(_timed("pick(`a`|b)", "9")))
        self.assertIn("``pick(`a`\\|b)``", self.written())


def _event(kind, **fields):
    payload = {"kind": kind, "messages": [], "version": 0}
    payload.update(fields)
    return json.dumps({"kind": "event", "payload": payload}, ensure_ascii=False)


def _events(*lines, started=True, ended=True):
    out = ([_event("runStarted")] if started else []) + list(lines) + ([_event("runEnded")] if ended else [])
    return "\n".join(out) + "\n"


WHOLE_ID = "MokumeCoreTests.DocumentLoadingTests.slowBody()/DocumentLoadingTests.swift:860:9"
CASES_ID = "MokumeCoreTests.CanvasTests.sizes(n:)/CanvasTests.swift:12:2"


def _case(display_name):
    return {"displayName": display_name, "id": "Parameterized test case ID: argumentIDs: [...]"}


# Swift 6.4 の版 0: 丸ごとの取り消しは testCancelled だけ。理由は _comments
EVENTS_WHOLE = _events(_event("testCancelled", testID=WHOLE_ID, _comments=["5 回とも前提が成り立たなかった"]))
# Swift 6.3.3 の版 0: 同じ testID に、ケースの欄の無い testCaseCancelled も出る (実測)
EVENTS_WHOLE_633 = _events(
    _event("testCancelled", testID=WHOLE_ID, _comments=["5 回とも前提が成り立たなかった"]),
    _event("testCaseCancelled", testID=WHOLE_ID, _comments=["5 回とも前提が成り立たなかった"]),
)
EVENTS_ONE_CASE = _events(
    _event("testCaseCancelled", testID=CASES_ID, _testCase=_case("2"), _comments=["2 は前提が無い"]),
)
# 版 6.3 / 6.4 の書式: 理由 (_comments) とケース (_testCase) の欄が消える
EVENTS_NO_FIELDS = _events(
    _event("testCancelled", testID=WHOLE_ID),
    _event("testCaseCancelled", testID=CASES_ID),
)

CANCELLED_TITLE = "取り消した検査"


class ReadCancelledTest(unittest.TestCase):
    """`read-test-record.py --cancelled` — `Test.cancel` の取り消しを事象の記録から名乗る口 (#3348)。"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.summary = self.root / "summary.md"

    def read(self, content, summary=True):
        path = self.root / "events.jsonl"
        if content is not None:
            path.write_text(content, encoding="utf-8")
        env = dict(os.environ)
        env.pop("GITHUB_STEP_SUMMARY", None)
        if summary:
            env["GITHUB_STEP_SUMMARY"] = str(self.summary)
        proc = subprocess.run(
            ["python3", str(READER), "--cancelled", str(path)],
            capture_output=True, text=True, env=env,
        )
        # 呼ぶ側 (make test) との約束 — 警告だけで、段の終了コードを変えない
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc.stdout

    def written(self):
        return self.summary.read_text(encoding="utf-8") if self.summary.exists() else ""

    def test_names_a_whole_test_with_its_reason(self):
        out = self.read(EVENTS_WHOLE)
        self.assertIn(CANCELLED_TITLE + " 1 件", out.splitlines()[0])
        self.assertIn("%s — 丸ごと — 5 回とも前提が成り立たなかった" % WHOLE_ID, out)
        self.assertNotIn("理由が読めない", out)

    def test_counts_the_swift_633_duplicate_once(self):
        """Swift 6.3.3 が同じ検査に出す testCancelled と testCaseCancelled の両方を、1 件に数える。"""
        out = self.read(EVENTS_WHOLE_633)
        lines = out.splitlines()
        self.assertIn(CANCELLED_TITLE + " 1 件", lines[0])
        self.assertEqual(len([l for l in lines if WHOLE_ID in l]), 1)
        self.assertNotIn("ケース", out)
        self.assertIn("| 丸ごと |", self.written())
        # 順序に依らない (写しが先に来ても、理由は拾って 1 件のまま)
        reordered = _events(
            _event("testCaseCancelled", testID=WHOLE_ID, _comments=["写しの側の理由"]),
            _event("testCancelled", testID=WHOLE_ID),
        )
        out = self.read(reordered)
        self.assertIn(CANCELLED_TITLE + " 1 件", out.splitlines()[0])
        self.assertIn("丸ごと — 写しの側の理由", out)

    def test_names_one_cancelled_case_with_its_name_and_reason(self):
        out = self.read(EVENTS_ONE_CASE)
        self.assertIn(CANCELLED_TITLE + " 1 件", out.splitlines()[0])
        self.assertIn("%s — ケース 2 — 2 は前提が無い" % CASES_ID, out)

    def test_groups_the_cases_of_one_test_by_reason(self):
        out = self.read(_events(
            _event("testCaseCancelled", testID=CASES_ID, _testCase=_case("1"), _comments=["同じ理由"]),
            _event("testCaseCancelled", testID=CASES_ID, _testCase=_case("3"), _comments=["同じ理由"]),
            _event("testCaseCancelled", testID=CASES_ID, _testCase=_case("5"), _comments=["別の理由"]),
        ))
        lines = out.splitlines()
        self.assertIn(CANCELLED_TITLE + " 3 件", lines[0])
        self.assertIn("ケース 1, 3 — 同じ理由", lines[1])
        self.assertIn("ケース 5 — 別の理由", lines[2])

    def test_unreadable_test_ids_are_counted_one_by_one(self):
        """testID の欄が読めない事象は、別々の取り消しでも 1 つの鍵に潰さず 1 件ずつ数える。"""
        out = self.read(_events(
            _event("testCancelled", _comments=["1 つ目"]),
            _event("testCancelled", _comments=["2 つ目"]),
            _event("testCaseCancelled", _testCase=_case("7"), _comments=["3 つ目"]),
            _event("testCancelled", testID="", _comments=["4 つ目"]),
            _event("testCancelled", testID=42, _comments=["5 つ目"]),
        ))
        lines = out.splitlines()
        self.assertIn(CANCELLED_TITLE + " 5 件", lines[0])
        for reason in ("1 つ目", "2 つ目", "4 つ目", "5 つ目"):
            self.assertIn("(testID が読めない) — 丸ごと — " + reason, out)
        self.assertIn("(testID が読めない) — ケース 7 — 3 つ目", out)
        self.assertIn("testID が読めない取り消しが 5 件ある", out)
        self.assertIn("5 件ある", self.written())

    def test_unreadable_test_ids_are_not_folded_into_a_keyed_whole_cancel(self):
        """6.3.3 の写しを畳む照合に、testID の無い事象は入れない (別の取り消しを飲まない)。"""
        out = self.read(_events(
            _event("testCancelled", testID=WHOLE_ID, _comments=["丸ごと"]),
            _event("testCaseCancelled", _testCase=_case("1"), _comments=["testID が無い"]),
        ))
        self.assertIn(CANCELLED_TITLE + " 2 件", out.splitlines()[0])
        self.assertIn("(testID が読めない) — ケース 1 — testID が無い", out)

    def test_a_whole_cancel_swallows_its_cases(self):
        """丸ごとの取り消しの後ろに付く同じ testID のケースは、別に数えない (ケースの欄があっても)。"""
        out = self.read(_events(
            _event("testCancelled", testID=CASES_ID, _comments=["丸ごと"]),
            _event("testCaseCancelled", testID=CASES_ID, _testCase=_case("1"), _comments=["丸ごと"]),
            _event("testCaseCancelled", testID=CASES_ID, _testCase=_case("2"), _comments=["丸ごと"]),
        ))
        self.assertIn(CANCELLED_TITLE + " 1 件", out.splitlines()[0])
        self.assertNotIn("ケース", out)

    def test_other_events_are_not_cancellations(self):
        out = self.read(_events(
            _event("testStarted", testID="A.b()/F.swift:1:1"),
            _event("testSkipped", testID="A.b()/F.swift:1:1", _comments=["skipped"]),
            _event("testEnded", testID="A.b()/F.swift:1:1"),
            _event("testCancelled", testID=WHOLE_ID, _comments=["だけ"]),
        ))
        self.assertIn(CANCELLED_TITLE + " 1 件", out.splitlines()[0])
        self.assertNotIn("A.b()", out)

    def test_names_a_missing_reason_and_case_when_the_fields_are_gone(self):
        """版 6.3 以降の書式 (欄が消えた日) は、件数は数えて、読めないものを読めないと名乗る。"""
        out = self.read(EVENTS_NO_FIELDS)
        self.assertIn(CANCELLED_TITLE + " 2 件", out.splitlines()[0])
        self.assertIn("%s — 丸ごと — 理由が読めない" % WHOLE_ID, out)
        self.assertIn("%s — ケース 名前が読めない 1 件 — 理由が読めない" % CASES_ID, out)
        self.assertIn("2 件は理由の欄 (`_comments`) が無く読めない", out)
        self.assertIn("--event-stream-version 0", out)
        self.assertIn("2 件は理由の欄", self.written())

    def test_writes_the_same_list_to_the_job_summary(self):
        self.read(EVENTS_WHOLE)
        md = self.written()
        self.assertIn("### " + CANCELLED_TITLE + " (1 件)", md)
        self.assertIn("| `%s` | 丸ごと | 5 回とも前提が成り立たなかった |" % WHOLE_ID, md)
        # 前の step が書いたものを消さずに足す
        self.read(EVENTS_ONE_CASE)
        md = self.written()
        self.assertIn(WHOLE_ID, md)
        self.assertIn(CASES_ID, md)

    def test_does_not_touch_a_summary_outside_github(self):
        out = self.read(EVENTS_WHOLE, summary=False)
        self.assertIn(WHOLE_ID, out)
        self.assertFalse(self.summary.exists())

    def test_says_none_when_nothing_was_cancelled(self):
        out = self.read(_events(_event("testStarted", testID="A.b()/F.swift:1:1")))
        # runStarted と testStarted と runEnded の 3 件
        self.assertEqual(out.strip(), CANCELLED_TITLE + "は無い (記録の事象 3 件)")
        self.assertIn("無い (記録の事象 3 件)", self.written())

    def test_names_a_record_it_cannot_read(self):
        """記録が無い・壊れている・書式が変わったときに、黙って「取り消しは無い」を出さない。"""
        cases = [
            ("無い", None, "記録が無い"),
            ("空", "", "記録が無い"),
            ("JSON でない", "this is not json\n", "記録に事象が 1 件も無い (読めない行 1 行)"),
            ("事象が無い", json.dumps({"kind": "test", "payload": {"id": "A.b()/F.swift:1:1"}}) + "\n",
             "記録に事象が 1 件も無い"),
            # 事象の種類の綴りが変わった日 (取り消しの綴りも変わっているかもしれない)
            ("runStarted が無い", _events(_event("testCancelled", testID=WHOLE_ID), started=False),
             "に runStarted が無い"),
        ]
        for label, content, reason in cases:
            with self.subTest(label):
                self.summary.unlink(missing_ok=True)
                (self.root / "events.jsonl").unlink(missing_ok=True)
                out = self.read(content)
                self.assertIn(CANCELLED_TITLE + "を読めない: ", out)
                self.assertIn(reason, out)
                self.assertNotIn("は無い (", out)
                self.assertIn("読めない: ", self.written())

    def test_names_a_record_that_was_cut_off_but_still_lists_what_it_has(self):
        out = self.read(_events(_event("testCancelled", testID=WHOLE_ID, _comments=["理由"]), ended=False))
        self.assertIn(CANCELLED_TITLE + " 1 件", out)
        self.assertIn("runEnded で閉じていない", out)
        self.assertIn("runEnded で閉じていない", self.written())

    def test_names_unreadable_lines_but_still_lists_the_rest(self):
        text = _events(_event("testCancelled", testID=WHOLE_ID, _comments=["理由"]))
        out = self.read(text + '{"kind":"event","payload":{"kind":"testCa\n')
        self.assertIn(CANCELLED_TITLE + " 1 件", out)
        self.assertIn("読めない行が 1 行あった", out)

    def test_table_cells_survive_pipes_and_newlines(self):
        self.read(_events(_event("testCancelled", testID="A.b(`x`|y)/F.swift:1:1", _comments=["a|b\nc"])))
        md = self.written()
        self.assertIn("``A.b(`x`\\|y)/F.swift:1:1``", md)
        self.assertIn("| a\\|b c |", md)

    def test_caps_the_list(self):
        out = self.read(_events(*[
            _event("testCancelled", testID="A.t%d()/F.swift:%d:1" % (i, i), _comments=["理由"]) for i in range(53)
        ]))
        self.assertIn(CANCELLED_TITLE + " 53 件", out)
        self.assertEqual(out.count(" — 丸ごと — "), 50)
        self.assertIn("ほか 3 行は記録を読む", out)


REAL_DROP = (
    "mokume: The GPU dropped the work it had queued, so this frame was never finished: "
    "Caused GPU Hang Error (00000003:kIOGPUCommandBufferCallbackErrorHang)"
    " \u2014 this notice will not be repeated"
)
OTHER_REAL_DROP = REAL_DROP.replace("kIOGPUCommandBufferCallbackErrorHang", "kIOGPUCommandBufferCallbackErrorTimeout")
# SketchRuntime が出す別の行。故意の打ち切り (dropsNextSubmissionForTesting) でも出るので数えない
OUTLET_DROP = (
    "mokume: The GPU dropped the work behind frame 3 (injected for testing), so that frame was not "
    "handed to the outlets: a recording leaves it out (said once)"
)
GPU_DROPPED_TITLE = "GPU の打ち切り"


class ReadGpuDroppedTest(unittest.TestCase):
    """`read-test-record.py --gpu-dropped` — 本物の GPU の打ち切りを検査の出力から名乗る口 (#2275)。

    守るのは 4 つ。(1) 本物の打ち切りの行があれば、要約に件数と理由を名乗る。(2) 数えるのは
    `RenderDevice` が故意でない打ち切りにだけ出す行で、故意の打ち切りでも出る別の行は数えない。
    (3) 無かった回は要約に何も書かない。(4) どの回も終了コードは 0 — job の結論は変えない。
    """

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.summary = self.root / "summary.md"

    def read(self, lines, summary=True):
        path = self.root / "test-log.txt"
        if lines is not None:
            path.write_text("".join(line + "\n" for line in lines), encoding="utf-8")
        env = dict(os.environ)
        env.pop("GITHUB_STEP_SUMMARY", None)
        if summary:
            env["GITHUB_STEP_SUMMARY"] = str(self.summary)
        proc = subprocess.run(
            ["python3", str(READER), "--gpu-dropped", str(path)],
            capture_output=True, text=True, env=env,
        )
        # 呼ぶ側 (render.yml の step) との約束 — 警告だけで、job の終了コードを変えない
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc.stdout

    def written(self):
        return self.summary.read_text(encoding="utf-8") if self.summary.exists() else ""

    def test_names_a_real_drop_with_its_reason_in_the_summary(self):
        out = self.read(["✔ Test x() passed", REAL_DROP, "✔ Suite y passed"])
        self.assertIn(GPU_DROPPED_TITLE + " 1 件", out)
        md = self.written()
        self.assertIn("### %s (1 件)" % GPU_DROPPED_TITLE, md)
        self.assertIn("kIOGPUCommandBufferCallbackErrorHang", md)
        # 絵を読まない検査が緑のまま通ることと、結論を変えないことを言う
        self.assertIn("緑のまま通る", md)
        self.assertIn("job の結論は変えない", md)

    def test_counts_per_reason_most_frequent_first(self):
        out = self.read([REAL_DROP, OTHER_REAL_DROP, REAL_DROP, REAL_DROP])
        self.assertIn(GPU_DROPPED_TITLE + " 4 件", out)
        lines = out.splitlines()
        self.assertIn("3 件", lines[1])
        self.assertIn("ErrorHang", lines[1])
        self.assertIn("1 件", lines[2])
        self.assertIn("ErrorTimeout", lines[2])
        self.assertIn("| 3 | ", self.written())

    def test_does_not_count_the_line_a_deliberate_drop_also_prints(self):
        """故意の打ち切りの検査だけが走った出力では名乗らない。SketchRuntime の行は故意でも出る。"""
        out = self.read(["✔ Test dropsNextSubmission() passed", OUTLET_DROP])
        self.assertNotRegex(out, r"\d+ 件")
        self.assertIn("見つからなかった", out)
        self.assertEqual(self.written(), "")

    def test_writes_nothing_to_the_summary_when_there_is_no_drop(self):
        out = self.read(["✔ Test x() passed", "✔ Suite y passed"])
        self.assertIn("見つからなかった", out)
        self.assertEqual(self.written(), "")

    def test_says_when_the_log_cannot_be_read(self):
        out = self.read(None)  # 検査の出力が無い
        self.assertIn("読めない", out)
        # 黙って空を出すと、見張りが止まっても気付かない
        self.assertIn("読めない", self.written())

    def test_finds_the_line_wherever_it_sits_in_the_row(self):
        """並走する出力が混ざって行頭が崩れても拾う。"""
        self.read(["✔ Test a() passed 12:00:01 " + REAL_DROP])
        self.assertIn("(1 件)", self.written())

    def test_the_line_matches_the_real_message_in_the_sources(self):
        """拾う行は土台の文面の写しなので、本物から外れたら黙って数えなくなる。"""
        swift = (REPO / "Sources" / "MokumeCore" / "Rendering" / "RenderDevice.swift").read_text(encoding="utf-8")
        self.assertIn("The GPU dropped the work it had queued, so this frame was never finished: ", swift)
        self.assertIn("this notice will not be repeated", swift)
        # 故意の打ち切りでは出さない条件。ここが外れたら、故意の打ち切りまで数えることになる
        self.assertIn("droppedForTesting == nil", swift)
        reader = READER.read_text(encoding="utf-8")
        self.assertIn("The GPU dropped the work it had queued, so this frame was never finished: ", reader)


def gate_suites():
    """Makefile の TEST_GATES。"""
    return re.search(r"(?m)^TEST_GATES := (.+)$", MAKEFILE.read_text(encoding="utf-8")).group(1).split()


class GateSuitesTest(unittest.TestCase):
    """門の検査の名前が実在する (#4334)。当たらない `--filter` は、何も走らせずに緑で終わる。"""

    def test_every_gate_names_a_suite_in_Tests(self):
        sources = [p.read_text(encoding="utf-8") for p in (REPO / "Tests").rglob("*.swift")]
        for gate in gate_suites():
            with self.subTest(gate):
                # 入れ子 (`CanvasTests/FrameState`) は、両方の型が同じファイルに現れることを見る
                *outer, name = gate.split("/")
                declared = re.compile(r"\b(?:struct|class|enum|actor) \w*%s\b" % re.escape(name))
                self.assertTrue(
                    any(
                        declared.search(text) and all(re.search(r"\bextension %s\b" % o, text) for o in outer)
                        for text in sources
                    ),
                    f"{gate} という suite が Tests/ に無い。Makefile の TEST_GATES を直す",
                )


class MakeTestTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.work = self.root / "work"
        self.work.mkdir()
        # Makefile は scripts/ を相対で呼ぶ
        (self.work / "scripts").symlink_to(REPO / "scripts")

        self.bin = self.root / "bin"
        self.bin.mkdir()
        self._tool("swift", FAKE_SWIFT)
        for name in ("log", "sysctl", "vm_stat", "uptime", "ps"):
            self._tool(name, FAKE_TOOL)
        # 読むだけの材料に、圧迫を**掛ける**道具を使っていないことを見る見張り
        self.pressure_called = self.root / "memory-pressure-called"
        self._tool("memory_pressure", f"#!/bin/bash\n: > '{self.pressure_called}'\n")

        # 報告の置き場を 2 つ。古い報告 (段の始まりより前) は名前に出てはいけない
        self.reports_user = self.root / "reports-user"
        self.reports_system = self.root / "reports-system"
        self.reports_user.mkdir()
        self.reports_system.mkdir()
        old = self.reports_system / "JetsamEvent-old.ips"
        old.write_text("")
        past = time.time() - 3600
        os.utime(old, (past, past))
        self.new_report = self.reports_user / "swiftpm-testing-helper-new.ips"

        self.record_src = self.root / "fake-record.xml"

    def _tool(self, name, body):
        path = self.bin / name
        path.write_text(body)
        path.chmod(0o755)

    def run_make(self, test_exit, record=None, console="", build_exit=0, fail="", extra_env=None,
                 target="test", make_args=()):
        env = dict(os.environ)
        env.pop("MAKEFLAGS", None)
        env.pop("MFLAGS", None)
        env.update(
            PATH=f"{self.bin}:{env['PATH']}",
            FAKE_CALLS=str(self.root / "swift-calls.txt"),
            FAKE_TEST_EXIT=str(test_exit),
            FAKE_BUILD_EXIT=str(build_exit),
            FAKE_CONSOLE=console,
            FAKE_FAIL=fail,
            FAKE_NEW_REPORT=str(self.new_report),
            MOKUME_DIAGNOSTIC_REPORTS=f"{self.reports_user}:{self.reports_system}",
            # 本物の GPU の枠 (#1898) を使わない。他のセッションが本物の検査で枠を埋めていると、
            # 偽の swift test がそこで待たされる
            MOKUME_GPU_SLOT_DIR=str(self.root / "gpu-slots"),
            MOKUME_GPU_SLOT_LOG=str(self.root / "gpu-slot.jsonl"),
        )
        # CI の hooks-test の中で走っても、本物の job の要約へ書かない (#3194)
        env.pop("GITHUB_STEP_SUMMARY", None)
        env.update(extra_env or {})
        env.pop("FAKE_RECORD", None)
        if record is not None:
            self.record_src.write_text(record, encoding="utf-8")
            env["FAKE_RECORD"] = str(self.record_src)
        with tempfile.TemporaryFile("w+") as out:
            code = subprocess.call(
                ["make", "--no-print-directory", "-f", str(MAKEFILE), target, *make_args],
                cwd=self.work, env=env, stdout=out, stderr=subprocess.STDOUT, timeout=60,
            )
            out.seek(0)
            return code, out.read()

    def evidence_dirs(self):
        base = self.work / ".build" / "test-vanished"
        return sorted(base.iterdir()) if base.exists() else []

    def assert_vanished(self, code, out, form):
        self.assertNotEqual(code, 0, out)
        self.assertIn(VANISHED, out)
        self.assertIn(form, out)
        # 貼り先は原因の Issue
        self.assertIn("#1527", out)
        dirs = self.evidence_dirs()
        self.assertEqual(len(dirs), 1, out)
        # 置き場を名乗る
        self.assertIn(str(dirs[0].relative_to(self.work)), out)
        return dirs[0]

    def assert_not_vanished(self, out):
        self.assertNotIn(VANISHED, out)
        self.assertEqual(self.evidence_dirs(), [], out)

    # --- 名乗る回 -----------------------------------------------------------

    def test_gpu_slot_stopped_by_an_expiry_record_is_not_a_vanished_run(self):
        """gpu-slot が、期限切れの記録 (76) で検査を起こさなかった回は、「消えた」と名乗らない (#2235)。"""
        slots = self.root / "gpu-slots"
        slots.mkdir()
        (slots / "wait-expired.json").write_text("{}", encoding="utf-8")
        code, out = self.run_make(0, record=RECORD_ALL_PASSED)
        # make は recipe の失敗を 2 で返す。gpu-slot の 76 は make の出力に残る
        self.assertNotEqual(code, 0, out)
        self.assertIn("Error 76", out)
        self.assert_not_vanished(out)
        self.assertIn("検査のプロセスは起こされなかった", out)
        self.assertIn("消えた回 (#1527) ではない", out)
        # 検査は起きていない。build は走るが、test は走らない
        calls = (self.root / "swift-calls.txt").read_text()
        self.assertNotIn("--skip-build", calls)

    def test_gpu_slot_that_could_not_get_a_slot_is_not_a_vanished_run(self):
        """gpu-slot が枠を期限まで取れなかった回 (75) も、検査は起きていないので「消えた」と名乗らない (#2235)。"""
        slots = self.root / "gpu-slots"
        slots.mkdir()
        with open(slots / "slot-0.lock", "a+") as held:
            fcntl.flock(held, fcntl.LOCK_EX)  # 枠 1 つを、この検査が握る
            code, out = self.run_make(
                0, record=RECORD_ALL_PASSED,
                extra_env={"MOKUME_GPU_SLOTS": "1", "MOKUME_GPU_SLOT_WAIT": "0.3", "MOKUME_GPU_SLOT_POLL": "0.05"})
        self.assertNotEqual(code, 0, out)
        self.assertIn("Error 75", out)
        self.assert_not_vanished(out)
        self.assertIn("検査のプロセスは起こされなかった", out)
        self.assertIn("枠を期限まで取れなかった", out)
        self.assertIn("消えた回 (#1527) ではない", out)
        self.assertNotIn("--skip-build", (self.root / "swift-calls.txt").read_text())

    def test_no_record(self):
        code, out = self.run_make(1, console="✔ Test draws() passed")
        evidence = self.assert_vanished(code, out, "記録が無い")
        # ビルドと実行の両方の出力が 1 つのログに残る
        log = (evidence / "test-log.txt").read_text()
        self.assertIn("Build complete!", log)
        self.assertIn("✔ Test draws() passed", log)
        self.assertFalse((evidence / "record.xml").exists())

    def test_truncated_record(self):
        code, out = self.run_make(1, record=RECORD_TRUNCATED)
        evidence = self.assert_vanished(code, out, "記録が読めない")
        # 途中までの記録も残す
        self.assertEqual((evidence / "record.xml").read_text(), RECORD_TRUNCATED)

    def test_record_without_failures(self):
        # console に要約が在っても、記録に失敗が無ければ消えた回である (console を読まない)
        code, out = self.run_make(
            1, record=RECORD_ALL_PASSED, console="✔ Test run with 2 tests passed",
        )
        evidence = self.assert_vanished(code, out, "失敗を 1 件も持たない")
        self.assertEqual((evidence / "record.xml").read_text(), RECORD_ALL_PASSED)

    def test_keeps_the_exit_code_of_swift_test(self):
        code, out = self.run_make(3)
        self.assert_vanished(code, out, "記録が無い")
        self.assertIn("Error 3", out)

    def test_collects_the_evidence(self):
        code, out = self.run_make(1)
        evidence = self.assert_vanished(code, out, "記録が無い")
        jetsam = (evidence / "jetsam.txt").read_text()
        self.assertIn("fake-log show", jetsam)
        self.assertIn("memorystatus", jetsam)
        self.assertIn('process == "kernel"', jetsam)
        memory = (evidence / "memory.txt").read_text()
        for tool in ("fake-sysctl", "fake-vm_stat", "fake-uptime"):
            self.assertIn(tool, memory)
        # 圧迫を掛ける道具は使わない (man memory_pressure)
        self.assertFalse(self.pressure_called.exists(), "memory_pressure を起こした")
        self.assertIn("fake-ps", (evidence / "processes.txt").read_text())
        reports = (evidence / "reports.txt").read_text()
        self.assertIn(self.new_report.name, reports)
        self.assertNotIn("JetsamEvent-old.ips", reports)

    # 落ちた場所 (#4411)

    def crash_line(self, signal=11, bundle="mokumePackageTests"):
        return (
            f"error: Process '/usr/libexec/swift/pm/swiftpm-testing-helper --test-bundle-path "
            f"/w/{bundle}.xctest/Contents/MacOS/{bundle} --skip-build /w/{bundle} --testing-library swift-testing' "
            f"exited with unexpected signal code {signal}")

    def crash_report(self, name, seconds=60, **changes):
        """本物の形のレポートを 1 本作る。出してはいけない値には SECRET を入れてある。

        `seconds` は、いまから何秒後に落ちたことにするか (段の始まりより後なら、この回のもの)。
        """
        captured = datetime.datetime.now().astimezone() + datetime.timedelta(seconds=seconds)
        body = {
            "captureTime": captured.strftime("%Y-%m-%d %H:%M:%S.") + "2794" + captured.strftime(" %z"),
            "exception": {"type": "EXC_BAD_ACCESS", "signal": "SIGSEGV",
                          "subtype": "KERN_INVALID_ADDRESS at 0x0000000000000010"},
            "termination": {"namespace": "SIGNAL", "code": 11},
            "osVersion": {"train": "macOS 26.6", "build": "25G1"},
            "parentProc": "Exited process",
            "faultingThread": 1,
            "procPath": "/Users/SECRET/helper", "crashReporterKey": "SECRET", "userID": 501,
            "asi": {"libswiftCore.dylib": ["Fatal error: SECRET"]},
            "threads": [
                {"frames": [{"imageIndex": 0, "imageOffset": 1, "symbol": "main_thread_only"}]},
                {"queue": "com.apple.root.utility-qos.cooperative",
                 "threadState": {"x": [{"value": 1, "symbol": "SECRET"}]},
                 "frames": [
                     {"imageIndex": 0, "imageOffset": 0x9DF4A8},
                     {"imageIndex": 1, "imageOffset": 8, "symbolLocation": 132,
                      "symbol": f"-[{name} endSessionAtSourceTime:]"},
                     {"imageIndex": 2, "imageOffset": 16, "symbolLocation": 4,
                      "symbol": "MovieFile.finish(lastFrameAt:)",
                      "sourceFile": "/Users/SECRET/MovieFile.swift", "sourceLine": 681},
                     {"imageIndex": 3, "imageOffset": 32, "symbolLocation": 8, "symbol": "run"},
                 ]},
            ],
            "usedImages": [
                {"name": "MediaToolbox", "path": "/System/MediaToolbox"},
                {"name": "AVFCore", "path": "/System/AVFCore"},
                {"name": "mokumePackageTests", "path": "/Users/SECRET/mokumePackageTests"},
                {"path": "/Users/SECRET/Unnamed"},
            ],
        }
        body.update(changes)
        path = self.root / f"swiftpm-testing-helper-{name}.ips"
        path.write_text(json.dumps({"app_name": "SECRET"}) + "\n" + json.dumps(body, indent=2))
        return path

    def run_crashed(self, *there, late=None, delay="", wait="0", console=None, target="test", record=RECORD_TRUNCATED):
        """`there` は落ちた時点で在るレポート、`late` は `delay` 秒遅れて書かれるレポート。"""
        for report in there:
            shutil.copy(report, self.reports_user)
        env = {"FAKE_NEW_REPORT": "", "MOKUME_CRASH_REPORT_WAIT": wait, "FAKE_REPORT_DELAY": delay}
        if late is not None:
            env["FAKE_REPORT"] = str(late)
            env["FAKE_REPORT_TO"] = str(self.reports_user / late.name)
        code, out = self.run_make(
            1, record=record, console=console or self.crash_line(), extra_env=env, target=target)
        self.assertNotEqual(code, 0, out)
        # ログは誰でも読める。パス・識別子・レジスタ・プログラムが残した文は、どの回でも出さない
        self.assertNotIn("SECRET", out)
        return out

    def test_prints_where_the_process_crashed(self):
        out = self.run_crashed(self.crash_report("ours"))
        evidence = self.assert_vanished(1, out, "記録が読めない")
        for line in (
            "落ちた場所 (mokumePackageTests・signal 11): swiftpm-testing-helper-ours.ips",
            "EXC_BAD_ACCESS · SIGSEGV · KERN_INVALID_ADDRESS at 0x0000000000000010",
            "macOS 26.6 (25G1)",
            "落ちたスレッド: 1 (com.apple.root.utility-qos.cooperative)",
            "0  MediaToolbox  0x9df4a8",
            "1  AVFCore  -[ours endSessionAtSourceTime:] + 132",
            "2  mokumePackageTests  MovieFile.finish(lastFrameAt:) + 4 (MovieFile.swift:681)",
            "3  Unnamed  run + 8",
        ):
            self.assertIn(line, out)
            self.assertIn(line, (evidence / "crash.txt").read_text())
        # 落ちていないスレッドは出さない
        self.assertNotIn("main_thread_only", out)

    def test_every_recipe_that_runs_the_tests_prints_where_the_process_crashed(self):
        # recipe を足したら、ここにも足す
        recipes = re.findall(r"^([\w-]+):(?:(?!\n\n)[\s\S])*?-- swift test", MAKEFILE.read_text(), re.M)
        self.assertEqual(
            sorted(recipes), ["test", "test-geometry-exploration", "test-release", "test-tsan"])
        for target in recipes:
            with self.subTest(target=target):
                out = self.run_crashed(self.crash_report("ours"), target=target)
                self.assertIn("1  AVFCore  -[ours endSessionAtSourceTime:] + 132", out)

    def test_waits_for_a_report_and_does_not_take_another_one_meanwhile(self):
        # 本物は落ちて数秒後に書かれる。先に在る別のレポートを、この回のものとして出さない
        others = [
            # exit test の子は、わざと落ちる (GPU のある機械では毎回残る)
            self.crash_report("child", parentProc="swiftpm-testing-helper"),
            self.crash_report("othersignal", termination={"namespace": "SIGNAL", "code": 5}),
            self.crash_report("otherproject", usedImages=[{"name": "OtherTests"}] * 4),
            # 前の回のもの。写したので、変更時刻は新しい (OS も後から動かす)
            self.crash_report("stale", seconds=-3600),
        ]
        out = self.run_crashed(*others, late=self.crash_report("ours"), delay="2", wait="30")
        self.assertIn("-[ours endSessionAtSourceTime:]", out)
        for name in ("child", "othersignal", "otherproject", "stale"):
            self.assertNotIn(name, out)

    def test_names_a_missing_report(self):
        out = self.run_crashed()
        self.assertIn("分からない — この回のクラッシュレポートが見つからない", out)
        self.assertIn("Error 1", out)

    def test_goes_on_when_the_report_has_another_form(self):
        out = self.run_crashed(self.crash_report("ours", faultingThread=9))
        self.assertIn("(ここから読めない: IndexError)", out)
        for changes in ({"termination": None}, {"captureTime": "?"}, {"usedImages": 3}):
            with self.subTest(changes=changes):
                out = self.run_crashed(self.crash_report("ours", **changes))
                self.assertIn("この回のクラッシュレポートが見つからない", out)

    def test_does_not_wait_for_a_report_that_is_never_written(self):
        # 待つ秒数を run_make の期限 (60 秒) より長くしてあるので、待てば検査が落ちる
        for console, said in ((self.crash_line(9), True), ("何も名乗らずに消えた", False)):
            with self.subTest(console=console):
                out = self.run_crashed(
                    self.crash_report("child", parentProc="swiftpm-testing-helper"), console=console, wait="300")
                self.assertEqual("レポートが書かれないので、分からない" in out, said, out)
                self.assertNotIn("endSessionAtSourceTime", out)

    def test_an_ordinary_failure_prints_no_crash(self):
        out = self.run_crashed(self.crash_report("ours"), console="✘ Test clears() failed", record=RECORD_ONE_FAILED)
        self.assertNotIn("落ちた場所", out)

    def test_names_what_it_could_not_collect_and_goes_on(self):
        code, out = self.run_make(1, fail="log vm_stat")
        evidence = self.assert_vanished(code, out, "記録が無い")
        self.assertIn("採れなかった", out)
        self.assertIn("log show", out)
        self.assertIn("vm_stat", out)
        # 残りは採れている
        self.assertIn("fake-ps", (evidence / "processes.txt").read_text())
        self.assertIn("fake-sysctl", (evidence / "memory.txt").read_text())
        self.assertIn(self.new_report.name, (evidence / "reports.txt").read_text())

    def test_names_an_unreadable_report_directory(self):
        shutil.rmtree(self.reports_system)
        code, out = self.run_make(1)
        evidence = self.assert_vanished(code, out, "記録が無い")
        self.assertIn("採れなかった", out)
        self.assertIn(str(self.reports_system), out)
        self.assertIn(self.new_report.name, (evidence / "reports.txt").read_text())

    def test_a_rerun_does_not_overwrite_the_evidence(self):
        self.run_make(1, console="一度目")
        self.run_make(1, console="二度目")
        dirs = self.evidence_dirs()
        self.assertEqual(len(dirs), 2)
        logs = sorted((d / "test-log.txt").read_text() for d in dirs)
        self.assertTrue(any("一度目" in t for t in logs), logs)
        self.assertTrue(any("二度目" in t for t in logs), logs)

    # 0 で終わった回 (#1688)。段の赤は swift test ではなく記録から来る

    def test_zero_exit_with_header_only_record(self):
        self.assertEqual(len(RECORD_TRUNCATED.encode()), 52)
        code, out = self.run_make(0, record=RECORD_TRUNCATED, console="✔ Test run with 2 tests passed")
        evidence = self.assert_vanished(code, out, "記録が読めない")
        self.assertIn("swift test の終了コード 0", out)
        self.assertEqual((evidence / "record.xml").read_text(), RECORD_TRUNCATED)
        self.assertIn("swift test の終了コード: 0", (evidence / "summary.txt").read_text())

    def test_zero_exit_with_unclosed_record(self):
        self.assertNotIn("</testsuites>", RECORD_UNCLOSED)
        self.assertIn("<testcase", RECORD_UNCLOSED)
        code, out = self.run_make(0, record=RECORD_UNCLOSED)
        evidence = self.assert_vanished(code, out, "記録が読めない")
        self.assertEqual((evidence / "record.xml").read_text(), RECORD_UNCLOSED)

    def test_zero_exit_without_record(self):
        # SwiftPM が --xunit-output の綴りを変えた回もこの形になるので、その案内も添える
        code, out = self.run_make(0)
        self.assert_vanished(code, out, "記録が無い")
        self.assertIn("綴り", out)

    # --- 名乗らない回 -------------------------------------------------------

    def test_ordinary_failure(self):
        # 要約の無い console でも、記録に失敗があれば普通の赤である
        code, out = self.run_make(1, record=RECORD_ONE_FAILED, console="✘ Test clears() failed")
        self.assertNotEqual(code, 0, out)
        self.assert_not_vanished(out)

    def test_build_error(self):
        code, out = self.run_make(1, build_exit=1)
        self.assertNotEqual(code, 0, out)
        self.assertIn("組めなかった", out)
        self.assert_not_vanished(out)

    def test_green(self):
        # 0 で終わり、記録が閉じていて失敗が 0 件。console に要約が無くても緑である
        code, out = self.run_make(0, record=RECORD_ALL_PASSED)
        self.assertEqual(code, 0, out)
        self.assert_not_vanished(out)


    # --- 絞り込み (#4334) ---------------------------------------------------

    def test_filter_always_adds_the_gate_suites(self):
        self.run_make(0, record=RECORD_ALL_PASSED, make_args=["TEST_FILTER=ShapeTests|CanvasTests/Blending"])
        build, test = (self.root / "swift-calls.txt").read_text().splitlines()
        self.assertNotIn("--filter", build)
        pattern = re.search(r"--filter (\S+)", test).group(1).split("|")
        self.assertEqual(pattern, ["ShapeTests", "CanvasTests/Blending", *gate_suites()])
        self.assertIn("--xunit-output", test)

    def test_without_a_filter_every_test_runs(self):
        for args in ([], ["TEST_FILTER="], ["TEST_FILTER= "]):
            with self.subTest(args):
                self.run_make(0, record=RECORD_ALL_PASSED, make_args=args)
                calls = self.root / "swift-calls.txt"
                self.assertNotIn("--filter", calls.read_text())
                calls.unlink()

    # --- 1 本で長い検査 (#3194) ---------------------------------------------

    def test_names_the_slow_tests_at_the_end_of_a_green_run(self):
        record = _record(_timed("draws()", "0.1"), _timed("bundles()", "145.5", "MokumeCLITests.TemplateBuildTests"))
        summary = self.root / "summary.md"
        code, out = self.run_make(0, record=record, extra_env={"GITHUB_STEP_SUMMARY": str(summary)})
        self.assertEqual(code, 0, out)
        lines = out.rstrip().splitlines()
        at = next(i for i, l in enumerate(lines) if SLOW_TITLE in l)
        self.assertIn(SLOW_TITLE + " (1 件", lines[at])
        self.assertIn("145.5s  MokumeCLITests.TemplateBuildTests/bundles()", lines[at + 1])
        self.assertIn("| 145.5 | `MokumeCLITests.TemplateBuildTests` / `bundles()` |", summary.read_text())

    def test_the_threshold_comes_from_the_make_variable(self):
        record = _record(_timed("draws()", "2"))
        code, out = self.run_make(0, record=record, extra_env={"TEST_SLOW_SECONDS": "1"})
        self.assertEqual(code, 0, out)
        self.assertIn("1 本 1 秒以上の検査 (1 件", out)

    def test_names_the_slow_tests_without_changing_a_red_exit(self):
        record = _record(_timed("bundles()", "145.5"), FAILED_CASE)
        code, out = self.run_make(1, record=record)
        self.assertNotEqual(code, 0, out)
        self.assertIn("Error 1", out)
        self.assertIn(SLOW_TITLE + " (1 件", out)
        self.assertIn("bundles()", out)
        self.assert_not_vanished(out)

    # --- 取り消した検査 (#3348) ---------------------------------------------

    def test_names_the_cancelled_tests_at_the_end_of_a_green_run(self):
        code, out = self.run_make(0, record=RECORD_ALL_PASSED, extra_env={"FAKE_EVENTS": self.events(EVENTS_WHOLE_633)})
        self.assertEqual(code, 0, out)
        lines = out.rstrip().splitlines()
        self.assertIn(CANCELLED_TITLE + " 1 件", lines[-2])
        self.assertIn("%s — 丸ごと — 5 回とも前提が成り立たなかった" % WHOLE_ID, lines[-1])
        self.assert_not_vanished(out)

    def test_asks_swift_for_the_event_stream_in_version_zero(self):
        """理由とケースの名前は版 0 にしか無いので、版を渡す。置き場は段の中で消してから走る。"""
        self.run_make(0, record=RECORD_ALL_PASSED, extra_env={"FAKE_EVENTS": self.events(EVENTS_WHOLE)})
        calls = (self.root / "swift-calls.txt").read_text()
        self.assertIn("--skip-build --xunit-output .build/test-results.xml"
                      " --event-stream-output-path .build/test-events.jsonl --event-stream-version 0", calls)

    def test_names_the_cancelled_tests_in_a_red_run_without_changing_the_exit(self):
        code, out = self.run_make(
            1, record=RECORD_ONE_FAILED, extra_env={"FAKE_EVENTS": self.events(EVENTS_ONE_CASE)},
        )
        self.assertNotEqual(code, 0, out)
        self.assertIn("Error 1", out)
        self.assertIn("%s — ケース 2 — 2 は前提が無い" % CASES_ID, out)
        self.assert_not_vanished(out)

    def test_does_not_read_the_event_record_of_the_previous_run(self):
        """今回の swift が事象の記録を書かなかった回に、前の回の取り消しを名乗らない。"""
        build = self.work / ".build"
        build.mkdir(exist_ok=True)
        (build / "test-events.jsonl").write_text(EVENTS_WHOLE, encoding="utf-8")
        code, out = self.run_make(0, record=RECORD_ALL_PASSED)
        self.assertEqual(code, 0, out)
        self.assertIn(CANCELLED_TITLE + "を読めない: 記録が無い", out)
        self.assertNotIn(WHOLE_ID, out)

    def test_says_when_nothing_was_cancelled_without_changing_the_exit(self):
        code, out = self.run_make(0, record=RECORD_ALL_PASSED, extra_env={"FAKE_EVENTS": self.events(_events())})
        self.assertEqual(code, 0, out)
        self.assertIn(CANCELLED_TITLE + "は無い", out)

    # --- release と TSan の段も同じ配線 (#3348) -----------------------------

    STAGES = [
        # (target, make の引数, 事象の記録の置き場, xunit の記録)
        ("test-release", ["TEST_RELEASE_ARGS=--filter Fake"], ".build/test-events-release.jsonl",
         ".build/test-results-release-swift-testing.xml"),
        ("test-tsan", ["TEST_TSAN_ARGS=--filter Fake"], ".build/test-events-tsan.jsonl",
         ".build/test-results-tsan-swift-testing.xml"),
    ]

    def test_release_and_tsan_name_the_cancelled_tests_in_a_green_run(self):
        for target, args, events, _ in self.STAGES:
            with self.subTest(target):
                code, out = self.run_make(0, record=RECORD_ALL_PASSED, target=target, make_args=args,
                                          extra_env={"FAKE_EVENTS": self.events(EVENTS_WHOLE_633)})
                self.assertEqual(code, 0, out)
                self.assertIn(CANCELLED_TITLE + " 1 件", out)
                self.assertIn("%s — 丸ごと — 5 回とも前提が成り立たなかった" % WHOLE_ID, out)

    def test_release_and_tsan_name_the_cancelled_tests_in_a_red_run_without_changing_the_exit(self):
        for target, args, events, _ in self.STAGES:
            with self.subTest(target):
                code, out = self.run_make(1, record=RECORD_ONE_FAILED, target=target, make_args=args,
                                          extra_env={"FAKE_EVENTS": self.events(EVENTS_ONE_CASE)})
                self.assertNotEqual(code, 0, out)
                self.assertIn("Error 1", out)
                self.assertIn("%s — ケース 2 — 2 は前提が無い" % CASES_ID, out)

    def test_release_and_tsan_ask_swift_for_their_own_event_stream_in_version_zero(self):
        for target, args, events, _ in self.STAGES:
            with self.subTest(target):
                self.run_make(0, record=RECORD_ALL_PASSED, target=target, make_args=args,
                              extra_env={"FAKE_EVENTS": self.events(EVENTS_WHOLE)})
                calls = (self.root / "swift-calls.txt").read_text()
                self.assertIn("--event-stream-output-path %s --event-stream-version 0" % events, calls)
                (self.root / "swift-calls.txt").unlink()

    def test_release_and_tsan_do_not_read_another_runs_or_stages_event_record(self):
        """前の回の記録・別の段 (make test) の記録を、この段の取り消しとして名乗らない。"""
        for target, args, events, _ in self.STAGES:
            with self.subTest(target):
                build = self.work / ".build"
                build.mkdir(exist_ok=True)
                for stale in (events, ".build/test-events.jsonl"):
                    (self.work / stale).write_text(EVENTS_WHOLE, encoding="utf-8")
                code, out = self.run_make(0, record=RECORD_ALL_PASSED, target=target, make_args=args)
                self.assertEqual(code, 0, out)
                self.assertIn(CANCELLED_TITLE + "を読めない: 記録が無い", out)
                self.assertNotIn(WHOLE_ID, out)

    def events(self, content):
        path = self.root / "fake-events.jsonl"
        path.write_text(content, encoding="utf-8")
        return str(path)


if __name__ == "__main__":
    unittest.main()
