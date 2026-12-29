#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 版を出した後の配布ファイルの job (release.yml の cli・api-surface) の赤を発信する (#4353)。
#
#   report-release-assets.sh <版> <cli の結末> <api-surface の結末>
#
# 結末は `needs.<job>.result` (success / failure / cancelled / abandoned)。`abandoned` は、GitHub
# ホストの macOS の枠が取れず始まらなかった回である (#4352)。
#
# **この赤が届いた日は、版が既に出ている。** タグと Release は公開済みで、配布ファイルだけが無い。
# 「版を出していない」と名乗る report-release-check.sh とは直し方も閉じる条件も違うので、Issue を
# 分ける。
#
# 発信の実体は scripts/report-check-failure.sh が持ち、ここが持つのは**固定タイトルと本文と鍵**
# だけである。呼ぶのは release.yml の release-assets-report、検査は
# scripts/tests/release_assets_report_test.py。
set -euo pipefail

# リポジトリの owner/repo。**literal は scripts/repo-slug.sh の 1 箇所だけ** (#818)
# shellcheck source=scripts/repo-slug.sh
. "$(dirname "${BASH_SOURCE[0]}")/repo-slug.sh"
REPO="$(this_repo)"

# 重複起票を防ぐための固定タイトル。文言を変えると、変える前に立った Issue が
# 見つからなくなり二重に立つので、変えるときは open な分を先に畳む。
# 接頭辞が `fix(` なので triage.sh が Bug を付ける
readonly TITLE="fix(release): 出した版に配布ファイルが付いていない"

[ $# -eq 3 ] && [ -n "$1" ] || {
  echo "使い方: report-release-assets.sh <版> <cli の結末> <api-surface の結末>" >&2
  exit 64
}
VERSION="$1"
CLI_RESULT="$2"
API_RESULT="$3"

body=$(mktemp)
key=$(mktemp)
log=$(mktemp)
trap 'rm -f "$body" "$key" "$log"' EXIT

base="${GITHUB_SERVER_URL:-https://github.com}/$REPO"

# 1 つの job の行。$1=job $2=結末 $3=その job が付けるファイル
job_line() {
  case "$2" in
    success)
      printf -- '- `%s`: `success` (%s は付いている)\n' "$1" "$3"
      ;;
    abandoned)
      printf -- '- `%s`: **`abandoned`** — GitHub ホストの macOS の実行機が割り当てられず、始まらなかった (#4352)。変更の誤りではない。欠けるもの: %s\n' "$1" "$3"
      ;;
    cancelled)
      printf -- '- `%s`: **`cancelled`** — 人の cancel か、job の時間の上限で切れた。欠けるもの: %s\n' "$1" "$3"
      ;;
    *)
      printf -- '- `%s`: **`%s`** — 落ちた。理由は run のログで読む。欠けるもの: %s\n' "$1" "${2:-不明}" "$3"
      ;;
  esac
}

{
  printf '**版 [%s](%s/releases/tag/%s) は公開済みだが、配布ファイルが揃っていない。** 版を出した後に配布ファイルを作る job (`.github/workflows/release.yml` の `cli`・`api-surface`) が、成功で終わらなかった。\n\n' \
    "$VERSION" "$base" "$VERSION"
  printf '`mokume-macos-arm64.tar.gz` が欠けたままこの版が最新でいる間は、導入手順の URL (`releases/latest/download/mokume-macos-arm64.tar.gz`) が 404 になる。\n\n'
  printf '## どの job が、どう終わったか\n\n'
  # 文中のバッククォートは Markdown の綴りで、展開させない
  # shellcheck disable=SC2016
  job_line cli "$CLI_RESULT" '`mokume-macos-arm64.tar.gz`'
  job_line api-surface "$API_RESULT" "\`mokume-api-$VERSION.md\`・\`mokume-api-details-$VERSION.json\`"
  cat <<BODY

いま Release に付いているファイルは、下の「検査の出力」にある。

## 対処

1. 結末が \`failure\` の job があれば、先に run のログで理由を読む。タグの木の側の誤りなら打ち直しても同じところで落ちるので、直す PR を出して次の版で届ける
2. 始まらなかった・切れただけなら、成功しなかった job を打ち直す。版は打ち直されず、同じタグの木から配布ファイルだけが作られる:

   \`\`\`bash
   gh run rerun ${GITHUB_RUN_ID:-<run>} --failed -R $REPO
   \`\`\`

打ち直せるのは、run が始まってから 30 日までである。

## 解消の判定

\`gh release view $VERSION -R $REPO --json assets --jq '.assets[].name'\` に、上の 3 つのファイルが揃えば解消。

**解消したらこの Issue を閉じる。** open な間は、次の赤は新しく立たずにこの Issue へ追記される (#2658)。**閉じる前に、追記された別の版の分も揃ったかを確かめる。**
BODY
} > "$body"

# いま付いているファイル。引けなくても起票は止めない
{
  printf '%s に付いているファイル:\n' "$VERSION"
  if names=$(gh release view "$VERSION" -R "$REPO" --json assets --jq '.assets[].name'); then
    printf '%s\n' "${names:-(1 つも無い)}"
  else
    printf '(一覧を引けなかった)\n'
  fi
} > "$log"

# 同じ落ち方の鍵。版と run は 1 対 1 なので、同じ鍵になるのは同じ run の打ち直しがまた同じ形で
# 終わった回だけで、別の版の欠けは追記で知らせる
printf '%s cli=%s api-surface=%s\n' "$VERSION" "$CLI_RESULT" "$API_RESULT" > "$key"

bash "$(dirname "${BASH_SOURCE[0]}")/report-check-failure.sh" \
  --title "$TITLE" \
  --log "$log" \
  --body-file "$body" \
  --key-file "$key" \
  --source '.github/workflows/release.yml の release-assets-report が自動起票した (#4353)'
