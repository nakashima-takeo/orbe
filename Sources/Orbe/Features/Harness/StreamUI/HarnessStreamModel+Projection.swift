import Foundation

/// `HarnessStreamModel` の状態投影・確定／進行中分離更新・分離キャッシュ・パンくず算出。
extension HarnessStreamModel {
  /// 全状態を投影し直す。`recoveredUnsentFirstInput` は接続の失敗・中断で戻った未送信の初回入力で、
  /// 同じ投影の中で出どころへ戻す（画面モードの切替と入力の内容を同一ターンで揃える）。
  func reloadAll(recoveredUnsentFirstInput: HarnessHumanInput? = nil) {
    let before = captureRuntimeSyncBefore()
    let wasFreshConnecting = isFreshConnecting
    if let preview = previewSource {
      screenMode = preview.screenMode
      applyFreshState(
        presentation: preview.draftPresentation, isConnecting: preview.isFreshConnecting,
        isFailure: preview.isFreshFailure, pendingFirstInput: preview.pendingFirstInput)
      sessions = preview.sessions.sorted { $0.seq < $1.seq }
      rootExhaustedStop = preview.rootExhaustedStop
      inquiries = preview.inquiries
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
        presentation: nil, isConnecting: false, isFailure: false, pendingFirstInput: nil)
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
    boundBody?.hostView.clearHoveredLink()
    lastProjectedPendingEntries = nil
    rebuildBreadcrumbs()
    rebuildCommittedForDisplayedSession()
    rebuildLiveActivity(allowsAutoScrollOnAppear: false)
    syncDisplayedContextUsage()
  }

  /// 確定投影を作り直す。確定と進行中は 2 段で通知されるため、生の進行中配列が前回投影から変わっていれば
  /// ここで同期して投影し、確定（新）と進行中（旧）の異世代を合成しない。
  func rebuildCommittedForDisplayedSession() {
    let sid = activeDisplayedSessionId
    let rawEntries = committedEntries(for: sid)
    let collector = CommittedReuseCollector(
      previousMarkdown: currentSessionMarkdownReuse,
      previousDiff: currentSessionDiffReuse
    )
    let context = makeCommittedMappingContext(for: sid, collector: collector)
    committedProjection = HarnessStreamEntryMapper.mapCommitted(rawEntries, context: context)
    currentSessionMarkdownReuse = collector.nextMarkdown
    currentSessionDiffReuse = collector.nextDiff
    displayedTurnAnchorIDs = committedProjection.turnAnchorIDs
    let pending = pendingEntries(for: sid)
    if pending != lastProjectedPendingEntries {
      projectPending(pending)
    }
    rebuildDisplayedItems()
  }

  /// 進行中投影だけを作り直す（確定キャッシュは参照しない）。進行中回答に変化が無いツール／思考チャンク更新では
  /// 表示列差し替えもスクロール要求も行わず、生の進行中配列の空／非空が反転したときだけ発言ジャンプバーを同期する。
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

  /// 確定末尾と進行中先頭を合成して単一表示列を差し替える。除去・置換される選択可能サブツリーがあれば
  /// 差し替え直前にストリーム内の焦点を退避し、可視追跡は残存するアイテム ID だけに絞る。
  /// 初回接続中から本物の発話が届くまでは、送った初回入力を仮の発話カードとして末尾へ合成する。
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
    if HarnessStreamEntryMapper.needsStreamFocusEvacuation(
      previous: displayedItems, next: items,
      isExpanded: { isLogExpanded($0, in: sid) })
    {
      evacuateOtherInStream()
    }
    streamingMessageItemId = composed.streamingMessageItemId
    if displayedItems != items {
      displayedItems = items
      search.setNeedsSearch()
    }
    scrollTracker(for: sid).visibleItemIDs.formIntersection(items.map(\.id))
    syncTurnSpine()
  }

  /// 確定ターンメタ・表示列・ライブ状態から発言ジャンプバーのターン一覧と現在ターンを同期する。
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
    boundBody?.hostView.clearHoveredLink()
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
        : .raw(HarnessSessionPresentation.nonRootDisplayName(id: node.id, role: node.role))
      return HarnessBreadcrumbCrumb(
        id: node.id,
        targetSessionId: isRoot ? nil : node.id,
        label: label,
        disambiguationId: disambiguationIds[node.id],
        modelPair: isCurrent ? .modelPair(kind: node.kind, model: node.model) : nil,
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
    case .saved(let saved, _):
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
    case .saved(let saved, _):
      return saved.sessions.first { $0.id == sessionId }?.entries ?? []
    case .failed:
      return body.lastFatalSnapshot?.sessions.first { $0.id == sessionId }?.entries ?? []
    case .dormant, .fresh, .unavailable:
      return []
    }
  }
}
