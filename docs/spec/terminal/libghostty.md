---
title: libghostty の外部契約
description: 固定 SHA で焼いて取り込む ghostty のターミナルライブラリ（MIT）。Orbe の実装が乗る、変えられない境界
updated: 2026-12-30
---

# libghostty の外部契約

ghostty のターミナルライブラリ。MIT ライセンスで、Orbe は固定 SHA で焼いた xcframework を SwiftPM の `binaryTarget` で取り込んでいる。この文書が記すのは Orbe の実装が乗る**外部契約——Orbe 側では変えられない境界**のみ。API ごとの契約の正本は、pin した ghostty のヘッダーとする。

## API は 2 層

層ごとに 1 つの xcframework があり、どちらも同じコミットから作る。

- **surface 埋め込み API**（GhosttyKit、`include/ghostty.h`）: NSView を渡すと libghostty が Metal で GPU 描画し、PTY/shell 起動・VT パース・フォント整形・検索・リンク検出まで内部で行う。host が担うのは chrome（ウィンドウ/タブ/設定/action 処理）だけ。**Orbe のタブはこちらを使う。** surface には、シェルを自分で起動するものと、シェルを別のプロセスに任せるもの（[外部の端末画面](#外部の端末画面)）があり、Orbe のタブは後者だけを使う。
- **libghostty-vt**（GhosttyVt、`include/ghostty/vt/`）: 画面を持たない端末。出力を読んで画面の内容とモードを保ち、問い合わせへの応答を作り、キーと貼り付けを今のモードに合うバイト列へ変換し、状態を snapshot に書き出す。描画・PTY は持たない。リンクするのは [端末ホストの端末](host.md)（`OrbeTerminalHost`）とテスト（`OrbeTests`）で、`Orbe` 本体はリンクしない。

GhosttyVt が公開するシンボルは、C API だけに絞ってある。2 つのライブラリは同じ関数を多く含むので、絞らないと、両方をリンクするときにシンボルの重複で失敗するため。

## 性質

- **起動引数の範囲。** `ghostty_init` は受け取った `argv` から CLI アクションを検出する。Orbe は実行ファイルのパス `argv[0]` だけを渡し、AppKit 向けの設定を含むアプリの起動引数を検出対象から除外する。
  コマンド未指定のタブでは、macOS 版 libghostty はアカウントのログインシェルを既定とする。親 PID が 1 または `GHOSTTY_MAC_LAUNCH_SOURCE=app` ならデスクトップ起動と判定する。それ以外では、`argc > 1` または `TERM_PROGRAM` が非空のときに限り、`SHELL` を優先する。典拠は pin した ghostty の `src/os/desktop.zig`・`src/config/Config.zig`。
- **alpha・C API 非安定。** ヘッダ自身が「汎用 embedding 向けに安定化されていない／唯一の利用者は公式 macOS app」と明言している。union/struct タグがヘッダと `.a` で不一致だと、コンパイルが通っても実行時メモリ破壊を起こしうる。main 追従ではなく固定 SHA pin にしているのはこの性質への対処。
- **リソース自動検出。** shell-integration / themes / terminfo を実行体からの相対で検出する（`Contents/Resources/terminfo/78/xterm-ghostty` をセンチネルに climb）。これが在れば `GHOSTTY_RESOURCES_DIR` は不要で、`.app` は自己完結する。
- **`ghostty_init` の時点の環境変数の配列（`environ`）を、コピーを取らずに参照し続ける。** 設定の読み込み・テーマの探索・タブの起動は、この配列を読む。host は、`ghostty_init` の後に環境変数を変えない——libc が配列を再確保するか要素を詰めるので、libghostty が解放された領域や配列の外を読み、クラッシュしうる。典拠は pin した ghostty の `src/main_c.zig`・`src/global.zig`。
- macOS では `login`（setuid root）経由で shell を起動する。
- cwd はシェルが OSC 7 で報告した値（`terminal.getPwd()`）に依存する。ホスト名がこのマシンのもの（`localhost` か `gethostname` の値）でない報告は捨てられ、cwd は更新されない。`:` はポート番号の区切りと読まれるので、ホスト名に `:` を含む Mac（MAC アドレスがホスト名になっている場合など）では、シェル統合の報告も捨てられ、cwd はタブを開いたときのフォルダのままになる。典拠は pin した ghostty の `src/terminal/pwd_url.zig`・`src/os/uri.zig`。
- **surface の破棄は main で行う。** 破棄は画面の同期（CVDisplayLink）を止める。CoreVideo 自身も、ディスプレイのスリープ復帰や構成の変更のときに、main で同期を止めて再開する。ほかのスレッドでの停止がこれと重なると、停止が終わらず、アプリごと固まりうる。典拠は pin した ghostty の `src/renderer/DisplayLink.zig`。
- **タブの環境は、host プロセスの環境を土台に決まった順で組み立てる。** 典拠は pin した ghostty の `src/termio/Exec.zig`・`src/termio/shell_integration.zig`。
  1. 実行体のディレクトリを `GHOSTTY_BIN_DIR` に入れ、PATH の末尾にも足す。
  2. 有効なシェル統合の機能（config `shell-integration-features`）を `GHOSTTY_SHELL_FEATURES` に入れる。有効な機能が 1 つも無ければ設定しないので、host プロセスの環境に値があれば、それがそのままタブへ渡る。同梱の nushell 統合は、この変数が無いと `ssh` と `sudo` をエラーにする（空なら動く）。
  3. host が surface に渡した環境変数で上書きする。host が PATH を渡せば、1 で足した分は残らない。
  4. シェルが起動し、`GHOSTTY_SHELL_FEATURES` に `path` があれば、シェル統合のスクリプトが `GHOSTTY_BIN_DIR` を PATH の末尾に足す。3 より後なので、host が PATH を渡しても防げない。

## 外部の端末画面

シェルを自分で起動しない surface。surface を作るときに、PTY の持ち主へ届ける関数（`ghostty_surface_external_s`）を渡すと、この種類になる。描画・入力の変換・検索・リンクは、シェルを起動する surface と同じ経路を通る。PTY の持ち主は、同じ出力を libghostty-vt にも読ませて、画面のコピーを保つ——画面がつながっていない間もプログラムの問い合わせに応答し、つなぎ直した画面を元の内容に戻すため。PTY の持ち主との通信は、[画面と端末ホストの接続](host-connection.md)が持つ。

- **出力の中の問い合わせには、PTY の持ち主のコピーだけが応答する。** 両方が同じ出力を読むので、surface も応答すると、プログラムには 2 つ目の応答が入力として届く。例外はクリップボードの要求（OSC 52・OSC 5522）で、クリップボードを持つ surface が応答し、コピーは `GHOSTTY_TERMINAL_OPT_CLIPBOARD_EXTERNAL` で無視する。キー・マウス・貼り付けと、フォーカス・表示の有無・配色が変わったことの報告は、surface の側で起きるので、surface が送る。
- **出力・snapshot・パスワードの入力中かどうか・終了は、起きた順に 1 つずつ、main 以外から渡す。** これらの呼び出しは、surface が出した通知を main が `ghostty_app_tick` で受け取るまで待つことがある。main から渡すと、自分を待って固まる。`ghostty_surface_set_password_input` は、main から呼ぶ `ghostty_surface_set_size` などと名前が似ているが、main 以外から渡すほうに含まれる。
- **surface を破棄する前に、渡すのを止める。** 実行中の呼び出しがあれば、それが戻るまで、main で `ghostty_app_tick` を呼び続ける。main を塞いで待つと、互いに待ち合って固まる。
- **`ghostty_surface_set_size` の大きさは、後から反映される。** 反映は、PTY の持ち主へ大きさを届ける関数の呼び出しと、同じロックの中で続けて行われる。届ける関数の呼び出しの後に渡した出力は、必ず新しい大きさで処理される。その前に渡した出力は、前の大きさで処理される。
- **PTY の持ち主へ届ける関数は、surface のスレッドから、ロックを持ったまま呼ばれることがある。** 関数は、内容をコピーしてすぐに戻る。中から surface の API を呼ばず、PTY への書き込みの完了も待たない。
- **受けた入力を渡し終えたことは、`ghostty_surface_flush_input` で分かる。** 渡した関数は、それまでに受けた入力をすべて、PTY の持ち主へ届けるか、読み取り専用やシェルの終了のために捨てた後に、1 回だけ呼ばれる。入力の途中のキーの並び・変換中の文字・クリップボードか確認を待つ貼り付けは含まない。呼び出しは main から行い、待たずに戻る。渡した関数が呼ばれるスレッドと守ることは、上の PTY の持ち主へ届ける関数と同じ。先に surface を破棄すると、呼ばれない。
- **ファイルと共有メモリの画像は、出力がどう指定しても、開かず、消しもしない。** 設定では変えられない。PTY の持ち主が代わりに読み、中身を出力か snapshot で渡す。
- **ユーザーによる画面の消去（⌘K）と端末の初期化は、PTY の持ち主にも届く。** どちらも出力には現れないので、届いたときにコピーにも同じ操作をしないと、つなぎ直した画面に、消した内容が戻る。
- **snapshot を受け渡せるのは、同じコミットから作った GhosttyVt と GhosttyKit の間だけ。** 読み込むと、画面の内容・モード・タイトル・作業フォルダーは snapshot の値になり、設定・フォーカス・表示の有無・パスワードの入力中かどうかは surface の値のまま残る——コピーは、出力から決まる値しか持たないため。読み込みに失敗すると、surface は変わらない。
- **読み込んだ後の大きさは、`ghostty_surface_set_size` を呼んだことがあるかで決まる。** 呼んだことがあれば、最後に渡した大きさのまま残る。まだなら、snapshot の大きさになる。大きさの決まった surface へつなぐときは、先に PTY の持ち主へ大きさを伝え、コピーをその大きさにそろえてから snapshot を取る——そろえないと、続きの出力の折り返しが、画面とコピーで食い違うことがあるため。
- **起動の内容は、surface を作らずに取り出せる**（`ghostty_launch_new`）。引数・環境変数・作業フォルダーなどを、シェルを起動する surface と同じ手順で組み立てる。結果は呼び出したプロセスの環境変数と実行体の場所に依るので、PTY の持ち主ではなく、画面を持つプロセスの main で呼ぶ。
- **終了は、終了コード・動いていた時間・起動に使った引数・終了後に画面を残すかを添えて伝える。** シェルを起動する surface が、閉じるよう求めるか、案内を出して画面を残すか（→ [core](core.md#タブと端末を閉じる)）を決めるのに使う値で、シェルを起動していない surface は自分では知らない。

典拠は pin した ghostty の `include/ghostty.h`・`src/termio/External.zig`・`src/termio/Termio.zig`・`src/termio/stream_handler.zig`。

## host へ渡る in-band シグナル（OSC 受信の境界）

surface の出力ストリーム由来のイベントは `action_cb`（`ghostty_action_tag_e`, `include/ghostty.h`）経由でのみ host に届く。何が出て何が出ないかの境界は固定されている。

- **host に露出する OSC・CSI・リンク由来 action**: `SET_TITLE`（OSC 0/2。キー割り当ての `set_surface_title` でも届き、由来は区別できない）, `PWD`（OSC 7）, `DESKTOP_NOTIFICATION`（OSC 9 / 777）, `PROGRESS_REPORT`（OSC 9;4）, `COMMAND_FINISHED`（OSC 133 のコマンドの終わり。シェル統合が有効なシェルで、コマンドが終わるたびに届く。Orbe は使わず、[端末ホスト](host.md#反映されていない報告)が libghostty-vt から受け取る）, `MOUSE_OVER_LINK`（正規表現リンク・OSC 8 ハイパーリンク双方のホバー URL 通知。`OPEN_URL` と異なり由来の `kind` を持たず、離脱時は空文字列で通知される。送出有無は config `link-previews`〔`true`／`false`／`osc8`、既定 `true`〕に従い、`link-previews = osc8` 指定時に OSC 8 リンクから隣接する正規表現リンクへ直接移動した場合は空のクリア通知が送出されない）, `MOUSE_SHAPE`（通常テキストの I ビーム・`⌘` ホバーリンクの指カーソル・マウス対応 TUI の矢印・OSC 22 指定形状などのポインタ形状通知。通知は由来を持たず、`POINTER` は OSC 22 でも届き同値は再送されない。リンク上での `POINTER` は `MOUSE_OVER_LINK` より先に届き、`link-previews` 設定により `MOUSE_OVER_LINK` が送出されない場合がある。また `⌘` ホバー中にフォーカスを喪失した際はリセット通知が送出されないため、host 側で解除時に非リンク形状へ戻す必要がある。形状の指定が空の OSC 22 では、既定の形——マウスレポート中は矢印、それ以外は I ビーム——に戻す通知が届く）, `COLOR_CHANGE`（OSC 4/10/11）, `RESIZE_WINDOW`（CSI 8 t。端末のプログラムが、ウィンドウのサイズ変更を求める。config `vt-window-resize-allowed`〔既定 `false`〕が有効なときだけ届く。Orbe は応じない → [core](core.md#面の中の端末)）。
- **`OPEN_URL` は文字列の由来を `kind` で区別する**: 画面の文字列から正規表現で検出したリンク（`UNKNOWN`）、OSC 8 ハイパーリンク（`OSC8`）、libghostty 自身が画面の内容を書き出したファイル（`TEXT`／`HTML`。常に絶対パス）。前の 2 つは端末のプログラムが書いた入力なので、host が信頼できない入力向けの経路に通す（→ [links](links.md)）。`UNKNOWN` の相対パスは、libghostty が端末の作業フォルダー（OSC 7）を基準に解決し、実在すれば絶対パスにして渡す。解決できなければ、画面の文字列のまま渡す。画面の文字列から見つけたリンクも OSC 8 も、host が未処理を返せば開かれない。libghostty 自身が書き出したファイルだけは、host が未処理を返すと libghostty が開く。OSC 8 の検出自体は config `link-osc8` が制御する。
- **OSC 52 clipboard と Kitty clipboard（OSC 5522）は action_cb を経ず、専用のクリップボードコールバックで host に渡る**（`read_clipboard_cb`／`confirm_read_clipboard_cb`／`write_clipboard_cb`、`include/ghostty.h`）。拒否は config（`clipboard-read`／`clipboard-write`）と `ghostty_surface_deny_clipboard_request` で表す。`clipboard-read = deny` は Kitty の paste event（mode 5522）に伴うパスワード付き read も、パスワードによる許可を見る前に拒否する。`ask` では確認が要る読み取り（OSC 52 read、パスワード許可の無い Kitty read）が `confirm_read_clipboard_cb` に回り、host が拒否しても応答は `deny` と異なる（OSC 52: 中身あり→空の応答、空→無応答。データだけを求める Kitty read: 中身あり→EPERM、空→成功。型一覧も併せて求める Kitty read は空でも EPERM）。paste event のパスワード付き read は許可済みとして確認を経ず、型一覧だけの Kitty read も確認免除で応答される。Orbe は端末アプリ発の読み取りを config で断っている（→ [core](core.md)）。
- **内部完結で host に来ない**: OSC 66/21 kitty・OSC 133 semantic prompt（コマンドの終わりを除く）・OSC 7501（エージェントの状態の通知。[端末ホスト](host.md#反映されていない報告)が libghostty-vt から受け取り、問い合わせにも答える）など。
- **独自/未知の OSC 番号は受け取れない**: OSC パーサ（`src/terminal/osc.zig`）はホワイトリスト方式で、未知番号は `.invalid` に遷移して全バイトを破棄する。
- **APC/DCS も host 非露出**: `src/terminal/stream.zig` で parse はされるが、apprt 層で C API action に変換されない。

帰結: アプリ独自データを `action_cb` に乗せて host へ運びたければ、**標準の通知 OSC（9/777）に相乗りする**しか無い。独自番号や APC/DCS を通すには libghostty の改修が要り、pin と衝突する。典拠は pin した ghostty の `include/ghostty.h`・`src/terminal/osc.zig`・`src/terminal/stream.zig`。

## host が画面テキストを読む（out-of-band 取得）

in-band の境界とは別に、host から能動的に画面テキストを取れる API がある（`include/ghostty.h`）。

- `ghostty_surface_read_text(surface, ghostty_selection_s, ghostty_text_s*)`: 指定範囲のテキストを取得する。範囲は `ghostty_point_s`（tag: `ACTIVE`/`VIEWPORT`/`SCREEN`/`SURFACE`、coord: `EXACT`/`TOP_LEFT`/`BOTTOM_RIGHT`）で指定し、`SCREEN` + `TOP_LEFT`〜`BOTTOM_RIGHT` で**スクロールバック全体**を平文取得できる。
- `ghostty_surface_read_selection`: 現在の選択範囲。返った `ghostty_text_s` は `ghostty_surface_free_text` で解放する。
- 入力注入は `ghostty_surface_text`（テキスト。ペースト相当で自己実行しない）と `ghostty_surface_key`（keycode/mods/text のキーイベント）。

帰結: 「画面/PTY は読み出せない」は誤り——可視範囲もスクロールバックも host から読める。Orbe の制御 API（[control/api](../control/api.md)）は、画面が戻った端末の文字を libghostty の C API で読む。画面の部品が無い端末と画面が戻っていない端末の文字は、端末ホストから読む（→ [core](core.md#画面が戻るまでの入力と読み取り)）。制御 API の入力は、surface を通さず、端末ホストが[変換する](host.md#画面側との分担)。

## 検索の件数

スクロールバック検索（→ [search](search.md)）の件数は、総数の `SEARCH_TOTAL` と位置の `SEARCH_SELECTED` で別々に届く。負の値は「無い」を表し、検索を終えたときと検索語を空にしたときに、両方が負で届く。総数の 0 は「一致が無い」とは限らない——履歴を探している途中にも届き、検索語が別の語に変わって前の検索を止めたときにも、続く「位置なし」と組で届く。新しい検索語の総数は、0 でもその後に必ず届く。探し終えたかは通知されない。ASCII の大文字小文字だけが違う検索語への変更では、検索をやり直さず、どちらも届かない。典拠は pin した ghostty の `src/terminal/search/Thread.zig`・`src/Surface.zig`。

## フォント

- 既定フォントは埋め込みの JetBrainsMono（NoNF 版、`src/font/embedded.zig`）。
- **Symbols Nerd Font（symbols-only 版）も埋め込まれ、実行時に常時 fallback face として登録される**（`src/font/SharedGridSet.zig`、`fallback = true`）。このため Nerd Font の PUA グリフは、フォント設定もシステム導入もなしで surface 上に描画される。
- この埋め込み・fallback 登録が効くのは surface（terminal 描画）側のみ。native AppKit（chrome）側で PUA グリフを描くには明示フォント指定が要る。同梱フォントの登録は `CTFontManagerRegisterFontsForURL` で行え、TTF は ghostty の `src/font/res/` にあり、そのうち JetBrains Mono Nerd Font の 4 本が配布物の `fonts/` に入っている。
- **フォールバックフォントは、文字を描いた順で決まる。** 設定のフォントに無い文字は、macOS から探したフォントで描き、そのフォントを一覧に加える。以後の文字では、一覧に在るフォントを、加わった順に先に探す。一覧は、フォント設定が同じ surface がプロセスの中で共有する。このため、同じ文字（Claude Code の残量バーの `▱` など）でも、先に描いた文字によって字形が変わる。端末の画像を比べるときは、1 つのプロセスの中で描いたもの同士を比べる。典拠は pin した ghostty の `src/font/CodepointResolver.zig`・`src/font/SharedGridSet.zig`。

## 所在

- 上流: https://github.com/ghostty-org/ghostty
- 配布と改造の場: fork https://github.com/nakashima-takeo/ghostty 。焼いた配布物は 2 つの zip で、どちらも配布物自身の帰属表記を持つ。`GhosttyKit.zip` は xcframework と、`.app` に同梱する share・フォントで、`GhosttyVt.zip` は xcframework。2 つを同じ Release `ghosttykit-<SHA>` に置く。
- pin は `Package.swift` の `ghosttyRelease` のタグ `ghosttykit-<SHA>` が持つ。タグはその SHA のコミットを指す。2 つの zip の url は、同じタグから作る。
- ビルド手順は [guides/build](../../guides/build.md)。
