#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""scripts/mutate.py の検査 (#3221)。

道具は検査の検証力を測る物差しなので、物差しが黙って甘くなる形を 1 件ずつ押さえる:

- **候補はコメントと文字列の中から作らない・変わっていない行から作らない**
- **もとから赤い検査を「殺した」に数えない** (変異なしの回の失敗を差し引く)
- **abort・build の失敗・当たらない原文は `invalid`、期限越えは `timeout`** — どれも点数の分母に入れない
- **関連の suite で検査が飛んだ生き残りは `unevaluated`** — GPU の無い機械で「殺せなかった」と言わない
- **狭い集合で生き残っても、target 全体へ広げてから `survived` と言う**
- **帰属の「単独」は、その提案の検査だけが殺したときだけ数える。表が無い回は名乗る**
- **記録が無い・読めない・形が違う回の要約は `unreadable` で、「生き残り 0」と出さない**
- **回した後、原文は 1 バイトも変わっていない** (書き戻しの退行は人の変更を消す)

`swift` は偽の実行ファイル (下の FAKE_SWIFT) に差し替える。偽物は原文を読んで、どの変異が当たって
いるかで xunit を書き分ける。実行は make hooks-test (CI もこれを呼ぶ)。
"""

import contextlib
import importlib.util
import io
import json
import os
import re
import resource
import signal
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "mutate.py"

spec = importlib.util.spec_from_file_location("mutate", SCRIPT)
mutate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mutate)

LIBRARY = textwrap.dedent("""\
    // 比較 a >= b はコメントの中なので候補にしない
    func admits(_ x: Double) -> Bool {
        guard x.isFinite, x >= 0 else { return false }
        let label = "x >= 0 は文字列の中"
        return label.isEmpty == false
    }
    """)

# 偽の swift。Sources/Lib/Lib.swift の原文で振る舞いを決める:
#   `x > 0` / `true else`  → GuardTests/rejectsNegative が赤 (殺す)
#   `BREAK`                → build が落ちる
#   `HANG`                 → build が止まる
#   `CRASH`                → test が記録を残さず 134 で終わる
#   `SKIPPY`               → GuardTests が飛ぶ (GPU の無い機械の形)
#   `isEmpty != false` / `isEmpty == true`
#                          → GuardTests は緑のまま、OtherTests/far が赤 (target 全体でだけ殺す)
#   `CANCELLED`            → GuardTests が Test.cancel で取り消される (xunit では passed のまま・事象の記録にだけ載る)
#   `OTHERCANCEL`          → 関連でない OtherTests が取り消される
#   `UNKEYEDCANCEL`        → testID の欄が無い取り消しが出る
#   `NOEVENTS`             → 事象の記録を書かない
#   `SLOWBASE`             → どの build も 60 秒かかる (変異なしの基準が期限を越える形)
#   `BADNARROW`            → GuardTests だけを絞った filter の test が記録を残さず落ちる (その filter の基準が成り立たない)
#   いつでも               → BrokenTests/always が赤 (もとから赤い検査)
FAKE_SWIFT = textwrap.dedent("""\
    #!/usr/bin/env python3
    import json, os, re, subprocess, sys, time
    from pathlib import Path
    args = sys.argv[1:]
    source = Path("Sources/Lib/Lib.swift").read_text()
    if args[:2] == ["package", "dump-package"]:
        print(json.dumps({"targets": [
            {"name": "Lib", "type": "regular", "dependencies": []},
            {"name": "LibTests", "type": "test", "dependencies": [{"byName": ["Lib", None]}]}]}))
        sys.exit(0)
    if args[0] == "build":
        if "HANG" in source and "FAKE_SWIFT_PID" in os.environ:
            mark = Path(os.environ["FAKE_SWIFT_PID"])  # 眠る直前に pid を名乗る。書きかけを読ませないよう改名で置く
            grand = subprocess.Popen(["sleep", "60"], start_new_session=True)  # SwiftPM と同じく別のグループの孫
            mark.with_suffix(".draft").write_text("%d %d" % (os.getpid(), grand.pid))
            mark.with_suffix(".draft").rename(mark)
        if "HANG" in source or "SLOWBASE" in source:
            time.sleep(60)
        sys.exit(1 if "BREAK" in source else 0)
    if args[0] == "test":
        if "CRASH" in source:
            sys.exit(134)
        pattern = args[args.index("--filter") + 1]
        if "BADNARROW" in source and "GuardTests" in pattern:
            sys.exit(134)
        base = args[args.index("--xunit-output") + 1]
        cases = [("LibTests.GuardTests", "rejectsNegative()"), ("LibTests.OtherTests", "far()"),
                 ("LibTests.BrokenTests", "always()")]
        rows = []
        for classname, name in cases:
            if not re.search(pattern, classname + "/" + name):
                continue
            body = ""
            if classname.endswith("BrokenTests"):
                body = '<failure message="always red"/>'
            elif classname.endswith("GuardTests") and "SKIPPY" in source:
                body = "<skipped>GPU が無い</skipped>"
            elif classname.endswith("GuardTests") and ("x > 0" in source or "true else" in source):
                body = '<failure message="admitted -1"/>'
            elif classname.endswith("OtherTests") and ("isEmpty != false" in source or "isEmpty == true" in source):
                body = '<failure message="far away"/>'
            rows.append('<testcase classname="%s" name="%s">%s</testcase>' % (classname, name, body))
        events_path = args[args.index("--event-stream-output-path") + 1] if "--event-stream-output-path" in args else None
        if events_path and "NOEVENTS" not in source:
            def event(kind, **fields):
                payload = {"kind": kind, "messages": [], "version": 0}
                payload.update(fields)
                return json.dumps({"kind": "event", "payload": payload})
            guard = "LibTests.GuardTests/rejectsNegative()/GuardTests.swift:2:5"
            other = "LibTests.OtherTests/far()/OtherTests.swift:1:1"
            lines = [event("runStarted")]
            if "CANCELLED" in source:
                lines.append(event("testCancelled", testID=guard, _comments=["前提が成り立たない"]))
            if "OTHERCANCEL" in source:
                lines.append(event("testCancelled", testID=other, _comments=["別の前提"]))
            if "UNKEYEDCANCEL" in source:
                lines.append(event("testCancelled", _comments=["どの検査か分からない"]))
            lines.append(event("runEnded"))
            Path(events_path).write_text("\\n".join(lines) + "\\n")
        record = base[:-len(".xml")] + "-swift-testing.xml"
        Path(record).write_text('<?xml version="1.0"?><testsuites><testsuite name="TestResults">'
                                + "".join(rows) + "</testsuite></testsuites>")
        sys.exit(1 if any("failure" in r for r in rows) else 0)
    sys.exit(2)
    """)

GUARD_TEST = textwrap.dedent("""\
    @Suite struct GuardTests {
        @Test func rejectsNegative() { #expect(!admits(-1)) }
    }
    """)


def git(repo, *args):
    """使い捨てのリポジトリの git。手元の署名設定を継がない (temp_repo_signing_test)。"""
    subprocess.run(["git", "-c", "commit.gpgsign=false", "-c", "user.name=t", "-c", "user.email=t@example.com",
                    "-C", str(repo), *args], check=True, capture_output=True)


class Package:
    """偽の swift と、Lib・LibTests を持つ使い捨てのリポジトリ。"""

    def __init__(self, root):
        self.root = Path(root)
        self.repo = self.root / "repo"
        (self.repo / "Sources" / "Lib").mkdir(parents=True)
        (self.repo / "Tests" / "LibTests").mkdir(parents=True)
        (self.repo / "Tests" / "LibTests" / "GuardTests.swift").write_text(GUARD_TEST)
        (self.repo / "Tests" / "LibTests" / "OtherTests.swift").write_text("@Suite struct OtherTests {}\n")
        self.library = self.repo / "Sources" / "Lib" / "Lib.swift"
        self.library.write_text("func admits(_ x: Double) -> Bool { false }\n")
        git(self.repo, "init", "-q")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-qm", "base")
        self.library.write_text(LIBRARY)
        git(self.repo, "commit", "-qam", "change")
        self.swift = self.root / "swift"
        self.swift.write_text(FAKE_SWIFT)
        self.swift.chmod(0o755)

    def bundle(self, mutants):
        path = self.root / "bundle.json"
        path.write_text(json.dumps({"version": 1, "mutants": mutants}))
        return str(path)

    def arguments(self, *args):
        return ["run", "--repo", str(self.repo), "--out", str(self.root / "result.json"),
                "--no-gpu-slot", "--work", str(self.root / "work"), *args]

    def result(self):
        out = self.root / "result.json"
        return json.loads(out.read_text()) if out.exists() else None

    def run(self, *args, timeout=300):
        env = dict(os.environ, MOKUME_MUTATE_SWIFT=str(self.swift))
        env.pop("GITHUB_STEP_SUMMARY", None)
        result = subprocess.run([sys.executable, str(SCRIPT), *self.arguments(*args)],
                                capture_output=True, text=True, env=env, timeout=timeout)
        return result, self.result()

    def run_with_limits(self, limit, *args):
        """この場で回し、偽の swift を起こす期限だけを `limit(原文, コマンド, 渡された秒数)` で決める。

        期限を越える側を、本物の時間と偽の swift の速さの競争にしない (#4380)。負荷で起動が何秒遅れても、
        越えるのは `limit` が決めた回だけになる。殺すのも結末を数えるのも本物の道を通る。
        """
        real = mutate.run_limited

        def limited(command, cwd, seconds, log):
            return real(command, cwd, limit(self.library.read_text(), command, seconds), log)

        errors = io.StringIO()
        with mock.patch.object(mutate, "run_limited", limited), \
                mock.patch.dict(os.environ, MOKUME_MUTATE_SWIFT=str(self.swift)), \
                contextlib.redirect_stderr(errors):
            code = mutate.main(["mutate.py", *self.arguments(*args)])
        return code, errors.getvalue(), self.result()


def mutant(ident, find, replace, **extra):
    return {"id": ident, "file": "Sources/Lib/Lib.swift", "find": find, "replace": replace, **extra}


class CandidatesTest(unittest.TestCase):
    def test_comments_and_strings_are_not_candidates(self):
        found = mutate.file_candidates("Lib.swift", LIBRARY, set(range(1, 7)))
        self.assertEqual(sorted({c["line"] for c in found}), [3, 5], found)
        self.assertNotIn(1, {c["line"] for c in found})
        self.assertNotIn(4, {c["line"] for c in found})

    def test_a_guard_clause_can_be_removed(self):
        found = mutate.file_candidates("Lib.swift", LIBRARY, {3})
        mutated = {c["operator"]: c["mutated"].strip() for c in found}
        self.assertEqual(mutated["condition -> true"], "guard x.isFinite, true else { return false }")
        self.assertEqual(mutated[">= -> >"], "guard x.isFinite, x > 0 else { return false }")

    def test_arguments_bindings_and_generics_are_not_clauses(self):
        text = "let a = f(x >= 0)\nlet b: Array<Int> = []\nfunc g() -> Int { 0 }\nif let c = d, c >= 1 {}\n"
        found = mutate.file_candidates("A.swift", text, {1, 2, 3, 4})
        self.assertNotIn("condition -> true", {c["operator"] for c in found if c["line"] in (1, 2, 3)})
        self.assertEqual({c["line"] for c in found if c["line"] in (2, 3)}, set(), found)
        clause = [c["mutated"] for c in found if c["line"] == 4 and c["operator"] == "condition -> true"]
        self.assertEqual(clause, ["if let c = d, true {}"])

    def test_only_lines_the_range_added_become_candidates(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            env = dict(os.environ, MOKUME_MUTATE_SWIFT=str(package.swift))
            out = subprocess.run([sys.executable, str(SCRIPT), "candidates", "--repo", str(package.repo),
                                  "--since", "HEAD"], capture_output=True, text=True, env=env, check=True)
            self.assertEqual(json.loads(out.stdout), [])
            out = subprocess.run([sys.executable, str(SCRIPT), "candidates", "--repo", str(package.repo),
                                  "--since", "HEAD~1"], capture_output=True, text=True, env=env, check=True)
            lines = {c["line"] for c in json.loads(out.stdout)}
            self.assertEqual(lines, {3, 5})

    def test_round_robin_spreads_the_budget_over_files(self):
        self.assertEqual(mutate.round_robin([[1, 2, 3], [4], [5, 6]]), [1, 4, 5, 2, 6, 3])


class BundleTest(unittest.TestCase):
    """束の形と、原文が `Sources/` に 1 回ずつ当たること。当たらない変異は定期の job で `invalid (anchor)` と
    名乗るが、PR で見ないと次の日まで気付かない (2983 の原文が 2 回当たっていたのを見逃した)。"""

    def test_the_bundle_is_readable_and_ids_are_unique(self):
        mutants = mutate.load_bundle(REPO / "Tests" / "mutation-bundle.json")
        ids = [m["id"] for m in mutants]
        self.assertEqual(len(ids), len(set(ids)))
        for m in mutants:
            self.assertTrue((REPO / m["file"]).is_file(), m["id"])
            self.assertNotEqual(m["find"], m["replace"], m["id"])
            self.assertIsInstance(m.get("gpu"), bool, m["id"])

    def test_every_find_hits_the_tree_exactly_once(self):
        # 読むだけ (GPU も swift も要らない)。当たらない・2 回以上当たる原文は、回す前にここで赤にする
        for m in mutate.load_bundle(REPO / "Tests" / "mutation-bundle.json"):
            text = (REPO / m["file"]).read_text(encoding="utf-8")
            mutated, reason = mutate.apply(text, m)
            self.assertIsNotNone(mutated, f"{m['id']}: {reason}")

    def test_an_anchor_that_hits_twice_or_not_at_all_is_named(self):
        self.assertEqual(mutate.apply("a a", {"find": "a", "replace": "b"})[0], None)
        self.assertEqual(mutate.apply("c", {"find": "a", "replace": "b"})[0], None)
        self.assertEqual(mutate.apply("a c", {"find": "a", "replace": "b"})[0], "b c")

    def test_a_misshapen_bundle_is_refused(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "bundle.json"
            path.write_text(json.dumps({"version": 1, "mutants": [{"id": "a", "file": "f"}]}))
            with self.assertRaises(ValueError):
                mutate.load_bundle(path)


class TopLevelSuiteTest(unittest.TestCase):
    """関連の suite を選ぶ正規表現が、修飾子の付いた宣言を落とさない (#4341)。"""

    def names(self, text):
        return mutate.TOP_LEVEL_SUITE.findall(text)

    def test_modifiers_in_any_order_are_skipped(self):
        for declaration in ("struct", "nonisolated struct", "nonisolated final class", "final class",
                            "public nonisolated struct", "nonisolated public struct",
                            "private nonisolated final class", "nonisolated(unsafe) struct",
                            "@MainActor final class", "@Suite nonisolated struct"):
            self.assertEqual(self.names(f"{declaration} ATests {{"), ["ATests"], declaration)
        self.assertEqual(self.names('@Suite("x")\nnonisolated struct ATests {'), ["ATests"])
        self.assertEqual(self.names('@Suite("x", .serialized)\n@MainActor\nnonisolated struct ATests {'), ["ATests"])

    def test_imports_nested_types_and_other_declarations_are_not_suites(self):
        for line in ("import struct Foundation.Date", "@testable import struct Foo.Bar", "public import struct Foo.Bar"):
            self.assertEqual(self.names(line + "\n"), [], line)
        self.assertEqual(self.names("    nonisolated struct Inner {"), [])
        self.assertEqual(self.names("func write(_ bytes: [UInt8], extension suffix: String) {"), [])

    def test_a_file_without_tests_adds_no_suite(self):
        """補助の型だけのファイルを関連にすると、絞った段が 1 件も走らず、基準が成り立たない回になる。"""
        with tempfile.TemporaryDirectory() as root:
            tests = Path(root) / "Tests" / "LibTests"
            tests.mkdir(parents=True)
            (tests / "Helper.swift").write_text("// @Test は無い\nnonisolated struct Helper { let used = admits(1) }\n")
            self.assertEqual(mutate.suites_mentioning(Path(root), ["LibTests"], ["admits"]), [])
            (tests / "GuardTests.swift").write_text(GUARD_TEST)
            self.assertEqual(mutate.suites_mentioning(Path(root), ["LibTests"], ["admits"]), ["LibTests.GuardTests"])

    def test_every_top_level_type_in_the_tests_is_found(self):
        # 緩い読み (行頭から始まる行のどこかに型の宣言がある) と比べる。`@Suite` の数と
        # 比べないのは、`@Test` だけを持つ型も suite だから
        missed, seen = [], 0
        for path in sorted((REPO / "Tests").rglob("*.swift")):
            text = path.read_text(encoding="utf-8")
            found = set(self.names(text))
            for line in mutate.blank_comments(text).split("\n"):
                if line[:1].isspace() or line.startswith("//") or re.search(r"\b(?:import|func|protocol)\b", line):
                    continue
                match = mutate.TYPE_DECLARATION.search(line)
                if match:
                    seen += 1
                    if match.group(1) not in found:
                        missed.append(f"{path.relative_to(REPO)}: {line.strip()}")
        self.assertGreater(seen, 0)
        self.assertEqual(missed, [])


class ClassifyTest(unittest.TestCase):
    RELATED = {"T.GuardTests"}

    def classify(self, cases, build="ok", test="failed", state="ok", baseline=(), gpu=False):
        return mutate.classify(build, test, state, cases, set(baseline), self.RELATED, gpu)

    def test_tests_red_before_the_mutation_do_not_kill(self):
        outcome, _, killers = self.classify([("T.BrokenTests/always()", "failed")],
                                            baseline=["T.BrokenTests/always()"])
        self.assertEqual(outcome, "survived")
        self.assertEqual(killers, [])

    def test_new_failures_are_the_killers(self):
        outcome, _, killers = self.classify([("T.GuardTests/a()", "failed"), ("T.B/b()", "failed")],
                                            baseline=["T.B/b()"])
        self.assertEqual((outcome, killers), ("killed", ["T.GuardTests/a()"]))

    def test_a_vanished_record_is_invalid_not_survived(self):
        for state in ("missing", "unreadable"):
            self.assertEqual(self.classify([], state=state)[0], "invalid")

    def test_build_failure_and_timeout(self):
        self.assertEqual(self.classify([], build="failed", state="missing")[0], "invalid")
        self.assertEqual(self.classify([], build="timeout", state="missing")[0], "timeout")
        self.assertEqual(self.classify([], test="timeout", state="missing")[0], "timeout")

    def test_skipped_related_suite_is_unevaluated(self):
        cases = [("T.GuardTests/a()", "skipped"), ("T.Other/b()", "passed")]
        self.assertEqual(self.classify(cases, test="ok")[0], "unevaluated")
        self.assertEqual(self.classify([("T.Other/b()", "skipped")], test="ok")[0], "survived")
        self.assertEqual(self.classify([("T.Other/b()", "skipped")], test="ok", gpu=True)[0], "unevaluated")

    def test_skipped_nested_suite_maps_to_its_outermost_type(self):
        # xunit の classname は入れ子を `.` でつなぐ (`T.Outer.Inner`)。関連は最外の型 (`T.Outer`) で作る
        related = {"T.Outer"}

        def outcome(cases, **kwargs):
            return mutate.classify("ok", "ok", "ok", cases, set(), related, **kwargs)[0]

        self.assertEqual(outcome([("T.Outer.Inner/a()", "skipped")]), "unevaluated")
        self.assertEqual(outcome([("T.Outer.Inner.Deeper/a()", "skipped")]), "unevaluated")
        # 入れ子でない suite と、関連でない suite は今までどおり
        self.assertEqual(outcome([("T.Outer/a()", "skipped")]), "unevaluated")
        self.assertEqual(outcome([("T.Other/b()", "skipped")]), "survived")
        self.assertEqual(outcome([("T.Other.Inner/b()", "skipped")]), "survived")
        # 最外の型が名前の前半だけ同じ別の型 (`T.OuterExtra`) は関連にしない
        self.assertEqual(outcome([("T.OuterExtra.Inner/b()", "skipped")]), "survived")
        # GPU の無い機械の印があれば、関連の外も数える (今までどおり)
        self.assertEqual(outcome([("T.Other.Inner/b()", "skipped")], gpu_hint=True), "unevaluated")
        # xunit の入れ子 (`.`) と testID の入れ子 (`/`) は同じ最外の suite に写る
        self.assertEqual(mutate.suite_of("T.Outer.Inner/a()"), "T.Outer")
        self.assertEqual(mutate.suite_of("T.Outer/Inner/a()"), "T.Outer")
        self.assertEqual(mutate.suite_of("T.Outer/a()"), "T.Outer")
        self.assertEqual(mutate.suite_of(mutate.UNKEYED_IDENT), mutate.UNKEYED_IDENT)
        # 実物の xunit の記録の 1 行 (`classname="MokumeCoreTests.ModelTests.OnCanvas"`) の形
        self.assertEqual(mutate.suite_of("MokumeCoreTests.ModelTests.OnCanvas/aLoadedModelIsVisible()"),
                         "MokumeCoreTests.ModelTests")

    def test_cancelled_related_suite_is_unevaluated(self):
        # xunit の上では passed のまま、事象の記録の取り消しが cancelled として足されている
        cases = [("T.GuardTests/a()", "passed"), ("T.GuardTests/a()", "cancelled")]
        outcome, reason, _ = self.classify(cases, test="ok")
        self.assertEqual(outcome, "unevaluated")
        self.assertIn("Test.cancel", reason)
        # 関連でない suite の取り消しは、関連の検査が走った回を評価できなかったことにしない
        self.assertEqual(self.classify([("T.Other/b()", "cancelled")], test="ok")[0], "survived")
        # GPU の無い機械の印があっても、取り消しは GPU と無関係なので関連の外は数えない (survived を隠さない)
        self.assertEqual(self.classify([("T.Other/b()", "cancelled")], test="ok", gpu=True)[0], "survived")
        # 飛ばされた検査は、印があれば関連の外も数える (今までどおり)
        self.assertEqual(self.classify([("T.Other/b()", "skipped")], test="ok", gpu=True)[0], "unevaluated")
        # 理由の件数は関連の取り消しだけ (関連の外の分を足さない)
        mixed = [("T.GuardTests/a()", "cancelled"), ("T.Other/b()", "cancelled"), ("T.Other/c()", "cancelled")]
        self.assertIn("関連の suite で 1 件が Test.cancel", self.classify(mixed, test="ok", gpu=True)[1])
        # 入れ子の suite は testID の `/` つなぎなので最外の suite に写る
        self.assertEqual(mutate.suite_of("T.GuardTests/Inner/a()"), "T.GuardTests")
        self.assertEqual(self.classify([("T.GuardTests/Inner/a()", "cancelled")], test="ok")[0], "unevaluated")
        # 殺した回は、取り消しがあっても殺した
        both = [("T.GuardTests/a()", "failed"), ("T.GuardTests/b()", "cancelled")]
        self.assertEqual(self.classify(both)[0], "killed")

    def test_a_cancel_whose_test_is_unknown_counts_as_related(self):
        cases = [("T.Other/b()", "passed"), (mutate.UNKEYED_IDENT, "cancelled")]
        self.assertEqual(self.classify(cases, test="ok")[0], "unevaluated")

    def test_an_unreadable_event_record_is_invalid_not_survived(self):
        outcome, reason, _ = self.classify([("T.GuardTests/a()", "passed")], test="ok", state="事象の記録: 記録が無い")
        self.assertEqual(outcome, "invalid")
        self.assertIn("事象の記録", reason)

    def test_nonzero_exit_without_failures_is_invalid(self):
        self.assertEqual(self.classify([("T.GuardTests/a()", "passed")], test="failed")[0], "invalid")


class AttributionTest(unittest.TestCase):
    def catalog(self, text):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "probe-catalog.tsv"
            path.write_text(text)
            return mutate.read_catalog(path)

    def test_catalog_skips_comments_and_header(self):
        state, rows = self.catalog("# 帰属の表\nsuite\tproposal\tissue\n\nDensityInvarianceTests\tdensity\t3216\n")
        self.assertEqual(state, "present")
        self.assertEqual(rows, {"DensityInvarianceTests": ("density", "3216")})

    def test_malformed_and_missing_catalog_are_named(self):
        self.assertEqual(self.catalog("DensityInvarianceTests density\n")[0], "unreadable")
        self.assertEqual(mutate.read_catalog("/nonexistent/probe-catalog.tsv")[0], "missing")

    def test_sole_counts_only_when_one_proposal_killed_alone(self):
        catalog = {"DensityInvarianceTests": ("density", "3216"), "ModelTests": ("model", "3218")}
        mutants = [
            {"outcome": "killed", "killers": ["MokumeCoreTests.DensityInvarianceTests/a()"]},
            {"outcome": "killed", "killers": ["MokumeCoreTests.DensityInvarianceTests/a()",
                                              "MokumeCoreTests.ShapeTests/b()"]},
            {"outcome": "killed", "killers": ["MokumeCoreTests.Outer/ModelTests/c()"]},
            {"outcome": "survived", "killers": []},
        ]
        totals = mutate.attribute(mutants, "present", catalog)
        self.assertEqual(totals["density"], {"killed": 2, "sole": 1})
        self.assertEqual(totals["model"], {"killed": 1, "sole": 1})
        self.assertEqual(totals["-"], {"killed": 1, "sole": 0})
        self.assertEqual(mutants[1]["sole"], None)

    def test_a_nested_suite_that_killed_is_attributed_to_its_catalog_row(self):
        # xunit の killers は入れ子を classname の `.` でつなぐ (実物の記録の 1 行の形)。
        # 最外の型 (表の行) を引けず、帰属が `-` に落ちてはならない
        catalog = {"ModelTests": ("model", "3218"), "Inner": ("inner", "1")}
        mutants = [
            {"outcome": "killed", "killers": ["MokumeCoreTests.ModelTests.OnCanvas/aLoadedModelIsVisible()"]},
            {"outcome": "killed", "killers": ["MokumeCoreTests.Other.Inner/a()"]},
            {"outcome": "killed", "killers": ["MokumeCoreTests.Other.Deeper/a()"]},
        ]
        totals = mutate.attribute(mutants, "present", catalog)
        self.assertEqual(totals["model"], {"killed": 1, "sole": 1})
        self.assertEqual(totals["inner"], {"killed": 1, "sole": 1})
        self.assertEqual(totals["-"], {"killed": 1, "sole": 1})
        self.assertEqual(mutate.proposal_of("MokumeCoreTests.ModelTests.OnCanvas/a()", catalog), "model")

    def test_without_a_catalog_nothing_is_attributed(self):
        mutants = [{"outcome": "killed", "killers": ["T.X/a()"]}]
        self.assertEqual(mutate.attribute(mutants, "missing", {}), {})
        self.assertEqual(mutants[0]["proposals"], [])


class SummaryTest(unittest.TestCase):
    def summary(self, content):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "result.json"
            if content is not None:
                path.write_text(content)
            env = dict(os.environ)
            env["GITHUB_STEP_SUMMARY"] = str(Path(root) / "step-summary.md")
            result = subprocess.run([sys.executable, str(SCRIPT), "summary", str(path)],
                                    capture_output=True, text=True, env=env)
            step = Path(env["GITHUB_STEP_SUMMARY"])
            return result.returncode, result.stdout, step.read_text() if step.exists() else ""

    def assertUnreadable(self, content):
        code, out, step = self.summary(content)
        self.assertEqual(code, 1, out)
        self.assertIn("unreadable", out)
        self.assertIn("unreadable", step)
        self.assertNotIn("生き残り 0", out)

    def test_missing_unreadable_and_misshapen_records_are_named(self):
        self.assertUnreadable(None)
        self.assertUnreadable("")
        self.assertUnreadable("{not json")
        self.assertUnreadable(json.dumps({"version": 1, "counts": {}, "mutants": []}))
        counts = {k: 0 for k in mutate.OUTCOMES}
        self.assertUnreadable(json.dumps({"version": 1, "counts": counts, "mutants": []}))
        counts["killed"] = 2
        self.assertUnreadable(json.dumps({"version": 1, "counts": counts,
                                          "mutants": [{"id": "a", "outcome": "killed"}]}))

    def test_a_readable_result_names_every_count(self):
        counts = dict({k: 0 for k in mutate.OUTCOMES}, killed=1, survived=1, unrun=1)
        mutants = [{"id": "a", "outcome": "killed", "file": "f", "line": 1},
                   {"id": "b", "outcome": "survived", "file": "Sources/X.swift", "line": 9, "operator": ">= -> >"},
                   {"id": "c", "outcome": "unrun", "file": "f"}]
        code, out, step = self.summary(json.dumps({
            "version": 1, "counts": counts, "score": 0.5, "mutants": mutants, "head": "abc",
            "catalog": {"path": "Tests/probe-catalog.tsv", "state": "missing"}}))
        self.assertEqual(code, 0, out)
        self.assertIn("殺した 1・生き残り 1", out)
        self.assertIn("回しきれず 1", out)
        self.assertIn("50.0%", out)
        self.assertIn("`Sources/X.swift:9`", out)
        self.assertIn("missing", out)
        self.assertEqual(out.strip(), step.strip())

    def test_invalid_mutants_are_listed_with_their_reason_and_long_tables_are_cut(self):
        # 無効は分母に入らないので、束の原文が当たらなくなった (anchor) ことは表で名乗らないと気付けない
        many = mutate.SUMMARY_ROWS + 5
        mutants = ([{"id": "stale", "outcome": "invalid", "file": "Sources/Y.swift", "line": 3,
                     "reason": "anchor: 原文が 2 回当たる | 1 回でなければ当てない"}]
                   + [{"id": f"s{i}", "outcome": "survived", "file": "Sources/X.swift", "line": i,
                       "operator": "+ -> -"} for i in range(many)])
        counts = dict({k: 0 for k in mutate.OUTCOMES}, survived=many, invalid=1)
        code, out, _ = self.summary(json.dumps({
            "version": 1, "counts": counts, "score": 0.0, "mutants": mutants, "head": "abc",
            "catalog": {"path": "Tests/probe-catalog.tsv", "state": "present"}, "attribution": {}}))
        self.assertEqual(code, 0, out)
        self.assertIn("| stale | `Sources/Y.swift:3` | anchor: 原文が 2 回当たる \\| 1 回でなければ当てない |", out)
        self.assertIn("ほか 5 件", out)
        self.assertNotIn(f"| s{many - 1} |", out)


class ZeroCandidatesTest(unittest.TestCase):
    """変更の無い日の範囲は候補が 0 件で、読めなかった記録ではない。"""

    def test_a_range_with_nothing_changed_is_a_readable_record(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            result, data = package.run("--since", "HEAD")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(data["candidates"], 0)
            self.assertEqual(data["mutants"], [])
            self.assertIsNone(mutate.check_result(data))
            out = Path(root) / "result.json"
            summary = subprocess.run([sys.executable, str(SCRIPT), "summary", str(out)],
                                     capture_output=True, text=True)
            self.assertEqual(summary.returncode, 0, summary.stdout)
            self.assertIn("候補が 0 件", summary.stdout)

    def test_an_empty_bundle_or_a_record_without_the_candidate_count_is_still_unreadable(self):
        counts = {k: 0 for k in mutate.OUTCOMES}
        base = {"version": 1, "counts": counts, "mutants": []}
        self.assertIsNotNone(mutate.check_result(dict(base, since=None, bundle="b.json", candidates=0)))
        self.assertIsNotNone(mutate.check_result(dict(base, since="abc")))
        self.assertIsNotNone(mutate.check_result(dict(base, since="abc", candidates=3)))
        self.assertIsNone(mutate.check_result(dict(base, since="abc", candidates=0)))
        # False は 0 と等しいが、候補の数ではない
        self.assertIsNotNone(mutate.check_result(dict(base, since="abc", candidates=False)))
        self.assertIsNotNone(mutate.check_result(dict(base, since="abc", candidates=0.0)))


class ResultShapeTest(unittest.TestCase):
    """読み手が KeyError で落ちないよう、変異の要素の形と件数を結末と突き合わせる。"""

    def result(self, mutants, **counts):
        base = {k: 0 for k in mutate.OUTCOMES}
        base.update(counts)
        return {"version": 1, "counts": base, "mutants": mutants}

    def test_elements_without_id_file_or_a_known_outcome_are_unreadable(self):
        good = {"id": "a", "file": "f", "outcome": "killed"}
        self.assertIsNone(mutate.check_result(self.result([good], killed=1)))
        for bad in ({"file": "f", "outcome": "killed"}, {"id": "a", "outcome": "killed"},
                    {"id": "a", "file": "f"}, {"id": "a", "file": "f", "outcome": "odd"}, "text", None):
            with self.subTest(bad=bad):
                self.assertIsNotNone(mutate.check_result(self.result([bad], killed=1)))

    def test_counts_must_match_the_outcomes_not_only_the_total(self):
        mutants = [{"id": "a", "file": "f", "outcome": "killed"}, {"id": "b", "file": "f", "outcome": "survived"}]
        self.assertIsNone(mutate.check_result(self.result(mutants, killed=1, survived=1)))
        self.assertIsNotNone(mutate.check_result(self.result(mutants, killed=2)))
        self.assertIsNotNone(mutate.check_result(self.result(mutants, killed=True, survived=1)))


class RenameTest(unittest.TestCase):
    def test_a_renamed_and_edited_file_still_yields_candidates(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            git(package.repo, "mv", "Sources/Lib/Lib.swift", "Sources/Lib/Renamed.swift")
            renamed = package.repo / "Sources" / "Lib" / "Renamed.swift"
            renamed.write_text(LIBRARY + "let bigger = 3 >= 2\n")
            git(package.repo, "add", "-A")
            git(package.repo, "commit", "-qm", "rename and edit")
            out = subprocess.run([sys.executable, str(SCRIPT), "candidates", "--repo", str(package.repo),
                                  "--since", "HEAD~1"], capture_output=True, text=True)
            found = json.loads(out.stdout)
            self.assertEqual({m["file"] for m in found}, {"Sources/Lib/Renamed.swift"})
            self.assertIn(">= -> >", {m["operator"] for m in found})


class BaselineTest(unittest.TestCase):
    """cold な build は 1 件の期限に食わせず、基準が成り立たない filter は名乗って次へ進む。"""

    def test_the_baseline_has_its_own_deadline(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            builds, passed = [], [0]

            # 最初の build は 300 秒かかる形。1 件の期限 (60 秒) には収まらないが、基準の期限 (900 秒) には収まる。
            # 待つ代わりに道具の時計を進めるので、基準の時間が 1 件の期限に食い込めば、変異の回が期限を越える
            def cold_first_build(source, command, seconds):
                if "build" in command:
                    builds.append(seconds)
                    if len(builds) == 1:
                        if seconds < 300:
                            return 0
                        passed[0] = 300
                return seconds

            clock = SimpleNamespace(monotonic=lambda: time.monotonic() + passed[0])
            with mock.patch.object(mutate, "time", clock):
                code, errors, data = package.run_with_limits(
                    cold_first_build, "--bundle", package.bundle([
                        mutant("kill", "x.isFinite, x >= 0", "x.isFinite, x > 0")]), "--timeout", "60",
                    "--baseline-timeout", "900")
            self.assertEqual(code, 0, errors)
            self.assertEqual(len(builds), 2, "基準と、変異を入れた回の build")
            self.assertEqual(data["baseline_failures"], [])
            self.assertEqual(data["mutants"][0]["outcome"], "killed")

    def test_a_baseline_over_its_deadline_still_writes_a_record_and_names_the_filter(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            package.library.write_text(LIBRARY + "// SLOWBASE\n")
            git(package.repo, "commit", "-qam", "marker")
            before = package.library.read_bytes()
            result, data = package.run("--bundle", package.bundle([
                mutant("a", "x.isFinite, x >= 0", "x.isFinite, x > 0"),
                mutant("b", "x.isFinite, x >= 0", "x.isFinite, x > 0")]), "--baseline-timeout", "1")
            self.assertEqual(result.returncode, 1)
            self.assertIsNotNone(data, "記録を書かずに落ちない")
            self.assertEqual(len(data["baseline_failures"]), 1, "同じ filter は 1 度だけ名乗る")
            self.assertIn("build が timeout", data["baseline_failures"][0]["reason"])
            # 測れなかった変異は unrun でなく invalid (分母に入れず、件数で名乗る)
            self.assertEqual([m["outcome"] for m in data["mutants"]], ["invalid", "invalid"])
            self.assertIsNone(mutate.check_result(data))
            self.assertEqual(package.library.read_bytes(), before)
            out = Path(root) / "result.json"
            summary = subprocess.run([sys.executable, str(SCRIPT), "summary", str(out)],
                                     capture_output=True, text=True)
            self.assertIn("基準が成り立たなかった filter", summary.stdout)

    def test_one_filter_failing_does_not_stop_the_others(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            package.library.write_text(LIBRARY + "// BADNARROW\n")
            git(package.repo, "commit", "-qam", "marker")
            result, data = package.run("--since", "HEAD~2")
            self.assertEqual(result.returncode, 1, "基準が成り立たない filter があれば赤にする")
            self.assertEqual(len(data["baseline_failures"]), 1)
            self.assertIn("GuardTests", data["baseline_failures"][0]["filter"])
            outcomes = {m["outcome"] for m in data["mutants"]}
            # 絞った filter が測れなくても、target 全体の段で測って結末が出る (全部 invalid にしない)
            self.assertTrue(outcomes & {"killed", "survived"}, outcomes)
            self.assertNotIn("unrun", outcomes)


class BudgetTest(unittest.TestCase):
    """次の 1 件の最悪が残りに収まるときだけ始める。"""

    # 段が 1 つなら最悪 120 秒で収まり、2 つなら 240 秒で収まらない。偽の swift の起動が負荷で遅れても
    # 越えないよう、どの差も 60 秒ある (#4380)
    LIMITS = ("--budget", "180", "--timeout", "60", "--baseline-timeout", "60")

    def test_a_range_item_needing_two_stages_is_not_started_if_its_worst_case_does_not_fit(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            # 範囲は 1 件で段が 2 つ (絞った filter と target 全体)。最悪 2 × (60 + 60) = 240 秒 > 残り 180 秒
            result, data = package.run("--since", "HEAD~1", *self.LIMITS)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual({m["outcome"] for m in data["mutants"]}, {"unrun"})
            self.assertIn("最悪", data["mutants"][0]["reason"])

    def test_a_bundle_item_has_one_stage_so_the_same_budget_starts_it(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            result, data = package.run("--bundle", package.bundle([
                mutant("kill", "x.isFinite, x >= 0", "x.isFinite, x > 0")]), *self.LIMITS)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(data["mutants"][0]["outcome"], "killed")

    def test_the_worst_case_counts_only_filters_without_a_baseline_yet(self):
        runner = mutate.Runner(Path("."), tempfile.gettempdir(), 10, False, 100)
        self.assertEqual(runner.worst_case(2), 2 * 10 + 2 * 100)
        runner.baselines = {"a": set()}
        self.assertEqual(runner.worst_case(2), 2 * 10 + 1 * 100)
        runner.baselines = {"a": set(), "b": set()}
        self.assertEqual(runner.worst_case(2), 2 * 10)


class StopSignalTest(unittest.TestCase):
    """評価の途中で止められても、原文が書き戻り、起こした swift が残らないことを見る (#4401)。"""

    STOP_SIGNALS = (signal.SIGHUP, signal.SIGINT, signal.SIGQUIT, signal.SIGALRM, signal.SIGTERM)

    def _start(self, package, ignored=(), stderr=subprocess.DEVNULL):
        """`HANG` の変異で build が眠っている回を起こし、(mutate, 眠っている swift とその孫の pid) を返す。"""
        mark = package.root / "swift.pid"
        bundle = package.bundle([mutant("hang", "x.isFinite, x >= 0", "HANG"),
                                 mutant("next", "x.isFinite, x >= 0", "x > 0")])

        def dispositions():
            for number in self.STOP_SIGNALS:
                signal.signal(number, signal.SIG_IGN if number in ignored else signal.SIG_DFL)
            resource.setrlimit(resource.RLIMIT_CORE, (0, 0))  # SIGQUIT で core を残さない

        process = subprocess.Popen(
            [sys.executable, str(SCRIPT), *package.arguments("--bundle", bundle)],
            env=dict(os.environ, MOKUME_MUTATE_SWIFT=str(package.swift), FAKE_SWIFT_PID=str(mark)),
            stdout=subprocess.DEVNULL, stderr=stderr, preexec_fn=dispositions)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        deadline = time.monotonic() + 30
        while not mark.exists():
            self.assertIsNone(process.poll(), "変異を当てた build の前に終わった")
            self.assertLess(time.monotonic(), deadline, "変異を当てた build が始まらない")
            time.sleep(0.02)
        swift = [int(pid) for pid in mark.read_text().split()]
        for pid in swift:
            self.addCleanup(self._kill, pid)
        self.assertIn("HANG", package.library.read_text())
        return process, swift

    @staticmethod
    def _kill(pid):
        with contextlib.suppress(ProcessLookupError):
            os.kill(pid, signal.SIGKILL)

    @staticmethod
    def _alive(pid):
        """走っているか。親を失って回収を待つだけのもの (Z) は、終わったと読む。"""
        state = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        return bool(state) and not state.startswith("Z")

    def _assert_stopped_cleanly(self, package, process, swift):
        code = process.wait(timeout=20)
        self.assertEqual(package.library.read_text(), LIBRARY)
        deadline = time.monotonic() + 10  # SIGKILL で消えるのは非同期
        while any(map(self._alive, swift)) and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertFalse(any(map(self._alive, swift)), "swift か孫が残った")
        self.assertEqual(code, 130)
        self.assertEqual([m["outcome"] for m in package.result()["mutants"]], ["unrun", "unrun"])

    def test_every_stop_signal_restores_the_source_and_leaves_no_swift(self):
        for number in self.STOP_SIGNALS:
            with self.subTest(number.name), tempfile.TemporaryDirectory() as root:
                package = Package(root)
                process, swift = self._start(package)
                process.send_signal(number)
                self._assert_stopped_cleanly(package, process, swift)

    def test_a_closed_terminal_does_not_lose_the_record(self):
        # 端末が閉じた後の stderr への書き込みは失敗する。読み手の居ないパイプで同じ形を作る
        reader, writer = os.pipe()
        os.close(reader)
        try:
            with tempfile.TemporaryDirectory() as root:
                package = Package(root)
                process, swift = self._start(package, stderr=writer)
                process.send_signal(signal.SIGHUP)
                self._assert_stopped_cleanly(package, process, swift)
        finally:
            os.close(writer)

    def test_a_second_signal_does_not_cut_the_restore_short(self):
        # 端末を閉じると、シェルと端末の両方から SIGHUP が届きうる
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            process, swift = self._start(package)
            for number in (signal.SIGHUP, signal.SIGTERM, signal.SIGHUP):
                process.send_signal(number)
            self._assert_stopped_cleanly(package, process, swift)

    def test_a_signal_inherited_as_ignored_does_not_stop_the_run(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            process, swift = self._start(package, ignored=(signal.SIGINT, signal.SIGHUP))
            process.send_signal(signal.SIGINT)
            process.send_signal(signal.SIGHUP)
            time.sleep(0.5)
            self.assertIsNone(process.poll())
            self.assertTrue(all(map(self._alive, swift)))
            process.send_signal(signal.SIGTERM)
            self._assert_stopped_cleanly(package, process, swift)


class RunTest(unittest.TestCase):
    def test_bundle_outcomes_and_the_source_is_restored(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            before = package.library.read_bytes()
            bundle = package.bundle([
                mutant("kill", "x.isFinite, x >= 0", "x.isFinite, x > 0"),
                mutant("survive", "label.isEmpty == false", "label.isEmpty != true"),
                mutant("build", "x.isFinite, x >= 0", "x.isFinite, x >= 0 BREAK"),
                mutant("crash", "x.isFinite, x >= 0", "x.isFinite, x >= 0 CRASH"),
                mutant("anchor", "not in the file", "x"),
                mutant("gpu", "x.isFinite, x >= 0", "x.isFinite, x >= 0 SKIPPY"),
            ])
            result, data = package.run("--bundle", bundle)
            self.assertEqual(result.returncode, 0, result.stderr)
            outcomes = {m["id"]: m["outcome"] for m in data["mutants"]}
            self.assertEqual(outcomes, {"kill": "killed", "survive": "survived", "build": "invalid",
                                        "crash": "invalid", "anchor": "invalid", "gpu": "unevaluated"})
            killed = next(m for m in data["mutants"] if m["id"] == "kill")
            self.assertEqual(killed["killers"], ["LibTests.GuardTests/rejectsNegative()"])
            self.assertEqual(killed["suites"], ["LibTests.GuardTests"])
            self.assertEqual(data["score"], 0.5)
            self.assertEqual(data["catalog"]["state"], "missing")
            self.assertEqual(package.library.read_bytes(), before)

    def test_a_skipped_nonisolated_suite_is_unevaluated_not_survived(self):
        """`nonisolated struct` の suite も関連に入り、飛ばされた変異を生き残りに数えない (#4341)。"""
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            (package.repo / "Tests" / "LibTests" / "GuardTests.swift").write_text(
                GUARD_TEST.replace("@Suite struct", "@Suite nonisolated struct"))
            git(package.repo, "commit", "-qam", "nonisolated")
            result, data = package.run("--bundle", package.bundle([
                mutant("skip", "x.isFinite, x >= 0", "x.isFinite, x >= 0 SKIPPY")]))
            self.assertEqual(result.returncode, 0, result.stderr)
            skipped = data["mutants"][0]
            self.assertEqual((skipped["outcome"], skipped["suites"]), ("unevaluated", ["LibTests.GuardTests"]))

    def test_a_cancelled_test_is_unevaluated_not_survived(self):
        """変異を入れた回に前提が崩れて取り消した検査は、何も確かめていない (#3348)。"""
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            before = package.library.read_bytes()
            bundle = package.bundle([
                mutant("cancel", "x.isFinite, x >= 0", "x.isFinite, x >= 0 CANCELLED"),
                mutant("other", "x.isFinite, x >= 0", "x.isFinite, x >= 0 OTHERCANCEL"),
                mutant("unkeyed", "x.isFinite, x >= 0", "x.isFinite, x >= 0 UNKEYEDCANCEL"),
                mutant("noevents", "x.isFinite, x >= 0", "x.isFinite, x >= 0 NOEVENTS"),
                mutant("plain", "label.isEmpty == false", "label.isEmpty != true"),
            ])
            result, data = package.run("--bundle", bundle)
            self.assertEqual(result.returncode, 0, result.stderr)
            by_id = {m["id"]: m for m in data["mutants"]}
            self.assertEqual({k: v["outcome"] for k, v in by_id.items()},
                             {"cancel": "unevaluated", "other": "survived", "unkeyed": "unevaluated",
                              "noevents": "invalid", "plain": "survived"})
            self.assertIn("Test.cancel", by_id["cancel"]["reason"])
            self.assertIn("事象の記録", by_id["noevents"]["reason"])
            # 生き残りに数えない
            self.assertEqual(data["counts"]["unevaluated"], 2)
            self.assertEqual(package.library.read_bytes(), before)

    def test_a_baseline_without_the_event_record_names_why(self):
        """変異なしの基準が成り立たない回は、build か記録のどれが原因かを SystemExit の文面に出す。"""
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            package.library.write_text(LIBRARY + "// NOEVENTS\n")
            git(package.repo, "commit", "-qam", "marker")
            result, _ = package.run("--bundle", package.bundle([
                mutant("plain", "label.isEmpty == false", "label.isEmpty != true")]))
            self.assertEqual(result.returncode, 1)
            self.assertIn("事象の記録: 記録が無い", result.stderr)
            self.assertIn("--filter", result.stderr)
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            package.library.write_text(LIBRARY + "// BREAK\n")
            git(package.repo, "commit", "-qam", "marker")
            result, _ = package.run("--bundle", package.bundle([
                mutant("plain", "label.isEmpty == false", "label.isEmpty != true")]))
            self.assertEqual(result.returncode, 1)
            self.assertIn("build が failed", result.stderr)

    def test_swift_is_asked_for_the_event_stream_in_version_zero(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            calls = Path(root) / "calls.txt"
            wrapper = Path(root) / "swift-logged"
            wrapper.write_text('#!/bin/bash\nprintf "%s\\n" "$*" >> ' + str(calls) + '\nexec "' + str(package.swift) + '" "$@"\n')
            wrapper.chmod(0o755)
            package.swift = wrapper
            package.run("--bundle", package.bundle([mutant("plain", "label.isEmpty == false", "label.isEmpty != true")]))
            tests = [l for l in calls.read_text().splitlines() if l.startswith("test ")]
            self.assertTrue(tests)
            for line in tests:
                self.assertRegex(line, r"--event-stream-output-path \S+-events\.jsonl --event-stream-version 0")

    def test_timeout_is_counted_and_the_rest_still_runs(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            before = package.library.read_bytes()
            bundle = package.bundle([mutant("hang", "x.isFinite, x >= 0", "x.isFinite, x >= 0 HANG"),
                                     mutant("kill", "x.isFinite, x >= 0", "x.isFinite, x > 0")])

            # 止まった build は自分では終わらないので、期限を 1 秒に縮めても結末は速さに依らない
            def hang_expires(source, command, seconds):
                return min(seconds, 1) if "HANG" in source else seconds

            code, errors, data = package.run_with_limits(hang_expires, "--bundle", bundle, "--timeout", "60")
            self.assertEqual(code, 0, errors)
            self.assertEqual([m["outcome"] for m in data["mutants"]], ["timeout", "killed"])
            self.assertLess(data["mutants"][0]["seconds"], 30)
            self.assertEqual(package.library.read_bytes(), before)

    def test_budget_leaves_the_rest_unrun(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            bundle = package.bundle([mutant("kill", "x.isFinite, x >= 0", "x.isFinite, x > 0"), mutant("more", "x.isFinite, x >= 0", "x.isFinite, x > 0")])
            result, data = package.run("--bundle", bundle, "--budget", "0")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(data["counts"]["unrun"], 2)
            self.assertIsNone(data["score"])

    def test_survivors_of_the_narrow_set_are_tried_on_the_whole_target(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            result, data = package.run("--since", "HEAD~1")
            self.assertEqual(result.returncode, 0, result.stderr)
            by_line = {}
            for m in data["mutants"]:
                by_line.setdefault(m["line"], []).append(m)
            # 3 行目は関連の suite (admits を語で含む GuardTests) だけで殺せる
            for m in (m for m in by_line[3] if m["operator"] in (">= -> >", "condition -> true")):
                self.assertEqual([s["scope"] for s in m["stages"]], ["suites"], m)
                self.assertEqual(m["outcome"], "killed")
            # 5 行目は GuardTests では生き残り、target 全体へ広げて OtherTests が殺す
            for m in by_line[5]:
                self.assertEqual([s["scope"] for s in m["stages"]], ["suites", "targets"], m)
                self.assertEqual(m["stages"][0]["outcome"], "survived")
                self.assertEqual(m["outcome"], "killed")
                self.assertEqual(m["killers"], ["LibTests.OtherTests/far()"])

    def test_local_changes_in_sources_stop_the_run(self):
        with tempfile.TemporaryDirectory() as root:
            package = Package(root)
            package.library.write_text(LIBRARY + "// 手元の変更\n")
            result, data = package.run("--bundle", package.bundle([mutant("kill", "x.isFinite, x >= 0", "x.isFinite, x > 0")]))
            self.assertEqual(result.returncode, 2)
            self.assertIsNone(data)
            self.assertIn("手元の変更", package.library.read_text())


if __name__ == "__main__":
    unittest.main()
