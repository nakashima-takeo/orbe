import Foundation

func obj(_ pairs: [(String, Any)]) -> [String: Any] { Dictionary(uniqueKeysWithValues: pairs) }
func strProp(_ desc: String) -> [String: Any] { ["type": "string", "description": desc] }
func intProp(_ desc: String) -> [String: Any] { ["type": "integer", "description": desc] }
func boolProp(_ desc: String) -> [String: Any] { ["type": "boolean", "description": desc] }
func objectProp(_ desc: String) -> [String: Any] { ["type": "object", "description": desc] }
func choiceProp(_ desc: String, _ choices: [String]) -> [String: Any] {
  ["type": "string", "enum": choices, "description": desc]
}
func strArrayProp(_ desc: String) -> [String: Any] {
  ["type": "array", "items": ["type": "string"], "description": desc]
}

func schema(_ props: [String: Any], required: [String] = []) -> [String: Any] {
  ["type": "object", "properties": props, "required": required]
}

let readOnlyAnnotation: (String, Any) = ("annotations", ["readOnlyHint": true])

let waitOnlyTools: Set = ["wait_for_event", "job_run_wait"]

let instructions =
  "Orbe（この Mac の作業環境）のタブ・workspace・エージェントと、ジョブを操作する。"
  + "ジョブは、コマンドと AI エージェントのステップをつないだ処理で、予定（cron・営業日）、コマンドの監視、"
  + "イベント、ほかのジョブの完了で自動で起動する。定期実行や自動化を頼まれたら、job_guide で書き方を読み、"
  + "job_dry_run で検証してから job_set で登録する。"

let tools: [[String: Any]] =
  [
    obj([
      ("name", "list_workspaces"),
      readOnlyAnnotation,
      (
        "description",
        "Orbe の全 workspace を列挙する（id・名前・root path・タブ数・アクティブか・休眠 agent 数 dormantAgentCount"
          + "〔休眠端末エージェントと休眠ハーネスタブの合算。終わっていないジョブの実行が使っている会話は除く〕）。"
      ),
      ("inputSchema", schema([:])),
    ]),
    obj([
      ("name", "list_tabs"),
      readOnlyAnnotation,
      (
        "description",
        "タブを列挙する（workspaceId を省けば全 workspace）。tabId（操作の宛先）・所属 workspace・kind（terminal / harness）・"
          + "title（画面と同じ表示名）・cwd（休眠ハーネスタブは保存時のキャッシュ値）・"
          + "agentState（接続中・接続済みのハーネスも対象。休眠・未接続は null。初回送信時の接続失敗は未接続のまま未読時は done、既読後は null）・"
          + "agentSessionId（ハーネスは常に null）・その workspace で選択中か（active）を返す。"
          + "応答の seq はこの時点のイベント履歴位置（他の成功応答も同じく seq を持つ）。"
      ),
      ("inputSchema", schema(["workspaceId": strProp("この workspace のタブだけに絞る（未知 id はエラー）")])),
    ]),
    obj([
      ("name", "list_agents"),
      readOnlyAnnotation,
      (
        "description",
        "対象 workspace で利用可能なエージェント（claude / codex / agy。PATH 検出またはカスタム起動コマンド設定済み）を列挙する。"
          + "各要素は command・path（PATH 未検出時は null）・launchCommand（カスタム起動コマンド設定時のみ）。"
          + "spawn_agent の command に渡す候補源。利用可能なものが無ければ空配列を返す。"
      ),
      (
        "inputSchema",
        schema(["workspaceId": strProp("この workspace の実効設定で解決する（省略時アクティブ。未知 id はエラー）")])
      ),
    ]),
    obj([
      ("name", "get_tab_text"),
      (
        "description",
        "端末タブの画面テキストを平文で取得する（端末専用。ハーネスタブでは tab is not a terminal エラー）。"
          + "scrollback=true で履歴全体、false で最新の画面だけ。端末から文字が届かなければ "
          + "terminal not responding エラーになり、空の画面とは区別できる。"
          + "まだ起動していないタブでは tab is dormant エラーになる。"
          + "画面に確認が無く、まだ出ていない claude のサブエージェントの許可があれば、画面に出して "
          + "confirmation not on the screen yet エラーになる。もう一度読むと確認が見え、send_key で答えられる。"
      ),
      (
        "inputSchema",
        schema(
          ["tabId": intProp("対象タブ ID"), "scrollback": boolProp("履歴全体を含めるか（既定 false）")],
          required: ["tabId"])
      ),
    ]),
    obj([
      ("name", "send_text"),
      (
        "description",
        "端末タブへテキストをペースト相当で送る（生の入力。端末専用で、ハーネスタブでは tab is not a terminal エラー）。"
          + "bracketed paste 下では改行を含めても"
          + "自己実行せずプロンプトに留まる。コマンドを実行するには送信後に send_key で enter を送る。"
          + "エージェントに問うなら prompt_agent を使う。応答の seq はこの送信以前の履歴位置で、"
          + "wait_for_event の after に渡せる。"
          + "画面に確認が無く、まだ出ていない確認があれば、何も送らずに "
          + "confirmation not on the screen yet エラーになる"
          + "（get_tab_text の説明）。"
      ),
      (
        "inputSchema",
        schema(
          ["tabId": intProp("対象タブ ID"), "text": strProp("送るテキスト")],
          required: ["tabId", "text"])
      ),
    ]),
    obj([
      ("name", "send_key"),
      (
        "description",
        "端末タブへキーを送る（端末専用。ハーネスタブでは tab is not a terminal エラー）。"
          + "名前付きキー: enter / return / tab / escape / esc / space / backspace / "
          + "delete / up / down / left / right / home / end / pageup / pagedown。単一の Unicode 文字"
          + "（制御文字と '+' は不可）にも ctrl / alt / shift を付けられる（'ctrl+c' / 'ctrl+l' / "
          + "'alt+b'）。shift は大文字化（'shift+a' は A）。cmd は名前付きキーにだけ付けられる"
          + "（単一文字に付けると拒否）。端末のキー割り当てを通らず、タブのプログラムへ直接届く。"
          + "単語の移動は alt+b / alt+f、行頭・行末は ctrl+a / ctrl+e、行の削除は ctrl+u。"
          + "画面に確認が無く、まだ出ていない確認があれば、何も送らずに "
          + "confirmation not on the screen yet エラーになる"
          + "（get_tab_text の説明）。"
      ),
      (
        "inputSchema",
        schema(
          ["tabId": intProp("対象タブ ID"), "key": strProp("キー名（修飾は + 連結。例 'ctrl+c'）")],
          required: ["tabId", "key"])
      ),
    ]),
    obj([
      ("name", "spawn"),
      (
        "description",
        "新しいタブを開く。command 省略時はシェル、指定時はそのコマンドを直接起動。戻り値は新タブ ID（tabId）。"
          + "端末を起動できない間は、タブを開かずに terminal host not available エラー。"
      ),
      (
        "inputSchema",
        schema([
          "workspaceId": strProp("開く workspace（省略時アクティブ。未知 id はエラー）"),
          "cwd": strProp("作業ディレクトリの絶対パス（省略時アクティブタブ由来）"),
          "command": strProp("シェルの代わりに起動するコマンド（絶対パス推奨）"),
          "select": boolProp("false で選ばずに起こす（人が見ているタブを変えない。既定 true）"),
        ])
      ),
    ]),
    obj([
      ("name", "spawn_agent"),
      (
        "description",
        "対象 workspace で利用可能なエージェント（PATH 検出またはカスタム起動コマンド設定済み）を新タブで起こす。"
          + "GUI の起動と同じ経路（未設定時は解決済み絶対パス、カスタム設定時は /bin/sh -c・login shell の PATH 注入）"
          + "を通るので、シェルの PATH に依存する子プロセスも動く。command 省略時は対象 workspace の実効デフォルト"
          + "（起動対象・既定解決は外部 CLI claude / codex / agy 限定。default-agent が harness のときは外部 CLI 先頭へフォールバック）。"
          + "workspaceId を指定してもその workspace は**前面化しない**（手元の画面は動かない）。"
          + "戻り値は tabId / workspaceId / agent{command,path,launchCommand?} / ready / seq。"
          + "claude は準備できた（最初の idle）まで待ち ready:true と agentSessionId（実 session ID）を"
          + "返すので、続けて prompt_agent を送れる。ready:false は prompt を送れる保証が無い——codex / agy は"
          + "準備できたことを待てないので即返り、時間切れ（timedOut:true）ならタブは開いたが報告がまだ来ていない。"
          + "端末を起動できない間は、タブを開かずに terminal host not available エラー。待つ間に端末の起動に"
          + "失敗すると agent exited エラー。"
          + "prompt は会話の最初の入力で、起動の引数として agent に渡る（claude / codex / agy のどれでも使える）。"
          + "prompt を渡すと agent はすぐその入力に取り掛かるので、ready は agent によらず false になる。"
          + "続けて prompt_agent を送らず、結果は、この応答の seq を起点に wait_for_event で待つ（手順は"
          + "wait_for_event の説明）。"
          + "codex への最初の入力は prompt に渡す——起こした直後の codex のタブへ prompt_agent / send_text で送ると、"
          + "起動時の画面（更新の案内など）の既定の選択肢を enter が確定することがある。claude には、prompt を"
          + "渡さずに起こして prompt_agent で問う形も使える（結果を 1 回で受け取れる）。"
      ),
      (
        "inputSchema",
        schema([
          "command": strProp("起動する agent（list_agents の command。省略時は対象 WS の実効デフォルト）"),
          "workspaceId": strProp("開く workspace（省略時アクティブ。未知 id はエラー）"),
          "cwd": strProp("作業ディレクトリの絶対パス（省略時は対象 WS のアクティブタブ由来）"),
          "prompt": strProp("会話の最初の入力（起動の引数として渡す。空文字は省略と同じ）"),
          "timeoutMs": intProp("準備完了を待つ上限 ミリ秒（既定 30000）"),
        ])
      ),
    ]),
    obj([
      ("name", "resume_agent"),
      (
        "description",
        "既存セッションを再開する形でエージェントを新タブで起こす（claude --resume / codex resume / agy --conversation）。"
          + "既に同じ会話が生きたタブにあれば新規起動せずそのタブ（所属 workspace の workspaceId・agent、再解決不能時は"
          + " {command, path: null}）を即返す。このときの ready は、そのエージェントに今すぐ入力できるか。"
          + "エージェントが終了・一時停止でシェルに戻ったタブも返すが（ready:false）、CLI は起きない。"
          + "get_tab_text で画面を確かめ、一時停止なら fg、終了なら CLI の再開コマンドを、そのシェルで実行する。"
          + "起動経路・戻り値（ready / agentSessionId / timeoutMs の意味）・"
          + "起動できないときのエラーは spawn_agent と同じで、対象 workspace は前面化しない。sessionId の出所は spawn_agent / list_tabs の"
          + " agentSessionId。"
      ),
      (
        "inputSchema",
        schema(
          [
            "command": strProp("再開する agent（claude / codex / agy）"),
            "sessionId": strProp("再開するセッション ID"),
            "workspaceId": strProp("開く workspace（省略時アクティブ。未知 id はエラー）"),
            "cwd": strProp("作業ディレクトリの絶対パス（省略時は対象 WS のアクティブタブ由来）"),
            "timeoutMs": intProp("準備完了を待つ上限 ミリ秒（既定 30000）"),
          ], required: ["command", "sessionId"])
      ),
    ]),
    obj([
      ("name", "activate_workspace"),
      (
        "description",
        "休眠/背景 workspace をアクティブ化して選択タブを即時 mount／再結合し、隠れ端末タブを順次起こす"
          + "（隠れハーネスタブは休眠維持）。戻り値は activeWorkspaceId と全タブの tabId 群（隠れハーネスも含む）。"
          + "0タブ WS は空状態を表示（シェルは自動起動せず tabIds は空配列）。既にアクティブなら no-op で成功。"
      ),
      (
        "inputSchema",
        schema(["workspaceId": strProp("アクティブにする workspace の id")], required: ["workspaceId"])
      ),
    ]),
  ] + sessionTools + [
    obj([
      ("name", "prompt_agent"),
      (
        "description",
        "端末タブのエージェントに text を送って enter を押し、エージェントが止まるまで待つ"
          + "（端末専用。ハーネスタブでは tab is not a terminal エラー）。"
          + "戻り値は state（done=応答を終えた / waiting=質問か承認を求めている / clear=セッションが終わったか、codex / agy が終了・一時停止でシェルに戻った）・"
          + "message（その時点の文言。done なら最終応答、waiting なら質問文か、何の承認かを示す文言。無ければキー欠落）・"
          + "failed（ターンが API エラーや利用上限で失敗したときだけ true。codex / agy だけが付け、message は失敗の文言）・seq。"
          + "waiting で返ったら、get_tab_text で確認を読んでから send_key で答え、その後の最終応答は wait_for_event で待つ"
          + "（手順は wait_for_event の説明）。"
          + "送信直後に済んだ遷移も取りこぼさない。エージェントに問う用途はこれを使い、send_text＋send_key は"
          + "生の入力（waiting への応答・シェルコマンド）に、wait_for_event は特殊な待ち（spawn_agent に"
          + "prompt を添えて起こした後と、waiting で返った後の結果待ちなど）にだけ使う。"
          + "対象が working / waiting を報告していれば何も送らずエラー（waiting への応答は send_key で）。"
          + "エージェントが終了か一時停止でシェルのプロンプトに戻ったタブにも送らない（no agent running エラー）。"
          + "シェルのコマンドは send_text＋send_key で送る。"
          + "シェルが起動する前のタブ（tab starting エラー）と、つなぎ直しの途中でエージェントの状態が最新でないか、"
          + "画面を戻しているタブ（tab reconnecting エラー）にも送らない。どちらも少し待って呼び直す。"
          + "codex を起こした直後のタブ（spawn_agent・resume_agent のどちらで起こしたものも）へ text を送ると、起動時の画面"
          + "（更新の案内など）の既定の選択肢を enter が確定することがある。spawn_agent で起こす codex への最初の入力は、"
          + "ここで送らず spawn_agent の prompt で渡す（resume_agent には最初の入力を渡す口が無い）。"
          + "waiting かどうかはエージェントの報告だけで決めるので、拒めるのは waiting を報告する agent（claude / codex / agy）"
          + "に限る——報告経路の無いタブでは承認ダイアログが開いていても送られ、既定選択が確定する。"
          + "タイムアウトは timedOut:true（既定 3600000 ms＝1 時間。MCP クライアント側のツール"
          + "タイムアウトがそれより短いことがあるので timeoutMs を明示するとよい）。"
      ),
      (
        "inputSchema",
        schema(
          [
            "tabId": intProp("対象タブ ID（spawn_agent の tabId）"),
            "text": strProp("送るテキスト（改行を含んでよい）"),
            "timeoutMs": intProp("エージェントが止まるまで待つ上限 ミリ秒（既定 3600000・上限 86400000）"),
          ], required: ["tabId", "text"])
      ),
    ]),
    obj([
      ("name", "wait_for_event"),
      (
        "description",
        "状態変化イベントを待つ（長ポーリング）。扱える kind: agent_state / "
          + "title（list_tabs と同じ表示名の実変化）/ pwd / "
          + "tab_closed（ハーネスタブは agent_state / title / tab_closed のみ発火し、pwd は発火しない。"
          + "ハーネス固定文言の message は現在 UI 言語）。生のシェル出力は待てない"
          + "（その用途は get_tab_text をポーリング）。エージェントの応答を待つなら prompt_agent を使う。"
          + "spawn_agent に prompt を添えて起こしたときと、prompt_agent が waiting で返った後の結果待ちはこれを使う。"
          + "手順: tabId を付け、kinds は agent_state と tab_closed、value では絞らず、after に起点の seq を渡す"
          + "（spawn_agent か prompt_agent の応答。waiting に send_key で答えたなら、答えを確定したキーの応答）。"
          + "working を読み飛ばし、agent_state の done（message が最終応答。failed:true なら失敗の文言）/"
          + "waiting（次の質問か承認）/ clear か tab_closed が出るまで、返った seq を次の after に渡して繰り返す。working か waiting を受けた後"
          + "（prompt_agent の waiting も数える）の idle は、最終応答なしのターンの終わりなので、そこで待ち終える。どちらも受けていない間の"
          + "idle は起動の報告なので読み飛ばす。agy のフォルダの信頼の確認（sessionId の無い waiting）に答えた直後の"
          + "idle も、最初の入力の前のものなので読み飛ばす。codex / agy の sessionId は done か waiting のイベントから取る。"
          + "時間切れの応答も seq を持つので、それを after に渡して待ち直す。"
          + "長い作業では timeoutMs を明示する。"
          + "全イベントに 1 本の単調増加 seq が付く。after を渡すと、その seq より後に既に起きた一致イベントも"
          + "即返す（after の出所は他の応答の seq）。after が保持範囲より古ければ event history evicted の"
          + "エラー（seq を取り直す）。"
          + "タイムアウトすると timedOut:true を返す。未知の kind と不正な timeoutMs / after / value は"
          + "エラーで弾かれる（黙って時間切れにはならない）。"
      ),
      (
        "inputSchema",
        schema([
          "tabId": intProp("このタブのイベントだけ待つ（省略時は全タブ）"),
          "kinds": [
            "type": "array", "items": ["type": "string"],
            "description": "待つ kind の集合（省略時は全種）",
          ],
          "value": strProp("kind 固有値の完全一致（agent_state なら状態語。省略時は問わない）"),
          "after": intProp("この seq より後のイベントを対象にする（既に起きていれば即返す。0 可）"),
          "timeoutMs": intProp("タイムアウト ミリ秒（既定 30000）"),
        ])
      ),
    ]),
  ] + jobTools
