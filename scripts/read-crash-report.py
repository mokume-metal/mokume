#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""クラッシュレポート (`.ips`) から、落ちた場所を読むのに要る行だけを出す (#4411)。

呼ぶのは `scripts/test-vanished.sh` で、出力は CI のログ (誰でも読める) に載る。だから
**出す項目を選ぶ** — レポートをそのまま流さない。出すのは次だけ:

- 例外の種類・signal・読み書きしようとした番地 (`exception` の `type` / `signal` / `subtype`)
- OS の版
- 落ちたスレッドの積み。像の名前・関数・ずれと、在ればソースのファイル名と行

像とソースはファイル名だけにする (パスにはホームディレクトリが入りうる)。プロセスの引数・
機械の識別子・レジスタ・`asi` (落ちる前にプログラムが残した文。中身を選べない) は出さない。

    python3 scripts/read-crash-report.py <レポート>...

**終了コードは常に 0。** 読めないレポートは、読めないと名乗って次へ進む。
"""

import json
import os
import sys

# 積みがあふれて落ちた回は数百段になる。落ちた場所は上の側にある
MAX_FRAMES = 40


def base_name(path):
    return os.path.basename(str(path))


def frame_line(index, frame, images):
    position = frame.get("imageIndex")
    image = images[position] if isinstance(position, int) and 0 <= position < len(images) else {}
    name = base_name(image.get("name") or image.get("path") or "?")
    if frame.get("symbol"):
        place = f"{frame['symbol']} + {frame.get('symbolLocation', 0)}"
    else:
        # 記号の付かない像は、像の中のずれだけが手掛かりになる
        place = f"0x{frame.get('imageOffset', 0):x}"
    source = ""
    if frame.get("sourceFile"):
        source = f" ({base_name(frame['sourceFile'])}:{frame.get('sourceLine', '?')})"
    return f"{index:>3}  {name}  {place}{source}"


def describe(text):
    """レポート 1 本の行。形が違えば例外を投げる。"""
    # 1 行目は見出しの JSON、残りが本体の JSON
    body = json.loads(text.split("\n", 1)[1])
    exception = body.get("exception") or {}
    kinds = [exception.get(key) for key in ("type", "signal", "subtype")]
    system = body.get("osVersion") or {}
    lines = [
        "例外: " + (" · ".join(str(kind) for kind in kinds if kind) or "書かれていない"),
        f"OS: {system.get('train', '?')} ({system.get('build', '?')})",
    ]
    thread = body["threads"][body["faultingThread"]]
    queue = f" ({thread['queue']})" if thread.get("queue") else ""
    lines.append(f"落ちたスレッド: {body['faultingThread']}{queue}")
    frames = thread["frames"]
    images = body.get("usedImages") or []
    lines += [frame_line(i, frame, images) for i, frame in enumerate(frames[:MAX_FRAMES])]
    if len(frames) > MAX_FRAMES:
        lines.append(f"     (残り {len(frames) - MAX_FRAMES} 段は省いた)")
    return lines


def main(paths):
    for path in paths:
        print(f"落ちた場所 ({base_name(path)}):")
        try:
            with open(path, encoding="utf-8", errors="replace") as report:
                lines = describe(report.read())
        except (OSError, ValueError, LookupError, TypeError, AttributeError) as error:
            # 誤りの文にはパスが入りうるので、種類だけを言う
            lines = [f"(読めない: {type(error).__name__})"]
        for line in lines:
            print(f"  {line}")


if __name__ == "__main__":
    main(sys.argv[1:])
