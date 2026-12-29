import Foundation

enum GitHubDiffSide: String, Equatable {
  case old = "LEFT"
  case new = "RIGHT"
}

struct GitHubLine: Hashable {
  let side: GitHubDiffSide
  let line: Int
}

struct GitHubLineRange: Hashable {
  let start: GitHubLine?
  let end: GitHubLine

  init(start: GitHubLine?, end: GitHubLine) {
    self.start = start == end ? nil : start
    self.end = end
  }
}

enum GitHubReviewEvent: String, Equatable {
  case approve = "APPROVE"
  case comment = "COMMENT"
  case requestChanges = "REQUEST_CHANGES"
}

struct GitHubPullRequestReview: Equatable {
  struct Comment: Equatable {
    let id: String
    let url: String
    let author: String?
    let body: String
    let createdAt: Date
    let isPending: Bool
    let canEdit: Bool
    let canDelete: Bool

    init(
      id: String, url: String, author: String?, body: String, createdAt: Date, isPending: Bool,
      canEdit: Bool = false, canDelete: Bool = false
    ) {
      self.id = id
      self.url = url
      self.author = author
      self.body = body
      self.createdAt = createdAt
      self.isPending = isPending
      self.canEdit = canEdit
      self.canDelete = canDelete
    }
  }

  struct Thread: Equatable {
    let id: String
    let path: String
    let lines: GitHubLineRange?
    let isResolved: Bool
    let canReply: Bool
    let canResolve: Bool
    let canUnresolve: Bool
    let comments: [Comment]

    var side: GitHubDiffSide { lines?.end.side ?? .new }
  }

  struct PendingReview: Equatable {
    let id: String
    let commentCount: Int
  }

  let viewerIsAuthor: Bool
  let headCommit: String
  let pendingReview: PendingReview?
  var threads: [Thread]
}

enum GitHubReviewQuery {
  static let pageSize = 100

  private static let threadsFields =
    "nodes{id isResolved isOutdated path line diffSide startLine startDiffSide subjectType "
    + "viewerCanResolve viewerCanUnresolve "
    + "viewerCanReply comments(first:\(pageSize)){nodes{id url author{login} body createdAt state "
    + "viewerDidAuthor viewerCanUpdate viewerCanDelete}}} "
    + "pageInfo{hasNextPage endCursor}"

  static func firstPageArguments(_ id: GitHubItemID) -> [String] {
    arguments(
      id,
      fields: "headRefOid viewerDidAuthor "
        + "reviews(states:[PENDING],first:1){nodes{id comments{totalCount}}} "
        + "reviewThreads(first:\(pageSize)){\(threadsFields)}", after: nil)
  }

  static func nextPageArguments(_ id: GitHubItemID, after: String) -> [String] {
    arguments(
      id, fields: "headRefOid reviewThreads(first:\(pageSize),after:$after){\(threadsFields)}",
      after: after)
  }

  private static func arguments(
    _ id: GitHubItemID, fields: String, after: String?
  ) -> [String] {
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

  static func replyTargetArguments(thread: String) -> [String] {
    [
      "api", "graphql", "--hostname", "github.com", "-f",
      "query=query($thread:ID!){node(id:$thread){...on PullRequestReviewThread{"
        + "comments(first:1){nodes{fullDatabaseId}} "
        + "pullRequest{number reviews(states:[PENDING],first:1){nodes{id}}} "
        + "repository{nameWithOwner}}}}",
      "-f", "thread=\(thread)",
    ]
  }

  struct ReplyTarget: Decodable {
    let repository: String
    let number: Int
    let comment: String
    let pendingReview: String?

    init(from decoder: Decoder) throws {
      let node = try ReviewResponse<ReplyTargetPayload>(from: decoder).data.node
      guard let comment = node.comments.nodes.first?.fullDatabaseId else {
        throw DecodingError.valueNotFound(
          String.self, .init(codingPath: [], debugDescription: "スレッドにコメントが無い"))
      }
      repository = node.repository.nameWithOwner
      number = node.pullRequest.number
      self.comment = comment
      pendingReview = node.pullRequest.reviews.nodes.first?.id
    }
  }

  struct FirstPage: Decodable {
    let review: GitHubPullRequestReview
    let threads: GitHubPage<GitHubPullRequestReview.Thread>.PageInfo

    init(from decoder: Decoder) throws {
      let payload = try ReviewResponse<FirstPayload>(from: decoder).data
      let node = payload.repository.pullRequest
      review = GitHubPullRequestReview(
        viewerIsAuthor: node.viewerDidAuthor, headCommit: node.headRefOid,
        pendingReview: node.reviews.nodes.first.map {
          .init(id: $0.id, commentCount: $0.comments.totalCount)
        }, threads: node.reviewThreads.nodes)
      threads = node.reviewThreads.pageInfo
    }
  }

  struct NextPage: Decodable {
    let headCommit: String
    let threads: GitHubPage<GitHubPullRequestReview.Thread>

    init(from decoder: Decoder) throws {
      let node = try ReviewResponse<NextPayload>(from: decoder).data.repository.pullRequest
      headCommit = node.headRefOid
      threads = node.reviewThreads
    }
  }
}

private struct ReviewResponse<Payload: Decodable>: Decodable { let data: Payload }

private struct RepositoryNode<Node: Decodable>: Decodable { let pullRequest: Node }

private struct FirstPayload: Decodable { let repository: RepositoryNode<FirstNode> }

private struct NextPayload: Decodable { let repository: RepositoryNode<NextNode> }

private struct TotalCount: Decodable { let totalCount: Int }

private struct PendingNode: Decodable {
  let id: String
  let comments: TotalCount
}

private struct FirstNode: Decodable {
  struct Reviews: Decodable { let nodes: [PendingNode] }
  let headRefOid: String
  let viewerDidAuthor: Bool
  let reviews: Reviews
  let reviewThreads: GitHubPage<GitHubPullRequestReview.Thread>
}

private struct ReplyTargetPayload: Decodable { let node: ReplyTargetThread }

private struct ReplyTargetThread: Decodable {
  struct Comments: Decodable { let nodes: [DatabaseComment] }
  struct PullRequest: Decodable {
    let number: Int
    let reviews: PendingReviews
  }
  struct Repository: Decodable { let nameWithOwner: String }
  let comments: Comments
  let pullRequest: PullRequest
  let repository: Repository
}

private struct DatabaseComment: Decodable { let fullDatabaseId: String }

private struct PendingReviews: Decodable {
  struct Review: Decodable { let id: String }
  let nodes: [Review]
}

private struct NextNode: Decodable {
  let headRefOid: String
  let reviewThreads: GitHubPage<GitHubPullRequestReview.Thread>
}

extension GitHubPullRequestReview.Thread: Decodable {
  private enum CodingKeys: String, CodingKey {
    case id, isResolved, isOutdated, path, line, diffSide, startLine, startDiffSide, subjectType
    case viewerCanResolve, viewerCanUnresolve
    case viewerCanReply, comments
  }

  private struct Comments: Decodable { let nodes: [GitHubPullRequestReview.Comment] }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let side = { (key: CodingKeys) in
      GitHubDiffSide(rawValue: try c.decodeIfPresent(String.self, forKey: key) ?? "")
    }
    let isLine =
      try c.decodeIfPresent(String.self, forKey: .subjectType) != "FILE"
      && !(c.decodeIfPresent(Bool.self, forKey: .isOutdated) ?? false)
    var lines: GitHubLineRange?
    if isLine, let endSide = try side(.diffSide),
      let end = try c.decodeIfPresent(Int.self, forKey: .line)
    {
      let start = try c.decodeIfPresent(Int.self, forKey: .startLine)
      let startSide = try side(.startDiffSide)
      lines = GitHubLineRange(
        start: start.flatMap { line in startSide.map { GitHubLine(side: $0, line: line) } },
        end: GitHubLine(side: endSide, line: end))
    }
    self.init(
      id: try c.decode(String.self, forKey: .id), path: try c.decode(String.self, forKey: .path),
      lines: lines,
      isResolved: try c.decode(Bool.self, forKey: .isResolved),
      canReply: try c.decode(Bool.self, forKey: .viewerCanReply),
      canResolve: try c.decode(Bool.self, forKey: .viewerCanResolve),
      canUnresolve: try c.decode(Bool.self, forKey: .viewerCanUnresolve),
      comments: try c.decode(Comments.self, forKey: .comments).nodes)
  }
}

extension GitHubPullRequestReview.Comment: Decodable {
  private enum CodingKeys: String, CodingKey {
    case id, url, author, body, createdAt, state, viewerDidAuthor, viewerCanUpdate, viewerCanDelete
  }

  private struct Author: Decodable { let login: String? }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let isOwn = try c.decode(Bool.self, forKey: .viewerDidAuthor)
    self.init(
      id: try c.decode(String.self, forKey: .id),
      url: try c.decode(String.self, forKey: .url),
      author: try c.decodeIfPresent(Author.self, forKey: .author)?.login,
      body: try c.decode(String.self, forKey: .body),
      createdAt: try Date(c.decode(String.self, forKey: .createdAt), strategy: .iso8601),
      isPending: try c.decode(String.self, forKey: .state) == "PENDING",
      canEdit: try isOwn && c.decode(Bool.self, forKey: .viewerCanUpdate),
      canDelete: try isOwn && c.decode(Bool.self, forKey: .viewerCanDelete))
  }
}
