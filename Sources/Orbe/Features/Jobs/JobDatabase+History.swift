import Foundation
import OrbeJobCore

extension JobDatabase {
  /// 1 度に返す出力の、合計のバイト数の上限。
  private static let longestLog = 1_048_576

  private static let summaryColumns = """
    id, workspace_id, job_id, status, reason, trigger_id, trigger_kind, accepted_at, started_at,
    ended_at, carried_over
    """

  private static func summary(_ row: SQLiteStatement) throws -> RunSummary {
    let status = JobRunStatus(rawValue: try row.requiredText(at: 3))
    return RunSummary(
      id: try row.requiredUUID(at: 0),
      job: JobKey(workspace: try row.requiredUUID(at: 1), id: try row.requiredText(at: 2)),
      status: try row.required(status, at: 3), reason: row.text(at: 4),
      triggerID: try row.requiredText(at: 5), triggerKind: try row.requiredText(at: 6),
      acceptedAt: row.date(at: 7), startedAt: row.optionalDate(at: 8),
      endedAt: row.optionalDate(at: 9), isCarriedOver: row.int(at: 10) == 1)
  }

  /// ジョブは、登録したジョブの番号で引く。ID で引くと、削除してから同じ ID で登録したときに、前のジョブの実行が混ざる。
  func history(in scope: JobScope, before: Int?, limit: Int) throws -> RunPage {
    let condition: String
    let place: [SQLiteValue]
    switch scope {
    case .all: (condition, place) = ("caller_run IS NULL", [.null, .null])
    case .workspace(let id):
      (condition, place) = ("caller_run IS NULL AND workspace_id = ?1", [.uuid(id), .null])
    case .job(let key):
      (condition, place) = ("job_number = \(Self.jobNumber)", Self.values(key))
    }
    let rows = try db.select(
      """
      SELECT \(Self.summaryColumns), position FROM runs
      WHERE \(condition) AND position < ?3 ORDER BY position DESC LIMIT ?4
      """, place + [.integer(Int64(before ?? .max)), .integer(Int64(limit + 1))]
    ) { (run: try Self.summary($0), position: $0.int(at: 11)) }
    let page = rows.prefix(limit)
    return RunPage(
      runs: page.map(\.run), next: rows.count > limit ? page.last?.position : nil)
  }

  func detail(of id: UUID) throws -> RunDetail? {
    guard let stored = try run(id) else { return nil }
    let openConversations = try db.select(
      """
      SELECT step_id, conversation_id FROM step_attempts
      WHERE run_id = ?1 AND ended_at IS NULL AND conversation_id IS NOT NULL
      """, [.uuid(id)]
    ) { (try $0.requiredText(at: 0), try $0.requiredUUID(at: 1)) }
    let worktree = try worktree(of: id)
    return try db.select(
      """
      SELECT \(Self.summaryColumns), caller_run, caller_step, directory, cancel_requested,
        params_json, payload_json
      FROM runs WHERE id = ?1
      """, [.uuid(id)]
    ) { row in
      RunDetail(
        summary: try Self.summary(row),
        caller: row.uuid(at: 11).flatMap { run in
          row.text(at: 12).map { StepAddress(run: run, step: $0) }
        },
        directory: row.text(at: 13), worktree: worktree, cancelRequested: row.int(at: 14) == 1,
        artifacts: folders.artifacts(of: id).path,
        params: try Self.decode(params: row.requiredText(at: 15)),
        payload: try row.text(at: 16).map(JSONValue.init(text:)), content: stored.run,
        openConversations: Dictionary(openConversations) { $1 })
    }.first
  }

  /// 新しい記録から順に、上限に収まる分だけを読む。全部を読んでから絞ると、ステップの多い実行では数百 MB を読む。
  /// 終わっていない記録の出力は、まだ保存していないので、いちばん長い場合の大きさで数える。
  func log(of run: UUID, _ range: RunLogRange) throws -> RunLog {
    let place: [SQLiteValue] = [
      .uuid(run), .optional(range.step), .optional(range.attempt),
      .integer(Int64(range.tailBytes)),
    ]
    let found = try db.select(
      """
      SELECT step_id, number, CASE WHEN ended_at IS NULL THEN 2 * ?4 ELSE
        min(coalesce(octet_length(output), 0), ?4)
          + min(coalesce(octet_length(error_output), 0), ?4)
          + CASE WHEN octet_length(json) <= ?4 THEN octet_length(json) ELSE 0 END
        END
      FROM step_attempts
      WHERE run_id = ?1 AND (?2 IS NULL OR step_id = ?2) AND (?3 IS NULL OR number = ?3)
      ORDER BY started_at DESC, step_id DESC, number DESC
      """, place
    ) { (step: try $0.requiredText(at: 0), number: $0.int(at: 1), size: $0.int(at: 2)) }
    var room = Self.longestLog
    let fitting = found.prefix { attempt in
      room -= attempt.size
      return room >= 0
    }
    return RunLog(
      attempts: try fitting.reversed().map {
        try attempt(
          $0.number, of: StepAddress(run: run, step: $0.step), tailBytes: range.tailBytes)
      },
      isTruncated: fitting.count < found.count)
  }

  private func attempt(
    _ number: Int, of step: StepAddress, tailBytes: Int
  ) throws -> LoggedAttempt {
    try db.select(
      """
      SELECT started_at, ended_at, outcome, reason, exit_code,
        substr(CAST(output AS BLOB), -?4), octet_length(output), output_truncated,
        substr(CAST(error_output AS BLOB), -?4), octet_length(error_output),
        error_output_truncated,
        CASE WHEN octet_length(json) <= ?4 THEN json END, octet_length(json), conversation_id
      FROM step_attempts WHERE run_id = ?1 AND step_id = ?2 AND number = ?3
      """,
      [
        .uuid(step.run), .text(step.step), .integer(Int64(number)), .integer(Int64(tailBytes)),
      ]
    ) { row in
      // 空の出力では、`substr` が NULL を返す。出力の有無は、大きさの列で決める。
      func output(at column: Int) -> OutputTail? {
        row.optionalInt64(at: column + 1).map {
          OutputTail(
            row.data(at: column) ?? Data(), savedBytes: Int($0),
            isTruncated: row.int(at: column + 2) == 1)
        }
      }
      return LoggedAttempt(
        step: step.step, number: number, startedAt: row.date(at: 0),
        endedAt: row.optionalDate(at: 1),
        succeeded: row.text(at: 2).map { $0 == StepOutcome.succeeded.rawValue },
        reason: row.text(at: 3), exitCode: row.optionalInt64(at: 4).map(Int.init),
        conversation: row.uuid(at: 13), output: output(at: 5), errorOutput: output(at: 8),
        json: try row.text(at: 11).map(JSONValue.init(text:)),
        jsonBytes: row.optionalInt64(at: 12).map(Int.init))
    }[0]
  }

  /// `step` を指定したときは、そのステップの失敗を、許されていても失敗とみなす。
  func conversations(of run: UUID, step: String?) throws -> [StepConversation] {
    try db.select(
      """
      WITH RECURSIVE nest (run_id, step_id, outcome, called_run, is_allowed) AS (
        SELECT top.run_id, top.step_id, top.outcome, top.called_run,
          ?2 IS NULL AND runs.status = 'succeeded'
        FROM step_runs top JOIN runs ON runs.id = top.run_id
        WHERE top.run_id = ?1 AND (?2 IS NULL OR top.step_id = ?2)
        UNION ALL
        SELECT called.run_id, called.step_id, called.outcome, called.called_run,
          nest.is_allowed OR runs.status = 'succeeded'
        FROM nest JOIN step_runs called ON called.run_id = nest.called_run
          JOIN runs ON runs.id = called.run_id
      )
      SELECT nest.run_id, nest.step_id, a.conversation_id, runs.workspace_id,
        nest.outcome IS 'failed' AND NOT nest.is_allowed
      FROM nest JOIN runs ON runs.id = nest.run_id
        JOIN step_attempts a ON a.run_id = nest.run_id AND a.step_id = nest.step_id
          AND a.number = (
            SELECT max(number) FROM step_attempts
            WHERE run_id = nest.run_id AND step_id = nest.step_id AND conversation_id IS NOT NULL)
      ORDER BY a.ended_at DESC NULLS LAST, a.started_at DESC
      """, [.uuid(run), .optional(step)]
    ) { row in
      StepConversation(
        step: StepAddress(run: try row.requiredUUID(at: 0), step: try row.requiredText(at: 1)),
        id: try row.requiredUUID(at: 2), workspace: try row.requiredUUID(at: 3),
        hasFailed: row.int(at: 4) == 1)
    }
  }

  /// 実行が無いか、`step` が実行に無ければ、エラーを投げる。
  func requireStep(_ step: String?, of run: UUID) throws {
    guard try hasRun(run) else { throw JobStoreError.notFound }
    guard let step, try !hasStep(StepAddress(run: run, step: step)) else { return }
    throw JobStoreError.failed("unknown step \"\(step)\"")
  }

  func hasRun(_ id: UUID) throws -> Bool {
    try !db.select("SELECT 1 FROM runs WHERE id = ?1", [.uuid(id)]) { _ in }.isEmpty
  }

  func hasStep(_ step: StepAddress) throws -> Bool {
    try !db.select(
      "SELECT 1 FROM step_runs WHERE run_id = ?1 AND step_id = ?2",
      [.uuid(step.run), .text(step.step)]
    ) { _ in }.isEmpty
  }

  /// 残っている記録の番号。新しいものから順に残すので、間は抜けない。記録が無ければ nil。
  func attemptNumbers(of step: StepAddress) throws -> ClosedRange<Int>? {
    try db.select(
      "SELECT min(number), max(number) FROM step_attempts WHERE run_id = ?1 AND step_id = ?2",
      [.uuid(step.run), .text(step.step)]
    ) { row in
      row.optionalInt64(at: 0).map { Int($0)...row.int(at: 1) }
    }[0]
  }
}
