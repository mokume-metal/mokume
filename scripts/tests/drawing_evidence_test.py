#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""scripts/check-drawing-evidence.sh の検査 (#306)。

このスクリプトが守るのは 1 つ — **描画に触れる PR は、絵が本文に載るまで赤い**こと。
通してしまう側へ倒れると #306 の穴 (絵の貼り忘れに誰も気付かない) に戻るので、
赤くする条件と、赤くしてはいけない条件を 1 つずつ固定する。

判定できない事情 (PR がまだ無い・認証が無い) で赤くならないことも併せて固定する。
手元では PR を作る前に make ci-check を打つこともあり、そこで赤くすると入口が塞がる。
PR がまだ無いブランチでは、赤くしないまま、作る前に絵とラベルの要否を案内する (#2153)。

gh は PATH の先頭に置いた偽物へ差し替えるので、ネットワークも認証も要らない。
PR の無いブランチの案内は、使い捨ての git リポジトリに origin/main を立てて確かめる。
実行は make hooks-test (CI もこれを呼ぶ)。
"""

import json
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "check-drawing-evidence.sh"

PATHS = "# 見出し\n\nSources/MokumeCore/\n"

DRAWING_FILES = ["Sources/MokumeCore/Drawing/Canvas.swift"]
OTHER_FILES = ["AGENTS.md", "scripts/check-drawing-evidence.sh"]

# gh pr view の応答を PR_JSON からそのまま返す。auth status は通る。
# GH_UNAUTHED を立てると認証が無い機械を、GH_NO_PR を立てると PR の無いブランチを装う。
#
# **変更ファイルは別の口から返す** (#793)。gh pr view の files は上限のある口なので、
# 検査もそれを装わない — ALL_FILES が `--paginate` を通した全件で、PR_JSON の files は
# 上限で切られた前半を表す。GH_FILES_FAIL を立てると一覧が読めない機械を装う
FAKE_GH = """#!/bin/bash
printf '%s\\n' "$*" >> "$GH_CALLS"
case "$1 $2" in
  "auth status") [ -n "${GH_UNAUTHED:-}" ] && exit 1; exit 0 ;;
  "pr view") [ -n "${GH_NO_PR:-}" ] && { echo "no pull requests found" >&2; exit 1; }
             cat "$PR_JSON"; exit 0 ;;
esac
case "$*" in
  *"/files"*) [ -n "${GH_FILES_FAIL:-}" ] && { echo "gh: 500" >&2; exit 1; }
              printf '%s\\n' ${ALL_FILES:-}; exit 0 ;;
esac
exit 0
"""


def adr_refs_outside_reasons(text):
    """「(… 理由: ADR-00NN …)」の括弧の外に出ている ADR の番号 (#2139)。"""
    return re.findall(r"ADR-\d{4}", re.sub(r"\([^()]*理由:[^()]*\)", "", text))


class DrawingEvidenceTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)

        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        gh = bin_dir / "gh"
        gh.write_text(FAKE_GH)
        gh.chmod(0o755)

        self.calls = self.root / "gh-calls.txt"
        self.pr_json = self.root / "pr.json"
        (self.root / "paths.txt").write_text(PATHS)

        self.env = dict(os.environ)
        self.env.update(
            PATH=f"{bin_dir}:{os.environ['PATH']}",
            GH_CALLS=str(self.calls),
            PR_JSON=str(self.pr_json),
            DRAWING_PATHS=str(self.root / "paths.txt"),
        )
        self.env.pop("GITHUB_REPOSITORY", None)
        self.env.pop("PR_NUMBER", None)
        # 差し戻しの文面が Actions の変数で変わらないことを見るので、渡すとき以外は外す
        self.env.pop("GITHUB_RUN_ID", None)
        self.env.pop("GITHUB_JOB", None)

    def run_script(self, *, body="", labels=(), files=DRAWING_FILES, args=("101",),
                   all_files=None, cwd=None, **env):
        """`all_files` は **`--paginate` を通した一覧** (#793)。

        省略すると `files` と同じ。上限を越える PR を装うときだけ別に渡す。
        `cwd` は PR の無いブランチを装うときの git リポジトリ (既定は git の外)。
        """
        self.pr_json.write_text(json.dumps({
            "body": body,
            "labels": [{"name": n} for n in labels],
            "number": 101,
            # gh pr view はもう読まれないが、上限で切られた前半として残す
            "files": [{"path": p} for p in files],
        }))
        self.env["ALL_FILES"] = " ".join(files if all_files is None else all_files)
        self.env.update(env)
        return subprocess.run(
            ["/bin/bash", str(SCRIPT), *args], cwd=cwd or self.root, env=self.env,
            capture_output=True, text=True, encoding="utf-8"
        )

    # --- 赤くなるべきとき -------------------------------------------------

    def test_描画に触れるのに絵が無ければ赤い(self):
        r = self.run_script(body="## 目的\n\nCloses #1\n\n## 確認方法\n\nmake ci-check")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("絵が無い", r.stderr)
        # 逃がしの手順を必ず示す — 示さないと逃げ道が読めず、機構ごと迂回される
        self.assertIn("no-visual-change", r.stderr)

    def test_本文が空でも赤い(self):
        self.assertEqual(self.run_script(body="").returncode, 1)

    def test_画像でないURLは絵として数えない(self):
        r = self.run_script(body="詳細は https://github.com/mokume-metal/mokume/issues/306 を参照")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)

    # --- 差し戻しの文面が約束してよいこと (#2134・#2669) ---------------------
    #
    # この検査は pr-gate の中で走る。絵を貼る・ラベルを付けると pr-gate の新しい run が作られ、
    # 必須は作成順で最新の run の結論を読む (scripts/ci-gate.sh 冒頭の規則・#2577・#2716)。
    # かつて ci.yml の ci-gate の needs に
    # 居た頃は、後付けのラベルで ci-gate が赤のまま止まり (2026-09-23 に描画 PR 13 本のうち 3 本)、
    # 文面は打ち直しまで案内していた。作法の検査が ci-gate を離れた (#2669) ので、文面は次を
    # 守る — 作成と同時に付ける形を先に案内する (ただし保証とは言わない)・直せば付け直されると
    # 言う・打ち直し (gh run rerun) や新しいコミットを案内しない・Actions の変数で文面を変えない

    def rejection(self, **env):
        r = self.run_script(body="## 目的\n\nCloses #1\n\n## 確認方法\n\nmake ci-check", **env)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        return r.stderr

    @staticmethod
    def squash(text):
        """空白と改行を外した本文。折り返しの位置に左右されず、語句を探すため。"""
        return re.sub(r"\s+", "", text)

    def assertSays(self, err, phrase):
        self.assertIn(self.squash(phrase), self.squash(err), f"文面に「{phrase}」が無い:\n{err}")

    def test_差し戻しは作成と同時にラベルを付ける形を先に案内する(self):
        err = self.rejection()
        create = err.find("gh pr create --label no-visual-change")
        edit = err.find("gh pr edit <番号> --add-label no-visual-change")
        self.assertNotEqual(create, -1, "作成と同時に付ける形を案内していない:\n" + err)
        self.assertNotEqual(edit, -1, "作ってしまった PR への付け方を案内していない:\n" + err)
        self.assertLess(create, edit, "後付けの形が、作成と同時の形より先に出ている")

    def test_差し戻しは直せば付け直されると言い_打ち直しを案内しない(self):
        err = self.rejection()
        self.assertSays(err, "直せば付け直されます (打ち直しは要りません)")
        self.assertSays(err, "pr-gate の新しい run が作られ、必須はその (作成順で最新の) run の結論を読みます")
        self.assertNotIn(self.squash("同じコミットの最新"), self.squash(err))
        for gone in ("gh run rerun", "ci-gate", "新しいコミット", "空コミット", "stall-watch"):
            self.assertNotIn(gone, err, gone)

    def test_差し戻しは作成と同時のラベルを保証と言わない(self):
        """gh は PR を作ってからラベルを付ける。作成の run が先に API を読めば赤くなる。"""
        err = self.rejection()
        self.assertSays(err, "通常は最初の run から通る")
        self.assertSays(err, "まれに作成の run がラベルの付く前を読んで赤くなりますが、必須は後から作られるラベルの run の結論を読みます")
        # 赤くなる理由は本文ではなく、API 上のラベル (と絵) の有無である
        self.assertNotIn(self.squash("ラベルが付く前の本文"), self.squash(err))

    def test_差し戻しは絵を貼ると付け直されると言う(self):
        """絵を貼る経路は構造的に PR 作成後の本文の編集で、ラベルの話では済まない。"""
        err = self.rejection()
        self.assertSays(err, "貼る (本文を編集する) と、下のとおり付け直されます")

    def test_差し戻しの文面は_Actions_の変数で変わらない(self):
        # かつては GITHUB_JOB で ci.yml と pr-gate の文面を打ち分け、GITHUB_RUN_ID を埋めた
        plain = self.rejection()
        self.assertEqual(self.rejection(GITHUB_RUN_ID="424242", GITHUB_JOB="pr-gate"), plain)

    def test_差し戻しはADRを開かなくても行動でき番号は任意の参照に留める(self):
        """差し戻しを読んだエージェントが番号を辿ると、1 回で 1〜2 万字の文書を読みに行く (#2139)。

        何をすればよいか (撮って貼る・手順の置き場・コミットしない・逃がしのラベル) は文面が
        言い切り、ADR の番号は理由を辿りたい人のための「(理由: ADR-00NN)」に留める。
        """
        err = self.rejection()
        self.assertEqual(adr_refs_outside_reasons(err), [], "ADR の番号が理由の括弧の外にある:\n" + err)
        self.assertNotIn("ADR-", err.splitlines()[0], "差し戻しの理由の行が ADR を引いている")
        self.assertSays(err, "CI は絵を描けません")
        self.assertSays(err, "貼られた絵が描画の唯一の検証記録")
        self.assertIn(".claude/skills/visual-evidence/SKILL.md", err)
        self.assertSays(err, "リポジトリには**コミットしない**")

    # --- 絵として数える形 -------------------------------------------------

    def test_絵の形をひととおり通す(self):
        forms = {
            "markdown": "![before](https://example.invalid/a)",
            "gyazo ページ": "before https://gyazo.com/0123456789abcdef",
            "gyazo 直": "after https://i.gyazo.com/0123456789abcdef.png",
            "github の添付": "![b](https://github.com/user-attachments/assets/1-2-3)",
            "img タグ": '<img src="https://example.invalid/a.webp" width="400">',
            "拡張子付きの裸 URL": "https://example.invalid/shots/after.webp",
            "動画": "https://example.invalid/motion.mp4",
        }
        for name, body in forms.items():
            with self.subTest(name):
                r = self.run_script(body=body)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                self.assertIn("ok:", r.stdout)

    def test_コードブロックの中の絵の記法は絵として数えない(self):
        # 書式の見本として載せた記法・URL は GitHub が絵として描かない (#2816 d)
        sample = {
            "backtick": "```markdown\n![before](https://example.invalid/a.png)\n```",
            "tilde": "~~~\nhttps://i.gyazo.com/0123456789abcdef.png\n~~~",
            "4 本": "````\n```\n<img src=\"https://example.invalid/a.webp\">\n```\n````",
            "字下げ 1 桁": " ```\n![x](https://example.invalid/a)\n ```",
        }
        for name, body in sample.items():
            with self.subTest(name):
                r = self.run_script(body=f"## 確認方法\n\n見本:\n\n{body}\n")
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                self.assertIn("絵が無い", r.stderr)

    def test_コードブロックの外の絵はコードブロックがあっても数える(self):
        body = "```\n見本\n```\n\n![after](https://example.invalid/after.png)\n"
        r = self.run_script(body=body)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_閉じ忘れたコードブロックの後ろの絵は数えない(self):
        # GitHub は閉じないフェンスを本文の終わりまで続ける。そこにある URL は絵として描かれない
        r = self.run_script(body="```\n見本\n\n![after](https://example.invalid/after.png)\n")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)

    def test_コメントの中の_フェンスの印は後ろの絵を隠さない(self):
        body = "<!--\n```\n-->\n\n![after](https://example.invalid/after.png)\n"
        r = self.run_script(body=body)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    # --- 画像の記法が Gyazo の閲覧ページを指す (#4261) ------------------------
    #
    # 閲覧ページは HTML を返し、GitHub は画像を描かない。release.py がそのまま「この版の絵」へ
    # 写すので、v0.51.0・v0.54.0 のノートで絵が出なかった

    PAGE = "https://gyazo.com/21340d2c71923b61beca3c80236180fe"

    def test_閲覧ページを指す画像の記法は赤く_直し先を示す(self):
        forms = {
            "markdown": f"![midi-and-note]({self.PAGE})",
            "表の中": f"| before | ![before]({self.PAGE}) 左上が隠れる |",
            "img タグ": f'<img src="{self.PAGE}" width="480">',
            "www": "![a](https://www.gyazo.com/abc)",
            "クエリ付き": f"![a]({self.PAGE}?t=1)",
            "山括弧": f"![a](<{self.PAGE}>)",
            "video タグ": f'<video src="{self.PAGE}" controls></video>',
            "source タグ": f'<video controls>\n<source src="{self.PAGE}" type="video/mp4">\n</video>',
            "参照形式": f"![after][shot]\n\n[shot]: {self.PAGE}",
            "参照形式 (省略)": f"![Shot][]\n\n[shot]: {self.PAGE}",
        }
        for name, body in forms.items():
            with self.subTest(name):
                r = self.run_script(body=f"## 絵\n\n{body}\n")
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                self.assertIn("閲覧ページ", r.stderr)
                self.assertIn("i.gyazo.com", r.stderr)
                self.assertNotIn("ok:", r.stdout)
        r = self.run_script(body=f"![a]({self.PAGE})")
        self.assertIn(self.PAGE, r.stderr)

    def test_閲覧ページを指す画像の記法は_描画に触れなくても_ラベルがあっても赤い(self):
        for name, kw in {"描画の外": {"files": OTHER_FILES}, "ラベル": {"labels": ["no-visual-change"]}}.items():
            with self.subTest(name):
                r = self.run_script(body=f"![a]({self.PAGE})", **kw)
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                self.assertIn("閲覧ページ", r.stderr)

    def test_画像の実体_閲覧ページへのリンク_コードブロックの中の見本は止めない(self):
        forms = {
            "画像の実体": "![a](https://i.gyazo.com/21340d2c71923b61beca3c80236180fe.png)",
            "リンク": f"![a](https://i.gyazo.com/x.png) [元のページ]({self.PAGE})",
            "裸の URL": f"![a](https://i.gyazo.com/x.png) {self.PAGE}",
            "見本": f"![a](https://i.gyazo.com/x.png)\n\n```\n![悪い例]({self.PAGE})\n```",
            # release.py もコメントを除いてから絵を拾うので、ノートへは写らない
            "コメントの中": f"![a](https://i.gyazo.com/x.png)\n<!--\n![旧]({self.PAGE})\n-->",
            # 画像へ転送される形 (301 / 302 で i.gyazo.com の image/png に着く)
            "raw": f"![a]({self.PAGE}/raw)",
            "拡張子付き": f"![a]({self.PAGE}.png)",
            "max_size": f"![a]({self.PAGE}/max_size/400)",
            # 参照形式でもリンクとして使うだけなら絵ではない
            "参照形式のリンク": f"![a](https://i.gyazo.com/x.png) [元][p]\n\n[p]: {self.PAGE}",
        }
        for name, body in forms.items():
            with self.subTest(name):
                r = self.run_script(body=body)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    # --- 赤くしてはいけないとき -------------------------------------------

    def test_逃がしのラベルが付いていれば通る(self):
        r = self.run_script(body="絵は変わらない", labels=["no-visual-change"])
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("no-visual-change", r.stdout)

    def test_逃がしのラベルでも絵が無ければ載せるよう促す(self):
        """「絵が変わらない」は「見せるものが無い」ではない (#2195)。赤にはしない。"""
        r = self.run_script(body="絵は変わらない", labels=["no-visual-change"])
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("見て分かるもの", r.stdout)
        r = self.run_script(body="![ウィンドウ](https://i.gyazo.com/a.png)", labels=["no-visual-change"])
        self.assertNotIn("見て分かるもの", r.stdout)

    def test_描画に触れないPRは絵が無くても通る(self):
        r = self.run_script(body="", files=OTHER_FILES)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("描画に触れていない", r.stdout)

    def test_後半にだけ描画のパスがある大きなPRでも絵は要る(self):
        """**上限を越える PR** (#793)。

        `gh pr view --json files` は GraphQL の接続を引くので上限があり、大きな PR では
        後半のファイルが落ちる。落ちれば「描画に触れていない」と読み、**絵の証跡の要求が
        黙って外れる** — #306 の機構が緑のまま効かなくなる形である。

        ここでは上限で切られる側に無害な 100 件だけを持たせ、全件の側にだけ描画のパスを
        101 件目として置く。上限のある口を読んでいれば緑で通ってしまう。
        """
        truncated = [f"docs/note{i}.md" for i in range(100)]
        r = self.run_script(body="", files=truncated, all_files=truncated + DRAWING_FILES)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("絵が無い", r.stderr)

    def test_一覧はページングを通して引く(self):
        """判定の結果だけを見ていると、上限に収まる PR では**付け忘れても緑**になる。"""
        self.run_script(body="![a](https://example.invalid/a.png)")
        # **記録全体ではなく、一覧を引いたその行を見る** — 他の呼び出しの --paginate で
        # 緑になると、付け忘れを見逃す
        lines = [l for l in self.calls.read_text(encoding="utf-8").splitlines() if "/files" in l]
        self.assertTrue(lines, "変更ファイルの一覧を引いていない")
        for line in lines:
            self.assertIn("--paginate", line, f"ページングを通していない呼び出し: {line}")

    # --- pr-gate の事前取得 (#3261) ---------------------------------------------

    def snapshot(self, *, body="", labels=(), files=DRAWING_FILES, number=101):
        """pr-gate の pr-snapshot step が置くのと同じ形の置き場。"""
        snap = self.root / "snap"
        snap.mkdir(exist_ok=True)
        (snap / f"view-{number}.json").write_text(json.dumps({
            "number": number, "title": "t", "body": body,
            "labels": [{"name": n} for n in labels],
        }))
        (snap / f"files-{number}.txt").write_text("".join(f"{f}\n" for f in files))
        return {"MOKUME_PR_SNAPSHOT_DIR": str(snap)}

    def gh_made(self):
        return self.calls.read_text(encoding="utf-8") if self.calls.exists() else ""

    def test_事前取得があれば_メタデータも一覧も_gh_に聞かず_事前取得で判定する(self):
        # 生の応答は絵つき・描画なし (通る)。事前取得は描画に触れて絵が無い — 読まれていれば赤になる
        r = self.run_script(
            body="![a](https://example.invalid/a.png)", files=OTHER_FILES,
            **self.snapshot(body="", files=DRAWING_FILES))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("絵が無い", r.stderr)
        made = self.gh_made()
        self.assertNotIn("pr view", made)
        self.assertNotIn("/files", made)

    def test_事前取得の_ラベルで例外にできる(self):
        r = self.run_script(body="", **self.snapshot(labels=["no-visual-change"]))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn("pr view", self.gh_made())

    def test_事前取得が欠けていれば_自前で取り直して同じ判定になる(self):
        """**緩む方向へは倒れない。** 置き場が空でも、描画に触れて絵が無い PR は赤のまま。"""
        empty = self.root / "empty"
        empty.mkdir()
        r = self.run_script(body="", MOKUME_PR_SNAPSHOT_DIR=str(empty))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        made = self.gh_made()
        self.assertIn("pr view", made)
        self.assertIn("/files", made)

    def test_番号を名指しされない手元の経路は_事前取得を読まない(self):
        """手元から素で打つ経路 (現在のブランチの PR) は今までと同じ。番号が無いので置き場の引きようが無い。"""
        r = self.run_script(body="", args=(), **self.snapshot(body="![a](https://example.invalid/a.png)"))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("pr view", self.gh_made())

    def test_一覧が読めなければ判定しない(self):
        """**読めなかったことを「触れていない」と混ぜない。**

        混ぜると、まさにこの Issue が塞いだ緩み方 (絵の要求が黙って外れる) に戻る。
        """
        r = self.run_script(body="", GH_FILES_FAIL="1")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("判定しない", r.stdout)
        self.assertIn("変更ファイルを読めなかった", r.stdout)

    def test_ghが認証されていなければ判定しない(self):
        r = self.run_script(body="", GH_UNAUTHED="1")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("認証", r.stdout)

    # --- PR がまだ無いブランチ (#2153) ------------------------------------
    #
    # 以前は判定ごと放棄していたので、描画に触れていると知るのが PR を作った後になり、
    # no-visual-change を「作成と同時に」付ける規約を守る手段が無かった (当時は後付けすると作成時の
    # run の ci-gate が赤で残った — #2134)。いまは origin/main との差を描画のパスに当て、作る前に
    # 案内する。**どれも 0 で抜ける** — PR の無い作業途中を赤にしない

    @staticmethod
    def git(repo, *args):
        subprocess.run(["git", *args], cwd=repo, check=True, capture_output=True)

    @staticmethod
    def put(repo, name, text):
        path = repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def commit(self, repo, message):
        self.git(repo, "add", "-A")
        self.git(repo, "commit", "-q", "-m", message)

    def branch_repo(self, *, with_origin_main=True):
        """origin/main から分岐した作業ブランチ。分岐点には描画のファイルと文書が 1 つずつある。"""
        repo = Path(tempfile.mkdtemp(dir=self.root))
        self.git(repo, "init", "-q", "-b", "main")
        self.git(repo, "config", "user.email", "test@example.com")
        self.git(repo, "config", "user.name", "test")
        # 使い捨てのリポジトリは手元の署名設定を継ぐ (#344)
        self.git(repo, "config", "commit.gpgsign", "false")
        # 手元の global 設定に依らず、既定 (ASCII でない名前を引用符で並べる) から始める
        self.git(repo, "config", "core.quotePath", "true")
        self.put(repo, DRAWING_FILES[0], "// base\n")
        self.put(repo, "docs/note.md", "base\n")
        self.commit(repo, "base")
        if with_origin_main:
            self.git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        self.git(repo, "switch", "-q", "-c", "work")
        return repo

    def preview(self, repo, *, cwd=None):
        """番号を渡さず、現在のブランチに PR が無い形で打つ (make drawing-evidence と同じ)。"""
        r = self.run_script(args=(), cwd=cwd or repo, GH_NO_PR="1")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r

    def test_PRの無いブランチで描画に触れれば作る前に絵とラベルを案内する(self):
        repo = self.branch_repo()
        self.put(repo, DRAWING_FILES[0], "// changed\n")
        self.commit(repo, "change drawing")
        out = self.preview(repo).stdout
        self.assertIn("描画に触れる", out)
        self.assertIn(DRAWING_FILES[0], out, "どのファイルが触れたかを言っていない")
        self.assertSays(out, "PR の作成と同時に、before/after の絵を本文へ貼る")
        self.assertIn("gh pr create --label no-visual-change", out)
        self.assertNotIn("判定しない", out)

    def test_PRの無いブランチはコミット前の手元と描画から出す改名も数える(self):
        """PR を出す前の make ci-check はコミット前にも打たれる。一覧と同じく広く取る。"""
        cases = {
            "追跡ファイルの変更": lambda repo: self.put(repo, DRAWING_FILES[0], "// wip\n"),
            "未追跡のファイル": lambda repo: self.put(repo, "Sources/MokumeCore/New.swift", "// new\n"),
            # git は既定で "Sources/…/\\346…" と引用符付きの 8 進で並べ、前置きに一致しなくなる
            "ASCII でない名前 (未追跡)": lambda repo: self.put(repo, "Sources/MokumeCore/木目.swift", "// new\n"),
            "ASCII でない名前 (コミット済み)": lambda repo: (
                self.put(repo, "Sources/MokumeCore/木目.swift", "// new\n"),
                self.commit(repo, "non-ascii"),
            ),
            # 改名として読むと新しい側 (docs/) しか出ず、描画のパスから消えたことを見落とす
            "描画のパスから出す改名": lambda repo: (
                self.git(repo, "mv", DRAWING_FILES[0], "docs/Canvas.swift"),
                self.commit(repo, "move out"),
            ),
        }
        for name, change in cases.items():
            with self.subTest(name):
                repo = self.branch_repo()
                change(repo)
                self.assertIn("描画に触れる", self.preview(repo).stdout)

    def test_PRの無いブランチを下の階層から打っても未追跡のファイルを数える(self):
        """未追跡の一覧は既定で打った場所の下しか見ず、パスもそこからの相対になる。"""
        repo = self.branch_repo()
        self.put(repo, "Sources/MokumeCore/New.swift", "// new\n")
        out = self.preview(repo, cwd=repo / "docs").stdout
        self.assertIn("描画に触れる", out)
        self.assertIn("Sources/MokumeCore/New.swift", out)

    def test_描画のパスの一覧を読めなければ_2_で止まる(self):
        """0 で抜けると CI でも「描画に触れていない」と同じ緑になり、絵の要求が黙って外れる (#4249)。"""
        missing = str(self.root / "missing.txt")
        repo = self.branch_repo()
        self.put(repo, DRAWING_FILES[0], "// changed\n")
        for name, kwargs in (
            ("PR", {}),
            ("PR の無いブランチ", {"args": (), "cwd": repo, "GH_NO_PR": "1"}),
        ):
            with self.subTest(name):
                r = self.run_script(DRAWING_PATHS=missing, **kwargs)
                self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
                self.assertIn("scripts/drawing-paths.txt を確かめる", r.stderr)
                self.assertNotIn("絵は要らない", r.stdout)

    def test_PRの無いブランチで描画に触れなければそう言う(self):
        repo = self.branch_repo()
        self.put(repo, "docs/note.md", "changed\n")
        self.commit(repo, "docs")
        out = self.preview(repo).stdout
        self.assertIn("描画に触れない", out)
        self.assertNotIn("gh pr create", out)

    def test_PRの無いブランチの差は分岐点から取る(self):
        """分岐した後に main へ入った描画の変更を、このブランチの変更と数えない。"""
        repo = self.branch_repo()
        self.put(repo, "docs/note.md", "changed\n")
        self.commit(repo, "docs")
        self.git(repo, "switch", "-q", "main")
        self.put(repo, DRAWING_FILES[0], "// main moved on\n")
        self.commit(repo, "main moves on")
        self.git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        self.git(repo, "switch", "-q", "work")
        self.assertIn("描画に触れない", self.preview(repo).stdout)

    def test_PRの無いブランチで触れるファイルが多ければ件数で畳む(self):
        repo = self.branch_repo()
        for i in range(7):
            self.put(repo, f"Sources/MokumeCore/F{i}.swift", "// new\n")
        self.commit(repo, "many")
        out = self.preview(repo).stdout
        self.assertIn("7 件が描画に触れる", out)
        self.assertEqual(out.count("Sources/MokumeCore/F"), 5, "並べるのは先頭の 5 件まで:\n" + out)
        self.assertIn("ほか 2 件", out)

    def test_PRの無いブランチでorigin_mainとの差が引けなければ判定しない(self):
        cases = {
            "origin/main が無い": lambda: self.branch_repo(with_origin_main=False),
            "git の外": lambda: self.root,
        }
        for name, make_repo in cases.items():
            with self.subTest(name):
                repo = make_repo()
                if repo != self.root:
                    self.put(repo, DRAWING_FILES[0], "// changed\n")
                    self.commit(repo, "change drawing")
                out = self.preview(repo).stdout
                self.assertIn("判定しない", out)
                self.assertIn("PR が無く、origin/main との分岐点も引けない", out)
                self.assertNotIn("描画に触れ", out)

    def test_番号を名指ししたPRが読めなければ手元の差を当てない(self):
        """CI は既定ブランチを checkout して PR_NUMBER を渡す。手元の木はその PR の木ではない。"""
        repo = self.branch_repo()
        self.put(repo, DRAWING_FILES[0], "// changed\n")
        self.commit(repo, "change drawing")
        # run_script は env を残すので、PR_NUMBER を入れるのは後にする
        for name, kwargs in (("引数", {"args": ("101",)}), ("PR_NUMBER", {"args": (), "PR_NUMBER": "101"})):
            with self.subTest(name):
                r = self.run_script(cwd=repo, GH_NO_PR="1", **kwargs)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                self.assertIn("判定しない", r.stdout)
                self.assertIn("PR #101 を読めなかった", r.stdout)
                # 読めなかった理由 (gh の stderr) を捨てない (#2614)
                self.assertIn("no pull requests found", r.stdout)
                self.assertNotIn("描画に触れ", r.stdout)

    # --- 呼び方 -----------------------------------------------------------

    def test_PR番号は引数と環境変数のどちらでも渡せる(self):
        self.run_script(body="![a](x.png)", args=("101",))
        self.assertIn("101", self.calls.read_text())
        self.calls.write_text("")
        self.run_script(body="![a](x.png)", args=(), PR_NUMBER="202")
        self.assertIn("202", self.calls.read_text())

    def test_GITHUB_REPOSITORYがあれば宛先に渡す(self):
        self.run_script(body="![a](x.png)", GITHUB_REPOSITORY="mokume-metal/mokume")
        self.assertIn("-R mokume-metal/mokume", self.calls.read_text())


class IssueBodyTest(unittest.TestCase):
    """--issue-body: 描画のファイルを名指しする Issue の本文に、絵か宣言を求める (#2195)。

    名前の照合はこのリポジトリの追跡ファイルと drawing-paths.txt を実物のまま使う。
    gh は呼ばないので偽物は要らない。
    """

    def check(self, body, **extra):
        with tempfile.NamedTemporaryFile("w", suffix=".md", encoding="utf-8", delete=False) as f:
            f.write(body)
        self.addCleanup(os.unlink, f.name)
        env = {k: v for k, v in os.environ.items() if k != "DRAWING_PATHS"}
        env.update(extra)
        return subprocess.run(
            ["/bin/bash", str(SCRIPT), "--issue-body", f.name], cwd=REPO, env=env,
            capture_output=True, text=True, encoding="utf-8"
        )

    def test_描画のファイル名を名指しして絵が無ければ赤い(self):
        # #2186 の形: ディレクトリを書かず、ファイルの名前だけで指す
        r = self.check("## なぜ起きるか\n\n`Shapes.metal` の `mokume_formPaint` が見積もる")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("Shapes.metal", r.stderr)
        # 逃がしの形と撮る道具を必ず示す — 示さないと読み手は直し方が分からない
        self.assertIn("絵: なし — <理由>", r.stderr)
        self.assertIn("--snippet", r.stderr)

    def test_描画のパスを名指しして絵が無ければ赤い(self):
        r = self.check("Sources/MokumeCore/Drawing/Canvas.swift:42 で落ちる")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)

    def test_描画のパスの一覧を読めなければ_2_で止まる(self):
        """本文の照合はコマンド置換の中で -e が効かず、黙って「名指ししていない」で通っていた (#4249)。"""
        r = self.check("`Shapes.metal` の漏れ", DRAWING_PATHS="/nonexistent/paths.txt")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        # 本文を照合するフックは標準エラーだけを拾うので、案内もそちらへ出す
        self.assertIn("scripts/drawing-paths.txt を確かめる", r.stderr)
        self.assertNotIn("絵は要らない", r.stdout)

    def test_絵があれば通る(self):
        r = self.check("`Shapes.metal` の漏れ\n\n<img src=\"https://i.gyazo.com/abc.png\" width=\"480\">")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_閲覧ページを指す画像の記法は_描画を名指ししなくても赤い(self):
        """#4261。宣言があっても、画像として壊れた記法は直させる。"""
        r = self.check("設定の話\n\n![a](https://gyazo.com/abc)\n\n絵: なし — 描画に関わらない")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("閲覧ページ", r.stderr)
        r = self.check("設定の話\n\n![a](https://i.gyazo.com/abc.png)")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_宣言があれば通る(self):
        for dash in ("—", "-", "--"):
            with self.subTest(dash):
                r = self.check(f"`Shapes.metal` の overflow\n\n絵: なし {dash} 落ちるだけで描かない")
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_コードブロックの中の絵は絵として数えない(self):
        # 起票の書式の見本として載せた記法を、絵が貼られたと読まない (#2816 d)
        r = self.check("`Shapes.metal` の漏れ\n\n```markdown\n![](https://i.gyazo.com/abc.png)\n```\n")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("Shapes.metal", r.stderr)

    def test_コードブロックの中の宣言は宣言として数えない(self):
        r = self.check("`Shapes.metal` の漏れ\n\n見本:\n\n```\n絵: なし — 見本の理由\n```\n")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)

    def test_コードブロックの中でも描画のファイル名は名指しとして数える(self):
        # 名指しは広く取る側 (迷ったら絵を求める)。再現のコードに書かれたファイル名も拾う
        r = self.check("再現:\n\n```\nopen Sources/MokumeCore/Drawing/Canvas.swift\n```\n")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)

    def test_理由の無い宣言は赤い(self):
        for line in ("絵: なし", "絵: なし —", "絵: なし —   "):
            with self.subTest(line):
                r = self.check(f"`Shapes.metal`\n\n{line}")
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                self.assertIn("理由が無い", r.stderr)

    def test_撮る時期を後へ回すだけの宣言は赤い(self):
        # #3376: 見た目のバグが「着手時に撮る」「直す PR で載せる」で通り、起票の時点の絵が欠けた。
        # 描画のファイルを名指ししない本文でも、宣言を書いた時点で見た目の Issue と自認している
        for reason in (
            "起票の時点では数値の実測だけで、絵は着手時に撮る",
            "画素の食い違いで、直す PR で before/after を載せる",
            "棚卸しは読み取りだけで撮っていない",
            "比較図は未撮影",
            "手元ではまだ撮っていない",
        ):
            for body in (f"`Shapes.metal` の滲み\n\n絵: なし — {reason}", f"塗りが欠ける\n\n絵: なし — {reason}"):
                with self.subTest(reason=reason, body=body[:8]):
                    r = self.check(body)
                    self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                    self.assertIn("後へ回している", r.stderr)
                    self.assertIn("--snippet", r.stderr)

    def test_撮れない理由と描画に関わらない理由の宣言は通る(self):
        for reason in (
            "起きる条件を作れず、いまの絵は撮れない",
            "検査の揺れで、描画は変えない",
            "口がまだ無く、描ける絵が無い (作例の before/after は PR で載せる)",
            "この Issue の成果物が絵そのもの (撮るのは着手後で、PR に載る)",
        ):
            with self.subTest(reason):
                r = self.check(f"`Shapes.metal`\n\n絵: なし — {reason}")
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_宣言の行の外の先送りの語は数えない(self):
        r = self.check("着手時に撮る段取りは別に書く\n\n絵: なし — 検査の揺れで、描画は変えない")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_描画の外のファイルだけなら通る(self):
        r = self.check("scripts/check-drawing-evidence.sh と AGENTS.md の文面を直す")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_描画の外にも同じ名前があるファイル名は数えない(self):
        # main.swift は Sketches/ の下にも描画の外 (Sources/MokumeCLI など) にもある
        r = self.check("main.swift の引数の読み方")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
