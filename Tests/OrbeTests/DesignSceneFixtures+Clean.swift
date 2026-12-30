import SwiftUI

@testable import Orbe

@MainActor
extension DesignSceneFixtures {

  static func worktreeCleanModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel()
    model.classification = cleanRows
    model.selectCategory(.clean)
    return model
  }

  static func worktreeCleanRailModel() -> WorktreePaletteModel {
    let model = worktreeCleanModel()
    model.focusRail()
    return model
  }

  static func worktreeCleanPendingModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel()
    model.classification = WorktreeCleanClassifier.classify(
      cleanFacts.map { $0.path.hasSuffix("dispatch-delete") ? $0 : $0.with(openPR: .pending) })
    model.selectCategory(.clean)
    return model
  }

  static func worktreeCleanEmptyModel() -> WorktreePaletteModel {
    let model = worktreeCleanModel()
    for row in model.clean.rows.reversed() where model.clean.isChecked(row) {
      model.clean.toggle(at: row.id)
    }
    return model
  }

  static func worktreeCleanBranchDeleteModel() -> WorktreePaletteModel {
    let model = worktreeCleanModel()
    guard let caution = model.clean.rows.first(where: { $0.group == .caution && $0.branch != nil })
    else { return model }
    model.clean.toggle(at: caution.id)
    model.cycleCleanBranch()
    return model
  }

  static func worktreeCleanOverflowModel() -> WorktreePaletteModel {
    let model = worktreeCleanModel()
    guard let locked = model.clean.rows.first(where: { $0.name == "session-restore" }) else {
      return model
    }
    model.clean.toggle(at: locked.id)
    return model
  }

  static func worktreeCleanDeletingModel() -> WorktreePaletteModel {
    let model = worktreeCleanRunModel()
    model.clean.markRunning(path: runPaths(model)[2])
    return model
  }

  static func worktreeCleanFailureModel() -> WorktreePaletteModel {
    let model = worktreeCleanRunModel()
    let paths = runPaths(model)
    model.clean.markFinished(
      path: paths[2],
      outcome: .failed(
        CleanFailure(
          step: .worktree, log: "fatal: validation failed, cannot remove working tree")))
    model.clean.markFinished(path: paths[3], outcome: .succeeded(branch: "ship/…", pruned: false))
    model.settleCleanRun()
    return model
  }

  static func worktreeCleanMultiFailureModel() -> WorktreePaletteModel {
    let model = worktreeCleanRunModel()
    let paths = runPaths(model)
    model.clean.markFinished(
      path: paths[2],
      outcome: .failed(
        CleanFailure(
          step: .worktree, log: "fatal: validation failed, cannot remove working tree")))
    model.clean.markFinished(
      path: paths[3],
      outcome: .failed(
        CleanFailure(
          step: .branch, log: "error: the branch 'ship/…' is not fully merged")))
    model.settleCleanRun()
    return model
  }

  private static func worktreeCleanRunModel() -> WorktreePaletteModel {
    let model = worktreeCleanBranchDeleteModel()
    model.clean.beginRun(model.clean.requests())
    let paths = runPaths(model)
    model.clean.markFinished(
      path: paths[0], outcome: .succeeded(branch: "feat/dispatch-delete", pruned: false))
    model.clean.markFinished(path: paths[1], outcome: .succeeded(branch: nil, pruned: true))
    return model
  }

  private static func runPaths(_ model: WorktreePaletteModel) -> [String] {
    model.clean.run?.requests.map(\.path) ?? []
  }

  static var cleanRows: [CleanRow] { WorktreeCleanClassifier.classify(cleanFacts) }

  private static var cleanFacts: [WorktreeCleanFacts] {
    let home = NSHomeDirectory()
    func path(_ name: String) -> String { "\(home)/dev/storefront-worktrees/\(name)" }
    return [
      WorktreeCleanFacts(
        path: path("agent-hooks"), branch: "feature/agent-hooks",
        upstream: "origin/feature/agent-hooks", track: .gone,
        openPR: .none, occupancy: .tab(cwd: path("agent-hooks"), agentState: "working")),
      WorktreeCleanFacts(
        path: path("dispatch-delete"), branch: "feat/dispatch-delete",
        upstream: "origin/feat/dispatch-delete",
        closedPR: WorktreeCleanPR(number: 142, isMerged: true, base: "main"), openPR: .none,
        status: cleanStatus,
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0),
      WorktreeCleanFacts(
        path: path("wt-path-template"), branch: "ship/…", upstream: "origin/ship/…",
        track: .gone, closedPR: WorktreeCleanPR(number: 118, isMerged: false, base: "main"),
        openPR: .none, status: cleanStatus, containment: .unmerged(count: 6), operation: .none,
        submoduleCommits: 0, unreferencedCommits: 0),
      WorktreeCleanFacts(
        path: path("diff-panel"), branch: "fix/diff-panel", upstream: "origin/fix/diff-panel",
        openPR: .open(139), status: GitWorktreeStatusCounts(modified: 12, untracked: 3),
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0),
      WorktreeCleanFacts(
        path: path("session-restore"), branch: "feat/session-restore", lockReason: "USB",
        openPR: .none, status: cleanStatus, containment: .patchEquivalent(target: "main"),
        operation: .inProgress(.rebase), submoduleCommits: 0, unreferencedCommits: 0),
      WorktreeCleanFacts(
        path: path("render-batching"), branch: "perf/render-batching", isPrunable: true,
        upstream: "origin/perf/render-batching", track: .gone,
        openPR: .none, containment: .patchEquivalent(target: "main"), operation: .none,
        submoduleCommits: 0,
        unreferencedCommits: 0),
      WorktreeCleanFacts(
        path: path("tab-focus"), branch: "fix/tab-focus", upstream: "origin/fix/tab-focus",
        closedPR: WorktreeCleanPR(number: 131, isMerged: true, base: "main"), openPR: .none,
        status: cleanStatus,
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0),
      WorktreeCleanFacts(
        path: "\(home)/dev/storefront", branch: "main", isMain: true, openPR: .none),
    ]
  }

  private static let cleanStatus = GitWorktreeStatusCounts(modified: 0, untracked: 0)
}

extension WorktreeCleanFacts {
  func with(openPR: CleanOpenPR) -> WorktreeCleanFacts {
    WorktreeCleanFacts(
      path: path, branch: branch, head: head, isMain: isMain, isPrunable: isPrunable,
      lockReason: lockReason, upstream: upstream, track: track, closedPR: closedPR,
      openPR: openPR, status: status, containment: containment, operation: operation,
      submoduleCommits: submoduleCommits, unreferencedCommits: unreferencedCommits,
      innerWorktrees: innerWorktrees, occupancy: occupancy, isProbing: isProbing)
  }
}
