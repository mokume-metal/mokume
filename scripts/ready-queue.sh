#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 「次に何へ着手できるか」の判定 (#1028)。[ADR-0036](../docs/decisions/0036-unattended-issue-processing.md)
# 決定 1 が分けた 3 層のうち、**判定だけ**がこのリポジトリに居る。起床と子セッションの
# 起動は外に残る (ADR-0017 決定 1 の類型 2 — どのリポジトリにも属さない場所で走る)。
#
#   ready-queue.sh
#
# ## ここは何も打たない
#
# 呼ぶのは `gh issue list` / `gh pr list` / `git worktree list` の 3 つで、ラベルも付けず
# auto-merge も掛けない (前提 — blocked by — も `gh issue list` の同じ応答で読む。#3936)。
# 読み取りが増えるのは 3 つの場合だけである — 自分に証拠の無い着手印があるときは、その
# 家族を読む `gh api graphql` が 1 回加わる (下の「落ちて見えるか」)。最近動いた着手印か
# 家族があるときは、その手が人か bot かを読む `gh api graphql` が 1 回ずつ (最大 2 回) 加わる
# (下の「bot の追記は数えない」)。open な Bug・ready の候補・stock の候補があるときは、その親と
# 自分の子・開き直しの手を読む `gh api graphql` が 1 回加わる (下の「根と判断」)。scripts/stall-watch.sh と
# 同じ性質で、**手元でいつ打っても安全である**。打つ側はこのリポジトリには来ない — 打つのは
# 外に居るディスパッチャの仕事で、こちらが実行まで持つと「様子を見るために打ったら着手が
# 始まった」が起きる。
#
# ## 出力
#
#   <番号> <分類> <説明>
#
# 番号は Issue の番号である。
#
# **ready と stock の説明は、Issue Type を `[Bug]` の形で先頭に置く** (#2136)。Type は題から
# は読めず、Bug なら反証の節 (bug-refute) が要るので、着手の前に目に入っている必要がある
# (知らずに着手した Bug が review-gate で落ちた — #1998)。Type の無い Issue は `[-]` と出す
# (空にすると欄がずれる。parents の列と同じ作法)。**先頭の 2 語 (番号・分類) の位置は動かさ
# ない** — Type は説明の側に入るので、番号と分類だけを読む側は影響を受けない。dropped・busy・
# decide は Type を出さない (着手の前に見るのは ready と stock だけ)。unblocked は Type を出す
# (印を付けるのが誰かは型で決まる — Feature はメンテナ、それ以外は起票者)。
#
# 分類は 6 つで、この順に出す:
#
#   ready    verify: triaged が付き、着手中でもなく、紐づく open PR も無く、開いた根の子でもない
#   stock    **B-1 の対象** — エージェントが起票したのに無印で、型が Bug / Task / Docs
#   dropped  status: in progress なのに、open PR も手元の worktree / ブランチも無く、静かで久しい。
#            家族 (親・兄弟・子) にも同じ証拠が無い
#   busy     着手中 (紐づく open PR がある・手元に worktree / ブランチがある・まだ動いている・
#            家族のどれかがそうである)。または ready の候補のうち、開いた根の子 (親が open な
#            Bug か、親が open で印の付いた Design の Bug の子。根を直す側で閉じる)、または
#            本体を閉じた後に parent-guard (bot) が開き直した、子を持つ親 (自分の仕事を持たず、
#            残りは子が持つ — 「子 #N を待つ」。子がすべて閉じたら「閉じてよい」。stock・decide にも出さない)
#   decide   **人が決める行** — 無印の Design で、open な Bug の子を持つもの。子の多い順
#   unblocked **印を付けられるかを人が見る行** — 無印で着手中でもなく、前提 (GitHub の blocked by)
#            を 1 本以上持ち、それがすべて閉じたもの (下の「前提が閉じた無印の段」)
#
# ## 前提が閉じた無印の段 (#3936)
#
# 「印は前の段 (#N) の merge の後に付ける」と本文に書いた無印の段は、前の段が閉じてもどこにも
# 出てこなかった。2026-11-10 の棚卸し (#3933) では、前提が閉じた段 11 本が 10 日間無印のまま残り、
# ready に並ぶ印ありの親 9 本は単独では着手できなかった。前提は起票のときに GitHub の依存関係
# (blocked by) で繋ぎ (`scripts/sub-issue.sh` の `--blocked-by`)、ここはそれだけを読む。
#
#   読むもの      `gh issue list` の `blockedBy` (番号と state)。**本文の「印は #N の merge の後」
#                 の文は読まない** — 書き方が段ごとに違い、読めば書き方を揃える仕事が増える
#   出すもの      無印・open・着手印も紐づく open PR も無い Issue のうち、前提が 1 本以上あって
#                 すべて CLOSED のもの。前提が 1 本でも open なら出さない
#   出さないもの  印ありの Issue (前提が open でも ready の行は変えない)・着手中の Issue (busy に出ている)
#
# **この行は「印を付けられる状態になった」と知らせるだけで、印は付けない。** 付けるのは引き続き
# メンテナ (Feature) か起票者で、この行を理由に機械が付けることはしない。終了コードにも数えない
# (decide と同じ — 打てる仕事ではなく、印を付ける人の仕事)。
#
# **既存の 5 分類の行は 1 行も変えない。** unblocked は既存の出力の後ろに足すので、前提を持つ Issue が
# 無ければ出力は以前と同じである。stock にも当たる Issue は**両方に出る** — stock は「調べて完了条件を
# 書く対象」、unblocked は「前提が閉じた」で、別のことを言っている (片方に寄せると stock の行が変わる)。
#
# **限界**: 閉じ方 (completed / not planned) は見ない — `gh issue list` の `blockedBy` は state しか
# 持たない。not planned で閉じた前提は「この段をどうするか」を見る契機なので、行の文面は「印を付け
# られるかを見る」にとどめる。前提を数え切れなかった Issue (totalCount が載った件数より多い) は出さず、
# 標準エラーにそう名乗る (読めていない前提が open かもしれない)。
#
# ## 根と判断 (#1661)
#
# バグの直しは「深いが狭い」— 原因の特定と再現はよくできているのに、兄弟の口を探さず、
# 同じ根のバグが 1 件ずつ直されていた (#1659)。ADR-0040 は同じ根の群を sub-issue で束ね、
# 根を直す PR が子をまとめて閉じるとした (決定 2)。判定はその形に 2 つで合わせる:
#
#   開いた根の子            ready に出さず busy へ回す。子を 1 件ずつ拾うと、根を直さずに
#                           症状だけを閉じる直しが続く。根のほうが ready に出ていれば、そちらを取る。
#                           根は、親が open な Bug (子の型は問わない) か、親が open で印の付いた
#                           Design (子が Bug のときだけ — #2228)
#   Bug の子を持つ          根本の直し方が人の判断を待っている (決定 3 — 約束を決める・変える
#   無印の Design           ときだけ人を待つ)。人の目に入らないと、子の Bug が症状のまま直される
#
# **開き直された親は、自分の仕事を持たない** (#3036)。本体の仕事を終えて閉じた親が open の子を
# 残していると、parent-guard が開き直す (閉じる = 全作業の完了という木の不変条件 — ADR-0002・#23)。
# 親には印が残るので、そのままでは済んだ仕事が ready に出る。**見るのは「最後の開き直しの手」と
# 「子の有無」の 2 つだけ** — 手が bot (scripts/bot-hand.sh) で、子を 1 件以上持つ親を、**自分の仕事を
# 持たない親**とする。open の子が残る間は「子 #N を待つ」、**最後の子が閉じた後も ready には戻さない**
# (親を閉じる仕組みは無いので、戻すと済んだ仕事が時刻を遅らせて再び出る — #1734 は #1744 が閉じた
# 瞬間に出る)。busy に「子がすべて閉じた — 閉じてよい」と名乗り、閉じるのは人に任せる。人が仕事を足す
# ために開き直した親・開き直されたことの無い親 (段を持つ Design・Bug の根)・子を持たない親は、自分の
# 仕事を持つ。「open の子を持つ親は ready に出さない」と一律にはしない。
#
# **PR で閉じられて開き直された親の open の子には、ready のまま添え書きを付ける** (#3559)。親の PR が
# 子の条件も満たしていたのに、子を閉じずに親だけが閉じられて開き直されると、子は誰にも閉じられずに残る
# (#3399 は #3396 の PR #3468 で満たされていた)。ready の行の末尾に「親 #N の PR で満たされた疑い
# — 閉じてよいかを見る」と添え、拾った人が確かめる。**busy へは回さない** — 親が「子を待つ」・子が
# 「親を待つ」の形が戻り、疑いが外れた (子に残りの仕事がある) ときに子が拾われなくなる。
#
# **名乗る条件は、親の PR とつながるときだけ** — 開き直した手が bot で、その直前の close の closer が PR で、
# 子がその close より前に作られているとき (`satisfied_parent`)。parent-guard は閉じ方を問わず開き直すので、
# 「bot に開き直された」だけでは、人が決定として閉じた Design の子 (本当に残りの仕事がある) にも付く。
# 疑いは親の PR で満たされたことの決定論の証拠ではない。**限界**: 名乗れるのは直接の親だけ (孫は名乗らない)。
# 親が ready の候補・stock・open な Bug・Design の候補に入らず読まれない形 (busy になった親・未トリアージの
# Task など) も名乗らない。run や別の Issue で満たされる形 (#2303・#1527) はここでは拾えず、棚卸しの手順
# (stock-triage の「現況を確かめる」) に任せる
#
# **この判定は 1 つで、4 つの口が使う。** 口ごとに別の式を持つと、1 つだけ直して他が残る:
#
#   ready の候補   自分の仕事を持たなければ ready に出さず、busy「子 #N を待つ」(番号が名乗れなければ
#                  「open の子 N 件を待つ」) へ回す
#   根             自分の仕事を持たない親は、子の根に数えない。数えると、親は子を待ち、子は親で直す側に
#                  回って、残りの仕事がどこにも出なくなる。子は自分で ready / busy に判定される
#   stock          エージェントが起票した無印の親が閉じられて開き直されても出さない
#   decide         人が決めて閉じた無印の Design が、open な Bug の子のために開き直されても出さない
#
# 開き直しの手と子は、候補自身の timeline と subIssues から、親の問い合わせと同じ 1 回で読む
#
# **Design の根で子を止めるのは、印が付いてから**である。無印のうちは decide に出て人を待ち、
# 子の症状の直しは止めない (決定 3「Design を待つ間も、症状を塞ぐ直しは止めない」)。印が付くと
# decide から外れて根そのものが ready に出るので、そこで子を根へ回す — 回さないと、根に束ねた
# Bug が ready に残って症状の 1 か所だけが直される。Design の Bug でない子 (段取りの Task など) は
# 根の症状ではないので止めない。止めると #1663・#1744 (印の付いた Design の子の Task) まで
# ready から消える。
#
# 親 (番号・state・型・印) は GraphQL 1 回で、open な Bug・ready の候補・stock の候補 (と、open な
# Bug があるときの未トリアージの Design) の分だけ読む。
# **読めなかったら ready と stock は従来どおり (開き直された親も) 出し、decide は出さず、そう名乗る。** decide は終了コードに
# 数えない — 打てる仕事ではなく、人が決める仕事である。
#
# busy を出すのは、**ready から外れた理由を見せるため**である。ready だけ出すと「なぜ
# この Issue が出てこないのか」が読めず、判定の誤りが黙って通る。
#
# ## 何を見て、何を見ないか
#
#   着手できるか    ラベル (verify: triaged / status: in progress)
#   紐づく PR       gh pr list の closingIssuesReferences。**GitHub 自身の答えを読む** —
#                   本文を正規表現で拾うと scripts/review-gate.sh と読み方が割れ、
#                   割れたほうが黙って「着手できる」に倒れる (ADR-0008 決定 6)。**足す側だけは本文を
#                   読む**: open な PR の本文の `Refs #N` / `Part of #N` も、その Issue の持ち主の
#                   証拠に数える (段階の PR・束の記録は Closes を持たない — #3366)。足しても busy が
#                   増えるだけで、ready に倒れることは無い
#   B-1 の対象か    本文の 🤖 Assisted by の署名 (エージェントを問わない。#3149) か、クラウドの
#                   セッションの投稿に自動で付く署名 (#4412)。**この 2 つが唯一の手掛かり**
#                   である — Issue の author は identity 分離の対象外なので (ADR-0003 が
#                   分けたのは PR の作成だけ)、エージェントの起票も人の名義で立つ
#   落ちて見えるか  紐づく open PR が無く、git worktree list の名前とブランチの名前に番号が
#                   現れず (worktree は末尾の名前だけ・16 進の乱数を含む名前 (`agent-<16 進>`・
#                   `<スラグ>-<16 進 6 桁>`) は見ない — 番号と関係の無い数字に当たるため。#3377)、
#                   **そのうえ Issue が静かになって久しい**こと
#
# 3 つ目が要るのは、**ブランチの名前が番号を持たないことのほうが多い**からである — AGENTS.md が
# 定めるブランチの形は `<type>/<短い説明>` で、番号はどこにも入らない。worktree の照合だけに頼ると
# 「いま着手した Issue」がそのまま dropped に出る (実際にこのスクリプト自身の #1028 で出た)。
# 静かさは Issue の updatedAt で測る — 着手すればラベルが動きプランが投稿されるので、
# 生きている着手は必ず新しい。**ただし bot の手は数えない** (次の節)。
#
# ### bot の追記は数えない (#2660)
#
# 逆向きは成り立たない — 新しいからといって生きているとは限らない。Issue の活動には bot の手が
# 混じる (前提の宣言と「bot の手か」の判定は scripts/bot-hand.sh)。bot の追記は updatedAt を
# 動かすので、止まった着手印でも追記から 120 分は「まだ動いている」に見え、前検査が
# merge_group ごとに追記すると queue が回る間ずっと隠れる。
#
# 項目の種類は限らない — ウィンドウの timeline はどの種類にも作者 / actor を引かせ (bot-hand.sh の
# 断片)、Bot のものを全部 bot の手として扱う。
# だから updatedAt が新しいだけの着手印 (PR も手元の worktree / ブランチも無い) は、**ウィンドウの中
# (DROPPED_MINUTES 分) の timeline を引いて、人の手があるかを見る**。ウィンドウの中に bot の手が
# **少なくとも 1 つあり**、それ以外が無いときだけ静かとみなして家族の判定へ回す — 新しさを
# 説明しているのが bot の手だと分かるときに限る。それ以外 (人の手・作者の分からない項目・
# 本文の編集・ウィンドウに 100 件を超えて見えない項目・**ウィンドウが空**) は今までどおり動いているとみなす —
# **bot と分かるものだけを除く**。ウィンドウが空でも新しいのは、timeline に出ない動き (既存のコメントの
# 編集・子の close による親の更新など) が updatedAt を動かしたときで、それが人の手でないとは
# 言えない。家族の open な者も同じ式で測る。閉じた家族は「閉じたばかり」
# のまま (bot が追記するのは open な Issue だけ — scripts/report-check-failure.sh)。
#
# 問い合わせは、そういう着手印があるときに 1 回、家族にそういう者があるときにもう 1 回で、
# どちらも GraphQL 1 回にまとめる。**読めなかったら従来どおり updatedAt で測り、そう名乗る** —
# 親を読めなかったとき (下の「根と判断」) と同じ作法で、精密化が読めないことで元の判定より
# 悪くしない。
#
# ### 家族も見る (#1391)
#
# 上の前提は、**着手より前に付けた印**と**親の印**には成り立たない。1 つのセッションが兄弟を
# まとめて予約すると、PR を出すまで子は 1 度も動かない。プランは親に 1 通だけ載る。親の側も、
# 子で作業が進んでも自分の updatedAt は動かない — 子の PR の Closes が指すのは子だからである。
# 2026-09-23 には、生きている #1350 / #1352 / #1355 がこれで dropped に出た。
#
# だから、自分に 3 つの証拠 (PR・手元の worktree かブランチ・新しい updatedAt) が無い着手印は、
# **家族**を見てから決める。家族は親・その親の子すべて・自分の子すべてで、閉じたものも含む。
# 閉じた家族は PR も worktree も持たないので、updatedAt が新しいときだけ動いているとみなす。
# 兄弟の PR が merge されてから、次の子の PR が出るまでの間を拾うためである。
#
# **家族の静けさのウィンドウは DROPPED_MINUTES に従う** (#3366)。当番が 3 日で打つと、家族のウィンドウも 3 日になる。
# 意図した結合で (ウィンドウを分けると「着手印は 3 日静か・家族は 2 時間静か」の組を落ちたと読む)、代償は
# 家族が動き続けている間、落ちた着手がその最後の動きから 3 日隠れること (ADR-0036 決定 5 の改訂)。
#
# **家族を渡るのは 1 段だけにする。** 家族の証拠に数えるのは上の 3 つだけで、家族を通じて
# busy になったものは数えない。連鎖させると、1 本の生きた PR が無関係なブランチまで生かしてしまう。
#
# 家族を読む問い合わせは、そういう候補があるときだけ 1 回打つ。**読めなかったら dropped の
# まま**出し、そう書く — 読めなかったことを「生きている」と読まない。
#
# 代償は既知である: 家族が動き続けていると、本当に落ちた予約も busy に隠れる。拾う動作は
# いまのところ無い (ADR-0036 決定 5) ので、誤って拾うより安い側に倒した。
#
# **dropped を読むのは scripts/stall-watch.sh (当番) である** (#3366)。`DROPPED_MINUTES=<3 日の分>`
# で打ち、dropped の行だけを取って、人の手が 3 日以上無い着手印を名乗り赤くする。名乗るだけで、
# 印は外さない (拾うのは人)。
#
# **見ないもの**: 他のマシンで動いているセッション。worktree は手元のものしか見えないので、
# dropped は「落ちた」ではなく「**落ちて見える**」までしか言わない。拾う動作を足さないのも
# 同じ理由である (ADR-0036 決定 5 — 出すのは 0 円だが、拾うには実害が要る)。
#
# 未トリアージのうち stock に当たらないもの (人が起票したもの・型が Design / Feature の
# もの) は**出さない**。判断が要る側なので、機械が並べても着手には繋がらない。出るのは、前提を
# 繋いであってそれが閉じたときだけである (unblocked — 上の「前提が閉じた無印の段」)。
#
# ## 終了コード
#
#   0  打てる仕事がある (ready が 1 件以上)
#   1  0 件 (在庫切れ — 呼ぶ側は B-1 へ回る)
#   2  判定できなかった (Issue か PR の一覧を読めなかった) — 在庫切れと読まない
#
# **読めなかったときに 1 を返さない** (#1235)。呼ぶ側は終了コードで分岐するので、1 だと判定が
# 壊れていても「在庫が尽きた」と読んで B-1 へ回る — #1045 が塞いだ形が、読み取りの失敗から
# 黙って戻る。gh の版は検査しない。古い gh で欄が足りなければ gh 自身がそう名乗る
# (例: issueType は gh 2.94.0 から)。
#
# **一部を読めないまま完走した回は、終了コードを変えずに印を出す** (#3366)。標準エラーの最後に
# `incomplete: <印> ...` の 1 行 (印は hands-unread = 人の手か bot の追記かを読めなかった・
# capped-Issue / capped-PR = 一覧が上限に張り付いた)。読めなかった番号は busy へ倒れるので、dropped が
# 0 件に見えても名乗るべき着手印を落としているかもしれない。読む側 (scripts/stall-watch.sh) は
# 行頭の `incomplete: ` を機械で拾って unreadable と名乗る。全部読めた回は出さない。
#
# 検査は scripts/tests/ready_queue_test.py。
set -euo pipefail

# リポジトリの owner/repo。**literal は scripts/repo-slug.sh の 1 箇所だけ** (#818)
# shellcheck source=scripts/repo-slug.sh
. "$(dirname "${BASH_SOURCE[0]}")/repo-slug.sh"
# 「bot の手か」の判定と、その前提の宣言 (#2660)
# shellcheck source=scripts/bot-hand.sh
. "$(dirname "${BASH_SOURCE[0]}")/bot-hand.sh"

REPO="$(this_repo)"

# 一度に読む上限。**readonly にしない** — 検査が小さい値で回すため
ISSUE_LIMIT=${ISSUE_LIMIT:-200}
PR_LIMIT=${PR_LIMIT:-100}
# 着手印が残っている Issue を「落ちて見える」と呼ぶまでの静けさ (分)
DROPPED_MINUTES=${DROPPED_MINUTES:-120}

readonly TRIAGED='verify: triaged'
readonly IN_PROGRESS='status: in progress'
# エージェントの起票の唯一の手掛かり (scripts/agent-signature.sh の検知キー)。以前は
# Claude Code の綴りに固定で、Codex など他のエージェントの起票を人の起票と読んでいた (#3149)
readonly AGENT_MARK='🤖 Assisted by'
# クラウドのセッションの起票は、自動で付くこちらの署名だけを持つ (#4412)
readonly AUTO_AGENT_MARK='_Generated by [Claude Code]('
# 無印のまま出してよい型。Design / Feature は判断が要る側なので出さない (ADR-0036 決定 6)
readonly STOCK_TYPES='Bug Task Docs'

# 名前の並びに含まれるか (前後の区切りごと照合する — 部分一致を拾わないため)
has_label() { # $1=ラベルの並び (改行区切り) $2=探すラベル
  grep -Fxq "$2" <<<"$1"
}

# 手元の worktree / ブランチの名前に番号が現れるか。
#
# 前後が数字でないことまで見る — 927 が 1927 に当たると、落ちた着手が「生きている」へ
# 倒れて誰にも拾われなくなる。英字に続く番号 (`gui3243`・`m3087`) は当てる。
#
# 照合するのは WORKTREE_NAMES (下で作る) だけで、**番号を持たない名前は材料に入れない**:
# worktree のパスの親ディレクトリ (uid など) と、16 進の乱数を含む名前 (numberless_name・#3377)
seen_locally() { # $1=番号
  case " $WORKTREE_NAMES " in *[!0-9]"$1"[!0-9]*) return 0 ;; esac
  return 1
}

# --- 材料 -------------------------------------------------------------------

issues_json=$(gh issue list --repo "$REPO" --state open --limit "$ISSUE_LIMIT" \
  --json number,title,body,labels,issueType,updatedAt,blockedBy) || {
  echo "open な Issue の一覧を読めなかった" >&2
  exit 2
}

prs_json=$(gh pr list --repo "$REPO" --state open --limit "$PR_LIMIT" \
  --json number,title,body,closingIssuesReferences) || {
  echo "open な PR の一覧を読めなかった" >&2
  exit 2
}

# 一部を読めないまま完走した印。**終了コードは変えず**、最後に標準エラーへ
# `incomplete: <印> ...` の 1 行を出す (印は空白を含まない 1 語)。読む側 (scripts/stall-watch.sh) が
# 機械で見分け、「dropped が 0 件」の緑と区別する — 読めなかった番号は busy へ倒れるので、
# 名乗るべき着手印が黙って落ちる (#3366)
INCOMPLETE=''
mark_incomplete() { # $1=印 (空白を含まない 1 語)
  case " $INCOMPLETE " in *" $1 "*) ;; *) INCOMPLETE+="$1 " ;; esac
}

# 上限に張り付いたら黙らない。**読み落としは「着手できる」へ倒れる** — 紐づく PR を
# 読み落とした Issue は ready に見えるので、二重に着手される
warn_if_capped() { # $1=読んだ件数 $2=上限 $3=何の一覧か
  [ "$1" -lt "$2" ] || {
    echo "$3 が上限 $2 件に張り付いた — 読み落としているかもしれない" >&2
    mark_incomplete "capped-$3"
  }
}
warn_if_capped "$(jq 'length' <<<"$issues_json")" "$ISSUE_LIMIT" Issue
warn_if_capped "$(jq 'length' <<<"$prs_json")" "$PR_LIMIT" PR

# 番号 → その Issue を閉じようとしている open PR。**GitHub 自身の答えを読む** (review-gate と同じ)
claims=$(jq -r --arg repo "$REPO" '
  .[] | . as $pr
      | .closingIssuesReferences[]?
      | select((.repository.owner.login + "/" + .repository.name) == $repo)
      | "\(.number) \($pr.number)"' <<<"$prs_json")

# **`Refs #N` / `Part of #N` で進んでいる open な PR も、持ち主の証拠に数える** (#3366)。段階の PR や
# 束の記録は `Closes` を持たないので、閉じる側だけを読むと、PR が進んでいる Issue が静かなだけで
# dropped と読まれる。**本文を拾うのは、この足す側だけ** — 足しても busy が増えるだけで、「着手できる」
# へ倒れることは無い (閉じる側を本文から拾って review-gate と読み方が割れる形 — ADR-0008 決定 6 — とは逆向き)。
# 綴りは `Refs #1, #2`・`Part of #3 and #4` のように並べた番号を全部拾う。他のリポジトリの番号
# (`owner/repo#N`) は拾わない
refs=$(jq -r '
  .[] | . as $pr
      | (($pr.body // "")
         | [scan("(?i)(?<![A-Za-z0-9_/])(?:refs?|part of)\\s+#[0-9]+(?:\\s*(?:,|and|&)\\s*#[0-9]+)*")]
         | map(scan("#([0-9]+)")[0]) | unique[])
      | "\(.) \($pr.number)"' <<<"$prs_json")
claims=$(printf '%s\n%s\n' "$claims" "$refs" | awk 'NF')

# 静けさの境目。**BSD の date を先に試す** (走るのは手元の Mac と、当番 (stall-watch・ubuntu) —
# 当番では -v が断られ、GNU の -d の分岐で同じ値になる。どちらも scripts/tests/ready_queue_test.py が通す)。
# 1 度だけ作って ISO8601 の字面で比べる — 同じ書式・同じ UTC なら辞書順が時刻順になる
QUIET_BEFORE=$(date -u -v-"${DROPPED_MINUTES}"M +%Y-%m-%dT%H:%M:%SZ 2>/dev/null ||
  date -u -d "${DROPPED_MINUTES} minutes ago" +%Y-%m-%dT%H:%M:%SZ)

# 番号を持たない名前か。Claude Code が作る名前は 16 進の乱数を含み、その数字の並びが番号に当たる
# (#3377)。落とすのは次の 2 つで、どちらも **英字 (a-f) を 1 字以上含む**ものだけ — 数字だけの
# 並びは人が付けた番号かもしれない (`agent-3377` は #3377 を指す):
#
#   agent-<16 進 8 桁以上>   (`worktree-agent-` も同じ)  worktree の名前と、そのブランチの名前
#   <スラグ>-<16 進 6 桁>    `.claude/worktrees/` の worktree (`ci-test-improvement-55719b`)
#                            とブランチ (`claude/task-coordination-subagent-c686f1`)
#
# **代償**: 6 桁の 16 進で終わる意図的な名前 (`wt-3377ab` のように、番号に英字を足したもの) は
# 当たらなくなる。`gui3243`・`merge-3267b` (5 桁)・`r1-3345` のような名前は当てる
numberless_name() { # $1=名前
  local tail
  case "$1" in
    agent-* | worktree-agent-*)
      tail=${1##*agent-}
      [[ $tail =~ ^[0-9a-f]{8,}$ && $tail =~ [a-f] ]] && return 0
      ;;
  esac
  tail=${1##*-}
  [[ $tail != "$1" && $tail =~ ^[0-9a-f]{6}$ && $tail =~ [a-f] ]]
}

# 手元の worktree の名前 (パスの末尾の 1 要素) とブランチの名前から、番号を持たない名前を除いたもの。
# 読めなければ空 (見えないものは「見えない」と扱う)。**パス全体は入れない** — 親ディレクトリの
# 数字 (`/claude-501/` の uid) が番号に当たる (#3377)
WORKTREE_NAMES=''
while IFS= read -r name; do
  numberless_name "$name" || WORKTREE_NAMES+="$name "
done < <(git worktree list --porcelain 2>/dev/null |
  awk '/^worktree / { n = substr($0, 10); sub(/.*\//, "", n); print n }
       /^branch refs\/heads\// { print substr($0, 19) }' || true)

# --- 走査 -------------------------------------------------------------------

ready='' stock='' dropped='' busy='' decide='' unblocked='' ready_count=0 decide_count=0
# 前提を数え切れなかった無印の Issue (「#<番号> 」の並び)。unblocked に出さず、最後にそう名乗る (#3936)
uncounted=''
# 自分に証拠の無い着手印。「<番号> <タイトル>」の並びで、家族を読んでから分ける
candidates=''
# updatedAt だけが新しい着手印。「<番号> <updatedAt> <タイトル>」の並びで、人の手を読んでから分ける
recent=''
# ready の候補 (「<番号> <型> <タイトル>」)・stock の候補 (同じ形)・未トリアージの Design
# (「<番号> <タイトル>」)。どれも親を読んでから分ける (#1661・#3036)
ready_rows='' stock_rows='' designs=''

while IFS= read -r row; do
  n=$(jq -r '.number' <<<"$row")
  labels=$(jq -r '.labels[].name' <<<"$row")
  type=$(jq -r '.issueType.name // ""' <<<"$row")
  title=$(jq -r '.title' <<<"$row")
  updated=$(jq -r '.updatedAt // ""' <<<"$row")

  pr=$(awk -v n="$n" '$1 == n { print $2; exit }' <<<"$claims")

  if has_label "$labels" "$IN_PROGRESS" || [ -n "$pr" ]; then
    if [ -n "$pr" ]; then
      busy+="$n busy PR #$pr が出ている ($title)"$'\n'
    elif seen_locally "$n"; then
      busy+="$n busy 手元に worktree かブランチがある ($title)"$'\n'
    elif [[ $updated > $QUIET_BEFORE ]]; then
      # 新しいのが人の手か bot の追記かは、まとめて読んでから分ける (#2660)
      recent+="$n $updated $title"$'\n'
    else
      candidates+="$n $title"$'\n'
    fi
    continue
  fi

  if has_label "$labels" "$TRIAGED"; then
    # ready と決めるのは親を読んでから (下の「根と判断」)。ここでは溜めるだけ。
    # 「<番号> <型> <タイトル>」で、型の無いものは - (型の名前は 1 語 — ADR-0004 の 5 型)
    ready_rows+="$n ${type:--} $title"$'\n'
    continue
  fi

  # 無印の段の前提 (#3936)。1 本以上あって、すべて閉じていれば unblocked。1 本でも open なら
  # 何も出さない。**CLOSED と読めたものだけを閉じたと数える** — 知らない state は open の側に倒す。
  # totalCount が載った件数より多いときは、読めていない前提が open かもしれないので出さない
  blockers=$(jq -r '
    (.blockedBy.nodes // []) as $b
    | (.blockedBy.totalCount // ($b | length)) as $total
    | if $total == 0 then empty
      elif $total > ($b | length) then "uncounted"
      elif all($b[]; .state == "CLOSED") then
        "closed " + ($b | sort_by(.number) | map("#\(.number)") | join("・"))
      else empty end' <<<"$row")
  case $blockers in
    closed\ *)
      unblocked+="$n unblocked [${type:--}] 前提 ${blockers#closed } が閉じた"
      unblocked+=" — 印を付けられるかを見る ($title)"$'\n'
      ;;
    uncounted) uncounted+="#$n " ;;
  esac

  # 未トリアージの Design は、子の Bug を数えてから decide に出すかを決める (#1661)
  [ "$type" != Design ] || designs+="$n $title"$'\n'

  # 未トリアージ。**B-1 の対象になるのは、完了条件を書ける見込みがあるものだけ**である
  case " $STOCK_TYPES " in *" $type "*) ;; *) continue ;; esac
  case $(jq -r '.body // ""' <<<"$row") in
    *"$AGENT_MARK"* | *"$AUTO_AGENT_MARK"*) stock_rows+="$n $type $title"$'\n' ;;
  esac
done < <(jq -c '.[]' <<<"$issues_json")

# --- 人の手 (#2660) ----------------------------------------------------------

# ウィンドウの中に人の手があるかを 1 回で読む。「<番号> human|quiet」を 1 行 1 件で出す。
#
# quiet は「ウィンドウの中が bot の手 (scripts/bot-hand.sh) だけで、少なくとも 1 つある」ときに限る。
# 作者の分からない項目 (退会した人・断片の並びに無い種類)・本文の編集・ウィンドウに収まらない項目・
# 空のウィンドウは human に倒す (冒頭の「bot の追記は数えない」— bot と分かるものだけを除く)。
#
# 「ウィンドウに収まらない」は filteredCount と引けた件数で見る。**filteredCount は since を反映した
# ウィンドウの中の件数で、totalCount は反映しない** — 2026-10-16 に #2251 で確かめた (since なし:
# total 29・filtered 29。since つき last: 100: total 29・filtered 5・引けた 5。since つき
# last: 2: total 29・filtered 5・引けた 2)。totalCount で比べると、ウィンドウより前に履歴のある
# Issue はほぼ常に human に倒れて黙って効かなくなる
read_hands() { # $1=番号 (空白区切り)
  local owner=${REPO%%/*} name=${REPO#*/} q='' n
  for n in $1; do
    q+="i$n: issue(number: $n) { lastEditedAt timelineItems(since: \"$QUIET_BEFORE\", last: 100) {"
    q+=" filteredCount nodes { __typename ...hand } } } "
  done
  gh api graphql \
    -f query="{ repository(owner: \"$owner\", name: \"$name\") { $q } } $BOT_HAND_TIMELINE_FRAGMENT" \
    --jq "$BOT_HAND_JQ"'
      .data.repository | to_entries[]
      | .value.timelineItems as $t
      | (any($t.nodes[]?; bot_hand | not)
         or ($t.nodes | length) == 0
         or ($t.filteredCount // 0) > ($t.nodes | length)
         or (.value.lastEditedAt // "") > "'"$QUIET_BEFORE"'") as $hand
      | "\(.key | ltrimstr("i")) \(if $hand then "human" else "quiet" end)"'
}

# 読んだ答え。「<番号> human|quiet|unread」を 1 行 1 件で溜める
hands=''

# 答えを読み足す。読めなかった番号は unread として溜め、そう名乗る — その番号は従来どおり
# updatedAt で測る
read_hands_into() { # $1=番号 (空白区切り)
  local more n
  [ -n "${1// /}" ] || return 0
  if more=$(read_hands "$1"); then
    hands+="$more"$'\n'
  else
    for n in $1; do hands+="$n unread"$'\n'; done
    echo "人の手か bot の追記かを読めなかった — 静けさは updatedAt のまま測った" >&2
    mark_incomplete hands-unread
  fi
}

# 読んだ答え 1 つ。問い合わせに載せなかった番号は空
hand_of() { # $1=番号
  awk -v n="$1" '$1 == n { print $2; exit }' <<<"$hands"
}

# 新しさを「動いている」と読むときの注記。読めなかったときだけ名乗る
hand_note() { # $1=番号
  [ "$(hand_of "$1")" != unread ] || printf '・作者を読めなかった'
}

if [ -n "$recent" ]; then
  read_hands_into "$(awk '{ print $1 }' <<<"$recent" | tr '\n' ' ')"
  while read -r n updated title; do
    [ -n "$n" ] || continue
    # **quiet と答えたときだけ**静かとみなす。分からなければ従来どおり動いている
    if [ "$(hand_of "$n")" = quiet ]; then
      candidates+="$n $title"$'\n'
    else
      busy+="$n busy まだ動いている ($updated$(hand_note "$n") ・$title)"$'\n'
    fi
  done <<<"$recent"
fi

# --- 家族 (#1391) -------------------------------------------------------------

# 候補ごとの家族を 1 回で読む。「<候補> <家族> <state> <updatedAt>」を 1 行 1 組で出す。
# 候補自身は除く (親の子に自分も居る)
read_families() { # $1=候補の番号 (空白区切り)
  local owner=${REPO%%/*} name=${REPO#*/} fields='number state updatedAt' q='' n
  for n in $1; do
    q+="i$n: issue(number: $n) { parent { $fields subIssues(first: 100) { nodes { $fields } } }"
    q+=" subIssues(first: 100) { nodes { $fields } } } "
  done
  gh api graphql -f query="{ repository(owner: \"$owner\", name: \"$name\") { $q } }" \
    --jq '.data.repository | to_entries[]
      | (.key | ltrimstr("i") | tonumber) as $c
      | [.value.parent // empty, (.value.parent.subIssues.nodes // [])[], (.value.subIssues.nodes // [])[]]
      | map(select(.number != $c)) | unique_by(.number)[]
      | "\($c) \(.number) \(.state) \(.updatedAt)"'
}

# 家族 1 人の**直接の**証拠。無ければ何も出さず 1 を返す。
#
# 見るのは自分の判定と同じ 3 つだけで、家族を通じて busy になったかは見ない — それが
# 「家族を渡るのは 1 段だけ」である (冒頭の「家族も見る」)
member_evidence() { # $1=番号 $2=state $3=updatedAt
  local pr
  if [ "$2" = OPEN ]; then
    pr=$(awk -v n="$1" '$1 == n { print $2; exit }' <<<"$claims")
    if [ -n "$pr" ]; then
      echo "家族 #$1 に PR #$pr が出ている"
      return 0
    fi
    if seen_locally "$1"; then
      echo "家族 #$1 の worktree かブランチが手元にある"
      return 0
    fi
    # 新しくても bot の追記だけなら数えない (#2660)
    if [[ $3 > $QUIET_BEFORE ]] && [ "$(hand_of "$1")" != quiet ]; then
      echo "家族 #$1 がまだ動いている ($3$(hand_note "$1"))"
      return 0
    fi
  elif [[ $3 > $QUIET_BEFORE ]]; then
    echo "家族 #$1 が閉じたばかり ($3)"
    return 0
  fi
  return 1
}

if [ -n "$candidates" ]; then
  family_note=''
  families=$(read_families "$(awk '{ print $1 }' <<<"$candidates" | tr '\n' ' ')") ||
    { families='' family_note='・家族を読めなかった'; }

  # 新しさだけが証拠になりうる open な家族の手を読む (#2660)。PR か手元の worktree / ブランチが
  # あればそれで足り、既に読んだ番号は読み直さない
  read_hands_into "$(while read -r _ m state updated; do
    [ "$state" = OPEN ] && [[ $updated > $QUIET_BEFORE ]] || continue
    [ -z "$(awk -v n="$m" '$1 == n { print $2; exit }' <<<"$claims")" ] || continue
    ! seen_locally "$m" || continue
    [ -z "$(hand_of "$m")" ] || continue
    echo "$m"
  done <<<"$families" | awk '!seen[$1]++ { printf "%s ", $1 }')"

  while read -r n title; do
    [ -n "$n" ] || continue
    why=''
    while read -r c m state updated; do
      [ "$c" = "$n" ] || continue
      why=$(member_evidence "$m" "$state" "$updated") && break
      why=''
    done <<<"$families"
    if [ -n "$why" ]; then
      busy+="$n busy $why ($title)"$'\n'
    else
      dropped+="$n dropped 着手印が残ったまま $DROPPED_MINUTES 分以上動いていない ($title)$family_note"$'\n'
    fi
  done <<<"$candidates"
fi

# --- 根と判断 (#1661) ---------------------------------------------------------

# 番号ごとの親と、番号自身の子・開き直しの手を 1 回で読む (#3036)。1 行 1 件で 2 種類を出す:
#
#   <番号> <親> <親の state> <親の型> <親の印>        親があるときだけ。型の無い親は - にする
#                                                      (空にすると欄がずれる)。親の印は
#                                                      verify: triaged があれば triaged、無ければ -
#                                                      で、Design の根を見分けるのに使う (#2228)
#   self <番号> <手> <最小の open の子> <open の子の数> <子の総数> <閉じた PR> <閉じた時刻> <作られた時刻>
#                                                      番号ごとに必ず 1 行。手は、最後の開き直しが
#                                                      bot の手 (scripts/bot-hand.sh) なら bot、
#                                                      それ以外 (人・無い・分からない) は -。
#                                                      子が無い・最初のページに open の子が載らない
#                                                      ときの子の番号は -。閉じた PR は、直近の close の
#                                                      closer が PullRequest ならその番号、それ以外
#                                                      (手で閉じた・コミット・無い) は -。閉じた時刻は
#                                                      その close の時刻 (無ければ -)。この 2 つと作られた
#                                                      時刻は「親の PR で満たされた疑い」を名乗るのに使う (#3559)
#
# self の行は「閉じた後に parent-guard が開き直した親」を見分けるのに使う。親の行と同じ応答に
# 載せるので、呼び出しは増えない。**子は open のものだけ数え、手は最後の 1 回だけ読む** —
# 閉じた・開いたの回数や時刻の近さでは推測しない。
#
# **open の子の数は subIssuesSummary (total - completed) から取る** — subIssues は 100 件までの
# 1 ページで、open の子が 101 件目以降にあると読み落として ready へ倒れる (parent-guard.sh が
# #793 で --paginate にしたのと同じ穴)。completed は、閉じた子を理由 (completed / not planned) に
# 関わらず数える (2026-10-21 に #2371 で確かめた: total 2・completed 1 で、閉じた 1 件は NOT_PLANNED)。
# 番号を名乗るのは最初のページに載った open の子だけで、載らなければ件数で名乗る
read_parents() { # $1=番号 (空白区切り)
  local owner=${REPO%%/*} name=${REPO#*/} q='' n
  for n in $1; do
    q+="i$n: issue(number: $n) { parent { number state issueType { name }"
    q+=" labels(first: 100) { nodes { name } } }"
    q+=" subIssuesSummary { total completed } subIssues(first: 100) { nodes { number state } }"
    q+=" timelineItems(itemTypes: [REOPENED_EVENT], last: 1) { nodes { ... on ReopenedEvent {"
    q+=" actor { __typename login } } } }"
    # 開き直しの直前の close が PR で行われたか (#3559)。closer は PR・コミットなどの和で、手で
    # 閉じたときは null。自分の作られた時刻は、親の close より後に作られた子を見分けるのに使う
    q+=" createdAt closes: timelineItems(itemTypes: [CLOSED_EVENT], last: 1) { nodes {"
    q+=" ... on ClosedEvent { createdAt closer { __typename ... on PullRequest { number } } } } } } "
  done
  gh api graphql -f query="{ repository(owner: \"$owner\", name: \"$name\") { $q } }" \
    --jq "$BOT_HAND_JQ"'.data.repository | to_entries[]
      | ((.value.parent // empty) as $p
         | (if any($p.labels.nodes[]?; .name == "'"$TRIAGED"'") then "triaged" else "-" end) as $mark
         | "\(.key | ltrimstr("i")) \($p.number) \($p.state) \($p.issueType.name // "-") \($mark)"),
        ([.value.subIssues.nodes[]? | select(.state == "OPEN") | .number] | sort) as $page
        | ((.value.subIssuesSummary.total // 0) - (.value.subIssuesSummary.completed // 0)) as $open
        | (.value.timelineItems.nodes // [] | last) as $reopened
        | (if ($reopened != null) and ($reopened | bot_hand) then "bot" else "-" end) as $by
        | (.value.subIssuesSummary.total // 0) as $total
        | (.value.closes.nodes // [] | last) as $closed
        | (if ($closed.closer.__typename // "") == "PullRequest" then ($closed.closer.number | tostring) else "-" end) as $pr
        | "self \(.key | ltrimstr("i")) \($by) \($page[0] // "-") \($open) \($total) \($pr) \($closed.createdAt // "-") \(.value.createdAt // "-")"'
}

# 引くのは open な Bug・ready の候補・stock の候補と、(open な Bug があるときの) 未トリアージの
# Design。**どれも無ければ引かない** — 平常時の呼び出しを増やさないため (家族と同じ作法)。
# Design は decide に出るのが open な Bug の子を持つものだけなので、Bug が無ければ引かない。
# stock と Design を引くのは、開き直された親の判定 (下の `waiting`) をそこへも届けるため (#3036)
open_bugs=$(jq -r '.[] | select(.issueType.name == "Bug") | .number' <<<"$issues_json")
design_rows=''
[ -z "$open_bugs" ] || design_rows="$designs"
asked=$(printf '%s\n%s\n%s\n%s\n' "$(awk '{ print $1 }' <<<"$ready_rows")" "$open_bugs" \
  "$(awk '{ print $1 }' <<<"$stock_rows")" "$(awk '{ print $1 }' <<<"$design_rows")" |
  awk 'NF && !seen[$1]++ { printf "%s ", $1 }')
parents=''
if [ -n "$asked" ]; then
  # 読めなかったら、ready の候補は従来どおり ready に出し、decide は出さない。**そう名乗る** —
  # 黙ると「根で直す子が ready に出ている」ことに誰も気付かない
  parents=$(read_parents "$asked") || {
    parents=''
    echo "親を読めなかった — 根で直す子も、閉じた後に開き直された親も ready と stock に出し、decide は出していない" >&2
  }
fi

# **自分の仕事を持たない親** — 本体の仕事を終えて閉じた後に parent-guard (bot) が開き直した、子を
# 持つ親 (#3036)。残りの仕事は子が持ち (子がすべて閉じていれば、閉じるだけ)、ready にも stock にも
# decide にも出さず、
# 子を根に数えることもしない (子は自分で ready / busy に判定される)。**この 1 つの判定を 4 つの
# 口が使う** — ready の候補・根・stock・decide。口ごとに別の式を持つと、1 つだけ直して他が
# 残る (反証が 3 つの口で実走して見つけた)。「<番号> <最小の open の子> <open の子の数>」の並び
waiting=$(awk '$1 == "self" && $3 == "bot" && $6 > 0 { print $2, $4, $5 }' <<<"$parents")
is_waiting() { # $1=番号
  awk -v n="$1" '$1 == n { found = 1 } END { exit !found }' <<<"$waiting"
}

# **親の PR で満たされた疑い** (#3559)。次がすべて揃うときだけ、親の番号を返す:
#   - 親が open で、自分の仕事を持たない (上の `waiting` — bot に開き直された・子を持つ)
#   - その親の直近の close が PR によるもの (closer が PullRequest)。parent-guard は閉じ方を問わず
#     開き直すので、人が決定として閉じた Design (子に本当に残りの仕事がある・ADR-0040) を除く
#   - 子がその close より前に作られている。close より後に作られた子は、親の PR の時点では無かった
#   - 子の作られた時刻を読めている (読めなければ名乗らない)
# 返すのは直接の親だけ — 孫、親が ready の候補・stock・open な Bug・Design の候補に入らず読まれない形は
# 名乗れない。疑いであって証拠ではない (PR が子の条件を満たしたかは、本文と PR を読む人が確かめる)
satisfied_parent() { # $1=子の番号
  local parent created
  parent=$(awk -v n="$1" '$1 == n && $3 == "OPEN" { print $2; exit }' <<<"$parents")
  [ -n "$parent" ] || return 0
  created=$(awk -v n="$1" '$1 == "self" && $2 == n { print $9; exit }' <<<"$parents")
  [ -n "$created" ] && [ "$created" != "-" ] || return 0
  awk -v p="$parent" -v created="$created" '
    $1 == "self" && $2 == p && $3 == "bot" && $6 > 0 && $7 != "-" && $8 != "-" && created <= $8 {
      print p
    }' <<<"$parents"
}

# (a) 根が開いていれば、子は根を直す側で閉じる (ADR-0040 決定 2)。子を ready に出すと
# 症状の 1 か所だけが直され、同じ根の兄弟が残る — #1659 が数えた「深いが狭い」直しの形である。
# 根は 2 つの形をとる (冒頭の「根と判断」):
#
#   親が open な Bug                子の型は問わない
#   親が open で印の付いた Design   子が Bug のときだけ (#2228)。無印のうちは子を止めない —
#                                   人の判断を待つ間も症状の直しは止めず、根本は (b) が人に見せる
#                                   (決定 3)。Bug でない子は根の症状ではない
while read -r n type title; do
  [ -n "$n" ] || continue
  root=$(awk -v n="$n" -v type="$type" -v waiting="$(awk '{ printf " %s ", $1 }' <<<"$waiting")" '
    $1 == n && $3 == "OPEN" && index(waiting, " " $2 " ") == 0 &&
      ($4 == "Bug" || ($4 == "Design" && $5 == "triaged" && type == "Bug")) {
      print $2; exit
    }' <<<"$parents")
  if [ -n "$root" ]; then
    busy+="$n busy 根 #$root で直す ($title)"$'\n'
  elif is_waiting "$n"; then
    read -r _ child open <<<"$(awk -v n="$n" '$1 == n { print; exit }' <<<"$waiting")"
    if [ "$open" -eq 0 ]; then
      # 最後の子が閉じた。親を閉じる仕組みは無いので、ready に戻すと済んだ仕事が出る
      who="子がすべて閉じた — 閉じてよい"
    elif [ "$child" != "-" ]; then
      who="子 #$child を待つ"
    else
      who="open の子 $open 件を待つ"
    fi
    busy+="$n busy $who (閉じた後に parent-guard が開き直した ・$title)"$'\n'
  else
    # 親が開き直された親なら、この子は親の PR で満たされたかもしれない (#3559)。ready のまま
    # 添え書きだけを付ける — busy へ回すと、親は子を待ち、子は親を待つ形が戻る (#3399 と #3396)
    suspect=$(satisfied_parent "$n")
    note=''
    [ -z "$suspect" ] || note=" ・親 #$suspect の PR で満たされた疑い — 閉じてよいかを見る"
    ready+="$n ready [$type] $title$note"$'\n'
    ready_count=$((ready_count + 1))
  fi
done <<<"$ready_rows"

# stock は、開き直された親を除いて出す (#3036)。エージェントが起票した無印の親が閉じられて
# parent-guard に開き直されても、残りは子が持つ
while read -r n type title; do
  [ -n "$n" ] || continue
  is_waiting "$n" || stock+="$n stock [$type] エージェントの起票が無印のまま ($title)"$'\n'
done <<<"$stock_rows"

# (b) open な Bug の子を持つ未トリアージの Design は、**根本が人の判断を待っている**ことを
# 表す (ADR-0040 決定 3 — 約束を決める・変えるときだけ人を待つ)。子の多い順に並べるのは、
# 1 つ決めれば閉じる Bug の多いものから人の目に入れるためである。終了コードには数えない —
# 打てる仕事ではなく、人が決める仕事なので。
#
# 数えるのは open な Bug の子だけ (ready の候補の親も同じ応答に混ざっている)。親の state は
# 見ない — 突き合わせる Design は open な一覧から集めたものなので、閉じた親には当たらない
children=$(awk -v bugs=" $(tr '\n' ' ' <<<"$open_bugs") " '
  index(bugs, " " $1 " ") { c[$2]++ }
  END { for (p in c) print p, c[p] }' <<<"$parents")
while read -r count n title; do
  [ -n "$n" ] || continue
  decide+="$n decide open な Bug の子 $count 件が根本の判断を待っている ($title)"$'\n'
  decide_count=$((decide_count + 1))
done < <(
  while read -r n title; do
    [ -n "$n" ] || continue
    # 開き直された Design は、人が決めて閉じた後である。判断を待っていない (#3036)
    ! is_waiting "$n" || continue
    count=$(awk -v n="$n" '$1 == n { print $2; exit }' <<<"$children")
    [ -z "$count" ] || printf '%s %s %s\n' "$count" "$n" "$title"
  done <<<"$designs" | sort -k1,1nr -k2,2n
)

# unblocked は最後に足す。既存の 5 分類の行は、前置きとして 1 行も変わらない (#3936)
printf '%s' "$ready$stock$dropped$busy$decide$unblocked"

[ -z "$uncounted" ] ||
  echo "前提 (blocked by) を数え切れなかった: ${uncounted% } — unblocked に出していない" >&2

# 件数は標準エラーへ出す。**標準出力は 1 行 1 件のまま**にしておく (読む側が機械なので)
printf 'ready %s / stock %s / dropped %s / busy %s / decide %s / unblocked %s\n' \
  "$ready_count" \
  "$(grep -c . <<<"$stock" || true)" \
  "$(grep -c . <<<"$dropped" || true)" \
  "$(grep -c . <<<"$busy" || true)" \
  "$decide_count" \
  "$(grep -c . <<<"$unblocked" || true)" >&2

# 一部を読めないまま完走したときだけ。件数の行の後ろに 1 行 (読む側は行頭の `incomplete: ` で拾う)
[ -z "$INCOMPLETE" ] || printf 'incomplete: %s\n' "${INCOMPLETE% }" >&2

[ "$ready_count" -gt 0 ]
