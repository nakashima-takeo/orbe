import Foundation

enum GitWorktreeBranch: Equatable {
  case checkedOut(String)
  case inProgress(String)

  var name: String {
    switch self {
    case .checkedOut(let name), .inProgress(let name): name
    }
  }
}

struct GitWorktree: Equatable {
  let path: String
  let branchState: GitWorktreeBranch?
  let head: String
  let isMain: Bool
  var isPrunable = false
  var lockReason: String?

  var branch: String? { branchState?.name }

  static let initializingLockReason = "initializing"

  var isBeingCreated: Bool { lockReason == Self.initializingLockReason }

  var checkedOutBranch: String? {
    if case .checkedOut(let name) = branchState { name } else { nil }
  }

  func holdingBranchInProgress(_ name: String) -> Self {
    Self(
      path: path, branchState: .inProgress(name), head: head, isMain: isMain,
      isPrunable: isPrunable, lockReason: lockReason)
  }
}

extension GitWorktree {
  init(
    path: String, branch: String?, head: String, isMain: Bool, isPrunable: Bool = false,
    lockReason: String? = nil
  ) {
    self.init(
      path: path, branchState: branch.map(GitWorktreeBranch.checkedOut), head: head,
      isMain: isMain, isPrunable: isPrunable, lockReason: lockReason)
  }
}

struct GitNewBranch: Equatable {
  let name: String
  let tracksBase: Bool
}

enum GitUpstreamTrack: Equatable {
  case gone
  case counts(ahead: Int, behind: Int)
}

struct GitUpstream: Equatable {
  let short: String
  let ref: String
  let remote: String
  let remoteRef: String
  let track: GitUpstreamTrack?
}

struct GitBranch: Equatable {
  let name: String
  let relativeDate: String
  let upstream: GitUpstream?
  var pushRemote: String?
  var oid: String?
}

struct GitRemoteBranchRef: Hashable {
  let remote: String
  let branch: String

  var name: String { "\(remote)/\(branch)" }

  static func matching(_ name: String, in remotes: some Collection<String>) -> Self? {
    var best: Self?
    for remote in remotes where !remote.isEmpty {
      guard let branch = droppingPrefix("\(remote)/", from: name), !branch.isEmpty else {
        continue
      }
      if let current = best, current.remote.utf8.count >= remote.utf8.count { continue }
      best = Self(remote: remote, branch: branch)
    }
    return best
  }

  static func originBranch(_ name: String) -> Self? {
    guard let branch = droppingPrefix("origin/", from: name), !branch.isEmpty else { return nil }
    return Self(remote: "origin", branch: branch)
  }

  static func originLocalName(_ name: String) -> String {
    originBranch(name)?.branch ?? name
  }

  static func droppingPrefix(_ prefix: String, from value: String) -> String? {
    guard value.utf8.starts(with: prefix.utf8) else { return nil }
    return String(value.utf8.dropFirst(prefix.utf8.count))
  }
}

struct GitRemoteBranch: Equatable {
  let ref: GitRemoteBranchRef
  let relativeDate: String

  var name: String { ref.name }
  var remote: String { ref.remote }
  var branch: String { ref.branch }

  init(ref: GitRemoteBranchRef, relativeDate: String) {
    self.ref = ref
    self.relativeDate = relativeDate
  }

  init(remote: String, branch: String, relativeDate: String) {
    self.init(ref: GitRemoteBranchRef(remote: remote, branch: branch), relativeDate: relativeDate)
  }
}

struct GitHubRepoName: Hashable {
  let value: String

  init(nameWithOwner: String) {
    value = nameWithOwner.lowercased()
  }

  var owner: String { String(value.split(separator: "/", maxSplits: 1).first ?? "") }

  var name: String { String(value.split(separator: "/", maxSplits: 1).last ?? "") }

  func commitURL(_ oid: String) -> URL? {
    URL(string: "https://github.com/\(value)/commit/\(oid)")
  }

  init?(owner: String, name: String) {
    guard !owner.isEmpty, !name.isEmpty else { return nil }
    self.init(nameWithOwner: "\(owner)/\(name)")
  }

  init?(remoteURL url: String) {
    guard Self.isGitHub(remoteURL: url) else { return nil }
    let path: Substring
    if let scheme = url.range(of: "://") {
      let rest = url[scheme.upperBound...]
      path = rest.firstIndex(of: "/").map { rest[$0...] } ?? ""
    } else if let colon = url.firstIndex(of: ":") {
      path = url[url.index(after: colon)...]
    } else {
      path = url[...]
    }
    let parts = path.split(separator: "/")
    guard parts.count >= 2 else { return nil }
    var name = parts[parts.count - 1]
    if name.hasSuffix(".git") { name = name.dropLast(4) }
    guard !name.isEmpty else { return nil }
    self.init(nameWithOwner: "\(parts[parts.count - 2])/\(name)")
  }

  static func isGitHub(remoteURL url: String) -> Bool {
    guard let (host, isSSH) = host(of: url) else { return false }
    return host == "github.com" || host == "ssh.github.com"
      || (isSSH && (host.hasPrefix("github.com-") || host.hasSuffix(".github.com")))
  }

  private static func host(of url: String) -> (host: String, isSSH: Bool)? {
    let authority: Substring
    let isSSH: Bool
    if let scheme = url.range(of: "://") {
      let rest = url[scheme.upperBound...]
      authority = rest.prefix { $0 != "/" }
      isSSH = url[..<scheme.lowerBound].lowercased().contains("ssh")
    } else if let colon = url.firstIndex(of: ":"),
      !url[..<colon].contains("/")
    {
      authority = url[..<colon]
      isSSH = true
    } else {
      return nil
    }
    let hostAndPort = authority.split(separator: "@").last ?? ""
    let host = hostAndPort.prefix { $0 != ":" }
    return host.isEmpty ? nil : (host.lowercased(), isSSH)
  }
}

struct GitHubBranchRef: Hashable {
  let repo: GitHubRepoName
  let branch: String

  var pullRequestCreationURL: URL? {
    branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap {
      URL(string: "https://github.com/\(repo.value)/pull/new/\($0)")
    }
  }
}

enum GitHubRepositoryResolution: Equatable {
  case found(GitHubRepoName, parent: GitHubRepoName? = nil)
  case unverified
}

private struct PullRequestHeadRepository: Decodable {
  struct Owner: Decodable { let login: String? }
  struct Repository: Decodable { let name: String? }

  let headRepositoryOwner: Owner?
  let headRepository: Repository?

  var name: GitHubRepoName? {
    GitHubRepoName(
      owner: headRepositoryOwner?.login ?? "", name: headRepository?.name ?? "")
  }
}

struct GitHubPage<Node: Decodable>: Decodable {
  struct PageInfo: Decodable {
    let hasNextPage: Bool
    let endCursor: String?
  }

  let nodes: [Node]
  let pageInfo: PageInfo
}

struct GitHubBranchPRQuery: Hashable {
  enum FetchMode: Hashable {
    case openOnly
    case allWithOpenFallback
  }

  let head: GitHubBranchRef
  let repository: GitHubRepoName
  let mode: FetchMode
}

enum GitHubBranchPRFetch: Equatable {
  case loaded([GitHubBranchPR])
  case truncated
  case failed(GitHubFailure, confirmedOpenPR: Bool = false)
}

struct GitHubBranchPR: Equatable {
  let number: Int
  let headRefName: String
  let state: String
  let baseRefName: String
  let headRepository: GitHubRepoName?
  var url: String?
  var createdAt: String?

  var head: GitHubBranchRef? {
    headRepository.map { GitHubBranchRef(repo: $0, branch: headRefName) }
  }

  static func filter(_ pullRequests: [GitHubBranchPR], headedBy ref: GitHubBranchRef)
    -> [GitHubBranchPR]
  {
    pullRequests.filter { $0.head == ref }
  }
}

struct GitHubOpenItem: Equatable {
  struct PullRequest: Equatable {
    let isDraft: Bool
    let review: GitHubReviewDecision?
    let checks: GitHubCheckRollup?
    let headRefName: String
    let headRepository: GitHubRepoName?
    let baseRefName: String
    let additions: Int
    let deletions: Int

    var head: GitHubBranchRef? {
      headRepository.map { GitHubBranchRef(repo: $0, branch: headRefName) }
    }
  }

  let number: Int
  let title: String
  let updatedAt: Date
  let author: String?
  let bodyText: String
  let assignees: [String]
  let labels: [String]
  let pullRequest: PullRequest?

  var kind: GitHubItemKind { pullRequest == nil ? .issue : .pr }
}

extension GitHubOpenItem: Decodable {
  private enum CodingKeys: String, CodingKey {
    case typename = "__typename"
    case number, title, updatedAt, author, bodyText, assignees, labels, isDraft, reviewDecision,
      commits, headRefName, baseRefName, additions, deletions
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    number = try c.decode(Int.self, forKey: .number)
    title = try c.decode(String.self, forKey: .title)
    let updated = try c.decode(String.self, forKey: .updatedAt)
    guard let updatedAt = ISO8601DateFormatter().date(from: updated) else {
      throw DecodingError.dataCorruptedError(
        forKey: .updatedAt, in: c, debugDescription: "not an ISO 8601 date: \(updated)")
    }
    self.updatedAt = updatedAt
    author = try c.decodeIfPresent(OpenItemLogin.self, forKey: .author)?.login
    bodyText = try c.decodeIfPresent(String.self, forKey: .bodyText) ?? ""
    assignees =
      try c.decodeIfPresent(OpenItemLogins.self, forKey: .assignees)?.nodes?.compactMap {
        $0?.login
      } ?? []
    labels =
      try c.decodeIfPresent(OpenItemLabels.self, forKey: .labels)?.nodes?.compactMap {
        $0?.name
      } ?? []
    guard try c.decode(String.self, forKey: .typename) == "PullRequest" else {
      pullRequest = nil
      return
    }
    pullRequest = PullRequest(
      isDraft: try c.decodeIfPresent(Bool.self, forKey: .isDraft) ?? false,
      review: try c.decodeIfPresent(String.self, forKey: .reviewDecision).flatMap(
        GitHubReviewDecision.init(rawValue:)),
      checks: try c.decodeIfPresent(GitHubLastCommit.self, forKey: .commits)?.checks,
      headRefName: try c.decode(String.self, forKey: .headRefName),
      headRepository: try PullRequestHeadRepository(from: decoder).name,
      baseRefName: try c.decode(String.self, forKey: .baseRefName),
      additions: try c.decode(Int.self, forKey: .additions),
      deletions: try c.decode(Int.self, forKey: .deletions))
  }
}

private struct OpenItemLogin: Decodable { let login: String? }
private struct OpenItemLogins: Decodable { let nodes: [OpenItemLogin?]? }
private struct OpenItemLabel: Decodable { let name: String? }
private struct OpenItemLabels: Decodable { let nodes: [OpenItemLabel?]? }
