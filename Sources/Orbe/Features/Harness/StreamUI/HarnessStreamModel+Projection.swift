import Foundation

/// `HarnessStreamModel` の状態投影・確定／進行中分離更新・分離キャッシュ・パンくず算出。
extension HarnessStreamModel {
  func reloadAll() {
    if let preview = previewSource {
      screenMode = preview.screenMode
      sessions = preview.sessions.sorted { $0.seq < $1.seq }
      inquiries = preview.inquiries
      resetInspectedSessionIfMissing()
      pendingMarkdownSlot = nil
      rebuildDisplayedSession()
      return
    }
    guard let body = boundBody else {
      clearStreamContent()
      return
    }
    screenMode = deriveScreenMode(from: body)
    sessions = deriveSessions(from: body)
    inquiries = liveHub?.inquiries ?? []
    resetInspectedSessionIfMissing()
    pendingMarkdownSlot = nil
    if case .stream = screenMode {
      rebuildDisplayedSession()
    } else {
      clearStreamContent()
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
      rebuildPendingForDisplayedSession()
      autoScrollToBottomIfPinned(in: sessionId)
    case .sessionsChanged:
      if let body = boundBody { sessions = deriveSessions(from: body) }
      resetInspectedSessionIfMissing()
      rebuildDisplayedMetaAndBreadcrumbs()
      rebuildCommittedForDisplayedSession()
    case .inquiriesChanged:
      inquiries = liveHub?.inquiries ?? []
      rebuildCommittedForDisplayedSession()
    case .unreadCompletionChanged, .titleChanged, .fatal:
      break
    }
  }

  func rebuildDisplayedSession() {
    rebuildDisplayedMetaAndBreadcrumbs()
    rebuildCommittedForDisplayedSession()
    rebuildPendingForDisplayedSession()
  }

  func rebuildCommittedForDisplayedSession() {
    let sid = activeDisplayedSessionId
    let rawEntries = committedEntries(for: sid)
    let context = makeMappingContext(for: sid, useCommittedCaches: true)
    let projection = HarnessStreamEntryMapper.mapCommitted(rawEntries, context: context)
    displayedCommittedItems = projection.items
    displayedTurnAnchorIDs = projection.turnAnchorIDs
  }

  func rebuildPendingForDisplayedSession() {
    let sid = activeDisplayedSessionId
    let pending = pendingEntries(for: sid)
    if pending.isEmpty {
      displayedPendingItems = []
      pendingMarkdownSlot = nil
      return
    }
    let context = makeMappingContext(for: sid, useCommittedCaches: false)
    displayedPendingItems = HarnessStreamEntryMapper.mapPending(pending, context: context)
  }

  private func clearStreamContent() {
    displayedSessionMeta = nil
    displayedCommittedItems = []
    displayedPendingItems = []
    displayedTurnAnchorIDs = []
    breadcrumbs = []
    pendingMarkdownSlot = nil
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
        isSuspended: isCurrent && !node.isConnected,
        isCurrent: isCurrent
      )
    }
  }

  private func makeMappingContext(
    for sessionId: String,
    useCommittedCaches: Bool
  ) -> HarnessStreamEntryMapper.Context {
    let sessionsById = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    let isRoot = sessionsById[sessionId]?.parentId == nil
    return HarnessStreamEntryMapper.Context(
      sessionId: sessionId,
      isRootSession: isRoot,
      sessionsById: sessionsById,
      activeGroups: activeGroups(forParent: sessionId),
      activeInquiries: inquiries,
      sessionWaits: waits(for: sessionId),
      markdownBlocks: { [weak self] text in
        guard let self else { return [] }
        return useCommittedCaches
          ? self.committedMarkdownBlocks(for: text)
          : self.pendingMarkdownBlocks(for: text)
      },
      diffResult: { [weak self] oldText, newText in
        guard let self else { return .empty }
        return useCommittedCaches
          ? self.committedDiff(oldText: oldText, newText: newText)
          : HarnessDiffBuilder.build(oldText: oldText, newText: newText)
      }
    )
  }

  private func committedMarkdownBlocks(for text: String) -> [PrCommentBlock] {
    committedMarkdownCache.value(for: text) {
      PrCommentMarkdown.blocks(text, style: .harnessStream)
    }
  }

  private func pendingMarkdownBlocks(for text: String) -> [PrCommentBlock] {
    if let slot = pendingMarkdownSlot, slot.text == text {
      return slot.blocks
    }
    let blocks = PrCommentMarkdown.blocks(text, style: .harnessStream)
    pendingMarkdownSlot = (text: text, blocks: blocks)
    return blocks
  }

  private func committedDiff(oldText: String?, newText: String) -> HarnessDiffResult {
    let key = HarnessDiffCacheKey(oldText: oldText, newText: newText)
    return committedDiffCache.value(for: key) {
      HarnessDiffBuilder.build(oldText: oldText, newText: newText)
    }
  }

  private func autoScrollToBottomIfPinned(in sessionId: String) {
    guard scrollTracker(for: sessionId).isPinnedToBottom else { return }
    let tailId = displayedPendingItems.last?.id ?? displayedCommittedItems.last?.id
    if let tailId {
      requestScroll(to: tailId, anchor: .bottom, in: sessionId)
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
      case .other(let message):
        return .statePanel(
          .connectFailed(message: message, pendingFirstInput: body.pendingFirstInput))
      }
    case .saved(_, let failure):
      return .stream(banner: savedBanner(isConnecting: body.isConnecting, failure: failure))
    case .live:
      return .stream(banner: nil)
    case .failed(let reason):
      if body.lastFatalSnapshot != nil {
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

  private func pendingEntries(for sessionId: String) -> [HarnessPendingEntry] {
    if let preview = previewSource {
      return preview.pendingBySession[sessionId] ?? []
    }
    return liveHub?.pendingEntries(forSession: sessionId) ?? []
  }

  private func activeGroups(forParent parentId: String) -> [HarnessGroupTracker.GroupSnapshot] {
    if let preview = previewSource {
      return preview.activeGroupsByParent[parentId] ?? []
    }
    return liveHub?.activeGroups(forParent: parentId) ?? []
  }

  private func waits(for sessionId: String) -> [HarnessWait] {
    if let preview = previewSource {
      return preview.waitsBySession[sessionId] ?? []
    }
    return liveHub?.sessionSnapshot(id: sessionId)?.waits ?? []
  }

  private func resolvedRepoName() -> String {
    let path: String
    if let preview = previewSource {
      path = preview.cwd
    } else if let body = boundBody {
      switch body.binding {
      case .live(let hub): path = hub.cwd
      case .saved(let saved, _): path = saved.cwd
      case .failed: path = body.lastFatalSnapshot?.cwd ?? body.cwd
      case .dormant, .fresh, .unavailable: path = body.cwd
      }
    } else {
      path = ""
    }
    let name = URL(fileURLWithPath: path).lastPathComponent
    return name.isEmpty ? path : name
  }
}
