#!/usr/bin/env bash
# Orbe.app を生成する（自己署名・自己完結）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Orbe.app"

# --- チャネル: 唯一の入力を一度だけ解決し、identity・Swift 定義・アイコン・エージェントプラグイン名を
# 全てここから導出する ---
# 既定は dev（build-app.sh 直叩き・素の swift build）。release-app.sh だけが ORBE_CHANNEL=release を立てる。
# dev は本番と別 identity の「Orbe Dev」として共存し、bundle id 由来の state dir・control.sock・
# UserDefaults が自動で分かれる。成果物パスは build/Orbe.app 固定（見分けはインストール先の
# ファイル名と CFBundleName が担うため、ここを改名しても寄与しない）。
# release の値は app/Info.plist（identity）と app/agent-plugin（プラグイン名）がそのまま持つ（＝SSOT）。
# ここで導出するのは dev の分だけ。
SRC_PLUGIN_NAME="orbe-agent"  # app/agent-plugin が名乗る名前（＝release の値）
CHANNEL="${ORBE_CHANNEL:-dev}"
if [ "$CHANNEL" != "release" ]; then
  BUNDLE_ID="dev.orbe.app.dev"
  APP_NAME="Orbe Dev"
  PLUGIN_NAME="${SRC_PLUGIN_NAME}-dev"
fi

echo "==> swift build -c release"
# release チャネルだけが -DORBE_RELEASE を焼く（読むのは `OrbePaths.channel` だけ）。
# release 側をオプトインにするのは、素の `swift build`（scripts/orbe-mcp.sh が叩く）が
# フラグ差分で再コンパイルしても dev のままになるようにするため。dev をオプトインにすると、そこで
# .build/release のバイナリが静かに本番 identity へ落ちる。
REL_DEFINE=()
[ "$CHANNEL" = "release" ] && REL_DEFINE=(-Xswiftc -DORBE_RELEASE)
swift build -c release ${REL_DEFINE[@]+"${REL_DEFINE[@]}"} --package-path "$ROOT"
# GhosttyKit の zip（xcframework と、.app へ同梱する share・フォント）を SwiftPM が展開した先。root package の
# identity はディレクトリ名を小文字にしたもので、上の --package-path に渡した $ROOT から決まる。
GHOSTTYKIT="$ROOT/.build/artifacts/$(basename "$ROOT" | tr '[:upper:]' '[:lower:]')/GhosttyKit"
for F in share/ghostty share/terminfo fonts/JetBrainsMonoNerdFont-{Regular,Bold,Italic,BoldItalic}.ttf; do
  [ -e "$GHOSTTYKIT/$F" ] || { echo "エラー: GhosttyKit の $F が見つからない ($GHOSTTYKIT)。swift build 済みか確認せよ" >&2; exit 1; }
done

echo "==> バンドル生成: $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/.build/release/Orbe" "$APP/Contents/MacOS/Orbe"
mkdir -p "$APP/Contents/Resources/bin"
cp "$ROOT/.build/release/orbe-report" "$APP/Contents/Resources/bin/orbe-report"  # エージェント hook が env パスで指す状態報告 CLI（署名対象）
cp "$ROOT/.build/release/orbe-cli" "$APP/Contents/Resources/bin/orb"  # Orbe 構成 CLI（bare `orb` へ改名・タブの PATH で解決・署名対象）
cp "$ROOT/.build/release/orbe-mcp" "$APP/Contents/Resources/bin/orbe-mcp"  # MCP ブリッジ（プラグインの MCP シムが env パスで指す・署名対象）
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"
# identity は app/Info.plist が SSOT（＝release の値）。dev チャネルのときだけ導出値で上書きし、
# 別アプリとして共存させる。CFBundleExecutable は Orbe のまま（実行体名を変えるとバイナリ配置と
# rpath 追加まで波及するのに、見分けには寄与しない）。SUFeedURL 等の Sparkle 鍵も残す
# （dev で更新機構を意図的にテストする経路が起動ゲートごと保たれる）。
if [ "$CHANNEL" != "release" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_NAME" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $APP_NAME" "$APP/Contents/Info.plist"
fi
# Sparkle.framework（アプリ内アップデート）を同梱する。SwiftPM の binary artifact（xcframework）の
# macOS slice を Frameworks へコピーし（cp -R で Versions/ の symlink 構造を保持）、実行ファイルに
# @rpath 解決先を足す（重複追加は otool で冪等ガード）。
SPARKLE_FW="$(echo "$ROOT"/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-*/Sparkle.framework)"
[ -d "$SPARKLE_FW" ] || { echo "エラー: Sparkle.framework が見つからない ($SPARKLE_FW)。swift build 済みか確認せよ" >&2; exit 1; }
mkdir -p "$APP/Contents/Frameworks"
cp -R "$SPARKLE_FW" "$APP/Contents/Frameworks/Sparkle.framework"
if ! otool -l "$APP/Contents/MacOS/Orbe" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Orbe"
fi
# git 短縮 SHA を build-id として刻む（検証インスタンスが鮮度を名乗るため。dirty なら +）。
BUILD_ID="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
git -C "$ROOT" diff --quiet 2>/dev/null || BUILD_ID="$BUILD_ID+"
/usr/libexec/PlistBuddy -c "Add :OrbeBuildID string $BUILD_ID" "$APP/Contents/Info.plist"
# macOS が許可の理由の文を OS の言語で読むため、日英の InfoPlist.strings を同梱して構文を検証する。
copy_info_strings() {
  local source="$1" resources="$2" lang strings_file
  for lang in en ja; do
    cp -R "$source/${lang}.lproj" "$resources/"
    strings_file="$resources/${lang}.lproj/InfoPlist.strings"
    [ -f "$strings_file" ] || { echo "エラー: $source/${lang}.lproj/InfoPlist.strings が見つからない" >&2; exit 1; }
    plutil -lint -s "$strings_file" >&2 || { echo "エラー: $source/${lang}.lproj/InfoPlist.strings の構文が不正" >&2; exit 1; }
  done
}
copy_info_strings "$ROOT/app" "$APP/Contents/Resources"
cp "$ROOT/app/orbe-defaults.conf" "$APP/Contents/Resources/orbe-defaults.conf"
cp -R "$ROOT/app/zsh" "$APP/Contents/Resources/zsh"  # zsh 補完の ZDOTDIR shim（.zshenv + orbe-completion.zsh。GUI が ZDOTDIR をここへ向ける・署名対象）
cp "$ROOT/app/completion-engine.js" "$APP/Contents/Resources/completion-engine.js"  # JSC 補完エンジン（inshellisense runtime + curated withfig spec の prebuilt バンドル・署名対象）
cp -R "$ROOT/app/file-icons" "$APP/Contents/Resources/file-icons"  # エディター面のファイルのアイコン（Catppuccin Icons の Mocha と Latte の SVG と対応表・scripts/gen-file-icons.py で生成）
# 整形表示の殻のページ（`RenderedPage` が読む）。1 つでも欠けると、整形表示を持たないアプリが黙って出荷されるので、ここでビルドを失敗させる。
cp -R "$ROOT/app/rendered-view" "$APP/Contents/Resources/rendered-view"
for name in index.html rendered.css rebuild.js remote.js view.js position.js find.js picture.js; do
  [ -f "$APP/Contents/Resources/rendered-view/$name" ] || {
    echo "エラー: rendered-view/$name が見つからない" >&2
    exit 1
  }
done
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE"    # Orbe 自身のライセンス (GPL-3.0-or-later)
cp "$ROOT/NOTICE" "$APP/Contents/Resources/NOTICE"      # 第三者の帰属表示
cp -R "$ROOT/licenses" "$APP/Contents/Resources/licenses"  # 第三者ライセンス全文（OFL-1.1 等は全文同梱が要求される）
# tree-sitter の queries（色付けの規則）。SwiftPM が文法ごとに資源バンドルへ写したものを Resources 直下へ並べ、
# `LanguageRegistry` が `BundledResources.root` 直下から解く。16 個（文法 14 パッケージ・TypeScript と
# Markdown は 2 つずつ）揃わなければ色の無いエディターが黙って出荷されるので、ここで落とす。
cp -R "$ROOT"/.build/release/TreeSitter*.bundle "$APP/Contents/Resources/"
QUERY_BUNDLES="$(find "$APP/Contents/Resources" -maxdepth 1 -name 'TreeSitter*.bundle' | wc -l | tr -d ' ')"
if [ "$QUERY_BUNDLES" != "16" ]; then
  echo "エラー: tree-sitter の queries バンドルが 16 個でない ($QUERY_BUNDLES)。swift build -c release が全文法を焼いたか確認せよ" >&2
  exit 1
fi
# 上流の代わりに持つ queries（queries/<文法>/<ファイル>）は Orbe 自身の資源バンドル。無ければ色が黙って欠けたまま
# 出荷されるので、ここで落とす。
cp -R "$ROOT/.build/release/Orbe_OrbeEditorCore.bundle" "$APP/Contents/Resources/"
ORBE_QUERIES="$(find "$APP/Contents/Resources/Orbe_OrbeEditorCore.bundle" -path '*/queries/*.scm' | wc -l | tr -d ' ')"
if [ "$ORBE_QUERIES" != "1" ]; then
  echo "エラー: Orbe の queries が 1 個でない ($ORBE_QUERIES)。swift build -c release が Orbe_OrbeEditorCore.bundle を焼いたか確認せよ" >&2
  exit 1
fi
# アプリアイコン: Icon Composer の app/Orbe.icon を actool でコンパイルし、
# Assets.car（macOS 26+ の light/dark 外観切替）と Orbe.icns（macOS 26 未満のフォールバック）を
# 同時生成して Resources へ出力する。Info.plist は CFBundleIconName=Orbe で参照する。
# dev チャネルは temp コピーの icon.json で背景 fill だけをアンバー系へ差し替え、Dock で本番
# （白/紫）と一目で見分けられるようにする。glyph.svg は共有＝アートワークの SSOT は 1 つのまま。
ICON_SRC="$ROOT/app/Orbe.icon"
if [ "$CHANNEL" != "release" ]; then
  ICON_SRC="$(mktemp -d)/Orbe.icon"
  cp -R "$ROOT/app/Orbe.icon" "$ICON_SRC"
  python3 - "$ICON_SRC/icon.json" <<'PY'
import json, sys
path = sys.argv[1]
icon = json.load(open(path))
icon["fill"] = {
    "linear-gradient": [
        "srgb:1.00000,0.90196,0.70196,1.00000",
        "srgb:0.98039,0.72549,0.30196,1.00000",
    ]
}
icon["dark"]["fill"] = {
    "linear-gradient": [
        "srgb:0.32157,0.20000,0.05098,1.00000",
        "srgb:0.15294,0.09412,0.02745,1.00000",
    ]
}
json.dump(icon, open(path, "w"), indent=2)
PY
fi
xcrun actool "$ICON_SRC" \
  --compile "$APP/Contents/Resources" \
  --app-icon Orbe \
  --output-partial-info-plist "$(mktemp -d)/orbe-icon-partial.plist" \
  --platform macosx --minimum-deployment-target 15.7 \
  --errors --warnings --output-format human-readable-text >/dev/null
# 端末ホスト。Orbe が終わっても残り、許可の判定も続くよう、独立したアプリとして同梱する。
# ID・表示名・版は、チャネルの上書きが済んだ Orbe の Info.plist から導く。
HOST="$APP/Contents/Helpers/OrbeTerminalHost.app"
mkdir -p "$HOST/Contents/MacOS" "$HOST/Contents/Resources"
cp "$ROOT/.build/release/orbe-terminal-host" "$HOST/Contents/MacOS/orbe-terminal-host"
cp "$ROOT/app/terminal-host/Info.plist" "$HOST/Contents/Info.plist"
derive_host_info() {
  local key="$1" suffix="${2:-}" value
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$APP/Contents/Info.plist")"
  /usr/libexec/PlistBuddy -c "Add :$key string $value$suffix" "$HOST/Contents/Info.plist"
}
derive_host_info CFBundleIdentifier .terminal-host
derive_host_info CFBundleName " Terminal Host"
derive_host_info CFBundleDisplayName " Terminal Host"
derive_host_info CFBundleShortVersionString
derive_host_info CFBundleVersion
derive_host_info LSMinimumSystemVersion
copy_info_strings "$ROOT/app/terminal-host" "$HOST/Contents/Resources"
cp "$APP/Contents/Resources/Orbe.icns" "$HOST/Contents/Resources/Orbe.icns"  # 許可の画面に出る
cp "$ROOT/.build/release/orbe-terminal-host-launcher" "$APP/Contents/Helpers/orbe-terminal-host-launcher"  # Orbe が端末ホストを起動するときに実行する（署名対象）
cp -R "$GHOSTTYKIT/share/ghostty" "$APP/Contents/Resources/ghostty"
# themes は ghostty stock を同梱せず Orbe 自前の 2枚のみ（テーマは Auto/Dark/Light の外観スイッチで、
# 端末色はこのペアに固定。ghostty の named theme 解決はこのディレクトリを見るため 2 枚は必須）。
rm -rf "$APP/Contents/Resources/ghostty/themes"
mkdir -p "$APP/Contents/Resources/ghostty/themes"
cp "$ROOT/app/themes/OrbeDark"  "$APP/Contents/Resources/ghostty/themes/OrbeDark"   # Orbe 自前 named theme（dark）
cp "$ROOT/app/themes/OrbeLight" "$APP/Contents/Resources/ghostty/themes/OrbeLight"  # Orbe 自前 named theme（light）
cp -R "$GHOSTTYKIT/share/terminfo" "$APP/Contents/Resources/terminfo"
PKG="$APP/Contents/Resources/agent-plugin"
cp -R "$ROOT/app/agent-plugin" "$PKG"  # エージェントプラグイン（各 CLI へ自動導入する配布物）
"$ROOT/scripts/assemble-codex-plugin.sh" "$PKG" "$SRC_PLUGIN_NAME"  # codex 専用のディレクトリ（codex/<name>/）を完成させる
# プラグイン名（marketplace 名＝plugin 名＝MCP サーバー名＝plugins/<name>/・codex/<name>/ のディレクトリ名）を
# dev チャネルだけ焼き直す。
# claude / codex / agy はどれも名前で 1 枠を取るため、名前を分けないと dev と release が枠を奪い合う
# （agy は marketplace を持たず plugin.json の name だけで枠とステージ先が決まる）。1 つの名前を
# パッケージの全出現箇所へ通し、3 CLI が同一の規則で分かれるようにする。
if [ "$CHANNEL" != "release" ]; then
  python3 - "$PKG" "$SRC_PLUGIN_NAME" "$PLUGIN_NAME" <<'PY'
import json, os, sys
pkg, old, name = sys.argv[1], sys.argv[2], sys.argv[3]
for root in ("plugins", "codex"):
    os.rename(f"{pkg}/{root}/{old}", f"{pkg}/{root}/{name}")


def edit(rel, fn):
    p = os.path.join(pkg, rel)
    with open(p) as f:
        d = json.load(f)
    with open(p, "w") as f:
        json.dump(fn(d), f, indent=2, ensure_ascii=False)


def claude_marketplace(d):
    d["name"] = name
    d["plugins"][0]["name"] = name
    d["plugins"][0]["source"] = f"./plugins/{name}"
    return d


def codex_marketplace(d):
    d["name"] = name
    d["plugins"][0]["name"] = name
    d["plugins"][0]["source"]["path"] = f"./codex/{name}"
    return d


def rename_mcp_server(d):
    d["mcpServers"] = {name: d["mcpServers"][old]}
    return d


edit(".claude-plugin/marketplace.json", claude_marketplace)
edit(".agents/plugins/marketplace.json", codex_marketplace)
edit(f"plugins/{name}/plugin.json", lambda d: {**d, "name": name})
for rel in (f"plugins/{name}/.claude-plugin/plugin.json", f"codex/{name}/.codex-plugin/plugin.json"):
    edit(rel, lambda d: rename_mcp_server({**d, "name": name}))
edit(f"plugins/{name}/mcp_config.json", rename_mcp_server)
edit(f"plugins/{name}/hooks.json", lambda d: {name: d[old]})
PY
  # 焼き漏れガード: 旧名トークンが 1 つでも残っていたら build を落とす。名前を持つ field を後から
  # 足したとき、dev パッケージが静かに release の枠へ混ざるのを防ぐ（`orbe-agent-` で始まる出現
  # ＝新名とシムのファイル名は除外する）。
  if grep -rqE "${SRC_PLUGIN_NAME}([^-]|\$)" "$PKG"; then
    echo "エラー: dev パッケージに旧プラグイン名が残っている" >&2
    grep -rnE "${SRC_PLUGIN_NAME}([^-]|\$)" "$PKG" >&2
    exit 1
  fi
fi
# 本文プライマリの JetBrains Mono を4スタイル同梱（bold/italic を設計字形で決定論解決）。Regular はタブの状態アイコンにも使う。
cp "$GHOSTTYKIT/fonts/JetBrainsMonoNerdFont-Regular.ttf" "$APP/Contents/Resources/JetBrainsMonoNerdFont-Regular.ttf"
cp "$GHOSTTYKIT/fonts/JetBrainsMonoNerdFont-Bold.ttf" "$APP/Contents/Resources/JetBrainsMonoNerdFont-Bold.ttf"
cp "$GHOSTTYKIT/fonts/JetBrainsMonoNerdFont-Italic.ttf" "$APP/Contents/Resources/JetBrainsMonoNerdFont-Italic.ttf"
cp "$GHOSTTYKIT/fonts/JetBrainsMonoNerdFont-BoldItalic.ttf" "$APP/Contents/Resources/JetBrainsMonoNerdFont-BoldItalic.ttf"
cp "$ROOT/app/JuliaMono-Regular.ttf" "$APP/Contents/Resources/JuliaMono-Regular.ttf"  # 記号の広カバレッジ（v0.63.2。font-family には入れず起動時 .process 登録で discovery の候補にする。ghostty が持つ 0.055 は SVG テーブルでカラーフォント判定され discovery に拒否されるため使わない）
cp "$ROOT/app/NotoColorEmoji-sbix.ttf" "$APP/Contents/Resources/NotoColorEmoji-sbix.ttf"  # タブタイトルのカラー絵文字（CBDT→sbix 変換済み・scripts/convert-noto-emoji-sbix.py で生成・TitleGlyphs がファイル直ロード）

echo "==> 自己署名 (ad-hoc)"
codesign --force --deep --sign - "$APP"

echo "==> 完了: open '$APP'"
