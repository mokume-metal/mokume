#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 公開の追随 (publication の freshness) の赤を発信する (#4275)。
#
#   report-stale-publication.sh <freshness の検査の出力ファイル>
#
# 発信の実体は scripts/report-check-failure.sh が持ち、ここが持つのは**固定タイトルと
# 本文と鍵**だけである (report-dead-assets.sh と同じ線。判断の在処は共有の置き場の冒頭)。
#
# ## なぜ足したか
#
# freshness は赤くするだけで、2026-11-30・12-01・12-03 の 3 日続けて赤だったのに誰にも
# 届かなかった (#4275)。assets が 7 日見落とされた #1294 と同じ形で、publication.yml の
# 冒頭が「踏んだ日に、同じ共有の置き場を呼ぶ 1 本を足せばよい」と予告していた日に当たる。
#
# 呼び出しは .github/workflows/publication.yml、検査は scripts/tests/stale_publication_test.py。
set -euo pipefail

# リポジトリの owner/repo。**literal は scripts/repo-slug.sh の 1 箇所だけ** (#818)
# shellcheck source=scripts/repo-slug.sh
. "$(dirname "${BASH_SOURCE[0]}")/repo-slug.sh"
REPO="$(this_repo)"

# 重複起票を防ぐための固定タイトル。文言を変えると、変える前に立った Issue が
# 見つからなくなり二重に立つので、変えるときは open な分を先に畳む。
# 接頭辞が `fix(` なので triage.sh が Bug を付ける — 追随していた公開が古いまま残る事象で、
# AGENTS.md の「迷ったら Bug > Design > Docs > Task」に従う
readonly TITLE="fix(pages): 公開が main に追随していない"

LOG="${1:?freshness の検査の出力ファイルが必要}"
[ -f "$LOG" ] || { echo "freshness の検査の出力ファイルが無い: $LOG" >&2; exit 66; }

body=$(mktemp)
key=$(mktemp)
trap 'rm -f "$body" "$key"' EXIT

base="${GITHUB_SERVER_URL:-https://github.com}/$REPO"
# 引く先の正典は check-publication.py にある。ここに綴りを写さない (publication.yml と同じ)
site="$(python3 "$(dirname "${BASH_SOURCE[0]}")/check-publication.py" --print-site)"

{
  printf '定期の検査で、**公開 (%s) が手元の main に追随していない**か、公開された面が手元のカタログと合っていないことを検出した (理由は下の「検査の出力」)。\n\n' "$site"
  printf '公開は main への push ごとに [pages.yml](%s/blob/main/.github/workflows/pages.yml) が組んで配る。**ビルドの緑は公開の緑ではない** — 公開の段だけが落ちても、次の push が来るまで古い公開が配られ続け、Actions の画面を見に行かない限り誰も気付かない ([ADR-0027](%s/blob/main/docs/decisions/0027-readable-surfaces.md) 決定 3)。この起票がその追跡単位である。\n' "$base" "$base"
  cat <<BODY

## 対処

1. [pages.yml の run](${base}/actions/workflows/pages.yml) で、直近の main の公開が落ちていないかを見る。組み立て (\`make reference\`) は通り、\`actions/deploy-pages\` だけが GitHub 側の一時的な誤りで落ちていることがある (#4274)
2. 公開だけをやり直すなら、pages.yml を \`workflow_dispatch\` で起こす (main で)。組み立てが落ちているなら、その誤りを直す PR が先
3. 「印が無い」「印が履歴に無い」「custom domain・HTTPS」の赤は、公開の遅れではなく配信や設定の事故である。出力の手順に従う (\`scripts/check-publication.py\` の冒頭)
4. 「API リファレンスに出ていないものがある」は、印は新しいのに中身が欠けている — 配信の事故か、カタログと組み立ての食い違いである (\`scripts/check-published-reference.py\`)

## 解消の判定

\`python3 scripts/check-publication.py\` と、公開先に当てた \`python3 scripts/check-published-reference.py ${site} --catalog Documentation/mokume.docc\` が緑になれば解消 (publication.yml を \`workflow_dispatch\` で起こしてもよい)。

**解消したらこの Issue を閉じる。** open な間は、次の赤は新しく立たずにこの Issue へ追記される (#2658)。**閉じる前に、追記された分も同じ直しで解けたかを確かめる** — 別の原因なら、閉じる前に別の Issue へ起こす。
BODY
} > "$body"

# 同じ落ち方の鍵。遅れの文は、日ごとに動く値 (遅れたコミットの数・main の先端・何分前か) を
# 持つので、それを伏せる。**公開のコミットといちばん古い未公開のコミットは残す** — 同じ公開に
# 留まっている間は同じ鍵で、公開が進んでもまた遅れたなら別の赤として知らせる。問題の行
# (2 字下げ) が取れなかったとき (出力の形が変わった) は出力の全体にする — 毎回違うほうに倒れ、黙らない
grep '^  ' "$LOG" \
  | sed -E 's/[0-9]+ コミットぶん/N コミットぶん/; s/main: [0-9a-f]+/main: …/; s/[0-9]+ 分前/N 分前/' \
  > "$key" || true
[ -s "$key" ] || cp "$LOG" "$key"

bash "$(dirname "${BASH_SOURCE[0]}")/report-check-failure.sh" \
  --title "$TITLE" \
  --log "$LOG" \
  --body-file "$body" \
  --key-file "$key" \
  --source '.github/workflows/publication.yml が自動起票した (#4275)'
