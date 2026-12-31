#!/usr/bin/env bash
# 端末の速度とメモリを測る: release のテスト用ビルドを作り、TerminalPerfTests を回して PERF の行を出す。
# 端末ホストを経由する端末（host）と、ghostty が自分でシェルを起動する端末（direct）を交互に開き、打鍵 1 回が画面のデータに
# 現れるまでと、40MB の出力が画面のデータに現れ終わるまでを比べる。続けて、履歴を上限まで埋めたタブ 1 つで増える、端末ホストの
# メモリを測る。合否はテストのアサートが持つ。負荷が高いときは測定しないか結果を使わず、その理由を出す。
set -euo pipefail
cd "$(dirname "$0")/.."

swift build --build-tests -c release -Xswiftc -enable-testing -Xswiftc -DDEBUG 2>&1 \
  | grep -E "error:|Build complete" | tail -3
xctest=$(xcrun --find xctest)

NSUnbufferedIO=YES ORBE_TERMINAL_PERF=1 "$xctest" \
  -XCTest OrbeTests.TerminalPerfTests \
  .build/release/OrbeTests.xctest 2>&1 \
  | { grep --line-buffered -E "^PERF|error:|failed|skipped -" || true; }
