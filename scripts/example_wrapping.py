#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""説明文の中の例を、Swift のコンパイル単位へ持っていく (#479)。

例を**見つけ** (囲みと印の綴り)、`///` を剥がし、字下げを揃え、**その例がどの段に
書かれているか**を見分けて包む。

**包み方をここ 1 つに置く** ([ADR-0001](../docs/decisions/0001-founding-principles.md)
原則 9)。撮る側 (`example-shots.py`) と組めることを見る側 (`check-examples.py`) が
別々に包むと、撮れる例と組める例が食い違い、どちらが正しいのか誰にも分からなくなる。
とりわけ **`draw()` の中で書けないもの (投げる呼び出しなど) を、片方だけが通す**のは
無言の破れ方である。

## 段

例は書かれている高さがまちまちで、そのまま並べても組めない。

| 段 | 見分け方 | 包み |
| --- | --- | --- |
| 型 | 最初の中身が型の宣言 | `enum <名前> { … }` |
| メンバ | 段 0 に `func` か計算プロパティか `static` の `var` / `let` がある | `final class <名前>: Sketch { … }` |
| 本体 | それ以外 | `final class <名前>: Sketch { func draw() { … } }` |

型を `enum` で包むのは、複数の例が同じ名前 (`MySketch` など) を名乗っても衝突させない
ため。**`extension` は包めない** (Swift はファイルの直下しか許さない) ので、そういう例が
出てきたら組み立ての側で外す。

**本体は `draw()` に置く。投げられる場所としては扱わない。** `draw()` は投げない — 素の `try` を通すと、
貼ると落ちる例が緑のまま残る。`setup()` は `throws` で書ける (#2401) ので、そこで `try` を書く例は
`func setup() throws { … }` を書いたメンバの段で包まれる (本体の段には貼れない)。

## 綴り

囲みと印の綴りも**ここに置く** (#815)。以前は組めることを見る側 (`check-examples.py`)
と撮る側 (`example-shots.py`) が別々に持ち、**印は 3 通りに割れていた** — しかも
撮る側のコメント自身が「あちらが読むものをこちらも読む」と書いていた。#667 は
「片方だけが文脈を読んだ」事故なので、綴りが写しである限り再発の入口は塞がらない。

**囲みは 2 綴りある。畳めない。**

| 綴り | 読む側 | `///` |
| --- | --- | --- |
| `FENCE_OPEN` / `FENCE_CLOSE` | `check-examples.py` — カタログの `.md` も読む | 任意 |
| `DOC_FENCE_OPEN` / `DOC_FENCE_CLOSE` | `example-shots.py` — 説明文だけを読む | 必須 |

緩い側へ寄せると Swift ソースの地の文 (文字列の中の ```` ```swift ````) を拾い、
厳しい側へ寄せると `.md` の例を 1 つも見なくなる。**同じ置き場に並べて、選んだ理由を
表で見せる**ところまでが畳める限界である。

印は 1 本で足りる。`kind` (`文脈` / `組めない` / `資材`) と `rest` で読み分ける。

**`資材` は例ではなく、例が読む断片の本文に付く** (#3836)。直後の ```` ```metal ```` の囲みが
`assets/` の下に置く 1 本の本文で、直後に続く ```` ```swift ```` の例に結ばれる。読むのは組める側
(`check-examples.py`) と束ねる側 (`bundle-examples.py`) で、撮る側は ```` ```swift ```` の直上しか
見ないので出会わない。
"""

from __future__ import annotations

import re
from collections.abc import Iterable

# 例の囲み。`///` を**任意**にした綴り — カタログの `.md` の中の例は素の Markdown で
# 書かれている
FENCE_OPEN = re.compile(r"^\s*(?:///\s*)?```swift\s*$")
FENCE_CLOSE = re.compile(r"^\s*(?:///\s*)?```\s*$")
# 同じ囲みを、`///` を**必須**にして読む綴り。説明文の中しか見ない側が使う
DOC_FENCE_OPEN = re.compile(r"^\s*///\s*```swift\s*$")
DOC_FENCE_CLOSE = re.compile(r"^\s*///\s*```\s*$")
# 例に添える印。`文脈` は例が前提にしている宣言、`組めない` は組み立てから外す理由、`資材` は
# 直後の ```metal の囲みを、例が読む `assets/` の下の 1 本として名乗る (#3836)。
# **読む側は kind で絞る** — 片方だけが自分用の綴りを持つと、また食い違う (#667)
MARK = re.compile(
    r"^\s*(?:///\s*)?<!--\s*example:\s*(?P<kind>文脈|組めない|資材)(?:\s+(?P<rest>.*?))?\s*-->\s*$"
)
MARK_CONTEXT = "文脈"
MARK_SKIP = "組めない"
MARK_ASSET = "資材"
# `資材` の本文の囲み。**添えられるのは断片 (`.metal`) だけ** — 画像などのバイナリは説明文に
# 書けず、テキストの資材 (JSON・CSV) は実需が出てから広げる (#3836 の判断 2)
ASSET_FENCE_OPEN = re.compile(r"^\s*(?:///\s*)?```metal\s*$")

LEVEL_TYPE = "型"
LEVEL_MEMBER = "メンバ"
LEVEL_BODY = "本体"

# 宣言の前置き: 属性 (`@MainActor`・`@Param(…)`) と修飾子 (`nonisolated(unsafe)`・`private(set)` のように括弧を持つものも)
_ATTRIBUTES = r"(?:@\w+(?:\([^)]*\))?\s+)*"
_ACCESS = r"(?:public|package|internal|private|fileprivate|open|final|override|lazy|nonisolated)(?:\([^)]*\))?"
_MODIFIERS = rf"(?:(?:{_ACCESS}|static|class)\s+)*"

# 型の宣言。`@MainActor public final class` のような前置きを跨いで見る。`class var` / `class func` は型の
# メンバで、型の宣言ではない
_TYPE = re.compile(
    r"^(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:public\s+|internal\s+|private\s+|fileprivate\s+|final\s+|open\s+)*"
    r"(?:class(?!\s+(?:var|let|func|subscript)\b)|struct|enum|actor|extension|protocol|typealias)\b"
)
# メンバの宣言。計算プロパティ (`var x: T {`) も含む
_MEMBER = re.compile(
    r"^(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:public\s+|internal\s+|private\s+|fileprivate\s+|static\s+|final\s+|override\s+)*"
    r"(?:func|init|deinit|subscript)\b"
)
_COMPUTED = re.compile(rf"^{_ATTRIBUTES}{_MODIFIERS}var\s+\w+\s*:\s*[^=]*\{{\s*$")
# `static` / `class` の `var` / `let`。**型の直下にしか書けない**ので、1 行で閉じる計算プロパティ
# (`static var settings: SketchSettings { .size(800, 600) }`) でもメンバの段と読む。`draw()` の中へ
# 入れると `static properties may only be declared on a type` で組めない (#4182)。前置き
# (`nonisolated(unsafe)`・`@MainActor`・`final`・`override`) を跨いで見る
_STATIC = re.compile(
    rf"^{_ATTRIBUTES}(?:{_ACCESS}\s+)*(?:static|class)\s+(?:{_ACCESS}\s+)*(?:var|let)\b")
# `var` / `let` の宣言とその名前。**字下げの無い行だけを見る** — 字下げのある行は関数の中の
# 局所変数で、型のメンバとはぶつからない
_STORED = re.compile(
    r"^(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|internal|private|fileprivate|static|final|override|lazy|nonisolated)\s+)*"
    r"(?:var|let)\s+(?P<name>\w+)\b"
)


def _declared(lines) -> set[str]:
    """字下げの無い `var` / `let` が宣言する名前。"""
    return {match["name"] for line in lines if (match := _STORED.match(line))}


def strip_doc(line: str) -> str:
    """`/// ` を剥がす。中の字下げは残す。

    **`///` が無い行はそのまま返す。** カタログの `.md` の中の例は素の Markdown で
    書かれていて、そこで頭を削ると入れ子が潰れる。
    """
    stripped = line.lstrip()
    if not stripped.startswith("///"):
        return line
    text = stripped[3:]
    return text[1:] if text.startswith(" ") else text


def dedent(snippet: list[str]) -> list[str]:
    """共通の字下げを落とす。**指紋を入れ子の深さから独立させる** — 2 段組へ入れた
    だけで撮り直しを要求されると、絵は同じなのに URL が動く。"""
    body = [line for line in snippet if line.strip()]
    if not body:
        return snippet
    common = min(len(line) - len(line.lstrip()) for line in body)
    return [line[common:] if line.strip() else "" for line in snippet]


def split_imports(snippet: list[str]) -> tuple[list[str], list[str]]:
    """`import` の行を切り離す。

    **型の中へは入れられない**ので、包む前に外へ出して組み立ての先頭へ集める。
    そのまま包むと `declaration is only valid at file scope` になり、**例そのものの
    誤りが、包み方の都合に埋もれて見えなくなる** (カタログの `import mokume` で踏んだ)。
    """
    imports = [line.strip() for line in snippet if line.strip().startswith("import ")]
    rest = [line for line in snippet if not line.strip().startswith("import ")]
    return imports, rest


def file_imports(snippets: Iterable[list[str]]) -> list[str]:
    """組み立てたファイルの先頭に置く `import` の並び。`import mokume` を先頭に、各例が
    自分で書いた `import` を出てきた順に、重ねずに並べる。

    **集め方もここに置く** (#2216)。`wrap()` は `import` を捨てるので、集め直すのは
    呼び出し側である — かつては組めることを見る側 (`check-examples.py`) だけが集め、
    撮る側 (`example-shots.py`) は `import mokume` だけを書いていた。`mokume` は
    Foundation を再輸出しないので (`Sources/mokume/Umbrella.swift`)、`import Foundation`
    を書いた例は組めるのに撮れなかった。#667 と同じ形の食い違いである。
    """
    written = [line for snippet in snippets for line in split_imports(snippet)[0]]
    return list(dict.fromkeys(["import mokume", *written]))


def level_of(snippet: list[str]) -> str:
    """例がどの段に書かれているか。**注釈と `import` は数えない** — 例の頭に置かれた
    `// waves.metal` のような説明で段が変わってはいけない。"""
    _, snippet = split_imports(snippet)
    meaningful = [line for line in snippet if line.strip() and not line.lstrip().startswith("//")]
    if not meaningful:
        return LEVEL_BODY
    if _TYPE.match(meaningful[0]):
        return LEVEL_TYPE
    for line in snippet:
        if _MEMBER.match(line) or _COMPUTED.match(line) or _STATIC.match(line):
            return LEVEL_MEMBER
    return LEVEL_BODY


def _shift(lines, depth: int) -> list[str]:
    pad = " " * depth
    return [pad + line if line.strip() else "" for line in lines]


def wrap(
    name: str,
    snippet: list[str],
    *,
    level: str | None = None,
    context: list[str] | None = None,
    members: list[str] | None = None,
) -> list[str]:
    """例を 1 つの型に包む。返るのは行の並び。

    - `context` — 例が前提にしているものの宣言。**読者には見せない**補い
    - `members` — 包む側の都合で足す宣言 (撮る側の `settings` など)

    どちらも段に合わせた高さへ置く。

    **`members` は、型のメンバの高さに同じ名前の宣言が既にあれば足さない — 例と `文脈` の
    宣言が勝つ** (#2229)。足すのは片側 (撮る側) だけなので、ぶつかると組める例が撮る側でだけ
    `invalid redeclaration` で落ちる。見るのは `文脈` (段によらずメンバの高さに置く) と、
    メンバの段の例が字下げなしで書いた `var` / `let`。本体の段の例は `draw()` の中に入るので、
    同じ名前でも局所変数でぶつからない。
    """
    level = level or level_of(snippet)
    # `import` は呼び出し側が `file_imports` でファイルの先頭へ集める (split_imports の注記)
    _, snippet = split_imports(snippet)
    taken = _declared(list(context or []) + (snippet if level == LEVEL_MEMBER else []))
    members = [
        line for line in members or [] if not (match := _STORED.match(line)) or match["name"] not in taken
    ]
    inner = _shift(members + list(context or []), 4)
    if level == LEVEL_TYPE:
        return [f"enum {name} {{", *inner, *_shift(snippet, 4), "}"]
    if level == LEVEL_MEMBER:
        return [f"final class {name}: Sketch {{", *inner, *_shift(snippet, 4), "}"]
    return [
        f"final class {name}: Sketch {{",
        *inner,
        "    func draw() {",
        *_shift(snippet, 8),
        "    }",
        "}",
    ]
