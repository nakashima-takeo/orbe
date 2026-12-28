import Foundation

extension HarnessStreamModel {
  var rootSummary: HarnessStreamSessionSummary? {
    sessions.first { $0.id == rootSessionId } ?? sessions.first
  }

  var displayedEffort: HarnessEffortDisplay? {
    guard let draftPresentation else { return conversationEffort }
    return efforts.flatMap { draftPresentation.effort(from: $0) }
  }

  func syncEffort() {
    if let preview = previewSource {
      conversationEffort = conversationEffort(pending: preview.pendingEffort)
    } else if let hub = liveHub {
      guard hub.rootSession.configChange == nil, !hub.isParentHandoffInProgress else { return }
      conversationEffort = conversationEffort(pending: hub.rootSession.pendingEffort)
    } else {
      conversationEffort = conversationEffort(pending: nil)
    }
  }

  func openEffortPalette() {
    guard canCompose, !hasActiveInquiry, displayedEffort != nil else { return }
    actions.onOpenEffortPalette()
  }

  private func conversationEffort(pending: String?) -> HarnessEffortDisplay? {
    if let pending { return .nextTurn(pending) }
    return rootSummary?.effort.map { .value($0) }
  }
}
