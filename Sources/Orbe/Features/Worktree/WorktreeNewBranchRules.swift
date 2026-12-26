import Foundation

struct WorktreeNewBranchRules: Equatable {
  let localNames: Set<String>
  let takenNames: Set<String>
  let remoteBranchesLanded: Bool
  let worktreePaths: Set<String>
  let template: String
  let repoPath: String

  init(
    localBranches: [String], remoteBranches: [String], remoteBranchesLanded: Bool,
    worktreePaths: [String], template: String, repoPath: String
  ) {
    localNames = Set(localBranches)
    takenNames = localNames.union(remoteBranches.map(GitBranch.localName(fromRemote:)))
      .union(remoteBranches)
    self.remoteBranchesLanded = remoteBranchesLanded
    self.worktreePaths = Set(
      worktreePaths.map { GitWorktreeRoot.normalizedPath(evenIfMissing: $0) })
    self.template = template
    self.repoPath = repoPath
  }

  func allows(_ name: String) -> Bool {
    guard !takenNames.contains(name),
      !localNames.contains(where: {
        Self.hasBranchPrefix($0, prefix: name) || Self.hasBranchPrefix(name, prefix: $0)
      })
    else { return false }
    let path = WorktreePathTemplate.resolve(
      template: template, repoPath: repoPath, slug: WorktreePathTemplate.slug(forBranch: name))
    return !worktreePaths.contains(GitWorktreeRoot.normalizedPath(evenIfMissing: path))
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
