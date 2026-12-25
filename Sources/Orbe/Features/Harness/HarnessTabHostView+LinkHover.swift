import AppKit

extension HarnessTabHostView {
  var updateState: UpdateState? {
    (window?.delegate as? WindowController)?.updateState
  }

  var canShowLinkHover: Bool {
    guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor,
      !isHostOverlayPresented(),
      !linkHoverController.isSlashPopupVisible,
      NSEvent.pressedMouseButtons == 0
    else { return false }
    return streamModel?.screenMode.isStream == true
  }

  var linkHoverViewportRect: NSRect {
    guard let anchor = streamModel?.focusCoordinator.anchorView(for: .stream),
      anchor.window === window,
      !anchor.isHiddenOrHasHiddenAncestor
    else { return .zero }
    let converted = convert(anchor.bounds, from: anchor).intersection(bounds)
    return converted.isNull ? .zero : converted
  }

  func wireLinkHoverController() {
    linkHoverController.canShowLinkHover = { [weak self] in
      self?.canShowLinkHover ?? false
    }
    linkHoverController.hostWindow = { [weak self] in
      self?.window
    }
    linkHoverController.streamAnchorView = { [weak self] in
      self?.streamModel?.focusCoordinator.anchorView(for: .stream)
    }
    linkHoverController.onApplyOverlay = { [weak self] url, windowPoint in
      self?.applyLinkHoverOverlay(url: url, windowPoint: windowPoint) ?? false
    }
    linkHoverController.onHideOverlay = { [weak self] in
      self?.hideLinkHoverOverlay()
    }
    linkHoverController.onSyncOverlayFrame = { [weak self] in
      self?.layoutLinkHover()
    }
  }

  func clearHoveredLink(detaching: Bool = false) {
    linkHoverController.clearAll(detaching: detaching)
  }

  func teardownLinkHover() {
    clearHoveredLink(detaching: true)
    linkHover?.removeFromSuperview()
    linkHover = nil
  }

  func layoutLinkHover() {
    guard let linkHover else { return }
    let viewport = linkHoverViewportRect
    if linkHover.frame != viewport {
      linkHover.frame = viewport
    }
  }

  func updateLinkHoverTopTrailingReserved() {
    linkHover?.updateTopTrailingReserved(linkHoverTopTrailingReserved)
  }

  private var linkHoverTopTrailingReserved: CGFloat {
    guard streamModel?.search.isPresented == true else { return 0 }
    return SearchBar.barWidth + Theme.Layout.harnessSearchBarTrailingInset
      + LinkHoverPlacement.inset
  }

  func updateLinkHoverWindowObservers() {
    let center = NotificationCenter.default
    for token in windowObservers {
      center.removeObserver(token)
    }
    windowObservers.removeAll()
    guard let window else {
      teardownLinkHover()
      return
    }
    windowObservers = [
      center.addObserver(
        forName: NSWindow.didResignKeyNotification,
        object: window,
        queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.clearHoveredLink() }
      },
      center.addObserver(
        forName: NSApplication.didResignActiveNotification,
        object: nil,
        queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.clearHoveredLink() }
      },
    ]
  }

  private func applyLinkHoverOverlay(url: String, windowPoint: NSPoint) -> Bool {
    guard !url.isEmpty, canShowLinkHover else {
      hideLinkHoverOverlay()
      return false
    }
    let viewport = linkHoverViewportRect
    guard !viewport.isEmpty else {
      hideLinkHoverOverlay()
      return false
    }
    let overlay = ensureLinkHoverOverlay()
    if overlay.frame != viewport {
      overlay.frame = viewport
    }
    overlay.updateTopTrailingReserved(linkHoverTopTrailingReserved)
    overlay.update(url: url, windowPoint: windowPoint)
    if overlay.isHidden {
      overlay.isHidden = false
    }
    return true
  }

  private func hideLinkHoverOverlay() {
    linkHover?.clear()
    if let overlay = linkHover, !overlay.isHidden {
      overlay.isHidden = true
    }
  }

  private func ensureLinkHoverOverlay() -> LinkHoverOverlay {
    if let existing = linkHover { return existing }
    let overlay = LinkHoverOverlay(translucency: translucency, updateState: updateState)
    overlay.autoresizingMask = []
    overlay.frame = linkHoverViewportRect
    addSubview(overlay)
    linkHover = overlay
    return overlay
  }
}
