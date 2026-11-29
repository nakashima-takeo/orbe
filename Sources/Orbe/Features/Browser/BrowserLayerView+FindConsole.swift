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
    guard mode.isOpen, let webView, hasNavigated else { return }
    session.cancelActiveTabDialogs()
    closePopover()
    endURLEditingKeepingFocus()
    if isSidebarOverlay {
      closeSidebarOverlay(focusingBrowser: false)
    }
    findController.open(for: webView)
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
    session.cancelActiveTabDialogs()
    closePopover()
    guard consoleModel.isOpen != open else { return }
    if !open {
      reclaimFocusToSelfIfInside(consoleDrawerHost)
    }
    consoleModel.isOpen = open
    toolbar.isConsoleOpen = open
    consoleDrawerHost.isHidden = !open
    syncConsoleState()
    needsLayout = true
    layoutSubtreeIfNeeded()
    if focusingBrowser && !isEditingAnyChromeInput {
      focusBrowser()
    }
  }

  func evaluateConsoleInput(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let runtime = mountedRuntime, runtime.hasNavigated else {
      return false
    }
    consoleModel.evalText = ""
    runtime.consoleLog.evaluateJavaScript(trimmed, in: runtime.webView)
    return true
  }

  func cancelConsoleEval() {
    reclaimFocusToSelfIfInside(consoleDrawerHost)
    consoleModel.isEvalFocused = false
    focusBrowser()
  }

  func syncConsoleState() {
    let runtime = mountedRuntime
    consoleModel.activeLog = runtime?.consoleLog
    consoleModel.canEvaluate = runtime?.hasNavigated ?? false
    let profile = session.activeProfileId.flatMap { session.store.profile(id: $0) }
    consoleModel.mcpAllowed = profile?.mcpAllowed ?? false
    toolbar.consoleErrorCount = runtime?.consoleLog.errorCount ?? 0
    toolbar.isConsoleOpen = consoleModel.isOpen
  }

  // MARK: - ビュー内 JS ダイアログ

  func canPresentJSDialog(forTab tabId: UUID) -> Bool {
    guard mode.isOpen, !isPeeking, displayedTabId == tabId else { return false }
    return interactionContext.allowsJSDialogPresentation
  }

  func syncActiveJSDialog() {
    let next = mountedRuntime?.dialogQueue.current
    let wasShowing = hasActiveJSDialog
    dialogModel.present(next)
    let isShowing = hasActiveJSDialog
    jsDialogHost.isHidden = !isShowing
    if isShowing && !wasShowing {
      reclaimFocusToSelfIfInside(contentStage)
      needsLayout = true
      layoutSubtreeIfNeeded()
      if case .prompt = next?.kind {
        // prompt は BrowserInlineTextField の focusToken が入力欄へ焦点を運ぶ。
      } else {
        window?.makeFirstResponder(jsDialogHost)
      }
    } else if !isShowing && wasShowing {
      reclaimFocusToSelfIfInside(jsDialogHost)
      needsLayout = true
      layoutSubtreeIfNeeded()
    }
  }
}
