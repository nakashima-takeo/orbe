import Foundation

extension PullRequestState {
  struct ReviewDraft: Equatable {
    var body = ""
    var event = GitHubReviewEvent.comment
  }

  var reviewEvents: [GitHubReviewEvent] {
    guard let review else { return [] }
    return review.viewerIsAuthor ? [.comment] : [.comment, .approve, .requestChanges]
  }

  func canChoose(_ event: GitHubReviewEvent) -> Bool {
    reviewEvents.contains(event) && !isWritingReview(.submission)
  }

  func chooseReviewEvent(_ event: GitHubReviewEvent) {
    guard canChoose(event) else { return }
    reviewDraft.event = event
  }

  var isOpenPullRequest: Bool { content?.state == .open }

  func canSubmitReview(composing: String) -> Bool {
    guard let review, isOpenPullRequest, isReviewAligned else { return false }
    let draft = reviewDraft
    guard canChoose(draft.event) else { return false }
    return draft.event == .approve
      || !(draft.body + composing).allSatisfy(\.isWhitespace)
      || (review.pendingReview?.commentCount ?? 0) > 0
  }

  var submissionBlock: SubmissionBlock? {
    guard review != nil, content != nil, !isReviewAligned else { return nil }
    if case .failed = bounds { return .noDiff }
    return stoppedAligning ? .stopped : .loading
  }

  enum SubmissionBlock: Equatable {
    case loading
    case stopped
    case noDiff
  }

  func dismissSubmissionFailure() {
    submissionFailure = nil
  }

  @discardableResult
  func submitReview(completion: @escaping (Bool) -> Void) -> Bool {
    guard canSubmitReview(composing: "") else { return false }
    submissionFailure = nil
    let draft = reviewDraft
    let body = draft.body.allSatisfy(\.isWhitespace) ? "" : draft.body
    return writeReview(.submit(draft.event, body: body)) { [weak self] result in
      if let failure = result.failure {
        self?.submissionFailure = failure
      } else {
        self?.reviewDraft = ReviewDraft()
        self?.resultsReader.reload()
      }
      completion(result.failure == nil)
    }
  }
}
