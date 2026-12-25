import AppKit

class ListRowView: NSView {
  var row: Int? {
    didSet { setAccessibilityIndex(row ?? 0) }
  }

  var isSelected = false {
    didSet {
      guard isSelected != oldValue else { return }
      needsDisplay = true
      setAccessibilitySelected(isSelected)
    }
  }

  var isMenuTarget = false {
    didSet { if isMenuTarget != oldValue { needsDisplay = true } }
  }

  var pointer: NSPoint? {
    didSet { if pointer != oldValue { pointerDidChange(from: oldValue) } }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    clipsToBounds = true
    setAccessibilityElement(true)
    setAccessibilityRole(.row)
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    let colors = RowColors.of(effectiveAppearance)
    let ground = self.ground
    if isSelected { fill(ground.rect, radius: ground.radius, colors.selection, in: context) }
    drawContent(colors, in: context)
    if isMenuTarget {
      strokeInside(
        ground.rect, radius: ground.radius, width: Theme.Layout.editorMenuTargetStroke,
        colors.menuTarget, in: context)
    }
  }

  var ground: (rect: NSRect, radius: CGFloat) { (bounds, 0) }

  func drawContent(_ colors: RowColors, in context: CGContext) {}

  func pointerDidChange(from old: NSPoint?) {}

  func control(at point: NSPoint) -> ListRowControl? { nil }

  func help(at point: NSPoint) -> String? { nil }

  final func snap(
    _ value: CGFloat, _ rule: FloatingPointRoundingRule = .toNearestOrAwayFromZero
  ) -> CGFloat {
    let scale = window?.backingScaleFactor ?? 2
    return (value * scale).rounded(rule) / scale
  }

  final func top(_ text: TextLine) -> CGFloat {
    snap((bounds.height - text.height) / 2)
  }

  final func fill(_ rect: NSRect, radius: CGFloat, _ color: CGColor, in context: CGContext) {
    guard rect.width > 0, rect.height > 0 else { return }
    let r = max(0, min(radius, rect.width / 2, rect.height / 2))
    context.setFillColor(color)
    context.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
    context.fillPath()
  }

  private func strokeInside(
    _ rect: NSRect, radius: CGFloat, width: CGFloat, _ color: CGColor, in context: CGContext
  ) {
    let line = rect.insetBy(dx: width / 2, dy: width / 2)
    guard line.width > 0, line.height > 0 else { return }
    let r = max(0, min(radius - width / 2, line.width / 2, line.height / 2))
    context.setStrokeColor(color)
    context.setLineWidth(width)
    context.addPath(CGPath(roundedRect: line, cornerWidth: r, cornerHeight: r, transform: nil))
    context.strokePath()
  }

  final func drawChevron(
    at x: CGFloat, size: CGFloat, open: Bool, _ color: CGColor, in context: CGContext
  ) {
    let chevron = Self.chevron(size: size)
    context.saveGState()
    context.translateBy(x: x + size / 2, y: bounds.height / 2)
    if open { context.rotate(by: .pi / 2) }
    context.translateBy(x: -size / 2, y: -size / 2)
    context.setStrokeColor(color)
    context.setLineWidth(chevron.lineWidth)
    context.addPath(chevron.path)
    context.strokePath()
    context.restoreGState()
  }

  final func drawIcon(
    _ icon: NSImage?, at x: CGFloat, size: CGFloat = Theme.Layout.editorFileIcon
  ) {
    icon?.draw(
      in: NSRect(x: snap(x), y: snap((bounds.height - size) / 2), width: size, height: size),
      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
  }

  private static var chevrons: [CGFloat: (path: CGPath, lineWidth: CGFloat)] = [:]

  static func chevron(size: CGFloat) -> (path: CGPath, lineWidth: CGFloat) {
    if let chevron = chevrons[size] { return chevron }
    let glyph = EditorGlyphs.chevron
    let k = size / glyph.viewBox
    let path = CGMutablePath()
    for part in glyph.parts(k) { path.addPath(part.path.cgPath) }
    let chevron = (path: path as CGPath, lineWidth: glyph.stroke * k)
    chevrons[size] = chevron
    return chevron
  }
}

struct ListRowControl {
  let id: Int
  let frame: NSRect
  let isEnabled: Bool
}
