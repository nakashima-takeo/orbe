---
title: リンクを開く
description: 端末・エディター・ハーネス共有の 3 段安全判定（allow / confirm / block）と ⌘ ホバープレビューの契約
updated: 2026-12-31
---

# リンクを開く

端末上の `⌘クリック` で [libghostty](libghostty.md) が送る `OPEN_URL` を安全判定を通して開く仕組み。常に処理済みを返しフォールバックオープナーは使わない。正本は `Sources/Orbe/Core/Links/`（`UntrustedLink`・`UntrustedLinkAlert`）と `Sources/Orbe/Core/LinkHover/`（`LinkHoverFormatter`・`LinkHoverOverlay`・`LinkHoverPlacement`）。

## 由来と共有

- `OPEN_URL` の `unknown`・`osc8`・未知 `kind` は信頼できない入力として判定を通す（libghostty 書き出しの `text`・`html` のみ対象外）。判定は [code](../editor/code.md)・[rendered](../editor/rendered.md)・[harness-stream](../agent/harness-stream.md) と共有する。
- 画面由来リンクのみ、スキームなし絶対パスと `~` 展開パスをローカル扱いとし（未解決の相対パスは block）、非バイナリの通常 HTML をブラウザで開く（OSC 8 HTML はエディタ扱い）。

## 3 段安全判定（`allow` / `confirm` / `block`）

リンク文字列・由来・ローカルホスト名集合・FS 状態のみで決定する。

- **前段フィルタ（block）**: 不可視・制御・行分割・`Default_Ignorable` 文字（`file` は `%00`・復号後含む）、不正形式、host なし web、別ホスト `file`（空・`localhost`・`gethostname` 以外）、実体不在/特殊ファイル、query/fragment 付き `file`（画面由来 HTML とエディター行指定を除く）。
- **ローカルファイル開き先（Launch Services 自動実行の遮断）**:
  - **block**: 転送ファイル（`.webloc`・エイリアス等）、実行形式・アプリバンドル（NUL なし UTF-8 通常ファイル除く）。
  - **allow**: 画像・PDF（型既定アプリ）、テキスト（実行ビット不問・UTF-8 中身判定含む。端末は ⌘⇧E 同一外部エディタ → [layout](../chrome/layout.md)、エディター/ハーネスは Orbe 内だが別 worktree リポジトリ内は git 実行のため **confirm**）、非パッケージフォルダ（Finder）。
  - **confirm**: 未分類ファイル・未知スキームは安全側へ倒す（開き先アプリ提示）。自動タスク実行し得る名前（`.code-workspace`・末尾空白/タブ）は allow でも **confirm** に格上げする。
- **ダイアログ**: 既定キャンセル。block は理由提示とコピーのみ（開く近道なし）。等幅表示で不可視文字は `\u{XXXX}` 可視化。

## ⌘ ホバープレビュー・ポインタ・境界

- `MOUSE_OVER_LINK` の生文字列を浮遊チップへ即時表示（ホバー中 I/O なし）。[code](../editor/code.md)・[pull-request](../editor/pull-request.md)・[rendered](../editor/rendered.md)・[harness-stream](../agent/harness-stream.md) と規則を共有する。
- 2 トーン強調（web は `userinfo@` 除去後の実ホスト名、`file://` は末尾ファイル名を主色）、不可視・Bidi 制御文字の `\u{XXXX}` 強調、LTR 固定、実ホスト名・ファイル名・先頭 `\u{XXXX}` を保護する中央省略で偽装を防ぐ。
- チップは非対話・アニメーションなしでポインタ・トースト・検索バーから退避する。`MOUSE_SHAPE` は端末面最前面所有中のみ適用し、解除時はリセット通知不在でも直前の非リンク形状へ復帰させる。
- クリック判定は同期 I/O。端末リンクは行番号や隣接文字を切り出さず、`link-previews`・`link-osc8` はユーザー設定に従う。
