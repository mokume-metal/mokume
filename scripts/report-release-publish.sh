#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 版の公開が途中で止まった回 (release.yml の release・cli・api-surface・publish の赤) を発信する
# (#4353・#4374・#4375)。
#
#   report-release-publish.sh <版> <release の結末> <cli の結末> <api-surface の結末> <publish の結末>
#
# 結末は `needs.<job>.result` (success / failure / cancelled / abandoned / skipped)。`abandoned` は、
# GitHub ホストの実行機の枠が取れず始まらなかった回である (#4352)。版は、決める前に release が
# 止まった回には空で渡る。
#
# **この赤が届いた日は、検査は緑である。** 直すのは検査の赤ではなく公開の続きなので、「版を出して
# いない」と名乗る report-release-check.sh とは Issue を分ける。
#
# 発信の実体は scripts/report-check-failure.sh が持ち、ここが持つのは**固定タイトルと本文と鍵**
# だけである。呼ぶのは release.yml の release-publish-report、検査は
# scripts/tests/release_publish_report_test.py。
set -euo pipefail

# リポジトリの owner/repo。**literal は scripts/repo-slug.sh の 1 箇所だけ** (#818)
# shellcheck source=scripts/repo-slug.sh
. "$(dirname "${BASH_SOURCE[0]}")/repo-slug.sh"
REPO="$(this_repo)"

# 重複起票を防ぐための固定タイトル。文言を変えると、変える前に立った Issue が
# 見つからなくなり二重に立つので、変えるときは open な分を先に畳む。
# 接頭辞が `fix(` なので triage.sh が Bug を付ける
readonly TITLE="fix(release): 版の公開が途中で止まっている"

[ $# -eq 5 ] && [ -n "$2" ] || {
  echo "使い方: report-release-publish.sh <版> <release の結末> <cli の結末> <api-surface の結末> <publish の結末>" >&2
  exit 64
}
VERSION="$1"
RELEASE_RESULT="$2"
CLI_RESULT="$3"
API_RESULT="$4"
PUBLISH_RESULT="$5"

body=$(mktemp)
key=$(mktemp)
log=$(mktemp)
err=$(mktemp)
trap 'rm -f "$body" "$key" "$log" "$err"' EXIT

base="${GITHUB_SERVER_URL:-https://github.com}/$REPO"

# いまどこまで進んだか。STATE は undecided (版が決まる前) / started (release が途中で止まった) /
# draft / published / unknown (引けなかった)。
#
# 起票の job の token は contents: read で、下書きは「無い」と返る。release が成功していれば下書きは
# あるので、見えない = まだ公開されていない、と読む。付いているファイルの一覧も下書きでは引けない
# ので、本文は job の結末だけを書き、一覧は解消の判定のコマンドで人が見る
STATE=unknown
if [ -z "$VERSION" ]; then
  STATE=undecided
elif [ "$RELEASE_RESULT" != success ]; then
  STATE=started
elif gh api "repos/$REPO/releases/tags/$VERSION" > /dev/null 2> "$err"; then
  STATE=published
elif grep -q 'HTTP 404' "$err"; then
  STATE=draft
else
  cat "$err" >&2
fi

printf '版: %s\nどこまで進んだか: %s\n' "${VERSION:-(決まる前に止まった)}" "$STATE" > "$log"

# いま利用者から何が見えるか
state_lines() {
  case "$STATE" in
    undecided)
      printf '版の番号を決める前に止まったので、この回はタグも Release も作っていない。打ち直しの回なら、前の回のタグや下書きが残っていることがある。\n'
      ;;
    started)
      printf '%s のタグと Release の下書きを作る途中で止まった。Release は公開されていない。タグまで打てたかは `git ls-remote --tags origin %s` で分かる。\n' "$VERSION" "$VERSION"
      ;;
    draft)
      printf '%s の Release は下書きのままで、利用者からは見えない。最新の版は前の版のままで、導入手順の URL もそちらを指す。タグは打ってあるので、SwiftPM からはこの版を引ける。\n' "$VERSION"
      ;;
    published)
      printf '版 [%s](%s/releases/tag/%s) は公開済みである。公開した後に、job だけが成功で終わらなかった。\n' "$VERSION" "$base" "$VERSION"
      ;;
    *)
      printf '%s の Release の状態を引けなかったので、下書きか公開済みかは分からない。\n' "$VERSION"
      ;;
  esac
}

# 1 つの job の行。$1=job $2=結末
job_line() {
  case "$2" in
    success)
      printf -- '- `%s`: `success`\n' "$1"
      ;;
    skipped)
      printf -- '- `%s`: `skipped` — 前の job が成功で終わらなかったので、走らなかった\n' "$1"
      ;;
    abandoned)
      printf -- '- `%s`: **`abandoned`** — GitHub ホストの実行機が割り当てられず、始まらなかった (#4352)。変更の誤りではない\n' "$1"
      ;;
    cancelled)
      printf -- '- `%s`: **`cancelled`** — 人の cancel か、job の時間の上限で切れた\n' "$1"
      ;;
    *)
      printf -- '- `%s`: **`%s`** — 落ちた。理由は run のログで読む\n' "$1" "${2:-不明}"
      ;;
  esac
}

{
  printf '**検査は緑だったが、版の公開が最後まで進まなかった** (`.github/workflows/release.yml`)。'
  state_lines
  printf '\n## どの job が、どう終わったか\n\n'
  job_line release "$RELEASE_RESULT"
  job_line cli "$CLI_RESULT" # mokume-macos-arm64.tar.gz
  job_line api-surface "$API_RESULT" # mokume-api-<版>.md と mokume-api-details-<版>.json
  job_line publish "$PUBLISH_RESULT"
  cat <<BODY

## 対処

1. 結末が \`failure\` の job があれば、先に run のログで理由を読む
2. 始まらなかった・切れただけなら、成功しなかった job を打ち直す。止まった所の続きから進み、配布ファイルが揃えば公開まで終わる。既に打ったタグは打ち直されない:

   \`\`\`bash
   gh run rerun ${GITHUB_RUN_ID:-<run>} --failed -R $REPO
   \`\`\`

   打ち直せるのは、run が始まってから 30 日までである。次の版が先に出ていても、最新の版は古いほうへ戻らない
3. タグの木の側の誤りなら、打ち直しても同じところで落ちる。直す PR を出して次の版で届ける。下書きまでできていれば、変更履歴だけを、最新にせずに公開できる:

   \`\`\`bash
   gh release edit ${VERSION:-<版>} --draft=false --latest=false -R $REPO
   \`\`\`

## 解消の判定

BODY
  if [ -n "$VERSION" ]; then
    printf '`gh release view %s -R %s --json isDraft,assets` で `isDraft` が `false` になり、`mokume-macos-arm64.tar.gz`・`mokume-api-%s.md`・`mokume-api-details-%s.json` の 3 つが揃えば解消。手順 3 で公開した版は、配布ファイルが無いままでよい。\n' \
      "$VERSION" "$REPO" "$VERSION" "$VERSION"
  else
    printf 'この run を打ち直して成功するか、次の `Release` の run が版を公開すれば解消。\n'
  fi
  cat <<BODY

**解消したらこの Issue を閉じる。** open な間は、次の赤は新しく立たずにこの Issue へ追記される (#2658)。**閉じる前に、追記された別の版の分も解消したかを確かめる。**
BODY
} > "$body"

# 同じ落ち方の鍵。同じ run の打ち直しがまた同じ形で終わった回は黙り、別の版の停止は追記で知らせる
printf '%s release=%s cli=%s api-surface=%s publish=%s\n' \
  "${VERSION:-undecided}" "$RELEASE_RESULT" "$CLI_RESULT" "$API_RESULT" "$PUBLISH_RESULT" > "$key"

bash "$(dirname "${BASH_SOURCE[0]}")/report-check-failure.sh" \
  --title "$TITLE" \
  --log "$log" \
  --body-file "$body" \
  --key-file "$key" \
  --source '.github/workflows/release.yml の release-publish-report が自動起票した (#4353)'
