import Foundation

struct GitHubPullRequestResults: Equatable {
  enum Verdict: Equatable {
    case approved
    case changesRequested
  }

  struct Opinion: Equatable {
    let author: String
    let verdict: Verdict
  }

  enum CheckState: Int, Comparable, CaseIterable {
    case failed
    case running
    case succeeded
    case skipped

    static func < (a: CheckState, b: CheckState) -> Bool { a.rawValue < b.rawValue }

    init(_ value: String) {
      switch value {
      case "FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "CANCELLED":
        self = .failed
      case "IN_PROGRESS", "PENDING", "QUEUED", "WAITING", "EXPECTED":
        self = .running
      case "SUCCESS": self = .succeeded
      default: self = .skipped
      }
    }
  }

  struct Check: Equatable {
    let name: String
    let workflow: String?
    let state: CheckState
    let url: String?
    let duration: Int?
  }

  struct CheckCounts: Equatable {
    private var counts: [CheckState: Int] = [:]

    subscript(state: CheckState) -> Int {
      get { counts[state, default: 0] }
      set { counts[state] = newValue }
    }

    var total: Int { counts.values.reduce(0, +) }

    var headline: CheckState? { CheckState.allCases.first { self[$0] > 0 } }
  }

  let headCommit: String
  let decision: GitHubReviewDecision?
  let opinions: [Opinion]
  let unreadOpinions: Int
  let checkCounts: CheckCounts
  let checks: [Check]
  let unreadChecks: Int
}

enum GitHubResultsQuery {
  static let limit = 100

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
        decision: node.reviewDecision.flatMap(GitHubReviewDecision.init)
          ?? Self.decision(of: opinions),
        opinions: opinions,
        unreadOpinions: max(
          0, node.latestOpinionatedReviews.totalCount - node.latestOpinionatedReviews.nodes.count),
        checkCounts: counts, checks: checks.map(\.check),
        unreadChecks: max(0, (contexts?.totalCount ?? 0) - checks.count))
    }

    private static func decision(
      of opinions: [GitHubPullRequestResults.Opinion]
    ) -> GitHubReviewDecision? {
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

private struct CheckNode: Decodable {
  private enum CodingKeys: String, CodingKey {
    case typename = "__typename"
    case name, status, conclusion, detailsUrl, startedAt, completedAt, checkSuite
    case context, state, targetUrl
  }

  let check: GitHubPullRequestResults.Check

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

private struct CheckSuiteNode: Decodable {
  struct Run: Decodable { let workflow: Workflow }
  struct Workflow: Decodable { let name: String }
  let workflowRun: Run?
}
