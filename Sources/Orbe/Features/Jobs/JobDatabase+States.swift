import Foundation
import OrbeJobCore

struct StoredJobState: Equatable {
  let key: JobKey
  let name: String?
  let isEnabled: Bool
  let hasSchedule: Bool
  let failedAt: Date?
}

extension JobDatabase {
  func jobStates() throws -> [StoredJobState] {
    try db.select(
      """
      SELECT jobs.workspace_id, jobs.id, jobs.enabled,
        CASE WHEN json_valid(jobs.definition_json) THEN
          CASE json_type(jobs.definition_json, '$.name') WHEN 'text' THEN
            jobs.definition_json ->> '$.name' END END,
        EXISTS (SELECT 1 FROM triggers WHERE job_number = jobs.number AND kind = ?1),
        CASE latest.status WHEN 'failed' THEN latest.ended_at END
      FROM jobs LEFT JOIN runs AS latest ON latest.id = (
        SELECT id FROM (
          SELECT * FROM (\(Self.lastResult(isStarted: true)))
          UNION ALL SELECT * FROM (\(Self.lastResult(isStarted: false)))
        ) ORDER BY ended_at DESC, position DESC LIMIT 1)
      """, [.text(TriggerKind.schedule.rawValue)]
    ) { row in
      StoredJobState(
        key: JobKey(workspace: try row.requiredUUID(at: 0), id: try row.requiredText(at: 1)),
        name: row.text(at: 3).flatMap { $0.isEmpty ? nil : $0 }, isEnabled: row.int(at: 2) == 1,
        hasSchedule: row.int(at: 4) == 1, failedAt: row.optionalDate(at: 5))
    }
  }

  // 始まった実行と始まらなかった実行を分けて引く。まとめると、`idx_runs_job_ended` の並びを使えず、ジョブの全履歴を読む。
  private static func lastResult(isStarted: Bool) -> String {
    """
    SELECT id, ended_at, position FROM runs
    WHERE job_number = jobs.number AND (started_at IS NULL) = \(isStarted ? 0 : 1)
      AND ended_at IS NOT NULL AND status IN ('succeeded', 'failed')
    ORDER BY ended_at DESC, position DESC LIMIT 1
    """
  }

  func lastRunEnds() throws -> [JobKey: Date] {
    let ends = try db.select(
      """
      SELECT workspace_id, id, (
        SELECT ended_at FROM runs
        WHERE job_number = jobs.number AND (started_at IS NULL) = 0 AND ended_at IS NOT NULL
        ORDER BY ended_at DESC LIMIT 1)
      FROM jobs
      UNION ALL
      SELECT workspace_id, job_id, max(ended_at) FROM runs INDEXED BY idx_runs_caller
      WHERE caller_run IS NOT NULL AND started_at IS NOT NULL AND ended_at IS NOT NULL
      GROUP BY workspace_id, job_id
      """, []
    ) { row in
      let key = JobKey(workspace: try row.requiredUUID(at: 0), id: try row.requiredText(at: 1))
      return (key, row.optionalDate(at: 2))
    }
    return Dictionary(ends.compactMap { key, end in end.map { (key, $0) } }, uniquingKeysWith: max)
  }
}
