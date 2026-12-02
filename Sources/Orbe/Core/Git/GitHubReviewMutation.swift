import Foundation

/// レビューの mutation 1 回分。レスポンスは、エイリアス `m` の下にある値の最初の `id` だけを読む（通ったかと、作ったものの ID）。
enum GitHubReviewMutation {
  struct Thread {
    let path: String
    let lines: GitHubLineRange
    let body: String
  }

  /// 未送信のレビューを作り、レビューをコミット `commit`（利用者が見ていた先頭）に結ぶ（`thread` があれば、最初のスレッドも
  /// 1 回で付ける。スレッドの行は、そのコミットの diff の行として読まれる）。送信の `event` は渡さない（渡すと作った時点で
  /// 送信になる）。
  case createReview(pullRequest: String, commit: String, thread: Thread?)
  case addThread(review: String, Thread)
  case reply(thread: String, review: String, body: String)
  case setResolved(thread: String, Bool)
  case submit(review: String, event: GitHubReviewEvent, body: String)
  /// 未送信のレビューが無いときの送信（作って、すぐ送る）。レビューを `commit` に結ぶ。
  case submitNew(pullRequest: String, commit: String, event: GitHubReviewEvent, body: String)
  case updateComment(String, body: String)
  /// 答えには、消したコメントと、それが属したレビューを問う（どちらかの ID が載れば通った）。
  case deleteComment(String)
  /// 未送信のレビューを消す。
  case deleteReview(String)

  /// どの mutation も同じ引数で、リクエストの本文は標準入力から読ませる。
  static let arguments = ["api", "graphql", "--hostname", "github.com", "--input", "-"]

  /// GraphQL のリクエストの本文（`{"query":…,"variables":…}`）。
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

  /// 送信の mutation。全体へのコメントが空なら、本文の変数を欄ごと省く。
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

  /// レスポンスの `data.m` に載った値の ID。gh が終了コード 0 で終了しても、`m` が null なら書き込みは通っていない。
  static func writtenID(from stdout: Data) -> String? {
    (try? JSONDecoder().decode(MutationResponse.self, from: stdout))?.data?.m?.values.lazy
      .compactMap { $0?.id }.first
  }

  /// スレッドの変数（行は終わりの行。始まりの行は、範囲のスレッドだけが持つ）。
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

  /// 範囲のスレッドの、始まりの行の変数の宣言と入力の欄（1 行のスレッドなら無い）。
  private static func startDeclarations(_ thread: Thread) -> [String] {
    thread.lines.start == nil ? [] : ["$startLine:Int!", "$startSide:DiffSide!"]
  }

  private static func startFields(_ thread: Thread) -> String {
    thread.lines.start == nil ? "" : "startLine:$startLine,startSide:$startSide,"
  }

  /// mutation の入力の欄 1 つと、それに渡す変数。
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

  /// GraphQL の変数の値。渡さない値は null にせず、変数と入力の欄ごと省く（null を「渡さない」と読むかは公開文書に
  /// 書かれていない）。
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

/// mutation のレスポンス（`{"data":{"m":{"<値>":{"id":…}}}}`）。
private struct MutationResponse: Decodable {
  struct Payload: Decodable { let m: [String: IdentifiedNode?]? }
  let data: Payload?
}

private struct IdentifiedNode: Decodable { let id: String }
