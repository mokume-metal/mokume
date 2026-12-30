#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""scripts/plan-record.sh の検査 (#35)。

守りたいのは 4 つ (Issue #35 の完了条件):
  1. プラン承認 (ExitPlanMode) の直後に、投稿の指示が出る
  2. 未投稿のままセッションを終えようとすると差し戻される
  3. 投稿本文から絶対パスとホームが畳まれ、秘密らしき文字列があれば投稿が止まる
  4. 1〜3 がリポジトリ側だけで完結している (個人環境のフックに依存しない)
承認の前に同じ検査 (現況・Bug の約束と範囲) を掛けること (#2135・precheck) は
PreApprovalCheckTest が見る。

フックの契約 (stdin の JSON → 記録ファイル + stderr の指示 + 終了コード) を
サブプロセス経由で検証する。投稿先の解決と投稿済み判定は gh に依存するので、
PATH の先頭に偽の gh を置いて振る舞いを環境変数で決める。

実行は make hooks-test (CI もこれを呼ぶ)。
"""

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
SCRIPT = REPO / "scripts" / "plan-record.sh"

def adr_refs_outside_reasons(text):
    """「(… 理由: ADR-00NN …)」の括弧の外に出ている ADR の番号 (#2139)。

    差し戻しや指示の文面は、ADR を開かなくても何をすればよいかが決まるように書き、ADR の
    番号は理由を辿りたい人のための任意の参照として括弧の中に添える。
    """
    return re.findall(r"ADR-\d{4}", re.sub(r"\([^()]*理由:[^()]*\)", "", text))


# 着手時の再チェック (ADR-0031 決定 4)。capture はプランに「対象 Issue の番号」と
# 「完了条件の現況」の両方を要求するので、主題でないテストにはこれを自動で足す
RECHECK = "\n\n#12 の完了条件 1 は、着手時点でもまだ有効。\n"
COMMENT = REPO / "scripts" / "comment.sh"
SETTINGS = REPO / ".claude" / "settings.json"

# 引数から用件だけを見分ける最小の gh。番号を返す問い合わせと、コメント本文を返す
# 問い合わせの二つしか使われない。前者は state による絞り込みまで見るので、末尾の
# -q に来る jq クエリを本物と同じように適用する
FAKE_GH = """#!/bin/sh
kind=$1
query=.
prev=
for arg in "$@"; do
  [ "$prev" = "-q" ] && query=$arg
  [ "$prev" = "--jq" ] && query=$arg
  prev=$arg
done
# ウィンドウから押し出しのあった Issue / PR のコメントを、新しい順にページで遡る (#2660 —
# scripts/bot-hand.sh の recent_comments)。FAKE_GH_PAGES_<番号> に全コメント (古い順の配列) を
# 置くと、本物と同じく last: size・before: cursor の 1 ページを返す (カーソルは添字の文字列)。
# 無ければ引けなかったことにする。引いたページは FAKE_GH_PAGE_LOG へ残す
if [ "$kind" = api ] && [ "${2:-}" = graphql ] && case "$*" in *issueOrPullRequest*) true ;; *) false ;; esac; then
  number= size= cursor=
  for arg in "$@"; do
    case "$arg" in
      number=*) number=${arg#number=} ;;
      size=*) size=${arg#size=} ;;
      cursor=*) cursor=${arg#cursor=} ;;
    esac
  done
  eval "all=\\${FAKE_GH_PAGES_$number:-}"
  [ -n "$all" ] || exit 1
  [ -z "${FAKE_GH_PAGE_LOG:-}" ] || printf '%s %s\\n' "$number" "${cursor:-last}" >> "$FAKE_GH_PAGE_LOG"
  printf '%s' "$all" | jq -c --argjson size "$size" --arg cursor "$cursor" '
    length as $n | (if $cursor == "" then $n else ($cursor | tonumber) end) as $end
    | ([$end - $size, 0] | max) as $start
    | {data: {repository: {issueOrPullRequest: {state: "OPEN", comments: {
        totalCount: $n, pageInfo: {hasPreviousPage: ($start > 0), startCursor: ($start | tostring)},
        nodes: .[$start:$end]}}}}}'
  exit 0
fi
# 二重着手の跡見 (#642・#1216) は GraphQL 1 回で、対象 Issue とその参照元のコメントを
# JSON のまま引く。呼び手が jq を掛けるので絞り込まない。番号ごとに応答を変えられるよう、
# FAKE_GH_GRAPHQL_<番号> があればそちらを、無ければ FAKE_GH_GRAPHQL を返す (どちらも無ければ
# 引けなかったことにする)
if [ "$kind" = api ] && [ "${2:-}" = graphql ]; then
  # 跡見の途中でフックが timeout に殺されたことを演じる (#2660)。プロセスグループごと殺すので、
  # 呼ぶ側は新しいセッションでフックを起こすこと
  [ -z "${FAKE_GH_GRAPHQL_KILL:-}" ] || kill -KILL 0
  number=
  for arg in "$@"; do
    case "$arg" in number=*) number=${arg#number=} ;; esac
  done
  eval "json=\\${FAKE_GH_GRAPHQL_$number:-\\${FAKE_GH_GRAPHQL:-}}"
  [ -n "$json" ] || exit 1
  printf '%s' "$json"
  exit 0
fi
case "$*" in
  # コメントは種別ごとに出し分けられるようにする。#631 の筋 (プランは Issue にあり
  # PR には無い) は、両方が同じものを返す偽 gh では表現できない。
  # ${VAR-...} はコロン無し — 空文字を渡せば「そちらには無い」を明示できる
  *comments*)
    # FAKE_GH_COMMENTS_JSON は view --json comments の応答の JSON。こちらは -q の式を
    # 実物の jq で掛ける (式が作者を見るときの検査用 — #2660)
    if [ -n "${FAKE_GH_COMMENTS_JSON:-}" ]; then
      printf '%s' "$FAKE_GH_COMMENTS_JSON" | jq -r "$query"
      exit 0
    fi
    case "$kind" in
      pr)    printf '%s\\n' "${FAKE_GH_PR_COMMENTS-${FAKE_GH_COMMENTS:-}}" ;;
      issue) printf '%s\\n' "${FAKE_GH_ISSUE_COMMENTS-${FAKE_GH_COMMENTS:-}}" ;;
      *)     printf '%s\\n' "${FAKE_GH_COMMENTS:-}" ;;
    esac
    exit 0 ;;
esac
json=
case "$kind" in
  # FAKE_GH_PR は「open な PR がその番号」の近道。state を変えたいときは
  # FAKE_GH_PR_JSON へ {"number":n,"state":"MERGED"} のように直接置く
  pr)
    json=${FAKE_GH_PR_JSON:-}
    [ -n "$json" ] || [ -z "${FAKE_GH_PR:-}" ] || json='{"number":'$FAKE_GH_PR',"state":"OPEN"}'
    ;;
  issue)
    # 実在しない番号を表現する (#646 — 候補は実在確認を通ったものだけが並ぶ)。
    # 引数は issue view <番号> ... なので番号は $3
    case " ${FAKE_GH_MISSING:-} " in *" $3 "*) exit 1 ;; esac
    json=${FAKE_GH_ISSUE_JSON:-}
    [ -n "$json" ] || [ -z "${FAKE_GH_ISSUE:-}" ] || json='{"number":'$FAKE_GH_ISSUE'}'
    # Issue Type (#1661 — 実在確認に相乗りして読まれる)。番号ごとに変えたいときは
    # FAKE_GH_ISSUE_TYPE_<番号>、全部同じでよければ FAKE_GH_ISSUE_TYPE。どちらも無ければ
    # 型の無い Issue になる (既存の検査はすべてこれ)
    case "$3" in
      *[!0-9]* | '') type= ;;
      *) eval "type=\\${FAKE_GH_ISSUE_TYPE_$3:-\\${FAKE_GH_ISSUE_TYPE:-}}" ;;
    esac
    if [ -n "$json" ] && [ -n "$type" ]; then
      json=$(printf '%s' "$json" | jq -c --arg t "$type" '. + {issueType: {name: $t}}')
    fi
    ;;
esac
[ -n "$json" ] || exit 1
printf '%s' "$json" | jq -r "$query"
"""

def plan_comment(rid, url, body="計画。"):
    """プランの目印を持つコメント。"""
    return {"body": f"<!-- mokume-plan-record: {rid} -->\n{body}", "url": url}


def issue_state(in_progress=False, plans=(), sources=(), comments=None, total=None):
    """跡見 (#642・#1216) が引く GraphQL の応答を組む。

    plans は対象 Issue に載ったプランの (記録 ID, URL) の並び。sources は対象を参照して
    いる Issue / PR の (番号, state, [plan_comment(...)]) の並びで、4 つ目に全件数
    (totalCount) を置ける。

    comments を渡すと plans の代わりにそれをウィンドウのコメントとし、total はその全件数
    (totalCount — ウィンドウから押し出しがあればウィンドウの件数より大きい。#2660)。省くと欄ごと返さない
    (既存の検査の応答はこの形)。

    in_progress は「ラベルが在っても名乗らない」ことを見るために残してある
    (跡見はラベルを読まない — 付け主を判定できないため)。
    """

    def connection(nodes, total):
        out = {"nodes": list(nodes)}
        if total is not None:
            out["totalCount"] = total
        return out

    window = comments if comments is not None else [plan_comment(rid, url) for rid, url in plans]
    return json.dumps(
        {
            "data": {
                "repository": {
                    "issue": {
                        "labels": {"nodes": [{"name": "status: in progress"}]}
                        if in_progress
                        else {"nodes": []},
                        "comments": connection(window, total),
                        "timelineItems": {
                            "nodes": [
                                {
                                    "source": {
                                        "number": number,
                                        "state": state,
                                        "comments": connection(
                                            source_comments, rest[0] if rest else None
                                        ),
                                    }
                                }
                                for number, state, source_comments, *rest in sources
                            ]
                        },
                    }
                }
            }
        }
    )


def pr_json(number, closes=(), state="OPEN"):
    """`gh pr view <ブランチ>` が返す JSON。

    閉じる Issue まで組めるようにしてある — ブランチの PR がプランの対象と同じ仕事か
    どうかは、そこでしか区別できない (#659)。
    """
    return json.dumps(
        {
            "number": number,
            "state": state,
            "closingIssuesReferences": [{"number": n} for n in closes],
        }
    )


MERGED_PR = pr_json(108, state="MERGED")
CLOSED_PR = pr_json(108, state="CLOSED")

# エージェント検出・フック制御に関わる環境変数。呼び出し元 (このテストを走らせている
# エージェントのセッション) の env が漏れると、検出できたのか漏れたのか区別できない
LEAKY_ENV = [
    "MOKUME_PLAN_RECORD",
    "MOKUME_PLAN_RECORD_DEBUG",
    "MOKUME_AGENT_NAME",
    "MOKUME_AGENT_URL",
    "CLAUDECODE",
    "CLAUDE_CODE_REMOTE",
    "CLAUDE_CODE_ENTRYPOINT",
    "AI_AGENT",
    "CODEX_SANDBOX",
    "CODEX_SANDBOX_NETWORK_DISABLED",
    "CODEX_HOME",
    "CODEX_THREAD_ID",
    "GITHUB_REPOSITORY",
]


# --- 道具立ての雛形 ----------------------------------------------------------
# **1 度だけ組んで、検査ごとに写す** (#829)。用意の実体は git の起動 6 回
# (init + config 3 + add + commit) で、1 件あたり 144ms かかっていた — 160 件ぶんで
# 23 秒、検査そのものより重い。写しなら 6.4ms で、git を 1 回起動する下限 (8.1ms) を
# 下回る。
#
# **署名を切る宣言は雛形の側に残す** (#344)。3 回の git config を環境変数
# (GIT_AUTHOR_* / --no-gpg-sign) へ寄せても 55ms までは下がるが、その形では
# scripts/tests/temp_repo_signing_test.py が要求するソース上の綴り
# (commit.gpgsign=false) が消える。写しなら宣言を残したまま速くなるので、
# 速さと担保が競合しない。
_template: tempfile.TemporaryDirectory | None = None


def setUpModule():
    global _template
    _template = tempfile.TemporaryDirectory()
    root = Path(_template.name)

    repo = root / "repo"
    repo.mkdir()

    def git(*args):
        subprocess.run(["git", *args], cwd=repo, check=True, capture_output=True)

    git("init", "-q", "-b", "feat/plan-123")
    git("config", "user.email", "t@example.com")
    git("config", "user.name", "t")
    # 使い捨てのリポジトリは手元の署名設定から独立させる (#344)
    git("config", "commit.gpgsign", "false")
    # **雛形を写す前に、git の自動保守を止める** (#1319)。下の commit は
    # `git maintenance run --auto --detach` を切り離して起こし、その保守が
    # `.git/objects/maintenance.lock` を作って消すので、写しと競合する
    git("config", "maintenance.auto", "false")
    (repo / "README.md").write_text("hi\n")
    git("add", "-A")
    git("commit", "-qm", "init")

    # 偽 gh は**振る舞いを環境変数で決める**設計なので、雛形に 1 つ置けば足りる
    # (ファイルそのものを書き換える検査は 1 件も無い)
    bindir = root / "bin"
    bindir.mkdir()
    gh = bindir / "gh"
    gh.write_text(FAKE_GH)
    gh.chmod(0o755)


def tearDownModule():
    global _template
    if _template is not None:
        _template.cleanup()
        _template = None


class TemplateMaintenanceTest(unittest.TestCase):
    """雛形のリポジトリが git の自動保守を起こさないことの検査 (#1319)。

    `git commit` は `git maintenance run --auto --quiet --detach` を切り離して起こし、
    その保守は `.git/objects/maintenance.lock` を作って消す。雛形を写している最中に
    それが消えると、列挙したファイルを開けない `shutil.copytree` が `shutil.Error` を
    投げる — 968 件のうち 1 件が「消えたファイルを写せなかった」で落ち、hooks-test が
    そこで止まる (当時は `local-render` が打たれず、描画に触れる PR が merge できなかった)。
    雛形を書き換える存在は背後の保守だけなので、**雛形の側で止める**。

    見るのは設定の綴りではなく**振る舞い**。設定を読み返す形だと、キーを書き間違えた
    ときに「宣言はある」で緑のまま通ってしまう。雛形そのものには commit しない
    (他の検査が写す元なので)。
    """

    def test_commit_does_not_spawn_background_maintenance(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "work"
            shutil.copytree(_template.name, root)
            repo = root / "repo"
            trace = Path(tmp) / "trace.jsonl"

            (repo / "second.md").write_text("hi\n")
            for args in (["add", "-A"], ["commit", "-qm", "second"]):
                subprocess.run(
                    ["git", *args],
                    cwd=repo,
                    check=True,
                    capture_output=True,
                    # trace2 の宛先は絶対パスでなければならない (相対だと警告を出して
                    # 何も書かず、子プロセスが 0 件に見えてしまう)
                    env={**os.environ, "GIT_TRACE2_EVENT": str(trace)},
                )

            spawned = [
                event.get("argv") or []
                for event in (json.loads(line) for line in trace.read_text().splitlines())
                if event.get("event") == "child_start"
            ]
            self.assertEqual(
                [argv for argv in spawned if "maintenance" in argv],
                [],
                "雛形の commit が git の自動保守を起こしている — setUpModule の "
                'git("config", "maintenance.auto", "false") が抜けているか効いていない。'
                f"起きた子プロセス: {spawned}",
            )


class HookFixture:
    """フックを叩く道具立て。**`unittest.TestCase` ではない** (#829)。

    `TestCase` にすると、道具立てだけを借りたいクラスが**検査まで継承する**。実際
    `StdinDeadlineTest` がそうなっていて、自前 6 件のために 73 件を 2 回走らせていた
    (160 件走って別物は 87 件)。`self.addCleanup` や `self.assertIn` は、これを混ぜる
    側が `TestCase` を継ぐので MRO 経由で届く。
    """

    def setUp(self):
        self.workdir = tempfile.TemporaryDirectory()
        self.addCleanup(self.workdir.cleanup)
        root = Path(self.workdir.name) / "work"
        shutil.copytree(_template.name, root)

        self.repo = root / "repo"
        self.bindir = root / "bin"

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.repo, check=True, capture_output=True)

    def assertSays(self, text, phrase):
        """空白と改行を外して語句を探す (折り返しの位置に左右されない)。"""
        squash = lambda t: re.sub(r"\s+", "", t)
        self.assertIn(squash(phrase), squash(text), f"文面に「{phrase}」が無い:\n{text}")

    def env(self, **overrides):
        env = {k: v for k, v in os.environ.items() if k not in LEAKY_ENV}
        env["PATH"] = f"{self.bindir}:{env['PATH']}"
        env.update(overrides)
        return env

    def run_hook(self, mode, payload=None, stdin="", **env):
        return subprocess.run(
            ["/bin/bash", str(SCRIPT), mode],
            input=json.dumps(payload) if payload is not None else stdin,
            capture_output=True,
            text=True,
            cwd=str(self.repo),
            env=self.env(**env),
            timeout=30,
        )

    def capture(self, plan, recheck=True, **env):
        """capture を叩く。

        recheck が真なら、完了条件の再チェック (ADR-0031 決定 4) をプランの末尾へ
        自動で足す — 実際のプランには必ず書かれるものなので、ここが主題でないテストに
        毎回書かせない。検査そのものを見るテストだけ recheck=False を渡す。
        """
        if recheck:
            plan = plan + RECHECK
        return self.run_hook(
            "capture",
            {
                "tool_name": "ExitPlanMode",
                "cwd": str(self.repo),
                "session_id": "abcd1234-ef56-7890",
                "tool_input": {"plan": plan},
            },
            **env,
        )

    def capture_payload(self, **overrides):
        """tool_input / tool_response を差し替えて capture を叩く。

        プラン本文の置き場は Claude Code のバージョンで動くので、素の payload を
        組めるようにしておく (self.capture は旧来の tool_input.plan 形式の近道)。
        """
        env = {k: v for k, v in overrides.items() if k.isupper()}
        payload = {
            "tool_name": "ExitPlanMode",
            "cwd": str(self.repo),
            "session_id": "abcd1234-ef56-7890",
            **{k: v for k, v in overrides.items() if not k.isupper()},
        }
        return self.run_hook("capture", payload, **env)

    def precheck_payload(self, **overrides):
        """PreToolUse (ExitPlanMode) の payload で precheck を叩く (承認の前・#2135)。

        Claude Code は ExitPlanMode の入力へ、プランファイルの中身を plan として足してから
        フックへ渡す (normalizeToolInput)。tool_input に plan を置くのがその形。
        """
        env = {k: v for k, v in overrides.items() if k.isupper()}
        payload = {
            "hook_event_name": "PreToolUse",
            "tool_name": "ExitPlanMode",
            "cwd": str(self.repo),
            "session_id": "abcd1234-ef56-7890",
            **{k: v for k, v in overrides.items() if not k.isupper()},
        }
        return self.run_hook("precheck", payload, **env)

    def precheck(self, plan, recheck=True, **env):
        """precheck を叩く。recheck の扱いは capture と同じ (主題でないテストに毎回書かせない)。"""
        if recheck:
            plan = plan + RECHECK
        return self.precheck_payload(tool_input={"plan": plan}, **env)

    def denial(self, result):
        """差し戻された (deny の JSON が返った) ときの理由。素通しなら None。

        deny は JSON で伝え、終了コードは 0 のまま (非 0 だと Claude Code はフックが壊れたと
        読み、判定として扱わない)。
        """
        self.assertEqual(result.returncode, 0, result.stderr)
        if not result.stdout.strip():
            return None
        out = json.loads(result.stdout)["hookSpecificOutput"]
        self.assertEqual(out["hookEventName"], "PreToolUse")
        self.assertEqual(out["permissionDecision"], "deny")
        return out["permissionDecisionReason"]

    def guard(self, **env):
        return self.run_hook("guard", {"cwd": str(self.repo)}, **env)

    def records(self):
        return sorted((self.repo / ".git" / "mokume-plan-records").glob("*.md"))

    def metas(self):
        return sorted((self.repo / ".git" / "mokume-plan-records").glob("*.meta"))

    def marker(self):
        return f"<!-- mokume-plan-record: {self.record_id()} -->"

    def record_id(self):
        text = self.records()[0].read_text(encoding="utf-8")
        return text.split("mokume-plan-record: ")[1].split(" ")[0]

    def assert_not_targeted(self, number, stderr):
        """その番号が「投稿先」として現れていないことだけを見る。

        stderr には記録ファイルのパスが載り、その名前には Unix timestamp が入る
        (plan-record.sh の id="${session%%-*}-$(date +%s)")。番号を stderr 全体から
        探すと timestamp を拾って偶発的に落ちるので、検査の網を投稿先の形に絞る
        (投稿先は必ず scripts/comment.sh <kind> <番号> の形で出る。#113)。
        """
        for kind in ("issue", "pr"):
            self.assertNotIn(f"scripts/comment.sh {kind} {number}", stderr)


class PlanRecordTestCase(HookFixture, unittest.TestCase):
    # --- サニタイズ (完了条件 3) ---------------------------------------------

    def test_sanitize_collapses_repo_and_home_paths(self):
        body = (
            "触るのは /Users/so/Repos/mokume/.claude/worktrees/wt/scripts/comment.sh。\n"
            "他の人の /home/alice/notes.md も引用した。\n"
        )
        out = subprocess.run(
            ["/bin/bash", str(SCRIPT), "sanitize",
             "/Users/so/Repos/mokume/.claude/worktrees/wt"],
            input=body, capture_output=True, text=True, check=True,
        ).stdout
        self.assertIn("触るのは scripts/comment.sh", out)
        self.assertIn("~/notes.md", out)
        self.assertNotIn("/Users/so", out)
        self.assertNotIn("alice", out)

    def test_sanitize_survives_regex_metacharacters_in_path(self):
        # worktree のディレクトリ名に括弧やドットが入っても sed が壊れないこと
        root = "/Users/so/Repos/mokume (old)/.claude/wt+1"
        out = subprocess.run(
            ["/bin/bash", str(SCRIPT), "sanitize", root],
            input=f"{root}/scripts/comment.sh を直す\n",
            capture_output=True, text=True,
        )
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn("scripts/comment.sh を直す", out.stdout)

    # --- 検査 (完了条件 3) ---------------------------------------------------
    # 探索そのものの検査は scripts/tests/secret_scan_test.py が持つ (#819)。
    # ここで見るのは **capture が探索の結果をどう扱うか** だけ (下の capture の節)

    # --- capture (完了条件 1) -------------------------------------------------

    def test_capture_writes_sanitized_record_and_instructs(self):
        result = self.capture(
            f"## 方針\n\n{self.repo}/README.md を直す。却下案: 全面書き換え。\n",
            FAKE_GH_PR="42",
        )
        self.assertEqual(result.returncode, 2, result.stderr)

        files = self.records()
        self.assertEqual(len(files), 1)
        body = files[0].read_text(encoding="utf-8")
        self.assertIn("却下案: 全面書き換え", body)
        self.assertIn("README.md を直す", body)
        self.assertNotIn(str(self.repo), body)  # 絶対パスは畳まれている
        self.assertIn("<!-- mokume-plan-record: ", body)  # 投稿済み判定の目印

        self.assertIn("scripts/comment.sh pr 42", result.stderr)

    def test_capture_instructs_through_the_wrapper_not_bare_gh(self):
        # 素の gh は agent-comment-guard.sh が差し戻す (#18)。指示がそこへ誘導したら、
        # 言われたとおりに打ったエージェントが弾かれて手が止まる
        result = self.capture("計画。\n", FAKE_GH_PR="42")
        self.assertIn("bash scripts/comment.sh", result.stderr)
        self.assertNotIn("gh pr comment", result.stderr)
        self.assertNotIn("gh issue comment", result.stderr)

    def test_record_carries_no_signature_of_its_own(self):
        # 署名は投稿時に実行環境から判定して付く (#18)。ここで焼き込むと、
        # 記録を作った環境と投稿した環境が違うときに嘘の名前が残る
        self.capture("計画。\n", FAKE_GH_PR="42")
        self.assertNotIn("Assisted by", self.records()[0].read_text(encoding="utf-8"))

    def test_record_flows_through_the_wrapper_intact(self):
        # #18 と #35 の継ぎ目。記録をラッパーに通したとき、目印が生き残り、
        # 署名がちょうど 1 つ付くこと
        self.capture("計画。\n", FAKE_GH_PR="42")
        record = self.records()[0]
        proc = subprocess.run(
            ["/bin/bash", str(COMMENT), "pr", "42", "--body-file", str(record), "--dry-run"],
            capture_output=True, text=True, env=self.env(CLAUDECODE="1"),
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("<!-- mokume-plan-record: ", proc.stdout)
        self.assertEqual(proc.stdout.count("Assisted by"), 1)
        self.assertIn("Assisted by [Claude Code]", proc.stdout)

    def test_capture_falls_back_to_issue_named_by_the_plan(self):
        result = self.capture("Closes #77 のための計画。\n", FAKE_GH_ISSUE="77")
        self.assertIn("scripts/comment.sh issue 77", result.stderr)

    def test_capture_refuses_when_the_plan_carries_a_secret(self):
        result = self.capture(
            "手順:\n1. export GITHUB_TOKEN=ghp_aBcDeFgHiJkLmNoPqRsTuVwXyZ0123456789\n",
            FAKE_GH_PR="42",
        )
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.records(), [])  # 秘密を .git の中に置き去りにしない
        self.assertIn("秘密情報", result.stderr)
        # 検出した値そのものを再掲しない (hook の出力も記録に残るため)
        self.assertNotIn("ghp_aBcDeFgHiJkLmNoPqRsTuVwXyZ", result.stderr)

    # --- 着手時の再チェック (ADR-0031 決定 4) ---------------------------------

    def test_capture_refuses_a_plan_without_a_recheck(self):
        """トリアージ済みのラベルは、付いた時点の判断しか表さない (#618)。

        直近 100 Issue のうち 11 件で着手時に完了条件が動いている。#457 は起票時の
        3 条件が着手前に既に満たされており (別の PR が解消していた)、#448 は載せ替える
        対象が 4 つではなく 2 つだった。再チェックは実務では既に行われているのに、
        促すものが何も無かった。
        """
        result = self.capture("## 方針\n\n#12 を直す。\n", recheck=False, FAKE_GH_PR="42")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.records(), [])  # 記録は作らない — 書き直させる
        self.assertIn("完了条件の現況", result.stderr)

    def test_capture_refuses_a_plan_without_an_issue_number(self):
        # どの Issue の完了条件を見たのかが分からないと、突き合わせたことにならない
        result = self.capture(
            "## 方針\n\n完了条件はまだ有効。\n", recheck=False, FAKE_GH_PR="42"
        )
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.records(), [])
        self.assertIn("対象 Issue の番号", result.stderr)

    def test_capture_accepts_the_other_verdicts(self):
        """現況は 3 通りある。「まだ有効」以外も通ること。

        語彙を狭く取ると、正しく再チェックしたプランまで差し戻され、
        MOKUME_PLAN_RECORD=0 で外す癖がついて機構ごと形骸化する
        (check-drawing-evidence.sh が絵の参照を広く取っているのと同じ理由)。
        """
        for plan in (
            "#12 の条件 2 は既に満たされている (PR #34 が解消済み)。\n",
            "#12 の条件 3 は現実に合わないので、Issue 本文を先に更新した。\n",
            "#12 の完了条件を現行コードと突き合わせた。差し替えは要らない。\n",
        ):
            with self.subTest(plan=plan):
                for f in self.records():
                    f.unlink()
                result = self.capture(plan, recheck=False, FAKE_GH_PR="42")
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(len(self.records()), 1, result.stderr)

    # --- Bug の約束と範囲 (ADR-0040 決定 1・#1661) ---------------------------
    # #1659 の実測: 兄弟の口を探さず、同じ根のバグが 1 件ずつ直されていた (同じ根の後発
    # 15 件・見つけた兄弟を同じ PR で閉じたのは 51 件中 4 件)。対象が Bug のプランにだけ、
    # 破られた約束とそれが及ぶ範囲を書かせる

    BUG_PLAN = "# #12 座標のずれを直す\n\n"
    PROMISE = "破られた約束: 変換は保持した形にも同じく効く。\n"
    SCOPE = "及ぶ範囲: rg 'applyMatrix' Sources/ で 3 か所を見た。兄弟は無かった。\n"

    def test_capture_accepts_a_bug_plan_that_names_the_promise_and_its_scope(self):
        result = self.capture(
            self.BUG_PLAN + self.PROMISE + self.SCOPE, FAKE_GH_ISSUE="12", FAKE_GH_ISSUE_TYPE="Bug"
        )
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(len(self.records()), 1, result.stderr)
        self.assertIn("scripts/comment.sh issue 12", result.stderr)
        self.assertNotIn("約束と範囲が見当たりません", result.stderr)

    def test_capture_refuses_a_bug_plan_without_the_promise_or_its_scope(self):
        """約束と範囲は別々に問う — 片方だけ書いたプランには、足りないほうだけを名乗る。

        足りないものの行は「… (」で終わる綴りで見分ける (案内の本文にも同じ語が出るため)。
        """
        promise, scope = "破られた約束 (", "約束が及ぶ範囲 ("
        for plan, missing, present in (
            (self.BUG_PLAN + "直す。\n", (promise, scope), ()),
            (self.BUG_PLAN + self.PROMISE, (scope,), (promise,)),
            (self.BUG_PLAN + self.SCOPE, (promise,), (scope,)),
        ):
            with self.subTest(plan=plan):
                result = self.capture(plan, FAKE_GH_ISSUE="12", FAKE_GH_ISSUE_TYPE="Bug")
                self.assertEqual(result.returncode, 2)
                self.assertIn("約束と範囲が見当たりません", result.stderr)
                self.assertIn("#12", result.stderr)
                for word in missing:
                    self.assertIn(word, result.stderr)
                for word in present:
                    self.assertNotIn(word, result.stderr)
                # 記録は作らない — 残すと guard が直す前のプランの投稿を催促する
                self.assertEqual(self.records(), [])
                self.assertEqual(self.metas(), [])
                self.assertNotIn("scripts/comment.sh issue 12", result.stderr)

    # --- 差し戻し・指示の文面は ADR を開かなくても行動できる (#2139) -------------
    # 差し戻しを読んだエージェントが ADR の番号を辿ると、1 回で 1〜2 万字の文書を読みに行く。
    # 何をすればよいか (書く内容・打つコマンド・やり直しの手順) は文面が言い切り、ADR の番号は
    # 「(理由: ADR-00NN)」の任意の参照に留める。理由の行 (1 行目) は ADR を引かずに言い切る

    def assert_ready_without_an_adr(self, text):
        self.assertEqual(adr_refs_outside_reasons(text), [], "ADR の番号が理由の括弧の外にある:\n" + text)
        self.assertNotIn("ADR-", text.splitlines()[0], "差し戻しの理由の行が ADR を引いている")

    def test_the_recheck_refusal_says_what_to_write_and_how_to_retry(self):
        err = self.capture("## 方針\n\n#12 を直す。\n", recheck=False, FAKE_GH_PR="42").stderr
        self.assert_ready_without_an_adr(err)
        self.assertSays(err, "Issue 本文の完了条件を現行のコードと突き合わせ")
        self.assertSays(err, "「まだ有効」「既に満たされている」「差し替えが要る」のどれかをプランに書いてください")
        self.assertSays(err, "事実のずれ (満たされた条件・動いた行や綴り・数え直した数) は Issue 本文のほうを先に直します")
        self.assertSays(err, "条件を緩める・絞る・差し替えるなら、本文は直さず根拠を Issue にコメントして人の判断を待ちます")
        self.assertSays(err, "プランを直してもう一度 ExitPlanMode を通してください")

    def test_the_bug_scope_refusal_says_what_to_write_and_the_command_to_bundle(self):
        err = self.capture(
            self.BUG_PLAN + "直す。\n", FAKE_GH_ISSUE="12", FAKE_GH_ISSUE_TYPE="Bug"
        ).stderr
        self.assert_ready_without_an_adr(err)
        self.assertSays(err, "破られた約束 — 何が守られるはずだったのか")
        self.assertSays(err, "同じ約束を負う口をどう探したか (探した式を残す)")
        self.assertIn("bash scripts/sub-issue.sh <根> --attach <番号>", err)
        self.assertSays(err, "プランを直してもう一度 ExitPlanMode を通してください")

    def test_the_unattended_instruction_says_to_post_and_go_on_without_waiting(self):
        err = self.capture("計画。\n", FAKE_GH_PR="42", MOKUME_UNATTENDED="1").stderr
        self.assertEqual(adr_refs_outside_reasons(err), [], err)
        self.assertSays(err, "承認は待ちません")
        self.assertSays(err, "投稿したらそのまま実装へ進んでください")

    def test_the_unattended_guard_says_to_post_or_delete_the_record(self):
        self.capture("計画。\n", FAKE_GH_PR="42", MOKUME_UNATTENDED="1")
        err = self.guard(FAKE_GH_PR="42", MOKUME_UNATTENDED="1").stderr
        self.assert_ready_without_an_adr(err)
        self.assertSays(err, "終了せず投稿してください")
        self.assertSays(err, "投稿する内容が無いなら、記録ファイル (--body-file に出ているもの) を消してください")

    def test_capture_does_not_ask_a_plan_whose_targets_are_not_bugs(self):
        """Bug でなければ問わない。型が読めない (型の無い) Issue も問わない側へ倒す。"""
        for type_ in ("Task", ""):
            with self.subTest(type_=type_):
                for f in self.records():
                    f.unlink()
                result = self.capture(
                    self.BUG_PLAN + "直す。\n", FAKE_GH_ISSUE="12", FAKE_GH_ISSUE_TYPE=type_
                )
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(len(self.records()), 1, result.stderr)
                self.assertNotIn("約束と範囲が見当たりません", result.stderr)

    def test_capture_asks_when_any_named_issue_is_a_bug(self):
        """投稿先が PR に確定しても、プランが名乗る Issue に Bug があれば問う。

        型は投稿先ではなく**仕事の対象**の属性である。PR が名乗りを全部閉じるときは出力が
        `pr N` の 1 行になるが、直しているのは名乗った Issue のほうである。
        """
        result = self.capture(
            "# #12 座標のずれを直す\n\nRefs #13\n",
            FAKE_GH_PR_JSON=pr_json(42, closes=[12, 13]),
            FAKE_GH_ISSUE="12",
            FAKE_GH_ISSUE_TYPE_13="Bug",
        )
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.records(), [])
        self.assertIn("#13", result.stderr)
        self.assertIn("破られた約束", result.stderr)

    def test_capture_still_records_when_no_target_exists_yet(self):
        result = self.capture("PR も Issue もまだ無い状態の計画。\n")
        self.assertEqual(len(self.records()), 1)
        self.assertIn("まだありません", result.stderr)

    def test_capture_reports_warnings_for_human_judgement(self):
        result = self.capture("連絡先 alice@example.com を使う。\n", FAKE_GH_PR="42")
        self.assertIn("メールアドレス", result.stderr)
        self.assertEqual(len(self.records()), 1)  # 警告では止めない

    def test_capture_outside_git_is_silent(self):
        outside = Path(self.workdir.name) / "plain"
        outside.mkdir()
        result = subprocess.run(
            ["/bin/bash", str(SCRIPT), "capture"],
            input=json.dumps(
                {"cwd": str(outside), "session_id": "x", "tool_input": {"plan": "計画"}}
            ),
            capture_output=True, text=True, cwd=str(outside), env=self.env(), timeout=30,
        )
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stderr, "")

    # --- プラン本文の取り出し (置き場は Claude Code のバージョンで動く) --------

    def test_capture_reads_the_plan_from_the_tool_response(self):
        # 現行の ExitPlanMode はモデルが引数を取らず、本文は tool_response に返る。
        # tool_input だけを見ていると、ここで無言のまま記録が作られない
        result = self.capture_payload(
            tool_input={"_targetMode": "auto"},
            tool_response={"plan": "## 方針\n\n却下案: 全面書き換え。#12 の完了条件はまだ有効。\n", "isAgent": False},
            FAKE_GH_PR="42",
        )
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(len(self.records()), 1)
        self.assertIn("却下案: 全面書き換え", self.records()[0].read_text(encoding="utf-8"))

    def test_capture_reads_the_plan_from_the_file_it_was_written_to(self):
        plan_file = Path(self.workdir.name) / "plan.md"
        plan_file.write_text(
            "## 方針\n\nファイル越しに渡されたプラン。#12 の完了条件はまだ有効。\n",
            encoding="utf-8",
        )
        result = self.capture_payload(
            tool_input={"_targetMode": "auto"},
            tool_response={"filePath": str(plan_file)},
            FAKE_GH_PR="42",
        )
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn(
            "ファイル越しに渡されたプラン", self.records()[0].read_text(encoding="utf-8")
        )

    def test_capture_speaks_up_when_the_plan_cannot_be_found(self):
        # ExitPlanMode が通った以上プランは必ずある。取り出せないなら異常なので、
        # 黙って諦めると guard も黙り、仕組みごと無言で無効化される
        result = self.capture_payload(
            tool_input={"_targetMode": "auto"}, tool_response={}, FAKE_GH_PR="42"
        )
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.records(), [])
        self.assertIn("取り出せませんでした", result.stderr)
        # 次に直す人のために、受け取ったキーだけを見せる (値は出さない)
        self.assertIn("_targetMode", result.stderr)

    # --- 何もせず終わった理由の可視化 -----------------------------------------

    def test_debug_explains_why_nothing_happened(self):
        outside = Path(self.workdir.name) / "plain"
        outside.mkdir()
        result = subprocess.run(
            ["/bin/bash", str(SCRIPT), "capture"],
            input=json.dumps(
                {"cwd": str(outside), "session_id": "x", "tool_input": {"plan": "計画"}}
            ),
            capture_output=True, text=True, cwd=str(outside),
            env=self.env(MOKUME_PLAN_RECORD_DEBUG="1"), timeout=30,
        )
        self.assertEqual(result.returncode, 0)
        self.assertIn("plan-record:", result.stderr)
        self.assertIn("git リポジトリの外", result.stderr)

    def test_debug_is_off_by_default(self):
        # 通常運転では黙っていること
        result = self.capture_payload(
            tool_input={"plan": "計画。\n"}, MOKUME_PLAN_RECORD="0"
        )
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stderr, "")

    def test_debug_explains_being_disabled(self):
        result = self.capture_payload(
            tool_input={"plan": "計画。\n"},
            MOKUME_PLAN_RECORD="0", MOKUME_PLAN_RECORD_DEBUG="1",
        )
        self.assertEqual(result.returncode, 0)
        self.assertIn("無効化されている", result.stderr)

    # --- 投稿先の解決 -------------------------------------------------------

    def test_capture_posts_to_a_merged_pull_request(self):
        # マージすると PR は MERGED になる。ここで見失うと、規約どおり PR へ
        # 投稿を済ませたセッションほど閉じた Issue へ催促される
        result = self.capture(
            "Closes #77 のための計画。\n",
            FAKE_GH_PR_JSON=pr_json(108, [77], state="MERGED"),
            FAKE_GH_ISSUE="77",
        )
        self.assertIn("scripts/comment.sh pr 108", result.stderr)
        self.assert_not_targeted(77, result.stderr)

    def test_capture_skips_an_abandoned_pull_request(self):
        # 放棄された PR (CLOSED) は器として死んでいるので、名乗った Issue へ回す
        result = self.capture(
            "Closes #77 のための計画。\n", FAKE_GH_PR_JSON=CLOSED_PR, FAKE_GH_ISSUE="77"
        )
        self.assertIn("scripts/comment.sh issue 77", result.stderr)

    def test_capture_ignores_a_hex_suffix_in_the_branch_name(self):
        # claude/<説明>-<6 桁 hex>。936 は無関係な Issue として実在しうるので、
        # 実在確認を通り抜けてプランが撃ち込まれる
        self.git("checkout", "-q", "-b", "claude/batch-issue-cleanup-c936e5")
        result = self.capture("名乗りの無い計画。\n", FAKE_GH_ISSUE="936")
        self.assertIn("まだありません", result.stderr)
        self.assert_not_targeted("936", result.stderr)

    def test_capture_ignores_an_all_digit_hex_suffix(self):
        # hex が全数字だと「区切りに接した数字だけ」の網は通ってしまうので、
        # ここを守っているのは末尾 hex を落とす sed だけになる (#113)
        self.git("checkout", "-q", "-b", "claude/batch-issue-cleanup-123456")
        result = self.capture("名乗りの無い計画。\n", FAKE_GH_ISSUE="123456")
        self.assertIn("まだありません", result.stderr)
        self.assert_not_targeted("123456", result.stderr)

    def test_capture_ignores_digits_glued_to_letters_in_the_branch_name(self):
        # worktree の自動生成名。0127 は英字に挟まれたハッシュの断片
        self.git("checkout", "-q", "-b", "worktree-bridge-cse_0127aTN6krq7fqrr56rh6gbc")
        result = self.capture("名乗りの無い計画。\n", FAKE_GH_ISSUE="127")
        self.assertIn("まだありません", result.stderr)
        self.assert_not_targeted("127", result.stderr)

    def test_capture_still_reads_a_delimited_number_from_the_branch_name(self):
        # 区切りに接した数字は従来どおり拾う (推定の親切さを落とさない)
        for branch in ("issues-123", "fix/123-foo", "claude/fix-123-c936e5"):
            with self.subTest(branch=branch):
                self.git("checkout", "-q", "-b", branch)
                result = self.capture("名乗りの無い計画。\n", FAKE_GH_ISSUE="123")
                self.assertIn("scripts/comment.sh issue 123", result.stderr)

    # --- guard (完了条件 2) ---------------------------------------------------

    def test_GitHubを待っている間に殺されても記録は残る(self):
        """capture が GitHub の区間で timeout に殺されても、.meta が残って guard が拾う (#1024)。

        .meta を書くのが GitHub を叩いた**後**だった頃は、そこで殺されると .md だけが
        残った。guard は .meta しか歩かないので未投稿のまま黙って終わり、STALE_DAYS の
        掃除も届かない — 「プランを GitHub に残す」仕組みが、そのセッションだけ無言で
        無効化される。plan_body が空のときの差し戻し (:567-572) が警戒したのと同じ状態が、
        別経路で成立していた。
        """
        gh = self.bindir / "gh"
        original = gh.read_text(encoding="utf-8")
        # 返らない gh。起動した印を置くので、「GitHub を待っている間」を時間に頼らず作れる。
        # 固定の秒数で殺すと、CPU が混んだ回は GitHub に届く前に殺されて赤になる (#1857)
        started = self.bindir / "gh-started"
        gh.write_text(f"#!/bin/sh\n: > '{started}'\nsleep 60\n", encoding="utf-8")

        capture = subprocess.Popen(
            ["/bin/bash", str(SCRIPT), "capture"],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            text=True,
            cwd=str(self.repo),
            env=self.env(),
        )
        capture.stdin.write(json.dumps(
            {
                "tool_name": "ExitPlanMode",
                "cwd": str(self.repo),
                "session_id": "abcd1234-ef56-7890",
                "tool_input": {"plan": "計画。\n" + RECHECK},
            }
        ))
        capture.stdin.close()
        deadline = time.monotonic() + 30
        while not started.exists() and capture.poll() is None and time.monotonic() < deadline:
            time.sleep(0.05)
        capture.kill()
        capture.wait(timeout=10)
        self.assertTrue(started.exists(), "capture が GitHub に届く前に終わった・または 30 秒で届かなかった")

        self.assertEqual(len(self.metas()), 1, "GitHub を待つ前に .meta が置かれている")
        self.assertEqual(len(self.records()), 1)

        # 投稿先が空の .meta でも、guard は plan_targets で引き直すので催促は成り立つ
        gh.write_text(original, encoding="utf-8")
        result = self.guard(FAKE_GH_PR="42")
        self.assertEqual(result.returncode, 2)
        self.assertIn("scripts/comment.sh pr 42", result.stderr)

    def test_guard_blocks_stop_while_the_plan_is_unposted(self):
        self.capture("計画。\n", FAKE_GH_PR="42")
        result = self.guard(FAKE_GH_PR="42")
        self.assertEqual(result.returncode, 2)
        self.assertIn("scripts/comment.sh pr 42", result.stderr)

    def test_guard_clears_the_record_once_it_is_posted(self):
        self.capture("計画。\n", FAKE_GH_PR="42")
        result = self.guard(
            FAKE_GH_PR="42",
            FAKE_GH_COMMENTS=f"<!-- mokume-plan-record: {self.record_id()} -->",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.records(), [])

    def test_guard_is_not_fooled_by_another_records_marker(self):
        # 投稿済み判定は GitHub 側に問い合わせる。別の記録の目印で黙ってはいけない
        self.capture("計画。\n", FAKE_GH_PR="42")
        result = self.guard(
            FAKE_GH_PR="42",
            FAKE_GH_COMMENTS="<!-- mokume-plan-record: someone-else-1700000000 -->",
        )
        self.assertEqual(result.returncode, 2)
        self.assertEqual(len(self.records()), 1)

    def test_guard_is_not_fooled_by_a_bot_comment_quoting_the_record_id(self):
        """bot の追記の抜粋に記録 ID が混じっても、投稿済みと読まない (#2660)。

        読めば記録を消し、プランは投稿されないまま催促も止まる。人の投稿は従来どおり数える
        (gh の view は作者の型を返さないので、login だけで照らす — scripts/bot-hand.sh)
        """
        self.capture("計画。\n", FAKE_GH_PR="42")
        marker = f"<!-- mokume-plan-record: {self.record_id()} -->"
        bot = {"author": {"login": "github-actions"}, "body": f"```\nAssertionError: {marker}\n```"}
        result = self.guard(
            FAKE_GH_PR="42", FAKE_GH_COMMENTS_JSON=json.dumps({"comments": [bot]})
        )
        self.assertEqual(result.returncode, 2, "bot の抜粋で投稿済みと読んでいる")
        self.assertEqual(len(self.records()), 1)

        human = {"author": {"login": "someone"}, "body": marker + "\n計画。"}
        result = self.guard(
            FAKE_GH_PR="42", FAKE_GH_COMMENTS_JSON=json.dumps({"comments": [bot, human]})
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.records(), [])

    def test_guard_clears_a_record_posted_to_a_merged_pull_request(self):
        self.capture("計画。\n", FAKE_GH_PR_JSON=MERGED_PR)
        result = self.guard(
            FAKE_GH_PR_JSON=MERGED_PR,
            FAKE_GH_COMMENTS=f"<!-- mokume-plan-record: {self.record_id()} -->",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.records(), [])

    def test_guard_is_quiet_when_there_is_nowhere_to_post(self):
        self.capture("PR がまだ無い計画。\n")
        result = self.guard()  # PR も Issue も解決できない
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.records()), 1)  # 記録は残す (急かさないだけ)

    def test_guard_ignores_records_from_another_branch(self):
        self.capture("別ブランチで立てた計画。\n", FAKE_GH_PR="42")
        self.git("checkout", "-q", "-b", "other")
        result = self.guard(FAKE_GH_PR="42")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_guard_gives_up_after_repeated_nags(self):
        """**人が居るとき**は 3 回で諦める (無限に終われないセッションを作らない)。"""
        self.capture("計画。\n", FAKE_GH_PR="42")
        for _ in range(3):
            self.assertEqual(self.guard(FAKE_GH_PR="42").returncode, 2)
        # 4 回目は諦めて人間の判断へ返す
        self.assertEqual(self.guard(FAKE_GH_PR="42").returncode, 0)
        self.assertEqual(self.records(), [])

    # --- 無人セッション (ADR-0036 決定 2 / #1030) ----------------------------
    # 名乗りは MOKUME_UNATTENDED=1 で、立てるのは外に居る起動側である。変わるのは
    # 2 つだけ — capture の言い添えと、guard が諦めないこと。

    def test_guard_never_gives_up_when_unattended(self):
        """諦めた先は「人間の判断へ返す」で、無人には返す先が居ない。

        黙ってしまうと、承認を外した代わりに残すはずのプランがそのまま失われる。
        """
        self.capture("計画。\n", FAKE_GH_PR="42", MOKUME_UNATTENDED="1")
        for _ in range(6):  # MAX_NAGS=3 を十分に超える
            self.assertEqual(
                self.guard(FAKE_GH_PR="42", MOKUME_UNATTENDED="1").returncode, 2
            )
        # 記録も消えない (消えると投稿しようがなくなる)
        self.assertNotEqual(self.records(), [])

    def test_guard_says_it_will_not_fall_silent_when_unattended(self):
        """回数で黙らないことが、差し戻しの文面からも読める。"""
        self.capture("計画。\n", FAKE_GH_PR="42")
        attended = self.guard(FAKE_GH_PR="42").stderr
        self.assertIn("自動的に黙ります", attended)

        self.capture("計画。\n", FAKE_GH_PR="42", MOKUME_UNATTENDED="1")
        unattended = self.guard(FAKE_GH_PR="42", MOKUME_UNATTENDED="1").stderr
        self.assertIn("回数で黙ることはしません", unattended)
        self.assertNotIn("自動的に黙ります", unattended)

    def test_capture_says_approval_is_not_awaited_when_unattended(self):
        """承認を待たないことを capture が言い添える (待つ相手が居ない)。"""
        attended = self.capture("計画。\n", FAKE_GH_PR="42").stderr
        self.assertNotIn("承認は待ちません", attended)

        unattended = self.capture(
            "計画。\n", FAKE_GH_PR="42", MOKUME_UNATTENDED="1"
        ).stderr
        self.assertIn("承認は待ちません", unattended)
        # 記録と投稿先の解決は変わらない — 変えたのは言い添えだけである
        self.assertIn("scripts/comment.sh pr 42", unattended)

    def test_guard_shows_how_to_escape_a_wrong_target(self):
        # 投稿先の推定が外れたとき、差し戻しを読むだけで抜けられる必要がある
        self.capture("計画。\n", FAKE_GH_PR="42")
        result = self.guard(FAKE_GH_PR="42")
        self.assertEqual(result.returncode, 2)
        self.assertIn("投稿先が違う", result.stderr)

    def test_guard_can_be_disabled(self):
        self.capture("計画。\n", FAKE_GH_PR="42")
        result = self.guard(FAKE_GH_PR="42", MOKUME_PLAN_RECORD="0")
        self.assertEqual(result.returncode, 0)

    # --- capture が指示した先も見る (#631) -----------------------------------
    # AGENTS.md は「着手」3 (プランを Issue へ) → 「PR」の順を求めるので、guard の
    # 時点では resolve_target の答えが Issue から PR へ移っている。引き直した先だけを
    # 見ていた頃は、規約どおりに進めたセッションが毎回差し戻されていた。

    # --- 見出しの番号も候補にする (#655) -------------------------------------
    # recheck_missing は本文のどこかに #N が在れば通すが、plan_targets は名乗りの綴りを
    # 要求していた。`対象 Issue: #655` のように書くと片方だけを満たし、番号は本文に在るのに
    # 投稿先が確定しなかった。投稿済みプラン 112 件で測ると、番号はプランのタイトルに書くのが
    # 慣行 (90 件・当たり 98.9%) だったので、そこを見る。

    def test_capture_reads_the_number_from_the_heading(self):
        """見出しの番号で確定する (名乗りが無くてもブランチ名に頼らない)。"""
        result = self.capture("# #646 見出しに番号がある\n\n本文。\n", FAKE_GH_ISSUE="1")
        self.assertNotIn("確定できません", result.stderr)
        self.assertIn("scripts/comment.sh issue 646", result.stderr)

    def test_capture_treats_heading_and_claim_of_the_same_number_as_one(self):
        """見出しと名乗りが同じ番号なら候補は 1 件 (同じ先を 2 度並べない)。"""
        result = self.capture(
            "# #646 見出しと名乗りが揃っている\n\nCloses #646\n", FAKE_GH_ISSUE="1"
        )
        self.assertNotIn("確定できません", result.stderr)
        self.assertIn("scripts/comment.sh issue 646", result.stderr)

    def test_capture_lists_both_when_heading_and_claim_disagree(self):
        """食い違うときは並べる — 見出しを最優先で 1 つに決めると誤爆する (実測で 1 件)。"""
        result = self.capture(
            "# #646 見出しと名乗りが違う\n\nCloses #631\n", FAKE_GH_ISSUE="1"
        )
        self.assertIn("投稿先を確定できません", result.stderr)
        self.assertIn("scripts/comment.sh issue 646", result.stderr)
        self.assertIn("scripts/comment.sh issue 631", result.stderr)

    def test_capture_puts_the_heading_first(self):
        """見出しが先頭の候補になる (催促や跡見が見る「先頭」がそちらであること)。"""
        self.capture("# #646 見出しが先\n\nCloses #631\n", FAKE_GH_ISSUE="1")
        meta = self.metas()[0].read_text(encoding="utf-8")
        targets = [l for l in meta.splitlines() if l.startswith("target=")]
        self.assertEqual(targets, ["target=issue 646", "target=issue 631"])

    def test_capture_ignores_headings_without_a_hash_number(self):
        """`#N` の形でない見出しを拾わない。

        **数字を含む見出しは普通にある** (`### 1. 決めたこと` / `## 3 つの案`)。そこを
        番号と読むと、候補が本文の節番号で埋まって毎回「確定できません」に落ちる。
        """
        result = self.capture(
            "# 番号の無いタイトル\n\n## 3 つの案\n\n### 1. 決めたこと\n\nCloses #646\n",
            FAKE_GH_ISSUE="1",
        )
        self.assertNotIn("確定できません", result.stderr)
        self.assertIn("scripts/comment.sh issue 646", result.stderr)
        # 節番号が候補に混ざっていないこと
        self.assertNotIn("issue 3", result.stderr)
        self.assertNotIn("issue 1 ", result.stderr)

    def test_capture_ignores_a_heading_looking_line_inside_a_code_block(self):
        """コードブロックの中の `# #N` (シェルのコメントなど) を投稿先の番号と読まない (#2816 e)。

        プランは手順をコードブロックで示す。`# #123 ...` と書いたシェルのコメントを見出しと
        読むと、無関係な Issue が候補に混ざって毎回「確定できません」に落ちる。見出しの外の
        番号 (名乗り) は、ブロックの外にあれば従来どおり確定する。
        """
        plan = (
            "## 変更点\n\n```sh\n# #631 の確認\nmake ci-check\n```\n\nCloses #646\n"
        )
        result = self.capture(plan, FAKE_GH_ISSUE="1")
        self.assertNotIn("確定できません", result.stderr)
        self.assertIn("scripts/comment.sh issue 646", result.stderr)
        self.assertNotIn("issue 631", result.stderr)

    def test_capture_still_reads_a_heading_after_a_closed_code_block(self):
        plan = "```sh\n# #631 の確認\n```\n\n# #646 見出し\n"
        result = self.capture(plan, FAKE_GH_ISSUE="1")
        self.assertNotIn("確定できません", result.stderr)
        self.assertIn("scripts/comment.sh issue 646", result.stderr)
        self.assertNotIn("issue 631", result.stderr)

    def test_capture_falls_back_to_the_branch_without_heading_or_claim(self):
        """見出しも名乗りも無ければ従来どおりブランチ名 (実測で 6 件)。"""
        result = self.capture("番号をどこにも書かない計画。\n", FAKE_GH_ISSUE="1")
        # setUp のブランチは feat/plan-123
        self.assertIn("scripts/comment.sh issue 123", result.stderr)

    def test_recheck_message_tells_how_to_write_the_number(self):
        """差し戻し文が、投稿先も確定する書き方を案内する。

        案内が無いと「この検査は通ったのに投稿先が確定しない」綴りを書き手が当てる
        ことになる (#655 で実際に 2 段踏んだ)。
        """
        result = self.capture("番号も現況も書かない計画。\n", recheck=False)
        self.assertEqual(result.returncode, 2)
        self.assertIn("# #N 短い説明", result.stderr)

    def test_send_back_names_the_summary_lines(self):
        """差し戻しの文面が、プランの先頭に置く要約の 2 行を名指す (#3188)。

        AGENTS.md「発言」は長いコメントの先頭に 2 行を求めるが、プランを書く場で
        それが見えないと、着手時のプランは見出しから始まったままになる (#3184 の実例)。
        書き直す瞬間に読む文面で伝える。Bug の約束と範囲の差し戻しも同じ。
        """
        for result in (
            self.capture("番号も現況も書かない計画。\n", recheck=False),
            self.capture(self.BUG_PLAN + "直す。\n", FAKE_GH_ISSUE="12", FAKE_GH_ISSUE_TYPE="Bug"),
        ):
            with self.subTest(stderr=result.stderr[:40]):
                self.assertEqual(result.returncode, 2)
                self.assertSays(result.stderr, "**要約**:")
                self.assertSays(result.stderr, "**人が判断すること**:")

    def test_capture_puts_the_summary_lines_right_after_the_heading(self):
        """先頭に書いた要約の 2 行は、見出し「## 着手時のプラン」の直後にそのまま出る (#3188)。

        並べ替えも判定もしない。書き手が先頭に置けば、投稿でも人が最初に読む位置に来る。
        """
        plan = "**要約**: 直す。\n**人が判断すること**: なし\n\n# #12 見出し\n"
        result = self.capture(plan, FAKE_GH_ISSUE="12")
        self.assertEqual(result.returncode, 2, result.stderr)
        lines = self.records()[0].read_text(encoding="utf-8").splitlines()
        self.assertEqual(lines[1], "## 着手時のプラン")
        self.assertEqual(lines[2], "")
        self.assertTrue(lines[3].startswith("**要約**:"), lines[:6])
        self.assertTrue(lines[4].startswith("**人が判断すること**:"), lines[:6])

    # --- 名乗りが 2 つ以上あれば確定しない (#646) ----------------------------
    # プランは設計を説明する文書なので番号の例示が自然に出る。本来の対象が 2 番目以降に
    # 現れると、最初の 1 件だけを採る規則では無関係な Issue を指した。投稿済みプラン
    # 112 件で測ると誤爆は 2 件で、どちらも「本来の対象が 2 番目以降」だった。

    AMBIGUOUS = "説明として `Closes #631` を引きつつ、対象は別。\n\nCloses #646\n"

    def test_capture_does_not_pick_when_two_numbers_are_claimed(self):
        result = self.capture(self.AMBIGUOUS, FAKE_GH_ISSUE="1")
        self.assertIn("投稿先を確定できません", result.stderr)
        self.assertIn("名乗る番号が 2 件", result.stderr)
        # **両方**が候補として出る (どちらかを機械が選ばない)
        self.assertIn("scripts/comment.sh issue 631", result.stderr)
        self.assertIn("scripts/comment.sh issue 646", result.stderr)

    def test_capture_records_every_candidate(self):
        """確定しなかった候補は記録に残る — guard が取りこぼさないため。"""
        self.capture(self.AMBIGUOUS, FAKE_GH_ISSUE="1")
        meta = self.metas()[0].read_text(encoding="utf-8")
        self.assertIn("target=issue 631", meta)
        self.assertIn("target=issue 646", meta)

    def test_capture_still_picks_a_single_claim(self):
        """名乗りが 1 種類なら従来どおり確定する (112 件のうち 75 件がこれ)。"""
        result = self.capture("対象は 1 つだけ。\n\nCloses #646\n", FAKE_GH_ISSUE="1")
        self.assertNotIn("確定できません", result.stderr)
        self.assertIn("scripts/comment.sh issue 646", result.stderr)

    def test_capture_prefers_the_pull_request_over_many_claims(self):
        """名乗りが何件あっても、その全部を閉じる PR なら PR 1 つに確定する。

        かつては PR が在るだけで打ち切っていたが、それだと別の仕事の PR まで採る
        (#659)。「同じ仕事か」を分けるのは PR が閉じる Issue である。
        """
        result = self.capture(
            self.AMBIGUOUS, FAKE_GH_PR_JSON=pr_json(42, [631, 646]), FAKE_GH_ISSUE="1"
        )
        self.assertNotIn("確定できません", result.stderr)
        self.assertIn("scripts/comment.sh pr 42", result.stderr)

    def test_capture_drops_candidates_that_do_not_exist(self):
        """実在しない番号は候補に並べない (ハッシュの断片を拾うことがある)。"""
        result = self.capture(self.AMBIGUOUS, FAKE_GH_ISSUE="1", FAKE_GH_MISSING="631")
        self.assertNotIn("確定できません", result.stderr)  # 実在するのは 1 件だけ
        self.assertNotIn("issue 631", result.stderr)
        self.assertIn("scripts/comment.sh issue 646", result.stderr)

    def test_guard_nags_with_every_candidate(self):
        """確定しなかったプランも取りこぼさない — 催促のときも候補を並べる。"""
        self.capture(self.AMBIGUOUS, FAKE_GH_ISSUE="1")
        result = self.guard(FAKE_GH_ISSUE="1", FAKE_GH_ISSUE_COMMENTS="")
        self.assertEqual(result.returncode, 2)
        self.assertIn("scripts/comment.sh issue 631", result.stderr)
        self.assertIn("scripts/comment.sh issue 646", result.stderr)

    def test_guard_clears_a_record_posted_to_one_of_the_candidates(self):
        """候補のどれかに載っていれば黙る (全部に投稿させない)。"""
        self.capture(self.AMBIGUOUS, FAKE_GH_ISSUE="1")
        result = self.guard(
            FAKE_GH_ISSUE="1", FAKE_GH_ISSUE_COMMENTS=self.marker()
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.records(), [])

    # --- ブランチの PR が別の仕事なら確定しない (#659) -----------------------
    # AGENTS.md は「着手」3 (プランを Issue へ) → 「PR」(ブランチを切って PR を出す) の順
    # なので、**前の作業のブランチに居るまま次のプランを立てるのは規約どおりの流れ**である。
    # かつては PR が見つかった時点で打ち切っていたため、見出しの番号も名乗りも見ずに
    # 無関係な PR を指した。投稿済みプラン 123 件で測ると、投稿先が PR だったものは
    # 0 件で、「PR ができた後に同じ Issue のプランを取る」ケースも 2 件しかない。

    MISMATCHED = "# #658 変換の口に、引数を 1 つずつ動かした例と絵を付ける\n\n本文。\n"

    def test_capture_lists_both_when_the_pull_request_closes_another_issue(self):
        """#659 の再現 — PR #657 が閉じるのは #599 で、プランの対象は #658。"""
        result = self.capture(
            self.MISMATCHED, FAKE_GH_PR_JSON=pr_json(657, [599]), FAKE_GH_ISSUE="1"
        )
        self.assertIn("投稿先を確定できません", result.stderr)
        self.assertIn("scripts/comment.sh issue 658", result.stderr)
        self.assertIn("scripts/comment.sh pr 657", result.stderr)

    def test_capture_lists_both_for_the_case_left_in_the_records(self):
        """手元の記録に残っていた 2 例目 — PR #652 が閉じるのは #647、対象は #648。"""
        result = self.capture(
            "# #648 MCP サーバの道具は、いまは足さない\n\n本文。\n",
            FAKE_GH_PR_JSON=pr_json(652, [647]),
            FAKE_GH_ISSUE="1",
        )
        self.assertIn("投稿先を確定できません", result.stderr)
        self.assertIn("scripts/comment.sh issue 648", result.stderr)
        self.assertIn("scripts/comment.sh pr 652", result.stderr)

    def test_capture_lists_both_when_the_pull_request_closes_nothing(self):
        """閉じる Issue を名乗らない PR は「同じ仕事」と確かめられない。"""
        result = self.capture(
            self.MISMATCHED, FAKE_GH_PR_JSON=pr_json(657), FAKE_GH_ISSUE="1"
        )
        self.assertIn("投稿先を確定できません", result.stderr)
        self.assertIn("scripts/comment.sh issue 658", result.stderr)
        self.assertIn("scripts/comment.sh pr 657", result.stderr)

    def test_capture_confirms_the_pull_request_that_closes_the_named_issue(self):
        """同じ仕事の PR なら従来どおり確定する (ADR-0002 決定 6 を崩さない)。"""
        result = self.capture(
            "# #637 二重着手の跡を名乗る\n\n本文。\n",
            FAKE_GH_PR_JSON=pr_json(641, [637]),
            FAKE_GH_ISSUE="1",
        )
        self.assertNotIn("確定できません", result.stderr)
        self.assertIn("scripts/comment.sh pr 641", result.stderr)
        self.assert_not_targeted(637, result.stderr)

    def test_capture_confirms_the_pull_request_when_the_plan_names_no_issue(self):
        """番号を名乗らないプランは従来どおり PR へ (置き場の規律)。"""
        result = self.capture(
            "番号を名乗らない計画。\n", FAKE_GH_PR_JSON=pr_json(42), FAKE_GH_ISSUE="1"
        )
        self.assertNotIn("確定できません", result.stderr)
        self.assertIn("scripts/comment.sh pr 42", result.stderr)

    def test_capture_does_not_read_the_branch_name_when_a_pull_request_exists(self):
        """PR が在るならブランチ名の数字へは落ちない。

        ブランチ名は最も脆い経路 (ハッシュの断片を拾うことがある) なので、PR のほうが
        確かである。ここで落ちると、名乗りの無いプランが毎回「確定できません」になる。
        """
        # setUp のブランチは feat/plan-123
        result = self.capture(
            "番号を名乗らない計画。\n", FAKE_GH_PR_JSON=pr_json(42), FAKE_GH_ISSUE="1"
        )
        self.assert_not_targeted(123, result.stderr)

    def test_capture_records_the_issue_before_the_pull_request(self):
        """食い違ったときは両方が記録に残り、名乗った対象が先頭に来る。

        先頭は催促と二重着手の跡見 (#642) が見る位置で、プランが明示した対象のほうが
        ブランチから推定した PR より強い信号である。
        """
        self.capture(
            self.MISMATCHED, FAKE_GH_PR_JSON=pr_json(657, [599]), FAKE_GH_ISSUE="1"
        )
        meta = self.metas()[0].read_text(encoding="utf-8")
        targets = [l for l in meta.splitlines() if l.startswith("target=")]
        self.assertEqual(targets, ["target=issue 658", "target=pr 657"])

    def test_guard_clears_a_record_posted_to_the_named_issue(self):
        """並べた候補のうち Issue 側へ投稿されていれば差し戻さない (#631)。

        誤った先だけを記録していた頃は、投稿済みでも催促が止まらず、記録ファイルを
        消して抜けることになっていた。
        """
        self.capture(
            self.MISMATCHED, FAKE_GH_PR_JSON=pr_json(657, [599]), FAKE_GH_ISSUE="1"
        )
        result = self.guard(
            FAKE_GH_PR_JSON=pr_json(657, [599]),
            FAKE_GH_ISSUE="1",
            FAKE_GH_ISSUE_COMMENTS=self.marker(),
            FAKE_GH_PR_COMMENTS="",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.records(), [])

    # --- 二重着手の跡を名乗る (#642) -----------------------------------------
    # 止めないことが要点。実例では、重複を知った側は知った時点で自分から畳んだので、
    # 要ったのは知らせることだった。自分で解けない差し戻しは押し通す口を要求する。

    def test_capture_does_not_treat_the_in_progress_label_as_a_mark(self):
        """ラベルは跡に数えない。

        ラベルを付けるのは着手するセッション自身なので、規約どおり動くと capture の
        時点で必ず自分が付けたものが在る。しかも付け主は判定できない (エージェントは
        同じ認証で操作するので actor が同じ)。毎回出る注意は意味を失う。
        """
        result = self.capture(
            "計画。\n",
            FAKE_GH_ISSUE="123",
            FAKE_GH_GRAPHQL=issue_state(in_progress=True),
        )
        self.assertNotIn("二重着手", result.stderr)
        self.assertIn("scripts/comment.sh issue 123", result.stderr)

    def test_capture_names_another_sessions_plan_with_its_url(self):
        """別のセッションが載せたプランを、読みに行ける形で名乗る。"""
        result = self.capture(
            "計画。\n",
            FAKE_GH_ISSUE="123",
            FAKE_GH_GRAPHQL=issue_state(
                plans=[("other5678-1700000000", "https://example.invalid/c/1")]
            ),
        )
        self.assertIn("別のセッションのプランが 1 件載っている", result.stderr)
        self.assertIn("https://example.invalid/c/1", result.stderr)

    def test_capture_does_not_point_at_its_own_session(self):
        """自分のセッションが載せたプランは跡に数えない。

        同じセッションで 2 度プランを取ると自分の目印が既に載っている。そこで
        「二重着手かもしれません」と言うと、注意が毎回出て意味を失う。
        """
        result = self.capture(
            "計画。\n",
            FAKE_GH_ISSUE="123",
            # capture が使うセッション ID は abcd1234-ef56-7890 なので接頭辞は abcd1234
            FAKE_GH_GRAPHQL=issue_state(
                plans=[("abcd1234-1700000000", "https://example.invalid/c/1")]
            ),
        )
        self.assertNotIn("二重着手", result.stderr)

    def test_capture_is_quiet_without_any_marks(self):
        result = self.capture(
            "計画。\n", FAKE_GH_ISSUE="123", FAKE_GH_GRAPHQL=issue_state()
        )
        self.assertNotIn("二重着手", result.stderr)

    def test_capture_still_instructs_posting_while_naming_marks(self):
        """名乗っても着手は止めない — 終了コードも投稿の指示も変わらない。"""
        result = self.capture(
            "計画。\n",
            FAKE_GH_ISSUE="123",
            FAKE_GH_GRAPHQL=issue_state(
                plans=[("other5678-1700000000", "https://example.invalid/c/1")]
            ),
        )
        self.assertEqual(result.returncode, 2)  # capture は常に 2 (指示を出すため)
        self.assertIn("scripts/comment.sh issue 123", result.stderr)
        self.assertIn("着手を止めません", result.stderr)
        self.assertEqual(len(self.records()), 1)  # 記録も普通に作られる

    def test_capture_does_not_look_when_the_target_is_a_pull_request(self):
        """投稿先が PR なら見ない (既に自分が着手していて、跡を問う場面ではない)。"""
        result = self.capture(
            "計画。\n",
            FAKE_GH_PR="42",
            FAKE_GH_GRAPHQL=issue_state(
                plans=[("other5678-1700000000", "https://example.invalid/c/1")]
            ),
        )
        self.assertNotIn("二重着手", result.stderr)

    def test_capture_is_quiet_when_github_cannot_be_read(self):
        """跡を引けないときは黙る (材料が無いことは書いた人の落ち度ではない)。"""
        result = self.capture("計画。\n", FAKE_GH_ISSUE="123")  # GRAPHQL を渡さない = exit 1
        self.assertNotIn("二重着手", result.stderr)
        self.assertIn("scripts/comment.sh issue 123", result.stderr)

    # --- まとめ先への二重着手 (#1216) -----------------------------------------
    # #912 と #913 がどちらも #1082 をまとめ、ADR の同じ段を 33 秒差で PR にした。
    # プランはそれぞれ #912 / #913 に載り、共通の #1082 には誰も載せていなかった。

    OTHER = "other5678-1700000000"  # 自分 (abcd1234) ではないセッション
    BUNDLE = "# #913 + #1082: 光の口の説明文\n\n### #1082\n\n段を足す。\n"

    def test_capture_looks_at_every_issue_candidate(self):
        """候補が 2 件なら、2 件目のまとめ先に載ったプランも名乗る。

        かつては候補の先頭しか見なかった。まとめ先はたいてい 2 件目以降に現れる。
        """
        result = self.capture(
            self.BUNDLE,
            FAKE_GH_ISSUE="1",
            FAKE_GH_GRAPHQL_913=issue_state(),
            FAKE_GH_GRAPHQL_1082=issue_state(
                plans=[(self.OTHER, "https://example.invalid/c/1082")]
            ),
        )
        self.assertIn("投稿先を確定できません", result.stderr)
        self.assertIn(
            "#1082 に別のセッションのプランが 1 件載っている (https://example.invalid/c/1082)",
            result.stderr,
        )

    def test_capture_names_a_plan_on_an_open_issue_that_names_the_bundle(self):
        """まとめ先を名乗る別のセッションのプランが、参照元の Issue に載っていれば名乗る。"""
        result = self.capture(
            self.BUNDLE,
            FAKE_GH_ISSUE="1",
            FAKE_GH_GRAPHQL_913=issue_state(),
            FAKE_GH_GRAPHQL_1082=issue_state(
                sources=[
                    (
                        912,
                        "OPEN",
                        [
                            plan_comment(
                                self.OTHER,
                                "https://example.invalid/c/912",
                                "# #912 (+ #1082): 線の載り方\n\n### #1082\n",
                            )
                        ],
                    )
                ]
            ),
        )
        self.assertIn(
            "#1082 を名乗る別のセッションのプランが #912 に載っている "
            "(https://example.invalid/c/912)",
            result.stderr,
        )
        self.assertIn("着手を止めません", result.stderr)
        self.assertEqual(result.returncode, 2)
        self.assertEqual(len(self.records()), 1)

    def test_capture_ignores_a_plan_on_a_closed_source(self):
        """閉じた参照元に載ったプランは終わった仕事なので名乗らない。"""
        for state in ("CLOSED", "MERGED"):
            with self.subTest(state=state):
                result = self.capture(
                    self.BUNDLE,
                    FAKE_GH_ISSUE="1",
                    FAKE_GH_GRAPHQL=issue_state(
                        sources=[
                            (
                                733,
                                state,
                                [
                                    plan_comment(
                                        self.OTHER,
                                        "https://example.invalid/c/733",
                                        "# #733 決定 3\n\nCloses #1082\n",
                                    )
                                ],
                            )
                        ]
                    ),
                )
                self.assertNotIn("二重着手", result.stderr)

    def test_capture_ignores_a_source_plan_that_only_mentions_the_bundle(self):
        """参照元のプランが本文で触れているだけ (名乗っていない) なら名乗らない。

        範囲外や先例として番号を引くのはプランの普通の書き方で、それまで数えると
        注意が毎回出て意味を失う。名乗りの判定は投稿先の解決と同じ拾い方に任せる。
        """
        result = self.capture(
            self.BUNDLE,
            FAKE_GH_ISSUE="1",
            FAKE_GH_GRAPHQL=issue_state(
                sources=[
                    (
                        907,
                        "OPEN",
                        [
                            plan_comment(
                                self.OTHER,
                                "https://example.invalid/c/907",
                                "# #907 減衰\n\n範囲外: #1082 の射程は別に扱う。\n",
                            )
                        ],
                    )
                ]
            ),
        )
        self.assertNotIn("二重着手", result.stderr)

    def test_capture_ignores_its_own_plan_on_a_source(self):
        """参照元に載った自分のセッションのプランは名乗らない。"""
        result = self.capture(
            self.BUNDLE,
            FAKE_GH_ISSUE="1",
            FAKE_GH_GRAPHQL=issue_state(
                sources=[
                    (
                        913,
                        "OPEN",
                        [
                            plan_comment(
                                "abcd1234-1700000000",
                                "https://example.invalid/c/913",
                                self.BUNDLE,
                            )
                        ],
                    )
                ]
            ),
        )
        self.assertNotIn("二重着手", result.stderr)

    # --- ウィンドウから押し出されたプラン (#2660) ----------------------------------------
    # 定期の検査・前検査の赤は、同じ題の open な Issue へ github-actions が追記する (#2658)。
    # 追記が積もると、着手時のプランが comments(last: N) のウィンドウの外へ押し出される。

    BOT = {"__typename": "Bot", "login": "github-actions"}

    @classmethod
    def bot_comment(cls, i):
        """github-actions の追記 (#2658)。GraphQL の comments.nodes と同じ形"""
        return {
            "body": f"定期の検査が赤い ({i} 回目)",
            "url": f"https://example.invalid/bot/{i}",
            "author": cls.BOT,
        }

    @staticmethod
    def human_comment(i):
        return {
            "body": f"人の話 ({i})",
            "url": f"https://example.invalid/human/{i}",
            "author": {"__typename": "User", "login": "someone"},
        }

    def page_log(self):
        return Path(self.workdir.name) / "page-calls"

    def pages_called(self):
        log = self.page_log()
        return log.read_text(encoding="utf-8").splitlines() if log.exists() else []

    def test_capture_finds_a_plan_pushed_out_by_bot_comments(self):
        """完了条件 2 の例: プランの後に bot の追記が 120 件あっても、別のセッションのプランを名乗る。"""
        plan = plan_comment(self.OTHER, "https://example.invalid/c/plan")
        bots = [self.bot_comment(i) for i in range(120)]
        result = self.capture(
            "計画。\n",
            FAKE_GH_ISSUE="123",
            # GraphQL のウィンドウ (last: 100) は bot の追記だけで埋まり、プランは外にある
            FAKE_GH_GRAPHQL=issue_state(comments=bots[-100:], total=121),
            FAKE_GH_PAGES_123=json.dumps([plan] + bots),
            FAKE_GH_PAGE_LOG=str(self.page_log()),
        )
        self.assertIn(
            "#123 に別のセッションのプランが 1 件載っている (https://example.invalid/c/plan)",
            result.stderr,
        )
        self.assertEqual(len(self.pages_called()), 2, "新しい順に 2 ページ遡っていない")
        self.assertIn("着手を止めません", result.stderr)

    def test_capture_counts_only_the_newest_hundred_human_comments(self):
        """溢れても、数える範囲は溢れる前と同じ「新しい順に人の手 100 件」(#2660)。

        全履歴を数えると、終わった過去のセッションのプランまで「別のセッションのプラン」に
        入る (#642 の向きに反する)。添える URL は範囲の中の最新のプラン。
        """
        old = plan_comment(self.OTHER, "https://example.invalid/c/old")
        newer = plan_comment("third999-1700000000", "https://example.invalid/c/newer")
        newest = plan_comment(self.OTHER, "https://example.invalid/c/newest")
        humans = [self.human_comment(i) for i in range(97)]
        bots = [self.bot_comment(i) for i in range(120)]
        result = self.capture(
            "計画。\n",
            FAKE_GH_ISSUE="123",
            FAKE_GH_GRAPHQL=issue_state(comments=bots[-100:], total=221),
            # 古い順: 範囲の外のプラン → 人の 97 件とプラン 2 件 (範囲は人の手 100 件) → bot の追記
            FAKE_GH_PAGES_123=json.dumps(
                [old, newer] + humans[:1] + [self.human_comment("x")] + humans[1:] + [newest] + bots
            ),
        )
        self.assertIn(
            "#123 に別のセッションのプランが 2 件載っている (https://example.invalid/c/newest)",
            result.stderr,
            "範囲の外の古いプランを数えたか、最新でないプランを指している",
        )

    def test_capture_stops_paging_at_the_limit_and_says_so(self):
        """遡るのには上限がある (ページ数・秒数)。越えたら集まった範囲で判定して名乗る (#2660)。

        capture のフックは 20 秒で殺される — 上限の無いページ送りは .meta を書いた後でも
        投稿の指示を出せずに終わる
        """
        plan = plan_comment(self.OTHER, "https://example.invalid/c/plan")
        bots = [self.bot_comment(i) for i in range(250)]
        for name, env in (
            ("ページ数", {"BOT_HAND_MAX_PAGES": "2"}),
            ("跡見の締め切り", {"BOT_HAND_DEADLINE": "0"}),
        ):
            with self.subTest(name):
                log = self.page_log()
                log.unlink(missing_ok=True)
                result = self.capture(
                    "計画。\n",
                    FAKE_GH_ISSUE="123",
                    FAKE_GH_GRAPHQL=issue_state(comments=bots[-100:], total=251),
                    FAKE_GH_PAGES_123=json.dumps([plan] + bots),
                    FAKE_GH_PAGE_LOG=str(log),
                    **env,
                )
                self.assertIn("#123 のコメントは上限まで遡って打ち切った", result.stderr)
                self.assertNotIn("二重着手", result.stderr)
                self.assertEqual(result.returncode, 2)  # 投稿の指示は出る
                self.assertIn("scripts/comment.sh issue 123", result.stderr)
                self.assertLessEqual(len(self.pages_called()), 2)

    def test_capture_does_not_read_a_bot_comment_as_a_plan(self):
        """bot の追記に目印の綴りが混じっても、プランと読まない (#2660 の反証 3)。

        bot の追記は検査の出力の抜粋を載せるので、この検査自身の目印が混じりうる。
        「bot の手か」は scripts/bot-hand.sh の 1 か所が答え、ウィンドウでも遡った先でも同じ定義が効く。
        """
        excerpt = (
            "## 検査の出力\n\n```text\n"
            "AssertionError: <!-- mokume-plan-record: someone-else-1700000000 -->\n```\n"
        )
        in_window = {
            "body": excerpt,
            "url": "https://example.invalid/bot/window",
            "author": {"__typename": "Bot", "login": "github-actions"},
        }
        with self.subTest("ウィンドウ (GraphQL)"):
            result = self.capture(
                "計画。\n",
                FAKE_GH_ISSUE="123",
                FAKE_GH_GRAPHQL=issue_state(comments=[in_window], total=1),
            )
            self.assertNotIn("二重着手", result.stderr)
        with self.subTest("遡った先 (recent_comments)"):
            bots = [self.bot_comment(i) for i in range(120)]
            pushed = dict(in_window, url="https://example.invalid/bot/pushed")
            result = self.capture(
                "計画。\n",
                FAKE_GH_ISSUE="123",
                FAKE_GH_GRAPHQL=issue_state(comments=bots[-100:], total=121),
                FAKE_GH_PAGES_123=json.dumps([pushed] + bots),
            )
            self.assertNotIn("二重着手", result.stderr)
        with self.subTest("人のプランは数える"):
            result = self.capture(
                "計画。\n",
                FAKE_GH_ISSUE="123",
                FAKE_GH_GRAPHQL=issue_state(
                    comments=[
                        in_window,
                        dict(
                            plan_comment(self.OTHER, "https://example.invalid/c/1"),
                            author={"__typename": "User"},
                        ),
                    ],
                    total=2,
                ),
            )
            self.assertIn(
                "#123 に別のセッションのプランが 1 件載っている (https://example.invalid/c/1)",
                result.stderr,
            )

    def test_capture_keeps_its_targets_when_killed_while_looking_for_marks(self):
        """跡見の途中で timeout に殺されても、指示した先は .meta に残る (#2660)。

        跡見はページを遡ることがあり、フックの中で最も遅い区間になりうる。先に書いて
        おかないと、guard が引き直す解決 (PR) だけになり、Issue への投稿を見落とす (#631)
        """
        payload = {
            "tool_name": "ExitPlanMode",
            "cwd": str(self.repo),
            "session_id": "abcd1234-ef56-7890",
            "tool_input": {"plan": "計画。\n" + RECHECK},
        }
        done = subprocess.run(
            ["/bin/bash", str(SCRIPT), "capture"],
            input=json.dumps(payload),
            capture_output=True,
            text=True,
            cwd=str(self.repo),
            env=self.env(FAKE_GH_ISSUE="123", FAKE_GH_GRAPHQL_KILL="1"),
            timeout=30,
            start_new_session=True,  # 偽 gh がグループごと殺す — 検査の走らせ手を巻き込まない
        )
        self.assertLess(done.returncode, 0, "跡見の途中で殺されていない")
        metas = self.metas()
        self.assertEqual(len(metas), 1)
        self.assertIn("target=issue 123", metas[0].read_text(encoding="utf-8"))

    def test_capture_does_not_point_at_its_own_plan_pushed_out(self):
        """遡って拾っても、自分のセッションのプランは数えない。"""
        own = plan_comment("abcd1234-1700000000", "https://example.invalid/c/own")
        bots = [self.bot_comment(i) for i in range(120)]
        result = self.capture(
            "計画。\n",
            FAKE_GH_ISSUE="123",
            FAKE_GH_GRAPHQL=issue_state(comments=bots[-100:], total=121),
            FAKE_GH_PAGES_123=json.dumps([own] + bots),
        )
        self.assertNotIn("二重着手", result.stderr)

    def test_capture_finds_a_source_plan_pushed_out_by_bot_comments(self):
        """参照元のウィンドウ (last: 50) から押し出されたプランも、まとめ先を名乗っていれば名乗る。"""
        plan = plan_comment(
            self.OTHER, "https://example.invalid/c/912", "# #912 (+ #1082): 線の載り方\n\n### #1082\n"
        )
        bots = [self.bot_comment(i) for i in range(60)]
        result = self.capture(
            self.BUNDLE,
            FAKE_GH_ISSUE="1",
            FAKE_GH_GRAPHQL_913=issue_state(),
            FAKE_GH_GRAPHQL_1082=issue_state(sources=[(912, "OPEN", bots[-50:], 61)]),
            FAKE_GH_PAGES_912=json.dumps([plan] + bots),
        )
        self.assertIn(
            "#1082 を名乗る別のセッションのプランが #912 に載っている "
            "(https://example.invalid/c/912)",
            result.stderr,
        )

    def test_capture_does_not_page_when_the_window_holds_everything(self):
        """ウィンドウに収まっていれば遡らない (呼び出しも取得量も #642 のときと同じ)。

        溢れていても、ウィンドウの中の人の手が 100 件あれば範囲はウィンドウで尽きるので遡らない
        """
        plan = plan_comment(self.OTHER, "https://example.invalid/c/1")
        humans = [self.human_comment(i) for i in range(99)]
        for name, window, total in (
            ("収まっている", [plan], 1),
            ("溢れたが人の手が足りている", humans + [plan], 300),
        ):
            with self.subTest(name):
                result = self.capture(
                    "計画。\n",
                    FAKE_GH_ISSUE="123",
                    FAKE_GH_GRAPHQL=issue_state(comments=window, total=total),
                    FAKE_GH_PAGES_123=json.dumps([plan] * total),
                    FAKE_GH_PAGE_LOG=str(self.page_log()),
                )
                self.assertIn("別のセッションのプランが 1 件載っている", result.stderr)
                self.assertEqual(self.pages_called(), [], "ウィンドウで足りるのに遡っている")

    def test_capture_falls_back_to_the_window_when_paging_fails(self):
        """遡れなければ、ウィンドウの分だけで判定する (従来どおり。黙って何も見なくはならない)。"""
        result = self.capture(
            "計画。\n",
            FAKE_GH_ISSUE="123",
            # ウィンドウにもプランが 1 件ある。ページの応答は置かない = 引けない
            FAKE_GH_GRAPHQL=issue_state(
                comments=[plan_comment(self.OTHER, "https://example.invalid/c/1")], total=150
            ),
        )
        self.assertIn("別のセッションのプランが 1 件載っている", result.stderr)

    def test_capture_records_the_target_it_pointed_at(self):
        """指示した先が記録に残ること。ここが空だと guard は引き直しだけに頼る。"""
        self.capture("計画。\n", FAKE_GH_ISSUE="123")
        self.assertIn("target=issue 123", self.metas()[0].read_text(encoding="utf-8"))

    def test_guard_accepts_a_plan_posted_before_the_pull_request_existed(self):
        """#631 の回帰 — Issue へ載せてから PR を立てたセッションを差し戻さない。"""
        self.capture("計画。\n", FAKE_GH_ISSUE="123")  # PR はまだ無い
        result = self.guard(
            FAKE_GH_PR="42",  # ここで PR ができ、解決の先頭が PR へ移る
            FAKE_GH_ISSUE="123",
            FAKE_GH_ISSUE_COMMENTS=self.marker(),
            FAKE_GH_PR_COMMENTS="",  # PR 側には無い — プランは Issue にある
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.records(), [])

    def test_guard_blocks_when_the_plan_is_on_neither(self):
        """本当に未投稿なら、投稿先が動いていても従来どおり差し戻す。"""
        self.capture("計画。\n", FAKE_GH_ISSUE="123")
        result = self.guard(
            FAKE_GH_PR="42",
            FAKE_GH_ISSUE="123",
            FAKE_GH_ISSUE_COMMENTS="",
            FAKE_GH_PR_COMMENTS="",
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("scripts/comment.sh pr 42", result.stderr)
        self.assertEqual(len(self.records()), 1)

    def test_guard_still_requires_the_pull_request_for_a_later_plan(self):
        """PR ができた後に取ったプランは PR 側を要求する。

        「Issue にも PR にも無いこと」で判定すると、ここが黙ってしまい
        AGENTS.md「着手」3 の「PR を出した後は PR へ」が効かなくなる。
        """
        self.capture("計画。\n", FAKE_GH_PR="42", FAKE_GH_ISSUE="123")
        result = self.guard(
            FAKE_GH_PR="42",
            FAKE_GH_ISSUE="123",
            FAKE_GH_ISSUE_COMMENTS=self.marker(),  # Issue に載せても足りない
            FAKE_GH_PR_COMMENTS="",
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("scripts/comment.sh pr 42", result.stderr)

    def test_guard_keeps_the_captured_target_across_nags(self):
        """催促で記録を書き直しても、指示した先が消えないこと。

        1 回目の差し戻しで target 行を落とすと、2 回目からこの仕組みが効かない。
        """
        self.capture("計画。\n", FAKE_GH_ISSUE="123")
        marker = self.marker()
        first = self.guard(
            FAKE_GH_PR="42",
            FAKE_GH_ISSUE="123",
            FAKE_GH_ISSUE_COMMENTS="",
            FAKE_GH_PR_COMMENTS="",
        )
        self.assertEqual(first.returncode, 2)
        second = self.guard(
            FAKE_GH_PR="42",
            FAKE_GH_ISSUE="123",
            FAKE_GH_ISSUE_COMMENTS=marker,
            FAKE_GH_PR_COMMENTS="",
        )
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(self.records(), [])

    def test_guard_falls_back_to_the_current_target_without_a_captured_one(self):
        """target 行を持たない記録 (この仕組みが入る前のもの) は従来どおり。"""
        self.capture("計画。\n", FAKE_GH_ISSUE="123")
        meta = self.metas()[0]
        kept = [
            line
            for line in meta.read_text(encoding="utf-8").splitlines()
            if not line.startswith("target=")
        ]
        meta.write_text("\n".join(kept) + "\n", encoding="utf-8")
        result = self.guard(
            FAKE_GH_PR="42",
            FAKE_GH_PR_COMMENTS=self.marker(),  # 引き直した先に載っていれば黙る
            FAKE_GH_ISSUE_COMMENTS="",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.records(), [])


class PreApprovalCheckTest(HookFixture, unittest.TestCase):
    """承認の前の検査 (#2135・precheck)。

    capture は PostToolUse (ExitPlanMode) で動くので、プランに完了条件の現況や Bug の約束と
    範囲が足りないと、**人がプランを承認した後で**差し戻していた。書き直したプランを人は
    もう一度承認することになり、確認は 1 点のはずが 2 回になる (#1920・#2045 で実際に起きた)。
    precheck は PreToolUse で同じ検査を先に掛け、足りなければ承認の前に書き直させる。

    守りたいのは 4 つ: 足りないプランは承認の前に差し戻る / 足りるプランは止めず、承認の後に
    これまでどおり記録まで進む / 本文を取れない・GitHub が引けないときは通す (検査は消えず、
    承認の後の capture が見る) / 承認の前と後で判定が食い違わない。
    """

    BUG_PLAN = PlanRecordTestCase.BUG_PLAN
    PROMISE = PlanRecordTestCase.PROMISE
    SCOPE = PlanRecordTestCase.SCOPE

    def test_a_plan_without_a_recheck_is_sent_back_before_approval(self):
        result = self.precheck("## 方針\n\n#12 を直す。\n", recheck=False)
        reason = self.denial(result)
        self.assertIsNotNone(reason, "承認の前に差し戻していない")
        self.assertIn("承認の前", reason)
        self.assertIn("完了条件の現況", reason)
        # 直し方は capture と同じ文面 (再チェックの趣旨と、通し直す手順)
        self.assertIn("付いた時点の判断しか表しません", reason)
        self.assertIn("ExitPlanMode を通してください", reason)
        # 記録は作らない — 承認の後の capture が、検査を通ったプランを記録する
        self.assertEqual(self.records(), [])
        self.assertEqual(self.metas(), [])

    def test_a_denial_reason_says_what_to_do_without_opening_an_adr(self):
        """承認の前の差し戻しも、番号を辿らずに直せる (#2139)。

        現況の欠落と、Bug の約束と範囲の欠落の両方を見る (後者は現況を足して、約束と範囲だけを欠かす)。
        """
        for plan, recheck, extra in (
            ("## 方針\n\n#12 を直す。\n", False, {}),
            (self.BUG_PLAN + "直す。\n", True, {"FAKE_GH_ISSUE": "12", "FAKE_GH_ISSUE_TYPE": "Bug"}),
        ):
            with self.subTest(plan=plan):
                reason = self.denial(self.precheck(plan, recheck=recheck, **extra))
                self.assertIsNotNone(reason, "承認の前に差し戻していない")
                self.assertEqual(adr_refs_outside_reasons(reason), [], reason)
                self.assertNotIn("ADR-", reason.splitlines()[0])
                self.assertSays(reason, "プランを直してもう一度 ExitPlanMode を通してください")

    def test_a_plan_without_an_issue_number_is_sent_back_before_approval(self):
        result = self.precheck("## 方針\n\n完了条件はまだ有効。\n", recheck=False)
        reason = self.denial(result)
        self.assertIsNotNone(reason, "承認の前に差し戻していない")
        self.assertIn("対象 Issue の番号", reason)
        self.assertNotIn("完了条件の現況 (", reason)  # 現況は書いてあるので名乗らない

    def test_a_sufficient_plan_passes_in_silence_and_is_recorded_after_approval(self):
        """足りるプランは止めない。記録は従来どおり、承認の後の capture が作る。"""
        plan = "## 方針\n\n却下案: 全面書き換え。\n"
        result = self.precheck(plan, FAKE_GH_PR="42")
        self.assertIsNone(self.denial(result), result.stdout)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, "")
        self.assertEqual(self.records(), [])  # 承認の前は記録を作らない

        captured = self.capture(plan, FAKE_GH_PR="42")
        self.assertEqual(captured.returncode, 2, captured.stderr)
        self.assertEqual(len(self.records()), 1, captured.stderr)
        self.assertIn("scripts/comment.sh pr 42", captured.stderr)

    def test_the_other_verdicts_pass_too(self):
        """現況の語彙は capture と同じに広く取る (狭いと正しいプランまで止める)。"""
        for plan in (
            "#12 の条件 2 は既に満たされている (PR #34 が解消済み)。\n",
            "#12 の条件 3 は現実に合わないので、Issue 本文を先に更新した。\n",
            "#12 の完了条件を現行コードと突き合わせた。差し替えは要らない。\n",
        ):
            with self.subTest(plan=plan):
                result = self.precheck(plan, recheck=False)
                self.assertIsNone(self.denial(result), result.stdout)

    def test_send_back_before_approval_names_the_summary_lines(self):
        """承認の前の差し戻しにも、先頭に置く要約の 2 行の案内が出る (#3188)。"""
        reason = self.denial(self.precheck("番号も現況も書かない計画。\n", recheck=False))
        self.assertIsNotNone(reason, "承認の前に差し戻していない")
        self.assertSays(reason, "**要約**:")
        self.assertSays(reason, "**人が判断すること**:")

    def test_a_plan_without_the_summary_lines_is_not_sent_back(self):
        """要約の 2 行は案内するだけで、判定はしない (#3188・#3150 の「機構は足さない」)。"""
        result = self.precheck("# #12 を直す\n")
        self.assertIsNone(self.denial(result), result.stdout)

    def test_a_bug_plan_without_the_promise_or_its_scope_is_sent_back_before_approval(self):
        """約束と範囲は別々に問う。足りないほうだけを名乗る (capture と同じ)。"""
        promise, scope = "破られた約束 (", "約束が及ぶ範囲 ("
        for plan, missing, present in (
            (self.BUG_PLAN + "直す。\n", (promise, scope), ()),
            (self.BUG_PLAN + self.PROMISE, (scope,), (promise,)),
            (self.BUG_PLAN + self.SCOPE, (promise,), (scope,)),
        ):
            with self.subTest(plan=plan):
                result = self.precheck(plan, FAKE_GH_ISSUE="12", FAKE_GH_ISSUE_TYPE="Bug")
                reason = self.denial(result)
                self.assertIsNotNone(reason, "承認の前に差し戻していない")
                self.assertIn("承認の前", reason)
                self.assertIn("約束と範囲が見当たりません", reason)
                self.assertIn("#12", reason)
                for word in missing:
                    self.assertIn(word, reason)
                for word in present:
                    self.assertNotIn(word, reason)
                self.assertEqual(self.records(), [])
                self.assertEqual(self.metas(), [])

    def test_a_bug_plan_that_names_the_promise_and_its_scope_passes(self):
        result = self.precheck(
            self.BUG_PLAN + self.PROMISE + self.SCOPE,
            FAKE_GH_ISSUE="12",
            FAKE_GH_ISSUE_TYPE="Bug",
        )
        self.assertIsNone(self.denial(result), result.stdout)
        self.assertEqual(result.stdout, "")

    def test_a_plan_whose_targets_are_not_bugs_passes(self):
        """Bug でなければ問わない。型が読めない (型の無い) Issue も問わない側へ倒す。"""
        for type_ in ("Task", ""):
            with self.subTest(type_=type_):
                result = self.precheck(
                    self.BUG_PLAN + "直す。\n", FAKE_GH_ISSUE="12", FAKE_GH_ISSUE_TYPE=type_
                )
                self.assertIsNone(self.denial(result), result.stdout)

    def test_any_named_issue_being_a_bug_is_enough(self):
        """投稿先が PR に確定しても、プランが名乗る Issue に Bug があれば問う (capture と同じ)。"""
        result = self.precheck(
            "# #12 座標のずれを直す\n\nRefs #13\n",
            FAKE_GH_PR_JSON=pr_json(42, closes=[12, 13]),
            FAKE_GH_ISSUE="12",
            FAKE_GH_ISSUE_TYPE_13="Bug",
        )
        reason = self.denial(result)
        self.assertIsNotNone(reason, "承認の前に差し戻していない")
        self.assertIn("#13", reason)
        self.assertIn("破られた約束", reason)

    def test_github_that_cannot_be_read_lets_the_plan_through(self):
        """型を引けないときは止めない — 記録の検査で、着手のゲートではない。

        同じプランが、GitHub から Bug と読めるときは差し戻される (対の確認)。
        """
        plan = self.BUG_PLAN + "直す。\n"
        env = {"FAKE_GH_ISSUE": "12", "FAKE_GH_ISSUE_TYPE": "Bug"}
        self.assertIsNotNone(self.denial(self.precheck(plan, **env)), "前提が崩れている")

        result = self.precheck(plan, FAKE_GH_MISSING="12", **env)
        self.assertIsNone(self.denial(result), result.stdout)
        self.assertEqual(result.stdout, "")

    def test_a_payload_without_the_plan_body_is_let_through(self):
        """本文を取れない版・入力では検査を飛ばす。検査は消えない — 承認の後の capture が見る。"""
        result = self.precheck_payload(
            tool_input={"_targetMode": "auto"}, MOKUME_PLAN_RECORD_DEBUG="1"
        )
        self.assertIsNone(self.denial(result), result.stdout)
        self.assertEqual(result.stdout, "")
        self.assertIn("承認前の検査は飛ばす", result.stderr)  # 飛ばした理由は読める

        later = self.capture_payload(
            tool_input={"_targetMode": "auto"},
            tool_response={"plan": "## 方針\n\n#12 を直す。\n"},  # 現況が無い
        )
        self.assertEqual(later.returncode, 2)
        self.assertEqual(self.records(), [])
        self.assertIn("完了条件の現況", later.stderr)

    def test_the_plan_is_read_from_the_file_when_only_the_path_is_given(self):
        plan_file = Path(self.workdir.name) / "plan.md"
        plan_file.write_text("## 方針\n\n#12 を直す。\n", encoding="utf-8")  # 現況が無い
        result = self.precheck_payload(tool_input={"planFilePath": str(plan_file)})
        reason = self.denial(result)
        self.assertIsNotNone(reason, "ファイル越しのプランを検査していない")
        self.assertIn("完了条件の現況", reason)

    def test_it_can_be_disabled(self):
        result = self.precheck(
            "## 方針\n\n#12 を直す。\n", recheck=False, MOKUME_PLAN_RECORD="0"
        )
        self.assertIsNone(self.denial(result), result.stdout)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, "")

    def test_unattended_sessions_are_asked_the_same(self):
        """無人でも書き直させる (capture と同じ — 承認を待たないだけで、検査は緩めない)。"""
        result = self.precheck(
            "## 方針\n\n#12 を直す。\n", recheck=False, MOKUME_UNATTENDED="1"
        )
        self.assertIsNotNone(self.denial(result), "無人で検査が外れている")
        result = self.precheck("## 方針\n\n直す。\n", MOKUME_UNATTENDED="1")
        self.assertIsNone(self.denial(result), result.stdout)

    def test_the_deny_is_the_shared_json_and_leaves_exit_zero(self):
        """差し戻しの JSON の綴りは guard-lib.sh の hook_deny が持つ (#815)。"""
        result = self.precheck("## 方針\n\n#12 を直す。\n", recheck=False)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(
            list(json.loads(result.stdout)),
            ["hookSpecificOutput"],
        )

    def test_it_agrees_with_capture_on_every_plan(self):
        """承認の前に通ったプランが、承認の後で差し戻されない (人の承認を 2 回にしない)。

        2 つの検査は同じ関数を呼ぶ。語彙を片方だけ変えたときの食い違いを、ここで見つける。
        秘密情報の検査は precheck に含めないので、この表には入れない。
        """
        bug = {"FAKE_GH_ISSUE": "12", "FAKE_GH_ISSUE_TYPE": "Bug"}
        for plan, env in (
            ("## 方針\n\n#12 を直す。\n", {}),
            ("## 方針\n\n完了条件はまだ有効。\n", {}),
            ("## 方針\n\n#12 の完了条件はまだ有効。\n", {}),
            ("#12 の条件 2 は既に満たされている。\n", {}),
            (self.BUG_PLAN + "#12 の完了条件はまだ有効。\n", bug),
            (self.BUG_PLAN + self.PROMISE + "#12 の完了条件はまだ有効。\n", bug),
            (self.BUG_PLAN + self.PROMISE + self.SCOPE + "#12 はまだ有効。\n", bug),
        ):
            with self.subTest(plan=plan, env=env):
                for f in self.records() + self.metas():
                    f.unlink()
                before = self.denial(self.precheck(plan, recheck=False, **env)) is not None
                after = self.capture(plan, recheck=False, **env)
                # capture が差し戻すときは記録を作らない (投稿の指示のときは 1 件残る)
                sent_back_after = after.returncode == 2 and self.records() == []
                self.assertEqual(before, sent_back_after, after.stderr)


class ForeignRepositoryTest(HookFixture, unittest.TestCase):
    """他のリポジトリで立てたプランには手を出さない (#991)。

    記録の置き場は cwd の .git から、投稿先は literal (`this_repo`) から取るので、
    mokume を主として開いたセッションが別のリポジトリで作業していると、**他リポ向けの
    プランに mokume の番号が割り当てられる**。実際に `shinyaoguri/setup#148` のプランが
    `mokume-metal/mokume#148` (無関係な closed Issue) への投稿として案内された。

    ADR-0017 決定 1 の改訂が「守る場面がこのリポジトリの外にあるもの」を外側に残すと
    明示している以上、mokume のセッションが他リポを触るのは想定内で、この形は必ず起きる。
    """

    FOREIGN = "git@github.com:shinyaoguri/setup.git"
    OURS = "git@github.com:mokume-metal/mokume.git"

    def set_origin(self, url):
        self.git("remote", "add", "origin", url)

    def test_capture_is_silent_in_another_repository(self):
        self.set_origin(self.FOREIGN)
        result = self.capture("# #148 別のリポジトリの話\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "", "他リポで喋っている")
        self.assertEqual(result.stdout, "")
        self.assertEqual(self.metas(), [], "他リポの .git に記録を置いている")
        self.assertEqual(self.records(), [])

    def test_precheck_is_silent_in_another_repository(self):
        """承認の前の検査も、他のリポジトリのプランは検査しない (capture と同じ)。"""
        self.set_origin(self.FOREIGN)
        result = self.precheck("# #148 別のリポジトリの話\n", recheck=False)  # 現況が無い
        self.assertIsNone(self.denial(result), result.stdout)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, "")

    def test_precheck_still_checks_in_this_repository(self):
        """自リポでは検査する (黙る側へ倒しすぎていないことの対)。"""
        self.set_origin(self.OURS)
        result = self.precheck("# #148 いつもの作業\n", recheck=False)
        self.assertIsNotNone(self.denial(result), "自リポで検査が外れている")

    def test_capture_says_why_when_asked(self):
        """黙る経路は、切り分けのために理由を読めるようにしておく。"""
        self.set_origin(self.FOREIGN)
        result = self.capture("# #148 別のリポジトリの話\n", MOKUME_PLAN_RECORD_DEBUG="1")
        self.assertEqual(result.returncode, 0)
        self.assertIn("shinyaoguri/setup", result.stderr)

    def test_the_branch_name_number_does_not_leak(self):
        """実際に踏んだ形。番号を運んでいたのは本文ではなくブランチ名だった。

        `plan_targets` のブランチ名からの推定は #659 が入れた正しい経路で、外れて
        いるのは「どのリポジトリの番号として読むか」だけである。
        """
        self.set_origin(self.FOREIGN)
        self.git("checkout", "-q", "-b", "feat/retreat-then-allow-148")
        result = self.capture("# setup#148 判定軸を変える\n")
        self.assert_not_targeted(148, result.stderr)
        self.assertEqual(self.metas(), [])

    def test_guard_does_not_nag_in_another_repository(self):
        """他リポに置き去られた記録を催促しない (催促されると終われなくなる)。"""
        self.capture("計画。\n", FAKE_GH_PR="42")  # origin 未設定のうちに 1 件作る
        self.assertEqual(len(self.records()), 1, "前提が崩れている")
        self.set_origin(self.FOREIGN)
        result = self.guard(FAKE_GH_PR="42")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")

    def test_guard_still_nags_in_this_repository(self):
        """自リポでは従来どおり差し戻す (黙る側へ倒しすぎていないことの対)。"""
        self.capture("計画。\n", FAKE_GH_PR="42")
        self.set_origin(self.OURS)
        result = self.guard(FAKE_GH_PR="42")
        self.assertEqual(result.returncode, 2, result.stdout)

    def test_capture_still_works_in_this_repository(self):
        self.set_origin(self.OURS)
        result = self.capture("# #123 いつもの作業\n")
        self.assertEqual(result.returncode, 2, result.stdout)  # 投稿を指示する差し戻し
        self.assertEqual(len(self.records()), 1)

    def test_a_repository_without_origin_is_unchanged(self):
        """解けないものは従来どおり進める — 使い捨てリポでの検証を黙って壊さない。"""
        result = self.capture("# #123 いつもの作業\n")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertEqual(len(self.records()), 1)

    def test_a_qualified_number_is_not_a_target(self):
        """回帰の固定 — 修飾つきの番号 (owner/repo#N) は投稿先の候補にならない。

        起票時の完了条件 3 は着手時に測ったら既に満たされていた。新しいロジックでは
        なく、**満たされたままであること**をここで留める。
        """
        self.set_origin(self.OURS)
        self.git("checkout", "-q", "-b", "feat/no-number")
        result = self.capture(
            "# shinyaoguri/setup#148 別のリポジトリの話\n\n"
            "対象 Issue: [shinyaoguri/setup#148](https://github.com/shinyaoguri/setup/issues/148)\n"
        )
        self.assert_not_targeted(148, result.stderr)


class SelfContainedTest(unittest.TestCase):
    """エージェント支援がリポジトリ側だけで完結していること (ADR-0017)。

    個人環境のフックが無い開発環境 (他の人・CI・別のエージェント) でも同じ担保が
    効く必要がある。実体もその配線も、この検査でリポジトリ内に閉じていることを見る。
    """

    def setUp(self):
        self.settings = json.loads(SETTINGS.read_text(encoding="utf-8"))
        self.hooks = self.settings.get("hooks", {})

    def commands_for(self, event, matcher=None):
        out = []
        for entry in self.hooks.get(event, []):
            if matcher is not None and entry.get("matcher") != matcher:
                continue
            out += [h.get("command", "") for h in entry.get("hooks", [])]
        return out

    def test_capture_is_wired_to_exit_plan_mode(self):
        commands = self.commands_for("PostToolUse", "ExitPlanMode")
        self.assertTrue(
            any("plan-record.sh" in c and "capture" in c for c in commands),
            f"ExitPlanMode に capture が配線されていない: {commands}",
        )

    def test_precheck_is_wired_to_exit_plan_mode_before_approval(self):
        """承認の前に同じ検査を掛ける (#2135)。PostToolUse だけだと承認の後の差し戻しになる。"""
        commands = self.commands_for("PreToolUse", "ExitPlanMode")
        self.assertTrue(
            any("plan-record.sh" in c and "precheck" in c for c in commands),
            f"ExitPlanMode の承認の前 (PreToolUse) に precheck が配線されていない: {commands}",
        )

    def test_guard_is_wired_to_stop(self):
        commands = self.commands_for("Stop")
        self.assertTrue(
            any("plan-record.sh" in c and "guard" in c for c in commands),
            f"Stop に guard が配線されていない: {commands}",
        )

    def test_hooks_run_the_repository_copy(self):
        # $CLAUDE_PROJECT_DIR 経由 = リポジトリ同梱の実体。~ 起点だと
        # 個人環境のファイルに依存し、他の環境で黙って効かなくなる
        for command in (
            self.commands_for("PreToolUse", "ExitPlanMode")
            + self.commands_for("PostToolUse", "ExitPlanMode")
            + self.commands_for("Stop")
        ):
            if "plan-record.sh" in command:
                self.assertIn("$CLAUDE_PROJECT_DIR", command)

    def test_settings_do_not_reach_into_the_personal_environment(self):
        self.assertNotIn("~/.claude", SETTINGS.read_text(encoding="utf-8"))

    def test_script_does_not_reach_into_the_personal_environment(self):
        self.assertNotIn("~/.claude", SCRIPT.read_text(encoding="utf-8"))

    def test_personal_plugins_are_not_declared(self):
        # ADR-0017 決定 2。宣言すると、入れている人にだけ効く支援がリポジトリの
        # 前提になり、規約が環境によって変わる (#176)。個人が自分の ~/.claude に
        # 何を入れるかは自由で、ここで見るのはリポジトリが要求する側だけ
        for key in ("extraKnownMarketplaces", "enabledPlugins"):
            self.assertNotIn(key, self.settings)

    def test_personal_hook_is_silenced_while_working_here(self):
        # 論点 1: 個人環境にも同種のフックがある。両方動くと二重に指示が出て、
        # 二重に差し戻される。リポ側が担保するので個人側は黙らせる
        self.assertEqual(self.settings.get("env", {}).get("CLAUDE_PLAN_RECORD"), "0")

    def test_ci_watch_hook_is_silenced_while_working_here(self):
        # CI の見届けはリポ側の merge queue と ci-gate が担い、必須チェックが成功すれば
        # queue が merge まで進める。個人環境の CI 見届けフックはそれと重なるだけで、
        # 直す対象が無いまま「直せ」と鳴る (#159 / #194) ので黙らせる。当初の理由だった
        # 承認のゲート (承認待ちで止まる PR) は ADR-0044 で外れた
        self.assertEqual(self.settings.get("env", {}).get("RS_CI_WATCH"), "0")



class StdinDeadlineTest(HookFixture, unittest.TestCase):
    """stdin を待って無言に固まらない (#636)。

    **固まるのは EOF が来ない stdin である。** 空を渡した場合 (< /dev/null) は
    即座に EOF が来るので昔から返っていた — 手で打つと端末やパイプが開いたままで、
    そこで永遠に待っていた。実際に 40 分放置された。
    """

    def test_capture_gives_up_on_a_stdin_that_never_closes(self):
        proc = subprocess.Popen(
            ["/bin/bash", str(SCRIPT), "capture"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            cwd=str(self.repo),
            env=self.env(),
        )
        # **書かず・閉じない。** communicate() は stdin を閉じてしまうので使えない
        try:
            proc.wait(timeout=30)
        except subprocess.TimeoutExpired:
            proc.kill()
            self.fail("期限が効いていない — stdin を閉じるまで終わらない")
        stderr = proc.stderr.read()
        # プロセスは終わっているので閉じてよい (先に閉じると EOF が届いて検査の意味が消える)
        proc.stdin.close()
        proc.stdout.close()
        proc.stderr.close()
        self.assertEqual(proc.returncode, 64)
        self.assertIn("stdin", stderr)

    def test_capture_names_the_requirement(self):
        result = self.run_hook("capture", stdin="")
        self.assertEqual(result.returncode, 64)
        self.assertIn("stdin", result.stderr)

    def test_precheck_names_the_requirement(self):
        result = self.run_hook("precheck", stdin="")
        self.assertEqual(result.returncode, 64)
        self.assertIn("stdin", result.stderr)

    def test_guard_names_the_requirement(self):
        result = self.run_hook("guard", stdin="")
        self.assertEqual(result.returncode, 64)
        self.assertIn("stdin", result.stderr)

    def test_sanitize_stays_out_of_the_way(self):
        result = self.run_hook("sanitize", stdin="")
        self.assertEqual(result.returncode, 0)
        self.assertIn("stdin", result.stderr)

    def test_usage_names_the_stdin_requirement(self):
        result = self.run_hook("no-such-mode", stdin="")
        self.assertIn("stdin", result.stderr)


class ExplicitPlanTest(HookFixture, unittest.TestCase):
    """明示登録の隔離と投稿確認。Claudeの既存ケースは別クラスでそのまま回す。"""

    def env(self, **overrides):
        return super().env(**{"FAKE_GH_ISSUE": "12", **overrides})

    def register(self, text=None, agent="codex", session="session-one", **env):
        path = Path(self.workdir.name) / "plan.md"
        path.write_text(text if text is not None else "#12 を直す。" + RECHECK)
        return subprocess.run(
            ["/bin/bash", str(SCRIPT), "register", "--agent", agent,
             "--session", session, "--body-file", str(path)],
            cwd=self.repo, env=self.env(**env), capture_output=True, text=True, timeout=30,
        )

    def check(self, session="session-one", **env):
        return subprocess.run(
            ["/bin/bash", str(SCRIPT), "check", "--agent", "codex", "--session", session],
            cwd=self.repo, env=self.env(**env), capture_output=True, text=True, timeout=30,
        )

    def explicit_records(self):
        return sorted((self.repo / ".build" / "mokume-plan-records").glob("*/codex/*/*.md"))

    def test_capture_is_separate_and_stop_checks_only_the_same_session(self):
        result = self.register()
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("scripts/comment.sh issue 12", result.stderr)
        self.assertEqual(len(self.explicit_records()), 1)
        self.assertEqual(self.records(), [])
        self.assertEqual(self.guard().returncode, 0)
        self.assertEqual(self.check("session-two").returncode, 0)
        self.assertEqual(self.check().returncode, 2)
        result = self.run_hook("codex-stop", {"cwd": str(self.repo), "session_id": "session-one"})
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("まだ GitHub に残っていません", result.stderr)

    def test_usage_names_the_summary_lines(self):
        """register の使い方が、プランの先頭に置く要約の 2 行を名指す (#3188)。

        Codex はプランを本文ファイルに書いてから register するので、本文の書き方を
        最初に読むのはこの使い方である。
        """
        result = subprocess.run(
            ["/bin/bash", str(SCRIPT), "register", "--no-such-option"],
            cwd=self.repo, env=self.env(), capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(result.returncode, 64, result.stderr)
        self.assertSays(result.stderr, "**要約**:")
        self.assertSays(result.stderr, "**人が判断すること**:")

    def test_codex_stop_does_not_claim_claude_records(self):
        self.assertEqual(self.capture("#12 の変更").returncode, 2)
        result = self.run_hook("codex-stop", {"cwd": str(self.repo), "session_id": "session-one"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.records()), 1)

    def test_same_plan_has_one_marker_and_posted_registration_is_silent(self):
        self.register()
        record = self.explicit_records()[0]
        marker = record.read_text().splitlines()[0]
        self.register()
        self.assertEqual(len(self.explicit_records()), 1)
        self.assertEqual(self.explicit_records()[0].read_text().splitlines()[0], marker)
        result = self.register(FAKE_GH_COMMENTS=marker)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.explicit_records(), [])

    def test_posted_check_removes_only_its_record(self):
        self.register()
        first = self.explicit_records()[0]
        marker = first.read_text().splitlines()[0]
        self.register(session="session-two")
        self.assertEqual(self.check(FAKE_GH_COMMENTS=marker).returncode, 0)
        self.assertEqual(len(self.explicit_records()), 1)
        self.assertIn("session-two", str(self.explicit_records()[0]))

    def test_invalid_scope_and_missing_session_do_not_write(self):
        for session in ("", "../outside", "a/b", "a\nb"):
            with self.subTest(session=session):
                self.assertEqual(self.register(session=session).returncode, 64)
        result = self.run_hook("codex-stop", {"cwd": str(self.repo)})
        self.assertEqual(result.returncode, 64)
        self.assertEqual(self.explicit_records(), [])

    def test_missing_recheck_uses_explicit_retry_and_stores_nothing(self):
        result = self.register("#12 を直す。")
        self.assertEqual(result.returncode, 2)
        self.assertIn("register", result.stderr)
        self.assertNotIn("ExitPlanMode", result.stderr)
        self.assertEqual(self.explicit_records(), [])

    def test_secret_is_not_saved_or_echoed(self):
        secret = "ghp_" + "a" * 36
        result = self.register("#12 " + secret + RECHECK)
        self.assertEqual(result.returncode, 2)
        self.assertNotIn(secret, result.stdout + result.stderr)
        self.assertEqual(self.explicit_records(), [])

    def test_other_worktree_cannot_claim_record_even_on_the_same_branch(self):
        self.register()
        other = Path(self.workdir.name) / "other"
        self.git("worktree", "add", "--force", str(other), "feat/plan-123")
        result = subprocess.run(
            ["/bin/bash", str(SCRIPT), "check", "--agent", "codex", "--session", "session-one"],
            cwd=other, env=self.env(), capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.explicit_records()), 1)


    def test_unwritable_record_location_reports_failure(self):
        (self.repo / ".build").write_text("not a directory")
        result = self.register()
        self.assertEqual(result.returncode, 73, result.stderr)
        self.assertIn("記録の置き場を作れません", result.stderr)

    def test_other_agent_with_the_same_session_is_not_claimed(self):
        self.register(agent="another-agent")
        self.assertEqual(self.check().returncode, 0)
        records = list((self.repo / ".build/mokume-plan-records").glob("*/another-agent/*/*.meta"))
        self.assertEqual(len(records), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
