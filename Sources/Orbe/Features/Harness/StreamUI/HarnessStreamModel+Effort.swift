import Foundation

extension HarnessStreamModel {
  var rootSummary: HarnessStreamSessionSummary? {
    let root = sessions.first { $0.id == rootSessionId } ?? sessions.first
    guard let rewindSettings else { return root }
    return root?.rewound(to: rewindSettings)
  }

  var displayedNextTurnModel: HarnessNextTurnModel? {
    rewindSettings == nil ? nextTurnModel : nil
  }

  var displayedEffort: HarnessEffortDisplay? {
    if let rewindSettings { return rewindSettings.effort.map { .value($0.value) } }
    if let nextTurnModel { return activeEfforts.flatMap { nextTurnModel.effort(from: $0) } }
    guard let draftPresentation else { return conversationEffort }
    return efforts.flatMap { draftPresentation.effort(from: $0) }
  }

  private var activeEfforts: HarnessDefaultEffortSource? {
    guard let efforts else { return nil }
    guard let hub = liveHub, !hub.closing else { return efforts }
    return liveEffortSource(hub: hub, base: efforts)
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
    guard acceptsConversationControls, displayedEffort != nil else { return }
    actions.onOpenEffortPalette()
  }

  private func conversationEffort(pending: String?) -> HarnessEffortDisplay? {
    if let pending { return .nextTurn(pending) }
    return rootSummary?.effort.map { .value($0) }
  }
}
