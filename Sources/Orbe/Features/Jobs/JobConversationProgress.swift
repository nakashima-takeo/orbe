import Foundation

/// 指示文を送った会話の状態から求めた、ステップの進み具合。
enum JobConversationProgress: Equatable {
  case working
  /// 利用者の手が要る。許可と質問のほか、利用者が AI を止めて、結果がまだ無いときも含む。
  case waitingInput
  case succeeded
  case failed(String)

  /// `start` は、指示文を送る前の、親の記録の数。それより前は、この会話を前に使ったステップの記録。
  @MainActor
  init(of hub: HarnessHub, since start: Int) {
    let root = hub.rootSession
    let state = root.state(hasPermission: false)
    if hub.isClosing {
      self = .failed("the conversation was closed")
    } else if !hub.inquiries.isEmpty || state == .waitingUser || root.turn?.cancelled != nil {
      self = .waitingInput
    } else if !hub.deadlockedChildIds.isEmpty {
      self = .failed("the child agents wait for an answer that cannot come")
    } else if state.isWorkingState {
      self = .working
    } else {
      self = Self.result(root.transcript.committed.dropFirst(start))
    }
  }

  private static func result(_ entries: ArraySlice<HarnessEntry>) -> Self {
    for entry in entries.reversed() {
      switch entry {
      case .outcome(.completed): return .succeeded
      case .outcome(.failed(let reason, _, let exhausted)):
        return .failed(exhausted == nil ? reason : JobConversations.noUsableCandidate)
      case .fallbackExhausted(let entry) where entry.mode == .stopped:
        return .failed(JobConversations.noUsableCandidate)
      case .outcome(.cancelled), .cancelled, .fallbackExhausted: return .waitingInput
      default: continue
      }
    }
    return .waitingInput
  }
}
