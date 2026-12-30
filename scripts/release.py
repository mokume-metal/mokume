#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""バージョンを決め、リリースノートを作る。

リリースは**リポジトリのファイルを 1 つも変えない**。まとめた変更履歴を main へ
入れるには PR が要り、Actions の既定のトークンで作った PR は他のワークフローを
トリガーしないので必須チェックが走らない — その迂回はリリースのたびに壊れる場所を
増やす。置き場は GitHub の Releases で足り、ファイルにコピーすると二重管理になる
(ADR-0001 原則 9)。

したがって:
  - バージョンは履歴から決める (タグが唯一の記録)
  - ノートの本文は、前回のタグ以降に**追加された** changelog.d/ の断片から作る
  - 断片が 1 つも無ければリリースしない (中身の無いリリースを出さない)
  - 描画に触れた PR の絵を「この版の絵」としてノートの末尾に並べる (#2109)

「この版の絵」は人が新しい絵を作家の目で見る場所である (ADR-0036 決定 7)。専用機の
render が見るのは触っていない絵の退行だけで、新しい絵の正しさは誰も判定していない。
**新しく撮らない。** 素材は描画の PR に drawing-evidence が既に要求している本文の絵で、
範囲は前回のタグから今回までの squash のコミット (題の末尾の `(#N)`) である。
  - 描画に触れたかは、そのコミットの変更ファイルを scripts/drawing-paths.sh に照らす
    (照合の実体を 1 つに保つ。PR の files の API には上限がある — #793)
  - `no-visual-change` の PR は載せない (絵は変わらないという申告)
  - 本文とラベルは gh で読む。読めなかった PR は**黙って省かず**名指しで残す
  - 題に `(#N)` の無いコミット (PR を経ない push) は PR の本文が無いので載らない

**見えるのは要約で、全文は折りたたむ** (#2766)。日次のリリースは断片が十数件・段落も複数に及び、
全文を並べると Release のページで Assets (ダウンロード) まで長いスクロールが要った。
項目は断片の最初の文を要約として `<summary>` に置き、押すと続きが開く (#2871)。絵の節も PR ごとの
見出しと絵を 1 つの `<details>` に収める。どちらも折りたたむだけで、文面は 1 文字も省かない。

節の形を知っているのはこのスクリプトだけなので、**読む側もここに置く**
(`picture_references`)。日次の publication が、載せた絵が生きているかを Release の本文から
取得する (#2268) ので、節の見出しや記法を変えると読む側が黙って 0 本になる — 書く関数と
読む関数が往復することはテストが固定している。

サブコマンド:
  next-version   次のバージョンを出す。出すものが無ければ終了コード 2
  unfinished-version
                 HEAD に付いた版のタグのうち、Release が公開まで届いていないものと、その状態
                 (missing / draft) を出す。無ければ終了コード 2
  notes [<版>]   Release の本文を作って出す。範囲は、版の 1 つ前の版のタグから HEAD まで。版を
                 省けば、いちばん新しいタグから HEAD まで (次に出る版の下見)
  lint           断片がノートを作れる形をしているかを見る。壊れていれば終了コード 1
"""

import html
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import NamedTuple

REPO = Path(__file__).resolve().parents[1]
FRAGMENT_DIR = "changelog.d"

# 断片の分類 → 見出し。並びがそのままノートの並びになる
SECTIONS = [
    ("breaking", "破壊的変更"),
    ("feature", "新機能"),
    ("fix", "修正"),
    ("perf", "性能"),
    ("docs", "ドキュメント"),
]

# 断片の名前は `<slug>.<category>.md`。slug は kebab-case
FRAGMENT_NAME_PATTERN = re.compile(r"^(?P<slug>[a-z0-9]+(?:-[a-z0-9]+)*)\.(?P<category>[a-z]+)\.md$")
# `[文字](行き先)` の行き先。**画像 (`![...]()`) も除かない** — 相対パスの行き先が
# 壊れる理由はリンクと同じで、除く理由が無い
INLINE_LINK_PATTERN = re.compile(r"\[[^\]]*\]\((?P<target>[^)]*)\)")
# `[文字][ラベル]` — 定義が別ファイルに残るのでノートでは必ず壊れる
REFERENCE_LINK_PATTERN = re.compile(r"\[[^\]]*\]\[[^\]]*\]")

# 描画に触れたかの照合。ノートは REPO を差し替えて検査するので、照合はこのスクリプトの
# 隣から引く (照合の実体は drawing-paths.sh の 1 つ)
DRAWING_PATHS_SCRIPT = Path(__file__).resolve().parent / "drawing-paths.sh"
# コードブロックの中の行を生きた行と読まない規則 (#2816)。PR 本文を行で読む他の検査と同じ 1 つを
# 通す — 写しを持つと ~~~・4 本以上・字下げ 1〜3 桁の扱いが片方だけ直る
MARKDOWN_LIVE_SCRIPT = Path(__file__).resolve().parent / "markdown-live.sh"
# 絵は変わらないという申告。読み手は drawing-evidence と、ここ
ESCAPE_LABEL = "no-visual-change"
# squash のコミットの題の末尾に GitHub が付ける PR の番号
PULL_NUMBER_PATTERN = re.compile(r"\(#(?P<number>\d+)\)$")
# 本文の中の絵の参照。drawing-evidence の has_evidence が通すものと同じ範囲を取る。
# 先に来た形が勝つので、タグや画像の記法の中の URL を 2 度拾わない
PICTURE_PATTERN = re.compile(
    r"!\[[^\]]*\]\([^)\s]+[^)]*\)"
    r"|<video\b[^>]*>.*?</video>"
    r"|<(?:img|video)\b[^>]*>"
    r"|https?://[^\s)\"'<>]+\.(?:png|jpe?g|gif|webp|avif|mp4|mov|webm)\b"
    r"|https?://(?:i\.)?gyazo\.com/[^\s)\"'<>]+"
    r"|https://github\.com/user-attachments/[^\s)\"'<>]+",
    re.IGNORECASE | re.DOTALL,
)
# 裸の URL のうち、画像の記法に包めば絵として描かれるもの
BARE_IMAGE_PATTERN = re.compile(r"^https?://\S+\.(?:png|jpe?g|gif|webp|avif)$", re.IGNORECASE)
# 絵の参照として読まない所のうち、テンプレートの注釈。記法の例を書いたコードブロックは
# live_text が先に潰す (コードブロックの中の `<!--` が後ろの本文まで巻き込まないように)
COMMENT_PATTERN = re.compile(r"<!--.*?-->", re.DOTALL)

# 「この版の絵」の節の見出し。書く側 (pictures) と読む側 (picture_references) が同じものを使う
PICTURE_HEADING = "## この版の絵"
# 節の絵を開く札
PICTURE_DETAILS_SUMMARY = "絵を開く"
# 節の中の PR ごとの見出し。`### [#N 題](URL)` と、PR を読めなかったときの `### #N`
PULL_HEADING_PATTERN = re.compile(r"^### \[?#(?P<number>\d+)", re.MULTILINE)
# 絵の参照の中の行き先。記法ごとの書き分けは PICTURE_PATTERN が持つので、ここは URL だけを抜く
URL_PATTERN = re.compile(r"https?://[^\s)\"'<>]+")
# 画像の記法の説明文。中に URL を書かれても行き先ではない
IMAGE_ALT_PATTERN = re.compile(r"^!\[[^\]]*\]")

TAG_PATTERN = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")
# Conventional Commits の頭。`!` は破壊的変更の印
TITLE_PATTERN = re.compile(r"^(?P<type>[a-z]+)(\([^)]*\))?(?P<breaking>!)?: ")


def git(*args: str) -> str:
    return subprocess.run(
        ["git", *args], cwd=REPO, check=True, capture_output=True, text=True
    ).stdout.strip()


def latest_tag() -> str | None:
    """いちばん新しい版のタグ。1 つも無ければ None。"""
    tags = [t for t in git("tag", "--list", "v*").splitlines() if TAG_PATTERN.match(t)]
    if not tags:
        return None
    return max(tags, key=version_of)


def version_of(tag: str) -> tuple[int, int, int]:
    return tuple(int(n) for n in TAG_PATTERN.match(tag).groups())


def tag_before(version: str) -> str | None:
    """version より古い版のうち、いちばん新しいもののタグ。

    打ち直しでは version のタグが既にあるので、latest_tag を前の版と読むと範囲が空になる (#4374)。
    """
    tags = [t for t in git("tag", "--list", "v*").splitlines() if TAG_PATTERN.match(t)]
    older = [t for t in tags if version_of(t) < version_of(version)]
    return max(older, key=version_of, default=None)


def bump_for(titles: list[str], current: tuple[int, int, int]) -> tuple[int, int, int]:
    """コミットのタイトル列から次の版を決める。

    **1.0 未満では破壊的変更も minor で出す。** 0.x は形が動くことを織り込んだ区間で、
    そこで major を上げ始めると 1.0 の意味が薄れる。
    """
    major, minor, patch = current
    breaking = any(
        m.group("breaking") for t in titles if (m := TITLE_PATTERN.match(t))
    ) or any("BREAKING CHANGE" in t for t in titles)
    feature = any(
        (m := TITLE_PATTERN.match(t)) and m.group("type") == "feat" for t in titles
    )

    if major == 0:
        if breaking or feature:
            return (0, minor + 1, 0)
        return (0, minor, patch + 1)
    if breaking:
        return (major + 1, 0, 0)
    if feature:
        return (major, minor + 1, 0)
    return (major, minor, patch + 1)


def added_fragments(since: str | None) -> list[Path]:
    """前回のタグ以降に**追加された**断片。初回は全部。"""
    if since is None:
        names = git("ls-files", FRAGMENT_DIR).splitlines()
    else:
        names = git(
            "diff", "--name-only", "--diff-filter=A", f"{since}..HEAD", "--", FRAGMENT_DIR
        ).splitlines()
    return [
        REPO / n
        for n in sorted(names)
        if n.endswith(".md") and not n.endswith("README.md")
    ]


def all_fragments(directory: Path | None = None) -> list[Path]:
    """置かれている断片すべて。

    added_fragments と違って **git ではなく作業ツリーを見る** — 検査が呼ばれるのは
    push の前で、まだコミットしていない断片こそ直せたほうが早いためである。
    無視されたファイルも読むので手元だけ赤になりうるが、逆向き (手元で緑・CI で赤)
    にはならない (#2016)。
    """
    where = directory if directory is not None else REPO / FRAGMENT_DIR
    return sorted(p for p in where.glob("*.md") if p.name != "README.md")


def body_of(fragment: Path) -> str:
    """断片から SPDX ヘッダ (HTML コメント) を落とした本文。"""
    text = fragment.read_text(encoding="utf-8")
    text = re.sub(r"<!--.*?-->", "", text, flags=re.DOTALL)
    return text.strip()


def category_of(fragment: Path) -> str:
    """`<slug>.<category>.md` の分類。"""
    parts = fragment.name.split(".")
    return parts[-2] if len(parts) >= 3 else "feature"


# 要約を切る文の終わり。英文の `.` は空白か本文の終わりが続くものだけ (`p5.js`・`v0.27.0` で切らない)
SENTENCE_END_PATTERN = re.compile(r"。|\.(?=\s|$)")
# 要約の切れ目に数えない入れ子。コードの中と括弧の中の句点は文の終わりではない
OPENING_BRACKETS = "([（「"
CLOSING_BRACKETS = ")]）」"
# 要約を `<summary>` に置く HTML へ直すときの、要約に現れる書き方 (#2871)
CODE_SPAN_PATTERN = re.compile(r"`([^`]*)`")
AUTOLINK_PATTERN = re.compile(r"&lt;(https?://[^\s&]+)&gt;")
LINK_PATTERN = re.compile(r"\[([^\]]*)\]\(([^)\s]+)\)")
BOLD_PATTERN = re.compile(r"\*\*(.+?)\*\*")


def summary_of(entry: str) -> str:
    """断片の本文の最初の文。ノートで畳まずに見せる要約になる (#2766)。

    最初の段落の中で、コード (`` ` ``) と括弧の外にある最初の文の終わりまでを取る。
    太字 (`**…。**`) の途中で切れるときは閉じの `**` まで含める — 含めないと要約の
    太字が閉じず、続く行まで太字になる。文の終わりが無ければ最初の段落をまるごと取る。
    """
    paragraph = re.split(r"\n[ \t]*\n", entry.strip(), maxsplit=1)[0]
    depth = 0
    in_code = False
    end = len(paragraph)
    for index, character in enumerate(paragraph):
        if character == "`":
            in_code = not in_code
        elif in_code:
            continue
        elif character in OPENING_BRACKETS:
            depth += 1
        elif character in CLOSING_BRACKETS:
            depth = max(depth - 1, 0)
        elif depth == 0 and SENTENCE_END_PATTERN.match(paragraph, index):
            end = index + 1
            break
    summary = paragraph[:end]
    if summary.count("**") % 2 == 1 and (closing := paragraph.find("**", end)) != -1:
        summary = paragraph[: closing + 2]
    return summary.rstrip()


def inline_html(markdown: str) -> str:
    """要約の 1 文を、`<summary>` の中に置ける HTML へ直す (#2871)。

    GitHub は `<summary>` の中の Markdown を描かない (記号のまま出る)。空行で挟めば
    描くが `<p>` に包まれ、▶ と文が別の行に分かれる。そこで要約に現れる書き方 —
    コード・自動リンク・リンク・太字 — だけを HTML にし、残りは escape する。
    コード片は先に退けるので、中の `**` や `[` は書き方として読まない。
    """
    codes: list[str] = []

    def stash(match: re.Match[str]) -> str:
        codes.append(f"<code>{html.escape(match.group(1))}</code>")
        return f"\0{len(codes) - 1}\0"

    text = html.escape(CODE_SPAN_PATTERN.sub(stash, markdown.replace("\n", " ")))
    text = AUTOLINK_PATTERN.sub(r'<a href="\1">\1</a>', text)
    text = LINK_PATTERN.sub(r'<a href="\2">\1</a>', text)
    text = BOLD_PATTERN.sub(r"<strong>\1</strong>", text)
    return re.sub(r"\0(\d+)\0", lambda match: codes[int(match.group(1))], text)


def as_entry(entry: str) -> str:
    """断片の本文を、節に並べる 1 項目にする。

    **要約の 1 文を `<summary>` に置き、押すと続きの本文が開く** (#2766・#2871)。
    要約は全文の先頭からの切り出しなので、開いた中身は要約の後から始めれば
    要約と合わせて全文になる (同じ文を 2 度読ませない)。本文が要約の 1 文で
    尽きるなら畳むものが無いので、全文をそのまま段落にする。

    **箇条書きには入れない** (#3011)。畳みの ▸ がそれだけで行頭の印になり、箇条書きの
    • と二重に並んでいた。箇条書きの外なので中身を下げる必要も無い — 下げていたのは、
    空行のあとの段落が項目の外へ出てリストが切れるのを防ぐためだった (#446)。
    `<summary>` の後と `</details>` の前の空行は要る — GitHub は空行で区切らないと、
    HTML の塊の中の Markdown を描かない。項目同士の空行は `notes` が入れる。
    """
    whole = entry.strip()
    summary = summary_of(entry)
    if summary == whole:
        return whole
    return "\n".join([
        f"<details><summary>{inline_html(summary)}</summary>",
        "",
        whole[len(summary):].lstrip(),
        "",
        "</details>",
    ])


def merged_pulls(since: str | None) -> list[tuple[int, list[str]]]:
    """前回のタグ以降に squash で入った PR の番号と、そのコミットの変更ファイル。古い順。"""
    log = git(
        "log", "--reverse", "--format=%x00%s", "--name-only",
        f"{since}..HEAD" if since else "HEAD",
    )
    pulls: list[tuple[int, list[str]]] = []
    for chunk in log.split("\0")[1:]:
        subject, *files = chunk.strip("\n").split("\n")
        if match := PULL_NUMBER_PATTERN.search(subject.strip()):
            pulls.append((int(match.group("number")), [f for f in files if f]))
    return pulls


def drawing_files(files: list[str]) -> list[str]:
    """files のうち描画の場所に載っているもの。照合は drawing-paths.sh に任せる。"""
    if not files:
        return []
    result = subprocess.run(
        ["bash", "-c", '. "$1" && drawing_files', "drawing-paths", str(DRAWING_PATHS_SCRIPT)],
        input="\n".join(files) + "\n", check=True, capture_output=True, text=True,
    )
    return result.stdout.split()


def fetch_pull(number: int) -> dict | None:
    """PR の題・URL・本文・ラベル。読めなければ None。"""
    result = subprocess.run(
        ["gh", "pr", "view", str(number), "--json", "number,title,url,body,labels"],
        cwd=REPO, capture_output=True, text=True,
    )
    if result.returncode != 0:
        return None
    return json.loads(result.stdout)


def release_state(version: str) -> str:
    """その版の Release の状態。missing (無い) / draft (下書き) / published (公開済み)。

    読めなかったときに missing と答えると、公開済みの版を作り直そうとするので、読めなければ落とす。
    **一覧から探す** — `gh release view` は、サーバの誤りでも `release not found` と答えることが
    ある。見るのは打ち直せる間 (30 日) の版なので、新しいほうから 100 件で足りる。
    下書きは contents: write の token でしか見えない。
    """
    result = subprocess.run(
        ["gh", "api", "repos/{owner}/{repo}/releases?per_page=100"],
        cwd=REPO, capture_output=True, text=True,
    )
    if result.returncode != 0:
        raise RuntimeError(f"{version} の Release の状態を読めなかった: {result.stderr.strip()}")
    drafts = {item["draft"] for item in json.loads(result.stdout) if item["tag_name"] == version}
    if not drafts:
        return "missing"
    return "draft" if drafts == {True} else "published"


def live_text(body: str) -> str:
    """本文のコードブロックの中の行を空行へ潰す。読み方は markdown-live.sh の 1 つ (#2816)。"""
    result = subprocess.run(
        ["/bin/bash", "-c", '. "$1" && markdown_live_lines', "markdown-live", str(MARKDOWN_LIVE_SCRIPT)],
        input=body, check=True, capture_output=True, text=True,
    )
    return result.stdout


def pictures_of(body: str) -> list[str]:
    """本文から絵の参照を出てきた順に抜く。同じものは 1 度だけ。

    コードブロックの中 (記法の例) と HTML コメントの中 (テンプレートの注釈) は絵として読まない。
    """
    found: list[str] = []
    for match in PICTURE_PATTERN.finditer(COMMENT_PATTERN.sub("", live_text(body or ""))):
        picture = match.group(0)
        if BARE_IMAGE_PATTERN.match(picture):
            picture = f"![]({picture})"
        if picture not in found:
            found.append(picture)
    return found


def pictures(since: str | None, fetch=None) -> str:
    """「この版の絵」の節。描画に触れた PR が 1 本も無ければ空文字列。

    fetch は PR の番号から gh pr view の JSON (読めなければ None) を返す。既定は fetch_pull
    で、検査が差し替える。
    """
    fetch = fetch or fetch_pull
    lines: list[str] = []
    count = 0
    for number, files in merged_pulls(since):
        if not drawing_files(files):
            continue
        pull = fetch(number)
        if pull is None:
            count += 1
            lines += [f"### #{number}", "", "PR を読めなかった。絵は PR の本文を開いて見る。", ""]
            continue
        if ESCAPE_LABEL in {label.get("name") for label in pull.get("labels") or []}:
            continue
        count += 1
        lines += [f"### [#{number} {pull.get('title', '')}]({pull.get('url', '')})", ""]
        lines += pictures_of(pull.get("body", "")) or ["本文に絵が見つからない。"]
        lines.append("")
    if not lines:
        return ""
    # 見出しと本数だけを見せ、PR ごとの見出しと絵は畳む (#2766)。読む側 (picture_references) は
    # 節の見出しから次の `## ` までを見るので、畳んでも同じ URL を拾う
    return "\n".join([
        PICTURE_HEADING, "",
        f"描画が変わった PR が {count} 本ある。",
        "",
        f"<details><summary>{PICTURE_DETAILS_SUMMARY}</summary>",
        "",
        *lines,
        "</details>",
    ]).strip() + "\n"


class PictureReference(NamedTuple):
    """Release の本文にある絵の URL と、それを載せた PR の番号 (見出しが無ければ None)・行。"""

    url: str
    pull: int | None
    line: int


# 節は見出しの行から、次の `## ` (`### ` は PR ごとの見出しなので含まない) か本文の終わりまで。
# CRLF は Release を Web で直したときに混ざりうる
PICTURE_SECTION_PATTERN = re.compile(
    rf"^{re.escape(PICTURE_HEADING)}[ \t\r]*$(?P<body>.*?)(?=^## |\Z)", re.DOTALL | re.MULTILINE
)


def picture_references(notes: str) -> list[PictureReference]:
    """Release の本文のうち、「この版の絵」の節にある絵の URL。出てきた順で、同じ組は 1 度だけ。

    **節の中だけを見る。** 断片の本文にも外部の画像は書ける (lint が通す) が、それは絵の
    記録ではなく、死活を引く対象にしない。URL の抜き方は pictures_of と同じ PICTURE_PATTERN
    が決めるので、書く側が通す記法は全部ここで戻る。PR を読めなかった節や、絵が見つから
    なかった節は URL を持たない (番号だけが進む)。
    """
    section = PICTURE_SECTION_PATTERN.search(notes)
    if section is None:
        return []
    body = section.group("body")
    headings = [(m.start(), int(m.group("number"))) for m in PULL_HEADING_PATTERN.finditer(body)]
    found: list[PictureReference] = []
    for match in PICTURE_PATTERN.finditer(body):
        pull = None
        for start, number in headings:
            if start < match.start():
                pull = number
        line = notes.count("\n", 0, section.start("body") + match.start()) + 1
        for url in URL_PATTERN.findall(IMAGE_ALT_PATTERN.sub("", match.group(0))):
            reference = PictureReference(url, pull, line)
            if reference not in found:
                found.append(reference)
    return found


def entries_of(entries: list[str]) -> str:
    """節の項目を空行で区切って並べる。箇条書きではないので、区切らないと `</details>` の
    後の段落が HTML の塊に呑まれ、Markdown として描かれない (#3011)。"""
    return "\n\n".join(as_entry(entry) for entry in entries)


def notes(fragments: list[Path], picture_section: str = "") -> str:
    """Release の本文を組む。picture_section は pictures() の出力で、末尾に置く。"""
    grouped: dict[str, list[str]] = {}
    for fragment in fragments:
        grouped.setdefault(category_of(fragment), []).append(body_of(fragment))

    lines: list[str] = []
    known = {name for name, _ in SECTIONS}
    for name, heading in SECTIONS:
        if entries := grouped.get(name):
            lines.append(f"## {heading}")
            lines.append("")
            lines.append(entries_of(entries))
            lines.append("")
    # 知らない分類も落とさない。落とすと「書いたのにノートに出ない」が黙って起きる
    for name in sorted(set(grouped) - known):
        lines.append(f"## {name}")
        lines.append("")
        lines.append(entries_of(grouped[name]))
        lines.append("")
    if picture_section:
        lines.append(picture_section)
    return "\n".join(lines).strip() + "\n"


def problems_of(fragment: Path) -> list[str]:
    """断片が組める形をしていない理由。空なら問題なし。

    **SPDX ヘッダの有無は見ない** — reuse lint が既に名指しで落とす (#149・#167)。
    **段落の数も見ない** — 1 項目に収まらない本文を畳むのは組む側の仕事である。
    """
    known = [name for name, _ in SECTIONS]
    found: list[str] = []

    if match := FRAGMENT_NAME_PATTERN.match(fragment.name):
        # 語彙の正典は SECTIONS のみ。README にも、ここにも綴りの写しを置かない
        if (category := match.group("category")) not in known:
            found.append(f"知らない分類 `{category}` — 使えるのは {' / '.join(known)}")
    else:
        # category_of は形の崩れた名前を既定の "feature" で黙って通すので、
        # ここで名指しにしないと分類の取り違えが誰にも見えない
        found.append("名前が `<slug>.<category>.md` の形でない (slug は kebab-case)")

    body = body_of(fragment)
    if not body:
        found.append("本文が空 — ノートに中身の無い項目が出る")

    # リンクはノートに載った時点で元の場所を離れる。相対パスは基点を失い、
    # reference style は定義がこのファイルに残るので、どちらも必ず壊れる
    for link in INLINE_LINK_PATTERN.finditer(body):
        if not (target := link.group("target").strip()).startswith(("http://", "https://")):
            found.append(f"リンクの行き先が絶対 URL でない: `{target}`")
    for reference in REFERENCE_LINK_PATTERN.finditer(body):
        found.append(f"reference style のリンク: `{reference.group(0)}`")

    return found


def command_next_version() -> int:
    previous = latest_tag()
    fragments = added_fragments(previous)
    if not fragments:
        print(
            "前回の版から、利用者に届く変更の断片が 1 つも増えていない。"
            "中身の無い版は出さない",
            file=sys.stderr,
        )
        return 2

    current = (
        (0, 0, 0)
        if previous is None
        else version_of(previous)
    )
    titles = git(
        "log", "--format=%s%n%b", *(f"{previous}..HEAD",) if previous else ("HEAD",)
    ).splitlines()
    major, minor, patch = bump_for(titles, current)
    print(f"v{major}.{minor}.{patch}")
    return 0


def command_unfinished_version(state=None) -> int:
    """HEAD に付いた版のうち、公開まで届いていないものを出す (#4374)。

    タグを push した後に落ちた回の打ち直しは、HEAD がそのタグの木である。next-version からは
    「何も増えていない」に見えるので、ここで拾って続きから進める。**HEAD のタグだけを見る** —
    別の木で版を仕上げると、検査した木とノートの範囲がその版と食い違う。
    """
    state = state or release_state
    tags = [t for t in git("tag", "--points-at", "HEAD").splitlines() if TAG_PATTERN.match(t)]
    for tag in sorted(tags, key=version_of, reverse=True):
        if (found := state(tag)) != "published":
            print(tag, found)
            return 0
    print("HEAD に、公開まで届いていない版のタグは無い", file=sys.stderr)
    return 2


def command_notes(version: str | None = None) -> int:
    previous = tag_before(version) if version else latest_tag()
    fragments = added_fragments(previous)
    if not fragments:
        print("断片が 1 つも無い", file=sys.stderr)
        return 2
    print(notes(fragments, pictures(previous)), end="")
    return 0


def command_lint() -> int:
    """断片が組める形をしているかを見る (#91)。

    **組む側がそのまま検査する。** 別の道具にすると分類の語彙が二重管理になり、
    どちらが正典か分からなくなる。**1 件目で止めない** — 止めると直すたびに
    走らせ直すことになる。
    """
    broken = 0
    for fragment in all_fragments():
        for problem in problems_of(fragment):
            print(f"{FRAGMENT_DIR}/{fragment.name}: {problem}", file=sys.stderr)
            broken += 1
    if broken:
        print(
            f"断片の書式が {broken} 件壊れている。形は {FRAGMENT_DIR}/README.md が定める",
            file=sys.stderr,
        )
        return 1
    print(f"ok: {FRAGMENT_DIR} の断片は全部組める形をしている")
    return 0


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 1
    match argv[1]:
        case "next-version":
            return command_next_version()
        case "unfinished-version":
            return command_unfinished_version()
        case "notes":
            if len(argv) > 3 or (len(argv) == 3 and not TAG_PATTERN.match(argv[2])):
                print("使い方: release.py notes [<版 (v1.2.3)>]", file=sys.stderr)
                return 64
            return command_notes(*argv[2:])
        case "lint":
            return command_lint()
        case unknown:
            print(f"知らないサブコマンド: {unknown}", file=sys.stderr)
            return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
