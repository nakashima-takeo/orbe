#!/usr/bin/env bash
# CI の build-test のテストのステップの実体。並列実行・ストール監視は scripts/ci-test-runner.py が担う。
#
#   scripts/ci-test.sh <出力ディレクトリ> [ci-test-runner.py の引数...]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
exec python3 -u "$SCRIPT_DIR/ci-test-runner.py" "$@"
