import AppKit

extension EditorPaneView {
  var updateState: UpdateState? {
    (window?.delegate as? WindowController)?.updateState
  }

  var isHostOverlayPresented: Bool {
    ((window?.delegate as? WindowController)?.model.overlay ?? .none) != .none
  }

  var linkHoverViewportRect: NSRect {
    diffList != nil ? diffStackRect : bodyRect
  }

  var canShowLinkHover: Bool {
    isFaceVisible && !isPeeking && !popup.isOpen && !itemList.isOpen && !confirm.isShown
      && !isHostOverlayPresented
  }

  func applyHoveredLink(_ url: String?, at windowPoint: NSPoint?) {
    guard let url, !url.isEmpty, let windowPoint, canShowLinkHover else {
      clearHoveredLink()
      return
    }
    guard !linkHoverViewportRect.isEmpty else {
      clearHoveredLink()
      return
    }
    let overlay = ensureLinkHoverOverlay()
    layoutLinkHover()
    overlay.update(url: url, windowPoint: windowPoint)
    if overlay.isHidden { overlay.isHidden = false }
  }

  func clearHoveredLink() {
    linkHover?.clear()
    if let overlay = linkHover, !overlay.isHidden { overlay.isHidden = true }
  }

  func teardownLinkHover() {
    clearHoveredLink()
    linkHover?.removeFromSuperview()
    linkHover = nil
  }

  func layoutLinkHover() {
    guard let linkHover else { return }
    let viewport = linkHoverViewportRect
    if linkHover.frame != viewport { linkHover.frame = viewport }
    linkHover.updateTopTrailingReserved(linkHoverTopTrailingReserved())
  }

  func updateLinkHoverTopTrailingReserved() {
    linkHover?.updateTopTrailingReserved(linkHoverTopTrailingReserved())
  }

  func linkHoverTopTrailingReserved() -> CGFloat {
    guard !popup.isOpen, !dockHost.itemFrames.isEmpty else { return 0 }
    let viewport = linkHoverViewportRect
    guard !viewport.isEmpty else { return 0 }
    let topBand = CGRect(
      x: viewport.minX,
      y: viewport.minY,
      width: viewport.width,
      height: LinkHoverPlacement.inset + LinkHoverPlacement.estimatedChipHeight)
    var reserved: CGFloat = 0
    for itemFrame in dockHost.itemFrames where !itemFrame.isEmpty {
      let inBelowBar = belowBar.convert(itemFrame, from: dockHost)
      guard inBelowBar.intersects(topBand) else { continue }
      reserved = max(reserved, max(0, viewport.maxX - inBelowBar.minX) + LinkHoverPlacement.inset)
    }
    return reserved
  }

  private func ensureLinkHoverOverlay() -> LinkHoverOverlay {
    if let existing = linkHover { return existing }
    let overlay = LinkHoverOverlay(
      translucency: translucency ?? ChromeTranslucency(),
      updateState: updateState)
    overlay.autoresizingMask = []
    belowBar.addSubview(overlay, positioned: .below, relativeTo: dockHost)
    linkHover = overlay
    return overlay
  }
}
