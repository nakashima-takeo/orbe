import Foundation

extension HarnessStreamModel {
  func reloadAll(recoveredUnsentFirstInput: HarnessHumanInput? = nil) {
    let before = captureRuntimeSyncBefore()
    let wasFreshConnecting = isFreshConnecting
    if let preview = previewSource {
      screenMode = preview.screenMode
      applyFreshState(
        presentation: preview.draftPresentation, isConnecting: preview.isFreshConnecting,
        isFailure: preview.isFreshFailure, pendingFirstInput: preview.pendingFirstInput,
        failedFirstInput: recoveredUnsentFirstInput ?? failedFreshInput)
      sessions = preview.sessions.sorted { $0.seq < $1.seq }
      rootExhaustedStop = preview.rootExhaustedStop
      inquiries = preview.inquiries
      trustPrompt.sync(request: preview.trustRequest)
      applyRuntimeFlagsAndChildModels()
      applyRecoveredUnsentFirstInput(recoveredUnsentFirstInput)
      _ = resetInspectedSessionIfMissing()
      pendingMarkdownSlot = nil
      syncAllLiveProgress()
      if screenMode.isStream {
        rebuildDisplayedSession()
        if !wasFreshConnecting, isFreshConnecting {
          scrollToBottom(in: rootSessionId)
        }
      } else {
        clearStreamContent()
      }
      refreshWorkingLocation()
      finishRuntimeSync(from: before)
      return
    }
    guard let body = boundBody, !body.isClosed else {
      applyFreshState(
        presentation: nil, isConnecting: false, isFailure: false, pendingFirstInput: nil,
        failedFirstInput: nil)
      trustPrompt.sync(request: nil)
      applyRuntimeFlagsAndChildModels()
      clearStreamContent()
      finishRuntimeSync(from: before)
      return
    }
    screenMode = deriveScreenMode(from: body)
    applyFreshState(from: body)
    sessions = deriveSessions(from: body)
    rootExhaustedStop = liveHub?.rootExhaustedStopBanner
    inquiries = liveHub?.inquiries ?? []
    trustPrompt.sync(request: deriveTrustRequest(from: body))
    applyRuntimeFlagsAndChildModels()
    applyRecoveredUnsentFirstInput(recoveredUnsentFirstInput)
    _ = resetInspectedSessionIfMissing()
    pendingMarkdownSlot = nil
    syncAllLiveProgress()
    if screenMode.isStream {
      rebuildDisplayedSession()
      if !wasFreshConnecting, isFreshConnecting {
        scrollToBottom(in: rootSessionId)
      }
    } else {
      clearStreamContent()
    }
    refreshWorkingLocation()
    finishRuntimeSync(from: before)
  }

  func handleBodyChange(_ change: HarnessTabBody.Change) {
    switch change {
    case .bodyChanged(let recoveredUnsentFirstInput):
      reloadAll(recoveredUnsentFirstInput: recoveredUnsentFirstInput)
      if isDraft { finishLeavingHome() }
    case .hubEvent(let event):
      handleHubEvent(event)
    case .draftLoaded(let draft):
      if let draft { composer.loadPersistedDraft(draft) }
      boundBody?.pendingDraftRestoration.remove(.composer)
    case .firstInputResent(let input):
      clearComposerAfterFreshStart(of: input)
    }
  }

  func handleHubEvent(_ event: HarnessHubEvent) {
    switch event {
    case .entriesAppended(let sessionId, _):
      guard sessionId == activeDisplayedSessionId else { return }
      rebuildCommittedForDisplayedSession()
      autoScrollToBottomIfPinned(in: sessionId)
    case .pendingChanged(let sessionId):
      guard sessionId == activeDisplayedSessionId else { return }
      let changed = rebuildPendingForDisplayedSession()
      if liveProgressById[sessionId]?.phase == .thinking {
        rebuildLiveActivity()
      }
      if changed {
        autoScrollToBottomIfPinned(in: sessionId)
      }
    case .liveProgressChanged(let progress):
      handleLiveProgressChanged(progress)
    case .contextUsageChanged(let sessionId, let usage):
      applyContextUsageChange(sessionId: sessionId, usage: usage)
    case .sessionsChanged:
      let previouslyWorking = Set(workingSessionIds)
      if let body = boundBody { sessions = deriveSessions(from: body) }
      rootExhaustedStop = liveHub?.rootExhaustedStopBanner
      if !previouslyWorking.subtracting(workingSessionIds).isEmpty {
        refreshWorkingLocation()
      }
      let didResetSession = resetInspectedSessionIfMissing()
      rebuildBreadcrumbs()
      rebuildCommittedForDisplayedSession()
      syncDisplayedContextUsage()
      syncRuntimeSnapshot(allowsLiveAppearAutoScroll: !didResetSession)
    case .inquiriesChanged:
      inquiries = liveHub?.inquiries ?? []
      syncRuntimeSnapshot()
    case .recoveredInput(let recovered):
      restoreUndelivered(recovered)
    case .unreadCompletionChanged, .titleChanged, .fatal:
      break
    }
  }

  func rebuildDisplayedSession() {
    hostView?.clearHoveredLink()
    lastProjectedPendingEntries = nil
    rebuildBreadcrumbs()
    rebuildCommittedForDisplayedSession()
    rebuildLiveActivity(allowsAutoScrollOnAppear: false)
    syncDisplayedContextUsage()
  }

  func rebuildCommittedForDisplayedSession() {
    let sid = activeDisplayedSessionId
    let rawEntries = committedEntries(for: sid)
    let collector = CommittedReuseCollector(
      previousMarkdown: currentSessionMarkdownReuse,
      previousDiff: currentSessionDiffReuse
    )
    let context = makeCommittedMappingContext(for: sid, collector: collector)
    committedProjection = HarnessStreamEntryMapper.mapCommitted(
      rawEntries, context: context, previousBodies: expandedLogBodies(in: sid))
    currentSessionMarkdownReuse = collector.nextMarkdown
    currentSessionDiffReuse = collector.nextDiff
    displayedTurnAnchorIDs = committedProjection.turnAnchorIDs
    let pending = pendingEntries(for: sid)
    if pending != lastProjectedPendingEntries {
      projectPending(pending)
    }
    rebuildDisplayedItems()
  }

  private func expandedLogBodies(in sessionId: String) -> [String: HarnessStreamLogItem.Body] {
    var bodies: [String: HarnessStreamLogItem.Body] = [:]
    for item in displayedItems {
      switch item.kind {
      case .log(let log) where log.isExpandable && isLogExpanded(log.id, in: sessionId):
        bodies[log.id] = log.body
      case .workGroup(let group) where group.isExpandable && isLogExpanded(group.id, in: sessionId):
        for step in group.steps
        where step.log.isExpandable
          && (group.usesSingleStepDirectBody || isLogExpanded(step.id, in: sessionId))
        {
          bodies[step.id] = step.log.body
        }
      default:
        continue
      }
    }
    return bodies
  }

  @discardableResult
  func rebuildPendingForDisplayedSession() -> Bool {
    let sid = activeDisplayedSessionId
    let pending = pendingEntries(for: sid)
    guard pending != lastProjectedPendingEntries else { return false }
    let previousProjection = pendingProjection
    let hadPending = !(lastProjectedPendingEntries ?? []).isEmpty
    projectPending(pending)
    if pendingProjection != previousProjection {
      rebuildDisplayedItems()
      return true
    }
    if hadPending != !pending.isEmpty {
      syncTurnSpine()
    }
    return false
  }

  func rebuildDisplayedItems() {
    let sid = activeDisplayedSessionId
    let composed = HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committedProjection, pending: pendingProjection)
    let isRunning = liveHub?.hasRunningTurn ?? hasRunningTurn
    let keepsInFlightInput =
      isFreshConnecting
      || (isLive && isRunning && committedProjection.turnAnchorIDs.isEmpty)
    if !keepsInFlightInput {
      inFlightFreshFirstInput = nil
    }
    var items = composed.items
    if sid == rootSessionId, let inFlight = inFlightFreshFirstInput {
      items.append(
        HarnessStreamItem(
          id: Self.freshPendingInputItemId, turnIndex: nil, isTurnAnchor: false,
          kind: .userTurn(skill: nil, text: inFlight)))
    }
    let removal = HarnessStreamEntryMapper.removedFocusTargets(
      previous: displayedItems, next: items,
      isExpanded: { isLogExpanded($0, in: sid) })
    if !removal.isEmpty {
      evacuateOtherInStream(removing: removal)
    }
    streamingMessageItemId = composed.streamingMessageItemId
    if displayedItems != items {
      displayedItems = items
      search.setNeedsSearch()
    }
    scrollTracker(for: sid).visibleItemIDs.formIntersection(items.map(\.id))
    syncTurnSpine()
  }

  func syncTurnSpine() {
    let sid = activeDisplayedSessionId
    let items = HarnessTurnSpineBuilder.build(
      records: committedProjection.turnRecords,
      displayedItems: displayedItems,
      live: HarnessTurnSpineBuilder.LiveContext(
        isLive: isLive,
        sessionId: sid,
        sessions: sessions,
        inquiries: inquiries,
        hasPendingItems: !(lastProjectedPendingEntries ?? []).isEmpty))
    turnSpine.update(sessionId: sid, items: items)
    syncActiveTurnIndex()
  }

  private func projectPending(_ pending: [HarnessPendingEntry]) {
    lastProjectedPendingEntries = pending
    guard !pending.isEmpty else {
      pendingProjection = .empty
      pendingMarkdownSlot = nil
      return
    }
    pendingProjection = HarnessStreamEntryMapper.mapPending(
      pending, markdownBlocks: { pendingMarkdownBlocks(for: $0) })
  }

  private func clearStreamContent() {
    closeSearch()
    hostView?.clearHoveredLink()
    inFlightFreshFirstInput = nil
    displayedItems = []
    displayedTurnAnchorIDs = []
    committedProjection = .empty
    pendingProjection = .empty
    lastProjectedPendingEntries = nil
    streamingMessageItemId = nil
    breadcrumbs = []
    liveProgressById = [:]
    applyLiveActivity(.hidden, allowsAutoScrollOnAppear: false)
    pendingMarkdownSlot = nil
    clearCurrentSessionReuseTables()
    setDisplayedContextUsage(nil)
    for sid in sessionStates.keys {
      sessionStates[sid]?.scrollRequest = nil
      sessionStates[sid]?.layoutSettleRequest = nil
    }
    for tracker in scrollTrackers.values {
      tracker.resetForStreamClear()
    }
    turnSpine.clear()
  }

  private func rebuildBreadcrumbs() {
    let sid = activeDisplayedSessionId
    breadcrumbs = buildBreadcrumbs(activeId: sid, sessions: sessions)
  }

  private func buildBreadcrumbs(
    activeId: String,
    sessions: [HarnessStreamSessionSummary]
  ) -> [HarnessBreadcrumbCrumb] {
    let sessionsById = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    guard inspectedSessionId != nil, let leaf = sessionsById[activeId] else { return [] }
    let disambiguationIds = HarnessSessionPresentation.disambiguationIds(for: sessions)
    var chain: [HarnessStreamSessionSummary] = []
    var visited: Set<String> = []
    var cursor: HarnessStreamSessionSummary? = leaf
    while let node = cursor, visited.insert(node.id).inserted {
      chain.append(node)
      cursor = node.parentId.flatMap { sessionsById[$0] }
    }
    chain.reverse()
    var result = chain.enumerated().map { idx, node in
      let isCurrent = idx == chain.count - 1
      let isRoot = node.isRoot
      let label: HarnessDisplayText =
        isRoot
        ? .key(.harnessBreadcrumbRootLabel)
        : .raw(HarnessSessionPresentation.nonRootDisplayName(id: node.id, agent: node.agent))
      return HarnessBreadcrumbCrumb(
        id: node.id,
        targetSessionId: isRoot ? nil : node.id,
        label: label,
        disambiguationId: disambiguationIds[node.id],
        modelPair: isCurrent
          ? .modelPair(kind: node.kind, model: node.model, effort: node.effort) : nil,
        isCurrent: isCurrent
      )
    }
    if let first = result.first, first.id != rootSessionId {
      result.insert(
        HarnessBreadcrumbCrumb(
          id: rootSessionId,
          targetSessionId: nil,
          label: .key(.harnessBreadcrumbRootLabel),
          modelPair: nil,
          isCurrent: false
        ),
        at: 0
      )
    }
    return result
  }

  private func deriveSessions(from body: HarnessTabBody) -> [HarnessStreamSessionSummary] {
    let list: [HarnessStreamSessionSummary]
    switch body.binding {
    case .live(let hub):
      list = hub.sessions.map(HarnessStreamSessionSummary.init(live:))
    case .saved(let saved, _), .awaitingJob(let saved):
      list = saved.sessions.map(HarnessStreamSessionSummary.init(saved:))
    case .failed:
      list = body.lastFatalSnapshot?.sessions.map(HarnessStreamSessionSummary.init(frozen:)) ?? []
    case .dormant, .fresh, .unavailable:
      list = []
    }
    return list.sorted { $0.seq < $1.seq }
  }

  private func committedEntries(for sessionId: String) -> [HarnessEntry] {
    if let preview = previewSource {
      return preview.entriesBySession[sessionId] ?? []
    }
    guard let body = boundBody else { return [] }
    switch body.binding {
    case .live(let hub):
      return hub.entries(forSession: sessionId, applyingToolContents: false)
    case .saved(let saved, _), .awaitingJob(let saved):
      return saved.sessions.first { $0.id == sessionId }?.entries ?? []
    case .failed:
      return body.lastFatalSnapshot?.sessions.first { $0.id == sessionId }?.entries ?? []
    case .dormant, .fresh, .unavailable:
      return []
    }
  }
}
