import AppKit
import OrbeEditorCore
import os

extension EditorDocumentError: LogPublicError {
  var logPublicSummary: String {
    switch self {
    case .unreadable: "unreadable"
    case .notUTF8: "notUTF8"
    case .diskChanged: "diskChanged"
    }
  }
}

extension EditorPaneView {
  var focusIsInside: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }
    return responder === self || responder.isDescendant(of: self)
  }

  var focusIsInBody: Bool {
    focusIsInside && !focusIsInSidebar && !focusIsInItemList && !focusIsInDock && !focusIsInConfirm
  }

  var focusTarget: NSView {
    switch body {
    case .document(let shown): shown.responder
    case .rendered(let shown): shown.isShown ? shown.view.responder : self
    case .diff(let list): list.stack.responder
    case .pullRequestNotice, .empty: self
    }
  }

  override var acceptsFirstResponder: Bool { true }

  override func resignFirstResponder() -> Bool {
    endListFocusHold()
    if let generation = tree.input?.generation { inlineInputLostFocus(generation: generation) }
    return super.resignFirstResponder()
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    guard !faceHost.isHidden, let hit, hit.isDescendant(of: faceHost) else { return hit }
    return self
  }

  override func mouseDown(with event: NSEvent) {
    focusEditor()
  }

  func commitMarkedText() {
    document?.surface.commitMarkedText()
    diffList?.stack.keySurface?.commitMarkedText()
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if focusIsInConfirm { return confirmKeyEquivalent(event) }
    if focusIsInDock, event.modifierFlags.contains(.command), popup.keyEquivalent(event) {
      return true
    }
    if focusIsInside,
      handleProjectSearchKey(event) || handleSourceControlKey(event)
        || handlePullRequestKey(event)
    {
      return true
    }
    guard focusIsInside, let action = Keybindings.chromeAction(for: event)
    else { return super.performKeyEquivalent(with: event) }
    commitMarkedText()
    switch action.owner {
    case .window:
      if let command = action.windowCommand { faces?.requestWindowCommand(command) }
      return true
    case .editor:
      switch action {
      case .toggleEditorSidebar: toggleSidebar()
      case .toggleEditorItemList: toggleItemList()
      default: saveEdited()
      }
      return true
    case .eachFace:
      switch action {
      case .find:
        showSearch()
        return true
      case .increaseFontSize, .decreaseFontSize, .resetFontSize:
        return true
      default:
        return super.performKeyEquivalent(with: event)
      }
    }
  }

  private func confirmKeyEquivalent(_ event: NSEvent) -> Bool {
    guard let action = Keybindings.chromeAction(for: event) else { return false }
    if action.owner == .window, let command = action.windowCommand {
      faces?.requestWindowCommand(command)
    }
    return true
  }

  override func keyDown(with event: NSEvent) {}

  func saveEdited(then next: @escaping (EditorDocument) -> Void = { _ in }) {
    guard let faces, let target = faces.editor.editedDocument else { return }
    do {
      try faces.editor.saveEdited()
      next(target)
    } catch EditorDocumentError.diskChanged {
      guard let window else { return }
      let alert = UnsavedGate.overwriteAlert(language: localization.language)
      alert.beginSheetModal(for: window) { [weak self, weak target] response in
        guard let self, let faces = self.faces, let target,
          faces.editor.holds(target),
          UnsavedGate.shouldOverwrite(response)
        else { return }
        do {
          try target.save(force: true)
          next(target)
        } catch {
          SystemBeep.ring()
          Log.editor.error(
            """
            forced save failed: \(Log.errorSummary(error), privacy: .public) \
            (\(String(describing: error), privacy: .private))
            """)
        }
      }
    } catch {
      SystemBeep.ring()
      Log.editor.error(
        """
        save failed: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }
}

extension EditorPaneView {
  func containerDidClose(_ dismissal: EditorDismissal) {
    if dismissal == .escape { swallowedRepeat = "\u{1b}" }
  }

  func keyRepeatIsSwallowed(_ event: NSEvent) -> Bool {
    guard let swallowedRepeat else { return false }
    guard event.isARepeat, event.charactersIgnoringModifiers == swallowedRepeat else {
      if !event.isARepeat { self.swallowedRepeat = nil }
      return false
    }
    return true
  }
}

extension EditorPaneView {
  var focusTakesTyping: Bool {
    (window?.firstResponder as? NSView)?.inputContext != nil
  }

  func handleCycleKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard focusIsInside, event.specialKey == .tab || event.specialKey == .backTab,
      flags.isSubset(of: [.control, .shift]),
      (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
      flags.contains(.control) || isCyclingScreens || !focusTakesTyping,
      let screen = faces?.editor.screen
    else { return false }
    switchScreen(screen.neighbor(forward: !flags.contains(.shift)))
    isCyclingScreens = true
    swallowedRepeat = event.charactersIgnoringModifiers
    return true
  }
}
