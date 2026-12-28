import XCTest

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

  func answerResults(file: StaticString = #filePath, line: UInt = #line) {
    guard !resultsRequests.isEmpty else {
      return XCTFail("未回答の results 要求が無い", file: file, line: line)
    }
    resultsRequests.removeFirst()(results)
  }

  func answerReview(file: StaticString = #filePath, line: UInt = #line) {
    guard !reviewRequests.isEmpty else {
      return XCTFail("未回答の review 要求が無い", file: file, line: line)
    }
    reviewRequests.removeFirst()(reviewAnswer)
  }

  private var reviewAnswer: Result<GitHubPullRequestReview, GitHubFailure> {
    review
      ?? .success(
        GitHubPullRequestReview(
          viewerIsAuthor: false, headCommit: (try? content.get())?.headCommit ?? "h",
          pendingReview: nil, threads: []))
  }

  func finishReviewWrite(
    pendingReview: String?? = .none, failure: GitHubFailure? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard !reviewWrites.isEmpty else {
      return XCTFail("未完了の review 書き込み要求が無い", file: file, line: line)
    }
    let write = reviewWrites.removeFirst()
    write.done(pendingReview ?? write.pendingReview, failure)
  }

  func finishReply(
    _ outcome: GitHubReplyResult.Outcome, pendingReview: String?? = .none,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard !reviewWrites.isEmpty else {
      return XCTFail("未完了の返信要求が無い", file: file, line: line)
    }
    let write = reviewWrites.removeFirst()
    guard let done = write.doneReplying else {
      return XCTFail("最初の書き込みが返信でない", file: file, line: line)
    }
    done(pendingReview ?? write.pendingReview, outcome)
  }

  func answerContent(at index: Int = 0, file: StaticString = #filePath, line: UInt = #line) {
    guard contentRequests.indices.contains(index) else {
      return XCTFail(
        "未回答の content 要求の添字 \(index) が範囲外（件数: \(contentRequests.count)）",
        file: file, line: line)
    }
    contentRequests.remove(at: index)(content)
  }

  func finishWrite(
    _ index: Int = 0, written: Set<String>? = nil, failure: GitHubFailure? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard writes.indices.contains(index) else {
      return XCTFail(
        "未完了の viewed 書き込み要求の添字 \(index) が範囲外（件数: \(writes.count)）",
        file: file, line: line)
    }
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
