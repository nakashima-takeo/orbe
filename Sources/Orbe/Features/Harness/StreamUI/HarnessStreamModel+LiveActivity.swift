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
    var isFreshConnecting = false
    var connectingStartedAt: Date?
    var isRewindSubmitted = false
    var isApplyingNextTurnModel = false
    var isRootTurnRunning = false
  }

  static func derive(_ input: Input) -> Self {
    if input.isFreshConnecting {
      return Self(
        mode: .active(
          phase: .connecting, tool: nil, thoughtExcerpt: nil,
          startedAt: input.connectingStartedAt),
        displayedPhase: .connecting)
    }
    guard input.isLive else { return .hidden }
    if input.isRewindSubmitted {
      return Self(
        mode: .active(
          phase: .waitingResponse, tool: nil, thoughtExcerpt: nil, startedAt: nil),
        displayedPhase: .waitingResponse)
    }

    let orderedSessions = input.sessions.sorted { $0.seq < $1.seq }
    let sessionsById = Dictionary(uniqueKeysWithValues: orderedSessions.map { ($0.id, $0) })
    let displayedProgress = input.liveProgressById[input.activeDisplayedSessionId]
    let displayedSummary = sessionsById[input.activeDisplayedSessionId]
    let awaitsModelSwitch =
      input.isApplyingNextTurnModel && !input.isRootTurnRunning
      && displayedSummary?.parentId == nil
    let displayedPhase = awaitsModelSwitch ? .idle : displayedProgress?.phase ?? .idle

    let mode: Mode
    if !input.inquiries.isEmpty {
      mode = .hidden
    } else if displayedSummary?.state == .waitingChild {
      let children = waitingChildRefs(
        parentId: input.activeDisplayedSessionId,
        orderedSessions: orderedSessions,
        sessionsById: sessionsById,
        displayedWaits: input.displayedWaits
      )
      mode = .waitingChildren(children: children, startedAt: displayedProgress?.turnStartedAt)
    } else if displayedPhase.isActive {
      let thoughtExcerpt = displayedPhase == .thinking ? input.displayedThoughtExcerpt : nil
      mode = .active(
        phase: displayedPhase,
        tool: displayedProgress?.tool,
        thoughtExcerpt: thoughtExcerpt,
        startedAt: displayedProgress?.turnStartedAt
      )
    } else {
      let backgroundWorkingSessions = orderedSessions.filter { session in
        session.id != input.activeDisplayedSessionId && session.state.isActiveExecution
      }
      if !backgroundWorkingSessions.isEmpty {
        mode = .backgroundWorking(
          sessions: backgroundWorkingSessions.map(HarnessLiveSessionRef.init),
          startedAt: backgroundWorkingSessions.compactMap {
            input.liveProgressById[$0.id]?.turnStartedAt
          }.min()
        )
      } else {
        mode = .hidden
      }
    }

    return Self(
      mode: mode,
      displayedPhase: displayedPhase
    )
  }

  private static func waitingChildRefs(
    parentId: String,
    orderedSessions: [HarnessStreamSessionSummary],
    sessionsById: [String: HarnessStreamSessionSummary],
    displayedWaits: [HarnessWait]
  ) -> [HarnessLiveSessionRef] {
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
        child.state.isWorkingState,
        includedIds.insert(child.id).inserted
      else { continue }
      candidates.append(child)
    }

    candidates.sort { $0.seq < $1.seq }
    return candidates.map(HarnessLiveSessionRef.init)
  }
}

extension HarnessStreamModel {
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

  func rebuildLiveActivity(allowsAutoScrollOnAppear: Bool = true) {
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
        connectingStartedAt: connectingStartedAt,
        isRewindSubmitted: rewindSubmission != nil,
        isApplyingNextTurnModel: nextTurnModel?.phase == .applying,
        isRootTurnRunning: previewSource?.isRootTurnRunning ?? (liveHub?.rootSession.turn != nil)
      )
    )
    applyLiveActivity(next, allowsAutoScrollOnAppear: allowsAutoScrollOnAppear)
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
      if case .outcome(.completed) = entries.lastBoundary {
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
}
