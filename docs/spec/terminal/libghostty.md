---
title: libghostty の外部契約
description: 固定 SHA で取り込む ghostty ライブラリ（GhosttyKit / GhosttyVt）の変えられない外部境界
updated: 2026-12-31
---

# libghostty の外部契約

固定 SHA で pin する ghostty（MIT）の、Orbe 側では変えられない外部境界。個別 API の正本は pin したヘッダー（`include/ghostty.h`・`include/ghostty/vt/`）。

## 2 層構成と pin

`Package.swift` の `ghosttyRelease`（`ghosttykit-<SHA>`、[build](../../guides/build.md)）で同一コミットから 2 つの xcframework を取り込む。

- **GhosttyKit**（`include/ghostty.h`）: 描画・入力変換・検索・リンク検出。`Orbe` 本体がリンクし外部端末画面のみ使う。
- **GhosttyVt**（`include/ghostty/vt/`）: ヘッドレス VT。`OrbeTerminalHost` とテストのみリンクし本体はリンクしない。重複シンボル回避のため C API のみ公開する。

## プロセス・環境・スレッド境界

- **ABI 非安定**: alpha かつ C ABI 非安定のため、固定 SHA pin と 2 層同一コミットを必須とする。
- **`environ` と起動引数**: `ghostty_init` 時点の `environ` をコピーせず参照し続けるため初期化後に環境変数を変更しない。`argv[0]` のみ渡し AppKit 引数誤検出を防ぐ。
- **リソース・起動・破棄**: バンドル内 `terminfo` 相対検出で `.app` 自己完結し、macOS は `login`（setuid root）経由で起動する。surface 破棄は main 固定（CVDisplayLink と CoreVideo のデッドロック回避）。
- **cwd とタブ環境**: OSC 7 は `localhost` / `gethostname` 一致のみ受理（`:` 含むホスト名は非対応）。タブ環境は `GHOSTTY_BIN_DIR` → `GHOSTTY_SHELL_FEATURES` → host 指定上書き → シェル統合 `path` 追記の順。

## 外部の端末画面（`ghostty_surface_external_s`）

PTY を [端末ホスト](host.md) へ委譲する surface の契約。

- **応答分担**: 出力内問い合わせは PTY 側 GhosttyVt のみ応答する。クリップボード（OSC 52/5522）のみ surface が応答しコピーは `GHOSTTY_TERMINAL_OPT_CLIPBOARD_EXTERNAL` で無視する。
- **非 main 直列供給**: 出力・snapshot・パスワード入力状態・終了は起きた順に非 main から渡す（`ghostty_app_tick` 自己デッドロック回避）。破棄前に供給を止め完了まで main で `ghostty_app_tick` を回す。
- **コールバック規律**: PTY 向けコールバックと `ghostty_surface_flush_input` はロック保持のまま surface スレッドから呼ばれ得るため、即コピーして戻り surface API や PTY 書き込み待ちをしない。
- **サイズ・画像・snapshot**: サイズ反映は PTY 通知と同一ロック内で後から行われる。ファイル/共有メモリ画像は開かず削除もしない。画面消去（⌘K）・初期化は PTY 側へ通知。snapshot 互換は同一コミット間のみで出力由来状態のみ復元。`ghostty_launch_new` は画面側 main で呼ぶ。

## シグナル・読み取り・検索・フォント

- **in-band 境界**: `action_cb` は標準 OSC/CSI/リンクのホワイトリストのみ露出（未知 OSC・APC・DCS・OSC 7501 等の内部 OSC は非露出）。`OPEN_URL` は由来 `kind` を持つが `MOUSE_OVER_LINK` / `MOUSE_SHAPE` は持たない（[links](links.md)）。
- **クリップボード**: OSC 52/5522 は専用コールバック経路で、`clipboard-read = deny` は mode 5522 パスワード付き read も先に拒否する（[core](core.md)）。
- **out-of-band**: `ghostty_surface_read_text`（`SCREEN` で全スクロールバック取得可）と `ghostty_surface_text` / `key` で能動読み書きできる（[api](../control/api.md)）。
- **検索とフォント**: 検索通知は探索完了を知らせず総数 0 は途中・中断でも届き、ASCII 大小差のみでは再検索されない（[core](core.md)）。埋め込み JetBrainsMono / Symbols Nerd Font fallback は surface のみ有効で、fallback 順は描画順でプロセス内共有される。
