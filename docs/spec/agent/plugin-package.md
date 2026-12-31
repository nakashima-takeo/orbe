---
title: エージェントプラグイン（配布物）
description: claude / codex / agy へ届けるプラグインパッケージ app/agent-plugin/ の構造（claude・agy が共有するディレクトリと codex 専用のディレクトリ）・各 CLI の導入契約・codex の hook の承認・チャネル別のプラグイン名・デーモン経由の呼び出しの判定・MCP サーバー・.app 同梱と毎起動の実体化・CLI ごとの指紋記録による登録と入れ直し
updated: 2026-12-31
---

# エージェントプラグイン（配布物）

`app/agent-plugin/` は claude / codex / agy へ届けるプラグインパッケージ。各 CLI へ届けるものは 3 つある。1 つ目は状態追跡の hook で、Orbe の状態報告シムを呼び、[notify](notify.md) の経路で端末ホストへ報告する。2 つ目は MCP サーバーで、Orbe のタブで起こした agent に Orbe の MCP ツール（[api](../control/api.md) の MCP ブリッジ）を出す。3 つ目は claude だけの[確認に答える hook](notify.md#確認に答えるフック) で、質問と許可に、登録したデバイスから答えられるようにする。利用者は何も設定しない。ただし codex は、人が codex の画面で hook を一度承認するまで hook を走らせない（→ [codex の hook の承認](#codex-の-hook-の承認)）。プラグインには binary を入れず純テキストのまま保つ（シムが `.app` 同梱の `orbe-report` / `orbe-mcp` を env パスで指し、`orbe-request` は `orbe-report` と同じフォルダーから起動する）。パッケージルートには各 CLI の marketplace 定義と、各 CLI へ冪等導入する `install.sh` を置く。

プラグイン本体は 2 つのディレクトリに分かれる。

- **`plugins/<プラグイン名>/`**: claude と agy が読む。claude・agy のマニフェストと hook 定義、MCP 定義、状態追跡のシム・確認のシム・MCP のシム・空サーバーを持つ。claude の marketplace 定義はここを指し、agy はここを直接導入する。
- **`codex/<プラグイン名>/`**: codex だけが読む。codex のマニフェスト、codex の hook 定義、状態追跡のシム、MCP のシム、空サーバー、チャネルの刻印だけを持つ。codex の marketplace 定義はここを指す。

codex を分けるのは、codex が hook の承認を、導入したディレクトリ全体の中身に結び付けるため（→ [codex の hook の承認](#codex-の-hook-の承認)）。claude・agy のファイルと同じディレクトリに置くと、claude の hook 定義を直すだけで codex の hook が止まる。この 2 つのシムと空サーバーは `plugins/<プラグイン名>/` を正とし、リポジトリの `codex/<プラグイン名>/` には置かない。`.app` へ同梱するときにビルドがコピーして、codex のディレクトリが完成する（→ [`.app` 同梱と実体化](#app-同梱と実体化)）。シンボリックリンクにしないのは、codex が導入のコピーにリンクを含めないため。

## チャネル別のプラグイン名

**プラグイン名（＝marketplace 名＝`plugins/` 直下と `codex/` 直下のディレクトリ名）はチャネルごとに別**で、1 つの名前がパッケージの全出現箇所（両 marketplace 定義の name と source・3 つの plugin 定義の name・agy hooks のトップキー・3 つの MCP 定義のサーバー名・`plugins/` 直下と `codex/` 直下のディレクトリ名）を通る（[channel](../platform/channel.md)）。**agy は marketplace を持たず plugin 名だけで枠が分かれる**ため、marketplace 名だけ分けても 3 CLI が揃って分かれない。

## 各 CLI の marketplace/導入契約

実機で確定した契約（「marketplace add 成功」≠「plugin install 成功」）。

- **claude**: ルートの `.claude-plugin/marketplace.json` を読む。`plugin marketplace add <dir>` ＋ `plugin install`。**登録先をライブ参照する**ので、登録後に中身を書き換えれば次のセッションから新しい定義が走る。
- **codex**: ルートの `.agents/plugins/marketplace.json` を読み、その `source.path` が指すサブディレクトリ（`codex/<name>/`）を導入する（`source.path` がルート自身だと取り込まれない）。`plugin marketplace add <dir>` ＋ `plugin add`。**導入時のキャッシュコピーを読む**ので、登録先を書き換えても再導入まで新しい定義は届かない（`plugin list` の PATH 列は登録先を表示するため見分けにくい）。
- **agy**: marketplace 不要。本体 subdir を直接指す `plugin install`。導入はステージ先へコピーされ、フック実行 cwd はこのステージ済みプラグインルートになる。**ステージ済みコピーを読む**ので、codex と同じく再導入まで新しい定義は届かない。

`install.sh` はプラグインディレクトリ・プラグイン名・各 CLI のコマンドの時限（登録・一覧・導入の秒数。Orbe が決めて渡す）・対象の CLI 名（1 つ以上）を引数で受け、「渡したディレクトリの中身を、指定された各 CLI が読むものに順にそろえる」。claude は登録先をライブ参照するので、未導入のときだけ導入する（導入済みなら unchanged）。導入済みかどうかは一覧（`plugin list`）のこのプラグインの行で見る。行は無効にしても残るので、あれば一覧の成否によらず導入済み。行が無いことを未導入と読むのは一覧が最後まで出た（成功した）ときだけで、一覧が失敗した（打ち切りを含む）ときは導入を試みず error にする——`plugin install` は無効にしたプラグインを有効へ戻すので、導入済みかどうか分からないまま導入すると、利用者が無効にした設定を黙って覆す（codex の一覧を読めないときと同じ理由。その CLI の指紋を記録しないので次の起動でやり直す）。codex と agy はコピーを読むので入れ直す。利用者がプラグインを無効にした設定は残す。ただし claude には既知の制約がある。一覧が成功しても、表示の形だけが変わってこのプラグインの行を見つけられないときは、未導入と読んで導入するので、無効にした設定が有効へ戻る（claude の一覧は人向けの表示を読む作りで、表示の形の変化と未導入を見分けられない）。

- codex は marketplace の追加（冪等）のあと `plugin add` し、キャッシュのコピーを丸ごと置き換える。`plugin add` は必ず有効へ戻すので、利用者が無効にしていれば入れ直さない（unchanged）。有効に戻したあとは、次に中身が変わるまで古いコピーのまま。一覧（`plugin list --json`）を読めない（打ち切り・出力の形の変化）ときは、無効かどうか分からないので入れ直さず error にする——その CLI の指紋を記録しないので次の起動でやり直す。codex の出力の形が恒久的に変わると、起動のたびに codex だけ `install.sh` が走り（登録済みの他 CLI は巻き込まない）、codex のコピーは更新されない。
- agy は `plugin install` し直す。ステージ先は中身どおりに置き換わり（消したファイルも消える）、有効/無効の設定は残る。

### codex の hook の承認

codex は新しい hook・変わった hook を、人が承認するまで走らせない。承認は起動時に codex が出すダイアログ（「Hooks need review」）か `/hooks` で行う。承認は hook の定義と、導入されたプラグインのディレクトリ全体の中身に結び付く。codex が導入するのは codex 専用のディレクトリだけなので、claude・agy のファイル（マニフェスト・hook 定義など）だけが変わって入れ直しても承認は保たれる。codex 専用のディレクトリの中身（codex のマニフェスト・hook 定義・シム・空サーバー）が変わって入れ直すと、承認し直すまで codex の hook は報告しない。承認が無くても、[端末への状態の通知](notify.md#codexagy-の状態)が届くタブでは状態が表示されるが、会話 ID と応答文は hook が運ぶので、会話の復元と `orb agent prompt` の応答文には承認が要る。Orbe は利用者の codex の設定に承認を書き込まず、承認を飛ばす起動引数も付けない——その引数は他のすべての hook の承認も飛ばすため。claude のフォルダの信頼と同じく、codex と人のあいだの手続きとする。承認のダイアログが出ている間は、最初の入力を添えた起動も人の応答を待つ。

自分の枠かどうか（claude の導入済み・codex の無効）は名前の**完全一致**で見る——前方一致だと別チャネルの枠を自分のものと誤認する（claude は `<name>@<name>`、codex は JSON 出力の plugin ID）。

hook からシムを呼ぶ経路も CLI ごとに違う: claude / codex はそれぞれのプラグインルート env 変数を展開して絶対パスで呼ぶ。agy は相対パスで呼ぶ（cwd がステージ済みプラグインルートである契約に依存）——agy は 1.5.3 からプラグインのルートを環境変数で渡すが、それより古い版は渡さないので、どの版でも動く相対パスにする。

## チャネル判定

状態追跡のシムと確認のシムと MCP のシムは、どれも**自分と同じチャネルのタブからの呼び出しにだけ応える**。プラグインのルートの `channel`（実体化時に Orbe が刻む、チャネルの bundle ID）とタブの `ORBE_BUNDLE_ID` を突き合わせ、食い違えば応えない（状態追跡と確認は no-op、MCP は空サーバー）。dev / release の plugin は別枠として両方 enabled になり、CLI は有効な全 plugin の hook と MCP サーバーを全セッションで走らせるため。判定材料が片方でも欠けたら通す——状態追跡を黙って殺さない。刻印は、どのシムも使う事実なので、片方の持ち物（`hooks/`）ではなくプラグインのルートに置く。ルートは 2 つ（`plugins/<name>/` と `codex/<name>/`）あり、実体化が両方の直下に同じ刻印を書く。codex と agy はそれぞれのプラグインのディレクトリだけをコピーして導入するが、刻印はその中にあるので届く（claude は実体化先をそのまま読む）。

## デーモン経由の呼び出しの判定

同梱の `orbe-report` と `orbe-mcp` は、**codex からの呼び出しには、codex が直接起動したプロセス（起点）の親が制御端末を持つときだけ応える**。持たなければ、`orbe-report` は何も送らずに終わり、`orbe-mcp` はツールを出さない（tools/list は空、tools/call は未知のツールのエラーを返す）。

起点の親は、会話を動かしているプロセス。デーモンを使わない codex（Orbe が起こす codex → [launch](launch.md#起動形態)）では、それはタブの端末で動く codex 自身で、環境はそのタブのもの。デーモン経由の codex では、それは端末から切り離された常駐プロセスで、環境はデーモンを起動した時点の誰かの端末のもの（Orbe の外で起こしていれば `ORBE_*` を持たない）——今の会話のタブとは関係が無く、そのまま応えると、状態が別のタブに付き、MCP のブリッジは、デーモンを起動した端末の Orbe（別のチャネルのこともある）につながって、Orbe の外の端末の会話にもツールを出す。デーモン経由の codex がどのタブの会話かを知る手段は無いので、取り違えた身元で応えるより応えない。起点またはその親のプロセス情報を読めないとき（先頭のシェルが先に終わった、など）も応えない。`orbe-report` は、この起点の親の起動引数で、codex が[非対話で起動された](notify.md#orbe-report-agent-state-の契約)かも見分ける。この判定は `orbe-mcp` には掛けない——非対話の codex も Orbe のツールを使うため。

起点は呼び出しの種類ごとに決まる。

- **hook（`orbe-report`）: 自分のセッションの先頭。** codex は hook を、利用者のログインシェルにコマンドを渡し、新しいセッションの先頭として起動する。シェルが最後のコマンド（シム）に exec で置き換わるなら先頭は `orbe-report` 自身（シムも `orbe-report` に exec で置き換わる）、置き換わらないなら先頭はそのシェルで、どちらでも先頭の親は会話を動かしているプロセス。グループでなくセッションで取るのは、シェルがジョブ制御でコマンドを別のグループへ移しても、セッションは変わらないため。
- **MCP サーバー（`orbe-mcp`）: 自分のプロセスグループの先頭。** codex は MCP サーバーを、シェルを挟まず、新しいプロセスグループの先頭として起動する。セッションは会話を動かしているプロセスと同じままなので、セッションの先頭は起点にならない。

この新しいセッションやプロセスグループは、codex が子孫ごと止めるために自分で作るもので、その先頭は codex が直接起動したプロセス。間のシェルやシムが exec するかどうかで先頭は変わらないので、判定はシェルの種類・ログイン設定・シムの書き方に左右されない。規則は codex が hook を新しいセッションで、MCP サーバーを新しいグループで起動することに依る（codex 0.167.0 の実物で確かめた）。codex がこの起動の形を変えたら、規則を見直す。

判定が言えるのは「codex のデーモン（端末から切り離されたプロセス）が起動した呼び出しではない」ことまでで、環境がそのタブのものであることは確かめない。端末を持つ仲介が環境を抱えて配る場合（tmux など）は、身元は環境の申告のまま。判定を掛けるのは codex だけ。agy は hook も MCP サーバーも自分の直接の子として、自分と同じプロセスグループ・同じ端末で起動し、環境を受け継がせる（agy 1.5.13 の実物で確かめた）——デーモンを挟まないので、環境は agy が動くタブのもの。claude も、hook を自分の直接の子として起動し（hook のプロセスは新しいセッションの先頭になり、制御端末を持たない）、MCP サーバーを自分と同じプロセスグループ・同じ端末で起動して、どちらにも環境を受け継がせる（claude 2.1.330 の実物で確かめた）。例外は claude の背景のセッション（下）。CLI 名は、`orbe-report` は第 1 引数で、`orbe-mcp` は codex の MCP 定義が渡す引数で受ける。

claude の背景のセッション（空の入力欄での ←・`/bg`・終了時の「Move to background and exit」で、claude の常駐プロセスの下へ移った会話）は、タブの claude の子ではなく、常駐プロセスの下の別のプロセスとして動く。その hook と MCP サーバーは、常駐プロセスを最初に起こしたタブの環境（`ORBE_TAB` など）を持つ——別のタブから背景へ移したセッションも同じ。そのため、状態は常駐プロセスを最初に起動したタブに付き、MCP ブリッジはその環境から[接続先を決める](../control/cli.md#文脈解決)。背景のセッションと待機用の会話の報告もそれぞれの会話 ID を運ぶので、そのタブの状態と会話 ID は、タブの claude の報告と背景の報告で入れ替わる（[notify](notify.md#状態の保持と-reset) の保持の規則）。最後に届いた報告が背景のものなら、復元ではその会話が再開される。背景の会話の終わり（`claude stop` で止めたときなど）も、タブの claude が動いていても、そのタブへ clear を報告し、そのタブの状態と会話 ID を消す。背景へ移した会話は新しい会話 ID を持つ。常駐プロセスは、まだ入力の無い待機用の会話も起こし、その会話の hook も状態を報告する。← で背景へ移したとき、タブの claude は終了を報告しない（タブの状態は残る）。`/bg` と「Move to background and exit」では、タブの claude が終了を報告して終わる。背景のセッションの環境には `CLAUDE_JOB_DIR` が入り、タブの claude が呼ぶ hook と MCP サーバーには入らない。ただし、一覧から開き直しても、別のタブから `claude attach` で開いても、hook を呼ぶのは背景のプロセスのままで、同じく `CLAUDE_JOB_DIR` を持つ。そのため、利用者がタブで開き直して入力しているセッションと、背景のままのセッションは見分けられない。背景のセッションの報告を落とすと、開き直して続けている会話の状態と通知も出なくなるので、判定は掛けない（claude 2.1.330 の実物で確かめた）。背景のセッションの起動の種別は対話なので、`orbe-report` の[非対話の起動の判定](notify.md#orbe-report-agent-state-の契約)にも当たらない。例外は、起動の種別が `sdk-cli` の claude が常駐プロセスを最初に起こしたときで、notify の既知の制約が持つ。

判定をシムでなく同梱の実行ファイルに置くのは、判定が見るのが呼び出しの親子関係の事実で、プラグインのコピーの事実ではないから。同梱の実行ファイルに置けば、判定はタブを開いた Orbe の版と必ず一致し、直しても codex のコピーが変わらない（hook の承認が外れない）。

## MCP サーバー

プラグインは状態追跡の hook に加えて MCP サーバーを 1 つ持つ。**サーバー名はプラグイン名と同じ**（[channel](../platform/channel.md)）——codex はサーバー名がプラグインをまたいで共通なので、dev と release で分けないと片方しか起動しない。宣言は hooks と同じく各 CLI のマニフェストが自分の定義だけを指し、どれも `mcp/orbe-mcp.sh`（MCP シム）を起動する。

- **claude**: `.claude-plugin/plugin.json` の `mcpServers`。プラグインルート変数を展開した絶対パスで呼ぶ（相対パスでは起動に失敗する）。
- **codex**: codex 専用のディレクトリの `.codex-plugin/plugin.json` の `mcpServers`。cwd をプラグインルートにした相対パスで呼び、そのディレクトリにコピーした MCP シムを起動する。codex は既定の環境変数（`HOME`・`PATH` など）に加え、`env_vars` に指定した変数を渡す。配布定義で指定するのは、[タブの環境変数](notify.md#tab-identityenv-で運ぶ)のうち `ORBE_MCP_BIN`・`ORBE_BUNDLE_ID`・`ORBE_SOCK` の 3 つ。引数の `codex` はブリッジの[デーモン経由の呼び出しの判定](#デーモン経由の呼び出しの判定)に使う。
- **agy**: プラグインのルートの `mcp_config.json`。相対パスで呼ぶ——agy は MCP サーバーをステージ済みプラグインルートを cwd にして起こし、相対の command をそこから解く。親の環境（`ORBE_MCP_BIN` など）はそのまま MCP サーバーへ渡る。Orbe の外では空サーバーが接続できたサーバーとして扱われ、print モードでも対話画面でも警告は出ない（HOME を一時ディレクトリに差し替えた隔離環境の agy で確かめた）。

プラグインのルートに `.mcp.json`（claude も codex も既定の置き場として読む）は置かない。

MCP シムは、`ORBE_MCP_BIN` が実行可能でチャネル判定を通過すると、各 CLI から受け取った引数と環境変数を引き継いで、そのパスの `orbe-mcp` を起動する。実行ファイルはタブを開いた `.app` の同梱版を使う。プラグインにバイナリを入れないのは、ブリッジのツール定義を、タブを開いた Orbe の制御 API の版とそろえるため——実体化先や codex / agy のコピーは同じチャネルの別ビルドと共有され、古いまま残りうる。ブリッジは受け取った環境変数から、[`orb` と共通の規則](../control/cli.md#文脈解決)で接続先を決める。

それ以外（Orbe の外・別チャネルの Orbe のタブ・同梱の無い Orbe・[制御ソケットを渡せない](../control/api.md#トランスポート)タブ・ハーネスの会話）では、シムは**ツール 0 個の空サーバー**（`mcp/empty-server.pl`）へ exec する。即終了させないのは、CLI がプラグインの MCP サーバーを全セッションで起こし、接続失敗を毎回警告するため。Orbe の外にはバイナリが無いので、空サーバーは macOS 標準の perl で書く。改行区切りの JSON-RPC を読み、initialize には tools を名乗らない capabilities で、tools/list には空の一覧で、ping には空で応え、それ以外の要求は method not found を返す。通知と読めない行には応えない。

ハーネスの会話の CLI は `ORBE_MCP_BIN` を受け取らない（[notify](notify.md#tab-identityenv-で運ぶ)）ので、プラグインの MCP サーバーは空サーバーになる。会話には Orbe が同じツールを `orbecontrol` として直接渡す（[harness](harness.md#orbe-の操作orbecontrol)）ため、プラグインの側にも並べて 2 組にはしない。

## event→state 対応

codex・agy では、[端末への状態の通知](notify.md#codexagy-の状態)が届くタブの状態は通知が決め、hook の報告からタブに反映するのは、会話 ID と質問と、codex では応答文だけ。下の codex・agy の状態と、取れない状態は、通知が届かないタブのもの。

- **claude**: SessionStart(startup|resume|clear|fork)→idle / UserPromptSubmit→working / Notification(permission_prompt|worker_permission_prompt)→waiting / Notification(quota_auto_resume_disabled)→done / PreToolUse(AskUserQuestion|ExitPlanMode)→waiting / PostToolUse(AskUserQuestion|ExitPlanMode)→working / PostToolBatch→working / Stop→done / StopFailure(rate_limit 以外の種別)→done / Interrupt→idle / SessionEnd→clear。SessionStart は matcher で会話が始まる・切り替わる source に絞る——compact も SessionStart を発火し、自動 compact はターンの途中で走るので、絞らないと作業中の agent を idle と誤認する。StopFailure（API エラーで終わったターン。Stop の代わりに発火する）もターンの終わりとして done に対応づける——対応づけないと、終わったのに working が残る。ただし usage limit（`rate_limit`）は matcher で外す：claude はその場でリセットを待って自分で続けるので、これを終わりとすると、まだ続くターンが done に見える。リセット待ちが続きなしに終わったこと（Notification の `quota_auto_resume_disabled`）を終わりとする。ターンを中断（Esc・Ctrl+C）すると Stop は呼ばれず Interrupt（2.1.335 から）だけが呼ばれるので、codex と同じく idle に対応づける。matcher は付けない——matcher が絞るのは誰が止めたかで、中断・権限の拒否・会話の巻き戻しのどれも、誰が止めたかによらず、ターンが応答なしに終わったことを表すため。通知が届くタブでは、中断を[通知が決める](notify.md#claude-の実行と応答の終わり)。届かないタブでは、2.1.335 より前の claude を中断すると、次の入力まで working が残る——知らない名前の hook は無視され、残りの hook は動く。matcher は `rate_limit` 以外の種別を列挙するので、claude が新しい種別を足すとその種別のターンは working のまま残る。Notification は matcher で permission 待ちの notification_type に絞る——絞らないと idle（無操作）等でも発火し waiting を誤認するため（matcher に外れた通知はフックコマンド自体が走らない）。Stop は、バックグラウンドの作業が残っていれば working に読み替える。claude が[端末へ送る状態の通知](notify.md#端末への状態の通知)が届くタブでは、終わった応答を[いつ完了とするか](notify.md#応答の終わり)と、待ちの始まりと終わりを、通知が決める。届かないタブでは hook が決め、待ちの解除は種類ごとに経路が分かれる——ツールの待ち（AskUserQuestion / ExitPlanMode）は待つツールが事前に確定するので同じ matcher の PostToolUse が応答の瞬間に解除し（matcher 無しにすると並列に走る無関係なツールの完了でも発火し waiting が潰れる）、permission の待ちはどのツールが承認されるか事前に分からないのでバッチ解決（PostToolBatch・matcher の概念を持たないイベント）で解除する。
- **codex**: UserPromptSubmit→working / PermissionRequest→waiting / Stop→done / Interrupt→idle。turn を中断（Esc）すると Stop は出ず Interrupt だけが出るので、これを受けないと中断後も working が残る。中断は人が目の前で止めた操作で応答を終えたのではないので、done（通知音が鳴る）でなく idle に対応づける。通知が届かないタブで取れない状態: 起動直後の idle は取れない——codex の SessionStart は、起動時ではなく、最初の入力でターンが始まった時点で呼ばれるので配線しない。API のエラーで終わったターンでは Stop も Interrupt も呼ばれないので、次の入力まで working が残る。承認の時点で呼ばれる hook は無いので、承認したツールが終わるまで waiting が残る。ツールが終わった後は、次のモデルへの要求の前に呼ばれる hook（PreModelRequest）があるが配線していないので、次の報告（ターンの終わりなど）まで waiting が残る。
- **agy**: PreInvocation→working / PreToolUse(ask_question)→waiting / PostToolUse(ask_question)→working / Stop→done。質問の待ちは claude の AskUserQuestion と同じく待つツールが事前に確定する待ちで、同じ matcher の PreToolUse が立て、PostToolUse が解く。matcher を絞るのも claude と同じ理由で、並列に走る無関係なツールの完了で waiting が潰れないため。人を待つツールとして観測できたのは `ask_question` だけ。質問をスキップ（Esc）しても PostToolUse が出るので、答えたときと同じ経路で解ける。Stop は、バックグラウンドの作業が残っていれば working に読み替える（[notify](notify.md)）。計画モードの計画の承認は、計画を書き出したターンの終わり（Stop）の後に待つので、通知が届かないタブでは done として見える。通知が届かないタブで取れない状態と理由: 起動直後の idle は取れない——agy の SessionStart は新しい会話の最初の入力の後に呼ばれ、起動時・再開時には呼ばれないので配線しない。コマンド実行などの確認の待ちは、PreToolUse が確認の前に呼ばれ、確認の有無で変わらないので取れない（Orbe は確認を出させない引数で agy を起動する → [launch](launch.md#起動形態)）。Esc で中断しても hook は何も呼ばれず、working が残る。終了時の hook は無いので clear は報告されない。最初の入力を添えない起動では、[フォルダの信頼](launch.md#agy-のフォルダの信頼)の確認の画面の間も hook は呼ばれない。

### hook の打ち切り

CLI は、hook が終わるまで会話の処理を止めて待ち、時間を過ぎると打ち切る。短いのは次の 3 つ。`orbe-report` が待つ時間の上限（[notify](notify.md#orbe-report-agent-state-の契約)）は、最も短い codex の中断に合わせて決める。

| CLI | 打ち切るまで |
|---|---|
| claude | 会話の終わり（`SessionEnd`）は 1.5 秒で、プラグインの hook 定義では延ばせない（[資料](https://code.claude.com/docs/en/hooks)） |
| codex | 中断（`Interrupt`）は 1 秒（[資料](https://learn.chatgpt.com/docs/hooks.md)） |
| agy | すべての hook に、hook 定義で 5 秒を指定している |

claude の[確認に答える hook](notify.md#確認に答えるフック)（`PermissionRequest`）には、hook 定義で 24 時間を指定している。答えを待つ間、動き続けるため。指定しなければ 10 分で打ち切られる。打ち切られても、確認は Mac の画面に残る。

## `.app` 同梱と実体化

`build-app.sh` が `app/agent-plugin/` と、状態報告 CLI `orbe-report`・答えを待つ `orbe-request`・MCP ブリッジ `orbe-mcp` をバンドルへ同梱する（実行ビット保持・binary は app 署名対象）。シムはこれらの binary を env 越しに `exec` する。同梱するとき、`plugins/<プラグイン名>/` の状態追跡のシム・MCP のシム・空サーバーを `codex/<プラグイン名>/` へコピーし、プラグイン名を dev チャネルの名前へ置き換える処理を両方のディレクトリに掛ける。同梱物は完成した配布物で、実体化はそれを安定パスへコピーして刻印を足すだけ。

Orbe は**起動ごとに**同梱パッケージを **state フォルダの下の安定パス**（[persistence](../platform/persistence.md)。常用なら Application Support 配下で、bundle id 由来なのでチャネルごとに別——[channel](../platform/channel.md)。テスト用に実体化先を差し替える seam を持つ）へ実体化する（tmp へコピー→原子的差し替え＝冪等・途中失敗でも既存を壊さない・実行ビット保持）。毎起動やり直すのは、claude が登録先ディレクトリをライブ参照するため——同梱が更新されても実体化が走らなければ古い定義が読まれ続ける。安定パスを使うのは `marketplace add` が記録する登録先が消えて dangling しないため（`.app` を消しても manifest は読める）。実体化のときチャネルの bundle ID（[channel](../platform/channel.md)）を 2 つのプラグインのルートの `channel` へ刻む。

**隔離インスタンス（`ORBE_STATE_DIR`）は実体化も各 CLI への登録もしない**（下の入れ直しも初回オンボーディングもしない）。実体化を読むのは登録だけなので、登録しないなら実体化も要らない。登録は利用者の CLI の設定そのもの——claude の marketplace の登録先、codex / agy のコピー——を書き換え、検証のために起こした Orbe が利用者の agent の中身を差し替えてしまう。隔離インスタンスのタブの agent は、常用の Orbe が登録したプラグイン（hook・MCP のシム）で動き、シムが exec する `orbe-report` / `orbe-request` / `orbe-mcp` は隔離インスタンスの `.app` のもの。

オンボーディング完了後の無音登録は**CLI ごとに未登録または中身の指紋が変わったときだけ**走らせる: 最後に登録できた実体化済みパッケージの指紋（全ファイルの相対パスと中身から作る SHA-256）を CLI ごとに覚え、CLI 検出（[launch](launch.md#検出と利用可能集合)）で見つかった CLI のうち未記録または今回実体化した中身の指紋と違うものだけを対象に `install.sh` を無音でバックグラウンド実行する。オンボーディング後に新しく導入された CLI は、アプリ起動時または起動パレットの再走査で検出された時点で未記録としてその CLI だけが登録され、既に同じ指紋で登録済みの CLI は走らない。無音登録はバックグラウンドで非同期に走り、タブや起動パレットからの CLI 起動は登録の完了を待たない。再検出の直後にそのまま起動した初回セッションには登録が間に合わないことがある。codex / agy は自分のコピーを読むので、パッケージの中身が変わったときは入れ直さなければ更新が届かない。名前も刻印もパッケージの中にあるので、チャネルの違いも指紋の違いに含まれる。指紋はパッケージ全体から作るので、claude・agy のファイルだけが変わっても codex は入れ直されるが、codex 専用のディレクトリの中身が同じなら codex の hook の承認は保たれる。成功した CLI ごとに指紋を更新し、失敗した CLI は同じ起動中には繰り返さず次回起動でその CLI だけを再試行する。CLI 別の指紋記録をまだ持たない利用者は、検出された各 CLI が未記録として一度そろえられる。

指紋の記録は導入済みの印と同じ `app-state.json` に置く（[persistence](../platform/persistence.md)）。

## 初回オンボーディング

Orbe は初回起動時にオンボーディング overlay を出す（scrim クリックでは閉じない）。検出未完了の間はスピナーを見せて確定を止め、完了で検出 CLI を見せてデフォルトエージェントを選ばせ（↑↓選択・⌘↑↓ で先頭/末尾へジャンプ・行はホバーで選択が追従し、行タップは「始める」と同じ確定〔検出中は不発〕）、「始める」で**起動時に実体化済みの安定パス**と表示中の検出 CLI を引数に `install.sh` を子プロセス PATH（[shell-path](../platform/shell-path.md)）付きでバックグラウンド実行する。per-CLI のライブ進捗（待機/導入中/完了/失敗/スキップ〔未検出 CLI〕）を表示する。

**1 つ以上導入できて 1 つも失敗しなければ**導入済みの記録（[persistence](../platform/persistence.md)）と導入できた CLI ごとの指紋を残して閉じ、そうでなければ何も残さず閉じて次回起動で再表示する——検出 CLI が全てスキップに落ちた完了も「導入できていない」側に置く（導入済みの印を残すと初回画面が二度と出ず、状態追跡が無音のまま止まる）。検出ゼロでの「始める」は導入を走らせず、何も記録せずに閉じる。`install.sh` は指定された各 CLI を検出し開始時・完了時に 1 行ずつ状態を出力（Orbe が行ストリームで読む・出力は全行が届いてから完了を報せる）。各 CLI のコマンドには時限があり、過ぎたら終了を要求（SIGTERM）し、猶予の後も残っていれば強制終了（SIGKILL）する——agy は SIGALRM では終わらないので、時限を SIGALRM で CLI へ直に知らせる形では打ち切れない。打ち切った CLI が終了コード 0 で終わっても失敗とする（agy は SIGTERM を受けて 0 で終わることがある）。打ち切りが届くのは起こした CLI のプロセスだけで、その CLI が起こした子プロセスは残りうる。隔離インスタンス・同梱物が無い（`.app` の外で動くテスト）・既に導入できている、のどれかならオンボーディングは出ない。
