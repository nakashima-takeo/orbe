let jobTools = jobDefinitionTools + plannedRunTools + jobRunTools + jobResourceTools

private let workspaceProp = strProp("workspace の id")
private let workspaceFilterProp = strProp("この workspace に絞る")
private let jobProp = strProp("ジョブの ID")
private let jobFilterProp = strProp("このジョブに絞る（workspaceId も要る）")
private let runProp = strProp("実行の ID")
private let triggerProp = strProp("予定のきっかけの ID")
private let scheduledAtProp = strProp("元の予定日時（job_plan_list の scheduledAt）")
private let versionProp = intProp(
  "書き換えの元にした版（version）。省くと新規登録になり、同じ ID（リソースは名前）のものが既にあれば拒否する。"
    + "渡した版が今の版と違うときも拒否する")
private let jobDefinitionProp = objectProp("ジョブの定義（JSON のオブジェクト。文字列にしない）")

private let jobDefinitionTools: [[String: Any]] = [
  obj([
    ("name", "job_guide"),
    readOnlyAnnotation,
    (
      "description",
      "ジョブとカレンダーの定義の書き方を、動く例と手順付きで返す。定義を書く前と直す前に読む。"
        + "ステップ（コマンド・AI エージェント・ほかのジョブ）、きっかけ（予定・コマンドの監視・イベント・ジョブの完了）、"
        + "条件式、値の埋め込みと受け渡し、作成から、途中からのやり直しまでの手順を含む。"
    ),
    ("inputSchema", schema([:])),
  ]),
  obj([
    ("name", "job_list"),
    readOnlyAnnotation,
    (
      "description",
      "登録したジョブを列挙する（workspaceId を省けば全 workspace）。版・有効か・定義を読めない理由（error）・"
        + "起動を繰り返しすぎて止まったきっかけ（stoppedTriggerIds）を返す。"
    ),
    ("inputSchema", schema(["workspaceId": strProp("この workspace のジョブだけに絞る")])),
  ]),
  obj([
    ("name", "job_get"),
    (
      "description",
      "ジョブ 1 つの定義（definition）と版（version）、予定以外のきっかけの状態と監視コマンドの前回の結果を返す。"
        + "書き換えるときの元にする。"
    ),
    (
      "inputSchema",
      schema(
        ["workspaceId": workspaceProp, "jobId": jobProp], required: ["workspaceId", "jobId"])
    ),
  ]),
  obj([
    ("name", "job_dry_run"),
    readOnlyAnnotation,
    (
      "description",
      "ジョブの定義を、登録せずに検証する。誤り（issues）と注意（warnings）を {place, reason} でまとめて返し、誤りが無ければ、"
        + "ステップごとの打ち切り時間と、これから起動する日時（plans）も返す。"
        + "何度も起動する予定では、days を小さくする。job_set の前に使う。書き方は job_guide。"
    ),
    (
      "inputSchema",
      schema(
        [
          "workspaceId": workspaceProp, "definition": jobDefinitionProp,
          "days": intProp("起動する日時を調べる日数（1〜366。既定 31）"),
        ], required: ["workspaceId", "definition"])
    ),
  ]),
  obj([
    ("name", "job_set"),
    (
      "description",
      "ジョブを登録するか、書き換える。登録すると有効になり、予定やできごとで自動で起動する。"
        + "誤りがあれば何も変えず、「場所: 理由」でまとめて返す。書き方は job_guide。"
    ),
    (
      "inputSchema",
      schema(
        [
          "workspaceId": workspaceProp, "definition": jobDefinitionProp, "version": versionProp,
        ], required: ["workspaceId", "definition"])
    ),
  ]),
  obj([
    ("name", "job_operate"),
    (
      "description",
      "登録したジョブ 1 つを操作する。enable=自動の起動を有効にする（止まったきっかけも再開する）、"
        + "disable=自動の起動を止める（job_start では動く）、delete=終わっていない実行を中断し、履歴ごと削除する、"
        + "cancelWaiting=まだ始まっていない実行をまとめて中断する。"
    ),
    (
      "inputSchema",
      schema(
        [
          "workspaceId": workspaceProp, "jobId": jobProp,
          "action": choiceProp("操作", ["enable", "disable", "delete", "cancelWaiting"]),
        ], required: ["workspaceId", "jobId", "action"])
    ),
  ]),
  obj([
    ("name", "job_start"),
    (
      "description",
      "ジョブを今すぐ起動し、実行の ID（runId）を返す。終わりは待たないので、job_run_wait で待つ。"
        + "concurrency が skip のジョブでは、前の実行が終わっていなければ拒否する。"
    ),
    (
      "inputSchema",
      schema(
        [
          "workspaceId": workspaceProp, "jobId": jobProp,
          "params": objectProp("パラメータの名前と値。default のあるものは省ける"),
        ], required: ["workspaceId", "jobId"])
    ),
  ]),
  obj([
    ("name", "job_emit"),
    (
      "description",
      "名前付きのイベントを workspace へ送り、それを待つジョブ（きっかけ customEvent）を起動する。"
        + "きっかけごとの result を返す。accepted=起動した（順番待ちを含む）、pending=まとめて起動するために待つ、"
        + "skipped=前の実行が終わっていないので見送った、closed=時間帯の外か休業日なので捨てた、"
        + "notMatched=when に合わない、stopped=起動を繰り返しすぎて止めてある、disabled=ジョブが無効、"
        + "failed=when の計算の誤り。"
        + "triggers が空なら、待つジョブが無い。"
    ),
    (
      "inputSchema",
      schema(
        [
          "workspaceId": workspaceProp, "event": strProp("イベントの名前"),
          "payload": objectProp("trigger.payload として渡す JSON のオブジェクト（256 KB まで）"),
        ], required: ["workspaceId", "event"])
    ),
  ]),
]

private let plannedRunTools: [[String: Any]] = [
  obj([
    ("name", "job_plan_list"),
    readOnlyAnnotation,
    (
      "description",
      "これから起動する予定の回を、起動日時の順に列挙する（workspaceId を省けば全 workspace）。"
        + "1 件ごとに workspaceId・jobId・triggerId・scheduledAt（元の予定日時）・startsAt（起動日時）・status を返す。"
        + "status は planned・held（保留）・skipped（スキップ）・started（先行起動した）。"
    ),
    (
      "inputSchema",
      schema([
        "workspaceId": workspaceFilterProp, "jobId": jobFilterProp,
        "days": intProp("今からの日数（1〜366。既定 7）"),
      ])
    ),
  ]),
  obj([
    ("name", "job_plan_operate"),
    (
      "description",
      "予定の回 1 つを操作する。hold=保留、release=保留の解除とスキップの取り消し（起動日時を過ぎていれば、すぐ起動する）、"
        + "skip=この回だけ起動しない、runNow=今すぐ先行起動する。"
    ),
    (
      "inputSchema",
      schema(
        [
          "workspaceId": workspaceProp, "jobId": jobProp, "triggerId": triggerProp,
          "scheduledAt": scheduledAtProp,
          "action": choiceProp("操作", ["hold", "release", "skip", "runNow"]),
        ], required: ["workspaceId", "jobId", "triggerId", "scheduledAt", "action"])
    ),
  ]),
  obj([
    ("name", "job_plan_reschedule"),
    ("description", "予定の回 1 つの起動日時を変える。ほかの回と定義は変わらない。"),
    (
      "inputSchema",
      schema(
        [
          "workspaceId": workspaceProp, "jobId": jobProp, "triggerId": triggerProp,
          "scheduledAt": scheduledAtProp,
          "startsAt": strProp("変えた後の起動日時（2026-12-23T09:00:00+09:00 の形）"),
        ], required: ["workspaceId", "jobId", "triggerId", "scheduledAt", "startsAt"])
    ),
  ]),
]

private let jobRunTools: [[String: Any]] = [
  obj([
    ("name", "job_run_list"),
    readOnlyAnnotation,
    (
      "description",
      "ジョブの実行の履歴と動作中の実行を、新しい順に列挙する。状態・理由・起動したきっかけ・日時・"
        + "何を待っているか（waits）を返す。ほかのジョブから呼ばれた実行は含まないので、"
        + "呼んだ実行の job_run_get にある calledRunId でたどる。"
    ),
    (
      "inputSchema",
      schema([
        "workspaceId": workspaceFilterProp, "jobId": jobFilterProp,
        "limit": intProp("件数（1〜500。既定 50）"),
        "before": intProp("続きを読むときに、前の応答の nextBefore を渡す"),
      ])
    ),
  ]),
  obj([
    ("name", "job_run_get"),
    (
      "description",
      "実行 1 つの詳細を返す。ステップごとの状態・理由・終了コード・付いている操作（mark）・"
        + "subjob が呼んだ実行（calledRunId）と、作業フォルダ・"
        + "専用の worktree・成果物のフォルダ・起動の内容。出力は job_run_log で読む。"
        + "終わった実行の worktree のフォルダを使えるのは、state が kept のときだけ。"
        + "ready と removing は片付けの途中で、フォルダはこの後に消えることがある。"
    ),
    (
      "inputSchema",
      schema(
        [
          "runId": runProp,
          "full": boolProp("16 KB を超えて省かれた params と payload も返すか（既定 false）"),
        ], required: ["runId"])
    ),
  ]),
  obj([
    ("name", "job_run_wait"),
    (
      "description",
      "実行が、終わるか、人の答えを待つ状態（waitingInput）になるまで待ち、job_run_get と同じ内容を返す。"
        + "時間が過ぎると timedOut: true を付けて今の状態を返す（実行は続く）。"
        + "timeoutMs は省かず、呼び出し側がツールを待つ上限（既定で agy は 3 分、codex は 5 分、claude は 30 分）"
        + "より短い値（150000 など）を渡し、timedOut なら繰り返す。その上限で呼び出しが失敗しても、実行は続く。"
        + "waitingInput ではすぐに返るので、待ち直さず、⌘⌘ の一覧か、メニューバーの知らせか、"
        + "orb job open-conversation <runId> で会話を開いて答えるよう、利用者に伝える。"
    ),
    (
      "inputSchema",
      schema(
        [
          "runId": runProp,
          "timeoutMs": intProp("待つ上限 ミリ秒（既定 3600000・上限 86400000）"),
        ], required: ["runId"])
    ),
  ]),
  obj([
    ("name", "job_run_log"),
    (
      "description",
      "ステップを動かした記録（標準出力・標準エラー・JSON の結果・終了コード・失敗の理由）を、"
        + "やり直しと再試行の前のものも含めて古い順に返す。動作中のコマンドの今までの出力も読める。"
        + "記録が多い実行では、応答が大きくなりすぎないように stepId で絞る。"
    ),
    (
      "inputSchema",
      schema(
        [
          "runId": runProp, "stepId": strProp("このステップに絞る"),
          "attempt": intProp("この回だけに絞る（stepId も要る）"),
          "tailBytes": intProp("出力 1 つにつき返す末尾のバイト数（1〜262144。既定 16384）"),
        ], required: ["runId"])
    ),
  ]),
  obj([
    ("name", "job_step_operate"),
    (
      "description",
      "実行の中のステップ 1 つを操作する。hold=始まる前に保留、release=付けた操作の解除、"
        + "skip=動かさずにスキップ（後続もスキップになる）、"
        + "forceSucceed=成功として先へ進める（始まる前か、失敗・スキップ・中断の後。"
        + "済んでいた後続も、もう一度動く）。"
    ),
    (
      "inputSchema",
      schema(
        [
          "runId": runProp, "stepId": strProp("ステップの ID"),
          "action": choiceProp("操作", ["hold", "release", "skip", "forceSucceed"]),
        ], required: ["runId", "stepId", "action"])
    ),
  ]),
  obj([
    ("name", "job_rerun"),
    (
      "description",
      "終わった実行を途中からやり直す。stepIds を省くと、失敗（allowFailure のステップを除く）か中断で終わった"
        + "すべてのステップから。"
        + "後続のうち済んでいたステップも、もう一度動く。起動したときの定義で動くので、"
        + "直した定義を使うには job_start で起動する（前の params と payload は引き継がない）。"
    ),
    (
      "inputSchema",
      schema(
        ["runId": runProp, "stepIds": strArrayProp("やり直すステップの ID")], required: ["runId"])
    ),
  ]),
  obj([
    ("name", "job_cancel"),
    (
      "description",
      "実行を中断する。動いているステップが止まるのを待たずに返るので、止まったことは job_run_wait で確かめる。"
    ),
    ("inputSchema", schema(["runId": runProp], required: ["runId"])),
  ]),
]

private let jobResourceTools: [[String: Any]] = [
  obj([
    ("name", "calendar_list"),
    readOnlyAnnotation,
    (
      "description",
      "登録したカレンダー（営業日・祝日・1 日の始まり。全 workspace で共有）を、定義と版ごと返す。"
    ),
    ("inputSchema", schema(["calendarId": strProp("この 1 件だけを返す")])),
  ]),
  obj([
    ("name", "calendar_set"),
    (
      "description",
      "カレンダーを登録するか、書き換える（calendar_list の version を渡す）。使っているジョブの予定も変わる。"
        + "書き方は job_guide。"
    ),
    (
      "inputSchema",
      schema(
        [
          "definition": objectProp("カレンダーの定義（JSON のオブジェクト。文字列にしない）"),
          "version": versionProp,
        ], required: ["definition"])
    ),
  ]),
  obj([
    ("name", "calendar_delete"),
    ("description", "カレンダーを削除する。使っているジョブがあれば、ジョブと場所を示して拒否する。"),
    (
      "inputSchema",
      schema(["calendarId": strProp("カレンダーの ID")], required: ["calendarId"])
    ),
  ]),
  obj([
    ("name", "job_resource_list"),
    readOnlyAnnotation,
    (
      "description",
      "登録したリソース（同時に使える数を決める名前。全 workspace で共有）の容量と版を返す。"
    ),
    ("inputSchema", schema([:])),
  ]),
  obj([
    ("name", "job_resource_set"),
    (
      "description",
      "リソースの容量（同時に使える数）を登録するか、書き換える（job_resource_list の version を渡す）。"
        + "登録しないリソースの容量は 1。"
    ),
    (
      "inputSchema",
      schema(
        [
          "name": strProp("リソースの名前"), "capacity": intProp("容量（1 以上）"),
          "version": versionProp,
        ], required: ["name", "capacity"])
    ),
  ]),
  obj([
    ("name", "job_resource_delete"),
    ("description", "リソースを削除する。使っているジョブでは、容量が 1 に戻る。"),
    ("inputSchema", schema(["name": strProp("リソースの名前")], required: ["name"])),
  ]),
]
