import Foundation

struct WorktreeBranchPlanner: Equatable {
  let worktrees: [GitWorktree]
  let localBranches: [GitBranch]
  let remoteBranches: [GitRemoteBranch]
  let remoteFetchLanded: Bool
  let remoteListing: WorktreeRepoFacts.RemoteListing?
  let pushDefaultRemote: String?
  let gitHubState: GitHubAvailability?
  let repositoryNames: [GitHubRepoName: GitHubRepositoryResolution]
  let newBranchRules: WorktreeNewBranchRules

  private let localNames: Set<String>
  private let remoteRefs: Set<GitRemoteBranchRef>
  private let worktreePaths: [String: String]
  let remoteLedger: GitHubRemoteLedger

  init(
    worktrees: [GitWorktree], localBranches: [GitBranch], remoteBranches: [GitRemoteBranch],
    remoteFetchLanded: Bool, remoteListing: WorktreeRepoFacts.RemoteListing?,
    pushDefaultRemote: String?, gitHubState: GitHubAvailability?,
    repositoryNames: [GitHubRepoName: GitHubRepositoryResolution],
    worktreeTemplate: String, repoPath: String
  ) {
    self.worktrees = worktrees
    self.localBranches = localBranches
    self.remoteBranches = remoteBranches
    self.remoteFetchLanded = remoteFetchLanded
    self.remoteListing = remoteListing
    self.pushDefaultRemote = pushDefaultRemote
    self.gitHubState = gitHubState
    self.repositoryNames = repositoryNames
    newBranchRules = WorktreeNewBranchRules(
      localBranches: localBranches.map(\.name), remoteBranches: remoteBranches.map(\.ref),
      remoteBranchesLanded: remoteFetchLanded, worktrees: worktrees,
      template: worktreeTemplate, repoPath: repoPath)
    localNames = Set(localBranches.map(\.name))
    remoteRefs = Set(remoteBranches.map(\.ref))
    var paths: [String: String] = [:]
    for worktree in worktrees {
      guard !worktree.isPrunable, let branch = worktree.branch, paths[branch] == nil else {
        continue
      }
      paths[branch] = worktree.path
    }
    worktreePaths = paths
    remoteLedger = WorktreeRepoFacts.remoteLedger(remoteListing, answers: repositoryNames)
  }

  private enum RemoteMatch {
    case matched([String])
    case pending
    case none
  }

  private enum HeadMatch {
    case same, unverified
    case pending
  }

  static func issueBranchName(_ number: Int) -> String { "issue/\(number)" }

  func plan(for subject: WorktreeBranchSubject) -> WorktreeBranchPlan {
    plan(for: branchTarget(subject))
  }

  private func branchTarget(_ subject: WorktreeBranchSubject) -> WorktreeBranchTarget {
    awaitingFetch(resolvedBranchTarget(subject))
  }

  func plan(for target: WorktreeBranchTarget) -> WorktreeBranchPlan {
    switch target {
    case .pending:
      return .pending
    case .unavailable(let reason):
      return .unavailable(reason)
    case .branch(let name, let pullRequest, let remotes):
      if let path = worktreePaths[name] { return .open(.directory(path: path)) }
      if localNames.contains(name) { return .open(.localBranch(name: name)) }
      if let ref = remotes.lazy.map({ GitRemoteBranchRef(remote: $0, branch: name) })
        .first(where: remoteRefs.contains)
      {
        return .open(.remoteBranch(ref, existingWorktree: nil))
      }
      guard pullRequest == nil else {
        guard let other = remotes.first(where: { $0 != WorktreeBranchSync.trustedRemote }) else {
          return .unavailable(.notFound(name))
        }
        return .open(
          .remoteBranch(GitRemoteBranchRef(remote: other, branch: name), existingWorktree: nil))
      }
      if let reason = newBranchRules.rejection(for: name) { return .unavailable(reason) }
      return .create(name: name)
    }
  }

  private func awaitingFetch(_ target: WorktreeBranchTarget) -> WorktreeBranchTarget {
    guard case .branch(let name, _, let remotes) = target, !remoteFetchLanded,
      !hasBranch(name, on: remotes)
    else { return target }
    return .pending
  }

  private func hasBranch(_ name: String, on remotes: [String]) -> Bool {
    if localNames.contains(name) { return true }
    for remote in remotes {
      if remoteRefs.contains(GitRemoteBranchRef(remote: remote, branch: name)) { return true }
      if remote == WorktreeBranchSync.trustedRemote { return false }
    }
    return false
  }

  private func resolvedBranchTarget(_ subject: WorktreeBranchSubject) -> WorktreeBranchTarget {
    switch subject {
    case .issue(let item):
      return workBranchTarget(Self.issueBranchName(item.number), in: item.repo)
    case .pullRequest(_, nil):
      return .unavailable(.headRepositoryGone)
    case .pullRequest(let number, let head?):
      let target = branchTarget(head.branch, in: head.repo, pullRequest: number)
      guard case .branch = target else { return target }
      guard localNames.contains(head.branch) else {
        return worktreePaths[head.branch] == nil
          ? target : .unavailable(.localBranchUnverified(head.branch))
      }
      switch localBranch(head.branch, matches: head) {
      case .same: return target
      case .unverified: return .unavailable(.localBranchUnverified(head.branch))
      case .pending: return .pending
      }
    }
  }

  private func workBranchTarget(_ name: String, in repo: GitHubRepoName) -> WorktreeBranchTarget {
    let target = branchTarget(name, in: repo, pullRequest: nil)
    guard case .branch(_, _, let remotes) = target else { return target }
    return .branch(name: name, pullRequest: nil, remotes: pushRemoteFirst(remotes))
  }

  private func pushRemoteFirst(_ remotes: [String]) -> [String] {
    guard let push = newBranchPushRemote else { return remotes }
    return [push] + remotes.filter { $0 != push }
  }

  private var newBranchPushRemote: String? {
    guard case .read(let remotes) = remoteListing else { return nil }
    let name = pushDefaultRemote ?? GitHubRemoteLedger.Resolved.defaultRemote
    return remotes[name] != nil ? name : nil
  }

  private func localBranch(_ name: String, matches head: GitHubBranchRef) -> HeadMatch {
    guard let gitHubState else { return .pending }
    guard gitHubState == .ready else { return .unverified }
    guard case .settled(let resolved) = remoteLedger else { return .pending }
    let identity = GitHubBranchIdentities(
      resolved: resolved, localBranches: localBranches.filter { $0.name == name }
    ).local(name)
    return identity == .ref(head) ? .same : .unverified
  }

  private func branchTarget(_ name: String, in repo: GitHubRepoName, pullRequest: Int?)
    -> WorktreeBranchTarget
  {
    switch remotes(of: repo) {
    case .matched(let remotes):
      return .branch(name: name, pullRequest: pullRequest, remotes: remotes)
    case .pending:
      return .pending
    case .none:
      return .unavailable(.noRemote(repo))
    }
  }

  private func remotes(of repo: GitHubRepoName) -> RemoteMatch {
    guard case .read(let remotes) = remoteListing else {
      return remoteListing == nil ? .pending : .none
    }
    let matched = remotes.compactMap { remote, url -> String? in
      guard let read = GitHubRepoName(remoteURL: url) else { return nil }
      if read == repo { return remote }
      if case .found(let name, _) = repositoryNames[read], name == repo { return remote }
      return nil
    }
    if !matched.isEmpty {
      let origin = GitHubRemoteLedger.Resolved.defaultRemote
      return .matched(matched.filter { $0 == origin } + matched.filter { $0 != origin }.sorted())
    }
    guard let gitHubState else { return .pending }
    guard gitHubState == .ready, case .pending = remoteLedger else { return .none }
    return .pending
  }
}
