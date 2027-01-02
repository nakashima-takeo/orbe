import Foundation

enum JobConversationProgress: Equatable {
  case working
  case waitingAnswer
  case interrupted
  case succeeded
  case failed(String)

  @MainActor
  init(of hub: HarnessHub, since start: Int) {
    let root = hub.rootSession
    let state = root.state(hasPermission: false)
    if hub.isClosing {
      self = .failed("the conversation was closed")
    } else if !hub.inquiries.isEmpty || state == .waitingUser {
      self = .waitingAnswer
    } else if root.turn?.cancelled != nil {
      self = .interrupted
    } else if !hub.deadlockedChildIds.isEmpty {
      self =
        root.awaitsInputAfterFailedSwitch
        ? .interrupted : .failed("the child agents wait for an answer that cannot come")
    } else if state.isWorkingState {
      self = .working
    } else {
      self = Self.result(of: root, since: start)
    }
  }

  @MainActor
  private static func result(of root: HarnessSession, since start: Int) -> Self {
    let isPinned = root.autoFallbackDisabled
    for entry in root.transcript.committed.dropFirst(start).reversed() {
      switch entry {
      case .outcome(.completed):
        return root.nonNoticeInboxDeliveries().isEmpty ? .succeeded : .interrupted
      case .outcome(.failed(let reason, _, let exhausted)):
        return .failed(
          exhausted.map { JobConversations.reason($0, isPinned: isPinned) } ?? reason)
      case .fallbackExhausted(let entry) where entry.mode == .stopped:
        return .failed(JobConversations.reason(entry.detail, isPinned: isPinned))
      case .model(let entry) where entry.result == .failed: return .interrupted
      case .outcome(.cancelled), .cancelled, .fallbackExhausted: return .interrupted
      default: continue
      }
    }
    return .interrupted
  }
}
