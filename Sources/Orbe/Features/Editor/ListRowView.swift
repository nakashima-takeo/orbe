import AppKit

/// 行の列（`RowListView`）の行の view の基底。行の番号と、選択（地は editorListSelection。焦点の有無で色を変えない）と、
/// 右クリックのメニューの対象か（枠）と、ポインタの位置を持ち、VoiceOver には行（AX の row）として何行目か・選択を渡す。
/// 選択の地と対象の枠は、派生が `ground` で決める同じ形で描く。中身は派生が `drawContent` で描き、中身の文字列（AX の
/// ラベル）も派生が渡す。押下は列が受ける（行は素通し）——行の中に押せる部品を置く派生は、その位置を `control(at:)` で答える。
class ListRowView: NSView {
  /// 描いている行の番号（列が枠を割り当てる）。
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

  /// 開いている右クリックのメニューの対象か。
  var isMenuTarget = false {
    didSet { if isMenuTarget != oldValue { needsDisplay = true } }
  }

  /// ポインタの位置（行の座標。ポインタがこの行に無ければ nil）。変われば `pointerDidChange` を呼ぶ。
  var pointer: NSPoint? {
    didSet { if pointer != oldValue { pointerDidChange(from: oldValue) } }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    // 描くのは自分の枠の中だけ。枠の外へ描ける（既定）と、列を送るたびに見える範囲が変わったとして見えている行を
    // 全部描き直す。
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

  /// 行の地の形（行の座標の矩形と角丸。既定は行の全面で、角は丸めない）。
  var ground: (rect: NSRect, radius: CGFloat) { (bounds, 0) }

  /// 中身を描く（選択の地の上、対象の枠の下に）。
  func drawContent(_ colors: RowColors, in context: CGContext) {}

  /// ポインタが動いた・入った・出た（hover を描く派生が描き直しを決める）。
  func pointerDidChange(from old: NSPoint?) {}

  /// 行の座標 `point` にある部品（無ければ nil。押せない姿の部品も、押せないと添えて返す——列はその押下を源へ渡さない）。
  func control(at point: NSPoint) -> ListRowControl? { nil }

  /// 行の座標 `point` にある部品の説明（ツールチップ）。
  func help(at point: NSPoint) -> String? { nil }

  // MARK: - 描画の小道具

  /// 装置の画素へ揃える（SwiftUI が view の枠を揃えるのと同じ。字と地が半画素ずれない）。
  final func snap(
    _ value: CGFloat, _ rule: FloatingPointRoundingRule = .toNearestOrAwayFromZero
  ) -> CGFloat {
    let scale = window?.backingScaleFactor ?? 2
    return (value * scale).rounded(rule) / scale
  }

  /// 行の縦の中央に置いたときの上端。
  final func top(_ text: TextLine) -> CGFloat {
    snap((bounds.height - text.height) / 2)
  }

  /// 角丸の塗り。
  final func fill(_ rect: NSRect, radius: CGFloat, _ color: CGColor, in context: CGContext) {
    guard rect.width > 0, rect.height > 0 else { return }
    let r = max(0, min(radius, rect.width / 2, rect.height / 2))
    context.setFillColor(color)
    context.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
    context.fillPath()
  }

  /// 角丸の矩形の内側に沿う線。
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

  /// シェブロン（`EditorGlyphs.chevron` を `size` 角に。開いていると 90° 回す）を、左端 `x`・行の縦の中央に描く。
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

  /// ファイルとフォルダのアイコン（`size` 角）を、左端 `x`・行の縦の中央に描く。画像が無ければ何も描かない。
  final func drawIcon(
    _ icon: NSImage?, at x: CGFloat, size: CGFloat = Theme.Layout.editorFileIcon
  ) {
    icon?.draw(
      in: NSRect(x: snap(x), y: snap((bounds.height - size) / 2), width: size, height: size),
      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
  }

  /// シェブロンの線と線の幅（寸法ごとに 1 度だけ作る）。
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

/// 行の中の部品——源へ渡す番号と、行の座標の枠と、押せるか（押せない姿で描いているか）。
struct ListRowControl {
  let id: Int
  let frame: NSRect
  let isEnabled: Bool
}
