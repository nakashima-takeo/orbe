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
    let parents = Self.parents(cache.entry(for: repo.commonDir)?.repositoryNames ?? [:])
    var targets: [String: [GitHubRepoName]] = [:]
    for (branch, ref) in refs {
      targets[branch] = [ref.repo] + (parents[ref.repo].map { [$0] } ?? [])
    }
    let queries = refs.keys.sorted().flatMap { branch in
      (targets[branch] ?? []).map { GitHubBranchPRQuery(head: branch, repository: $0) }
    }
    var fetched: [GitHubBranchPRQuery: Result<[GitHubBranchPR], GitHubFailure>] = [:]
    var landed: [String: Result<[GitHubBranchPR], GitHubFailure>] = [:]
    gitHub.branchPullRequests(cwd: repo.root, queries: queries) { query, result in
      let branch = query.head
      guard let ref = refs[branch], let repositories = targets[branch] else { return }
      fetched[query] = result
      let results = repositories.compactMap {
        fetched[GitHubBranchPRQuery(head: branch, repository: $0)]
      }
      guard results.count == repositories.count else { return }
      let merged = Self.merge(results)
      landed[branch] = merged.map { GitHubBranchPR.filter($0, headedBy: ref) }
      if landed.count == refs.count { completion(landed) }
    }
  }

  private static func parents(_ answers: [GitHubRepoName: GitHubRepositoryResolution])
    -> [GitHubRepoName: GitHubRepoName]
  {
    var parents: [GitHubRepoName: GitHubRepoName] = [:]
    for case .found(let name, let parent?) in answers.values { parents[name] = parent }
    return parents
  }

  private static func merge(_ results: [Result<[GitHubBranchPR], GitHubFailure>])
    -> Result<[GitHubBranchPR], GitHubFailure>
  {
    var all: [[GitHubBranchPR]] = []
    for result in results {
      switch result {
      case .failure(let failure): return .failure(failure)
      case .success(let pullRequests): all.append(pullRequests)
      }
    }
    return .success(all.joined().sorted { ($0.createdAt ?? "") > ($1.createdAt ?? "") })
  }
}
