#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 専用機の定期の検査の赤を発信する (#1983 / ADR-0019 決定 7 の段階 D)。
#
#   report-scheduled-render.sh <debug の結論> <debug の記録> <debug の test-log> \
#                              <release の結論> <release の記録> <release の test-log>
#
# 結論は専用機の job の `needs.<job>.result` (success / failure / cancelled / abandoned / skipped)。
# 記録は xunit XML、test-log は検査の端末出力で、どれも artifact から落とした先のパスである。
# 記録と test-log は**無くてもよい** — ビルドで落ちた回は記録が無いので、そう名乗って
# 起票する (黙ると赤が誰にも届かない・#1295 と同じ形)。
#
# **結論を名乗るのは、記録が無い理由の候補が結論で変わるからである** (#2084)。結論を知らずに
# 1 通りの案内を出すと、切れた回を「ビルドで落ちた」と読み違えさせる (#2211)。どちらの
# 場合も、**材料から分かることだけを言い、原因を 1 つに決めつけない**:
#
#   落ちた (failure)・記録が無いか読めない — 検査が記録を書く前に止まった。ビルドかジョブの
#     開始で落ちたか、検査のプロセスが記録を残さずに消えた (#1526。debug では
#     scripts/test-vanished.sh が名乗り、材料を scheduled-debug-record の test-vanished/ に残す)
#   切れた (cancelled) — 経路は job の timeout・人の cancel・concurrency の置き換え (run を
#     またいで同じ group に次の job が来ると、待っていた job を GitHub が cancel する) の 3 つで、
#     見分けない (ADR-0019 決定 7)。記録が無くても test-log があれば、ビルドか検査が走って
#     いる途中で切れたと言える (末尾にどこまで走ったかがある)。test-log も無ければ、始まる前か
#     test-log を書き始める前 (debug の ci-check の build 段は test-log に写さない) に切れた
#   始まらなかった (abandoned) — 実行機が割り当てられず、step が 1 つも走らなかった (#4352)
#
# 台帳の絵の artifact は、定期の run では scheduled-debug-ledger-shots で、debug が落ちた回に
# だけ上がる (render.yml)。render / render-pr の ledger-shots とは名前が違う。
#
# 発信の実体は scripts/report-check-failure.sh が持ち、ここが持つのは**固定タイトルと本文**
# だけである (report-dead-assets.sh と同じ分け方)。落ちた検査の名前と文面は
# scripts/read-test-record.py --failure-messages が読む。**メンテナを名指す (`--mention`・#3771)**
# — 11-05 は専用機の故障の定期の赤 (#3766) も、merge queue の #3760 と同じく bot の名義で
# 誰も名指さず、人の最初の応答まで 6 時間あまりかかった。
#
# 呼ぶのは .github/workflows/render.yml の scheduled-report で、GitHub ホストのジョブである。
# **`issues: write` を持つのはそのジョブだけ**で、専用機のジョブは contents: read・秘密なしの
# まま (ADR-0019 決定 7 の前提)。後続ジョブは専用機のジョブの結論と記録の artifact を読む
# だけである。検査は scripts/tests/scheduled_report_test.py。
set -euo pipefail

# リポジトリの owner/repo。**literal は scripts/repo-slug.sh の 1 箇所だけ** (#818)
# shellcheck source=scripts/repo-slug.sh
. "$(dirname "${BASH_SOURCE[0]}")/repo-slug.sh"
REPO="$(this_repo)"

# 重複起票を防ぐための固定タイトル。文言を変えると、変える前に立った Issue が
# 見つからなくなり二重に立つので、変えるときは open な分を先に畳む。
# 接頭辞が `fix(` なので triage.sh が Bug を付ける — 動いていたものが赤になった事象で、
# AGENTS.md の「迷ったら Bug > Design > Docs > Task」に従う
readonly TITLE="fix(render): 専用機の定期の検査が落ちている"

# 7 つ目 (任意) は例の絵の前後の比較 (scheduled-drift・#2706) の結論。failure / cancelled / abandoned のときだけ
# 節を足す。比べる job が落ちた・切れた回は区間が伸びるだけで、起票しなければ誰にも届かない
[ $# -eq 6 ] || [ $# -eq 7 ] || {
  echo "使い方: report-scheduled-render.sh <debug の結論> <debug の記録> <debug の test-log> <release の結論> <release の記録> <release の test-log> [<例の絵の比較の結論>]" >&2
  exit 64
}
DEBUG_RESULT="$1"
DEBUG_RECORD="$2"
DEBUG_LOG="$3"
RELEASE_RESULT="$4"
RELEASE_RECORD="$5"
RELEASE_LOG="$6"
DRIFT_RESULT="${7:-}"

here="$(dirname "${BASH_SOURCE[0]}")"

body=$(mktemp)
log=$(mktemp)
trap 'rm -f "$body" "$log"' EXIT

# 定期の debug が台帳の絵を上げる artifact の名前 (render.yml の scheduled-debug)
readonly DEBUG_SHOTS="scheduled-debug-ledger-shots"

# job の結論と、落ちた検査の名前と文面。記録が無い・読めないときは read-test-record.py が
# そう名乗り、無い理由の読み方は結論ごとにここが添える (冒頭の「結論を名乗るのは」)
job_section() { # $1=見出し $2=結論 $3=記録 $4=test-log $5=台帳の絵の artifact
  local form
  form=$(python3 "$here/read-test-record.py" --failures "$3")
  printf '### %s\n\n' "$1"
  case "$2" in
    cancelled)
      printf '結論: `cancelled` — **job の timeout (`render.yml` の `timeout-minutes`)・人の cancel・run をまたぐ重なり (concurrency の group に次の回の job が来て、待っていた job が置き換わった) のどれかで切れた。** どれかは見分けない (ADR-0019 決定 7)。run の画面の annotation に `exceeded the maximum execution time` があれば timeout である\n\n'
      case "$form" in
        missing | unreadable)
          if [ -s "$4" ]; then
            printf '記録は書き切る前に切れたので無いか、読めない (`%s`)。test-log はあるので、ビルドか検査が走っている途中で切れた。どこまで走ったかは、下の「検査の出力」の test-log の末尾で読む\n' "$3"
          else
            printf '記録も test-log も無い (`%s`)。job が始まる前か、test-log を書き始める前 (debug なら `make ci-check` の build 段) に切れた。どの step まで進んだかは run の画面で見る\n' "$3"
          fi
          ;;
        *) python3 "$here/read-test-record.py" --failure-messages "$3" ${5:+"$5"} ;;
      esac
      ;;
    abandoned)
      printf '結論: `abandoned` — **実行機が割り当てられず、検査は 1 つも走らなかった** (#4352)。変更の誤りではない。記録も出力も無い\n\n'
      ;;
    *)
      printf '結論: `%s`\n\n' "${2:-不明}"
      python3 "$here/read-test-record.py" --failure-messages "$3" ${5:+"$5"}
      if [ "$2" = failure ]; then
        case "$form" in
          missing | unreadable)
            printf '\n落ちて記録が無いか読めないのは、検査が記録を書く前に止まったときである — ビルドかジョブの開始で落ちたか、検査のプロセスが記録を残さずに消えた (#1526)。**専用機で前検査が `gpu-slot:` で赤になった回も、検査は起こされず記録が無い** — gpu-slot の期限切れの記録 (`wait-expired.json`) が残っていると、人が確かめて消すまで止まる (#2235)。下の「検査の出力」と run の画面 (前検査の出力に `gpu-slot:` があるか) で、どれかを読む。消えた回は test-log に「検査のプロセスが要約を残さずに終わった」と出て、debug なら材料が artifact `scheduled-debug-record` の `test-vanished/` に上がる\n'
            ;;
        esac
      fi
      ;;
  esac
  printf '\n'
}

# 端末出力の末尾。落ちた理由は後ろに出る。上限は report-check-failure.sh の 200 行に収める
log_tail() { # $1=見出し $2=test-log
  printf '=== %s ===\n' "$1"
  if [ -s "$2" ]; then
    tail -n 90 "$2"
  else
    printf '(test-log が無い: %s)\n' "$2"
  fi
}

{
  log_tail "debug (make ci-check の build・test・gpu-ran)" "$DEBUG_LOG"
  log_tail "release (make test-release-scheduled)" "$RELEASE_LOG"
} > "$log"

# Issue 本文の相対リンクは解決されないので、ADR へは絶対 URL で張る
adr_url="${GITHUB_SERVER_URL:-https://github.com}/$REPO/blob/main/docs/decisions/0019-drawing-verification.md"

{
  printf '専用機の定期の検査 (`.github/workflows/render.yml` の schedule・[ADR-0019](%s) 決定 7 の段階 D) が緑で終わらなかった (落ちた・切れた・始まらなかったのどれか)。\n\n' "$adr_url"
  cat <<'BODY'
この検査が見ているのは、**どの PR の前提でもない、main の最新の木**である。GPU を要する検査は GitHub ホストでは飛ぶので、落ちるのは手元か専用機でだけ見える赤で、放っておくと誰にも読まれない (#1086 は 9 日間、そのまま main に残った)。

走らせているのは 2 つ:

- **debug**: `make ci-check CI_CHECK_STEPS="build test gpu-ran" CI=` (台帳を含む。`render` と同じ)
- **release**: `make test-release-scheduled` — release の検査の全部 (台帳を含む。release でも debug と同じ台帳に合う — #1736)
- **例の絵の前後の比較**: 前回までに比べ終えた main の SHA から今の main までの区間 (#2706。落ちた・切れた回だけ、下に節が出る)

BODY
  job_section "debug" "$DEBUG_RESULT" "$DEBUG_RECORD" "$DEBUG_LOG" "$DEBUG_SHOTS"
  # release は絵を上げない。台帳の行が動けば、記録の失敗の文面に指紋が出る
  job_section "release" "$RELEASE_RESULT" "$RELEASE_RECORD" "$RELEASE_LOG" ""
  # 例の絵の前後の比較は xunit の記録を持たない。理由は run の要約と記録 (scheduled-drift.sh) にある
  case "$DRIFT_RESULT" in
    failure | cancelled | abandoned)
      printf '### 例の絵の前後の比較 (`scheduled-drift`・#2706)\n\n'
      printf '結論: `%s` — 前回までに比べ終えた main の SHA から今の main までの区間で、例の絵の画素のずれを描き比べる job (`scripts/scheduled-drift.sh`) が、比べ終えずに終わった。**この回の区間は閉じていない。次の回の区間が今回の分まで伸びる** (起点は success で終わった回から引く・`scripts/drift-base.sh`)。run の画面の `scheduled-drift` の要約に理由が出る: 起点を API から読めなかった・起点を前の job から受け取れなかった・起点の commit を取り寄せられなかった (取得の失敗)・描画のパスの一覧を読めなかった (`scripts/drawing-paths.txt`・#4249)・build か描画で落ちた・30 分で切れた (`cancelled`)・実行機が割り当てられず始まらなかった (`abandoned`)。\n\n' "$DRIFT_RESULT"
      ;;
  esac
  cat <<'BODY'
## 対処

**赤の結論が `abandoned` だけなら検査は走っておらず、直す検査は無い。** 専用機の runner が動いているかを見て、次の定期の回が緑になれば閉じる。ほかは次のとおり:

1. 上の debug・release の節から、**どちらの実行が・どう終わったか** (落ちた検査・切れた) を読む。記録が無いときの読み方は、その節が結論ごとに添えている
2. 手元で再現する (どちらも GPU が要る):
   - debug: `make ci-check CI_CHECK_STEPS="build test gpu-ran"`
   - release: `make test-release-scheduled`
3. 落ちた検査が同じ根の PR で入ったものなら、その PR か Issue に戻して直す。台帳の行が動いたのなら、書き換える前に絵を目で見る (ADR-0019 決定 3)。絵は、debug が落ちた (`failure`) 回にだけ、run の artifact `scheduled-debug-ledger-shots` に上がる (切れた回には上がらない)

## 解消の判定

手元で上の 2 つが緑になり、**次の定期の run (6 時間以内) も緑になれば解消**。定期の run は `workflow_dispatch` を持たない (ADR-0019 決定 7) ので、手で起こさず次の回を待つ。

**解消したらこの Issue を閉じる。** open な間は、次の赤は新しく立たずにこの Issue へ追記される (#2658)。閉じ忘れると、別の事象が前の事象の続きに見える。**閉じる前に、追記された分も同じ直しで解けたかを確かめる** — 別の原因なら、閉じる前に別の Issue へ起こす。
BODY
} > "$body"

bash "$here/report-check-failure.sh" \
  --title "$TITLE" \
  --log "$log" \
  --body-file "$body" \
  --key-file "$body" \
  --source '.github/workflows/render.yml の scheduled-report が自動起票した (#1983)' \
  --mention
