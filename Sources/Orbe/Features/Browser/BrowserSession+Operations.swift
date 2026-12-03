import Foundation

/// `BrowserSession` のプロファイル・スペース・タブ・自動整理・遷移操作。
extension BrowserSession {
  /// 本番既定の `BrowserDataStoreRegistry` を合成する（`StateDir.isIsolated || !store.available` の動的隔離結線）。
  static func makeDefaultDataStores(
    store: BrowserStore,
    isEnvironmentIsolated: @escaping () -> Bool = { StateDir.isIsolated },
    remover: @escaping BrowserDataStoreRegistry.PersistentStoreRemover =
      BrowserDataStoreRegistry.defaultRemover
  ) -> BrowserDataStoreRegistry {
    BrowserDataStoreRegistry(
      isIsolated: { isEnvironmentIsolated() || !store.available },
      remover: remover)
  }

  static func defaultScheduleRemoval(
    delay: TimeInterval, work: @escaping @MainActor () -> Void
  ) -> () -> Void {
    let item = DispatchWorkItem {
      MainActor.assumeIsolated { work() }
    }
    if delay <= 0 {
      DispatchQueue.main.async(execute: item)
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
    return { item.cancel() }
  }

  /// 単体利用（`BrowserLayerView` 単独・テスト・視覚確認）用のインメモリ即開始セッション。
  static func inMemory(
    language: Language = .systemDefault,
    workspaceId: UUID = UUID(),
    workspaceName: String = "",
    now: @escaping () -> Date = Date.init
  ) -> BrowserSession {
    let store = BrowserStore.inMemory(language: language, now: now())
    let session = BrowserSession(store: store, now: now)
    session.start(initialWorkspaceId: workspaceId, workspaceName: workspaceName)
    return session
  }

  // MARK: - プロファイル・スペース操作

  @discardableResult
  func createProfile(name: String, color: BrowserProfileColor, mcpAllowed: Bool) -> BrowserProfile?
  {
    store.createProfile(name: name, color: color, mcpAllowed: mcpAllowed, now: now()).value
  }

  @discardableResult
  func updateProfile(
    _ id: UUID, name: String, color: BrowserProfileColor, mcpAllowed: Bool
  ) -> BrowserProfile? {
    store.updateProfile(id, name: name, color: color, mcpAllowed: mcpAllowed).value
  }

  /// プロファイル削除の厳密順序:
  /// DB コミット（付け替え・履歴消去・削除待ち記録）→ 対象 WebView 全解放・アンマウントと
  /// 隔離キャッシュ解放完了 → `.persisted` かつ非隔離のみ OS ストア削除を非同期予約。
  @discardableResult
  func deleteProfile(_ profileId: UUID, reassigningTo fallbackProfileId: UUID) -> Bool {
    guard store.profiles.count > 1,
      profileId != fallbackProfileId,
      store.profile(id: profileId) != nil,
      store.profile(id: fallbackProfileId) != nil
    else { return false }

    let matchingSpaces = store.spaces.filter { $0.profileId == profileId }
    let spaceIds = Set(matchingSpaces.map(\.id))
    var targetTabIds = Set(store.tabs.filter { spaceIds.contains($0.spaceId) }.map(\.id))
    for space in matchingSpaces where space.kind == .local {
      if let workspaceId = space.workspaceId {
        targetTabIds.formUnion(liveStore.entryIds(for: workspaceId))
      }
    }
    for (tabId, runtime) in runtimes where runtime.profileId == profileId {
      targetTabIds.insert(tabId)
    }

    let result = store.deleteProfile(profileId, reassigningTo: fallbackProfileId, now: now())
    guard result.didSucceed else { return false }

    autoreleasepool {
      downloadManager.cancelAndPurge(profileId: profileId)
      withDetachedRuntimes(Array(targetTabIds), preservingTransientEmptyTabs: true) {
        syncActiveDisplay()
      }
      dataStores.releaseCache(for: profileId)
    }
    if result.didPersist, !dataStores.isIsolated {
      scheduleDrainPendingStoreRemovals(delay: 0)
    }
    return true
  }

  @discardableResult
  func selectSpace(_ selection: BrowserActiveSpaceSelection) -> Bool {
    guard store.selectSpace(selection).didSucceed else { return false }
    syncVisibilityAndDisplay()
    return true
  }

  @discardableResult
  func createFreeSpace(name: String, icon: BrowserSpaceIcon, profileId: UUID) -> BrowserSpace? {
    store.createFreeSpace(name: name, icon: icon, profileId: profileId, now: now()).value
  }

  @discardableResult
  func updateFreeSpace(
    _ id: UUID, name: String, icon: BrowserSpaceIcon, profileId: UUID? = nil
  ) -> BrowserSpace? {
    guard let existing = store.space(id: id), existing.kind == .free else { return nil }
    let profileChanged = profileId.map { $0 != existing.profileId } ?? false
    let tabIds = profileChanged ? store.tabs(in: id).map(\.id) : []
    guard
      let updated = store.updateFreeSpace(id, name: name, icon: icon, profileId: profileId).value
    else { return nil }
    if profileChanged {
      withDetachedRuntimes(tabIds, preservingTransientEmptyTabs: true) {
        syncActiveDisplay()
      }
    }
    return updated
  }

  @discardableResult
  func setSpaceProfile(_ spaceId: UUID, profileId: UUID) -> Bool {
    guard let existing = store.space(id: spaceId), store.profile(id: profileId) != nil else {
      return false
    }
    if existing.profileId == profileId { return true }
    var tabIds = store.tabs(in: spaceId).map(\.id)
    if existing.kind == .local, let workspaceId = existing.workspaceId {
      tabIds.append(contentsOf: liveStore.entryIds(for: workspaceId))
    }
    guard store.setSpaceProfile(spaceId, profileId: profileId).didSucceed else {
      return false
    }
    withDetachedRuntimes(tabIds, preservingTransientEmptyTabs: true) {
      syncActiveDisplay()
    }
    return true
  }

  @discardableResult
  func deleteFreeSpace(_ id: UUID) -> Bool {
    let result = store.deleteFreeSpace(id)
    guard let removedTabIds = result.value else { return false }
    withDetachedRuntimes(removedTabIds) {
      syncVisibilityAndDisplay(touchingLeavingTab: false)
    }
    return true
  }

  // MARK: - タブ操作・整理・復元

  @discardableResult
  func openTab(
    in spaceId: UUID? = nil,
    section: BrowserTabSection = .today,
    url: URL? = nil,
    title: String = "",
    activate: Bool = true
  ) -> BrowserTab? {
    guard let resolvedSpaceId = spaceId ?? store.activeSpace?.id else { return nil }
    guard
      let created = store.openTab(
        in: resolvedSpaceId, section: section, url: url, title: title, activate: activate,
        now: now()
      ).value
    else { return nil }
    if activate {
      clearActiveLiveIfLocalSpace(resolvedSpaceId)
      syncVisibilityAndDisplay()
    } else {
      cleaner.recount()
    }
    return created
  }

  @discardableResult
  func selectTab(_ tabId: UUID) -> Bool {
    guard let selected = store.selectTab(tabId).value else { return false }
    clearActiveLiveIfLocalSpace(selected.spaceId)
    syncVisibilityAndDisplay()
    return true
  }

  @discardableResult
  func moveTab(_ tabId: UUID, to section: BrowserTabSection, index: Int? = nil) -> Bool {
    guard let existing = store.tab(id: tabId) else { return false }
    if existing.section != section, handoffStates[tabId]?.hasUnderlyingPage == true {
      return false
    }
    guard store.moveTab(tabId, to: section, index: index, now: now()).didSucceed else {
      return false
    }
    if section != .today {
      transientEmptyTabIds.remove(tabId)
      runtimes[tabId]?.startedFromEmptyTab = false
    }
    cleaner.recount()
    return true
  }

  @discardableResult
  func closeTab(_ tabId: UUID, recordClosed: Bool = true) -> Bool {
    guard store.closeTab(tabId, recordClosed: recordClosed, now: now()).didSucceed else {
      return false
    }
    withDetachedRuntimes([tabId]) {
      syncVisibilityAndDisplay(touchingLeavingTab: false)
    }
    return true
  }

  @discardableResult
  func clearTodayTabs(in spaceId: UUID? = nil) -> [UUID] {
    guard let resolvedSpaceId = spaceId ?? store.activeSpace?.id,
      let removed = store.clearTodayTabs(in: resolvedSpaceId, now: now()).value
    else { return [] }
    withDetachedRuntimes(removed) {
      syncVisibilityAndDisplay(touchingLeavingTab: false)
    }
    return removed
  }

  @discardableResult
  func reopenClosedTab(id: Int64? = nil) -> BrowserTab? {
    guard let restored = store.reopenClosedTab(id: id, now: now()).value ?? nil else { return nil }
    clearActiveLiveIfLocalSpace(restored.spaceId)
    syncVisibilityAndDisplay()
    return restored
  }

  @discardableResult
  func sweepExpiredTodayTabs(now currentTime: Date? = nil) -> [UUID] {
    let protected = isBrowserOpen ? visibleTabId : nil
    guard
      let removed = store.pruneExpiredTodayTabs(
        now: currentTime ?? now(), protectedTabId: protected
      ).value
    else { return [] }
    if !removed.isEmpty {
      withDetachedRuntimes(removed) {
        syncVisibilityAndDisplay(touchingLeavingTab: false)
      }
    }
    return removed
  }

  // MARK: - アクティブタブへの遷移操作

  @discardableResult
  func load(_ url: URL) -> Bool {
    let escape = escapeLiveToNewEmptyTodayTabIfNeeded(for: url)
    defer { escape.detachedRuntime?.invalidate() }
    guard escape.proceed else { return false }
    if let handled = tryHandleExternalHandoffOnLoad(url) {
      return handled
    }
    if let targetId = activeTarget?.id {
      handoffStates.removeValue(forKey: targetId)
    }
    let initialURL = BrowserURLInput.isValidHTTPNavigationURL(url) ? url : nil
    guard let runtime = prepareActiveRuntimeForNavigation(initialURL: initialURL) else {
      return false
    }
    runtime.load(url, notify: false)
    onActiveDisplayChange?(runtime, false)
    cleaner.recount()
    return true
  }

  func loadHTMLString(_ html: String, baseURL: URL?) {
    if let targetId = activeTarget?.id {
      handoffStates.removeValue(forKey: targetId)
    }
    guard let runtime = prepareActiveRuntimeForNavigation(initialURL: nil) else { return }
    runtime.loadHTMLString(html, baseURL: baseURL, notify: false)
    onActiveDisplayChange?(runtime, false)
    cleaner.recount()
  }

  private func prepareActiveRuntimeForNavigation(initialURL: URL?) -> BrowserTabRuntime? {
    switch activeTarget {
    case .live(let entry, let spaceId, let profileId):
      return ensureRuntime(for: .live(entry, spaceId: spaceId, profileId: profileId))
    case .tab(let existing):
      var tab = existing
      var startedFromEmptyTab = false
      if existing.url == nil, let initialURL {
        startedFromEmptyTab = existing.section == .today && runtimes[existing.id] == nil
        if let updated = store.updateTabNavigation(
          existing.id, url: initialURL, title: nil, now: now()
        ).value {
          tab = updated
        }
      }
      return ensureRuntime(for: .tab(tab), startedFromEmptyTab: startedFromEmptyTab)
    case nil:
      guard let space = store.activeSpace,
        let created = store.openTab(
          in: space.id, section: .today, url: initialURL, activate: true, now: now()
        ).value
      else { return nil }
      if isBrowserOpen { visibleTabId = created.id }
      return ensureRuntime(for: .tab(created), startedFromEmptyTab: initialURL != nil)
    }
  }

  /// 端末リンク由来の URL を開くため、現在スペースの空 `TODAY` タブ再利用または新規 `TODAY` タブ作成を行う。
  /// ブラウザ閉鎖状態から呼ぶ場合は表示同期・WebKit 生成を行わず、`setBrowserMode(.sheet)` 側の同期に委ねる。
  @discardableResult
  func prepareTerminalURLTab(_ url: URL) -> BrowserTab? {
    guard BrowserURLInput.isValidHTTPNavigationURL(url), let space = store.activeSpace else {
      return nil
    }
    let prepared: BrowserTab?
    if let active = store.activeTab(in: space.id),
      active.section == .today,
      active.url == nil,
      runtimes[active.id] == nil
    {
      prepared = store.updateTabNavigation(active.id, url: url, title: nil, now: now()).value
    } else {
      prepared =
        store.openTab(
          in: space.id, section: .today, url: url, activate: true, now: now()
        ).value
    }
    if let prepared {
      clearActiveLiveIfLocalSpace(space.id)
      transientEmptyTabIds.insert(prepared.id)
    }
    return prepared
  }

  /// ブラウザ開放中に端末リンク由来の URL をタブ準備して読み込む。
  @discardableResult
  func openTerminalURLWhileOpen(_ url: URL) -> BrowserTab? {
    guard let tab = prepareTerminalURLTab(url) else { return nil }
    syncVisibilityAndDisplay()
    return tab
  }

  @discardableResult
  func goBack() -> Bool {
    if activeHandoffState != nil {
      return dismissActiveHandoffCard()
    }
    return activeRuntime?.goBack() ?? false
  }

  @discardableResult
  func goForward() -> Bool {
    guard activeHandoffState == nil else { return false }
    return activeRuntime?.goForward() ?? false
  }

  @discardableResult
  func reloadPage() -> Bool {
    guard hasLiveWebPage else { return false }
    return activeRuntime?.reloadPage() ?? false
  }

  @discardableResult
  func reloadOrStop() -> Bool {
    guard hasLiveWebPage else { return false }
    return activeRuntime?.reloadOrStop() ?? false
  }
}
