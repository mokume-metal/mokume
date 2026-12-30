#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""検査のプロセスが signal で落ちた回に、落ちた場所をクラッシュレポート (`.ips`) から読んで出す (#4411)。

    python3 scripts/read-crash-report.py <swift test のログ> <段の始まりの印>

`swift test` が落ちた回に、それを起こした段が呼ぶ (`make test` は `scripts/test-vanished.sh` を通して、
`test-release`・`test-geometry-exploration`・`test-tsan` は Makefile から、mokume-syphon は
`scripts/syphon-check.sh` から)。GitHub の機械ではレポートが job の終わりに消えるので、ログに残さないと
落ちた場所が分からない。

ログに `swiftpm-testing-helper … exited with unexpected signal code N` の行が無ければ、何も出さない。

## どのレポートを読むか

**この回に落ちたプロセスのものだけを読む。** レポートの置き場は機械に 1 つで、`swift test` を使うどの
プロジェクトも同じ名前 (`swiftpm-testing-helper`) になる。次の 4 つがすべて合うものを選ぶ:

- 落ちた時刻 (`captureTime`) が段の始まりより後。**ファイルの変更時刻では見ない** — OS が後から動かす
- signal の番号が、ログの行と同じ
- 検査のバンドルが、ログの行と同じ (`--test-bundle-path` の末尾の名前の像を読み込んでいる)
- 親が `swiftpm-testing-helper` でない。exit test (`#expect(processExitsWith:)`) の子は、わざと落ちる

レポートは、プロセスが落ちた後に OS の別のプロセスが書く (GitHub の機械で 2〜11 秒後)。まだ無ければ待つ。
SIGKILL のようにレポートが書かれない signal では待たない。

## 何を出すか

CI のログは誰でも読めるので、**出す項目を選ぶ**。例外の種類・signal・番地、OS の版、落ちたスレッドの
積み (像の名前・関数・ずれと、在ればソースのファイル名と行) だけを出す。像とソースはファイル名だけに
する (パスにはホームディレクトリが入りうる)。引数・機械の識別子・レジスタ・`asi` (落ちる前にプログラムが
残した文。中身を選べない) は出さない。

**終了コードは常に 0。** 段の終了コードは呼ぶ側が決める。

環境変数 (検査用): MOKUME_DIAGNOSTIC_REPORTS  レポートの置き場を : 区切りで差し替える
                    MOKUME_CRASH_REPORT_WAIT   レポートを待つ秒数
"""

import datetime
import json
import os
import re
import sys
import time
from pathlib import Path

HELPER = "swiftpm-testing-helper"
CRASHED = re.compile(
    HELPER + r" --test-bundle-path (?P<bundle>.+?) --.*exited with unexpected signal code (?P<signal>\d+)")
# レポートが書かれる signal (core を残す種類)。QUIT ILL TRAP ABRT FPE BUS SEGV SYS
REPORTED = {3, 4, 5, 6, 8, 10, 11, 12}
WAIT = 60
# 積みがあふれて落ちた回は数百段になる。落ちた場所は上の側にある
MAX_FRAMES = 40
MALFORMED = (OSError, ValueError, LookupError, TypeError, AttributeError)


def base_name(path):
    return os.path.basename(str(path))


def crashes_in(log):
    """ログが名乗った (バンドルの名前, signal の番号)。同じものは 1 度だけ。"""
    found = [(base_name(m["bundle"]), int(m["signal"])) for m in CRASHED.finditer(log)]
    return list(dict.fromkeys(found))


def load(path):
    """レポートの本体。1 行目は見出しの JSON、残りが本体の JSON。"""
    return json.loads(path.read_text(encoding="utf-8", errors="replace").split("\n", 1)[1])


def candidates(directories):
    for directory in directories:
        for pattern in (f"{HELPER}*.ips", f"*/{HELPER}*.ips"):  # OS は古いものを Retired/ へ移す
            yield from sorted(Path(directory).glob(pattern))


def is_from(body, bundle, signal, since):
    """レポートが、この回に落ちたそのプロセスのものか。"""
    captured = datetime.datetime.strptime(body["captureTime"], "%Y-%m-%d %H:%M:%S.%f %z")
    return (
        captured.timestamp() >= since
        and body["termination"]["code"] == signal
        and body.get("parentProc") != HELPER
        and any(image.get("name") == bundle for image in body["usedImages"])
    )


def find(directories, bundle, signal, since):
    for path in candidates(directories):
        try:
            body = load(path)
            if is_from(body, bundle, signal, since):
                return path, body
        except MALFORMED:
            continue  # 書きかけか、別の形。書きかけなら次の回に読める
    return None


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


def describe(body):
    exception = body.get("exception") or {}
    kinds = [exception.get(key) for key in ("type", "signal", "subtype")]
    system = body.get("osVersion") or {}
    yield "例外: " + (" · ".join(str(kind) for kind in kinds if kind) or "書かれていない")
    yield f"OS: {system.get('train', '?')} ({system.get('build', '?')})"
    thread = body["threads"][body["faultingThread"]]
    queue = f" ({thread['queue']})" if thread.get("queue") else ""
    yield f"落ちたスレッド: {body['faultingThread']}{queue}"
    frames = thread["frames"]
    for index, frame in enumerate(frames[:MAX_FRAMES]):
        yield frame_line(index, frame, body["usedImages"])
    if len(frames) > MAX_FRAMES:
        yield f"     (残り {len(frames) - MAX_FRAMES} 段は省いた)"


def report(directories, bundle, signal, since, deadline):
    title = f"落ちた場所 ({bundle}・signal {signal})"
    if signal not in REPORTED:
        print(f"{title}: この signal ではクラッシュレポートが書かれないので、分からない")
        return
    found = find(directories, bundle, signal, since)
    while found is None and time.monotonic() < deadline:
        time.sleep(1)
        found = find(directories, bundle, signal, since)
    if found is None:
        print(f"{title}: 分からない — この回のクラッシュレポートが見つからない")
        return
    path, body = found
    print(f"{title}: {path.name}")
    try:
        for line in describe(body):
            print(f"  {line}")
    except MALFORMED as error:
        # 誤りの文には中身が入りうるので、種類だけを言う
        print(f"  (ここから読めない: {type(error).__name__})")


def main(log, stamp):
    try:
        crashes = crashes_in(Path(log).read_text(encoding="utf-8", errors="replace"))
    except OSError:
        return
    if not crashes:
        return
    try:
        since = os.stat(stamp).st_mtime
    except OSError:
        print("落ちた場所: 分からない — 段の始まりが分からず、この回のクラッシュレポートを選べない")
        return
    default = f"{Path.home()}/Library/Logs/DiagnosticReports:/Library/Logs/DiagnosticReports"
    directories = os.environ.get("MOKUME_DIAGNOSTIC_REPORTS", default).split(":")
    deadline = time.monotonic() + float(os.environ.get("MOKUME_CRASH_REPORT_WAIT", WAIT))
    for bundle, signal in crashes:
        report(directories, bundle, signal, since, deadline)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print("使い方: python3 scripts/read-crash-report.py <swift test のログ> <段の始まりの印>", file=sys.stderr)
        sys.exit(64)
    main(*sys.argv[1:])
