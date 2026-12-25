import OrbeJobCore

enum JobGuide {
  struct Section {
    let title: String
    let lines: [String]

    init(_ title: String, _ text: String) {
      self.title = title
      lines = text.split(separator: "\n").map(String.init)
    }
  }

  static let sections = [
    procedure, format, job, step, commandBehavior, agentBehavior, condition, embedding, trigger,
    calendar,
  ]

  private static let procedure = Section(
    "進め方",
    #"""
    workspaceId は list_workspaces の id。自分のいる workspace は、Orbe のタブの中なら環境変数 ORBE_TAB \#
    の番号を list_tabs の tabId と照らして調べ、ジョブのステップの中なら環境変数 ORBE_JOB_WORKSPACE \#
    の値を使う。Orbe のハーネスの会話では、システムプロンプトに書いてある。
    作る: 営業日を使うなら先に calendar_set。次に job_dry_run で issues が空になるまで直し、plans の日時と steps \#
    の打ち切り時間を確かめる → job_set。
    書き換える: job_get の definition を直し、その version を job_set に渡す。無効のジョブは無効のまま。
    試す: job_start → job_run_wait（timedOut なら繰り返す）→ job_run_get でステップごとの状態、\#
    job_run_log で出力と失敗の理由。
    失敗から直す: 定義の誤りなら job_set で直して job_start。一時的な失敗なら \#
    job_rerun（失敗したステップから）。job_rerun は、その実行が起動したときの定義で動くので、\#
    直した定義は使われない。
    """#)

  private static let format = Section(
    "書式",
    #"""
    知らない項目、型の違う値、効かない指定（dependsOn の無い on など）があると、登録を拒否する。\#
    誤りは「場所: 理由」（例 steps[2].when: …）で、一度にすべて返る。書ける項目が分からないときは、\#
    理由の accepted: の一覧を見る。
    ID・イベント・リソース・パラメータの名前は英数字と _ と - の 1〜64 字（- で始めない）。\#
    時間の長さは秒の整数、時刻は "09:00"、日付は "2026-12-29"、曜日は sun・mon・tue・wed・thu・fri・sat、\#
    日時は "2026-12-23T09:00:00+09:00"。null と空の文字列は書けない。省く項目は書かない。
    """#)

  private static let job = Section(
    "ジョブ",
    #"""
    id と steps が必須。ほかに name、description、params、triggers、location、concurrency、resources、\#
    waitTimeoutSeconds、notify、harness。
    params は {名前: {type, default, description}}。type は string（省略時）・number・boolean・array・object。\#
    triggers のあるジョブでは、すべてに default が要る。
    location を省くと workspace のフォルダで、今チェックアウトしている内容のまま動く（subjob \#
    で呼ばれたときは、呼ぶ側と同じ場所）。コードを変えるジョブは {"kind":"worktree","base":"origin/main"} \#
    にする（専用の git worktree と新しいブランチで動き、人の作業中のファイルに触れない）。\#
    base は origin/main ならリモートの最新、main ならローカルのブランチで、省くとリポジトリの既定のブランチ。\#
    worktree にあるのはコミット済みの内容だけなので、依存の取得は最初のステップで行う。\#
    cleanup は removeOnSuccess（省略時）・removeAlways・keep。
    concurrency は、前の実行が終わらないうちの起動の扱い。{"kind":"skip"}（省略時。\#
    見送る）・queue（順番を待つ）・cancelPrevious（前を中断する）・{"kind":"parallel","limit":3}。
    resources はリソース名の配列。同じ名前を使うものは、job_resource_set の容量（未登録なら 1）\#
    までしか同時に動かない。待つ時間の上限は waitTimeoutSeconds。
    notify は onFailure（省略時）・waitingOnly・always・none。harness は、エージェントのステップの既定 \#
    {approvalPolicy, interactionPolicy, interactionTimeoutSeconds}。
    """#)

  private static let step = Section(
    "ステップ",
    #"""
    どれも id と kind が必須。共通の項目は dependsOn、join、on、when、resources、timeoutSeconds、\#
    allowFailure。dependsOn を書かないステップは、配列の順によらず同時に始まる。
    timeoutSeconds を省くと、command と harness は \#(JobStep.defaultTimeLimitSeconds / 3600) 時間で打ち切る。\#
    subjob は上限なし。
    失敗したステップがあると、実行全体が失敗になり、利用者に知らせる。失敗を見て直すステップを続けるときは、\#
    先行ステップに "allowFailure": true を書く。スキップだけで終わった実行は成功になるので、\#
    直せなかったときや判定が否のときは、0 以外の終了コードで終わるステップを置いて失敗にする。
    on は、先行ステップがどう終わったら始めるか。succeeded（省略時）・failed・any（成功か失敗）。\#
    合わなければ、そのステップと後続はスキップになる。join は all（省略時）・any・\#
    allSettled（スキップも含めて全部終わったら。on は書けない）。
    kind: command は、command（プログラム名かパス。引数は含めない）と args、または shell（シェルの文字列）\#
    のどちらか一方。ほかに env、cwd、idleTimeoutSeconds、retry {count, delaySeconds}。
    kind: harness は AI エージェント。prompt が必須。ほかに skill、role、cli（claude・codex・agy）、\#
    model（cli と一緒に）、approvalPolicy（ask・auto・never）、interactionPolicy（wait・fail）、\#
    interactionTimeoutSeconds、continueFrom（先行する harness のステップの会話を続ける。\#
    role・cli・model とは併記できない）。
    kind: subjob は同じ workspace のジョブを呼ぶ。job（必須）と params。
    """#)

  private static let commandBehavior = Section(
    "コマンドの動き",
    #"""
    shell は常に /bin/bash に pipefail を付けて動く。パイプの途中の失敗もステップの失敗になる。\#
    grep や head のように途中で終わってよいパイプは、先頭に set +o pipefail; と書く（終了コード 141 \#
    は pipefail が原因）。; や改行で並べると、前のコマンドが失敗しても止まらないので、止めるときは && でつなぐ。
    ログインシェルの PATH は使えるが、シェルの設定ファイルで定義したほかの環境変数は渡らない。\#
    要る値は env に書くか、shell の中で読み込む。標準入力は空。コマンドの中の orb は、\#
    このジョブを動かしている Orbe につながり、--workspace を省くと、このジョブの workspace が対象になる。
    コマンドが終わると、& で背景に残した子プロセスも終わる。サーバーを使う処理は、同じ shell の中に書く。
    結果の渡し方: 標準出力（末尾 \#(StepOutput.limit / 1024) KB）が output になる。\#
    環境変数 ORBE_JOB_OUTPUT のパスのファイルへ JSON を書くと json になる（書かなければ、標準出力の全体が \#
    JSON のときに json になる）。大きいものは、環境変数 ORBE_JOB_ARTIFACTS \#
    のフォルダに置く（同じ実行の全ステップで共有。式では run.artifacts）。
    """#)

  private static let agentBehavior = Section(
    "エージェントの動き",
    #"""
    prompt を 1 回送り、最後にツールを使った後の発言が output になる。発言の全体が JSON のときだけ json \#
    にもなるので、判定に使うなら「JSON だけを返す」と指示する。
    許可や質問で人の答えが要ると、実行は確認待ち（waitingInput）になり、答えるまで進まない。\#
    approvalPolicy は ask（確認する）・auto（CLI の自動審査。agy は確認する）・never（確認しない）で、\#
    省くと設定の値。人がいない時間に動かすジョブでは、interactionPolicy を fail にすると、\#
    待たずに失敗で終わる。
    """#)

  private static let condition = Section(
    "条件式 when",
    #"""
    値: params.名前、steps.ID.status（succeeded・failed・skipped）、steps.ID.output、steps.ID.json.a.b[0]、\#
    steps.ID.exitCode（command だけ）、trigger.id、trigger.kind、trigger.payload.a、run.artifacts。\#
    参照できるのは dependsOn を直接か間接にたどった先のステップだけ。
    演算子: || && ! == != < <= > >= in contains ??。文字列は '…'。例: steps.check.json.count > 0 && \#
    params.env in ['staging','production']
    値の無い参照と、型の違う比較（exitCode == '0'）は誤りになる。スキップになったステップには status \#
    しか無い。無いことがある値には ?? で代わりを書く（trigger.payload.env ?? params.env）。\#
    手動の起動には trigger.payload が無い。
    失敗したときに動かすステップは "on": "failed" と書く。on を省いて when に steps.x.status == 'failed' \#
    と書いた定義は、条件が決して真にならないので拒否する。
    """#)

  private static let embedding = Section(
    "値の埋め込み {{…}}",
    #"""
    書けるのは args・env の値・prompt・subjob の params だけ。中身は値と ??。文字列はそのまま、ほかは 1 行の \#
    JSON になる。
    shell と bash -c の文字列には書けない。env に "TITLE": "{{params.title}}" と書き、shell の中で "$TITLE" \#
    と読む。
    波括弧そのものを書くには {{'{{'}}。docker ps --format の {{.Names}} は、args に {{'{{.Names}}'}} と書く。
    """#)

  private static let trigger = Section(
    "きっかけ triggers",
    #"""
    どれも id と kind が必須。書かなければ、job_start と subjob でだけ起動する。
    kind: schedule は rule と、calendar（カレンダーの ID）・misfire。rule は \#
    {"kind":"weekly","weekdays":["mon"],"at":["09:00"]}・monthly（days, at）・everyBusinessDay（at）・\#
    nthBusinessDay（nth, at）・lastBusinessDay（at）・cron（expression。5 欄）・interval（minutes, from）。\#
    営業日の rule には calendar が要る。weekly・monthly・cron・interval が休業日に当たった回の扱いは onClosedDay\#
    で決める（skip（省略時）・nextBusinessDay・previousBusinessDay・runAnyway）。
    misfire は、Mac のスリープや Orbe の終了で過ぎた回の扱い。{"kind":"coalesceLatest"}（省略時。\#
    最新の 1 回だけ動かす）・skip・within（seconds）・catchUpAll。
    kind: watchCommand は、intervalSeconds（\#(EventSource.shortestWatchInterval) 以上）おきに command＋args \#
    か shell を workspace のフォルダで動かし、on が outputChanged（標準出力が変わった。\#
    初回は起動しない）か succeeded（失敗から成功に変わった）のときに起動する。ほかに env、cwd、\#
    timeoutSeconds（省くと \#(EventSource.defaultWatchTimeoutSeconds) 秒）。concurrency が skip のジョブでは、\#
    実行中の変化を見送るので、queue にする。
    kind: customEvent は、job_emit が event の名前で送ったとき。kind: jobCompleted は、job が on（ステップの \#
    on と同じ）のとおりに終わったとき。別の workspace のジョブは workspaceId を足す。
    schedule 以外には、起動を絞る calendar・activeHours {from, to}・debounceSeconds・cooldownSeconds・\#
    when（trigger の値だけ）を書ける。
    trigger.payload: schedule は scheduledAt、watchCommand は output・exitCode・json、customEvent は送った \#
    JSON、jobCompleted は job・workspaceId・runId・status。
    """#)

  private static let calendar = Section(
    "カレンダー",
    #"""
    id だけが必須。closedWeekdays、nationalHolidays（"japan"）、closedDays、businessDays（日付の配列）、\#
    dayBoundary（1 日の始まり。"04:00" なら深夜 3 時は前日の営業日）、timeZone（Asia/Tokyo の形）、name。
    """#)
}
