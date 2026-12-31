#!/bin/sh
# claude の確認に、Orbe に登録したデバイスから答えるためのシム。.app 同梱の orbe-request
# （orbe-report と同じフォルダー）へ委譲する。引数は、報告に載せるエージェントの名前。
# 何も書かずに終了コード 0 で終わると、claude は判断なしとみなし、確認は Mac の画面だけで答える。

[ -n "$ORBE_REPORT_BIN" ] || exit 0
# 自分と同じチャネルのタブからの呼び出しにだけ応える（orbe-agent-status.sh と同じ照合）。
CHANNEL_FILE="$(dirname "$0")/../channel"
if [ -n "$ORBE_BUNDLE_ID" ] && [ -r "$CHANNEL_FILE" ]; then
  read -r OWNER < "$CHANNEL_FILE"
  [ "$OWNER" = "$ORBE_BUNDLE_ID" ] || exit 0
fi
REQUEST_BIN="$(dirname "$ORBE_REPORT_BIN")/orbe-request"
[ -x "$REQUEST_BIN" ] || exit 0
exec "$REQUEST_BIN" "$@"
