import AppKit

final class FocuslessHitView: NSView {
  override var acceptsFirstResponder: Bool { false }
  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {}

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let face = superview as? MetalTextView, !face.skipsFocuslessHit,
      face.takesNoFocus(at: point)
    else { return nil }
    return self
  }

  override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
  override func mouseDragged(with event: NSEvent) { superview?.mouseDragged(with: event) }
  override func mouseUp(with event: NSEvent) { superview?.mouseUp(with: event) }
  override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }
  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    superview?.willOpenMenu(menu, with: event)
  }
}

extension MetalTextView {
  func takesNoFocus(at point: CGPoint) -> Bool {
    if overview.area(at: point) != nil { return true }
    guard let stack = place?.stack else { return false }
    let surface: MetalTextSurface
    switch stack.hit(at: point) {
    case .header, .picture: return stack.text(at: point) == nil
    case .pairFold, .pairGutterButton, .pairRowBand, .divider, .thumb: return true
    case .surface(let hit): surface = hit
    case .none: return false
    }
    switch surface.target(at: surface.local(point)) {
    case .foldBand, .rowBand, .gutterButton, .gutterSpace, .numberSelect: return true
    default: return false
    }
  }
}
