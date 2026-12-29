import Foundation

enum GitHubReviewMutation {
  struct Thread {
    let path: String
    let lines: GitHubLineRange
    let body: String
  }

  case createReview(pullRequest: String, commit: String, thread: Thread?)
  case addThread(review: String, Thread)
  case reply(thread: String, review: String, body: String)
  case setResolved(thread: String, Bool)
  case submit(review: String, event: GitHubReviewEvent, body: String)
  case submitNew(pullRequest: String, commit: String, event: GitHubReviewEvent, body: String)
  case updateComment(String, body: String)
  case deleteComment(String)
  case deleteReview(String)

  static let arguments = ["api", "graphql", "--hostname", "github.com", "--input", "-"]

  func requestBody() throws -> Data {
    let (query, variables) = request
    return try JSONEncoder().encode(Request(query: query, variables: variables))
  }

  private var request: (String, [String: Value]) {
    switch self {
    case .createReview(let pullRequest, let commit, let thread):
      var declarations = ["$pr:ID!", "$commit:GitObjectID!"]
      var fields = ["pullRequestId:$pr", "commitOID:$commit"]
      var variables: [String: Value] = ["pr": .string(pullRequest), "commit": .string(commit)]
      if let thread {
        declarations +=
          ["$path:String!", "$line:Int!", "$side:DiffSide!"]
          + Self.startDeclarations(thread) + ["$body:String!"]
        fields.append(
          "threads:[{path:$path,line:$line,side:$side,\(Self.startFields(thread))body:$body}]")
        variables.merge(Self.variables(thread)) { $1 }
      }
      return (
        "mutation(\(declarations.joined(separator: ","))){m:addPullRequestReview(input:{"
          + "\(fields.joined(separator: ","))}){pullRequestReview{id}}}", variables
      )
    case .addThread(let review, let thread):
      let declarations =
        (["$review:ID!", "$path:String!", "$line:Int!", "$side:DiffSide!"]
        + Self.startDeclarations(thread) + ["$body:String!"]).joined(separator: ",")
      return (
        "mutation(\(declarations))"
          + "{m:addPullRequestReviewThread(input:{pullRequestReviewId:$review,path:$path,"
          + "line:$line,side:$side,\(Self.startFields(thread))body:$body}){thread{id}}}",
        Self.variables(thread).merging(["review": .string(review)]) { $1 }
      )
    case .reply(let thread, let review, let body):
      return (
        "mutation($thread:ID!,$review:ID!,$body:String!){m:addPullRequestReviewThreadReply("
          + "input:{pullRequestReviewThreadId:$thread,pullRequestReviewId:$review,body:$body})"
          + "{comment{id}}}",
        ["thread": .string(thread), "review": .string(review), "body": .string(body)]
      )
    case .setResolved(let thread, let resolved):
      let field = resolved ? "resolveReviewThread" : "unresolveReviewThread"
      return (
        "mutation($thread:ID!){m:\(field)(input:{threadId:$thread}){thread{id}}}",
        ["thread": .string(thread)]
      )
    case .submit(let review, let event, let body):
      return Self.submission(
        "submitPullRequestReview",
        [Input("review", "ID!", "pullRequestReviewId", .string(review))], event: event, body: body)
    case .submitNew(let pullRequest, let commit, let event, let body):
      return Self.submission(
        "addPullRequestReview",
        [
          Input("pr", "ID!", "pullRequestId", .string(pullRequest)),
          Input("commit", "GitObjectID!", "commitOID", .string(commit)),
        ], event: event, body: body)
    case .updateComment(let comment, let body):
      return (
        "mutation($comment:ID!,$body:String!){m:updatePullRequestReviewComment("
          + "input:{pullRequestReviewCommentId:$comment,body:$body}){pullRequestReviewComment{id}}}",
        ["comment": .string(comment), "body": .string(body)]
      )
    case .deleteComment(let comment):
      return (
        "mutation($comment:ID!){m:deletePullRequestReviewComment(input:{id:$comment})"
          + "{pullRequestReviewComment{id} pullRequestReview{id}}}",
        ["comment": .string(comment)]
      )
    case .deleteReview(let review):
      return (
        "mutation($review:ID!){m:deletePullRequestReview(input:{pullRequestReviewId:$review})"
          + "{pullRequestReview{id}}}",
        ["review": .string(review)]
      )
    }
  }

  private static func submission(
    _ field: String, _ inputs: [Input], event: GitHubReviewEvent, body: String
  ) -> (String, [String: Value]) {
    var inputs =
      inputs + [Input("event", "PullRequestReviewEvent!", "event", .string(event.rawValue))]
    if !body.isEmpty { inputs.append(Input("body", "String!", "body", .string(body))) }
    let declarations = inputs.map { "$\($0.variable):\($0.type)" }.joined(separator: ",")
    let fields = inputs.map { "\($0.field):$\($0.variable)" }.joined(separator: ",")
    return (
      "mutation(\(declarations)){m:\(field)(input:{\(fields)}){pullRequestReview{id}}}",
      Dictionary(uniqueKeysWithValues: inputs.map { ($0.variable, $0.value) })
    )
  }

  static func writtenID(from stdout: Data) -> String? {
    (try? JSONDecoder().decode(MutationResponse.self, from: stdout))?.data?.m?.values.lazy
      .compactMap { $0?.id }.first
  }

  private static func variables(_ thread: Thread) -> [String: Value] {
    var variables: [String: Value] = [
      "path": .string(thread.path), "line": .int(thread.lines.end.line),
      "side": .string(thread.lines.end.side.rawValue),
      "body": .string(thread.body),
    ]
    if let start = thread.lines.start {
      variables["startLine"] = .int(start.line)
      variables["startSide"] = .string(start.side.rawValue)
    }
    return variables
  }

  private static func startDeclarations(_ thread: Thread) -> [String] {
    thread.lines.start == nil ? [] : ["$startLine:Int!", "$startSide:DiffSide!"]
  }

  private static func startFields(_ thread: Thread) -> String {
    thread.lines.start == nil ? "" : "startLine:$startLine,startSide:$startSide,"
  }

  private struct Input {
    let variable: String
    let type: String
    let field: String
    let value: Value

    init(_ variable: String, _ type: String, _ field: String, _ value: Value) {
      self.variable = variable
      self.type = type
      self.field = field
      self.value = value
    }
  }

  private struct Request: Encodable {
    let query: String
    let variables: [String: Value]
  }

  private enum Value: Encodable {
    case string(String)
    case int(Int)

    func encode(to encoder: Encoder) throws {
      var container = encoder.singleValueContainer()
      switch self {
      case .string(let text): try container.encode(text)
      case .int(let number): try container.encode(number)
      }
    }
  }
}

private struct MutationResponse: Decodable {
  struct Payload: Decodable { let m: [String: IdentifiedNode?]? }
  let data: Payload?
}

private struct IdentifiedNode: Decodable { let id: String }
