import Foundation

extension WorktreeRepoFacts {
  enum DirectoryResolution {
    case ready(String)
    case failed(String)
  }

  enum PrepareOutcome {
    case resolved(DirectoryResolution)
    case created(path: String, base: String)
    case staleBranch(WorktreeBranchSync, relativeDate: String)
  }

  func prepareDirectory(
    for destination: WorktreeDestination,
    completion: @escaping (PrepareOutcome) -> Void
  ) {
    let resolved = { completion(.resolved($0)) }
    switch destination {
    case .directory(let path):
      resolved(.ready(path))

    case .localBranch(let name):
      resolveLocalBranch(name, completion: completion)

    case .remoteBranch(let ref, let existing):
      if let existing {
        resolved(.ready(existing))
        return
      }
      let local = ref.branch
      createWorktree(
        at: worktreeDir(forBranch: local), base: .remoteBranch(ref),
        newBranch: GitNewBranch(name: local, tracksBase: true)
      ) { resolution, _ in resolved(resolution) }

    case .newBranch(let name, let base):
      createWorktree(
        at: worktreeDir(forBranch: name), base: .given(base),
        newBranch: GitNewBranch(name: name, tracksBase: false)
      ) { resolution, baseName in
        switch resolution {
        case .ready(let path): completion(.created(path: path, base: baseName))
        case .failed: resolved(resolution)
        }
      }
    }
  }

  private func resolveLocalBranch(
    _ name: String, completion: @escaping (PrepareOutcome) -> Void
  ) {
    let create = { self.createLocalBranchWorktree(name: name) { completion(.resolved($0)) } }
    guard let branch = localBranches.first(where: { $0.name == name }),
      WorktreeBranchSync.tracksTrustedRemote(branch)
    else {
      create()
      return
    }
    remoteFetchLanding.notify(queue: .main) {
      let landed = self.localBranches.first { $0.name == name }
      if let landed, let sync = WorktreeBranchSync(landed), sync.isFastForwardable {
        completion(.staleBranch(sync, relativeDate: landed.relativeDate))
      } else {
        create()
      }
    }
  }

  func createLocalBranchWorktree(
    name: String, completion: @escaping (DirectoryResolution) -> Void
  ) {
    let path = worktreeDir(forBranch: name)
    createWorktree(at: path, base: .localBranch(name), newBranch: nil) { r, _ in completion(r) }
  }

  func refreshAndCreate(
    _ sync: WorktreeBranchSync, creating: @escaping () -> Void,
    completion: @escaping (Result<DirectoryResolution, GitRefreshFailure>) -> Void
  ) {
    guard let repo else {
      createLocalBranchWorktree(name: sync.name) { completion(.success($0)) }
      return
    }
    repo.fastForwardBranch(name: sync.name, upstream: sync.upstream) { failure in
      if let failure {
        completion(.failure(failure))
        return
      }
      self.loadGit(repo, classifying: false) {
        creating()
        self.createLocalBranchWorktree(name: sync.name) { completion(.success($0)) }
      }
    }
  }

  private enum CreateBase {
    case localBranch(String)
    case remoteBranch(GitRemoteBranchRef)
    case given(WorktreeBase)
  }

  private func name(of base: CreateBase) -> String {
    switch base {
    case .localBranch(let name), .given(.ref(let name)): name
    case .remoteBranch(let ref): ref.name
    case .given(.defaultBranch): defaultBranchName
    }
  }

  private struct ResolvedBase {
    let name: String
    let revision: String
    let fetch: GitRemoteBranchRef?
  }

  private func resolved(_ base: CreateBase) -> ResolvedBase {
    let name = name(of: base)
    switch base {
    case .localBranch:
      return ResolvedBase(name: name, revision: name, fetch: nil)
    case .remoteBranch(let ref):
      return resolved(ref)
    case .given(let given):
      if given == .defaultBranch, let originRef = GitRemoteBranchRef.originBranch(name) {
        return resolved(originRef)
      }
      if localBranches.contains(where: { $0.name == name }) {
        return ResolvedBase(name: name, revision: "refs/heads/\(name)", fetch: nil)
      }
      if let ref = resolvedRemoteBranch(name) { return resolved(ref) }
      return ResolvedBase(name: name, revision: name, fetch: nil)
    }
  }

  private func resolved(_ ref: GitRemoteBranchRef) -> ResolvedBase {
    ResolvedBase(
      name: ref.name, revision: "refs/remotes/\(ref.name)", fetch: untrustedRemoteFetch(ref))
  }

  private func createWorktree(
    at path: String, base: CreateBase, newBranch: GitNewBranch?,
    completion: @escaping (DirectoryResolution, String) -> Void
  ) {
    guard let repo else {
      completion(.failed(localization.string(.worktreePaletteErrNotGitRepo)), name(of: base))
      return
    }
    let failed = { (failure: GitFailure, baseName: String) in
      completion(.failed(failure.text(self.localization)), baseName)
    }
    let add = { (base: ResolvedBase, fetchFailure: GitFailure?) in
      repo.addWorktree(
        path: path, base: base.revision, newBranch: newBranch, mainWorktree: self.worktreeBase
      ) { failure in
        if let failure {
          let missing = !self.remoteBranches.contains { $0.name == base.name }
          return failed(missing ? fetchFailure ?? failure : failure, base.name)
        }
        completion(.ready(path), base.name)
      }
    }
    guard newBranch != nil else { return add(resolved(base), nil) }
    remoteFetchLanding.notify(queue: .main) {
      let base = self.resolved(base)
      guard let fetch = base.fetch else { return add(base, nil) }
      repo.fetchRemoteBranch(remote: fetch.remote, branch: fetch.branch) { fetched in
        switch fetched {
        case .tracked: add(base, nil)
        case .failed(let failure): add(base, failure)
        case .untracked:
          let reason = self.localization.format(
            .worktreePaletteErrFetchExcludesBranch, fetch.remote, fetch.branch)
          completion(.failed(reason), base.name)
        }
      }
    }
  }

  private func untrustedRemoteFetch(_ ref: GitRemoteBranchRef) -> GitRemoteBranchRef? {
    ref.remote != WorktreeBranchSync.trustedRemote ? ref : nil
  }

  private func resolvedRemoteBranch(_ name: String) -> GitRemoteBranchRef? {
    if let listed = remoteBranches.first(where: { $0.name == name }) { return listed.ref }
    guard case .read(let remotes) = remoteListing else { return nil }
    return GitRemoteBranchRef.matching(name, in: remotes.keys)
  }

  var worktreeBase: String { mainWorktree ?? repo?.root ?? cwd }

  private func worktreeDir(forBranch name: String) -> String {
    WorktreePathTemplate.resolve(
      template: worktreeTemplate, repoPath: worktreeBase,
      slug: WorktreePathTemplate.slug(forBranch: name))
  }
}
