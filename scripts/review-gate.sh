#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# ADR-0002 / ADR-0031 のマージ判定のうち、**GitHub にできないことだけ**を見る。
#   - PR は Issue に紐づく (Closes #N)。**GitHub が実際に作った紐づけを読む** —
#     本文の文字列ではない (下の「1.」)。例外は no-issue ラベルでのみ許す
#     (PR に付けるラベルは CI の判定を変える no-issue・release:now・no-visual-change の 3 つで、
#      ここが読むのは no-issue だけ — AGENTS.md「PR」のラベルの項。dependabot の PR には
#      .github/dependabot.yml が no-issue を自動で付ける)
#   - 対象 Issue に verify: ラベルが無ければ、完了条件が未確定のまま実装に入っている
#   - PR 本文の「確認方法」節に、閉じる Issue の番号がすべて現れる (ADR-0031 決定 2)
#   - 閉じる Issue に Bug が含まれるなら、PR 本文に空でない「反証」の節があり、応えが
#     「起票した」の行は理由の語 (約束の選択 / 根が違う) を持つ (ADR-0040 決定 4・#2302 —
#     下の「4.」)
#   - AGENTS.md を合流先との分岐点より長くした PR は、本文に増分の宣言があり実測と一致する
#     (#1668 — 下の「AGENTS.md の増分」)
#
# **承認はどこでも判定しない。** ルールセットは承認を要求せず (ADR-0044)、ここが見るのは
# 変更要求 (Changes requested) が残っていないことだけである (下の「5.」)。
# かつてはルールセットの required_reviewers が重要パスに承認を要求し、下に「誰も承認できない
# PR」を差し戻す節 (ADR-0007 の不変条件) があった。ADR-0044 が承認のゲートごと外した (#2108)。
#
# ## かつてここには承認待ちがあった
#
# verify: human の Issue に紐づく PR には Approve を要求し、待っている間を終了コード 20 で
# 表していた (ADR-0002 決定 3)。263 件のマージで測ったところ、**この経路が固有に承認を
# 要求したのは 36 件で、変更要求は 1 件も出ず、初承認までの中央値は 11 分**だった —
# 止めていたのではなく待たせていただけである (#618)。ADR-0031 がこれを畳み、代わりに
# 上の 3 つ目 (対応表) を置いた。
#
# 承認をこのスクリプトで判定しないほど、pr-gate の赤は本物の差し戻しに近づく。20 を扱う
# ci.yml の approval-signal ジョブと scripts/request-review.sh も一緒に消えた —
# #111 / #256 / #282 / #494 / #575 / #577 / #583 / #584 が積んだ修正は、どれも
# 「ラベル由来の承認がある」前提では正しかった。前提のほうを畳んだのであって、
# それらが間違っていたわけではない。
#
# 終了コードは 2 つ。
#
#   0   通過
#   1   差し戻し (Issue 紐づけなし・verify ラベルなし・対応表なし・反証の節なし・
#       変更要求・対象 Issue を読めない・AGENTS.md の増分が宣言と
#       合わない・AGENTS.md を読めない)
#
# 使い方: review-gate.sh <PR番号> (要 GH_TOKEN / gh 認証)
set -euo pipefail

PR="${1:?PR 番号が必要}"
# リポジトリの owner/repo。**literal は scripts/repo-slug.sh の 1 箇所だけ** (#818)
# shellcheck source=scripts/repo-slug.sh
. "$(dirname "${BASH_SOURCE[0]}")/repo-slug.sh"
REPO="$(this_repo)"
# 変更ファイルの取り方は 1 か所に保つ (#793) — gh pr view の files は上限のある口なので、
# 大きな PR では一覧からファイルが落ちる
# shellcheck source=scripts/pr-files.sh
. "$(dirname "${BASH_SOURCE[0]}")/pr-files.sh"
# コードブロック・HTML コメントの中の行を生きた行と読まない規則は 1 か所に保つ (#2816)。
# 本文を行で読む検査 (body_section・増分の宣言) はここを通す
# shellcheck source=scripts/markdown-live.sh
. "$(dirname "${BASH_SOURCE[0]}")/markdown-live.sh"

# 反証の「起票した」に理由の語を求めるのは、この日時より後に出た PR だけ (#2302)。この版が入る
# 前に出ていた PR の本文は、語を持たない形で書かれている
readonly REFUTE_REASON_FROM='2026-10-22T00:00:00Z'

fail() { # $1=理由 $2=次にすること (省略可)
  echo "review-gate: 差し戻し — $1" >&2
  # **省いた呼び出しを bash のエラーにしない。** set -u の下で素の $2 を読むと、
  # 理由の行の直後に「unbound variable」が並ぶ (#864)
  [ $# -lt 2 ] || echo "次にすること: $2" >&2
  exit 1
}

# 差し戻しの後に本文を直す・ラベルを付ける・変更要求を解いてもらう人への案内。
#
# このゲートは pr-gate (.github/workflows/pr-gate.yml) の中で走る。本文の編集・ラベルの付け外し・
# レビューの投稿と却下で pr-gate の新しい run が作られ、必須は作成順で最新の run (check suite) の
# 結論を読む (規則は scripts/ci-gate.sh 冒頭の「必須の判定が読む check run」・#2577)。直した後の
# run はその出来事の後に PR を読むので、打ち直しは要らない (#2668 の probe)。pr-gate は concurrency
# を持たないので run は打ち切られない (#2716)。例外は手で cancel した run が最新の suite に残った
# ときで、その run を打ち直す。差し戻しの文面には書かない —
# 打ち切られた run は文面を出さないので、文面を読む人の手元の run は赤である
#
# かつて (#2134〜#2669) は ci.yml の ci-gate の needs に居て、直しても赤かった run の ci-gate が
# 同じコミットに残り、必須チェックを赤のままにした (#259)。文面は打ち直しまで案内していた。
# 作法の検査が ci-gate を離れた (#2669) ので、その案内を畳んだ。
#
# Issue 側のラベル操作は PR の run を起こさないので、verify: の差し戻しはこの関数を使わず、
# 打ち直しを直に案内する。
#
# 差し戻しの文言が同じ末尾を持つので、ここ 1 箇所に置く
after_fix_note() {
  cat <<'EOF'
**直せば付け直されます (打ち直しは要りません)。** 本文の編集・ラベルの付け外し・変更要求の
解除で pr-gate の新しい run が作られ、必須はその (作成順で最新の) run の結論を読みます。
EOF
}

# 対応表が無いときの差し戻し文言。**$( … ) の中に置かない** — macOS の bash 3.2 は
# $( … ) の対応括弧を探すとき、ヒアドキュメントの本文まで走査対象にし、本文の $( や行頭の #
# を誤認して bad substitution になる (#160 と同じ形)。関数に切り出すと $( … ) の外へ出る
missing_table_message() {
  cat <<'EOF'
PR 本文の「## 確認方法」節に、閉じる Issue ごとに **完了条件と、それを何でどう
確かめたか** を書いてください。まとめて閉じるなら Issue ごとに分けて書きます。

  ## 確認方法

  ### Closes #123

  | 完了条件 | 着手時の現況 | 確かめたこと |
  | --- | --- | --- |
  | 1. …… | まだ有効 | `make ci-check` が緑 (…) |

**見ているのは番号が現れることだけで、中身の正しさは見ていません。** 防いでいるのは
書き忘れで、正しさの担い手は読む人間と AI の目です (理由: ADR-0019 決定 1)。

Issue を閉じない例外 PR なら no-issue ラベルを付けてください (この検査ごと外れます)。

EOF
  after_fix_note
}

# 反証の節が無い・空のときの差し戻し文言。上と同じ理由で $( … ) の外に置く
missing_refute_message() {
  cat <<'EOF'
閉じる Issue に Bug が含まれる PR は、本文に「## 反証」節を置き、独立した反証役の
指摘と、それぞれへの応えを書いてください。

  ## 反証

  | 指摘 | 根拠 | 応え |
  | --- | --- | --- |
  | 同じ形の口がもう 1 つある | Sources/…/Foo.swift:42 | 直した (この PR) |
  | 呼び出し元の … が壊れうる | Sources/…/Bar.swift:17 | 起票した #N (約束の選択) |
  | 根ではなく症状を塞いでいる | Sources/…/Baz.swift:88 | 当たらない: 理由 |

反証役はプランも完了条件も渡されないサブエージェントで、Issue の症状と差分だけから
兄弟の口・壊しうる経路・根か症状かを探します。**自分で兼ねてはいけません** (プランを
知る目は独立ではありません)。起動手順は .claude/skills/bug-refute/SKILL.md にあります。
指摘が 1 件も無かったなら、そう書けば空ではありません。

**見ているのは節があって中身が空でないことだけで、中身の正しさは見ていません**
(HTML コメントだけの節は空とみなします)。防いでいるのは反証役の起こし忘れです
(理由: ADR-0040 決定 4・ADR-0019 決定 1)。

EOF
  after_fix_note
}

# 反証の「起票した」の行に、理由の語が無いときの差し戻し文言 (#2302)。$1 = その行 (改行区切り)
missing_filing_reason_message() {
  cat <<EOF
「## 反証」の表で、応えが「起票した」の行は、同じ PR で直さない理由の語を添えてください。
語は 2 つだけです。

  起票した #N (約束の選択)   約束 (不変条件・契約) を決める・変える判断が要る。完了条件を書けないので、
                              メンテナの判断を待つ
  起票した #N (根が違う)     この PR の説明では筋が通らない別の根。完了条件を書いて起票する

**「範囲が大きい」「未実測」「差分の外」は理由に認めません。** 同じ根の兄弟は、同じ PR で直すのが
既定です (AGENTS.md の「作業中に踏んだ問題」の表の 1 行目)。直すなら応えを「直した」にしてください。

語の無い行:
$1

見ているのは、応えの欄が「起票した」で始まる行に、(約束の選択) か (根が違う) があることだけで、
どちらの語が正しいかは見ていません (理由: #2302)。手順は .claude/skills/bug-refute/SKILL.md の
「4. 対応する」にあります。

EOF
  after_fix_note
}

# PR 本文 (標準入力) から、$1 を含む見出しの節を切り出す。開始より浅い (または同じ)
# 見出しが来るまでを節とみなし、節の中の小見出しは内容として残す。見出しの階層は
# 問わない (## でも ### でもよい)。
#
# **コードブロック (``` / ~~~) と、行頭から始まる HTML コメントの中の行は見出しではない**
# (#2768・#2816)。リリースノートの見本のように # で始まる行を載せたブロックが節の途中に
# あっても、節はそこで切れず、ブロックの中身は節の内容として残る。行の読みは
# scripts/markdown-live.sh の md_kind が持つ (CommonMark = GitHub の描画に合わせる: フェンスの
# 字下げ・長さ・閉じ忘れ、コメントの中の ```、リスト項目の中の閉じ忘れフェンスの暗黙の終わり)
#
# $2 に heading を渡すと節の中身ではなく、見出しがあったかどうか (あれば found を 1 行)
# だけを返す。見出しの有無を呼び出し側が別の正規表現で数えると、ブロックの中の見出しを
# 数えて切り出しと食い違う。最後まで読んでから答えるのは、途中で抜けると書き手が
# SIGPIPE で止まるからである (#1900)
#
# **切り出しの形は 1 つに保つ** — 「確認方法」(下の「3.」) と「反証」(下の「4.」) で
# 同じ規則を使う。写しを 2 つ持つと、片方だけが直って節の境界が食い違う (#1662)
body_section() {
  awk -v word="$1" -v mode="${2:-section}" "$MARKDOWN_LINES_AWK"'
    function out(s) { if (mode == "section") print s }
    {
      if (md_kind($0)) {
        if (inside) out($0)
        next
      }
    }
    /^#+[[:space:]]/ {
      match($0, /^#+/); lvl = RLENGTH
      if (index($0, word)) { inside = 1; found = 1; start = lvl; next }
      if (inside && lvl <= start) inside = 0
    }
    inside { out($0) }
    END { if (mode == "heading" && found) print "found" }
  '
}

# 反証の節 (標準入力) から、応えの欄が「起票した」で始まるのに、理由の語 (約束の選択 / 根が違う) が
# 括弧に入っていない表の行を、行ごとに返す (#2302)。表の行は先頭が | の行で、応えは最後の空でない欄。
# コードブロックと HTML コメントの中の行は、表の行と読まない (body_section と同じ規則)。
# 全角の括弧も認める (alternation で書く — mawk は bracket expression を byte で読む)
unreasoned_filings() {
  awk "$MARKDOWN_LINES_AWK"'
    { if (md_kind($0)) next }
    /^[[:space:]]*\|/ {
      n = split($0, cell, "|")
      ans = ""
      for (i = n; i >= 1; i--) {
        c = cell[i]; gsub(/^[[:space:]]+|[[:space:]]+$/, "", c)
        if (c != "") { ans = c; break }
      }
      if (ans ~ /^起票した/ && ans !~ /(\(|（)(約束の選択|根が違う)(\)|）)/) print $0
    }
  '
}

# 標準入力から HTML コメント (<!-- … -->、行をまたいでよい) を除く。テンプレートの
# 案内はコメントで書かれているので、見出しだけ残して中身を書かなかった節は、これを
# 通すと空白だけになる
strip_html_comments() {
  awk '
    {
      line = $0; out = ""
      while (1) {
        if (incomment) {
          e = index(line, "-->")
          if (!e) { line = ""; break }
          line = substr(line, e + 3); incomment = 0
        }
        s = index(line, "<!--")
        if (!s) { out = out line; break }
        out = out substr(line, 1, s - 1); line = substr(line, s + 4); incomment = 1
      }
      print out
    }
  '
}

# pr-gate の先頭が取った事前取得があればそれを読む (#3261。無ければ gh pr view と同じ)
pr_json=$(pr_view_json "$REPO" "$PR" \
  body,labels,latestReviews,closingIssuesReferences,baseRefName,headRefOid,createdAt)
pr_labels=$(jq -r '[.labels[].name] | join("\n")' <<<"$pr_json")
# **変更ファイルだけ別の口から取る** (#793)。同じ gh pr view にまとめると呼び出しは
# 1 回で済むが、files は GraphQL の接続で上限があり、大きな PR では後半が落ちる —
# 落ちても赤くならず、AGENTS.md の増分の判定 (下の「6.」) が黙って素通りする。呼び出しが 1 回増えるのは
# 正しさとの引き換えである。読めなければここで落ちる (上の pr_json と同じ向き)
pr_paths=$(pr_files "$REPO" "$PR")

# 1. 対象 Issue の解決 — **GitHub が実際に作った紐づけを読む** (複数あれば全て検査)。
#
#    本文を正規表現で照合していた頃は、コードスパンに入れた `Closes #N` を通していた。
#    GitHub は closing keyword をコードスパン・引用・打ち消しの中では読まないので、
#    検査は緑のままマージされ、Issue は開いたまま残った (#307 の実例 → #309)。この検査が
#    守りたいのは「本文にそれらしい文字列があること」ではなく「マージしたら Issue が
#    閉じること」なので、GitHub 自身の答え (closingIssuesReferences) を見る。
#    書いてあるが効かない形はこれでまとめて弾ける。
#
#    **複数を閉じてよい** (ADR-0031 決定 3)。1 PR の粒度は「1 つの説明で筋が通る範囲」で、
#    同じ親の sub-issue 群も、作業中に踏んで起票した障害もまとめられる。粒度が大きく
#    なっても追跡が効くのは、下の「3.」が Issue ごとに対応表を要求するからである。
#
#    他リポジトリを指す紐づけ (Closes owner/repo#N) は落とす。下の verify ラベル照会は
#    自リポの番号を前提にしており、別リポの番号をそのまま渡すと**同じ番号の無関係な
#    Issue** を見にいく (正規表現の頃はこの形に一致しなかったので、素直に読むと
#    かえって新しい誤りが入る)
issues=$(jq -r --arg repo "$REPO" '
    [ .closingIssuesReferences[]?
      | select((.repository.owner.login + "/" + .repository.name) == $repo)
      | .number ] | unique | .[]' <<<"$pr_json")
if [ -z "$issues" ]; then
  if grep -qx "no-issue" <<<"$pr_labels"; then
    echo "review-gate: no-issue ラベルによる例外 PR (Issue 紐づけなし)"
  else
    # 下のヒアドキュメントで Issue 番号を「空白 + #」の形で書かないこと。bash 3.2
    # (macOS の /bin/bash) は $( ) の対応括弧を探すときに空白直後の # を行コメントと
    # 読み、閉じ括弧ごと飲んで bad substitution になる
    fail "PR が Issue に紐づいていない (GitHub が Closes #N を認識していない)" \
         "$(cat <<'EOF'
対象 Issue を本文の「確認方法」節に '### Closes #N' の小見出しで書いてください (PR テンプレートの
見本の形)。**コードスパン (バックティック)・引用・打ち消しの中に入れると GitHub は読まず**、
書いてあっても紐づきません (#307・#309)。
書いたのに差し戻される場合は、まずそこを疑ってください。

Issue を閉じない例外 PR なら no-issue ラベルを付けてください。**PR の作成と同時に付けます**
(gh pr create --label no-issue。通常は最初の run から通ります。gh は PR を作ってからラベルを
付けるので、まれに作成の run がラベルの付く前を読んで赤くなりますが、必須は後から作られる
ラベルの run の結論を読みます)。
作ってしまった PR には、あとから付けても付け直されます。

EOF
after_fix_note
)"
  fi
fi

# 2. 各対象 Issue の verify ラベル。
#
#    **見るのは有無だけである** (ADR-0031 決定 1)。かつては verify: machine と
#    verify: human を読み分け、後者に人間の Approve を要求していたが、分類そのものが
#    実測で機能していなかった (#618 — 上の「かつてここには承認待ちがあった」)。
#    ラベルが表すのは「完了条件が固まっている」ことだけになった。
#
#    **不在が未トリアージを表す**構造は変わらない。付け損ねれば Issue はラベルを
#    持たないまま = 着手できない状態で残る (ADR-0002 決定 1 が status: needs-triage を
#    廃止したときと向きが揃っている)
#
#    同じ応答から Issue の型も控える (下の「4.」が読む)。問い合わせを分けないのは、
#    1 回で取れるものを 2 回引かないためである。
#
#    **読めなかったら理由を名乗って落ちる。** 代入の中の gh が失敗すると set -e で
#    そのまま終わり、review-gate としては何も言わずに赤くなる。issueType は gh 2.94.0
#    からの欄で (scripts/ready-queue.sh の冒頭)、CI の gh がそれより古ければここに当たる。
#    欄が応答に無いときも同じに扱う — 型が分からないまま Bug でないと読むと、4. が
#    黙って外れる (#1662)
bug_issues=""
for n in $issues; do
  ijson=$(gh issue view "$n" -R "$REPO" --json labels,issueType) ||
    fail "対象 Issue #$n の labels / issueType を読めなかった (上の gh のエラーを参照)" \
         "gh が issueType を知らない版なら (gh 2.94.0 から) gh を上げる。権限や通信の失敗なら、直してからこの check を再実行する"
  jq -e 'has("issueType")' <<<"$ijson" >/dev/null ||
    fail "対象 Issue #$n の応答に issueType が無い (Bug かどうかを判定できない)" \
         "gh を 2.94.0 以降に上げて、この check を再実行する"
  ilabels=$(jq -r '[.labels[].name] | join("\n")' <<<"$ijson")
  if [ "$(jq -r '.issueType.name // ""' <<<"$ijson")" = "Bug" ]; then
    bug_issues="$bug_issues #$n"
  fi
  if grep -q '^verify: ' <<<"$ilabels"; then
    echo "review-gate: #$n はトリアージ済み"
  else
    # Issue 側のラベル操作は PR の run を起こさない。pr-gate の run は打ち直せば API から
    # 読み直すので通る (after_fix_note の上の注記)
    fail "対象 Issue #$n に verify: ラベルが無い (完了条件が未確定のまま実装に入っている)" \
         "Issue 本文に完了条件を固める (調べて本文に書くところまではしてよい)。**verify: triaged を付けてよいのは完了条件を知る起票者だけ**で、エージェントは自分で起票し条件を書いた Issue に限る (AGENTS.md「着手」1)。他の人が起票した Issue なら自分では付けず、本文に固めたことを Issue にコメントして、付与を起票者 (メンテナ) に頼む。付いたら、pr-gate の赤い run を打ち直す (gh run rerun ${GITHUB_RUN_ID:-<run-id>} --failed。本文を編集して新しい run を起こしてもよい)。Issue 側のラベル操作は PR の run を起こさないので、自動では再評価されない"
  fi
done

# 3. 完了条件 × 検証の対応表 (ADR-0031 決定 2)。
#
#    承認を外した代わりに置いた記録である。**見るのは構造の有無だけ** — 「確認方法」の
#    節があり、閉じる Issue の番号がそこにすべて現れることを見て、書いてある内容が
#    正しいかは見ない。scripts/check-drawing-evidence.sh と同じ形で (ADR-0019 決定 1)、
#    防いでいるのは書き忘れであって意図的な迂回ではない。
#
#    節の綴りは .github/pull_request_template.md と揃える。見出しの階層は問わない
#    (## でも ### でもよい) が、「確認方法」を含む見出しから次の同階層以上の見出しまでを
#    節とみなす。
#
#    no-issue の PR には閉じる Issue が無いので、対応する完了条件も無い — 検査ごと外れる。
#
#    実測の背景: 直近 100 PR に付いたコメントは 32 件 (0.32/PR)、行単位のレビューは
#    0 件だった。承認が形式であっても「人が一度見た」という印ではあったので、外すなら
#    代わりの記録が要る (#618)
if [ -n "$issues" ]; then
  # 「確認方法」を含む見出しから、開始より浅い (または同じ) 見出しが来るまでを節とみなす。
  # 節の中の小見出し (### Closes #N) は内容として残す — 番号がそこにしか無い書き方が
  # 自然だからである
  section=$(jq -r '.body // ""' <<<"$pr_json" | body_section 確認方法)
  missing=""
  # -w で境界を見る。#618 は拾い #6180 は拾わない。**グループの中に ^ や $ を書かない** —
  # POSIX の ERE ではアンカーの位置が未定義で、BSD grep は (^|[^0-9])#N([^0-9]|$) を
  # 一致させない (macOS の手元だけ静かに素通りする形になる)
  for n in $issues; do
    grep -qw "#$n" <<<"$section" || missing="$missing #$n"
  done
  if [ -n "$missing" ]; then
    fail "PR 本文の「確認方法」節に、閉じる Issue の対応表が無い (${missing# })" \
         "$(missing_table_message)"
  fi
  echo "review-gate: 確認方法の節に対象 Issue の対応表を確認"
fi

# 4. Bug を閉じる PR の反証 (ADR-0040 決定 4)。
#
#    直近の fix PR 23 件は、原因の特定と再現テストはよくできていたが、兄弟の口を探さず、
#    同じ根のバグが後から 1 件ずつ出ていた。レビューコメントは 0 件で、棚卸し・プラン・
#    実装・検証を同じエージェントが担うので、**完了条件の範囲がそのまま調べる範囲の
#    上限になる** (#1659)。プランと完了条件を渡されない反証役の指摘と、それへの応え
#    (直した / 起票した / 当たらない+理由) を PR 本文に残させる。
#
#    **見るのは構造の有無だけである** — 「反証」を含む見出しの節があり、HTML コメントと
#    空白を除いて中身が残ること。指摘の質も応えの妥当性も見ない (3. と同じ形 —
#    ADR-0019 決定 1)。防いでいるのは反証役を起こし忘れることで、意図的な迂回ではない。
#
#    節の綴りは .github/pull_request_template.md の「## 反証」と揃える。境界の規則は 3. と
#    同じ (body_section)。
#
#    対象は閉じる Issue に Bug 型が 1 つでも含まれる PR だけ。Bug でない PR には問わない
#    (同じ PR でまとめて閉じる Task・Docs があっても、Bug があれば問う)。
#
#    採られた率 (指摘のうち「直した」「起票した」の割合) がほぼ 0 なら畳む (ADR-0040
#    決定 4)。数え直しは #1663
#
#    **応えが「起票した」の行は、理由の語 (約束の選択 / 根が違う) を括弧に持つ** (#2302)。
#    反証役が merge 前に見つけた指摘のうち、起票へ回った 16 件を読むと、同じ根で同じ PR に
#    入るべきだったもの (表の 1 行目) が 5 件あり (#1823・#1830・#1873・#1913・#1942)、反証の
#    行は起票の理由に「未実測」「範囲が大きい」「差分の外」と書いていた。表が起票を認める理由は
#    「約束の選択」と「根が違う」だけで、その 2 語以外は認めない。**見るのは語の有無だけで**、
#    どちらの語が正しいかは見ない (ADR-0019 決定 1)。既存の「反証」の検めを広げる形で、
#    新しい検査は足さない。語を求めるのは REFUTE_REASON_FROM より後に出た PR だけである
if [ -n "$bug_issues" ]; then
  refute=$(jq -r '.body // ""' <<<"$pr_json" | body_section 反証)
  # 見出しだけの節 (中身が空) と節そのものが無い場合を分けて名乗る。見出しの有無は
  # 本文の見出し行を直接見る — 切り出した中身が空でも見出しはあったかもしれない
  # **here-string で読む** (#1900)。pipefail の下で `… | grep -q` と書くと、grep が最初の行で
  # 抜けたときに書き手が SIGPIPE で止まり、長い本文ほど条件が裏返る
  body=$(jq -r '.body // ""' <<<"$pr_json")
  # コードブロックの中の見出しを数えないよう、切り出しと同じ規則 (body_section) で見る
  if [ -z "$(body_section 反証 heading <<<"$body")" ]; then
    fail "閉じる Bug (${bug_issues# }) の PR 本文に「反証」の節が無い" \
         "$(missing_refute_message)"
  fi
  # 本文の末尾に付くエージェントの署名 (--- と <sub>🤖 Assisted by …</sub>。#3149。クラウドの
  # セッションでは自動で付く _Generated by [Claude Code](…)_。#4412) は節の中身に
  # 数えない。「前の直しの見落とし」を消すと反証が最後の節になり、署名だけで空でなくなる
  refute_text=$(strip_html_comments <<<"$refute" |
    grep -vE '^[[:space:]]*(-{3,}|<sub>🤖 Assisted by.*</sub>|_Generated by \[Claude Code\]\(.*\)_)[[:space:]]*$' || true)
  if ! grep -q '[^[:space:]]' <<<"$refute_text"; then
    fail "閉じる Bug (${bug_issues# }) の PR 本文の「反証」の節が空" \
         "$(missing_refute_message)"
  fi
  echo "review-gate: 反証の節を確認 (${bug_issues# })"
  # 「起票した」の理由 (#2302)。**この版より前に出た PR には問わない** — 出ていた PR の本文は
  # 理由の語を持たない形で書かれていて、新しい版の検めを後から当てると、書いた時点で守れない
  # 規約で赤くなる。作成日時 (createdAt) の字面を ISO8601 の辞書順で比べる
  created=$(jq -r '.createdAt // ""' <<<"$pr_json")
  if [ -z "$created" ] || [[ $created > $REFUTE_REASON_FROM ]]; then
    refute_live=$(strip_html_comments <<<"$refute")
    unreasoned=$(unreasoned_filings <<<"$refute_live")
    if [ -n "$unreasoned" ]; then
      fail "閉じる Bug (${bug_issues# }) の PR 本文の「反証」の表に、理由の語が無い「起票した」の行がある" \
           "$(missing_filing_reason_message "$unreasoned")"
    fi
    echo "review-gate: 「起票した」の理由の語を確認"
  fi
fi

# 5. 変更要求が残っていない
reviews=$(jq -r '[.latestReviews[]?.state] | join("\n")' <<<"$pr_json")
if grep -qx "CHANGES_REQUESTED" <<<"$reviews"; then
  fail "変更要求 (Changes requested) のレビューが未解消" \
       "指摘に対応して push し、レビュアーに変更要求を解いてもらう。

$(after_fix_note)"
fi

# 6. AGENTS.md の増分 (#1668)。
#
#    AGENTS.md は毎セッション全文が読まれる固定費なので、増やす PR には本文に宣言の 1 行
#    (行全体で「AGENTS.md の増分: +N」) を求め、実測と突き合わせる。縮めた PR と触れて
#    いない PR は宣言なしで通る。**比べる相手は base の先端ではなく merge-base** — 先端と
#    比べると、後から入った他の PR の増減が自分の増分に混ざる。数え方と宣言の読み方は
#    check-agents-md-size.py の growth が持ち、ここは材料を取って渡すだけである (冒頭の
#    「1.」「数え方」がその理由)。
#
#    以前は字数の記録値を 1 行のファイルに置いていたが、AGENTS.md に触れる PR が同時に
#    2 本あるとその 1 行だけが衝突し、承認の取り直しを生んだ (#1668)。
#
#    no-issue の PR にも効かせる (上の 3. と違い、閉じる Issue の有無と関係が無い)。
#
#    **AGENTS.md に触れず、宣言らしき文字列も無ければ API を呼ばない。** 宣言の有無は
#    粗く見る — 文中で触れただけの行も呼ぶ側に倒すが、そのときは growth が「宣言なし・
#    増分 0」として緑を返すだけである。宣言の形の揺れを名指しするのは growth の側。
#
#    本文は \r を落とし、コードブロックの中の行を潰し、HTML コメントを除いてから渡す
#    (テンプレートの案内はコメントに、書式の見本はコードブロックに書いてあり、そこの例を
#    宣言と読まないため・#2816)。**潰すのがコメントを除くより先** — 先に除くと、
#    コードブロックの中の `<!--` が後ろの本物の宣言の行まで巻き込む。取得に失敗したら
#    理由を名乗って落ちる — 読めないまま通すと、増分の検査が黙って外れる
agents_body=$(jq -r '.body // ""' <<<"$pr_json" | tr -d '\r' | markdown_live_lines | strip_html_comments)
if grep -qx 'AGENTS.md' <<<"$pr_paths" ||
   grep -q 'AGENTS\.md の増分' <<<"$agents_body"; then
  base_ref=$(jq -r '.baseRefName // ""' <<<"$pr_json")
  head_oid=$(jq -r '.headRefOid // ""' <<<"$pr_json")
  [ -n "$base_ref" ] && [ -n "$head_oid" ] ||
    fail "PR の base / head を読めなかった (AGENTS.md の増分を比べられない)" \
         "gh pr view が baseRefName / headRefOid を返すか確かめて、この check を再実行する"
  merge_base=$(gh api "repos/$REPO/compare/${base_ref}...${head_oid}" --jq '.merge_base_commit.sha') ||
    fail "$base_ref と $head_oid の merge-base を引けなかった (上の gh のエラーを参照)" \
         "権限や通信の失敗なら、直してからこの check を再実行する"
  [[ "$merge_base" =~ ^[0-9a-f]{40}$ ]] ||
    fail "compare API が merge-base の SHA を返さなかった (読めた値: '$merge_base')" \
         "権限や通信の失敗なら、直してからこの check を再実行する"
  agents_dir=$(mktemp -d)
  trap 'rm -rf "$agents_dir"' EXIT
  for side in "base:$merge_base" "head:$head_oid"; do
    gh api -H 'Accept: application/vnd.github.raw' \
      "repos/$REPO/contents/AGENTS.md?ref=${side#*:}" >"$agents_dir/${side%%:*}" ||
      fail "AGENTS.md を ${side#*:} で読めなかった (上の gh のエラーを参照)" \
           "権限や通信の失敗なら、直してからこの check を再実行する"
  done
  if ! growth=$(python3 "$(dirname "${BASH_SOURCE[0]}")/check-agents-md-size.py" growth \
                  "$agents_dir/base" "$agents_dir/head" <<<"$agents_body" 2>&1); then
    fail "AGENTS.md の増分が PR 本文の宣言で説明されていない (#1668)" "$growth"
  fi
  echo "review-gate: $growth"
fi

echo "review-gate: ok"
