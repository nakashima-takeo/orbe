---
title: libghostty の外部契約
description: 固定 SHA で焼いて取り込む ghostty のターミナルライブラリ（MIT）。Orbe の実装が乗る、変えられない境界
updated: 2026-12-30
---

# libghostty の外部契約

ghostty のターミナル描画ライブラリ。MIT ライセンスで、Orbe は固定 SHA で焼いた xcframework を SwiftPM の `binaryTarget` で取り込んでいる。この文書が記すのは Orbe の実装が乗る**外部契約——Orbe 側では変えられない境界**のみ。

## API は 2 層

- **surface 埋め込み API**（`include/ghostty.h`）: NSView を渡すと libghostty が Metal で GPU 描画し、PTY/shell 起動・VT パース・フォント整形・検索・リンク検出まで内部で行う。host が担うのは chrome（ウィンドウ/タブ/設定/action 処理）だけ。**Orbe はこちらを採用**。
- **libghostty-vt**（`include/ghostty/vt.h`）: VT パースのみ。描画・PTY は自前で持つことになる。

## 性質

- **起動引数の範囲。** `ghostty_init` は受け取った `argv` から CLI アクションを検出する。Orbe は実行ファイルのパス `argv[0]` だけを渡し、AppKit 向けの設定を含むアプリの起動引数を検出対象から除外する。
  コマンド未指定のタブでは、macOS 版 libghostty はアカウントのログインシェルを既定とする。親 PID が 1 または `GHOSTTY_MAC_LAUNCH_SOURCE=app` ならデスクトップ起動と判定する。それ以外では、`argc > 1` または `TERM_PROGRAM` が非空のときに限り、`SHELL` を優先する。典拠は pin した ghostty の `src/os/desktop.zig`・`src/config/Config.zig`。
- **alpha・C API 非安定。** ヘッダ自身が「汎用 embedding 向けに安定化されていない／唯一の利用者は公式 macOS app」と明言している。union/struct タグがヘッダと `.a` で不一致だと、コンパイルが通っても実行時メモリ破壊を起こしうる。main 追従ではなく固定 SHA pin にしているのはこの性質への対処。
- **リソース自動検出。** shell-integration / themes / terminfo を実行体からの相対で検出する（`Contents/Resources/terminfo/78/xterm-ghostty` をセンチネルに climb）。これが在れば `GHOSTTY_RESOURCES_DIR` は不要で、`.app` は自己完結する。
- **`ghostty_init` の時点の環境変数の配列（`environ`）を、コピーを取らずに参照し続ける。** 設定の読み込み・テーマの探索・タブの起動は、この配列を読む。host は、`ghostty_init` の後に環境変数を変えない——libc が配列を再確保するか要素を詰めるので、libghostty が解放された領域や配列の外を読み、クラッシュしうる。典拠は pin した ghostty の `src/main_c.zig`・`src/global.zig`。
- macOS では `login`（setuid root）経由で shell を起動する。
- cwd はシェルが OSC 7 で報告した値（`terminal.getPwd()`）に依存する。ホスト名がこのマシンのもの（`localhost` か `gethostname` の値）でない報告は捨てられ、cwd は更新されない。`:` はポート番号の区切りと読まれるので、ホスト名に `:` を含む Mac（MAC アドレスがホスト名になっている場合など）では、シェル統合の報告も捨てられ、cwd はタブを開いたときのフォルダのままになる。典拠は pin した ghostty の `src/termio/stream_handler.zig`・`src/os/uri.zig`。
- **surface の破棄は main で行う。** 破棄は画面の同期（CVDisplayLink）を止める。CoreVideo 自身も、ディスプレイのスリープ復帰や構成の変更のときに、main で同期を止めて再開する。ほかのスレッドでの停止がこれと重なると、停止が終わらず、アプリごと固まりうる。典拠は pin した ghostty の `src/renderer/DisplayLink.zig`。
- **タブの環境は、host プロセスの環境を土台に決まった順で組み立てる。** 典拠は pin した ghostty の `src/termio/Exec.zig`・`src/termio/shell_integration.zig`。
  1. 実行体のディレクトリを `GHOSTTY_BIN_DIR` に入れ、PATH の末尾にも足す。
  2. 有効なシェル統合の機能（config `shell-integration-features`）を `GHOSTTY_SHELL_FEATURES` に入れる。有効な機能が 1 つも無ければ設定しないので、host プロセスの環境に値があれば、それがそのままタブへ渡る。同梱の nushell 統合は、この変数が無いと `ssh` と `sudo` をエラーにする（空なら動く）。
  3. host が surface に渡した環境変数で上書きする。host が PATH を渡せば、1 で足した分は残らない。
  4. シェルが起動し、`GHOSTTY_SHELL_FEATURES` に `path` があれば、シェル統合のスクリプトが `GHOSTTY_BIN_DIR` を PATH の末尾に足す。3 より後なので、host が PATH を渡しても防げない。

## host へ渡る in-band シグナル（OSC 受信の境界）

surface の出力ストリーム由来のイベントは `action_cb`（`ghostty_action_tag_e`, `include/ghostty.h`）経由でのみ host に届く。何が出て何が出ないかの境界は固定されている。

- **host に露出する OSC・CSI・リンク由来 action**: `SET_TITLE`/`SET_TAB_TITLE`（OSC 0/2）, `PWD`（OSC 7）, `DESKTOP_NOTIFICATION`（OSC 9 / 777）, `PROGRESS_REPORT`（OSC 9;4）, `PROGRAM_STATUS`（OSC 7501。プログラムが自分の状態を知らせる。対応の問い合わせには libghostty が答え、検証を通った通知を届いた順に 1 件ずつ渡す。記録は持たないので、`id` ごとの保持は host が担う。端末の全リセットでは、`id` の無い消去として届く。使い方は [agent/notify](../agent/notify.md#端末への状態の通知)）, `COMMAND_FINISHED`（OSC 133 のコマンドの終わり。シェル統合が有効なシェルで、コマンドが終わるたびに届く）, `MOUSE_OVER_LINK`（正規表現リンク・OSC 8 ハイパーリンク双方のホバー URL 通知。`OPEN_URL` と異なり由来の `kind` を持たず、離脱時は空文字列で通知される。送出有無は config `link-previews`〔`true`／`false`／`osc8`、既定 `true`〕に従い、`link-previews = osc8` 指定時に OSC 8 リンクから隣接する正規表現リンクへ直接移動した場合は空のクリア通知が送出されない）, `MOUSE_SHAPE`（通常テキストの I ビーム・`⌘` ホバーリンクの指カーソル・マウス対応 TUI の矢印・OSC 22 指定形状などのポインタ形状通知。通知は由来を持たず、`POINTER` は OSC 22 でも届き同値は再送されない。リンク上での `POINTER` は `MOUSE_OVER_LINK` より先に届き、`link-previews` 設定により `MOUSE_OVER_LINK` が送出されない場合がある。また `⌘` ホバー中にフォーカスを喪失した際はリセット通知が送出されないため、host 側で解除時に非リンク形状へ戻す必要がある。形状の指定が空の OSC 22 では、既定の形——マウスレポート中は矢印、それ以外は I ビーム——に戻す通知が届く）, `COLOR_CHANGE`（OSC 4/10/11）, `RESIZE_WINDOW`（CSI 8 t。端末のプログラムが、ウィンドウのサイズ変更を求める。config `vt-window-resize-allowed`〔既定 `false`〕が有効なときだけ届く。Orbe は応じない → [core](core.md#面の中の端末)）。
- **`OPEN_URL` は文字列の由来を `kind` で区別する**: 画面の文字列から正規表現で検出したリンク（`UNKNOWN`）、OSC 8 ハイパーリンク（`OSC8`）、libghostty 自身が画面の内容を書き出したファイル（`TEXT`／`HTML`。常に絶対パス）。前の 2 つは端末のプログラムが書いた入力なので、host が信頼できない入力向けの経路に通す（→ [links](links.md)）。`UNKNOWN` の相対パスは、libghostty が端末の作業フォルダー（OSC 7）を基準に解決し、実在すれば絶対パスにして渡す。解決できなければ、画面の文字列のまま渡す。画面の文字列から見つけたリンクも OSC 8 も、host が未処理を返せば開かれない。libghostty 自身が書き出したファイルだけは、host が未処理を返すと libghostty が開く。OSC 8 の検出自体は config `link-osc8` が制御する。
- **OSC 52 clipboard と Kitty clipboard（OSC 5522）は action_cb を経ず、専用のクリップボードコールバックで host に渡る**（`read_clipboard_cb`／`confirm_read_clipboard_cb`／`write_clipboard_cb`、`include/ghostty.h`）。拒否は config（`clipboard-read`／`clipboard-write`）と `ghostty_surface_deny_clipboard_request` で表す。`clipboard-read = deny` は Kitty の paste event（mode 5522）に伴うパスワード付き read も、パスワードによる許可を見る前に拒否する。`ask` では確認が要る読み取り（OSC 52 read、パスワード許可の無い Kitty read）が `confirm_read_clipboard_cb` に回り、host が拒否しても応答は `deny` と異なる（OSC 52: 中身あり→空の応答、空→無応答。データだけを求める Kitty read: 中身あり→EPERM、空→成功。型一覧も併せて求める Kitty read は空でも EPERM）。paste event のパスワード付き read は許可済みとして確認を経ず、型一覧だけの Kitty read も確認免除で応答される。Orbe は端末アプリ発の読み取りを config で断っている（→ [core](core.md)）。
- **内部完結で host に来ない**: OSC 66/21 kitty・OSC 133 semantic prompt（コマンドの終わりを除く）など。
- **独自/未知の OSC 番号は受け取れない**: OSC パーサ（`src/terminal/osc.zig`）はホワイトリスト方式で、未知番号は `.invalid` に遷移して全バイトを破棄する。
- **APC/DCS も host 非露出**: `src/terminal/stream.zig` で parse はされるが、apprt 層で C API action に変換されない。

帰結: アプリ独自データを `action_cb` に乗せて host へ運びたければ、**標準の通知 OSC（9/777）に相乗りする**しか無い。独自番号や APC/DCS を通すには libghostty の改修が要り、pin と衝突する。典拠は pin した ghostty の `include/ghostty.h`・`src/terminal/osc.zig`・`src/terminal/stream.zig`。

## host が画面テキストを読む（out-of-band 取得）

in-band の境界とは別に、host から能動的に画面テキストを取れる API がある（`include/ghostty.h`）。

- `ghostty_surface_read_text(surface, ghostty_selection_s, ghostty_text_s*)`: 指定範囲のテキストを取得する。範囲は `ghostty_point_s`（tag: `ACTIVE`/`VIEWPORT`/`SCREEN`/`SURFACE`、coord: `EXACT`/`TOP_LEFT`/`BOTTOM_RIGHT`）で指定し、`SCREEN` + `TOP_LEFT`〜`BOTTOM_RIGHT` で**スクロールバック全体**を平文取得できる。
- `ghostty_surface_read_selection`: 現在の選択範囲。返った `ghostty_text_s` は `ghostty_surface_free_text` で解放する。
- 入力注入は `ghostty_surface_text`（テキスト。ペースト相当で自己実行しない）と `ghostty_surface_key`（keycode/mods/text のキーイベント）。

帰結: 「画面/PTY は読み出せない」は誤り——可視範囲もスクロールバックも host から読める。Orbe の制御 API（[control/api](../control/api.md)）はこの 3 経路に乗っている。

## 検索の件数

スクロールバック検索（→ [search](search.md)）の件数は、総数の `SEARCH_TOTAL` と位置の `SEARCH_SELECTED` で別々に届く。負の値は「無い」を表し、検索を終えたときと検索語を空にしたときに、両方が負で届く。総数の 0 は「一致が無い」とは限らない——履歴を探している途中にも届き、検索語が別の語に変わって前の検索を止めたときにも、続く「位置なし」と組で届く。新しい検索語の総数は、0 でもその後に必ず届く。探し終えたかは通知されない。ASCII の大文字小文字だけが違う検索語への変更では、検索をやり直さず、どちらも届かない。典拠は pin した ghostty の `src/terminal/search/Thread.zig`・`src/Surface.zig`。

## フォント

- 既定フォントは埋め込みの JetBrainsMono（NoNF 版、`src/font/embedded.zig`）。
- **Symbols Nerd Font（symbols-only 版）も埋め込まれ、実行時に常時 fallback face として登録される**（`src/font/SharedGridSet.zig`、`fallback = true`）。このため Nerd Font の PUA グリフは、フォント設定もシステム導入もなしで surface 上に描画される。
- この埋め込み・fallback 登録が効くのは surface（terminal 描画）側のみ。native AppKit（chrome）側で PUA グリフを描くには明示フォント指定が要る。同梱フォントの登録は `CTFontManagerRegisterFontsForURL` で行え、TTF は ghostty の `src/font/res/` にあり、そのうち JetBrains Mono Nerd Font の 4 本が配布物の `fonts/` に入っている。

## 所在

- 上流: https://github.com/ghostty-org/ghostty
- 配布と改造の場: fork https://github.com/nakashima-takeo/ghostty 。焼いた配布物（xcframework と、`.app` に同梱する share・フォント、配布物自身の帰属表記）を Release `ghosttykit-<SHA>` に置く。
- pin は `Package.swift` の url のタグ `ghosttykit-<SHA>` が持つ。タグはその SHA のコミットを指す。
- ビルド手順は [guides/build](../../guides/build.md)。
