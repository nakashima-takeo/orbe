import Foundation

/// 内蔵ブラウザのランタイム調停層。
/// `BrowserStore`・materialize 済み `BrowserTabRuntime` プール・`BrowserDataStoreRegistry`・
/// `BrowserTabCleaner` を束ね、遅延 materialize・表示ライフサイクル連動の `lastActiveAt` 更新・
/// 2 段階解放とプロファイル削除時の OS ストア削除順序を保証する。
@MainActor
final class BrowserSession {
  typealias StoreRemovalScheduler =
    @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

  static let defaultStoreRemovalRetryDelays: [TimeInterval] = [0.25, 0.5, 1.0]

  let store: BrowserStore
  let liveStore = BrowserLiveStore()
  let liveMonitor: any BrowserLiveMonitoring
  let dataStores: BrowserDataStoreRegistry
  let cleaner: BrowserTabCleaner
  let downloadManager: BrowserDownloadManager
  let services: BrowserToolsServing
  let now: () -> Date
  let scheduleStoreRemoval: StoreRemovalScheduler
  var storeRemovalRetryDelays: [TimeInterval] = defaultStoreRemovalRetryDelays

  var runtimes: [UUID: BrowserTabRuntime] = [:] {
    didSet { liveStore.updateRetainedRuntimeIds(Set(runtimes.keys)) }
  }
  var transientEmptyTabIds: Set<UUID> = []
  let handoffStateStore = BrowserHandoffStateStore()
  var bypassedHandoffHostsByTab: [UUID: Set<String>] = [:]
  var liveWorkspaceTargets: [BrowserLiveWorkspaceTarget] = []
  var lastLiveObservedSnapshot: BrowserLiveObservedSnapshot = .empty
  private(set) var isStarted = false
  private(set) var isBrowserOpen = false

  var visibleTabId: UUID?
  private var drainingStoreRemovals = false
  private var cancelScheduledStoreRemoval: (() -> Void)?
  private var storeRemovalRetryAttempts: [UUID: Int] = [:]

  /// アクティブタブまたは表示ランタイムの切替通知（マウント・焦点引継用）。
  /// 第 2 引数が `true` のときは同一タブ上のクローム対話（URL 編集・ポップオーバー・狭幅オーバーレイ）を維持する。
  var onActiveDisplayChange: ((BrowserTabRuntime?, Bool) -> Void)?
  /// 同一アクティブランタイムの KVO・遷移状態更新通知（表示状態の投影用・焦点は動かさない）。
  var onActiveRuntimeStateChange: ((BrowserTabRuntime) -> Void)?
  var onActiveNavigationFinish: (() -> Void)?
  var onActiveDocumentCommit: ((BrowserTabRuntime) -> Void)?
  var onActiveConsoleChange: ((BrowserTabRuntime) -> Void)?
  var onActiveDialogChange: ((BrowserTabRuntime) -> Void)?
  var canPresentJSDialogForTab: ((UUID) -> Bool)?
  /// 外部ブラウザ自動転送のトリガー種別（利用者の明示遷移とページ由来遷移で自動起動条件を分ける）。
  enum ExternalAutoOpenTrigger: Equatable, Sendable {
    case explicitLoad
    case pageNavigation
  }

  /// アクティブタブの遷移時に既定外部ブラウザを自動起動してよいか。
  var canAutoOpenExternalURL: ((ExternalAutoOpenTrigger) -> Bool)?
  /// 初回自動オープン候補の `LIVE` サーバーが確定したときの通知。
  var onRequestLiveAutoOpen: ((BrowserLiveEntry) -> Void)?

  var activeRuntime: BrowserTabRuntime? {
    activeTarget.flatMap { runtimes[$0.id] }
  }

  init(
    store: BrowserStore,
    liveMonitor: (any BrowserLiveMonitoring)? = nil,
    dataStores: BrowserDataStoreRegistry? = nil,
    cleaner: BrowserTabCleaner? = nil,
    downloadManager: BrowserDownloadManager? = nil,
    services: BrowserToolsServing? = nil,
    now: @escaping () -> Date = Date.init,
    scheduleStoreRemoval: @escaping StoreRemovalScheduler = BrowserSession.defaultScheduleRemoval
  ) {
    self.store = store
    self.liveMonitor = liveMonitor ?? BrowserLiveMonitorFactory.make()
    self.now = now
    self.scheduleStoreRemoval = scheduleStoreRemoval
    self.dataStores = dataStores ?? Self.makeDefaultDataStores(store: store)
    self.downloadManager = downloadManager ?? BrowserDownloadManager(now: now)
    self.services = services ?? BrowserToolsServices.make()
    let resolvedCleaner = cleaner ?? BrowserTabCleaner(now: now)
    self.cleaner = resolvedCleaner
    resolvedCleaner.nextFireDate = { [weak self] in
      guard let self else { return nil }
      let protected = self.isBrowserOpen ? self.visibleTabId : nil
      return self.store.earliestTodayTabExpiry(excluding: protected)
    }
    resolvedCleaner.onSweep = { [weak self] current in
      _ = self?.sweepExpiredTodayTabs(now: current)
    }
  }

  deinit {
    let cleaner = self.cleaner
    let liveMonitor = self.liveMonitor
    let downloadManager = self.downloadManager
    let runtimes = self.runtimes
    let cancelRemoval = self.cancelScheduledStoreRemoval
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        cancelRemoval?()
        liveMonitor.stop()
        cleaner.stop()
        downloadManager.cancelAll()
        for runtime in runtimes.values {
          runtime.invalidate()
        }
      }
    }
  }

  // MARK: - 起動・停止・workspace 連動

  /// 起動順序を固定する単一入口:
  /// 1. 起動時 12h 自動整理（保護無し）→ 2. 開始ゲート解放と初回 workspace 同期 →
  /// 3. 削除キュー再試行 → 4. 壁時計タイマー開始。
  func start(initialWorkspaceId: UUID, workspaceName: String = "") {
    guard !isStarted else {
      syncCurrentWorkspace(initialWorkspaceId, name: workspaceName)
      return
    }
    let expiredIds = store.pruneExpiredTodayTabs(now: now(), protectedTabId: nil).value ?? []
    isStarted = true
    withDetachedRuntimes(expiredIds) {
      _ = syncWorkspaceIntoStore(initialWorkspaceId, name: workspaceName)
      syncVisibilityAndDisplay(touchingLeavingTab: false)
    }
    drainPendingStoreRemovals()
    cleaner.start()
    startLiveMonitoring()
  }

  /// セッションを停止する。アプリ終了経路（`flushingActiveTab: true`）では表示中 `TODAY` タブの
  /// `lastActiveAt` を確定保存してから停止し、`deinit` 等では無副作用で停止する。
  func stop(flushingActiveTab: Bool = false) {
    if flushingActiveTab, isBrowserOpen, let tabId = visibleTabId {
      if store.tab(id: tabId) != nil {
        _ = store.touchTabActive(tabId, now: now())
      }
      visibleTabId = nil
    }
    isStarted = false
    cancelStoreRemovalTimer()
    downloadManager.cancelAll()
    cancelAllPendingDialogs()
    liveMonitor.stop()
    cleaner.stop()
  }

  /// `renderSelection()`・`renameWorkspace()` から呼ばれる冪等な workspace 同期。`start` 完了前は無操作。
  func syncCurrentWorkspace(_ workspaceId: UUID, name: String? = nil) {
    guard isStarted else { return }
    let workspaceChanged = store.currentWorkspaceId != workspaceId
    guard workspaceChanged || (name != nil && store.currentWorkspaceName != name) else { return }
    let didSync = syncWorkspaceIntoStore(workspaceId, name: name)
    if workspaceChanged && didSync {
      syncVisibilityAndDisplay()
    }
  }

  /// 運転中破損で非永続モードへ転落した直後は、メモリ上で 1 回だけ再同期して `.local` を機能継続させる。
  private func syncWorkspaceIntoStore(_ workspaceId: UUID, name: String?) -> Bool {
    let first = store.setCurrentWorkspace(workspaceId, name: name, now: now())
    if first.didSucceed { return true }
    guard !store.available else { return false }
    return store.setCurrentWorkspace(workspaceId, name: name, now: now()).didSucceed
  }

  /// 運転中破損で非永続モードへ転落した直後は、メモリ上で 1 回だけ再実行して `lastActiveAt` 更新を守る。
  func touchTabActiveIntoStore(_ tabId: UUID, now currentTime: Date) {
    guard store.tab(id: tabId) != nil else { return }
    let first = store.touchTabActive(tabId, now: currentTime)
    if first.didSucceed { return }
    guard !store.available else { return }
    _ = store.touchTabActive(tabId, now: currentTime)
  }

  func removeLocalSpace(for workspaceId: UUID) {
    let removedLiveIds = removeLiveWorkspace(workspaceId)
    let first = store.removeLocalSpace(for: workspaceId)
    let removedTabIds =
      first.value ?? (store.available ? nil : store.removeLocalSpace(for: workspaceId).value)
    guard removedTabIds != nil || !removedLiveIds.isEmpty else { return }
    withDetachedRuntimes((removedTabIds ?? []) + removedLiveIds) {
      syncVisibilityAndDisplay(touchingLeavingTab: false)
    }
  }

  // MARK: - 表示状態・シート幅比率

  func setBrowserOpen(_ open: Bool) {
    guard isBrowserOpen != open else { return }
    isBrowserOpen = open
    syncVisibilityAndDisplay()
  }

  func commitSheetRatio(_ ratio: Double) {
    _ = store.setSheetRatio(ratio)
  }

  // MARK: - 内部調停

  func syncVisibilityAndDisplay(touchingLeavingTab: Bool = true) {
    var detachedRuntime: BrowserTabRuntime?
    defer { detachedRuntime?.invalidate() }
    let current = now()
    let previous = visibleTabId
    let next = isBrowserOpen ? activeTarget?.id : nil
    if previous != next {
      detachedRuntime = clearTransientHandoffOnLeave(previous)
      if touchingLeavingTab, let previous {
        touchTabActiveIntoStore(previous, now: current)
      }
      visibleTabId = next
      if let next {
        touchTabActiveIntoStore(next, now: current)
      }
    }
    syncActiveDisplay()
    cleaner.recount()
  }

  /// 開放中で URL 付き未 materialize アクティブ対象があれば遅延生成・ロードし、表示切替を 1 回だけ通知する。
  func syncActiveDisplay(preservingChromeInteraction: Bool = false) {
    var detachedRuntime: BrowserTabRuntime?
    defer { detachedRuntime?.invalidate() }
    let currentTarget = activeTarget
    if let currentTarget {
      detachedRuntime = reconcilePendingBackgroundHandoff(for: currentTarget)
      if handoffStates[currentTarget.id] != nil {
        onActiveDisplayChange?(runtimes[currentTarget.id], preservingChromeInteraction)
        return
      }
    }
    var target = currentTarget.flatMap { runtimes[$0.id] }
    if target == nil, isBrowserOpen, let currentTarget, let url = currentTarget.storedURL {
      if clearInactiveStoppedLiveIfNeeded(currentTarget) {
        syncActiveDisplay(preservingChromeInteraction: preservingChromeInteraction)
        return
      }
      if makePassiveHandoffIfNeeded(for: currentTarget, url: url) {
        onActiveDisplayChange?(nil, preservingChromeInteraction)
        return
      }
      if let runtime = materializeRuntime(for: currentTarget) {
        runtime.load(url, notify: false)
        target = runtime
      }
    }
    onActiveDisplayChange?(target, preservingChromeInteraction)
  }

  func ensureRuntime(
    for target: BrowserActiveTarget, startedFromEmptyTab: Bool = false
  ) -> BrowserTabRuntime? {
    runtimes[target.id] ?? materializeRuntime(for: target, startedFromEmptyTab: startedFromEmptyTab)
  }

  private func materializeRuntime(
    for target: BrowserActiveTarget, startedFromEmptyTab: Bool = false
  ) -> BrowserTabRuntime? {
    guard let profileId = target.profileId(in: store) else { return nil }
    let isLive = target.isLive
    let runtime = BrowserTabRuntime(
      tabId: target.id, profileId: profileId, dataStore: dataStores.store(for: profileId))
    runtime.startedFromEmptyTab =
      !isLive && ((transientEmptyTabIds.remove(target.id) != nil) || startedFromEmptyTab)
    runtime.onStateChange = { [weak self, weak runtime] in
      guard let self, let runtime, self.runtimes[runtime.tabId] === runtime,
        self.activeTarget?.id == runtime.tabId
      else { return }
      self.onActiveRuntimeStateChange?(runtime)
    }
    if !isLive {
      runtime.onCommittedNavigation = { [weak self, weak runtime] url, title in
        guard let self, let runtime, self.runtimes[runtime.tabId] === runtime,
          self.handoffStates[runtime.tabId] == nil
        else { return }
        _ = self.store.updateTabNavigation(runtime.tabId, url: url, title: title, now: self.now())
        self.cleaner.recount()
      }
      runtime.onTitleChange = { [weak self, weak runtime] title in
        guard let self, let runtime, self.runtimes[runtime.tabId] === runtime,
          self.handoffStates[runtime.tabId] == nil
        else { return }
        _ = self.store.updateTabTitle(runtime.tabId, title: title)
      }
    }
    runtime.onNavigationFinish = { [weak self, weak runtime] in
      guard let self, let runtime, self.runtimes[runtime.tabId] === runtime,
        self.handoffStates[runtime.tabId] == nil,
        self.activeTarget?.id == runtime.tabId
      else { return }
      self.onActiveNavigationFinish?()
    }
    wireRuntimeToolHooks(runtime, initialURL: storedURL(for: target.id) ?? target.storedURL)
    runtimes[target.id] = runtime
    return runtime
  }

  /// 指定タブのランタイムを辞書から切り離して `body`（表示同期等）を実行し、
  /// 完了後に必ず `invalidate()` する（2 段階解放の順序と実行を構造上保証する）。
  func withDetachedRuntimes(
    _ tabIds: [UUID], preservingTransientEmptyTabs: Bool = false, _ body: () -> Void
  ) {
    let preserved = preservingTransientEmptyTabs ? tabIds.filter(isPendingEmptyTodayTab) : []
    transientEmptyTabIds.subtract(tabIds)
    transientEmptyTabIds.formUnion(preserved)
    clearHandoffAndBypass(for: tabIds)
    let detached = tabIds.compactMap { runtimes.removeValue(forKey: $0) }
    defer { detached.forEach { $0.invalidate() } }
    body()
  }

  private func isPendingEmptyTodayTab(_ tabId: UUID) -> Bool {
    guard store.tab(id: tabId)?.section == .today else { return false }
    if transientEmptyTabIds.contains(tabId) { return true }
    return runtimes[tabId].map { $0.startedFromEmptyTab && $0.committedPage == nil } ?? false
  }
}

// MARK: - 保留データストア削除の排出

extension BrowserSession {
  func cancelStoreRemovalTimer() {
    cancelScheduledStoreRemoval?()
    cancelScheduledStoreRemoval = nil
  }

  func scheduleDrainPendingStoreRemovals(delay: TimeInterval) {
    guard isStarted, !dataStores.isIsolated, !store.pendingStoreRemovals.isEmpty else { return }
    cancelScheduledStoreRemoval?()
    cancelScheduledStoreRemoval = scheduleStoreRemoval(delay) { [weak self] in
      guard let self else { return }
      self.cancelScheduledStoreRemoval = nil
      self.drainPendingStoreRemovals()
    }
  }

  func drainPendingStoreRemovals() {
    guard isStarted, !drainingStoreRemovals, !dataStores.isIsolated else { return }
    let pending = store.pendingStoreRemovals.map(\.storeId)
    guard !pending.isEmpty else { return }
    cancelStoreRemovalTimer()
    drainingStoreRemovals = true
    drainNextStoreRemoval(pending, index: 0, failedIds: [])
  }

  private func drainNextStoreRemoval(_ ids: [UUID], index: Int, failedIds: [UUID]) {
    guard index < ids.count else {
      drainingStoreRemovals = false
      finishStoreRemovalPass(attempted: Set(ids), failedIds: failedIds)
      return
    }
    guard isStarted, !dataStores.isIsolated else {
      drainingStoreRemovals = false
      cancelStoreRemovalTimer()
      return
    }
    let storeId = ids[index]
    dataStores.removePersistentStore(for: storeId) { [weak self] removed in
      guard let self else { return }
      var nextFailed = failedIds
      if removed {
        self.storeRemovalRetryAttempts.removeValue(forKey: storeId)
        _ = self.store.removePendingStoreRemoval(storeId)
      } else {
        nextFailed.append(storeId)
      }
      self.drainNextStoreRemoval(ids, index: index + 1, failedIds: nextFailed)
    }
  }

  private func finishStoreRemovalPass(attempted: Set<UUID>, failedIds: [UUID]) {
    guard isStarted, !dataStores.isIsolated else {
      cancelStoreRemovalTimer()
      return
    }
    if store.pendingStoreRemovals.contains(where: { !attempted.contains($0.storeId) }) {
      scheduleDrainPendingStoreRemovals(delay: 0)
      return
    }
    var minDelay: TimeInterval?
    for storeId in failedIds
    where store.pendingStoreRemovals.contains(where: { $0.storeId == storeId }) {
      let attempt = storeRemovalRetryAttempts[storeId, default: 0]
      guard attempt < storeRemovalRetryDelays.count else { continue }
      storeRemovalRetryAttempts[storeId] = attempt + 1
      let delay = storeRemovalRetryDelays[attempt]
      minDelay = minDelay.map { min($0, delay) } ?? delay
    }
    if let delay = minDelay {
      scheduleDrainPendingStoreRemovals(delay: delay)
    }
  }
}
