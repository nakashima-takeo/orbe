import Foundation

/// 確認待ちへの焦点要求（`⌘⌘` Attention ジャンプ）と、致命終了直前の確定履歴スナップショット。
extension HarnessTabBody {
  var lastFatalSnapshot: HarnessConversationSnapshot? {
    if case .failed(_, let snapshot) = binding { return snapshot }
    return nil
  }

  @MainActor
  func requestFocusInquiry(preferredSessionId: String) {
    guard !isClosed, case .live(let hub) = binding, projectedStatus?.state == "waiting" else {
      return
    }
    let targetSessionId =
      hub.inquiries.contains { $0.sessionId == preferredSessionId }
      ? preferredSessionId
      : hub.currentInquiry?.sessionId
    guard let targetSessionId else { return }
    if let handler = onFocusInquiry {
      pendingFocusInquirySessionId = nil
      handler(targetSessionId)
    } else {
      pendingFocusInquirySessionId = targetSessionId
    }
  }

  @MainActor
  func consumePendingFocusInquirySessionId() -> String? {
    defer { pendingFocusInquirySessionId = nil }
    return pendingFocusInquirySessionId
  }

  @MainActor
  static func makeFatalSnapshot(from hub: HarnessHub) -> HarnessConversationSnapshot {
    HarnessConversationSnapshot(
      cwd: hub.cwd,
      approvalPolicy: hub.approvalPolicy,
      sessions: hub.sessionList.map { session in
        HarnessFrozenSession(
          id: session.id,
          seq: session.seq,
          kind: session.kind,
          parentId: session.parentId,
          role: session.role,
          roleSource: session.roleSource,
          model: session.currentModel,
          entries: session.transcript.committed
        )
      }
    )
  }
}
