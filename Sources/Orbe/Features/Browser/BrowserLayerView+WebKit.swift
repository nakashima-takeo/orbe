import AppKit
import WebKit

/// `BrowserLayerView` のアクティブ `BrowserTabRuntime` マウント・ツールバー投影・遷移委譲・URL インライン編集。
extension BrowserLayerView {
  /// アクティブタブの実行体を `contentView` へ差し替え、新タブ画面・外部転送案内カード・ツールバー・焦点を同期する。
  func mountRuntime(_ next: BrowserTabRuntime?, preservingChromeInteraction: Bool = false) {
    let nextSpaceId = session.store.activeSpace?.id
    let nextTabId = session.store.activeTab?.id
    if mountedRuntime === next && displayedSpaceId == nextSpaceId && displayedTabId == nextTabId {
      syncSameDisplayedTab(next)
      return
    }
    let didSwitchTarget = displayedSpaceId != nextSpaceId || displayedTabId != nextTabId
    let preserveChrome = preservingChromeInteraction && !didSwitchTarget
    let wasFocused = focusIsInside
    let previousRuntime = mountedRuntime
    if didSwitchTarget {
      closePopover()
    }
    if findController.isOpen {
      closeFindBar(focusingBrowser: false)
    }
    if isEditingURL && !preserveChrome {
      endURLEditingKeepingFocus()
    }
    let reclaimedContentFocus = reclaimFocusToSelfIfInside(contentView)
    if mountedRuntime !== next {
      mountedRuntime?.webView.removeFromSuperview()
      mountedRuntime = next
    }
    displayedSpaceId = nextSpaceId
    displayedTabId = nextTabId
    previousRuntime?.dialogQueue.cancelAll()
    attachRuntimeWebView(next)
    syncContentVisibility(for: next)
    syncToolbar(from: next)
    syncConsoleState()
    syncActiveJSDialog()
    onAppleHandoffContextChange?()
    restoreFocusAfterMount(
      preserveChrome: preserveChrome, wasFocused: wasFocused,
      reclaimedContentFocus: reclaimedContentFocus)
  }

  private func attachRuntimeWebView(_ next: BrowserTabRuntime?) {
    guard let next else {
      newTabModel.inputText = ""
      return
    }
    if next.webView.superview !== contentView {
      next.applyAppearance(effectiveAppearance)
      next.webView.frame = contentView.bounds
      next.webView.autoresizingMask = [.width, .height]
      contentView.addSubview(next.webView, positioned: .below, relativeTo: newTabHost)
    }
    if !next.hasNavigated {
      newTabModel.inputText = ""
    }
  }

  private func restoreFocusAfterMount(
    preserveChrome: Bool, wasFocused: Bool, reclaimedContentFocus: Bool
  ) {
    guard mode.isOpen, !isHostOverlayOpen, wasFocused else { return }
    if preserveChrome {
      if reclaimedContentFocus && interactionContext.allowsContentStageFocus {
        focusBrowser()
      }
    } else if !isTextEditorInside(popoverHost) {
      focusBrowser()
    }
  }

  private func syncSameDisplayedTab(_ next: BrowserTabRuntime?) {
    let wasEmpty = !newTabHost.isHidden
    let wasShowingCard = !handoffHost.isHidden
    let isNowShowingCard = isShowingHandoffCard
    let isNowNavigated = next?.hasNavigated ?? false
    let isNowEmpty = !isNowShowingCard && !isNowNavigated
    if isNowShowingCard {
      if findController.isOpen {
        closeFindBar(focusingBrowser: false)
      }
    }
    if isNowEmpty && !wasEmpty {
      newTabModel.inputText = ""
    }
    if isNowShowingCard || wasShowingCard || (wasEmpty != isNowEmpty) {
      reclaimFocusToSelfIfInside(contentView)
    }
    syncContentVisibility(for: next)
    syncToolbar(from: next)
    syncConsoleState()
    syncActiveJSDialog()
    onAppleHandoffContextChange?()
    if mode.isOpen && !isHostOverlayOpen && focusIsInside
      && interactionContext.allowsContentStageFocus
    {
      if (wasEmpty != isNowEmpty) || (wasShowingCard != isNowShowingCard) {
        focusBrowser()
      }
    }
  }

  /// 同一アクティブランタイムの KVO・遷移状態変化をツールバーと表示状態へ投影する（焦点は動かさない）。
  func syncActiveRuntimeState(_ runtime: BrowserTabRuntime) {
    guard mountedRuntime === runtime else { return }
    syncContentVisibility(for: runtime)
    syncToolbar(from: runtime)
    syncConsoleState()
    onAppleHandoffContextChange?()
  }

  func syncContentVisibility(for runtime: BrowserTabRuntime?) {
    let showingCard = effectiveShowingHandoffCard
    handoffHost.isHidden = !showingCard
    if showingCard {
      newTabHost.isHidden = true
      runtime?.webView.isHidden = true
      return
    }
    runtime?.webView.isHidden = false
    newTabHost.isHidden = runtime?.hasNavigated ?? false
  }

  func syncToolbar(from runtime: BrowserTabRuntime?) {
    if let handoff = handoffCardModel.frozenState ?? session.activeHandoffState {
      toolbar.displayURL = BrowserURLInput.display(handoff.url, isSecure: false)
      toolbar.canGoBack = handoff.hasUnderlyingPage
      toolbar.canGoForward = false
      toolbar.canReloadOrStop = false
      toolbar.isLoading = false
      toolbar.estimatedProgress = 0
    } else if let runtime {
      toolbar.displayURL = runtime.displayURL
      toolbar.canGoBack = runtime.canGoBack
      toolbar.canGoForward = runtime.canGoForward
      toolbar.canReloadOrStop = runtime.canReloadOrStop
      toolbar.isLoading = runtime.isLoading
      toolbar.estimatedProgress = runtime.estimatedProgress
    } else if let url = session.store.activeTab?.url {
      toolbar.displayURL = BrowserURLInput.display(url, isSecure: false)
      toolbar.canGoBack = false
      toolbar.canGoForward = false
      toolbar.canReloadOrStop = true
      toolbar.isLoading = false
      toolbar.estimatedProgress = 0
    } else {
      toolbar.displayURL = nil
      toolbar.canGoBack = false
      toolbar.canGoForward = false
      toolbar.canReloadOrStop = false
      toolbar.isLoading = false
      toolbar.estimatedProgress = 0
    }
  }

  // MARK: - 遷移操作（session へ委譲）

  func load(_ url: URL) {
    _ = session.load(url)
  }

  func loadHTMLString(_ html: String, baseURL: URL?) {
    session.loadHTMLString(html, baseURL: baseURL)
  }

  @discardableResult
  func goBack() -> Bool {
    session.goBack()
  }

  @discardableResult
  func goForward() -> Bool {
    session.goForward()
  }

  @discardableResult
  func reloadPage() -> Bool {
    session.reloadPage()
  }

  @discardableResult
  func reloadOrStop() -> Bool {
    session.reloadOrStop()
  }

  // MARK: - URL インライン編集

  func beginURLEditing() {
    guard mode.isOpen, !isHostOverlayOpen, !isPeeking else { return }
    closePopover()
    let fullRaw = toolbar.rawURL
    let capped = BrowserURLInput.cappedEditingText(fullRaw)
    toolbar.editingText = capped.text
    toolbar.truncatedEditOriginal = capped.wasTruncated ? (capped.text, fullRaw) : nil
    toolbar.isEditingURL = true
    session.cancelActiveTabDialogs()
    if !focusIsInside {
      focusBrowser()
    }
    toolbar.editSessionToken = max(1, toolbar.editSessionToken &+ 1)
  }

  /// 明示確定（Enter）。HTTP(S) URL 遷移または Google 検索なら遷移して編集と狭幅オーバーレイを閉じ `focusTarget` へ戻す。
  /// 空入力や非 HTTP(S) スキーム明示入力は拒否して編集欄に留める。
  func commitURLEditing(_ text: String) -> Bool {
    guard mode.isOpen, !isHostOverlayOpen else { return false }
    let effectiveText: String =
      if let original = toolbar.truncatedEditOriginal, text == original.truncatedText {
        original.fullRawURL
      } else {
        text
      }
    let targetURL: URL
    switch BrowserURLInput.resolveInput(effectiveText) {
    case .navigate(let url), .search(let url, _):
      targetURL = url
    case .rejected:
      NSSound.beep()
      return false
    }
    endURLEditingKeepingFocus()
    if session.load(targetURL) {
      closeSidebarOverlay(focusingBrowser: false)
    }
    focusBrowser()
    return true
  }

  /// 明示取消（Esc）。編集を閉じて `focusTarget` へ戻す。
  func cancelURLEditing() {
    endURLEditingKeepingFocus()
    focusBrowser()
  }

  /// ツールバー URL 欄編集中にブラウザ内へ焦点を保ったまま編集を終了する。
  /// 入力欄の破棄前に `barHost` 配下から同期退避し、`NSWindow` への一時的な焦点落下を防ぐ。
  func endURLEditingKeepingFocus() {
    reclaimFocusToSelfIfInside(barHost)
    endURLEditingExternally()
  }

  /// 外因終了（blur・`⌘B` 閉鎖・下層譲り）。焦点は動かさず編集状態のみ解除する。
  func endURLEditingExternally() {
    guard toolbar.isEditingURL else { return }
    toolbar.isEditingURL = false
    toolbar.truncatedEditOriginal = nil
    toolbar.editingText = BrowserURLInput.cappedEditingText(toolbar.rawURL).text
  }
}
