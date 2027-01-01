import Foundation

enum HarnessProjectedMessage: Equatable, Sendable {
  case text(String)
  case connectFailed
  case deadlock
  case turnFailed

  func resolve(with localization: LocalizationStore) -> String {
    switch self {
    case .text(let value):
      value
    case .connectFailed:
      localization.string(.harnessAttentionConnectFailed)
    case .deadlock:
      localization.string(.harnessAttentionDeadlock)
    case .turnFailed:
      localization.string(.attentionTurnFailed)
    }
  }
}

struct HarnessStatusProjection: Equatable, Sendable {
  let state: String
  let message: HarnessProjectedMessage?
  let inquirySessionId: String?
  let inquiryCount: Int

  static let connecting = Self(
    state: "working",
    message: nil,
    inquirySessionId: nil,
    inquiryCount: 0
  )

  static let connectFailed = Self(
    state: "done", message: .connectFailed, inquirySessionId: nil, inquiryCount: 0)

  @MainActor
  static func derive(from hub: HarnessHub) -> Self? {
    guard !hub.isClosing else { return nil }
    let sessions = hub.sessions
    let inquiries = hub.inquiries
    let head = hub.currentInquiry
    let deadlocked = !hub.deadlockedChildIds.isEmpty

    if !inquiries.isEmpty
      || sessions.contains(where: { $0.state.isWaitingInput })
    {
      return Self(
        state: "waiting",
        message: waitingMessage(for: head),
        inquirySessionId: head?.sessionId,
        inquiryCount: inquiries.count
      )
    }
    if sessions.contains(where: { $0.state.isActiveExecution }) {
      return Self(state: "working", message: nil, inquirySessionId: nil, inquiryCount: 0)
    }
    if hub.hasUnreadCompletion {
      return Self(
        state: "done",
        message: doneMessage(from: hub, deadlocked: deadlocked, rootState: sessions.first?.state),
        inquirySessionId: nil,
        inquiryCount: 0
      )
    }
    if deadlocked {
      return Self(state: "idle", message: nil, inquirySessionId: nil, inquiryCount: 0)
    }
    if sessions.contains(where: { $0.state == .waitingChild || $0.state == .waitingParent }) {
      return Self(state: "working", message: nil, inquirySessionId: nil, inquiryCount: 0)
    }
    return Self(state: "idle", message: nil, inquirySessionId: nil, inquiryCount: 0)
  }

  private static func waitingMessage(for inquiry: HarnessInquiry?) -> HarnessProjectedMessage? {
    guard let inquiry else { return nil }
    switch inquiry.kind {
    case .permission(let permission):
      return sanitize(permission.title).map(HarnessProjectedMessage.text)
    case .question(let questions):
      guard let first = questions.first else { return nil }
      return (sanitize(first.question) ?? sanitize(first.header)).map(HarnessProjectedMessage.text)
    }
  }

  @MainActor
  private static func doneMessage(
    from hub: HarnessHub,
    deadlocked: Bool,
    rootState: HarnessSessionState?
  ) -> HarnessProjectedMessage? {
    if deadlocked { return .deadlock }
    if rootState == .failed { return .turnFailed }
    return sanitize(hub.rootSession.transcript.finalMessage()).map(HarnessProjectedMessage.text)
  }

  private static func sanitize(_ raw: String?) -> String? {
    HarnessTextSanitizer.sanitizeOptionalTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}

extension HarnessTabBody {
  @MainActor
  func batchProjection(_ work: () -> Void) {
    suppressProjectionCount += 1
    defer {
      suppressProjectionCount -= 1
      if suppressProjectionCount == 0 {
        let shouldEmitConnectionChanged = hasDeferredConnectionChanged
        hasDeferredConnectionChanged = false
        if hasDeferredProjectionRecompute {
          let preserve = deferredPreserveTimestampOnDoneToIdle
          hasDeferredProjectionRecompute = false
          deferredPreserveTimestampOnDoneToIdle = false
          recomputeProjection(preserveTimestampOnDoneToIdle: preserve)
        }
        if shouldEmitConnectionChanged, !isClosed {
          onEvent?(.connectionChanged)
        }
      }
    }
    work()
  }

  @MainActor
  func recomputeProjection(preserveTimestampOnDoneToIdle: Bool = false) {
    guard !isClosed else { return }
    if suppressProjectionCount > 0 {
      hasDeferredProjectionRecompute = true
      if preserveTimestampOnDoneToIdle {
        deferredPreserveTimestampOnDoneToIdle = true
      }
      return
    }
    let next: HarnessStatusProjection?
    switch binding {
    case .live(let hub):
      if let pending = pendingFocusInquirySessionId,
        !hub.inquiries.contains(where: { $0.sessionId == pending })
      {
        pendingFocusInquirySessionId = nil
      }
      next = HarnessStatusProjection.derive(from: hub)
    case .fresh where !isConnecting && hasUnreadConnectFailure:
      next = .connectFailed
    case .fresh, .saved:
      next = isConnecting ? .connecting : nil
    case .dormant, .awaitingJob, .failed, .unavailable:
      next = nil
    }
    applyProjection(next, preserveTimestampOnDoneToIdle: preserveTimestampOnDoneToIdle)
  }

  @MainActor
  private func applyProjection(
    _ next: HarnessStatusProjection?,
    preserveTimestampOnDoneToIdle: Bool
  ) {
    let previous = projectedStatus
    guard let next else {
      guard previous != nil else { return }
      projectedStatus = nil
      pendingFocusInquirySessionId = nil
      onEvent?(.agentState(nil, sessionId: nil))
      onEvent?(.agentChanged)
      return
    }
    let timestamp: Date
    if let previous, previous.state == next.state {
      timestamp = previous.stateChangedAt
    } else if let previous, preserveTimestampOnDoneToIdle,
      previous.state == "done", next.state == "idle"
    {
      timestamp = previous.stateChangedAt
    } else {
      timestamp = now()
    }
    let updated = TabAgentStatus(
      state: next.state,
      message: next.message.map(TabAgentStatus.Message.harness),
      stateChangedAt: timestamp,
      inquirySessionId: next.inquirySessionId,
      inquiryCount: next.inquiryCount
    )
    guard updated != previous else { return }
    projectedStatus = updated
    if next == .connectFailed { recordConnectFailureStateChangedAt(updated.stateChangedAt) }
    let hasChangedState = updated.state != previous?.state
    if hasChangedState { onEvent?(.agentState(updated, sessionId: nil)) }
    onEvent?(.agentChanged)
    if hasChangedState, updated.state == "waiting" || updated.state == "done" {
      onEvent?(.needsAttention)
    }
  }
}
