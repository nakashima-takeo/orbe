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

  func prepareLatestDirectory(
    for destination: WorktreeDestination, completion: @escaping (DirectoryResolution) -> Void
  ) {
    prepareDirectory(for: destination) { outcome in
      switch outcome {
      case .resolved(let resolution): completion(resolution)
      case .created(let path, _): completion(.ready(path))
      case .staleBranch(let sync, _):
        self.refreshAndCreate(
          sync, creating: {},
          completion: { result in
            switch result {
            case .success(let resolution): completion(resolution)
            case .failure: self.createLocalBranchWorktree(name: sync.name, completion: completion)
            }
          })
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
      guard let landed, let sync = WorktreeBranchSync(landed), sync.isFastForwardable,
        let repo = self.repo
      else { return create() }
      repo.checkWorktreeDestination(at: self.worktreeDir(forBranch: name)) { result in
        if case .failure(let failure) = result {
          return completion(.resolved(.failed(failure.text(self.localization))))
        }
        completion(.staleBranch(sync, relativeDate: landed.relativeDate))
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
    func refreshed(_ outcome: GitWorktreeRefresh) {
      switch outcome {
      case .blocked(let failure):
        completion(.success(.failed(failure.text(localization))))
      case .failed(let failure):
        completion(.failure(failure))
      case .advanced:
        loadGit(repo, classifying: false) {
          creating()
          self.createLocalBranchWorktree(name: sync.name) { completion(.success($0)) }
        }
      }
    }
    let handle =
      if case .startForDevice(let creation) = purpose {
        creation.handle
      } else {
        GitRunner.Handle()
      }
    repo.checkWorktreeDestination(at: worktreeDir(forBranch: sync.name)) { result in
      switch result {
      case .failure(let failure): refreshed(.blocked(failure))
      case .success(let path):
        repo.fastForwardBranch(
          name: sync.name, upstream: sync.upstream, worktreePath: path,
          environment: self.gitEnvironment, handle: handle, completion: refreshed)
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
    var remote: GitRemoteBranchRef?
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
      name: ref.name, revision: "refs/remotes/\(ref.name)", remote: ref,
      fetch: untrustedRemoteFetch(ref))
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
      let missing = fetchFailure != nil && !self.remoteBranches.contains { $0.name == base.name }
      let baseFailure = missing ? fetchFailure : nil
      if case .startForDevice(let creation) = self.purpose {
        let addition = Addition(
          path: path, base: base, newBranch: newBranch, baseFailure: baseFailure)
        return self.addMarkedWorktree(addition, by: creation, in: repo) {
          completion($0, base.name)
        }
      }
      repo.addWorktree(
        path: path, base: base.revision, newBranch: newBranch, mainWorktree: self.worktreeBase,
        baseFailure: baseFailure
      ) { failure in
        if let failure { return failed(failure, base.name) }
        completion(.ready(path), base.name)
      }
    }
    guard newBranch != nil else { return add(resolved(base), nil) }
    remoteFetchLanding.notify(queue: .main) {
      let base = self.resolved(base)
      guard let fetch = base.fetch else { return add(base, nil) }
      repo.checkWorktreeDestination(at: path) { result in
        if case .failure(let failure) = result { return failed(failure, base.name) }
        repo.fetchRemoteBranch(
          remote: fetch.remote, branch: fetch.branch, environment: self.gitEnvironment
        ) { fetched in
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
  }

  private struct Addition {
    let path: String
    let base: ResolvedBase
    let newBranch: GitNewBranch?
    let baseFailure: GitFailure?
  }

  private func addMarkedWorktree(
    _ addition: Addition, by creation: WorktreeDeviceCreation, in repo: GitRepo,
    completion: @escaping (DirectoryResolution) -> Void
  ) {
    let (path, base) = (addition.path, addition.base)
    let add = { (branch: String, source: GitMarkedWorktree.BranchSource) in
      creation.add(
        GitMarkedWorktree(
          path: path, branch: branch, source: source, mainWorktree: self.worktreeBase,
          mark: creation.mark, environment: self.gitEnvironment,
          keepsWorktreeWhenHookTimesOut: true,
          isInUse: { [hasTab = creation.hasTab] in hasTab(path) }),
        to: repo, localization: self.localization
      ) { completion($0.map(DirectoryResolution.failed) ?? .ready(path)) }
    }
    guard let newBranch = addition.newBranch else { return add(base.revision, .existing) }
    repo.commit(of: base.revision, handle: creation.handle) { commit in
      guard let commit else {
        let reason =
          addition.baseFailure?.text(self.localization)
          ?? WorktreeBranchUnavailable.notFound(base.name).text(self.localization, short: false)
        return completion(.failed(reason))
      }
      add(newBranch.name, .new(commit: commit, upstream: newBranch.tracksBase ? base.remote : nil))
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
