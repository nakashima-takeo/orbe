#!/usr/bin/env bash
# Orbe の隔離インスタンスの起動・操作・終了
#
#   sandbox-run.sh start [<app>] [--seed <dir>] [--unattended]
#       隔離起動と煙探知の後に state_dir / sock / pid / build_id / expires_at / log を出力します。
#       --seed で起動前に <dir> の内容をコピーし、--unattended で無人モードを指定します（既定は承認モード）。
#   sandbox-run.sh rpc <state_dir> <method> [<params-json>] [<timeout-sec>]
#       隔離インスタンスの control.sock に JSON-RPC 要求を送信し、result を出力します。
#   sandbox-run.sh reopen <state_dir>
#       終了したインスタンスを同じ state ディレクトリと起動モードで開き直し、制御 API の応答後に pid を出力します。
#       自動削除時刻は start が出力した expires_at のままです。
#   sandbox-run.sh swap <state_dir> <新しい .app>
#       端末を残したまま新しい .app に入れ替え、同じ起動モードで開き直します（scripts/swap-app.py）。
#       制御 API の応答後に pid / build_id を出力します。自動削除時刻は start が出力した expires_at のままです。
#   sandbox-run.sh stop <state_dir>
#       インスタンスと配下のプロセスを終了し、state ディレクトリを削除します。

# 本物の Orbe（常用の workspaces・control.sock・OS 側の設定）には一切触れない:
# - state の隔離: ORBE_STATE_DIR を mktemp -d に向ける（workspaces・control.sock がその直下へ隔離される）。
#   値はコピーの Info.plist（LSEnvironment）に書く。起動の引数で渡すと、終了して開き直したときに隔離が外れる。
#   control.sock は AF_UNIX の sun_path 104 バイト上限を超えると警告なく無効化されるので、mktemp -d より深い場所は選ばない。
# - 環境の隔離: 親 Orbe がタブへ注入した ORBE_SOCK / ORBE_TAB / ORBE_SHELL_ID（親インスタンス）、ORBE_REPORT_BIN /
#   ORBE_MCP_BIN / ORBE_BUNDLE_ID / GHOSTTY_* / TERMINFO（親バンドル）、ZDOTDIR（親の補完 shim）と、親のジョブの
#   ORBE_JOB_*、親のエージェントのセッションの印（CLAUDECODE など）を外す。ORBE_STATE_DIR は state しか隔離せず
#   プロセス環境は素通りするため、残すと隔離インスタンスが本物へ接続したり旧バンドルの資産を読んだりする。
# - シェルの隔離（無人モード）: タブのシェルを zsh に固定し、ZDOTDIR を state ディレクトリの中のフォルダーに向ける。タブのシェルは
#   利用者の設定と履歴に触れず、履歴は state ディレクトリと一緒に消える。承認モードでは、利用者が自分のシェルで確かめる。
# - identity の隔離: 渡された .app そのものではなく、bundle ID を差し替えたコピー（Orbe Sandbox）を起動する。
#   フォルダなどへのアクセスの許可・UserDefaults は OS が bundle ID で分けるので、同じ bundle ID では本物の設定に触れる。
# - プロセスの隔離: LaunchServices（open -n）で起動する。呼び出し元の子として起動すると、呼び出し元のプロセスグループと
#   一緒に終わり、許可の問い合わせ元も呼び出し元のアプリになる。-n は、動いているインスタンスを前面化するだけで終わるのを防ぐため。
#
# 隔離インスタンスは、エージェントプラグインの実体化も各 CLI への登録もしない（Orbe 側の規約）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIFECYCLE="$ROOT/scripts/sandbox-lifecycle.py"
TTL_SEC=3600  # 片付けが走らなかったときの期限（残った GUI が CPU を使い続けないため）

usage() {
  sed -n '2,17p' "$0" >&2
  exit 2
}

rpc_call() {
  python3 "$ROOT/scripts/control_rpc.py" "$1" "$2" "${3:-"{}"}" "${4:-5}"
}

require_app() {
  [ -x "$1/Contents/MacOS/Orbe" ] || { echo "$1/Contents/MacOS/Orbe を実行できません。./scripts/build-app.sh でビルドするか、起動する .app を指定してください。" >&2; exit 1; }
}

require_sandbox() {
  [ -d "$1/.sandbox" ] || { echo "エラー: $1 は隔離インスタンスの state dir ではない" >&2; exit 1; }
}

build_id() {
  /usr/libexec/PlistBuddy -c 'Print :OrbeBuildID' "$1/Contents/Info.plist" 2>/dev/null || echo unknown
}

# 起動モードはコピーの Info.plist が持つ。開き直しも入れ替えも、ここから読む。
is_unattended() {
  [ "$(/usr/libexec/PlistBuddy -c 'Print :LSBackgroundOnly' "$1/Contents/Info.plist" 2>/dev/null)" = true ]
}

# 無人モードのシェルが、設定を読み、履歴を書くフォルダー。
zdotdir() {
  echo "$1/.sandbox/zdotdir"
}

# 渡された .app を、別 identity のアプリ（Orbe Sandbox）として <copy> にコピーする。
make_copy() {
  local app="$1" state_dir="$2" copy="$3" unattended="$4" entitlements
  local plist="$copy/Contents/Info.plist"
  entitlements="$(dirname "$copy")/entitlements.plist"
  # -H: シンボリックリンクを渡されても、実体をコピーする。リンクのままでは、以降の書き換えが元の .app に及ぶ。
  cp -RHc "$app" "$copy"
  # 署名し直したコピーに quarantine が残っていると、Gatekeeper が起動を止める。
  xattr -dr com.apple.quarantine "$copy"
  # SUFeedURL が無ければ更新サイクルは始まらない。更新を適用すると、元の bundle ID の Orbe が隔離なしで起動し直す。
  /usr/libexec/PlistBuddy \
    -c "Set :CFBundleIdentifier dev.orbe.app.sandbox" \
    -c "Set :CFBundleName Orbe Sandbox" \
    -c "Set :CFBundleDisplayName Orbe Sandbox" \
    -c "Add :LSEnvironment:ORBE_STATE_DIR string $state_dir" \
    -c "Delete :SUFeedURL" "$plist"
  /usr/libexec/PlistBuddy -c "Delete :LSBackgroundOnly" "$plist" 2>/dev/null || true
  if [ "$unattended" = 1 ]; then
    /usr/libexec/PlistBuddy -c "Add :LSBackgroundOnly bool true" "$plist"
    # タブのシェルは既定の設定ファイルの command が、Orbe が PATH を調べるために起動するシェルは SHELL が決める。
    # どちらも、無ければ利用者のログインシェルになり、zsh でなければ ZDOTDIR が効かない。
    echo 'command = /bin/zsh' >>"$copy/Contents/Resources/orbe-defaults.conf"
    plutil -insert LSEnvironment.SHELL -string /bin/zsh "$plist"
    # 利用者の設定を読まないシェルは、利用者が足した PATH を組み立てられないので、呼び出し元の PATH も渡す。
    # 入れ替えと手動の起動では、呼び出し元の環境変数が届かない。
    plutil -insert LSEnvironment.PATH -string "$PATH" "$plist"
    plutil -insert LSEnvironment.ZDOTDIR -string "$(zdotdir "$state_dir")" "$plist"
  fi
  # 端末ホストも別 identity にする。端末ホストを持たない版の .app も渡せるよう、あるときだけ行う。
  local host="$copy/Contents/Helpers/OrbeTerminalHost.app"
  if [ -d "$host" ]; then
    /usr/libexec/PlistBuddy \
      -c "Set :CFBundleIdentifier dev.orbe.app.sandbox.terminal-host" \
      -c "Set :CFBundleName Orbe Sandbox Terminal Host" \
      -c "Set :CFBundleDisplayName Orbe Sandbox Terminal Host" "$host/Contents/Info.plist"
    codesign --force --sign - --preserve-metadata=flags,runtime "$host"
  fi
  # 元の実行条件（hardened runtime・entitlements）を引き継ぐ。足す entitlement は、ad-hoc 署名の本体が
  # Developer ID 署名の同梱 framework を読み込むために要る。ほかの同梱物の署名には触れない（--deep を付けない）。
  codesign -d --entitlements - --xml "$app" >"$entitlements"
  [ -s "$entitlements" ] || echo '<plist version="1.0"><dict/></plist>' >"$entitlements"
  /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$entitlements"
  codesign --force --sign - --preserve-metadata=flags,runtime --entitlements "$entitlements" "$copy"
}

# コピーを起動して pid を出す。引数は sandbox-lifecycle.py の launch に渡す。
launch_copy() {
  local scrub=(env
    -u ORBE_STATE_DIR -u ORBE_SOCK -u ORBE_TAB -u ORBE_SHELL_ID
    -u ORBE_REPORT_BIN -u ORBE_MCP_BIN -u ORBE_BUNDLE_ID -u ORBE_USER_ZDOTDIR
    -u ORBE_JOB_OUTPUT -u ORBE_JOB_ARTIFACTS -u ORBE_JOB_WORKSPACE
    -u CLAUDECODE -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_SESSION_ID
    -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_EFFORT -u AI_AGENT
    -u GHOSTTY_RESOURCES_DIR -u GHOSTTY_BIN_DIR -u GHOSTTY_SURFACE_ID
    -u GHOSTTY_SHELL_FEATURES -u GHOSTTY_ZSH_ZDOTDIR -u TERMINFO
  )
  # 無人モードの ZDOTDIR と SHELL は、コピーの Info.plist が持つ。
  # ORBE_USER_ZDOTDIR は親 GUI（CompletionShim）が据えたユーザー本来の ZDOTDIR。承認モードでは、あれば復元し、
  # 無くても親 Orbe 内（ORBE_BUNDLE_ID あり）なら親 shim を指す ZDOTDIR を消す。Orbe 外からの起動ではユーザーの値を保つ。
  if is_unattended "$1/.sandbox/Orbe.app"; then
    scrub+=(-u ZDOTDIR -u SHELL)
  elif [ -n "${ORBE_USER_ZDOTDIR:-}" ]; then
    scrub+=(ZDOTDIR="$ORBE_USER_ZDOTDIR")
  elif [ -n "${ORBE_BUNDLE_ID:-}" ]; then
    scrub+=(-u ZDOTDIR)
  fi
  "${scrub[@]}" python3 "$LIFECYCLE" launch "$@"
}

# ウィンドウが制御 API に繋がるまで待つ。<seconds> 秒で繋がらないか、その前に <pid> が終われば非 0。
wait_window() {
  local sock="$1" pid="$2" limit=$((SECONDS + $3))
  until rpc_call "$sock" list_workspaces >/dev/null 2>&1; do
    kill -0 "$pid" 2>/dev/null && [ "$SECONDS" -lt "$limit" ] || return 1
    sleep 0.25
  done
}

# 開き直した Orbe の制御 API は、動いていた端末がつなぎ直されるのを待ってから始まる。
wait_reopened() {
  local state_dir="$1" pid="$2" seconds="$3"
  wait_window "$state_dir/control.sock" "$pid" "$seconds" && return
  if kill -0 "$pid" 2>/dev/null; then
    echo "エラー: ウィンドウが $seconds 秒で制御 API に繋がらない（インスタンスは動いている）" >&2
  else
    echo "エラー: 開き直したインスタンスが、制御 API に繋がる前に終わった" >&2
  fi
  exit 1
}

# 失敗でも中断でも、EXIT のトラップで片付けてから終わる。シグナルにもトラップを置くのは、実行中のコマンドが終わってから
# 片付けるため。無いと、コピーの書き込みと片付けが重なって消し残り、SIGINT は無視されることもある。
clean_up_on_signals() {
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

do_start() {
  local app="" seed="" unattended=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --seed) [ $# -ge 2 ] && [[ "$2" != -* ]] || usage; seed="$2"; shift 2 ;;
      --unattended) unattended=1; shift ;;
      -*) usage ;;
      *) [ -z "$app" ] || usage; app="$1"; shift ;;
    esac
  done
  app="${app:-$ROOT/build/Orbe.app}"
  [ -z "$seed" ] || [ -d "$seed" ] || { echo "--seed のディレクトリが見つかりません。$seed" >&2; exit 1; }
  require_app "$app"

  # 成功を返すまでは、state dir ごと片付ける。
  state_dir=""
  trap '[ -z "$state_dir" ] || python3 "$LIFECYCLE" stop "$state_dir" >&2' EXIT
  clean_up_on_signals
  state_dir="$(mktemp -d)"
  mkdir "$state_dir/.sandbox"  # 片付けてよい state dir の印。コピーと管理用の記録もここに置く
  local sock="$state_dir/control.sock" log="$state_dir/orbe.log"
  fail() {
    echo "FAIL: $1" >&2
    [ ! -f "$log" ] || { echo "--- $log (tail)" >&2; tail -n 20 "$log" >&2; }
    exit 1
  }

  # 見本の state（workspaces.json など）は起動する前に置く。起動時に読まれる。
  # 見本が以前の隔離インスタンスの state dir でも、その .app と記録は使わない。
  [ -z "$seed" ] || rsync -rl --exclude=/.sandbox "$seed/" "$state_dir/" >&2
  make_copy "$app" "$state_dir" "$state_dir/.sandbox/Orbe.app" "$unattended"
  if [ "$unattended" = 1 ]; then
    mkdir "$(zdotdir "$state_dir")"
    # ログインシェルでは、/etc/zprofile の path_helper が、/etc/paths と /etc/paths.d のフォルダーを PATH の先頭に並べ直す。
    # 渡された並びを、その前に読まれる .zshenv で控え、後に読まれる .zprofile で戻す。
    echo '[[ ! -o login ]] || _orbe_path=$PATH' >"$(zdotdir "$state_dir")/.zshenv"
    echo 'PATH=$_orbe_path; unset _orbe_path' >"$(zdotdir "$state_dir")/.zprofile"
  fi

  local deadline pid
  deadline=$(($(date +%s) + TTL_SEC))
  pid="$(launch_copy "$state_dir" "$log" "$deadline")" || fail "起動できない"

  # GUI の起動から ControlServer が bind するまでには実時間がある。待たずに叩くと健全なバンドルを不合格にする。
  for _ in $(seq 1 40); do [ -S "$sock" ] && break; sleep 0.25; done
  [ -S "$sock" ] || fail "control.sock が 10 秒で現れない（起動経路が ControlServer を張っていない）"

  # 煙探知: .app の起動経路と AppDelegate の配線は swift test の守備範囲外なので、ここで機械的に確かめる。
  # 駆動するのは、選択せずに起こした素のシェルタブで、確かめたら閉じる。復元されたタブは休眠のまま起きていないことが
  # あり（前面でない workspace）、agent のタブもある。既存のタブを選んで起こすと、
  # 復元された選択（前面の workspace・タブ）が、人が見る前に変わる。
  # 目印をコマンド行の中で 2 つのリテラルに割り、シェルが引用符除去を行った出力にしか現れない連結形を待つ
  # （入力行のエコーバックでは合格にならない）。シェルは設定ファイルを読ませずに起動する。確かめるのは起動経路と制御 API で、
  # 利用者の設定を読むと、目印の行が利用者のシェルの履歴に残る。
  wait_window "$sock" "$pid" 10 || fail "ウィンドウが 10 秒で制御 API に繋がらないか、その前に終わった"
  local tab
  tab="$(rpc_call "$sock" spawn '{"select":false,"command":"/bin/zsh -f -i"}' | python3 -c 'import json,sys; print(json.load(sys.stdin)["tabId"])')" \
    || fail "spawn に失敗"
  sleep 1  # シェルが立ち上がる猶予
  local marker="L4DONE_${RANDOM}${RANDOM}"
  rpc_call "$sock" send_text "{\"tabId\":$tab,\"text\":\"echo L4D\\\"\\\"ONE_${marker#L4DONE_}\"}" >/dev/null || fail "send_text に失敗"
  rpc_call "$sock" send_key "{\"tabId\":$tab,\"key\":\"enter\"}" >/dev/null || fail "send_key に失敗"
  local seen=""
  for _ in $(seq 1 60); do
    if rpc_call "$sock" get_tab_text "{\"tabId\":$tab}" 2>/dev/null | grep -q "$marker"; then seen=1; break; fi
    sleep 0.25
  done
  [ -n "$seen" ] || fail "煙探知の目印 $marker が 15 秒で出ない（制御 API から駆動できていない）"
  rpc_call "$sock" close_tab "{\"tabId\":$tab}" >/dev/null || fail "煙探知のタブを閉じられない"

  cat <<EOF
state_dir=$state_dir
sock=$sock
pid=$pid
build_id=$(build_id "$state_dir/.sandbox/Orbe.app")
expires_at=$(date -r "$deadline" '+%Y-%m-%d %H:%M')
log=$log
smoke=ok
EOF
  trap - EXIT
}

cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
  start) do_start "$@" ;;
  rpc)
    [ $# -ge 2 ] || usage
    state_dir="$1"; shift
    sock="$state_dir/control.sock"
    [ -S "$sock" ] || { echo "エラー: $sock が無い" >&2; exit 1; }
    rpc_call "$sock" "$@"
    ;;
  reopen)
    [ $# -eq 1 ] || usage
    require_sandbox "$1"
    pid="$(launch_copy "$1" "$1/orbe.log")"
    echo "pid=$pid"
    wait_reopened "$1" "$pid" 30
    ;;
  swap)
    [ $# -eq 2 ] || usage
    require_sandbox "$1"
    require_app "$2"
    # 新しいコピーにも、動いているコピーと同じ綴りの場所を書く。swap-app.py は、場所の綴りが違うと入れ替えない。
    state_dir="$(/usr/libexec/PlistBuddy -c 'Print :LSEnvironment:ORBE_STATE_DIR' "$1/.sandbox/Orbe.app/Contents/Info.plist")"
    # 片付け（stop と期限）と重ならないように、state dir の外でコピーを作る。
    staging=""
    trap '[ -z "$staging" ] || rm -rf "$staging"' EXIT
    clean_up_on_signals
    staging="$(mktemp -d)"
    unattended=0
    if is_unattended "$state_dir/.sandbox/Orbe.app"; then unattended=1; fi
    make_copy "$2" "$state_dir" "$staging/Orbe.app" "$unattended"
    python3 "$LIFECYCLE" swap "$state_dir" "$staging/Orbe.app"
    pid="$(python3 "$LIFECYCLE" pid "$state_dir")"
    echo "pid=$pid"
    # 端末ホストの入れ替え（画面側の上限は 60 秒）と、つなぎ直した端末が追いつくまで（10 秒）を待てる長さ。
    wait_reopened "$state_dir" "$pid" 75
    echo "build_id=$(build_id "$state_dir/.sandbox/Orbe.app")"
    ;;
  stop)
    [ $# -eq 1 ] || usage
    python3 "$LIFECYCLE" stop "$1"
    ;;
  *) usage ;;
esac
