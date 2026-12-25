import Foundation

enum GitHubRemoteRepository: Equatable {
  case github(GitHubRepoName)
  case notGitHub
  case unverified
}

enum GitHubBranchIdentity: Equatable {
  case ref(GitHubBranchRef)
  case notGitHub
  case unverified
}

enum GitHubRemoteLedger: Equatable {
  case pending
  case settled(Resolved)

  struct Resolved: Equatable {
    static let defaultRemote = "origin"

    let repositories: [String: GitHubRemoteRepository]?

    func repository(forPushRemote name: String?) -> GitHubRemoteRepository {
      guard let repositories else { return .unverified }
      guard let name, name != "." else { return repositories[Self.defaultRemote] ?? .notGitHub }
      return repositories[name] ?? .unverified
    }

    static func identity(_ repository: GitHubRemoteRepository, branch: String)
      -> GitHubBranchIdentity
    {
      switch repository {
      case .github(let repo): return .ref(GitHubBranchRef(repo: repo, branch: branch))
      case .notGitHub: return .notGitHub
      case .unverified: return .unverified
      }
    }
  }

  init(remotes: [String: String]?, answers: [GitHubRepoName: GitHubRepositoryResolution]) {
    guard let remotes else {
      self = .settled(Resolved(repositories: nil))
      return
    }
    var repositories: [String: GitHubRemoteRepository] = [:]
    for (remote, url) in remotes {
      if let read = GitHubRepoName(remoteURL: url) {
        switch answers[read] {
        case .found(let name, _): repositories[remote] = .github(name)
        case .unverified: repositories[remote] = .unverified
        case nil:
          self = .pending
          return
        }
      } else if GitHubRepoName.isGitHub(remoteURL: url) {
        repositories[remote] = .unverified
      } else {
        repositories[remote] = .notGitHub
      }
    }
    self = .settled(Resolved(repositories: repositories))
  }
}

struct GitHubBranchIdentities {
  private let resolved: GitHubRemoteLedger.Resolved
  private let localBranches: [String: GitBranch]

  init(resolved: GitHubRemoteLedger.Resolved, localBranches: [GitBranch]) {
    self.resolved = resolved
    self.localBranches = Dictionary(
      localBranches.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
  }

  func local(_ name: String) -> GitHubBranchIdentity {
    GitHubRemoteLedger.Resolved.identity(
      resolved.repository(forPushRemote: localBranches[name]?.pushRemote), branch: name)
  }

  func remote(_ name: String) -> GitHubBranchIdentity {
    guard let slash = name.firstIndex(of: "/"), let repositories = resolved.repositories else {
      return .unverified
    }
    return GitHubRemoteLedger.Resolved.identity(
      repositories[String(name[..<slash])] ?? .unverified,
      branch: GitBranch.localName(fromRemote: name))
  }
}
