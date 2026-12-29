import AppKit

final class ColumnResizeHandle: NSView {
  var shownWidth: () -> CGFloat = { 0 }
  var onDrag: ((CGFloat) -> Void)?
  var onRelease: (() -> Void)?
  var onDoubleClick: (() -> Void)?
  var highlight: Highlight?
  private var grab: (x0: CGFloat, width0: CGFloat)? {
    didSet { needsDisplay = true }
  }
  private var isHovered = false {
    didSet { needsDisplay = true }
  }

  struct Highlight {
    let color: NSColor
    let width: CGFloat
  }

  var isHighlighted: Bool { highlight != nil && (isHovered || grab != nil) }

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [
          .cursorUpdate, .mouseEnteredAndExited, .enabledDuringMouseDrag, .activeInKeyWindow,
          .inVisibleRect,
        ], owner: self))
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  override func cursorUpdate(with event: NSEvent) {
    NSCursor.resizeLeftRight.set()
  }

  override func mouseEntered(with event: NSEvent) { isHovered = true }
  override func mouseExited(with event: NSEvent) { isHovered = false }

  override func viewDidHide() {
    super.viewDidHide()
    isHovered = false
  }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    guard superview == nil else { return }
    isHovered = false
    grab = nil
  }

  override func draw(_ dirtyRect: NSRect) {
    guard isHighlighted, let highlight else { return }
    highlight.color.setFill()
    NSRect(
      x: bounds.midX - highlight.width / 2, y: bounds.minY, width: highlight.width,
      height: bounds.height
    ).fill()
  }

  private func x(in event: NSEvent) -> CGFloat {
    guard let superview else { return 0 }
    return superview.convert(event.locationInWindow, from: nil).x
  }

  override func mouseDown(with event: NSEvent) {
    if event.clickCount >= 2, let onDoubleClick {
      grab = nil
      onDoubleClick()
      return
    }
    grab = (x(in: event), shownWidth())
  }

  override func mouseDragged(with event: NSEvent) {
    guard let grab else { return }
    onDrag?(grab.width0 + x(in: event) - grab.x0)
  }

  override func mouseUp(with event: NSEvent) {
    guard grab != nil else { return }
    grab = nil
    onRelease?()
  }

  override func rightMouseDown(with event: NSEvent) {}
}
