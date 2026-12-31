#!/usr/bin/env bash
# iPhone アプリのビルド・自動テスト・画面の撮影（この作業場専用のシミュレーターで行う）と、iPhone へのインストール
#
#   ios-app.sh run [<画面>]                 ビルドして開きます。画面の名前を省くと、見本ではなく、登録した Mac に接続します。
#   ios-app.sh build                        アプリと自動テストをビルドします。シミュレーターは起動しません。
#   ios-app.sh test                         自動テストを実行します。
#   ios-app.sh shots <フォルダー> [<画面>…] 見本の画面を順に開き、<画面>.png に保存します。画面の名前を省くと、すべて保存します。
#   ios-app.sh install [<iPhone の名前>]    ビルドして、iPhone にインストールし、開きます。ペアリング済みの iPhone が 1 台なら、名前を省けます。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build/ios"
RESULT="$BUILD/test.xcresult"
APP="$BUILD/Build/Products/Debug-iphonesimulator/OrbeMobile.app"
BUNDLE_ID=dev.orbe.ios
DEVICE_NAME="Orbe $(basename "$ROOT")"
DEVICE_TYPE=com.apple.CoreSimulator.SimDeviceType.iPhone-17

usage() {
  sed -n '2,8p' "$0" >&2
  exit 2
}

find_or_create_device() {
  local id
  id="$(xcrun simctl list devices available \
    | awk -v prefix="    $DEVICE_NAME (" 'index($0, prefix) == 1 { print substr($0, length(prefix) + 1, 36); exit }')"
  [ -n "$id" ] || id="$(xcrun simctl create "$DEVICE_NAME" "$DEVICE_TYPE")" || return
  echo "$id"
}

xcode() {
  xcodebuild "$@" -project "$ROOT/ios/OrbeMobile.xcodeproj" -scheme OrbeMobile \
    -destination "id=$device" -derivedDataPath "$BUILD"
}

find_team() {
  local teams
  teams="${ORBE_IOS_TEAM:-$(security find-certificate -a -c "Apple Development" -p \
    | openssl crl2pkcs7 -nocrl -certfile /dev/stdin | openssl pkcs7 -print_certs -noout \
    | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p' | sort -u)}"
  case "$teams" in
    "") echo "署名用の証明書「Apple Development」がありません。Xcode の設定の「Apple Accounts」でサインインし、「Manage Certificates…」で作成してください。" >&2 ;;
    *$'\n'*) echo "署名用の証明書のチームが複数あります。使用するチーム ID を、環境変数 ORBE_IOS_TEAM に指定してください。" >&2 ;;
    *) echo "$teams" && return ;;
  esac
  return 1
}

find_iphone() {
  local found
  found="$(xcrun devicectl list devices --quiet --json-output - | jq -r --arg name "$1" '
    .result.devices[].properties
    | select(.hardware.fidelity != "simulated" and .hardware.productFamily == "iPhone")
    | select(.connection.pairingState == "paired" and ($name == "" or .state.name == $name))
    | .hardware.udid')"
  case "$found" in
    "") echo "ペアリング済みの iPhone ${1:+「$1」 }が見つかりません。iPhone をケーブルで接続して「このコンピュータを信頼」を選び、Xcode の Device Hub でペアリングしてください。" >&2 ;;
    *$'\n'*) echo "iPhone が複数あります。インストールする iPhone の名前を指定してください。" >&2 ;;
    *) echo "$found" && return ;;
  esac
  return 1
}

build_tests() {
  xcode build-for-testing -quiet
}

boot() {
  xcrun simctl bootstatus "$device" -b >/dev/null
}

shut_down_on_exit() {
  trap 'xcrun simctl shutdown "$device" || true' EXIT
}

install_app() {
  xcrun simctl install "$device" "$APP"
}

launch() {
  xcrun simctl launch --terminate-running-process "$device" "$BUNDLE_ID" "$@"
}

# アプリに出力させると、出力が届かないまま正常に終わることがあるので、定義のソースをこの Mac で実行して得る。
read_screen_names() {
  names="$({
    cat "$ROOT/ios/OrbeMobile/Sample/SampleScreen.swift"
    echo 'for screen in SampleScreen.allCases { print(screen.rawValue) }'
  } | xcrun --sdk macosx swift -)"
  [ -n "$names" ] || {
    echo "見本の画面の名前を取得できませんでした。" >&2
    exit 1
  }
}

require_screens() {
  local name
  read_screen_names
  for name in "$@"; do
    grep -qxF -- "$name" <<<"$names" || {
      echo "画面 $name はありません。次の名前を指定してください: $(tr '\n' ' ' <<<"$names")" >&2
      exit 1
    }
  done
}

run() {
  if [ $# -gt 0 ]; then
    require_screens "$1"
    set -- --screen "$1"
  fi
  xcode build -quiet
  boot
  install_app
  open "devices://device/open?id=$device"
  launch "$@"
  echo "シミュレーターは起動したままです。終了するときは、次を実行してください: xcrun simctl shutdown $device"
}

run_tests() {
  rm -rf "$RESULT"
  build_tests
  shut_down_on_exit
  boot
  xcode test-without-building -parallel-testing-enabled NO -resultBundlePath "$RESULT"
}

shots() {
  local folder="$1" name pid
  shift
  require_screens "$@"
  xcode build -quiet
  shut_down_on_exit
  boot
  install_app
  mkdir -p "$folder"
  [ $# -eq 0 ] || names="$(printf '%s\n' "$@")"
  xcrun simctl status_bar "$device" override --time 9:41 --batteryState discharging --batteryLevel 100 \
    --wifiBars 3 --cellularBars 4
  while read -r name; do
    pid="$(launch --screen "$name" </dev/null)"
    sleep 3
    xcrun simctl io "$device" screenshot "$folder/$name.png" </dev/null
    kill -0 "${pid##* }" 2>/dev/null || {
      echo "画面 $name の表示中に、アプリが終了しました。" >&2
      exit 1
    }
  done <<<"$names"
  xcrun simctl status_bar "$device" clear
}

# 期限は、アプリに入れたプロビジョニングプロファイルが持つ。
read_expiry() {
  local time
  time="$(security cms -D -i "$1/embedded.mobileprovision" | plutil -extract ExpirationDate raw -)"
  date -r "$(date -j -u -f %Y-%m-%dT%H:%M:%SZ "$time" +%s)" '+%Y年%-m月%-d日'
}

install_on_iphone() {
  local app="$BUILD/Build/Products/Release-iphoneos/OrbeMobile.app" expiry
  xcode build -quiet -configuration Release DEVELOPMENT_TEAM="$team" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration
  xcrun devicectl device install app --quiet --device "$device" "$app"
  expiry="$(read_expiry "$app")"
  echo "インストールしました。アプリの期限は${expiry}です。期限が切れたら、もう一度インストールしてください。"
  xcrun devicectl device process launch --quiet --terminate-existing --device "$device" "$BUNDLE_ID"
}

command="${1:-}"
[ $# -eq 0 ] || shift
case "$command" in
  run | install) [ $# -le 1 ] || usage ;;
  build | test) [ $# -eq 0 ] || usage ;;
  shots) [ $# -ge 1 ] || usage ;;
  *) usage ;;
esac

if [ "$command" = install ]; then
  team="$(find_team)"
  device="$(find_iphone "${1:-}")"
  install_on_iphone
  exit
fi

device="$(find_or_create_device)"
case "$command" in
  run) run "$@" ;;
  build) build_tests ;;
  test) run_tests ;;
  shots) shots "$@" ;;
esac
