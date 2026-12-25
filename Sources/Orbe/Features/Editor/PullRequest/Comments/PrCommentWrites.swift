import Foundation

@MainActor
final class PrCommentWrites {
  private(set) var bands: [PullRequestState.ReviewTarget: PrCommentBand] = [:]
  private(set) var sendingReplies: [String: PrCommentControl] = [:]
  var onChange: ((PullRequestState.ReviewTarget) -> Void)?
  var onBand: (() -> Void)?

  func setBand(_ band: PrCommentBand?, of target: PullRequestState.ReviewTarget) {
    bands[target] = band
    onChange?(target)
  }

  func receive(_ band: PrCommentBand, for target: PullRequestState.ReviewTarget) {
    setBand(band, of: target)
    onBand?()
  }

  func setSendingReply(_ control: PrCommentControl?, to thread: String) {
    sendingReplies[thread] = control
    onChange?(.thread(thread))
  }
}
