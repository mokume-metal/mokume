#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""子を子孫ごと落とす。gpu-slot.py と mutate.py が使う (#4401)。

**直接の子だけ、あるいはプロセスグループだけを撃つと、子孫が残る。** SwiftPM は孫を別のプロセスグループで
起こすことがあり、`SIGINT` のほかの合図では配下を畳まずに終わる。残った孫は launchd に付け替えられ、親子関係では
辿れなくなる。考え方は CLI の `Sources/MokumeCLI/ProcessTree.swift` と同じ:

- 子が生きているうちに子孫を控える (`note`)。控える前に親から離れた者は辿れないので、撃たずに諦める
- 番号は使い回されるので、番号と開始時刻の組で持ち、撃つ直前に組が一致するのを見る
- 走っている者は子を増やせるので、上の者から `SIGSTOP` で止め、増えなくなってから下の者から `SIGKILL` を撃つ

検査は scripts/tests/process_tree_test.py。
"""

import os
import signal
import subprocess

# 止めては引き直す回数の上限。止まった者は子を起こせないので、ふつうは木の深さで終わる
MAX_ROUNDS = 32


def _table():
    """いまの全プロセスの {番号: (親の番号, 開始時刻)}。終わって回収を待つだけの者は除く。"""
    out = subprocess.run(
        ["ps", "-A", "-o", "pid=,ppid=,stat=,lstart="], capture_output=True, timeout=10,
        env={**os.environ, "LC_ALL": "C"}, check=True,
        start_new_session=True,  # 端末の合図で、引いている途中の ps を落とさせない
    ).stdout.decode("utf-8", errors="replace")
    table = {}
    for line in out.splitlines():
        fields = line.split(None, 3)
        if len(fields) == 4 and not fields[2].startswith("Z"):
            table[int(fields[0])] = (int(fields[1]), fields[3].strip())
    return table


class Tree:
    """自分が起こした子 1 つと、その子孫。"""

    def __init__(self, root):
        self.root = root
        # 番号 → 開始時刻。親が子より前に並ぶ
        self.members = {}

    def note(self):
        """いまの子孫を控えに足し、終わった者を外す。プロセスの表を読めない回は、控えを変えない。"""
        try:
            table = _table()
        except (OSError, ValueError, subprocess.SubprocessError):
            return
        self.members = {pid: started for pid, started in self.members.items()
                        if pid in table and table[pid][1] == started}
        if self.root in table and table[self.root][0] == os.getpid():
            self.members = {self.root: table[self.root][1], **self.members}
        children = {}
        for pid, (parent, _) in table.items():
            children.setdefault(parent, []).append(pid)
        pending = list(self.members)
        while pending:
            for pid in children.get(pending.pop(), []):
                if pid not in self.members:
                    self.members[pid] = table[pid][1]
                    pending.append(pid)

    def kill(self):
        """控えた者と、いまその下に居る者を全員落とす。消えるのは待たない。"""
        stopped = set()
        for _ in range(MAX_ROUNDS):
            self.note()  # 終わった者・番号が使い回された者を、撃つ直前に外す
            running = [pid for pid in self.members if pid not in stopped]
            if not running:
                break
            for pid in running:
                _send(pid, signal.SIGSTOP)
                stopped.add(pid)
        for pid in reversed(list(self.members)):
            _send(pid, signal.SIGKILL)


def _send(pid, number):
    try:
        os.kill(pid, number)
    except (ProcessLookupError, PermissionError):
        pass
