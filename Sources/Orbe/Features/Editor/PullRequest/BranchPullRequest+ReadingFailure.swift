import Foundation

extension BranchPullRequest {
  var isReadingFailureDismissed: Bool {
    readingFailureDismissedState != nil && readingFailureDismissedState === state
  }

  var isReadingFailed: Bool {
    lookupFailure != nil || state?.contentFailure != nil || state?.reviewFailure != nil
      || state?.resultsFailure != nil
  }

  func dismissReadingFailure() {
    guard isReadingFailed else { return }
    readingFailureDismissedState = state
  }

  func clearReadingFailureDismissal() {
    readingFailureDismissedState = nil
  }

  func readingFailuresDidChange() {
    guard let dismissed = readingFailureDismissedState else { return }
    if dismissed !== state || !isReadingFailed { readingFailureDismissedState = nil }
  }
}
