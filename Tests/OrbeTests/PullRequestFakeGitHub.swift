@testable import Orbe

@MainActor
/// 差し替えの構造体の相手——中身とレビューのやりとりと結果の答えと、確認済みとレビューへの書き込みの完了を、テストが好きな
/// 順に返す。
final class PullRequestFakeGitHub {
  var content: Result<GitHubPullRequestContent, GitHubFailure> = .failure(.reason(""))
  private(set) var contentRequests: [(Result<GitHubPullRequestContent, GitHubFailure>) -> Void] =
    []
  private(set) var writes: [PullRequestFakeWrite] = []
  /// 中身の問い合わせに、すぐ答えるか（偽なら `answerContent` まで待つ）。
  var answersAtOnce = true
  /// 中身の問い合わせの回数。
  private(set) var contentReads = 0
  /// レビューのやりとりの答え。nil なら、スレッドが無く、今の中身と同じ先頭を読んだ姿で答える（2 つの読みの先頭が食い違うと、
  /// 状態は先頭を揃えるために読み直す）。
  var review: Result<GitHubPullRequestReview, GitHubFailure>?
  private(set) var reviewRequests: [(Result<GitHubPullRequestReview, GitHubFailure>) -> Void] =
    []
  /// レビューのやりとりの問い合わせに、すぐ答えるか（偽なら `answerReview` まで待つ）。
  var answersReviewAtOnce = true
  /// レビューのやりとりの問い合わせの回数。
  private(set) var reviewReads = 0
  private(set) var reviewWrites: [PullRequestFakeReviewWrite] = []
  /// レビューとチェックの結果の答え。
  var results: Result<GitHubPullRequestResults, GitHubFailure> = .failure(.reason(""))
  private(set) var resultsRequests: [(Result<GitHubPullRequestResults, GitHubFailure>) -> Void] = []
  /// 結果の問い合わせに、すぐ答えるか（偽なら `answerResults` まで待つ）。
  var answersResultsAtOnce = true
  /// 結果の問い合わせの回数。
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

  /// 最初のレビューへの書き込みを、その後の未送信のレビューが `pendingReview`（省けば送る前のまま）として返す。返信なら、
  /// `failure` は「通らなかった」、nil は「通った」。
  func finishReviewWrite(pendingReview: String?? = .none, failure: GitHubFailure? = nil) {
    let write = reviewWrites.removeFirst()
    write.done(pendingReview ?? write.pendingReview, failure)
  }

  /// 最初のレビューへの書き込み（返信であること）を、返信の結果 `outcome` と、その後の未送信のレビュー `pendingReview`（省けば
  /// 送る前のまま）で返す。
  func finishReply(_ outcome: GitHubReplyResult.Outcome, pendingReview: String?? = .none) {
    let write = reviewWrites.removeFirst()
    guard let done = write.doneReplying else { preconditionFailure("最初の書き込みが返信でない") }
    done(pendingReview ?? write.pendingReview, outcome)
  }

  func answerContent(at index: Int = 0) {
    contentRequests.remove(at: index)(content)
  }

  /// 書き込み `index` を、`written` のパスが通った（`failure` なら残りは通らなかった）として返す。
  func finishWrite(_ index: Int = 0, written: Set<String>? = nil, failure: GitHubFailure? = nil) {
    let write = writes.remove(at: index)
    write.done(GitHubViewedWrite(written: written ?? write.paths, failure: failure))
  }
}

/// 差し替えの GitHub が受けたレビューへの書き込み 1 つ（返信と、そのほかの書き込み）。
enum FakeReviewRequest: Equatable {
  case write(GitHubReviewWrite)
  case reply(GitHubReply)
}

/// 差し替えの構造体が受けたレビューへの書き込み 1 回。
struct PullRequestFakeReviewWrite {
  let request: FakeReviewRequest
  /// 送る前に分かっていた未送信のレビュー。
  let pendingReview: String?
  /// 利用者が見ていたレビューのやりとりを読んだ時点の PR の先頭のコミット。
  let reviewedCommit: String
  /// 書き込みの後の未送信のレビューと、失敗の種類で答える。
  let done: (String?, GitHubFailure?) -> Void
  /// 返信なら、書き込みの後の未送信のレビューと、返信の結果で答える。
  var doneReplying: ((String?, GitHubReplyResult.Outcome) -> Void)?
}

/// 差し替えの構造体が受けた確認済みの書き込み 1 回。
struct PullRequestFakeWrite {
  let viewed: Bool
  let paths: Set<String>
  let done: (GitHubViewedWrite) -> Void
}
