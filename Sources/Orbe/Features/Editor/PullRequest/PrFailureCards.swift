import Foundation

struct PrFailureCard {
  enum Kind: Hashable {
    case reading
    case viewed
    case submission
  }

  let kind: Kind
  let text: String
  let dismiss: () -> Void
}

@MainActor
enum PrFailureCards {
  static func cards(
    of pullRequest: BranchPullRequest, reviewIsOpen: Bool, _ l10n: LocalizationStore
  ) -> [PrFailureCard] {
    guard let state = pullRequest.state, state.content != nil else { return [] }
    var cards: [PrFailureCard] = []
    if let text = readingText(pullRequest, state, l10n) {
      cards.append(
        PrFailureCard(kind: .reading, text: text) { [weak pullRequest] in
          pullRequest?.dismissReadingFailure()
        })
    }
    if let failure = state.viewedFailure {
      cards.append(
        PrFailureCard(kind: .viewed, text: viewedText(failure, l10n)) { [weak state] in
          state?.dismissViewedFailure()
        })
    }
    if let failure = state.submissionFailure, !reviewIsOpen {
      cards.append(
        PrFailureCard(kind: .submission, text: submissionText(failure, l10n)) { [weak state] in
          state?.dismissSubmissionFailure()
        })
    }
    return cards
  }

  private static func readingText(
    _ pullRequest: BranchPullRequest, _ state: PullRequestState, _ l10n: LocalizationStore
  ) -> String? {
    guard !pullRequest.isReadingFailureDismissed else { return nil }
    if let failure = state.contentFailure { return PrPanelText.contentFailure(failure, l10n) }
    if let failure = pullRequest.lookupFailure { return PrPanelText.unavailable(failure, l10n) }
    if let failure = state.reviewFailure { return PrPanelText.reviewReadFailure(failure, l10n) }
    if let failure = state.resultsFailure { return PrPanelText.resultsReadFailure(failure, l10n) }
    return nil
  }

  private static func viewedText(_ failure: GitHubFailure, _ l10n: LocalizationStore) -> String {
    if failure == .timedOut { return l10n.string(.editorPrViewedTimedOut) }
    return l10n.format(.editorPrViewedFailed, PrPanelText.viewedFailure(failure, l10n))
  }

  private static func submissionText(_ failure: GitHubFailure, _ l10n: LocalizationStore) -> String
  {
    if failure == .timedOut { return l10n.string(.editorPrSubmitTimedOut) }
    return l10n.format(.editorPrSubmitFailed, PrPanelText.writeFailure(failure, l10n.language))
  }
}
