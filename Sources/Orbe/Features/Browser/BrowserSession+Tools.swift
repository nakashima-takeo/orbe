import Foundation
import WebKit

/// `BrowserSession` のツール系操作（表示倍率同期・サイトデータ消去・クリーン URL コピー・外部起動・ダイアログ制御）。
extension BrowserSession {
  func wireRuntimeToolHooks(_ runtime: BrowserTabRuntime, initialURL: URL?) {
    if let initialURL {
      applyStoredZoom(for: initialURL, to: runtime)
    }
    runtime.onDidCommitDocument = { [weak self, weak runtime] url in
      guard let self, let runtime, self.runtimes[runtime.tabId] === runtime else { return }
      self.applyStoredZoom(for: url, to: runtime)
      if self.store.activeTab?.id == runtime.tabId {
        self.onActiveDocumentCommit?(runtime)
      }
    }
    runtime.onConsoleChange = { [weak self, weak runtime] in
      guard let self, let runtime, self.runtimes[runtime.tabId] === runtime,
        self.store.activeTab?.id == runtime.tabId,
        self.handoffStates[runtime.tabId] == nil
      else { return }
      self.onActiveConsoleChange?(runtime)
    }
    runtime.onDialogChange = { [weak self, weak runtime] in
      guard let self, let runtime, self.runtimes[runtime.tabId] === runtime,
        self.store.activeTab?.id == runtime.tabId
      else { return }
      self.onActiveDialogChange?(runtime)
    }
    wireRuntimeDownloadHooks(runtime)
    runtime.canPresentJSDialog = { [weak self, weak runtime] in
      guard let self, let runtime, self.runtimes[runtime.tabId] === runtime,
        self.store.activeTab?.id == runtime.tabId,
        self.handoffStates[runtime.tabId] == nil
      else { return false }
      return self.canPresentJSDialogForTab?(runtime.tabId) ?? false
    }
    runtime.shouldInterceptMainFrameNavigation = { [weak self, weak runtime] url, allowsAutoOpen in
      guard let self, let runtime, self.runtimes[runtime.tabId] === runtime else { return false }
      return self.handleWebKitMainFrameNavigation(
        url, for: runtime, allowsAutoOpen: allowsAutoOpen)
    }
    runtime.onOpenNewTabRequest = { [weak self, weak runtime] request in
      guard let self, let runtime, self.runtimes[runtime.tabId] === runtime else { return }
      self.handleOpenNewTabRequest(request, from: runtime)
    }
  }

  private func wireRuntimeDownloadHooks(_ runtime: BrowserTabRuntime) {
    runtime.canStartDownload = { [weak self, weak runtime] in
      guard let self, let runtime, self.runtimes[runtime.tabId] === runtime else { return false }
      return self.handoffStates[runtime.tabId] == nil
    }
    runtime.onDownloadRequested = { [weak self, weak runtime] download, suggestedName in
      guard let self, let runtime, self.runtimes[runtime.tabId] === runtime,
        self.handoffStates[runtime.tabId] == nil
      else {
        download.cancel(nil)
        return
      }
      let tabId = runtime.tabId
      self.downloadManager.attach(
        download, profileId: runtime.profileId, suggestedName: suggestedName,
        shouldAllowRedirect: { [weak self] url in
          guard let self else { return false }
          let bypassed = self.bypassedHandoffHostsByTab[tabId] ?? []
          if case .externalWithCard = BrowserURLRouter.route(
            url: url,
            source: .browser,
            externalHosts: self.store.externalHandoffHosts,
            bypassedHosts: bypassed)
          {
            return false
          }
          return true
        })
    }
    runtime.storedTabURL = { [weak self, weak runtime] in
      guard let self, let runtime else { return nil }
      return self.store.tab(id: runtime.tabId)?.url
    }
    runtime.onEmptyTabDownloadConverted = { [weak self, weak runtime] in
      guard let self, let runtime,
        self.runtimes[runtime.tabId] === runtime,
        self.handoffStates[runtime.tabId] == nil,
        runtime.startedFromEmptyTab,
        self.store.tab(id: runtime.tabId)?.section == .today
      else { return false }
      guard self.store.clearTabNavigation(runtime.tabId, now: self.now()).didSucceed else {
        return false
      }
      self.cleaner.recount()
      let isActive = self.store.activeTab?.id == runtime.tabId
      self.withDetachedRuntimes([runtime.tabId]) {
        if isActive {
          self.syncActiveDisplay(preservingChromeInteraction: true)
        }
      }
      return true
    }
  }

  /// 現在アクティブタブの有効な HTTP(S) URL。案内カード表示中はカードの転送先 URL を返す。
  var activeHTTPURL: URL? {
    if let handoff = activeHandoffState {
      return BrowserURLInput.isValidHTTPNavigationURL(handoff.url) ? handoff.url : nil
    }
    let candidate =
      activeRuntime?.committedURL ?? activeRuntime?.lastRequestedURL
      ?? store.activeTab?.url
    return BrowserURLInput.isValidHTTPNavigationURL(candidate) ? candidate : nil
  }

  /// 案内カード非表示かつ有効な HTTP(S) Web ページを表示しているか（倍率・検索・印刷・再読込の単一ガード）。
  var hasLiveWebPage: Bool {
    activeHandoffState == nil && activeHTTPURL != nil
  }

  /// 外部ブラウザ自動転送ルールの対象となるポート無し正規化ホスト。
  var activeHandoffDomain: String? {
    BrowserURLInput.normalizedHost(for: activeHTTPURL)
  }

  var activeProfileId: UUID? {
    if let runtime = activeRuntime { return runtime.profileId }
    if let tab = store.activeTab { return store.profileId(forTab: tab.id) }
    return store.activeSpace?.profileId
  }

  var activeSiteHostKey: String? {
    BrowserURLInput.siteHostKey(for: activeHTTPURL)
  }

  var activeZoomPercent: Int {
    guard let profileId = activeProfileId, let host = activeSiteHostKey else {
      return BrowserZoom.defaultPercent
    }
    return store.siteZoomPercent(profileId: profileId, host: host)
  }

  /// プロファイル×ホスト別の表示倍率を永続化し、同一プロファイルかつ同一ホストの全ランタイムへ即時反映する。
  @discardableResult
  func setActiveSiteZoom(_ percent: Int) -> Int? {
    guard hasLiveWebPage, let profileId = activeProfileId, let host = activeSiteHostKey else {
      return nil
    }
    let result = store.setSiteZoom(
      profileId: profileId, host: host, zoomPercent: percent, now: now())
    guard let applied = result.value else { return nil }
    for runtime in runtimes.values where runtime.profileId == profileId {
      if BrowserURLInput.siteHostKey(for: runtime.committedURL ?? runtime.webView.url) == host {
        runtime.applyZoomPercent(applied)
      }
    }
    return applied
  }

  @discardableResult
  func zoomInActiveSite() -> Int? {
    setActiveSiteZoom(BrowserZoom.stepIn(from: activeZoomPercent))
  }

  @discardableResult
  func zoomOutActiveSite() -> Int? {
    setActiveSiteZoom(BrowserZoom.stepOut(from: activeZoomPercent))
  }

  @discardableResult
  func resetActiveSiteZoom() -> Int? {
    setActiveSiteZoom(BrowserZoom.defaultPercent)
  }

  /// 現在ページの URL から追跡パラメータを除去してクリップボードへ書き、コピーした URL を返す。
  @discardableResult
  func copyActiveCleanURL() -> URL? {
    guard let url = activeHTTPURL else { return nil }
    let clean = BrowserURLInput.cleanURLForCopy(url)
    services.copyToPasteboard(clean.absoluteString)
    return clean
  }

  /// 現在ページの URL を既定外部ブラウザで開く。案内カード表示中は送出成功時に `openedExternally` を更新する。
  @discardableResult
  func openActivePageExternally() -> URL? {
    guard let url = activeHTTPURL else { return nil }
    guard services.openExternalURL(url) else { return nil }
    if let tabId = store.activeTab?.id, var state = handoffStates[tabId], !state.openedExternally {
      state.openedExternally = true
      handoffStates[tabId] = state
    }
    return url
  }

  /// アクティブタブのプロファイルに限定し、現在サイトの WebKit レコードおよび Cookie を削除して完了時にホスト名を返す。
  func clearSiteDataForActiveTab(completion: @escaping @MainActor (String?) -> Void) {
    guard let profileId = activeProfileId,
      let url = activeHTTPURL,
      let targetHost = BrowserSiteDataMatcher.targetHost(for: url)
    else {
      completion(nil)
      return
    }
    let displayHost = BrowserURLInput.siteHostKey(for: url) ?? targetHost
    dataStores.clearSiteData(for: profileId, targetHost: targetHost) { ok in
      completion(ok ? displayHost : nil)
    }
  }

  func cancelActiveTabDialogs() {
    activeRuntime?.dialogQueue.cancelAll()
  }

  func cancelAllPendingDialogs() {
    for runtime in runtimes.values {
      runtime.dialogQueue.cancelAll()
    }
  }

  private func applyStoredZoom(for url: URL?, to runtime: BrowserTabRuntime) {
    if let host = BrowserURLInput.siteHostKey(for: url) {
      let percent = store.siteZoomPercent(profileId: runtime.profileId, host: host)
      runtime.applyZoomPercent(percent)
    } else {
      runtime.applyZoomPercent(BrowserZoom.defaultPercent)
    }
  }
}
