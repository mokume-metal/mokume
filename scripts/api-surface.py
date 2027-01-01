#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""公開 API の一覧を組み立て、名前と面の規範に沿っているかを検査する。

## 一覧はリポジトリへ置かない

生成物をリポジトリへ置くと、**それが古くないことを守る検査**が要るようになり、以後
すべての変更がその検査に引っかかる。置かずに要るときだけ組み立てれば、そのクラスの
検査ごと不要になる (ADR-0001 原則 8)。だから出力先は必ず引数で受け取り、既定値を
持たない。

## 数えるのは生成側の仕事

**件数を文書へ直書きしない。** 直書きした数は API が増えた瞬間に嘘になり、しかも
嘘になったことが誰にも分からない。数える必要があるものはここから出す。

その直書きを見張る側は `scripts/tests/written_counts_test.py` にある (#819)。判定は
`*.md` を読むだけでシンボルグラフを使わないので、ここに置くとドキュメントだけ直した
PR までパッケージのフル再ビルド (`api: build`) を待つことになる。

材料はコンパイラが出すシンボルグラフで、ソースの見た目ではない。公開されているかの
判定を自前の構文解析に持たせると、ソースの書き方が変わるたびに判定が狂う。

**唯一の例外がコメントの本文である。** シンボルグラフの `docComment` に載るのは `///`
だけで、`//` は載らない。載らないものを「説明文が無い」と読むと、`/` を 1 本削るだけで
説明文の検査から消えられる (#315 で実際にそうなっていた)。だから宣言の直前に書かれた
文字はソースから読む — ただし**どこが公開宣言か**も**どこにあるか**もグラフの側から取り、
ソースから読むのは `location` が指した行の直前だけに留める。
"""

from __future__ import annotations

import argparse
import functools
import importlib.util
import json
import pathlib
import re
import sys
import urllib.parse

# 利用者が最初に触る層。ここだけ手本 (Processing / p5) の綴りが正になる (ADR-0020 決定 1)
ENTRY_TYPE = "Sketch"
# 上の層の語彙が実際に置かれている型。語彙は Sketch が継ぐ SketchPart の extension にあり
# (ADR-0020 決定 7・#2616)、記号の経路の頭は SketchPart になる。上の層の検査はどちらも
# Sketch として数える — 数えなければ、転送の対称性や説明文の正本の検査が黙って空振りする
ENTRY_TYPES = {ENTRY_TYPE, "SketchPart"}
# 転送先の層。ここは常に Swift の慣行が正
LOWER_TYPE = "Canvas"

# `load_symbols` が各宣言へ足す、宣言したモジュールの名前の鍵
MODULE_KEY = "_module"

KIND_ORDER = [
    "swift.protocol",
    "swift.class",
    "swift.struct",
    "swift.enum",
]


def load_requirements(graphs: pathlib.Path, module: str) -> set[str]:
    """プロトコルの要件と、その既定の実装。転送先ではないので、対称性の検査から外す。"""
    requirements: set[str] = set()
    for path in sorted(graphs.glob("*.symbols.json")):
        name = path.name.split(".symbols.json")[0]
        if name != module and not name.startswith(f"{module}@"):
            continue
        document = json.loads(path.read_text(encoding="utf-8"))
        for relationship in document.get("relationships", []):
            if relationship.get("kind") in {"requirementOf", "defaultImplementationOf"}:
                requirements.add(relationship["source"])
    return requirements


def load_symbols(graphs: pathlib.Path, module: str) -> list[dict]:
    """モジュールのシンボルを読む。拡張のぶんは別ファイルに出るのでまとめて拾う。

    **他所の宣言から写された手続きは落とす。** 標準ライブラリの型を 1 つ拡張すると、
    その型が準拠している約束ごとの既定の実装まで、こちらの拡張のグラフへ
    `::SYNTHESIZED::` の印つきで並ぶ (`Int` を拡張しただけで `Int.formatted(_:)` が
    出てくる)。自分たちが書いた面ではないので、一覧にも載せないし境界の検査にも掛けない。
    """
    symbols: list[dict] = []
    for path in sorted(graphs.glob("*.symbols.json")):
        name = path.name.split(".symbols.json")[0]
        if name != module and not name.startswith(f"{module}@"):
            continue
        document = json.loads(path.read_text(encoding="utf-8"))
        for symbol in document.get("symbols", []):
            if symbol.get("accessLevel") != "public":
                continue
            if "::SYNTHESIZED::" in symbol["identifier"]["precise"]:
                continue
            # どのモジュールが足した宣言かを持たせる (`MokumeAudio@MokumeCore` は MokumeAudio が
            # MokumeCore の型へ足した口)。Float 固定の口の検査は MokumeCore だけを見る
            symbol[MODULE_KEY] = module
            symbols.append(symbol)
    # プロトコルの要件と既定の実装は同じ名前で 2 度出る。一覧では 1 つに畳む。
    # **引数の型まで見て畳む** — 名前だけで畳むと、同名で引数型の違う宣言が 1 本に
    # 潰れる。潰れたぶんは一覧から落ち、説明文の検査からも隠れる (#315)。
    # **型の側かどうかも見る** — `Self.loadImage(_:)` と `loadImage(_:)` は名前も引数の型も同じ (#4292)
    unique: dict[tuple[str, str, tuple[str, ...], bool], dict] = {}
    for symbol in symbols:
        unique.setdefault((owner(symbol), title(symbol), signature(symbol), on_type(symbol)), symbol)
    return list(unique.values())


def own_modules(graphs: pathlib.Path) -> set[str]:
    """このパッケージが組み上げたモジュールの名前。

    グラフのファイル名がそのまま名乗りになっている (`<モジュール>.symbols.json` と、
    拡張のぶんの `<モジュール>@<拡張した型のモジュール>.symbols.json`)。読む対象を
    名前の表で持たないのは、モジュールが増えた日に書き足し忘れないため。
    """
    return {path.name.split(".symbols.json")[0].split("@")[0] for path in graphs.glob("*.symbols.json")}


def diagnose_empty(graphs: pathlib.Path, module: str) -> str:
    """読むシンボルが 1 つも無かった理由。**出ていないのか中身が違うのかを分ける** (#1308)。

    以前はどの状態でも「シンボルグラフが見つからない」の 1 文だった。その文面は置き場が
    無いときにも、グラフは出ているのに公開シンボルが 0 個のときにも同じことを言うので、
    打った人は次に何を直すのか分からない — [#1291](https://github.com/mokume-metal/mokume/issues/1291)
    (置き場を相対パスで渡すとグラフが 1 本も出ない) を追うときも、まず「置き場が無いのか、
    出ていないのか」の切り分けから始めることになった。

    返すのは 2 行 — 1 行目で何が無いかを名乗り、2 行目で探した先と読み方を言う。形は
    `scripts/reference-graphs.py` の診断に揃えているが、**文面は共有しない** (割れても
    変わるのは出力の文面で、その場で目に見える — ADR-0008 決定 6)。

    どのファイルをモジュール 1 つと数えるかは `own_modules` に預ける。ここで自分で
    名前を照合すると、判定が読む範囲と診断が言う範囲が別々に動きうる。
    """
    if not graphs.is_dir():
        return (
            f"シンボルグラフの置き場が無い: {graphs}\n"
            "  ビルドが出した置き場を渡していない (Makefile の SYMBOL_GRAPHS)"
        )
    modules = own_modules(graphs)
    if not modules:
        return (
            f"シンボルグラフが 1 本も出ていない: {graphs} に *.symbols.json が無い\n"
            "  ビルドが成功しても、-emit-symbol-graph-dir の行き先が失われるとこうなる (#1291)"
        )
    if module not in modules:
        return (
            f"{module} のシンボルグラフが無い: {graphs} にあるのは {', '.join(sorted(modules))}\n"
            "  --module の綴りが実体とずれているか、そのモジュールがビルドに含まれていない"
        )
    return (
        f"{module} のシンボルグラフに公開シンボルが 1 つも無い: 読んだ先は {graphs}\n"
        "  グラフは出ている — 中身が空か、public な宣言が 1 つも無い"
    )


def load_owned_identifiers(graphs: pathlib.Path) -> set[str]:
    """このパッケージが定義するシンボルの識別子。閉包の検査の「自前」の定義になる。

    モジュール名をマングリングから読み取らずグラフの中身を数えるのは、判定を
    コンパイラの出力そのものに預けるため (このスクリプト全体の作法)。読む対象は
    一覧に載るモジュールだけではない — 別のモジュールの型が公開の署名に漏れたら、
    それは一覧に載りようがない型なので、同じく問題として上げたい。
    """
    identifiers: set[str] = set()
    for path in sorted(graphs.glob("*.symbols.json")):
        document = json.loads(path.read_text(encoding="utf-8"))
        for symbol in document.get("symbols", []):
            identifiers.add(symbol["identifier"]["precise"])
    return identifiers


def declaration(symbol: dict) -> str:
    return "".join(fragment["spelling"] for fragment in symbol.get("declarationFragments", []))


def signature(symbol: dict) -> tuple[str, ...]:
    """引数の型の並び。同名の宣言を見分ける鍵になる (`background(_:)` は 2 本ある)。"""
    parameters = (symbol.get("functionSignature") or {}).get("parameters", [])
    types: list[str] = []
    for parameter in parameters:
        spelling = "".join(
            fragment.get("spelling", "") for fragment in parameter.get("declarationFragments", []))
        types.append(spelling.split(":", 1)[-1].strip())
    return tuple(types)


def on_type(symbol: dict) -> bool:
    """型の側のメンバ (`static`・`class`) か。"""
    return symbol.get("kind", {}).get("identifier", "").startswith("swift.type.")


def order(symbol: dict) -> tuple[str, tuple[str, ...], bool]:
    """一覧に並べる順 (#880)。

    **`title` だけを鍵にすると、同名オーバーロードは全部同じ鍵になる。** Python の
    `sorted` は安定なので、同じ鍵の中ではシンボルグラフの順序 = ソースの並び順が
    そのまま残り、**公開 API を 1 つも変えていないのに一覧が動く** (#797 で 8 行動いた)。
    この一覧は版ごとのリリース資産なので、版の間で diff したときに並び替えがノイズになる。

    割るのは `signature` — 引数の型の並びで、同名の宣言を見分ける鍵として既に
    畳み込みの判定が使っているものである。
    """
    return (title(symbol), signature(symbol), on_type(symbol))


def doc(symbol: dict) -> str:
    """宣言に付いた説明文。`///` は `docComment` に載り、`//` はソースから読む。

    2 つを 1 つの入口にまとめてあるのは、**書き方の違いで検査の視界が変わらない**ように
    するためである。`//` へ落として検査から消えるなら、それは規範ではなく抜け道になる。
    """
    lines = (symbol.get("docComment") or {}).get("lines", [])
    written = "\n".join(line.get("text", "") for line in lines).strip()
    return written or slash_doc(symbol)


@functools.lru_cache(maxsize=None)
def source_lines(path: str) -> tuple[str, ...]:
    return tuple(pathlib.Path(path).read_text(encoding="utf-8").split("\n"))


def slash_doc(symbol: dict) -> str:
    """宣言の直前に積まれた `//` の塊。`///` が付いていれば空を返す (そちらが正)。"""
    location = symbol.get("location")
    if not location:
        return ""
    path = urllib.parse.unquote(urllib.parse.urlparse(location["uri"]).path)
    try:
        lines = source_lines(path)
    except OSError:
        return ""
    index = location.get("position", {}).get("line", 0) - 1
    block: list[str] = []
    while 0 <= index < len(lines):
        text = lines[index].strip()
        if text.startswith("@"):  # 属性は宣言の一部。またいで上を見る
            index -= 1
            continue
        if text.startswith("///"):
            return ""
        if text.startswith("//"):
            block.append(text[2:].strip())
            index -= 1
            continue
        break
    return "\n".join(reversed(block)).strip()


def owner(symbol: dict) -> str:
    path = symbol.get("pathComponents", [])
    return path[0] if len(path) > 1 else ""


def owner_path(symbol: dict) -> str:
    """持ち主の経路全体。入れ子の型のメンバは `PixelSurface.ColorTable` になる (#3674)。

    最外の型のメンバでは `owner()` と同じ値、型そのものと最上位の宣言は空。`owner()` の戻り値は
    変えない — 旧い読み手が資産を読めなくなる (版は上げない・ADR-0018 決定 5)。
    """
    return ".".join(symbol.get("pathComponents", [])[:-1])


def layer(symbol: dict) -> str:
    """持ち主を層で読む。上の層の型 (ENTRY_TYPES) はどれも ENTRY_TYPE に畳む。"""
    name = owner(symbol)
    return ENTRY_TYPE if name in ENTRY_TYPES else name


def title(symbol: dict) -> str:
    return symbol.get("names", {}).get("title", "")


# ---------------------------------------------------------------- 一覧


def render(symbols: list[dict], version: str, with_details: bool = False) -> str:
    by_owner: dict[str, list[dict]] = {}
    top: list[dict] = []
    for symbol in symbols:
        if owner(symbol):
            by_owner.setdefault(owner(symbol), []).append(symbol)
        else:
            top.append(symbol)

    out: list[str] = []
    out.append(f"# mokume {version} の公開 API")
    out.append("")
    out.append(
        f"公開シンボル {len(symbols)} 個 / 型 {len(top)} 個。"
        "この一覧は版ごとに組み立てたもので、リポジトリには置かれていない。"
    )
    if with_details:
        # 詳細の資産を一緒に組む回だけ名乗る (詳細の無い索引に、引けない先を案内しない)
        out.append(
            '口の説明と例 (目盛り・寿命・注意) はこの一覧に無い。MCP の `reference(name: "api", symbol: "<名前>")` '
            "で、同じ版のものを口ごとに引ける。"
        )
    out.append("")

    def sort_key(symbol: dict) -> tuple:
        kind = symbol["kind"]["identifier"]
        rank = KIND_ORDER.index(kind) if kind in KIND_ORDER else len(KIND_ORDER)
        return (rank, title(symbol))

    for parent in sorted(top, key=sort_key):
        name = title(parent)
        out.append(f"## {name}")
        out.append("")
        summary = doc(parent).split("\n")[0]
        if summary:
            out.append(summary)
            out.append("")
        out.append("```swift")
        out.append(declaration(parent))
        for member in sorted(by_owner.get(name, []), key=order):
            out.append("    " + declaration(member))
        out.append("```")
        out.append("")

    orphans = sorted(set(by_owner) - {title(s) for s in top})
    if orphans:
        out.append("## その他")
        out.append("")
        out.append("```swift")
        for parent in orphans:
            for member in sorted(by_owner[parent], key=order):
                out.append(f"{parent}.{declaration(member)}")
        out.append("```")
        out.append("")
    return "\n".join(out) + "\n"


# ---------------------------------------------------------------- 口ごとの詳細

# 詳細の JSON の形の版。形の正典は Schemas/api-details.schema.json (ADR-0018 決定 4)
DETAILS_SCHEMA_VERSION = 1


def base_name(symbol: dict) -> str:
    """多重定義をまとめる名前。`ambientLight(_:)` の `ambientLight`。"""
    return title(symbol).split("(")[0]


def details(symbols: list[dict], version: str) -> dict:
    """口ごとの説明と宣言。**一覧 (`render`) と同じ `symbols` を 1 つも落とさず写す**。

    一覧は宣言と型の説明の 1 行目だけを出し、口の説明 (目盛り・寿命・注意) と例は
    載らない (ADR-0027 決定 1 の改訂 (2026-10-31)・#3420)。説明は `doc()` を通すので、
    `///` も `//` も一覧の検査と同じ読み方で全文が入る。**要約も写しも作らない** — 説明の
    正典は `///` だけである。

    形は基底名ごとの配列で、同名の多重定義は同じ配列に並ぶ。型そのもの (トップレベル) は
    持ち主が空の項になる。並びは (持ち主・持ち主の経路・引数の型・宣言) で決め、入力の順に依らない
    (`order` が一覧に対して担うのと同じ理由 — 版の間で diff したときのノイズを避ける)。
    """
    grouped: dict[str, list[dict]] = {}
    for symbol in sorted(symbols, key=lambda s: (owner(s), owner_path(s), *order(s), declaration(s))):
        grouped.setdefault(base_name(symbol), []).append(
            {"owner": owner(symbol), "ownerPath": owner_path(symbol),
             "declaration": declaration(symbol), "doc": doc(symbol)})
    return {"schemaVersion": DETAILS_SCHEMA_VERSION, "version": version, "symbols": grouped}


def count_details(data: dict) -> int:
    """詳細の項の数。一覧の 3 つの出口 (`top`・`by_owner`・`その他`) の件数の合計と一致する。"""
    return sum(len(entries) for entries in data["symbols"].values())


def render_details(data: dict) -> str:
    """`details` の結果を JSON の文字列にする。日本語を `\\uXXXX` に潰さない (資産を人も読める)。"""
    return json.dumps(data, ensure_ascii=False, indent=1, sort_keys=True) + "\n"


# ---------------------------------------------------------------- 検査

ONOFF_PREFIXES = ("enable", "disable", "clear")

# オンオフの検査から外してよい口と、その理由 (ADR-0020 決定 2)。
#
# 作法は FOREIGN_ALLOWLIST と同じ — **対象と理由を組で書く**。載せてよいのは、**オンオフの状態でなく、
# 対になる `set*` / `enable*` / `disable*` を持たない口に限る** (決定 2 が禁じるのはオンオフの綴りの
# 系統で、検査は名前の先頭だけで見ているため、決定の対象でないデータの操作まで落とす)。鍵は持ち主つき
# (`Table.clearRows()`) で、他の型の同じ名前までは通さない
ONOFF_ALLOWLIST = {
    "Table.clearRows()": "オンオフの状態ではなく、表の行を全部除くデータの操作。対になる `set*` を持たない。手本 (Processing の `Table.clearRows()`) の綴り (ADR-0020 決定 2 の「手本があれば手本の綴り」)。2026-11-11 にメンテナが「例外の表で通す」と決めた (#3642)",
}


def check_onoff(symbols: list[dict]) -> list[str]:
    """ADR-0020 決定 2: オンオフは 1 系統で表す。

    対になる綴りを許すと「どちらの系統かを予測する規則」が無くなる。前身では凍結の
    直前に 4 系統が併存していた。
    """
    problems = []
    for symbol in symbols:
        if f"{owner(symbol) or '(トップレベル)'}.{title(symbol)}" in ONOFF_ALLOWLIST:
            continue
        name = title(symbol).split("(")[0]
        for prefix in ONOFF_PREFIXES:
            if name.startswith(prefix) and len(name) > len(prefix) and name[len(prefix)].isupper():
                problems.append(
                    f"{owner(symbol) or '(トップレベル)'}.{title(symbol)}: "
                    f"`{prefix}*` の綴りはオンオフの系統を増やす (ADR-0020 決定 2)。"
                    "手本があれば手本の綴り、無ければ真偽値を 1 つ取る関数を 1 本置く。オンオフの状態でなく対を"
                    "持たない口なら、scripts/api-surface.py の ONOFF_ALLOWLIST に理由つきで載せる"
                )
    return problems


# 転送の対称性から外してよい上の層の口と、その理由 (ADR-0020 決定 1)。
#
# 作法は FOREIGN_ALLOWLIST と同じ — **対象と理由を組で書く**。同じ基底名を下の層が持つのに引数ラベルが
# 違う口は、上で書けたコードが下で書けない食い違いに見える。ここへ載せられるのは、同じ名前を下の層に
# 持たせる代わりに**意味が違う別の口**である場合に限る。
FORWARDING_ALLOWLIST = {
    "draw(into:_:)": "スケッチの中では Canvas.draw(_:) も draw(into:) も中の素の呼び出しを描き場所へ向けるが、draw(into:) は描き切りの失敗を投げずに警告し、本体の面を渡すとフレームを開き直さず向き先だけを立てる別の口 (ADR-0023 決定 1 の改訂 2026-11-08・#2454・#3866)。同じ名前・同じラベルにすると、投げるかと本体の面での振る舞いが層で割れる。畳むかは #3817",
}


def check_forwarding(symbols: list[dict], requirements: set[str]) -> list[str]:
    """ADR-0020 決定 1: 下の層が上の層の転送先なら、同じ名前・同じ引数ラベルを保つ。

    ずれると、上で書けたコードが下で書けない (逆も然り) という食い違いが、
    型の上では見えないまま入る。
    """
    entry = {
        title(s): s
        for s in symbols
        if layer(s) == ENTRY_TYPE
        and not on_type(s)
        and s["identifier"]["precise"] not in requirements
    }
    lower = {title(s): s for s in symbols if owner(s) == LOWER_TYPE}
    lower_bases: dict[str, set[str]] = {}
    for name in lower:
        lower_bases.setdefault(name.split("(")[0], set()).add(name)

    problems = []
    for name in sorted(entry):
        base = name.split("(")[0]
        if base not in lower_bases or name in lower or name in FORWARDING_ALLOWLIST:
            continue
        problems.append(
            f"{ENTRY_TYPE}.{name} と {LOWER_TYPE}.{sorted(lower_bases[base])[0]} で"
            "引数ラベルが食い違う (ADR-0020 決定 1: 転送の対称性)"
        )
    return problems


def check_doc_canon(symbols: list[dict]) -> list[str]:
    """ADR-0020 決定 4 / ADR-0001 原則 9: 説明文の正本は、利用者が最初に触る層に置く。

    同じ説明を 2 か所に置けば必ず食い違い、その食い違いは**生成した一覧を通して
    エージェントの書くコードに届く**。

    突き合わせは名前だけでなく引数の型まで見る。名前だけで組にすると、同名の宣言が
    複数あるとき (`background(_:)`) どれと比べたかが行き当たりばったりになる (#315)。

    型の側の API (`Self.loadImage(_:)`) は比べない。正本はインスタンスの側で、型の側はそこを指す
    短い説明だけを持つ (ADR-0051 決定 2・#4292)。
    """
    entry = {
        (title(s), signature(s)): s
        for s in symbols
        if layer(s) == ENTRY_TYPE and not on_type(s)
    }
    lower = {(title(s), signature(s)): s for s in symbols if owner(s) == LOWER_TYPE}

    problems = []
    for key, symbol in sorted(entry.items()):
        twin = lower.get(key)
        if twin is None:
            continue
        name = key[0]
        upper_doc, lower_doc = doc(symbol), doc(twin)
        if not lower_doc:
            continue
        if upper_doc and lower_doc == upper_doc:
            problems.append(
                f"{name}: 同じ説明文が {ENTRY_TYPE} と {LOWER_TYPE} の両方にある "
                "(ADR-0020 決定 4: 正本は 1 層)"
            )
        elif upper_doc and len(lower_doc) > len(upper_doc):
            problems.append(
                f"{name}: {LOWER_TYPE} 側の説明文が {ENTRY_TYPE} 側より長い "
                "(ADR-0020 決定 4: 下の層には転送であることだけを書く)"
            )
    return problems


def check_type_closure(symbols: list[dict], owned: set[str]) -> list[str]:
    """一覧に載る宣言の署名に出てくる型は、その一覧の中に居なければならない (#326)。

    落ちていると、一覧だけを読む相手は引数を組み立てられず「一覧はあるのに書けない」
    になる。同型の実装で実際に踏んだ穴で、#219 のコメントに記録がある。

    載っているべきなのは**このパッケージが定義する型**だけ。stdlib や Foundation の
    型はこの一覧の外に正典があるので対象外で、その線引きを `owned` が引く — 許可
    リストを手で持たない (持てば、外の型が増えるたびに書き足す仕事が生まれる)。
    """
    listed = {symbol["identifier"]["precise"] for symbol in symbols}

    problems = []
    for symbol in symbols:
        seen: set[str] = set()
        for fragment in symbol.get("declarationFragments", []):
            identifier = fragment.get("preciseIdentifier")
            if identifier is None or identifier in listed or identifier in seen:
                continue
            seen.add(identifier)
            if identifier not in owned:
                continue
            problems.append(
                f"{owner(symbol) or '(トップレベル)'}.{title(symbol)}: "
                f"署名に出てくる {fragment.get('spelling', identifier)} が一覧に無い。"
                "一覧だけを読む相手はこの宣言を呼べない (#326)"
            )
    return problems


# 外の型を面に出してよいシンボルと、その理由 (ADR-0020 決定 6)。
#
# 作法は `scripts/check-no-binaries.sh` の ALLOWLIST と同じ — **対象と理由を組で書く**。
# モジュール単位で丸ごと許さないのは、一度許すと以後その語彙が何本出ても検査が黙るため
# である。ここへ 1 行足すたびに判断が入るのが狙いで、書けるのは「その型でなければ表せない
# 理由」に限る (「便利だから」は理由にならない)。
FOREIGN_ALLOWLIST = {
    "OutputFrame.texture": "毎フレーム絵を渡す出口へ、描画資源をそのまま手渡す一点 (ADR-0024 決定 8)。包むと受け取る側が取り出す口を別に求め、露出の点が増える",
    "PNGFile.write(_:to:)": "書き出し先の指定。ファイルの場所の正典は標準ライブラリの外にある",
    "RenderDevice.init(device:)": "既に持っている Metal の資源を持ち込む入口。意図して開けてある",
    "PixelSurface.init(_:conversion:)": "OS が GPU と共有する面をそのまま受け、CPU で画素を作り直さずに絵へ書く入口 (#2962・ADR-0042 決定 5 の改訂)。面の在処はこの型でなければ表せず、Metal の型ではないので描画資源を面に出さない。既に持っている資源を持ち込む点は RenderDevice.init(device:) と同じ",
    "RenderTarget.writePNG(to:)": "書き出し先の指定 (PNGFile.write と同じ理由)",
    "HeadlessRun.writePNG(to:)": "書き出し先の指定 (PNGFile.write と同じ理由)。道具の入口 MokumeHost の口 (#3870)",
    "Shader.url": "読み込み元の在処。読んだファイルを指し直せる形で返す",
    "SketchPart.assetURL(_:)": "資材の在処を返す口。mokume が読まない形式を利用者や外のパッケージが読むのに、場所そのものを渡す (Shader.url と同じ理由)",
    "SketchView.body": "SwiftUI の `View` の要件そのもの。SwiftUI のアプリへ埋め込む口なので、`View` として並べるほかに表せない (ADR-0045 決定 11・#3511)",
}


def module_of(identifier: str) -> str:
    """USR からモジュール名を取る。

    マングリングの読み取りをここ 1 か所に閉じる。Swift の USR は
    `s:<長さ><モジュール名>...` の形で自分の由来を名乗り、標準ライブラリだけは短縮されて
    `s:S...` / `s:s...` になる。ObjC から来た型は `c:objc(...)` で、モジュール名を持たない。
    """
    if identifier.startswith("c:objc("):
        return "(ObjC)"
    if identifier.startswith("s:S") or identifier.startswith("s:s"):
        return "Swift"
    matched = re.match(r"^s:(\d+)(.*)$", identifier)
    if matched:
        return matched.group(2)[: int(matched.group(1))]
    return "(不明)"


def check_foreign_vocabulary(
    symbols: list[dict], owned: set[str], own: set[str] = frozenset()
) -> list[str]:
    """公開の署名に出てよいのは、自前の型と Swift 標準ライブラリだけ (ADR-0020 決定 6)。

    `check_type_closure` と同じ材料を**逆向きに**見る。あちらは自前の型が一覧から落ちて
    いないか (閉包)、こちらは外の型が一覧に入り込んでいないか (境界) を見る。どちらも
    「一覧だけを読む相手がその宣言を呼べるか」を守っている — 落ちていても、外の語彙で
    書かれていても、一覧は呼べないものを呼べる顔で並べることになる。

    見つかったものは既定で落とす。正当な例外は `FOREIGN_ALLOWLIST` に理由つきで載せる。

    自分たちのモジュールに属する識別子は外の語彙ではない。宣言されたシンボルとして
    数えられないもの (総称の仮引数など) がここで外来と誤って挙がっていた。
    """
    problems = []
    for symbol in symbols:
        name = f"{owner(symbol) or '(トップレベル)'}.{title(symbol)}"
        if name in FOREIGN_ALLOWLIST:
            continue
        seen: set[str] = set()
        for fragment in symbol.get("declarationFragments", []):
            identifier = fragment.get("preciseIdentifier")
            if identifier is None or identifier in owned or identifier in seen:
                continue
            seen.add(identifier)
            module = module_of(identifier)
            if module == "Swift" or module in own:
                continue
            problems.append(
                f"{name}: 署名に {module} の {fragment.get('spelling', identifier)} が出ている。"
                "外の語彙は版ごとに配る一覧を通して利用者とエージェントに届く "
                "(ADR-0020 決定 6)。自前の型で表すか、"
                "scripts/api-surface.py の FOREIGN_ALLOWLIST に理由つきで載せる"
            )
    return problems


# 連続量を `Float` で受ける口を見張る対象 (ADR-0035 決定 2 の改訂 2026-10-20 / #2525)。
#
# 見るのは「利用者が変数を渡す」口で、次の持ち主の MokumeCore の宣言である — Sketch の面・Canvas・
# `Transform`・`Color` と、どの型にも属さないトップレベルの口。**これより外の型は見ない**:
# `Table`・`Numbers`・`TextBounds`・`Orbit`・`Placement`・`Force`・`SketchSettings` などは、
# データや設定の値を作る口で、描く口と同じ約束 (「変数を渡すときは型を気にしなくてよい」) の射程に
# 入れていない (ADR-0035 決定 5・#2644 が仕分けた)。音とカメラ (MokumeAudio・MokumeCamera) も別ターゲットの
# 別の面で、射程の外と決めた (同改訂)。
FLOAT_PORT_OWNERS = {"", "Canvas", "Transform", "Color"} | ENTRY_TYPES
FLOAT_PORT_MODULE = "MokumeCore"
FLOAT_TYPE = re.compile(r"\bFloat\b")
CLOSED_RANGE_OF_FLOAT = re.compile(r"^ClosedRange<Float>\??$")

# `Float` で受けてよい口と、その理由。作法は FOREIGN_ALLOWLIST と同じ — **対象と理由を組で書く**。
# ここへ 1 行足すたびに判断が入るのが狙いで、書けるのは「`some ScalarConvertible` では書けない・
# 書いてはならない理由」に限る。キーは `持ち主.名前(ラベル)` (トップレベルは `(トップレベル).名前(ラベル)`)。
#
# 次の 3 つは表を使わず、ここで通す (どれも ADR-0035 の決定が名指ししているので、口ごとの理由を
# 持たない):
#   - **数え上げ** (決定 2) は `Int` で受ける口で、そもそも `Float` を取らない
#   - **`ClosedRange<Float>`** (決定 5・2026-10-05 の改訂) — protocol では覆えない
#   - **public init** (決定 5) — 同じく覆えない。enum の case ペイロードも決定 5 だが、持ち主が
#     見る対象に入っていない
#   - **利用者が実装する口** (プロトコルの要件とその既定の実装。`mouseMoved(deltaX:deltaY:)` など)。
#     引数は mokume が渡す値で、利用者が渡す口ではない
FLOAT_ALLOWLIST = {
    "SketchPart.expose(_:_:)": "Float・Double・Int・String の口が並ぶ組で、変数はどの型で持っていても対応する口へ入る (ADR-0030)。1 本の総称に畳むと String の口との並びが崩れる",
    "Color.display(red:green:blue:alpha:)": "0–1 の目盛りの口で、0–255 の数を `n / 255` で直して渡す書き方が自然に出る。広げると整数リテラルの割り算が黙って 0 (黒・透明) になる — このリポジトリの中だけで 7 行と ADR-0033 の例 (ADR-0035 決定 2 の改訂 2026-10-20 で据え置き)",
    "Color.linear(red:green:blue:)": "display(red:green:blue:alpha:) と同じ理由で据え置く",
    "(トップレベル).paletteLerp(_:_:)": "区切りの位置は配列の要素 `[(Color, Float)]` の中にあり、protocol では覆えない。勾配 (`Gradient.linearGradient(_:from:to:)`) の区切りと同じ形に揃える (#2424・#2433)。割合 `amount` は `some ScalarConvertible` で受けている",
}


def float_parameters(symbol: dict) -> list[tuple[str, str]]:
    """引数のうち、型の綴りに `Float` を含むものの (名前, 型の綴り)。"""
    found = []
    for parameter in (symbol.get("functionSignature") or {}).get("parameters", []):
        spelling = "".join(
            fragment.get("spelling", "") for fragment in parameter.get("declarationFragments", []))
        written = spelling.split(":", 1)[-1].strip()
        if FLOAT_TYPE.search(written):
            found.append((parameter.get("name") or "_", written))
    return found


def check_float_ports(symbols: list[dict], requirements: set[str]) -> list[str]:
    """連続量を `Float` で受ける引数は、`some ScalarConvertible` に広げてあること (ADR-0035 決定 1・2)。

    塞ぐ実害は、広げたはずの約束 (「変数を渡すときは型を気にしなくてよい」) が、足された口で
    黙って破れること。#2255 (11 の口) と #2524 (#2526 が取りこぼした 3 の口) は、どちらも反証役が
    後から見つけた。検査が無いと、足した本人にも見えない — 組み立ては通り、`Double` の変数を
    渡した利用者だけが赤くなる。
    """
    problems = []
    for symbol in symbols:
        if symbol.get(MODULE_KEY, FLOAT_PORT_MODULE) != FLOAT_PORT_MODULE:
            continue
        if owner(symbol) not in FLOAT_PORT_OWNERS:
            continue
        if symbol["kind"]["identifier"] == "swift.init":
            continue
        if symbol["identifier"]["precise"] in requirements:
            continue
        name = f"{owner(symbol) or '(トップレベル)'}.{title(symbol)}"
        if name in FLOAT_ALLOWLIST:
            continue
        for label, written in float_parameters(symbol):
            if CLOSED_RANGE_OF_FLOAT.match(written):
                continue
            problems.append(
                f"{name}: 引数 {label} が {written} で連続量を受けている。変数を渡すときに "
                "Float(…) と書かせる口になる (ADR-0035 決定 1・2)。`some ScalarConvertible` で受けて "
                "`.asFloat` で Float に直す。Float でなければならない理由があるなら、"
                "scripts/api-surface.py の FLOAT_ALLOWLIST に理由つきで載せる"
            )
    return problems


# 参照スケッチ。作者向けの面は、絵か操作で示せるものをすべてここから呼ぶ (#1350)
SKETCHES = pathlib.Path(__file__).resolve().parents[1] / "Sketches"

# 参照スケッチから呼ばなくてよい `Sketch` の公開メンバ (基底名)。表の出どころは #1350 の
# 「対象から外すもの」。**書けるのは「スケッチでは示せない理由」に限る** — 足すのが面倒な
# だけのものを載せると、#1358 が塞いだ空白がここへ移るだけになる
UNSHOWN = {
    "selectOutput": "ダイアログはウィンドウの外に出て、結果は選んだ人の手元の置き場で、--render と台帳で同じ絵を回せない。選ばせる流れは selectInput を呼ぶ参照スケッチ (FileAndSound・FileAndMovie) が示し、待ちの共有と結果はテストが見る (#3707)",
    "selectFolder": "selectOutput と同じ理由",
    "plugins":"作者が書くのは 1 行だけで、中身は外のパッケージが書く",
    "attach": "plugins と同じ理由 (呼ぶのは機能を作る側で、作者は createCapture() のような口を呼ぶ)",
    "detach": "attach と同じ理由",
    "captureDevices": "一覧は繋がっている機材に依り、絵にならない",
    "audioInputDevices": "captureDevices と同じ理由",
    "fontNames": "一覧は Mac に入っている書体に依り、--render と台帳で同じ絵を回せない (captureDevices と同じ)",
    "soundTime": "音の時計の秒を返す口で、--render は音を鳴らさず、予約が標本のどこで効くかは絵に出ない。16 分音符のシーケンサーの作例は Env.play の説明文が持ち (make examples が組む)、標本の位置はテストが見る (#2465)",
    "clock": "時刻の出どころを名乗る口で、--render では片方 (frameIndex) しか絵に出ない (usesFrameHistory と同じ)。正しさはテストが見る",
    "authorTime": "入り口・部品が状態を進めるのに読む秒で、観測の枚でないと time と同じ値になり、--render の絵では time と違いが出ない。観測の枚での違いはテストが見る (#2900)",
    "isReplaying": "記録を再生している実行 (mokume replay) かを返す口で、--render と台帳の実行ではいつも false になり、絵に出ない (clock と同じ)。入力ソースを作る側が読む作例は説明文が持ち (make examples が組む)、再生で実物を開かないことはテストが見る (#3572)",
    "displays": "captureDevices と同じ理由 (繋がっているディスプレイに依る。全画面の作例は SketchSettings.fullScreen の説明文が持つ・#2020)",
    "gamepads": "繋がっているパッドに依り、--render と台帳で同じ絵を回せない (ADR-0028 決定 7)。同じ動きは gamepad-and-players が createGamepad(inputs:) の記録した入力で示す (#1965)",
    "midiDevices": "captureDevices と同じ理由 (繋がっている MIDI 機材に依り、絵にならない)。同じ動きは midi-and-hue が createMIDI(messages:) の記録した列で示す (#1963)",
    "createTCPClient": "繋ぎ先のサーバが要り、--render と台帳で同じ絵を回せない (ADR-0028 決定 7)。記録した列を流す形 (messages:) と手元の TCPServer との往復はテストが回す (#2470)",
    "createWebSocketClient": "createTCPClient と同じ理由",
    "assetURL": "資材の在処を返す口で、絵にならない。正しさはテストが見る",
    "requestModel": "モデルが届くフレームが実行ごとに違い、--render と台帳で同じ絵を回せない (口の説明の Note)。`Task` の中から Sketch の口を呼ぶのは走っている状態の外になりうる (#1367)。参照スケッチ (CrowdAndModel) は描き場所 (canvas) を先に取って、同じ非同期の読み込みを Canvas の口で示す。絵は loadModel が見る",
    "createPath": "測って問う値を作る口で、絵は shape(path) が描く。createPath を呼ぶ作例 (雲の中だけに引く斜線) は Path.clipped(to:) の説明文が持つ (make examples が組む・#3649)。参照スケッチ type-and-path は createPath ではなく Path(textOutline) で道を作る。正しさはテストが見る (#3561)",
    "loadShader": "ファイルから読む口で、見どころの「ファイルを直すと変わる」は自己完結したスケッチでは示せない",
    "loadComputation": "loadShader と同じ理由",
    "loadEffect": "loadShader と同じ理由",
    "usesFrameHistory": "--render の「同じ番号のフレームは同じ絵」を崩す",
    "main": "入口は Sketches/main.swift が持つ",
    "loadJSONArray": "最上位が配列の JSON を読む口で、読む先が要る。絵にする作例 (地震の GeoJSON) を参照スケッチの 1 枚に足すと台帳の絵が動くので、読み方と知らせはテストが見る (#2466)",
    "requestJSONArray": "loadJSONArray と同じ理由 (待たない版は書き出しの絵では受け取る番が回らない)",
    "parseJSONObject": "通信で届いた文字を読む口で、届く文字を参照スケッチが持たない。読み方はテストが見る (#2466)",
    "parseJSONArray": "parseJSONObject と同じ理由",
    "parseXML": "parseJSONObject と同じ理由 (#3645)",
    "numbers": "resetNumbers と同じ理由 (位置で読む in.numbers に 1 本を渡す API で、FieldAndFlow が名前で読む並び (numbers:) に移った・#3576)。参照スケッチの PartsAndFormats が持つ同じ綴りの補助関数 numbers(_:) は Sketch の API ではなく、検査は自前の関数の呼び出しを数えない (#4052)",
    "resetNumbers": "名前で読む並び (numbers:) が描くたびの付け替えを要らなくし、呼んでいた参照スケッチ (FieldAndFlow) から外れた (#3576)。ほかの参照スケッチに足すと台帳の絵が動く。戻した後に 1 個の 0 を読むことは説明文の例 (make examples が組み、撮った絵がある) とテストが見る",
    "frustum": "投影を決める口で、ortho・perspective を使う参照スケッチの 1 枚に足すと台帳の絵が動く。片寄せた範囲を写す作例と絵は frustum の説明文が持ち (make examples が組む・#4195)、perspective の絵の一部と重なることはテスト (CameraTests) が見る",
    "createBrownNoise": "音を並べる参照スケッチ (SynthAndFilter) のパネルに足すと台帳の絵が動く。低域へ寄った帯域はテスト (BrownNoiseTests) が見て、帯域を棒にする作例は BrownNoise の説明文が持つ (make examples が組む・#3718)",
}


def _blank_comments():
    """check-tool-language.py の字句の読みを取り込む (`check-runtime-math.py` と同じ形)。

    ファイル名にハイフンがあるので importlib で読む。写さない — 文字列の中身まで塗る引数
    (`strings=True`) もそこにある。
    """
    path = pathlib.Path(__file__).resolve().parent / "check-tool-language.py"
    spec = importlib.util.spec_from_file_location("check_tool_language", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.blank_comments


blank_comments = _blank_comments()

# 参照スケッチの中の 1 つの名前の出方。前の宣言の語 (`let name`・`func name`・`case name`・
# `for name`) と、スケッチを指すものだけを許す受け手と、後ろの `(`・`{`・ラベルの `:` を 1 度に読む
SKETCH_RECEIVERS = r"(?:self|Self|sketch|\$0)"


def _sketch_name_pattern(name: str) -> re.Pattern:
    return re.compile(
        rf"(?P<declaration>\b(?:func|let|var|case|for)\s+)?"
        # 前が `.` や識別子の文字なら、受け手つき (別の型の口)・列挙子・別の名前。**スケッチを指す
        # 受け手だけは許す** (`self.`・`init` の中で使う同名の型の口の `Self.`・参照スケッチが `Sketch` を引数に取る閉包の `sketch.`・`$0.`)
        rf"(?<![\w.])(?:{SKETCH_RECEIVERS}\.)?(?P<name>{re.escape(name)})(?![\w])"
        rf"(?P<after>\s*[({{]|:(?!:))?"
    )


def _sketch_member_uses(code: str, name: str, kind: str, closure_last: bool) -> bool:
    """参照スケッチの `code` が、メンバ `name` を使っているか。`kind` は呼び出しの数え方。

    - `callback`: 作者が書く口 (プロトコルの要件と既定の実装)。宣言 (`func`・`var`・`let` の
      `name`、`init` は `init(`) で書かれたとき
    - `function`: 呼び出しの形 `name(`、最後の引数が閉包の口だけは末尾の閉包 `name {` も
    - `property`: 宣言の左辺 (`let/var/for/case name`)・引数のラベル (`name:`) 以外の出方
    """
    for match in _sketch_name_pattern(name).finditer(code):
        declaration = (match.group("declaration") or "").strip()
        after = (match.group("after") or "").strip()
        if kind == "callback":
            if declaration in ("func", "var", "let") or (name == "init" and after == "("):
                return True
        elif declaration:
            continue
        elif kind == "function":
            if after == "(" or (after == "{" and closure_last):
                return True
        elif after != ":":
            return True
    return False


def check_sketch_coverage(
    symbols: list[dict], sources: str | list[str], unshown: dict[str, str] = UNSHOWN,
    requirements: frozenset[str] | set[str] = frozenset(),
) -> list[str]:
    """`Sketch` の公開メンバが、参照スケッチのどこかで呼ばれているか (#1358)。

    機能を足す PR は検査と説明文の例までは揃えるが、参照スケッチへ足すことを求める
    ものが無く、100 件を超える空白が溜まった (#1350)。空白は不具合も隠す — スケッチから
    呼べる場所の無い口が、スケッチへ足すまで誰にも見つからなかった (#1367)。

    見るのは基底名 (引数部を落とした名前) の字面で、列挙の case までは見ない。コメントと
    文字列の中身は空けてから照合する (`check-runtime-math.py` と同じ前処理)。文字列補間
    `"\\(…)"` の中はコードなので数える。

    **口の種類ごとに、数える出方を変える** (#3026)。名前の字面だけで見ると、同じ綴りの局所変数
    (`let phase = …`) で通ってしまい、どのスケッチも呼ばない `phase(period:)` が検査を抜けた。

    - **関数のメンバ** (引数部を持つもの) は、呼び出しの形 `phase(` で書かれたときだけ数える。
      最後の引数が閉包の口 (`createShape { … }`) だけは、末尾の閉包 `name {` も数える —
      それ以外の口は `if phase {` を呼び出しと読まない。シンボルグラフの宣言から決める。
      前が `.` の呼び出し (`canvas.requestModel(`) は別の型の口なので数えない。数える受け手は
      スケッチを指すもの (`self.`・`Self.`・`sketch.`・`$0.`) だけである。`Self.loadImage(…)` は `init` の
      中から呼ぶ同名の型の口で (#4292)、読者に示す書き方なので数える。参照スケッチは `Sketch` を引数に
      取る閉包を並べる作りがあり、`$0.ellipsoid(…)` は `Sketch` の口の呼び出しである
    - **作者が書く口** (プロトコルの要件とその既定の実装。`setup`・`draw`・`mouse*`・`settings`・
      `init` など) は、スケッチが呼ぶものではなく書くものなので、宣言で数える。表は持たず、
      シンボルグラフの関係 (`requirements`) から決める
    - **性質** (`time`・`width` のように括弧を持たないもの) は、宣言の左辺 (`let time = …`) と
      引数のラベル (`time:`) 以外の出方を数える。同じ基底名に性質もあるときも性質として数える

    **スケッチが自前に宣言した同名の関数は数えない** (#4052)。`sources` は 1 スケッチ (ファイル)
    ごとの文字列の並びで、あるファイルが `func numbers(` を宣言していれば、そのファイルの
    `numbers(` は自前の関数の呼び出しで、`Sketch.numbers(_:)` の呼び出しではない
    (`PartsAndFormats` の補助関数の呼び出しで、どのスケッチも呼ばない API が通っていた)。
    関数のメンバにだけ効く。宣言の有無はファイル単位で見るので、別のファイルが API を
    呼んでいれば数える。**代償**: 同じファイルが自前の関数と API を同じ名前で両方呼ぶと、
    API の呼び出しまでは数えられない。数えたいなら API を呼ぶスケッチを別に置く (宣言した型の中
    だけを外す読みは、型の波括弧の対応まで読むことになるので採らなかった)。

    **残る近似** (#4052。誤りは「呼ばれていない」と名指しする向きで、見逃す向きではない):
    (i) ファイル単位で外すので、入れ子の型の中だけの自前の関数でも、そのファイルの素の呼び出しは
    全部数えない。(ii) 別のファイルの最上位の `func` は見ない (いまの最上位の func は
    `main.swift` の `exitReporting` だけ)。(iii) 性質の口には効かない (スケッチの func 名と
    `Sketch` の公開の性質の名前の重なりは 0 件)。(iv) 宣言の読みはバッククォートの名前
    (``func `numbers`(``) も受けるが、呼び出しの側は `` `numbers`( `` を読まない。

    **数えないもの (代償)**: 関数を値として渡す形 (`values.map(phase)`) は呼び出しの形ではない
    ので数えない。示したいなら `phase(period: …)` と呼ぶ。多重定義は基底名に畳むので、片方の
    引数の形だけが呼ばれていても通る ([#3035](https://github.com/mokume-metal/mokume/issues/3035))。
    根は字句の照合である — コンパイラが解いた参照 (index store) で引けば、局所変数・受け手・
    宣言を取り違えない。残した道として #3026 に書いた。
    """
    files = [sources] if isinstance(sources, str) else list(sources)
    codes = [blank_comments(source, strings=True) for source in files]
    # ファイルごとに、自前に宣言した関数の名前 (`func name`。型の中の static・private も含む)
    declared = [set(re.findall(r"\bfunc\s+`?(\w+)", code)) for code in codes]
    # 基底名 → (口の種類, 最後の引数が閉包の宣言があるか)
    flags: dict[str, dict[str, bool]] = {}
    for member in symbols:
        if layer(member) != ENTRY_TYPE:
            continue
        base = title(member).split("(")[0]
        seen = flags.setdefault(base, {"required": False, "property": False, "closure": False})
        seen["required"] |= member["identifier"]["precise"] in requirements
        seen["property"] |= "(" not in title(member)
        seen["closure"] |= _ends_with_closure(member)
    members = {
        base: (
            "callback" if seen["required"] else "property" if seen["property"] else "function",
            seen["closure"])
        for base, seen in flags.items()
    }
    problems = []
    for base in sorted(members.keys() - unshown.keys()):
        kind, closure_last = members[base]
        if any(
            _sketch_member_uses(code, base, kind, closure_last)
            for code, own in zip(codes, declared)
            # 自前の同名の関数を持つファイルの呼び出しは、関数のメンバの呼び出しに数えない (#4052)
            if not (kind == "function" and base in own)
        ):
            continue
        problems.append(
            f"{ENTRY_TYPE}.{base} が参照スケッチ (Sketches/) から呼ばれていない。"
            "絵か操作で示せるなら参照スケッチから呼ぶ。示せないなら、その理由を添えて "
            "scripts/api-surface.py の UNSHOWN に載せる (#1358)"
        )
    return problems


def _ends_with_closure(symbol: dict) -> bool:
    """最後の引数の型が閉包か (末尾の閉包で呼べるか)。型の綴りに `->` を含むかで見る。"""
    parameters = (symbol.get("functionSignature") or {}).get("parameters", [])
    if not parameters:
        return False
    spelling = "".join(
        fragment.get("spelling", "") for fragment in parameters[-1].get("declarationFragments", []))
    return "->" in spelling.split(":", 1)[-1]


# 公開の口が何の仕事をするかの種類 (#1670)。**寿命の約束 (ADR-0021 決定 4) は種類ごとに
# 決まっている**ので、口を足したらまず種類を決める。
#
# | 種類 | 何か | フレームの外で呼ぶと |
# | --- | --- | --- |
# | 描き方 | どう描くかの状態 (塗り・線・読み方・文字・貼る絵・種…) | 効く。フレームを越えて残る |
# | シーンの記述 | 何を描くかの状態 (視点・投影・光・材質・変換・影・周囲・効果・切り抜き) | 警告して無視する |
# | 図形 | 絵を置く (頂点を並べて形を置く口も含む) | 持ち越しを約束する区間でだけ置ける (#1603 の決定。R3 の根が扱う) |
# | 読み取り | 値を返すだけで、絵もフレームの状態も変えない | 読める |
# | 資源 | 作る・読み込む (返したものは寿命を持たない) | 作れる |
# | 組み立て | スケッチとフレームの組み立て (入口・進行・作者が書くコールバック・書き出し・観測) | 口ごとに決まる |
#
# **シーンの記述は、フレームの外で呼ぶと注意が出るかを口ごとに回す検査に名前が要る**
# (`check_port_kinds`)。守りは口ごとの `guard admits(…)` で、書き落とした口が黙る —
# 変換 (#941)・切り抜き (#1505)・効果 (#1605)・`noLights()` (#1670) を 1 件ずつ見つけてきた。
#
# 分類の正典は Documentation/mokume.docc/mokume.md の「状態の寿命」と ADR-0021 決定 4 の表。
# **表だけでは決まらない口は、理由を組で書く** (FOREIGN_ALLOWLIST・UNSHOWN と同じ作法)。
# 鍵は基底名 (引数部を落とした名前) で、`Sketch` と `Canvas` の同名の口は同じ行を引く。
DRAWING_STYLE = "描き方"
SCENE = "シーンの記述"
FIGURE = "図形"
READING = "読み取り"
RESOURCE = "資源"
ASSEMBLY = "組み立て"
PORT_KIND_NAMES = (DRAWING_STYLE, SCENE, FIGURE, READING, RESOURCE, ASSEMBLY)

PORT_KINDS: dict[str, str | tuple[str, str]] = {
    # 描き方 — 表の「塗り・線の色と太さ・端と折れ目の形・混ぜ方・座標の読み方・文字の設定・
    # 絵に掛ける色・貼る絵・断片・断片が読む数の並び・揺らぎの種と細かさ・露出」
    "fill": DRAWING_STYLE,
    "noFill": DRAWING_STYLE,
    "stroke": DRAWING_STYLE,
    "noStroke": DRAWING_STYLE,
    "strokeWeight": DRAWING_STYLE,
    "strokeCap": DRAWING_STYLE,
    "strokeJoin": DRAWING_STYLE,
    "strokeDash": DRAWING_STYLE,
    "noStrokeDash": DRAWING_STYLE,
    "blendMode": DRAWING_STYLE,
    "rectMode": DRAWING_STYLE,
    "ellipseMode": DRAWING_STYLE,
    "imageMode": DRAWING_STYLE,
    "textFont": DRAWING_STYLE,
    "noTextFont": DRAWING_STYLE,
    "textSize": DRAWING_STYLE,
    "textAlign": DRAWING_STYLE,
    "textLeading": DRAWING_STYLE,
    "textStyle": DRAWING_STYLE,
    "textWeight": DRAWING_STYLE,
    "textWrap": DRAWING_STYLE,
    "tint": DRAWING_STYLE,
    "noTint": DRAWING_STYLE,
    "texture": DRAWING_STYLE,
    "noTexture": DRAWING_STYLE,
    "textureMode": DRAWING_STYLE,
    "textureWrap": DRAWING_STYLE,
    "shader": DRAWING_STYLE,
    "resetShader": DRAWING_STYLE,
    "numbers": DRAWING_STYLE,
    "resetNumbers": DRAWING_STYLE,
    "noiseSeed": DRAWING_STYLE,
    "noiseDetail": DRAWING_STYLE,
    "exposure": DRAWING_STYLE,
    "toneMapping": (DRAWING_STYLE, "表には露出だけがある。同じ画面の明るさの段 (Brightness) の設定で、画面が持ち越す"),
    "curveDetail": (DRAWING_STYLE, "表に無い。曲線の頂点の細かさで、線の太さと同じくスタイルとして持ち越す"),
    "curveTightness": (DRAWING_STYLE, "curveDetail と同じ理由"),
    "randomSeed": (DRAWING_STYLE, "表の「揺らぎの種」と同じく、乱数の流れの種で持ち越す"),
    "randomSource": (DRAWING_STYLE, "randomSeed と同じ列を値として出し入れする。代入は種を書くのと同じで持ち越す"),
    "orbit": (DRAWING_STYLE, "視点を操る道具の状態で、フレームを越えて持ち越す (setup() で書く例がある)。視点そのものを書くのは orbitControl"),
    # シーンの記述 — 表の「視点・投影・光・材質・変換・影・周囲の光・効果・切り抜き」
    "camera": SCENE,
    "setCamera": SCENE,
    "perspective": SCENE,
    "ortho": SCENE,
    "frustum": SCENE,
    "orbitControl": (SCENE, "Sketch にだけある口。中で視点 (camera) を書く"),
    "debugMode": (SCENE, "表に無い。目印の格子と軸を毎フレーム書く (ADR-0021 決定 4・#2462)。Sketch にだけある口"),
    "noDebugMode": (SCENE, "debugMode と同じ理由"),
    "ambientLight": SCENE,
    "directionalLight": SCENE,
    "pointLight": SCENE,
    "spotLight": SCENE,
    "lights": SCENE,
    "noLights": (SCENE, "光を取り除く口。フレームの外には取り除く光が無いが、書いたことは知らせる (noClip の #970 と同じ)"),
    "ambient": SCENE,
    "emissive": SCENE,
    "metalness": SCENE,
    "shininess": SCENE,
    "translate": SCENE,
    "rotate": SCENE,
    "rotateX": SCENE,
    "rotateY": SCENE,
    "rotateZ": SCENE,
    "scale": SCENE,
    "shearX": SCENE,
    "shearY": SCENE,
    "applyMatrix": SCENE,
    "resetMatrix": SCENE,
    "pushMatrix": SCENE,
    "popMatrix": SCENE,
    "pushStyle": (SCENE, "描き方を積むが、積んだ履歴はフレームに属する (ADR-0021 決定 4 の 2026-09-06 の追補・#925)"),
    "popStyle": (SCENE, "pushStyle と同じ理由"),
    "push": (SCENE, "変換とスタイルの両方を積む (pushMatrix と pushStyle)"),
    "pop": (SCENE, "push と同じ理由"),
    "shadows": SCENE,
    "shadowRange": SCENE,
    "shadowDetail": SCENE,
    "shadowBias": SCENE,
    "castShadow": SCENE,
    "receiveShadow": SCENE,
    "surroundings": SCENE,
    "effects": SCENE,
    "filter": (FIGURE, "呼んだ時点の絵へ掛け、掛けた絵は次のフレームへ持ち越す。寿命は置いたもの (set と同じ) の側で、持ち越しを約束する区間でも掛かる (#2455)"),
    "clip": SCENE,
    "noClip": SCENE,
    "particles": (SCENE, "表に無い。フレームの中でだけ扱い、外では注意して無視する (Canvas.isShaping の説明が挙げる「粒」)。1 フレーム進めるので、置くだけの図形とは寿命が違う"),
    "force": (SCENE, "particles と同じ理由"),
    "emit": (SCENE, "particles と同じ理由。Sketch にだけある口"),
    "compute": (SCENE, "表に無い。描く前の段としてフレームの中でだけ走り、外では注意して無視する (ADR-0023 決定 3・Canvas.isShaping の説明が挙げる「計算」)"),
    # 図形
    "arc": FIGURE,
    "background": FIGURE,
    "box": FIGURE,
    "circle": FIGURE,
    "cone": FIGURE,
    "cylinder": FIGURE,
    "ellipse": FIGURE,
    "ellipsoid": FIGURE,
    "image": FIGURE,
    "line": FIGURE,
    "model": FIGURE,
    "plane": FIGURE,
    "point": FIGURE,
    "quad": FIGURE,
    "rect": FIGURE,
    "shape": FIGURE,
    "sphere": FIGURE,
    "square": FIGURE,
    "text": FIGURE,
    "shapedText": FIGURE,
    "torus": FIGURE,
    "triangle": FIGURE,
    "set": (FIGURE, "画素の書き込み。#1603 の決定 (2b) で「置くこと」に含む"),
    "beginShape": FIGURE,
    "endShape": FIGURE,
    "beginContour": FIGURE,
    "endContour": FIGURE,
    "vertex": FIGURE,
    "bezier": FIGURE,
    "curve": FIGURE,
    "bezierVertex": FIGURE,
    "quadraticVertex": FIGURE,
    "curveVertex": FIGURE,
    "normal": FIGURE,
    "index": FIGURE,
    # 読み取り
    "width": READING,
    "height": READING,
    "pixelWidth": READING,
    "pixelHeight": READING,
    "frameCount": READING,
    "time": READING,
    "phase": (READING, "時計の秒から周期の位相を取って返す。time を巡らせた値で、値を返すだけ"),
    "authorTime": (READING, "time を観測の枚でも作者の時計の秒で返す。入り口・部品が状態を進めるのに読む (ADR-0045 決定 9)"),
    "deltaTime": READING,
    "clock": (READING, "時刻の出どころを値で返す。外の時間で動くもの (音声ファイルの再生) を作る側が読む"),
    "isReplaying": (READING, "記録を再生している実行かを値で返す。入力ソースを作る側が、実物のポートやデバイスを開く前に読む (#3572)"),
    "mouseX": READING,
    "mouseY": READING,
    "pmouseX": READING,
    "pmouseY": READING,
    "dragX": READING,
    "dragY": READING,
    "movedX": READING,
    "movedY": READING,
    "scrollX": READING,
    "scrollY": READING,
    "pinch": READING,
    "mouseButton": READING,
    "isMousePressed": READING,
    "key": READING,
    "keyCode": READING,
    "keyboard": READING,
    "focused": (READING, "ウィンドウが前にあるかを返す。値を返すだけ (状態は入力の出来事 focusChanged が動かす・#3709)"),
    "get": READING,
    "loadPixels": READING,
    "pixels": (READING, "画素のビューを返す。ビューからの書き込みは set と同じく #1603 の R3 が扱う"),
    "read": READING,
    "noise": READING,
    "random": (READING, "値を返す。種は randomSeed が持つ"),
    "randomGaussian": (READING, "random と同じ列から値を返す"),
    "shuffle": (READING, "並べ替えた新しい配列を返す (渡した配列は変えない)。random と同じ列から引く"),
    "screenX": READING,
    "screenY": READING,
    "screenZ": READING,
    "spacePosition": READING,
    "currentCamera": READING,
    "curvePoint": (READING, "曲線の上の点を値で返す。描画先の curveTightness を読む"),
    "curveTangent": (READING, "curvePoint と同じく、描画先の curveTightness を読んで傾きを返す"),
    "textWidth": READING,
    "shapedTextWidth": READING,
    "textAscent": READING,
    "textDescent": READING,
    "textOutline": (READING, "文字の輪郭を値で返す。置くのは作者"),
    "textBounds": (READING, "墨の範囲を値で返す。置くのは作者"),
    "shapedTextBounds": (READING, "組版した墨の範囲を値で返す。置くのは作者"),
    "usesFrameHistory": READING,
    "defaultSolidDetail": READING,
    "output": (READING, "描き先 (RenderTarget) を返す。作るのは面の組み立て"),
    "captureDevices": (READING, "繋がっているカメラの一覧を値で返す"),
    "audioInputDevices": (READING, "繋がっている音の入力の機材の一覧を値で返す"),
    "soundTime": (READING, "音の時計の秒を値で返す。予約 (`at:`) を置くのは作者"),
    "displays": (READING, "繋がっているディスプレイの一覧を値で返す"),
    "fontNames": (READING, "この環境で引ける書体の名前の一覧を値で返す。いまの描き方には触れない"),
    "serialPorts": (READING, "繋がっているシリアルポートの一覧を値で返す"),
    "assetURL": (READING, "資材の在処を値で返す。読むのは作者"),
    # 資源
    "createGraphics": RESOURCE,
    "createImage": RESOURCE,
    "createCapture": RESOURCE,
    "createAudioIn": RESOURCE,
    "loadSound": RESOURCE,
    "requestSound": RESOURCE,
    "createSinOsc": RESOURCE,
    "createSqrOsc": RESOURCE,
    "createTriOsc": RESOURCE,
    "createSawOsc": RESOURCE,
    "createWhiteNoise": RESOURCE,
    "createPinkNoise": RESOURCE,
    "createBrownNoise": RESOURCE,
    "createEnv": RESOURCE,
    "createLowPass": RESOURCE,
    "createHighPass": RESOURCE,
    "createBandPass": RESOURCE,
    "createReverb": RESOURCE,
    "createDelay": RESOURCE,
    "createVideo": RESOURCE,
    "createOSC": RESOURCE,
    "createUDP": RESOURCE,
    "createTCPServer": RESOURCE,
    "createWebSocketServer": RESOURCE,
    "createTCPClient": RESOURCE,
    "createWebSocketClient": RESOURCE,
    "createSerial": RESOURCE,
    "createGamepad": RESOURCE,
    "createMIDI": RESOURCE,
    "createHandPose": RESOURCE,
    "midiDevices": (READING, "繋がっている MIDI 機材の一覧を値で返す"),
    "createMIDIOutput": RESOURCE,
    "midiOutputs": (READING, "繋がっている MIDI の出力先の一覧を値で返す"),
    "gamepads": (RESOURCE, "繋がったパッドごとに入り口を作って走っているスケッチへ足し、一覧で返す"),
    "createShape": RESOURCE,
    "createPath": RESOURCE,
    "loadImage": RESOURCE,
    "loadFont": RESOURCE,
    "requestImage": RESOURCE,
    "loadModel": RESOURCE,
    "requestModel": RESOURCE,
    "loadStrings": (RESOURCE, "ファイルか URL を読んで値を返す。描き場所には触れない"),
    "requestStrings": (RESOURCE, "loadStrings と同じ理由"),
    "loadBytes": (RESOURCE, "loadStrings と同じ理由"),
    "requestBytes": (RESOURCE, "loadStrings と同じ理由"),
    "loadTable": (RESOURCE, "loadStrings と同じ理由"),
    "requestTable": (RESOURCE, "loadStrings と同じ理由"),
    "loadJSONObject": (RESOURCE, "loadStrings と同じ理由"),
    "requestJSONObject": (RESOURCE, "loadJSONObject と同じ理由"),
    "loadXML": (RESOURCE, "loadJSONObject と同じ理由"),
    "requestXML": (RESOURCE, "loadJSONObject と同じ理由"),
    "loadJSONArray": (RESOURCE, "loadJSONObject と同じ理由"),
    "requestJSONArray": (RESOURCE, "loadJSONObject と同じ理由"),
    "parseJSONObject": (READING, "文字から値を作って返す。ファイルにも描き場所にも触れない"),
    "parseJSONArray": (READING, "parseJSONObject と同じ理由"),
    "parseXML": (READING, "parseJSONObject と同じ理由"),
    "loadShape": RESOURCE,
    "requestShape": RESOURCE,
    "loadShader": RESOURCE,
    "createShader": RESOURCE,
    "makeShader": RESOURCE,
    "loadEffect": RESOURCE,
    "makeEffect": RESOURCE,
    "loadComputation": RESOURCE,
    "makeComputation": RESOURCE,
    "makeNumbers": RESOURCE,
    "makeParticles": RESOURCE,
    # 組み立て
    "init": ASSEMBLY,
    "main": ASSEMBLY,
    "settings": ASSEMBLY,
    "plugins": ASSEMBLY,
    "params": ASSEMBLY,
    "canvas": (ASSEMBLY, "Sketch から下の層 (Canvas) へ降りる口"),
    "setup": ASSEMBLY,
    "draw": ASSEMBLY,
    "loop": ASSEMBLY,
    "noLoop": ASSEMBLY,
    "redraw": ASSEMBLY,
    "pauseTime": (ASSEMBLY, "noLoop と同じく進行を操る。止めるのが描画ではなく時刻である"),
    "playTime": (ASSEMBLY, "pauseTime と同じ理由"),
    "jumpTime": (ASSEMBLY, "pauseTime と同じ理由"),
    "beginDraw": ASSEMBLY,
    "endDraw": ASSEMBLY,
    "keyPressed": ASSEMBLY,
    "keyReleased": ASSEMBLY,
    "keyTyped": ASSEMBLY,
    "mousePressed": ASSEMBLY,
    "mouseReleased": ASSEMBLY,
    "mouseClicked": ASSEMBLY,
    "mouseMoved": ASSEMBLY,
    "mouseDragged": ASSEMBLY,
    "mouseWheel": ASSEMBLY,
    "fileDropped": ASSEMBLY,
    "selectInput": (ASSEMBLY, "ウィンドウへファイルを選ばせるダイアログを頼み、結果を待つ。絵にもフレームの状態にも触れない (結果は入力の出来事として届く・#3062)"),
    "selectOutput": (ASSEMBLY, "selectInput と同じ理由 (保存先を選ばせる・#3707)"),
    "selectFolder": (ASSEMBLY, "selectInput と同じ理由 (フォルダを選ばせる・#3707)"),
    "requestPointerLock": (ASSEMBLY, "ウィンドウへカーソルを捕まえるよう頼む。絵にもフレームの状態にも触れず、ウィンドウの無い実行では何もしない (#1144)"),
    "exitPointerLock": (ASSEMBLY, "requestPointerLock と同じ理由 (頼みを取り下げる)"),
    "noCursor": (ASSEMBLY, "ウィンドウへ矢印のカーソルを隠すよう頼む。絵にもフレームの状態にも触れず、ウィンドウの無い実行では何もしない (#2439)"),
    "cursor": (ASSEMBLY, "noCursor と同じ理由 (頼みを取り下げる)"),
    "windowTitle": (ASSEMBLY, "ウィンドウへ題名を変えるよう頼む。絵にもフレームの状態にも触れず、ウィンドウの無い実行では何もしない (#3709)"),
    "save": (ASSEMBLY, "フレームの絵を外へ書き出す"),
    "saveTable": (ASSEMBLY, "表を外へ書き出す。絵にもフレームの状態にも触れない"),
    "saveStrings": (ASSEMBLY, "文字列を外へ書き出す。絵にもフレームの状態にも触れない"),
    "saveBytes": (ASSEMBLY, "saveStrings と同じ理由"),
    "saveJSONObject": (ASSEMBLY, "JSON のオブジェクトを外へ書き出す。絵にもフレームの状態にも触れない"),
    "saveJSONArray": (ASSEMBLY, "saveJSONObject と同じ理由 (最上位が配列の JSON)"),
    "beginRecord": (ASSEMBLY, "save と同じ理由"),
    "attach": (ASSEMBLY, "走っているスケッチの差込口の並びを組み替える (plugins の実行中版)"),
    "detach": (ASSEMBLY, "attach と同じ理由"),
    "endRecord": (ASSEMBLY, "save と同じ理由"),
    "expose": (ASSEMBLY, "観測へ値を出す。絵にもフレームの状態にも触れない"),
    "measure": (ASSEMBLY, "expose と同じ理由 (かかった時間を出す)"),
}

# 「シーンの記述」の口を、口ごとにフレームの外で呼ぶ検査。**名前がここに字面で現れること**を
# `check_port_kinds` が求める
SCENE_TEST = (
    pathlib.Path(__file__).resolve().parents[1]
    / "Tests"
    / "MokumeCoreTests"
    / "SceneOutsideFrameTests.swift"
)


# 「図形」の口を、口ごとに SVG の書き出しへ向けて呼ぶ検査 (#3139)。**名前がここに字面で現れること**を
# `check_vector_ports` が求める
VECTOR_TEST = (
    pathlib.Path(__file__).resolve().parents[1]
    / "Tests"
    / "MokumeCoreTests"
    / "VectorFigurePortsTests.swift"
)

# SVG の書き出しの検査から外す「図形」の口と、その理由 (#3139)。**理由なしには外せない** — 外した口は、
# 呼んでも控えも名乗りも起きないことを許すことになる。
VECTOR_EXEMPT: dict[str, str] = {
    "background": (
        "画面全体の塗りで、図形を置く 3 つの口 (基本図形・頂点の形・周) のどれも通らない。"
        "SVG には書かず、警告もしない (SVG を開く道具の地の色になる)。メンテナの決定 (2026-10-23)・完了条件 15"
    ),
}


# 「図形」の種類ではないが、図形や画素を置く口 (#3139)。**`check_vector_ports` が「図形」の口と同じに見る。**
# `PORT_KINDS` の種類は 1 つの口に 1 つしか付けられないので、別の種類の口が図形を置くことは
# ここで名指す。口の呼び出しは関数でなく値の使い方 (`canvas.pixels.fill(…)`) でもよい。
VECTOR_ALSO: dict[str, str] = {
    "pixels": (
        "「読み取り」の口だが、返すビュー (Pixels) への書き込み (添字・fill・update) は画素を置くことに含まれる (#1603)。"
        "ビューから書いても、set と同じく SVG に書けないものとして名乗る"
    ),
}


def port_kind(entry: str | tuple[str, str]) -> str:
    """表の 1 行から種類を取る。理由つきの行は (種類, 理由) の組で書く。"""
    return entry[0] if isinstance(entry, tuple) else entry


def check_port_kinds(
    symbols: list[dict], scene_test: str, kinds: dict[str, str | tuple[str, str]] = PORT_KINDS
) -> list[str]:
    """`Sketch` と `Canvas` の公開の口が種類の表に載り、シーンの記述は検査に名前があるか (#1670)。

    口ごとの `guard` で守る形は、書き落とした口が黙る。黙った口は 1 件ずつ見つかってきた
    (#941・#1505・#1605)。**範囲 (シーンの記述の口すべて) を回す検査**を置き、口を足したら
    種類を決めることと、シーンの記述ならその検査へ行を足すことを、ここが求める。

    照合は字面で、コメントは落としてから見る。`check_sketch_coverage` より狭く、**呼び出しの形
    (`$0.` / `canvas.` / `sketch.` に続く `名前(`) だけを数える** — 名前がどこかに出れば
    よい形では、断片の文字列の `values.scale`・列挙子の `.camera`・読んだ値の `style.clip` が
    行の代わりに数えられ、行を消しても緑のままだった (#1670 の反証)。

    **多重定義の数だけ呼び出しを求める。** 鍵は基底名なので、名前が 1 度出れば足りる形では、
    守りを書き落とした多重定義を足しても既存の行が名前を満たす (#1670 の反証)。数える
    多重定義は `Canvas` の側で (`Sketch` の口は転送なので同じ数になる)、`Canvas` に無い口
    だけ `Sketch` の側で数える。どの呼び出しがどの多重定義かまでは字面では見分けられない
    ので、見るのは数だけである。

    表に残った古い名前と、種類の綴り違いも上げる — どちらも黙って範囲を狭める。
    """
    code = re.sub(r"/\*.*?\*/", "", scene_test, flags=re.DOTALL)
    code = re.sub(r"//[^\n]*", "", code)
    overloads: dict[str, dict[str, int]] = {}
    for symbol in symbols:
        if layer(symbol) in {ENTRY_TYPE, LOWER_TYPE}:
            counts = overloads.setdefault(title(symbol).split("(")[0], {})
            counts[layer(symbol)] = counts.get(layer(symbol), 0) + 1
    bases = set(overloads)
    problems = []
    for base in sorted(bases - kinds.keys()):
        problems.append(
            f"{base} が公開の口の種類の表に無い。scripts/api-surface.py の PORT_KINDS に種類 "
            f"({' / '.join(PORT_KIND_NAMES)}) を決めて載せる。表だけでは決まらないなら理由を添える (#1670)"
        )
    for base in sorted(kinds.keys() - bases):
        problems.append(
            f"{base} は PORT_KINDS に載っているが、{ENTRY_TYPE} にも {LOWER_TYPE} にも公開の口が無い。"
            "表から外す (#1670)"
        )
    for base, entry in sorted(kinds.items()):
        kind = port_kind(entry)
        if kind not in PORT_KIND_NAMES:
            problems.append(f"{base} の種類「{kind}」は PORT_KIND_NAMES に無い (#1670)")
            continue
        if kind != SCENE or base not in bases:
            continue
        wanted = overloads[base].get(LOWER_TYPE) or overloads[base][ENTRY_TYPE]
        calls = len(re.findall(
            rf"(?<![A-Za-z0-9_])(?:\$0|canvas|sketch)\.{re.escape(base)}\s*\(", code))
        if calls >= wanted:
            continue
        problems.append(
            f"{base} はシーンの記述なのに、フレームの外で呼ぶと注意が出るかを見る検査 "
            f"({SCENE_TEST.name}) の呼び出しが {calls} 本で、多重定義 {wanted} 本に足りない。"
            "口ごとの表に行を足す (ADR-0021 決定 4・#1670)"
        )
    return problems


def check_vector_ports(
    symbols: list[dict],
    vector_test: str,
    kinds: dict[str, str | tuple[str, str]] = PORT_KINDS,
    exempt: dict[str, str] = VECTOR_EXEMPT,
    also: dict[str, str] = VECTOR_ALSO,
) -> list[str]:
    """「図形」の公開の口が、SVG の書き出しの検査で呼ばれているか (#3139)。

    `save("x.svg")` は、図形を置く口の内側で控える。**置く口を足した日に控えを足し忘れると、その図形だけ
    が黙って書かれない** (ADR-0023 の改訂 (2026-10-23))。控えるか、名指しで落とす(`noteVectorDrop`)かの
    どちらかを口ごとに選び、選んだ結果を検査が見る。口の列挙の元は `PORT_KINDS` の「図形」の行で、
    口を足すと `check_port_kinds` が分類を求めるので、図形の口は足した時点でここへ来る。

    照合の作法は `check_port_kinds` と同じ — コメントを落とし、呼び出しの形 (`$0.` / `canvas.` /
    `sketch.` に続く `名前(`) だけを数え、**多重定義の数だけ呼び出しを求める**。外す口は理由つきで
    `VECTOR_EXEMPT` に書き、表に残った古い名前も上げる。

    **「図形」でない種類の口が図形や画素を置くとき** (`pixels` のビューへの書き込み) は、`VECTOR_ALSO` へ理由つきで
    載せる。種類は 1 つの口に 1 つしか付けられず、種類で絞ると、別の種類の口は黙って見られなくなる (#3139 の反証)。
    """
    code = re.sub(r"/\*.*?\*/", "", vector_test, flags=re.DOTALL)
    code = re.sub(r"//[^\n]*", "", code)
    overloads: dict[str, dict[str, int]] = {}
    for symbol in symbols:
        if layer(symbol) in {ENTRY_TYPE, LOWER_TYPE}:
            counts = overloads.setdefault(title(symbol).split("(")[0], {})
            counts[layer(symbol)] = counts.get(layer(symbol), 0) + 1
    problems = []
    for base, reason in sorted(exempt.items()):
        if not reason.strip():
            problems.append(f"{base} は VECTOR_EXEMPT に理由なしで載っている (#3139)")
        if base not in kinds or port_kind(kinds[base]) != FIGURE:
            problems.append(
                f"{base} は VECTOR_EXEMPT に載っているが、PORT_KINDS の「{FIGURE}」の口ではない。表から外す (#3139)"
            )
    for base, reason in sorted(also.items()):
        if not reason.strip():
            problems.append(f"{base} は VECTOR_ALSO に理由なしで載っている (#3139)")
        if base not in overloads:
            problems.append(
                f"{base} は VECTOR_ALSO に載っているが、{ENTRY_TYPE} にも {LOWER_TYPE} にも公開の口が無い。表から外す (#3139)"
            )
    for base, entry in sorted(kinds.items()):
        listed_also = base in also
        if (port_kind(entry) != FIGURE and not listed_also) or base in exempt or base not in overloads:
            continue
        wanted = overloads[base].get(LOWER_TYPE) or overloads[base][ENTRY_TYPE]
        # 「図形」の口は呼び出しの形 (`名前(`)。別の種類の口 (`VECTOR_ALSO`) は値の使い方でもよい
        use = r"\b" if listed_also else r"\s*\("
        calls = len(re.findall(
            rf"(?<![A-Za-z0-9_])(?:\$0|canvas|sketch)\.{re.escape(base)}{use}", code))
        if calls >= wanted:
            continue
        problems.append(
            f"{base} は図形や画素を置く口なのに、SVG の書き出しの検査 ({VECTOR_TEST.name}) の呼び出しが {calls} 本で、"
            f"多重定義 {wanted} 本に足りない。控えるか名指しで落とすかを選び、検査に行を足す。"
            "書き出さない口なら VECTOR_EXEMPT へ理由つきで (ADR-0023 の改訂 (2026-10-23)・#3139)"
        )
    return problems


# 型の本体の直下に置いた格納型の `settings` (`static var settings = …`・`static var settings: T = …`・`let`)。
# 計算型 (`static var settings: SketchSettings { … }`) は `=` を持たない。`static` の無い形 (以前の書き方) も数える。
# 前置きの属性 (`@MainActor`) と括弧を持つ修飾子 (`nonisolated(unsafe)`・`private(set)`) を跨いで見る
STORED_SETTINGS = re.compile(
    r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|package|internal|private|fileprivate|static|final|nonisolated|lazy)(?:\([^)]*\))?\s+)*"
    r"(?:var|let)\s+settings\s*(?::\s*[\w.]+\s*)?=")
# 型の本体を開く行。**その行の最初の `{` だけ**を型の本体と数える
TYPE_OPENING = re.compile(r"\b(?:class|struct|enum|actor|extension)\b")
# 説明文の囲み。文脈の印 (`<!-- example: 文脈 … -->`) は囲みの外にあるので数えない
SWIFT_FENCE = re.compile(r"```swift\n(.*?)```", re.DOTALL)


def stored_settings(code: str) -> list[int]:
    """型の本体の直下に置いた格納型の `settings` の行番号 (1 起点)。

    `static` の有無は問わない (設定は型に書く `static var settings`・#4182)。
    計算型の本体の中の局所変数 (`var settings = SketchSettings.fullScreen(2)` に代入して返す
    形・`SketchSettings.fullScreen` の説明文の例) は型の直下ではないので数えない。波括弧は
    文字列の中のもの (断片の原文) も数えるが、対で閉じるので深さは戻る。
    """
    depth: list[bool] = []  # 開いている波括弧が型の本体か
    found = []
    for number, line in enumerate(code.split("\n"), 1):
        line = re.sub(r"//.*", "", line)
        if depth and depth[-1] and STORED_SETTINGS.match(line):
            found.append(number)
        opens_type = bool(TYPE_OPENING.search(line))
        for character in line:
            if character == "{":
                depth.append(opens_type)
                opens_type = False
            elif character == "}" and depth:
                depth.pop()
    return found


def check_settings_form(symbols: list[dict], sketches: pathlib.Path) -> list[str]:
    """手本の `settings` が、雛形と同じ計算型か (#2256)。

    見るのは参照スケッチ (`Sketches/`) と、公開の説明文の中の囲み (面に出る例)。
    `SketchSettings.frameRate` の説明文は、格納型を「`draw()` の中で代入でき、読み返すと
    代入した値が返るので、変えられたように見えてしまう」罠と名指ししている。雛形
    (`Sketch.swift.template`) は計算型で、同じ代入は組み立てで止まる。読者は手本を写すので、
    手本が罠の側の形を見せると、警告された形を学ぶ — 参照スケッチ 31 本と入口・説明文の例
    1 本がそうだった。

    **地の文と文脈の印は数えない。** 罠を名指す文そのものと、面に出ない文脈の印
    (`<!-- example: 文脈 … -->`) は手本ではない。カタログの記事 (`mokume.docc/*.md`) は
    シンボルグラフに載らないのでここでは見ない (いま格納型は 0 件)。入口と README の
    「はじめの 1 本」は `check-entry.py` が雛形の出力と突き合わせる。
    """
    advice = "雛形と同じ計算型 `static var settings: SketchSettings { SketchSettings(…) }` で書く"
    problems = []
    for path in sorted(sketches.glob("*.swift")):
        for number in stored_settings(path.read_text(encoding="utf-8")):
            problems.append(
                f"参照スケッチ {path.name}:{number} が格納型の settings を持つ — {advice} (#2256)")
    seen = set()
    for symbol in symbols:
        lines = (symbol.get("docComment") or {}).get("lines", [])
        text = "\n".join(line.get("text", "") for line in lines)
        name = f"{owner(symbol)}.{title(symbol)}" if owner(symbol) else title(symbol)
        for block in SWIFT_FENCE.findall(text):
            if stored_settings(block) and name not in seen:
                seen.add(name)
                problems.append(
                    f"{name} の説明文の例が格納型の settings を持つ — {advice} (#2256)")
    return problems


def read_sketches(directory: pathlib.Path) -> list[str]:
    """参照スケッチを 1 ファイル 1 文字列で返す (自前の関数の宣言をファイル単位で見るため・#4052)。"""
    return [path.read_text(encoding="utf-8") for path in sorted(directory.glob("*.swift"))]


# ---------------------------------------------------------------- 入口


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["list", "check"])
    parser.add_argument("--graphs", required=True, type=pathlib.Path)
    # **複数を 1 つの集合として見る** (ADR-0042 決定 3)。アンブレラが再エクスポートする
    # モジュールは利用者から見て 1 つの面なので、表の検査 (PORT_KINDS・UNSHOWN) も
    # 全部を合わせた面に掛ける — モジュールごとに分けて掛けると、片方に無い口を
    # 「表から外せ」と誤って上げる
    parser.add_argument("--module", action="append", dest="modules")
    parser.add_argument("--version", default="(開発版)")
    parser.add_argument("--output", type=pathlib.Path)
    # list のとき、口ごとの詳細 (説明の全文つき) の JSON の出力先。省くと詳細は組まない
    parser.add_argument("--details", type=pathlib.Path)
    arguments = parser.parse_args()

    modules = arguments.modules or ["MokumeCore"]
    symbols: list[dict] = []
    for module in modules:
        found = load_symbols(arguments.graphs, module)
        if not found:
            print(diagnose_empty(arguments.graphs, module), file=sys.stderr)
            return 1
        symbols += found

    if arguments.action == "list":
        text = render(symbols, arguments.version, with_details=bool(arguments.details))
        if arguments.output:
            # 案内どおりの取り置き先 (`.mokume/reference/`) は、まだ無いことがある
            arguments.output.parent.mkdir(parents=True, exist_ok=True)
            arguments.output.write_text(text, encoding="utf-8")
            print(f"ok: {arguments.output} に公開シンボル {len(symbols)} 個を書いた")
        else:
            sys.stdout.write(text)
        if arguments.details:
            data = details(symbols, arguments.version)
            arguments.details.parent.mkdir(parents=True, exist_ok=True)
            arguments.details.write_text(render_details(data), encoding="utf-8")
            print(f"ok: {arguments.details} に口ごとの詳細 {count_details(data)} 個を書いた")
        return 0

    owned = load_owned_identifiers(arguments.graphs)
    requirements = set().union(*(load_requirements(arguments.graphs, module) for module in modules))
    problems = (
        check_onoff(symbols)
        + check_forwarding(symbols, requirements)
        + check_doc_canon(symbols)
        + check_type_closure(symbols, owned)
        + check_foreign_vocabulary(symbols, owned, own_modules(arguments.graphs))
        + check_float_ports(symbols, requirements)
        + check_sketch_coverage(symbols, read_sketches(SKETCHES), requirements=requirements)
        + check_settings_form(symbols, SKETCHES)
        + check_port_kinds(symbols, SCENE_TEST.read_text(encoding="utf-8"))
        + check_vector_ports(symbols, VECTOR_TEST.read_text(encoding="utf-8"))
    )
    if problems:
        print("公開 API が規範に沿っていない:", file=sys.stderr)
        for problem in problems:
            print(f"  - {problem}", file=sys.stderr)
        return 1
    print(f"ok: 公開シンボル {len(symbols)} 個が規範に沿っている")
    return 0


if __name__ == "__main__":
    sys.exit(main())
