import AppKit
import Observation

/// `BrowserLayerView` の状態導出（対話文脈・焦点先・境界）・セッション配線・モード遷移。
extension BrowserLayerView {
  var isEditingURL: Bool { toolbar.isEditingURL }
  var popoverState: BrowserPopoverState? { popoverModel.state }
  var isPopoverOpen: Bool { popoverState != nil }
  var isHostOverlayOpen: Bool { isHostOverlayPresented?() ?? false }
  /// ブラウザ層が窓レベルのショートカットを単一降下ゲート経由で引き取る条件。
  var ownsKeyRouting: Bool { mode.isOpen && !isHostOverlayOpen && (focusIsInside || isEditingURL) }
  /// ブラウザ層が対話フォーカスや JS ダイアログを受け入れられる統一環境条件。
  var canAcceptInteractiveFocus: Bool {
    mode.isOpen && !isPeeking && focusIsInside && window?.isKeyWindow == true && !isHostOverlayOpen
  }

  var isSidebarOpen: Bool {
    switch mode {
    case .sheet: sheetSidebarOpen
    case .full: fullSidebarOpen
    case .closed: false
    }
  }

  /// 閉鎖フェード中は閉鎖直前のサイドバー開閉状態を凍結し、フェード開始時の横ジャンプを防ぐ。
  var effectiveSidebarOpen: Bool {
    switch mode {
    case .sheet: sheetSidebarOpen
    case .full: fullSidebarOpen
    case .closed:
      if case .sheet(_, let closingSidebarOpen) = fade {
        closingSidebarOpen
      } else {
        false
      }
    }
  }

  var isSidebarOverlay: Bool {
    let width = currentSheetWidth()
    return isSidebarOpen && width > 0 && width < Theme.Layout.browserSidebarInlineThreshold
  }

  var effectiveSidebarOverlay: Bool {
    let width = currentSheetWidth()
    return effectiveSidebarOpen && width > 0 && width < Theme.Layout.browserSidebarInlineThreshold
  }

  var isEditingNewTabURL: Bool {
    !hasNavigated && !isShowingHandoffCard
      && (newTabModel.isInputFocused || isTextEditorInside(newTabHost))
  }

  var isShowingHandoffCard: Bool { session.activeHandoffState != nil }
  var effectiveShowingHandoffCard: Bool {
    handoffCardModel.frozenState != nil || isShowingHandoffCard
  }
  var hasLiveWebView: Bool { !isShowingHandoffCard && webView != nil && hasNavigated }
  /// Apple Handoff の単一出典（確定済みページのみ。未到達 URL や案内カード表示中は `nil`）。
  var appleHandoffPageContext: BrowserAppleHandoffPageContext? {
    guard !isShowingHandoffCard,
      let runtime = mountedRuntime,
      let committed = runtime.committedPage
    else { return nil }
    return BrowserAppleHandoffPageContext(
      url: committed.url, isLocalHTML: committed.isLocalHTML, title: runtime.title)
  }
  var hasActiveJSDialog: Bool { dialogModel.presentation != nil }
  var isEditingFind: Bool {
    findController.isOpen && (findController.isInputFocused || isTextEditorInside(findBarHost))
  }
  var isEditingConsoleEval: Bool {
    consoleModel.isOpen && consoleModel.activeTab == .console
      && (consoleModel.isEvalFocused || isTextEditorInside(consoleDrawerHost))
  }
  var isEditingAnyChromeInput: Bool {
    isEditingURL || isEditingNewTabURL || isEditingFind || isEditingConsoleEval
  }

  /// first responder が自分か配下にあるか。
  var focusIsInside: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }
    return responder === self || responder.isDescendant(of: self)
  }

  var pageAvailability: BrowserInteractionContext.PageAvailability {
    if session.hasLiveWebPage {
      return .livePage
    }
    if session.activeHTTPURL != nil {
      return .urlOnly
    }
    return .none
  }

  /// 現在の対話文脈スナップショット。
  var interactionContextSnapshot: BrowserInteractionContext.Snapshot {
    BrowserInteractionContext.Snapshot(
      hasActiveJSDialog: hasActiveJSDialog,
      popoverState: popoverState,
      isSidebarOverlay: isSidebarOverlay,
      isEditingToolbarURL: isEditingURL,
      isEditingFind: isEditingFind,
      isEditingConsoleEval: isEditingConsoleEval,
      isEditingNewTabURL: isEditingNewTabURL,
      isShowingHandoffCard: isShowingHandoffCard,
      pageAvailability: pageAvailability)
  }

  /// 単一優先度モデルから導出する現在の最前面対話文脈。
  var interactionContext: BrowserInteractionContext {
    BrowserInteractionContext.resolve(interactionContextSnapshot)
  }

  /// ブラウザ内の焦点の宛先。`BrowserInteractionContext` から網羅導出する。
  var focusTarget: NSView {
    switch interactionContext.focusTarget(hasNavigatedWebView: hasLiveWebView) {
    case .jsDialog: jsDialogHost
    case .selfLayer: self
    case .webView: mountedRuntime?.webView ?? self
    }
  }

  /// キービュー循環（`Tab` / `Shift+Tab`）を封じ込めるブラウザ内部の境界ビュー。
  var keyViewContainmentBoundary: NSView? {
    guard !isHostOverlayOpen, mode == .full || ownsKeyRouting else { return nil }
    switch interactionContext.containmentBoundary(hasNavigatedWebView: hasLiveWebView) {
    case .jsDialog: return jsDialogHost
    case .popover: return popoverHost
    case .toolbar: return barHost
    case .sidebar: return sidebarContainer
    case .newTab: return newTabHost
    case .findBar: return findBarHost
    case .consoleDrawer: return consoleDrawerHost
    case .webView: return webView ?? self
    case .selfLayer: return self
    }
  }

  func wireSession() {
    session.onActiveDisplayChange = { [weak self] runtime, preservingChromeInteraction in
      self?.mountRuntime(runtime, preservingChromeInteraction: preservingChromeInteraction)
    }
    session.onActiveRuntimeStateChange = { [weak self] runtime in
      self?.syncActiveRuntimeState(runtime)
    }
    session.onActiveNavigationFinish = { [weak self] in
      guard let self else { return }
      if let runtime = self.mountedRuntime {
        self.findController.handleDidFinish(
          for: runtime.webView, committedURL: runtime.committedURL)
      }
      self.onNavigationFinish?()
    }
    session.onActiveDocumentCommit = { [weak self] runtime in
      guard let self, self.mountedRuntime === runtime else { return }
      self.findController.handleDidCommit(for: runtime.webView)
      self.syncConsoleState()
      self.syncActiveJSDialog()
    }
    session.onActiveConsoleChange = { [weak self] runtime in
      guard let self, self.mountedRuntime === runtime else { return }
      self.syncConsoleState()
    }
    session.onActiveDialogChange = { [weak self] runtime in
      guard let self, self.mountedRuntime === runtime else { return }
      self.syncActiveJSDialog()
    }
    session.canPresentJSDialogForTab = { [weak self] tabId in
      self?.canPresentJSDialog(forTab: tabId) ?? false
    }
  }

  func observeLocalization() {
    resizeHandle.toolTip = localization.string(.browserResizeTooltip)
    withObservationTracking {
      _ = localization.language
    } onChange: { [weak self] in
      DispatchQueue.main.async { self?.observeLocalization() }
    }
  }

  // MARK: - モード・比率・透かし・焦点

  func setSheetRatio(_ ratio: CGFloat) {
    let clamped = BrowserResizeSession.clampRatio(ratio)
    guard clamped != sheetRatio else { return }
    sheetRatio = clamped
    needsLayout = true
  }

  func setPeekUnderlay(_ underlay: BrowserPeekUnderlay) {
    if toolbar.peekUnderlay != underlay {
      toolbar.peekUnderlay = underlay
    }
  }

  func setFocused(_ focused: Bool) {
    let wasFocused = isBrowserFocused
    guard focused != wasFocused else { return }
    isBrowserFocused = focused
    if wasFocused && !focused {
      session.cancelActiveTabDialogs()
      closePopover()
      if !focusIsInside {
        endURLEditingExternally()
      }
    }
    syncFocusAppearance()
  }

  func focusBrowser() {
    guard mode.isOpen, !isHostOverlayOpen else { return }
    window?.makeFirstResponder(focusTarget)
  }

  /// 前面ホストオーバーレイ（パレット・モーダル等）の表示前にブラウザ層の一時状態を解除する。
  func prepareForHostOverlay() {
    resizeHandle.cancelDragIfNeeded()
    session.cancelActiveTabDialogs()
    closePopover()
    endURLEditingExternally()
    if focusIsInside {
      window?.makeFirstResponder(nil)
    }
  }

  func windowDidBecomeKey() {
    if mode.isOpen && !isHostOverlayOpen && !isPeeking
      && window?.isKeyWindow == true
      && window?.firstResponder === self
      && interactionContext == .page
      && focusTarget !== self
    {
      focusBrowser()
    }
  }

  func windowDidResignKey() {
    resizeHandle.cancelDragIfNeeded()
    let wasHovered = isSheetHovered
    let wasFocused = isBrowserFocused
    isSheetHovered = false
    session.cancelActiveTabDialogs()
    closePopover()
    setFocused(false)
    if wasHovered && !wasFocused {
      syncFocusAppearance()
    }
  }

  func setMode(_ next: BrowserMode, animated: Bool) {
    guard next != mode else { return }
    let previous = mode
    resizeHandle.cancelDragIfNeeded()
    let wasSidebarOpen = isSidebarOpen
    let wasNarrowOverlay = isSidebarOverlay
    let closingHandoff = (previous.isOpen && next == .closed) ? session.activeHandoffState : nil
    let closingWidth: CGFloat? =
      previous.isOpen && next == .closed && sheetView.frame.width > 0
      ? sheetView.frame.width : nil
    if next.isOpen {
      session.cancelActiveTabDialogs()
    } else {
      session.cancelAllPendingDialogs()
      closeFindBar(focusingBrowser: false)
      toastModel.clear()
    }
    closePopover()
    if !next.isOpen && wasNarrowOverlay {
      switch previous {
      case .sheet: sheetSidebarOpen = false
      case .full: fullSidebarOpen = false
      case .closed: break
      }
    }
    mode = next
    toolbar.mode = next
    if next.isOpen {
      endURLEditingKeepingFocus()
    } else {
      endURLEditingExternally()
    }
    if !next.isOpen {
      isPeeking = false
      toolbar.isPeeking = false
      isSheetHovered = false
    }
    handoffCardModel.frozenState = closingHandoff
    session.setBrowserOpen(next.isOpen)
    let fadeTarget: Fade? =
      if previous == .closed && next.isOpen {
        .sheet()
      } else if previous.isOpen && next == .closed {
        .sheet(closingWidth: closingWidth, closingSidebarOpen: wasSidebarOpen)
      } else {
        nil
      }
    runFade(fadeTarget, duration: Theme.Motion.base, animated: animated)
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func setPeeking(_ next: Bool, animated: Bool) {
    let normalized = mode.isOpen ? next : false
    guard normalized != isPeeking else { return }
    isPeeking = normalized
    toolbar.isPeeking = normalized
    if normalized {
      session.cancelActiveTabDialogs()
      resizeHandle.cancelDragIfNeeded()
      showArrowPointer()
    }
    let fadeTarget: Fade? = mode == .full ? .belowBar : (mode == .sheet ? .sheet() : nil)
    runFade(fadeTarget, duration: Theme.Motion.quick, animated: animated)
  }

  func requestModeChange(_ next: BrowserMode, animated: Bool) {
    if let onRequestModeChange {
      onRequestModeChange(next, animated)
    } else {
      setMode(next, animated: animated)
    }
  }
}
