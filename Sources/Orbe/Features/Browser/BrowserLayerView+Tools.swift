import AppKit

/// `BrowserLayerView` の `⋯` メニュー・表示倍率・クリーン URL コピー・サイトデータ消去・外部ブラウザ起動・印刷・ダウンロード・トースト調停。
extension BrowserLayerView {
  func wireToolCallbacks() {
    toolbar.onToggleConsole = { [weak self] in self?.toggleConsoleDrawer() }
    toolbar.onToggleMoreMenu = { [weak self] in self?.toggleMoreMenuPopover() }
    sidebarActions.onOpenDownloads = { [weak self] in self?.openDownloadsPopover() }
    wireMoreMenuCallbacks()
    wireDownloadCallbacks()
  }

  private func wireMoreMenuCallbacks() {
    let more = popoverModel.moreMenuActions
    more.onZoomOut = { [weak self] in self?.zoomOut(keepingPopover: true) }
    more.onZoomReset = { [weak self] in self?.resetZoom(keepingPopover: true) }
    more.onZoomIn = { [weak self] in self?.zoomIn(keepingPopover: true) }
    more.onCopyURL = { [weak self] in
      guard let self else { return }
      self.closePopover()
      self.copyCleanURL()
      self.focusBrowser()
    }
    more.onFindInPage = { [weak self] in
      guard let self else { return }
      self.closePopover()
      self.openFindBar()
    }
    more.onTogglePin = { [weak self] in self?.toggleActiveTabPin() }
    more.onPrint = { [weak self] in
      guard let self else { return }
      self.closePopover()
      self.printActivePage()
      self.focusBrowser()
    }
    more.onClearSiteData = { [weak self] in
      guard let self else { return }
      self.closePopover()
      self.clearActiveSiteData()
      self.focusBrowser()
    }
    more.onToggleAlwaysExternal = { [weak self] in self?.toggleActiveExternalHandoff() }
    more.onOpenExternal = { [weak self] in
      guard let self else { return }
      self.closePopover()
      self.openActivePageExternally()
      self.focusBrowser()
    }
    more.onOpenDownloads = { [weak self] in self?.openDownloadsPopover() }
    more.onOpenSettings = { [weak self] in
      guard let self else { return }
      self.closePopover()
      self.focusBrowser()
      self.onWindowCommand?(.showSettings)
    }
  }

  private func wireDownloadCallbacks() {
    let downloads = popoverModel.downloadsActions
    downloads.onCancel = { [weak self] id in
      self?.session.downloadManager.cancel(id)
    }
    downloads.onRevealInFinder = { [weak self] url in
      self?.session.services.revealInFinder(url)
    }
    downloads.onClearCompleted = { [weak self] in
      guard let self, let profileId = self.session.activeProfileId else { return }
      self.session.downloadManager.clearCompleted(for: profileId)
    }
    downloads.onOpenFolder = { [weak self] in
      guard let self else { return }
      let dir = BrowserDownloadManager.resolvedDirectory()
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      self.session.services.openFolder(dir)
    }

    session.downloadManager.onDownloadStarted = { [weak self] item in
      guard let self, self.session.activeProfileId == item.profileId else { return }
      self.showToast(self.localization.format(.browserToastDownloadStarted, item.filename))
    }
    session.downloadManager.onDownloadCompleted = { [weak self] item in
      guard let self, self.session.activeProfileId == item.profileId else { return }
      self.showToast(self.localization.format(.browserToastDownloadCompleted, item.filename))
    }
    session.downloadManager.onDownloadFailed = { [weak self] item in
      guard let self, self.session.activeProfileId == item.profileId else { return }
      self.showToast(self.localization.format(.browserToastDownloadFailed, item.filename))
    }
  }

  // MARK: - ポップオーバー切替

  func toggleMoreMenuPopover() {
    guard mode.isOpen else { return }
    if popoverState == .moreMenu {
      closePopover()
      focusBrowser()
    } else {
      openPopover(.moreMenu)
    }
  }

  func toggleDownloadsPopover() {
    guard mode.isOpen else { return }
    if popoverState == .downloads {
      closePopover()
      focusBrowser()
    } else {
      openPopover(.downloads)
    }
  }

  func openDownloadsPopover() {
    guard mode.isOpen else { return }
    openPopover(.downloads)
  }

  // MARK: - ページツール実行

  func zoomIn(keepingPopover: Bool = false) {
    guard mode.isOpen else { return }
    if !keepingPopover { closePopover() }
    _ = session.zoomInActiveSite()
  }

  func zoomOut(keepingPopover: Bool = false) {
    guard mode.isOpen else { return }
    if !keepingPopover { closePopover() }
    _ = session.zoomOutActiveSite()
  }

  func resetZoom(keepingPopover: Bool = false) {
    guard mode.isOpen else { return }
    if !keepingPopover { closePopover() }
    _ = session.resetActiveSiteZoom()
  }

  func copyCleanURL() {
    guard mode.isOpen, session.copyActiveCleanURL() != nil else { return }
    showToast(localization.string(.browserToastCopiedURL))
  }

  func toggleActiveTabPin() {
    guard mode.isOpen,
      let tab = session.activeStandardTab,
      !(session.activeHandoffState?.hasUnderlyingPage ?? false)
    else {
      return
    }
    switch tab.section {
    case .today:
      guard session.activeHTTPURL != nil else { return }
      if session.moveTab(tab.id, to: .pinned) {
        showToast(localization.string(.browserToastPinned))
      }
    case .pinned:
      if session.moveTab(tab.id, to: .today) {
        showToast(localization.string(.browserToastUnpinned))
      }
    case .favorite:
      break
    }
  }

  func printActivePage() {
    guard mode.isOpen, session.hasLiveWebPage, let webView else { return }
    session.services.printPage(webView: webView, in: window)
  }

  func clearActiveSiteData() {
    guard mode.isOpen else { return }
    session.clearSiteDataForActiveTab { [weak self] clearedHost in
      guard let self, let clearedHost else { return }
      self.showToast(self.localization.format(.browserToastClearedSiteData, clearedHost))
    }
  }

  func openActivePageExternally() {
    guard mode.isOpen, session.openActivePageExternally() != nil else { return }
    showOpenedExternalToast()
  }

  func showOpenedExternalToast() {
    if let name = session.services.defaultExternalBrowserName() {
      showToast(localization.format(.browserToastOpenedExternalNamed, name))
    } else {
      showToast(localization.string(.browserToastOpenedExternal))
    }
  }

  func prepareForIncomingNavigation() {
    session.cancelActiveTabDialogs()
    closePopover()
    endURLEditingKeepingFocus()
    closeFindBar(focusingBrowser: false)
    closeSidebarOverlay(focusingBrowser: false)
  }

  func showToast(_ message: String, duration: TimeInterval = 2.4) {
    guard mode.isOpen else { return }
    toastModel.show(message, duration: duration)
  }
}
