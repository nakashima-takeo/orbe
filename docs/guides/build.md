---
title: ビルド手順
description: Orbe.app の生成・開発版入れ替え・チャネル・バージョン pin・iPhone アプリ・lint / format
updated: 2027-01-02
---

# ビルド手順

## 前提ツール

- **フル Xcode（26 系以上、必須）**: Swift ツールチェーンと `app/Orbe.icon` 用 `actool` に必要（CLT のみ不可、`xcode-select -p` で確認）。
- **mise**: `mise.toml` 固定の SwiftLint / CI 用 Swift 管理（`brew install mise && mise install`）。

## ビルドと起動

```bash
git clone https://github.com/nakashima-takeo/orbe.git && cd orbe
./scripts/build-app.sh
open build/Orbe.app
```

- `build-app.sh` は既定で **debug** の `build/Orbe.app` を生成（`-c debug|release` 指定可、出力先同一）。`debug` は `swift build --build-tests` と成果物を共有し、`release` は常用開発版（`install.sh`）・公開版（`release-app.sh`）・速度計測で使う。
- `git worktree` でも準備不要で、ghostty 配布物は初回取得後に SwiftPM キャッシュへ残る。
- 1 state dir あたり同時 1 プロセスのみ。常用起動中の検証は `scripts/sandbox-run.sh start` で `ORBE_STATE_DIR` 隔離起動する（`.claude/skills/sandbox-run/SKILL.md`）。`.build/debug/Orbe` 直接起動は端末ホスト不在で端末を開けない。

### 開発版の入れ替え

- `./scripts/install.sh` は release ビルド生成後、`scripts/sandbox-run.sh start --unattended` で画面を出さずに隔離起動を確認し、`scripts/swap-app.py` で `/Applications/Orbe Dev.app` を入れ替え再起動する。ビルド・起動確認・後片付けのいずれかが失敗すれば常用版を変えず終了する。
- 更新終了経路のためシェルは止まらず、未保存文書・稼働中ハーネス・ジョブがあれば確認が出る。実行元から切り離して進むため Orbe Dev 内タブからも実行可（ログは state dir の `swap.log`）。

### ビルドチャネル（`ORBE_CHANNEL`）と隔離起動

`ORBE_CHANNEL`（厳密一致 `release` のみ release、既定 `dev`）を唯一のチャネル入力とし、release 正本（`Info.plist`・`Orbe.icon`・`agent-plugin/`）から dev 差分を導出する（`release-app.sh` のみ `release`）。最適化構成（`-c`）はチャネルから独立し、常用開発版は dev チャネルの release ビルド。

| 項目 | `dev`（既定） | `release` |
|---|---|---|
| `CFBundleIdentifier` | `dev.orbe.app.dev` | `dev.orbe.app` |
| 表示名 / Home | Orbe Dev / `~/orbe-dev/` | Orbe / `~/orbe/` |
| プラグイン・MCP | `orbe-agent-dev` | `orbe-agent` |
| Swift 定義 / アイコン背景 | なし / アンバー | `-DORBE_RELEASE` / 白・紫 |
| `OrbeCloudflareClientID`（[中継の設置](../spec/control/relay-setup.md#設置)に使う） | 開発版用の ID | なし（設置を選べない） |

- `-DORBE_RELEASE` 判定を `OrbePaths.channel` へ集約し、state dir・ソケット・登録済みハーネスプラグイン・UserDefaults・端末ホスト・非バンドル CLI を完全分離する。ログイン項目の初回自動登録は `release` のみ（`dev` は手動 → [chrome/layout](../spec/chrome/layout.md)）。
- `scripts/sandbox-run.sh` はコピーへ `ORBE_STATE_DIR` を埋め込み `dev.orbe.app.sandbox` で隔離起動する（承認／無人 `--unattended` は `Info.plist` 引継ぎ、`-ApplePersistenceIgnoreState YES` で OS 復元抑止）。隔離時はログイン項目・ハーネスアダプタ自動導入・プラグイン自動更新を行わない。

### リソース解決

`build-app.sh` は ghostty リソース（`ghostty` / `terminfo` / フォント）・tree-sitter 文法 16 個・ヘルパー（`OrbeTerminalHost.app`・`orbe-terminal-host-launcher`）・同梱 CLI（`orb` / `orbe-mcp` / `orbe-report` / `orbe-request`）・中継のプログラム（`relay/`）を `.app` 内へ配置し自己完結させる。テストは `.build/debug` へ明示注入する。

## バージョン pin と更新

### libghostty（`nakashima-takeo/ghostty`）

API 非安定のため `Package.swift` の `ghosttyRelease`（タグ `ghosttykit-<40桁SHA>`）で固定し、fork Release の `GhosttyKit.zip` / `GhosttyVt.zip` を `binaryTarget` で取り込む。改造は上流版ブランチへ積み fork `main` は配布生成のみ。モジュールキャッシュ事故防止のため checksum/path を全ターゲット C 定義へ注入する。

**pin 更新手順**:
1. 改造ブランチを push し手元 `gh` 認証でタグ `ghosttykit-<SHA>` を作成。
2. `gh workflow run orbe-ghosttykit.yml --repo nakashima-takeo/ghostty --ref main -f ghostty_sha=<SHA>` で不変 Release と `.sha256` を生成。
3. `Package.swift` の `ghosttyRelease` と checksum 2 件を更新。依存・同梱物・fork 構成変更時は `NOTICE`・`licenses/`・fork 側 `orbe/NOTICE` を対で更新する（本体 GPL-3.0-or-later、`vendor/` は上流維持）。

**手元改造検証**: `git clone --no-tags` で取得・改造し `orbe/build.sh` と `orbe/verify/check.sh` 通過後に `Package.swift` を一時的に `binaryTarget(name:path:)` へ差し替える（未コミット維持・比較時は別パス配置。Metal Toolchain と適合 Zig 必須）。

### tree-sitter と文法

- **`tree-sitter`（`exact: "0.26.11"`）**: 0.26.12〜0.27.0 は大ファイル（UTF-16 含む）で全体 ERROR 化する退行があり 0.27 以降は上流 `Package.swift` も無い。更新時は 1MB 級 UTF-16 解析・全 query・16 文法一致を確認する。
- **`exact` 固定文法**: `javascript` / `css` / `python` / `yaml` は後続版の cwd 相対 `fileExists` 分岐でリンク失敗するため、`tree-sitter-swift`（`exact: "0.7.3-with-generated-files"`）は SemVer プレリリース扱いで `from:` が素タグへ落ちるため固定。

## iPhone アプリ

`ios/OrbeMobile.xcodeproj` を、iOS 27 の SDK を含む Xcode 27 でビルドする。シミュレーターで動かすだけなら、署名の設定は要らない。

```bash
scripts/ios-app.sh run [<画面>]                  # ビルドして開く。画面の名前を省くと、見本ではなく、登録した Mac に接続する
scripts/ios-app.sh build                         # アプリと自動テストのビルドだけ。シミュレーターは起動しない
scripts/ios-app.sh test                          # 自動テスト（画面を操作するテストを含む）
scripts/ios-app.sh shots <フォルダー> [<画面>…]  # 見本の画面を撮る。画面の名前を省くと、すべて撮る
scripts/ios-app.sh install [<iPhone の名前>]     # ビルドして、つないだ iPhone に入れて開く。準備は iphone.md
```

- **専用の端末**: シミュレーターの端末は、作業場ごとに `Orbe <作業場のフォルダー名>` を使い、無ければ作る。共有すると、別の作業場のビルドが、確認中のアプリを上書きするため。作業場を消すときは `xcrun simctl delete "Orbe <作業場のフォルダー名>"` で消す。
- **端末の終了**: `test` と `shots` は、終わると端末を終了する（起動したままだと CPU とメモリを使うため）。`run` は起動したままにし、終了のコマンドを表示する。`run` で確認している間は、同じ端末を使う `test` と `shots` を実行しない。
- **署名のチーム**: `install` は、この Mac の「Apple Development」証明書からチーム ID を得る。リポジトリに書かないためで、証明書のチームが複数あるときは `ORBE_IOS_TEAM` で選ぶ。Xcode でプロジェクトを開くと、`project.pbxproj` にチーム ID が書き込まれることがある。コミットに入れない。
- **検証の分担**: 自動テストと画面の撮影は、CI の `ios-app` が実行する。シミュレーターは負荷が高く、同じ Mac で並行する作業を遅くするため、手元では `test` と `shots` を実行せず、`build` が通ることだけを確かめ、結果は CI のログと artifact で読む。
- **CI**（[`ios.yml`](../../.github/workflows/ios.yml)）: アプリに関わるファイルを変えた PR と `main` への push で、`build`・`test`・`shots` を実行する。撮った画面を artifact `ios-screenshots` に、テストの結果（キーボードを出した画面の画像を含む）を `ios-test-result` に残す。
- **CI の Xcode**: `ios.yml` の `DEVELOPER_DIR` で指定し、SDK と同じ版の iOS シミュレーターがランナーに入っているもののうち、最も新しい版を選ぶ。手元の Xcode のほうが新しいときも、CI の版に無い API は使わない。

```bash
gh run download <実行の ID> --name ios-test-result --dir build/ios/test.xcresult
xcrun xcresulttool export attachments --path build/ios/test.xcresult --output-path build/ios/attachments
```

## lint・format

- lint / format: `mise exec -- swiftlint lint --strict --quiet` / `swift format lint --strict --recursive Sources Packages Tests ios Package.swift`（整形 `--in-place`）。フックは `lefthook install`。
- CI（`.github/workflows/ci.yml`）は Linux で lint・format・Python テスト、macOS で build・test を実行（iPhone アプリの build・test は `ios.yml`）。`swift format` 差分時は `mise.toml` の版に合わせる。
