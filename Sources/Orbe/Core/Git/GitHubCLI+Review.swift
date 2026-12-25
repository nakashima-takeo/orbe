import Foundation

extension GitHubCLI {
  func pullRequestReview(
    _ id: GitHubItemID,
    completion: @escaping (Result<GitHubPullRequestReview, GitHubFailure>) -> Void
  ) {
    queue.async {
      let result: Result<GitHubPullRequestReview, GitHubFailure> =
        self.resolveGh().map { gh in
          for _ in 0..<2 {
            switch ReviewRead(cli: self, gh: gh, id: id).read() {
            case .read(let review): return .success(review)
            case .failed(let failure): return .failure(failure)
            case .moved: continue
            }
          }
          return .failure(.reason(""))
        } ?? .failure(.reason(""))
      DispatchQueue.main.async { completion(result) }
    }
  }

  func writeReview(
    _ write: GitHubReviewWrite, pullRequest nodeID: String, pendingReview: String?,
    reviewedCommit: String, completion: @escaping (GitHubReviewWriteResult) -> Void
  ) {
    queue.async {
      let result =
        self.resolveGh().map { gh in
          GitHubReviewWriting(
            cli: self, gh: gh, pullRequest: nodeID, pendingReview: pendingReview,
            reviewedCommit: reviewedCommit
          ).write(write)
        } ?? GitHubReviewWriteResult(pendingReview: pendingReview, failure: .reason(""))
      DispatchQueue.main.async { completion(result) }
    }
  }

  func reply(
    _ reply: GitHubReply, pullRequest nodeID: String, pendingReview: String?,
    reviewedCommit: String, completion: @escaping (GitHubReplyResult) -> Void
  ) {
    queue.async {
      let result =
        self.resolveGh().map { gh in
          GitHubReviewWriting(
            cli: self, gh: gh, pullRequest: nodeID, pendingReview: pendingReview,
            reviewedCommit: reviewedCommit
          ).reply(reply)
        } ?? GitHubReplyResult(pendingReview: pendingReview, outcome: .failed(.reason("")))
      DispatchQueue.main.async { completion(result) }
    }
  }
}

enum GitHubReviewWrite: Equatable {
  case addThread(path: String, lines: GitHubLineRange, commit: String, body: String)
  case setResolved(thread: String, Bool)
  case submit(GitHubReviewEvent, body: String)
  case updateComment(String, body: String)
  case deleteComment(String)
}

struct GitHubReviewWriteResult: Equatable {
  let pendingReview: String?
  let failure: GitHubFailure?
}

enum GitHubReplyDelivery: Equatable {
  case toPendingReview
  case published
}

struct GitHubReply: Equatable {
  let thread: String
  let body: String
  let delivery: GitHubReplyDelivery
  let resolve: Bool
}

struct GitHubReplyResult: Equatable {
  enum Outcome: Equatable {
    case passed
    case failed(GitHubFailure)
    case repliedOnly(GitHubFailure)
    case pendingReviewExists
  }

  let pendingReview: String?
  let outcome: Outcome
}

struct GitHubReviewWriting {
  let cli: GitHubCLI
  let gh: String
  let pullRequest: String
  let pendingReview: String?
  let reviewedCommit: String

  func write(_ write: GitHubReviewWrite) -> GitHubReviewWriteResult {
    switch write {
    case .addThread(let path, let lines, let commit, let body):
      let thread = GitHubReviewMutation.Thread(path: path, lines: lines, body: body)
      guard let review = pendingReview else {
        return finish(
          send(.createReview(pullRequest: pullRequest, commit: commit, thread: thread)).map { $0 },
          else: nil)
      }
      return finish(send(.addThread(review: review, thread)).map { _ in review }, else: review)
    case .setResolved(let thread, let resolved):
      return finish(
        send(.setResolved(thread: thread, resolved)).map { _ in pendingReview },
        else: pendingReview)
    case .submit(let event, let body):
      let mutation: GitHubReviewMutation =
        if let review = pendingReview {
          .submit(review: review, event: event, body: body)
        } else {
          .submitNew(pullRequest: pullRequest, commit: reviewedCommit, event: event, body: body)
        }
      return finish(send(mutation).map { _ in nil }, else: pendingReview)
    case .updateComment(let comment, let body):
      return finish(
        send(.updateComment(comment, body: body)).map { _ in pendingReview }, else: pendingReview)
    case .deleteComment(let comment):
      return finish(
        send(.deleteComment(comment)).map { _ in pendingReview }, else: pendingReview)
    }
  }

  func reply(_ reply: GitHubReply) -> GitHubReplyResult {
    switch reply.delivery {
    case .toPendingReview: addToPendingReview(reply)
    case .published: publish(reply)
    }
  }

  private func addToPendingReview(_ reply: GitHubReply) -> GitHubReplyResult {
    let review: String
    let created: Bool
    if let pendingReview {
      (review, created) = (pendingReview, false)
    } else {
      switch send(.createReview(pullRequest: pullRequest, commit: reviewedCommit, thread: nil)) {
      case .failure(let failure):
        return GitHubReplyResult(pendingReview: nil, outcome: .failed(failure))
      case .success(let id): (review, created) = (id, true)
      }
    }
    if case .failure(let unsent) = attempt(
      .reply(thread: reply.thread, review: review, body: reply.body))
    {
      let discards = created && unsent.provesUnapplied
      return GitHubReplyResult(
        pendingReview: discards ? discard(review) : review, outcome: .failed(unsent.failure))
    }
    return GitHubReplyResult(pendingReview: review, outcome: resolve(after: reply))
  }

  private func discard(_ review: String) -> String? {
    if case .success = send(.deleteReview(review)) { return nil }
    return review
  }

  private func publish(_ reply: GitHubReply) -> GitHubReplyResult {
    let target: GitHubReviewQuery.ReplyTarget
    switch cli.decodeSync(
      gh, GitHubReviewQuery.replyTargetArguments(thread: reply.thread), cwd: NSHomeDirectory()
    ) as Result<GitHubReviewQuery.ReplyTarget, GitHubFailure> {
    case .failure(let failure):
      return GitHubReplyResult(pendingReview: pendingReview, outcome: .failed(failure))
    case .success(let found): target = found
    }
    if let review = target.pendingReview {
      return GitHubReplyResult(pendingReview: review, outcome: .pendingReviewExists)
    }
    guard let input = try? JSONEncoder().encode(["body": reply.body]) else {
      return GitHubReplyResult(pendingReview: nil, outcome: .failed(.reason("")))
    }
    let out = cli.runSync(
      gh, GitHubReplyREST.arguments(target), cwd: NSHomeDirectory(), call: .write, stdin: input)
    if let failure = out.failure {
      return GitHubReplyResult(
        pendingReview: nil,
        outcome: GitHubReplyREST.rejectsForPendingReview(out.stdout)
          ? .pendingReviewExists : .failed(failure))
    }
    guard GitHubReplyREST.isWritten(out.stdout) else {
      return GitHubReplyResult(pendingReview: nil, outcome: .failed(.reason("")))
    }
    return GitHubReplyResult(pendingReview: nil, outcome: resolve(after: reply))
  }

  private func resolve(after reply: GitHubReply) -> GitHubReplyResult.Outcome {
    guard reply.resolve else { return .passed }
    if case .failure(let failure) = send(.setResolved(thread: reply.thread, true)) {
      return .repliedOnly(failure)
    }
    return .passed
  }

  private func finish(
    _ sent: Result<String?, GitHubFailure>, else fallback: String?
  ) -> GitHubReviewWriteResult {
    switch sent {
    case .success(let review): GitHubReviewWriteResult(pendingReview: review, failure: nil)
    case .failure(let failure): GitHubReviewWriteResult(pendingReview: fallback, failure: failure)
    }
  }

  private func send(_ mutation: GitHubReviewMutation) -> Result<String, GitHubFailure> {
    attempt(mutation).mapError(\.failure)
  }

  private func attempt(_ mutation: GitHubReviewMutation) -> Result<String, SendFailure> {
    guard let input = try? mutation.requestBody() else {
      return .failure(SendFailure(failure: .reason(""), provesUnapplied: true))
    }
    let out = cli.runSync(
      gh, GitHubReviewMutation.arguments, cwd: NSHomeDirectory(), call: .write, stdin: input)
    if let failure = out.failure {
      return .failure(SendFailure(failure: failure, provesUnapplied: out.provesUnapplied))
    }
    guard let id = GitHubReviewMutation.writtenID(from: out.stdout) else {
      return .failure(SendFailure(failure: .reason(""), provesUnapplied: false))
    }
    return .success(id)
  }
}

private struct SendFailure: Error {
  let failure: GitHubFailure
  let provesUnapplied: Bool
}

enum GitHubReplyREST {
  static func arguments(_ target: GitHubReviewQuery.ReplyTarget) -> [String] {
    [
      "api", "--hostname", "github.com", "-X", "POST",
      "repos/\(target.repository)/pulls/\(target.number)/comments/\(target.comment)/replies",
      "--input", "-",
    ]
  }

  static func isWritten(_ stdout: Data) -> Bool {
    (try? JSONDecoder().decode(Written.self, from: stdout)) != nil
  }

  static func rejectsForPendingReview(_ stdout: Data) -> Bool {
    (try? JSONDecoder().decode(Rejection.self, from: stdout))?.errors?.contains {
      $0.resource == "PullRequestReview" && $0.field == "user_id"
    } ?? false
  }

  private struct Written: Decodable { let id: Int }

  private struct Rejection: Decodable { let errors: [RejectionReason]? }
}

private struct RejectionReason: Decodable {
  let resource: String?
  let field: String?
}

private enum ReviewReading {
  case read(GitHubPullRequestReview)
  case failed(GitHubFailure)
  case moved
}

private struct ReviewRead {
  let cli: GitHubCLI
  let gh: String
  let id: GitHubItemID

  func read() -> ReviewReading {
    let first: Result<GitHubReviewQuery.FirstPage, GitHubFailure> = cli.decodeSync(
      gh, GitHubReviewQuery.firstPageArguments(id), cwd: NSHomeDirectory())
    var review: GitHubPullRequestReview
    var pageInfo: GitHubPage<GitHubPullRequestReview.Thread>.PageInfo
    switch first {
    case .failure(let failure): return .failed(failure)
    case .success(let page): (review, pageInfo) = (page.review, page.threads)
    }
    while pageInfo.hasNextPage, let cursor = pageInfo.endCursor {
      let next: Result<GitHubReviewQuery.NextPage, GitHubFailure> = cli.decodeSync(
        gh, GitHubReviewQuery.nextPageArguments(id, after: cursor), cwd: NSHomeDirectory())
      switch next {
      case .failure(let failure): return .failed(failure)
      case .success(let page):
        guard page.headCommit == review.headCommit else { return .moved }
        review.threads += page.threads.nodes
        pageInfo = page.threads.pageInfo
      }
    }
    return .read(review)
  }
}
