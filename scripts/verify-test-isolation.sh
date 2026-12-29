#!/usr/bin/env bash
# `swift test` がユーザーの実環境（ghostty の user 設定・Orbe の state dir）へ書き込まず、ユーザーの一時ディレクトリと
# /tmp に残骸を残さないことを実証する。
# CI には載せない。テスト隔離ハーネス（Tests/OrbeTests/TestIsolation.swift・Tests/OrbeTestSupport/TestScratch.swift）を触る人が
# 同じ検証を再発明しないために置く。
#
# 検出できるのは書き込み・新規作成だけ（atime は当てにならないので読み取りは測れない）。
# user 設定の読み取りは `Config.userFileURLOverride` が
# `ghostty_config_load_default_files` を構造的に呼ばせないことで担保する。
# `UserDefaults` は `AppPreferences` と `UpdateBackendFactory` のインメモリ注入で隔離し、
# テスト実行体の plist が実ホームへ書き込まれないことを監視対象に含めて確認する。
#
# 前提: Orbe 本体を終了しておく（起動中のインスタンスが state dir を書くと差分が出る）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WATCH=(
  "$HOME/.config/ghostty"
  "$HOME/Library/Application Support/com.mitchellh.ghostty"
  "$HOME/Library/Application Support/dev.orbe.app.dev"
  "$HOME/Library/Application Support/dev.orbe.app"
  # Home の専用フォルダ（release・dev）。
  "$HOME/orbe"
  "$HOME/orbe-dev"
  # 隔離なしの `swift test` が state dir を作る先。application support は bundle id で分岐し、
  # テスト実行体の bundle id は xctest ツールのものになる。
  "$HOME/Library/Application Support/com.apple.dt.xctest.tool"
  # テスト実行体の UserDefaults ドメイン（cfprefsd 経由で実ホームへ書かれる）の隔離確認。
  "$HOME/Library/Preferences/xctest.plist"
  "$HOME/Library/Preferences/com.apple.dt.xctest.tool.plist"
  # 補完の legacy 掃除（`CompletionLegacyCleanup`）が書き換える先。解決は ZDOTDIR → ORBE_USER_ZDOTDIR →
  # ホーム（Orbe の shim dir は飛ばす）で、ハーネスが ZDOTDIR を隔離根の下へ向けて止めている。向け先が外れたときに
  # 届く先は、どれが設定されているかが実行環境次第なので、全部を監視する（非 zsh のタブから `swift test` を
  # 走らせると、GUI が設定した ZDOTDIR / ORBE_USER_ZDOTDIR を継ぐ）。
  "${ZDOTDIR:-$HOME}/.zshrc"
  "${ORBE_USER_ZDOTDIR:-$HOME}/.zshrc"
  "$HOME/.zshrc"
)

# ユーザーの一時ディレクトリ（Foundation の一時ディレクトリ。TMPDIR ではなく OS の設定から引かれる）と /tmp の直下。
TMP_ROOTS=("$(getconf DARWIN_USER_TEMP_DIR)" /tmp/)

tmp_snapshot() {  # -> stdout（直下の項目名）
  for d in "${TMP_ROOTS[@]}"; do
    ls -A "$d" | sed "s|^|$d|"
  done | sort
}

snapshot() {  # -> stdout（パス・サイズ・mtime。不在ディレクトリは 1 行の印で表す）
  for d in "${WATCH[@]}"; do
    if [ -e "$d" ]; then
      find "$d" -exec stat -f '%N %z %m' {} \; | sort
    else
      echo "ABSENT $d"
    fi
  done
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAKE_HOME="$WORK/home"
mkdir -p "$FAKE_HOME"
# swift test が落ちたときに読むログの退避先（$WORK は EXIT で消える）。
KEPT_LOG="$ROOT/.build/verify-test-isolation.log"

echo "==> 実ホームの監視対象をスナップショット"
snapshot >"$WORK/before"

# HOME を差し替えたまま build すると SwiftPM が依存を偽ホームへ解決し直す。先に実 HOME で建てる。
echo "==> 実 HOME でビルド"
swift build --package-path "$ROOT" --build-tests >/dev/null

tmp_snapshot >"$WORK/tmp-before"

echo "==> 偽ホームで swift test（1 回だけ）"
set +e
env HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" \
  swift test --package-path "$ROOT" --skip-build >"$WORK/test.log" 2>&1
TEST_STATUS=$?
set -e
tmp_snapshot >"$WORK/tmp-after"
if [ "$TEST_STATUS" -ne 0 ]; then
  cp "$WORK/test.log" "$KEPT_LOG"
  echo "NOTE: swift test は失敗した (exit $TEST_STATUS)。汚染判定は続行する。詳細: $KEPT_LOG"
fi

# HOME を honor する書き手（shell shim・libghostty 等）だけがここに現れる。Foundation 経由は
# 現れない——`applicationSupportDirectory` は cfprefsd 同様ユーザーレコードで解決し HOME を見ない。
# Foundation 経由の汚染を捕まえるのは下の実ホーム差分の方で、こちらはその補助。
echo "==> 偽ホーム配下の新規作成を確認"
FAKE_DIRT=0
for sub in ".config/ghostty" "Library/Application Support"; do
  if [ -e "$FAKE_HOME/$sub" ]; then
    echo "DIRTY: 偽ホームに $sub が作られた"
    find "$FAKE_HOME/$sub" | sed 's/^/  /'
    FAKE_DIRT=1
  fi
done

echo "==> 実ホームのスナップショットと突き合わせ"
snapshot >"$WORK/after"
if diff -u "$WORK/before" "$WORK/after" >"$WORK/diff"; then
  REAL_DIRT=0
else
  echo "DIRTY: 実ホームの監視対象に差分がある"
  sed 's/^/  /' "$WORK/diff"
  REAL_DIRT=1
fi

# テストの作業ディレクトリはハーネス（TestScratch）が配って消す。増えた項目が残骸。
# SwiftPM・コンパイラが自分で TMPDIR を読んで置く `TemporaryDirectory.*` と `*.lock` はテスト由来ではない。
# 同時に走る他のプロセスが作ったものも混ざりうるので、DIRTY は名前で読み分ける。
echo "==> 一時ディレクトリと /tmp の直下を突き合わせ"
TMP_DIRT=0
while IFS= read -r added; do
  case "$(basename "$added")" in
    TemporaryDirectory.* | *.lock) echo "NOTE: ツール由来（テスト由来ではない）: $added" ;;
    *)
      echo "DIRTY: 一時領域に残った: $added"
      TMP_DIRT=1
      ;;
  esac
done < <(comm -13 "$WORK/tmp-before" "$WORK/tmp-after")

if [ "$FAKE_DIRT" != 0 ] || [ "$REAL_DIRT" != 0 ] || [ "$TMP_DIRT" != 0 ]; then
  echo "FAIL: swift test が実環境へ書き込んでいる"
  exit 1
fi

# テストが 1 本も走らずに落ちた場合（installOnce の precondition / fatalError 発火が典型）も
# 「どこも汚れていない」になる。走っていない実行を PASS と呼ぶと、隔離が完全に壊れた状態を
# 「検証済み」と読ませてしまうので、実行本数を判定に入れる。
EXECUTED="$(sed -n 's/.*Executed \([0-9][0-9]*\) tests.*/\1/p' "$WORK/test.log" | sort -rn | head -1)"
if [ -z "$EXECUTED" ] || [ "$EXECUTED" -eq 0 ]; then
  cp "$WORK/test.log" "$KEPT_LOG"
  echo "FAIL: テストが 1 本も走っていない（隔離の点火が落ちた可能性）。詳細: $KEPT_LOG"
  exit 1
fi

echo "PASS: swift test（$EXECUTED 本）は ghostty の user 設定と Orbe の state dir を書き換えず、一時領域に残骸を残さなかった"
[ "$TEST_STATUS" -eq 0 ] || echo "（ただし swift test 自体は exit ${TEST_STATUS}。汚染判定とは独立）"
