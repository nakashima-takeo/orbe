import Foundation

/// PR のレビューとチェックの結果（GitHub 上の一時点のもの）——全体の判定、承認か修正依頼をした人ごとの最新のレビュー、
/// チェックの様子ごとの数と一覧。数は GitHub が数えた値で、人とチェックの一覧は先頭の `GitHubResultsQuery.limit` 件まで。
struct GitHubPullRequestResults: Equatable {
  /// レビューの判定（承認か修正依頼）。
  enum Verdict: Equatable {
    case approved
    case changesRequested
  }

  /// 承認か修正依頼をした人の、最新のレビュー。
  struct Opinion: Equatable {
    let author: String
    let verdict: Verdict
  }

  /// チェックの様子。並びは重い順（失敗 ＞ 実行中 ＞ 成功 ＞ スキップ）。
  enum CheckState: Int, Comparable, CaseIterable {
    case failed
    case running
    case succeeded
    case skipped

    static func < (a: CheckState, b: CheckState) -> Bool { a.rawValue < b.rawValue }

    /// GitHub の状態の値（チェックの `CheckStatusState`・`CheckConclusionState`、コミットの状態の `StatusState`）を 4 つに
    /// 分ける。Orbe が知らない値はスキップの側に数える（一覧ごと読めなくしない）。
    init(_ value: String) {
      switch value {
      case "FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "CANCELLED":
        self = .failed
      case "IN_PROGRESS", "PENDING", "QUEUED", "WAITING", "REQUESTED", "EXPECTED":
        self = .running
      case "SUCCESS": self = .succeeded
      default: self = .skipped
      }
    }
  }

  struct Check: Equatable {
    let name: String
    /// GitHub Actions のワークフローの名前（ほかのチェックは nil）。
    let workflow: String?
    let state: CheckState
    /// チェックのページ。
    let url: String?
    /// 終わったチェックの所要時間（秒）。実行中・結論がスキップ・時刻の無いチェックは nil。
    let duration: Int?
  }

  /// 様子ごとのチェックの数。
  struct CheckCounts: Equatable {
    private var counts: [CheckState: Int] = [:]

    subscript(state: CheckState) -> Int {
      get { counts[state, default: 0] }
      set { counts[state] = newValue }
    }

    var total: Int { counts.values.reduce(0, +) }

    /// 数が 0 でない様子のうち、いちばん重いもの。チェックが 1 つも無ければ nil。
    var headline: CheckState? { CheckState.allCases.first { self[$0] > 0 } }
  }

  /// 読んだ時点の PR の先頭のコミット。
  let headCommit: String
  /// 全体の判定。GitHub が判定を返さないときは読んだ人ごとの最新のレビューから導き、承認も修正依頼も無ければ nil。
  let decision: GitHubItemSummary.ReviewDecision?
  let opinions: [Opinion]
  /// 読んだ人の後に、まだ読んでいない人の数。
  let unreadOpinions: Int
  let checkCounts: CheckCounts
  /// チェック（GitHub の並び）。
  let checks: [Check]
  /// 読んだチェックの後に、まだ読んでいないチェックの数。
  let unreadChecks: Int
}

/// 結果の問い合わせの引数と、答えの読み方。1 回の問い合わせで、ページネーションしない。
enum GitHubResultsQuery {
  /// 読む人とチェックの件数（GitHub GraphQL の上限）。
  static let limit = 100

  /// owner・name は `-f`（文字列のまま）、番号は `-F`（整数）で渡す（`GitHubPullRequestQuery` と同じ）。
  static func arguments(_ id: GitHubItemID) -> [String] {
    let checkRun =
      "... on CheckRun{name status conclusion detailsUrl startedAt completedAt "
      + "checkSuite{workflowRun{workflow{name}}}}"
    let fields =
      "headRefOid reviewDecision "
      + "latestOpinionatedReviews(first:\(limit)){totalCount nodes{state author{login}}} "
      + "statusCheckRollup{contexts(first:\(limit)){totalCount "
      + "checkRunCountsByState{state count} statusContextCountsByState{state count} "
      + "nodes{__typename \(checkRun) ... on StatusContext{context state targetUrl}}}}"
    return [
      "api", "graphql", "--hostname", "github.com", "-f",
      "query=query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){"
        + "pullRequest(number:$number){\(fields)}}}",
      "-f", "owner=\(id.repo.owner)", "-f", "name=\(id.repo.name)", "-F", "number=\(id.number)",
    ]
  }

  /// 答え。チェックが 1 つも無い PR は `statusCheckRollup` が null。
  struct Response: Decodable {
    let results: GitHubPullRequestResults

    init(from decoder: Decoder) throws {
      let node = try ResultsResponse(from: decoder).data.repository.pullRequest
      let contexts = node.statusCheckRollup?.contexts
      var counts = GitHubPullRequestResults.CheckCounts()
      for count in (contexts?.checkRunCountsByState ?? [])
        + (contexts?.statusContextCountsByState ?? [])
      {
        counts[.init(count.state)] += count.count
      }
      let opinions = node.latestOpinionatedReviews.nodes.compactMap(\.opinion)
      let checks = contexts?.nodes ?? []
      results = GitHubPullRequestResults(
        headCommit: node.headRefOid,
        decision: node.reviewDecision.flatMap(GitHubItemSummary.ReviewDecision.init)
          ?? Self.decision(of: opinions),
        opinions: opinions,
        unreadOpinions: max(
          0, node.latestOpinionatedReviews.totalCount - node.latestOpinionatedReviews.nodes.count),
        checkCounts: counts, checks: checks.map(\.check),
        unreadChecks: max(0, (contexts?.totalCount ?? 0) - checks.count))
    }

    /// GitHub が判定を返さないときの判定——修正依頼が 1 つでも在れば修正依頼、無くて承認が在れば承認済み、どちらも無ければ nil。
    private static func decision(
      of opinions: [GitHubPullRequestResults.Opinion]
    ) -> GitHubItemSummary.ReviewDecision? {
      if opinions.contains(where: { $0.verdict == .changesRequested }) { return .changesRequested }
      return opinions.isEmpty ? nil : .approved
    }
  }
}

private struct ResultsResponse: Decodable {
  struct Payload: Decodable { let repository: Repository }
  struct Repository: Decodable { let pullRequest: ResultsNode }
  let data: Payload
}

private struct ResultsNode: Decodable {
  struct Reviews: Decodable {
    let totalCount: Int
    let nodes: [ReviewNode]
  }

  struct Rollup: Decodable { let contexts: Contexts }

  struct Contexts: Decodable {
    let totalCount: Int
    let checkRunCountsByState: [StateCount]?
    let statusContextCountsByState: [StateCount]?
    let nodes: [CheckNode]
  }

  struct StateCount: Decodable {
    let state: String
    let count: Int
  }

  let headRefOid: String
  let reviewDecision: String?
  let latestOpinionatedReviews: Reviews
  let statusCheckRollup: Rollup?
}

/// レビュー 1 つ。承認か修正依頼のどちらかで、書いた人のアカウントが在るものだけを人ごとの最新として読む。
private struct ReviewNode: Decodable {
  struct Author: Decodable { let login: String? }
  let state: String
  let author: Author?

  var opinion: GitHubPullRequestResults.Opinion? {
    guard let login = author?.login else { return nil }
    switch state {
    case "APPROVED": return .init(author: login, verdict: .approved)
    case "CHANGES_REQUESTED": return .init(author: login, verdict: .changesRequested)
    default: return nil
    }
  }
}

/// チェック 1 つ——GitHub のチェック（`CheckRun`）か、コミットの状態（`StatusContext`）。
private struct CheckNode: Decodable {
  private enum CodingKeys: String, CodingKey {
    case typename = "__typename"
    case name, status, conclusion, detailsUrl, startedAt, completedAt, checkSuite
    case context, state, targetUrl
  }

  let check: GitHubPullRequestResults.Check

  /// チェックは、終わっていなければ実行中、終わっていれば結論で分ける。所要時間は、始まりと終わりの時刻が両方在り、結論が
  /// スキップでないときだけ（中立・古いで終わったチェックは持つ）。
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    if try c.decode(String.self, forKey: .typename) == "StatusContext" {
      check = .init(
        name: try c.decode(String.self, forKey: .context), workflow: nil,
        state: .init(try c.decode(String.self, forKey: .state)),
        url: try c.decodeIfPresent(String.self, forKey: .targetUrl), duration: nil)
      return
    }
    let status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
    let conclusion = try c.decodeIfPresent(String.self, forKey: .conclusion)
    let time = { (key: CodingKeys) in
      try c.decodeIfPresent(String.self, forKey: key).flatMap { try? Date($0, strategy: .iso8601) }
    }
    let state: GitHubPullRequestResults.CheckState =
      status == "COMPLETED" ? .init(conclusion ?? "") : .running
    var duration: Int?
    if state != .running, conclusion != "SKIPPED", let start = try time(.startedAt),
      let end = try time(.completedAt)
    {
      duration = max(0, Int(end.timeIntervalSince(start).rounded()))
    }
    check = .init(
      name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
      workflow: try c.decodeIfPresent(CheckSuiteNode.self, forKey: .checkSuite)?.workflowRun?
        .workflow
        .name,
      state: state, url: try c.decodeIfPresent(String.self, forKey: .detailsUrl),
      duration: duration)
  }
}

/// チェックの属するスイート（`checkSuite{workflowRun{workflow{name}}}`。GitHub Actions のほかは `workflowRun` が無い）。
private struct CheckSuiteNode: Decodable {
  struct Run: Decodable { let workflow: Workflow }
  struct Workflow: Decodable { let name: String }
  let workflowRun: Run?
}
