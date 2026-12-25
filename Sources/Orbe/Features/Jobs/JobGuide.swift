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
    作る: job_dry_run で issues が空になるまで直し、plans の日時と steps の打ち切り時間を確かめる → job_set。
    定義に書くカレンダーと、呼び出すジョブ、完了を待つジョブは、先に登録する。登録が無いと、job_dry_run \#
    でも誤りになる。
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
    知らない項目、型の違う値、効かない指定（dependsOn の無い on など）があると、登録を拒否する。
    誤りは「場所: 理由」（例 steps[2].when: …）で、一度にすべて返る。書ける項目が分からないときは、\#
    理由の accepted: の一覧を見る。
    ID・イベント・リソース・パラメータの名前は英数字と _ と - の 1〜64 字（- で始めない）。
    時間の長さは秒の整数、時刻は "09:00"、日付は "2026-12-29"、日時は "2026-12-23T09:00:00+09:00"。
    曜日は sun・mon・tue・wed・thu・fri・sat。
    null と空の文字列は書けない。省く項目は書かない。
    """#)

  private static let job = Section(
    "ジョブ",
    #"""
    id と steps が必須。ほかに name、description、params、triggers、location、concurrency、resources、\#
    waitTimeoutSeconds、notify、harness。
    params は {名前: {type, default, description}}。type は string（省略時）・number・boolean・array・object。\#
    triggers のあるジョブでは、すべてに default が要る。
    location を省くと workspace のフォルダで、今チェックアウトしている内容のまま動く（subjob \#
    で呼ばれたときは、呼ぶ側と同じ場所）。
    コードを変えるジョブは、location を {"kind":"worktree","base":"origin/main"} \#
    にする（専用の git worktree と新しいブランチで動き、人の作業中のファイルに触れない）。
    base は origin/main ならリモートの最新、main ならローカルのブランチ。fetch に失敗すると、\#
    前に fetch した内容から作る。
    base を省くと、origin/HEAD の指すリモートのブランチの最新。origin/HEAD が無ければローカルの main。
    cleanup は removeOnSuccess（省略時）・removeAlways・keep。
    worktree にあるのはコミット済みの内容だけなので、依存の取得は最初のステップで行う。
    concurrency は、前の実行が終わらないうちの起動の扱い。{"kind":"skip"}（省略時。\#
    見送る）・queue（順番を待つ）・cancelPrevious（前を中断する）・{"kind":"parallel","limit":3}。
    resources はリソース名の配列。同じ名前を使うものは、job_resource_set の容量（未登録なら 1）\#
    までしか同時に動かない。
    resources は、ジョブに書くと実行の始まりから終わりまで、ステップに書くとそのステップの間だけ確保する。\#
    両方に書くなら、ステップの分をジョブの分に含める。
    waitTimeoutSeconds は、順番かリソースの空きを待つ時間の上限。過ぎると失敗になる。省くと上限なし。
    waitTimeoutSeconds は、ステップがリソースを待つ時間にも効く。過ぎるとそのステップの失敗になる。
    notify は onFailure（省略時）・waitingOnly・always・none。
    harness は、エージェントのステップの既定 {approvalPolicy, interactionPolicy, \#
    interactionTimeoutSeconds}。
    """#)

  private static let step = Section(
    "ステップ",
    #"""
    どれも id と kind が必須。共通の項目は dependsOn、join、on、when、resources、timeoutSeconds、\#
    allowFailure。
    dependsOn を書かないステップは、配列の順によらず同時に始まる。
    on は、先行ステップがどう終わったら始めるか。succeeded（省略時）・failed・any（成功か失敗）。\#
    合わなければ、そのステップと後続はスキップになる。
    失敗したときに動かすステップには "on": "failed" と書く。先行ステップの allowFailure は要らない。
    join は all（省略時）・any・allSettled（スキップも含めて全部終わったら。on は書けない）。
    timeoutSeconds を省くと、command と harness は \#(JobStep.defaultTimeLimitSeconds / 3600) 時間で打ち切る。\#
    subjob は上限なし。
    ステップが失敗しても、その後続でないステップは最後まで動く。
    失敗したステップがあると、実行全体が失敗になり、利用者に知らせる。"allowFailure": true \#
    のステップの失敗だけは、これに数えない。後続で直せたら実行を成功にするときに書く。
    失敗が無ければ、スキップがあっても実行は成功になる。直せなかったときや判定が否のときは、\#
    0 以外の終了コードで終わるステップを置いて失敗にする。
    kind: command は、command（プログラム名かパス。引数は含めない）と args、または shell（シェルの文字列）\#
    のどちらか一方。ほかに env、cwd、idleTimeoutSeconds、retry {count, delaySeconds}。
    command は、/ が無ければ PATH から探す。./check.sh のような相対パスは、cwd（無ければ作業フォルダ）\#
    から見る。
    cwd の相対パスは、作業フォルダから見る。
    idleTimeoutSeconds は、標準出力にも標準エラーにも何も出ないまま、打ち切るまでの時間。
    retry の count は、最初の 1 回の後に試す回数。0 以外の終了コードと打ち切りを対象にする。
    kind: harness は AI エージェント。prompt が必須。ほかに skill、role、cli（claude・codex・agy）、\#
    model（cli と一緒に）、approvalPolicy（ask・auto・never）、interactionPolicy（wait・fail）、\#
    interactionTimeoutSeconds、continueFrom。
    continueFrom は、先行する harness のステップの ID。その会話を続ける。role・cli・model \#
    とは併記できない。approvalPolicy は引き継がないので、続けるステップにも、ジョブの harness にも書ける。
    kind: subjob は同じ workspace のジョブを呼ぶ。job（必須）と params。
    subjob のステップから読めるのは status だけで、呼ばれるジョブの output と json は読めない。\#
    呼ばれるジョブが location を省いていれば同じフォルダで動くので、ファイルで受け取れる。
    subjob には、呼ばれるジョブの concurrency が効かず、そのジョブが動作中でも始まる。\#
    同時に動くと困るなら resources を書く。
    """#)

  private static let commandBehavior = Section(
    "コマンドの動き",
    #"""
    shell は常に /bin/bash に pipefail を付けて動く。パイプの途中の失敗もステップの失敗になる。
    grep や head のように途中で終わってよいパイプは、先頭に set +o pipefail; と書く（終了コード 141 \#
    は pipefail が原因）。
    ; や改行で並べると、前のコマンドが失敗しても止まらないので、止めるときは && でつなぐ。
    0 以外の終了コードが正常な結果を表すこともあるコマンドは、shell の中で終了コードを受けて、JSON に書く。\#
    例: git diff --quiet; c=$?; [ $c -le 1 ] && echo "{\"changed\": $c}" と書き、後続の when で \#
    steps.diff.json.changed == 1 を調べる。
    ログインシェルの PATH は使えるが、シェルの設定ファイルで定義したほかの環境変数は渡らない。\#
    要る値は env に書くか、shell の中で読み込む。
    標準入力は空。
    コマンドの中の orb は、このジョブを動かしている Orbe につながり、--workspace \#
    を省くと、このジョブの workspace が対象になる。
    コマンドが終わると、& で背景に残した子プロセスも終わる。サーバーを使う処理は、同じ shell の中に書く。
    標準出力（末尾 \#(StepOutput.limit / 1024) KB）が output になる。
    環境変数 ORBE_JOB_OUTPUT のパスのファイルへ JSON を書くと json になる。書かなければ、標準出力の全体が \#
    JSON のときに json になる。
    環境変数 ORBE_JOB_ARTIFACTS は、成果物のフォルダのパス。大きい結果と、後に残すファイルを置く。\#
    同じ実行のコマンドとエージェントで共有し、式では run.artifacts と書く。
    """#)

  private static let agentBehavior = Section(
    "エージェントの動き",
    #"""
    prompt を 1 回送り、最後にツールを使った後の発言が output になる。
    発言の全体が JSON のときだけ json にもなるので、判定に使うなら「JSON だけを返す」と指示する。
    許可や質問で人の答えが要ると、実行は確認待ち（waitingInput）になり、答えるまで進まない。\#
    interactionPolicy が fail なら、待たずに失敗で終わる。
    approvalPolicy は ask（確認する）・auto（CLI の自動審査。claude は判定できなければ確認する。\#
    agy は auto でも確認する）・never（確認しない）。
    approvalPolicy と interactionPolicy は、省くとジョブの harness、設定の順に見る。\#
    設定の初めの値は auto と wait。
    人がいない時間に動かすジョブには、approvalPolicy と interactionPolicy の両方を書く。\#
    fail だけでは、設定が ask のとき、最初に許可を求めた時点で失敗する。
    無人で動かすときの approvalPolicy は、claude と codex では auto にする。agy には never が要る。
    never は、何でも確認なしで実行するので、任せてよい内容に限る。
    エージェントに直させて push するときは、その前に git status --porcelain が空かを確かめる。\#
    コミットし忘れた変更は、テストには通っても push されない。
    """#)

  private static let condition = Section(
    "条件式 when",
    #"""
    値: params.名前、steps.ID.status（succeeded・failed・skipped）、steps.ID.output、steps.ID.json.a.b[0]、\#
    steps.ID.exitCode（command だけ）、trigger.id、trigger.kind、trigger.payload.a、run.artifacts。
    参照できるのは dependsOn を直接か間接にたどった先のステップだけ。
    演算子は、優先順位の低い順に ||、&&、!、比較（== != < <= > >= in contains）、??。括弧も使える。
    文字列は '…'。数・true・false・null・[…] はそのまま書く。例: steps.check.json.count > 0 && \#
    params.env in ['staging','production']
    trigger.kind は、きっかけの kind。手動の起動では manual、subjob では subjob になる。
    値の無い参照と、型の違う比較（exitCode == '0'）は誤りになり、そのステップは失敗で終わる。\#
    json の無いステップの json も、値の無い参照。
    スキップになったステップには status しか無い。無いことがある値には ?? \#
    で代わりを書く（steps.check.json.count ?? 0）。
    配列が空でないことは、steps.check.json.items != [] で調べる。
    件数を数える関数は無い。件数や、オブジェクトが空かどうかで決めるときは、コマンドで数えて JSON に書く。
    on を省いて when に steps.x.status == 'failed' と書いた定義は、条件が決して真にならないので拒否する。
    """#)

  private static let embedding = Section(
    "値の埋め込み {{…}}",
    #"""
    書けるのは args・env の値・prompt・subjob の params だけ。中身は値と ??。
    文字列はそのまま、ほかは 1 行の JSON になる。値の無い参照は、条件式と同じく、そのステップの失敗になる。
    shell と bash -c の文字列には書けない。env に "TITLE": "{{params.title}}" と書き、shell の中で "$TITLE" \#
    と読む。
    args と env の値は、ほかの環境変数も含めた合計が約 1 MB を超えると、コマンドを起動できず失敗する。
    prompt に入れられる長さは、エージェントが読める長さまで。
    大きい出力は埋め込まず、ORBE_JOB_ARTIFACTS のフォルダに置いて、{{run.artifacts}}/test.log \#
    のようにパスを渡す。
    波括弧そのものは、{{'…'}} の中に書く。docker ps --format の {{.Names}} {{.Status}} は、args に \#
    {{'{{.Names}} {{.Status}}'}} と書く。
    """#)

  private static let trigger = Section(
    "きっかけ triggers",
    #"""
    どれも id と kind が必須。triggers を書かなければ、job_start と subjob でだけ起動する。
    きっかけのあるジョブも、job_start と subjob で起動できる。そのときは trigger.payload が無いので、\#
    trigger.payload.env ?? params.env のように代わりを書く。
    trigger.payload: schedule は scheduledAt、watchCommand は output・exitCode・json、customEvent は送った \#
    JSON、jobCompleted は job・workspaceId・runId・status（succeeded か failed）。
    予定の時刻と activeHours は、calendar の timeZone に従う。calendar を省くと Mac のタイムゾーン。
    kind: schedule は rule と、calendar（カレンダーの ID）・misfire。
    rule は {"kind":"weekly","weekdays":["mon"],"at":["09:00"]}・monthly（days, at）・everyBusinessDay（at）・\#
    nthBusinessDay（nth, at）・lastBusinessDay（at）・cron（expression。5 欄）・interval（minutes, from）。\#
    営業日の rule と onClosedDay には calendar が要る。
    onClosedDay は、weekly・monthly・cron・interval の rule に書く、休業日に当たった回の扱い。\#
    skip（省略時）・nextBusinessDay・previousBusinessDay・runAnyway。
    営業日へ振り替えた回は、その日の同じ時刻に起動し、scheduledAt も振替先の日時になる。
    misfire は、Mac のスリープや Orbe の終了で過ぎた回の扱い。{"kind":"coalesceLatest"}（省略時。\#
    最新の 1 回だけ動かす）・skip・within（seconds）・catchUpAll。
    kind: watchCommand は、intervalSeconds（\#(EventSource.shortestWatchInterval) 以上）おきに command＋args \#
    か shell を workspace のフォルダで動かし、on（outputChanged・succeeded）に合えば起動する。ほかに env、\#
    cwd、timeoutSeconds（省くと \#(EventSource.defaultWatchTimeoutSeconds) 秒）。
    outputChanged は、成功したときの標準出力が、前に成功したときと違えば合う。初回は合わない。\#
    失敗した回の出力は比べない。when に合わなかった回の出力は、次に比べる元になる。
    succeeded は、失敗から成功に変わったときと、初回が成功のときに合う。
    監視コマンドは、activeHours の外と休業日には動かない。その間の変化は、次に動かしたときに見つけて起動する。
    concurrency が skip のジョブは、実行中の変化を見送る。見送らずに扱うには queue にする。
    kind: customEvent は、job_emit が event の名前のイベントを送ったとき。
    kind: jobCompleted は、job が on（ステップの on と同じ）のとおりに終わったとき。\#
    別の workspace のジョブは workspaceId を足す。
    中断と見送りでは、on が any でも起動しない。waitTimeoutSeconds を過ぎた実行は、failed に含む。
    schedule 以外には、起動を絞る calendar・activeHours {from, to}・debounceSeconds・cooldownSeconds・\#
    when（trigger の値だけ）を書ける。
    debounceSeconds は、最後のできごとから数え、その間に次が無ければ起動する。できごとが続くときも、\#
    最初のできごとから debounceSeconds の 10 倍の時間が過ぎれば起動する。
    cooldownSeconds は、前の起動から数え、過ぎるまで次を起動しない。
    どちらも、待つ間のできごとを 1 回の起動にまとめ、最後のできごとの trigger.payload を渡す。
    activeHours は、from を含み、to を含まない。22:00 から 06:00 のように、日をまたげる。
    activeHours の外か休業日に届いたイベントと完了は捨てる。後から起動することは無い。
    """#)

  private static let calendar = Section(
    "カレンダー",
    #"""
    id だけが必須。ほかに closedWeekdays、nationalHolidays（"japan"）、closedDays、businessDays、\#
    dayBoundary、timeZone、name。
    closedDays と businessDays は、日付の配列。曜日と祝日より優先する。年末年始のような毎年の休みは、\#
    年ごとに日付を並べる。
    nationalHolidays は、今の法律から計算するので、年ごとの更新は要らない（春分と秋分の予測が合うのは \#
    2099 年まで）。特例で動いた祝日は、closedDays と businessDays で直す。
    dayBoundary は 1 日の始まり。"04:00" なら深夜 3 時は前日の営業日。省くと 00:00。
    timeZone は Asia/Tokyo の形。省くと Mac のタイムゾーン。
    """#)
}
