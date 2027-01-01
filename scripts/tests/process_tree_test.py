#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
"""scripts/process_tree.py の検査 (#4401)。子孫が残らないことと、無関係な番号を撃たないことを見る。

実行は make hooks-test (CI もこれを呼ぶ)。
"""

import os
import subprocess
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import process_tree  # noqa: E402

# 別のセッションの孫と、その下の曾孫を起こして番号を名乗る子。残っても 60 秒で消える
GRAND = "import subprocess, sys; p = subprocess.Popen(['sleep', '60']); print(p.pid, flush=True); p.wait()"
CHILD = (
    "import subprocess, sys\n"
    f"p = subprocess.Popen([sys.executable, '-c', {GRAND!r}], start_new_session=True, stdout=subprocess.PIPE, text=True)\n"
    "print(p.pid, p.stdout.readline().strip(), flush=True)\n"
    "p.wait()\n"
)


class TreeTest(unittest.TestCase):
    def setUp(self):
        self.child = subprocess.Popen([sys.executable, "-c", CHILD], stdout=subprocess.PIPE, text=True)
        self.addCleanup(self.child.stdout.close)
        self.addCleanup(self.child.wait)
        self.addCleanup(self.child.kill)
        self.descendants = [int(pid) for pid in self.child.stdout.readline().split()]
        self.assertEqual(len(self.descendants), 2)
        for pid in self.descendants:
            self.addCleanup(process_tree._send, pid, 9)

    def _assert_gone(self, pids):
        deadline = time.monotonic() + 10
        while set(pids) & set(process_tree._table()):
            self.assertLess(time.monotonic(), deadline, "子孫が残った")
            time.sleep(0.02)

    def test_a_living_child_is_killed_with_all_its_descendants(self):
        process_tree.Tree(self.child.pid).kill()
        self.assertEqual(self.child.wait(timeout=10), -9)
        self._assert_gone(self.descendants)

    def test_descendants_noted_before_the_child_ended_are_killed(self):
        tree = process_tree.Tree(self.child.pid)
        tree.note()
        self.child.kill()
        self.child.wait()
        self.assertLessEqual(set(self.descendants), set(process_tree._table()), "前提: 子孫は残っている")
        tree.kill()
        self._assert_gone(self.descendants)

    def test_a_reused_number_is_not_signalled(self):
        tree = process_tree.Tree(self.child.pid)
        tree.note()
        reused = {pid: (1, "another start", "S") for pid in tree.members}
        with mock.patch.object(process_tree, "_table", lambda: reused), \
                mock.patch.object(process_tree, "_send") as send:
            tree.kill()
        send.assert_not_called()

    def test_without_the_process_table_nothing_is_signalled(self):
        tree = process_tree.Tree(self.child.pid)
        tree.note()
        with mock.patch.object(process_tree, "_table", side_effect=OSError), \
                mock.patch.object(process_tree, "_send") as send:
            tree.kill()
        send.assert_not_called()

    def test_losing_the_table_midway_does_not_leave_anyone_stopped(self):
        tree = process_tree.Tree(self.child.pid)
        with mock.patch.object(process_tree, "_table", side_effect=[process_tree._table(), OSError]):
            tree.kill()
        self._assert_gone([self.child.pid, *self.descendants])

    def test_a_process_that_is_not_our_child_is_left_alone(self):
        with mock.patch.object(process_tree, "_send") as send:
            process_tree.Tree(os.getppid()).kill()
        send.assert_not_called()


if __name__ == "__main__":
    unittest.main()
