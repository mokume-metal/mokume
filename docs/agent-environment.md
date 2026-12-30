<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

# エージェントの開発環境

規約は [AGENTS.md](../AGENTS.md)。macOS / Apple Silicon 上で `make setup` を実行し、
不足するツールは出力に従って用意する。検証の入口は `make ci-check` (手元で実行する範囲は AGENTS.md「PR」)。

## スキル

Claude Code は `.claude/skills/` を読む。Codex は `.agents/skills/` の相対リンク
から同じ4本を読む。root・サブディレクトリ・worktree のいずれでもリポジトリ内で完結する。
リンクを含めて checkout する。別のエージェントでは AGENTS.md の「場面別の入口」から本文を
読む。スキルを個人ディレクトリへコピーしない。

## 認証と証跡

エージェントを起動する環境から `gh auth status` を確認する。PR もその認証 (メンテナ自身) で
作る (AGENTS.md「PR」)。証跡用の `MOKUME_GYAZO_TOKEN_CMD` は、
利用する秘密管理から取得するコマンドを起動環境で渡す。
値や秘密の在処をリポジトリに書かない。署名の自動検出が効かない環境は
`MOKUME_AGENT_NAME` (必要なら `MOKUME_AGENT_URL`) を明示する。モデルは Claude Code と Codex なら
セッションの記録から取得して表示するので、それ以外 (Grok など) は `MOKUME_AGENT_MODEL` で渡す
(例 `MOKUME_AGENT_NAME="Grok CLI" MOKUME_AGENT_MODEL=grok-5`)。別のエージェントと一緒に
作った発言は `scripts/comment.sh` / `scripts/sub-issue.sh` の `--with "<名乗り>"` で併記する。
Claude Code のクラウドのセッションでは署名が自動で付くので、どちらも署名を足さない
(`--with` も載らない。要るなら本文の文章に書く。#4412)。

絵・動きの確認はローカルの Mac で行う。[visual-evidence](../.claude/skills/visual-evidence/SKILL.md)
の前提を確かめ、ウィンドウを撮る場合の画面収録権限は利用するアプリに付与する。
利用できる MCP やブラウザのツールは製品ごとに異なる。手順を読めることと、そのツールが接続済み
であることは別である。

## フック

Claude Code の接続は `.claude/settings.json`。Codex の接続は `.codex/config.toml`。
どちらもコメントの同じスクリプトを呼ぶ。各製品の設定を読み替えない。

Codex はプロジェクトを信頼し、さらにフックを確認して信頼した場合にだけ動かす。
CLI では `/hooks` で読込元と信頼状態を確認する。変更後のフックも再確認が必要になる。
未信頼のプロジェクトの設定は読み込まれない。一時的な `projects.trust_level` の CLI 指定で
導入済みとは扱わず、製品の信頼操作を使う。個人設定をこのリポジトリから書き換えない。

Codex CLI 0.158.0-alpha.2.1 のシェル実行 (`exec_command`) とコード実行 (`exec` 内の
`tools.exec_command`) は `Bash` としてフックへ届く。入力は `tool_input.command` であり、
既存ガードを直接呼べる。MCP 経由の投稿や任意の外部 API 全体を覆うものではない。
コマンドの認識は Claude Code と同じスクリプトが持つので、判定の範囲も同じである。
`gh` の手前の予約語・リダイレクト・環境変数の代入・`env`・パスや引用・行継続
(`for …; do gh`・`PATH=… gh`・`/opt/homebrew/bin/gh`・`gh \`) も認識し、前置の
`GH_REPO` / `env -u` / `env -i` は宛先の判定に渡す (#1729)。`gh` より前に文としての
`cd`・`pushd`・`popd`、
`GH_REPO` を変える文 (`export GH_REPO=`・`unset GH_REPO`・`read GH_REPO`・`for GH_REPO in …` など)、
git がリポジトリを探し remote を読むのに効く変数 (`GIT_DIR`・`GIT_COMMON_DIR`・`GIT_CONFIG_GLOBAL`
など) があれば、宛先は値を追わずに「決められない」として止める側に寄せる (`builtin` / `command` の
後ろも読む。ループの本体では gh の後ろの文も効くものとして読む)。値が実行時に決まる `-R "$X"` も
同じく止める側である。逃げ道は `-R owner/repo` の明示である (#1823)。
`sudo` など別のコマンドを起動するコマンドの後ろの `gh` と、`$GH` のように実行時に
決まる語は追わない (範囲の線は `scripts/guard-lib.sh` の冒頭)。
別のバージョンでは読込と実際の発火を確かめる。
フックを提供しない環境でも、Issue へのプラン記録・コメントのラッパーは
AGENTS.md に従って実行する。フックが何も出力しないことを検証済みの証拠にしない。
個人のプラグイン・モデル・権限設定はこのリポジトリから変更しない。

## Desktop の CI モニタ (Auto-fix)

Claude の desktop アプリは、セッションに結び付いた PR の CI の失敗・main との衝突・
レビューコメントを受けて同じセッションを起動し、直して push させる (PR ごとの Auto-fix)。
`gh pr create` で作った PR はセッションに結び付き、Auto-fix が付く。

**PR の見届けはこれに任せ、待機を立てない** (#4021)。auto-merge を掛けたらターンを終える。
`Monitor`・背景や手前の `sleep` と `gh` のループ・`ScheduleWakeup`・`gh pr checks --watch` で
merge や赤を待たない。赤・衝突・コメントは Auto-fix が同じセッションを起こし、queue から外れて
auto-merge も外れた PR は `stall-watch` が名乗る (AGENTS.md「マージ」。承認ゲートが無いことは
[ADR-0044](decisions/0044-maintainer-authored-prs-without-approval-gate.md))。

待ってよいのは Auto-fix の対象外だけである: 使い捨ての Draft PR の計測の run (下の節) と、
release など PR に結び付かない run。そこでも待つ側が期限を持つ。

Auto-fix で起こされても、次の失敗と状態は**コードを直して push しても消えない** (#1994)。
直す先は右の列で、迂回はしない。

| 失敗・状態 | 直す先 |
| --- | --- |
| `pr-gate` の `review-gate` (確認方法の対応表・反証の節・`CHANGES_REQUESTED`) | PR 本文と、レビュアーとのやりとり。判定は main のバージョンのスクリプトで走るので、PR の中で判定を書き換えても消えない ([ADR-0031](decisions/0031-triage-as-the-single-gate.md) 決定 2)。直せば新しい run で再評価される (再実行は要らない) |
| `pr-gate` の `drawing-evidence` | 絵を PR に載せる。絵が変わりようのないときだけ `no-visual-change` を付ける (作成と同時なら失敗が出ない)。載せれば (付ければ) 再評価される |
| `pr-gate` の「PR が Issue に紐づいていない」(本文に `### Closes #N` が正しく在る) | 直すものは無い。PR を作った直後は GitHub が `Closes #N` を紐づけ終える前に `pr-gate` が走ることがある (#4151)。`gh run rerun <run> --failed` で通る |
| `pr-gate` の `pr-title` | タイトルを直す。`pr-gate` はタイトルを API から読むので、直せば再評価される (新しいコミットは要らない) |
| `render-pr` が見送られた・cancel された | 必須ではないので直すものは無い。rerun しない — ゲートのジョブを通らずに専用機のキューに入り、merge queue の `render` と競合する (#2062)。要るなら queue が空いてから push し直す |
| `render` のベースラインの不一致 | 2 回描いても一致しないなら決定性が壊れている。ベースラインを書き換えて消さない ([ADR-0019](decisions/0019-drawing-verification.md) 決定 3) |
| `BEHIND` | 何もしない。"Update branch" を押すと auto-merge だけが外れる |

直してよいのは、check が 1 本も付かない本物の衝突 (AGENTS.md「マージ」) と、
コードの不具合による `ci-check` の失敗である。後者は再実行の前に `.build/test-log.txt` を
退避する。

## プランの明示登録

Codex では、実装前に対象 Issue と完了条件の現況を含むプラン本文を一時ファイルへ書き、
次を実行する。`CODEX_THREAD_ID` が空なら実際のセッションIDを確認する。代用のIDを作らない。

```bash
bash scripts/plan-record.sh register --agent codex --session "$CODEX_THREAD_ID" --body-file /tmp/plan.md
```

説明を読み、表示された `scripts/comment.sh` で投稿する。終了コード2は投稿の指示にも
入力の差し戻しにも使うため、成功と決めつけない。投稿そのものをフックは代行しない。
有効な Stop フックは同じworktree・Codexセッションで登録された未投稿のプランを確認する。
未登録のプランは検出しない。Claude Code では、ExitPlanMode と capture/guard がこの登録と確認を担う。

他のエージェントは `--agent` と `--session` を明示し、作業終了時に `check` を実行する。
Codex でもフック非対応・未信頼なら同じ確認を手で行う。

```bash
bash scripts/plan-record.sh check --agent codex --session "$CODEX_THREAD_ID"
```

記録はworktree・agent・sessionごとに分離する。再開は同じID、別のセッションへの引き継ぎは
GitHub の投稿を読む。入力・終了コードの詳細は `bash scripts/plan-record.sh --help` を参照する。

明示登録の投稿前の一時材料は `.build/mokume-plan-records/` に置く。`.git` の保護を緩める
必要はない。`.build` を消した場合は再登録する。経過の正本は投稿先の GitHub であり、
ローカルの記録だけを引き継ぎに使わない。

## 無人セッションを起こす側との約束

無人セッションを起こす側 (定期起動・束を回す統括。リポジトリの外にある) は、起動するエージェントへ次を渡す。
資源の残りが見えないと、エージェントは着手しすぎて途中で切れるか、早く止まりすぎる。

| 渡すもの | 形 |
| --- | --- |
| 無人であること | 環境変数 `MOKUME_UNATTENDED=1` (読むのは `scripts/plan-record.sh`。理由: ADR-0036 決定 2) |
| 実時間の締め切り | 起動の指示文に、終える時刻を書く (例: 「2026-12-10 06:00 JST までに終える」) |
| 使い方 | 締め切りまで次の Issue へ進み続けるか、1 件で終えてよいか |

エージェントの止まり方:

- 締め切りや利用制限が近づいたら、新しい Issue に着手せず、手元の変更を wip のコミットで push し、束の Task の
  Issue (無ければ対象の Issue か PR) に再開メモ (どこまで進んだか・次の一手) を書いてから止まる
- 人の判断が要るものは、その Issue に判断してほしいことをコメントして次へ進む。人の答えを待って黙らない
  (無人では答える人がいない)
- 1 件を終えたら、残りを報告しないまま終えない。終えた・残した・止まった理由を、束の Task の Issue に残す
- ゲート (必須チェック・`pr-gate`・Stop のフック) は、無人でも満たして通る。押し通さない

起動側の実装はこのリポジトリが持たない。新しい環境変数や仕組みは、実害が出てから足す (ADR-0008)。

## 専用機の runner

2 本目の登録・起動・並走の切り替えと戻しは
[専用機の runner の手順](render-runners.md)を参照する。専用機の操作はメンテナが
ログイン中の画面で行い、GitHub 側の確認は手元の Macからも行える。

## 使い捨ての Draft PR (専用機の計測・CI の条件式の検証)

専用機には SSH で入れない (#1767)。専用機で測る手段は、使い捨ての Draft PR に計測の
ワークフロー (`runs-on: [self-hosted, mokume-render]`) を足し、CI で走らせて artifact を
取ることだけである。CI の条件式 (`if:`) も、本体の PR では確かめられない。作成後すぐ merge
queue に入り、base を変えると queue から外れるうえ、actionlint は式の構文と型しか見ない。
どちらも main から切った使い捨ての Draft PR で行う。前例は、専用機の計測が #1922
(`.github/workflows/cost-probe-1813.yml`)、別のブランチの振る舞いを hosted の CI で見る検証が #1919、
条件式が #1861 (空コミットの Draft で base を切り替え、#1852 の `if` を確かめた)。

始める前に、専用機が空いているかを見る (runner の一覧はメンテナの権限が要る)。
`busy` が `true` か queue に entry があるなら、計測のジョブは待たされる。

```bash
gh api repos/mokume-metal/mokume/actions/runners --jq '.runners[] | [.name, .status, .busy] | @tsv'
gh api graphql -f query='{repository(owner:"mokume-metal",name:"mokume"){mergeQueue(branch:"main"){entries(first:10){totalCount}}}}' --jq '.data.repository.mergeQueue.entries.totalCount'
```

1. **Draft のまま置き、queue に入れない。** `git push -u origin HEAD` のあと
   `gh pr create --draft --label no-issue` で作る (ラベルは作成と同時に付ける)。本文の先頭に
   「使い捨て。マージしない・auto-merge を掛けない」と書く (#1922)。Ready にしない・
   `gh pr merge --auto` を実行しない。入れると、計測のワークフローや検証用のコミットが main へ
   入る。AGENTS.md「マージ」の「queue に入れてよい」は、この PR には当てはまらない。
2. **起動した `render-pr` と `CI` を、作った直後と push のたびに取り消す。** hosted の `CI`
   (macOS の `ci-check`) は Draft でも起動する。`Render` の `render-pr` は
   本文に `render-pr: on-draft` と書かない限り Draft では skipped だが (render.yml)、Ready の間は
   専用機のキューに入り、計測が待たされる (#1922 では起動した `render-pr` を取り消した)。
   `gh run list --branch <ブランチ>` で run を見つけ、`gh run cancel <run-id>` で取り消す。反映に
   30 秒ほどかかる。取り消すのは計測のワークフロー以外である。計測のワークフローには、
   render.yml と同じ `if: github.event.pull_request.head.repo.full_name == github.repository`
   と、push し直したら古い実行を捨てる `concurrency` (`cancel-in-progress: true`) を置く。
3. **計測は 1 本ずつ走らせる。** テストは `swift test --filter "Suite/test"` を 1 本ずつ
   順に回す (#1922 の `for` ループ)。Swift Testing は既定で並列に走り、同じプロセスの
   `getrusage` とエンコードのプロセス (`VTEncoderXPCService`) の CPU は、マシン上の他のテストや
   他のセッションのエンコードと混ざる。M3 Max では同じ計測が日によって食い違った (RGB 乱数
   1920×1080 の CPU 比が 36 倍と 22 倍・#1813)。専用機は 1 台で merge queue の `render` と
   共有なので、計測の PR も同時に複数立てず、上の確認で空いてから始める。ジョブが 20〜40 分
   待たされることがあるので、結果を待つ側にはタイムアウトを付ける。結果は
   `gh run download <run-id> -n <artifact 名>` で取得する。

   **計測の job は、専用機に割り当てられる前に GitHub ホストのゲートのジョブを通し、1 job を 30 分以内に分割する**
   (#2303)。上の確認は始める前しか守らない。始めた後に queue へ入った PR の `render` は、
   計測が専用機を占める間、step を 1 つも始めないまま待ち、queue の check のタイムアウト (95 分) で
   `checks_timed_out` として queue から外される (#2270 の計測が約 3 時間占め、#2299・#2300 が外された)。
   外されると auto-merge も外れる。ゲートのジョブ `scripts/render-turn.sh wait` は、merge_group の run が
   終わっていなければ終わるまで (最大 60 分) 専用機のキューに job を入れさせない。走り出した job は途中で
   明け渡せないので、**長い計測は `timeout-minutes: 30` 以下の job に分割し、job ごとにゲートのジョブを前に置いて
   `needs` で繋ぐ**。そうすれば、計測の途中で queue に入った PR の `render` は、走っている 1 job
   (30 分以内) の後に専用機に割り当てられ、タイムアウトまでに終わる。形は render.yml の `scheduled-release-turn` →
   `scheduled-release` と同じで、新しいゲートのジョブは作らない。ゲートのジョブが待つのは merge_group の run だけなので、
   `render-pr`・`scheduled-*` との競合は、上の確認と「1 本ずつ」で避ける。render.yml の門番 (`render-turn.sh` の `yield`・`merge_group`) も計測の job を専用機の枠に数えないので、計測が runner を 1 本取っている間は、空いたと読んだ枠へ `render-pr` を通し、後ろの group の `render` をその分待たせうる。

   ```yaml
   name: measure-<N>
   on:
     pull_request:

   # push し直したら古い実行を捨てる (手順 2)
   concurrency:
     group: measure-<N>-${{ github.ref }}
     cancel-in-progress: true

   jobs:
     # ゲートのジョブ → 計測の job を 1 組にして、組を needs で繋ぐ (後ろに、さらに足してよい)
     turn-a:
       if: github.event.pull_request.head.repo.full_name == github.repository
       runs-on: ubuntu-latest
       timeout-minutes: 65 # render-turn.sh の待ちの上限 (60 分) より外に置く
       permissions:
         contents: read # checkout
         actions: read # merge queue の render の run を読む
       steps:
         - uses: actions/checkout@v7
         - env:
             GH_TOKEN: ${{ github.token }}
           run: bash scripts/render-turn.sh wait

     measure-a:
       needs: turn-a
       runs-on: [self-hosted, mokume-render]
       timeout-minutes: 30 # 割る長さの上限。これを越える計測は、次の組へ割る
       steps:
         - uses: actions/checkout@v7
         - run: bash scripts/runner-preflight.sh
         - run: |
             mkdir -p out
             swift test --filter "Suite/test" 2>&1 | tee out/measure-a.txt
         - uses: actions/upload-artifact@v7
           if: always()
           with:
             name: measure-<N>-a
             path: out/
             if-no-files-found: ignore

     # 2 組目。前の計測が終わってから、またゲートのジョブを通る (間で queue の render に明け渡す)
     turn-b:
       needs: measure-a
       runs-on: ubuntu-latest
       timeout-minutes: 65
       permissions:
         contents: read
         actions: read
       steps:
         - uses: actions/checkout@v7
         - env:
             GH_TOKEN: ${{ github.token }}
           run: bash scripts/render-turn.sh wait

     measure-b:
       needs: turn-b
       runs-on: [self-hosted, mokume-render]
       timeout-minutes: 30
       steps:
         - uses: actions/checkout@v7
         - run: bash scripts/runner-preflight.sh
         - run: |
             mkdir -p out
             swift test --filter "Suite/other" 2>&1 | tee out/measure-b.txt
         - uses: actions/upload-artifact@v7
           if: always()
           with:
             name: measure-<N>-b
             path: out/
             if-no-files-found: ignore
   ```

   前の組が失敗すると、`needs` で後ろの組は走らない (続けたいなら、後ろのゲートのジョブに
   `if: ${{ !cancelled() }}` を置く)。雛形は書いたら `actionlint` に通す (`.github/workflows/` に
   置いて `bash scripts/check-workflows.sh` を実行する。使い捨ての PR の中だけで、main へは入れない)。
   計測の置き場 (Issue か本体の PR) には、run の記録で「ゲートのジョブ → 計測の job」の順と、ゲートのジョブの要約
   (待った相手と時間・待たずに通した) を載せる。
4. **base の切り替えは `gh api -X PATCH` で行う。** 条件式の検証では、空コミットだけの Draft
   (重要パスに触れない) を作り、main と同じ SHA の一時ブランチへ base を向け、main へ戻す。
   `gh pr edit --base` は GraphQL のエラーになる (#1861 で踏んだ)。base の切り替えも本文・
   タイトルの編集も `edited` のイベントで、起動するのは `edited` を持つワークフロー (`PR gate`) だけ
   である。`CI` は `edited` で起動しない (#2718) ので、切り替えや編集の前後で
   `gh run list --branch <ブランチ> --workflow CI` の本数が変わらないことを読む。`edited` で起動した
   run のジョブは `gh run view` で読む。

   ```bash
   SHA=$(git rev-parse origin/main)
   git push origin "${SHA}:refs/heads/tmp/base-switch-<N>" # zsh では波括弧が要る ($SHA:refs の :r が修飾子になる)
   gh api -X PATCH repos/mokume-metal/mokume/pulls/<PR 番号> -f base=tmp/base-switch-<N>
   gh api -X PATCH repos/mokume-metal/mokume/pulls/<PR 番号> -f base=main
   gh run list --branch <ブランチ> --workflow CI --json databaseId,event,createdAt --jq '.[] | [.databaseId, .event, .createdAt] | @tsv'
   gh run view <run-id> --json jobs --jq '.jobs[] | [.name, .conclusion] | @tsv'
   ```

5. **使い終えたら close してブランチを消す。** 結果は置き場 (Issue か本体の PR) に載せ、この PR に
   閉じる旨を `bash scripts/comment.sh pr <番号> --body-file <ファイル>` で書いてから
   `gh pr close <番号>` で閉じる。**worktree から `gh pr close --delete-branch` を実行しない。**
   gh が main へ切り替えようとして (main は別の worktree が使用中で) 失敗し、PR は閉じても
   ブランチが残る。ブランチは `git push origin --delete <ブランチ>` で消す。一時ブランチ
   (`tmp/base-switch-<N>`) も同じである。消えたことは `git ls-remote --heads origin <ブランチ>` が
   空なことで確かめる。
