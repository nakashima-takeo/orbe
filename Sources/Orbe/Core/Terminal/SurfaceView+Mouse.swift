import AppKit
import GhosttyKit

extension SurfaceView {
  var resolvedCursor: NSCursor {
    TerminalMouseCursor.cursor(for: mouseShape)
  }

  func ownsPointer(at windowPoint: NSPoint) -> Bool {
    window?.contentView?.hitTest(windowPoint) === self
  }

  func syncPointerCursorIfOwned() {
    guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor,
      ownsPointer(at: window.mouseLocationOutsideOfEventStream)
    else { return }
    resolvedCursor.set()
  }

  private func mousePos(_ event: NSEvent) {
    guard let surface = surfacePtr else { return }
    let p = convert(event.locationInWindow, from: nil)
    ghostty_surface_mouse_pos(surface, p.x, bounds.height - p.y, ghosttyMods(event.modifierFlags))
  }

  override func mouseMoved(with event: NSEvent) {
    guard ownsPointer(at: event.locationInWindow) else {
      clearHoveredLink()
      if NSEvent.pressedMouseButtons == 0, let surface = surfacePtr {
        ghostty_surface_mouse_pos(surface, -1, -1, GHOSTTY_MODS_NONE)
      }
      return
    }
    mousePos(event)
    updateHoverPointer(at: event.locationInWindow)
  }

  override func mouseDragged(with event: NSEvent) { mousePos(event) }

  override func updateTrackingAreas() {
    trackingAreas.forEach { removeTrackingArea($0) }
    super.updateTrackingAreas()
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .activeAlways],
        owner: self, userInfo: nil))
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.cursorUpdate, .inVisibleRect, .activeInKeyWindow],
        owner: self, userInfo: nil))
  }

  override func cursorUpdate(with event: NSEvent) {
    syncPointerCursorIfOwned()
  }

  override func mouseEntered(with event: NSEvent) {
    guard ownsPointer(at: event.locationInWindow) else { return }
    mousePos(event)
    updateHoverPointer(at: event.locationInWindow)
    if window?.isKeyWindow == true, !isHiddenOrHasHiddenAncestor {
      resolvedCursor.set()
    }
  }

  override func mouseExited(with event: NSEvent) {
    clearHoveredLink()
    guard NSEvent.pressedMouseButtons == 0, let surface = surfacePtr else { return }
    ghostty_surface_mouse_pos(surface, -1, -1, ghosttyMods(event.modifierFlags))
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    guard let surface = surfacePtr else { return }
    if event.modifierFlags.contains(.command), !ghostty_surface_mouse_captured(surface) {
      ghostty_surface_mouse_pos(surface, -1, -1, ghosttyMods(event.modifierFlags))
    }
    mousePos(event)
    _ = ghostty_surface_mouse_button(
      surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, ghosttyMods(event.modifierFlags))
  }

  override func mouseUp(with event: NSEvent) {
    mousePos(event)
    guard let surface = surfacePtr else { return }
    _ = ghostty_surface_mouse_button(
      surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, ghosttyMods(event.modifierFlags))
  }

  override func rightMouseDown(with event: NSEvent) {
    sendMouseButton(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, event)
  }
  override func rightMouseUp(with event: NSEvent) {
    sendMouseButton(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, event)
  }
  override func otherMouseDown(with event: NSEvent) {
    sendMouseButton(GHOSTTY_MOUSE_PRESS, Self.mouseButton(event.buttonNumber), event)
  }
  override func otherMouseUp(with event: NSEvent) {
    sendMouseButton(GHOSTTY_MOUSE_RELEASE, Self.mouseButton(event.buttonNumber), event)
  }

  private func sendMouseButton(
    _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e, _ event: NSEvent
  ) {
    mousePos(event)
    guard let surface = surfacePtr else { return }
    _ = ghostty_surface_mouse_button(surface, state, button, ghosttyMods(event.modifierFlags))
  }

  private static func mouseButton(_ buttonNumber: Int) -> ghostty_input_mouse_button_e {
    switch buttonNumber {
    case 0: return GHOSTTY_MOUSE_LEFT
    case 1: return GHOSTTY_MOUSE_RIGHT
    case 2: return GHOSTTY_MOUSE_MIDDLE
    case 3: return GHOSTTY_MOUSE_EIGHT
    case 4: return GHOSTTY_MOUSE_NINE
    case 5: return GHOSTTY_MOUSE_SIX
    case 6: return GHOSTTY_MOUSE_SEVEN
    case 7: return GHOSTTY_MOUSE_FOUR
    case 8: return GHOSTTY_MOUSE_FIVE
    case 9: return GHOSTTY_MOUSE_TEN
    case 10: return GHOSTTY_MOUSE_ELEVEN
    default: return GHOSTTY_MOUSE_UNKNOWN
    }
  }

  override func scrollWheel(with event: NSEvent) {
    var x = event.scrollingDeltaX
    var y = event.scrollingDeltaY
    let precision = event.hasPreciseScrollingDeltas
    if precision {
      x *= 2
      y *= 2
    }
    if x != 0 || y != 0 { clearHoveredLink() }

    pendingScrollX += x
    pendingScrollY += y
    pendingScrollMods = scrollMods(precision: precision, phase: event.momentumPhase)

    guard !scrollFlushScheduled else { return }
    scrollFlushScheduled = true
    DispatchQueue.main.async { [weak self] in self?.flushScroll() }
  }

  func flushScroll() {
    scrollFlushScheduled = false
    guard let surface = surfacePtr, pendingScrollX != 0 || pendingScrollY != 0 else { return }

    let x = pendingScrollX
    let y = pendingScrollY
    let mods = pendingScrollMods
    pendingScrollX = 0
    pendingScrollY = 0

    ghostty_surface_mouse_scroll(surface, x, y, mods)
  }

  private func scrollMods(precision: Bool, phase: NSEvent.Phase) -> ghostty_input_scroll_mods_t {
    var value: Int32 = 0
    if precision { value |= 0b0000_0001 }
    let momentum: ghostty_input_mouse_momentum_e
    switch phase {
    case .began: momentum = GHOSTTY_MOUSE_MOMENTUM_BEGAN
    case .stationary: momentum = GHOSTTY_MOUSE_MOMENTUM_STATIONARY
    case .changed: momentum = GHOSTTY_MOUSE_MOMENTUM_CHANGED
    case .ended: momentum = GHOSTTY_MOUSE_MOMENTUM_ENDED
    case .cancelled: momentum = GHOSTTY_MOUSE_MOMENTUM_CANCELLED
    case .mayBegin: momentum = GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
    default: momentum = GHOSTTY_MOUSE_MOMENTUM_NONE
    }
    value |= Int32(momentum.rawValue) << 1
    return value
  }
}
