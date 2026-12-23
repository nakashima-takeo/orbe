import AppKit

/// 左右に並ぶ区画の境に置く当たり（押下とカーソルを受ける見えない細い領域）。掴んだ瞬間に境が描かれている位置（左の区画の
/// 表示幅。エディター面が狭くて表示幅を切り詰めている間は、覚えている幅と違う）を起点に、ポインタの移動ぶんだけ幅を
/// 求める（境のどこを掴んでも引いた距離だけ動く）。`onDoubleClick` があれば、2 回目の押下でそれを呼び、掴みを始めない。
/// `highlight` があれば、ポインタが載っている間と掴んでから離すまでの間、当たりの中央に縦の線を描く（境の線の上に重なる）。
///
/// カーソルは tracking area の `cursorUpdate` で出す。`.inVisibleRect` の tracking area は view の可視矩形に
/// 自動で追随するので、生成時に 1 つ登録すれば pane の `layout()` が frame を置き直しても再登録が要らない
/// （cursor rect は窓が再計算する契機に依るため、frame の移動後に古い矩形が残りうる）。
final class ColumnResizeHandle: NSView {
  /// 境が今描かれている位置（左の区画の表示幅）。
  var shownWidth: () -> CGFloat = { 0 }
  /// ポインタが求める左の区画の幅。
  var onDrag: ((CGFloat) -> Void)?
  /// 掴みを離した。
  var onRelease: (() -> Void)?
  /// ダブルクリックした（nil なら 2 回目の押下も掴みになる）。
  var onDoubleClick: (() -> Void)?
  /// 境の強調の見え方（nil なら描かない）。
  var highlight: Highlight?
  private var grab: (x0: CGFloat, width0: CGFloat)? {
    didSet { needsDisplay = true }
  }
  private var isHovered = false {
    didSet { needsDisplay = true }
  }

  /// 境の強調の色と線の幅。
  struct Highlight {
    let color: NSColor
    let width: CGFloat
  }

  /// 境の強調を描いているか。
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

  /// 外されたら、ポインタも掴みも無かったことにする（外された view には mouseUp も届かない）。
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

  // AppKit は、メニューの出ない右クリックを、下に重なる view（左右の区画）へ渡す。
  override func rightMouseDown(with event: NSEvent) {}
}
