import AppKit
import WebKit

/// `BrowserLayerView` の `⌘F` ページ内検索バー・Console / Network ドロワー・ビュー内 JS ダイアログ調停。
extension BrowserLayerView {
  func wireFindConsoleDialogCallbacks() {
    findBarActions.canFocusInput = { [weak self] in
      guard let self else { return false }
      return self.mode.isOpen && self.findController.isOpen && !self.hasActiveJSDialog
        && !self.isPopoverOpen && !self.isSidebarOverlay && !self.isEditingURL
    }
    findBarActions.onQueryChange = { [weak self] query in
      self?.findController.updateQuery(query)
    }
    findBarActions.onNext = { [weak self] in
      self?.findController.findNext()
    }
    findBarActions.onPrevious = { [weak self] in
      self?.findController.findPrevious()
    }
    findBarActions.onClose = { [weak self] in
      self?.closeFindBar(focusingBrowser: true)
    }

    consoleActions.canFocusEval = { [weak self] in
      guard let self else { return false }
      return self.mode.isOpen && self.consoleModel.isOpen && self.consoleModel.canEvaluate
        && !self.hasActiveJSDialog && !self.isPopoverOpen && !self.isSidebarOverlay
        && !self.isEditingURL
    }
    consoleActions.onSelectTab = { [weak self] tab in
      self?.selectConsoleTab(tab)
    }
    consoleActions.onClear = { [weak self] in
      guard let self else { return }
      self.mountedRuntime?.consoleLog.clear()
      self.syncConsoleState()
    }
    consoleActions.onOpenSafariInspector = { [weak self] in
      guard let self else { return }
      self.showToast(self.localization.string(.browserToastInspectorGuide), duration: 3.4)
    }
    consoleActions.onClose = { [weak self] in
      self?.setConsoleOpen(false, focusingBrowser: true)
    }
    consoleActions.onEvaluate = { [weak self] raw in
      self?.evaluateConsoleInput(raw) ?? false
    }
    consoleActions.onCancelEval = { [weak self] in
      self?.cancelConsoleEval()
    }

    dialogModel.canFocusPrompt = { [weak self] in
      guard let self else { return false }
      return self.mode.isOpen && !self.isPeeking && self.focusIsInside
        && self.window?.isKeyWindow == true && !(self.isHostOverlayPresented?() ?? false)
        && self.interactionContext == .jsDialog
    }
    dialogModel.onRespond = { [weak self] response, suppress in
      guard let self else { return }
      self.reclaimFocusToSelfIfInside(self.jsDialogHost)
      self.mountedRuntime?.dialogQueue.respondToCurrent(response, suppressFurther: suppress)
      self.syncActiveJSDialog()
      if !self.hasActiveJSDialog {
        self.focusBrowser()
      }
    }
  }

  // MARK: - ページ内検索バー（⌘F）

  func openFindBar() {
    guard mode.isOpen, session.hasLiveWebPage, let webView, hasNavigated else { return }
    session.cancelActiveTabDialogs()
    closePopover()
    endURLEditingKeepingFocus()
    if isSidebarOverlay {
      closeSidebarOverlay(focusingBrowser: false)
    }
    findController.open(for: webView, committedURL: mountedRuntime?.committedURL)
    findBarHost.isHidden = false
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func closeFindBar(
    clearingWebView overrideWebView: WKWebView? = nil, focusingBrowser: Bool = false
  ) {
    guard findController.isOpen || overrideWebView != nil else { return }
    reclaimFocusToSelfIfInside(findBarHost)
    findController.close(clearingWebView: overrideWebView)
    findBarHost.isHidden = true
    needsLayout = true
    layoutSubtreeIfNeeded()
    if focusingBrowser && mode.isOpen {
      focusBrowser()
    }
  }

  // MARK: - Console / Network ドロワー（⌘⌥I）

  func toggleConsoleDrawer() {
    guard mode.isOpen else { return }
    setConsoleOpen(!consoleModel.isOpen, focusingBrowser: true)
  }

  func setConsoleOpen(_ open: Bool, focusingBrowser: Bool = true) {
    guard mode.isOpen else { return }
    prepareForToolbarAction(endingURLEditing: true)
    guard consoleModel.isOpen != open else {
      if focusingBrowser {
        focusBrowser()
      }
      return
    }
    if !open {
      reclaimConsoleEvalFocus()
    }
    consoleModel.isOpen = open
    toolbar.isConsoleOpen = open
    consoleDrawerHost.isHidden = !open
    syncConsoleState()
    needsLayout = true
    layoutSubtreeIfNeeded()
    if focusingBrowser {
      focusBrowser()
    }
  }

  func selectConsoleTab(_ tab: BrowserConsoleTab) {
    guard consoleModel.activeTab != tab else { return }
    if consoleModel.activeTab == .console {
      reclaimConsoleEvalFocus()
    }
    consoleModel.activeTab = tab
  }

  func evaluateConsoleInput(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !isShowingHandoffCard, let runtime = mountedRuntime,
      runtime.hasNavigated
    else {
      return false
    }
    consoleModel.evalText = ""
    runtime.consoleLog.evaluateJavaScript(trimmed, in: runtime.webView)
    return true
  }

  func cancelConsoleEval() {
    reclaimConsoleEvalFocus()
    focusBrowser()
  }

  func reclaimConsoleEvalFocus() {
    reclaimFocusToSelfIfInside(consoleDrawerHost)
    consoleModel.isEvalFocused = false
  }

  func syncConsoleState() {
    let runtime = mountedRuntime
    let nextCanEvaluate = !isShowingHandoffCard && (runtime?.hasNavigated ?? false)
    if consoleModel.canEvaluate && !nextCanEvaluate {
      reclaimConsoleEvalFocus()
    }
    consoleModel.activeLog = runtime?.consoleLog
    consoleModel.canEvaluate = nextCanEvaluate
    toolbar.consoleErrorCount = runtime?.consoleLog.errorCount ?? 0
    toolbar.isConsoleOpen = consoleModel.isOpen
  }

  // MARK: - ビュー内 JS ダイアログ

  func canPresentJSDialog(forTab tabId: UUID) -> Bool {
    guard mode.isOpen, !isPeeking, displayedTabId == tabId,
      focusIsInside, window?.isKeyWindow == true,
      !(isHostOverlayPresented?() ?? false)
    else { return false }
    let context = interactionContext
    if context == .jsDialog {
      return !isPopoverOpen && !isSidebarOverlay && !isEditingAnyChromeInput
        && !isShowingHandoffCard
    }
    return context.allowsJSDialogPresentation
  }

  func syncActiveJSDialog() {
    let previous = dialogModel.presentation
    let next = mountedRuntime?.dialogQueue.current
    guard previous?.id != next?.id else { return }
    let wasShowing = previous != nil
    let willShow = next != nil

    let reclaimed = wasShowing && reclaimFocusToSelfIfInside(jsDialogHost)
    if willShow && !wasShowing {
      reclaimFocusToSelfIfInside(contentStage)
    }
    dialogModel.present(next)
    jsDialogHost.isHidden = !willShow
    needsLayout = true
    layoutSubtreeIfNeeded()
    if willShow {
      if focusIsInside && window?.isKeyWindow == true && !(isHostOverlayPresented?() ?? false) {
        window?.makeFirstResponder(jsDialogHost)
      } else {
        session.cancelActiveTabDialogs()
      }
    } else if wasShowing && reclaimed && mode.isOpen && interactionContext == .page
      && !(isHostOverlayPresented?() ?? false)
    {
      focusBrowser()
    }
  }
}
