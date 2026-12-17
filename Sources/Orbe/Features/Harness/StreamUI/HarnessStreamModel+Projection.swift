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
      rebuildPendingForDisplayedSession()
      if liveProgressById[sessionId]?.phase == .thinking {
        rebuildLiveActivity()
      }
      autoScrollToBottomIfPinned(in: sessionId)
    case .liveProgressChanged(let progress):
      handleLiveProgressChanged(progress)
    case .contextUsageChanged(let sessionId, let usage):
      applyContextUsageChange(sessionId: sessionId, usage: usage)
    case .sessionsChanged:
      if let body = boundBody { sessions = deriveSessions(from: body) }
      let switchedToRoot = resetInspectedSessionIfMissing()
      rebuildDisplayedMetaAndBreadcrumbs()
      rebuildCommittedForDisplayedSession()
      if switchedToRoot {
        rebuildPendingForDisplayedSession()
      }
      syncDisplayedContextUsage()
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
    rebuildDisplayedMetaAndBreadcrumbs()
    rebuildCommittedForDisplayedSession()
    rebuildPendingForDisplayedSession()
    rebuildLiveActivity()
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
    let projection = HarnessStreamEntryMapper.mapCommitted(rawEntries, context: context)
    currentSessionMarkdownReuse = collector.nextMarkdown
    currentSessionDiffReuse = collector.nextDiff
    displayedCommittedItems = projection.items
    displayedTurnAnchorIDs = projection.turnAnchorIDs
  }

  func rebuildPendingForDisplayedSession() {
    let sid = activeDisplayedSessionId
    let pending = pendingEntries(for: sid)
    if pending.isEmpty {
      if !displayedPendingItems.isEmpty {
        evacuateOtherInStream()
      }
      displayedPendingItems = []
      pendingMarkdownSlot = nil
      return
    }
    let context = makePendingMappingContext(for: sid)
    displayedPendingItems = HarnessStreamEntryMapper.mapPending(pending, context: context)
  }

  private func clearStreamContent() {
    displayedSessionMeta = nil
    displayedCommittedItems = []
    displayedPendingItems = []
    displayedTurnAnchorIDs = []
    breadcrumbs = []
    liveProgressById = [:]
    applyLiveActivity(.hidden)
    pendingMarkdownSlot = nil
    clearCurrentSessionReuseTables()
    setDisplayedContextUsage(nil)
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

  private final class CommittedReuseCollector {
    let previousMarkdown: [String: [PrCommentBlock]]
    let previousDiff: [HarnessDiffCacheKey: HarnessDiffResult]
    var nextMarkdown: [String: [PrCommentBlock]] = [:]
    var nextDiff: [HarnessDiffCacheKey: HarnessDiffResult] = [:]

    init(
      previousMarkdown: [String: [PrCommentBlock]],
      previousDiff: [HarnessDiffCacheKey: HarnessDiffResult]
    ) {
      self.previousMarkdown = previousMarkdown
      self.previousDiff = previousDiff
    }
  }

  private func makeCommittedMappingContext(
    for sessionId: String,
    collector: CommittedReuseCollector
  ) -> HarnessStreamEntryMapper.Context {
    let sessionsById = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    let isRoot = sessionsById[sessionId]?.parentId == nil
    return HarnessStreamEntryMapper.Context(
      isRootSession: isRoot,
      sessionsById: sessionsById,
      activeGroups: activeGroups(forParent: sessionId),
      activeInquiries: inquiries,
      sessionWaits: waits(for: sessionId),
      markdownBlocks: { [weak self] text in
        guard let self else { return [] }
        if let reused = collector.nextMarkdown[text] ?? collector.previousMarkdown[text] {
          collector.nextMarkdown[text] = reused
          return reused
        }
        let blocks = self.committedMarkdownCache.value(for: text) {
          PrCommentMarkdown.blocks(text, style: .harnessStream)
        }
        collector.nextMarkdown[text] = blocks
        return blocks
      },
      diffResult: { [weak self] oldText, newText in
        guard let self else { return .empty }
        if HarnessDiffMetrics.exceedsByteLimit(oldText: oldText, newText: newText) {
          return .inputTooLarge
        }
        let key = HarnessDiffCacheKey(oldText: oldText, newText: newText)
        if let reused = collector.nextDiff[key] ?? collector.previousDiff[key] {
          collector.nextDiff[key] = reused
          return reused
        }
        let result = self.committedDiffCache.value(for: key) {
          HarnessDiffBuilder.build(oldText: oldText, newText: newText)
        }
        collector.nextDiff[key] = result
        return result
      }
    )
  }

  private func makePendingMappingContext(for sessionId: String) -> HarnessStreamEntryMapper.Context
  {
    let sessionsById = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    let isRoot = sessionsById[sessionId]?.parentId == nil
    return HarnessStreamEntryMapper.Context(
      isRootSession: isRoot,
      sessionsById: sessionsById,
      activeGroups: activeGroups(forParent: sessionId),
      activeInquiries: inquiries,
      sessionWaits: waits(for: sessionId),
      markdownBlocks: { [weak self] text in
        self?.pendingMarkdownBlocks(for: text) ?? []
      },
      diffResult: { oldText, newText in
        HarnessDiffBuilder.build(oldText: oldText, newText: newText)
      }
    )
  }

  private func pendingMarkdownBlocks(for text: String) -> [PrCommentBlock] {
    if let slot = pendingMarkdownSlot, slot.text == text {
      return slot.blocks
    }
    let blocks = PrCommentMarkdown.blocks(text, style: .harnessStream)
    pendingMarkdownSlot = (text: text, blocks: blocks)
    return blocks
  }

  private func autoScrollToBottomIfPinned(in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    guard tracker.isPinnedToBottom else { return }
    let tailId = displayedPendingItems.last?.id ?? displayedCommittedItems.last?.id
    if let tailId {
      tracker.lastJumpedTurnIndex = nil
      requestScroll(to: tailId, anchor: .bottom, animated: false, in: sessionId)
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

  private func activeGroups(forParent parentId: String) -> [HarnessGroupTracker.GroupSnapshot] {
    if let preview = previewSource {
      return preview.activeGroupsByParent[parentId] ?? []
    }
    return liveHub?.activeGroups(forParent: parentId) ?? []
  }

  private func resolvedRepoName() -> String {
    let path = resolvedCwdPath()
    let name = URL(fileURLWithPath: path).lastPathComponent
    return name.isEmpty ? path : name
  }
}
