import AppKit

extension EditorPaneView {
  func wireDock() {
    popup.onOpen = { [weak self] in self?.popupDidOpen() }
    popup.onClose = { [weak self] dismissal in self?.popupDidClose(dismissal) }
    shell.actionButtonFrameDidChange = { [weak self] id, frame in
      self?.actionButtonFrames[id] = frame
    }
  }

  func dockRoot() -> EditorDockRoot {
    EditorDockRoot(
      shell: shell, popup: popup, commitPopup: commitPopup, reviewPopup: reviewPopup,
      localization: localization,
      fontResolver: fontResolver,
      translucency: translucency ?? ChromeTranslucency(),
      framesDidChange: { [weak self] frames in
        self?.dockHost.itemFrames = frames
        self?.updateLinkHoverTopTrailingReserved()
      })
  }

  var focusIsInDock: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }
    return responder.isDescendant(of: dockHost)
  }

  func layoutDock() {
    let margin = EditorDockRoot.margin
    dockHost.frame = dockRect.insetBy(dx: -margin, dy: -margin)
    let band = bodyBandHeight
    if shell.bodyBandHeight != band { shell.bodyBandHeight = band }
  }

  func pressIsOnDock(_ event: NSEvent) -> Bool {
    guard let hit = window?.contentView?.hitTest(event.locationInWindow) else { return false }
    if hit.isDescendant(of: dockHost) {
      return true
    }
    guard hit.isDescendant(of: barHost) else { return false }
    let point = convert(event.locationInWindow, from: nil)
    return actionButtonFrames.values.contains { $0.contains(point) }
  }

  private func popupDidOpen() {
    clearHoveredLink()
    if itemList.isOpen { itemList.close(.otherOpened) }
    popupReturn = focusPlace
    endListFocusHold()
    needsLayout = true
    layoutSubtreeIfNeeded()
    popupFocusWatch = watchFocus(
      in: dockHost, onLeave: { [weak self] in self?.popup.close(.focusLeft) },
      onFall: { [weak self] in self?.popup.close(.itemGone) })
  }

  private func popupDidClose(_ dismissal: EditorDismissal) {
    popupFocusWatch = nil
    containerDidClose(dismissal)
    if dismissal.returnsFocus { returnFocus(to: popupReturn) }
    updateLinkHoverTopTrailingReserved()
    needsLayout = true
  }

  func watchFocus(
    in host: NSView, onLeave: @escaping () -> Void, onFall: @escaping () -> Void
  ) -> EditorFocusWatch? {
    guard let window else { return nil }
    return EditorFocusWatch(window: window, host: host, onLeave: onLeave, onFall: onFall)
  }
}

@MainActor
final class EditorFocusWatch {
  private var observation: NSKeyValueObservation?

  init(
    window: NSWindow, host: NSView, onLeave: @escaping () -> Void, onFall: @escaping () -> Void
  ) {
    observation = window.observe(\.firstResponder) { [weak self, weak host] window, _ in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard self != nil, let host else { return }
          let responder = window.firstResponder
          if responder === window {
            onFall()
          } else if (responder as? NSView)?.isDescendant(of: host) != true {
            onLeave()
          }
        }
      }
    }
  }
}
