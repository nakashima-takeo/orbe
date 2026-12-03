import AppKit

/// `BrowserLayerView` のイベント判定（`hitTest`・透かし吸収）・キー単一裁定・ドラッグリサイズ処理。
extension BrowserLayerView {
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, frame.contains(point) else { return nil }
    if mode == .closed { return nil }
    if isPeeking { return self }
    let local = convert(point, from: superview)
    guard sheetView.frame.contains(local) else { return nil }
    return super.hitTest(point)
  }

  override func mouseDown(with event: NSEvent) {
    guard !isPeeking else { return }
    focusBrowser()
  }

  override func rightMouseDown(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}

  override func keyDown(with event: NSEvent) {
    guard mode.isOpen && !isHostOverlayOpen else { return }
    if isPlainEscape(event) {
      dismissOverlayOnEscape(isRepeat: event.isARepeat)
      return
    }
    if interactionContext == .jsDialog, isPlainReturn(event),
      !isTextEditorInside(jsDialogHost)
    {
      if !event.isARepeat {
        dialogModel.confirmCurrent()
      }
    }
  }

  override func cancelOperation(_ sender: Any?) {
    guard mode.isOpen && !isHostOverlayOpen else { return }
    let isRepeat = NSApp.currentEvent.map { $0.type == .keyDown && $0.isARepeat } ?? false
    dismissOverlayOnEscape(isRepeat: isRepeat)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard ownsKeyRouting else {
      return super.performKeyEquivalent(with: event)
    }
    if let composing = IMEComposition.composingTextView(in: window),
      composing.isDescendant(of: self)
    {
      return super.performKeyEquivalent(with: event)
    }
    if isPlainEscape(event) {
      return handleEscapeKeyEquivalent(event)
    }
    if interactionContext == .jsDialog, isPlainReturn(event),
      !isTextEditorInside(jsDialogHost)
    {
      if !event.isARepeat {
        dialogModel.confirmCurrent()
      }
      return true
    }
    guard let action = Keybindings.chromeAction(for: event) else {
      return super.performKeyEquivalent(with: event)
    }
    return routeChromeAction(action, event: event)
  }

  private func routeChromeAction(_ action: ChromeAction, event: NSEvent) -> Bool {
    let context = interactionContext
    switch action.browserRouting {
    case .window(.toggleBrowser):
      session.cancelAllPendingDialogs()
      closePopover()
      closeFindBar(focusingBrowser: false)
      endURLEditingExternally()
      onWindowCommand?(.toggleBrowser)
      return true
    case .browser(let browserAction):
      return routeBrowserAction(browserAction, in: context)
    case .window(let command):
      return routeWindowCommand(command, event: event, in: context)
    case .block:
      return true
    case .passthrough:
      if context == .jsDialog && !isTextEditorInside(jsDialogHost) { return true }
      return super.performKeyEquivalent(with: event)
    }
  }

  private func routeBrowserAction(
    _ browserAction: BrowserKeyAction, in context: BrowserInteractionContext
  ) -> Bool {
    switch context.disposition(for: browserAction) {
    case .consume:
      return true
    case .toggleClosePopover:
      closePopover()
      focusBrowser()
      return true
    case .keepPopoverAndExecute:
      handleBrowserKeyAction(browserAction, keepingPopover: true)
      return true
    case .closePopoverAndExecute:
      let previousFindToken = findController.focusToken
      let previousNewTabToken = newTabModel.focusToken
      closePopover()
      handleBrowserKeyAction(browserAction, keepingPopover: false)
      let movedToChromeInput =
        isEditingAnyChromeInput
        || findController.focusToken != previousFindToken
        || newTabModel.focusToken != previousNewTabToken
      if !isPopoverOpen && !hasActiveJSDialog && !movedToChromeInput {
        focusBrowser()
      }
      return true
    case .execute:
      handleBrowserKeyAction(browserAction, keepingPopover: false)
      return true
    }
  }

  private func routeWindowCommand(
    _ command: WindowCommand, event: NSEvent, in context: BrowserInteractionContext
  ) -> Bool {
    let isArrow = event.specialKey == .leftArrow || event.specialKey == .rightArrow
    let isArrowTabSwitch = (command == .nextTab || command == .prevTab) && isArrow
    let isTextEditorInModal: Bool =
      switch context {
      case .jsDialog: isTextEditorInside(jsDialogHost)
      case .formPopover: isTextEditorInside(popoverHost)
      default: false
      }
    switch context.disposition(
      for: command, isArrowTabSwitch: isArrowTabSwitch,
      isTextEditorInModal: isTextEditorInModal)
    {
    case .consume:
      return true
    case .passthroughToTextEditor:
      return super.performKeyEquivalent(with: event)
    case .closePopoverAndForward:
      closePopover()
      focusBrowser()
      onWindowCommand?(command)
      return true
    case .endURLEditingAndForward:
      endURLEditingKeepingFocus()
      focusBrowser()
      onWindowCommand?(command)
      return true
    case .forward:
      onWindowCommand?(command)
      return true
    }
  }

  private func handleEscapeKeyEquivalent(_ event: NSEvent) -> Bool {
    if dismissOverlayOnEscape(isRepeat: event.isARepeat) { return true }
    return super.performKeyEquivalent(with: event)
  }

  @discardableResult
  private func dismissOverlayOnEscape(isRepeat: Bool) -> Bool {
    switch interactionContext {
    case .jsDialog:
      if !isRepeat { dialogModel.cancelCurrent() }
      return true
    case .formPopover, .utilityPopover:
      if !isRepeat {
        closePopover()
        focusBrowser()
      }
      return true
    case .sidebarOverlay(let editingToolbarURL, _):
      if editingToolbarURL {
        guard !isTextEditorInside(barHost) else { return false }
        if !isRepeat { cancelURLEditing() }
        return true
      }
      if !isRepeat { closeSidebarOverlay(focusingBrowser: true) }
      return true
    case .chromeTextInput(let kind, _):
      return dismissChromeInputOnEscapeIfNotInEditor(kind, isRepeat: isRepeat)
    case .handoffCard:
      guard session.activeHandoffState?.hasUnderlyingPage == true else { return false }
      if !isRepeat, session.dismissActiveHandoffCard() {
        focusBrowser()
      }
      return true
    case .page:
      if findController.isOpen {
        if !isRepeat { closeFindBar(focusingBrowser: true) }
        return true
      }
      return false
    }
  }

  private func dismissChromeInputOnEscapeIfNotInEditor(
    _ kind: BrowserChromeTextInputKind, isRepeat: Bool
  ) -> Bool {
    switch kind {
    case .toolbarURL:
      guard !isTextEditorInside(barHost) else { return false }
      if !isRepeat { cancelURLEditing() }
      return true
    case .find:
      guard !isTextEditorInside(findBarHost) else { return false }
      if !isRepeat { closeFindBar(focusingBrowser: true) }
      return true
    case .consoleEval:
      guard !isTextEditorInside(consoleDrawerHost) else { return false }
      if !isRepeat { cancelConsoleEval() }
      return true
    case .newTab:
      guard !isTextEditorInside(newTabHost) else { return false }
      if !isRepeat { cancelNewTabURL() }
      return true
    }
  }

  private func handleBrowserKeyAction(_ action: BrowserKeyAction, keepingPopover: Bool) {
    switch action {
    case .newTab:
      openNewTab()
    case .closeTab:
      closeActiveTodayTab()
    case .reload:
      if reloadPage() {
        closeSidebarOverlay(focusingBrowser: true)
      }
    case .reopenClosedTab:
      reopenClosedTabFromShortcut()
    case .toggleSidebar:
      toggleSidebar()
    case .focusAddressBar:
      beginURLEditing()
    case .find:
      openFindBar()
    case .zoomIn:
      zoomIn(keepingPopover: keepingPopover)
    case .zoomOut:
      zoomOut(keepingPopover: keepingPopover)
    case .resetZoom:
      resetZoom(keepingPopover: keepingPopover)
    case .copyCleanURL:
      copyCleanURL()
    case .printPage:
      printActivePage()
    case .openExternal:
      openActivePageExternally()
    case .toggleDownloads:
      toggleDownloadsPopover()
    case .toggleConsole:
      toggleConsoleDrawer()
    }
  }

  private func isPlainEscape(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard modifiers.isEmpty else { return false }
    return event.keyCode == 53 || event.charactersIgnoringModifiers == "\u{1B}"
  }

  private func isPlainReturn(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard modifiers.isEmpty else { return false }
    return event.keyCode == 36 || event.keyCode == 76
      || event.charactersIgnoringModifiers == "\r"
  }

  func isTextEditorInside(_ container: NSView) -> Bool {
    guard let editor = window?.firstResponder as? NSTextView, editor.isEditable else {
      return false
    }
    return editor.isDescendant(of: container)
  }

  // MARK: - ドラッグリサイズ

  func dragDidStart() {
    session.cancelActiveTabDialogs()
    closePopover()
    endURLEditingKeepingFocus()
    focusBrowser()
    let session = BrowserResizeSession(initialRatio: sheetRatio, containerWidth: bounds.width)
    resizeSession = session
    snapBadge.kind = session.current.badgeKind
    syncFocusAppearance()
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func dragDidMove(to pointerX: CGFloat) {
    guard var session = resizeSession else { return }
    let preview = session.update(pointerX: pointerX, containerWidth: bounds.width)
    resizeSession = session
    snapBadge.kind = preview.badgeKind
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func dragDidEnd(cancelled: Bool) {
    guard let session = resizeSession else { return }
    resizeSession = nil
    snapBadge.kind = nil
    if cancelled {
      sheetRatio = session.startRatio
      needsLayout = true
      layoutSubtreeIfNeeded()
      syncFocusAppearance()
      return
    }
    switch session.commit() {
    case .keepSheet(let ratio):
      sheetRatio = ratio
      self.session.commitSheetRatio(Double(ratio))
      needsLayout = true
      layoutSubtreeIfNeeded()
      syncFocusAppearance()
    case .snapFull(let preserved):
      sheetRatio = preserved
      requestModeChange(.full, animated: true)
    case .close(let preserved):
      sheetRatio = preserved
      requestModeChange(.closed, animated: true)
    }
  }
}

/// hitTest を常に素通しする補助ビュー（左層ベール・右端 Peek ライン用）。
final class BrowserPassthroughView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 上下反転座標のコンテナ（`belowBar`・`contentView`・`sidebarContainer` 用）。
final class BrowserFlippedView: NSView {
  override var isFlipped: Bool { true }
}

/// 狭幅オーバーレイサイドバー背面の暗幕。クリックでサイドバーを閉じ、背面への入力貫通を防ぐ。
final class BrowserSidebarScrimView: NSView {
  var onTap: (() -> Void)?

  override func mouseDown(with event: NSEvent) {
    onTap?()
  }

  override func rightMouseDown(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}
}

/// シート上のホバーを監視する影コンテナ。背景色を持たず影と子ビューの配置のみを担う。
final class BrowserSheetContainerView: NSView {
  var onHoverChange: ((Bool) -> Void)?
  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  override func mouseEntered(with event: NSEvent) {
    onHoverChange?(true)
  }

  override func mouseExited(with event: NSEvent) {
    onHoverChange?(false)
  }
}
