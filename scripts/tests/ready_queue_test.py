#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""scripts/ready-queue.sh の検査 (#1028)。

固定したいのは十二。

1. **何も打たない。** 判定を手元で打っただけでラベルが付いたり auto-merge が掛かったり
   すると、判定と実行を分けた意味が消える (ADR-0036 決定 1)
2. **`verify: triaged` が無ければ ready に出ない。** 着手ゲートは ADR-0002 決定 1 の
   ままで、この判定はそこを緩めない
3. **着手印が残っているものは busy か dropped に分かれる。** 紐づく PR も手元のブランチも
   無いときだけ dropped で、**それは「落ちた」ではなく「落ちて見える」**である
4. **stock は署名つき・無印・型が Bug / Task / Docs のときだけ。** Design / Feature は
   判断が要る側なので出さない (ADR-0036 決定 6)
5. **行は `<番号> <分類> <説明>` の 3 欄で、描画の見込みを持たない。** 以前は ready の行に
   `drawing?` / `plain?` を付けて描画レーンを分けていたが、専用機が描画を見るようになって
   レーンごと畳んだ (ADR-0036 決定 4 の改訂・#1769)
6. **終了コードが「打てる仕事があるか」を表す。** 呼ぶ側 (外に居るディスパッチャ) が「在庫が
   尽きたので B-1 へ回る」を分岐できる。
   **一覧を読めなかったときも在庫切れと言わない** — 1 ではなく 2 で終える (#1235)
7. **PR の check の状態は読まない。** 以前は、手元で打てる catch-up を ready より先に
   出していた (#1045) が、覆いの機構ごと #879 で畳んだ。PR が赤くても行は増えず、順番を
   引く呼び出しも起きない
8. **自分に証拠の無い着手印は、家族を見てから dropped と呼ぶ** (#1391)。家族は親・兄弟・子で、
   閉じたものは新しいときだけ数える。**家族を渡るのは 1 段だけ**で、家族を通じて busy に
   なったものは証拠にしない。家族を読むのは候補があるときだけで、読めなければ dropped のまま
   そう名乗る
9. **同じ根の群は根で直す** (#1661・ADR-0040 決定 2・3)。親が open な Bug の子と、親が open で
   印の付いた Design の Bug の子 (#2228) は ready に出さず busy (「根 #N で直す」) へ回し、ready の
   件数もそのあとで数える。Task / Feature の親の子・Design の Bug でない子・無印の Design の子は
   ready のまま (無印の Design を待つ間は症状の直しを止めない — ADR-0040 決定 3)。open な Bug の
   子を持つ無印の Design は、子の多い順に decide として最後に出す (終了コードには数えない)。親は
   open な Bug か ready の候補があるときだけ読み、読めなければ ready は従来どおり出してそう名乗る
10. **ready と stock の説明は Issue Type を `[Bug]` の形で先頭に置く** (#2136)。Type は題から
   読めず、Bug は反証の節を要るので、着手の前に目に入る必要がある (#1998)。Type の無い
   Issue は `[-]`。**番号・分類の位置は動かさない** — 既存の読み手は先頭の 2 語を読む
11. **bot の追記だけでは「まだ動いている」にならない** (#2660)。updatedAt だけが新しい着手印と
   open な家族は、ウィンドウの中の timeline に人の手があるかを読む。Bot のコメントと参照だけなら静か。
   人の手・作者の分からない項目・本文の編集・ウィンドウに収まらない項目は動いているとみなす。読むのは
   そういう着手印 / 家族があるときだけで、読めなければ従来どおり updatedAt で測ってそう名乗る
12. **前提 (blocked by) がすべて閉じた無印の段は unblocked に出る** (#3936)。1 本でも open なら
   出ない。印あり・着手中・前提なしは出さず、既存の 5 分類の行は 1 行も変えない (unblocked は後ろに
   足す)。読むのは `gh issue list` の同じ応答で、呼び出しは増やさない。終了コードにも数えない —
   **知らせるだけで、印は付けない**

gh と git は PATH の先頭に置いた偽物へ差し替える。偽物は **--jq を実際に適用する**ので、
検査は判定そのものを踏む。親の印 (labels) は本物と同じく問い合わせが欄を求めたときだけ
返すので、問い合わせから欄が落ちれば Design の根の検査が赤くなる (#2228)。人の手の問い合わせ
(#2660) には、本物と同じく問い合わせの `since:` より前の項目を落とし、問い合わせた番号の分だけを
返す — ウィンドウの境目を渡し損ねれば検査が赤くなる。書き込み系の呼び出しは偽物が知らないので、打とうとすれば
落ちる (1 は呼び出しログと終了コードの両方で見る)。

実行は make ci-check (CI もこれを呼ぶ)。
"""

import json
import os
import subprocess
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
QUEUE = REPO / "scripts" / "ready-queue.sh"

FAKE_GH = """#!/bin/bash
printf '%s\\n' "$*" >> "$GH_CALLS"

filter=""
prev=""
for a in "$@"; do
  if [ "$prev" = "--jq" ]; then filter=$a; fi
  prev=$a
done

emit() { # $1=JSON ファイル
  [ -f "$1" ] || { printf '%s' ""; return 0; }
  if [ -n "$filter" ]; then jq -r "$filter" < "$1"; else cat "$1"; fi
}

# 一覧の読み取りを失敗させる。FAIL_LIST に issue / pr を渡す (#1235)。
# 綴りは古い gh が実際に出したもの (issueType は gh 2.94.0 からの欄)
if [ "$1 $2" = "${FAIL_LIST:-} list" ]; then
  echo 'Unknown JSON field: "issueType"' >&2
  exit 1
fi

if [ "$1 $2" = "issue list" ]; then emit "$FIX/issues.json"; exit 0; fi
if [ "$1 $2" = "pr list" ]; then emit "$FIX/prs.json"; exit 0; fi

# **URL は $2 から取る** — "$*" には --jq の値まで混ざる
if [ "$1" = "api" ]; then
  case "$2" in
    # merge queue の並び (#1266)。既定は空
    graphql) [[ "$*" == *"mergeQueue{"* ]] && { printf '%s\\n' ${QUEUED_PRS:-}; exit 0; }
      # ウィンドウの中の人の手 (#2660)。本物と同じく since より前の項目を落とし (filteredCount は
      # 落とした後の件数 + ウィンドウに収まらなかった hidden。本物も since を反映する — 実物で確かめた
      # 値は ready-queue.sh の read_hands の頭)、問い合わせた番号の分だけを返す。
      # FAIL_HANDS で読み取りを失敗させる
      if [[ "$*" == *"timelineItems(since:"* ]]; then
        [ -z "${FAIL_HANDS:-}" ] || { echo 'HTTP 502: Bad Gateway' >&2; exit 1; }
        since=$(printf '%s' "$*" | sed -n 's/.*timelineItems(since: "\\([^"]*\\)".*/\\1/p')
        asked=$(printf '%s' "$*" | grep -o 'i[0-9]*: issue' | sed 's/: issue//' | jq -R . | jq -sc .)
        # 手 (author / actor) は、問い合わせがその種類に断片で求めたときだけ返す — 本物も
        # 求めない欄は返さない。いつも返すと、断片から種類が落ちても検査は緑のままになる
        handed=$(printf '%s' "$*" | grep -oE 'on [A-Za-z]+ [{] (actor|author)' |
          awk '{ print $2 }' | jq -R . | jq -sc .)
        jq --arg s "$since" --argjson asked "$asked" --argjson handed "$handed" '
          .data.repository |= with_entries(select(.key as $k | $asked | index($k))
            | .value.timelineItems |= ((.nodes |= map(select(.createdAt >= $s)
                | if (.__typename as $t | $handed | index($t)) then . else del(.author, .actor) end))
              | .filteredCount = (.hidden // 0) + (.nodes | length) | del(.hidden)))' \\
          "$FIX/hands.json" > "$FIX/hands-asked.json"
        emit "$FIX/hands-asked.json"; exit 0
      fi
      # open な Bug と ready の候補の親 (#1661)。家族の問い合わせとは issueType の綴りで
      # 見分ける (家族のほうは型を読まない)。FAIL_PARENTS で読み取りを失敗させる
      if [[ "$*" == *"issueType"* ]]; then
        [ -z "${FAIL_PARENTS:-}" ] || { echo 'HTTP 502: Bad Gateway' >&2; exit 1; }
        # 親の印 (labels) は、問い合わせが欄を求めたときだけ返す — 本物も求めない欄は返さない。
        # いつも返すと、問い合わせから欄が落ちても検査は緑のまま、本番では印が常に「無い」と
        # 読まれて Design の根が黙って効かなくなる (#2228)
        # 候補自身の子と最後の開き直しの手 (#3036) も同じ作法 — 欄を求めなければ返さない
        # 問い合わせた番号の分だけ返す (本物もそう。問い合わせから番号が落ちれば、その Issue の
        # 判定は黙って効かなくなる — 開き直された親を stock・decide へ届ける口 (#3036))
        asked=$(printf '%s' "$*" | grep -o 'i[0-9]*: issue' | sed 's/: issue//' | jq -R . | jq -sc .)
        jq --argjson asked "$asked" '
          .data.repository |= with_entries(select(.key as $k | $asked | index($k)))' \\
          "$FIX/parents.json" > "$FIX/parents-asked.json"
        for field in 'labels(' 'subIssues(' 'subIssuesSummary' 'timelineItems(' 'closes' 'createdAt'; do
          if [[ "$*" != *"$field"* ]]; then
            jq --arg f "${field%(}" '
              walk(if type == "object" then del(.[$f]) else . end)' "$FIX/parents-asked.json" \\
              > "$FIX/parents-tmp.json"
            mv "$FIX/parents-tmp.json" "$FIX/parents-asked.json"
          fi
        done
        emit "$FIX/parents-asked.json"; exit 0
      fi
      # 着手印の家族 (#1391)。FAIL_FAMILY で読み取りを失敗させる
      if [[ "$*" == *"subIssues"* ]]; then
        [ -z "${FAIL_FAMILY:-}" ] || { echo 'HTTP 502: Bad Gateway' >&2; exit 1; }
        emit "$FIX/family.json"; exit 0
      fi ;;
  esac
fi

echo "偽 gh が知らない呼び出し: $*" >&2
exit 1
"""

FAKE_GIT = """#!/bin/bash
printf '%s\\n' "$*" >> "$GIT_CALLS"

if [ "$1 $2" = "worktree list" ]; then cat "$FIX/worktrees.txt"; exit 0; fi

echo "偽 git が知らない呼び出し: $*" >&2
exit 1
"""

# GNU の date のふり (ubuntu の当番が走るときの形・#3366)。-v は知らない option として断り、
# `-u -d "<N> minutes ago" <書式>` は手元の BSD date の -v に直して答える (このホストでも通すため)
FAKE_DATE_GNU = """#!/bin/bash
for a in "$@"; do
  case "$a" in -v*) echo "date: invalid option -- 'v'" >&2; exit 1 ;; esac
done
if [ "$1 $2" = "-u -d" ]; then
  n=${3%% *}
  exec /bin/date -u -v-"${n}"M "$4"
fi
exec /bin/date "$@"
"""

SIGNATURE = "🤖 Assisted by [Claude Code](https://claude.com/claude-code)"

# 既定は「ずっと前」。静けさを見る検査だけが新しい時刻を渡す
LONG_AGO = "2020-01-01T00:00:00Z"


def issue(
    number, *, title="なにか", body="", labels=(), type_=None, updated=LONG_AGO, blocked_by=None, beyond=0
):
    """open な Issue 1 件。`gh issue list --json` と同じ形。

    blocked_by は前提 (#3936) で、{番号: "OPEN" か "CLOSED"}。渡さなければ欄ごと載せない (欄を
    求めない古い問い合わせの応答の形)。beyond は応答に載らなかった前提の数 (totalCount にだけ数える)
    """
    row = {
        "number": number,
        "title": title,
        "body": body,
        "labels": [{"name": name} for name in labels],
        "issueType": None if type_ is None else {"name": type_},
        "updatedAt": updated,
    }
    if blocked_by is not None:
        row["blockedBy"] = {
            "nodes": [{"number": n, "state": state} for n, state in blocked_by.items()],
            "totalCount": len(blocked_by) + beyond,
        }
    return row


def closing_pr(number, *, closes=(), repo="mokume-metal/mokume", body=""):
    """open な PR と、それが閉じる Issue。body は `Refs #N` などの本文 (#3366)。"""
    owner, name = repo.split("/")
    return {
        "number": number,
        "title": f"PR {number}",
        "body": body,
        "closingIssuesReferences": [
            {"number": n, "repository": {"owner": {"login": owner}, "name": name}}
            for n in closes
        ],
    }


def member(number, state="OPEN", updated=LONG_AGO):
    """家族の 1 人。GraphQL の subIssues.nodes と同じ形"""
    return {"number": number, "state": state, "updatedAt": updated}


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def family_response(families):
    """{候補: {"parent": member か None, "siblings": [...], "children": [...]}} から応答を組む。

    siblings は親の子すべてで、本物と同じく候補自身も混ぜて返す (除くのはスクリプトの仕事)
    """
    repo = {}
    for n, f in families.items():
        parent = f.get("parent")
        if parent is not None:
            parent = dict(parent, subIssues={"nodes": [member(n)] + list(f.get("siblings", []))})
        repo[f"i{n}"] = {"parent": parent, "subIssues": {"nodes": list(f.get("children", []))}}
    return {"data": {"repository": repo}}


def parent(number, state="OPEN", type_="Bug", labels=()):
    """親の 1 件。GraphQL の parent と同じ形 (印は Design の根を見分けるのに読む — #2228)"""
    return {
        "number": number,
        "state": state,
        "issueType": None if type_ is None else {"name": type_},
        "labels": {"nodes": [{"name": name} for name in labels]},
    }


def reopen(login, kind="Bot"):
    """最後の開き直し 1 件。GraphQL の timelineItems(itemTypes: [REOPENED_EVENT]) と同じ形"""
    return {"actor": {"__typename": kind, "login": login}}


def closed_by(pr=None, at="2026-10-30T06:29:49Z", kind="PullRequest"):
    """最後の close 1 件。GraphQL の timelineItems(itemTypes: [CLOSED_EVENT]) と同じ形 (#3559)。

    pr を渡すと closer がその PR になる。None なら手で閉じた形 (closer が null)。
    kind を変えるとコミットなど PR 以外の closer になる
    """
    closer = None if pr is None else {"__typename": kind, "number": pr}
    return {"createdAt": at, "closer": closer}


def parents_response(parents, selves=None):
    """{番号: parent(...) か None} から応答を組む。載っていない番号は親を持たない。

    selves は {番号: {"children": [member(...)], "reopened": reopen(...) か None,
    "beyond": 最初のページに載らない open の子の数, "closed": closed_by(...) か None,
    "created": 作られた時刻}}。番号自身の子と最後の開き直しの手で、
    親と同じ 1 回の応答に載る (#3036)。子の数は subIssuesSummary (ページに依らない) が持ち、
    載らない子 (beyond) はそこにだけ数えられる (本物は 100 件目までしかページに載せない)
    """
    repo = {f"i{n}": {"parent": p} for n, p in parents.items()}
    for n, me in (selves or {}).items():
        entry = repo.setdefault(f"i{n}", {"parent": None})
        children = list(me.get("children", []))
        entry["subIssues"] = {"nodes": children}
        entry["subIssuesSummary"] = {
            "total": len(children) + me.get("beyond", 0),
            "completed": sum(1 for c in children if c["state"] != "OPEN"),
        }
        entry["timelineItems"] = {"nodes": [me["reopened"]] if me.get("reopened") else []}
        entry["closes"] = {"nodes": [me["closed"]] if me.get("closed") else []}
        entry["createdAt"] = me.get("created", LONG_AGO)
    return {"data": {"repository": repo}}


def ago(minutes):
    return (datetime.now(timezone.utc) - timedelta(minutes=minutes)).strftime(
        "%Y-%m-%dT%H:%M:%SZ"
    )


def bot_comment(minutes_ago):
    """`github-actions` の追記 (#2658)。GraphQL の timelineItems の IssueComment と同じ形"""
    return {
        "__typename": "IssueComment",
        "createdAt": ago(minutes_ago),
        "author": {"__typename": "Bot", "login": "github-actions"},
    }


def human_comment(minutes_ago):
    return {
        "__typename": "IssueComment",
        "createdAt": ago(minutes_ago),
        "author": {"__typename": "User", "login": "someone"},
    }


def hands_response(hands):
    """{番号: {"nodes": [...], "edited": 時刻か None, "hidden": ウィンドウに収まらなかった件数}} から応答を組む。

    nodes はウィンドウの外も含めて渡す (落とすのは偽 gh が問い合わせの since で行う)
    """
    return {
        "data": {
            "repository": {
                f"i{n}": {
                    "lastEditedAt": h.get("edited"),
                    "timelineItems": {"nodes": list(h.get("nodes", [])), "hidden": h.get("hidden", 0)},
                }
                for n, h in hands.items()
            }
        }
    }


class ReadyQueueTest(unittest.TestCase):
    def run_queue(
        self,
        issues,
        prs=(),
        worktrees="",
        families=None,
        parents=None,
        hands=None,
        selves=None,
        gnu_date=False,
        **extra_env,
    ):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            fix = tmp / "fixtures"
            fix.mkdir()
            (fix / "issues.json").write_text(json.dumps(issues), encoding="utf-8")
            (fix / "prs.json").write_text(json.dumps(list(prs)), encoding="utf-8")
            (fix / "worktrees.txt").write_text(worktrees, encoding="utf-8")
            if families is not None:
                (fix / "family.json").write_text(
                    json.dumps(family_response(families)), encoding="utf-8"
                )
            (fix / "parents.json").write_text(
                json.dumps(parents_response(parents or {}, selves)), encoding="utf-8"
            )
            (fix / "hands.json").write_text(
                json.dumps(hands_response(hands or {})), encoding="utf-8"
            )

            bindir = tmp / "bin"
            bindir.mkdir()
            bins = [("gh", FAKE_GH), ("git", FAKE_GIT)]
            if gnu_date:
                bins.append(("date", FAKE_DATE_GNU))
            for name, body in bins:
                path = bindir / name
                path.write_text(body, encoding="utf-8")
                path.chmod(0o755)

            calls = tmp / "gh-calls"
            env = dict(os.environ)
            env.update(
                PATH=f"{bindir}:{env['PATH']}",
                FIX=str(fix),
                GH_CALLS=str(calls),
                GIT_CALLS=str(tmp / "git-calls"),
                GITHUB_REPOSITORY="mokume-metal/mokume",
            )
            env.update(extra_env)
            done = subprocess.run(
                ["/bin/bash", str(QUEUE)],
                env=env,
                capture_output=True,
                text=True,
                errors="replace",
            )
            log = calls.read_text(encoding="utf-8") if calls.exists() else ""
            return done, log

    def lines_by_number(self, stdout):
        out = {}
        for line in stdout.splitlines():
            number, kind, rest = line.split(" ", 2)
            out[int(number)] = (kind, rest)
        return out

    # 1. 何も打たない
    def test_reads_only(self):
        done, log = self.run_queue([issue(1, labels=["verify: triaged"])])
        self.assertEqual(done.returncode, 0, done.stderr)
        for verb in ("issue edit", "pr merge", "issue create", "issue close", "--add-label"):
            self.assertNotIn(verb, log, f"判定が {verb} を打っている:\n{log}")
        self.assertIn("issue list", log)
        self.assertIn("pr list", log)

    # 2. verify: triaged が無ければ ready に出ない
    def test_untriaged_is_not_ready(self):
        done, _ = self.run_queue(
            [
                issue(1, labels=["verify: triaged"]),
                issue(2, type_="Bug"),  # 無印・署名なし
            ]
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1][0], "ready")
        self.assertNotIn(2, seen, "無印の Issue が出ている")

    # 3. 着手印は busy か dropped へ分かれる
    def test_in_progress_splits(self):
        issues = [
            issue(10, labels=["verify: triaged", "status: in progress"]),
            issue(11, labels=["verify: triaged", "status: in progress"]),
            issue(12, labels=["verify: triaged", "status: in progress"]),
            issue(13, labels=["verify: triaged"]),
        ]
        done, _ = self.run_queue(
            issues,
            prs=[closing_pr(90, closes=[10])],
            worktrees="worktree /w/issue-11-abc\nbranch refs/heads/fix/whatever\n",
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[10][0], "busy")
        self.assertIn("PR #90", seen[10][1])
        self.assertEqual(seen[11][0], "busy", "手元の worktree を見ていない")
        self.assertEqual(seen[12][0], "dropped")
        self.assertEqual(seen[13][0], "ready")

    # 3b. 番号の部分一致で「生きている」へ倒れない
    def test_worktree_match_is_not_substring(self):
        done, _ = self.run_queue(
            [issue(27, labels=["status: in progress"])],
            worktrees="worktree /w/issue-1279-abc\n",
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[27][0], "dropped", "1279 が 27 に当たっている")

    # 3c. 番号を持たない名前 (16 進の worktree 名・パスの親の uid) には当たらない (#3377)
    def test_worktree_match_ignores_hex_names_and_parent_dirs(self):
        done, _ = self.run_queue(
            [
                issue(1339, labels=["status: in progress"]),
                issue(501, labels=["status: in progress"]),
                issue(1637, labels=["status: in progress"]),
            ],
            worktrees=(
                "worktree /w/.claude/worktrees/agent-a3bc1339c2c201fa4\n"
                "branch refs/heads/worktree-agent-a3bc1339c2c201fa4\n\n"
                "worktree /private/tmp/claude-501/x/scratchpad/wt-1637\n"
            ),
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1339][0], "dropped", "16 進の worktree 名に当たっている")
        self.assertEqual(seen[501][0], "dropped", "パスの親ディレクトリの uid に当たっている")
        self.assertEqual(seen[1637][0], "busy", "末尾の名前の番号に当たっていない")

    # 3c-2. `.claude/worktrees/` の `<スラグ>-<16 進 6 桁>` 型の接尾辞にも当たらない (#3377 の反証)
    def test_worktree_match_ignores_slug_hex_suffix(self):
        done, _ = self.run_queue(
            [
                issue(55719, labels=["status: in progress"]),  # ci-test-improvement-55719b
                issue(686, labels=["status: in progress"]),  # ブランチ claude/…-c686f1
                issue(1339, labels=["status: in progress"]),  # ci-fix-1339ab
                issue(3267, labels=["status: in progress"]),  # merge-3267b (5 桁・当てる)
                issue(3345, labels=["status: in progress"]),  # r1-3345 (当てる)
                issue(3243, labels=["status: in progress"]),  # gui3243 (当てる)
            ],
            worktrees=(
                "worktree /w/.claude/worktrees/ci-test-improvement-55719b\n"
                "branch refs/heads/claude/task-coordination-subagent-c686f1\n\n"
                "worktree /w/.claude/worktrees/ci-fix-1339ab\n\n"
                "worktree /w/merge-3267b\n"
                "worktree /w/other\nbranch refs/heads/refute/r1-3345\n"
                "worktree /w/gui3243\n"
            ),
        )
        seen = self.lines_by_number(done.stdout)
        for n in (55719, 686, 1339):
            self.assertEqual(seen[n][0], "dropped", f"#{n} が 16 進の接尾辞に当たっている")
        for n in (3267, 3345, 3243):
            self.assertEqual(seen[n][0], "busy", f"#{n} に当たっていない")

    # 3c-3. 数字だけの `agent-3377` は人が付けた番号かもしれないので、落とさない
    def test_worktree_match_keeps_all_digit_agent_name(self):
        done, _ = self.run_queue(
            [issue(3377, labels=["status: in progress"])],
            worktrees="worktree /w/agent-3377\n",
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[3377][0], "busy", "数字だけの agent-3377 を落としている")

    # 3c'. 英字に続く番号・ブランチの名前の番号には当たり続ける
    def test_worktree_match_keeps_letter_prefixed_numbers(self):
        issues = [
            issue(n, labels=["status: in progress"]) for n in (3243, 3345, 3087, 3500, 243)
        ]
        done, _ = self.run_queue(
            issues,
            worktrees=(
                "worktree /a/merge-3243\n"
                "worktree /a/other\nbranch refs/heads/refute/r1-3345\n"
                "worktree /a/m3087\n"
                "worktree /a/gui3500\n"
            ),
        )
        seen = self.lines_by_number(done.stdout)
        for n in (3243, 3345, 3087, 3500):
            self.assertEqual(seen[n][0], "busy", f"#{n} に当たっていない")
        self.assertEqual(seen[243][0], "dropped", "3243 が 243 に当たっている")

    # 3c''. 家族の照合も同じ関数を通る — 16 進の名前にしか現れない子は証拠にならない
    def test_family_ignores_hex_worktree_names(self):
        done, _ = self.run_queue(
            [issue(20, labels=["status: in progress"]), issue(1339)],
            worktrees=(
                "worktree /w/.claude/worktrees/agent-a3bc1339c2c201fa4\n"
                "worktree /w/wt-77\n"
            ),
            families={20: {"children": [member(1339), member(77)]}},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[20][0], "busy", "末尾の名前の番号を持つ子が証拠にならない")
        self.assertIn("家族 #77", seen[20][1])
        self.assertNotIn("#1339", seen[20][1], "16 進の名前に当たった子を証拠にしている")

    def test_family_only_hex_match_stays_dropped(self):
        done, _ = self.run_queue(
            [issue(20, labels=["status: in progress"]), issue(1339)],
            worktrees="worktree /w/.claude/worktrees/agent-a3bc1339c2c201fa4\n",
            families={20: {"children": [member(1339)]}},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[20][0], "dropped", "16 進の名前に当たった子で生きていると読んでいる")

    # 3e. 当番 (stall-watch) が打つ形: 閾値 3 日で、手元の Mac の date と ubuntu の GNU の date が
    # 同じ行を出す (#3366)。GNU の分岐は `date -v` が断られたときの `date -d` である
    def test_stale_claims_at_three_day_threshold(self):
        issues = [
            # #2507 の形: 印も人の最後の手も古い
            issue(2507, labels=["status: in progress"]),
            # #2251 の形: 人の手は 12 日前で止まり、その後は bot の追記だけが続く
            issue(2251, labels=["status: in progress"], updated=ago(30)),
            # 2 日前に人がコメントした着手
            issue(2400, labels=["status: in progress"], updated=ago(2 * 24 * 60)),
        ]
        hands = {
            2251: {"nodes": [human_comment(12 * 24 * 60), bot_comment(30)]},
            2400: {"nodes": [human_comment(2 * 24 * 60)]},
        }
        outputs = []
        for gnu in (False, True):
            with self.subTest(gnu_date=gnu):
                done, _ = self.run_queue(issues, hands=hands, gnu_date=gnu, DROPPED_MINUTES="4320")
                seen = self.lines_by_number(done.stdout)
                self.assertEqual(seen[2507][0], "dropped", done.stdout)
                self.assertEqual(seen[2251][0], "dropped", "bot の追記で生きていると読んでいる")
                self.assertEqual(seen[2400][0], "busy", "2 日前の人の手を静かと読んでいる")
                outputs.append(done.stdout)
        self.assertEqual(outputs[0], outputs[1], "手元の date と GNU の date で行が違う")

    # 3f. 閾値の境目: 閾値ちょうど (静か) と 1 分前 (まだ動いている)
    def test_threshold_boundary(self):
        threshold = 4320
        done, _ = self.run_queue(
            [
                issue(70, labels=["status: in progress"], updated=ago(threshold)),
                issue(71, labels=["status: in progress"], updated=ago(threshold - 1)),
            ],
            DROPPED_MINUTES=str(threshold),
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[70][0], "dropped", "閾値ちょうどを静かと読んでいない")
        self.assertEqual(seen[71][0], "busy", "閾値の 1 分前を静かと読んでいる")

    # 3d. 静かになるまでは dropped と呼ばない (ブランチの名前は番号を持たないことが多い)
    def test_recent_activity_is_still_busy(self):
        fresh = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        done, _ = self.run_queue(
            [
                issue(50, labels=["status: in progress"], updated=fresh),
                issue(51, labels=["status: in progress"]),  # LONG_AGO
            ],
            hands={50: {"nodes": [human_comment(0)]}},  # 着手したセッションのプラン
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[50][0], "busy", "着手した直後の Issue を落ちたと呼んでいる")
        self.assertNotIn("読めなかった", seen[50][1])
        self.assertEqual(seen[51][0], "dropped")

    # 11. bot の追記だけでは「まだ動いている」にならない (#2660)
    def test_bot_comment_alone_does_not_keep_busy(self):
        # 完了条件 1 の例: 最後の人の活動が 3 時間前で、30 分前に github-actions の追記がある
        done, log = self.run_queue(
            [issue(2251, labels=["status: in progress"], updated=ago(30))],
            hands={2251: {"nodes": [human_comment(180), bot_comment(30)]}},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[2251][0], "dropped", f"bot の追記で生きていると読んでいる:\n{done.stdout}")
        self.assertIn("timelineItems(since:", log)

    def test_human_hand_in_window_keeps_busy(self):
        cases = {
            "人のコメント": {"nodes": [bot_comment(50), human_comment(40), bot_comment(30)]},
            # 着手印を付けた・題を直した等。actor を引かない種類は人の手に倒す
            "作者の分からない出来事": {
                "nodes": [{"__typename": "LabeledEvent", "createdAt": ago(40)}, bot_comment(30)]
            },
            "退会した人のコメント": {
                "nodes": [
                    {"__typename": "IssueComment", "createdAt": ago(40), "author": None},
                    bot_comment(30),
                ]
            },
            "本文の編集": {"nodes": [bot_comment(30)], "edited": ago(40)},
            "ウィンドウに収まらない項目": {"nodes": [bot_comment(30)], "hidden": 1},
            # timeline に出ない動き (既存のコメントの編集・子の close による親の更新など) が
            # updatedAt を動かしたとき。新しさを bot の手だと説明できないので静かとは言えない
            "空のウィンドウ": {"nodes": []},
            "ウィンドウの外の人のコメントだけ": {"nodes": [human_comment(300)]},
        }
        for name, hand in cases.items():
            with self.subTest(name):
                done, _ = self.run_queue(
                    [issue(60, labels=["status: in progress"], updated=ago(30))],
                    hands={60: hand},
                )
                seen = self.lines_by_number(done.stdout)
                self.assertEqual(seen[60][0], "busy", f"{name}を数えていない")
                self.assertIn("まだ動いている", seen[60][1])

    def test_bot_hand_of_any_kind_does_not_keep_busy(self):
        """bot がコメント以外の書き方 (ラベル付け・再オープンなど) をしても bot の手と読む。

        「bot の手か」は scripts/bot-hand.sh の 1 か所で決め、項目の種類を限らない (#2660 の反証 3)
        """
        for kind in ("LabeledEvent", "ReopenedEvent", "RenamedTitleEvent", "AssignedEvent"):
            with self.subTest(kind):
                done, _ = self.run_queue(
                    [issue(62, labels=["status: in progress"], updated=ago(30))],
                    hands={
                        62: {
                            "nodes": [
                                {
                                    "__typename": kind,
                                    "createdAt": ago(30),
                                    "actor": {"__typename": "Bot", "login": "github-actions"},
                                },
                                bot_comment(30),
                            ]
                        }
                    },
                )
                self.assertEqual(
                    self.lines_by_number(done.stdout)[62][0], "dropped", f"bot の {kind} を人の手と読んでいる"
                )

    def test_other_bots_keep_busy(self):
        """GitHub App 経由で投稿するエージェントも Bot 型。除くのは追記の書き手だけ (#2660)。

        型で除くと、そのエージェントの作業中の着手印を静かと読んで dropped に出す
        """
        agent = {
            "__typename": "IssueComment",
            "createdAt": ago(20),
            "author": {"__typename": "Bot", "login": "some-agent"},
        }
        done, _ = self.run_queue(
            [issue(63, labels=["status: in progress"], updated=ago(20))],
            hands={63: {"nodes": [bot_comment(30), agent]}},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[63][0], "busy", "追記の書き手でない Bot の手を除いている")

    def test_bot_reference_alone_does_not_keep_busy(self):
        done, _ = self.run_queue(
            [issue(61, labels=["status: in progress"], updated=ago(30))],
            hands={
                61: {
                    "nodes": [
                        {
                            "__typename": "CrossReferencedEvent",
                            "createdAt": ago(30),
                            "actor": {"__typename": "Bot", "login": "github-actions"},
                        }
                    ],
                    "edited": ago(600),  # ウィンドウの外の編集は数えない
                }
            },
        )
        self.assertEqual(self.lines_by_number(done.stdout)[61][0], "dropped")

    def test_family_bot_comment_does_not_keep_busy(self):
        done, log = self.run_queue(
            [issue(1352, labels=["status: in progress"])],
            families={
                1352: {
                    "parent": member(1350),
                    "siblings": [member(1357, updated=ago(30)), member(1358, updated=ago(20))],
                }
            },
            hands={
                1357: {"nodes": [bot_comment(30)]},
                1358: {"nodes": [human_comment(20)]},
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1352][0], "busy")
        self.assertIn("家族 #1358 がまだ動いている", seen[1352][1])

        done, _ = self.run_queue(
            [issue(1352, labels=["status: in progress"])],
            families={1352: {"parent": member(1350), "siblings": [member(1357, updated=ago(30))]}},
            hands={1357: {"nodes": [bot_comment(30)]}},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1352][0], "dropped", "家族の bot の追記で生きていると読んでいる")

        # 家族のウィンドウが空なら、新しさを bot の手と説明できないので動いている側
        done, _ = self.run_queue(
            [issue(1352, labels=["status: in progress"])],
            families={1352: {"parent": member(1350), "siblings": [member(1357, updated=ago(30))]}},
            hands={1357: {"nodes": []}},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1352][0], "busy", "空のウィンドウの家族を静かと読んでいる")
        self.assertIn("家族 #1357 がまだ動いている", seen[1352][1])

    def test_hands_are_read_only_where_recency_is_the_only_evidence(self):
        # 新しい着手印も、新しい open な家族も無ければ読まない
        done, log = self.run_queue(
            [
                issue(1, labels=["verify: triaged"], updated=ago(5)),  # 着手印が無い
                issue(2, labels=["status: in progress"], updated=ago(5)),  # PR がある
                issue(3, labels=["status: in progress"]),  # 古い
            ],
            prs=[closing_pr(90, closes=[2])],
            families={3: {"parent": member(1350, updated=ago(5)), "siblings": [
                member(1354, "CLOSED", ago(5)),  # 閉じた家族は「閉じたばかり」のまま
            ]}},
            hands={1350: {"nodes": [human_comment(5)]}},
        )
        self.assertEqual(self.lines_by_number(done.stdout)[3][0], "busy")
        asked = [line for line in log.splitlines() if "timelineItems(since:" in line]
        self.assertEqual(len(asked), 1, f"人の手を読む回数が違う:\n{log}")
        self.assertIn("i1350: issue", asked[0])
        for n in (1, 2, 3, 1354):
            self.assertNotIn(f"i{n}: issue(number: {n}) {{ lastEditedAt", asked[0])

        done, log = self.run_queue([issue(4, labels=["status: in progress"])])
        self.assertNotIn("timelineItems(since:", log, "新しい着手印が無いのに読んでいる")

    def test_hands_already_read_are_not_read_again(self):
        # 自分の手を読んだ番号が家族にも居るとき、家族の回で読み直さない
        done, log = self.run_queue(
            [
                issue(10, labels=["status: in progress"], updated=ago(30)),
                issue(11, labels=["status: in progress"], updated=ago(30)),
            ],
            families={
                10: {"parent": member(1), "siblings": [member(11, updated=ago(30))]},
                11: {"parent": member(1), "siblings": [member(10, updated=ago(30))]},
            },
            hands={10: {"nodes": [bot_comment(30)]}, 11: {"nodes": [bot_comment(30)]}},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual((seen[10][0], seen[11][0]), ("dropped", "dropped"))
        asked = [line for line in log.splitlines() if "timelineItems(since:" in line]
        self.assertEqual(len(asked), 1, f"同じ番号を読み直している:\n{log}")

    def test_unreadable_hands_fall_back_to_updated_at_and_say_so(self):
        done, _ = self.run_queue(
            [issue(2251, labels=["status: in progress"], updated=ago(30))],
            hands={2251: {"nodes": [bot_comment(30)]}},
            FAIL_HANDS="1",
        )
        self.assertNotEqual(done.returncode, 2, "人の手が読めないだけで一覧の失敗と名乗っている")
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[2251][0], "busy", "読めなかったのに従来の判定より悪くしている")
        self.assertIn("作者を読めなかった", seen[2251][1])
        self.assertIn("読めなかった", done.stderr)
        # 機械で読める印 (#3366)。読めなかった番号は busy に倒れ、dropped が 0 件に見える
        self.assertIn("incomplete: hands-unread", done.stderr)

    # 3b-2. 一部を読めないまま完走した印 (#3366)。全部読めた回には出さない
    def test_incomplete_mark_only_when_something_was_unread(self):
        done, _ = self.run_queue([issue(1, labels=["verify: triaged"])])
        self.assertNotIn("incomplete:", done.stderr)
        # 件数の行の後ろに 1 行。印は空白を含まない 1 語
        done, _ = self.run_queue(
            [issue(2251, labels=["status: in progress"], updated=ago(30))],
            hands={2251: {"nodes": [bot_comment(30)]}},
            FAIL_HANDS="1",
        )
        lines = done.stderr.splitlines()
        self.assertTrue(lines[-1].startswith("incomplete: "), done.stderr)
        self.assertIn(" / decide ", "\n".join(lines[:-1]))

    def test_incomplete_mark_when_list_hits_the_cap(self):
        done, _ = self.run_queue([issue(1, labels=["verify: triaged"])], ISSUE_LIMIT="1")
        self.assertIn("incomplete: capped-Issue", done.stderr)
        done, _ = self.run_queue([issue(1, labels=["verify: triaged"])], PR_LIMIT="1", prs=[closing_pr(9)])
        self.assertIn("incomplete: capped-PR", done.stderr)

    # 3b-3. `Refs #N` / `Part of #N` で進んでいる open な PR も持ち主の証拠 (#3366)。Closes を持たない
    # 段階の PR・束の記録の Issue が、静かなだけで dropped と読まれない
    def test_refs_in_open_pr_body_keeps_issue_busy(self):
        issues = [issue(n, labels=["status: in progress"]) for n in (10, 11, 12, 13, 14, 15)]
        done, _ = self.run_queue(
            issues,
            prs=[
                closing_pr(90, body="目的\n\nRefs #10, #11\nPart of #12 and #13"),
                # 拾わないもの: 綴りが違う (prefs)・語の途中・他のリポジトリの番号・Refs の無い #N
                closing_pr(91, body="prefs #14\nsee other/repo#15\nrefs-like #15 と #14"),
            ],
        )
        seen = self.lines_by_number(done.stdout)
        for n in (10, 11, 12, 13):
            self.assertEqual(seen[n][0], "busy", f"#{n} の Refs を数えていない")
            self.assertIn("PR #90", seen[n][1])
        for n in (14, 15):
            self.assertEqual(seen[n][0], "dropped", f"#{n} を Refs でないのに数えている")

    def test_refs_in_open_pr_body_also_hides_issue_from_ready(self):
        # next-task の側にも効く: Closes の PR と同じく、Refs の PR が進んでいる Issue は ready に出さず
        # busy にする (二重に着手されない)。busy が増えるだけで、ready へ倒れることは無い
        done, _ = self.run_queue(
            [issue(20, labels=["verify: triaged"])],
            prs=[closing_pr(92, body="Refs #20")],
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[20][0], "busy", "Refs の PR が出ている Issue を ready に出している")

    # 3c. 別リポジトリを閉じる PR は紐づけに数えない
    def test_other_repo_claim_is_ignored(self):
        done, _ = self.run_queue(
            [issue(5, labels=["verify: triaged"])],
            prs=[closing_pr(91, closes=[5], repo="someone/else")],
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[5][0], "ready", "別リポジトリの番号で busy にしている")

    # 4. stock は署名つき・無印・小さい型のときだけ
    def test_stock_selection(self):
        issues = [
            issue(20, type_="Bug", body=SIGNATURE),
            issue(21, type_="Task", body=SIGNATURE),
            issue(22, type_="Docs", body=SIGNATURE),
            issue(23, type_="Design", body=SIGNATURE),  # 判断が要る側
            issue(24, type_="Feature", body=SIGNATURE),  # 同上
            issue(25, type_="Bug", body="人が書いた本文"),  # 署名なし
            issue(26, type_="Bug", body=SIGNATURE, labels=["verify: triaged"]),  # 印あり
            issue(27, labels=["verify: triaged"]),  # ready を 1 件作る
        ]
        done, _ = self.run_queue(issues)
        seen = self.lines_by_number(done.stdout)
        self.assertEqual([n for n, v in seen.items() if v[0] == "stock"], [20, 21, 22])
        self.assertEqual(seen[26][0], "ready")

    # 4b. 署名はエージェントを問わない (#3149)。モデルの名乗りが付いても読む
    def test_stock_reads_any_agent_signature(self):
        issues = [
            issue(40, type_="Bug", body="本文\n\n---\n<sub>🤖 Assisted by [OpenAI Codex](https://developers.openai.com/codex) (gpt-6-astra)</sub>"),
            issue(41, type_="Task", body=f"本文\n\n---\n<sub>{SIGNATURE} (Opus 5.5)</sub>"),
            issue(42, type_="Bug", body="人が書いた本文"),
            issue(43, labels=["verify: triaged"]),
        ]
        done, _ = self.run_queue(issues)
        seen = self.lines_by_number(done.stdout)
        self.assertEqual([n for n, v in seen.items() if v[0] == "stock"], [40, 41])

    # 4c. クラウドのセッションの起票は、自動で付く署名だけを持つ (#4412)
    def test_stock_reads_the_automatic_cloud_signature(self):
        issues = [
            issue(44, type_="Bug", body="本文\n\n\n---\n_Generated by [Claude Code](https://claude.ai/code)_"),
            issue(45, type_="Bug", body="Generated by の綴りに触れるだけの、人が書いた本文"),
            issue(46, labels=["verify: triaged"]),
        ]
        done, _ = self.run_queue(issues)
        seen = self.lines_by_number(done.stdout)
        self.assertEqual([n for n, v in seen.items() if v[0] == "stock"], [44])

    # 5. 行は 3 欄で、描画の見込みを持たない (描画レーンは #1769 で畳んだ)
    def test_rows_have_no_drawing_guess(self):
        issues = [
            issue(30, labels=["verify: triaged"], body="Sources/MokumeCore/Frame.swift を直す"),
            issue(32, labels=["verify: triaged"], body="どこにも触れない話"),
        ]
        done, _ = self.run_queue(issues)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout, "30 ready [-] なにか\n32 ready [-] なにか\n")
        for mark in ("drawing?", "plain?"):
            self.assertNotIn(mark, done.stdout)

    # 5b. ready と stock の説明は Type を先頭に置く (#2136)。番号・分類は動かさない
    def test_ready_and_stock_rows_lead_with_the_issue_type(self):
        issues = [
            issue(70, labels=["verify: triaged"], type_="Bug", title="直す"),
            issue(71, labels=["verify: triaged"], type_="Task", title="整える"),
            issue(72, labels=["verify: triaged"], type_="Feature", title="足す"),
            issue(73, labels=["verify: triaged"], title="型なし"),  # Type が付いていない
            issue(74, type_="Docs", body=SIGNATURE, title="書く"),  # stock
        ]
        done, _ = self.run_queue(issues)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(
            done.stdout.splitlines(),
            [
                "70 ready [Bug] 直す",
                "71 ready [Task] 整える",
                "72 ready [Feature] 足す",
                "73 ready [-] 型なし",
                "74 stock [Docs] エージェントの起票が無印のまま (書く)",
            ],
        )
        # 番号・分類を先頭の 2 語で読む側は、Type が増えても同じ答えを得る
        seen = self.lines_by_number(done.stdout)
        self.assertEqual({n: v[0] for n, v in seen.items()}, {
            70: "ready", 71: "ready", 72: "ready", 73: "ready", 74: "stock",
        })

    # 5c. 根へ回した子は busy のままで Type を出さず、根のほうは ready に Type つきで出る
    def test_type_is_shown_for_the_root_that_stays_ready(self):
        done, _ = self.run_queue(
            [
                issue(100, labels=["verify: triaged"], type_="Bug", title="根"),
                issue(101, labels=["verify: triaged"], type_="Bug", title="症状"),
            ],
            parents={101: parent(100)},
        )
        self.assertEqual(
            done.stdout.splitlines(),
            ["100 ready [Bug] 根", "101 busy 根 #100 で直す (症状)"],
        )

    # 6. 終了コードが在庫の有無を表す
    def test_exit_code_says_stock_out(self):
        done, _ = self.run_queue([issue(40, type_="Bug", body=SIGNATURE)])
        self.assertEqual(done.returncode, 1, "ready が 0 件なのに 0 で終えている")
        self.assertIn("40 stock", done.stdout)

        done, _ = self.run_queue([issue(41, labels=["verify: triaged"])])
        self.assertEqual(done.returncode, 0)

    # 6b. 一覧を読めなかったときは在庫切れ (1) と言わない (#1235)
    def test_unreadable_list_is_not_stock_out(self):
        for listing in ("issue", "pr"):
            with self.subTest(listing=listing):
                # 読めていれば ready が 1 件ある状態 — 成功時の値に引きずられないことも見る
                done, _ = self.run_queue([issue(42, labels=["verify: triaged"])], FAIL_LIST=listing)
                self.assertEqual(
                    done.returncode, 2, f"読めなかったのに {done.returncode} で終えている:\n{done.stderr}"
                )
                self.assertEqual(done.stdout, "", "判定できないのに行を出している")
                self.assertIn("読めなかった", done.stderr)

    # 7. PR の check の状態は読まない (catch-up は #879 で畳んだ)
    def test_pr_checks_do_not_add_rows(self):
        prs = [closing_pr(900), closing_pr(901)]
        done, log = self.run_queue([issue(62, type_="Bug", body=SIGNATURE)], prs=prs)
        self.assertEqual(done.returncode, 1, "在庫切れなのに 0 で終えている")
        self.assertEqual(done.stdout, "62 stock [Bug] エージェントの起票が無印のまま (なにか)\n")
        self.assertNotIn("catch-up", done.stdout + done.stderr)
        self.assertNotIn("statusCheckRollup", log, "PR の check を読んでいる")
        # **api の呼び出しそのものは 0 にならない** — #62 は open な Bug なので、その親を読む
        # GraphQL が 1 回走る (#1661 の「根と判断」)。それ以外の api が無いことを見る
        others = [
            line
            for line in log.splitlines()
            if line.startswith("api ") and "parent { number state issueType" not in line
        ]
        self.assertEqual(others, [], f"順番を引いている:\n{log}")

    # 8. 家族も見る (#1391)
    def test_parent_is_busy_while_child_has_pr(self):
        done, _ = self.run_queue(
            [issue(1350, labels=["status: in progress"]), issue(1357)],
            prs=[closing_pr(1374, closes=[1357])],
            families={1350: {"children": [member(1357), member(1351, "CLOSED")]}},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1350][0], "busy", "子に PR が出ている親を落ちたと呼んでいる")
        self.assertIn("家族 #1357", seen[1350][1])
        self.assertIn("PR #1374", seen[1350][1])

    def test_reserved_sibling_is_busy_while_sibling_has_pr(self):
        done, _ = self.run_queue(
            [
                issue(1352, labels=["status: in progress"]),
                issue(1357, labels=["status: in progress"]),
            ],
            prs=[closing_pr(1374, closes=[1357])],
            families={1352: {"parent": member(1350), "siblings": [member(1357)]}},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1352][0], "busy", "予約された兄弟を落ちたと呼んでいる")
        self.assertIn("家族 #1357 に PR #1374", seen[1352][1])

    def test_recently_closed_sibling_keeps_reservation_busy(self):
        done, _ = self.run_queue(
            [issue(1355, labels=["status: in progress"])],
            families={
                1355: {"parent": member(1350), "siblings": [member(1354, "CLOSED", now())]}
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1355][0], "busy", "閉じたばかりの兄弟を数えていない")
        self.assertIn("家族 #1354 が閉じたばかり", seen[1355][1])

    def test_old_closed_family_does_not_keep_busy(self):
        done, _ = self.run_queue(
            [issue(1355, labels=["status: in progress"])],
            families={1355: {"parent": member(1350), "siblings": [member(1354, "CLOSED")]}},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1355][0], "dropped", "古く閉じた家族で生きていると読んでいる")

    def test_family_evidence_is_one_hop(self):
        # X の子 Z に PR → X は busy。X の兄弟 Y の家族は P・X・Y で、Z は居ない
        done, _ = self.run_queue(
            [
                issue(10, labels=["status: in progress"]),  # X
                issue(11, labels=["status: in progress"]),  # Y
                issue(12),  # Z
            ],
            prs=[closing_pr(90, closes=[12])],
            families={
                10: {"parent": member(1), "siblings": [member(11)], "children": [member(12)]},
                11: {"parent": member(1), "siblings": [member(10)]},
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[10][0], "busy")
        self.assertEqual(seen[11][0], "dropped", "家族を通じた busy を、さらに証拠に数えている")

    # 閾値 3 日 (DROPPED_MINUTES=4320) では、家族の静けさのウィンドウも 3 日に伸びる (#3366)。意図した結合:
    # 家族 (親・兄弟・子) は同じ着手の続きのことがあり (#1391)、ウィンドウを分けると「着手印は 3 日静か・
    # 家族は 2 時間静か」の組を落ちたと読んでしまう。代償は、家族が動き続けている間は、落ちた着手が
    # その最後の動きから 3 日隠れること (ADR-0036 決定 5 の改訂に書いた)
    def test_family_window_follows_the_threshold(self):
        three_days = 3 * 24 * 60
        for name, family_age, expected in (
            ("家族が 2 日前に人の手 (ウィンドウの中)", 2 * 24 * 60, "busy"),
            ("家族が 4 日前に人の手 (ウィンドウの外)", 4 * 24 * 60, "dropped"),
        ):
            with self.subTest(name):
                done, _ = self.run_queue(
                    [issue(1352, labels=["status: in progress"])],
                    families={
                        1352: {
                            "parent": member(1350),
                            "siblings": [member(1357, updated=ago(family_age))],
                        }
                    },
                    hands={1357: {"nodes": [human_comment(family_age)]}},
                    DROPPED_MINUTES=str(three_days),
                )
                seen = self.lines_by_number(done.stdout)
                self.assertEqual(seen[1352][0], expected, done.stdout)
                if expected == "busy":
                    self.assertIn("家族 #1357 がまだ動いている", seen[1352][1])

    def test_unreadable_family_stays_dropped(self):
        done, _ = self.run_queue(
            [issue(1352, labels=["status: in progress"])],
            prs=[closing_pr(1374, closes=[1357])],
            families={1352: {"parent": member(1350), "siblings": [member(1357)]}},
            FAIL_FAMILY="1",
        )
        self.assertNotEqual(done.returncode, 2, "家族が読めないだけで一覧の失敗と名乗っている")
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1352][0], "dropped", "読めなかった家族を生きていると読んでいる")
        self.assertIn("家族を読めなかった", seen[1352][1])

    def test_family_is_read_only_for_candidates(self):
        done, log = self.run_queue(
            [
                issue(1, labels=["verify: triaged"]),
                issue(2, labels=["status: in progress"]),
            ],
            prs=[closing_pr(90, closes=[2])],
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        # 見るのは家族の問い合わせだけ (親を読む問い合わせにも subIssues が載る — #3036 — ので、
        # 型を読むか (issueType) で見分ける)。**graphql の呼び出しそのものは 0 にならない** —
        # #1 は ready の候補なので、その親を読む GraphQL が 1 回走る
        # (#1661 の「根と判断」。そちらを引かない条件は test_parents_are_not_read_without_bugs_or_candidates)
        family_queries = [
            line for line in log.splitlines() if line.startswith("api graphql") and "issueType" not in line
        ]
        self.assertEqual(family_queries, [], "候補が無いのに家族を読んでいる")

    # 9. 根と判断 (#1661)
    def test_child_of_an_open_bug_goes_to_its_root(self):
        """親が open な Bug の子は ready に出さない — 根を直す PR が子をまとめて閉じる。"""
        done, _ = self.run_queue(
            [
                issue(100, labels=["verify: triaged"], type_="Bug", title="根"),
                issue(101, labels=["verify: triaged"], type_="Bug", title="症状"),
            ],
            parents={101: parent(100)},
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[100][0], "ready")
        self.assertEqual(seen[101][0], "busy", "根が open なのに子を ready に出している")
        self.assertEqual(seen[101][1], "根 #100 で直す (症状)")
        self.assertIn("ready 1 /", done.stderr)

    def test_child_is_ready_unless_its_root_is_open(self):
        done, _ = self.run_queue(
            [
                issue(102, labels=["verify: triaged"]),
                issue(103, labels=["verify: triaged"]),
                issue(104, labels=["verify: triaged"]),
                issue(105, labels=["verify: triaged"], type_="Bug"),
            ],
            parents={
                102: parent(100, state="CLOSED"),  # 根は直った
                103: parent(200, type_="Design"),  # 親は判断の Issue (子は Bug でない)
                104: parent(201, type_=None),  # 型の無い親
                # 印の付いた Design の根でも、閉じていれば子は自分で直す
                105: parent(202, state="CLOSED", type_="Design", labels=["verify: triaged"]),
            },
        )
        seen = self.lines_by_number(done.stdout)
        for n in (102, 103, 104, 105):
            self.assertEqual(seen[n][0], "ready", f"#{n} を根で直す側へ回している")

    def test_bug_child_of_a_triaged_design_goes_to_its_root(self):
        """印の付いた Design を根にした Bug の子も、根で直す (#2228)。

        根の Design に印が付くと (b) の decide からは外れ、根そのものが ready に出る。子を
        ready に残すと、根を直さずに症状の 1 か所だけを閉じる直しが拾われる (#1659 の形)。
        例は 2026-10-08 に #2209 へ束ねた #1561。根が着手中でも、子は根で直す
        """
        triaged = ["verify: triaged"]
        reserved = ["verify: triaged", "status: in progress"]
        done, _ = self.run_queue(
            [
                issue(2209, labels=triaged, type_="Design", title="根"),
                issue(1561, labels=triaged, type_="Bug", title="症状"),
                issue(500, labels=reserved, type_="Design", title="着手中の根"),
                issue(501, labels=triaged, type_="Bug", title="着手中の根の症状"),
            ],
            prs=[closing_pr(90, closes=[500])],
            parents={
                1561: parent(2209, type_="Design", labels=triaged),
                501: parent(500, type_="Design", labels=reserved),
            },
        )
        self.assertEqual(
            done.stdout.splitlines(),
            [
                "2209 ready [Design] 根",
                "500 busy PR #90 が出ている (着手中の根)",
                "1561 busy 根 #2209 で直す (症状)",
                "501 busy 根 #500 で直す (着手中の根の症状)",
            ],
        )
        self.assertIn("ready 1 /", done.stderr)

    def test_children_that_are_not_symptoms_of_an_open_root_stay_ready(self):
        """根で直すのは、open な Bug の子と、印の付いた open な Design の Bug の子だけ (#2228)。"""
        triaged = ["verify: triaged"]
        done, _ = self.run_queue(
            [
                issue(1767, labels=triaged, type_="Task"),
                issue(1768, labels=triaged, type_="Task"),
                issue(410, labels=triaged, type_="Bug"),
                issue(420, labels=triaged, type_="Bug"),
                issue(1663, labels=triaged, type_="Task"),
                issue(402, type_="Design", title="無印の根"),
                issue(430, labels=triaged, type_="Bug"),
            ],
            parents={
                # 自分の作業を持たない入れ物の親は巻き込まない (#180 の子 #1767・#1768)。
                # 子が Bug でも同じ
                1767: parent(180, type_="Task"),
                1768: parent(180, type_="Task"),
                410: parent(400, type_="Task"),
                420: parent(401, type_="Feature"),
                # 印の付いた Design でも、Bug でない子は根の症状ではない (#1659 の子 #1663)
                1663: parent(1659, type_="Design", labels=triaged),
                # 無印の Design を待つ間は症状の直しを止めない (ADR-0040 決定 3)。根は decide に出る
                430: parent(402, type_="Design"),
            },
        )
        seen = self.lines_by_number(done.stdout)
        for n in (1767, 1768, 410, 420, 1663, 430):
            self.assertEqual(seen[n][0], "ready", f"#{n} を根で直す側へ回している")
        self.assertEqual(seen[402][0], "decide", "無印の根を人に見せていない")
        self.assertIn("ready 6 /", done.stderr)

    def test_children_waiting_on_their_root_are_not_work(self):
        """ready の件数は親を読んでから数える (終了コードに効く)。"""
        done, _ = self.run_queue(
            [issue(101, labels=["verify: triaged"], type_="Bug")],
            parents={101: parent(100)},
        )
        self.assertEqual(done.returncode, 1, "根を待つ子しか無いのに打てる仕事があると言った")
        self.assertIn("ready 0 /", done.stderr)

    def test_design_with_open_bug_children_is_decide(self):
        issues = [
            issue(300, type_="Design", title="子 1 件"),
            issue(301, type_="Design", title="子 2 件"),
            issue(302, type_="Design", title="Task の子だけ"),
            issue(303, type_="Design", title="子なし"),
            issue(310, type_="Bug"),
            issue(311, type_="Bug"),
            issue(312, type_="Bug", labels=["verify: triaged"]),  # 印の有無は問わない
            issue(320, type_="Task"),
        ]
        done, _ = self.run_queue(
            issues,
            parents={
                310: parent(300, type_="Design"),
                311: parent(301, type_="Design"),
                312: parent(301, type_="Design"),
                320: parent(302, type_="Design"),
            },
        )
        lines = done.stdout.splitlines()
        decide = [line for line in lines if line.split(" ")[1] == "decide"]
        self.assertEqual(
            decide,
            [
                "301 decide open な Bug の子 2 件が根本の判断を待っている (子 2 件)",
                "300 decide open な Bug の子 1 件が根本の判断を待っている (子 1 件)",
            ],
            f"子の多い順に出ていない:\n{done.stdout}",
        )
        self.assertEqual(lines[-len(decide):], decide, "decide が最後に出ていない")
        self.lines_by_number(done.stdout)  # 4 列を守っている (崩れていれば分解で落ちる)
        self.assertIn("/ decide 2", done.stderr)

    def test_decide_is_not_work(self):
        """decide は人が決める行で、打てる仕事ではない — 終了コードに数えない。"""
        done, _ = self.run_queue(
            [issue(300, type_="Design"), issue(310, type_="Bug")],
            parents={310: parent(300, type_="Design")},
        )
        self.assertIn("300 decide", done.stdout)
        self.assertEqual(done.returncode, 1, "decide しか無いのに打てる仕事があると言った")

    # 9'. 閉じた後に parent-guard が開き直した親 (#3036)
    def test_parent_reopened_by_the_bot_waits_for_its_child(self):
        """閉じた後に bot (parent-guard) が開き直し、open の子を残す印付きの親は ready に出ない。

        自分の仕事は終えていて、残りは子が持つ。子の番号を名乗って busy へ回す
        """
        done, _ = self.run_queue(
            [issue(2371, labels=["verify: triaged"], type_="Design", title="済んだ親")],
            selves={
                2371: {
                    "children": [member(2976), member(2977, "CLOSED")],
                    "reopened": reopen("github-actions"),
                }
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[2371][0], "busy", "済んだ親を着手できるものとして出している")
        self.assertEqual(
            seen[2371][1], "子 #2976 を待つ (閉じた後に parent-guard が開き直した ・済んだ親)"
        )
        self.assertIn("ready 0 /", done.stderr)
        self.assertEqual(done.returncode, 1)

    def test_parent_reopened_by_a_human_stays_ready(self):
        """人が仕事を足すために開き直した親は、open の子があっても ready のまま。"""
        done, _ = self.run_queue(
            [issue(2371, labels=["verify: triaged"], type_="Design")],
            selves={
                2371: {"children": [member(2976)], "reopened": reopen("someone", kind="User")}
            },
        )
        self.assertEqual(self.lines_by_number(done.stdout)[2371][0], "ready")

    def test_parent_never_reopened_stays_ready(self):
        """開き直されたことの無い、open の子を持つ印付きの親 (段を持つ Design・Bug の根) は ready。"""
        done, _ = self.run_queue(
            [
                issue(1659, labels=["verify: triaged"], type_="Design", title="段を持つ"),
                issue(1700, labels=["verify: triaged"], type_="Bug", title="根"),
            ],
            selves={
                1659: {"children": [member(1744)]},
                1700: {"children": [member(1701), member(1702)]},
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[1659][0], "ready")
        self.assertEqual(seen[1700][0], "ready")

    def test_bot_reopened_parent_whose_children_all_closed_is_done_not_ready(self):
        """最後の子が閉じても、bot が開き直した親は ready に戻らない — 閉じてよいと名乗って busy。

        親を閉じる仕組みは無いので、ready に戻すと済んだ仕事が時刻を遅らせて再び出る
        (#1734 は #1744 が閉じた瞬間に ready に出る)
        """
        done, _ = self.run_queue(
            [issue(2378, labels=["verify: triaged"], type_="Design", title="済んだ親")],
            selves={
                2378: {"children": [member(2534, "CLOSED")], "reopened": reopen("github-actions")}
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[2378][0], "busy", "子がすべて閉じたので済んだ仕事を ready に出している")
        self.assertIn("子がすべて閉じた", seen[2378][1])
        self.assertIn("閉じてよい", seen[2378][1])
        self.assertIn("ready 0 /", done.stderr)

    def test_parent_without_children_or_reopened_by_a_human_stays_ready_when_nothing_is_open(self):
        """子を持たない親・人が開き直した親は、open の子が無くても自分の仕事を持つ (ready のまま)。"""
        done, _ = self.run_queue(
            [
                issue(500, labels=["verify: triaged"], type_="Design", title="子の無い親"),
                issue(501, labels=["verify: triaged"], type_="Design", title="人が開き直した親"),
            ],
            selves={
                # bot に開き直されたが子を 1 件も持たない (開き直す理由が子ではない)
                500: {"children": [], "reopened": reopen("github-actions")},
                501: {
                    "children": [member(510, "CLOSED")],
                    "reopened": reopen("someone", kind="User"),
                },
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[500][0], "ready")
        self.assertEqual(seen[501][0], "ready")

    def test_bot_reopened_parent_whose_children_all_closed_is_not_stock_or_decide(self):
        done, _ = self.run_queue(
            [
                issue(400, type_="Task", body=SIGNATURE, title="閉じて開き直された"),
                issue(300, type_="Design", title="決めて閉じた"),
                issue(310, labels=["verify: triaged"], type_="Bug", title="子"),
            ],
            parents={310: parent(300, type_="Design")},
            selves={
                400: {"children": [member(410, "CLOSED")], "reopened": reopen("github-actions")},
                300: {"children": [member(310, "CLOSED")], "reopened": reopen("github-actions")},
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertNotIn(400, seen, "子がすべて閉じた親を stock に出している")
        self.assertNotIn(300, seen, "子がすべて閉じた親を decide に出している")

    def test_other_bot_reopen_is_not_the_parent_guard(self):
        """書き手として知られていない bot (GitHub App 経由のエージェント) の開き直しは人の側。"""
        done, _ = self.run_queue(
            [issue(2371, labels=["verify: triaged"], type_="Design")],
            selves={
                2371: {"children": [member(2976)], "reopened": reopen("some-agent", kind="Bot")}
            },
        )
        self.assertEqual(self.lines_by_number(done.stdout)[2371][0], "ready")

    def test_candidate_without_a_parent_is_still_judged_in_one_call(self):
        """親を持たない候補 (parent が null) も自分の行で判定し、問い合わせは 1 回のまま。"""
        done, log = self.run_queue(
            [issue(2371, labels=["verify: triaged"], type_="Design")],
            parents={2371: None},
            selves={2371: {"children": [member(2976)], "reopened": reopen("github-actions")}},
        )
        self.assertEqual(self.lines_by_number(done.stdout)[2371][0], "busy")
        graphql = [line for line in log.splitlines() if line.startswith("api graphql")]
        self.assertEqual(len(graphql), 1, "開き直しの判定のために問い合わせを増やしている")

    def test_parents_are_not_read_without_bugs_or_candidates(self):
        done, log = self.run_queue(
            [
                issue(2, labels=["status: in progress"]),
                issue(3, type_="Design"),
            ],
            prs=[closing_pr(90, closes=[2])],
        )
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertNotIn(
            "graphql", log, "open な Bug も ready の候補も stock の候補も無いのに親を読んでいる"
        )

    # 9''. 開き直された親の判定は、ready の口だけでなく stock・decide・根にも届く (#3036 の反証)
    def test_bot_reopened_root_bug_does_not_hide_its_child(self):
        """bot に開き直された親が Bug のとき、親は子を待ち、子は根 #親 で直すに回らず自分で判定される。

        親だけが busy で子も busy だと、残りの仕事がどこにも出ない (ready 0 になる)
        """
        done, _ = self.run_queue(
            [
                issue(2371, labels=["verify: triaged"], type_="Bug", title="済んだ親"),
                issue(2976, labels=["verify: triaged"], type_="Bug", title="残りの子"),
            ],
            parents={2976: parent(2371, type_="Bug")},
            selves={
                2371: {"children": [member(2976)], "reopened": reopen("github-actions")},
                2976: {},
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[2371][0], "busy")
        self.assertIn("子 #2976 を待つ", seen[2371][1])
        self.assertEqual(seen[2976][0], "ready", "仕事を持たない親を根に数えて、子まで止めている")
        self.assertIn("ready 1 /", done.stderr)

    def test_bot_reopened_triaged_design_does_not_hide_its_bug_child(self):
        done, _ = self.run_queue(
            [
                issue(2371, labels=["verify: triaged"], type_="Design", title="済んだ親"),
                issue(2976, labels=["verify: triaged"], type_="Bug", title="残りの子"),
            ],
            parents={2976: parent(2371, type_="Design", labels=["verify: triaged"])},
            selves={
                2371: {"children": [member(2976)], "reopened": reopen("github-actions")},
                2976: {},
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[2371][0], "busy")
        self.assertEqual(seen[2976][0], "ready")

    # 9'''. 親の PR で満たされたのに戻らなかった子 (#3559・#3399 と #3396 の形)
    def test_child_of_a_bot_reopened_parent_is_ready_with_a_suspicion_note(self):
        """根の PR が子の条件も満たし、根だけが閉じられて開き直された形。

        親は「子を待つ」で busy、子は ready のまま「親 #N の PR で満たされた疑い」を名乗る。
        busy へ回すと互いに待つ形が戻るので、ready の件数も変えない
        """
        done, _ = self.run_queue(
            [
                issue(3396, labels=["verify: triaged"], type_="Design", title="根"),
                issue(3399, labels=["verify: triaged"], type_="Bug", title="子"),
            ],
            parents={3399: parent(3396, type_="Design", labels=["verify: triaged"])},
            selves={
                3396: {
                    "children": [member(3399)],
                    "reopened": reopen("github-actions"),
                    "closed": closed_by(3468, at="2026-10-30T06:29:49Z"),
                },
                3399: {"created": "2026-10-29T00:00:00Z"},
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[3396][0], "busy")
        self.assertEqual(seen[3399][0], "ready", "疑いを名乗るために子を ready から外している")
        self.assertEqual(
            seen[3399][1], "[Bug] 子 ・親 #3396 の PR で満たされた疑い — 閉じてよいかを見る"
        )
        self.assertIn("ready 1 /", done.stderr)
        self.assertEqual(done.returncode, 0)

    def test_suspicion_note_is_only_for_children_of_a_reopened_parent(self):
        """人が開き直した親・開き直されていない親・親を持たない Issue の行には添えない。"""
        done, _ = self.run_queue(
            [
                issue(100, labels=["verify: triaged"], type_="Design", title="人が開き直した"),
                issue(101, labels=["verify: triaged"], type_="Task", title="その子"),
                issue(200, labels=["verify: triaged"], type_="Design", title="開き直されない"),
                issue(201, labels=["verify: triaged"], type_="Task", title="その子 2"),
                issue(300, labels=["verify: triaged"], type_="Task", title="親なし"),
            ],
            parents={
                101: parent(100, type_="Design", labels=["verify: triaged"]),
                201: parent(200, type_="Design", labels=["verify: triaged"]),
            },
            selves={
                100: {
                    "children": [member(101)],
                    "reopened": reopen("someone", kind="User"),
                    "closed": closed_by(1),
                },
                200: {"children": [member(201)], "closed": closed_by(2)},
                101: {},
                201: {},
                300: {},
            },
        )
        seen = self.lines_by_number(done.stdout)
        for n in (101, 201, 300):
            self.assertEqual(seen[n][0], "ready")
            self.assertNotIn("疑い", seen[n][1], f"#{n} に疑いを添えている")

    def test_suspicion_note_needs_the_parent_to_have_been_closed_by_a_pull_request(self):
        """人が決定として閉じた親の子には名乗らない (parent-guard は閉じ方を問わず開き直す)。

        本当に残りの仕事がある子 (ADR-0040 の想定形) に「PR で満たされた疑い」を付けない。
        手で閉じた (closer が null)・コミットで閉じた・close の記録が無い、のどれも PR ではない
        """
        for label, closed in (
            ("手で閉じた", closed_by(None)),
            ("コミットで閉じた", closed_by(7, kind="Commit")),
            ("close の記録が無い", None),
        ):
            with self.subTest(label):
                done, _ = self.run_queue(
                    [
                        issue(300, labels=["verify: triaged"], type_="Design", title="決めて閉じた"),
                        issue(310, labels=["verify: triaged"], type_="Bug", title="残りの子"),
                    ],
                    parents={310: parent(300, type_="Design", labels=["verify: triaged"])},
                    selves={
                        300: {
                            "children": [member(310)],
                            "reopened": reopen("github-actions"),
                            "closed": closed,
                        },
                        310: {},
                    },
                )
                seen = self.lines_by_number(done.stdout)
                self.assertEqual(seen[310][0], "ready")
                self.assertNotIn("疑い", seen[310][1], f"{label}親の子に疑いを添えている")

    def test_suspicion_note_skips_children_made_after_the_close(self):
        """親の close より後に作られた子は、親の PR の時点では無かった。名乗るのは前に作られた子だけ。

        境目は同時刻を含める (作られたのが close と同じ秒なら、PR の側に居た子かもしれない)
        """
        close = "2026-10-30T06:29:49Z"
        done, _ = self.run_queue(
            [
                issue(300, labels=["verify: triaged"], type_="Design", title="PR で閉じた"),
                issue(310, labels=["verify: triaged"], type_="Bug", title="前"),
                issue(311, labels=["verify: triaged"], type_="Bug", title="同時刻"),
                issue(312, labels=["verify: triaged"], type_="Bug", title="後"),
            ],
            parents={
                n: parent(300, type_="Design", labels=["verify: triaged"]) for n in (310, 311, 312)
            },
            selves={
                300: {
                    "children": [member(310), member(311), member(312)],
                    "reopened": reopen("github-actions"),
                    "closed": closed_by(3468, at=close),
                },
                310: {"created": "2026-10-30T06:29:48Z"},
                311: {"created": close},
                312: {"created": "2026-10-30T06:29:50Z"},
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertIn("疑い", seen[310][1])
        self.assertIn("疑い", seen[311][1])
        self.assertEqual(seen[312][0], "ready")
        self.assertNotIn("疑い", seen[312][1], "close より後に作られた子に疑いを添えている")

    def test_suspicion_note_is_not_said_when_the_parent_was_not_read(self):
        """親を読めなければ、疑いは名乗らない (名乗れる根拠が無い)。"""
        done, _ = self.run_queue(
            [
                issue(3396, labels=["verify: triaged"], type_="Design"),
                issue(3399, labels=["verify: triaged"], type_="Bug"),
            ],
            parents={3399: parent(3396, type_="Design", labels=["verify: triaged"])},
            selves={3396: {"children": [member(3399)], "reopened": reopen("github-actions")}},
            FAIL_PARENTS="1",
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[3399][0], "ready")
        self.assertNotIn("疑い", seen[3399][1])

    def test_root_that_owns_its_work_still_takes_its_children(self):
        """開き直されていない (または人が開き直した) 親は、いままでどおり子を根で直す側に回す。"""
        done, _ = self.run_queue(
            [
                issue(100, labels=["verify: triaged"], type_="Bug", title="根"),
                issue(101, labels=["verify: triaged"], type_="Bug", title="症状"),
                issue(200, labels=["verify: triaged"], type_="Bug", title="人が開き直した根"),
                issue(201, labels=["verify: triaged"], type_="Bug", title="症状 2"),
            ],
            parents={101: parent(100), 201: parent(200)},
            selves={
                100: {"children": [member(101)]},
                200: {
                    "children": [member(201)],
                    "reopened": reopen("someone", kind="User"),
                },
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[101], ("busy", "根 #100 で直す (症状)"))
        self.assertEqual(seen[201], ("busy", "根 #200 で直す (症状 2)"))

    def test_bot_reopened_untriaged_design_is_not_decide(self):
        """人が決めて閉じた無印の Design は、open な Bug の子が残って開き直されても decide に出ない。"""
        done, _ = self.run_queue(
            [
                issue(300, type_="Design", title="決めて閉じた"),
                issue(310, labels=["verify: triaged"], type_="Bug", title="残りの子"),
                issue(301, type_="Design", title="まだ決めていない"),
                issue(320, labels=["verify: triaged"], type_="Bug"),
            ],
            parents={310: parent(300, type_="Design"), 320: parent(301, type_="Design")},
            selves={
                300: {"children": [member(310)], "reopened": reopen("github-actions")},
                301: {"children": [member(320)]},
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertNotIn(300, seen, "決めて閉じた Design を、判断待ちとして出している")
        self.assertEqual(seen[301][0], "decide", "ふつうの decide まで消している")

    def test_bot_reopened_agent_issue_is_not_stock(self):
        """エージェントが起票した無印の親が閉じられて bot に開き直されても、stock に出ない。"""
        done, log = self.run_queue(
            [
                issue(400, type_="Task", body=SIGNATURE, title="閉じて開き直された"),
                issue(401, type_="Task", body=SIGNATURE, title="ふつうの stock"),
            ],
            selves={
                400: {"children": [member(410)], "reopened": reopen("github-actions")},
                401: {},
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertNotIn(400, seen)
        self.assertEqual(seen[401][0], "stock")
        graphql = [line for line in log.splitlines() if line.startswith("api graphql")]
        self.assertEqual(len(graphql), 1, "stock の判定のために問い合わせを増やしている")

    def test_open_children_beyond_the_first_page_still_count(self):
        """open の子が最初のページ (100 件) に載らなくても、子を待つ。番号は名乗れないので件数を言う。"""
        done, _ = self.run_queue(
            [issue(2371, labels=["verify: triaged"], type_="Design", title="子の多い親")],
            selves={
                2371: {
                    "children": [member(n, "CLOSED") for n in range(1, 101)],
                    "beyond": 3,
                    "reopened": reopen("github-actions"),
                }
            },
        )
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[2371][0], "busy", "最初のページに open の子が無いだけで ready に倒れている")
        self.assertIn("open の子 3 件", seen[2371][1])

    def test_unreadable_parents_keep_ready_and_say_so(self):
        done, _ = self.run_queue(
            [
                issue(101, labels=["verify: triaged"], type_="Bug"),
                issue(300, type_="Design"),
            ],
            parents={101: parent(300, type_="Design")},
            FAIL_PARENTS="1",
        )
        self.assertEqual(done.returncode, 0, "親が読めないだけで ready を消している")
        seen = self.lines_by_number(done.stdout)
        self.assertEqual(seen[101][0], "ready")
        self.assertNotIn(300, seen, "読めなかったのに decide を出している")
        self.assertIn("親を読めなかった", done.stderr)
        # 開き直された親も、読めなければ ready に戻る。黙ると済んだ仕事が出ている理由が分からない (#3036)
        self.assertIn("開き直された親", done.stderr)
        self.assertIn("ready と stock に出し", done.stderr, "stock にも戻ることを名乗っていない")

    # 12. 前提がすべて閉じた無印の段 (#3936)
    def unblocked_lines(self, stdout):
        """unblocked の行だけを {番号: 説明} で返す (stock にも出る番号があるので、分類で選ぶ)。"""
        out = {}
        for line in stdout.splitlines():
            number, kind, rest = line.split(" ", 2)
            if kind == "unblocked":
                out[int(number)] = rest
        return out

    def test_steps_whose_blockers_all_closed_are_unblocked(self):
        """2026-11-10 の朝の状態を写したフィクスチャ。前提が閉じた段 7 本が出て、待っている段は出ない。"""
        done, _ = self.run_queue(
            [
                # 単独では着手しない印ありの親。ready に出るのは変わらない
                issue(2071, labels=["verify: triaged"], type_="Feature", title="記録と再生"),
                issue(3571, type_="Feature", title="全速で流す", blocked_by={3570: "CLOSED", 3474: "CLOSED"}),
                issue(3573, type_="Feature", blocked_by={3568: "CLOSED"}),
                issue(3576, type_="Feature", blocked_by={3568: "CLOSED"}),
                issue(3582, type_="Feature", blocked_by={3581: "CLOSED"}),
                issue(3589, type_="Feature", blocked_by={3588: "CLOSED"}),
                issue(3590, type_="Feature", blocked_by={3588: "CLOSED"}),
                issue(3564, type_="Feature", blocked_by={3560: "CLOSED"}),
                # #3571 待ち。前提が open なので出ない
                issue(3572, type_="Feature", blocked_by={3571: "OPEN"}),
                # 閉じた前提と open の前提が混ざる。1 本でも open なら出ない
                issue(3566, type_="Feature", blocked_by={3565: "CLOSED", 3796: "OPEN"}),
            ]
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        seen = self.unblocked_lines(done.stdout)
        self.assertEqual(
            sorted(seen), [3564, 3571, 3573, 3576, 3582, 3589, 3590], done.stdout
        )
        # 型を名乗り (印を付けるのが誰かは型で決まる)、閉じた前提を番号の小さい順に並べる
        self.assertEqual(
            seen[3571], "[Feature] 前提 #3474・#3570 が閉じた — 印を付けられるかを見る (全速で流す)"
        )
        self.assertIn("/ unblocked 7", done.stderr)
        # ready は ready のまま。無印の段は、前提が閉じても ready には出ない
        self.assertEqual(self.lines_by_number(done.stdout)[2071][0], "ready")
        self.assertIn("ready 1 /", done.stderr)

    def test_unblocked_leaves_the_other_rows_as_they_were(self):
        """前提を足しても、既存の 5 分類の行は 1 行も変わらない。unblocked は後ろに足すだけ。"""

        def rows(with_blockers):
            def blocked(spec):
                return spec if with_blockers else None

            return [
                issue(1, labels=["verify: triaged"], type_="Bug", blocked_by=blocked({9: "CLOSED"})),
                issue(2, labels=["verify: triaged"], type_="Task", blocked_by=blocked({1: "OPEN"})),
                # stock にも当たる無印の段。stock の行はそのままで、unblocked にも出る
                issue(3, type_="Task", body=SIGNATURE, title="調べる", blocked_by=blocked({9: "CLOSED"})),
                issue(4, type_="Feature", title="段", blocked_by=blocked({9: "CLOSED"})),
                # 着手中。busy に出ているので unblocked には出さない
                issue(5, labels=["status: in progress"], blocked_by=blocked({9: "CLOSED"})),
                # 無印だが、閉じる PR が出ている。これも busy
                issue(6, type_="Feature", blocked_by=blocked({9: "CLOSED"})),
                issue(7, labels=["status: in progress"], blocked_by=blocked({9: "CLOSED"})),
                # 根本の判断を待つ無印の Design と、その子の Bug
                issue(300, type_="Design", title="根本", blocked_by=blocked({9: "CLOSED"})),
                issue(101, labels=["verify: triaged"], type_="Bug"),
            ]

        kwargs = dict(
            prs=[closing_pr(50, closes=[5]), closing_pr(51, closes=[6])],
            families={7: {}},
            parents={101: parent(300, type_="Design")},
        )
        before, _ = self.run_queue(rows(False), **kwargs)
        after, _ = self.run_queue(rows(True), **kwargs)
        kinds = {line.split(" ", 2)[1] for line in before.stdout.splitlines()}
        self.assertEqual(
            kinds, {"ready", "stock", "dropped", "busy", "decide"}, "5 分類が揃っていない"
        )
        self.assertTrue(
            after.stdout.startswith(before.stdout), "既存の行が変わったか、unblocked が後ろに無い"
        )
        added = after.stdout[len(before.stdout):].splitlines()
        self.assertEqual(
            [line.split(" ", 2)[:2] for line in added],
            [["3", "unblocked"], ["4", "unblocked"], ["300", "unblocked"]],
            "印あり (1・2)・着手中 (5・7)・PR の出ている無印 (6) まで unblocked に出している",
        )
        self.assertEqual(before.returncode, after.returncode)

    def test_unblocked_needs_at_least_one_blocker_and_only_closed_ones(self):
        done, _ = self.run_queue(
            [
                issue(1, type_="Feature"),  # 欄が無い
                issue(2, type_="Feature", blocked_by={}),  # 前提が 0 本
                issue(3, type_="Feature", blocked_by={9: "OPEN"}),
                # 知らない state は open の側に倒す (CLOSED と読めたものだけを閉じたと数える)
                issue(4, type_="Feature", blocked_by={9: "CLOSED", 8: "LOCKED"}),
                issue(5, blocked_by={9: "CLOSED"}),  # 型が無い
            ]
        )
        seen = self.unblocked_lines(done.stdout)
        self.assertEqual(sorted(seen), [5], done.stdout)
        self.assertTrue(seen[5].startswith("[-] 前提 #9 が閉じた"), seen[5])

    def test_unblocked_is_not_work_to_start(self):
        """知らせるだけの行。打てる仕事には数えず、印も付けない。"""
        done, log = self.run_queue([issue(4, type_="Feature", blocked_by={9: "CLOSED"})])
        self.assertEqual(done.returncode, 1, "unblocked を打てる仕事に数えている")
        self.assertIn("ready 0 /", done.stderr)
        self.assertIn(4, self.unblocked_lines(done.stdout))
        for verb in ("issue edit", "--add-label", "issue comment", "issue close"):
            self.assertNotIn(verb, log, f"判定が {verb} を打っている:\n{log}")

    def test_unblocked_reads_blockers_from_the_same_issue_list(self):
        """前提は open な一覧と同じ 1 回の応答で読む。呼び出しは増やさない。"""
        done, log = self.run_queue([issue(4, type_="Feature", blocked_by={9: "CLOSED"})])
        calls = log.splitlines()
        self.assertEqual(len(calls), 2, f"前提を読むために呼び出しを増やしている:\n{log}")
        listing = next(line for line in calls if line.startswith("issue list"))
        self.assertIn("blockedBy", listing, "一覧に前提の欄を求めていない")

    def test_uncounted_blockers_are_not_unblocked_and_said_so(self):
        """応答に載らなかった前提があれば出さない。読めていない前提が open かもしれない。"""
        done, _ = self.run_queue(
            [
                issue(4, type_="Feature", blocked_by={9: "CLOSED"}, beyond=1),
                issue(5, type_="Feature", blocked_by={9: "CLOSED"}),
            ]
        )
        self.assertEqual(sorted(self.unblocked_lines(done.stdout)), [5], done.stdout)
        self.assertIn("数え切れなかった: #4", done.stderr)
        # 数え切れた回は名乗らない
        done, _ = self.run_queue([issue(5, type_="Feature", blocked_by={9: "CLOSED"})])
        self.assertNotIn("数え切れなかった", done.stderr)


if __name__ == "__main__":
    unittest.main()
