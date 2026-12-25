import Foundation
import OrbeJobCore

extension JobDatabase {
  /// ステップごとに残す、動かした記録の数。
  private static let keptAttempts = 10
  private static let retentionDays = 7
  private static let keptRuns = 100

  /// 受け付けた順の番号は、初めて書くときと、終わっていた実行が進み直すときに振る。
  func saveRun(_ run: JobRun, now: Date) throws {
    var waitingSince: Date?
    if case .waiting(let since) = run.stage { waitingSince = since }
    try db.run(
      """
      INSERT INTO runs (
        id, position, job_number, workspace_id, job_id, caller_run, caller_step, status,
        accepted_at, started_at, ended_at, stage, waiting_since, cancel_requested, reason,
        trigger_id, trigger_kind, payload_json, params_json, definition_json, directory,
        carried_over)
      VALUES (
        ?1, (SELECT coalesce(max(position), 0) + 1 FROM runs),
        CASE WHEN ?4 IS NULL THEN (SELECT number FROM jobs WHERE workspace_id = ?2 AND id = ?3) END,
        ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18,
        ?19, ?20)
      ON CONFLICT (id) DO UPDATE SET
        position = CASE WHEN runs.ended_at IS NOT NULL AND excluded.ended_at IS NULL
          THEN excluded.position ELSE runs.position END,
        status = excluded.status, started_at = coalesce(runs.started_at, excluded.started_at),
        ended_at = excluded.ended_at, stage = excluded.stage,
        waiting_since = excluded.waiting_since, cancel_requested = excluded.cancel_requested,
        reason = excluded.reason, directory = excluded.directory,
        carried_over = excluded.carried_over
      """,
      [
        .uuid(run.id), .uuid(run.workspace), .text(run.definition.id), .optional(run.caller?.run),
        .optional(run.caller?.step), .text(run.status.rawValue), .date(now),
        .optional(run.stage == .begun ? now : nil), .optional(run.isEnded ? now : nil),
        .text(run.stage.name), .optional(waitingSince), .bool(run.cancelRequested),
        .optional(run.reason), .text(run.inputs.triggerID),
        .text(run.inputs.triggerKind.rawValue), .optional(try run.inputs.payload.map(Self.json)),
        .text(try Self.encode(params: run.inputs.params)), .text(Self.text(run.definition.json)),
        .optional(run.directory), .bool(run.isCarriedOver),
      ])
  }

  /// 今動かしている記録に絞る条件。`?1` を実行の ID、`?2` をステップの ID とする文に埋め込む。
  private static let isOpenAttempt = """
    run_id = ?1 AND step_id = ?2 AND ended_at IS NULL
      AND number = (SELECT max(number) FROM step_attempts WHERE run_id = ?1 AND step_id = ?2)
    """

  func recordAttempt(_ event: StepAttemptEvent, now: Date) throws {
    let step: StepAddress
    let recorded: [Void]
    switch event {
    case .began(let step):
      return try db.run(
        """
        INSERT INTO step_attempts (run_id, step_id, number, started_at)
        SELECT ?1, ?2, coalesce(max(number), 0) + 1, ?3
        FROM step_attempts WHERE run_id = ?1 AND step_id = ?2
        """, Self.values(step) + [.date(now)])
    case .assigned(let assigned, let conversation):
      step = assigned
      recorded = try db.select(
        """
        UPDATE step_attempts SET conversation_id = ?3
        WHERE \(Self.isOpenAttempt) RETURNING number
        """, Self.values(step) + [.uuid(conversation)]
      ) { _ in }
    case .launched(let launched, let group):
      step = launched
      recorded = try db.select(
        """
        INSERT INTO step_processes (run_id, step_id, attempt, process_group)
        SELECT run_id, step_id, number, ?3 FROM step_attempts
        WHERE \(Self.isOpenAttempt)
        ON CONFLICT DO UPDATE SET process_group = excluded.process_group
        RETURNING attempt
        """, Self.values(step) + [.integer(Int64(group))]
      ) { _ in }
    case .ended(let ended, let end):
      step = ended
      recorded = try db.select(
        """
        UPDATE step_attempts SET
          ended_at = ?3, outcome = ?4, reason = ?5, exit_code = ?6, output = ?7,
          output_truncated = ?8, error_output = ?9, error_output_truncated = ?10, json = ?11
        WHERE \(Self.isOpenAttempt) RETURNING number
        """,
        Self.values(step) + [
          .date(now), .text((end.succeeded ? StepOutcome.succeeded : .failed).rawValue),
          .optional(end.reason), .optional(end.exitCode), .optional(end.output?.text),
          .bool(end.output?.isTruncated == true), .optional(end.errorOutput?.text),
          .bool(end.errorOutput?.isTruncated == true), .optional(try end.json.map(Self.json)),
        ]
      ) { _ in }
    }
    guard !recorded.isEmpty else {
      throw JobStoreError.failed("step \"\(step.step)\" of run \(step.run) has not begun")
    }
  }

  /// 終わっていない実行の、終わりの記録が無いもの。読めない実行のものも含む。
  func openAttempts() throws -> [OpenStepAttempt] {
    var attempts: [OpenStepAttempt] = []
    for row in try db.select(
      """
      SELECT a.run_id, a.step_id, a.conversation_id, p.process_group
      FROM runs CROSS JOIN step_attempts a ON a.run_id = runs.id
        LEFT JOIN step_processes p
          ON p.run_id = a.run_id AND p.step_id = a.step_id AND p.attempt = a.number
      WHERE runs.ended_at IS NULL AND a.ended_at IS NULL
      ORDER BY runs.position, a.step_id
      """, [],
      { row in
        (
          step: StepAddress(run: try row.requiredUUID(at: 0), step: try row.requiredText(at: 1)),
          conversation: row.uuid(at: 2),
          group: row.optionalInt64(at: 3).map { pid_t($0) }
        )
      })
    {
      if attempts.last?.step != row.step {
        attempts.append(OpenStepAttempt(step: row.step, conversation: row.conversation))
      }
      if let group = row.group { attempts[attempts.count - 1].processGroups.append(group) }
    }
    return attempts
  }

  func saveSteps(of run: JobRun) throws {
    for (id, step) in run.steps {
      let state = StepRunColumns(step.state)
      let address = StepAddress(run: run.id, step: id)
      try db.run(
        """
        INSERT INTO step_runs (
          run_id, step_id, state, queued_since, outcome, result_attempt, mark, is_forced, reason,
          called_run)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
        ON CONFLICT (run_id, step_id) DO UPDATE SET
          state = excluded.state, queued_since = excluded.queued_since,
          outcome = excluded.outcome, result_attempt = excluded.result_attempt,
          mark = excluded.mark, is_forced = excluded.is_forced, reason = excluded.reason,
          called_run = excluded.called_run
        """,
        Self.values(address) + [
          .text(state.name), .optional(state.queuedSince),
          .optional(state.result?.status.rawValue),
          .optional(try resultAttempt(of: address, state.result)),
          .optional(step.mark?.rawValue), .bool(step.isForced), .optional(step.reason),
          .optional(step.calledRun),
        ])
    }
  }

  /// 状態以外の値は、ステップを動かしたときにしか生まれない。あれば、最も新しい記録のものになる。
  private func resultAttempt(
    of step: StepAddress, _ result: JobValues.StepResult?
  ) throws -> Int? {
    guard let result, result != JobValues.StepResult(status: result.status) else { return nil }
    let latest = try db.select(
      """
      SELECT number, ended_at IS NOT NULL FROM step_attempts
      WHERE run_id = ?1 AND step_id = ?2 ORDER BY number DESC LIMIT 1
      """, Self.values(step)
    ) { (number: $0.int(at: 0), isEnded: $0.int(at: 1) == 1) }.first
    guard let latest, latest.isEnded else {
      throw JobStoreError.failed(
        "step \"\(step.step)\" of run \(step.run) has a result, but its end was not recorded")
    }
    return latest.number
  }

  func trimAttempts(of step: StepAddress) throws {
    try db.run(
      """
      DELETE FROM step_attempts WHERE run_id = ?1 AND step_id = ?2 AND number <= (
        SELECT max(number) - \(Self.keptAttempts) FROM step_attempts
        WHERE run_id = ?1 AND step_id = ?2)
      """, Self.values(step))
  }

  private static func values(_ step: StepAddress) -> [SQLiteValue] {
    [.uuid(step.run), .text(step.step)]
  }

  /// 残す範囲を過ぎた実行を、呼ばれた実行ごと消し、消した実行の ID を返す。範囲は、一度も始まらなかった実行と、始まった実行で、
  /// 別々に数える。ジョブの無い実行は、範囲に関係なく消す。片付けの済んでいない作業場のある実行と、それを呼んだ実行は残す。記録が
  /// 先に消えると、作業場を片付ける手がかりが無くなる。
  /// `CROSS JOIN` で結合の順を固定しないと、`runs` を全件読む。`(started_at IS NULL)` は、索引と同じ式で書く。回数の範囲と
  /// 日数の範囲は、1 つの上限にまとめる。分けて書くと、SQLite が、回数の範囲の端を、実行を 1 件調べるたびに求め直す。
  func pruneRuns(now: Date) throws -> [UUID] {
    let limit = now.addingTimeInterval(-Double(Self.retentionDays * 24 * 60 * 60))
    let expired = try db.select(
      """
      WITH RECURSIVE expired(id) AS (
        SELECT runs.id
        FROM jobs CROSS JOIN (SELECT 0 AS unstarted UNION ALL SELECT 1) AS kind CROSS JOIN runs
          ON runs.job_number = jobs.number AND (runs.started_at IS NULL) = kind.unstarted
          AND (runs.ended_at, runs.position) < (
            SELECT min(newer.ended_at, ?1), iif(newer.ended_at < ?1, newer.position, 0)
            FROM runs AS newer
            WHERE newer.job_number = jobs.number AND (newer.started_at IS NULL) = kind.unstarted
              AND newer.ended_at IS NOT NULL
            ORDER BY newer.ended_at DESC, newer.position DESC
            LIMIT 1 OFFSET \(Self.keptRuns - 1))
        UNION ALL
        SELECT id FROM runs
        WHERE job_number IS NULL AND caller_run IS NULL AND ended_at IS NOT NULL
      ), unsettled(id, caller) AS (
        SELECT id, caller_run FROM runs WHERE \(Self.isUnsettled)
        UNION
        SELECT runs.id, runs.caller_run FROM unsettled JOIN runs ON runs.id = unsettled.caller
      ), tree(id) AS (
        SELECT id FROM expired WHERE id NOT IN (SELECT id FROM unsettled)
        UNION ALL
        SELECT runs.id FROM runs JOIN tree ON runs.caller_run = tree.id
      )
      SELECT id FROM tree
      """, [.date(limit)]
    ) { try $0.requiredUUID(at: 0) }
    for run in expired { try db.run("DELETE FROM runs WHERE id = ?1", [.uuid(run)]) }
    return expired
  }

  /// フォルダを使っている実行と、監視コマンドの確認。終わりの記録が無い確認のフォルダには、残ったプロセスを止めるときに使う記録がある。
  func folderIDs() throws -> Set<UUID> {
    Set(
      try db.select(
        "SELECT id FROM runs UNION ALL SELECT id FROM open_checks", []
      ) { try $0.requiredUUID(at: 0) })
  }

  func unfinishedRuns() throws -> UnfinishedRuns {
    let active = try activeRuns()
    var unreadable: [UUID: String] = [:]
    for stored in active {
      guard case .failure(let content) = stored.run, unreadable[stored.id] == nil else { continue }
      let reason = "the run cannot be continued: \(content.reason)"
      for run in try activeRuns(calledFrom: stored.id) where unreadable[run] == nil {
        unreadable[run] = reason
      }
    }
    return UnfinishedRuns(
      readable: try active.filter { unreadable[$0.id] == nil }.map { try $0.run.get() },
      unreadable: unreadable)
  }

  /// `run` と、そこから呼ばれた実行のうち、終わっていないもの。
  private func activeRuns(calledFrom run: UUID) throws -> [UUID] {
    try db.select(
      """
      WITH RECURSIVE tree(id) AS (
        SELECT ?1 UNION ALL SELECT runs.id FROM runs JOIN tree ON runs.caller_run = tree.id
      )
      SELECT id FROM runs WHERE id IN tree AND ended_at IS NULL
      """, [.uuid(run)]
    ) { try $0.requiredUUID(at: 0) }
  }

  /// 定義を読まずに、実行を中断で終わらせる。
  func cancelUnreadableRun(_ run: UUID, reason: String, now: Date) throws {
    let values: [SQLiteValue] = [.uuid(run), .date(now), .text(reason)]
    try db.run(
      """
      UPDATE step_attempts SET ended_at = ?2, outcome = 'failed', reason = ?3
      WHERE run_id = ?1 AND ended_at IS NULL
      """, values)
    try db.run(
      """
      UPDATE step_runs SET state = 'cancelled', queued_since = NULL
      WHERE run_id = ?1 AND state NOT IN ('ended', 'cancelled')
      """, [.uuid(run)])
    try db.run(
      """
      UPDATE runs SET
        status = 'cancelled', ended_at = ?2, waiting_since = NULL, cancel_requested = 1,
        reason = ?3
      WHERE id = ?1
      """, values)
  }
}

extension JobDatabase {
  private func activeRuns() throws -> [StoredRun] {
    try runs("WHERE ended_at IS NULL ORDER BY position", [])
  }

  func run(_ id: UUID) throws -> StoredRun? {
    try runs("WHERE id = ?1", [.uuid(id)]).first
  }

  func referencedConversations() throws -> (conversations: Set<UUID>, since: Date) {
    let conversations = try db.select(
      "SELECT conversation_id FROM step_attempts WHERE conversation_id IS NOT NULL", []
    ) { try $0.requiredUUID(at: 0) }
    guard
      let since = try db.select("SELECT started_at FROM history_start", [], { $0.date(at: 0) })
        .first
    else { throw JobStoreError.failed("the start of the history is not recorded") }
    return (Set(conversations), since)
  }

  func attempts(of step: StepAddress) throws -> [StepAttempt] {
    try db.select(
      """
      SELECT number, started_at, ended_at, outcome, reason, exit_code, output, output_truncated,
        error_output, error_output_truncated, json
      FROM step_attempts WHERE run_id = ?1 AND step_id = ?2 ORDER BY number
      """, Self.values(step)
    ) { row in
      let endedAt = row.optionalDate(at: 2)
      let end = try endedAt.map { _ in
        StepAttemptEnd(
          succeeded: row.text(at: 3) == StepOutcome.succeeded.rawValue, reason: row.text(at: 4),
          exitCode: row.optionalInt64(at: 5).map(Int.init),
          output: row.text(at: 6).map { StepOutput($0, isTruncated: row.int(at: 7) == 1) },
          errorOutput: row.text(at: 8).map { StepOutput($0, isTruncated: row.int(at: 9) == 1) },
          json: try row.text(at: 10).map { try JSONValue(text: $0) })
      }
      return StepAttempt(
        number: row.int(at: 0), startedAt: row.date(at: 1), endedAt: endedAt, end: end)
    }
  }

  private func runs(_ clause: String, _ values: [SQLiteValue]) throws -> [StoredRun] {
    let rows = try db.select(
      """
      SELECT id, workspace_id, job_id, caller_run, caller_step, status, accepted_at, started_at,
        ended_at, stage, waiting_since, cancel_requested, reason, trigger_id, trigger_kind,
        payload_json, params_json, definition_json, directory, carried_over
      FROM runs \(clause)
      """, values
    ) { row in
      let status = JobRunStatus(rawValue: try row.requiredText(at: 5))
      let caller = row.uuid(at: 3).flatMap { run in
        row.text(at: 4).map { StepAddress(run: run, step: $0) }
      }
      return RunRow(
        id: try row.requiredUUID(at: 0),
        job: JobKey(workspace: try row.requiredUUID(at: 1), id: try row.requiredText(at: 2)),
        caller: caller, status: try row.required(status, at: 5), acceptedAt: row.date(at: 6),
        startedAt: row.optionalDate(at: 7), endedAt: row.optionalDate(at: 8),
        stage: try row.requiredText(at: 9), waitingSince: row.optionalDate(at: 10),
        cancelRequested: row.int(at: 11) == 1, reason: row.text(at: 12),
        triggerID: try row.requiredText(at: 13), triggerKind: try row.requiredText(at: 14),
        payload: row.text(at: 15), params: try row.requiredText(at: 16),
        definition: try row.requiredText(at: 17), directory: row.text(at: 18),
        isCarriedOver: row.int(at: 19) == 1)
    }
    // 順番を待つ実行が数千件あっても、同じジョブの実行の定義は、ほとんどが同じ内容になる。
    var definitions: [String: Result<JobDefinition, UnreadableContent>] = [:]
    func definition(_ json: String) -> Result<JobDefinition, UnreadableContent> {
      if let parsed = definitions[json] { return parsed }
      let parsed = JobDefinition.read(json)
      definitions[json] = parsed
      return parsed
    }
    return try rows.map { row in
      let steps = try steps(of: row.id)
      let definition = definition(row.definition)
      return StoredRun(
        id: row.id, job: row.job, status: row.status, reason: row.reason,
        acceptedAt: row.acceptedAt, startedAt: row.startedAt, endedAt: row.endedAt,
        run: Result { () throws(UnreadableContent) in
          try row.run(
            definition: definition.get(), steps: steps,
            artifacts: folders.artifacts(of: row.id).path)
        })
    }
  }

  private func steps(of run: UUID) throws -> [StepRow] {
    try db.select(
      """
      SELECT s.step_id, s.state, s.queued_since, s.outcome, s.mark, s.is_forced, s.reason,
        s.called_run, a.exit_code, a.output, a.json, a.conversation_id
      FROM step_runs s LEFT JOIN step_attempts a
        ON a.run_id = s.run_id AND a.step_id = s.step_id AND a.number = s.result_attempt
      WHERE s.run_id = ?1
      """, [.uuid(run)]
    ) { row in
      StepRow(
        id: try row.requiredText(at: 0), state: try row.requiredText(at: 1),
        queuedSince: row.optionalDate(at: 2), outcome: row.text(at: 3), mark: row.text(at: 4),
        isForced: row.int(at: 5) == 1, reason: row.text(at: 6), calledRun: row.uuid(at: 7),
        exitCode: row.optionalInt64(at: 8).map(Int.init), output: row.text(at: 9),
        json: row.text(at: 10), conversation: row.uuid(at: 11))
    }
  }
}
