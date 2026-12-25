import Foundation
import OrbeJobCore

extension JobStore {
  /// 1 周の変化を、1 つのトランザクションで書く。
  func save(_ changes: JobStateChanges, now: Date) throws {
    try performRemovingRuns(endedChecks: changes.checks.compactMap(\.endedCheck)) { database in
      for run in changes.runs { try database.saveRun(run, now: now) }
      for event in changes.attempts { try database.recordAttempt(event, now: now) }
      for run in changes.runs { try database.saveSteps(of: run) }
      for (key, planned) in changes.plannedRuns { try database.setPlannedRun(key, planned) }
      for (trigger, date) in changes.evaluations { try database.advance(trigger, to: date) }
      for (trigger, state) in changes.triggers { try database.setEventState(trigger, state) }
      for event in changes.checks { try database.recordCheck(event) }
      for (run, worktree) in changes.worktrees { try database.setWorktree(worktree, of: run) }
      for case .began(let step) in changes.attempts { try database.trimAttempts(of: step) }
      let mayExpire =
        changes.runs.contains(where: \.isEnded)
        || changes.worktrees.values.contains { $0?.state.isSettled != false }
      return ((), mayExpire ? try database.pruneRuns(now: now) : [])
    }
  }

  /// 終わっていない実行。受け付けた順に並ぶ。
  func activeRuns() throws -> [StoredRun] { try perform { try $0.activeRuns() } }

  /// 終わっていない実行のうち、読めないので続けられないものと、そこから呼ばれた実行を、中断で終わらせる。`notes` は、実行ごとに、理由に
  /// 続けて残す文。
  func endUnreadableRuns(now: Date, notes: [UUID: String] = [:]) throws {
    try perform { try $0.endUnreadableRuns(now: now, notes: notes) }
  }

  /// 終わっていない実行の、終わりの記録が無いステップの記録。前の Orbe が動かしていたものを、起動したときに調べる。
  func openAttempts() throws -> [OpenStepAttempt] { try perform { try $0.openAttempts() } }

  /// 終わりの記録が無い、監視コマンドの確認。前の Orbe が動かしていたものを、起動したときに調べる。
  func openChecks() throws -> [OpenWatchCheck] { try perform { try $0.openChecks() } }

  func run(_ id: UUID) throws -> StoredRun? { try perform { try $0.run(id) } }

  func worktree(of run: UUID) throws -> JobWorktree? {
    try perform { try $0.worktree(of: run) }
  }

  func unsettledWorktrees() throws -> [UUID: JobWorktree] {
    try perform { try $0.unsettledWorktrees() }
  }

  /// 実行を呼んだ、いちばん外側の実行のジョブ。呼ばれた実行でなければ、その実行のジョブ。
  func outermostJob(of run: UUID) throws -> JobKey? {
    try perform { try $0.outermostJob(of: run) }
  }

  /// 実行の動くフォルダ。読めない実行のものも返す。
  func directory(of run: UUID) throws -> String? { try perform { try $0.directory(of: run) } }

  /// 残っている試行が使った会話と、履歴を持ち始めた時刻。読めない ID が 1 つでもあれば、エラーを投げる。
  func referencedConversations() throws -> (conversations: Set<UUID>, since: Date) {
    try perform { try $0.referencedConversations() }
  }

  /// ステップを動かした記録。古い順に並ぶ。
  func attempts(of step: StepAddress) throws -> [StepAttempt] {
    try perform { try $0.attempts(of: step) }
  }
}
