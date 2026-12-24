import Foundation
import OrbeJobCore

/// 作っている途中の作業場。
@MainActor
final class WorktreeCreation {
  let handle = GitRunner.Handle()
  /// 作り終えるのを待つステップ。
  var steps: [StepAddress]
  /// 作り終えた。それを保存できたら、待っていたステップを動かす。
  var isFinished = false

  init(_ step: StepAddress) { steps = [step] }
}

/// 実行の作業場（専用の git worktree）を作る。git の操作は `JobWorktrees` が行う。
///
/// 作る前と消す前に、これから行うことを保存する。どの時点で強制終了しても、記録の無い作業場は残らない。
extension JobRunner {
  /// 作業場ができるまで、ステップを待たせる。最初のステップが待つときに、作り始める。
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

  /// 作れなかったので、待っていたステップを失敗にする。
  private func end(
    _ creation: WorktreeCreation, of run: UUID, reason: String, left: [String]
  ) {
    creations[run] = nil
    let end = StepAttemptEnd(succeeded: false, reason: reason)
    let ends = creation.steps.filter(runs.recordsAttempts).map { StepAttemptEvent.ended($0, end) }
    let changed = worktrees[run].map { [run: Self.record(ofRemoved: $0, left: left)] }
    advance(recording: ends, worktrees: changed ?? [:]) { runs in
      runs.update(run) {
        $0.finish(creation.steps.map(\.step), .init(status: .failed), reason: reason)
      }
    }
    notifyIfIdle()
  }

  /// 消した作業場の記録。`left` は、消せずに残ったものの説明。作りかけで何も残っていなければ、記録も消し、やり直すとまた作れるように
  /// する。
  static func record(ofRemoved worktree: JobWorktree, left: [String]) -> JobWorktree? {
    guard worktree.state != .creating || !left.isEmpty else { return nil }
    let isGone = GitWorktreeCondition(ofWorktreeAt: worktree.path) == .missing
    return worktree.with(
      isGone ? .removed : .kept, reason: left.isEmpty ? nil : left.joined(separator: "; "))
  }

  /// 作り終えたことを保存できた作業場の、待っていたステップを動かす。
  func beginStepsWithWorktree() {
    guard !isUnsaved else { return }
    for (run, creation) in creations where creation.isFinished {
      creations[run] = nil
      for step in creation.steps { begin(step) }
    }
  }

  /// 待っているステップは、作りかけを片付けてから終わる。
  func stopCreatingWorktree(of run: UUID) {
    guard let creation = creations[run] else { return }
    guard creation.isFinished else { return creation.handle.cancel() }
    // 保存できないままでも、中断できるようにする。
    creations[run] = nil
    for step in creation.steps { fail(step, "stopped") }
  }
}

// MARK: - やり直し

extension JobRunner {
  /// やり直しか強制正常で、また使う作業場を、使えるようにするための、記録の変化。`run` は、操作した後の実行。使えないものが 1 つでもあれば、操作を
  /// 拒否する。受け付けてから気付くと、ステップの始まるときに失敗するため。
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
        guard worktree.state != .removed,
          GitWorktreeCondition(ofWorktreeAt: worktree.path) == .intact
        else {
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
