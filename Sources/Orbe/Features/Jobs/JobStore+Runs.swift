import Foundation
import OrbeJobCore

extension JobStore {
  func save(_ changes: JobStateChanges, now: Date) throws {
    try performRemovingRuns(endedChecks: changes.checks.compactMap(\.endedCheck)) { database in
      for run in changes.runs { try database.saveRun(run, now: now) }
      for event in changes.attempts { try database.recordAttempt(event, now: now) }
      for run in changes.runs { try database.saveSteps(of: run) }
      for (run, reason) in changes.unreadableRuns {
        try database.cancelUnreadableRun(run, reason: reason, now: now)
      }
      for (key, planned) in changes.plannedRuns { try database.setPlannedRun(key, planned) }
      for (trigger, date) in changes.evaluations { try database.advance(trigger, to: date) }
      for (trigger, state) in changes.triggers { try database.setEventState(trigger, state) }
      for event in changes.checks { try database.recordCheck(event) }
      for (run, worktree) in changes.worktrees { try database.setWorktree(worktree, of: run) }
      for case .began(let step) in changes.attempts { try database.trimAttempts(of: step) }
      let mayExpire =
        !changes.unreadableRuns.isEmpty || changes.runs.contains(where: \.isEnded)
        || changes.worktrees.values.contains { $0?.state.isSettled != false }
      return ((), mayExpire ? try database.pruneRuns(now: now) : [])
    }
  }

  func unfinishedRuns() throws -> UnfinishedRuns { try perform { try $0.unfinishedRuns() } }

  func openAttempts() throws -> [OpenStepAttempt] { try perform { try $0.openAttempts() } }

  func openChecks() throws -> [OpenWatchCheck] { try perform { try $0.openChecks() } }

  func run(_ id: UUID) throws -> StoredRun? { try perform { try $0.run(id) } }

  func worktree(of run: UUID) throws -> JobWorktree? {
    try perform { try $0.worktree(of: run) }
  }

  func unsettledWorktrees() throws -> [UUID: JobWorktree] {
    try perform { try $0.unsettledWorktrees() }
  }

  func outermostJob(of run: UUID) throws -> JobKey? {
    try perform { try $0.outermostJob(of: run) }
  }

  func directory(of run: UUID) throws -> String? { try perform { try $0.directory(of: run) } }

  func referencedConversations() throws -> (conversations: Set<UUID>, since: Date) {
    try perform { try $0.referencedConversations() }
  }

  func attempts(of step: StepAddress) throws -> [StepAttempt] {
    try perform { try $0.attempts(of: step) }
  }
}
