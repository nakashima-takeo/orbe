import Foundation

/// `BrowserSession` が現在表示・操作する単一対象（永続タブまたは揮発 `LIVE` エントリ）。
enum BrowserActiveTarget: Equatable {
  case tab(BrowserTab)
  case live(BrowserLiveEntry, spaceId: UUID, profileId: UUID)

  var id: UUID {
    switch self {
    case .tab(let tab): tab.id
    case .live(let entry, _, _): entry.id
    }
  }

  var spaceId: UUID {
    switch self {
    case .tab(let tab): tab.spaceId
    case .live(_, let spaceId, _): spaceId
    }
  }

  var storedURL: URL? {
    switch self {
    case .tab(let tab): tab.url
    case .live(let entry, _, _): entry.url
    }
  }

  var standardTab: BrowserTab? {
    if case .tab(let tab) = self { return tab }
    return nil
  }

  var liveEntry: BrowserLiveEntry? {
    if case .live(let entry, _, _) = self { return entry }
    return nil
  }

  var isLive: Bool {
    if case .live = self { return true }
    return false
  }

  @MainActor
  func profileId(in store: BrowserStore) -> UUID? {
    switch self {
    case .tab(let tab): store.profileId(forTab: tab.id)
    case .live(_, _, let profileId): profileId
    }
  }
}

/// `BrowserSession` の `LIVE` 自動検知統合・投影反映・操作 API。
extension BrowserSession {
  var activeTarget: BrowserActiveTarget? {
    guard let space = store.activeSpace else { return nil }
    if space.kind == .local,
      let workspaceId = space.workspaceId,
      let entry = liveStore.activeEntry(for: workspaceId)
    {
      return .live(entry, spaceId: space.id, profileId: space.profileId)
    }
    return store.activeTab(in: space.id).map { .tab($0) }
  }

  var activeStandardTab: BrowserTab? { activeTarget?.standardTab }

  var activeLiveEntry: BrowserLiveEntry? { activeTarget?.liveEntry }

  func storedURL(for targetId: UUID) -> URL? {
    store.tab(id: targetId)?.url ?? liveStore.entry(id: targetId)?.url
  }

  func clearActiveLiveIfLocalSpace(_ spaceId: UUID) {
    guard let space = store.space(id: spaceId), space.kind == .local,
      let workspaceId = space.workspaceId
    else { return }
    liveStore.clearActiveLive(in: workspaceId)
  }

  func startLiveMonitoring() {
    liveMonitor.onSnapshot = { [weak self] snapshot in
      self?.applyLiveObservedSnapshot(snapshot)
    }
    liveMonitor.start()
  }

  func updateLiveVisibility(_ visibility: BrowserLiveVisibility) {
    liveMonitor.updateVisibility(visibility)
  }

  func ensureRuntime(
    for tab: BrowserTab, startedFromEmptyTab: Bool = false
  ) -> BrowserTabRuntime? {
    ensureRuntime(for: .tab(tab), startedFromEmptyTab: startedFromEmptyTab)
  }

  func updateLiveWorkspaceTargets(_ targets: [BrowserLiveWorkspaceTarget]) {
    guard targets != liveWorkspaceTargets else { return }
    liveWorkspaceTargets = targets
    reprojectLiveEntries()
    syncLiveWatchedRoots()
  }

  func removeLiveWorkspace(_ workspaceId: UUID) -> [UUID] {
    let hadTarget = liveWorkspaceTargets.contains { $0.workspaceId == workspaceId }
    if hadTarget {
      liveWorkspaceTargets.removeAll { $0.workspaceId == workspaceId }
    }
    let removedIds = liveStore.removeWorkspace(workspaceId)
    if hadTarget {
      syncLiveWatchedRoots()
    }
    return removedIds
  }

  private func syncLiveWatchedRoots() {
    let unionRoots = liveWorkspaceTargets.reduce(into: Set<String>()) { result, target in
      result.formUnion(target.roots)
    }
    liveMonitor.updateWatchedRoots(unionRoots)
  }

  /// OS 観測スナップショットの単一反映入口。消滅した全 `entry.id` を無条件に 2 段階解放へ通す。
  func applyLiveObservedSnapshot(_ snapshot: BrowserLiveObservedSnapshot) {
    lastLiveObservedSnapshot = snapshot
    reprojectLiveEntries()
  }

  private func reprojectLiveEntries() {
    let result = liveStore.project(
      snapshot: lastLiveObservedSnapshot,
      targets: liveWorkspaceTargets,
      now: now(),
      activeWorkspaceId: store.currentWorkspaceId,
      retainedRuntimeIds: Set(runtimes.keys))
    if !result.removedEntryIds.isEmpty {
      withDetachedRuntimes(result.removedEntryIds) {
        syncVisibilityAndDisplay(touchingLeavingTab: false)
      }
    }
    if let candidate = result.autoOpenCandidate {
      onRequestLiveAutoOpen?(candidate)
    }
  }

  func clearInactiveStoppedLiveIfNeeded(_ target: BrowserActiveTarget) -> Bool {
    guard case .live(let entry, _, _) = target, !entry.isRunning else { return false }
    liveStore.clearActiveLive(in: entry.workspaceId)
    return true
  }

  func canSelectLiveEntry(_ entryId: UUID) -> Bool {
    guard let workspaceId = store.currentWorkspaceId,
      let entry = liveStore.entry(id: entryId, in: workspaceId)
    else { return false }
    return entry.isRunning || runtimes[entry.id] != nil
  }

  @discardableResult
  func selectLiveEntry(_ entryId: UUID) -> BrowserLiveEntry? {
    guard let workspaceId = store.currentWorkspaceId,
      canSelectLiveEntry(entryId)
    else { return nil }
    if store.activeSpaceSelection != .local {
      guard store.selectSpace(.local).didSucceed else { return nil }
    }
    guard let entry = liveStore.selectLive(entryId, in: workspaceId) else { return nil }
    syncVisibilityAndDisplay()
    return entry
  }

  @discardableResult
  func closeRunningLiveEntry(_ entryId: UUID) -> BrowserLiveEntry? {
    guard let existing = liveStore.entry(id: entryId),
      let closed = liveStore.closeRunningEntry(entryId, in: existing.workspaceId)
    else { return nil }
    withDetachedRuntimes([closed.id]) {
      syncVisibilityAndDisplay(touchingLeavingTab: false)
    }
    return closed
  }

  @discardableResult
  func removeStoppedLiveEntry(_ entryId: UUID) -> BrowserLiveEntry? {
    guard let existing = liveStore.entry(id: entryId),
      let removed = liveStore.removeStoppedEntry(entryId, in: existing.workspaceId)
    else { return nil }
    withDetachedRuntimes([removed.id]) {
      syncVisibilityAndDisplay(touchingLeavingTab: false)
    }
    return removed
  }

  /// 初回自動オープン前に `.local` 選択と `activeLiveId` を準備する（WebKit 生成は `setBrowserOpen(true)` に委ねる）。
  @discardableResult
  func prepareLiveAutoOpen(_ entry: BrowserLiveEntry) -> BrowserLiveEntry? {
    guard store.currentWorkspaceId == entry.workspaceId,
      let current = liveStore.entry(id: entry.id, in: entry.workspaceId),
      current.isRunning,
      !liveStore.isManuallyClosed(current.endpointKey)
    else { return nil }
    if store.activeSpaceSelection != .local {
      guard store.selectSpace(.local).didSucceed else { return nil }
    }
    return liveStore.selectLive(current.id, in: current.workspaceId)
  }

  func recordManualCloseIfViewingRunningLive() {
    guard let entry = activeLiveEntry, entry.isRunning else { return }
    liveStore.markManuallyClosed(entry.endpointKey)
  }

  @discardableResult
  func copyLiveURL(_ entryId: UUID) -> URL? {
    guard let entry = liveStore.entry(id: entryId) else { return nil }
    let clean = BrowserURLInput.cleanURLForCopy(entry.url)
    services.copyToPasteboard(clean.absoluteString)
    return clean
  }

  @discardableResult
  func openLiveEntryExternally(_ entryId: UUID) -> URL? {
    guard let entry = liveStore.entry(id: entryId), entry.isRunning else { return nil }
    guard services.openExternalURL(entry.url) else { return nil }
    return entry.url
  }

  /// アクティブが `.live` かつ指定 URL が別オリジンのとき、LIVE や `PINNED` を傷つけず新規空 `TODAY` タブへ脱出する。
  func escapeLiveToNewEmptyTodayTabIfNeeded(for url: URL) -> (
    proceed: Bool, detachedRuntime: BrowserTabRuntime?
  ) {
    guard case .live(let entry, let spaceId, _) = activeTarget,
      !entry.matchesServer(url: url)
    else { return (true, nil) }
    guard
      let created = store.openTab(
        in: spaceId, section: .today, url: nil, activate: true, now: now()
      ).value
    else { return (false, nil) }
    let detached = clearTransientHandoffOnLeave(entry.id)
    liveStore.clearActiveLive(in: entry.workspaceId)
    transientEmptyTabIds.insert(created.id)
    if isBrowserOpen { visibleTabId = created.id }
    return (true, detached)
  }
}
