#!/bin/bash
# SPDX-FileCopyrightText: 2026 mokume-metal
# SPDX-License-Identifier: MIT
#
# 宣言した下限の Swift で、本体を組む (#4279)。
#
# 下限は `Package.swift` の `swift-tools-version` が宣言する。`ci-check` と `release-check` は
# ホストのイメージの既定の Xcode で組むので、それより古い下限で組めるかは、ここだけが見る。
#
# Xcode は下の FLOOR_XCODE の 1 か所で選ぶ。次の回は、組まずに赤で終える。どちらも、緑にすると
# 下限でない Swift で組んだ結果を「下限で組めた」と読ませる:
#   - その Xcode がイメージに無い
#   - 選んだ Swift が、宣言した下限の版でない
# 下限を上げるときは、swift-tools-version と FLOOR_XCODE を同じ PR で変える。
#
# 呼ぶのは host-scheduled.yml の swift-floor で、赤の発信は scripts/report-swift-floor.sh。
# 手元では FLOOR_XCODE にその版の Xcode の在処を渡す。検査は scripts/tests/swift_floor_test.py。
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

FLOOR_XCODE=${FLOOR_XCODE:-/Applications/Xcode_26.0.1.app}

floor=$(sed -n '1s|^// swift-tools-version: *\([0-9][0-9]*\.[0-9][0-9]*\).*|\1|p' Package.swift)
if [ -z "$floor" ]; then
  echo "error: 下限の Swift を読めない (Package.swift の 1 行目に swift-tools-version が無い)" >&2
  exit 1
fi

if [ ! -d "$FLOOR_XCODE/Contents/Developer" ]; then
  echo "error: 下限の Xcode が無い: ${FLOOR_XCODE} (Swift ${floor} で組めるかを確かめていない。既定の Xcode では組まない)" >&2
  echo "在る Xcode:" >&2
  find "$(dirname "$FLOOR_XCODE")" -maxdepth 1 -name 'Xcode*.app' >&2 || true
  exit 1
fi
export DEVELOPER_DIR="$FLOOR_XCODE/Contents/Developer"
# TOOLCHAINS は DEVELOPER_DIR より優先して別の Swift を選ぶ
unset TOOLCHAINS

version=$(swift --version 2>&1) || {
  printf '%s\n' "$version" >&2
  echo "error: 下限の Xcode の swift が動かない: ${FLOOR_XCODE}" >&2
  exit 1
}
printf '%s\n' "$version"
if ! grep -Eq "Swift version ${floor//./\\.}([. ]|\$)" <<<"$version"; then
  echo "error: 選んだ Swift が、宣言した下限 ${floor} でない: ${FLOOR_XCODE}" >&2
  exit 1
fi

# 置き場を分ける。版の違うコンパイラの成果物が .build に混ざると、両方が組み直しになる
swift build --scratch-path .build/swift-floor
echo "Swift ${floor} で本体を組めた"
