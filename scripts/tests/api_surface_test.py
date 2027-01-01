#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""scripts/api-surface.py の検査。

守りたいのは「規範に沿っていない公開シンボルを機械で見つけられる」こと (#243)。
検査そのものが壊れると、沿っていない API が黙って通る — そのときこちらが赤くなる。

シンボルグラフは手で組み立てる。実際にビルドすると、確かめたい壊れ方をこちらから
作れない (壊した API を持つソースが要ることになる)。実行は make hooks-test。
"""

import importlib.util
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "api-surface.py"

_spec = importlib.util.spec_from_file_location("api_surface", SCRIPT)
api = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(api)


def symbol(
    name, owner=None, kind="swift.method", doc=None, precise=None, takes=None,
    parameters=None, location=None,
):
    """シンボルグラフ 1 件ぶん。必要な欄だけ持たせる。

    `takes` に `(綴り, precise id)` を渡すと、その型を引数に取る宣言になる。
    シンボルグラフでは型の参照が `preciseIdentifier` を持つ断片として出る。

    `parameters` は引数の型の綴りの並び。同名の宣言を見分ける鍵になる。
    `location` は `(パス, 宣言の行番号 0 起点)` で、`//` の読み取りが使う。
    """
    fragments = [{"spelling": f"func {name}"}]
    if takes:
        spelling, identifier = takes
        fragments.append(
            {"kind": "typeIdentifier", "spelling": spelling, "preciseIdentifier": identifier})
    entry = {
        "kind": {"identifier": kind},
        "identifier": {"precise": precise or f"s:{owner or ''}{name}"},
        "accessLevel": "public",
        "names": {"title": name},
        "pathComponents": (owner.split(".") if owner else []) + [name],
        "declarationFragments": fragments,
    }
    if parameters:
        entry["functionSignature"] = {
            "parameters": [
                {"declarationFragments": [{"spelling": f"_ value: {spelling}"}]}
                for spelling in parameters
            ]
        }
    if location:
        path, line = location
        entry["location"] = {"uri": Path(path).as_uri(), "position": {"line": line}}
    if doc:
        entry["docComment"] = {"lines": [{"text": line} for line in doc.split("\n")]}
    return entry


def written(directory, source):
    """ソースを 1 本書いて `(パス, 最終行の行番号 0 起点)` を返す。

    `//` の読み取りは実際のソースを見るので、手組みのシンボルだけでは確かめられない。
    宣言は最終行に置く約束にして、呼ぶ側が行を数えなくて済むようにする。
    """
    path = Path(directory) / "Source.swift"
    path.write_text(source, encoding="utf-8")
    return str(path), len(source.rstrip("\n").split("\n")) - 1


class ApiSurfaceTests(unittest.TestCase):
    def test_オンオフの対になる綴りを見つける(self):
        problems = api.check_onoff([symbol("enableShadows()", owner="Sketch")])
        self.assertEqual(len(problems), 1)
        self.assertIn("決定 2", problems[0])

    def test_手本の綴りは通す(self):
        self.assertEqual(api.check_onoff([symbol("noFill()", owner="Sketch")]), [])

    def test_オンオフに見えるだけの名前は通す(self):
        # `clear` で始まっても、次が大文字でなければ別の語
        self.assertEqual(api.check_onoff([symbol("clearance()", owner="Sketch")]), [])

    def test_理由つきの許可表に載せた口はオンオフの検査から外す(self):
        """データの操作で手本の綴りの `Table.clearRows()` は通す (#3642)。"""
        self.assertIn("Table.clearRows()", api.ONOFF_ALLOWLIST)
        self.assertEqual(api.check_onoff([symbol("clearRows()", owner="Table")]), [])

    def test_許可表に無い_clear_enable_disable_はこれまでどおり落とす(self):
        for name in ("clearColumns()", "enableRows()", "disableRows()", "clearRows(_:)"):
            problems = api.check_onoff([symbol(name, owner="Table")])
            self.assertEqual(len(problems), 1, name)
            self.assertIn("ONOFF_ALLOWLIST", problems[0])

    def test_許可表の鍵は持ち主つきで_他の型の同じ名前は落とす(self):
        for owner in ("TableRow", "Sketch", None):
            problems = api.check_onoff([symbol("clearRows()", owner=owner)])
            self.assertEqual(len(problems), 1, owner)

    def test_転送の引数ラベルの食い違いを見つける(self):
        symbols = [
            symbol("tint(_:)", owner="Sketch"),
            symbol("tint(color:)", owner="Canvas"),
        ]
        problems = api.check_forwarding(symbols, set())
        self.assertEqual(len(problems), 1)
        self.assertIn("決定 1", problems[0])

    def test_SketchPart_に置いた語彙も上の層として転送を見る(self):
        """語彙の経路の頭は SketchPart になる (#2616)。上の層として数えないと検査が空振りする。"""
        symbols = [
            symbol("tint(_:)", owner="SketchPart"),
            symbol("tint(color:)", owner="Canvas"),
        ]
        problems = api.check_forwarding(symbols, set())
        self.assertEqual(len(problems), 1)
        self.assertIn("決定 1", problems[0])

    def test_SketchPart_と下の層に同じ説明文があると見つける(self):
        symbols = [
            symbol("fill(_:)", owner="SketchPart", doc="塗りの色。"),
            symbol("fill(_:)", owner="Canvas", doc="塗りの色。"),
        ]
        self.assertEqual(len(api.check_doc_canon(symbols)), 1)

    def test_同じ名前と同じラベルなら通す(self):
        symbols = [symbol("tint(_:)", owner="Sketch"), symbol("tint(_:)", owner="Canvas")]
        self.assertEqual(api.check_forwarding(symbols, set()), [])

    def test_理由つきの許可表に載せた口は転送の検査から外す(self):
        symbols = [
            symbol("draw(into:_:)", owner="SketchPart"),
            symbol("draw(_:)", owner="Canvas"),
        ]
        self.assertIn("draw(into:_:)", api.FORWARDING_ALLOWLIST)
        self.assertEqual(api.check_forwarding(symbols, set()), [])
        # 表に無い同じ形の口は、これまでどおり見つかる
        other = [symbol("stamp(into:_:)", owner="SketchPart"), symbol("stamp(_:)", owner="Canvas")]
        self.assertEqual(len(api.check_forwarding(other, set())), 1)

    def test_プロトコルの要件は転送の検査から外す(self):
        symbols = [
            symbol("draw()", owner="Sketch", precise="requirement"),
            symbol("draw(_:)", owner="Canvas"),
        ]
        self.assertEqual(api.check_forwarding(symbols, {"requirement"}), [])

    def test_同じ説明文が二層にあると見つける(self):
        symbols = [
            symbol("fill(_:)", owner="Sketch", doc="塗りの色。"),
            symbol("fill(_:)", owner="Canvas", doc="塗りの色。"),
        ]
        problems = api.check_doc_canon(symbols)
        self.assertEqual(len(problems), 1)
        self.assertIn("正本は 1 層", problems[0])

    def test_下の層の説明文が長いと見つける(self):
        symbols = [
            symbol("fill(_:)", owner="Sketch", doc="塗りの色。"),
            symbol("fill(_:)", owner="Canvas", doc="塗りの色。\n\nそして長い説明が続く。"),
        ]
        problems = api.check_doc_canon(symbols)
        self.assertEqual(len(problems), 1)
        self.assertIn("転送であることだけ", problems[0])

    def test_下の層が短ければ通す(self):
        symbols = [
            symbol("fill(_:)", owner="Sketch", doc="塗りの色。\n\n長い説明。"),
            symbol("fill(_:)", owner="Canvas", doc="転送。"),
        ]
        self.assertEqual(api.check_doc_canon(symbols), [])

    def test_下の層が二重斜線でも見つける(self):
        """`/` を 1 本削るだけで検査から消えられてはいけない (#315)。"""
        with tempfile.TemporaryDirectory() as directory:
            path, line = written(directory, "// 塗りの色。\npublic func fill(_ color: Color) {}\n")
            symbols = [
                symbol("fill(_:)", owner="Sketch", doc="塗りの色。"),
                symbol("fill(_:)", owner="Canvas", location=(path, line)),
            ]
            problems = api.check_doc_canon(symbols)
            self.assertEqual(len(problems), 1)
            self.assertIn("正本は 1 層", problems[0])

    def test_三重斜線があればそちらを読む(self):
        """`///` の下に無関係な `//` が積まれていても、正本は `///` の側。"""
        with tempfile.TemporaryDirectory() as directory:
            path, line = written(
                directory,
                "// 溜めている列を閉じる。\n/// 転送。\npublic func fill(_ color: Color) {}\n")
            twin = symbol("fill(_:)", owner="Canvas", doc="転送。", location=(path, line))
            # `///` の上にある `//` まで拾うと、覚え書きが説明文として二重に数えられる
            self.assertEqual(api.slash_doc(twin), "")
            self.assertEqual(api.doc(twin), "転送。")
            symbols = [symbol("fill(_:)", owner="Sketch", doc="塗りの色。\n\n長い説明。"), twin]
            self.assertEqual(api.check_doc_canon(symbols), [])

    def test_引数の型が違えば別の宣言として突き合わせる(self):
        """同名の宣言を 1 本に潰すと、どれと比べたかが行き当たりばったりになる (#315)。"""
        symbols = [
            symbol("background(_:)", owner="Sketch", doc="面全体を塗り直す。",
                   parameters=["Color"], precise="a"),
            symbol("background(_:)", owner="Canvas", doc="面全体を塗り直す。",
                   parameters=["Color"], precise="b"),
            symbol("background(_:)", owner="Canvas", parameters=["Surroundings"], precise="c"),
        ]
        problems = api.check_doc_canon(symbols)
        self.assertEqual(len(problems), 1)
        self.assertIn("background(_:)", problems[0])

    def test_署名に出てくる自前の型が一覧に無いと見つける(self):
        symbols = [symbol("shape(_:)", owner="Sketch", takes=("Mesh", "s:6Mokume4MeshV"))]
        problems = api.check_type_closure(symbols, {"s:6Mokume4MeshV"})
        self.assertEqual(len(problems), 1)
        self.assertIn("Mesh", problems[0])

    def test_署名に出てくる型が一覧にあれば通す(self):
        symbols = [
            symbol("shape(_:)", owner="Sketch", takes=("Mesh", "s:6Mokume4MeshV")),
            symbol("Mesh", kind="swift.struct", precise="s:6Mokume4MeshV"),
        ]
        self.assertEqual(api.check_type_closure(symbols, {"s:6Mokume4MeshV"}), [])

    def test_パッケージの外の型は対象外(self):
        # Float は一覧に載りようがない。載っているべき型を「自前のもの」に限る
        symbols = [symbol("circle(_:)", owner="Sketch", takes=("Float", "s:Sf"))]
        self.assertEqual(api.check_type_closure(symbols, {"s:6Mokume4MeshV"}), [])

    def test_同じ宣言が同じ型を何度も取っても一度だけ報告する(self):
        entry = symbol("line(_:_:)", owner="Sketch", takes=("Point", "s:6Mokume5PointV"))
        entry["declarationFragments"].append(
            {"kind": "typeIdentifier", "spelling": "Point",
             "preciseIdentifier": "s:6Mokume5PointV"})
        self.assertEqual(len(api.check_type_closure([entry], {"s:6Mokume5PointV"})), 1)

    def test_所有する識別子はグラフを横断して集まる(self):
        with tempfile.TemporaryDirectory() as directory:
            graphs = Path(directory)
            for name, precise in (("MokumeCore", "s:core"), ("MokumeDiagnostics", "s:diag")):
                (graphs / f"{name}.symbols.json").write_text(
                    json.dumps({"symbols": [symbol("Thing", kind="swift.struct", precise=precise)]}),
                    encoding="utf-8")
            self.assertEqual(api.load_owned_identifiers(graphs), {"s:core", "s:diag"})

    def test_署名に外部モジュールの型が出ると見つける(self):
        symbols = [symbol("load(_:)", owner="Sketch", takes=("URL", "s:10Foundation3URLV"))]
        problems = api.check_foreign_vocabulary(symbols, {"s:6Mokume4MeshV"})
        self.assertEqual(len(problems), 1)
        self.assertIn("Foundation", problems[0])
        self.assertIn("URL", problems[0])

    def test_署名に出てくる_ObjC_の型も見つける(self):
        symbols = [
            symbol("attach(_:)", owner="Sketch", takes=("NSApplication", "c:objc(cs)NSApplication"))
        ]
        problems = api.check_foreign_vocabulary(symbols, set())
        self.assertEqual(len(problems), 1)
        self.assertIn("NSApplication", problems[0])

    def test_自分たちのモジュールの語彙は外来ではない(self):
        # 総称の仮引数は「宣言されたシンボル」として数えられないので所有の集合に入らない。
        # モジュールの名前で見ないと、自前の型を持つ宣言が外来として挙がってしまう
        symbols = [
            symbol("value", owner="ParamBox", takes=("Value", "s:10MokumeCore8ParamBoxC5Valuexmfp"))
        ]
        self.assertEqual(api.check_foreign_vocabulary(symbols, set(), {"MokumeCore"}), [])
        self.assertEqual(len(api.check_foreign_vocabulary(symbols, set(), {"Other"})), 1)

    def test_他所から写された手続きは読まない(self):
        # 標準ライブラリの型を 1 つ拡張すると、その型が準拠している約束ごとの既定の
        # 実装までこちらの拡張のグラフへ並ぶ。自分たちが書いた面ではない
        with tempfile.TemporaryDirectory() as directory:
            graphs = Path(directory)
            (graphs / "MokumeCore.symbols.json").write_text(
                json.dumps(
                    {"symbols": [symbol("radius", owner="Sketch", precise="s:10MokumeCore6radius")]}),
                encoding="utf-8")
            (graphs / "MokumeCore@Swift.symbols.json").write_text(
                json.dumps(
                    {
                        "symbols": [
                            symbol(
                                "paramValue", owner="Int",
                                precise="s:Si10MokumeCoreE10paramValuevp"),
                            symbol(
                                "formatted(_:)", owner="Int",
                                precise="s:Sz10FoundationE9formattedyF::SYNTHESIZED::s:Si"),
                        ]
                    }),
                encoding="utf-8")
            titles = {api.title(entry) for entry in api.load_symbols(graphs, "MokumeCore")}
            self.assertEqual(titles, {"radius", "paramValue"})

    def test_自分たちのモジュールの名前はグラフの名前から数える(self):
        with tempfile.TemporaryDirectory() as directory:
            graphs = Path(directory)
            for name in ["MokumeCore", "MokumeCore@Swift", "mokume", "MokumeDiagnostics"]:
                (graphs / f"{name}.symbols.json").write_text(
                    json.dumps({"symbols": []}), encoding="utf-8")
            self.assertEqual(
                api.own_modules(graphs), {"MokumeCore", "mokume", "MokumeDiagnostics"})

    def test_例外表に載っているシンボルは通す(self):
        # 表に載る「シンボル → 理由」の組は実在するものを使う。表ごと消えたらこちらが赤くなる
        self.assertIn("RenderDevice.init(device:)", api.FOREIGN_ALLOWLIST)
        symbols = [
            symbol("init(device:)", owner="RenderDevice", takes=("MTLDevice", "c:objc(pl)MTLDevice"))
        ]
        self.assertEqual(api.check_foreign_vocabulary(symbols, set()), [])

    def test_例外の理由が空なら表として成立しない(self):
        for name, reason in api.FOREIGN_ALLOWLIST.items():
            with self.subTest(name):
                self.assertTrue(reason.strip(), f"{name} に理由が書かれていない")

    def test_標準ライブラリの型は面に出てよい(self):
        symbols = [
            symbol("circle(_:)", owner="Sketch", takes=("Float", "s:Sf")),
            symbol("name(_:)", owner="Sketch", takes=("String", "s:SS")),
            symbol("size(_:)", owner="Sketch", takes=("SIMD2", "s:s5SIMD2V")),
        ]
        self.assertEqual(api.check_foreign_vocabulary(symbols, set()), [])

    def test_自前の型は面に出てよい(self):
        # 自前の型が一覧から落ちていないかは check_type_closure が見る。こちらは境界だけ
        symbols = [symbol("shape(_:)", owner="Sketch", takes=("Mesh", "s:6Mokume4MeshV"))]
        self.assertEqual(api.check_foreign_vocabulary(symbols, {"s:6Mokume4MeshV"}), [])

    # ---- Float で連続量を受ける口 (ADR-0035 の改訂 2026-10-20 / #2525)

    def test_Sketch_の口が連続量を_Float_で受けると見つける(self):
        symbols = [symbol("jump(_:)", owner="SketchPart", parameters=["Float"])]
        problems = api.check_float_ports(symbols, set())
        self.assertEqual(len(problems), 1)
        self.assertIn("SketchPart.jump(_:)", problems[0])
        self.assertIn("ScalarConvertible", problems[0])

    def test_Canvas_と_Transform_とトップレベルの口も見る(self):
        for owner in ("Canvas", "Transform", "Color", None):
            with self.subTest(owner):
                symbols = [symbol("move(by:)", owner=owner, parameters=["Float"])]
                self.assertEqual(len(api.check_float_ports(symbols, set())), 1)

    def test_総称で受けている口は通す(self):
        symbols = [symbol("jump(_:)", owner="SketchPart", parameters=["some ScalarConvertible"])]
        self.assertEqual(api.check_float_ports(symbols, set()), [])

    def test_Float_を含む複合の型も見つける(self):
        for written in ("Float?", "[Float]", "SIMD2<Float>", "Float..."):
            with self.subTest(written):
                symbols = [symbol("move(_:)", owner="SketchPart", parameters=[written])]
                self.assertEqual(len(api.check_float_ports(symbols, set())), 1)

    def test_名前に_Float_を含むだけの型は見つけない(self):
        symbols = [symbol("move(_:)", owner="SketchPart", parameters=["FloatingPoint", "Floating"])]
        self.assertEqual(api.check_float_ports(symbols, set()), [])

    def test_ClosedRange_Float_は据え置く(self):
        # 決定 5 (2026-10-05 の改訂)。`emit` の speed・life・size
        symbols = [symbol("emit(_:)", owner="SketchPart", parameters=["ClosedRange<Float>"])]
        self.assertEqual(api.check_float_ports(symbols, set()), [])

    def test_public_init_は決定_5_で通す(self):
        symbols = [symbol("init(pixelDensity:)", owner="Canvas", kind="swift.init", parameters=["Float"])]
        self.assertEqual(api.check_float_ports(symbols, set()), [])

    def test_利用者が実装する口の引数は通す(self):
        # mouseMoved(deltaX:deltaY:) のようにプロトコルの要件とその既定の実装。引数は mokume が渡す
        hook = symbol(
            "mouseMoved(deltaX:deltaY:)", owner="Sketch", precise="s:hook",
            parameters=["Float", "Float"])
        self.assertEqual(api.check_float_ports([hook], {"s:hook"}), [])
        self.assertEqual(len(api.check_float_ports([hook], set())), 2)

    def test_データや設定の型は射程の外(self):
        for owner in ("Table", "Numbers", "TextBounds", "Orbit", "Placement", "SketchSettings"):
            with self.subTest(owner):
                symbols = [symbol("set(_:)", owner=owner, parameters=["Float"])]
                self.assertEqual(api.check_float_ports(symbols, set()), [])

    def test_音とカメラなど_MokumeCore_の外が足した口は射程の外(self):
        # MokumeAudio が SketchPart へ足した口。Sketch の面でも、別ターゲットの面である
        added = symbol("play(volume:)", owner="SketchPart", parameters=["Float"])
        added[api.MODULE_KEY] = "MokumeAudio"
        self.assertEqual(api.check_float_ports([added], set()), [])
        added[api.MODULE_KEY] = "MokumeCore"
        self.assertEqual(len(api.check_float_ports([added], set())), 1)

    def test_例外表に載っている口は通す(self):
        # 表に載る「口 → 理由」の組は実在するものを使う。表ごと消えたらこちらが赤くなる
        self.assertIn("Color.display(red:green:blue:alpha:)", api.FLOAT_ALLOWLIST)
        symbols = [
            symbol(
                "display(red:green:blue:alpha:)", owner="Color",
                parameters=["Float", "Float", "Float", "Float"])
        ]
        self.assertEqual(api.check_float_ports(symbols, set()), [])

    def test_Float_の例外の理由が空なら表として成立しない(self):
        for name, reason in api.FLOAT_ALLOWLIST.items():
            with self.subTest(name):
                self.assertTrue(reason.strip(), f"{name} に理由が書かれていない")

    def test_読み込みは宣言したモジュールを足す(self):
        with tempfile.TemporaryDirectory() as directory:
            graphs = Path(directory)
            (graphs / "MokumeCore.symbols.json").write_text(
                json.dumps({"symbols": [symbol("a(_:)", owner="Sketch", precise="s:a")]}),
                encoding="utf-8")
            (graphs / "MokumeAudio@MokumeCore.symbols.json").write_text(
                json.dumps({"symbols": [symbol("b(_:)", owner="Sketch", precise="s:b")]}),
                encoding="utf-8")
            found = {api.title(entry): entry[api.MODULE_KEY]
                     for module in ("MokumeCore", "MokumeAudio")
                     for entry in api.load_symbols(graphs, module)}
            self.assertEqual(found, {"a(_:)": "MokumeCore", "b(_:)": "MokumeAudio"})

    def test_USR_からモジュール名を取る(self):
        self.assertEqual(api.module_of("s:10Foundation3URLV"), "Foundation")
        self.assertEqual(api.module_of("s:6Mokume4MeshV"), "Mokume")
        self.assertEqual(api.module_of("c:objc(cs)NSApplication"), "(ObjC)")
        self.assertEqual(api.module_of("s:Sf"), "Swift")
        self.assertEqual(api.module_of("s:s5SIMD2V"), "Swift")

    # 件数の直書きを見張る検査は scripts/tests/written_counts_test.py へ移した (#819)。
    # 判定は *.md を読むだけでシンボルグラフを使わないので、ここに置くとドキュメントだけ
    # 直した PR までフル再ビルド (api: build) を待つことになる

    def test_一覧に件数が載る(self):
        text = api.render([symbol("Sketch", kind="swift.protocol")], "v1.2.3")
        self.assertIn("mokume v1.2.3", text)
        self.assertIn("公開シンボル 1 個", text)

    def test_一覧の冒頭が口ごとの詳細の引き方を名乗る(self):
        # #3584: 索引は説明の全文を持たない。口の説明と例は MCP の `symbol` で同じ版のものを引ける
        text = api.render([symbol("Sketch", kind="swift.protocol")], "v1.2.3", with_details=True)
        head = text.split("\n## ")[0]
        self.assertIn('reference(name: "api", symbol: "<名前>")', head)
        # 一覧の本体 (宣言と型の説明の 1 行目) は変えない
        self.assertIn("## Sketch", text)

    def test_詳細を組まない回の索引は引き方を名乗らない(self):
        # 詳細の資産が一緒に出ない索引に「symbol で引ける」と書くと、引けない先を案内する
        text = api.render([symbol("Sketch", kind="swift.protocol")], "v1.2.3")
        self.assertNotIn("symbol", text)
        # 索引の本体は名乗りの有無によらず同じ
        self.assertEqual(
            text.split("\n## ", 1)[1],
            api.render([symbol("Sketch", kind="swift.protocol")], "v1.2.3", with_details=True).split("\n## ", 1)[1])

    def test_同名オーバーロードの並びが入力の順に依らない(self):
        # #880: `title` だけを鍵にすると、同名オーバーロードは全部同じ鍵になり、
        # 安定ソートがソースの並び順をそのまま残す。#797 で Sketch.swift を 24 ファイルに
        # 分けたとき、公開 API を 1 つも変えていないのに一覧が 8 行動いた。
        # **引数の型を `takes` でも渡す** — 一覧に出るのは宣言そのものなので、
        # 宣言が同じ 2 本では並びが変わっても出力が変わらず、検査が何も固定しない
        protocol_ = symbol("Sketch", kind="swift.protocol")
        gray = symbol(
            "ambientLight(_:)", owner="Sketch", precise="a",
            takes=("Float", "s:Sf"), parameters=["Float"])
        color = symbol(
            "ambientLight(_:)", owner="Sketch", precise="b",
            takes=("Color", "s:10MokumeCore5ColorV"), parameters=["Color"])
        self.assertEqual(
            api.render([protocol_, gray, color], "v1.2.3"),
            api.render([protocol_, color, gray], "v1.2.3"),
        )

    # --- 口ごとの詳細 (#3583) ---------------------------------------------------
    # 索引 (render) は宣言と型の説明の 1 行目だけを出す。口の説明と例は詳細が全文で持つ

    def _detail_symbols(self, directory):
        """型 1 つ・`///` を持つ口 2 本 (同名)・`//` だけを持つ口・説明の無い口・型の無い持ち主の口。"""
        path, line = written(
            directory, "// 二重斜線だけの説明。\n// 2 行目。\nfunc plain()\n")
        return [
            symbol("Sketch", kind="swift.protocol", doc="利用者が書く単位。\n\n詳しい説明。"),
            symbol(
                "ambientLight(_:)", owner="Sketch", precise="a", parameters=["Color"],
                takes=("Color", "s:Color"),
                doc="全体を底上げする光。\n\n**この口の目盛りは 0…1 で、塗りと同じ 0–255 ではない。**\n\n"
                    "```swift\nambientLight(.linear(red: 1, green: 1, blue: 1))\n```"),
            symbol(
                "ambientLight(_:)", owner="Sketch", precise="b", parameters=["Float"],
                takes=("Float", "s:Sf"), doc="灰色の明るさで置く。目盛りは 0–255。"),
            symbol("plain()", owner="Sketch", precise="c", location=(path, line)),
            symbol("bare()", owner="Sketch", precise="d"),
            symbol("orphan()", owner="Orphan", precise="e", doc="型が一覧に無い持ち主の口。"),
        ]

    def test_詳細に説明の全文が出る(self):
        with tempfile.TemporaryDirectory() as directory:
            symbols = self._detail_symbols(directory)
            data = api.details(symbols, "v1.2.3")
        self.assertEqual(data["schemaVersion"], 1)
        self.assertEqual(data["version"], "v1.2.3")
        light = data["symbols"]["ambientLight"]
        self.assertEqual(len(light), 2, "同名の多重定義が 1 本に潰れている")
        full = next(e for e in light if "Color" in e["declaration"])
        self.assertIn("この口の目盛りは 0…1 で、塗りと同じ 0–255 ではない", full["doc"])
        self.assertIn("```swift\nambientLight(.linear", full["doc"], "例が落ちている")
        self.assertEqual(full["owner"], "Sketch")
        # `//` だけの説明も、一覧の検査と同じ読み方で全文が入る
        self.assertEqual(
            data["symbols"]["plain"][0]["doc"], "二重斜線だけの説明。\n2 行目。")
        self.assertEqual(data["symbols"]["bare"][0]["doc"], "")

    def test_詳細の型の項は持ち主が空で説明の全文を持つ(self):
        with tempfile.TemporaryDirectory() as directory:
            data = api.details(self._detail_symbols(directory), "v1.2.3")
        entry = data["symbols"]["Sketch"][0]
        self.assertEqual(entry["owner"], "")
        self.assertEqual(entry["doc"], "利用者が書く単位。\n\n詳しい説明。")

    def test_詳細の持ち主の経路全体は_ownerPath_に入り_owner_は最外の型のまま(self):
        # #3674: 入れ子の型のメンバの owner は最外の型で、ownerPath が経路全体を持つ
        symbols = [
            symbol("PixelSurface", kind="swift.struct"),
            symbol("init(width:)", owner="PixelSurface", precise="a"),
            symbol("init(converting:)", owner="PixelSurface.ColorTable", precise="b"),
            symbol("ColorTable", owner="PixelSurface", kind="swift.struct", precise="c"),
        ]
        data = api.details(symbols, "v1.2.3")
        inits = {e["declaration"]: e for e in data["symbols"]["init"]}
        outer = next(e for d, e in inits.items() if "width" in d)
        nested = next(e for d, e in inits.items() if "converting" in d)
        self.assertEqual((outer["owner"], outer["ownerPath"]), ("PixelSurface", "PixelSurface"))
        self.assertEqual((nested["owner"], nested["ownerPath"]), ("PixelSurface", "PixelSurface.ColorTable"))
        # 型そのものは空。入れ子の型自身の持ち主は最外の型
        self.assertEqual(data["symbols"]["PixelSurface"][0]["ownerPath"], "")
        self.assertEqual(data["symbols"]["ColorTable"][0]["ownerPath"], "PixelSurface")

    def test_ownerPath_だけが違う項の並びが入力の順に依らない(self):
        # 外側と入れ子の型の同じ形の init は owner も引数の型も宣言も同じ。鍵に ownerPath が無いと同点で、入力の順が出る
        symbols = [
            symbol("init(width:)", owner="PixelSurface", precise="a", parameters=["Int"]),
            symbol("init(width:)", owner="PixelSurface.ColorTable", precise="b", parameters=["Int"]),
        ]
        forward = api.details(symbols, "v1.2.3")
        backward = api.details(list(reversed(symbols)), "v1.2.3")
        self.assertEqual(api.render_details(forward), api.render_details(backward))
        self.assertEqual([e["ownerPath"] for e in forward["symbols"]["init"]], ["PixelSurface", "PixelSurface.ColorTable"])

    def test_詳細の件数は一覧の三つの出口の件数と一致する(self):
        # 出口は top (型)・by_owner (一覧に型がある持ち主のメンバー)・その他 (型が一覧に無い持ち主)
        with tempfile.TemporaryDirectory() as directory:
            symbols = self._detail_symbols(directory)
            data = api.details(symbols, "v1.2.3")
            listed = api.render(symbols, "v1.2.3")
        exits = {"top": 0, "members": 0, "orphans": 0}
        section, first, fenced = None, True, False
        for line in listed.split("\n"):
            if line.startswith("## "):
                section, first = ("orphans" if line == "## その他" else "top"), True
            elif line == "```swift":
                fenced = True
            elif line == "```":
                fenced = False
            elif fenced and section == "orphans":
                exits["orphans"] += 1
            elif fenced and first:
                exits["top"], first = exits["top"] + 1, False
            elif fenced:
                exits["members"] += 1
        self.assertEqual(exits, {"top": 1, "members": 4, "orphans": 1})
        self.assertEqual(api.count_details(data), sum(exits.values()))
        self.assertEqual(api.count_details(data), len(symbols))

    def test_詳細の並びが入力の順に依らない(self):
        with tempfile.TemporaryDirectory() as directory:
            symbols = self._detail_symbols(directory)
        self.assertEqual(
            api.render_details(api.details(symbols, "v1.2.3")),
            api.render_details(api.details(list(reversed(symbols)), "v1.2.3")),
        )

    def test_索引には口の説明の全文を入れない(self):
        # 論点 1 の b (一覧 1 ファイルに全文) は採らない。索引は型の説明の 1 行目と宣言だけ
        with tempfile.TemporaryDirectory() as directory:
            listed = api.render(self._detail_symbols(directory), "v1.2.3")
        self.assertIn("利用者が書く単位。", listed)
        self.assertNotIn("詳しい説明。", listed)
        self.assertNotIn("目盛りは 0…1", listed)
        self.assertNotIn("```swift\nambientLight(.linear", listed)

    def test_listは_details_を渡したときだけ詳細を書く(self):
        with tempfile.TemporaryDirectory() as directory:
            graphs = Path(directory) / "graphs"
            graphs.mkdir()
            document = {"symbols": self._detail_symbols(directory)[:3]}
            (graphs / "MokumeCore.symbols.json").write_text(
                json.dumps(document), encoding="utf-8")
            index, details = Path(directory) / "index.md", Path(directory) / "details.json"

            def run(*extra):
                return subprocess.run(
                    ["python3", str(SCRIPT), "list", "--graphs", str(graphs),
                     "--module", "MokumeCore", "--version", "v1.2.3", "--output", str(index), *extra],
                    capture_output=True, text=True)

            done = run()
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertFalse(details.exists(), "--details を渡していないのに詳細を書いている")
            indexed = index.read_text(encoding="utf-8")
            done = run("--details", str(details))
            self.assertEqual(done.returncode, 0, done.stderr)
            # 詳細を一緒に組む回だけ、冒頭が引き方を名乗る (#3584)。索引の本体は変わらない
            self.assertNotIn("symbol", indexed)
            with_details = index.read_text(encoding="utf-8")
            self.assertIn('reference(name: "api", symbol: "<名前>")', with_details)
            self.assertEqual(
                with_details.split("\n## ", 1)[1], indexed.split("\n## ", 1)[1], "詳細を足して索引の本体が変わった")
            data = json.loads(details.read_text(encoding="utf-8"))
            self.assertEqual(data["version"], "v1.2.3")
            self.assertEqual(api.count_details(data), 3)
            self.assertIn("口ごとの詳細 3 個", done.stdout)

    def test_listは出力先の親ディレクトリが無くても作って書く(self):
        # MCP の案内どおり `make api-list OUT=.mokume/reference/… DETAILS=…` と打つと、区画はまだ無い (#3584)
        with tempfile.TemporaryDirectory() as directory:
            graphs = Path(directory) / "graphs"
            graphs.mkdir()
            document = {"symbols": self._detail_symbols(directory)[:3]}
            (graphs / "MokumeCore.symbols.json").write_text(json.dumps(document), encoding="utf-8")
            index = Path(directory) / "sketch/.mokume/reference/mokume-api.md"
            details = Path(directory) / "sketch/.mokume/reference/mokume-api-details.json"
            done = subprocess.run(
                ["python3", str(SCRIPT), "list", "--graphs", str(graphs), "--module", "MokumeCore",
                 "--version", "v1.2.3", "--output", str(index), "--details", str(details)],
                capture_output=True, text=True)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertTrue(index.exists() and details.exists())

    def test_その他の節でも同名オーバーロードの並びが入力の順に依らない(self):
        # 型そのものが一覧に無い所有者は「その他」節へ落ち、**別の分岐で並べられる**。
        # 片方だけ直しても残るので、両方を見る
        picture = symbol(
            "image(_:)", owner="Orphan", precise="a",
            takes=("Picture", "s:10MokumeCore7PictureV"), parameters=["Picture"])
        graphics = symbol(
            "image(_:)", owner="Orphan", precise="b",
            takes=("Graphics", "s:10MokumeCore8GraphicsC"), parameters=["Graphics"])
        forward = api.render([picture, graphics], "v1.2.3")
        backward = api.render([graphics, picture], "v1.2.3")
        self.assertIn("## その他", forward)
        self.assertEqual(forward, backward)

    def test_要件と既定の実装は一覧で畳まれる(self):
        with tempfile.TemporaryDirectory() as directory:
            graphs = Path(directory)
            document = {
                "symbols": [
                    symbol("draw()", owner="Sketch", precise="a"),
                    symbol("draw()", owner="Sketch", precise="b"),
                ]
            }
            (graphs / "MokumeCore.symbols.json").write_text(
                json.dumps(document), encoding="utf-8")
            self.assertEqual(len(api.load_symbols(graphs, "MokumeCore")), 1)

    def test_引数の型が違うものは一覧で畳まれない(self):
        with tempfile.TemporaryDirectory() as directory:
            graphs = Path(directory)
            document = {
                "symbols": [
                    symbol("background(_:)", owner="Canvas",
                           parameters=["Color"], precise="a"),
                    symbol("background(_:)", owner="Canvas",
                           parameters=["Surroundings"], precise="b"),
                ]
            }
            (graphs / "MokumeCore.symbols.json").write_text(
                json.dumps(document), encoding="utf-8")
            self.assertEqual(len(api.load_symbols(graphs, "MokumeCore")), 2)

    def test_同じ名前の型の側とインスタンスの側は一覧で畳まれない(self):
        # `Self.loadImage(_:)` と `loadImage(_:)` は、名前も引数の型も同じ (#4292)
        members = [
            symbol("loadImage(_:)", owner="SketchPart", parameters=["String"], precise="a"),
            symbol("loadImage(_:)", owner="SketchPart", parameters=["String"], precise="b",
                   kind="swift.type.method"),
        ]
        for order in (members, members[::-1]):
            with tempfile.TemporaryDirectory() as directory:
                graphs = Path(directory)
                (graphs / "MokumeCore.symbols.json").write_text(
                    json.dumps({"symbols": order}), encoding="utf-8")
                loaded = api.load_symbols(graphs, "MokumeCore")
                self.assertEqual({api.on_type(entry) for entry in loaded}, {False, True})

    def test_説明文の正本はインスタンスの側で見て_型の側の短い説明は比べない(self):
        def members(instance_doc):
            return [
                symbol("loadImage(_:)", owner="SketchPart", parameters=["String"], precise="a",
                       doc=instance_doc),
                symbol("loadImage(_:)", owner="SketchPart", parameters=["String"], precise="b",
                       kind="swift.type.method", doc="型から呼ぶ形。"),
                symbol("loadImage(_:)", owner="Canvas", parameters=["String"], precise="c",
                       doc="転送先の、少し長い説明文。"),
            ]
        self.assertEqual(api.check_doc_canon(members("インスタンスの側の、いちばん長い説明文を持つ正本。")), [])
        # 対照: インスタンスの側が短ければ、これまでどおり言う
        self.assertEqual(len(api.check_doc_canon(members("短い。"))), 1)


class 参照スケッチからの呼び出し(unittest.TestCase):
    """作者向けの面が参照スケッチから呼ばれないまま入らないこと (#1358)。

    空白は 100 件を超えるまで誰にも気付かれず (#1350)、その間に呼べない口を 1 つ隠した
    (#1367)。検査が名前を取りこぼすと、同じ空白が黙って溜まる。
    """

    def test_スケッチに現れない名前を名乗る(self):
        symbols = [symbol("ellipse(_:_:_:_:)", owner="Sketch"),
                   symbol("ellipsoid(_:_:_:)", owner="Sketch")]
        problems = api.check_sketch_coverage(symbols, "ellipse(1, 2, 3, 4)", {})
        self.assertEqual(len(problems), 1)
        self.assertIn("Sketch.ellipsoid", problems[0])
        self.assertIn("UNSHOWN", problems[0])

    def test_コメントの中にだけ書いた名前は呼んだことにしない(self):
        symbols = [symbol("lerp(_:_:_:)", owner="Sketch")]
        for source in ["// lerp(0, 1, t) で混ぜる", "/// `lerp` を使う", "/* lerp */ let x = 1"]:
            with self.subTest(source=source):
                self.assertEqual(len(api.check_sketch_coverage(symbols, source, {})), 1)

    def test_名前の一部に含まれるだけでは呼んだことにしない(self):
        symbols = [symbol("fill(_:)", owner="Sketch")]
        for source in ["refill()", "fills = 3", "_fill()"]:
            with self.subTest(source=source):
                self.assertEqual(len(api.check_sketch_coverage(symbols, source, {})), 1)

    def test_対象外に載せた名前は見ない(self):
        symbols = [symbol("save(_:)", owner="Sketch")]
        self.assertEqual(api.check_sketch_coverage(symbols, "", {"save": "理由"}), [])

    def test_引数の違う同名は基底名1つとして数える(self):
        symbols = [symbol("fill(_:)", owner="Sketch", precise="a"),
                   symbol("fill(_:_:_:)", owner="Sketch", precise="b")]
        self.assertEqual(len(api.check_sketch_coverage(symbols, "", {})), 1)
        self.assertEqual(api.check_sketch_coverage(symbols, "fill(0.5)", {}), [])

    def test_SketchPart_の語彙も参照スケッチからの呼び出しを見る(self):
        """語彙は SketchPart に置いてある (#2616)。数えないと見る範囲が黙って空になる。"""
        symbols = [symbol("ellipse(_:_:_:_:)", owner="SketchPart")]
        self.assertEqual(len(api.check_sketch_coverage(symbols, "", {})), 1)
        self.assertEqual(api.check_sketch_coverage(symbols, "ellipse(1, 2, 3, 4)", {}), [])

    def test_Sketch以外の型のメンバは見ない(self):
        symbols = [symbol("encodeForDisplay()", owner="RenderTarget")]
        self.assertEqual(api.check_sketch_coverage(symbols, "", {}), [])

    def test_関数のメンバは_局所変数の同じ綴りでは呼んだことにしない(self):
        """`phase(period:)` は誰も呼ばないのに、`let phase = …` の局所変数で通っていた (#3026)。"""
        symbols = [symbol("phase(period:)", owner="Sketch")]
        for source in ["let phase = Float(index) / Float(count)", "var phase: Float = 0", "phase += 1"]:
            with self.subTest(source=source):
                problems = api.check_sketch_coverage(symbols, source, {})
                self.assertEqual(len(problems), 1)
                self.assertIn("Sketch.phase", problems[0])

    def test_関数のメンバは_呼び出しの形で書かれたときに呼んだことにする(self):
        symbols = [symbol("phase(period:)", owner="Sketch")]
        for source in ["phase(period: 4)", "let x = phase(period: 4)", "let phase = 1\nlet y = phase(period: 2)"]:
            with self.subTest(source=source):
                self.assertEqual(api.check_sketch_coverage(symbols, source, {}), [])

    def test_末尾の閉包で呼ぶ関数のメンバは_呼んだことにする(self):
        symbols = [symbol("createShape(_:)", owner="Sketch", parameters=["() -> Void"])]
        for source in ["let s = createShape { box(11) }", "createShape{ box(11) }"]:
            with self.subTest(source=source):
                self.assertEqual(api.check_sketch_coverage(symbols, source, {}), [])

    def test_呼び出しの形でも_名前の一部だけでは呼んだことにしない(self):
        symbols = [symbol("phase(period:)", owner="Sketch")]
        for source in ["rephase(period: 4)", "_phase(period: 4)", "phased(period: 4)"]:
            with self.subTest(source=source):
                self.assertEqual(len(api.check_sketch_coverage(symbols, source, {})), 1)

    def test_性質のメンバは_いままでどおり字面で数える(self):
        """括弧を持たない口 (`time`・`width`) は、呼び出しの形では書かれない。"""
        symbols = [symbol("time", owner="Sketch", kind="swift.property")]
        self.assertEqual(api.check_sketch_coverage(symbols, "let t = time", {}), [])
        self.assertEqual(len(api.check_sketch_coverage(symbols, "", {})), 1)

    def test_同じ基底名に性質もあれば_字面で数える(self):
        symbols = [symbol("count", owner="Sketch", kind="swift.property", precise="a"),
                   symbol("count(of:)", owner="Sketch", precise="b")]
        self.assertEqual(api.check_sketch_coverage(symbols, "let n = count", {}), [])

    # ---- スケッチの自前の同名の関数 (#4052) ----

    def test_スケッチが自前に宣言した同名の関数の呼び出しは_Sketch_の口の呼び出しに数えない(self):
        """`PartsAndFormats` の補助関数 `numbers(_:)` の呼び出しで、`Sketch.numbers(_:)` が通っていた。"""
        symbols = [symbol("numbers(_:)", owner="Sketch")]
        for source in [
            "private static func numbers(_ v: SIMD3<Float>) -> [Float] { [v.x] }\nlet a = numbers(v)",
            "func numbers(_ v: Int) {}\nnumbers(3)\nself.numbers(4)",
            # **近似を固定する例**: Swift の名前の解き方では S の外の素の `numbers(2)` は
            # `S.numbers` に解けない。#4052 の完了条件 1 が代償として認めた「ファイル単位で外す」形で、
            # 入れ子の型の中だけの宣言でも、そのファイルの素の呼び出しは数えない
            "struct S { static func numbers(_ v: Int) {} }\nlet a = S.numbers(1)\nnumbers(2)",
            # 宣言の名前のバッククォート (呼び出しの側 `numbers`( はもともと数えない)
            "func `numbers`(_ v: Int) {}\nnumbers(1)",
        ]:
            with self.subTest(source=source):
                problems = api.check_sketch_coverage(symbols, source, {})
                self.assertEqual(len(problems), 1)
                self.assertIn("Sketch.numbers", problems[0])

    def test_自前の同名の関数が別のスケッチに在っても_API_を呼ぶスケッチがあれば数える(self):
        """宣言の有無は 1 つのスケッチ (ファイル) の中で見る。別のファイルの呼び出しは API の呼び出し。"""
        symbols = [symbol("numbers(_:)", owner="Sketch")]
        own = "private static func numbers(_ v: Int) {}\nnumbers(1)"
        caller = "let a = numbers([1, 2, 3])"
        self.assertEqual(api.check_sketch_coverage(symbols, [own, caller], {}), [])
        self.assertEqual(api.check_sketch_coverage(symbols, [caller, own], {}), [])
        self.assertEqual(len(api.check_sketch_coverage(symbols, [own, "let b = 1"], {})), 1)

    def test_自前の宣言は_同じ綴りの名前の口にしか効かない(self):
        symbols = [symbol("numbers(_:)", owner="Sketch"), symbol("ellipse(_:_:_:_:)", owner="Sketch")]
        source = "func numbers(_ v: Int) {}\nnumbers(1)\nellipse(1, 2, 3, 4)"
        problems = api.check_sketch_coverage(symbols, source, {})
        self.assertEqual(len(problems), 1)
        self.assertIn("Sketch.numbers", problems[0])

    def test_自前の関数の宣言は_作者が書く口と性質には影響しない(self):
        """`func draw()` はプロトコルの要件の宣言で数える口 (callback)。性質も字面のまま。"""
        callback = [symbol("draw()", owner="Sketch", precise="req")]
        self.assertEqual(
            api.check_sketch_coverage(callback, "func draw() {}", {}, requirements={"req"}), [])
        prop = [symbol("time", owner="Sketch", kind="swift.property")]
        self.assertEqual(api.check_sketch_coverage(prop, "func time() {}\nlet t = time", {}), [])

    # ---- 反証の指摘 (#3026) ----

    def test_受け手つきの別の型の呼び出しは_数えない(self):
        """`canvas.requestModel(` は `Canvas` の口で、`Sketch.requestModel` の呼び出しではない。"""
        symbols = [symbol("requestModel(_:)", owner="Sketch")]
        for source in ["Task { try await canvas.requestModel(path) }", "surface.requestModel(path)",
                       "a.b.requestModel(path)", "(canvas).requestModel(path)"]:
            with self.subTest(source=source):
                self.assertEqual(len(api.check_sketch_coverage(symbols, source, {})), 1)
        for source in ["requestModel(path)", "self.requestModel(path)", "let m = try await requestModel(path)",
                       "sketch.requestModel(path)", "{ $0.requestModel(path) }",
                       "init() throws { m = try Self.requestModel(path) }"]:
            with self.subTest(source=source):
                self.assertEqual(api.check_sketch_coverage(symbols, source, {}), [])

    def test_末尾の閉包の波括弧は_最後の引数が閉包の口だけが受ける(self):
        closure = [symbol("withScope(_:)", owner="Sketch", parameters=["() -> Void"])]
        self.assertEqual(api.check_sketch_coverage(closure, "withScope { box(1) }", {}), [])
        plain = [symbol("phase(period:)", owner="Sketch", parameters=["Float"])]
        for source in ["if phase {", "switch phase {", "while phase {", "for i in 0..<phase {",
                       "guard phase else { return }", "let x = phase { 1 }"]:
            with self.subTest(source=source):
                self.assertEqual(len(api.check_sketch_coverage(plain, source, {})), 1)
        self.assertEqual(api.check_sketch_coverage(plain, "phase(period: 4)", {}), [])

    def test_宣言_文字列_列挙子は_呼び出しに数えない(self):
        symbols = [symbol("phase(period:)", owner="Sketch", parameters=["Float"])]
        for source in ["func phase(period: Float) -> Float { 0 }", 'let name = "phase(period:)"',
                       "let d = Direction.phase(period: 2)", "case .phase(let p): break",
                       "// phase(period: 4)\nlet note = \"\"\"\nphase(period: 4)\n\"\"\""]:
            with self.subTest(source=source):
                self.assertEqual(len(api.check_sketch_coverage(symbols, source, {})), 1)
        # 文字列補間の中はコード
        self.assertEqual(api.check_sketch_coverage(symbols, 'let s = "\\(phase(period: 2))"', {}), [])

    def test_作者が書くコールバックは_宣言で数える(self):
        """`draw()` は作者が `func draw()` と書く口で、スケッチは呼ばない。プロトコルの要件か既定の実装。"""
        symbols = [symbol("draw()", owner="Sketch")]
        requirements = {"s:Sketchdraw()"}
        self.assertEqual(api.check_sketch_coverage(symbols, "override func draw() {}", {}, requirements), [])
        self.assertEqual(len(api.check_sketch_coverage(symbols, "let d = draw()", {}, requirements)), 1)
        # 性質の要件 (`static var settings: …`) と初期化子 (`init(`) も、宣言で数える
        props = [symbol("settings", owner="Sketch", kind="swift.property"), symbol("init()", owner="Sketch")]
        required = {"s:Sketchsettings", "s:Sketchinit()"}
        self.assertEqual(api.check_sketch_coverage(
            props, "static var settings: SketchSettings { .init() }\nrequired init() { super.init() }", {}, required), [])
        self.assertEqual(len(api.check_sketch_coverage(props, "let s = settings\nsuper.init()", {}, required)), 2)
        # 要件でない関数は、宣言だけでは数えない (呼ばれていない)
        self.assertEqual(len(api.check_sketch_coverage(symbols, "func draw() {}", {})), 1)

    def test_関数を値として渡す形は_数えない(self):
        """代償: `values.map(phase)` は呼び出しの形ではない。示したいなら `phase(period: …)` と呼ぶ。"""
        symbols = [symbol("phase(period:)", owner="Sketch", parameters=["Float"])]
        self.assertEqual(len(api.check_sketch_coverage(symbols, "values.map(phase)", {})), 1)

    def test_性質は_宣言の左辺とラベルと受け手つきでは数えない(self):
        symbols = [symbol("time", owner="Sketch", kind="swift.property")]
        for source in ["let time = 1", "var time: Float = 0", "for time in 0..<3 {}", "case time",
                       "draw(time: 3)", "(time: 1)", "canvas.time", "other.time * 2"]:
            with self.subTest(source=source):
                self.assertEqual(len(api.check_sketch_coverage(symbols, source, {})), 1)
        for source in ["let x = time * 2", "self.time", "sin(time)", 'let s = "\\(time)"', "a ? time : b"]:
            with self.subTest(source=source):
                self.assertEqual(api.check_sketch_coverage(symbols, source, {}), [])

    def test_いまの参照スケッチを読める(self):
        # 置き場を取り違えると全部が「呼ばれていない」になる。読めていることだけを見る
        self.assertIn("catalogue", "\n".join(api.read_sketches(api.SKETCHES)))


STORED_SKETCH = """\
import mokume

final class Waves: Sketch {
    static var settings = SketchSettings(width: 960, height: 540, title: "waves")

    func draw() { background(0) }
}
"""

COMPUTED_SKETCH = """\
import mokume

final class Waves: Sketch {
    static var settings: SketchSettings {
        SketchSettings(width: 960, height: 540, title: "waves")
    }

    func draw() { background(0) }
}
"""


class 設定の手本の形(unittest.TestCase):
    """手本 (参照スケッチ・公開の説明文の例) の `settings` が、雛形と同じ計算型であること (#2256)。

    説明文 (`SketchSettings.frameRate`) は格納型を「代入が効かないのに効いたように見える」
    罠と名指しし、雛形も計算型なのに、参照スケッチ 31 本は格納型だった。読者は手本を
    写すので、警告された形を学ぶ。計算型なら同じ代入は組み立てで止まる。
    """

    def sketches(self, files):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        for name, text in files.items():
            Path(directory.name, name).write_text(text, encoding="utf-8")
        return Path(directory.name)

    def test_参照スケッチの格納型を名指す(self):
        directory = self.sketches({"Waves.swift": STORED_SKETCH, "Calm.swift": COMPUTED_SKETCH})
        problems = api.check_settings_form([], directory)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("Waves.swift:4", problems[0])
        self.assertIn("static var settings: SketchSettings {", problems[0])

    def test_複数行の格納型も型の注釈つきも_let_も見つける(self):
        for line in [
            "    static var settings = SketchSettings(\n        width: 960, height: 540)",
            "    static var settings: SketchSettings = SketchSettings()",
            "    static let settings = SketchSettings.fullScreen(2)",
            "    public static var settings = SketchSettings()",
            # 前置きの属性と、括弧を持つ修飾子
            "    nonisolated(unsafe) static var settings = SketchSettings()",
            "    @MainActor static var settings = SketchSettings()",
            "    private(set) static var settings: SketchSettings = SketchSettings()",
            # `static` を付けていない以前の書き方も、格納型なら同じく数える
            "    var settings = SketchSettings()",
            "    let settings = SketchSettings.fullScreen(2)",
        ]:
            with self.subTest(line=line):
                source = f"final class A: Sketch {{\n{line}\n    func draw() {{}}\n}}\n"
                directory = self.sketches({"A.swift": source})
                self.assertEqual(len(api.check_settings_form([], directory)), 1)

    def test_計算型の本体の中の局所変数は数えない(self):
        # `SketchSettings.fullScreen` の説明文の例と同じ形 (返す値へ代入して変える)
        source = """\
final class A: Sketch {
    static var settings: SketchSettings {
        var settings = SketchSettings.fullScreen(2)
        settings.frameRate = 30
        return settings
    }
    func draw() {
        let settings = 3
        print(settings)
    }
}
"""
        directory = self.sketches({"A.swift": source})
        self.assertEqual(api.check_settings_form([], directory), [])

    def test_文字列の中の波括弧で型の深さを見失わない(self):
        # 参照スケッチは断片 (Metal) を文字列で持つ。中の `struct … {` と `}` は対で閉じる
        source = '''\
final class A: Sketch {
    let fragment = """
        struct Values { float amount; };
        float4 paint(Fragment in) { return in.color; }
        """
    static var settings = SketchSettings()
}
'''
        directory = self.sketches({"A.swift": source})
        self.assertEqual(len(api.check_settings_form([], directory)), 1)

    def test_説明文の例の格納型を名指す(self):
        doc = (
            "動画を流す:\n\n```swift\nfinal class Overlay: Sketch {\n"
            "    static var settings = SketchSettings(width: 1280, height: 720)\n"
            "    func draw() {}\n}\n```"
        )
        problems = api.check_settings_form([symbol("createVideo(_:)", owner="Sketch", doc=doc)], self.sketches({}))
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("Sketch.createVideo(_:)", problems[0])

    def test_説明文の地の文と文脈の印は数えない(self):
        # 罠を名指す文 (`SketchSettings.frameRate`) と、面に出ない文脈の印 (`Image.swift`) は手本ではない
        doc = (
            "`static var settings = SketchSettings(…)` と持てば代入でき、変えられたように見える。\n\n"
            "<!-- example: 文脈 static var settings = SketchSettings(width: 400, height: 300) -->\n"
            "```swift\nimage(picture, 0, 0)\n```"
        )
        self.assertEqual(
            api.check_settings_form([symbol("image(_:_:_:)", owner="Sketch", doc=doc)], self.sketches({})),
            [])

    def test_いまの参照スケッチは計算型で揃っている(self):
        self.assertEqual(api.check_settings_form([], api.SKETCHES), [])


class 公開の口の種類(unittest.TestCase):
    """公開の口が種類の表に載り、シーンの記述は口ごとの検査に名前があること (#1670)。

    シーンの記述の口は `guard isDrawing` を口ごとに書いて守っていて、書き落とした口が
    黙った (#941・#1505・#1605)。表か照合が名前を取りこぼすと、同じ書き落としが黙って入る。
    """

    def test_表に無い口を名乗る(self):
        symbols = [symbol("fill(_:)", owner="Sketch"), symbol("blur(_:)", owner="Canvas")]
        problems = api.check_port_kinds(symbols, "", {"fill": api.DRAWING_STYLE})
        self.assertEqual(len(problems), 1)
        self.assertIn("blur", problems[0])
        self.assertIn("PORT_KINDS", problems[0])

    def test_シーンの記述は検査に名前が無ければ名乗る(self):
        symbols = [symbol("effects(_:)", owner="Canvas"), symbol("clip(_:_:_:_:)", owner="Sketch")]
        kinds = {"effects": api.SCENE, "clip": (api.SCENE, "理由")}
        problems = api.check_port_kinds(symbols, 'Mouth("clip", .clip) { $0.clip(0, 0, 8, 8) }', kinds)
        self.assertEqual(len(problems), 1)
        self.assertIn("effects", problems[0])
        self.assertIn(api.SCENE_TEST.name, problems[0])

    def test_SketchPart_の口も種類の表に載っているかを見る(self):
        """語彙は SketchPart に置いてある (#2616)。表に無い口を名乗れないと、書き落としが黙る。"""
        problems = api.check_port_kinds([symbol("blur(_:)", owner="SketchPart")], "", {})
        self.assertEqual(len(problems), 1)
        self.assertIn("blur", problems[0])

    def test_SketchPart_にしか無いシーンの記述も検査に名前を求める(self):
        """下の層に同名が無いと、数は上の層から取る。上の層を数えないと KeyError で落ちていた。"""
        symbols = [symbol("lights()", owner="SketchPart")]
        problems = api.check_port_kinds(symbols, "", {"lights": api.SCENE})
        self.assertEqual(len(problems), 1)
        self.assertIn("lights", problems[0])
        # 「公開の口が無い」ではなく「シーンの記述の検査に名前が無い」で名乗る
        self.assertIn(api.SCENE_TEST.name, problems[0])

    def test_シーンの記述でない口は検査に名前を求めない(self):
        symbols = [symbol("fill(_:)", owner="Sketch"), symbol("circle(_:_:_:)", owner="Canvas")]
        kinds = {"fill": api.DRAWING_STYLE, "circle": (api.FIGURE, "理由")}
        self.assertEqual(api.check_port_kinds(symbols, "", kinds), [])

    def test_コメントの中や名前の一部にだけある名前は数えない(self):
        symbols = [symbol("noLights()", owner="Canvas")]
        kinds = {"noLights": api.SCENE}
        for source in ["// $0.noLights()", "/* noLights */", "$0.noLightsAtAll()", "_noLights()"]:
            with self.subTest(source=source):
                self.assertEqual(len(api.check_port_kinds(symbols, source, kinds)), 1)
        self.assertEqual(api.check_port_kinds(symbols, "{ $0.noLights() }", kinds), [])

    def test_呼び出しの形でない名前は数えない(self):
        # 反証で見つかった形: 断片の文字列・列挙子・読んだ値・別の型の同名の口が、
        # 消した行の代わりに数えられていた
        symbols = [symbol("scale(_:_:)", owner="Canvas")]
        kinds = {"scale": api.SCENE}
        for source in ['let s = "values.scale"', "Mouth(\"x\", .scale)", "canvas.style.scale == 1",
                       "moved.scale(x: 2)", "scale(2, 3)"]:
            with self.subTest(source=source):
                self.assertEqual(len(api.check_port_kinds(symbols, source, kinds)), 1)
        for source in ["{ $0.scale(2, 3) }", "canvas.scale (2, 3)", "sketch.scale(2, 3)"]:
            with self.subTest(source=source):
                self.assertEqual(api.check_port_kinds(symbols, source, kinds), [])

    def test_多重定義の数だけ呼び出しを求める(self):
        symbols = [symbol("ambient(_:)", owner="Canvas", precise="a", parameters=["Color"]),
                   symbol("ambient(_:)", owner="Canvas", precise="b", parameters=["Float"]),
                   symbol("ambient(_:_:_:)", owner="Canvas", precise="c"),
                   symbol("ambient(_:)", owner="Sketch", precise="d")]
        kinds = {"ambient": api.SCENE}
        one = "{ $0.ambient(white) }"
        problems = api.check_port_kinds(symbols, one * 2, kinds)
        self.assertEqual(len(problems), 1)
        self.assertIn("2 本", problems[0])
        self.assertIn("3 本", problems[0])
        self.assertEqual(api.check_port_kinds(symbols, one * 3, kinds), [])

    def test_Canvasに無い口はSketchの多重定義で数える(self):
        symbols = [symbol("orbitControl(_:_:_:)", owner="Sketch")]
        kinds = {"orbitControl": api.SCENE}
        self.assertEqual(len(api.check_port_kinds(symbols, "", kinds)), 1)
        self.assertEqual(api.check_port_kinds(symbols, "$0.orbitControl()", kinds), [])

    def test_表に残った古い名前を名乗る(self):
        symbols = [symbol("fill(_:)", owner="Sketch")]
        kinds = {"fill": api.DRAWING_STYLE, "gone": api.SCENE}
        problems = api.check_port_kinds(symbols, "", kinds)
        self.assertEqual(len(problems), 1)
        self.assertIn("gone", problems[0])

    def test_種類の綴り違いを名乗る(self):
        symbols = [symbol("clip(_:_:_:_:)", owner="Sketch")]
        problems = api.check_port_kinds(symbols, "clip", {"clip": "シーン"})
        self.assertEqual(len(problems), 1)
        self.assertIn("シーン", problems[0])

    def test_Sketch_Canvas以外の型のメンバは見ない(self):
        symbols = [symbol("encodeForDisplay()", owner="RenderTarget")]
        self.assertEqual(api.check_port_kinds(symbols, "", {}), [])

    def test_図形でない種類の口も_VECTOR_ALSO_なら_SVG_の検査に名前を求める(self):
        """`pixels` は「読み取り」だが、ビューへの書き込みが画素を置く。種類で絞ると黙って見られない (#3139 の反証)。"""
        symbols = [symbol("pixels", owner="Canvas"), symbol("pixels", owner="Sketch")]
        kinds = {"pixels": api.READING}
        also = {"pixels": "ビューへの書き込みが画素を置く"}
        problems = api.check_vector_ports(symbols, "", kinds, {}, also)
        self.assertEqual(len(problems), 1)
        self.assertIn("pixels", problems[0])
        # 値の使い方 (関数の呼び出しでなく) でも、口を呼んだと数える
        self.assertEqual(api.check_vector_ports(symbols, "{ $0.pixels[1, 1] = c }", kinds, {}, also), [])
        self.assertEqual(api.check_vector_ports(symbols, "{ canvas.pixels.fill(c) }", kinds, {}, also), [])
        # 名前の一部や、コメントの中は数えない
        for source in ["// $0.pixels.fill(c)", "$0.pixelsPerRow", "mypixels"]:
            with self.subTest(source=source):
                self.assertEqual(len(api.check_vector_ports(symbols, source, kinds, {}, also)), 1)
        # 種類が「読み取り」のままで VECTOR_ALSO に載せなければ、これまでどおり見ない
        self.assertEqual(api.check_vector_ports(symbols, "", kinds, {}, {}), [])

    def test_VECTOR_ALSO_は理由なしでは載せられず_古い名前も名乗る(self):
        symbols = [symbol("pixels", owner="Canvas")]
        kinds = {"pixels": api.READING}
        problems = api.check_vector_ports(symbols, "$0.pixels", kinds, {}, {"pixels": " ", "gone": "理由"})
        self.assertEqual(len(problems), 2)
        self.assertTrue(any("理由なし" in p for p in problems))
        self.assertTrue(any("gone" in p for p in problems))

    def test_いまの_VECTOR_ALSO_は表の口を指す(self):
        for base, reason in api.VECTOR_ALSO.items():
            with self.subTest(base=base):
                self.assertIn(base, api.PORT_KINDS)
                self.assertTrue(reason.strip())

    def test_いまの検査を読める(self):
        # 置き場を取り違えると、シーンの記述が全部「名前が無い」になる
        self.assertIn("SceneOutsideFrameTests", api.SCENE_TEST.read_text(encoding="utf-8"))

    def test_いまの表の種類はどれも正しい綴り(self):
        for base, entry in api.PORT_KINDS.items():
            with self.subTest(base=base):
                self.assertIn(api.port_kind(entry), api.PORT_KIND_NAMES)

class 読むものが無いときの名乗り(unittest.TestCase):
    """**出ていないのか中身が違うのかを、落ちた側の文面で分ける** (#1308)。

    どの状態でも同じ 1 文を出していたので、打った人は次に何を直すのか分からなかった。
    4 つの状態はどれも「公開シンボルが 0 個」として現れるので、文面が唯一の手掛かりになる。
    """

    def check(self, graphs, module="MokumeCore"):
        return subprocess.run(
            ["python3", str(SCRIPT), "check", "--graphs", str(graphs), "--module", module],
            capture_output=True, text=True)

    def test_置き場そのものが無い(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.check(Path(directory) / "まだ無い")
            self.assertEqual(result.returncode, 1)
            self.assertIn("シンボルグラフの置き場が無い", result.stderr)

    def test_置き場は在るがグラフが出ていない(self):
        with tempfile.TemporaryDirectory() as directory:
            result = self.check(directory)
            self.assertEqual(result.returncode, 1)
            self.assertIn("シンボルグラフが 1 本も出ていない", result.stderr)

    def test_別のモジュールのグラフしか無ければ在るものを並べる(self):
        with tempfile.TemporaryDirectory() as directory:
            (Path(directory) / "MokumeMacros.symbols.json").write_text(
                json.dumps({"symbols": [symbol("draw()", owner="Sketch")]}), encoding="utf-8")
            result = self.check(directory)
            self.assertEqual(result.returncode, 1)
            self.assertIn("MokumeCore のシンボルグラフが無い", result.stderr)
            self.assertIn("MokumeMacros", result.stderr)

    def test_グラフは出ているが公開シンボルが無い(self):
        with tempfile.TemporaryDirectory() as directory:
            hidden = symbol("draw()", owner="Sketch")
            hidden["accessLevel"] = "internal"
            (Path(directory) / "MokumeCore.symbols.json").write_text(
                json.dumps({"symbols": [hidden]}), encoding="utf-8")
            result = self.check(directory)
            self.assertEqual(result.returncode, 1)
            self.assertIn("公開シンボルが 1 つも無い", result.stderr)


if __name__ == "__main__":
    unittest.main()
