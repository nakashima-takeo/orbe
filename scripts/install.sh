#!/usr/bin/env bash
# Orbe をビルドし、常用の開発版（/Applications/Orbe Dev.app）を、端末を残したまま入れ替えて開き直す。
# 本番の /Applications/Orbe.app は bundle ID の違う別のアプリで、触れない。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Orbe.app"

"$ROOT/scripts/build-app.sh" -c release
echo "==> build-id: $(/usr/libexec/PlistBuddy -c 'Print :OrbeBuildID' "$APP/Contents/Info.plist")"
echo "==> 入れ替え前の起動確認"
SMOKE="$("$ROOT/scripts/sandbox-run.sh" start --unattended "$APP")"
"$ROOT/scripts/sandbox-run.sh" stop "$(sed -n 's/^state_dir=//p' <<<"$SMOKE")"
python3 "$ROOT/scripts/swap-app.py" "$APP" "/Applications/Orbe Dev.app"
