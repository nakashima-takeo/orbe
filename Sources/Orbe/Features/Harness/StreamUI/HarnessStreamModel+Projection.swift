import Foundation

/// `HarnessStreamModel` の状態投影・確定／進行中分離更新・分離キャッシュ・パンくず算出。
extension HarnessStreamModel {
  func reloadAll() {
    let before = captureRuntimeSyncBefore()
    if let preview = previewSource {
      screenMode = preview.screenMode
      sessions = preview.sessions.sorted { $0.seq < $1.seq }
      inquiries = preview.inquiries
      applyRuntimeFlagsAndChildModels()
      _ = resetInspectedSessionIfMissing()
      pendingMarkdownSlot = nil
      syncAllLiveProgress()
      rebuildDisplayedSession()
      finishRuntimeSync(from: before)
      return
    }
    guard let body = boundBody, !body.isClosed else {
      applyRuntimeFlagsAndChildModels()
      clearStreamContent()
      finishRuntimeSync(from: before)
      return
    }
    screenMode = deriveScreenMode(from: body)
    sessions = deriveSessions(from: body)
    inquiries = liveHub?.inquiries ?? []
    applyRuntimeFlagsAndChildModels()
    _ = resetInspectedSessionIfMissing()
    pendingMarkdownSlot = nil
    syncAllLiveProgress()
    if screenMode.isStream {
      rebuildDisplayedSession()
    } else {
      clearStreamContent()
    }
    finishRuntimeSync(from: before)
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
    case .sessionsChanged:
      if let body = boundBody { sessions = deriveSessions(from: body) }
      resetInspectedSessionIfMissing()
      rebuildDisplayedMetaAndBreadcrumbs()
      rebuildCommittedForDisplayedSession()
      syncRuntimeSnapshot()
    case .inquiriesChanged:
      inquiries = liveHub?.inquiries ?? []
      rebuildCommittedForDisplayedSession()
      syncRuntimeSnapshot()
    case .unreadCompletionChanged, .titleChanged, .fatal:
      break
    }
  }

  func rebuildDisplayedSession() {
    lastProjectedPendingEntries = nil
    rebuildDisplayedMetaAndBreadcrumbs()
    rebuildCommittedForDisplayedSession()
    rebuildLiveActivity()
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
      projectPending(pending, for: sid)
    }
    rebuildDisplayedItems()
  }

  /// 進行中投影だけを作り直す（確定キャッシュは参照しない）。生の進行中配列が前回投影と同じなら何もしない。
  @discardableResult
  func rebuildPendingForDisplayedSession() -> Bool {
    let sid = activeDisplayedSessionId
    let pending = pendingEntries(for: sid)
    guard pending != lastProjectedPendingEntries else { return false }
    projectPending(pending, for: sid)
    rebuildDisplayedItems()
    return true
  }

  /// 確定末尾と進行中先頭を合成して単一表示列を差し替える。除去・置換される選択可能サブツリーがあれば
  /// 差し替え直前にストリーム内の焦点を退避し、可視追跡は残存するアイテム ID だけに絞る。
  func rebuildDisplayedItems() {
    let sid = activeDisplayedSessionId
    let composed = HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committedProjection, pending: pendingProjection)
    if HarnessStreamEntryMapper.needsStreamFocusEvacuation(
      previous: displayedItems, next: composed.items,
      isExpanded: { isLogExpanded($0, in: sid) })
    {
      evacuateOtherInStream()
    }
    streamingMessageItemId = composed.streamingMessageItemId
    if displayedItems != composed.items {
      displayedItems = composed.items
    }
    scrollTracker(for: sid).visibleItemIDs.formIntersection(composed.items.map(\.id))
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
        hasPendingItems: !pendingProjection.segments.isEmpty))
    turnSpine.update(sessionId: sid, items: items)
    syncActiveTurnIndex()
  }

  private func projectPending(_ pending: [HarnessPendingEntry], for sessionId: String) {
    lastProjectedPendingEntries = pending
    guard !pending.isEmpty else {
      pendingProjection = .empty
      pendingMarkdownSlot = nil
      return
    }
    pendingProjection = HarnessStreamEntryMapper.mapPending(
      pending, context: makePendingMappingContext(for: sessionId))
  }

  private func clearStreamContent() {
    displayedSessionMeta = nil
    displayedItems = []
    displayedTurnAnchorIDs = []
    committedProjection = .empty
    pendingProjection = .empty
    lastProjectedPendingEntries = nil
    streamingMessageItemId = nil
    breadcrumbs = []
    liveProgressById = [:]
    applyLiveActivity(.hidden)
    pendingMarkdownSlot = nil
    clearCurrentSessionReuseTables()
    for tracker in scrollTrackers.values {
      tracker.isNearBottom = nil
    }
    turnSpine.clear()
  }

  private func rebuildDisplayedMetaAndBreadcrumbs() {
    let sid = activeDisplayedSessionId
    let sessionsById = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    if let current = sessionsById[sid] {
      displayedSessionMeta = HarnessSessionMeta(
        sessionId: current.id,
        role: current.role,
        kind: current.kind,
        model: current.model,
        repoName: resolvedRepoName()
      )
    } else {
      displayedSessionMeta = nil
    }
    breadcrumbs = buildBreadcrumbs(activeId: sid, sessionsById: sessionsById)
  }

  private func buildBreadcrumbs(
    activeId: String,
    sessionsById: [String: HarnessStreamSessionSummary]
  ) -> [HarnessBreadcrumbCrumb] {
    guard inspectedSessionId != nil, let leaf = sessionsById[activeId] else { return [] }
    var chain: [HarnessStreamSessionSummary] = []
    var visited: Set<String> = []
    var cursor: HarnessStreamSessionSummary? = leaf
    while let node = cursor, visited.insert(node.id).inserted {
      chain.append(node)
      cursor = node.parentId.flatMap { sessionsById[$0] }
    }
    chain.reverse()
    return chain.enumerated().map { idx, node in
      let isCurrent = idx == chain.count - 1
      let isRoot = node.id == rootSessionId || node.parentId == nil
      let label: HarnessDisplayText =
        isRoot
        ? .joined(separator: " ", [.raw(node.id), .key(.harnessBreadcrumbRootLabel)])
        : .raw(node.role.map { "\(node.id) \($0)" } ?? node.id)
      let meta: String? =
        isCurrent
        ? "\(node.kind.rawValue)\(node.model.map { " / \($0)" } ?? "")" : nil
      return HarnessBreadcrumbCrumb(
        id: node.id,
        targetSessionId: isRoot ? nil : node.id,
        label: label,
        meta: meta,
        state: node.state,
        isSuspended: node.isSuspended,
        isCurrent: isCurrent
      )
    }
  }

  private func autoScrollToBottomIfPinned(in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    guard tracker.isPinnedToBottom else { return }
    if let tailId = displayedItems.last?.id {
      tracker.lastJumpedTurnIndex = nil
      requestScroll(to: tailId, anchor: .bottom, animated: false, in: sessionId)
      syncActiveTurnIndex()
    }
  }

  private func deriveScreenMode(from body: HarnessTabBody) -> HarnessStreamScreenMode {
    switch body.binding {
    case .dormant:
      return .statePanel(.dormant)
    case .fresh(let failure):
      if body.isConnecting {
        return .statePanel(.connecting(pendingFirstInput: body.pendingFirstInput))
      }
      switch failure {
      case nil:
        return .statePanel(.freshDisconnected(pendingFirstInput: body.pendingFirstInput))
      case .adapterNotInstalled(let kind):
        return .statePanel(
          .adapterMissing(kind: kind, pendingFirstInput: body.pendingFirstInput))
      case .adapterSetupRequired(let kind, let message):
        return .statePanel(
          .adapterSetupRequired(
            kind: kind, message: message, pendingFirstInput: body.pendingFirstInput))
      case .other(let message):
        return .statePanel(
          .connectFailed(message: message, pendingFirstInput: body.pendingFirstInput))
      }
    case .saved(_, let failure):
      return .stream(banner: savedBanner(isConnecting: body.isConnecting, failure: failure))
    case .live:
      return .stream(banner: nil)
    case .failed(let reason, let snapshot):
      if snapshot != nil {
        let message: HarnessDisplayText =
          reason.hasPrefix("ACP プロセス")
          ? .raw(reason)
          : .formatString(.harnessBannerFatal, reason)
        return .stream(
          banner: HarnessStreamBanner(
            tone: .danger,
            isConnecting: false,
            message: message,
            primaryAction: .reconnect,
            secondaryAction: nil
          ))
      }
      return .statePanel(.fatal(reason: reason))
    case .unavailable(let reason):
      return .statePanel(.unavailable(reason))
    }
  }

  private func savedBanner(
    isConnecting: Bool,
    failure: HarnessConnectFailure?
  ) -> HarnessStreamBanner {
    if isConnecting {
      return HarnessStreamBanner(
        tone: .neutral, isConnecting: true, message: .key(.harnessBannerResuming),
        primaryAction: nil, secondaryAction: nil)
    }
    switch failure {
    case nil:
      return HarnessStreamBanner(
        tone: .neutral, isConnecting: false, message: .key(.harnessBannerSavedDisconnected),
        primaryAction: .reconnect, secondaryAction: nil)
    case .adapterNotInstalled(let kind):
      let message: HarnessDisplayText =
        kind.map { .formatString(.harnessBannerAdapterMissingKind, $0.rawValue) }
        ?? .key(.harnessBannerAdapterMissingAll)
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false, message: message,
        primaryAction: .configureAdapter(kind), secondaryAction: .retryConnect)
    case .adapterSetupRequired(let kind, let detail):
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false, message: .raw(detail),
        primaryAction: .configureAdapter(kind), secondaryAction: .retryConnect)
    case .other(let detail):
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false,
        message: .formatString(.harnessBannerResumeFailed, detail),
        primaryAction: .retryConnect, secondaryAction: nil)
    }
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

  private func resolvedRepoName() -> String {
    let path = resolvedCwdPath()
    let name = URL(fileURLWithPath: path).lastPathComponent
    return name.isEmpty ? path : name
  }
}
