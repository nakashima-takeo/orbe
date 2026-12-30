import Foundation

struct WorktreeCleanProber {
  let repo: GitRepo
  let defaultBranch: String
  var extraContainmentTargets: [String: [String]] = [:]

  func targets(for path: String) -> [String] {
    [defaultBranch] + (extraContainmentTargets[path] ?? [])
  }

  func probe(
    worktrees: [GitWorktree], occupancies: [WorktreeOccupancy],
    completion: @escaping ([String: WorktreeCleanPostPruneProbe]) -> Void
  ) {
    let occupancy = WorktreeCleanClassifier.occupancies(
      worktreePaths: worktrees.map(\.path), from: occupancies)
    var probes: [String: WorktreeCleanPostPruneProbe] = [:]
    let group = DispatchGroup()
    for worktree in worktrees where !worktree.isMain && occupancy[worktree.path] == nil {
      probes[worktree.path] = WorktreeCleanPostPruneProbe()
      group.enter()
      repo.unpushedSubmoduleCommitCount(at: worktree.path) { count in
        probes[worktree.path]?.submoduleCommits = count
        group.leave()
      }
      group.enter()
      repo.unreferencedCommitCount(at: worktree.path) { count in
        probes[worktree.path]?.unreferencedCommits = count
        group.leave()
      }
      group.enter()
      repo.branchContainment(
        branchOrCommit: worktree.branch.map { "refs/heads/\($0)" } ?? worktree.head,
        targets: targets(for: worktree.path)
      ) { containment in
        probes[worktree.path]?.containment = containment
        group.leave()
      }
    }
    group.enter()
    repo.linkedWorktreeOperations(at: Array(probes.keys)) { states in
      for (path, state) in states { probes[path]?.operation = state }
      group.leave()
    }
    group.notify(queue: .main) { completion(probes) }
  }
}
