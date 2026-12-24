import Foundation

/// 指示文を送った会話の状態から求めた、ステップの進み具合。
enum JobConversationProgress: Equatable {
  case working
  /// 許可か質問の答えを待っている。
  case waitingAnswer
  /// 利用者が AI を止めて、結果がまだ無い。
  case interrupted
  case succeeded
  case failed(String)

  /// `start` は、指示文を送る前の、親の記録の数。それより前は、この会話を前に使ったステップの記録。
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
      self = .failed("the child agents wait for an answer that cannot come")
    } else if state.isWorkingState {
      self = .working
    } else {
      self = Self.result(
        root.transcript.committed.dropFirst(start), isPinned: root.autoFallbackDisabled)
    }
  }

  @MainActor
  private static func result(_ entries: ArraySlice<HarnessEntry>, isPinned: Bool) -> Self {
    for entry in entries.reversed() {
      switch entry {
      case .outcome(.completed): return .succeeded
      case .outcome(.failed(let reason, _, let exhausted)):
        return .failed(
          exhausted.map { JobConversations.reason($0, isPinned: isPinned) } ?? reason)
      case .fallbackExhausted(let entry) where entry.mode == .stopped:
        return .failed(JobConversations.reason(entry.detail, isPinned: isPinned))
      case .outcome(.cancelled), .cancelled, .fallbackExhausted: return .interrupted
      default: continue
      }
    }
    return .interrupted
  }
}
