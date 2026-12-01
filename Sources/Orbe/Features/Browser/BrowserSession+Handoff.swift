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
  /// 裏ページが無い未コミットランタイムだけが残っていた場合は合わせて解放し、再表示時のライブ再評価を保証する。
  func clearTransientHandoffOnLeave(_ tabId: UUID?) {
    guard let tabId, let state = handoffStates[tabId], !state.isPendingBackgroundRedirect else {
      return
    }
    handoffStates.removeValue(forKey: tabId)
    if !state.hasUnderlyingPage, let runtime = runtimes[tabId], runtime.committedPage == nil {
      runtimes.removeValue(forKey: tabId)?.invalidate()
    }
  }

  func clearHandoffAndBypass(for tabIds: [UUID]) {
    for tabId in tabIds {
      handoffStates.removeValue(forKey: tabId)
      bypassedHandoffHostsByTab.removeValue(forKey: tabId)
    }
  }

  /// 非アクティブ中に発生したリダイレクト待機カードを、次回アクティブ表示時にルールと照合して確定または破棄する。
  func reconcilePendingBackgroundHandoff(for tab: BrowserTab) {
    guard isBrowserOpen,
      var state = handoffStates[tab.id],
      state.isPendingBackgroundRedirect
    else { return }
    let bypassed = bypassedHandoffHostsByTab[tab.id] ?? []
    if store.isExternalHandoffHost(state.host) && !bypassed.contains(state.host) {
      state.isPendingBackgroundRedirect = false
      handoffStates[tab.id] = state
    } else {
      handoffStates.removeValue(forKey: tab.id)
      if !state.hasUnderlyingPage, let runtime = runtimes[tab.id], runtime.committedPage == nil {
        runtimes.removeValue(forKey: tab.id)?.invalidate()
      }
    }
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
    if let existing = activeTab {
      tab = existing
      hasUnderlyingPage = runtimes[existing.id]?.committedPage != nil
      if !hasUnderlyingPage {
        _ = store.updateTabNavigation(existing.id, url: targetURL, title: nil, now: now())
      }
      if let runtime = runtimes[existing.id] {
        runtime.webView.stopLoading()
        runtime.dialogQueue.cancelAll()
      }
    } else {
      guard let space = store.activeSpace,
        let created = store.openTab(
          in: space.id, section: .today, url: targetURL, activate: true, now: now()
        ).value
      else { return false }
      tab = created
      hasUnderlyingPage = false
      if isBrowserOpen { visibleTabId = created.id }
    }

    let openedExternally = isBrowserOpen ? services.openExternalURL(targetURL) : false
    handoffStates[tab.id] = BrowserHandoffState(
      url: targetURL,
      host: host,
      openedExternally: openedExternally,
      hasUnderlyingPage: hasUnderlyingPage,
      isPendingBackgroundRedirect: !isBrowserOpen)
    onActiveDisplayChange?(runtimes[tab.id])
    cleaner.recount()
    return true
  }

  /// `WKNavigationDelegate`（`isMainFrame`）および `WKUIDelegate`（`createWebViewWith` 同一オリジン検証後）の
  /// 一元インターセプト。案内カード表示中の裏遷移は無条件遮断し、自動転送対象ホストはカードへ切り替える。
  func handleWebKitMainFrameNavigation(_ url: URL, for runtime: BrowserTabRuntime) -> Bool {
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
    if !hasUnderlyingPage {
      _ = store.updateTabNavigation(tabId, url: targetURL, title: nil, now: now())
    }
    runtime.webView.stopLoading()
    runtime.dialogQueue.cancelAll()

    let isActiveVisible = isBrowserOpen && store.activeTab?.id == tabId
    let openedExternally = isActiveVisible ? services.openExternalURL(targetURL) : false
    handoffStates[tabId] = BrowserHandoffState(
      url: targetURL,
      host: host,
      openedExternally: openedExternally,
      hasUnderlyingPage: hasUnderlyingPage,
      isPendingBackgroundRedirect: !isActiveVisible)
    if isActiveVisible {
      onActiveDisplayChange?(runtime)
    }
    return true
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
    onActiveDisplayChange?(runtimes[tab.id])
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
    onActiveDisplayChange?(runtime)
    cleaner.recount()
    return true
  }
}
