import Foundation

enum GitHubBranchPullRequestsUnavailable: Equatable {
  case ghMissing
  case ghUnauthed
  case notGitHub
  case unverified

  init?(_ availability: GitHubAvailability) {
    switch availability {
    case .ready: return nil
    case .ghMissing: self = .ghMissing
    case .ghUnauthed: self = .ghUnauthed
    case .notGitHub: self = .notGitHub
    }
  }
}

struct GitHubBranchPullRequests: Equatable {
  enum Branch: Equatable {
    case unavailable(GitHubBranchPullRequestsUnavailable)
    case gitHub(GitHubBranchRef, pullRequests: Result<[GitHubBranchPR], GitHubFailure>)
  }

  let ledger: GitHubRemoteLedger.Resolved?
  let branches: [String: Branch]
}

struct GitHubBranchPRBatch {
  let heads: [GitHubBranchRef]
  let repositoryNames: [GitHubRepoName: GitHubRepositoryResolution]
  let mode: GitHubBranchPRQuery.FetchMode

  func fetch(
    cwd: String, using gitHub: GitHubCLI,
    each: @escaping (GitHubBranchRef, [GitHubBranchPRFetch]) -> Void
  ) {
    var parents: [GitHubRepoName: GitHubRepoName] = [:]
    for case .found(let name, let parent?) in repositoryNames.values { parents[name] = parent }
    let queries = heads.flatMap { head in
      let repositories = [head.repo] + (parents[head.repo].map { [$0] } ?? [])
      return repositories.map { GitHubBranchPRQuery(head: head, repository: $0, mode: mode) }
    }
    let targets = Dictionary(grouping: queries, by: \.head)
    var fetched: [GitHubBranchPRQuery: GitHubBranchPRFetch] = [:]
    gitHub.branchPullRequests(cwd: cwd, queries: queries) { query, result in
      guard let targets = targets[query.head] else { return }
      fetched[query] = result
      let results = targets.compactMap { fetched[$0] }
      if results.count == targets.count { each(query.head, results) }
    }
  }
}

final class GitHubBranchPullRequestLookup {
  private let gitHub: GitHubCLI
  private let cache: GitHubCache

  init(gitHub: GitHubCLI = .shared, cache: GitHubCache = .shared) {
    self.gitHub = gitHub
    self.cache = cache
  }

  func lookup(
    _ repo: GitRepo, branches: Set<String>,
    completion: @escaping (GitHubBranchPullRequests) -> Void
  ) {
    var localBranches: [GitBranch] = []
    var isGitHub = false
    var remotes: [String: String]?
    let facts = DispatchGroup()
    facts.enter()
    repo.localBranches {
      localBranches = $0
      facts.leave()
    }
    facts.enter()
    repo.originIsGitHub {
      isGitHub = $0
      facts.leave()
    }
    facts.enter()
    repo.remotes {
      remotes = $0
      facts.leave()
    }
    facts.notify(queue: .main) {
      self.gitHub.probe(cwd: repo.root, isGitHub: isGitHub) { availability in
        if let reason = GitHubBranchPullRequestsUnavailable(availability) {
          let unavailable = GitHubBranchPullRequests.Branch.unavailable(reason)
          return completion(
            GitHubBranchPullRequests(
              ledger: nil,
              branches: Dictionary(uniqueKeysWithValues: branches.map { ($0, unavailable) })))
        }
        self.ledger(repo, remotes: remotes) { resolved in
          let identities = GitHubBranchIdentities(
            resolved: resolved, localBranches: localBranches)
          var answers: [String: GitHubBranchPullRequests.Branch] = [:]
          var refs: [String: GitHubBranchRef] = [:]
          for branch in branches {
            switch identities.local(branch) {
            case .ref(let ref): refs[branch] = ref
            case .notGitHub: answers[branch] = .unavailable(.notGitHub)
            case .unverified: answers[branch] = .unavailable(.unverified)
            }
          }
          self.pullRequests(repo, refs: refs) { fetched in
            for (branch, result) in fetched {
              guard let ref = refs[branch] else { continue }
              answers[branch] = .gitHub(ref, pullRequests: result)
            }
            completion(
              GitHubBranchPullRequests(ledger: resolved, branches: answers))
          }
        }
      }
    }
  }

  private func ledger(
    _ repo: GitRepo, remotes: [String: String]?,
    completion: @escaping (GitHubRemoteLedger.Resolved) -> Void
  ) {
    let names = Set((remotes ?? [:]).values.compactMap(GitHubRepoName.init(remoteURL:)))
    let asked = DispatchGroup()
    for name in names {
      if case .found = cache.entry(for: repo.commonDir)?.repositoryNames[name] { continue }
      asked.enter()
      gitHub.resolveRepository(cwd: repo.root, name: name) { resolution in
        self.cache.setRepositoryName(resolution, for: name, key: repo.commonDir)
        asked.leave()
      }
    }
    asked.notify(queue: .main) {
      let answers = self.cache.entry(for: repo.commonDir)?.repositoryNames ?? [:]
      guard case .settled(let resolved) = GitHubRemoteLedger(remotes: remotes, answers: answers)
      else { return completion(GitHubRemoteLedger.Resolved(repositories: nil)) }
      completion(resolved)
    }
  }

  private func pullRequests(
    _ repo: GitRepo, refs: [String: GitHubBranchRef],
    completion: @escaping ([String: Result<[GitHubBranchPR], GitHubFailure>]) -> Void
  ) {
    guard !refs.isEmpty else { return completion([:]) }
    let batch = GitHubBranchPRBatch(
      heads: refs.values.sorted { $0.branch < $1.branch },
      repositoryNames: cache.entry(for: repo.commonDir)?.repositoryNames ?? [:], mode: .openOnly)
    var landed: [String: Result<[GitHubBranchPR], GitHubFailure>] = [:]
    batch.fetch(cwd: repo.root, using: gitHub) { head, results in
      landed[head.branch] = Self.merge(results)
      if landed.count == refs.count { completion(landed) }
    }
  }

  private static func merge(_ results: [GitHubBranchPRFetch])
    -> Result<[GitHubBranchPR], GitHubFailure>
  {
    var all: [[GitHubBranchPR]] = []
    for result in results {
      switch result {
      case .failed(let failure, _): return .failure(failure)
      case .truncated: return .failure(.reason(""))
      case .loaded(let pullRequests): all.append(pullRequests)
      }
    }
    return .success(all.joined().sorted { ($0.createdAt ?? "") > ($1.createdAt ?? "") })
  }
}
