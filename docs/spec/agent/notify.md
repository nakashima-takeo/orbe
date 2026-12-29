---
title: エージェント通知の配管
description: エージェント CLI の hook が状態とセッション ID を .app 同梱 CLI 経由で端末ホストへ報告し、発信元タブに保持する配管
updated: 2026-12-29
---

# エージェント通知の配管

「エージェントの状態をターミナルの基本情報にする」を支える配管。エージェント CLI の hook が現在の状態とセッション ID を**端末ホストへ報告**し（[受け口](../terminal/host-connection.md#エージェントの状態の報告)）、Orbe が発信元タブの in-memory 状態に保持する。端末ホストを通すのは、Orbe が落ちている・更新のために再起動している・固まっている間の報告も失わないため。端末ホストは、Orbe が反映するまで[報告を持つ](../terminal/host.md#反映されていない報告)。送信は `.app` 同梱 CLI `orbe-report` が担う。配布物（claude/codex/agy 兼用プラグイン）の構造と導入は [plugin-package](plugin-package.md)。

経路: hook → 配布物内の薄いシム → 同梱 `orbe-report` へ `exec` 委譲 → 端末ホストの `report.sock` → 端末の番号で発信元のシェルを選ぶ → そのタブの接続で Orbe へ → 状態 / コマンド名 / セッション ID を保持 → 端末ホストが報告を消す。

## tab identity（env で運ぶ）

tab identity は env で運ぶ（tty 経路を要さない）。Orbe は全タブに、materialize 開始時（端末ホストへシェルの起動を頼む前）に注入する。注入する変数は、どの Orbe に繋ぐかを表す接続情報と、どのタブかを表すタブの印に分かれる。

接続情報:

- `ORBE_SOCK`（このインスタンスの socket パス・隔離インスタンスは `ORBE_STATE_DIR` から解決したもの）。
- `PATH` への同梱 `bin/` の前置（[cli](../control/cli.md#配布path)）。

タブの印:

- `ORBE_TAB`（このタブの id）。
- `ORBE_REPORT_BIN`（`.app` 内 `orbe-report` の絶対パス）。同梱物が無いとき（`.app` の外で動くテスト）は注入せず、hook は no-op。binary は走っている `.app` 自身のものを指すため、プロトコル skew が起きない。
- `ORBE_MCP_BIN`（`.app` 内 `orbe-mcp` の絶対パス）。同梱物が無いときは注入せず、プラグインの MCP シムは空サーバーになる（[plugin-package](plugin-package.md)）。
- `ORBE_BUNDLE_ID`（チャネルの bundle ID。隔離起動ではプロセスの bundle ID と違う——[channel](../platform/channel.md)）。dev / release のプラグインは別枠として両方 enabled になるため、シムが自チャネル以外の呼び出しを落とすのに使う（[plugin-package](plugin-package.md)）。

接続情報はタブが無くても成り立つので、ハーネスの会話の CLI（[harness](harness.md#acp-v1-接続契約)）と、ジョブのコマンド・監視コマンド（[jobs](../platform/jobs.md#起動の内容)）にも渡す。どちらにも、タブの印は渡さない。会話の状態は Orbe が CLI との接続から直接受け取り、ハーネスタブの番号の端末は端末ホストに無いため、印があっても報告は捨てられる。印が無ければ、会話の CLI の hook は何もせずに終わる。

注入する `ORBE_*` の変数を Orbe 自身は読まないので、別の Orbe のタブから起動されたときは、それらを起動時に自分の環境から外す（外す集合は、タブへ注入する変数と同じ定義から出る）。端末ホストがシェルに渡す[シェルの識別子](../terminal/host-connection.md#報告の形) `ORBE_SHELL_ID` も外す。残すと git の hook・エディタなど全ての子が親のタブを名乗り、親の Orbe のタブの状態として報告してしまう。注入しない変数（`ORBE_STATE_DIR` など）は外さない。

別の Orbe のジョブのコマンドから起動されたときは、ジョブが渡した変数（`ORBE_JOB_*`。[jobs](../platform/jobs.md#起動の内容)）も外す。残すと、この Orbe のタブで実行した `orb` が、親の Orbe の workspace を指す。

親のタブからは、シェル統合の機能一覧（`GHOSTTY_SHELL_FEATURES`）と、PATH に載った Orbe の GUI 本体のディレクトリも継ぐことがある。起動時に、機能一覧は空にし、ディレクトリは PATH から外す。残すと、Orbe の既定で止めたシェル統合の機能がタブで有効になり（[libghostty](../terminal/libghostty.md#性質)）、タブの `orbe` が GUI 本体に解決される（[cli](../control/cli.md#配布path)）。機能一覧を継いでいないときも空の値を設定するのは、同梱の nushell 統合がこの変数を必須とするため（[libghostty](../terminal/libghostty.md#性質)）。PATH から外すのは、本番・Dev・旧版を問わず、`.app/Contents/MacOS` の形をしていて、中に実行可能な `Orbe` がある項目。`.app` の中に限るのは、利用者自身の `~/bin/orbe` がある `~/bin` を外さないため。

## `orbe-report <agent> <state>` の契約

- `ORBE_TAB`・`ORBE_SOCK` のどちらかが無ければ即 no-op（Orbe 外）。端末ホストへ接続できないときも no-op——端末ホストが無ければ、報告する対象のシェルも止まっている。
- つなぐ相手は、`ORBE_SOCK` と同じフォルダーの `report.sock`。1 つの報告に、タブの id・`ORBE_SHELL_ID` の値・CLI 名・状態・セッション ID・文言とその出所・終了理由・報告した時刻を載せる。
- codex からの呼び出しは、自分のセッションの先頭（codex が hook として直接起動したプロセス）の親が制御端末を持たなければ何も送らない。そうした呼び出しはデーモン経由の codex の hook で、受け継いだ環境変数が別のタブのものだから（[plugin-package](plugin-package.md#デーモン経由の呼び出しの判定)）。
- hook の stdin JSON は 1 回だけ読んでパースし、セッション ID 抽出と後述の判定に共用する。セッション ID は claude/codex/agy それぞれの stdin フィールド名を順に見て、無ければ agy の env にフォールバックし、最初に見つかった非空の候補が[再開できるセッション ID の規則](launch.md#会話の再開の組み立て)（先頭が `-` でなく、文字・数字・`-`・`_`・`.` のみ）を満たすときだけ採用する。候補が規則を満たさない場合は下位の候補へフォールバックせずセッション ID だけを省き、状態・文言・終了理由の報告自体は送る（CLI の一時的な非標準出力で状態表示を止めず、かつ別プロセスの環境変数を誤って紐付けないため）。
- サブエージェント実行中の hook payload は報告しない——タブのセッション状態ではないため。socket へ接続する前に落とす。判定は CLI ごとに違い、claude は非空のサブエージェント識別子（`agent_id`）を持つこと、agy は自身の会話 ID（`conversationId`）と最上位の親会話 ID（`rootConversationId`）がともに非空で食い違うこと。片方の欠落・空・型不一致は落とさない。
  - 既知の制約: permission 待ちの通知はサブエージェント識別子を**持たない**ので、サブエージェント内の承認要求でもタブは `waiting` になる。一方その待ちを解く側（バッチ解決の報告）はサブエージェント識別子を持つので落ちる。結果、サブエージェント内で承認しても `waiting` は即座には解けず、親のバッチが解決した時点まで残る。
  - 既知の制約: teammate の worker が出す承認要求はリーダーのタブへ届くが、リーダーの承認/拒否は hook を発火しない（ツール実行ではないため）。結果、承認しても `waiting` は次の報告が来るまで残る。
  - 既知の制約: 最上位の親会話 ID を渡さない旧版 agy（1.5.21 以前）では親とサブエージェントを見分けられないため報告が落ちず、タブの状態と会話 ID は親とサブエージェントの報告で入れ替わる。
  - 既知の制約: agy のサブエージェントの会話を `--conversation` で直接再開した場合も、最上位の親会話 ID が元の親のまま自身の会話 ID と食い違うため、そのタブの報告はすべて落ちる。
  - 既知の制約: agy のサブエージェントが質問の待ち（`ask_question`）を出した場合も他の hook と同じく落ちるため、タブは `waiting` にならない。
- `state=="done"` でもバックグラウンドの作業が残っていれば `working` に読み替える——claude・agy の Stop はバックグラウンド作業（bg のコマンド・bg サブエージェント）の残存時も発火するため。作業が残っているかの表現は CLI ごとに違い、claude は stdin の `background_tasks` に running が 1 つでもあること、agy は stdin の `fullyIdle` が false であること。フィールド欠落・空配列・型不一致は読み替えずそのまま `done`。agy では、後続の `done` を運ぶのは、バックグラウンドのコマンドやサブエージェントの終わりで親がもう一度回すターンの Stop。作業が Stop を伴わずに消えると、次の報告まで `working` が残る。判定・抽出は pure 関数として切り出す。
- `waiting` / `done` は表示用の文言と**その出所**も stdin から取り出して載せる（`waiting` は permission 通知の文言〔出所は通知〕、無ければ待っているツールの先頭質問文〔出所はツール。claude の AskUserQuestion・agy の ask_question のどちらの payload の形からも取る〕。`done` は最終アシスタント応答〔出所はツール〕）。出所は**どの payload フィールドから取ったか**そのもので、別途の判定を持たない。制御文字（改行・タブ以外）を落とし、trim して空なら載せず、Unicode スカラーで 1,000 個までに切って[報告の大きさの上限](../terminal/host-connection.md#受け口)に収める——文言は `orb agent prompt` の stdout として端末へそのまま流れるので、入口で無害化する。当該フィールドを持たない CLI は自然に文言なし。
- SessionEnd 相当の hook が終了理由（claude の `reason`: `clear` / `logout` / `prompt_input_exit` / `other` 等）を渡す CLI では、それを文言と同じ無害化（制御文字の除去・trim・長さの上限）を通して報告の `reason` に載せる。持たない CLI は自然に無し。
- 報告を書き終えたら、端末ホストが受け取って接続を閉じるのを待つ——次の hook の報告やシェルの終了より先に、受け取られるようにするため。待つのは、つなぎ始めてから 0.5 秒まで。CLI が hook を打ち切るまでの時間が、最短で 1 秒（[plugin-package](plugin-package.md#hook-の打ち切り)）のため。待つのをやめても、書き終えた報告は、端末ホストが受け取れるようになったときに読まれる。待つのは端末ホストが受け取るまでで、Orbe が反映するまでではない。hook が終わった時点では、タブの状態がまだ変わっていないことがある。終了コードは報告の成否によらず 0。
- Orbe を更新した直後の最初の 1 回は、短い時間で[打ち切られる](plugin-package.md#hook-の打ち切り) hook（claude の会話の終わり、codex の中断）の報告が失われることがある。

## 状態の保持と reset

状態語は `idle` / `working` / `waiting` / `done` / `clear`。

タブが持つのは 2 つ: **報告**（状態・文言〔出所つき〕・状態変化時刻）は稼働中の自己報告として一体で保持され、`clear` で同一性ごと消える——同一性の消滅（と session_id の切替）は[寿命ログ](../platform/session-log.md)の `closed(agent)` / `opened` として記録される。**同一性**（CLI 名・session_id。session_id は[再開できるセッション ID の規則](launch.md#会話の再開の組み立て)を満たす値のみ）は状態遷移をまたいで持続し、CLI 名は報告のたび更新、session_id は**同じ CLI からの報告のあいだだけ**有効な新値があれば更新・無ければ維持する——session_id は発行した CLI に属する値なので、CLI 名が変わった報告では有効な新値が無い限り旧 session_id を捨てる（resume 不能なペアを作らないため）。**未消費（休眠）の復元チケットは、報告で消費・変異できない**——消費は materialize 開始のみ（→ [persistence](../platform/persistence.md)）。前のシェルから遅れて届く報告の扱いは、[端末ホスト](../terminal/host.md#反映されていない報告)が持つ。

Orbe は、届いた報告を、反映する前に確かめる——`report.sock` には `orbe-report` 以外のプログラムも書け、session_id は再開のコマンドに入り、文言は端末に出力されるため。

- **次の報告は、状態も含めて反映せず、端末ホストには反映したと答えて消させる。** 状態が上の 5 語でない。CLI 名が、空か、制御文字を含むか、64 バイトを超える。session_id が、上の規則を満たさないか、255 バイトを超える（CLI は session_id を記録のファイル名に使い、ファイル名の上限が 255 バイトのため）。一緒に届いたほかの報告は反映する。
- **文言と終了理由は、`orbe-report` と同じ無害化を通してから反映する。** 出所が、通知でもツールでもなければ、出所の無い文言として扱う。
- **[形を読めない報告](../terminal/host-connection.md#報告の形)も、反映せずに消させる。**

文言は **state の遷移で確定し直し、同じ state が続くあいだツール由来の文言はツール由来でない報告で上書きされない**（それ以外の組み合わせは上書きする）。1 つの待ちを複数の hook が順に報告する CLI があり（claude は AskUserQuestion のダイアログを開く時点で質問文を、その約 6 秒後に汎用の定型文を撃つ）、出所で守らないと具体的な文言が定型文に潰れるため。逆にツール由来でない報告どうしが上書きし合うのは、待ちの主体がこのタブのエージェントとは限らず（teammate の worker が出す承認要求はリーダーのタブへ届き、要求ごとに文言が違う）、保持すると別の待ちの文言が居残るため。

状態変化時刻は **state の値が実際に変わったときだけ**、[報告の時刻](#報告の時刻)に進める（同値の連続報告で Attention 一覧の並びが暴れない）。タブ消滅で保持値も消える（本配管はファイルに置かない。永続は snapshot 側 → [persistence](../platform/persistence.md)）。例外は、Orbe だけが落ちてシェルが動き続けたとき。報告と同一性は、変わるたびに[端末ホストへ預ける](../platform/persistence.md#動いている端末との照合)ので、開き直した Orbe が、状態変化時刻も含めて元に戻す。シェルが終わっていれば、報告は戻らない。戻しても、通知音は鳴らさない。Orbe が動いていない間の報告は、戻した値に[続けて反映する](#まとめて届いた報告)。hook 外の書き込みは、復元時と、動いている端末につなぎ直したときの再設定（[persistence](../platform/persistence.md)）と、端末ホストが落ちたときの報告の消去（再開できる同一性は残す → [terminal/core](../terminal/core.md#端末ホストが終わったとき)）と、`idle` への書き戻し——done のフォーカス消費とタブのコンテキストメニューによるリセット（[chrome](../chrome/chrome.md)）——のみ。`idle` への書き戻しは state だけを変え、同一性・文言・状態変化時刻は進めない。状態変化は `agent_state` イベントを emit し、chrome 更新と制御 API の履歴（[control/api](../control/api.md)）へ流れる。イベントが運ぶのは状態語（報告が消えたときは `clear`）と、その遷移の時点でタブが持つ文言・session id。`waiting` / `done` への実変化は通知音へも流れる（→ [sound](sound.md)）。

### ハーネスタブの状態投影との境界

ハーネスタブは `orbe-report` hook を通さず、実行エンジンから導出した 4 値状態（`waiting` / `working` / `done` / `idle`）を同じタブ状態スナップショットと `agent_state` イベント（`sessionId` なし）へ投影する（導出優先順位は [harness](harness.md)）。通知音・メニューバー一過性表示は端末タブと同一規則（`waiting` / `done` への状態変化エッジのみ、前面視認中タブは抑制）で発火し、1 タブ内で複数問い合わせが積まれても初回 `waiting` 遷移時のみ 1 回通知する。前面視認による `done` の既読消費は端末タブと同じく `stateChangedAt` を据え置いて `idle` へ戻す一方、ハーネスは真の状態をエンジンが保持するため、タブ右クリックの「エージェント状態をリセット」はハーネスタブでは無効化する。

### 報告の時刻

報告が持つ時刻を使う。Orbe が動いていない間の報告も、起きた時刻で表示し、記録するため。時刻が無いか、1970 年より前か、Orbe が受け取った時刻より後なら、受け取った時刻を使う。`report.sock` には `orbe-report` 以外のプログラムも書け、範囲の外の時刻は、経過時間の表示と[寿命ログ](../platform/session-log.md)で扱えないため。

### まとめて届いた報告

Orbe が受け取れなかった間の報告は、タブの端末につながったときに、まとめて届く（[画面側へ渡す](../terminal/host-connection.md#画面側へ渡す)）。届いた順に上の規則を 1 件ずつ当て、最後の値だけをタブに入れる——途中の状態を順に入れると、過ぎた状態の通知とイベントが続けて出るため。

- `agent_state` イベントは、前の状態と最後の状態が違うときに 1 回。
- 通知（音・メニューバー）は、途中で 1 度でも状態が変わり、最後が `waiting` / `done` のときに 1 回。前と最後の状態が同じでも出すのは、間に別の応答が終わっているため。
- [寿命ログ](../platform/session-log.md)には、同一性が替わるたびに、替えた[報告の時刻](#報告の時刻)で記録する。途中で始まって終わった会話も残る。

Orbe が反映した直後に落ちると、端末ホストが消す前の報告がもう一度届く。状態は同じ値になり、通知と寿命ログの記録は 2 回になることがある。

## 対象 CLI

claude / codex / agy の hook 定義あり。取得できる状態は CLI のフック粒度に依存し、claude は idle/working/waiting/done/clear（作業中のターンを Esc で中断すると hook が呼ばれず、次の入力まで working が残る。確認の待ちの間に Esc を押したときに残る状態は確かめていない）、codex は idle（中断）/working/waiting/done、agy は working/waiting（質問の待ちだけ）/done（詳細と、hook では取れない状態は [plugin-package](plugin-package.md)）。claude の背景のセッション（claude の常駐プロセスの下へ移した会話）の報告は、常駐プロセスを最初に起こしたタブに付き、そのタブの会話 ID（復元で再開する会話）も背景の会話のものに置き換わる（[plugin-package](plugin-package.md#デーモン経由の呼び出しの判定)）。

codex は、デーモンを使わずに動いているものの状態だけが報告される。Orbe が起こす codex はデーモンを使わない（[launch](launch.md#起動形態)）。タブのシェルで素の `codex` と打つと、デーモンが起動していればデーモン経由になり（0.157 以上の codex はデーモンを既定で起動する）、そのタブにも他のタブにも状態は付かない——デーモン経由の codex がどのタブの会話かを知る手段が無いため。手で起こすときは `codex --no-daemon` と打てば報告される。状態の表示（chrome）は本配管の範囲外、セッション ID の永続/resume は [persistence](../platform/persistence.md)。
