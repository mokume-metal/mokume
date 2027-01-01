# mokume 開発コマンド。検査の入口は ci-check の 1 つ — CI はこれを呼ぶだけにする
# (CI に検査を別に書かない。CI のジョブはこの並びを分け持ち、合わせると手元の全段に一致する —
# 分担は下の並びの注釈。ADR-0001 原則 8)。

# tee を挟んだパイプの失敗を拾うために bash を使う (test ターゲット)
SHELL := /bin/bash

.DEFAULT_GOAL := ci-check
.PHONY: setup check ci-check build test gpu-ran test-release test-release-scheduled test-geometry-exploration test-tsan examples drawing-evidence syphon-check entry-check shaders params schemas api tool-language isolated-deinit runtime-math attach-result api-list reference example-shots example-shots-check cli-dist cli-examples reference-shots no-binaries file-modes reuse-encoding-check reuse-lint github-yaml-lint workflows-lint publish-trigger rulesets-shape changelog-lint docs-links adrs agents-md-size hooks-test

# **並行では走らせない** (#784)。swift の置き場 (.build/.lock) を取り合うため、-j を
# 付けると壊れる。ci-check は駆動役が 1 段ずつ make を
# 起こすので並びは構造的に守られるが (#1182)、段を手で並べて打つ場合はこれが守る
.NOTPARALLEL:

# reuse の encoding 判定モジュールを固定する (#48)。指定が無いと環境にある物が
# 順に選ばれ、charset_normalizer が選ばれた環境だけ日本語の厚いヘッダを持つ
# ファイルの SPDX が丸ごと無視される。chardet は pure Python なので OS にも
# パッケージマネージャにも左右されず、ローカルと CI で同じ結果になる
export REUSE_ENCODING_MODULE := chardet

# python3 は 3.10 以上 (#2030)。scripts/ が match 文や評価時の `X | None` を使うので、
# macOS 同梱の 3.9 (xcode-select で入るもの) では changelog-lint・hooks-test・agents-md-size が落ちる
#
# reuse・chardet・check-jsonschema は CI と同じ版を求める (#2612)。版の正本は scripts/ci-tools.txt で、
# 突き合わせと版つきの入れ方の案内は scripts/ci_tools.py が持つ (ここに版を写さない)
setup: ## 開発ツールを確認する
	@command -v python3 >/dev/null 2>&1 || { echo "python3 が見つからない: brew install python (3.10 以上)"; exit 1; }
	@python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' || { \
		echo "python3 が 3.10 より古い ($$(python3 --version 2>&1)): brew install python で入れ、PATH の先に置く"; exit 1; }
	@for cmd in gh jq openssl; do \
		command -v $$cmd >/dev/null 2>&1 || { echo "$$cmd が見つからない: brew install $$cmd"; exit 1; }; \
	done
	@python3 scripts/ci_tools.py check
	@echo "ok: 必要なツールは揃っている"

check: setup

# ci-check が走らせる段の並び。
#
# **手元の make ci-check は全段を走らせ、CI はそれをジョブに分けて走らせる。** どのジョブも
# make ci-check を呼ぶだけで検査を別に書かないが、どのジョブも単体では手元の全段と同じではない:
#   - ubuntu の ci-static: CI_STATIC_STEPS の段 (下の CI_CHECK_HOST)
#   - macOS の ci-check: 残りの段。GPU を要するテストは飛ぶ。merge_group では build test も外す
#     (下の CI_CHECK_SKIP)
#   - 専用機の render: build test gpu-ran。描画の検査の merge の判定はここが持つ (下の 2 つ目の段落)
#   - drawing-evidence の判定: pr-gate.yml の pr-gate。この段は CI では 0 で抜ける (次の段落)
# ci-static と ci-check の段を合わせると全段にちょうど一致する (抜けも重なりも無い) ことは、
# scripts/tests/ci_workflow_test.py が PR と merge_group の両方で見る。
#
# **drawing-evidence は CI では必ず no-op になる** —段を走らせるジョブ (ci-check・ci-static) へ GH_TOKEN を持ち込まない設計
# (.github/workflows/ci.yml の ci-static の冒頭) のため理由を述べて 0 で抜け、本物の判定は
# .github/workflows/pr-gate.yml の pr-gate (drawing-evidence の step) が持つ。ここに置いてあるのは
# 手元のためである
#
# **描画の検査は、ここでは GPU のある機械でだけ実際に走る。** merge の判定としては、
# 専用機の描画ジョブ (.github/workflows/render.yml の render) が merge queue の合流後の木で
# build と test を走らせる (ADR-0019 決定 7)
#
# **CI_CHECK_SKIP に挙げた段は並びから外す。** merge_group のホストの ci-check は
# `build test` を外す (.github/workflows/ci.yml の ci-check のコメント)。既定は空で、並びは
# 変わらない。build を外しても examples / params / api / reference は prerequisite の build を
# 自分で走らせるので、合流後の木での検査は残る
CI_CHECK_SKIP ?=

# **CI は並びを 2 つのジョブに分けて走らせる** (#2612)。木だけを読む段 (CI_STATIC_STEPS) は
# ubuntu の ci-static が、残り — ビルドの成果物か macOS が要る段 — は macOS の ci-check が持つ
# (.github/workflows/ci.yml)。安い赤を、macOS の枠の待ちと build・test の後ではなく数分で返すため。
#
# **入口は ci-check の 1 つのまま** (ADR-0001 原則 8)。CI のジョブは CI_CHECK_HOST に ubuntu か
# macos を渡して make ci-check を呼び、並びはそのジョブの段だけに絞られる。既定は空で、手元の
# make ci-check は今までどおり全段を走らせる。並びから選ぶだけなので、並びの順と CI_CHECK_SKIP は
# どちらのジョブにも効く。2 つを合わせると全段にちょうど一致する (抜けも二重も無い) ことは
# scripts/tests/ci_workflow_test.py が PR と merge_group の両方で見る。
#
# ubuntu へ出してよいのは、要る OS・ビルドの成果物・GitHub の文脈のどれにも縛られない段だけ:
#   - build・test と、組み上げを要する examples・shaders・params・api・reference は macOS に残る
#     (ADR-0009。merge_group で合流後の木に当てるのもここ — ci.yml の ci-check のコメント)
#   - hooks-test は macOS に残る。検査のファイルの 6 割がスクリプトを /bin/bash で起こし、その 3.2 と
#     BSD の道具での動き — 手元とエージェントのフックが走る環境 — を保証している (#702)。
#     ubuntu へ出す段のうちシェルで書いたもの (adrs・file-modes など) の 3.2 での動きも、
#     macOS に残る hooks-test の各段の検査 (adrs_test など) が持つ。ubuntu の段が起こす
#     scripts/*.sh のどれにもその検査があることは ci_workflow_test.py が見る
#   - drawing-evidence は CI ではどちらでも理由を述べて 0 で抜ける (上の並びの注釈)。ubuntu に置く
CI_STATIC_STEPS := schemas tool-language isolated-deinit runtime-math attach-result entry-check example-shots-check no-binaries file-modes reuse-encoding-check reuse-lint github-yaml-lint workflows-lint publish-trigger rulesets-shape changelog-lint docs-links adrs agents-md-size drawing-evidence
CI_CHECK_HOST ?=

# **手元で回す段は、触ったものから選ぶ。** AGENTS.md「PR」の「触った範囲のターゲット」は
# ここを指す (#2133)。段の名前からは「触ったもの → 回す段」が引けず、取り違えた PR が queue で
# 赤になった。**取り違えて実害が出た 6 つだけをここに置く** — 置いていないものは、下の並びの
# 段名と、各段の定義の直前の注釈 (何を見るか) から選ぶ。全段を通すときは make ci-check。
#
#   1. public な宣言の doc コメント (`///`) → make reference
#      `///` の中の記号リンクを解くのは、docc を --warnings-as-errors で通すこの段だけで、
#      build・test・docs-links・api は見ない。内部の記号や面から外した型 (REFERENCE_OMIT) へ
#      二重バッククォートでリンクすると、ここでだけ赤になる。この段を回さずに push した
#      PR #1987 は、ci-check の reference で止まって 1 往復した。
#      例 (コードブロック) を足した・例を持つ API の綴りを変えたなら、make examples に加えて
#      swift test --filter ExamplesTests も回す。名前で例を引く検査の曖昧さは make examples
#      では出ず、PR #4056 は CI で赤になった
#
#   2. Sources/ → make test TEST_FILTER='<触った suite>'。全段は push して専用機の render-pr に任せる
#      全段は手元で 30 分前後かかり、専用機は同じ段をビルド込みで 25 分ほどで走らせる (#4334)。
#      手元で TEST_FILTER の無い make test を回すのは、赤を再現するときや render-pr を使えない
#      ときだけにする。Draft のうちに任せるなら、PR の本文に「render-pr: on-draft」と書く
#      (.github/workflows/render.yml)。render-pr は必須ではなく、merge queue が枠を使っている間は
#      見送られる。そのときは queue の render が全段を見る。
#      **絞るときも素の swift test --filter を打たない。** 取り逃すものが 2 つある。
#      (a) 全体の原文や格納を読む門の検査。触ったモジュールの suite だけを回した PR #2097・#3658・
#      #3661・#3740 は、格納の数え漏れ・import の一覧・@Suite の GPU の条件・台帳の載せ忘れで
#      赤になった。make test は TEST_FILTER に TEST_GATES をいつも足す。(b) Metal の検証層。素の
#      swift test には付かず、検証層の表明だけで落ちる誤りが手元を素通りする (PR #3692 は queue の
#      render で落ちた)
#
#   3. 本体の行を書き換えた → make hooks-test
#      変異の束 (Tests/mutation-bundle.json) の find は、本体にちょうど 1 回当たらなければ
#      ならない (scripts/tests/mutate_test.py)。当たっていた行を書き換えると、swift test は
#      緑のままここだけが赤になる (PR #4007・#4017)。直すなら同じ意図の変異に書き換える
#
#   4. ファイルを新しく足した → CI_CHECK_HOST=ubuntu make ci-check (静的な段)
#      帰属の宣言 (REUSE.toml は workflows を名指しで並べる)・実行ビットなどは、ファイルが
#      増えたときにだけ赤になる。workflow を足した PR #4016 は REUSE.toml への列挙を追って
#      足した
#
#   5. テストの赤の読み方 → 記録の失敗を全件抜いて見る。端末の出力の先頭で切らない
#      記録は .build/test-results-swift-testing.xml (TEST_RECORD)。件数は
#      python3 scripts/read-test-record.py --failures <記録>、名前と文面は同じく
#      --failure-messages <記録> (80 件を超えたぶんは件数だけ) で出る。環境由来の赤
#      (他のセッションの GPU 負荷など) が約 70 本並ぶ中に本物が 1 本混ざることがあり、
#      先頭 10 行で「2 本」と読んだ PR #1997 は本物 (StartupReadsTests) を見落とした。
#      環境由来と言うには裏付けを取る: ログに kIOGPUCommandBufferCallbackErrorInnocentVictim
#      (他のプロセスが起こした GPU のリセット) があるか、同じ時刻の
#      /Library/Logs/DiagnosticReports/gpuEvent-*.ips を見て、その suite だけを単独で流し直す
#
#   6. 積んだ枝へ main を取り込んだ → 衝突が無くても、push の前に swift build --build-tests
#      git は、同じ宣言を別の位置に持つファイルを衝突なしに両方残す (PR #4027 は宣言が 2 つ
#      入り、ci-check のコンパイルで落ちた)。他の PR が既定値を外した・引数を足した関数を
#      枝が呼んでいると、文字の衝突なしに queue の render で落ちる (#4166)。衝突を
#      git merge -X ours で解くと、両側が同じ位置に足した行の main 側を落とす (#4014) ので、
#      取り込み後に git diff origin/main HEAD -- <衝突したファイル> の消えた行を読む
CI_CHECK_ALL := $(filter-out $(CI_CHECK_SKIP),build test examples shaders params schemas api tool-language isolated-deinit runtime-math attach-result reference entry-check example-shots-check no-binaries file-modes reuse-encoding-check reuse-lint github-yaml-lint workflows-lint publish-trigger rulesets-shape changelog-lint docs-links adrs agents-md-size hooks-test drawing-evidence)
ifeq ($(CI_CHECK_HOST),)
CI_CHECK_STEPS := $(CI_CHECK_ALL)
else ifeq ($(CI_CHECK_HOST),ubuntu)
CI_CHECK_STEPS := $(filter $(CI_STATIC_STEPS),$(CI_CHECK_ALL))
else ifeq ($(CI_CHECK_HOST),macos)
CI_CHECK_STEPS := $(filter-out $(CI_STATIC_STEPS),$(CI_CHECK_ALL))
else
# 綴りを誤ったまま全段や 0 段へ落ちると、そのジョブの段が黙って抜ける
$(error CI_CHECK_HOST は ubuntu か macos (空なら全段): '$(CI_CHECK_HOST)')
endif

# 段を prerequisite に並べず、駆動役に 1 つずつ走らせる (#1182)。数分かかる間に
# いまどの段に居てあとどれくらいかを名乗らせるためで、落ちたらそこで止まる性質と、
# 段ごとに build を組み直さないこと (-o build) は駆動役が持つ (scripts/ci-check.sh の冒頭)
ci-check: ## 全段を走らせる (CI はこれをジョブに分けて走らせる。分担は段の並びの注釈)
	@MAKE='$(MAKE)' bash scripts/ci-check.sh $(CI_CHECK_STEPS)

no-binaries:
	bash scripts/check-no-binaries.sh

# 上と同じく git index の衛生を見る。呼び口は bash scripts/x.sh に一本化されている
# ので、実行ビットは誰も使っていない — 混ざっていると ./scripts/x.sh を打った人が
# ファイルによって permission denied を踏む (#272)
file-modes:
	bash scripts/check-file-modes.sh

# reuse-lint より先に置く。判定モジュールが壊れていると reuse-lint は「SPDX が
# 無い」としか言わないので、原因を先に見せる
reuse-encoding-check:
	bash scripts/check-reuse-encoding.sh

# 帰属 (著作権とライセンス) の宣言が無いファイルは、存在した時点で落とす (ADR-0001 原則 8)。
# 第三者の素材を宣言なしに持ち込まないための唯一の機械の関所である
reuse-lint:
	reuse lint

github-yaml-lint:
	bash scripts/check-github-yaml.sh

# 上の 1 本と役割が違う (#89)。github-yaml-lint は .github/ 配下の YAML すべての構文を
# 名指しせず包み (#87)、こちらは workflows の意味 — 式・イベント名・run: のシェル — を
# 見る。workflows で構文が二重に見られるのは「包む」設計の副産物で、除外を書けば名指しに
# 戻り、次に YAML が増えたとき同じ穴が空く (ADR-0008 決定 5 の「重ねる理由」)
workflows-lint:
	bash scripts/check-workflows.sh

# 公開の起動条件が、面の入力を覆っているかを見る (#478)。**絞りと入力を突き合わせる
# のではなく、絞りを持たせない**ことを検査する — 突き合わせる形にすると入力の一覧という
# 2 つ目の写しが要る。上の 2 本とは見ているものが違う (構文でも actionlint の意味でもなく、
# 公開が取り逃す入力があるか) ので重ねる
publish-trigger:
	python3 scripts/check-publish-trigger.py

# ブランチ保護の定義ファイルの「形」だけを見る (ADR-0006)。実設定との照合には
# 認証が要り、ルールセットは PR と独立に変わるので CI のこの位置には置かない
# (定期実行は #99)。手元では bash scripts/check-rulesets.sh で照合する
rulesets-shape:
	bash scripts/check-rulesets.sh --shape

# changelog.d の断片が、リリースノートに組める形をしているかを見る (#91)。
# **組む側 (release.py) がそのまま検査する** — 別の道具にすると分類の語彙が二重管理に
# なる (ADR-0008 決定 5 段 1)。正典は release.py の SECTIONS で、使える綴りは検査の
# 出力が名指しで教えるので README も綴りを写さない
changelog-lint:
	python3 scripts/release.py lint

# ドキュメントの相対リンクと見出しアンカーが指し先を持っているかを見る (#90)。
# **外部 URL は見ない** — ネットワーク依存と flaky を CI に持ち込まないため。
#
# changelog.d の断片には changelog-lint が「リンクは絶対 URL のみ」を課しており、
# 対象が重なる。重ねる理由は見ているものが違うこと — あちらはリリースノートに
# 載った時点で壊れる書き方を断つ制約で、docs 本体の相対リンクは誰も見ていない
# (ADR-0008 決定 5)。断片を除外リストで外す形は採らない。除外を書けば検査は
# 名指しに戻り、次に .md が増えたとき同じ穴が空く
docs-links:
	python3 scripts/check-docs-links.py

# エージェント向けフック (署名の強制など) の検査。gh はスタブに差し替わるので
# ネットワークも認証も要らない
# ADR の形を見る。連番が一意であること (#500) と、改訂を抱えた ADR の状態欄が
# 「改訂あり」の印を持つこと (#545 / #1946)、本文の改訂の見出しが 5 つを超えない
# こと (#2146・軽くし方は docs/decisions/AGENTS.md)。**docs-links とは見ているものが違う** — あちらの責務は
# 「指し先の不在」で、番号が重複していてもファイル名が別なら全リンクが解決する。
# 実際 #490 と #491 が両方 0026 を取ったとき docs-links は緑のまま通った
# (ADR-0008 決定 5 の段 1 を検討した結果、責務を広げずに 1 本足している)。
# 状態欄のほうは逆に、既にある ADR の検査へ責務を寄せている (段 1)
#
# **番号の重複に効くのは merge queue の層である。** PR 単体では相手のブランチが見えない
# ので、並走した 2 本目が赤くなるのは合流後の姿を検査するとき — CI は merge_group
# でもこれを呼ぶ
adrs:
	bash scripts/check-adrs.sh

# AGENTS.md の節ごとの上限を見て、合流先との分岐点との差を表示する (#737 / #1668)。
# 全体の増分は PR 本文の宣言と review-gate が突き合わせる。理由は検査スクリプトの冒頭
agents-md-size:
	python3 scripts/check-agents-md-size.py

# フック・ガード・検査スクリプトの判定の退行を見る。判定が壊れると、赤くなるべきところで
# 黙って緑になり、誰も気付かない — ガードは対象のセッションでしか動かないので、なおさらである
# (ADR-0007 決定 3)。
#
# **ファイル単位で並列に走る** (#1714)。駆動役は scripts/run-hooks-tests.py で、並べる順と
# 同時の数はその冒頭。時間の上限を持つ検査が並列で赤くなったと疑うときは
# HOOKS_TEST_JOBS=1 make hooks-test で直列にして切り分ける
hooks-test:
	python3 scripts/run-hooks-tests.py

# 公開 API の面 (api) と API リファレンス (reference) が読む材料。**普段のビルドに出させ、
# 置き場は 1 本に保つ** (#784)。
#
# かつては「シンボルグラフを出す指定が普段のビルドと食い違う」ことを避けて scratch path
# ごと分けていたが (build は .build / api は .build/api)、その代償が clean な runner での
# **パッケージのフルコンパイル 2 回**だった (手元の実測で 2 本目に 20 秒)。食い違いは
# **build と test の両方へ同じ指定を渡せば消える** ので、置き場を分ける理由も消える。
# 出させたことによる増分は測定誤差に埋まる (clean build で 19 秒 → 18 秒・手元の実測)。
#
# **テストのモジュールのグラフも同じ置き場に並ぶ。** swift test にも同じ指定が要るため
# (渡さないとそこで作り直しが起きて、分けていた頃と同じ二重コンパイルに戻る)。
# scripts/api-surface.py の own_modules() は置き場のファイル名から「自前のモジュール」を
# 読むので集合はそのぶん広がるが、**ライブラリの公開署名にテストの型は出られない**
# (依存の向きが逆) ので判定は動かない — 一覧も検査も分けていた頃と 1 記号も違わないことを
# 実測した。API リファレンスのほうは reference-graphs.py が --module で名指しするので無関係
#
# **置き場は絶対パスで渡す** ([#1291])。Xcode 27 (Swift 6.4) の SwiftPM は、相対パスを
# 渡されるとグラフを 1 本も出さない — **成功で返り、警告も出ず、どこにも書かれない**。
# 迷子になっているのではないことは、scratch path の下を浚って 0 件だったことで確かめた。
# 26 では相対でも出ていたので、解決の基準 (cwd) が 27 で変わったと読めるが、そこまでは
# 追っていない (上流への報告はこの Makefile の仕事ではない)。
#
# 出ないこと自体は api-surface.py が既に見ているので、新しい見張りは足さない。あちらの
# diagnose_empty() は置き場を読んで、**置き場が無いのか / 1 本も出ていないのか / 名指しした
# モジュールが無いのか / 出ているが公開シンボルが 0 個なのか**を名乗って落ちる ([#1308])。
#
# [#1291]: https://github.com/mokume-metal/mokume/issues/1291
# [#1308]: https://github.com/mokume-metal/mokume/issues/1308
SYMBOL_GRAPHS := $(CURDIR)/.build/symbol-graphs
SYMBOL_GRAPH_FLAGS := -Xswiftc -emit-symbol-graph \
	-Xswiftc -emit-symbol-graph-dir -Xswiftc $(SYMBOL_GRAPHS)

# debug のビルドのデバッグ情報を行表だけにする (#3237)。テストのビルドはほぼ全部が
# MokumeCoreTests (394 ファイル・15.9 万行) のコンパイルで、量で律速している。同じ runner の
# 上で前後を比べると、テストのビルドが 3 組とも −12〜13% (約 −45 秒) 縮んだ (#3384)。
# 失うのは変数と型のデバッグ情報だけで、関数名は記号表に、ファイルと行は行表に残る —
# Swift Testing の失敗の位置は #expect のマクロがソースの位置を埋めるので変わらない (わざと落とした
# 検査で、事象の記録とコンソールの位置が書いた行と一致することを確かめた・#3237)。クラッシュの
# 関数名と行は記号表と行表に残る見込みで、実測はしていない。
#
# **指定は build・test・test-geometry-exploration の 3 か所で同じにする** (BUILD_FLAGS で 1 本)。
# 1 か所でも外すと、その段で本体を組み直す。別の置き場・別の構成で組む test-tsan・
# test-release・cli-dist と、検査の中の入れ子の swift build には渡さない (組み直しは起きない)。
#
# **手元で lldb を使って変数を見たいときは、指定を空にして組み直す**:
#   make test DEBUG_INFO_FLAGS=
# (空の指定で組んだ後に既定の make を打つと、そこでまた組み直しになる)
#
# **型を広く書き換えて誤りを集めるときは、release で誤りの後も組み続ける**:
#   swift build -c release -Xswiftc -continue-building-after-errors
# debug は 1 ファイル分の誤りしか出さず、直しては組む周回が続く。release は全モジュールを
# 一度に型検査するので、誤りがまとめて出る (#3811)
DEBUG_INFO_FLAGS := -Xswiftc -gline-tables-only
BUILD_FLAGS := $(DEBUG_INFO_FLAGS) $(SYMBOL_GRAPH_FLAGS)

# ライブラリのビルドとテスト。ツールチェーンの要求は ADR-0009 が定める
# (macOS 26 / Xcode 26 / Swift 6 言語モード)。満たさない環境ではここで落ちる
build:
	swift build $(BUILD_FLAGS)

# テストの記録を残す。何が走って何がスキップされたかを、描画の検査が走ったかの判定
# (gpu-ran・#878) が読む。**この節は下の 2 つの入口 — debug の test と release の
# test-release — の両方に掛かる** (#1089)。
#
# **正本は console ではなく `--xunit-output` の XML である** (#1056)。swift-testing の
# console 出力は実行ごとに数十〜数百行を落とす — 全件が緑で make が 0 を返しているのに
# `◇ started` / `✔ passed` / `✔ Suite passed` / 最終要約 / `✘ failed after` が記録に無い、
# という状態が起きる。落ちる集合は実行ごとに別物で、管を外しても Metal の nslog を切っても
# 止まらない (書き先にも同居する出力にも依らない、上流の挙動)。SwiftPM が自分でファイルへ
# 書く XML は同じ実行で全件を持っていたので、判定はそちらから読む。
# `tee` の記録は残す — 人が実行中に読む先で、正本でなくなるだけである。
#
# **release の記録は別のファイルへ書く** (#1089)。同じ置き場へ書くと、debug の test の
# 記録 (下の TEST_RECORD。gpu-ran や、落ちた回の scripts/test-vanished.sh が読む) を release の
# 実行が上書きしうる — `make ci-check && make test-release` は計測のとき普通に起きる並びで、
# そのとき**記録が表す実行が変わる** (ci-check は debug で回るのに、読む記録は release の
# ものになる)。2 つとも要るのは、**release でしか走らない検査がある**
# からである (ShapeTests の `.enabled(if: !isDebugBuild)`)。
#
# **Metal の検証レイヤを有効にして走らせる** (#351)。新しい検査を足さず既存の責務を
# 広げる形にしてあるのは、描画の検査が走る場所がここ 1 つだからである (ADR-0008 決定 5)。
# 有効でも所要時間は変わらない (510 件で 21.5 秒 / 21.7 秒・実測)。
#
# **警告は nslog まで上げる** (#357)。上げないと警告は黙って捨てられ、常駐の通し忘れ
# (#351・#357 と 2 度出た) が 1 件も報告されない。上げても、冗長な setRenderPipelineState
# のような助言 (601 件) は記録に出るだけで走り切り、**residency の違反だけが表明で落ちる**
# — 助言まで落とす assert とは違って、これなら常時のゲートにできる。集合そのものを問う
# 検査 (RenderTargetTests・FramePresenterTests) はそのまま置く。どちらが欠けたかが分かる
#
# **GitHub ホストのランナー (CI が立つ) では有効にしない。** そこの GPU はこの世代の
# コマンド構造に対応しておらず、検証レイヤが「使えるか」の判定 (RenderDevice.isAvailable
# が試す makeMTL4CommandQueue) そのものを表明で落とし、**検査が 1 件も走らないまま止まる**。
# 描画の検査はどのみちそこでは 1 本も走らないので、検証レイヤが意味を持つのは描画が
# 実際に走る機械だけである。専用機の描画ジョブ (.github/workflows/render.yml) は
# `CI=` を渡して、手元と同じく有効にする (ADR-0019 決定 7・#878)
METAL_VALIDATION := $(if $(CI),,MTL_DEBUG_LAYER=1 MTL_DEBUG_LAYER_WARNING_MODE=nslog)

# 記録の綴り。SwiftPM は渡した名前の末尾に検査ライブラリの名前を挟むので、こちらが
# 渡すのは接尾辞の付く前の名前である
TEST_RECORD_BASE := .build/test-results.xml
TEST_RECORD := .build/test-results-swift-testing.xml

# 事象の記録 (JSON Lines)。`Test.cancel` の取り消しを読む元で、xUnit には取り消しが passed と
# 同じ形でしか載らない (#3348)。名前は接尾辞を挟まれずそのまま書かれる。理由 (_comments) と
# ケースの名前 (_testCase) は版 0 にしか無いので、版も渡す
TEST_EVENTS := .build/test-events.jsonl
# release と TSan の段も同じ取り消しを走らせる (DocumentLoadingTests・APIListDownloadTests)。
# TSan は遅く、並列の負荷で前提が崩れやすい。xUnit の記録と同じく段ごとに別のファイルへ書く
# (#1089。同じ置き場へ書くと、段をまたいで前の回の取り消しを読む)
TEST_EVENTS_RELEASE := .build/test-events-release.jsonl
TEST_EVENTS_TSAN := .build/test-events-tsan.jsonl

# release の記録。debug と別のファイルになる名前を渡す (理由は上の「別のファイルへ書く」
# の段)。接尾辞の挟まり方は debug と同じで、SwiftPM が -swift-testing を足す
TEST_RECORD_RELEASE_BASE := .build/test-results-release.xml
TEST_RECORD_RELEASE := .build/test-results-release-swift-testing.xml

# **検査のプロセスが要約を残さずに消えた回は、そう名乗って材料を残す** (#1526)。
# 本体の検査のプロセス (swiftpm-testing-helper) が要約も記録も残さずに消え、出るのが
# 「test で止まった」だけの回が 3 度あった。上の出力に失敗は無く、打ち直すと tee が
# test-log.txt を切り詰め、上の rm -f が記録を消すので、原因 (#1527) を調べる材料が
# 1 つも残らなかった。swift test が非 0 で終わった回に scripts/test-vanished.sh が記録を
# 読み、無い / 読めない / 失敗を 1 件も持たない回だけを名乗って、材料を
# .build/test-vanished/ の下へ残す。**判定に console は使わない** — 上の「正本は console
# ではなく」のとおり要約は緑の回でも落ちるので、「要約が無い」を印にすると緑の回でも
# 名乗る (#1056)。段の終了コードは swift test のものをそのまま返す。
#
# **0 で終わった回も同じ読み手に渡す** (#1688)。0 で終わったのに記録が見出しだけで
# 閉じていない回が 09-25 だけで 5 度あり、ここを素通りして 27 段の最後まで分からな
# かった。0 の回に名乗るのは記録が無い / 読めない (閉じていない) 回だけで、そのときは
# scripts/test-vanished.sh が 1 で終わって段を赤にする。記録が無い回には SwiftPM が
# --xunit-output の綴りを変えた可能性も添える (かつてここに在った test -s の案内)
#
# ビルドと実行を分けるのは、ビルドで止まった回を「消えた」と名乗らないためである。
# どちらも記録が無いまま非 0 で終わるので、記録からは見分けられない。印
# (.build/test-started) は段の始まりで、材料の jetsam の行と報告の「この間にできた」の
# 境目に使う
#
# **検査の実行は、機械全体で共有する GPU の枠を 1 つ取ってから走らせる** (#1898)。同じ
# 機械で複数のセッションが test を同時に回すと、GPU の資源切れで関係の無い suite が数百件
# 単位で赤になったためである。枠の数は MOKUME_GPU_SLOTS (既定 3) で、空くまで待ち、待つ側が
# 期限を持つ (仕組みは scripts/gpu-slot.py の冒頭)。ビルドは枠の外に置く — CPU の段で、
# 待たせる理由が無い
#
# **終わりに、1 本で TEST_SLOW_SECONDS 秒以上かかった検査を長い順に名乗る** (#3194)。検査が
# 1 本ずつ重くなっても誰も気付かず、test 段が 3 週間で約 2 倍になった (#3190)。GitHub の上では
# 同じ一覧を job の要約にも書く。警告だけで段の終了コードは変えない (読み手は常に 0 で終わる)。
# 赤の経路でも名乗る — 記録が残る普通の赤では、重さも読む材料になる。記録が無い・読めない回は、
# 読み手もそう名乗る (黙って「長い検査は無い」と読ませない)。仕組みは scripts/read-test-record.py
#
# **続けて、`Test.cancel` で取り消した検査を名乗る** (#3348)。取り消しは xUnit の上で passed と
# 同じ形になり、端末の出力は 1 ケースの取り消しを出さない。前提が崩れて何も確かめないまま緑に
# なる回を、事象の記録 (`--event-stream-output-path`) から名前・ケース・理由つきで読む。
# `--slow` と同じく警告だけで段の終了コードは変えず、緑でも赤でも呼ぶ。前の回の記録を読まない
# よう、走る前に消す (xUnit の記録と同じ)
TEST_SLOW_SECONDS ?= 5

# **TEST_FILTER を渡すと、それに当たる suite と門の検査 (TEST_GATES) だけを走らせる** (#4334)。
# 既定は空で、全段が走る (CI と専用機は渡さない)。値は swift test --filter の正規表現。例:
#     make test TEST_FILTER='ShapeTests|CanvasTests/Blending'
# TEST_GATES は、本体のどこを触っても赤になりうる検査である。ビルドは絞らない。
# **名前は suite の型名で書く** — 当たらない名前は黙って何も走らせない (ファイルの名前
# CanvasFrameStateTests を挙げていた)。実在は scripts/tests/test_vanished_test.py が見る
TEST_FILTER ?=
TEST_GATES := GateTests NewNameTests ShapeExitTests CanvasTests/FrameState StoppedUpscaleOutletReadersTests SetupValueRangeTests StartupReadsTests
empty :=
space := $(empty) $(empty)
TEST_FILTER_ARGS = $(if $(strip $(TEST_FILTER)),--filter '$(strip $(TEST_FILTER))|$(subst $(space),|,$(TEST_GATES))')

test:
	@mkdir -p .build
	@rm -f $(TEST_RECORD) $(TEST_EVENTS)
	@touch .build/test-started
	set -o pipefail; swift build --build-tests $(BUILD_FLAGS) 2>&1 | tee .build/test-log.txt
	set -o pipefail; env $(METAL_VALIDATION) python3 scripts/gpu-slot.py -- swift test --skip-build $(TEST_FILTER_ARGS) --xunit-output $(TEST_RECORD_BASE) --event-stream-output-path $(TEST_EVENTS) --event-stream-version 0 2>&1 | tee -a .build/test-log.txt \
		|| { code=$$?; bash scripts/test-vanished.sh $$code $(TEST_RECORD) .build/test-log.txt .build/test-started; \
			python3 scripts/read-test-record.py --slow $(TEST_RECORD) $(TEST_SLOW_SECONDS); \
			python3 scripts/read-test-record.py --cancelled $(TEST_EVENTS); exit $$code; }
	@bash scripts/test-vanished.sh 0 $(TEST_RECORD) .build/test-log.txt .build/test-started
	@python3 scripts/read-test-record.py --slow $(TEST_RECORD) $(TEST_SLOW_SECONDS)
	@python3 scripts/read-test-record.py --cancelled $(TEST_EVENTS)

# 描画の検査が実際に走ったかを、test の記録から確かめる (#878)。専用機の描画ジョブ
# (.github/workflows/render.yml) が test の後に走らせる。**ci-check の既定の並びには
# 入れない** — GitHub ホストのランナーでは描画の検査が必ず飛ぶので、そこでは赤になる。
#
# 見張るのは「GPU が見えないまま、描画の検査を全部飛ばして緑になる」ことである。描画の
# 検査は RenderDevice.isAvailable が偽なら飛ぶ作りで (この世代の GPU が無い機械のため)、
# 専用機の GPU が見えなくなっても test 自体は緑で終わる。台帳 (SceneLedgerTests) を
# 代表に選ぶのは、決定 3 の照合そのものがそこにあるからである。記録の読み方は
# scripts/read-test-record.py が持つ (端末の出力は行を落とすので読まない・#1056)。
# 検査は scripts/tests/gpu_ran_test.py
#
# **代表の Suite は GPU_RAN_SUITE で差し替えられる** (#1983)。台帳を外した記録を読むときは、
# 同じく Suite 全体が GPU の有無で飛ぶ ShapeTests を代表にする。既定は台帳のまま。定期の
# release も台帳ごと走らせるようになったので (#1736)、いまは既定で読む
GPU_RAN_SUITE ?= MokumeCoreTests.SceneLedgerTests

gpu-ran:
	@read -r verdict skipped < <(python3 scripts/read-test-record.py $(TEST_RECORD) $(GPU_RAN_SUITE)); \
	case "$$verdict" in \
	  passed) echo "ok: 描画の検査が走った ($(GPU_RAN_SUITE) が通った・飛ばした検査 $$skipped 件)" ;; \
	  skipped) echo "描画の検査が飛ばされている — この機械で GPU (この世代のコマンド構造) が見えていない"; exit 1 ;; \
	  absent) echo "代表の検査 ($(GPU_RAN_SUITE)) が記録に無い ($(TEST_RECORD))"; exit 1 ;; \
	  failed) echo "代表の検査 ($(GPU_RAN_SUITE)) が落ちている"; exit 1 ;; \
	  *) echo "test の記録を読めない ($(TEST_RECORD))"; exit 1 ;; \
	esac

# release でテストを回す — 性能を測るための器 (#761)。**ci-check には入れない** (計測の
# ための入口。#3338 の図形の全探索もここで必ず有効にする)。
#
# `-enable-testing` を渡すのは、SwiftPM が release では testability を有効にしないため
# (`@testable import` が `not compiled for testing` で落ちる)。Metal の検証レイヤは
# 載せない — 計測の器なので、検証レイヤの費用で時間を歪ませない
#
# GPU の枠は test と同じく取る (#1898)。計測が他のセッションの検査と重なると、数字も歪む
#
# **記録は残す** (#1089)。release でしか走らない検査が落ちたとき、端末の出力からは名前を
# 取り逃す — 落ちる集合が実行ごとに別物だからである (上の「正本は console ではなく」の段)。
# `tee` は、検査のプロセスが落ちた回に、落ちた場所を read-crash-report.py が探すために付ける (#4411)
#
# **ホストの release-check だけは、検査のターゲットの WMO を外して組む** (環境変数
# MOKUME_TESTS_WITHOUT_WMO=1・#3750)。手元と専用機の定期は既定 (WMO) のまま。理由と既定にしない
# 理由は Package.swift の mokumeTests
#
# **TEST_RELEASE_ARGS は swift test へそのまま渡す追加の引数** (既定は空)。素で打ったときの
# 動作は変えない。範囲を絞る口で、手元で台帳だけを回すときなどに使う
TEST_RELEASE_ARGS ?=
TEST_LOG_RELEASE := .build/test-log-release.txt

test-release: ## release でテストを回す (性能の計測用。ci-check には含まれない)
	@mkdir -p .build
	@rm -f $(TEST_RECORD_RELEASE) $(TEST_EVENTS_RELEASE) .build/geometry-release.md
	@touch .build/test-started
	set -o pipefail; env MOKUME_GEOMETRY_EXPLORATION=1 python3 scripts/gpu-slot.py -- swift test -c release -Xswiftc -enable-testing $(TEST_RELEASE_ARGS) --xunit-output $(TEST_RECORD_RELEASE_BASE) --event-stream-output-path $(TEST_EVENTS_RELEASE) --event-stream-version 0 2>&1 | tee $(TEST_LOG_RELEASE) \
		|| { code=$$?; python3 scripts/read-crash-report.py $(TEST_LOG_RELEASE) .build/test-started; \
			python3 scripts/read-test-record.py --cancelled $(TEST_EVENTS_RELEASE); exit $$code; }
	@python3 scripts/read-test-record.py --cancelled $(TEST_EVENTS_RELEASE)
	@test -s $(TEST_RECORD_RELEASE) || { \
		echo "記録が出来ていない ($(TEST_RECORD_RELEASE))。SwiftPM が --xunit-output の"; \
		echo "綴りを変えた可能性がある — debug 側の TEST_RECORD と併せて直す"; \
		exit 1; }

# filter を渡す手元の診断だけは全探索の集合照合を外す。日次/版の入口は引数を渡さない。
ifeq ($(strip $(TEST_RELEASE_ARGS)),)
	python3 scripts/check-geometry-record.py $(TEST_RECORD_RELEASE) --configuration release --summary .build/geometry-release.md
endif

# #3338: 毎回から移した図形の全探索を、同じ debug 構成で見る。対象外のGPUは要らない。
# release.yml は同じSHAのこの段とtest-releaseが両方成功したときだけ版を出す。
# 終了コードだけでは全skipでも緑になるので、最後に全対象のXMLを照合する。
GEOMETRY_SUITES := CoordinateMagnitudeHolesTests|NonzeroSplitTests|RotatedTouchingHolesTests
GEOMETRY_RECORD := .build/test-results-geometry-swift-testing.xml

test-geometry-exploration: ## 日次に回す図形の全探索 (debug、固定回帰も含む)
	@mkdir -p .build
	@rm -f $(GEOMETRY_RECORD) .build/geometry-debug.md
	@touch .build/test-started
	set -o pipefail; swift build --build-tests $(BUILD_FLAGS) 2>&1 | tee .build/test-log-geometry.txt
	set -o pipefail; env MOKUME_GEOMETRY_EXPLORATION=1 python3 scripts/gpu-slot.py -- swift test --skip-build --filter '$(GEOMETRY_SUITES)' --xunit-output .build/test-results-geometry.xml 2>&1 | tee -a .build/test-log-geometry.txt \
		|| { code=$$?; python3 scripts/read-crash-report.py .build/test-log-geometry.txt .build/test-started; exit $$code; }
	python3 scripts/check-geometry-record.py $(GEOMETRY_RECORD) --configuration debug --summary .build/geometry-debug.md

# 専用機で定期に走らせる release の検査 (ADR-0019 決定 7 の段階 D・#1983)。**定期の release の
# 範囲の正本はここ 1 箇所**で、workflow (.github/workflows/render.yml)・起票の本文
# (scripts/report-scheduled-render.sh)・手元の再現がみなこの的を指す。
#
# release も台帳 (SceneLedgerTests) ごと走らせる。release でも debug と同じ台帳に合う
# (ADR-0025 決定 7・#1736)。#1736 が決着するまでは台帳だけを外していた。
#
# 「GPU が見えないので全部飛ばした」まま緑になるのは gpu-ran が止める。代表は debug と同じ台帳
test-release-scheduled: ## 定期の release の検査 (専用機の schedule が走らせる)
	$(MAKE) test-release
	$(MAKE) gpu-ran TEST_RECORD=$(TEST_RECORD_RELEASE)

# ThreadSanitizer で組んだ検査を回す (#3220)。**定期の TSan の範囲の正本はここ 1 箇所**で、
# workflow (.github/workflows/host-scheduled.yml)・起票の本文 (scripts/report-tsan.sh)・手元の
# 再現がみなこの的を指す。**ci-check には入れない** — 組み直しと TSan の遅さで所要が数倍に
# なるので、ホストの macOS の定期の job だけで回す。塞ぐ実害は #2916 (SampleRing のデータ競合。
# 値の整合しか見ない検査は緑のまま通した)。
#
# **見るのは CPU の suite である。** GitHub ホストでは RenderDevice.isAvailable が偽で描画の
# 検査は飛ぶ — Metal の内部で TSan が誤報する懸念 (#1772) をそこで避けている。**手元で素で
# 打つと描画の検査も TSan の下で走る**ので、絞るなら TEST_TSAN_ARGS (swift test へそのまま渡す。
# 例: `--filter SampleRingTests`) を使う。
#
# **置き場を .build/tsan に分ける。** sanitizer の有無で成果物が別物になるので、普段の .build を
# 共有すると、手元で打つたびに次の make test が全部を組み直す。記録・端末出力の綴りも
# debug / release と分ける (#1089 と同じ理由)。
#
# 「どれかのモジュールが組めず・走らず、残りだけで緑」を止めるため、CPU のモジュールごとに
# 代表の Suite が passed であることを記録から確かめる (gpu-ran と同じ読み手)。モジュールを
# 足したら TSAN_SUITES にも代表を足す
TSAN_SCRATCH := $(CURDIR)/.build/tsan
TEST_RECORD_TSAN_BASE := .build/test-results-tsan.xml
TEST_RECORD_TSAN := .build/test-results-tsan-swift-testing.xml
TEST_LOG_TSAN := .build/test-log-tsan.txt
TSAN_SUITES := MokumeCoreTests.JSONReadingTests MokumeCLITests.ArgumentsTests \
	MokumeAudioTests.SampleRingTests MokumeNetworkTests.OSCCodecTests
TEST_TSAN_ARGS ?=

# **TSan の下では成り立たない検査を、理由つきで外す** (#3220 の実測)。外したものは debug の
# make test (ci-check) で今までどおり走るので、失うのは「TSan の下で」の分だけである。
#
#   exit test (`#expect(processExitsWith:)`) … 子のプロセスは TSan の runtime を起動の時点で
#       受け継がず、`Interceptors are not working` で中身を 1 行も走らせずに SIGABRT で止まる。
#       `.success` を期待する検査は赤になり、**`.failure` を期待する検査は中身が走らないまま
#       緑になる** (偽りの緑)。DYLD_INSERT_LIBRARIES を渡しても子へは届かなかった。
#       exit test を足したらここにも足す — 漏れは scripts/tests/host_scheduled_workflow_test.py が止める
#   自分へ非同期の合図を送り、子が止まるのを期限つきで待つ検査 … 受け口が errno を戻さない報告
#       (signal handler spoils errno) は本物の欠陥で、#3234 で直した。それでも子が期限内に消えない:
#       TSan は合図の受け口を、受けた糸の次の intercept 呼び出しまで遅らせる。受けた主糸は
#       ExitWait.wait() (DispatchSemaphore) で止まったままなので、受け口は子が安全網で落とされた後に
#       走り、そこで撃つ kill は ESRCH になる (#3234 の実測)。errno とは別の原因で、TSan の下では戻せない
#   確保を数える検査 (ThreadAllocations) … TSan の確保器が malloc を横取りし、libmalloc の確保の口
#       (malloc_logger) を通らないので数えられない (#4291)。数える口は TSan の下で nil を返し、ここへの
#       足し忘れは「確保を数える口が無い」で赤になる。ThreadAllocations を使う検査を足したらここにも足す
#
# 綴りは swift test --skip の正規表現で、`<Suite>/<関数>` に当てる
TSAN_SKIP := SecondRunTests/ \
	FrameRingWriteGateTests/anUnguardedWriteStopsInsideTheTests \
	NonisolatedValueFunctionsTests/realMouthsSayOncePerMouthAcrossThreads \
	WarningDigestTests/standardErrorStillGetsOneLine \
	RunCommandTests/aStopSignalTakesTheSketchDownToo \
	RenderCommandTests/aSigintToTheToolStopsTheChild \
	ScratchOwnerTests/theSharedOwnerCleansUpWhenTheProcessEnds \
	SketchPresencePolicyTests/ \
	MIDIControllersTests/settingAndSendingDoesNotAllocate \
	MIDIControllersTests/receivingControlChangesDoesNotAllocate \
	MIDIReceivingTests/receivingPacketsDoesNotAllocate \
	StandardInputEventsTests/readingAnIdlePipeDoesNotAllocate \
	SerialTests/drainingDoesNotAllocate

test-tsan: ## ThreadSanitizer で組んだ検査を回す (ホストの定期の job が走らせる。ci-check には含まれない)
	@mkdir -p .build
	@rm -f $(TEST_RECORD_TSAN) $(TEST_EVENTS_TSAN)
	@touch .build/test-started
	set -o pipefail; swift build --build-tests --sanitize=thread --scratch-path $(TSAN_SCRATCH) 2>&1 | tee $(TEST_LOG_TSAN)
	set -o pipefail; env MOKUME_GEOMETRY_EXPLORATION=1 python3 scripts/gpu-slot.py -- swift test --skip-build --sanitize=thread --scratch-path $(TSAN_SCRATCH) \
		$(foreach t,$(TSAN_SKIP),--skip '$(t)') $(TEST_TSAN_ARGS) --xunit-output $(TEST_RECORD_TSAN_BASE) --event-stream-output-path $(TEST_EVENTS_TSAN) --event-stream-version 0 2>&1 | tee -a $(TEST_LOG_TSAN) \
		|| { code=$$?; python3 scripts/read-crash-report.py $(TEST_LOG_TSAN) .build/test-started; \
			python3 scripts/read-test-record.py --slow $(TEST_RECORD_TSAN) $(TEST_SLOW_SECONDS); \
			python3 scripts/read-test-record.py --cancelled $(TEST_EVENTS_TSAN); exit $$code; }
	@python3 scripts/read-test-record.py --slow $(TEST_RECORD_TSAN) $(TEST_SLOW_SECONDS)
	@python3 scripts/read-test-record.py --cancelled $(TEST_EVENTS_TSAN)
	@if [ -z "$(TEST_TSAN_ARGS)" ]; then for suite in $(TSAN_SUITES); do \
		read -r verdict skipped < <(python3 scripts/read-test-record.py $(TEST_RECORD_TSAN) $$suite); \
		[ "$$verdict" = passed ] || { echo "代表の検査 ($$suite) が $$verdict — そのモジュールが TSan の下で走っていない ($(TEST_RECORD_TSAN))"; exit 1; }; \
		echo "ok: $$suite が TSan の下で通った"; \
	done; fi

# 外のパッケージ mokume-syphon の main を、この木に向けて組み、GPU の検査まで走らせる (#1973)。
# 本体の変更が mokume-syphon の振る舞いを壊したかは、API の一覧の差分には出ない
# (mokume-metal/mokume-syphon#26)。**ci-check には入れない** — 外のリポジトリの検査が
# 不安定でも本体の PR を止めないため。CI では render.yml の render-pr が、PR の木と base の木を
# 比べる口 (scripts/syphon-check-pr.sh) から呼ぶ。終了コードの読み方は scripts/syphon-check.sh
syphon-check: ## mokume-syphon の main をこの木に向けて組み、検査する (ci-check の外)
	bash scripts/syphon-check.sh . .build/syphon-check/local

# 描画に触れる PR に絵が載っているかを見る (#306)。**絵が正しいことは見ない** —
# 用意されていることだけを見る。判定には PR が要るので、まだ PR が無いブランチでは
# origin/main との差が描画に触れるかを案内して 0 で抜ける (#2153)。触れるなら、絵を本文に
# 載せて (絵が変わらないなら no-visual-change を付けて) PR を作る。判定は PR を出した後の実行から効く
drawing-evidence:
	bash scripts/check-drawing-evidence.sh

# 説明文の中の例が、実際にコンパイルできるかを見る (#479)。腐った例は説明が無いより
# 悪い — 読者はそれを写して、通らない理由を自分の側に探す。
#
# **組み直さない。** build が作った成果物へ直接当てるので、パッケージを 2 つ目に作って
# CI の時間を倍にしなくて済む。その代わり build の後でなければ走らない (的が依存を持つ)。
#
# **撮る側 (example-shots) とは見ているものが違う。** あちらは囲みが付いた例を撮って
# 書き戻す仕組みで、GPU と鍵が要るので手元でしか走らない。こちらは囲みの有無によらず
# 全部の例を組み立てる。包み方だけは scripts/example_wrapping.py に 1 つ置いて共有する
# — 別々に包むと、撮れる例と組める例が食い違う (ADR-0001 原則 9)
#
# **撮る側が書く包み (例を走らせる入口と例の一覧) も、ここで型検査する** (#4323)。生成コードなので
# 公開 API が動くと組めなくなるが、実際に組んで走らせるのは GPU の要る口だけである
examples: build ## 説明文の中の例と、例の絵を撮る包みが組めるかを見る
	python3 scripts/check-examples.py

# 入口が面として成立しているかを見る (#482)。**組み立ての的は無い** — 手で書く層は
# make reference が Documentation/site/. ごと被せるので、ここは中身だけを見る
entry-check:
	python3 scripts/check-entry.py Documentation/site --catalog "$(REFERENCE_CATALOG)"

# シェーダの原文はビルドに含まれない (SwiftPM は .metal を運ぶだけ) ので、誤りは
# 実行するまで分からない。描画を要する検査は実行環境の制約で CI では走らない (#180)
# ため、ここで組み立てて落とす
shaders:
	bash scripts/check-shaders.sh

# つまみの宣言の書き間違い (名前の重なり・型の書き忘れ) は「ビルドで止まる」約束
# なので、止まることは実行しては確かめられない (ADR-0030 決定 5)。組み上げ済みの
# モジュールに対して型検査を通し、通るものと止まるものを見る。**テストの中で
# package を組み直さない** — 時間の上限を持つ他の検査と CPU を奪い合う。
#
# **組み上げ済みを prerequisite で要求する** (examples と同じ形・#784)。スクリプト側の
# 実行時チェックは残す — あちらは単体で打った人へ「次にすること」を言う案内である
params: build
	bash scripts/check-param-declarations.sh

# 公開 API の面。**一覧はリポジトリへ置かない** — 置くと「それが古くないことを守る
# 検査」が要るようになり、以後すべての変更がその検査に引っかかる (ADR-0001 原則 8)。
# 要るときに組み立てれば、そのクラスの検査ごと不要になる。
#
# **組み直さない。** build が出したシンボルグラフをそのまま読む (examples と同じ形)。
# 材料の出どころと、置き場を 1 本にした理由は SYMBOL_GRAPHS の宣言にある
# 公開 API を見るモジュール。**利用者が import する入口から届く自前のモジュールを全部並べる** —
# アンブレラ (mokume) が再エクスポートするもの (ADR-0042 決定 3) と、読み手ごとの入口 (ADR-0048
# 決定 1: MokumeUI・MokumeHost)。並べ漏れたモジュールの公開シンボルは、検査にも一覧にも出ないまま
# 黙って抜ける — API リファレンスの REFERENCE_MODULES と同じ並びに保つ
API_MODULES := MokumeCore MokumeCamera MokumeAudio MokumeNetwork MokumeGamepad MokumeMIDI MokumeGame MokumeVision MokumeMac MokumeUI MokumeHost

api: build ## 公開 API が名前と面の規範 (ADR-0020) に沿っているかを検査する
	python3 scripts/api-surface.py check --graphs $(SYMBOL_GRAPHS) $(foreach m,$(API_MODULES),--module $(m))

# 道具が話す言葉は英語 (ADR-0038 決定 1)。Sources/ の Swift でコメントの外に日本語が無いかを見る。
# 組み上げは要らない — 字句だけを読む (#1160)
tool-language: ## Sources/ の Swift でコメントの外に日本語を置いていないかを検査する
	python3 scripts/check-tool-language.py

# `isolated deinit` が隔離を明示した型の中にあるかを見る (#1083)。明示が無いと
# `make test-release` がコンパイルできなくなるのに、debug も `swift build -c release`
# (製品) も通る — **足した本人には壊れて見えない**形で 2 度起きた (#761 → #1021)。
#
# **段 1 を採っている** (ADR-0008 決定 5)。本物の判定はコンパイラで、release のテストビルドは
# release.yml の release-check が版を出す前に回している (段 2・#1096・#2662)。merge の前に
# 止めるのはここだけである。ここが引き受けるのは
# **赤が理由の正典まで案内すること**である — 再発の経路は「散文で書いた作法が読まれなかった」
# 1 本なので、コンパイラの診断 (正典を指さない) では 3 度目を止められない。
#
# 組み上げは要らない — 字句だけを読む (tool-language と同じ形)
isolated-deinit: ## Sources/ の isolated deinit が隔離を明示した型の中にあるかを検査する
	python3 scripts/check-isolated-deinit.py

# 本体の超越関数を `RuntimeMath` を通さずに直に呼んでいないかを見る (#2751)。最適化 (`-O`) が
# 同じ角度の `sin` / `cos` の対を畳み、定数を渡した呼び出しを組むときに計算して、release でだけ
# 値が 1 ULP 動き、絵が数画素ずれた (#1736・ADR-0025 決定 7)。規律が `RuntimeMath.swift` の冒頭と
# ADR の散文にしか無く、debug の検査は緑のまま、release の台帳は専用機の定期でしか回らない。
#
# **段 1 を採っている** (ADR-0008 決定 5) — 木の字句だけを読む、isolated-deinit と同じ形。
# 対象は Sources/MokumeCore と Sources/MokumeAudio で、組み上げは要らない
runtime-math: ## 本体の超越関数が RuntimeMath を通さずに直に呼ばれていないかを検査する
	python3 scripts/check-runtime-math.py

# 作る口が公開の `attach` の返す `false` を捨てていないかを見る (#2794)。外で呼ばれると黙って
# 足されていない入り口を返し、警告も利用者が呼んでいない `attach()` を名乗る。#2740 で直した翌日に、
# シリアル (#2297)・ゲームパッド (#2295) が古い形を写して merge され、口を手で並べた外での検査は赤くならなかった。
# 作る口は、確かめて足すまでを 1 回で行う `package` の道具 (`Sketch+Seams.swift` の `attached` など) を通る。
#
# **段 1 を採っている** (ADR-0008 決定 5) — 木の字句だけを読む、runtime-math と同じ形
# (「既存の責務を広げる」)。対象は Sources/ の Swift すべてで (置き場の名前の一覧を持たない)、受け手の綴りを読まず
# `calledAs:` を持たない `attach` の呼び出し・参照を赤にする。組み上げは要らない
attach-result: ## 道具を通さない attach の呼び出し・参照 (返す false を捨てる素の口) が無いかを検査する
	python3 scripts/check-attach-result.py

# 索引 (OUT=。宣言と型の説明の 1 行目) と、口ごとの詳細 (DETAILS=。説明の全文・JSON) の 2 つを出す。
# どちらも同じシンボルグラフから組む (ADR-0027 決定 1 の改訂 (2026-10-31)・#3583)。DETAILS= を省くと詳細は組まない
api-list: build ## 公開 API の一覧と口ごとの詳細を組み立てる (OUT=path DETAILS=path VERSION=v0.0.0)
	python3 scripts/api-surface.py list --graphs $(SYMBOL_GRAPHS) $(foreach m,$(API_MODULES),--module $(m)) \
		--version "$(or $(VERSION),(開発版))" $(if $(OUT),--output "$(OUT)",) $(if $(DETAILS),--details "$(DETAILS)",)

# API リファレンス (人が読む API の説明ページ)。**説明文 (`///`) が唯一の入力**で、リファレンスはその生成物
# (ADR-0027 決定 1)。リポジトリには置かず、公開のワークフローがここを呼んで配る。
#
# **`reference-shots` とは別物** — あちらは参照スケッチ (Sketches/) が描く絵で、
# こちらは説明文から組み立てる読む面である。
#
# **面に出すモジュールは名指しする。** 渡した置き場にあるシンボルグラフのモジュールは
# 区別されず全部ページになるので、選り分けないと product に含まれない開発用の実行
# ターゲット (reference-sketches・frame-rate-probe) まで公開される。一覧の側
# (api-surface.py の --module) と同じ名指しをここでも要求する (ADR-0027 決定 1)。
#
# **面が名乗る名前も名指しする** (#561)。面の URL とページのモジュール表示はシンボル
# グラフの module.name が決めるので、何もしなければそこに入るのはターゲット名 —
# ADR-0016 の層の割り方の産物であって、面の名前として選んだものではない。名前を
# 差し替える理由と、アンブレラのグラフをそのまま渡せない実測は scripts/reference-graphs.py
# の冒頭にある。
#
# **手で書く層は Documentation/site/ を丸ごと被せる** (ADR-0027 決定 3)。どちら側でも
# 選り分けをしないので、公開へ写す資産の列挙が現れない — 列挙は漏れ、漏れたときの症状は
# 「そのファイルだけが公開されない」でビルドは緑のままである。
#
# **警告は落とす** (#479)。docc の警告はほぼ全部が「読者が踏むリンク切れ」で、変換は
# 成功したまま面に出る。カタログの `.md` の題より前に何かを置いて**ページの説明と
# Topics が丸ごと落ちた**ときも、出るのは警告 1 本だけだった (#478 で踏んだ)。
# 新しい検査を足さずに道具の口で済ませている (ADR-0008 決定 5 段 2)。
#
# 組み立ての後に、置いたものが本当に出ているかを自分で確かめる — この道具のいちばん
# 多い壊れ方は「変換は成功し、警告も出ず、出力にだけ存在しない」である。
REFERENCE_CATALOG := Documentation/mokume.docc
REFERENCE_MODULES := $(API_MODULES)
# 面が名乗る名前。**ターゲット名ではなく、利用者が import する名前で名乗る**
REFERENCE_SURFACE := mokume
REFERENCE_GRAPHS := .build/reference-graphs
REFERENCE_OUT := .build/reference
# 面から外す型。**面の相手はスケッチを書く人 1 種類**で、道具・エージェント・実行の
# 土台だけが触るものは人が名指しして外す (ADR-0027 決定 5 が 1 本ずつ理由を持つ)。
# 実行の土台の生の部品は package に下げたのでシンボルグラフに出ず、ここでの名指しは要らない
# (ADR-0048 決定 3・#3871)。残る ParamBox は @Param の展開先で、利用者のモジュールから届く
# 必要があるので public のまま面からだけ外す。InputEvent は道具の入口
# MokumeHost の口 (HeadlessRun.send) の署名に出るので、差込口と同じく面に残す (ADR-0048 決定 3 の改訂・#3870)
REFERENCE_OMIT := \
	ParamBox

reference: build ## API リファレンスを組み立てる (OUT= 置き場 / BASE= 公開時の基準パス)
	rm -rf "$(REFERENCE_GRAPHS)" "$(or $(OUT),$(REFERENCE_OUT))"
	mkdir -p "$$(dirname "$(or $(OUT),$(REFERENCE_OUT))")"
	python3 scripts/reference-graphs.py \
		--graphs "$(SYMBOL_GRAPHS)" --out "$(REFERENCE_GRAPHS)" \
		--surface "$(REFERENCE_SURFACE)" --module $(REFERENCE_MODULES) \
		--omit $(REFERENCE_OMIT)
	xcrun docc convert "$(REFERENCE_CATALOG)" \
		--additional-symbol-graph-dir "$(REFERENCE_GRAPHS)" \
		--fallback-bundle-identifier org.mokume.reference \
		--transform-for-static-hosting \
		--warnings-as-errors \
		$(if $(BASE),--hosting-base-path "$(BASE)",) \
		--output-path "$(or $(OUT),$(REFERENCE_OUT))"
	cp -R Documentation/site/. "$(or $(OUT),$(REFERENCE_OUT))/"
	python3 scripts/check-published-reference.py \
		"$(or $(OUT),$(REFERENCE_OUT))" --catalog "$(REFERENCE_CATALOG)"

# 道具の配布物。**リリースタグを起点に配る** (ADR-0001 原則 6)。ここで束ねたものを
# リリースのワークフローが Release の資産として上げる — CI にステップを足さず、
# 束ね方の実体は Makefile に置く (api-list と同じ形)。
#
# **実行ファイルと、道具立てが作った資源の束を全部**入れる。束は実行ファイルの**隣から**
# 探されるので (Bundle.module)、1 つでも欠けるとその資源を読む経路だけが配った先で落ちる。
#
# **名前を直書きしない。** ここが mokume_MokumeCLI.bundle だけを挙げていたために、
# MokumeCore の束が v0.5.0 から 3 版にわたって欠け、v0.6.0 でウィンドウの所有が道具側へ移った
# 途端に watch が起動できなくなった (#1054)。入れるものの正典は Package.swift の宣言で、
# 道具立てはそこから束を作る — その成果物をそのまま全部入れれば、資源が増えても
# ここを touch せずに追随する (ADR-0029 決定 4)。
#
# **欠落は、配る前に分かる形にする** (同決定)。束ねた後に資産の中身と突き合わせ、作られた
# 束が 1 つでも入っていなければ赤で止まる。束ねる手と確かめる手は同じ 1 つの列挙を読む。
#
# **実行ファイルは mokume という名前で入れる。** product 名が mokume-cli なのは
# SwiftPM の制約 (ライブラリと同名の product を置けない) で、利用者が打つ名前とは別。
# 案内文は起動された名前から出るので、改名しても印字された行はそのまま打てる。
#
# COPYFILE_DISABLE を立てるのは、macOS の tar が拡張属性を ._ から始まる別ファイルに
# して同梱するため。展開した人の bin に見慣れない物を置かない
CLI_STAGE := .build/dist/stage
CLI_ASSET := .build/dist/mokume-macos-arm64.tar.gz

# 道具に同梱する作例の束 (#2436)。**説明文 (`///`) の中の例から作る生成物** で、コミットしない。
# `mokume examples` と `mokume new --from` が読む。束は道具の資源 (`mokume_MokumeCLI.bundle`) に
# 入るので、**組む前に作る** — 配布物 (cli-dist) は先にこれを呼ぶ。手元の `swift build` で試すときは
# これを打ってから組む (束が無い組み立ては、束が無いと名乗る)。選ぶ規則と形は
# scripts/bundle-examples.py の冒頭。組めることは MokumeCLITests が、全部の例を `--from` で作って見る
cli-examples: ## 道具に同梱する作例の束を作る (Sources/MokumeCLI/Examples)
	python3 scripts/bundle-examples.py

# **版と SHA を渡したときだけ** (RELEASE_VERSION=v0.29.0 RELEASE_SHA=<commit>)、実行ファイルの隣に
# 1 行の `mokume.release` を置いて tarball に入れる (#2887)。道具は ToolVersion がそれを読んで
# `<版> (release <短い SHA>)` と名乗る。渡さない手元の組み立ては、今までどおり local build と
# 名乗る。stage は追跡外 (.build の下) なので、リポジトリのファイルは版ごとに変わらない
cli-dist: cli-examples ## 道具の配布物を束ねる (OUT=path で置き場を指定。版は RELEASE_VERSION・RELEASE_SHA)
	swift build -c release --product mokume-cli
	rm -rf "$(CLI_STAGE)"
	mkdir -p "$(CLI_STAGE)" "$(dir $(CLI_ASSET))"
	cp .build/release/mokume-cli "$(CLI_STAGE)/mokume"
	@set -eu; \
	bundles="$$(cd .build/release && ls -d *.bundle 2>/dev/null || true)"; \
	if [ -z "$$bundles" ]; then \
		echo "道具立てが資源の束を 1 つも作っていない (.build/release に *.bundle が無い)" >&2; \
		exit 1; \
	fi; \
	for bundle in $$bundles; do cp -R ".build/release/$$bundle" "$(CLI_STAGE)/"; done; \
	meta=""; \
	if [ -n "$(RELEASE_VERSION)$(RELEASE_SHA)" ]; then \
		{ printf '%s\n' "$(RELEASE_VERSION)" | grep -Eq '^v?[0-9][0-9A-Za-z.+_-]*$$' && \
		printf '%s\n' "$(RELEASE_SHA)" | grep -Eq '^[0-9a-fA-F]{7,40}$$'; } || { \
			echo "RELEASE_VERSION (例 v0.29.0) と RELEASE_SHA (16 進 7〜40 文字) は両方を正しい形で渡す" >&2; exit 1; }; \
		echo "$(RELEASE_VERSION) $(RELEASE_SHA)" > "$(CLI_STAGE)/mokume.release"; \
		meta="mokume.release"; \
	fi; \
	asset="$(or $(OUT),$(CLI_ASSET))"; \
	COPYFILE_DISABLE=1 tar -czf "$$asset" -C "$(CLI_STAGE)" mokume $$meta $$bundles; \
	listed="$$(tar tzf "$$asset")"; \
	if [ -n "$$meta" ]; then \
		printf '%s\n' "$$listed" | grep -qx "mokume.release" || { \
			echo "版の 1 行ファイル (mokume.release) が資産に入っていない: $$asset" >&2; exit 1; }; \
	fi; \
	for bundle in $$bundles; do \
		printf '%s\n' "$$listed" | grep -q "^$$bundle/" || { \
			echo "束ねたはずの $$bundle が資産に入っていない: $$asset" >&2; exit 1; }; \
	done; \
	printf '%s\n' "$$listed" | grep -q "^mokume_MokumeCLI.bundle/.*Examples/index.tsv$$" || { \
		echo "作例の束 (Examples/index.tsv) が資産に入っていない: $$asset" >&2; exit 1; }; \
	echo "束ねた: $$asset"; \
	echo "入れた束: $$(echo $$bundles | tr '\n' ' ')"

# 説明文の中の例の絵。**人が貼るのではなく、コードから機械が撮って書き戻す**
# (ADR-0027 決定 2)。`///` の中の ```swift の塊に囲み (<!-- shot: … -->) を付けると
# 対象になり、囲みの中だけが機械の領域になる。
#
# **`reference-shots` とは別物** — あちらは参照スケッチ (Sketches/) が描く絵、
# こちらは説明文の中の例の絵である。
#
# **撮るのは手元だけ。** GPU と外部サービスの鍵が要るので CI では走らない
# (描画の検査が CI で 1 本も走らないのと同じ理由・ADR-0019 決定 7)。CI が見るのは
# 下の -check で、こちらはソースを読むだけなので GPU も鍵も要らない。
#
# 撮った直後に、動く絵 (frames=N) が止まっていないかを測る。全部の隣り合う枚の差が
# 下限を下回る絵があれば、名指しして上げも書き戻しもせずに止まる (#2117。下限と根拠・
# 黙らせ方 still=<理由> は scripts/example-shots.py の冒頭)
example-shots: ## 説明文の中の例を撮って書き戻す (OUT= 置き場)
	python3 scripts/example-shots.py --capture \
		--token-command "$${MOKUME_GYAZO_TOKEN_CMD:?Gyazo のトークンを標準出力に出すコマンドを渡す}" \
		$(if $(OUT),--render "$(OUT)",)

# 囲みの形・一文の説明・**例を書き換えたのに撮り直していないもの**を見る。
# 指紋が見ていない範囲 (実装の変更) は合否に混ぜず要約で言う。
# あわせて、`Sketch` の公開メンバが例か撮れない宣言を持つか見る (#2116)。書き方は
# scripts/example-shots.py の冒頭 (Gyazo の鍵が無ければ「後で撮る」の印で通る)
example-shots-check:
	python3 scripts/example-shots.py

# 参照スケッチの絵。**リポジトリには置かない** — 撮った絵は Gyazo へ上げて URL で
# 参照する。同じフレーム番号を描くので、撮り直せば同じ絵になる
reference-shots: ## 参照スケッチの絵を書き出す (OUT= で置き場を指定)
	swift run reference-sketches --render "$(or $(OUT),shots)"

# ワイヤフォーマットの正典は Schemas/ の JSON Schema で、実装が従う側になる
# (ADR-0018 決定 4)。代表例をスキーマで検証し、正典と例がずれたら落とす
schemas:
	bash scripts/check-schemas.sh
