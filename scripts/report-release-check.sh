#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 版を出す前の release の検査 (release.yml の release-check) の赤を発信する (#2662)。
#
#   report-release-check.sh <結論> <記録> <test-log> [<debug探索の記録> <debug探索のlog> [<debug探索の結論>]]
# #3338: 日次へ移したdebug探索も同じ失敗起票経路に載せる。#3342: debug探索は release-check と
# 並走する別 job (geometry-exploration) になったので、その job の結論 (success / failure /
# cancelled / abandoned) を 6 番目で受ける。無ければ探索の結論は書かない (release-check の中で走っていた頃の呼び方)。
#
# 結論は release-check の `needs.release-check.result` (failure / cancelled / abandoned)。記録は xunit XML、
# test-log は検査の端末出力で、どちらも artifact から落とした先のパスである。記録と test-log は
# **無くてもよい** — ビルドで落ちた回は記録が無いので、そう名乗って起票する (黙ると赤が誰にも
# 届かない・#1295 と同じ形)。
#
# **この赤が届いた日は、版が出ていない。** release-check と geometry-exploration の**どちらも**
# 緑のときだけ release がタグを打つ (release.yml)。本文はそれを名乗り、直す PR が merge されれば
# 次の日次で出ることを案内する。
#
# **どちらの job が赤・切れかを本文の先頭で名乗り、緑の側の記録・出力は載せない** (#3342)。
# 載せると、探索の job だけが落ちた回に、緑の release の記録と端末出力の末尾が並び、読み手には
# release が落ちたように見える。緑の側の再現の案内も出さない。
#
# 発信の実体は scripts/report-check-failure.sh が持ち、ここが持つのは**固定タイトルと本文**
# だけである (report-scheduled-render.sh と同じ分け方)。落ちた検査の名前と文面は
# scripts/read-test-record.py --failure-messages が読む。
#
# 呼ぶのは release.yml の release-check-report で、GitHub ホストのジョブである。
# **`issues: write` を持つのはそのジョブだけ**で、検査を走らせる release-check には持たせない。
# 検査は scripts/tests/release_check_report_test.py。
set -euo pipefail

# リポジトリの owner/repo。**literal は scripts/repo-slug.sh の 1 箇所だけ** (#818)
# shellcheck source=scripts/repo-slug.sh
. "$(dirname "${BASH_SOURCE[0]}")/repo-slug.sh"
REPO="$(this_repo)"

# 重複起票を防ぐための固定タイトル。文言を変えると、変える前に立った Issue が
# 見つからなくなり二重に立つので、変えるときは open な分を先に畳む。
# 接頭辞が `fix(` なので triage.sh が Bug を付ける — 動いていたものが赤になった事象である
readonly TITLE="fix(release): 下限 OS の release の検査が落ちて、版を見送っている"

{ [ $# -eq 3 ] || [ $# -eq 5 ] || [ $# -eq 6 ]; } || {
  echo "使い方: report-release-check.sh <結論> <記録> <test-log> [<探索の記録> <探索のlog> [<探索の結論>]]" >&2
  exit 64
}
RESULT="$1"
RECORD="$2"
LOG="$3"
GEOMETRY_RECORD="${4:-}"
GEOMETRY_LOG="${5:-}"
GEOMETRY_RESULT="${6:-}"

here="$(dirname "${BASH_SOURCE[0]}")"

body=$(mktemp)
log=$(mktemp)
trap 'rm -f "$body" "$log"' EXIT

# どちらの job が赤・切れか。success 以外はすべて赤として扱う (skipped は release の needs が
# 緑でないので、起票の条件 (緑でも skipped でもない) には来ないが、来ても緑とは言わない)。
# 探索の結論を渡されない呼び方 (release-check の中で走っていた頃) は、探索の記録があれば赤と読む
RELEASE_RED=1
[ "$RESULT" = "success" ] && RELEASE_RED=0
GEOMETRY_RED=0
if [ -n "$GEOMETRY_RECORD" ] && [ "$GEOMETRY_RESULT" != "success" ]; then GEOMETRY_RED=1; fi

# 端末出力の末尾。落ちた理由は後ろに出る。上限は report-check-failure.sh の 200 行に収める。
# 赤の側だけを載せる
{
  if [ "$RELEASE_RED" = 1 ]; then
    printf '=== release (make test-release) ===\n'
    if [ -s "$LOG" ]; then
      tail -n 100 "$LOG"
    else
      printf '(test-log が無い: %s)\n' "$LOG"
    fi
  fi
  if [ "$GEOMETRY_RED" = 1 ]; then
    [ "$RELEASE_RED" = 1 ] && printf '\n'
    printf '=== debugの図形全探索 (make test-geometry-exploration) ===\n'
    if [ -s "$GEOMETRY_LOG" ]; then tail -n 80 "$GEOMETRY_LOG"; else printf '(探索のtest-logが無い)\n'; fi
  fi
} > "$log"

{
  cat <<'BODY'
版を出す前の release の検査 (`.github/workflows/release.yml` の `release-check`)、または並走する debug の図形の全探索 (同じ workflow の `geometry-exploration`) が緑で終わらなかった (落ちた・切れた・始まらなかったのどれか)。**この回は版を出していない** — 版は、この 2 つがどちらも緑の SHA にだけ打つ (#2662・#3342)。

見ているのは、**版にしようとした main の木**を下限 OS (GitHub ホストの `macos-26`) で `make test-release` したものである。GPU を要する検査は GitHub ホストではスキップされる (GPU 付きの release は専用機の定期が見る)。release でだけ出る赤は merge の前には止めないので、main には入りうる。

BODY
  # どちらの job が赤かを、詳細の前に名乗る
  printf '## どちらの job が赤か\n\n'
  if [ "$RELEASE_RED" = 1 ]; then
    printf -- '- `release-check`: **`%s`** (赤)\n' "${RESULT:-不明}"
  else
    printf -- '- `release-check`: `success` (緑。記録と出力は載せない)\n'
  fi
  if [ -n "$GEOMETRY_RECORD" ]; then
    if [ "$GEOMETRY_RED" = 1 ]; then
      printf -- '- `geometry-exploration`: **`%s`** (赤)\n' "${GEOMETRY_RESULT:-不明}"
    else
      printf -- '- `geometry-exploration`: `success` (緑。記録と出力は載せない)\n'
    fi
  fi
  printf '\n'
  if [ "$RELEASE_RED" = 1 ]; then
    printf '## 結論\n\n'
    case "$RESULT" in
      cancelled)
        printf '結論: `cancelled` — **job の timeout (`release.yml` の `timeout-minutes`) か、人の cancel で切れた。** 記録が無ければ、どこまで走ったかは下の「検査の出力」の末尾で読む\n\n'
        ;;
      abandoned)
        printf '結論: `abandoned` — **GitHub ホストの macOS の実行機が割り当てられず、検査は 1 つも走らなかった** (#4352)。変更の誤りではない。記録も出力も無い\n\n'
        ;;
      *)
        printf '結論: `%s`\n\n' "${RESULT:-不明}"
        ;;
    esac
    python3 "$here/read-test-record.py" --failure-messages "$RECORD"
  fi
  if [ "$GEOMETRY_RED" = 1 ]; then
    printf '\n## debugの図形全探索 (#3338)\n\n'
    case "$GEOMETRY_RESULT" in
      cancelled)
        printf '結論: `cancelled` — **`geometry-exploration` の timeout (`release.yml` の `timeout-minutes`) か、人の cancel で切れた。** 記録が無ければ、どこまで走ったかは下の「検査の出力」の探索の末尾で読む\n\n'
        ;;
      abandoned)
        printf '結論: `abandoned` — **GitHub ホストの macOS の実行機が割り当てられず、検査は 1 つも走らなかった** (#4352)。変更の誤りではない。記録も出力も無い\n\n'
        ;;
      "") ;;
      *)
        printf '結論: `%s`\n\n' "$GEOMETRY_RESULT"
        ;;
    esac
    python3 "$here/read-test-record.py" --failure-messages "$GEOMETRY_RECORD"
    # 検査側が既に失敗した回の報告。欠落/skipも文面にし、起票まで進める。
    # 本文は同じ落ち方の鍵でもあるため、SHA・時刻・所要は載せずartifactへ残す。
    python3 "$here/check-geometry-record.py" "$GEOMETRY_RECORD" --configuration debug | sed -n '/^結果:/,$p' || true
    printf '\n再現: `make test-geometry-exploration`。全探索の失敗・欠落でも、このSHAの版は出ない。\n'
  fi
  printf '\n'
  cat <<'BODY'

## 対処

**赤の結論が `abandoned` だけなら直すものは無い。** 次の日次の回でどちらも緑になり、版が出れば閉じる。ほかは次のとおり:

1. 上の落ちた検査 (記録が無ければ下の「検査の出力」) から、ビルドで落ちたか、検査が落ちたかを読む
2. 手元で再現する: `make test-release` (debug の全探索の側は `make test-geometry-exploration`)
3. 落ちた検査を入れた PR を探して直す。日次の 1 回には前の版からの PR が並ぶので、`git log <前の版のタグ>..<この run の SHA>` で候補を絞る

## 解消の判定

直す PR が merge された後、**次の日次の `release.yml` の run で `release-check` と `geometry-exploration` がどちらも緑になり、版が出れば解消**。急ぐなら、直す PR に `release:now` を付ける (merge の直後にこの検査を通って版が出る)。

**解消したらこの Issue を閉じる。** open な間は、次の赤は新しく立たずにこの Issue へ追記される (#2658)。閉じ忘れると、別の事象が前の事象の続きに見える。**閉じる前に、追記された分も同じ直しで解けたかを確かめる** — 別の原因なら、閉じる前に別の Issue へ起こす。
BODY
} > "$body"

bash "$here/report-check-failure.sh" \
  --title "$TITLE" \
  --log "$log" \
  --body-file "$body" \
  --key-file "$body" \
  --source '.github/workflows/release.yml の release-check-report が自動起票した (#2662)'
