import Foundation
import OrbeJobCore

extension JobDatabase {
  private static let worktreeColumns = """
    worktree_state, worktree_repository, worktree_path, worktree_branch, worktree_folder,
    worktree_commit, worktree_fetch_failure, worktree_reason
    """

  /// nil なら、記録を消す。作業場ができていれば、実行の作業フォルダも決める。
  func setWorktree(_ worktree: JobWorktree?, of run: UUID) throws {
    let hasFolder = worktree?.state == .ready || worktree?.state == .kept
    try db.run(
      """
      UPDATE runs SET (\(Self.worktreeColumns)) = (?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9),
        directory = coalesce(directory, ?10)
      WHERE id = ?1
      """,
      [
        .uuid(run), .optional(worktree?.state.rawValue), .optional(worktree?.repository),
        .optional(worktree?.path), .optional(worktree?.branch), .optional(worktree?.folder),
        .optional(worktree?.commit), .optional(worktree?.fetchFailure),
        .optional(worktree?.reason), .optional(hasFolder ? worktree?.directory : nil),
      ])
  }

  func worktree(of run: UUID) throws -> JobWorktree? {
    try worktrees("id = ?1 AND worktree_state IS NOT NULL", [.uuid(run)])[run]
  }

  /// 片付けの済んでいない作業場。キーは、作った実行。
  func unsettledWorktrees() throws -> [UUID: JobWorktree] {
    try worktrees(Self.isUnsettled, [])
  }

  /// 部分索引 `idx_runs_unsettled_worktree` の条件にも使う。索引と違う式で絞ると、`runs` を全件読む。
  static let isUnsettled = """
    (worktree_state = 'creating' OR worktree_state = 'ready' OR worktree_state = 'removing')
    """

  private func worktrees(
    _ condition: String, _ values: [SQLiteValue]
  ) throws -> [UUID: JobWorktree] {
    let rows = try db.select(
      "SELECT id, \(Self.worktreeColumns) FROM runs WHERE \(condition)", values
    ) { row in
      let state = JobWorktree.State(rawValue: try row.requiredText(at: 1))
      return (
        try row.requiredUUID(at: 0),
        JobWorktree(
          state: try row.required(state, at: 1), repository: try row.requiredText(at: 2),
          path: try row.requiredText(at: 3), branch: try row.requiredText(at: 4),
          folder: try row.requiredText(at: 5), commit: try row.requiredText(at: 6),
          fetchFailure: row.text(at: 7), reason: row.text(at: 8))
      )
    }
    return Dictionary(uniqueKeysWithValues: rows)
  }

  /// 実行を呼んだ、いちばん外側の実行のジョブ。呼ばれた実行でなければ、その実行のジョブ。
  func outermostJob(of run: UUID) throws -> JobKey? {
    try db.select(
      """
      WITH RECURSIVE callers (id) AS (
        VALUES (?1)
        UNION ALL
        SELECT runs.caller_run FROM callers JOIN runs USING (id) WHERE runs.caller_run IS NOT NULL
      )
      SELECT workspace_id, job_id FROM callers JOIN runs USING (id) WHERE caller_run IS NULL
      """, [.uuid(run)]
    ) { JobKey(workspace: try $0.requiredUUID(at: 0), id: try $0.requiredText(at: 1)) }.first
  }

  func directory(of run: UUID) throws -> String? {
    try db.select("SELECT directory FROM runs WHERE id = ?1", [.uuid(run)]) { $0.text(at: 0) }
      .first ?? nil
  }
}
