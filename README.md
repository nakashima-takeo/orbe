<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/logo-dark.svg">
  <img src="docs/assets/logo-light.svg" width="80" alt="Orbe">
</picture>

# Orbe

**AI コーディングエージェントとの並列開発を支える、macOS ネイティブターミナル**

[![CI](https://github.com/nakashima-takeo/orbe/actions/workflows/ci.yml/badge.svg)](https://github.com/nakashima-takeo/orbe/actions/workflows/ci.yml) [![Release](https://img.shields.io/github/v/release/nakashima-takeo/orbe)](https://github.com/nakashima-takeo/orbe/releases/latest) [![macOS 15.7+](https://img.shields.io/badge/macOS-15.7%2B-000000?logo=apple)](#インストール) [![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)

[インストール](#インストール) · [機能](#機能) · [ショートカット](#キーボードショートカット) · [CLI・MCP](#cli-と-mcp) · [開発ドキュメント](docs/README.md)

</div>

Orbe は、作業場所の準備、エージェントの起動、入力待ち・完了の確認をまとめて扱うターミナルです。`⌘⇧X` でブランチや Issue・PR を選ぶか新しいブランチ名を打つと、Git worktree を用意し、エージェントを起動したタブを開けます。複数のプロジェクトを並行して進めるときも、各エージェントの状態を一覧できます。

ターミナルエンジンは [Ghostty](https://ghostty.org) の **libghostty**。Metal で描画し、アプリの UI は SwiftUI / AppKit で実装しています。

<!-- 画像の生成: ORBE_GALLERY=1 swift test --filter DesignGallerySnapshotTests/testRenderGallery
     .preview/gallery/worktree_palette_design{,_light}.png → docs/assets/hero-worktree{,-light}.png
     .preview/gallery/attention_palette{,_light}.png → docs/assets/attention{,-light}.png -->
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/hero-worktree-light.png">
    <img src="docs/assets/hero-worktree.png" width="800" alt="worktree パレット。左にカテゴリのレール、右に本体と新しいブランチの行とブランチの一覧、下にプレビューと起動先のフッターが並ぶ">
  </picture>
  <br>
  <em>⌘⇧X でブランチを選び、Enter で開始。画像は現行 UI にサンプルデータを表示したものです。</em>
</p>

## インストール

配布アプリの対象は **macOS 15.7 以降 / Apple Silicon** です。

1. [最新リリース](https://github.com/nakashima-takeo/orbe/releases/latest)の Assets から `.dmg` をダウンロードします。
2. DMG を開き、`Orbe.app` を「アプリケーション」へドラッグします。

配布アプリは Developer ID 署名・Apple 公証済みです。更新はアプリ内で確認・ダウンロードし、「今すぐ再起動」または「すべて終了」で適用します。自動更新の設定は `⌘,` から変更できます。

最初に起動すると macOS のログイン項目に登録され、以後はログイン時に画面を出さずに起動します（`⌘,` の「ログイン時に起動」で無効にできます）。

### 連携ツールの準備

エージェント CLI は別途インストールし、各 CLI でログインを済ませてください。Orbe はシェルの `PATH` から `claude` / `codex` / `agy` を検出します。エージェントを入れずに通常のシェルとして使うこともできます。

codex は 0.156 以上が必要です。初回の起動時に codex の画面へ「Hooks need review」が出たら、Orbe の hook を承認してください。承認しないと、会話の復元と応答文の取得は使えません。素の `codex` は、デーモンが起動していればデーモン経由で動き、会話の復元・応答文の取得・Orbe の MCP ツールは使えません（0.157 以上の codex はデーモンを既定で起動します）。状態は、0.164 以上の codex なら、hook を承認していなくても、デーモン経由でも表示されます。タブのシェルで codex を手動で起動するときは `codex --no-daemon` を実行します。

Orbe は agy を、コマンド実行などの確認を省く引数（`--dangerously-skip-permissions`）付きで起動します。会話の再開でも付きます。タブのシェルで手動で始めた会話も、Orbe が再開するときは付きます。agy は信頼していないフォルダで起動すると、フォルダを信頼するかを確認するので、agy の画面で応えてください。元のリポジトリを agy で信頼済みなら、Orbe がその worktree の最上位のフォルダで agy を始めるか再開するときは、確認が出ません（agy 1.5.32 以上。agy の起動コマンドを自分で設定しているときを除きます）。ほかの人の PR から作った worktree でも同じで、そこに置かれた hook や MCP サーバーも確認なしで動きます。

| 使いたい機能 | 必要な準備 |
|---|---|
| エージェントの起動・状態表示 | `claude` / `codex` / `agy` のいずれかと、初回案内でのプラグイン導入 |
| ブランチ・worktree の操作 | `git` コマンドが使えること |
| worktree の掃除で PR のマージ状態も確かめる | `origin` が GitHub.com のリポジトリと、[GitHub CLI](https://cli.github.com)（`gh auth login` で認証） |
| `⌘⇧X` のパレットで GitHub の Issue・PR から始める | GitHub.com のリポジトリと、[GitHub CLI](https://cli.github.com)（`gh auth login` で認証） |

### 最初の作業を始める

1. **Orbe を起動**し、表示言語とデフォルトエージェントを選びます。初回案内で、検出済み CLI に[エージェントプラグイン](docs/spec/agent/plugin-package.md)を登録します。
2. **`⌘⇧S` でワークスペースを作成**します。パレット末尾の「＋ 新規ワークスペース」行から作成画面へ入り、既存フォルダを指定するか、リポジトリ URL から `git clone` できます。パレットに名前を打ってからこの行を選ぶと、その名前が作成画面へ引き継がれます。
3. **`⌘⇧X` で worktree パレットを開き**、ブランチ・Issue・PR を選ぶか、新しいブランチ名を打って **Enter**。必要な worktree が用意され、新しいタブでエージェントが起動します。そのまま Enter なら本体のディレクトリで既定のエージェントが開きます。**Tab** で別のエージェントや通常のシェルに、**Shift+Tab** で新しいブランチのベースに切り替えられます。
4. エージェントを複数動かしたら、**Command キーを単独で 2 回押す**（`⌘⌘`）と状態を一覧できます。行を選んで Enter を押すと、そのタブへ移動します。

現在の作業ディレクトリでエージェントを起動するだけなら `⌘⇧C`、エージェントを選んで起動するなら `⌘⇧A` を使います。

## 機能

### worktree の作成から片付けまで

worktree パレットは既存の worktree を再利用し、必要なときだけ新しく作成します。新しいブランチは、前回のベース・既定ブランチ・今のブランチ、または一覧から選んだブランチから切れます。

作業後は同じパレットの左レールの **「掃除」** から、不要になった worktree をまとめて削除できます。使用中・未コミット変更あり・未マージなどの状態を確認して対象を選びます。作成先は既定でリポジトリの隣の `<リポジトリ名>-worktrees/`。`⌘,` の設定から変更できます。詳しくは [worktree パレットの仕様](docs/spec/palette/worktree.md)を参照してください。

### エージェントの状態を見渡す

タブと画面上部に作業中・入力待ち・完了などの状態を表示します。**Attention**（`⌘⌘`）では、作業中・入力待ち・完了のエージェントをワークスペース横断で一覧し、質問や完了メッセージを確認して該当タブへ移動できます。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/attention-light.png">
    <img src="docs/assets/attention.png" width="640" alt="Attention パレット。複数ワークスペースのエージェントについて、作業中・入力待ち・完了の状態、質問や完了メッセージ、経過時間を表示する">
  </picture>
</p>

Orbe が背面にあるときは、macOS のメニューバーから入力待ち・完了を確認できます。見ていないタブでの状態変化は通知音でも知らせます。音の種類・音量・オン／オフはワークスペースごとに設定でき、手持ちの音源も使えます。

状態表示は、各 CLI の hook と、CLI が端末へ送る状態の通知に依存します。通知が届かない tmux の中などでは、`agy` の入力待ちのうち、表示するのは質問への回答待ちだけです。詳しくは [Attention](docs/spec/palette/workspace.md)・[メニューバー](docs/spec/chrome/chrome.md)・[状態報告と通知音](docs/spec/agent/notify.md)を参照してください。

### プロジェクトごとに作業場所を分ける

ワークスペースは、名前・作業ディレクトリ・タブ・設定をまとめる単位です。`⌘⇧S` で切り替えられ、同じ Git worktree のタブは隣り合うグループにまとまり、識別色が付きます。1 タブにつき 1 つの端末を持ち、ドラッグで並べ替え、`⌘R` で名前を変更できます。

`⌘,` でフォント・テーマ・背景の透過・デフォルトエージェントなどを設定できます。これらはアプリ全体の設定を継承しつつ、ワークスペース単位で上書きできます。表示言語（日英）と自動更新はアプリ全体の設定です。

### 再起動後や、閉じたタブから作業を再開する

ワークスペース・タブ・作業ディレクトリは保存され、次回起動時に復元されます。エージェントのセッション ID が記録されていれば、タブを起動するときに各 CLI の再開コマンドで会話を引き継ぎます。通常のシェルは保存されたディレクトリで新しく起動します。

**`⌘⇧T`** では、現在のワークスペースで閉じた会話を一覧し、1 件ずつ再開できます。会話名と自分が送った文で見分けられ、会話名・送った文・CLI 名・フォルダー名で絞り込めます。通常のシェルタブ、セッション ID を取得できなかったエージェント、会話名も送った文も無い会話は並びません。複数セッションの一括復元には `orb session` を使えます。詳しくは [復元の仕様](docs/spec/platform/persistence.md)と[閉じた会話](docs/spec/palette/workspace.md)を参照してください。

### ターミナルの基本操作

zsh では、コマンド・オプション・パスの補完候補を説明付きで表示します。Git ブランチなどの動的候補、利用頻度に応じた並べ替え、日本語 IME との共存に対応しています。

スクロールバック検索（`⌘F`）、フォントサイズ変更、Dark / Light テーマを備え、JetBrains Mono Nerd Font を同梱しています。操作一覧は **`⌘H` のヘルプ**で確認できます。

## キーボードショートカット

`⌘` は Command、`⇧` は Shift です。パレットの基本操作は `↑↓` で選択、Enter で決定、Esc で戻る・閉じる。検索やサブメニューなど、その画面で使える操作はフッターに表示されます。

| キー | 動作 |
|---|---|
| `⌘⇧C` / `⌘⇧A` | デフォルトエージェントを起動 / エージェントを選んで起動 |
| `⌘⌘` | Attention を開く（Orbe が前面のとき、Command 単独を 2 回） |
| `⌘⇧S` | ワークスペースを切り替え・作成 |
| `⌘⇧X` | worktree パレット（ブランチ・Issue・PR から新しいタブ） |
| `⌘T` / `⌘W` | 新しいタブ（shell） / タブを閉じる |
| `⌘⇧T` | 閉じた会話の一覧から再開 |
| `⌘⇧←` / `⌘⇧→` | 前のタブ / 次のタブ |
| `⌘R` | タブの名前を変更 |
| `⌘⇧E` | 現在の作業ディレクトリを GUI エディタで開く |
| `⌘F` | スクロールバックを検索 |
| `⌘,` | 設定を開く |
| `⌘H` | ヘルプを開く・閉じる（Orbe ではこのキーをヘルプに割り当て） |

## CLI と MCP

同梱の **`orb`** で、設定・ワークスペース・タブ・エージェント・セッション履歴を操作できます。Orbe 内のシェルタブでは `PATH` に自動で追加されます。

```bash
orb ws list                     # ワークスペース一覧
orb tab list --json              # タブとエージェント状態を JSON で取得
orb agent spawn                 # デフォルトエージェントを新しいタブで起動
orb session closed              # 閉じたままのエージェントセッションを確認
orb --help                      # コマンド一覧
```

`orb agent prompt` で別タブのエージェントへ指示して応答を待ち、`orb tab text` で端末の表示内容を取得できます。引数・終了コードは [CLI リファレンス](docs/spec/control/cli.md)を参照してください。

Orbe のタブで起こした claude / codex / agy からは、MCP ツールでタブの起動・テキスト取得・入力・エージェントへの指示、ジョブの登録・起動・操作を行えます。設定は不要です。オンボーディングで導入するエージェントプラグインが MCP サーバー（`orbe-agent`）を持ち、アプリに同梱の MCP ブリッジ **`orbe-mcp`** へつなぎます。Orbe の外のターミナルでは、このサーバーはツールを出しません。公開ツールは [制御 API・MCP の仕様](docs/spec/control/api.md)にあります。

開発中は、リポジトリの [`scripts/orbe-mcp.sh`](scripts/orbe-mcp.sh) を MCP クライアントに stdio サーバーの起動コマンドとして登録すると、Orbe を再起動せずにソースからビルドしたブリッジを試せます。既定の接続先は **Orbe Dev** です。

## ソースからビルド

**フル Xcode（Xcode 26 系以上）** を用意してください。Command Line Tools だけではビルドできません。ツールの導入・環境確認は[ビルドガイド](docs/guides/build.md)にまとめています。

```bash
git clone https://github.com/nakashima-takeo/orbe.git
cd orbe
./scripts/build-app.sh
open build/Orbe.app
```

ビルドスクリプトは、SwiftPM が取得したビルド済みの libghostty をリンクし、そのリソースと合わせてアプリのバンドルを生成します。既定の成果物は **Orbe Dev** です。配布版 Orbe と共存し、設定・タブの保存先も分かれます。このスクリプトは、動作確認用に最適化なしでビルドします。常用する場合は `./scripts/install.sh` を実行すると、最適化したビルドが `/Applications/Orbe Dev.app` に入ります。Mac 版の開発には SwiftPM を使い、Xcode プロジェクトファイルはありません。

テストは次のコマンドで実行できます。lint・format の手順も[ビルドガイド](docs/guides/build.md)にあります。

```bash
swift build --build-tests
swift test --skip-build
```

全体構成と機能ごとの仕様は **[開発ドキュメント](docs/README.md)**、テストの考え方は[テストアーキテクチャ](docs/testing/test-architecture.md)を参照してください。不具合・機能要望は [GitHub Issues](https://github.com/nakashima-takeo/orbe/issues)で受け付けています。

## 既知の制限

- **改行を含む貼り付けなどに確認ダイアログは出ません。** 内容によっては貼り付けたコマンドがそのまま実行されるため、貼り付け前に確認してください。
- **Orbe のコマンド補完はローカルの zsh が対象**です。bash / fish、tmux 内、SSH 先は対象外です。
- **会話の再開には各 CLI 側にセッションが残っている必要があります。** 実行中プロセスやシェルの出力履歴を保存・復元する機能はありません。

## ライセンス

[GPL-3.0-or-later](LICENSE)。Copyright (C) 2026 Takeo Nakashima。

第三者ソフトウェアの帰属は [NOTICE](NOTICE)、ライセンス全文は [licenses/](licenses/) を参照してください。`vendor/` 内の第三者由来ファイルは、それぞれのライセンスに従います。
