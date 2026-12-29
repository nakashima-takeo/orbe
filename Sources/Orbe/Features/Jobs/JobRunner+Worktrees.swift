import Foundation
import OrbeJobCore

@MainActor
final class WorktreeCreation {
  let handle = GitRunner.Handle()
  var steps: [StepAddress]
  var isFinished = false

  init(_ step: StepAddress) { steps = [step] }
}

extension JobRunner {
  func awaitWorktree(_ step: StepAddress, of run: JobRun, base: String?) {
    guard !run.cancelRequested else { return fail(step, "stopped") }
    if let creation = creations[run.id] {
      creation.steps.append(step)
      return
    }
    let creation = WorktreeCreation(step)
    creations[run.id] = creation
    Task { await create(creation, for: run, base: base) }
  }

  private func create(_ creation: WorktreeCreation, for run: JobRun, base: String?) async {
    do {
      guard let folder = workspaceFolder(run.workspace) else {
        throw JobWorktrees.Failure(reason: "the workspace no longer exists")
      }
      let plan = try await git.plan(
        .init(
          run: run, base: base, workspaceFolder: folder,
          template: harness.settings(of: run.workspace)[SettingKeys.worktreeDir]),
        handle: creation.handle)
      do { try record(.init(worktrees: [run.id: plan.worktree])) } catch {
        throw JobWorktrees.Failure(reason: "could not record the worktree: \(error)")
      }
      try await git.create(plan, handle: creation.handle)
      creation.isFinished = true
      let worktree = plan.worktree.with(.ready)
      advance(worktrees: [run.id: worktree]) { runs in
        runs.update(run.id) { $0.setDirectory(worktree.directory) }
      }
    } catch {
      let left = (error as? JobWorktrees.Failure)?.left ?? []
      end(creation, of: run.id, reason: Self.reason(error), left: left)
    }
  }

  private func end(
    _ creation: WorktreeCreation, of run: UUID, reason: String, left: [String]
  ) {
    creations[run] = nil
    let end = StepAttemptEnd(succeeded: false, reason: reason)
    let ends = creation.steps.filter(runs.recordsAttempts).map { StepAttemptEvent.ended($0, end) }
    let changed = worktrees[run].map { [run: Self.record(ofRemoved: $0, run, left: left)] }
    advance(recording: ends, worktrees: changed ?? [:]) { runs in
      runs.update(run) {
        $0.finish(creation.steps.map(\.step), .init(status: .failed), reason: reason)
      }
    }
    notifyIfIdle()
  }

  static func record(
    ofRemoved worktree: JobWorktree, _ run: UUID, left: [String]
  ) -> JobWorktree? {
    guard worktree.state != .creating || !left.isEmpty else { return nil }
    let isGone = worktree.condition(of: run) == .missing
    return worktree.with(
      isGone ? .removed : .kept, reason: left.isEmpty ? nil : left.joined(separator: "; "))
  }

  func beginStepsWithWorktree() {
    guard !isUnsaved else { return }
    for (run, creation) in creations where creation.isFinished {
      creations[run] = nil
      for step in creation.steps { begin(step) }
    }
  }

  func stopCreatingWorktree(of run: UUID) {
    guard let creation = creations[run] else { return }
    guard creation.isFinished else { return creation.handle.cancel() }
    creations[run] = nil
    for step in creation.steps { fail(step, "stopped") }
  }
}

extension JobRunner {
  func worktreesToReuse(by run: JobRun) throws -> [UUID: JobWorktree?] {
    var reused: [UUID: JobWorktree?] = [:]
    func reuse(_ id: UUID, orElse advice: String) throws {
      guard let worktree = try store.worktree(of: id) else { return }
      switch worktree.state {
      case .creating where runs[id] != nil: return
      case .creating, .removing:
        throw JobOperationError(
          reason: "the worktree of the run is being cleaned up; try again later")
      case .ready, .kept, .removed:
        guard worktree.state != .removed, worktree.condition(of: id) == .intact else {
          throw JobOperationError(reason: "the worktree of the run no longer exists; \(advice)")
        }
        if worktree.state == .kept { reused[id] = worktree.with(.ready) }
      }
    }
    func reuseCalled(_ id: UUID, from step: String) throws {
      guard runs[id] == nil, let stored = try store.run(id) else { return }
      try reuse(id, orElse: "rerun from step \"\(step)\"")
      for called in try stored.run.get().callsToContinue.values {
        try reuseCalled(called, from: step)
      }
    }
    try reuse(run.id, orElse: "start a new run")
    guard !run.isEnded else { return reused }
    for (step, called) in run.callsToContinue { try reuseCalled(called, from: step) }
    return reused
  }
}
