#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 専用機の self-hosted runner で、ジョブの始まりに作業ディレクトリを空にする (#878)。
#
# runner はリポジトリ単位で 1 度だけ登録した常駐のもので、ジョブの間でファイルシステムが
# 残る (ADR-0019 決定 7)。前のジョブが作業ディレクトリに残したもの (ビルドの成果物・
# 追跡外のファイル) の上で次のジョブが走ると、merge_group の結論 (必須チェック) が
# 前のジョブに左右されうる。**ビルドの成果物は持ち越さない** (メンテナの判断・
# 2026-09-28)。
#
# actions/checkout の clean も作業ツリーを掃除するが、あちらは checkout が成功した後の
# 話で、掃除するものも git の見える範囲に限る。ここはジョブの最初に、中身を問わず空にする。
#
# ## 専用機への置き方
#
# runner は PR の木ではなく、専用機に写したこのファイルを実行する。**リポジトリの版を
# 直したら、専用機の写しも置き直す。**
#
# docs/render-runners.md の「ジョブ開始時の掃除を設定する」に従い、runner ごとに配置して
# .env の ACTIONS_RUNNER_HOOK_JOB_STARTED をその写しの絶対パスにする。再起動は対象の
# runner のディレクトリで ./svc.sh stop → ./svc.sh start とし、複数の plist を glob で選ばない。
#
# ## 使い方
#
#   bash scripts/runner-job-started.sh     (runner が GITHUB_WORKSPACE を渡して呼ぶ)
#
# **消している最中に前の job の書き手が中へ書くと、`rm -rf` は「Directory not empty」で落ちる**
# (#3616。merge queue が走っている job を取り消した直後に、次の job の掃除が走った)。落ちて
# 終えると PR と関係なく render が赤になり、queue から外れるので、期限 (既定 60 秒) までは
# 間隔をあけて打ち直す。期限は打ち直しの間に眠る秒の合計で数える (1 周にかかる時間は含めない)。
# 1 周が遅いと眠りの合計だけでは終わりが延び続けるので、壁時計の天井 (既定 300 秒) も持つ。
# 天井は 1 回以上打ち直した後でだけ見る (1 周目が天井より長くても、必ず 1 回は打ち直す)。
# 期限まで眠っても・天井を越えても空にならない、または空にした後も作業場所の下を
# 開いている・作業ディレクトリに置いているプロセスが残るなら、その PID・ppid・経過・コマンドを
# 名乗って赤で終える。**何も止めない** (止めるのは人。#3095 の `orphan-load` と同じ)。
# **書き手が居ないと言うのは、lsof が働いたと確かめた回だけ** (#4381)。lsof が落ちた回は打ち直し、
# 期限まで続けば「確かめられない」と名乗って赤で終える。
# 期限・間隔・天井は JOB_STARTED_DEADLINE_SEC・JOB_STARTED_RETRY_SEC・JOB_STARTED_CEILING_SEC で
# 変えられる (検査のため)。
#
# **消すのは runner の作業場所の中だけ。** GITHUB_WORKSPACE が空か、`_work/<名前>/<名前>`
# の形でなければ何も消さずに赤で終える — 渡し間違いでホームを消さないため。
# テストは scripts/tests/runner_job_started_test.py。
set -euo pipefail

ws="${GITHUB_WORKSPACE:-}"
case "$ws" in
  */_work/*/*) ;;
  *)
    echo "runner-job-started: 作業ディレクトリが runner の作業場所の形でないので、何も消さない: '${ws}'" >&2
    exit 1
    ;;
esac

if [ ! -d "$ws" ]; then
  echo "runner-job-started: 作業ディレクトリはまだ無い (初回のジョブ): $ws"
  exit 0
fi

deadline=${JOB_STARTED_DEADLINE_SEC:-60}
interval=${JOB_STARTED_RETRY_SEC:-2}
ceiling=${JOB_STARTED_CEILING_SEC:-300}
# 期限は打ち直しの間に眠る秒の合計で数え、1 周 (rm・find・lsof) にかかる時間を含めない。壁時計で
# 数えると、1 周目が期限より長くかかっただけで 1 度も眠らずに打ち直し 0 回の赤になる (#3798・#4205)。
# 眠りの合計が期限に届く回数 ceil(期限 / 間隔) まで打ち直す。bash 3.2 は小数を扱えないので awk で求める。
# 数の形は sleep が受ける 10 進 (`5`・`0.5`・`.5`・`5.`) に限る (指数・空白は弾く)
if ! max_retries=$(awk -v d="$deadline" -v i="$interval" 'BEGIN {
  num = "^([0-9]+[.]?[0-9]*|[.][0-9]+)$"
  if (d !~ num || i !~ num || i + 0 <= 0) exit 1
  n = d / i; r = int(n); if (r < n) r++; print r
}'); then
  echo "runner-job-started: 期限 JOB_STARTED_DEADLINE_SEC ('${deadline}') は 0 以上、間隔 JOB_STARTED_RETRY_SEC ('${interval}') は 0 より大きい秒数で渡す。何も消さない" >&2
  exit 1
fi
# 天井は $SECONDS (整数) と比べるので、0 以上の整数秒に限る
case "$ceiling" in
  '' | *[!0-9]*)
    echo "runner-job-started: 天井 JOB_STARTED_CEILING_SEC ('${ceiling}') は 0 以上の整数の秒数で渡す。何も消さない" >&2
    exit 1
    ;;
esac

# 作業場所の下を開いている・作業ディレクトリに置いているプロセスの pid を writers に入れる。自分と親 (runner) は除く。
# 見えるのは job と同じユーザーのプロセスだけ。
#
# lsof +D は使わない。残っている木としか照合しないので、いま消した下位のディレクトリに居る書き手が見えない。
# 全部を挙げさせて、パスの前置きで選ぶ (lsof は、消えたものも元のパスで答える)。-nP を外すと、通信の相手の
# 名前を引いて何十秒も待つ
#
# lsof は「見つからなかった」でも落ちても 1 で終わるので、終了コードでは区別できない。このシェルが作業場所の
# ディレクトリを開いておき、lsof の答えに自分の pid が居るかで、働いたか (verified) を決める。ファイルは
# 置かないので、作業場所に残るものは無い。exec で起こすのは、途中のシェルが同じ fd を持って書き手に見えるため
find_writers() {
  local pids
  exec 9<"$ws"
  lsof_status=0
  pids=$(exec "$lsof_bin" -nP -u "$(id -u)" -Fpn 2>/dev/null) || lsof_status=$?
  exec 9<&-
  # lsof が答えるのは symlink を解いたパス。awk へは環境で渡す (-v は `\` を読み替える)
  pids=$(printf '%s\n' "$pids" | WS_REAL=$(cd "$ws" && pwd -P) awk '
    /^p/ { pid = substr($0, 2) }
    /^n/ { path = substr($0, 2); if (path == ENVIRON["WS_REAL"] || index(path, ENVIRON["WS_REAL"] "/") == 1) print pid }
  ' | sort -u)
  verified=no
  if grep -qx -e "$$" <<<"$pids"; then
    verified=yes
  fi
  writers=$(printf '%s\n' "$pids" | { grep -vx -e "$$" -e "$PPID" -e '' || true; })
}

# 書き手 1 本を `名前 (pid N, ppid N, 経過 E)` で名乗る
describe() {
  local pid=$1 ppid etime comm
  if read -r ppid etime comm < <(ps -p "$pid" -o ppid=,etime=,comm= 2>/dev/null); then
    printf '%s (pid %s, ppid %s, 経過 %s)' "${comm##*/}" "$pid" "$ppid" "$etime"
  else
    printf '? (pid %s、ps で引けなかった)' "$pid"
  fi
}

# 書き手の一覧 ($1 は pid を改行で並べたもの) を `名前 (pid …), …` で名乗る。最大 5 本
describe_all() {
  local list="" count=0 pid
  for pid in $1; do
    count=$((count + 1))
    [ "$count" -le 5 ] || continue
    list+="${list:+, }$(describe "$pid")"
  done
  [ "$count" -le 5 ] || list+=" ほか $((count - 5)) 本"
  printf '%s' "$list"
}

# lsof は PATH に無くても macOS の標準の在処 (/usr/sbin) にある。runner の PATH に /usr/sbin がある保証は無い。
# 在処は JOB_STARTED_LSOF_FALLBACK で差し替えられる (検査のため)
lsof_bin=$(command -v lsof 2>/dev/null || true)
if [ -z "$lsof_bin" ] && [ -x "${JOB_STARTED_LSOF_FALLBACK:-/usr/sbin/lsof}" ]; then
  lsof_bin=${JOB_STARTED_LSOF_FALLBACK:-/usr/sbin/lsof}
fi
if [ -z "$lsof_bin" ]; then
  echo "runner-job-started: 書き手を探す lsof が PATH にも ${JOB_STARTED_LSOF_FALLBACK:-/usr/sbin/lsof} にも無いので、作業場所に前の job の書き手が残っていないか確かめられない" >&2
  exit 1
fi

start=$SECONDS
retries=0
# 打ち直しの間に最初に見えた書き手。打ち直しで緑になった回の成功の行に名乗る (次に出た名前を #3616 に書くため)。
# 見えた周に引く — 緑になるころには書き手のプロセスは消えている
seen=""
# 書き手が居るかを確かめられなかった周の数
unverified=0
while :; do
  rm_status=0
  # rm の「Directory not empty」は stderr に出たままにして、ログに残す
  find "$ws" -mindepth 1 -maxdepth 1 -exec rm -rf {} + || rm_status=$?
  left=$(find "$ws" -mindepth 1 -maxdepth 1 2>/dev/null | sed -n '1p')
  find_writers
  [ "$verified" = yes ] || unverified=$((unverified + 1))
  if [ -n "$writers" ] && [ -z "$seen" ]; then
    seen=$(describe_all "$writers")
  fi
  if [ "$rm_status" -eq 0 ] && [ -z "$left" ] && [ -z "$writers" ] && [ "$verified" = yes ]; then
    break
  fi
  waited=$((SECONDS - start))
  # 天井は 1 回以上打ち直した後でだけ見る (1 周目が遅いだけで打ち直し 0 回にしない)。$SECONDS は秒の境目で
  # 進む整数なので、`-ge` で比べる (天井 0 なら境目に依らず打ち直し 1 回で諦める)
  why=""
  if [ "$retries" -ge "$max_retries" ]; then
    why="打ち直し ${retries} 回で眠りの合計が期限 ${deadline} 秒に届いた・経過 ${waited} 秒"
  elif [ "$retries" -ge 1 ] && [ "$waited" -ge "$ceiling" ]; then
    why="経過 ${waited} 秒が天井 ${ceiling} 秒に届いた・打ち直し ${retries} 回"
  fi
  if [ -n "$why" ]; then
    if [ -n "$writers" ]; then
      echo "runner-job-started: 作業場所に前の job の書き手が残っている (${why}): $(describe_all "$writers")。何も止めていない。出所を確かめて人が止める: $ws" >&2
    elif [ "$verified" != yes ]; then
      echo "runner-job-started: 作業場所に前の job の書き手が残っていないか確かめられない (${why})。${lsof_bin} が働いていない (開いているはずのこのフック自身を返さない・終了コード ${lsof_status})。${left:+作業場所も空にできていない。}何も止めていない。専用機の lsof を人が確かめる: $ws" >&2
    else
      echo "runner-job-started: 作業場所を空にできなかった (${why})。書き手は見つからなかった (lsof で、作業場所の下を開いている・作業ディレクトリに置いているプロセスは無い)。何も止めていない。出所を確かめて人が止める: $ws" >&2
    fi
    exit 1
  fi
  retries=$((retries + 1))
  sleep "$interval"
done

if [ "$retries" -eq 0 ]; then
  echo "runner-job-started: 作業ディレクトリを空にした: $ws"
else
  echo "runner-job-started: 作業ディレクトリを空にした (打ち直し ${retries} 回・待った $((SECONDS - start)) 秒・打ち直しの間に見えた書き手: ${seen:-見えなかった}$([ "$unverified" -eq 0 ] || printf '・lsof が働かなかった回 %s' "$unverified")): $ws"
fi
