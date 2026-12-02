import Foundation
import Observation

/// 外部ブラウザ自動転送の案内カード状態を SwiftUI から観測するための薄い保持器。
@Observable @MainActor
final class BrowserHandoffStateStore {
  var states: [UUID: BrowserHandoffState] = [:]
}

/// `BrowserSession` の外部ブラウザ自動転送・案内カード寿命管理・タブ単位バイパス・WebKit インターセプト。
extension BrowserSession {
  var handoffStates: [UUID: BrowserHandoffState] {
    get { handoffStateStore.states }
    set { handoffStateStore.states = newValue }
  }

  var activeHandoffState: BrowserHandoffState? {
    store.activeTab.flatMap { handoffStates[$0.id] }
  }

  /// アクティブタブから離脱する際、表示中の一時案内カードを破棄する（バックグラウンド待機は保持）。
  /// 裏ページが無い未コミットランタイムだけが残っていた場合は辞書から切り離して返し、呼出元で UI アンマウント後に解放する。
  func clearTransientHandoffOnLeave(_ tabId: UUID?) -> BrowserTabRuntime? {
    guard let tabId, let state = handoffStates[tabId], !state.isPendingBackgroundRedirect else {
      return nil
    }
    handoffStates.removeValue(forKey: tabId)
    return detachUncommittedRuntimeIfNeeded(for: tabId, state: state)
  }

  func clearHandoffAndBypass(for tabIds: [UUID]) {
    for tabId in tabIds {
      handoffStates.removeValue(forKey: tabId)
      bypassedHandoffHostsByTab.removeValue(forKey: tabId)
    }
  }

  /// 非アクティブ中に発生したリダイレクト待機カードを、次回アクティブ表示時にルールと照合して確定または破棄する。
  /// 破棄時に未コミットランタイムを切り離した場合は返し、呼出元の UI アンマウント後に解放する。
  func reconcilePendingBackgroundHandoff(for tab: BrowserTab) -> BrowserTabRuntime? {
    guard isBrowserOpen,
      var state = handoffStates[tab.id],
      state.isPendingBackgroundRedirect
    else { return nil }
    let bypassed = bypassedHandoffHostsByTab[tab.id] ?? []
    if store.isExternalHandoffHost(state.host) && !bypassed.contains(state.host) {
      state.isPendingBackgroundRedirect = false
      handoffStates[tab.id] = state
      return nil
    }
    handoffStates.removeValue(forKey: tab.id)
    return detachUncommittedRuntimeIfNeeded(for: tab.id, state: state)
  }

  private func detachUncommittedRuntimeIfNeeded(
    for tabId: UUID, state: BrowserHandoffState
  ) -> BrowserTabRuntime? {
    guard !state.hasUnderlyingPage else { return nil }
    return runtimes.removeValue(forKey: tabId)
  }

  /// 未 materialize タブの受動表示（再起動後・`⌘⇧T` 復元等）で自動転送ルール該当時に待機カードを立てる。
  /// WebKit も外部ブラウザも起動しない。
  func makePassiveHandoffIfNeeded(for tab: BrowserTab, url: URL) -> Bool {
    let bypassed = bypassedHandoffHostsByTab[tab.id] ?? []
    guard
      case .externalWithCard(let targetURL, let host) = BrowserURLRouter.route(
        url: url,
        source: .browser,
        externalHosts: store.externalHandoffHosts,
        bypassedHosts: bypassed)
    else { return false }
    transientEmptyTabIds.remove(tab.id)
    handoffStates[tab.id] = BrowserHandoffState(
      url: targetURL,
      host: host,
      openedExternally: false,
      hasUnderlyingPage: false,
      isPendingBackgroundRedirect: false)
    return true
  }

  /// 明示遷移（`⌘L`・新タブ入力等）で自動転送対象なら外部送出＋案内カード表示で完結させ、`nil` なら通常遷移へ流す。
  func tryHandleExternalHandoffOnLoad(_ url: URL) -> Bool? {
    let activeTab = store.activeTab
    let bypassed = activeTab.flatMap { bypassedHandoffHostsByTab[$0.id] } ?? []
    guard
      case .externalWithCard(let targetURL, let host) = BrowserURLRouter.route(
        url: url,
        source: .browser,
        externalHosts: store.externalHandoffHosts,
        bypassedHosts: bypassed)
    else { return nil }

    let tab: BrowserTab
    let hasUnderlyingPage: Bool
    let needsURLUpdate: Bool
    if let existing = activeTab {
      tab = existing
      hasUnderlyingPage =
        handoffStates[existing.id]?.hasUnderlyingPage
        ?? (runtimes[existing.id]?.committedPage != nil)
      needsURLUpdate = !hasUnderlyingPage
    } else {
      guard let space = store.activeSpace,
        let created = store.openTab(
          in: space.id, section: .today, url: targetURL, activate: true, now: now()
        ).value
      else { return false }
      tab = created
      hasUnderlyingPage = false
      needsURLUpdate = false
      if isBrowserOpen { visibleTabId = created.id }
    }

    activateExternalHandoffCard(
      HandoffCardActivation(
        tabId: tab.id, targetURL: targetURL, host: host, runtime: runtimes[tab.id],
        hasUnderlyingPage: hasUnderlyingPage, isActiveVisible: isBrowserOpen,
        needsURLUpdate: needsURLUpdate, alwaysNotifyDisplay: true,
        detachUncommittedImmediately: true, trigger: .explicitLoad, allowsAutoOpen: true))
    return true
  }

  /// `WKNavigationDelegate`（`isMainFrame` および同一オリジン検証済みダウンロード要求）の
  /// 一元インターセプト。案内カード表示中の裏遷移は無条件遮断し、自動転送対象ホストはカードへ切り替える。
  func handleWebKitMainFrameNavigation(
    _ url: URL, for runtime: BrowserTabRuntime, allowsAutoOpen: Bool = true
  ) -> Bool {
    let tabId = runtime.tabId
    if handoffStates[tabId] != nil {
      return true
    }
    let bypassed = bypassedHandoffHostsByTab[tabId] ?? []
    guard
      case .externalWithCard(let targetURL, let host) = BrowserURLRouter.route(
        url: url,
        source: .browser,
        externalHosts: store.externalHandoffHosts,
        bypassedHosts: bypassed)
    else { return false }

    let hasUnderlyingPage = runtime.committedPage != nil
    let isActiveVisible = isBrowserOpen && store.activeTab?.id == tabId
    activateExternalHandoffCard(
      HandoffCardActivation(
        tabId: tabId, targetURL: targetURL, host: host, runtime: runtime,
        hasUnderlyingPage: hasUnderlyingPage, isActiveVisible: isActiveVisible,
        needsURLUpdate: !hasUnderlyingPage, alwaysNotifyDisplay: false,
        detachUncommittedImmediately: false, trigger: .pageNavigation,
        allowsAutoOpen: allowsAutoOpen))
    return true
  }

  /// 同一オリジン検証済みの新規ウィンドウ要求（`target="_blank"` 等）を振り分ける。
  /// 外部自動転送登録ホストなら元ページを保ったまま元タブ上に案内カードを表示し、
  /// 内蔵ブラウザ表示なら現在スペースに新規 `TODAY` タブを作成してアクティブ化し読み込む。
  func handleOpenNewTabRequest(_ request: URLRequest, from runtime: BrowserTabRuntime) {
    guard let url = request.url,
      BrowserURLInput.isValidHTTPNavigationURL(url),
      handoffStates[runtime.tabId] == nil,
      isBrowserOpen,
      store.activeTab?.id == runtime.tabId,
      let sourceTab = store.tab(id: runtime.tabId)
    else { return }
    guard
      let route = BrowserURLRouter.route(
        url: url,
        source: .browser,
        externalHosts: store.externalHandoffHosts,
        bypassedHosts: [])
    else { return }
    switch route {
    case .externalWithCard(let targetURL, let host), .externalDirect(let targetURL, let host):
      let hasUnderlyingPage = runtime.committedPage != nil
      activateExternalHandoffCard(
        HandoffCardActivation(
          tabId: runtime.tabId, targetURL: targetURL, host: host, runtime: runtime,
          hasUnderlyingPage: hasUnderlyingPage, isActiveVisible: true,
          needsURLUpdate: !hasUnderlyingPage, alwaysNotifyDisplay: false,
          detachUncommittedImmediately: false, trigger: .pageNavigation,
          allowsAutoOpen: true))
      return
    case .inApp:
      break
    }
    let current = now()
    touchTabActiveIntoStore(sourceTab.id, now: current)
    guard
      let created = store.openTab(
        in: sourceTab.spaceId, section: .today, url: url, activate: true, now: current
      ).value
    else { return }
    transientEmptyTabIds.insert(created.id)
    visibleTabId = created.id
    guard let newRuntime = ensureRuntime(for: created, startedFromEmptyTab: true) else {
      syncActiveDisplay()
      cleaner.recount()
      return
    }
    newRuntime.load(request, notify: false)
    onActiveDisplayChange?(newRuntime, false)
    cleaner.recount()
  }

  private struct HandoffCardActivation {
    let tabId: UUID
    let targetURL: URL
    let host: String
    let runtime: BrowserTabRuntime?
    let hasUnderlyingPage: Bool
    let isActiveVisible: Bool
    let needsURLUpdate: Bool
    let alwaysNotifyDisplay: Bool
    let detachUncommittedImmediately: Bool
    let trigger: ExternalAutoOpenTrigger
    let allowsAutoOpen: Bool
  }

  private func activateExternalHandoffCard(_ activation: HandoffCardActivation) {
    transientEmptyTabIds.remove(activation.tabId)
    activation.runtime?.startedFromEmptyTab = false
    // JS ダイアログ表示中フラグを cancelAll() で消す前に自動起動可否を確定する。
    let canAutoOpen =
      activation.allowsAutoOpen && activation.isActiveVisible
      && (canAutoOpenExternalURL?(activation.trigger) ?? true)
    if activation.needsURLUpdate {
      _ = store.updateTabNavigation(
        activation.tabId, url: activation.targetURL, title: nil, now: now())
    }
    if let runtime = activation.runtime {
      if !activation.hasUnderlyingPage || runtime.isProvisionalNavigation {
        runtime.stopLoading()
      }
    }
    let openedExternally = canAutoOpen ? services.openExternalURL(activation.targetURL) : false
    handoffStates[activation.tabId] = BrowserHandoffState(
      url: activation.targetURL,
      host: activation.host,
      openedExternally: openedExternally,
      hasUnderlyingPage: activation.hasUnderlyingPage,
      isPendingBackgroundRedirect: !activation.isActiveVisible)
    // handoffStates 確定後に dialogQueue を解消し、同期 JS ダイアログ再入を遮断する。
    activation.runtime?.dialogQueue.cancelAll()

    var detachedRuntime: BrowserTabRuntime?
    if activation.detachUncommittedImmediately, !activation.hasUnderlyingPage {
      detachedRuntime = runtimes.removeValue(forKey: activation.tabId)
    }
    defer { detachedRuntime?.invalidate() }

    if activation.isActiveVisible || activation.alwaysNotifyDisplay {
      let displayedRuntime = detachedRuntime != nil ? nil : activation.runtime
      onActiveDisplayChange?(displayedRuntime, false)
    }
    cleaner.recount()
  }

  /// 外部ブラウザ自動転送ルールの ON / OFF を確定する。ON 時は全タブのバイパス集合から対象ホストを除去する。
  @discardableResult
  func setExternalHandoffHost(_ host: String, enabled: Bool) -> Bool {
    let normalized = BrowserURLInput.normalizeDomain(host)
    guard !normalized.isEmpty else { return false }
    guard store.setExternalHandoffHost(normalized, enabled: enabled, now: now()).didSucceed else {
      return false
    }
    if enabled {
      for tabId in Array(bypassedHandoffHostsByTab.keys) {
        bypassedHandoffHostsByTab[tabId]?.remove(normalized)
        if bypassedHandoffHostsByTab[tabId]?.isEmpty == true {
          bypassedHandoffHostsByTab.removeValue(forKey: tabId)
        }
      }
    }
    return true
  }

  /// 裏ページを持つ案内カードを閉じて元の `WKWebView` へ復帰する（戻るボタン・`Esc` 共通）。
  @discardableResult
  func dismissActiveHandoffCard() -> Bool {
    guard let tab = store.activeTab,
      let state = handoffStates[tab.id],
      state.hasUnderlyingPage
    else { return false }
    handoffStates.removeValue(forKey: tab.id)
    onActiveDisplayChange?(runtimes[tab.id], false)
    return true
  }

  /// 案内カードから対象ページを Orbe 内で開く（ルール ON 中は当該タブに限り対象ホストをバイパス登録する）。
  @discardableResult
  func openActiveHandoffInApp() -> Bool {
    guard var tab = store.activeTab, let state = handoffStates[tab.id] else { return false }
    handoffStates.removeValue(forKey: tab.id)
    if store.isExternalHandoffHost(state.host) {
      bypassedHandoffHostsByTab[tab.id, default: []].insert(state.host)
    }
    if tab.url == nil,
      let updated = store.updateTabNavigation(tab.id, url: state.url, title: nil, now: now()).value
    {
      tab = updated
    }
    guard let runtime = ensureRuntime(for: tab) else { return false }
    runtime.load(state.url, notify: false)
    onActiveDisplayChange?(runtime, false)
    cleaner.recount()
    return true
  }
}
