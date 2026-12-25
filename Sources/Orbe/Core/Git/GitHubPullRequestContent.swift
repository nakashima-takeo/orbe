import CryptoKit
import Foundation

struct GitHubPullRequestContent: Equatable {
  enum Change: String, Equatable {
    case added = "ADDED"
    case modified = "MODIFIED"
    case deleted = "DELETED"
    case renamed = "RENAMED"
    case copied = "COPIED"
    case typeChanged = "CHANGED"
  }

  struct Commit: Equatable {
    let oid: String
    let headline: String
    var author: String?
    var authoredAt: Date?
    var isMerge = false
  }

  struct File: Equatable {
    let path: String
    let change: Change
    let isViewed: Bool
    var additions = 0
    var deletions = 0
  }

  let nodeID: String
  let number: Int
  let title: String
  let url: String
  let isDraft: Bool
  let state: GitHubPullRequestState
  let body: String
  let author: String?
  let baseRefName: String
  let headRefName: String
  let baseCommit: String
  let headCommit: String
  let commitCount: Int
  var commits: [Commit]
  var files: [File]
  var additions = 0
  var deletions = 0

  func fileURL(_ path: String) -> URL? {
    let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    return URL(string: "\(url)/files#diff-\(digest)")
  }
}

enum GitHubPullRequestQuery {
  static let pageSize = 100

  enum Connection: String {
    case commits, files
  }

  private static let commitsFields =
    "nodes{commit{oid messageHeadline authoredDate author{name user{login}} parents{totalCount}}} "
    + "pageInfo{hasNextPage endCursor}"
  private static let filesFields =
    "nodes{path changeType viewerViewedState additions deletions} "
    + "pageInfo{hasNextPage endCursor}"

  static func firstPageArguments(_ id: GitHubItemID) -> [String] {
    arguments(
      id,
      fields: "id number title url isDraft state body author{login} baseRefName headRefName "
        + "baseRefOid headRefOid additions deletions commits(first:\(pageSize)){totalCount \(commitsFields)} "
        + "files(first:\(pageSize)){\(filesFields)}", after: nil)
  }

  static func nextPageArguments(_ id: GitHubItemID, connection: Connection, after: String)
    -> [String]
  {
    let fields =
      switch connection {
      case .commits: commitsFields
      case .files: filesFields
      }
    return arguments(
      id,
      fields: "baseRefOid headRefOid \(connection.rawValue)(first:\(pageSize),after:$after)"
        + "{\(fields)}", after: after)
  }

  private static func arguments(_ id: GitHubItemID, fields: String, after: String?) -> [String] {
    let declarations =
      "$owner:String!,$name:String!,$number:Int!" + (after == nil ? "" : ",$after:String!")
    var args = [
      "api", "graphql", "--hostname", "github.com", "-f",
      "query=query(\(declarations)){repository(owner:$owner,name:$name){"
        + "pullRequest(number:$number){\(fields)}}}",
      "-f", "owner=\(id.repo.owner)", "-f", "name=\(id.repo.name)", "-F", "number=\(id.number)",
    ]
    if let after { args += ["-f", "after=\(after)"] }
    return args
  }

  struct FirstPage: Decodable {
    let content: GitHubPullRequestContent
    let commits: GitHubPage<GitHubPullRequestContent.Commit>.PageInfo
    let files: GitHubPage<GitHubPullRequestContent.File>.PageInfo

    init(from decoder: Decoder) throws {
      let node = try PullRequestNode<FirstNode>.read(decoder)
      guard let state = GitHubPullRequestState(rawValue: node.state) else {
        throw DecodingError.dataCorrupted(
          .init(codingPath: decoder.codingPath, debugDescription: "unknown state \(node.state)"))
      }
      content = GitHubPullRequestContent(
        nodeID: node.id, number: node.number, title: node.title, url: node.url,
        isDraft: node.isDraft, state: state, body: node.body, author: node.author?.login,
        baseRefName: node.baseRefName, headRefName: node.headRefName,
        baseCommit: node.baseRefOid, headCommit: node.headRefOid,
        commitCount: node.commits.totalCount, commits: node.commits.nodes, files: node.files.nodes,
        additions: node.additions, deletions: node.deletions)
      commits = node.commits.pageInfo
      files = node.files.pageInfo
    }
  }

  struct NextPage: Decodable {
    let baseCommit: String
    let headCommit: String
    let commits: GitHubPage<GitHubPullRequestContent.Commit>?
    let files: GitHubPage<GitHubPullRequestContent.File>?

    init(from decoder: Decoder) throws {
      let node = try PullRequestNode<NextNode>.read(decoder)
      baseCommit = node.baseRefOid
      headCommit = node.headRefOid
      commits = node.commits
      files = node.files
    }
  }
}

private struct PullRequestNode<Node: Decodable>: Decodable {
  struct Payload: Decodable { let repository: Repository }
  struct Repository: Decodable { let pullRequest: Node }
  let data: Payload

  static func read(_ decoder: Decoder) throws -> Node {
    try PullRequestNode(from: decoder).data.repository.pullRequest
  }
}

private struct FirstNode: Decodable {
  struct Author: Decodable { let login: String? }
  let id: String
  let number: Int
  let title: String
  let url: String
  let isDraft: Bool
  let state: String
  let body: String
  let author: Author?
  let baseRefName: String
  let headRefName: String
  let baseRefOid: String
  let headRefOid: String
  let additions: Int
  let deletions: Int
  let commits: CountedCommits
  let files: GitHubPage<GitHubPullRequestContent.File>
}

private struct CountedCommits: Decodable {
  let totalCount: Int
  let nodes: [GitHubPullRequestContent.Commit]
  let pageInfo: GitHubPage<GitHubPullRequestContent.Commit>.PageInfo
}

private struct NextNode: Decodable {
  let baseRefOid: String
  let headRefOid: String
  let commits: GitHubPage<GitHubPullRequestContent.Commit>?
  let files: GitHubPage<GitHubPullRequestContent.File>?
}

private struct CommitAuthor: Decodable {
  struct User: Decodable { let login: String }
  let name: String?
  let user: User?
}

private struct CommitParents: Decodable {
  let totalCount: Int
}

extension GitHubPullRequestContent.Commit: Decodable {
  private enum CodingKeys: String, CodingKey {
    case commit, oid, messageHeadline, authoredDate, author, parents
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self).nestedContainer(
      keyedBy: CodingKeys.self, forKey: .commit)
    let author = try c.decodeIfPresent(CommitAuthor.self, forKey: .author)
    let parents = try c.decodeIfPresent(CommitParents.self, forKey: .parents)
    self.init(
      oid: try c.decode(String.self, forKey: .oid),
      headline: try c.decode(String.self, forKey: .messageHeadline),
      author: author?.user?.login ?? author?.name.flatMap { $0.isEmpty ? nil : $0 },
      authoredAt: try c.decodeIfPresent(String.self, forKey: .authoredDate).flatMap {
        try? Date($0, strategy: .iso8601)
      },
      isMerge: (parents?.totalCount ?? 0) >= 2)
  }
}

extension GitHubPullRequestContent.File: Decodable {
  private enum CodingKeys: String, CodingKey {
    case path, changeType, viewerViewedState, additions, deletions
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      path: try c.decode(String.self, forKey: .path),
      change: GitHubPullRequestContent.Change(
        rawValue: try c.decode(String.self, forKey: .changeType)) ?? .modified,
      isViewed: try c.decodeIfPresent(String.self, forKey: .viewerViewedState) == "VIEWED",
      additions: try c.decode(Int.self, forKey: .additions),
      deletions: try c.decode(Int.self, forKey: .deletions))
  }
}
