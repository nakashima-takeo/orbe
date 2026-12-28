---
title: ターミナル基盤
description: libghostty の surface API を NSView に埋め込む土台 — 端末と画面の部品の分担・描画・入力・クリップボード・ライフサイクル・ビルド構成の契約
updated: 2026-12-28
---

# ターミナル基盤

Orbe のターミナル画面そのものを支える土台。ターミナルエンジンには [libghostty](libghostty.md) を採用し、その surface API を NSView に埋め込んで Metal で描画する。成果物は Apple Silicon 専用の自己署名 `.app` で、リソースをバンドルから自動検出するため環境変数なしで自己完結する。

## 起動時の前処理

Ghostty を初期化する前に、プロセス全体へ効く 2 つの前処理を置く。

- **`SIGPIPE` を無視する。** 制御ソケットの fire-and-forget クライアントが切断した後の write でシグナルが飛び、本体ごと落ちるのを防ぐため。write の失敗は戻り値で扱う。
- **Claude Code 系のセッション判定マーカーを自プロセス環境から一掃する**（明示列挙。ユーザー設定・認証系の環境変数は残す）。Orbe 自体が Claude Code セッション内から起動された場合でも、各タブ（Orbe から開いた Orbe の入れ子を含む）が親セッションの文脈を継承せず、独立したトップレベルセッションとして始まるようにするため。

## 端末と画面の部品

タブの中のシェル 1 つを**端末**（`TabTerminal`）が表し、画面の部品（`SurfaceView`）とは別の寿命を持つ。端末は、アプリに 1 つだけある端末の集合（`TabTerminals`）が、[タブの番号](../platform/workspace.md#タブの番号)を受け取って作る。端末にできるのは、起動・貼り付け・キー入力・画面の文字の読み取り・画面の部品との接続・立て直し・終了の 7 つ。端末からは、タイトル・作業フォルダ・タブを閉じる要求の 3 つが、起きた順に届く。端末は、使えるかどうかの状態も持つ。Orbe がシェルを直接起動しているので、状態はいつも「使える」で、立て直しは何もしない。タブのタイトルと作業フォルダ、制御 API の入力と読み取りは、画面の部品ではなく端末とやり取りする——シェルの動かし方を、タブと画面を変えずに差し替えられるようにするため。画面の上での打鍵・マウス・IME は端末を通さず、画面の部品から surface へ渡す——選択・リンク・変換中の文字の位置は、surface が画面の状態から解釈するため。

- **呼び出しも通知も main で行う。** 通知は端末への呼び出しの外で届くので、受け手はその場で端末を終了してよい。読み取りの結果は完了ハンドラで必ず 1 回返す——戻り値で返す形では、答えに時間のかかる端末を待つ間 main が止まるため。
- **surface は端末が所有し、画面の部品は借りる。** シェルは surface の中で動くので、surface の寿命は画面の部品ではなく端末が決める。surface は、作成に使った画面の部品を破棄まで保持する——libghostty に渡した NSView が先に消えないようにするため。逆向きの参照（画面の部品から端末と surface、端末からタブ）は弱参照にする——循環するとタブが解放されず、`tab_closed` イベントが出ないため。
- **シェルは surface の作成と同時に起動する。** 端末は、起動の指示で起動の内容（作業フォルダ・コマンド・環境変数）を受け取り、画面の部品がウィンドウに載ったときに surface を作る。作成に失敗したら、次にウィンドウに載ったときに作り直す。起動の指示を受けていない端末と、終了した端末は、画面の部品がウィンドウに載っても surface を作らない。surface が無い間、入力は捨て、読み取りは空文字を返す。

## surface の生成・操作

surface の生成・操作（`ghostty_surface_new`／`set_size`／`set_focus`／`key`／`binding_action`／`surface_free`／`surface_draw` など）は、app を作った単一スレッド＝main(AppKit) に固定して呼ぶ。これは libghostty 側の外部契約で、background へ出してはならない。呼び出しは `dispatchPrecondition` でこの規律を明示する。

`SurfaceView` が `ghostty_surface_set_size` へ渡すのは、AppKit bounds × backingScale から算出した**非負・非ゼロ面積**のピクセルサイズだけ。レイアウト途中に現れる不正フレーム（負・NaN・∞・ゼロ面積）は渡さない。落としても、レイアウトが settle した後の有効フレームで後着更新されるため問題にならない。

pty fork ＋シェル起動だけは、surface 生成時に spawn される io スレッドで非同期に走る（surface 生成はシェルの起動完了を待たない）。アクティブ workspace の surface 生成は、可視タブを即時・隠れタブを後続の runloop tick へ分けてスケジュールし、1 turn あたりの生成数に上限を設ける（[workspace](../platform/workspace.md)）。

## 描画

GPU（Metal）描画。surface view は layer-hosting で、libghostty が自前のレイヤを view に代入してから `wantsLayer` を立てる規約に従う——host 側が先に `wantsLayer` を立ててはならない。

描画は libghostty の描画のスレッドが行い、描いた結果は main で layer に載る。vsync への同期は CVDisplayLink が担い、常時 60fps のタイマーは持たない。

### 可視性の同期（外部契約）

surface の可視性はホストが `ghostty_surface_set_occlusion` へ同期する。可視判定は `window != nil && 器が描くと渡した && ウィンドウが可視` から導出し、差分ゲート（同値スキップ・初回必送）を通して送る。導出とゲートは純ロジックに切り出してあり、surface 未生成時は送信も記録もしない。

「描くか」は、surface を載せた器（→ [editor/faces](../editor/faces.md)）が渡す値で、その端末が器の見せている 1 枚で、かつ器が（祖先を含めて）隠れていないときに真。既定は偽で、器に差されていない surface は描かない。surface は自分や祖先が隠れているかを読まない——エディターに覆われて端末面が隠れていても、見せている端末は描き続ける。描画を止めておくと、libghostty は再開時に最新の状態から描き直すが、描くのは描画のスレッドで、その結果が layer に載るのは見せた後になる。見せ直した最初のフレームに古い描画結果か何も描かれていない状態が出ないよう、覆われている間も描画を止めない。器は、見せる端末を替えたとき・端末を差したとき・外したとき・器自身が隠れた・現れたときに値を渡し直す。

同期の集約点は、器が渡す値の変化・window 付替えの全分岐・ウィンドウの occlusion 変化通知（window 付替えで購読を張り替える。すべて main）。可視へ転じたときはサイズを無条件に再アサートする。

**不可視中の surface は描画のみ停止**し、端末状態・pty は前進し続ける。したがって制御 API からの読み取りは可視性に影響されない。可視へ戻すと libghostty は最新の状態から 1 フレーム描くが、その結果が画面に載るのは戻した後になる。backingScale 変化時はレイヤの `contentsScale` を（アニメーション無効で）同期してからサイズを更新する。

## 入力・クリップボード

全キーボード入力・修飾キー・マウス選択・コピー&ペーストを扱う。

- **クリップボード**: 端末アプリ発の読み取り（OSC 52 read・Kitty clipboard read）は Orbe 既定の `clipboard-read = deny`（→ [config](../platform/config.md)）で libghostty が拒否し、host には届かない——クリップボード内容の情報漏洩を防ぐため。このとき OSC 52 の読み取り要求には応答しないので、応答を待つ端末アプリ（SSH 先の nvim の OSC 52 provider 等）は待ち時間の後に空として扱う。host に届く読み取りはユーザー発のペーストとその型一覧で、扱う表現は `text/plain` だけ。`PRIMARY`（X11 の選択クリップボード）の読み取りは非対応と答える——macOS に無いものの読み取りに general の中身を渡して漏らさない（`SELECTION` は ⌘⇧V の `paste_from_selection` が使うので general に向ける）。Orbe は確認 UI を持たないので、確認が要る操作のうち通すのはペーストだけ（確認済みとして完了）で、それ以外は拒否する。ユーザーが `clipboard-read = ask` にすると端末アプリ発の読み取りがこの確認に回り、中身は渡らないが応答は `deny` と異なる——OSC 52 は中身があれば空の応答・空なら無応答、データだけを求める Kitty read は中身があれば EPERM・空なら成功（型一覧も併せて求める read は空でも EPERM）で、クリップボードが空かどうかが端末アプリに分かる（型一覧だけの Kitty read は確認を経ず応答される）。`ask` でも ⌘V に続く Kitty paste event（mode 5522）のパスワード付き read は許可済みとして確認なしで通る。既定を `deny` にしているのは、この差も見せないため。書き込みも同じ論理で、確認が要る書き込み（user が `clipboard-write = ask` にした場合）は通さない。書き込みは宛先（`PRIMARY` 等）によらず通常のクリップボードに置く——nvim は `*` レジスタを OSC 52 の `PRIMARY` で書くので、捨てると `"*y` が効かなくなる。書き込みでテキストと見なすのは macOS が plain text と解する MIME（`text/plain`・`text/plain;charset=utf-8` 等。Kitty write の MIME は正規化されず端末アプリの書いた名前のまま届くため、判定は macOS の型システムに委ねる）で、最初のテキスト表現を NSPasteboard へ置き、テキスト表現が無い書き込みは無視する（クリップボードを消さない）。表記の揺れをどこまで吸収するかも macOS の型解決に委ね、Orbe は MIME 文字列を自前で分解しない——`text/plain; charset=UTF-8` のように `;` の後に空白を含む MIME は `UTType(mimeType:)` が動的型に解決してテキストと判定されず、その書き込みは無視される（クリップボードは変わらない）。例外は UTF-16 系の plain text（`text/plain;charset=utf-16` 等）で、macOS はテキストと解するが Orbe は本文を UTF-8 としてしか読まないため、テキスト表現とは見なさない——その MIME だけの書き込みはクリップボードを変えない（NUL 混じりの文字列を置かない）。
  - **制約: Kitty clipboard protocol の paste event（mode 5522）を有効にした端末アプリには ⌘V でペーストできない。** mode 5522 では ⌘V で libghostty が、host から受け取った型一覧と使い捨てパスワードを端末アプリへ送り、端末アプリがそのパスワード付きの OSC 5522 read で中身を取りに来る。libghostty は `clipboard-read = deny` のとき、パスワードによる許可を見る前にこの read を拒否する。端末アプリには「クリップボードが空か」「どの型があるか」も見せない方針を優先した結果として受け入れている。ユーザーが `~/.config/ghostty` で `clipboard-read` を変えればこの限りではない。
- **ベル**（`RING_BELL`）は警告音のみで、視覚表現を持たない。
- **URL／ファイルパスのオープン**（`OPEN_URL`）は host が処理し macOS の作法で開く。画面の文字列から見つけたリンクも OSC 8 ハイパーリンクも、端末出力を信頼しない 3 段判定（allow / confirm / block）を通す。規則は [links](links.md)。
- **マウス**: 左/右/中および拡張ボタンを libghostty へ転送する（マウスレポートを使う TUI のため）。フォーカス移動は左クリックのみ。**選択するだけ（ドラッグ選択・ダブル/トリプルクリック・⌘A・`right-click-action` による右クリックでの単語／リンク選択）で NSPasteboard に入り、中クリックで NSPasteboard の文字列をペーストする**（Orbe 既定の `copy-on-select = clipboard`・`middle-click-action = clipboard-paste`。→ [config](../platform/config.md)）——選択の 1 アクションでクリップボードに入る手順の短さを Orbe の価値として保つ。単語の区切りは libghostty の既定（config `selection-word-chars`。半角の空白・かっこ・引用符・コロンなど）に従う。全角の文字・記号・空白は区切りにならないので、半角の空白や記号を含まない日本語の文は、句読点も含めたひと続きが 1 語として選ばれる。右クリックは選択外の単語／リンクを選択して同じ経路を通る。Orbe はコンテキストメニューを出さないので、メニューは出ないままその単語／リンクが選択表示になり、クリップボードもそれに置き換わる（受け入れている挙動）。マウス位置は tracking area で伝える（露出領域上での enter で viewport 内に位置確立・exit で範囲外座標）。前面ビュー（検索バー・補完・オーバーレイ・`⌥` 透かし層など）に覆われた領域上では enter・移動を libghostty へ渡さず、非押下の移動が前面ビューへ入った時点に加え、`flagsChanged` 通知時も非押下かつ現在ポインタ位置が前面ビューに覆われていれば先に範囲外座標を伝えてホバー状態を解除する。端末の面に重ねて操作を受ける部品（検索バー・補完の候補と詳細カード）の上で始めたクリックとスクロールも、端末へは届かない——部品が使わなかった分は部品の器が受けて終わらせるので、裏の端末で選択・ペースト・リンクの起動が起きない。端末で始めたドラッグは、部品の上を通っても、その上でボタンを離しても、端末の選択として完了する。露出端末上でマウスキャプチャが無効なときの `⌘+左クリック` 押下時は、押下直前の無修飾座標キャッシュに阻まれず、押下座標と修飾でリンクを再評価してから押下を伝える。
- **スクロール**: `scrollWheel` で受けた delta を即蓄積して返し、次 run loop tick の合体 flush で累積 delta と mods を 1 回だけ渡す。`scrollWheel` 内で同期呼び出しはせず、同一 tick の複数入力を 1 回に合体する（累積総量は保存される）。precision／momentum phase は AppKit イベント由来で mods に載せ、mods は最新を採る。
- **キー入力**: `ghostty_surface_key_translation_mods`（`macos-option-as-alt`）で mods を翻訳したイベントを `interpretKeyEvents` へ渡す（mods 不変時は元イベントを再利用）。surface へ渡すキー入力の値（keycode・生成文字・無修飾文字・mods・消費された mods）は、物理キー経路と制御チャネルの `send_key`（→ [control/api](../control/api.md)）が同じ型で組み、送出の規則はそこに集まる: `key.text` は PUA 関数キー（0xF700–0xF8FF）を除外し、先頭バイトが 0x20 以上かつ DEL（0x7F）でないときだけ付与する。**C0 制御文字（Enter/Tab/Escape 等）と DEL は text を付けず keycode のみで送る**——特殊キー・制御の符号化は libghostty が keycode から行うため（text を載せると消費された修飾が差し引かれ、Shift+Enter や kitty 下の Shift+Backspace の修飾が落ちる）。`key.consumed_mods` は text を生成するために消費された修飾で、物理経路では翻訳 mods から control/command を除いた集合。修飾キーの変化（`flagsChanged`）は、その端末がキーウィンドウの first responder かつ非変換中のときに限り、修飾キー（左右 Shift / Control / Option / Command・CapsLock）の押下／解放をテキスト無しで libghostty へ伝える——静止ポインタ上での ⌘ ホバー表示や端末側の修飾キー状態追従のため（通知時点で非押下かつ現在ポインタ位置が前面ビューに覆われている場合は、先に範囲外座標を伝えてホバー状態を解除する）。
- **ドラッグ&ドロップ**: Finder からのファイル／フォルダ（`.fileURL` のみ受理）は、ドロップ先の端末へフォーカスを移してから、各パスをシェルエスケープしスペース区切りでカーソル位置へ挿入する。Enter は送らない——実行するかはユーザーの判断に残す。エスケープは、空白とシェルの記号に `\` を付け、制御文字（改行・タブなど。一般カテゴリ Cc）を取り除く——制御文字は `\` を付けても行編集のキーとして働き、改行なら Enter を押さずに行が実行されるため。書式文字（絵文字をつなぐ文字など）は残す——除くと、実在するファイルを指せない。調べる単位は書記素クラスタでなくスカラー——シェルはバイトで読むので、結合文字が続く `;` も `;` として働く。
- **エディターからの参照の入力**: Files の本文（→ [editor/code](../editor/code.md#右クリックのメニュー)）・エクスプローラーのファイル（→ [editor/shell](../editor/shell.md)）・検索結果の一致（→ [editor/search](../editor/search.md)）・変更の列のファイルの行（→ [editor/source-control](../editor/source-control.md#右クリックのメニュー)）・Changes の差分の本文と見出し（→ [editor/diff](../editor/diff.md#右クリックのメニュー)）の右クリックの「端末に参照を入力」は、エディターを閉じて直下の端末へフォーカスを移し、入力の行へ `パス:83 ` か `パス:83-86 `（ファイルそのものなら `パス `。末尾は空白 1 つ）を入れる。Enter は送らない。入れ方は打鍵ではなく貼り付け（⌘V・制御 API の `send_text` と同じ経路）——打鍵にすると、承認を待つエージェントの画面で、参照の中の数字が選択肢を選びうる。ブラケットペーストに対応していないプログラムには同じ文字列がそのまま届くが、改行も制御文字も無いので実行はされない。パスの起点は端末の作業フォルダで、それと同じ worktree の中のファイルは相対パス（上の階層は `..`）、外は絶対パス。エスケープはドロップと同じで、先頭が `-`・`+`・`~`・`=` になるパスには `./` を付ける——オプション・ホーム・コマンドのパスと解釈されるため。作業フォルダは端末から届いた最後の通知（OSC 7）の値なので、tmux の中のように通知が届かない所で移動していると、起点がずれる。
- **フォーカス**: surface へ伝えるフォーカスは「その端末が first responder かつ窓が key window」。窓の key の得失・first responder の得失・窓への付け外し（祖先ごと外されると AppKit は resignFirstResponder を経ずに first responder を窓へ移すので、外された時点で導き直す）のたびに、今の事実から導いて `ghostty_surface_set_focus` へ送る。フォーカスの無い間はカーソルが中抜きになり、focus reporting（`ESC[?1004h`）を有効にした端末アプリには `ESC[O`（失う）／`ESC[I`（得る）が届く。基準を key にするのは、キー入力の行き先と揃えるため——Orbe のドロップダウンやダイアログが key の間は打鍵が端末に届かず、libghostty がフォーカスを失ったときに押されたままのキーを離す処理もこれに合わせて働く。chrome の見た目は main で決まる（→ [chrome](../chrome/chrome.md)）。
- 日本語 IME は [ime](ime.md) が持つ。

## 面の中の端末

各タブの画面の部品（`SurfaceView`）は `NSScrollView` ラップ層に包まれ、その view が所属の連（同じ worktree のタブ）の器の**端末面**に載る（→ [editor/faces](../editor/faces.md)）。端末面には連の起きているタブの端末がすべて入り、見えるのはアクティブなタブの 1 枚。見せていない兄弟の端末も含め、surface のサイズは常に器の寸法と一致する（→ [editor/faces](../editor/faces.md) の端末面）——エディターの開閉では変わらず、エディターに覆われている間も窓の resize に追従する。エディターが開いている間は端末面が隠れるが、可視性の同期（後述）どおり、見せている端末の描画は続く。

端末のプログラムからのウィンドウのサイズ変更（CSI 8 t）には応じない。ウィンドウは 1 枚で、すべてのタブとエディターが共有しているため、1 つの端末のプログラムの要求で変えると、ほかの面のサイズも変わる。ユーザーが `~/.config/ghostty` で `vt-window-resize-allowed` を有効にしても同じ。

## スクロールバー

ラップ層はネイティブの overlay スクローラ（autohide）を持つ。スクロール量とセル寸法は libghostty のアクションで受け取り、documentView の高さとスクロール位置に同期する（AppKit の +Y 上向きへ反転）。バードラッグは live scroll を行へ換算し、binding action で core へ送る（同一行は冗長送信を抑制）。

端末フォーカス時の `Cmd+↑`/`Cmd+↓`（Shift なし）は chrome が先取りし、スクロールバック先頭/末尾へジャンプさせる。このため ghostty 既定の `jump_to_prompt` はこの 2 キーからは呼べない。

## ライフサイクル

アプリを終了するとき、実行中プロセスがあれば確認ダイアログを出す（`ghostty_app_needs_confirm_quit`）。確認を持つのは終了の関門ひとつだけで、ウィンドウの ✕・⌘Q / App メニュー・アップデートの再起動・ログアウトのどの経路から終了しても**同じ確認が 1 回だけ**出る。この関門はシステム側から始まる終了も通るので、ここに置かないと確認を素通りする経路ができる。確認の最中も端末の描画と制御 API は動き続ける——実行中プロセスの是非を問う画面で、判断材料である当のプロセスの出力が凍らないため。

ウィンドウは 1 枚で、それを閉じることはアプリを終了することと同義。よって ✕ は窓を閉じず終了を要求し、窓が閉じるのは終了が確定した後になる。確認をキャンセルすればウィンドウもメニューバー常駐もそのまま残る——窓を先に閉じると、キャンセルしたときにメニューバーの常駐だけが残り、開き直す先を失う。

終了時に永続のデバウンス待ち保存を flush する（[persistence](../platform/persistence.md)）。

端末がタブを閉じるよう求めると、そのタブを閉じる。libghostty は surface の処理の途中で求めてくるので、main の次の run loop に回してから閉じる——その場で閉じると、処理中の surface を破棄することになるため。

libghostty が閉じるよう求めるのは、`close_surface` を割り当てたキーが押されたとき（シェルが動いていても求める）と、端末で起動したプロセス（シェルか、指定したコマンド）が終わったとき。ただし、次のどちらかに当たると、プロセスが終わっても求めず、案内を出して画面を残し、キーが押されたときに求める。

- **起動してすぐに終わった**（ghostty の `abnormal-command-exit-runtime` 以内。既定は 250 ミリ秒）。macOS では、終了コードが 0 でも起動の失敗として扱う。
- **ghostty の `wait-after-command` が有効になっている。** libghostty は、コマンドを指定して開いた端末（エージェントのタブを含む）で、これを有効にする。ただし、その端末に設定を適用し直すと、ユーザーの設定の値（既定は無効）に戻る。適用し直すのは、外観がダークの端末を作った直後・外観が変わったとき・設定を読み込み直したとき（workspace の切り替えでも読み込み直す）。このため、コマンドを指定して開いたタブは、すぐに終わった場合を除き、外観がダークなら終了と同時に閉じ、ライトなら、設定を適用し直さないうちに終わった場合だけ画面が残る。

タブと workspace を閉じるときは、エージェントの会話の終わりを記録し、画面から外し、最後に端末を終了する。端末を終了すると、surface が破棄され、その中のシェルも終わる。画面から外すのが先なのは、フォーカスの変化を受け取るプログラムに、終了の前に `ESC[O` を届けるため。

標準メニューバー（App＋Edit）を据える。Edit の標準編集コマンドは target=nil で responder chain へ配送され、overlay（chrome）のテキスト入力欄が ⌘V/⌘C/⌘X/⌘A を受ける。端末 surface はコピー&ペーストを自前実装しており、`paste:`/`copy:`/`selectAll:` を responder として実装しない。このためこれらのメニュー項目は surface フォーカス時に自動無効化され、key equivalent が消費されずに keyDown → libghostty へ通る（端末側の ⌘V 等を壊さない）。

## ビルド構成

SwiftPM のみで構成する。GhosttyKit は `.binaryTarget`。画面を持たない端末用の GhosttyVt も `.binaryTarget` で、端末ホスト（実行ターゲット `orbe-terminal-host` → [端末ホストのプロセス](host-process.md)）とテストがリンクし、`Orbe` 本体はリンクしない（→ [libghostty](libghostty.md#api-は-2-層)）。ほかに、リリースノート（→ [update](../platform/update.md)）・エディターの整形表示（→ [editor/rendered](../editor/rendered.md)）・PR のコメント・ハーネス本文の Markdown 解析用に swift-cmark、エディターの整形表示用に WebKit を依存に持つ。`Sources/Orbe/` 配下が本体。実行ターゲット `orbe-mcp`／`orbe-report` は [control/api](../control/api.md)、`orbe-cli` は [control/cli](../control/cli.md) が持つ。`scripts/build-app.sh` が `.app` 生成と自己署名を行う。

端末テーマ `app/themes/OrbeDark・OrbeLight` は識別色 SSOT から生成してコミットする成果物で、`swift test` が ANSI ink スロットの背景に対する WCAG AA 4.5 と、SSOT からの drift を検証する。

macOS のプライバシー保護機構（TCC）は、ターミナル内で動く子プロセスからのマイク使用要求をホストアプリである Orbe に帰属させる。そのため、バンドルにはマイクの使用理由（`NSMicrophoneUsageDescription`。表示文言の日英対応は [localization](../platform/localization.md)）を宣言し、公開版の Hardened Runtime 署名に用いるエンタイトルメント（`app/orbe.entitlements`）にはオーディオ入力許可（`com.apple.security.device.audio-input`）を含める。
