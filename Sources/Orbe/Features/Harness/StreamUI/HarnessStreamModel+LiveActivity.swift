import Foundation

extension HarnessStreamLiveActivity {
  struct Input: Sendable {
    let isLive: Bool
    let activeDisplayedSessionId: String
    let sessions: [HarnessStreamSessionSummary]
    let inquiries: [HarnessInquiry]
    let displayedWaits: [HarnessWait]
    let liveProgressById: [String: HarnessSessionLiveProgress]
    let displayedThoughtExcerpt: String?
    /// 初回入力の接続中か（ライブより前の段階で、接続中のライブキャップだけを出す）。
    var isFreshConnecting = false
    var connectingStartedAt: Date?
  }

  static func derive(_ input: Input) -> Self {
    if input.isFreshConnecting {
      return Self(
        mode: .active(
          phase: .connecting, tool: nil, thoughtExcerpt: nil,
          startedAt: input.connectingStartedAt),
        displayedPhase: .connecting,
        backgroundWorkingSessions: [])
    }
    guard input.isLive else { return .hidden }

    let orderedSessions = input.sessions.sorted { $0.seq < $1.seq }
    let sessionsById = Dictionary(uniqueKeysWithValues: orderedSessions.map { ($0.id, $0) })
    let displayedProgress = input.liveProgressById[input.activeDisplayedSessionId]
    let displayedPhase = displayedProgress?.phase ?? .idle
    let displayedSummary = sessionsById[input.activeDisplayedSessionId]

    let permissionSessionIds = Set(
      input.inquiries.compactMap { inquiry -> String? in
        if case .permission = inquiry.kind { return inquiry.sessionId }
        return nil
      }
    )

    let backgroundWorkingSessions = orderedSessions.compactMap { session in
      (!permissionSessionIds.contains(session.id) && session.state.isActiveExecution)
        ? makeChip(session, progress: input.liveProgressById[session.id])
        : nil
    }
    let backgroundStartedAt = backgroundWorkingSessions.compactMap(\.turnStartedAt).min()

    let mode: Mode
    if !input.inquiries.isEmpty {
      mode =
        backgroundWorkingSessions.isEmpty
        ? .hidden
        : .backgroundWorking(sessions: backgroundWorkingSessions, startedAt: backgroundStartedAt)
    } else if displayedSummary?.state == .waitingChild {
      let chips = waitingChildChips(
        parentId: input.activeDisplayedSessionId,
        orderedSessions: orderedSessions,
        sessionsById: sessionsById,
        displayedWaits: input.displayedWaits,
        liveProgressById: input.liveProgressById
      )
      mode = .waitingChildren(children: chips, startedAt: displayedProgress?.turnStartedAt)
    } else if displayedPhase.isActive {
      let thoughtExcerpt = displayedPhase == .thinking ? input.displayedThoughtExcerpt : nil
      mode = .active(
        phase: displayedPhase,
        tool: displayedProgress?.tool,
        thoughtExcerpt: thoughtExcerpt,
        startedAt: displayedProgress?.turnStartedAt
      )
    } else if !backgroundWorkingSessions.isEmpty {
      mode = .backgroundWorking(sessions: backgroundWorkingSessions, startedAt: backgroundStartedAt)
    } else {
      mode = .hidden
    }

    return Self(
      mode: mode,
      displayedPhase: displayedPhase,
      backgroundWorkingSessions: backgroundWorkingSessions
    )
  }

  private static func waitingChildChips(
    parentId: String,
    orderedSessions: [HarnessStreamSessionSummary],
    sessionsById: [String: HarnessStreamSessionSummary],
    displayedWaits: [HarnessWait],
    liveProgressById: [String: HarnessSessionLiveProgress]
  ) -> [HarnessLiveSessionChip] {
    var childrenByParent: [String: [HarnessStreamSessionSummary]] = [:]
    for session in orderedSessions {
      if let pid = session.parentId {
        childrenByParent[pid, default: []].append(session)
      }
    }

    var includedIds: Set<String> = []
    var candidates: [HarnessStreamSessionSummary] = []

    var stack = childrenByParent[parentId] ?? []
    var visited: Set<String> = [parentId]
    while let current = stack.popLast() {
      guard visited.insert(current.id).inserted else { continue }
      if current.state.isActiveExecution, includedIds.insert(current.id).inserted {
        candidates.append(current)
      }
      if let nested = childrenByParent[current.id] {
        stack.append(contentsOf: nested)
      }
    }

    for wait in displayedWaits {
      guard case .child(let childId) = wait,
        let child = sessionsById[childId],
        includedIds.insert(child.id).inserted
      else { continue }
      candidates.append(child)
    }

    candidates.sort { lhs, rhs in
      let lhsWorking = lhs.state.isWorkingState
      let rhsWorking = rhs.state.isWorkingState
      if lhsWorking != rhsWorking { return lhsWorking }
      return lhs.seq < rhs.seq
    }

    return candidates.map { makeChip($0, progress: liveProgressById[$0.id]) }
  }

  private static func makeChip(
    _ session: HarnessStreamSessionSummary,
    progress: HarnessSessionLiveProgress?
  ) -> HarnessLiveSessionChip {
    let fallbackPhase: HarnessLivePhase =
      switch session.state {
      case .connecting: .connecting
      case .working: .waitingResponse
      case .waitingChild: .waitingChild
      case .waitingRecovery: .waitingRecovery
      case .done: .completed
      case .permission, .waitingUser, .waitingParent, .cancelled, .failed, .idle: .idle
      }
    return HarnessLiveSessionChip(
      id: session.id,
      parentId: session.parentId,
      role: session.role,
      kind: session.kind,
      model: session.model,
      state: session.state,
      phase: progress?.phase ?? fallbackPhase,
      tool: progress?.tool,
      turnStartedAt: progress?.turnStartedAt,
      isConnected: session.isConnected
    )
  }
}

extension HarnessStreamModel {
  /// 稼働系 5 状態（接続・作業・回復待ち・子待ち・親待ち）に該当するセッション ID 一覧（`seq` 昇順）。
  var workingSessionIds: [String] {
    sessions.filter { $0.state.isWorkingState }.map(\.id)
  }

  func syncAllLiveProgress() {
    guard isLive else {
      liveProgressById = [:]
      return
    }
    if let preview = previewSource {
      var mapped: [String: HarnessSessionLiveProgress] = [:]
      mapped.reserveCapacity(sessions.count)
      for session in sessions {
        mapped[session.id] = Self.previewDerivedProgress(
          for: session,
          pending: preview.pendingBySession[session.id] ?? [],
          entries: preview.entriesBySession[session.id] ?? [],
          turnStartedAt: preview.previewTurnStartedAt
        )
      }
      liveProgressById = mapped
      return
    }
    guard let hub = liveHub else {
      liveProgressById = [:]
      return
    }
    liveProgressById = Dictionary(
      uniqueKeysWithValues: hub.liveProgresses.map { ($0.sessionId, $0) }
    )
  }

  func handleLiveProgressChanged(_ progress: HarnessSessionLiveProgress) {
    guard isLive, liveProgressById[progress.sessionId] != progress else { return }
    liveProgressById[progress.sessionId] = progress
    rebuildLiveActivity()
  }

  func rebuildLiveActivity() {
    let sid = activeDisplayedSessionId
    let next = HarnessStreamLiveActivity.derive(
      .init(
        isLive: isLive,
        activeDisplayedSessionId: sid,
        sessions: sessions,
        inquiries: inquiries,
        displayedWaits: waits(for: sid),
        liveProgressById: liveProgressById,
        displayedThoughtExcerpt: displayedThoughtExcerpt(for: sid),
        isFreshConnecting: isFreshConnecting,
        connectingStartedAt: connectingStartedAt
      )
    )
    applyLiveActivity(next)
  }

  func pendingEntries(for sessionId: String) -> [HarnessPendingEntry] {
    if let preview = previewSource {
      return preview.pendingBySession[sessionId] ?? []
    }
    return liveHub?.pendingEntries(forSession: sessionId) ?? []
  }

  func waits(for sessionId: String) -> [HarnessWait] {
    if let preview = previewSource {
      return preview.waitsBySession[sessionId] ?? []
    }
    return liveHub?.sessionSnapshot(id: sessionId)?.waits ?? []
  }

  private func displayedThoughtExcerpt(for sessionId: String) -> String? {
    guard liveProgressById[sessionId]?.phase == .thinking else { return nil }
    if let preview = previewSource {
      let pending = preview.pendingBySession[sessionId] ?? []
      for entry in pending.reversed() {
        if case .thought(let text) = entry {
          return HarnessTranscript.extractThoughtExcerpt(from: text)
        }
      }
      return nil
    }
    return liveHub?.liveThoughtExcerpt(forSession: sessionId)
  }

  private static func previewDerivedProgress(
    for session: HarnessStreamSessionSummary,
    pending: [HarnessPendingEntry],
    entries: [HarnessEntry],
    turnStartedAt: Date?
  ) -> HarnessSessionLiveProgress {
    let phase: HarnessLivePhase
    var tool: HarnessLiveToolDetail?
    switch session.state {
    case .connecting:
      phase = .connecting
    case .working:
      if pending.contains(where: { if case .message = $0 { true } else { false } }) {
        phase = .streaming
      } else if let lastTool = pending.last(where: { if case .tool = $0 { true } else { false } }),
        case .tool(let entry) = lastTool
      {
        phase = .runningTool
        tool = entry.liveDetail
      } else if pending.contains(where: { if case .thought = $0 { true } else { false } }) {
        phase = .thinking
      } else {
        phase = .waitingResponse
      }
    case .waitingChild:
      phase = .waitingChild
    case .waitingRecovery:
      phase = .waitingRecovery
    case .done:
      phase = .completed
    case .idle:
      if case .outcome(.completed) = lastBoundary(in: entries) {
        phase = .completed
      } else {
        phase = .idle
      }
    case .permission, .waitingUser, .waitingParent, .cancelled, .failed:
      phase = .idle
    }
    return HarnessSessionLiveProgress(
      sessionId: session.id,
      phase: phase,
      tool: tool,
      turnStartedAt: phase.tracksElapsedTime ? turnStartedAt : nil
    )
  }

  private static func lastBoundary(in entries: [HarnessEntry]) -> HarnessBoundary? {
    for entry in entries.reversed() {
      switch entry {
      case .outcome(let outcome): return .outcome(outcome)
      case .cancelled(let cause, let waits): return .cancelled(cause: cause, waits: waits)
      default: continue
      }
    }
    return nil
  }
}
