import AppKit
import GhosttyKit

extension SurfaceView {
  static let linkHoverSearchBarReservedTrailing: CGFloat =
    SearchBar.barWidth + SearchBar.trailingInset + LinkHoverPlacement.inset

  var updateState: UpdateState? {
    (window?.delegate as? WindowController)?.updateState
  }

  func applyHoveredLink(_ url: String?, generation: UInt64?) {
    if let generation, generation != hoverLinkGeneration { return }
    guard let url, !url.isEmpty else {
      hideHoveredLink()
      return
    }
    guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor else {
      hideHoveredLink()
      return
    }
    let windowPoint = window.mouseLocationOutsideOfEventStream
    guard ownsPointer(at: windowPoint) else {
      hideHoveredLink()
      return
    }
    let overlay = ensureLinkHoverOverlay()
    overlay.updateTopTrailingReserved(linkHoverTopTrailingReserved)
    overlay.update(url: url, windowPoint: windowPoint)
    if overlay.isHidden { overlay.isHidden = false }
  }

  func applyMouseShape(_ shape: ghostty_action_mouse_shape_e, generation: UInt64?) {
    if shape == GHOSTTY_MOUSE_SHAPE_POINTER {
      if let generation, generation != hoverLinkGeneration { return }
      guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor,
        ownsPointer(at: window.mouseLocationOutsideOfEventStream)
      else { return }
    }
    mouseShape = shape
    if shape != GHOSTTY_MOUSE_SHAPE_POINTER {
      nonLinkMouseShape = shape
    }
    syncPointerCursorIfOwned()
  }

  func clearHoveredLink(detaching: Bool = false) {
    hoverLinkGeneration &+= 1
    hideHoveredLink()
    guard mouseShape == GHOSTTY_MOUSE_SHAPE_POINTER else { return }
    mouseShape = nonLinkMouseShape
    guard let window, window.isKeyWindow else { return }
    let windowPoint = window.mouseLocationOutsideOfEventStream
    if !detaching, !isHiddenOrHasHiddenAncestor, ownsPointer(at: windowPoint) {
      resolvedCursor.set()
    } else if NSCursor.current === NSCursor.pointingHand, let contentView = window.contentView {
      let pointInContent = contentView.convert(windowPoint, from: nil)
      if contentView.bounds.contains(pointInContent) {
        NSCursor.arrow.set()
        window.invalidateCursorRects(for: contentView)
      }
    }
  }

  func teardownLinkHover() {
    clearHoveredLink()
    linkHover?.removeFromSuperview()
    linkHover = nil
  }

  func updateHoverPointer(at windowPoint: NSPoint) {
    guard let linkHover, !linkHover.isHidden else { return }
    linkHover.updatePointer(windowPoint: windowPoint)
  }

  func updateLinkHoverTopTrailingReserved() {
    linkHover?.updateTopTrailingReserved(linkHoverTopTrailingReserved)
  }

  private var linkHoverTopTrailingReserved: CGFloat {
    searchBar != nil ? Self.linkHoverSearchBarReservedTrailing : 0
  }

  private func hideHoveredLink() {
    linkHover?.clear()
    if let overlay = linkHover, !overlay.isHidden { overlay.isHidden = true }
  }

  private func ensureLinkHoverOverlay() -> LinkHoverOverlay {
    if let existing = linkHover { return existing }
    let overlay = LinkHoverOverlay(
      translucency: chromeTranslucency ?? ChromeTranslucency(),
      updateState: updateState)
    overlay.updateTopTrailingReserved(linkHoverTopTrailingReserved)
    overlay.frame = bounds
    overlay.autoresizingMask = [.width, .height]
    if let first = subviews.first {
      addSubview(overlay, positioned: .below, relativeTo: first)
    } else {
      addSubview(overlay)
    }
    linkHover = overlay
    return overlay
  }
}
