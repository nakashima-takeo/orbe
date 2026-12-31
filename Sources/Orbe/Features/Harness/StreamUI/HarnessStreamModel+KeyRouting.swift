import AppKit

extension HarnessStreamModel {
  func handleKeyEquivalent(_ event: NSEvent) -> Bool {
    if let action = HarnessStreamKeyAction.keyEquivalent(for: event) {
      if action == .toggleModelPalette, event.isARepeat { return true }
      performKeyAction(action)
      return true
    }
    if HarnessStreamKeyAction.isPasteKeyEquivalent(event), let target = returnFocusToComposer() {
      composer.disarmEscape()
      target.paste(nil)
      return true
    }
    return false
  }

  func handleFaceAction(_ action: HarnessFaceChromeAction) -> Bool {
    switch action {
    case .scrollToTop:
      guard screenMode.isStream else { return false }
      jumpToTop()
    case .scrollToBottom:
      guard screenMode.isStream else { return false }
      jumpToBottom(animated: false)
    case .find:
      guard screenMode.isStream else { return false }
      presentSearch()
    case .adjustTextZoom(let adjustment):
      guard !screenMode.isStatePanel else { return false }
      composer.disarmEscape()
      actions.onAdjustTextZoom(adjustment)
    }
    return true
  }

  func performKeyAction(_ action: HarnessStreamKeyAction) {
    switch action {
    case .jumpPreviousTurn: jumpTurn(.previous)
    case .jumpNextTurn: jumpTurn(.next)
    case .toggleExpandAllLogs: toggleExpandAllLogs()
    case .stash: handleStashKey()
    case .cyclePreviousSession: cycleSession(.previous)
    case .cycleNextSession: cycleSession(.next)
    case .toggleModelPalette:
      guard acceptsConversationControls else { return }
      composer.disarmEscape()
      openModelPalette()
    }
  }

  func cycleSession(_ direction: HarnessTurnDirection) {
    guard sessions.count > 1 else { return }
    let currentIndex = sessions.firstIndex { $0.id == activeDisplayedSessionId } ?? 0
    let count = sessions.count
    let nextIndex =
      direction == .next ? (currentIndex + 1) % count : (currentIndex - 1 + count) % count
    let nextId = sessions[nextIndex].id
    inspectSession(nextId == rootSessionId ? nil : nextId)
  }

  func handleLocalKeyDown(_ event: NSEvent) -> Bool {
    if let streamAction = HarnessStreamKeyAction.localKeyDown(for: event) {
      composer.disarmEscape()
      if streamAction == .stash, event.isARepeat { return true }
      performKeyAction(streamAction)
      return true
    }

    let responder = focusCoordinator.responderKind(for: event, in: hostView)

    if let scrollKey = HarnessStreamKeyAction.scrollKey(for: event), screenMode.isStream,
      !isScrollableTextInput(responder)
    {
      performScrollKey(scrollKey)
      return true
    }

    if let controlKey = HarnessStreamKeyAction.localControlKey(for: event) {
      switch controlKey {
      case .escape:
        return handleEscapeKey(event, responder: responder)
      case .controlC:
        return handleControlCKey(event, responder: responder)
      case .tab:
        return handleTabKey(forward: true, responder: responder)
      case .backtab:
        return handleTabKey(forward: false, responder: responder)
      }
    }

    if responder == .search, let direction = HarnessStreamKeyAction.searchStep(for: event) {
      advanceSearch(direction)
      return true
    }

    if responder == .dock {
      if let dockKey = HarnessStreamKeyAction.dockKey(for: event) {
        if asksTrust {
          trustPrompt.handleKey(dockKey, isRepeat: event.isARepeat)
        } else {
          inquiryDock.handleDockKey(dockKey, isRepeat: event.isARepeat)
        }
      }
      return true
    }

    composer.disarmEscape()
    if HarnessStreamKeyAction.isTypingTrigger(event) {
      returnFocusToComposer()
    }
    return false
  }

  @discardableResult
  private func returnFocusToComposer() -> MessageTextView? {
    focusCoordinator.returnFocusToComposerForInput(
      in: hostView, canCompose: canCompose, hasDockPrompt: hasDockPrompt)
  }

  private func performScrollKey(_ key: HarnessStreamScrollKey) {
    switch key {
    case .pageUp: scrollPage(.previous)
    case .pageDown: scrollPage(.next)
    case .home: jumpToTop()
    case .end: jumpToBottom(animated: false)
    }
  }

  private func isScrollableTextInput(_ responder: HarnessFocusCoordinator.ResponderKind) -> Bool {
    switch responder {
    case .composer: focusCoordinator.composerTextView?.canScrollVertically == true
    case .dockOther: focusCoordinator.dockOtherTextView?.canScrollVertically == true
    case .dock, .search, .host, .other: false
    }
  }

  private func isSlashPopupActive(for responder: HarnessFocusCoordinator.ResponderKind) -> Bool {
    canCompose && composer.isSlashPopupOpen && responder == .composer
  }

  private func handleEscapeKey(
    _ event: NSEvent,
    responder: HarnessFocusCoordinator.ResponderKind
  ) -> Bool {
    if event.isARepeat { return true }
    if isSlashPopupActive(for: responder) {
      composer.dismissSlashPopup()
      return true
    }
    if search.isPresented, [.search, .host, .other].contains(responder) {
      closeSearch()
      return true
    }
    if responder == .dockOther {
      focusInquiryDock()
      return true
    }
    if responder == .dock {
      if asksTrust {
        trustPrompt.choose(.decline)
      } else {
        inquiryDock.handleDockEscape()
      }
      return true
    }
    if hasActiveInquiry {
      return true
    }
    if rewindSelection != nil {
      cancelRewind()
      return true
    }
    if let operation = escapeOperation, composer.handleEscape(for: operation) {
      switch operation {
      case .interrupt: interruptConversation()
      case .rewind: beginRewind()
      }
    }
    return true
  }

  private func handleControlCKey(
    _ event: NSEvent,
    responder: HarnessFocusCoordinator.ResponderKind
  ) -> Bool {
    if event.isARepeat { return true }
    guard canStop, !isSlashPopupActive(for: responder) else {
      return false
    }
    switch responder {
    case .dock, .host:
      interruptConversation()
      return true
    case .composer, .dockOther, .search, .other:
      guard
        !focusCoordinator.hasActiveTextSelection(
          for: event, responderKind: responder, in: hostView)
      else {
        return false
      }
      interruptConversation()
      return true
    }
  }

  private func handleTabKey(
    forward: Bool,
    responder: HarnessFocusCoordinator.ResponderKind
  ) -> Bool {
    let delta = forward ? 1 : -1
    switch responder {
    case .composer:
      if composer.isSlashPopupOpen {
        composer.completeSlashSelection(via: .tab)
      } else if hasDockPrompt {
        focusInquiryDock()
      }
      return true
    case .dock:
      if inquiries.count > 1 {
        inquiryDock.cycleInquiry(delta: delta)
      } else if inquiries.count == 1, showsComposerInput {
        focusComposer()
      }
      return true
    case .dockOther:
      if inquiries.count > 1 {
        inquiryDock.cycleInquiry(delta: delta)
      }
      focusInquiryDock()
      return true
    case .search, .host, .other:
      if hasDockPrompt {
        focusInquiryDock()
      } else if canCompose {
        focusComposer()
      }
      return true
    }
  }
}
