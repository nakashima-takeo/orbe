import AppKit

/// ハーネス画面のキー等価・ストリーム操作キーと単一関門キー裁定（`Esc`・`Ctrl+C`・`Tab`・確認カードの数字キー）。
extension HarnessStreamModel {
  func handleKeyEquivalent(_ event: NSEvent) -> Bool {
    guard let action = HarnessStreamKeyAction.keyEquivalent(for: event) else { return false }
    if action == .toggleModelPalette, event.isARepeat { return true }
    performKeyAction(action)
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
      guard canCompose, !hasActiveInquiry else { return }
      composer.disarmInterrupt()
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

  /// 主窓 `OrbeWindow.sendEvent` 単一関門から届く非変換時 `.keyDown` を優先順に一元裁定する。
  func handleLocalKeyDown(_ event: NSEvent) -> Bool {
    if let streamAction = HarnessStreamKeyAction.localKeyDown(for: event) {
      composer.disarmInterrupt()
      if streamAction == .stash, event.isARepeat { return true }
      performKeyAction(streamAction)
      return true
    }

    let responder = focusCoordinator.responderKind(for: event, in: boundBody?.hostView)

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

    if responder == .dock {
      if let dockKey = HarnessStreamKeyAction.dockKey(for: event) {
        inquiryDock.handleDockKey(dockKey, isRepeat: event.isARepeat)
      }
      return true
    }

    if composer.isInterruptArmed {
      composer.disarmInterrupt()
    }
    return false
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
    if responder == .dockOther {
      focusInquiryDock()
      return true
    }
    if responder == .dock {
      inquiryDock.handleDockEscape()
      return true
    }
    if hasActiveInquiry {
      return true
    }
    if canInterrupt {
      if composer.handleInterruptEscape() {
        interruptConversation()
      }
      return true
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
    case .composer, .dockOther, .other:
      guard
        !focusCoordinator.hasActiveTextSelection(
          for: event, responderKind: responder, in: boundBody?.hostView)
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
      } else if hasActiveInquiry {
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
    case .host, .other:
      if hasActiveInquiry {
        focusInquiryDock()
      } else if canCompose {
        focusComposer()
      }
      return true
    }
  }
}
