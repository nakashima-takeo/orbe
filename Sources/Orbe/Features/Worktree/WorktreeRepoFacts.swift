import Foundation

final class WorktreeRepoFacts {
  enum Change {
    case outsideRepository
    case git(classifying: Bool)
    case gitHubProbed
    case repositoryNamesResolved
  }

  enum Purpose {
    case palette
    case listingForDevice
    case startForDevice(WorktreeDeviceCreation)

    var isForDevice: Bool {
      if case .palette = self { return false }
      return true
    }
  }

  var onChange: (Change) -> Void = { _ in }

  let cwd: String
  let localization: LocalizationStore
  let worktreeTemplate: String
  let runner: GitRunner
  let gitHub: GitHubCLI
  let purpose: Purpose
  let remoteFetchLanding = DispatchGroup()
  private(set) var remoteFetchLanded = false

  private(set) var repo: GitRepo?
  private(set) var isOutsideRepository = false
  private(set) var hasLandedGit = false
  private(set) var mainWorktree: String?
  private(set) var defaultBranchName = "main"
  private(set) var worktrees: [GitWorktree] = []
  private(set) var localBranches: [GitBranch] = []
  private(set) var remoteBranches: [GitRemoteBranch] = []
  var remoteListing: RemoteListing?
  private(set) var pushDefaultRemote: String?
  var probedGitHubState: GitHubAvailability?
  var githubReady: Bool { probedGitHubState == .ready }
  private var askedRepositories: Set<GitHubRepoName> = []

  init(
    cwd: String, localization: LocalizationStore, worktreeTemplate: String,
    runner: GitRunner = .shared, gitHub: GitHubCLI = .shared, purpose: Purpose = .palette
  ) {
    self.cwd = cwd
    self.localization = localization
    self.worktreeTemplate = worktreeTemplate
    self.runner = runner
    self.gitHub = gitHub
    self.purpose = purpose
  }

  var gitEnvironment: [String: String] {
    purpose.isForDevice ? GitRunner.unattendedEnvironment : [:]
  }

  func load() {
    open {
      self.loadGit($0, classifying: false)
      self.loadGitHub($0)
      self.loadRemotePrune($0)
    }
  }

  func loadLocalGit() {
    open { self.loadGit($0, classifying: false) }
  }

  private func open(_ landed: @escaping (GitRepo) -> Void) {
    GitRepo.open(cwd: cwd, runner: runner) { [weak self] repo in
      guard let self else { return }
      guard let repo else {
        self.isOutsideRepository = true
        self.probedGitHubState = .notGitHub
        self.onChange(.outsideRepository)
        return
      }
      self.repo = repo
      landed(repo)
    }
  }

  private func loadRemotePrune(_ repo: GitRepo) {
    let landing = remoteFetchLanding
    landing.enter()
    repo.fetchPrune(environment: gitEnvironment) { [weak self] _ in
      guard let self else { return landing.leave() }
      self.loadGit(repo, classifying: true) { [weak self] in
        self?.remoteFetchLanded = true
        landing.leave()
      }
    }
  }

  func loadGit(_ repo: GitRepo, classifying: Bool, landed: (() -> Void)? = nil) {
    let group = DispatchGroup()
    group.enter()
    repo.worktrees(waitsForTurn: !purpose.isForDevice) {
      self.worktrees = $0
      self.mainWorktree = $0.first(where: \.isMain)?.path
      group.leave()
    }
    group.enter()
    repo.localBranches {
      self.localBranches = $0
      group.leave()
    }
    group.enter()
    repo.remoteBranches {
      self.remoteBranches = $0
      group.leave()
    }
    group.enter()
    repo.defaultBranch {
      self.defaultBranchName = $0
      group.leave()
    }
    group.enter()
    repo.remotes {
      self.remoteListing = $0.map(RemoteListing.read) ?? .unreadable
      group.leave()
    }
    group.enter()
    repo.pushDefaultRemote {
      self.pushDefaultRemote = $0
      group.leave()
    }
    group.notify(queue: .main) {
      landed?()
      self.hasLandedGit = true
      self.onChange(.git(classifying: classifying))
      self.resolveRemoteRepositories(repo)
    }
  }

  private func loadGitHub(_ repo: GitRepo) {
    repo.originIsGitHub { [weak self] isGitHub in
      guard let self else { return }
      gitHub.probe(cwd: repo.root, isGitHub: isGitHub) { [weak self] state in
        guard let self else { return }
        self.probedGitHubState = state
        if state == .ready { self.resolveRemoteRepositories(repo) }
        self.onChange(.gitHubProbed)
      }
    }
  }

  enum RemoteListing: Equatable {
    case read([String: String])
    case unreadable
  }

  var remoteLedger: GitHubRemoteLedger {
    Self.remoteLedger(remoteListing, answers: cachedRepositoryNames)
  }

  static func remoteLedger(
    _ listing: RemoteListing?, answers: [GitHubRepoName: GitHubRepositoryResolution]
  ) -> GitHubRemoteLedger {
    switch listing {
    case nil: .pending
    case .unreadable: GitHubRemoteLedger(remotes: nil, answers: answers)
    case .read(let remotes): GitHubRemoteLedger(remotes: remotes, answers: answers)
    }
  }

  var cachedRepositoryNames: [GitHubRepoName: GitHubRepositoryResolution] {
    repo.flatMap { GitHubCache.shared.entry(for: $0.commonDir)?.repositoryNames } ?? [:]
  }

  private func resolveRemoteRepositories(_ repo: GitRepo) {
    guard githubReady, case .read(let remotes) = remoteListing else { return }
    let cached = cachedRepositoryNames
    let pending = Set(remotes.values.compactMap(GitHubRepoName.init(remoteURL:)))
      .filter { name in
        if case .found = cached[name] { return false }
        return !askedRepositories.contains(name)
      }
    for name in pending {
      askedRepositories.insert(name)
      let previous = cached[name]
      gitHub.resolveRepository(cwd: repo.root, name: name) { [weak self] resolution in
        GitHubCache.shared.setRepositoryName(resolution, for: name, key: repo.commonDir)
        guard resolution != previous else { return }
        self?.onChange(.repositoryNamesResolved)
      }
    }
  }

  var currentWorktree: GitWorktree? {
    guard let root = repo?.root else { return nil }
    let key = GitWorktreeRoot.normalizedPath(root)
    return worktrees.first { GitWorktreeRoot.normalizedPath($0.path) == key }
  }
}
