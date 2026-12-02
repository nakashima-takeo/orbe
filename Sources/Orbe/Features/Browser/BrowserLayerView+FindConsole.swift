import AppKit

/// `BrowserLayerView` の `⌘F` ページ内検索バー・Console / Network ドロワー・ビュー内 JS ダイアログ調停。
extension BrowserLayerView {
  func wireFindConsoleDialogCallbacks() {
    wireFindBarCallbacks()
    wireConsoleDrawerCallbacks()
    wireJSDialogCallbacks()
  }

  private func wireFindBarCallbacks() {
    findBarActions.canFocusInput = { [weak self] in
      guard let self else { return false }
      return self.canAcceptInteractiveFocus && !self.isShowingHandoffCard
        && self.findController.isOpen && self.interactionContext.allowsChromeInputFocus(.find)
    }
    findBarActions.onQueryChange = { [weak self] query in
      self?.findController.updateQuery(query)
    }
    findBarActions.onNext = { [weak self] in
      guard let self else { return }
      self.endURLEditingKeepingFocus()
      self.findController.findNext()
      if !self.isEditingFind {
        self.focusBrowser()
      }
    }
    findBarActions.onPrevious = { [weak self] in
      guard let self else { return }
      self.endURLEditingKeepingFocus()
      self.findController.findPrevious()
      if !self.isEditingFind {
        self.focusBrowser()
      }
    }
    findBarActions.onClose = { [weak self] in
      guard let self else { return }
      self.endURLEditingKeepingFocus()
      self.closeFindBar(focusingBrowser: true)
    }
  }

  private func wireConsoleDrawerCallbacks() {
    consoleActions.onSelectTab = { [weak self] tab in
      self?.selectConsoleTab(tab)
    }
    consoleActions.onSelectFilter = { [weak self] filter in
      guard let self else { return }
      self.endURLEditingKeepingFocus()
      if !self.isEditingConsoleEval {
        self.reclaimFocusToSelfIfInside(self.consoleDrawerHost)
      }
      self.consoleModel.filter = filter
      if !self.isEditingConsoleEval {
        self.focusBrowser()
      }
    }
    consoleActions.onClear = { [weak self] in
      guard let self, !self.effectiveShowingHandoffCard else { return }
      self.endURLEditingKeepingFocus()
      if !self.isEditingConsoleEval {
        self.reclaimFocusToSelfIfInside(self.consoleDrawerHost)
      }
      self.mountedRuntime?.consoleLog.clear()
      if !self.isEditingConsoleEval {
        self.focusBrowser()
      }
    }
    consoleActions.onOpenSafariInspector = { [weak self] in
      guard let self else { return }
      self.endURLEditingKeepingFocus()
      self.showToast(self.localization.string(.browserToastInspectorGuide), duration: 3.4)
      if !self.isEditingConsoleEval {
        self.focusBrowser()
      }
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
  }

  private func wireJSDialogCallbacks() {
    dialogModel.canFocusPrompt = { [weak self] in
      guard let self else { return false }
      return self.canHostJSDialogInCurrentContext && self.hasActiveJSDialog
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
    guard mode.isOpen, !isHostOverlayOpen, !isPeeking,
      session.hasLiveWebPage, let webView, hasNavigated
    else { return }
    prepareForToolbarAction(endingURLEditing: true)
    closeSidebarOverlay(focusingBrowser: false)
    if isEditingConsoleEval {
      reclaimConsoleEvalFocus()
    }
    if !focusIsInside {
      focusBrowser()
    }
    findController.open(for: webView, committedURL: mountedRuntime?.committedURL)
    findBarHost.isHidden = false
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func closeFindBar(focusingBrowser: Bool = false) {
    guard findController.isOpen else { return }
    reclaimFocusToSelfIfInside(findBarHost)
    findController.close()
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
    if open {
      closeSidebarOverlay(focusingBrowser: false)
    }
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
    consoleDrawerHost.isHidden = !open
    syncConsoleState()
    needsLayout = true
    layoutSubtreeIfNeeded()
    if focusingBrowser {
      focusBrowser()
    }
  }

  func selectConsoleTab(_ tab: BrowserConsoleTab) {
    endURLEditingKeepingFocus()
    let wasConsole = consoleModel.activeTab == .console
    if consoleModel.activeTab != tab {
      if wasConsole {
        reclaimConsoleEvalFocus()
      }
      consoleModel.activeTab = tab
    }
    if !isEditingConsoleEval {
      focusBrowser()
    }
  }

  func evaluateConsoleInput(_ raw: String) -> Bool {
    guard mode.isOpen, !isHostOverlayOpen else { return false }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !effectiveShowingHandoffCard, let runtime = mountedRuntime,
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
    let showingCard = effectiveShowingHandoffCard
    let nextCanEvaluate = !showingCard && (runtime?.hasNavigated ?? false)
    if consoleModel.canEvaluate && !nextCanEvaluate {
      reclaimConsoleEvalFocus()
    }
    let nextActiveLog = showingCard ? nil : runtime?.consoleLog
    let hasVisibleLogRows =
      switch consoleModel.activeTab {
      case .console:
        !(nextActiveLog?.filteredEntries(filter: consoleModel.filter).isEmpty ?? true)
      case .network:
        !(nextActiveLog?.networkEntries.isEmpty ?? true)
      }
    let reclaimedLogFocus =
      !hasVisibleLogRows && !isEditingConsoleEval
      && reclaimFocusToSelfIfInside(consoleDrawerHost)
    consoleModel.activeLog = nextActiveLog
    consoleModel.canEvaluate = nextCanEvaluate
    let clampedErrors = min(showingCard ? 0 : (runtime?.consoleLog.errorCount ?? 0), 100)
    if toolbar.consoleErrorCount != clampedErrors {
      toolbar.consoleErrorCount = clampedErrors
    }
    if toolbar.isConsoleOpen != consoleModel.isOpen {
      toolbar.isConsoleOpen = consoleModel.isOpen
    }
    if reclaimedLogFocus && mode.isOpen && !isHostOverlayOpen {
      focusBrowser()
    }
  }

  // MARK: - ビュー内 JS ダイアログ

  private var canHostJSDialogInCurrentContext: Bool {
    canAcceptInteractiveFocus
      && BrowserInteractionContext.allowsJSDialogPresentation(in: interactionContextSnapshot)
  }

  func canPresentJSDialog(forTab tabId: UUID) -> Bool {
    canHostJSDialogInCurrentContext && displayedTabId == tabId
  }

  func syncActiveJSDialog() {
    if mountedRuntime?.dialogQueue.current != nil, !canHostJSDialogInCurrentContext {
      mountedRuntime?.dialogQueue.cancelAll()
    }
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
      window?.makeFirstResponder(jsDialogHost)
    } else if wasShowing && reclaimed && mode.isOpen && interactionContext == .page
      && !isHostOverlayOpen
    {
      focusBrowser()
    }
  }
}
