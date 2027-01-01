import Foundation

struct HarnessStreamBanner: Equatable {
  enum Tone: Equatable {
    case neutral
    case warning
    case danger
  }

  enum Action: Equatable {
    case configureAdapter(HarnessAgentKind?)
    case retryConnect
    case retryFreshSubmit
    case openModelPalette
    case selectModel
    case openUsagePopover
    case reconnect
    case interruptConversation
    case inspectSession(sessionId: String, label: String)
  }

  enum DismissAction: Equatable {
    case dismissTransientError
    case returnToDraft
    case dismissExhaustedStopBanner
    case dismissNextTurnFailure
  }

  let tone: Tone
  let isConnecting: Bool
  let message: HarnessDisplayText
  let primaryAction: Action?
  let secondaryActions: [Action]
  let dismissAction: DismissAction?

  init(
    tone: Tone,
    isConnecting: Bool,
    message: HarnessDisplayText,
    primaryAction: Action?,
    secondaryActions: [Action],
    dismissAction: DismissAction? = nil
  ) {
    self.tone = tone
    self.isConnecting = isConnecting
    self.message = message
    self.primaryAction = primaryAction
    self.secondaryActions = secondaryActions
    self.dismissAction = dismissAction
  }
}
