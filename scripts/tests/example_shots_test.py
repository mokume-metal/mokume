#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""scripts/example-shots.py の検査 (#480 / #481)。

固定するのは 4 つで、どれも破れ方が無言である。

- **囲みの外を壊さない** — 撮り直しが人の書いた説明を消したら、消えたことに
  気付けるのは公開された面を読んだときになる
- **書き戻しがべき等** — 初回・撮り直し・中断後の再実行が同じ結果になること。
  ここが崩れると、撮るたびに差分が出て「絵が変わった」と見分けが付かなくなる
- **例を書き換えたのに撮り直していない状態を赤くする** — 絵と例が食い違ったまま
  公開されるのが、この仕組みでいちばん困る壊れ方
- **反転しても見分けが付かない絵の言い方** (#481) — 境目の当て方と、黙らせた軸の
  扱いをここで固定する。**絵を撮らずに検められる**ように、判定は純関数へ切ってある
- **包み方が、組めることを見る側と同じである** (#667) — 段を見分けること・`文脈` を
  渡すこと・型の段を落とすこと・例の `import` を先頭へ集めること (#2216)。ここが
  食い違うと、組める例が撮れない (あるいはその逆) という無言の穴が空く
- **台帳が撮った版を持たない** (#671) — 持っていた頃は撮るたびに全数の行が動き、絵を
  数枚足す PR が台帳 163 行を巻き込んでいた。古い形を読めることと、それを名乗って
  落とすこともここで固定する
- **撮るのに要る道具が無ければ、組む前に名乗って止まる** (#1598) — 止まり方が
  「全部を撮り終えた後の traceback」だと、何が足りないかも入れ方も出ない。見るだけの
  既定の実行が道具を探さないことも、ここで固定する

- **公開メンバが例か宣言を持つ** (#2116) — 例も撮れない宣言も無い口を
  ファイルと行つきで名指しして赤にすること・拾えた口が 0 なら赤にすること。**どれも壊れ方が無言**で、
  緩むと例の無い口が黙って増える。「後で撮る」の印 (鍵を持たない人用) の扱いもここで固定する

- **前後の木の描き比べ** (#1986) — 画素の数え方・両方の木に在る絵だけを比べること・
  名指しの形・警告だけで止めないこと・head のハッシュが記録の `image=` と一致した絵だけを
  名指しから外すこと (#3445。一致しない・`image=` の無い絵は残す)。**実装だけが変わって絵が古くなっても機械が何も
  言わない**のが、これを足した理由で、ここが緩むと無言に戻る

- **動く絵が動いているか** (#2117) — 全フレームが同じ絵の動きを名指しして、上げる前に
  止めること・止まる区間が一部なら通すこと・下限の当て方・`still=<理由>` で黙らせること。
  **止まった GIF は見比べても気付けない**のが足した理由で、緩むと止まった絵が黙って上がる

- **撮り直しで URL が動かない** (#3459) — 画素が同じ絵は上げず、説明文の URL を 1 文字も
  動かさないこと・変わった絵だけが上げ直されること。上げ先は呼ぶたびに別の URL を返す
  偽物で、Gyazo が同じ画素に同じ URL を返す性質が破れた状態を作る。**撮るたびに全数の
  URL が動く**のが足した理由で、緩むと撮り直す PR ごとに説明文の URL が全数 diff に出る

実行は make hooks-test (CI もこれを呼ぶ)。
"""

import contextlib
import dataclasses
import importlib.util
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "example-shots.py"


def _load():
    spec = importlib.util.spec_from_file_location("example_shots", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    # dataclass は自分のモジュールを sys.modules から引くので、登録してから読む
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


shots = _load()

SOURCE = """\
// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

extension Sketch {
    /// 円を塗る。
    ///
    /// ```swift
    /// circle(200, 150, 160)
    /// ```
    /// <!-- shot: 中央の橙色の円 -->
    /// <!-- /shot -->
    ///
    /// 直径を変えても中心は動かない。
    ///
    /// ```swift
    /// circle(200, 150, 80)
    /// ```
    /// <!-- shot: 中央の小さな円 -->
    /// <!-- /shot -->
    public func circle() {}
}
"""


# `setup()` を持つ例。絵を作る口はどれも投げるので、この段が撮れないと画像の口には
# 1 枚も絵が付けられない (#667)
MEMBER_SOURCE = """\
// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

extension Sketch {
    /// 描き場所を作る。
    ///
    /// <!-- example: 文脈 var pad: Canvas! -->
    /// ```swift
    /// func setup() {
    ///     pad = try! createGraphics(64, 64)
    /// }
    ///
    /// func draw() {
    ///     image(pad, 0, 0)
    /// }
    /// ```
    /// <!-- shot: 左上に置かれた描き場所 -->
    /// <!-- /shot -->
    public func createGraphics() {}
}
"""

# 自分で `settings` を宣言するメンバの段の例 (#2229)。撮る側も `settings` を足すと、
# 組める側は通るのに撮る側だけが `invalid redeclaration of 'settings'` で止まる
SETTINGS_SOURCE = """\
// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

extension Sketch {
    /// ウィンドウの大きさを例が自分で決める。
    ///
    /// ```swift
    /// static var settings: SketchSettings { SketchSettings(width: 400, height: 300) }
    /// func draw() { circle(200, 150, 60) }
    /// ```
    /// <!-- shot: 中央の円 -->
    /// <!-- /shot -->
    public func sized() {}
}
"""

# 型の宣言から始まる例。`enum` に包まれて Sketch にならないので撮れない
TYPE_SOURCE = """\
// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

extension Sketch {
    /// 設定を持つ。
    ///
    /// ```swift
    /// struct Knob {
    ///     var size: Float
    /// }
    /// ```
    /// <!-- shot: 撮れないはずの例 -->
    /// <!-- /shot -->
    public func knob() {}
}
"""


class ExampleShotsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        (self.root / "Sources").mkdir()
        self.path = self.root / "Sources" / "Sketch.swift"
        self.path.write_text(SOURCE, encoding="utf-8")

    def collect(self):
        return shots.collect(self.root)

    def check(self):
        """検査を走らせる。**印字は伏せる** (#1098)。

        `check()` は問題の一覧を返すついでに `例の絵: N 本` を印字するので、伏せずに
        呼ぶと雛形の 2 本が make ci-check のログへ出る — 本物 (169 本) と行の形が同じで
        見分けが付かない。出力そのものを検める側は self.check_output を読む。
        """
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            problems = shots.check(self.collect())
        self.check_output = out.getvalue()
        return problems

    def test_囲みと直前の例を拾う(self):
        found = self.collect()
        self.assertEqual(len(found), 2)
        self.assertEqual(found[0].alt, "中央の橙色の円")
        self.assertEqual(found[0].snippet, ["circle(200, 150, 160)"])
        self.assertEqual([shot.index for shot in found], [1, 2])
        self.assertEqual(found[0].width, 400)
        self.assertFalse(found[0].is_motion)

    def test_撮影設定を読む(self):
        self.path.write_text(
            SOURCE.replace("<!-- shot: 中央の橙色の円 -->", "<!-- shot: 動く円 | frames=30 size=200x200 -->"),
            encoding="utf-8",
        )
        found = self.collect()
        self.assertTrue(found[0].is_motion)
        self.assertEqual((found[0].width, found[0].height, found[0].frames), (200, 200, 30))

    def test_指紋はスニペットで変わり説明文では変わらない(self):
        before = self.collect()[0].fingerprint
        self.path.write_text(SOURCE.replace("直径を変えても中心は動かない。", "別の言い方。"), encoding="utf-8")
        self.assertEqual(self.collect()[0].fingerprint, before)
        self.path.write_text(SOURCE.replace("circle(200, 150, 160)", "circle(200, 150, 161)"), encoding="utf-8")
        self.assertNotEqual(self.collect()[0].fingerprint, before)

    def write_back(self, found=None):
        found = found or self.collect()
        urls = {shot.name: f"https://example.invalid/{shot.name}.png" for shot in found}
        return shots.write_back(self.root, found, urls)

    def test_書き戻しは囲みの中と記録だけを書く(self):
        self.write_back()
        text = self.path.read_text(encoding="utf-8")
        self.assertIn("/// ![中央の橙色の円](https://example.invalid/", text)
        self.assertIn("// shot: 1 snippet=", text)
        self.assertIn("// shot: 2 snippet=", text)
        # 囲みの外の文章は 1 文字も動かない
        self.assertIn("/// 直径を変えても中心は動かない。", text)
        self.assertIn("/// 円を塗る。", text)
        self.assertIn("    public func circle() {}", text)

    def test_台帳の行は撮った版を持たない(self):
        """#671。`taken=` を書いていた頃は、撮るたびに全数の行が動いていた。"""
        self.write_back()
        records = [
            line.strip()
            for line in self.path.read_text(encoding="utf-8").split("\n")
            if line.strip().startswith("// shot:")
        ]
        self.assertEqual(len(records), 2, records)
        for record in records:
            self.assertNotIn("taken=", record, record)
            self.assertRegex(record, r"^// shot: \d+ snippet=[0-9a-f]{8}$")

    def test_見ていないことを出力が名乗る(self):
        """#671。数を出せないなら、境目を 1 行で言う。"""
        self.write_back()
        self.check()
        text = self.check_output
        self.assertIn("実装が変わって絵が古くなっているかは、ここでは見ていない", text)
        self.assertIn("render-pr が前後の描画で名指しする", text)
        self.assertNotIn("撮影後に実装が動いている", text)
        self.assertNotIn("撮った版を辿れなかった", text)

    def test_書き戻しはべき等(self):
        self.write_back()
        once = self.path.read_text(encoding="utf-8")
        self.assertEqual(self.write_back(), 0, "2 回目は書き換えが起きないはず")
        self.assertEqual(self.path.read_text(encoding="utf-8"), once)

    def test_撮った後は検査が通る(self):
        self.write_back()
        self.assertEqual(self.check(), [])

    def test_例を書き換えたのに撮り直していなければ赤い(self):
        self.write_back()
        text = self.path.read_text(encoding="utf-8").replace("circle(200, 150, 160)", "circle(200, 150, 200)")
        self.path.write_text(text, encoding="utf-8")
        problems = self.check()
        self.assertTrue(any("撮り直していない" in problem for problem in problems), problems)

    def test_一文の説明が空なら赤い(self):
        self.path.write_text(SOURCE.replace("<!-- shot: 中央の橙色の円 -->", "<!-- shot: -->"), encoding="utf-8")
        problems = self.check()
        self.assertTrue(any("一文の説明が空" in problem for problem in problems), problems)

    def test_例の塊が無ければ赤い(self):
        self.path.write_text(
            SOURCE.replace("    /// ```swift\n    /// circle(200, 150, 160)\n    /// ```\n", ""),
            encoding="utf-8",
        )
        problems = self.check()
        self.assertTrue(any("```swift の塊が無い" in problem for problem in problems), problems)

    def test_囲みが閉じていなければ落ちる(self):
        self.path.write_text(SOURCE.replace("    /// <!-- /shot -->\n", "", 1), encoding="utf-8")
        with self.assertRaises(SystemExit):
            self.collect()

    def test_生成した実行ファイルは全部の例を持つ(self):
        found = self.collect()
        package = self.root / "generated"
        shots.generate(self.root, found, package)
        body = (package / "Sources" / "example-shots" / "Shots.swift").read_text(encoding="utf-8")
        for shot in found:
            self.assertIn(f"final class {shots._type_name(shot)}: Sketch {{", body)
            self.assertIn(shot.snippet[0], body)
        # **実行ファイルは 1 つ。** 1 例 1 ターゲットにするとビルドが現実的でなくなる
        self.assertEqual(
            (package / "Package.swift").read_text(encoding="utf-8").count(".executableTarget"), 1
        )

    def test_例の実体は実行の文脈の中で作る(self):
        """`HeadlessRun` は `@autoclosure` の引数を、実行を組み立てた後に評価する。実体を先に作って渡すと、
        例の `init` の `width` や `loadImage` が働かない (#4183)。先に `any Sketch` へ畳むと組めない (#4323)。"""
        found = self.collect()
        body = self.generated(found, "Catalogue.swift")
        for shot in found:
            kind = shots._type_name(shot)
            self.assertIn(
                f'    ("{shot.name}", {shot.frames}, {{ gpu in try HeadlessRun({kind}(), gpu: gpu) }}),', body
            )
            self.assertEqual(body.count(f"{kind}()"), 1, body)
        self.assertNotIn("any Sketch", body)

    def test_生成した入口は失敗を名乗って落ち_裸のtryを持たない(self):
        # **裸の top-level `try` は Swift ランタイムの既定処理 (trap) へ落ちる** (#2541)。
        # 入口の失敗は何が足りないかを名乗って exit(1) で終わる (規範は Sketches/main.swift の exitReporting)
        found = self.collect()
        package = self.root / "generated"
        shots.generate(self.root, found, package)
        main = (package / "Sources" / "example-shots" / "main.swift").read_text(encoding="utf-8")
        tries = 0
        for line in main.splitlines():
            stripped = line.strip()
            if stripped.startswith("//") or not re.search(r"\btry\b", stripped):
                continue
            tries += 1
            # 字下げの外 (= do の外) に try が無い
            self.assertTrue(line[:1].isspace(), f"do の外に try が残っている: {stripped}")
        self.assertGreater(tries, 0, "try を含む行が 1 つも無い — 検査が空回りしている")
        self.assertRegex(main, r"(?m)^do \{$")
        self.assertRegex(main, r"(?m)^\} catch \{$")
        # catch の中で、標準エラーへ失敗の中身を書き、exit(1) で終わる
        handler = main[main.index("} catch {"):]
        self.assertIn("FileHandle.standardError.write", handler)
        self.assertIn("\\(error)", handler)
        self.assertIn("exit(1)", handler)

    def test_例のimportは重ねずに生成物の先頭へ集める(self):
        """#2216。2 本の例が同じ `import` を書いても、先頭には 1 回だけ出る。"""
        self.path.write_text(
            SOURCE.replace("    /// circle(200, 150, ", "    /// import Foundation\n    /// circle(200, 150, "),
            encoding="utf-8",
        )
        found = self.collect()
        self.assertEqual([shot.snippet[0] for shot in found], ["import Foundation"] * 2)
        package = self.root / "generated"
        shots.generate(self.root, found, package)
        body = (package / "Sources" / "example-shots" / "Shots.swift").read_text(encoding="utf-8")
        self.assertEqual(body.count("import Foundation"), 1, body)
        self.assertLess(body.index("import Foundation"), body.index("final class "), body)

    def generated(self, found, name="Shots.swift"):
        package = self.root / "generated"
        shots.generate(self.root, found, package)
        return (package / "Sources" / "example-shots" / name).read_text(encoding="utf-8")

    def test_settingsを宣言する例は例の宣言で組む(self):
        """#2229 の 1。撮る側が自分の `settings` も足すと、同じ型に 2 つ並んで組めない。"""
        self.path.write_text(SETTINGS_SOURCE, encoding="utf-8")
        body = self.generated(self.collect())
        self.assertIn("    static var settings: SketchSettings { SketchSettings(width: 400, height: 300) }", body)
        self.assertEqual(body.count("var settings"), 1, body)

    def test_同じ指紋の例は1本にまとめて組む(self):
        """#2229 の 3。型の名前は指紋から採るので、同じ指紋を 2 本書くと同じ名前の型が
        2 つできて組めない。指紋が同じなら絵も同じなので、1 本にまとめる。"""
        self.path.write_text(SOURCE.replace("circle(200, 150, 80)", "circle(200, 150, 160)"), encoding="utf-8")
        found = self.collect()
        self.assertEqual(len(found), 2)
        self.assertEqual(found[0].fingerprint, found[1].fingerprint)
        body = self.generated(found)
        self.assertEqual(body.count(f"final class {shots._type_name(found[0])}: Sketch {{"), 1, body)
        catalogue = self.generated(found, "Catalogue.swift")
        self.assertEqual(catalogue.count(f'("{found[0].name}", '), 1, catalogue)

    def with_skip_mark(self, text):
        """1 本目の例に `組めない` の印を付ける。**指紋は動かない** (印は文脈ではない)。"""
        return text.replace(
            "    /// ```swift\n    /// circle(200, 150, 160)",
            "    /// <!-- example: 組めない 試しの理由 -->\n    /// ```swift\n    /// circle(200, 150, 160)",
        )

    def test_組めない印と絵の囲みを両方持つ例は検査が名指しして赤い(self):
        """#2229 の 2。撮った後に印を足しても指紋は動かないので、印を読まなければ緑のまま。"""
        self.write_back()
        self.path.write_text(self.with_skip_mark(self.path.read_text(encoding="utf-8")), encoding="utf-8")
        found = self.collect()
        problems = self.check()
        named = [problem for problem in problems if "組めない" in problem]
        self.assertEqual(len(named), 1, problems)
        self.assertTrue(named[0].startswith(f"{found[0].where}:"), named)

    def test_組めない印と絵の囲みを両方持つ例は組む前に名乗って止まる(self):
        """Swift のエラーで全体が止まると、どの例かが名指しされない。"""
        self.path.write_text(self.with_skip_mark(SOURCE), encoding="utf-8")
        found = self.collect()
        with self.assertRaises(SystemExit) as caught:
            shots.generate(self.root, found, self.root / "generated")
        self.assertIn(found[0].where, str(caught.exception))
        self.assertIn("組めない", str(caught.exception))


    # ---------------------------------------------------------------- 包み方 (#667)

    def test_メンバの段の例も撮れる(self):
        """`setup()` を書いた例が、Sketch として組める形で生成物へ入る。"""
        self.path.write_text(MEMBER_SOURCE, encoding="utf-8")
        found = self.collect()
        self.assertEqual(len(found), 1)
        package = self.root / "generated"
        shots.generate(self.root, found, package)
        body = (package / "Sources" / "example-shots" / "Shots.swift").read_text(encoding="utf-8")
        # 段が本体に固定されていれば `func setup()` が draw() の中へ入って組めなくなる
        self.assertIn("func setup() {", body)
        self.assertNotIn("func draw() {\n        func setup()", body)

    def test_文脈の宣言が生成物へ入る(self):
        self.path.write_text(MEMBER_SOURCE, encoding="utf-8")
        found = self.collect()
        self.assertEqual(found[0].context, ["var pad: Canvas!"])
        package = self.root / "generated"
        shots.generate(self.root, found, package)
        body = (package / "Sources" / "example-shots" / "Shots.swift").read_text(encoding="utf-8")
        self.assertIn("var pad: Canvas!", body)

    def test_型の段は名乗って落ちる(self):
        """`enum` に包まれると Sketch にならないので、走らせようがない。"""
        self.path.write_text(TYPE_SOURCE, encoding="utf-8")
        with self.assertRaises(SystemExit) as caught:
            shots.generate(self.root, self.collect(), self.root / "generated")
        self.assertIn("型の段", str(caught.exception))

    def test_文脈が無ければ指紋は文脈を足す前のまま(self):
        """**この 2 つの値は、文脈を材料に足す前 (#667 より前) に採ったものである。**

        空の文脈でも材料に鍵を置くと JSON が変わり、文脈を持たない既存の絵が
        全部「撮り直し」になる — 公開済みの URL がすべて差し替わるということでもある。
        だから値そのものを留めておく。
        """
        self.assertEqual([shot.fingerprint for shot in self.collect()], ["0325b69b", "03251561"])
        self.assertEqual([shot.context for shot in self.collect()], [[], []])

    def test_文脈を書けば指紋が動く(self):
        """文脈は絵を変えうるので、書き換えたら撮り直しが要る。"""
        self.path.write_text(MEMBER_SOURCE, encoding="utf-8")
        with_context = self.collect()[0]
        self.assertEqual(with_context.context, ["var pad: Canvas!"])
        other = self.path.read_text(encoding="utf-8").replace(
            "var pad: Canvas!", "var pad: Canvas! = nil")
        self.path.write_text(other, encoding="utf-8")
        self.assertNotEqual(self.collect()[0].fingerprint, with_context.fingerprint)

    def test_黙らせる軸を読み並びを揃える(self):
        self.path.write_text(
            SOURCE.replace("<!-- shot: 中央の橙色の円 -->", "<!-- shot: 中央の円 | symmetric=yx -->"),
            encoding="utf-8",
        )
        self.assertEqual(self.collect()[0].symmetric, "xy")

    def test_知らない軸は名乗って落ちる(self):
        self.path.write_text(
            SOURCE.replace("<!-- shot: 中央の橙色の円 -->", "<!-- shot: 中央の円 | symmetric=z -->"),
            encoding="utf-8",
        )
        with self.assertRaises(ValueError):
            self.collect()

    def test_黙らせる軸は指紋を動かさない(self):
        # **黙らせる指定を足しても絵は 1 画素も変わらない。** 指紋が動くと撮り直しを
        # 迫られ、「対称だと分かった」と書くだけで全部撮り直す羽目になる
        before = self.collect()[0].fingerprint
        self.path.write_text(
            SOURCE.replace("<!-- shot: 中央の橙色の円 -->", "<!-- shot: 中央の橙色の円 | symmetric=xy -->"),
            encoding="utf-8",
        )
        self.assertEqual(self.collect()[0].fingerprint, before)

    def test_見分けが付かない軸だけを言う(self):
        limit = shots.INDISTINGUISHABLE
        lines = shots.mirror_warnings(
            "shot-1", "Sketch.swift:10", {"x": limit, "y": limit + 0.01}, ""
        )
        self.assertEqual(len(lines), 1)
        self.assertIn("x 軸", lines[0])
        self.assertIn("symmetric=x", lines[0])

    def test_黙らせた軸は数えない(self):
        self.assertEqual(
            shots.mirror_warnings("shot-1", "Sketch.swift:10", {"x": 0.0, "y": 0.0}, "xy"), []
        )

    def test_実物のソースの囲みが揃っている(self):
        result = subprocess.run(
            ["python3", str(SCRIPT)], cwd=REPO, capture_output=True, text=True
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


def write_png(path: Path, rows: list[list[tuple[int, int, int, int]]], filter_kind: int = 0,
              rgb: bool = False) -> None:
    """8 bit の PNG を書く (zlib だけ。絵を描かずに、比べる側を検めるため)。

    `filter_kind` は行の差分符号 (0 None / 1 Sub / 2 Up / 3 Average / 4 Paeth) — 本物の
    PNG は行ごとに符号を選ぶので、読む側が全部を戻せることを固定するのに使う。
    """

    def chunk(kind: bytes, body: bytes) -> bytes:
        crc = zlib.crc32(kind + body) & 0xFFFFFFFF
        return len(body).to_bytes(4, "big") + kind + body + crc.to_bytes(4, "big")

    step = 3 if rgb else 4
    height, width = len(rows), len(rows[0])
    lines = [bytes(c for pixel in row for c in pixel[:step]) for row in rows]
    out, previous = [], bytes(len(lines[0]))
    for line in lines:
        filtered = bytearray()
        for i, value in enumerate(line):
            left = line[i - step] if i >= step else 0
            up = previous[i]
            corner = previous[i - step] if i >= step else 0
            if filter_kind == 1:
                predicted = left
            elif filter_kind == 2:
                predicted = up
            elif filter_kind == 3:
                predicted = (left + up) >> 1
            elif filter_kind == 4:
                estimate = left + up - corner
                da, db, dc = abs(estimate - left), abs(estimate - up), abs(estimate - corner)
                predicted = left if da <= db and da <= dc else up if db <= dc else corner
            else:
                predicted = 0
            filtered.append((value - predicted) & 255)
        out.append(bytes([filter_kind]) + bytes(filtered))
        previous = line
    header = width.to_bytes(4, "big") + height.to_bytes(4, "big") + bytes([8, 2 if rgb else 6, 0, 0, 0])
    path.write_bytes(
        b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(b"".join(out)))
        + chunk(b"IEND", b"")
    )


GREY = (128, 128, 128, 255)


def grey_rows(width=4, height=3, changed=None):
    """灰色一面の絵。`changed` は {(x, y): 画素} で上書きする。"""
    rows = [[GREY] * width for _ in range(height)]
    for (x, y), pixel in (changed or {}).items():
        rows[y][x] = pixel
    return rows


class DifferenceStatsTest(unittest.TestCase):
    """差の絵 (`|a - b|`) から、違う画素の数と最大の差を数える。ffmpeg は要らない。"""

    def test_差が無ければ_0_と_0(self):
        self.assertEqual(shots.difference_stats(bytes(4 * 6)), (0, 0))

    def test_1_画素の_1_階調も数える(self):
        # #1454 の shadows(_:) は、最大 1 階調の違いだった。閾値で落とさない
        diff = bytearray(4 * 6)
        diff[4 * 2 + 1] = 1
        self.assertEqual(shots.difference_stats(bytes(diff)), (1, 1))

    def test_同じ画素の複数の成分は_1_画素と数える(self):
        diff = bytearray(4 * 6)
        diff[0:3] = bytes([10, 20, 30])  # 1 画素の 3 成分
        diff[4 * 5 + 3] = 255  # 別の 1 画素 (alpha)
        self.assertEqual(shots.difference_stats(bytes(diff)), (2, 255))

    def test_最大の差を言う(self):
        diff = bytearray(4 * 3)
        diff[0], diff[4], diff[8] = 3, 9, 5
        self.assertEqual(shots.difference_stats(bytes(diff)), (3, 9))

    def test_画素に割り切れない長さは落ちる(self):
        with self.assertRaises(ValueError):
            shots.difference_stats(bytes(7))


class DecodeTest(unittest.TestCase):
    """PNG を自前で読む (#1986 の時点で専用機に ffmpeg が無かったため・#2009 で入った後も頼らない)。符号の全種と、読めない形の名乗り。"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)

    def rows(self):
        # 行と列で値が動く絵。符号の取り違えが画素に出る
        return [[(x * 37 % 256, y * 91 % 256, (x * y * 13) % 256, 255 - x) for x in range(7)] for y in range(5)]

    def test_符号の全種を戻せる(self):
        rows = self.rows()
        expected = bytes(c for row in rows for pixel in row for c in pixel)
        for kind in range(5):
            with self.subTest(filter=kind):
                path = self.dir / f"f{kind}.png"
                write_png(path, rows, filter_kind=kind)
                size, pixels = shots.decode_rgba(path)
                self.assertEqual((size, pixels), ((7, 5), expected))

    def test_RGB_は_alpha_255_の_RGBA_として読む(self):
        path = self.dir / "rgb.png"
        write_png(path, grey_rows(2, 2), rgb=True)
        _, pixels = shots.decode_rgba(path)
        self.assertEqual(pixels, bytes(GREY) * 4)

    def test_符号が違うだけの_2_枚は画素が同じと言う(self):
        a, b = self.dir / "a.png", self.dir / "b.png"
        write_png(a, self.rows(), filter_kind=1)
        write_png(b, self.rows(), filter_kind=4)
        self.assertNotEqual(a.read_bytes(), b.read_bytes())
        self.assertEqual(shots.image_difference(a, b), (0, 35, 0))

    def test_読めない形は名乗って落ちる(self):
        path = self.dir / "gray.png"
        write_png(path, grey_rows(2, 2))
        data = bytearray(path.read_bytes())
        data[24] = 16  # IHDR のビット深度を 16 にする
        path.write_bytes(bytes(data))
        with self.assertRaises(SystemExit) as caught:
            shots.decode_rgba(path)
        self.assertIn("読めない形", str(caught.exception))

    def test_PNG_でないものは名乗って落ちる(self):
        path = self.dir / "x.png"
        path.write_bytes(b"not a png")
        with self.assertRaises(SystemExit):
            shots.decode_rgba(path)


class DriftTest(unittest.TestCase):
    """前後の木で例の絵を描き比べて名指しする (#1986)。"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        (self.root / "Sources").mkdir()
        (self.root / "Sources" / "Sketch.swift").write_text(SOURCE, encoding="utf-8")
        self.shots = shots.collect(self.root)
        self.base_out, self.head_out = self.root / "base", self.root / "head"
        self.base_out.mkdir()
        self.head_out.mkdir()

    def put(self, shot, base_rows, head_rows):
        write_png(self.base_out / f"{shot.name}.png", base_rows)
        write_png(self.head_out / f"{shot.name}.png", head_rows)

    # ---- 比べる

    def test_同じ絵は名指ししない(self):
        for shot in self.shots:
            self.put(shot, grey_rows(), grey_rows())
        compared, drifts, skipped = shots.compare_trees(self.shots, self.shots, self.base_out, self.head_out)
        self.assertEqual((compared, drifts, skipped), (2, [], []))

    def test_バイトが同じ_PNG_は復号せずに同じと言う(self):
        shot = self.shots[0]
        self.put(shot, grey_rows(), grey_rows())
        with mock.patch.object(subprocess, "run", side_effect=AssertionError("ffmpeg を呼んだ")):
            self.assertIsNone(shots.measure_drift(self.base_out, self.head_out, shot))

    def test_画素が変わった絵だけを数と最大の差つきで名指しする(self):
        first, second = self.shots
        self.put(first, grey_rows(), grey_rows(changed={(1, 1): (128, 130, 128, 255)}))
        self.put(second, grey_rows(), grey_rows())
        compared, drifts, _ = shots.compare_trees(self.shots, self.shots, self.base_out, self.head_out)
        self.assertEqual(compared, 2)
        self.assertEqual([d.shot.name for d in drifts], [first.name])
        self.assertEqual((drifts[0].pixels, drifts[0].total, drifts[0].largest), (1, 12, 2))

    def test_色の成分が複数違っても_1_画素(self):
        shot = self.shots[0]
        self.put(shot, grey_rows(), grey_rows(changed={(0, 0): (0, 0, 0, 255)}))
        drift = shots.measure_drift(self.base_out, self.head_out, shot)
        self.assertEqual((drift.pixels, drift.largest), (1, 128))

    def test_動きは連番を1枚ずつ比べて違う枚数を言う(self):
        source = SOURCE.replace("<!-- shot: 中央の橙色の円 -->", "<!-- shot: 中央の橙色の円 | frames=3 -->")
        (self.root / "Sources" / "Sketch.swift").write_text(source, encoding="utf-8")
        motion = next(s for s in shots.collect(self.root) if s.is_motion)
        for index in range(3):
            name = f"f.{index:04d}.png"
            for out in (self.base_out, self.head_out):
                (out / motion.name).mkdir(exist_ok=True)
            write_png(self.base_out / motion.name / name, grey_rows())
            moved = {(0, 0): (0, 0, 0, 255)} if index == 1 else None
            write_png(self.head_out / motion.name / name, grey_rows(changed=moved))
        drift = shots.measure_drift(self.base_out, self.head_out, motion)
        self.assertEqual((drift.frames, drift.pixels, drift.total), (1, 1, 36))

    def test_両方の木に在る絵だけを比べる(self):
        """例そのものが書き換わった絵は指紋が変わる。それは check の領分で、ここでは数えない。"""
        edited = SOURCE.replace("circle(200, 150, 80)", "circle(200, 150, 90)")
        (self.root / "Sources" / "Sketch.swift").write_text(edited, encoding="utf-8")
        head = shots.collect(self.root)
        asked = []

        def measure(base_out, head_out, shot):
            asked.append(shot.name)
            return None

        compared, *_ = shots.compare_trees(self.shots, head, self.base_out, self.head_out, measure)
        # 1 本目 (円 160) は両方に在り、2 本目 (円 80 → 90) は head にしか無い
        self.assertEqual(compared, 1)
        self.assertEqual(asked, [self.shots[0].name])

    def test_大きさが前後で違う絵は止めずに全画素違うと名指しする(self):
        """止めると起点が進まず、次の回も同じ区間で落ち続ける (#4246)。"""
        shot = self.shots[0]
        write_png(self.base_out / f"{shot.name}.png", grey_rows(4, 3))
        write_png(self.head_out / f"{shot.name}.png", grey_rows(2, 2))
        drift = shots.measure_drift(self.base_out, self.head_out, shot)
        self.assertEqual((drift.pixels, drift.total, drift.largest), (4, 4, 255))
        # 画素のずれと取り違えないよう、大きさの違いを名指しの行と要約の表に出す
        self.assertEqual(drift.resized, ((4, 3), (2, 2)))
        self.assertIn("大きさ 4×3 → 2×2", shots.drift_message(drift))
        self.assertIn("大きさ 4×3 → 2×2", shots.drift_summary(1, [drift], {}, "BASE"))

    # ---- base は base の木の撮る道具で描く (#4246)

    def run_drift(self, base_writes, record=None):
        """`drift()` を GPU なしで回す。base の木のスクリプトを起こす呼び出しだけが `base_writes` の絵を書く。"""
        calls, rendered = [], []

        def run(argv, **kwargs):
            calls.append((argv, kwargs))
            if "-c" in argv:
                out = Path(argv[-1])
                out.mkdir(parents=True, exist_ok=True)
                for shot in base_writes:
                    write_png(out / f"{shot.name}.png", grey_rows())
            return subprocess.CompletedProcess(argv, 0)

        def render(root, shots_, out, bundle=True):
            rendered.append(root)
            out.mkdir(parents=True, exist_ok=True)
            for shot in shots_:
                write_png(out / f"{shot.name}.png", grey_rows())

        compared = []
        real_compare = shots.compare_trees

        def compare(base_shots, head_shots, base_out, head_out):
            compared.append([shot.name for shot in base_shots])
            return real_compare(base_shots, head_shots, base_out, head_out)

        with mock.patch.object(shots.subprocess, "run", side_effect=run), \
                mock.patch.object(shots, "collect", return_value=self.shots), \
                mock.patch.object(shots, "render", side_effect=render), \
                mock.patch.object(shots, "compare_trees", side_effect=compare), \
                mock.patch.object(shots, "_remove_worktree"), \
                contextlib.redirect_stdout(io.StringIO()):
            code = shots.drift(self.root, self.shots, "BASE", self.root / "out", record)
        return code, calls, rendered, compared

    def test_base_は_base_の木のスクリプトで描き_head_の包みを使わない(self):
        """head の包みで base を組むと、API の変わった区間で base の絵が別物になる (#4238 の後)。"""
        code, calls, rendered, _ = self.run_drift(self.shots)
        self.assertEqual(code, 0)
        base_root = self.root / ".build" / "example-shots-base"
        self.assertEqual(rendered, [self.root])  # head の道具で描くのは head だけ
        scripted = [(argv, kwargs) for argv, kwargs in calls if "-c" in argv]
        self.assertEqual(len(scripted), 1)
        argv, kwargs = scripted[0]
        self.assertEqual(argv[-2], str(base_root))
        self.assertEqual(kwargs.get("cwd"), base_root)
        self.assertIn('root / "scripts" / "example-shots.py"', argv[argv.index("-c") + 1])

    def test_base_に絵の無い指紋は比べない(self):
        """指紋の作り方が区間の中で変わると名前が揃わない。欠けた絵を読んで落とさない。"""
        record = self.root / "rec"
        code, _, _, compared = self.run_drift(self.shots[:1], record)
        self.assertEqual(code, 0)
        self.assertEqual(compared, [[self.shots[0].name]])
        # 比べていない本数を、変化が無かった本数と見分けられるように要約へ出す
        self.assertIn("1 本は base の木の撮る道具が", (record / "summary.md").read_text(encoding="utf-8"))

    def test_base_の絵が_1_本も揃わない回は赤にして起点を進めない(self):
        """黙って「変化なし」にすると起点が進み、区間が読まれずに消える。"""
        with self.assertRaises(SystemExit) as caught:
            self.run_drift([])
        self.assertIn("どの指紋の名前でも絵を書かなかった", str(caught.exception))

    # ---- 撮り直し済みの絵は名指しから外す (#3445)

    def changed_shot(self, record_image):
        """base と head で画素が違う絵。head の記録の `image=` だけを差し替える。"""
        shot = dataclasses.replace(self.shots[0], record_image=record_image)
        self.put(shot, grey_rows(), grey_rows(changed={(1, 1): (128, 130, 128, 255)}))
        return shot

    def named(self, shot):
        return [d.shot.name for d in shots.compare_trees([shot], [shot], self.base_out, self.head_out)[1]]

    def test_head_のハッシュが記録の_image_と同じ絵は名指ししない(self):
        """#3869 と同じ形: 区間で撮り直し済みで、head の描画が記録と一致している。"""
        shot = self.changed_shot(None)
        digest = shots.image_hash(self.head_out, shot)
        self.assertIsNotNone(digest)
        self.assertEqual(self.named(dataclasses.replace(shot, record_image=digest)), [])

    def test_image_の無い古い記録の絵は名指しに残る(self):
        shot = self.changed_shot(None)
        self.assertEqual(self.named(shot), [shot.name])

    def test_ハッシュが一致しない絵は名指しに残る(self):
        shot = self.changed_shot("0" * 16)
        self.assertEqual(self.named(shot), [shot.name])

    def test_head_の絵が読めなければ名指しに残る(self):
        shot = self.changed_shot("0" * 16)
        digest = shots.image_hash(self.head_out, shot)
        with mock.patch.object(shots, "image_hash", return_value=None):
            self.assertEqual(self.named(dataclasses.replace(shot, record_image=digest)), [shot.name])

    def test_外した絵は_3_つ目の戻り値に入る(self):
        shot = self.changed_shot(None)
        digest = shots.image_hash(self.head_out, shot)
        redrawn = dataclasses.replace(shot, record_image=digest)
        _, drifts, skipped = shots.compare_trees([redrawn], [redrawn], self.base_out, self.head_out)
        self.assertEqual(([d.shot.name for d in drifts], [d.shot.name for d in skipped]), ([], [shot.name]))

    # ---- 動き (#3445)

    def motion_shot(self, record_image):
        source = SOURCE.replace("<!-- shot: 中央の橙色の円 -->", "<!-- shot: 中央の橙色の円 | frames=3 -->")
        (self.root / "Sources" / "Sketch.swift").write_text(source, encoding="utf-8")
        motion = next(s for s in shots.collect(self.root) if s.is_motion)
        for index in range(3):
            name = f"f.{index:04d}.png"
            for out in (self.base_out, self.head_out):
                (out / motion.name).mkdir(exist_ok=True)
            write_png(self.base_out / motion.name / name, grey_rows())
            moved = {(0, 0): (0, 0, 0, 255)} if index == 1 else None
            write_png(self.head_out / motion.name / name, grey_rows(changed=moved))
        return dataclasses.replace(motion, record_image=record_image)

    def test_動きは_head_の全フレームのハッシュが記録と一致したとき外す(self):
        motion = self.motion_shot(None)
        digest = shots.image_hash(self.head_out, motion)
        self.assertIsNotNone(digest)
        self.assertEqual(self.named(dataclasses.replace(motion, record_image=digest)), [])

    def test_動きは_1_フレームだけ違えば名指しに残る(self):
        motion = self.motion_shot(None)
        digest = shots.image_hash(self.head_out, motion)
        # 記録の撮影後に head の 1 フレームだけが変わった形
        write_png(
            self.head_out / motion.name / "f.0002.png",
            grey_rows(changed={(2, 2): (9, 9, 9, 255)}),
        )
        self.assertEqual(self.named(dataclasses.replace(motion, record_image=digest)), [motion.name])

    def test_動きは_image_が無ければ名指しに残る(self):
        motion = self.motion_shot(None)
        self.assertEqual(self.named(motion), [motion.name])

    # ---- 要約 (#3445)

    def test_外した絵があれば要約は画素が変わった絵は無いと言わず本数と場所を出す(self):
        skipped = self.drift_for()
        text = shots.drift_summary(5, [], {"比較": 1.0}, "HEAD^1", [skipped])
        self.assertNotIn("画素が変わった絵は無い", text)
        self.assertIn("名指しする絵は無い", text)
        self.assertIn("1 本は画素が変わった", text)
        self.assertIn(skipped.shot.where, text)
        self.assertIn(f"snippet={skipped.shot.fingerprint}", text)
        self.assertNotIn("| 説明文 |", text)

    def test_外した絵も名指しもあれば両方が要約に出る(self):
        named = self.drift_for()
        skipped = self.drift_for(shot=self.shots[1])
        text = shots.drift_summary(5, [named], {"比較": 1.0}, "HEAD^1", [skipped])
        self.assertIn("| 説明文 |", text)
        self.assertIn(f"`{named.shot.fingerprint}`", text)
        self.assertIn("1 本は画素が変わった", text)
        self.assertIn(f"snippet={skipped.shot.fingerprint}", text)

    def test_外した絵が無ければ要約は今のまま(self):
        text = shots.drift_summary(5, [], {"比較": 1.0}, "HEAD^1", [])
        self.assertIn("5 本を HEAD^1 と比べて、画素が変わった絵は無い", text)
        self.assertNotIn("撮り直し済み", text)

    def test_外した絵は_drifts_tsv_にも_annotation_にも入らない(self):
        skipped = self.drift_for()
        with tempfile.TemporaryDirectory() as tmp:
            record = Path(tmp) / "rec"
            summary = shots.drift_summary(5, [], {"比較": 1.0}, "B", [skipped])
            shots.write_drift_record(record, summary, [])
            self.assertEqual((record / "drifts.tsv").read_text(encoding="utf-8"), "")
            self.assertIn(skipped.shot.fingerprint, (record / "summary.md").read_text(encoding="utf-8"))
        out = io.StringIO()
        with mock.patch.dict(os.environ, {"GITHUB_ACTIONS": "true", "GITHUB_STEP_SUMMARY": ""}), \
                contextlib.redirect_stdout(out):
            shots.report_drift(3, [], {"比較": 1.0}, "HEAD^1", [skipped])
        self.assertNotIn("::warning", out.getvalue())

    # ---- 言い方

    def drift_for(self, **overrides):
        values = dict(shot=self.shots[0], pixels=9644, total=120000, largest=17, frames=0)
        return shots.Drift(**{**values, **overrides})

    def test_名指しは説明文のファイル_行_snippet_違う画素_最大の差を含む(self):
        drift = self.drift_for()
        line = shots.drift_annotation(drift)
        self.assertTrue(line.startswith("::warning "), line)
        self.assertIn("file=Sources/Sketch.swift", line)
        self.assertIn(f"line={drift.shot.open_line + 1}", line)
        self.assertIn(f"snippet={drift.shot.fingerprint}", line)
        self.assertIn("違う画素 9644 / 全 120000", line)
        self.assertIn("最大の差 17", line)

    def test_警告の文字はエスケープされる(self):
        self.assertEqual(shots._escape_data("100%\nx"), "100%25%0Ax")
        self.assertEqual(shots._escape_property("a:b,c"), "a%3Ab%2Cc")

    def test_変わった絵が無ければ要約は_1_行だけで表を持たない(self):
        text = shots.drift_summary(5, [], {"比較": 1.0}, "HEAD^1")
        self.assertIn("5 本を HEAD^1 と比べて、画素が変わった絵は無い", text)
        self.assertNotIn("| 説明文 |", text)

    def test_変わった絵があれば要約の表に場所と数が出る(self):
        drift = self.drift_for()
        text = shots.drift_summary(5, [drift], {"比較": 1.0}, "HEAD^1")
        self.assertIn("| 説明文 |", text)
        self.assertIn(drift.shot.where, text)
        self.assertIn(drift.shot.fingerprint, text)
        self.assertIn("9644 / 120000", text)
        self.assertIn("merge は止めない", text)

    def report(self, drifts, **env):
        out = io.StringIO()
        with mock.patch.dict(os.environ, env, clear=False), contextlib.redirect_stdout(out):
            shots.report_drift(3, drifts, {"比較": 1.0}, "HEAD^1")
        return out.getvalue()

    def test_Actions_の上でだけ_annotation_を出す(self):
        env = {"GITHUB_ACTIONS": "true"}
        with tempfile.TemporaryDirectory() as tmp:
            summary = Path(tmp) / "summary.md"
            on = self.report([self.drift_for()], GITHUB_STEP_SUMMARY=str(summary), **env)
            written = summary.read_text(encoding="utf-8")
        self.assertIn("::warning ", on)
        self.assertIn("| 説明文 |", written)
        with mock.patch.dict(os.environ):
            os.environ.pop("GITHUB_ACTIONS", None)
            off = self.report([self.drift_for()], GITHUB_STEP_SUMMARY="")
        self.assertNotIn("::warning", off)

    def test_変わった絵が無ければ_annotation_を出さない(self):
        out = self.report([], GITHUB_ACTIONS="true", GITHUB_STEP_SUMMARY="")
        self.assertNotIn("::warning", out)

    # ---- 入口

    def run_main(self, argv, which):
        built = []
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(shots, "drift", lambda *a: built.append(a) or 0), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = shots.main(argv, which=which)
        return code, built, err.getvalue()

    def test_drift_は_ffmpeg_を探さない(self):
        """比べるだけの実行は道具を探さない (#1986 の時点で専用機に ffmpeg が無く、#2009 で入った後も前提にしない)。"""

        def which(name):
            raise AssertionError(f"drift が {name} を探した")

        code, built, err = self.run_main(["--drift", "HEAD^1"], which=which)
        self.assertEqual(code, 0, err)
        self.assertEqual(len(built), 1)

    def test_drift_record_は_summary_と_drifts_tsv_を置く(self):
        """定期の検査 (#2706) が、名指しを起票する別の job へ渡す記録。変わった絵が無ければ tsv は空。"""
        drift = self.drift_for()
        with tempfile.TemporaryDirectory() as tmp:
            record = Path(tmp) / "rec"
            shots.write_drift_record(record, shots.drift_summary(5, [drift], {"比較": 1.0}, "BASE"), [drift])
            row = (record / "drifts.tsv").read_text(encoding="utf-8").splitlines()
            self.assertEqual(len(row), 1)
            columns = row[0].split("\t")
            self.assertEqual(columns[0], drift.shot.where)
            self.assertEqual(columns[1], drift.shot.fingerprint)
            self.assertEqual(columns[2:6], ["9644", "120000", "17", "0"])
            self.assertIn("| 説明文 |", (record / "summary.md").read_text(encoding="utf-8"))
            shots.write_drift_record(record, "## 変化なし\n", [])
            self.assertEqual((record / "drifts.tsv").read_text(encoding="utf-8"), "")

    def test_片側に例の絵が無い回は記録と要約の両方に出す(self):
        """比べていないことが要約から読めないと、変化が無かった回と見分けが付かない (#2706)。"""
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(shots.subprocess, "run"), \
                mock.patch.object(shots, "collect", return_value=[]), \
                mock.patch.object(shots, "_remove_worktree"), \
                contextlib.redirect_stdout(io.StringIO()):
            summary = Path(tmp) / "step-summary.md"
            record = Path(tmp) / "rec"
            with mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}):
                code = shots.drift(Path(tmp), [], "BASE", Path(tmp) / "out", record)
            self.assertEqual(code, 0)  # 警告のみで赤にはしない
            self.assertIn("片側に無い", summary.read_text(encoding="utf-8"))
            self.assertIn("片側に無い", (record / "summary.md").read_text(encoding="utf-8"))
            self.assertEqual((record / "drifts.tsv").read_text(encoding="utf-8"), "")

    def test_drift_record_の一文の説明は_1_行にして_tsv_を壊さない(self):
        shot = dataclasses.replace(self.shots[0], alt="改行と\tタブ\nを含む説明")
        with tempfile.TemporaryDirectory() as tmp:
            record = Path(tmp)
            shots.write_drift_record(record, "x", [self.drift_for(shot=shot)])
            lines = (record / "drifts.tsv").read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(lines), 1)
        self.assertEqual(len(lines[0].split("\t")), 7)

    def test_drift_record_は_drift_と一緒に使う(self):
        code, built, err = self.run_main(["--drift-record", "out"], which=lambda name: "/bin/true")
        self.assertNotEqual(code, 0)
        self.assertEqual(built, [])
        self.assertIn("--drift-record", err)

    def test_drift_は_render_と一緒に使えない(self):
        code, built, err = self.run_main(
            ["--drift", "HEAD^1", "--render", "x"], which=lambda name: "/bin/true"
        )
        self.assertNotEqual(code, 0)
        self.assertEqual(built, [])
        self.assertIn("--drift", err)


class NeededToolsTest(unittest.TestCase):
    """撮る側は ffmpeg が無ければ組む前に止まり、見る側は探しもしない (#1598)。

    探す先は `main(which=...)` で差し替える。本物の `--render` は GPU とビルドが要るので、
    組む入口 (`render`) と測る入口 (`report_mirrors`) は呼ばれたかだけを記録する偽物に
    替える — 見たいのは「組む前に止まるか」で、組めるかではない。動きの測り
    (`check_motion`) も、測る絵が無いので何も言わない偽物にする。
    """

    def run_main(self, argv, which):
        self.built = []
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(shots, "render", lambda *a: self.built.append(a)), \
                mock.patch.object(shots, "report_mirrors", lambda *a, **k: None), \
                mock.patch.object(shots, "check_motion", lambda *a: []), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = shots.main(argv, which=which)
        return code, out.getvalue(), err.getvalue()

    def assert_named_and_stopped(self, argv):
        code, _, err = self.run_main(argv, which=lambda name: None)
        self.assertNotEqual(code, 0)
        self.assertEqual(len(self.built), 0, "ffmpeg が無いのにスケッチを組みに行った")
        lines = err.splitlines()
        self.assertEqual(len(lines), 1, err)
        self.assertIn("ffmpeg", lines[0])
        self.assertIn("brew install ffmpeg", lines[0])

    def test_ffmpeg_が無ければ_render_は組む前に名乗って止まる(self):
        with tempfile.TemporaryDirectory() as out:
            self.assert_named_and_stopped(["--render", out])

    def test_ffmpeg_が無ければ_capture_は組む前に名乗って止まる(self):
        # トークンは空にしておく。確かめが外れて止まらなくても、上げには行かない
        self.assert_named_and_stopped(["--capture", "--token-command", "true"])

    def test_ffmpeg_があれば_render_は組みに行く(self):
        with tempfile.TemporaryDirectory() as out:
            code, _, err = self.run_main(
                ["--render", out], which=lambda name: f"/opt/tools/{name}"
            )
        self.assertEqual(code, 0, err)
        self.assertEqual(len(self.built), 1)

    def test_見るだけの実行は道具を探さない(self):
        def which(name):
            raise AssertionError(f"見るだけの実行が {name} を探した")

        code, _, err = self.run_main([], which=which)
        self.assertEqual(code, 0, err)

    def test_見るだけの実行は_ffmpeg_の無い_PATH_でも通る(self):
        # 既定の実行が要るのは版管理の道具だけ。OS が最初から持つ置き場 (os.defpath) に
        # それがあり ffmpeg が無ければ、そこだけを PATH にして本物の入口を通す
        path = os.defpath
        if shutil.which("git", path=path) is None:
            self.skipTest(f"{path} に版管理の道具が無い")
        if shutil.which("ffmpeg", path=path):
            self.skipTest(f"{path} に ffmpeg がある")
        result = subprocess.run(
            [sys.executable, str(SCRIPT)], cwd=REPO, capture_output=True, text=True,
            env={**os.environ, "PATH": path},
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


# ---------------------------------------------------------------- 動く絵が動いているか (#2117)

BLACK = (0, 0, 0, 255)


def moving_rows(index, width=20, height=10):
    """`index` 枚目の絵。灰色の下地を、黒い縦の帯 (幅 1) が 1 枚ごとに右へ 1 画素進む。"""
    return grey_rows(width, height, changed={(index % width, y): BLACK for y in range(height)})


class MotionTest(unittest.TestCase):
    """撮った動きの隣り合う 2 枚ずつを比べ、全部の組が下限を下回れば名指しする。

    絵は撮らずに `write_png` で連番を置く。測る側 (`check_motion`) が読むのは置き場の
    PNG だけなので、GPU も ffmpeg も要らない。
    """

    FRAMES = 4

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        (self.root / "Sources").mkdir()
        self.path = self.root / "Sources" / "Sketch.swift"
        self.out = self.root / "out"
        self.use_attributes(f"frames={self.FRAMES}")

    def use_attributes(self, attributes):
        """1 本目の囲みを、`attributes` の撮影設定を持つ動きにする。2 本目は静止画のまま。"""
        source = SOURCE.replace("<!-- shot: 中央の橙色の円 -->", f"<!-- shot: 動く円 | {attributes} -->")
        self.path.write_text(source, encoding="utf-8")
        self.shots = shots.collect(self.root)
        self.motion = next(shot for shot in self.shots if shot.is_motion)

    def put_frames(self, rows_of):
        """`rows_of(index)` が返す絵を、撮る側と同じ置き場と名前 (`<name>/f.NNNN.png`) に置く。"""
        folder = self.out / self.motion.name
        folder.mkdir(parents=True, exist_ok=True)
        for index in range(self.motion.frames):
            write_png(folder / f"f.{index:04d}.png", rows_of(index))

    def check(self):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            problems = shots.check_motion(self.out, self.shots)
        self.check_output = output.getvalue()
        return problems

    # ---- 判定

    def test_全フレームが同じ絵なら名指しして赤い(self):
        self.put_frames(lambda index: grey_rows(20, 10))
        problems = self.check()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(self.motion.where, problems[0])
        self.assertIn(self.motion.name, problems[0])
        self.assertIn(f"隣り合う {self.FRAMES - 1} 組", problems[0])
        self.assertIn("still=", problems[0])
        self.assertNotIn("ok:", self.check_output)

    def test_動いていれば通る(self):
        self.put_frames(moving_rows)
        self.assertEqual(self.check(), [])
        self.assertIn("ok: 動く絵 1 本", self.check_output)

    def test_止まる区間が一部なら通る(self):
        # 往復する動きの折り返しのように、終わりの 1 組だけが動く
        last = self.FRAMES - 1
        self.put_frames(lambda index: moving_rows(1) if index == last else moving_rows(0))
        self.assertEqual(self.check(), [])

    def test_下限に届かない差だけなら止まっている側(self):
        # 違う画素が 1 つしか無い組だけが続く。絵の大きさは、その 1 画素が下限の半分に
        # なるように取る — 画素は違うが、動いたとは言えない
        width, height = int(2 / shots.MOTION_FLOOR) // 100, 100
        nudged = {(0, 0): (129, 128, 128, 255)}
        self.put_frames(lambda index: grey_rows(width, height, changed=nudged if index % 2 else None))
        problems = self.check()
        self.assertEqual(len(problems), 1, problems)
        self.assertNotIn("最大 0.0000%", problems[0], "差は 0 ではなく、下限に届かないだけのはず")

    def test_黙らせた動きは止まっていても言わない(self):
        self.use_attributes(f"frames={self.FRAMES} still=止めた時刻の絵が続くことを示す")
        self.put_frames(lambda index: grey_rows(20, 10))
        self.assertEqual(self.check(), [])

    def test_連番が無ければ名乗って落ちる(self):
        with self.assertRaises(SystemExit):
            self.check()

    # ---- 境目の当て方 (純関数)

    def test_下限ちょうどは動いている(self):
        floor = shots.MOTION_FLOOR
        self.assertIsNone(shots.frozen_motion("shot-1", "Sketch.swift:10", 59, floor, ""))

    def test_下限をわずかに下回れば止まっている(self):
        floor = shots.MOTION_FLOOR
        line = shots.frozen_motion("shot-1", "Sketch.swift:10", 59, floor * 0.99, "")
        self.assertIsNotNone(line)
        self.assertTrue(line.startswith("Sketch.swift:10: shot-1 "), line)

    def test_1_枚だけの動きは確かめられないので止まっている側(self):
        line = shots.frozen_motion("shot-1", "Sketch.swift:10", 0, 0.0, "")
        self.assertIsNotNone(line)
        self.assertIn("1 枚しか無く", line)

    def test_黙らせてあれば言わない(self):
        self.assertIsNone(shots.frozen_motion("shot-1", "Sketch.swift:10", 59, 0.0, "理由"))

    # ---- 差の測り方

    def test_同じ画素の差は_0(self):
        pixels = bytes(GREY) * 6
        self.assertEqual(shots.frame_change(pixels, pixels), 0.0)

    def test_違う画素の割合を言う(self):
        # 白へ変わった 1 画素は 3 成分が違うが、数えるのは 1 画素
        before = bytes(BLACK) * 4
        after = bytes((255, 255, 255, 255)) + bytes(BLACK) * 3
        self.assertEqual(shots.frame_change(before, after), 0.25)

    def test_1_階調の違いも_1_画素に数える(self):
        # 前後の木の比べ (`difference_stats`) と同じ数え方
        before = bytes(GREY) * 4
        after = bytes((128, 129, 128, 255)) + bytes(GREY) * 3
        self.assertEqual(shots.frame_change(before, after), 0.25)

    def test_明るさが同じで色だけ違う画素も数える(self):
        before = bytes((255, 0, 0, 255)) * 2
        after = bytes((0, 0, 255, 255)) + bytes((255, 0, 0, 255))
        self.assertEqual(shots.frame_change(before, after), 0.5)

    def test_長さの違う_2_枚は落ちる(self):
        with self.assertRaises(ValueError):
            shots.frame_change(bytes(8), bytes(4))

    def test_バイトが同じ_2_枚は復号しない(self):
        self.put_frames(lambda index: grey_rows(20, 10))
        frames = sorted((self.out / self.motion.name).glob("f.*.png"))
        with mock.patch.object(shots, "decode_rgba", side_effect=AssertionError("復号した")):
            self.assertEqual(shots.largest_change(frames), 0.0)

    def test_下限に届いた所で測るのをやめる(self):
        # 3 枚目からは PNG ですらない。最初の組で下限に届けば、そこは読まれない
        self.put_frames(moving_rows)
        frames = sorted((self.out / self.motion.name).glob("f.*.png"))
        for frame in frames[2:]:
            frame.write_bytes(b"not a png")
        self.assertGreaterEqual(shots.largest_change(frames), shots.MOTION_FLOOR)

    # ---- 撮影設定

    def test_黙らせる理由を読む(self):
        self.use_attributes(f"frames={self.FRAMES} still=止めた時刻の絵が続く")
        self.assertEqual(self.motion.still, "止めた時刻の絵が続く")

    def test_空白を含む理由は引用符で包める(self):
        self.use_attributes(f'frames={self.FRAMES} still="noLoop() の例" symmetric=y')
        self.assertEqual((self.motion.still, self.motion.symmetric), ("noLoop() の例", "y"))

    def test_黙らせない動きは理由を持たない(self):
        self.assertEqual(self.motion.still, "")

    def test_理由の無い黙らせは場所を名乗って落ちる(self):
        for attributes in (f"frames={self.FRAMES} still=", f'frames={self.FRAMES} still=""'):
            with self.subTest(attributes=attributes), self.assertRaises(ValueError) as caught:
                self.use_attributes(attributes)
            self.assertIn("理由が無い", str(caught.exception))
            self.assertIn("Sources/Sketch.swift:", str(caught.exception))

    def test_静止画は黙らせられない(self):
        with self.assertRaises(ValueError) as caught:
            self.use_attributes("still=理由")
        self.assertIn("frames=N", str(caught.exception))

    def test_黙らせる指定は指紋を動かさない(self):
        before = self.motion.fingerprint
        self.use_attributes(f"frames={self.FRAMES} still=理由")
        self.assertEqual(self.motion.fingerprint, before)

    # ---- 入口: 上げる前に止まる

    def run_capture(self, rows_of):
        """`--capture` を通す。組む・上げる・書き戻すは偽物で、呼ばれたかだけを記録する。"""
        uploaded, written = [], []

        def render(root, found, out):
            self.out = out
            self.put_frames(rows_of)

        def upload(image, token, alt):
            uploaded.append(image)
            return f"https://example.invalid/{image.name}"

        err = io.StringIO()
        with tempfile.TemporaryDirectory() as out, \
                mock.patch.object(shots, "collect", lambda root: self.shots), \
                mock.patch.object(shots, "render", render), \
                mock.patch.object(shots, "report_mirrors", lambda *a, **k: None), \
                mock.patch.object(shots, "upload", upload), \
                mock.patch.object(shots, "write_back", lambda *a: written.append(a) or 0), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
            code = shots.main(
                ["--capture", "--render", out, "--token-command", "echo token"],
                which=lambda name: f"/opt/tools/{name}",
            )
        return code, uploaded, written, err.getvalue()

    def test_止まった動きがあれば上げも書き戻しもせずに止まる(self):
        code, uploaded, written, err = self.run_capture(lambda index: grey_rows(20, 10))
        self.assertEqual(code, 1, err)
        self.assertEqual((uploaded, written), ([], []))
        self.assertIn(self.motion.where, err)
        self.assertIn("上げも書き戻しもせずに止める", err)

    def test_動いていれば上げて書き戻す(self):
        code, uploaded, written, err = self.run_capture(moving_rows)
        self.assertEqual(code, 0, err)
        self.assertEqual(len(uploaded), len(self.shots))
        self.assertEqual(len(written), 1)



# ---------------------------------------------------------------- 撮り直しで URL を動かさない (#3459)


class CaptureIdempotenceTest(unittest.TestCase):
    """`--capture` が、画素の変わっていない絵を上げ直さず、説明文の URL を動かさないこと。

    上げ先は偽物で、**呼ぶたびに別の URL を返す** — 「Gyazo が同じ画素に同じ URL を返す」
    性質が破れた状態 (#3459) を作る。この上げ先で URL が動かなければ、動かさない理由は
    Gyazo の性質ではなく、こちらの判定である。GPU も鍵も ffmpeg も要らない (絵は
    `write_png` で置く)。
    """

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        (self.root / "Sources").mkdir()
        self.path = self.root / "Sources" / "Sketch.swift"
        self.path.write_text(SOURCE, encoding="utf-8")
        self.out = self.root / "out"
        self.uploaded = []
        self.served = 0  # 上げた回数の通算 (uploaded は検査の途中で空にする)
        self.dead = set()  # 置き場で消えた URL (偽の死活の問い合わせが「引けない」と答える)
        self.fail_after = None  # この回数だけ上げたら、次の上げで例外を出す
        # 絵の中身。鍵は囲みの番号 (指紋が動いても同じ絵を撮れるように、名前では持たない)
        self.black_at = {1: 1, 2: 2}

    def rows(self, shot, frame=0):
        return grey_rows(8, 6, changed={(self.black_at[shot.index] + frame, 0): BLACK})

    def fake_render(self, root, found, out, **kwargs):
        shutil.rmtree(out, ignore_errors=True)
        out.mkdir(parents=True)
        for shot in found:
            if shot.is_motion:
                (out / shot.name).mkdir()
                for frame in range(shot.frames):
                    write_png(out / shot.name / f"f.{frame:04d}.png", self.rows(shot, frame))
            else:
                write_png(out / f"{shot.name}.png", self.rows(shot))

    def fake_upload(self, image, token, alt):
        if self.fail_after is not None and len(self.uploaded) >= self.fail_after:
            raise RuntimeError("Gyazo が落ちた")
        self.uploaded.append(image.name)
        self.served += 1
        return f"https://i.gyazo.com/{self.served:032x}.png"

    def capture(self, expect=0):
        """`main --capture` を 1 回。置き場は組んだ木ではなく、このテストの木に差し替える。"""
        real_collect, real_capture, real_write, real_finished = (
            shots.collect, shots.capture_urls, shots.write_back, shots.finished_shots)
        err = io.StringIO()
        with mock.patch.object(shots, "collect", lambda root: real_collect(self.root)), \
                mock.patch.object(shots, "render", self.fake_render), \
                mock.patch.object(shots, "report_mirrors", lambda *a, **k: None), \
                mock.patch.object(shots, "upload", self.fake_upload), \
                mock.patch.object(shots, "dead_urls", lambda urls: set(urls) & self.dead), \
                mock.patch.object(shots, "capture_urls", lambda root, *a, **k: real_capture(self.root, *a, **k)), \
                mock.patch.object(shots, "write_back", lambda root, *a: real_write(self.root, *a)), \
                mock.patch.object(shots, "finished_shots", lambda root, *a: real_finished(self.root, *a)), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
            code = shots.main(
                ["--capture", "--render", str(self.out), "--token-command", "echo token"],
                which=lambda name: f"/opt/tools/{name}",
            )
        self.assertEqual(code, expect, err.getvalue())

    def text(self):
        return self.path.read_text(encoding="utf-8")

    def urls(self):
        return re.findall(r"https://i\.gyazo\.com/\w+\.png", self.text())

    def test_画素が同じなら_2_回続けて撮っても説明文は動かない(self):
        self.capture()
        first = self.text()
        self.assertEqual(len(self.uploaded), 2)
        self.uploaded.clear()
        self.capture()
        self.assertEqual(self.uploaded, [], "同じ画素の絵を上げ直した")
        self.assertEqual(self.text(), first)

    def test_記録は画素のハッシュを持ち_検査はそれを要らない(self):
        self.capture()
        records = [line.strip() for line in self.text().split("\n") if line.strip().startswith("// shot:")]
        self.assertEqual(len(records), 2, records)
        for record in records:
            self.assertRegex(record, r"^// shot: \d+ snippet=[0-9a-f]{8} image=[0-9a-f]{16}$")
        self.assertEqual(self.check(), [])

    def check(self):
        with contextlib.redirect_stdout(io.StringIO()):
            return shots.check(shots.collect(self.root))

    def test_画素が変わった絵だけ上げ直され_その_URL_だけが動く(self):
        self.capture()
        before = self.urls()
        self.uploaded.clear()
        self.black_at[2] = 5  # 2 本目だけ絵が変わる
        self.capture()
        self.assertEqual(len(self.uploaded), 1, self.uploaded)
        after = self.urls()
        self.assertEqual(after[0], before[0])
        self.assertNotEqual(after[1], before[1])

    def test_例を書き換えて指紋が動いても画素が同じなら_URL_は残る(self):
        self.capture()
        before = self.urls()
        self.uploaded.clear()
        self.path.write_text(self.text().replace("circle(200, 150, 160)", "circle(200, 150, 161)"), encoding="utf-8")
        self.capture()
        self.assertEqual(self.uploaded, [])
        self.assertEqual(self.urls(), before)
        # 記録の指紋は新しくなる (検査は通る)
        self.assertEqual(self.check(), [])

    def test_image_の無い古い記録は不明として上げ直す(self):
        self.capture()
        self.path.write_text(re.sub(r" image=[0-9a-f]+", "", self.text()), encoding="utf-8")
        self.assertEqual(self.check(), [], "古い形の記録も読める")
        before = self.urls()
        self.uploaded.clear()
        self.capture()
        self.assertEqual(len(self.uploaded), 2)
        self.assertNotEqual(self.urls(), before)
        self.assertIn(" image=", self.text())

    def test_囲みの_URL_が_Gyazo_のものでなければ上げ直す(self):
        self.capture()
        self.path.write_text(
            self.text().replace("https://i.gyazo.com/", "https://example.invalid/", 1), encoding="utf-8"
        )
        self.uploaded.clear()
        self.capture()
        self.assertEqual(len(self.uploaded), 1, "別の場所の絵を、撮った絵と同じとして残した")
        self.assertNotIn("example.invalid", self.text())

    def test_囲みから絵の行が消えていれば上げ直す(self):
        self.capture()
        text = re.sub(r"\n    /// !\[中央の小さな円\]\([^)]*\)", "", self.text())
        self.assertNotEqual(text, self.text())
        self.path.write_text(text, encoding="utf-8")
        self.uploaded.clear()
        self.capture()
        self.assertEqual(len(self.uploaded), 1)

    def test_読めない画像は同じと言わずに上げ直す(self):
        self.capture()
        self.uploaded.clear()
        found = shots.collect(self.root)
        # 次の撮影で、1 本目だけ読めない PNG になる
        real_render = self.fake_render

        def broken(root, found, out, **kwargs):
            real_render(root, found, out)
            (out / f"{found[0].name}.png").write_bytes(b"png")

        self.fake_render = broken
        self.capture()
        self.assertEqual(self.uploaded, [f"{found[0].name}.png"])
        # 読めないままの 2 回目も、前回の読めなかった記録と「同じ」にならない
        self.assertNotIn("image=", next(l for l in self.text().split("\n") if "// shot: 1 " in l))
        self.uploaded.clear()
        self.capture()
        self.assertEqual(self.uploaded, [f"{found[0].name}.png"])

    def test_動きは全フレームの画素で判定する(self):
        self.path.write_text(
            SOURCE.replace("<!-- shot: 中央の橙色の円 -->", "<!-- shot: 動く円 | frames=3 -->"), encoding="utf-8"
        )
        self.capture()
        self.assertEqual(len(self.uploaded), 2)
        self.uploaded.clear()
        self.capture()
        self.assertEqual(self.uploaded, [])
        # 最後の 1 フレームだけ違っても、動き全体を上げ直す
        real_render = self.fake_render

        def last_frame_differs(root, found, out, **kwargs):
            real_render(root, found, out)
            motion = next(shot for shot in found if shot.is_motion)
            write_png(out / motion.name / "f.0002.png", grey_rows(8, 6, changed={(7, 5): BLACK}))

        self.fake_render = last_frame_differs
        self.capture()
        self.assertEqual(len(self.uploaded), 1)
        self.assertTrue(self.uploaded[0].endswith(".gif"), self.uploaded)

    def test_同じ指紋の囲みは_1_回だけ上げる(self):
        self.path.write_text(
            SOURCE.replace("circle(200, 150, 80)", "circle(200, 150, 160)").replace("中央の小さな円", "もう 1 つの円"),
            encoding="utf-8",
        )
        self.black_at[2] = 1  # 同じ指紋 = 同じ絵
        self.capture()
        self.assertEqual(len(self.uploaded), 1, self.uploaded)
        self.assertEqual(len(set(self.urls())), 1)

    def test_置き場で消えた絵は画素が同じでも上げ直す(self):
        """#1294 級の消失や、写り込みを消すための削除の後に `make example-shots` で直せる。"""
        self.capture()
        before = self.urls()
        self.dead = {before[0]}
        self.uploaded.clear()
        self.capture()
        self.assertEqual(len(self.uploaded), 1, "消えた URL を『同じ』として残した")
        after = self.urls()
        self.assertNotEqual(after[0], before[0])
        self.assertEqual(after[1], before[1], "生きている絵まで上げ直した")

    def test_死活の引き方は_check_external_assets_のものを借りる(self):
        """引き直し・一時的な失敗の扱いは `probe_all` が持つ。写さずに呼ぶことを固定する。"""
        module = shots._external_assets()
        asked = []

        def fake(urls):
            asked.append(urls)
            return {urls[0]: object()}

        with mock.patch.object(module, "probe_all", fake):
            self.assertEqual(shots.dead_urls({"https://i.gyazo.com/b.png", "https://i.gyazo.com/a.png"}),
                             {"https://i.gyazo.com/a.png"})
            self.assertEqual(shots.dead_urls(set()), set())
        self.assertEqual(asked, [["https://i.gyazo.com/a.png", "https://i.gyazo.com/b.png"]])

    def test_死活は候補の_URL_だけを問う(self):
        """画素が記録と同じ絵の URL だけを引く。画素が違う絵は上げ直すので問い合わせに載らない。"""
        self.capture()
        asked = []

        def spy(urls):
            asked.append(set(urls))
            return set()

        def again():
            found = shots.collect(self.root)
            out = self.root / "spy"
            self.fake_render(self.root, found, out)
            with mock.patch.object(shots, "dead_urls", spy), \
                    mock.patch.object(shots, "upload", self.fake_upload):
                shots.capture_urls(self.root, found, out, "tok", say=lambda _: None)

        again()
        self.assertEqual(asked, [set(self.urls())])
        self.black_at[1] = 6
        asked.clear()
        again()
        self.assertEqual(asked, [{self.urls()[1]}])

    def test_途中で上げに失敗しても_上げ終えた分は記録に残る(self):
        # 2 つ目のファイル (名前順で先に撮られる) を足す。2 本上げたところで落とす
        second = self.root / "Sources" / "Second.swift"
        second.write_text(SOURCE.replace("circle(200, 150, 160)", "circle(1, 2, 3)").replace(
            "circle(200, 150, 80)", "circle(4, 5, 6)"), encoding="utf-8")
        self.fail_after = 2
        with self.assertRaises(RuntimeError):
            self.capture()
        self.assertEqual(len(self.uploaded), 2)
        # 上げ終えた塊 (Second.swift) は書き戻され、落ちた後の塊 (Sketch.swift) は触られない
        written = second.read_text(encoding="utf-8")
        self.assertEqual(len(re.findall(r"i\.gyazo\.com", written)), 2)
        self.assertEqual(len(re.findall(r" image=", written)), 2)
        self.assertNotIn("i.gyazo.com", self.text())
        # 続きを撮ると、上げ終えた分は上げ直さず、残りの 2 本だけを上げる
        done = re.findall(r"https://i\.gyazo\.com/\w+\.png", written)
        self.fail_after = None
        self.uploaded.clear()
        self.capture()
        self.assertEqual(len(self.uploaded), 2, self.uploaded)
        self.assertEqual(re.findall(r"https://i\.gyazo\.com/\w+\.png", second.read_text(encoding="utf-8")), done)

    def test_1_枚だけの動きと静止画は同じ画素でも同じハッシュにならない(self):
        out = self.root / "kind"
        out.mkdir()
        still = shots.collect(self.root)[0]
        write_png(out / f"{still.name}.png", grey_rows(8, 6))
        motion = dataclasses.replace(still, frames=1)
        (out / motion.name).mkdir()
        write_png(out / motion.name / "f.0000.png", grey_rows(8, 6))
        self.assertNotEqual(shots.image_hash(out, still), shots.image_hash(out, motion))

    def test_画素のハッシュは_PNG_のバイトに依らない(self):
        """圧縮の差分符号が違っても、画素が同じなら同じハッシュになる。"""
        found = shots.collect(self.root)[0]
        out = self.root / "hash"
        out.mkdir()
        rows = grey_rows(8, 6, changed={(3, 2): BLACK})
        write_png(out / f"{found.name}.png", rows, filter_kind=0)
        plain = shots.image_hash(out, found)
        write_png(out / f"{found.name}.png", rows, filter_kind=4)
        self.assertEqual(shots.image_hash(out, found), plain)
        write_png(out / f"{found.name}.png", grey_rows(8, 6, changed={(3, 3): BLACK}))
        self.assertNotEqual(shots.image_hash(out, found), plain)


# ---------------------------------------------------------------- 公開メンバが例か宣言を持つか (#2116)

MEMBER_DIRECTORY = "Sources/MokumeCore/Sketch"
MEMBER_FILE = f"{MEMBER_DIRECTORY}/Sketch+Foo.swift"

# 宣言が公開される説明文に出ないこと (ADR-0027 決定 2) は、説明文を読む側 (api-surface.py の
# `slash_doc`) で確かめる
_api_spec = importlib.util.spec_from_file_location("api_surface", REPO / "scripts" / "api-surface.py")
api_surface = importlib.util.module_from_spec(_api_spec)
_api_spec.loader.exec_module(api_surface)


def swift(*members):
    """`extension Sketch` の本体に口を並べたソース。口は 4 字下げで書く。"""
    return "extension Sketch {\n" + "\n".join(members) + "}\n"


def line_of(source, needle):
    """`needle` を含む最初の行の番号 (1 起点)。期待する行を数え間違えないために使う。"""
    for number, line in enumerate(source.split("\n"), start=1):
        if needle in line:
            return number
    raise AssertionError(f"{needle!r} が無い")


def pictured(name, parameters="_ size: some ScalarConvertible", extra=""):
    """例と絵 (囲み) を持つ口。`extra` は説明文と宣言の間に挟む行 (`//` の宣言など)。"""
    return (
        f"    /// {name} を描く。\n"
        "    ///\n"
        "    /// ```swift\n"
        "    /// circle(200, 150, 160)\n"
        "    /// ```\n"
        f"    /// <!-- shot: {name} の絵 -->\n"
        "    /// <!-- /shot -->\n"
        f"{extra}"
        f"    public func {name}({parameters}) {{}}\n"
    )


def bare(name, parameters="_ size: some ScalarConvertible", extra=""):
    """説明文だけの口 (例も絵も無い)。"""
    return f"    /// {name} を置く。\n{extra}    public func {name}({parameters}) {{}}\n"


# API リファレンスの見出し (`name(labels)`) と型の並び。口の綴りになる
PLAIN = bare("ellipsoid", "_ size: some ScalarConvertible, _ detail: Int = 24")
PLAIN_KEY = "ellipsoid(_:_:) (some ScalarConvertible, Int)"


class MemberTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        (self.root / MEMBER_DIRECTORY).mkdir(parents=True)

    def write(self, source, name="Sketch+Foo.swift"):
        (self.root / MEMBER_DIRECTORY / name).write_text(source, encoding="utf-8")

    def members(self):
        return shots.collect_members(self.root)

    def judge(self, source=None):
        """検査を走らせて指摘の一覧を返す。**印字は伏せる** (本物の件数と見分けが付かなくなるため)。"""
        if source is not None:
            self.write(source)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            problems = shots.check_members(self.members())
        self.output = out.getvalue()
        return problems


class MemberCoverageTest(MemberTestCase):
    """3・5 — 名指しして赤にする・空回りを隠さない。"""

    # ---- 3: 例も宣言も無い口

    def test_例も宣言も無い口をファイルと行つきで名指しして赤い(self):
        source = swift(PLAIN)
        problems = self.judge(source)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(f"{MEMBER_FILE}:{line_of(source, 'public func ellipsoid')}", problems[0])
        self.assertIn(PLAIN_KEY, problems[0])
        self.assertIn("例も撮れない宣言も無い", problems[0])

    def test_説明文だけの口を足すと赤くなる(self):
        """#2116 の例そのもの。`///` だけで足した口は、以前は `ok` を返していた。"""
        self.assertEqual(self.judge(swift(pictured("circle"))), [])
        problems = self.judge(swift(pictured("circle"), bare("ellipsoid")))
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("ellipsoid(_:)", problems[0])

    def test_例と絵を持つ口は通る(self):
        self.assertEqual(self.judge(swift(pictured("circle"))), [])
        self.assertIn("例と絵 1", self.output)

    # ---- 5: 空回り

    def test_拾えた口が1本も無ければ赤い(self):
        problems = self.judge("")
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("1 本も拾えなかった", problems[0])

    def test_ファイルが1つも無くても赤い(self):
        problems = shots.check_members(self.members())
        self.assertIn("1 本も拾えなかった", problems[0])

    def test_Sketch_以外の拡張だけなら赤い(self):
        problems = self.judge("extension Canvas {\n    public func ellipsoid() {}\n}\n")
        self.assertIn("1 本も拾えなかった", problems[0])

    # ---- 拾い方

    def test_公開でない口は数えない(self):
        source = swift(
            "    func hidden() {}\n",
            "    internal func inside() {}\n",
            "    private func secret() {}\n",
            "    fileprivate func quiet() {}\n",
            "    package func shared() {}\n",
            PLAIN,
        )
        self.write(source)
        self.assertEqual([m.key for m in self.members()], [PLAIN_KEY])

    def test_public_extension_の口は既定で公開_private_は除く(self):
        source = (
            "public extension Sketch {\n"
            "    func shown() {}\n"
            "    private func hidden() {}\n"
            "    internal func inside() {}\n"
            "}\n"
        )
        self.write(source)
        self.assertEqual([m.key for m in self.members()], ["shown()"])

    def test_本体の直下だけを拾う(self):
        """入れ子の型と、関数の中の宣言は口ではない。"""
        source = (
            "public struct Outside {\n    public func notMine() {}\n}\n"
            "extension Sketch {\n"
            "    public func mine() {\n"
            "        func local() {}\n"
            '        let braces = "{ {"\n'
            "    }\n"
            "    public struct Nested {\n        public func deeper() {}\n    }\n"
            "    public func after() {}\n"
            "}\n"
        )
        self.write(source)
        self.assertEqual([m.title for m in self.members()], ["mine()", "after()"])

    def test_SketchPart_の_extension_も拾う(self):
        """語彙は Sketch が継ぐ SketchPart に置いてある (#2616)。拾えないと口が 0 本に数えられる。"""
        self.write("extension SketchPart {\n    public func shown() {}\n}\n")
        self.assertEqual([m.key for m in self.members()], ["shown()"])

    def test_名前が_Sketch_で始まる別の型は拾わない(self):
        self.write("extension SketchSettings {\n    public func notMine() {}\n}\n")
        self.assertEqual(self.members(), [])

    def test_extension_の波括弧が次の行にあっても拾う(self):
        self.write("extension Sketch\n{\n    public func shown() {}\n}\n")
        self.assertEqual([m.key for m in self.members()], ["shown()"])

    def test_同名の_overload_は引数の型で見分ける(self):
        source = swift(
            bare("fill", "_ gray: some ScalarConvertible, _ alpha: some ScalarConvertible = 255"),
            bare("fill", "_ color: Color, _ alpha: some ScalarConvertible"),
        )
        problems = self.judge(source)
        self.assertEqual(len(problems), 2, problems)
        keys = [m.key for m in self.members()]
        self.assertEqual(len(set(keys)), 2)
        self.assertIn("fill(_:_:) (Color, some ScalarConvertible)", keys)

    def test_複数行の宣言と既定値と入れ子の型を読む(self):
        source = swift(
            "    /// 粒を出す。\n"
            "    public func emit(\n"
            "        _ particles: Particles,\n"
            "        rate: Float = 1,\n"
            "        life: ClosedRange<Float> = 0...1,\n"
            "        body: (Int, [String: Float]) -> Void,\n"
            "        tint: Color? = nil,\n"
            "        _ forces: Force...\n"
            "    ) {}\n"
        )
        self.write(source)
        (member,) = self.members()
        self.assertEqual(member.title, "emit(_:rate:life:body:tint:_:)")
        self.assertEqual(
            member.types,
            ("Particles", "Float", "ClosedRange<Float>", "(Int, [String: Float]) -> Void",
             "Color?", "Force..."),
        )

    def test_引数の無い口と変数を読む(self):
        source = swift(
            bare("noLoop", parameters=""),
            "    /// 画素。\n    public var pixels: Pixels { Pixels() }\n",
        )
        self.write(source)
        self.assertEqual([m.key for m in self.members()], ["noLoop()", "pixels"])

    def test_読めない公開メンバは黙って落とさず名乗って落ちる(self):
        """落とすと、その口は検査の外に出る。"""
        self.write(swift("    /// 組。\n    public var (a, b) = (1, 2)\n"))
        with self.assertRaises(SystemExit) as caught:
            self.members()
        self.assertIn(f"{MEMBER_FILE}:3", str(caught.exception))

    def test_属性と二重斜線の行を跨いで説明文に着く(self):
        source = swift(
            "    /// 円を塗る。\n"
            "    // 覚え書き\n"
            "    @discardableResult\n"
            "    public func circle() -> Int { 0 }\n"
        )
        self.write(source)
        (member,) = self.members()
        self.assertTrue(member.has_doc)

    def test_空行で離れた説明文は説明文ではない(self):
        self.write(swift("    /// 離れた説明文。\n\n    public func circle() {}\n"))
        (member,) = self.members()
        self.assertFalse(member.has_doc)

    def test_実物のソースから口が拾える(self):
        """拾い方が壊れたときに、口ごとの判定より先に気付けるように。"""
        members = shots.collect_members(REPO)
        self.assertGreater(len(members), 100)
        keys = {(m.path.name, m.key) for m in members}
        self.assertIn(("Sketch+Loop.swift", "noLoop()"), keys)
        self.assertIn(("Sketch+Color.swift", "fill(_:_:) (Color, some ScalarConvertible)"), keys)


class MemberStatementTest(MemberTestCase):
    """1・2 — 撮れない宣言と、別の口の絵への参照。"""

    # ---- 1: 撮れない宣言

    def test_理由つきの撮れない宣言は通る(self):
        source = swift(bare("save", extra="    // shot: 撮れない 結果が絵ではなくファイルになる\n"))
        self.assertEqual(self.judge(source), [])
        self.assertIn("撮れない宣言 1", self.output)

    def test_理由の無い撮れない宣言は赤い(self):
        source = swift(bare("save", extra="    // shot: 撮れない\n"))
        problems = self.judge(source)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(f"{MEMBER_FILE}:{line_of(source, '// shot: 撮れない')}", problems[0])
        self.assertIn("理由が無い", problems[0])

    def test_理由が空白だけの宣言も赤い(self):
        problems = self.judge(swift(bare("save", extra="    // shot: 撮れない   \n")))
        self.assertIn("理由が無い", problems[0])

    def test_宣言は公開される説明文に出ない(self):
        """ADR-0027 決定 2。宣言は `//` の行なので、`slash_doc` は `///` を説明文と読み続ける。"""
        source = swift(bare("save", extra="    // shot: 撮れない 結果がファイルになる\n"))
        self.write(source)
        path = self.root / MEMBER_FILE
        line = line_of(source, "public func save") - 1
        symbol = {"location": {"uri": path.as_uri(), "position": {"line": line}}}
        self.assertEqual(api_surface.slash_doc(symbol), "")

    def test_宣言は撮影の記録と並べて置ける(self):
        extra = "    // shot: 1 snippet=0a1b2c3d\n    // shot: 撮れない 値を返すだけ\n"
        self.assertEqual(self.judge(swift(bare("save", extra=extra))), [])

    def test_知らない宣言は赤い(self):
        """綴りの誤りが黙って普通のコメントになると、「宣言が無い」としか言われない。"""
        source = swift(bare("save", extra="    // shot: 取れない 結果がファイルになる\n"))
        problems = self.judge(source)
        self.assertTrue(any("知らない宣言" in p and "取れない" in p for p in problems), problems)

    def test_絵を持つ口に撮れない宣言を付けると赤い(self):
        source = swift(pictured("circle", extra="    // shot: 撮れない 理由\n"))
        problems = self.judge(source)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("どちらかが古い", problems[0])

    def test_宣言は_1_つだけ(self):
        extra = "    // shot: 撮れない 理由\n    // shot: 撮れない もう 1 つ\n"
        problems = self.judge(swift(pictured("circle"), bare("save", extra=extra)))
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("宣言は 1 つだけ", problems[0])

    def test_説明文の無い口に宣言は置けない(self):
        """`//` の宣言が説明文として読まれ、説明文の検査から消える抜け道を作らない。"""
        source = swift("    // shot: 撮れない 理由\n    public func save() {}\n")
        problems = self.judge(source)
        self.assertTrue(any("説明文" in p for p in problems), problems)

    # ---- 2: 別の口の絵への参照

    def references(self, target, *others):
        return swift(
            pictured("circle"),
            bare("disc", extra=f"    // shot: 参照 {target}\n"),
            *others,
        )

    def test_別の口の絵を参照できる(self):
        self.assertEqual(self.judge(self.references("circle(_:)")), [])
        self.assertIn("参照 1", self.output)

    def test_型まで添えた綴りで参照できる(self):
        self.assertEqual(self.judge(self.references("circle(_:) (some ScalarConvertible)")), [])

    def test_参照先が無ければ赤い(self):
        source = self.references("ellipse(_:)")
        problems = self.judge(source)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(f"{MEMBER_FILE}:{line_of(source, '// shot: 参照')}", problems[0])
        self.assertIn("ellipse(_:) が無い", problems[0])

    def test_参照先が絵を持たなければ赤い(self):
        source = swift(bare("circle"), bare("disc", extra="    // shot: 参照 circle(_:)\n"))
        problems = [p for p in self.judge(source) if "disc" in p or "参照" in p]
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("絵を持たない", problems[0])

    def test_参照の参照は赤い(self):
        """絵は 1 歩で着く。参照を連ねると、どれが絵を持つのかが読めなくなる。"""
        source = swift(
            pictured("circle"),
            bare("disc", extra="    // shot: 参照 circle(_:)\n"),
            bare("ring", extra="    // shot: 参照 disc(_:)\n"),
        )
        problems = self.judge(source)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("disc(_:) (some ScalarConvertible) が絵を持たない", problems[0])

    def test_自分自身は参照先にならない(self):
        source = swift(bare("disc", extra="    // shot: 参照 disc(_:)\n"))
        problems = self.judge(source)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("が無い", problems[0])

    def test_名前が複数の口に当たるときは型まで添えさせる(self):
        two = swift(
            pictured("fill", "_ gray: some ScalarConvertible, _ alpha: Int"),
            pictured("fill", "_ color: Color, _ alpha: Int"),
            bare("tint", extra="    // shot: 参照 fill(_:_:)\n"),
        )
        problems = self.judge(two)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("複数ある", problems[0])
        precise = two.replace("参照 fill(_:_:)", "参照 fill(_:_:) (Color, Int)")
        self.assertEqual(self.judge(precise), [])

    def test_参照先は別のファイルでもよい(self):
        self.write(swift(pictured("circle")), name="Sketch+Bar.swift")
        source = swift(bare("disc", extra="    // shot: 参照 circle(_:)\n"))
        self.assertEqual(self.judge(source), [])

    def test_参照先の書かれていない参照は赤い(self):
        problems = self.judge(swift(pictured("circle"), bare("disc", extra="    // shot: 参照\n")))
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("参照先が無い", problems[0])


class DeferredShotTest(unittest.TestCase):
    """6 — Gyazo の鍵を持たない人が、「後で撮る」の印で検査を通す。"""

    MARK = "    // shot: 後で撮る\n"

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        (self.root / "Sources").mkdir()
        self.path = self.root / "Sources" / "Sketch.swift"
        self.write(SOURCE.replace("    public func circle() {}", self.MARK + "    public func circle() {}"))

    def write(self, source):
        self.path.write_text(source, encoding="utf-8")

    def collect(self):
        return shots.collect(self.root)

    def check(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            problems = shots.check(self.collect())
        self.output = out.getvalue()
        return problems

    def test_印を読む(self):
        found = self.collect()
        self.assertEqual({shot.deferred_line for shot in found}, {line_of(self.path.read_text(encoding="utf-8"), "後で撮る") - 1})

    def test_印があれば撮っていなくても赤くならない(self):
        self.assertEqual(self.check(), [])

    def test_印が無ければ撮っていないのは赤い(self):
        self.write(SOURCE)
        problems = self.check()
        self.assertEqual(len(problems), 2, problems)
        self.assertTrue(all("まだ撮っていない" in p for p in problems), problems)

    def test_印で入った口は出力で追える(self):
        self.check()
        number = line_of(self.path.read_text(encoding="utf-8"), "後で撮る")
        self.assertIn("後で撮る: 2 本", self.output)
        self.assertIn(f"Sources/Sketch.swift:{number}", self.output)
        self.assertIn("中央の橙色の円", self.output)

    def test_印が無ければ出力に後で撮るを出さない(self):
        self.write(SOURCE)
        self.check()
        self.assertNotIn("後で撮る", self.output)

    def test_撮れているのに印が残っていれば赤い(self):
        shots.write_back(self.root, self.collect(), {s.name: f"https://example.invalid/{s.name}.png" for s in self.collect()})
        self.write(self.path.read_text(encoding="utf-8").replace(
            "    public func circle() {}", self.MARK + "    public func circle() {}"))
        problems = self.check()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("印が残っている", problems[0])
        self.assertIn(f"Sources/Sketch.swift:{line_of(self.path.read_text(encoding='utf-8'), '後で撮る')}", problems[0])

    def test_例を書き換えたあとも印があれば撮り直しを待てる(self):
        found = self.collect()
        shots.write_back(self.root, found, {s.name: f"https://example.invalid/{s.name}.png" for s in found})
        text = self.path.read_text(encoding="utf-8")
        self.write(text.replace("circle(200, 150, 160)", "circle(200, 150, 200)").replace(
            "    public func circle() {}", self.MARK + "    public func circle() {}"))
        self.assertEqual(self.check(), [])
        self.assertIn("後で撮る: 1 本", self.output)

    def test_書き戻しは印を外し_ほかの二重斜線の行は残す(self):
        note = "    // 覚え書き: この口は後で畳む\n"
        self.write(SOURCE.replace("    public func circle() {}", note + self.MARK + "    public func circle() {}"))
        found = self.collect()
        urls = {s.name: f"https://example.invalid/{s.name}.png" for s in found}
        self.assertEqual(shots.write_back(self.root, found, urls), 1)
        text = self.path.read_text(encoding="utf-8")
        self.assertNotIn("後で撮る", text)
        self.assertIn(note.strip(), text)
        self.assertIn("// shot: 1 snippet=", text)
        self.assertEqual(self.check(), [])
        self.assertNotIn("後で撮る", self.output)
        # 2 回目は何も動かない (べき等)
        self.assertEqual(shots.write_back(self.root, self.collect(), urls), 0)

    def test_記録の前に印があっても古い記録を残さない(self):
        found = self.collect()
        urls = {s.name: f"https://example.invalid/{s.name}.png" for s in found}
        shots.write_back(self.root, found, urls)
        text = self.path.read_text(encoding="utf-8")
        self.write(text.replace("    // shot: 1 snippet=", self.MARK + "    // shot: 1 snippet=", 1))
        found = self.collect()
        shots.write_back(self.root, found, urls)
        text = self.path.read_text(encoding="utf-8")
        self.assertEqual(text.count("// shot: 1 snippet="), 1)
        self.assertEqual(text.count("// shot: 2 snippet="), 1)
        self.assertNotIn("後で撮る", text)

class DeferredMemberTest(MemberTestCase):
    """6 — 口の側から見た「後で撮る」の印。"""

    MARK = DeferredShotTest.MARK

    def test_印の付いた口は例と絵を持つ口として数える(self):
        self.assertEqual(self.judge(swift(pictured("circle", extra=self.MARK))), [])
        self.assertIn("例と絵 1", self.output)

    def test_印は撮る囲みの無い口には付けられない(self):
        """撮れない宣言の代わりにはならない — 撮れば絵になる口にしか付かない。"""
        source = swift(bare("ellipsoid", extra=self.MARK))
        problems = self.judge(source)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(f"{MEMBER_FILE}:{line_of(source, '後で撮る')}", problems[0])
        self.assertIn("撮る囲みが無い", problems[0])


VALUE_DIRECTORY = "Sources/MokumeCore/Geometry"


class ValueMemberTest(MemberTestCase):
    """値型の口 (#2600) — `struct` の本体と extension を見て、型の名前を前置して数える。"""

    def setUp(self):
        super().setUp()
        (self.root / VALUE_DIRECTORY).mkdir(parents=True)

    def write_value(self, source, name="Ball.swift"):
        (self.root / VALUE_DIRECTORY / name).write_text(source, encoding="utf-8")

    def value_keys(self):
        return [m.key for m in self.members() if VALUE_DIRECTORY in str(m.path)]

    def test_本体と_extension_の公開の口を型の名前つきで拾う(self):
        self.write_value(
            "public nonisolated struct Ball: Sendable {\n"
            + pictured("draw", parameters="")
            + "    public var radius: Float\n"
            + "    var hidden: Float\n"
            + "    private func secret() {}\n"
            + "}\n\n"
            + "nonisolated extension Ball {\n"
            + "    public func moved(by offset: Float) -> Ball { self }\n"
            + "    func internalOnly() {}\n"
            + "}\n"
        )
        self.assertEqual(
            self.value_keys(), ["Ball.draw()", "Ball.radius", "Ball.moved(by:) (Float)"]
        )

    def test_型の本体は_public_でも中の口を公開にしない(self):
        """Swift の規則どおり。`public extension` と違い、`public struct` は既定を変えない。"""
        self.write_value("public struct Ball {\n    func roll() {}\n}\n")
        self.assertEqual(self.value_keys(), [])

    def test_演算子の引数名はラベルとして読まない(self):
        self.write_value(
            "extension Ball {\n"
            "    public static func + (lhs: Ball, rhs: Ball) -> Ball { lhs }\n"
            "    public static prefix func - (ball: Ball) -> Ball { ball }\n"
            "}\n"
        )
        self.assertEqual(self.value_keys(), ["Ball.+(_:_:) (Ball, Ball)", "Ball.-(_:) (Ball)"])

    def test_値型の口も例か宣言が無ければ名指しして赤い(self):
        self.write(swift(pictured("circle")))
        self.write_value("public struct Ball {\n    /// 転がす。\n    public func roll() {}\n}\n")
        problems = self.judge()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(f"{VALUE_DIRECTORY}/Ball.swift:3", problems[0])
        self.assertIn("Ball.roll()", problems[0])

    def test_参照は型の名前つきの綴りで同じ名前の別の型の口と取り違えない(self):
        self.write(swift(pictured("circle")))
        self.write_value("public struct Ball {\n" + pictured("draw", parameters="") + "}\n")
        self.write_value("public struct Box {\n" + pictured("draw", parameters="") + "}\n", "Box.swift")
        self.write_value(
            "extension Ball {\n"
            "    /// 描く (別名)。\n"
            "    // shot: 参照 Ball.draw()\n"
            "    public func show() {}\n"
            "}\n",
            "Ball+Show.swift",
        )
        self.assertEqual(self.judge(), [])
        self.assertIn("参照 1", self.output)

    def test_型の名前の無い参照は行き先が無いと言う(self):
        self.write(swift(pictured("circle")))
        self.write_value(
            "public struct Ball {\n"
            + pictured("draw", parameters="")
            + "    /// 描く (別名)。\n"
            + "    // shot: 参照 draw()\n"
            + "    public func show() {}\n"
            + "}\n"
        )
        problems = self.judge()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("参照先 draw() が無い", problems[0])

    def test_実物のソースから値型の口が拾える(self):
        keys = {(m.path.name, m.key) for m in shots.collect_members(REPO)}
        self.assertIn(("Circle.swift", "Circle.intersects(_:) (Rect)"), keys)
        self.assertIn(("Rect.swift", "Rect.intersects(_:) (Circle)"), keys)
        self.assertIn(("Rect.swift", "Rect.draw()"), keys)
        self.assertIn(("Vector2.swift", "Vector2.+(_:_:) (Vector2, Vector2)"), keys)
        self.assertIn(("Vector2.swift", "Vector2.init(_:_:) (some ScalarConvertible, some ScalarConvertible)"), keys)


class MemberEntryTest(unittest.TestCase):
    """入口 — 赤なら書き方を添えて落ちる。実物のソースは緑のまま通る。"""

    def run_main(self, member_problems):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(shots, "members_problems", lambda root: member_problems), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = shots.main([], which=lambda name: None)
        return code, err.getvalue()

    def test_口の指摘があれば落ちて書き方を添える(self):
        code, err = self.run_main(["Sources/X.swift:3: foo() に例も撮れない宣言も無い"])
        self.assertEqual(code, 1)
        self.assertIn("Sources/X.swift:3", err)
        for word in ("// shot: 撮れない <理由>", "// shot: 参照 <口>", "// shot: 後で撮る"):
            self.assertIn(word, err)

    def test_口の指摘が無ければ通る(self):
        code, err = self.run_main([])
        self.assertEqual(code, 0, err)

    def test_実物のソースの口はどれも例か宣言を持つ(self):
        """穴が 1 つも無い。**例も宣言も無い口を足せば赤くなる。**"""
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(shots.members_problems(REPO), [])

    def test_ソースが無ければ空回りとして赤い(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
            problems = shots.members_problems(Path(tmp))
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("1 本も拾えなかった", problems[0])


class SnippetTest(unittest.TestCase):
    """--snippet: draw() の本体から 1 本だけ撮って、貼れる Markdown を出す (#2195)。

    撮る (render) と上げる (upload) は差し替える — GPU も鍵も要らない。
    """

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.snippet = self.dir / "repro.swift"
        self.snippet.write_text("background(0)\nellipse(24, 24, 0.7, 20)\n", encoding="utf-8")

    def run_main(self, *args, which=lambda tool: f"/usr/bin/{tool}", env=None):
        out, err = io.StringIO(), io.StringIO()
        rendered, uploaded = [], []

        def fake_render(root, shot_list, out_dir, **kwargs):
            rendered.append((shot_list, kwargs))
            out_dir.mkdir(parents=True, exist_ok=True)
            (out_dir / f"{shot_list[0].name}.png").write_bytes(b"png")

        def fake_upload(image, token, alt):
            uploaded.append((image, token, alt))
            return "https://i.gyazo.com/abc.png"

        environment = {k: v for k, v in os.environ.items() if k != "MOKUME_GYAZO_TOKEN_CMD"}
        environment.update(env or {})
        with mock.patch.object(shots, "render", fake_render), \
                mock.patch.object(shots, "upload", fake_upload), \
                mock.patch.dict(os.environ, environment, clear=True), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = shots.main(
                ["--snippet", str(self.snippet), "--out", str(self.dir / "out"), *args], which=which
            )
        return code, out.getvalue(), err.getvalue(), rendered, uploaded

    def test_撮ったコードと大きさがそのまま1本になる(self):
        code, out, _, rendered, uploaded = self.run_main("--size", "48x32")
        self.assertEqual(code, 0)
        [(shot_list, kwargs)] = rendered
        [shot] = shot_list
        self.assertEqual((shot.width, shot.height, shot.frames), (48, 32, 0))
        self.assertEqual(shot.snippet, ["background(0)", "ellipse(24, 24, 0.7, 20)"])
        # 説明文の例の置き場と分ける — 消し合わないように
        self.assertNotEqual(kwargs["package"].name, "example-shots")
        self.assertEqual(uploaded, [], "--upload が無いのに上げた")
        self.assertIn("撮った:", out)

    def test_上げると貼れるMarkdownだけを標準出力に出す(self):
        code, out, _, _, uploaded = self.run_main(
            "--size", "48x32", "--upload", "--token-command", "echo tok", "--alt", "透け"
        )
        self.assertEqual(code, 0)
        [(_, token, alt)] = uploaded
        self.assertEqual((token, alt), ("tok", "透け"))
        self.assertTrue(out.startswith('<img src="https://i.gyazo.com/abc.png" alt="透け" width="48">'), out)
        self.assertIn("```swift\nbackground(0)\nellipse(24, 24, 0.7, 20)\n```", out)
        self.assertIn("48×32", out)

    def test_トークンは環境変数からも読む(self):
        code, _, _, _, uploaded = self.run_main(
            "--upload", env={"MOKUME_GYAZO_TOKEN_CMD": "echo from-env"}
        )
        self.assertEqual(code, 0)
        self.assertEqual(uploaded[0][1], "from-env")

    def test_鍵が無ければ撮る前に止まる(self):
        code, _, err, rendered, _ = self.run_main("--upload")
        self.assertEqual(code, 1)
        self.assertIn("MOKUME_GYAZO_TOKEN_CMD", err)
        self.assertEqual(rendered, [], "撮ってから止まった")

    def test_動きにはimg2webpが要る(self):
        code, _, err, rendered, _ = self.run_main(
            "--frames", "30", which=lambda tool: None if tool == "img2webp" else f"/usr/bin/{tool}"
        )
        self.assertEqual(code, 1)
        self.assertIn("brew install webp", err)
        self.assertEqual(rendered, [])

    def test_例のimportが生成物のファイルの先頭に出る(self):
        """#2216 の再現。`mokume` は Foundation を再輸出しない (Sources/mokume/Umbrella.swift)
        ので、`URL` を使う例は `import Foundation` を自分で書く。撮る側がその行を落とすと
        `cannot find 'URL' in scope` で組めない — 組めることを見る側 (make examples) は
        通るのに、である。"""
        self.snippet.write_text(
            "import Foundation\n\n"
            "background(23, 26, 31)\n"
            'let u = URL(fileURLWithPath: "/tmp/x")\n'
            "circle(200, 150, Float(u.path.count) * 10)\n",
            encoding="utf-8",
        )
        shot = shots.snippet_shot(self.snippet, 400, 300, 0, "a")
        package = self.dir / "generated"
        shots.generate(self.dir, [shot], package)
        lines = (package / "Sources" / "example-shots" / "Shots.swift").read_text(encoding="utf-8").split("\n")
        first_type = next(index for index, line in enumerate(lines) if line.startswith("final class "))
        self.assertIn("import Foundation", lines[:first_type], lines)
        # 型の中へは入れられない (`declaration is only valid at file scope`)
        self.assertNotIn("import Foundation", [line.strip() for line in lines[first_type:]], lines)

    def test_拡げる倍率は表示の幅にも効く(self):
        shot = shots.snippet_shot(self.snippet, 48, 32, 0, "a")
        self.assertIn('width="384"', shots.snippet_markdown("u", shot, 8))
        self.assertIn("最近傍で 8 倍", shots.snippet_markdown("u", shot, 8))

    def test_おかしな指定は撮る前に断る(self):
        for args in (("--zoom", "0"), ("--frames", "-1"), ("--capture",)):
            with self.subTest(args):
                code, _, _, rendered, _ = self.run_main(*args)
                self.assertEqual(code, 1)
                self.assertEqual(rendered, [])
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
            shots.main(["--snippet", str(self.snippet), "--size", "48"])


if __name__ == "__main__":
    unittest.main()
