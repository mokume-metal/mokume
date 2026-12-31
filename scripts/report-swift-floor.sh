#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 宣言した下限の Swift で本体を組む検査 (host-scheduled.yml の swift-floor) の赤を発信する (#4279)。
#
#   report-swift-floor.sh <結論> <端末出力>
#
# 結論は `needs.swift-floor.result` (failure / cancelled / abandoned)。端末出力は
# scripts/build-with-floor-swift.sh のもので、artifact から落とした先のパスである。**無くてもよい** —
# 始まらなかった回は出力が無いので、そう名乗って起票する (#1295 と同じ形)。
#
# 発信の実体は scripts/report-check-failure.sh が持ち、ここが持つのは**固定タイトルと本文**
# だけである (report-tsan.sh と同じ分け方)。
#
# **鍵は、結論と `error:` の行にする** (#2708)。端末出力は組み立ての順と所要が回ごとに揺れるので、
# そのまま鍵にすると同じ誤りでも毎回コメントになる。
#
# 呼ぶのは host-scheduled.yml の swift-floor-report で、`issues: write` を持つのはそのジョブだけである。
# 形は scripts/tests/host_scheduled_workflow_test.py、本文は scripts/tests/swift_floor_test.py。
set -euo pipefail

# 重複起票を防ぐための固定タイトル。変えるときは、open な分を先に畳む (report-tsan.sh と同じ)。
# 接頭辞が `fix(` なので triage.sh が Bug を付ける — 組めると宣言した版で組めないのは誤りである
readonly TITLE="fix(build): 宣言した下限の Swift で本体を組む定期の検査が落ちた"

[ $# -eq 2 ] || {
  echo "使い方: report-swift-floor.sh <結論> <端末出力>" >&2
  exit 64
}
RESULT="$1"
LOG="$2"

here="$(dirname "${BASH_SOURCE[0]}")"

body=$(mktemp)
log=$(mktemp)
key=$(mktemp)
trap 'rm -f "$body" "$log" "$key"' EXIT

errors() {
  [ -s "$LOG" ] || return 0
  # 図の中の写し (`- error:) は拾わない
  grep -E '^(/.*:[0-9]+:[0-9]+: )?error: ' "$LOG" | sort -u || true
}

# 端末出力の末尾。上限は report-check-failure.sh の 200 行に収める
{
  printf '=== scripts/build-with-floor-swift.sh ===\n'
  if [ -s "$LOG" ]; then
    tail -n 180 "$LOG"
  else
    printf '(端末出力が無い: %s)\n' "$LOG"
  fi
} > "$log"

{
  cat <<'BODY'
宣言した下限の Swift で本体を組む定期の検査 (`.github/workflows/host-scheduled.yml` の `swift-floor`) が緑で終わらなかった (落ちた・切れた・始まらなかったのどれか)。

見ているのは、その回の main の木を GitHub ホストの `macos-26` で、`Package.swift` の `swift-tools-version` が宣言する版の Swift を選んで `swift build` したものである。PR と queue の検査はもっと新しい Swift で組むので、下限で組めなくなった変更はここで初めて赤になる (#4279)。

BODY
  printf '## 結論\n\n'
  case "$RESULT" in
    cancelled)
      printf '結論: `cancelled` — **job の timeout (`host-scheduled.yml` の `timeout-minutes`) か、人の cancel で切れた。** 下限で組めるかは、この回では分からない\n\n'
      ;;
    abandoned)
      printf '結論: `abandoned` — **GitHub ホストの macOS の実行機が割り当てられず、組み立ては始まらなかった** (#4352)。変更の誤りではない。出力も無い\n\n'
      ;;
    *)
      printf '結論: `%s`\n\n' "${RESULT:-不明}"
      ;;
  esac
  printf '## 誤りの行\n\n'
  if [ -n "$(errors)" ]; then
    printf '重複を畳んだ `error:` の行 (先頭 40 行):\n\n```\n'
    errors | sed -n '1,40p'
    printf '```\n'
  else
    printf '端末出力に `error:` の行は無い\n'
  fi
  cat <<'BODY'

## 対処

- **結論が `abandoned`**: 直すものは無い。`host-scheduled.yml` を `workflow_dispatch` で起こし直すか次の定期の回を待ち、緑になればこの Issue を閉じる
- **「下限の Xcode が無い」**: イメージからその版の Xcode が消えた。同じ版の Swift を持つ Xcode がほかに在れば `scripts/build-with-floor-swift.sh` の `FLOOR_XCODE` を替える。無ければ、下限を上げるかどうかを人が決める
- **コンパイルの誤り**: 新しい Swift でだけ通る書き方が本体に入った。下限でも通る書き方へ直す。下限を上げないと直らないなら、上げずに人の判断を待つ

## 解消の判定

直す PR が merge された後、**次の定期の `host-scheduled.yml` の run (`workflow_dispatch` で起こしてもよい) で `swift-floor` が緑になれば解消**。

**解消したらこの Issue を閉じる。** open な間は、次の赤は新しく立たずにこの Issue へ追記される (#2658)。**閉じる前に、追記された分も同じ直しで解けたかを確かめる。**
BODY
} > "$body"

{
  printf '%s\n' "$RESULT"
  errors
} > "$key"

bash "$here/report-check-failure.sh" \
  --title "$TITLE" \
  --log "$log" \
  --body-file "$body" \
  --key-file "$key" \
  --source '.github/workflows/host-scheduled.yml の swift-floor-report が自動起票した (#4279)'
