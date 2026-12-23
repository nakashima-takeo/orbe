import Foundation

/// diff のどちらの側か（GitHub の `DiffSide`）。
enum GitHubDiffSide: String, Equatable {
  /// 古い側（マージベースの版）。
  case old = "LEFT"
  /// 新しい側（PR の先頭のコミットの版）。
  case new = "RIGHT"
}

/// GitHub の diff の 1 行——側と、その側の版の行（1 始まり）。
struct GitHubLine: Hashable {
  let side: GitHubDiffSide
  let line: Int
}

/// GitHub の diff の行の範囲（スレッドが付いた行）——終わりの行と、始まりの行（1 行なら nil。GitHub の `line`・`side` が
/// 終わり、`startLine`・`startSide` が始まり）。作る口は 1 つで、始まりと終わりが同じ行なら始まりを持たない。
struct GitHubLineRange: Hashable {
  let start: GitHubLine?
  let end: GitHubLine

  init(start: GitHubLine?, end: GitHubLine) {
    self.start = start == end ? nil : start
    self.end = end
  }
}

/// レビューの種類（GitHub の `PullRequestReviewEvent`）。
enum GitHubReviewEvent: String, Equatable {
  case approve = "APPROVE"
  case comment = "COMMENT"
  case requestChanges = "REQUEST_CHANGES"
}

/// PR のレビューのやりとり（GitHub 上の一時点のもの）——行に付いたスレッド、自分の未送信のレビュー。
struct GitHubPullRequestReview: Equatable {
  struct Comment: Equatable {
    let id: String
    /// GitHub のページの、このコメントの位置の URL。
    let url: String
    /// 書いた人の login。消えたアカウントなら nil。
    let author: String?
    /// 本文（書かれた Markdown のまま）。
    let body: String
    let createdAt: Date
    /// 未送信のレビューのコメント（レビューを送信するまで他の人に見えない）。
    let isPending: Bool
    /// 自分が書いたコメントで、GitHub が本文の更新・削除を許す（人のコメントは、GitHub が許しても偽）。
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
    /// 付いた行の範囲。今の diff に置けない（古い版に付いた・ファイル単位）なら nil。
    let lines: GitHubLineRange?
    let isResolved: Bool
    let canReply: Bool
    let canResolve: Bool
    let canUnresolve: Bool
    /// 古い順に 100 件まで。
    let comments: [Comment]

    /// 付いた行の範囲の、終わりの行の側（行を持たなければ新しい側）。
    var side: GitHubDiffSide { lines?.end.side ?? .new }
  }

  struct PendingReview: Equatable {
    let id: String
    let commentCount: Int
  }

  /// 自分が PR の作者か。
  let viewerIsAuthor: Bool
  /// 読んだ時点の PR の先頭のコミット。
  let headCommit: String
  /// 自分の未送信のレビュー。無ければ nil。
  let pendingReview: PendingReview?
  var threads: [Thread]
}

/// レビューのやりとりの問い合わせの引数と、レスポンスの読み方。スレッドは `pageSize` 件ずつのページで読み、1 ページを 1 回の gh
/// 呼び出しにする。どのページでも PR の先頭のコミットを読み、読み手が 1 ページ目と比べられるようにする。
enum GitHubReviewQuery {
  /// 1 ページのスレッドの件数と、1 スレッドのコメントの件数（GitHub GraphQL の上限）。
  static let pageSize = 100

  private static let threadsFields =
    "nodes{id isResolved isOutdated path line diffSide startLine startDiffSide subjectType "
    + "viewerCanResolve viewerCanUnresolve "
    + "viewerCanReply comments(first:\(pageSize)){nodes{id url author{login} body createdAt state "
    + "viewerDidAuthor viewerCanUpdate viewerCanDelete}}} "
    + "pageInfo{hasNextPage endCursor}"

  /// 1 ページ目。PR の先頭のコミット・自分が作者か・未送信のレビューと、スレッドの先頭のページ。GitHub は未送信の
  /// レビューを書いた本人にしか返さないので、載るのは自分のもの（多くて 1 つ）だけとして、作者で絞らずに読む。
  static func firstPageArguments(_ id: GitHubItemID) -> [String] {
    arguments(
      id,
      fields: "headRefOid viewerDidAuthor "
        + "reviews(states:[PENDING],first:1){nodes{id comments{totalCount}}} "
        + "reviewThreads(first:\(pageSize)){\(threadsFields)}", after: nil)
  }

  /// スレッドの続きの 1 ページ。`after` は前のページの `endCursor`。
  static func nextPageArguments(_ id: GitHubItemID, after: String) -> [String] {
    arguments(
      id, fields: "headRefOid reviewThreads(first:\(pageSize),after:$after){\(threadsFields)}",
      after: after)
  }

  /// owner・name・カーソルは `-f`（文字列のまま）、番号は `-F`（整数）で渡す（`GitHubPullRequestQuery` と同じ）。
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

  /// すぐ公開する返信の宛先の問い合わせ。スレッドの最初のコメント（いま残っている最も古いもの）・PR の番号・自分の未送信の
  /// レビュー・リポジトリの正式名を読む。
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

  /// すぐ公開する返信の宛先と、書く直前の自分の未送信のレビュー。スレッドが無い・コメントが無いレスポンスは読めない。
  struct ReplyTarget: Decodable {
    /// リポジトリの正式名（`owner/name`）。
    let repository: String
    let number: Int
    /// スレッドの最初のコメントの数値の ID。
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

  /// 1 ページ目のレスポンス。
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

  /// 続きの 1 ページのレスポンス。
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

/// レスポンスの `data`。
private struct ReviewResponse<Payload: Decodable>: Decodable { let data: Payload }

private struct RepositoryNode<Node: Decodable>: Decodable { let pullRequest: Node }

private struct FirstPayload: Decodable { let repository: RepositoryNode<FirstNode> }

private struct NextPayload: Decodable { let repository: RepositoryNode<NextNode> }

private struct TotalCount: Decodable { let totalCount: Int }

/// 未送信のレビュー（`reviews(states:[PENDING])` の 1 項目）。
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

/// すぐ公開する返信の宛先の問い合わせの、スレッドのレスポンス。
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

  /// 古い版に付いた（outdated の）スレッド・ファイル単位のスレッド・Orbe が知らない側のスレッドは、行を持たない（今の diff に
  /// 置けない）として読む。outdated は行の値が残っていても置かない（GitHub の diff でも古い版の行のスレッドとして扱われる）。
  /// 知らない側でも一覧ごと読めなくしない。始まりの行は、終わりの行を持つスレッドだけが持ち、始まりの側が Orbe の知らない
  /// 側なら持たない（1 行のスレッドとして読む）。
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

  /// 編集と削除は、自分が書いたコメントだけに許す——リポジトリの管理者には、GitHub が人のコメントの更新・削除も許す。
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
