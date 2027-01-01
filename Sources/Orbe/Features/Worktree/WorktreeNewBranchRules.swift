import Foundation

struct WorktreeNewBranchRules: Equatable {
  let localNames: Set<String>
  let takenNames: Set<String>
  let remoteBranchesLanded: Bool
  let worktreesByPath: [String: GitWorktree]
  let template: String
  let repoPath: String

  init(
    localBranches: [String], remoteBranches: [GitRemoteBranchRef], remoteBranchesLanded: Bool,
    worktrees: [GitWorktree], template: String, repoPath: String
  ) {
    localNames = Set(localBranches)
    takenNames = localNames.union(remoteBranches.map(\.branch)).union(remoteBranches.map(\.name))
    self.remoteBranchesLanded = remoteBranchesLanded
    worktreesByPath = Dictionary(
      worktrees.map { (GitWorktreeRoot.worktreePathKey(for: $0.path), $0) },
      uniquingKeysWith: { first, _ in first })
    self.template = template
    self.repoPath = repoPath
  }

  func destination(for name: String) -> String {
    WorktreePathTemplate.resolve(
      template: template, repoPath: repoPath, slug: WorktreePathTemplate.slug(forBranch: name))
  }

  func allows(_ name: String) -> Bool {
    rejection(for: name) == nil
  }

  func occupiedDestination(for name: String) -> WorktreeBranchUnavailable? {
    let path = destination(for: name)
    let key = GitWorktreeRoot.worktreePathKey(for: path)
    guard !key.isEmpty else { return .cannotCreate(name) }
    return worktreesByPath[key].map { .worktreePathOccupied(path: path, branch: $0.branch) }
  }

  func rejection(for name: String) -> WorktreeBranchUnavailable? {
    if let occupied = occupiedDestination(for: name) { return occupied }
    guard !takenNames.contains(name),
      !localNames.contains(where: {
        Self.hasBranchPrefix($0, prefix: name) || Self.hasBranchPrefix(name, prefix: $0)
      })
    else { return .cannotCreate(name) }
    return nil
  }

  private static func hasBranchPrefix(_ target: String, prefix: String) -> Bool {
    let targetParts = target.unicodeScalars.split(
      separator: "/", omittingEmptySubsequences: false
    ).map(String.init)
    let prefixParts = prefix.unicodeScalars.split(
      separator: "/", omittingEmptySubsequences: false
    ).map(String.init)
    return targetParts.count > prefixParts.count
      && zip(targetParts, prefixParts).allSatisfy(==)
  }
}
