@testable import Orbe

@MainActor
final class PullRequestFakeGitHub {
  var content: Result<GitHubPullRequestContent, GitHubFailure> = .failure(.reason(""))
  private(set) var contentRequests: [(Result<GitHubPullRequestContent, GitHubFailure>) -> Void] =
    []
  private(set) var writes: [PullRequestFakeWrite] = []
  var answersAtOnce = true
  private(set) var contentReads = 0
  var review: Result<GitHubPullRequestReview, GitHubFailure>?
  private(set) var reviewRequests: [(Result<GitHubPullRequestReview, GitHubFailure>) -> Void] =
    []
  var answersReviewAtOnce = true
  private(set) var reviewReads = 0
  private(set) var reviewWrites: [PullRequestFakeReviewWrite] = []
  var results: Result<GitHubPullRequestResults, GitHubFailure> = .failure(.reason(""))
  private(set) var resultsRequests: [(Result<GitHubPullRequestResults, GitHubFailure>) -> Void] = []
  var answersResultsAtOnce = true
  private(set) var resultsReads = 0

  var source: PullRequestSource {
    PullRequestSource(
      branchPullRequests: { _, _, _ in },
      branchExists: { _, _ in },
      content: { [unowned self] _, completion in
        contentReads += 1
        if answersAtOnce { completion(content) } else { contentRequests.append(completion) }
      },
      setViewed: { [unowned self] viewed, paths, _, completion in
        writes.append(PullRequestFakeWrite(viewed: viewed, paths: paths, done: completion))
      },
      review: { [unowned self] _, completion in
        reviewReads += 1
        if answersReviewAtOnce {
          completion(reviewAnswer)
        } else {
          reviewRequests.append(completion)
        }
      },
      writeReview: { [unowned self] write, _, pendingReview, reviewedCommit, completion in
        reviewWrites.append(
          PullRequestFakeReviewWrite(
            request: .write(write), pendingReview: pendingReview, reviewedCommit: reviewedCommit
          ) { completion(GitHubReviewWriteResult(pendingReview: $0, failure: $1)) })
      },
      reply: { [unowned self] reply, _, pendingReview, reviewedCommit, completion in
        let answer = { completion(GitHubReplyResult(pendingReview: $0, outcome: $1)) }
        reviewWrites.append(
          PullRequestFakeReviewWrite(
            request: .reply(reply), pendingReview: pendingReview, reviewedCommit: reviewedCommit,
            done: { answer($0, $1.map { .failed($0) } ?? .passed) }, doneReplying: answer))
      },
      results: { [unowned self] _, completion in
        resultsReads += 1
        if answersResultsAtOnce { completion(results) } else { resultsRequests.append(completion) }
      })
  }

  func answerResults() {
    resultsRequests.removeFirst()(results)
  }

  func answerReview() {
    reviewRequests.removeFirst()(reviewAnswer)
  }

  private var reviewAnswer: Result<GitHubPullRequestReview, GitHubFailure> {
    review
      ?? .success(
        GitHubPullRequestReview(
          viewerIsAuthor: false, headCommit: (try? content.get())?.headCommit ?? "h",
          pendingReview: nil, threads: []))
  }

  func finishReviewWrite(pendingReview: String?? = .none, failure: GitHubFailure? = nil) {
    let write = reviewWrites.removeFirst()
    write.done(pendingReview ?? write.pendingReview, failure)
  }

  func finishReply(_ outcome: GitHubReplyResult.Outcome, pendingReview: String?? = .none) {
    let write = reviewWrites.removeFirst()
    guard let done = write.doneReplying else { preconditionFailure("最初の書き込みが返信でない") }
    done(pendingReview ?? write.pendingReview, outcome)
  }

  func answerContent(at index: Int = 0) {
    contentRequests.remove(at: index)(content)
  }

  func finishWrite(_ index: Int = 0, written: Set<String>? = nil, failure: GitHubFailure? = nil) {
    let write = writes.remove(at: index)
    write.done(GitHubViewedWrite(written: written ?? write.paths, failure: failure))
  }
}

enum FakeReviewRequest: Equatable {
  case write(GitHubReviewWrite)
  case reply(GitHubReply)
}

struct PullRequestFakeReviewWrite {
  let request: FakeReviewRequest
  let pendingReview: String?
  let reviewedCommit: String
  let done: (String?, GitHubFailure?) -> Void
  var doneReplying: ((String?, GitHubReplyResult.Outcome) -> Void)?
}

struct PullRequestFakeWrite {
  let viewed: Bool
  let paths: Set<String>
  let done: (GitHubViewedWrite) -> Void
}
