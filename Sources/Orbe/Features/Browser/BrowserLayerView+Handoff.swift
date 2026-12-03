import AppKit

/// `BrowserLayerView` の外部ブラウザ自動転送トグルおよび案内カード操作。
extension BrowserLayerView {
  func wireHandoffCardCallbacks() {
    handoffActions.onOpenExternal = { [weak self] in
      guard let self else { return }
      self.closePopover()
      self.endURLEditingKeepingFocus()
      self.openActivePageExternally()
      self.focusBrowser()
    }
    handoffActions.onOpenInApp = { [weak self] in
      self?.openActiveHandoffInApp()
    }
    handoffActions.onToggleAlwaysExternal = { [weak self] in
      guard let self else { return }
      self.closePopover()
      self.endURLEditingKeepingFocus()
      self.toggleActiveExternalHandoff()
      self.focusBrowser()
    }
    handoffActions.onReturnToUnderlyingPage = { [weak self] in
      self?.returnToUnderlyingPageFromHandoff()
    }
    handoffActions.onTapBackground = { [weak self] in
      guard let self else { return }
      self.closePopover()
      self.endURLEditingKeepingFocus()
      self.focusBrowser()
    }
  }

  /// 現在ドメインの「常に外部ブラウザで開く」ルールを切り替えてトースト通知する（`⋯` メニュー・案内カード共用）。
  func toggleActiveExternalHandoff() {
    guard mode.isOpen, let host = session.activeHandoffDomain else { return }
    let nextEnabled = !session.store.isExternalHandoffHost(host)
    guard session.setExternalHandoffHost(host, enabled: nextEnabled) else { return }
    let displayHost = BrowserURLInput.sanitizeForDisplay(host)
    if nextEnabled {
      if let name = session.services.defaultExternalBrowserName() {
        showToast(
          localization.format(.browserToastAlwaysExternalEnabledNamed, displayHost, name))
      } else {
        showToast(
          localization.format(.browserToastAlwaysExternalEnabledGeneric, displayHost))
      }
    } else {
      showToast(localization.format(.browserToastAlwaysExternalDisabled, displayHost))
    }
  }

  func openActiveHandoffInApp() {
    guard mode.isOpen else { return }
    closePopover()
    endURLEditingKeepingFocus()
    if session.openActiveHandoffInApp() {
      closeSidebarOverlay(focusingBrowser: false)
    }
    focusBrowser()
  }

  func returnToUnderlyingPageFromHandoff() {
    guard mode.isOpen else { return }
    closePopover()
    endURLEditingKeepingFocus()
    if session.dismissActiveHandoffCard() {
      closeSidebarOverlay(focusingBrowser: false)
    }
    focusBrowser()
  }
}
