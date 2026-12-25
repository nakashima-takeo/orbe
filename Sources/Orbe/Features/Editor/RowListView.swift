import AppKit

final class RowListView<Source: RowListSource>: NSView, NSViewContentSelectionInfo {
  let source: Source
  let rowHeight: CGFloat
  let trailingSpace: Bool
  var emoji: NSFont?
  private(set) var drawn: Source.Rows
  private var metrics: RowListMetrics
  var rowCount: Int { metrics.count }
  var anchor: (rows: RowListAnchor<Source.Selection>, windowY: CGFloat)?
  var bottomSpace: CGFloat = 0
  var pressGuard: RowListPressGuard?
  private var pointerIsInside = false
  private var multiClickControl: Int?
  private var multiClickRow: Int?
  private var slots: [Source.RowView] = []
  private var menuTarget: ((Source.Rows) -> Int?)? {
    didSet { layoutRows() }
  }
  private lazy var menuMark = MenuTargetMark<(Source.Rows) -> Int?> { [weak self] in
    self?.menuTarget = $0
  }

  var selectedRow: Int? {
    didSet {
      guard selectedRow != oldValue else { return }
      for slot in slots { slot.isSelected = slot.row != nil && slot.row == selectedRow }
      NSAccessibility.post(element: self, notification: .selectedRowsChanged)
    }
  }

  init(source: Source, rowHeight: CGFloat, trailingSpace: Bool) {
    self.source = source
    self.rowHeight = rowHeight
    self.trailingSpace = trailingSpace
    drawn = source.rows
    metrics = RowListMetrics(uniform: rowHeight, count: 0)
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.list)
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    endPressGuard()
    clearMultiClick()
    guard window != nil else { return }
    applyFocusRequest()
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      source.prepareRows(for: effectiveAppearance)
    }
  }

  func reloadRows() {
    let previous = drawn
    drawn = source.rows
    DispatchQueue.global(qos: .utility).async { withExtendedLifetime(previous) {} }
    let count = source.rowCount(in: drawn)
    metrics =
      source.rowMetrics(in: drawn)
      ?? source.rowHeights(in: drawn).map { RowListMetrics(heights: $0, fallback: rowHeight) }
      ?? RowListMetrics(uniform: rowHeight, count: count)
    holdAnchor()
    resizeDocument()
    layoutRows()
    updatePointer()
  }

  func row(of selection: Source.Selection) -> Int? {
    source.row(of: selection, in: drawn)
  }

  var contentHeight: CGFloat { metrics.total + (trailingSpace ? rowHeight : 0) }

  func resizeDocument() {
    let height = contentHeight + bottomSpace
    guard frame.height != height else { return }
    setFrameSize(NSSize(width: frame.width, height: height))
  }

  func fitWidth(to width: CGFloat) {
    guard width != frame.width else { return }
    setFrameSize(NSSize(width: width, height: frame.height))
    for slot in slots { slot.setFrameSize(NSSize(width: width, height: slot.frame.height)) }
  }

  func layoutRows() {
    let visible = visibleRect
    let lowest = metrics.minHeight
    let capacity = Int((max(visible.height, lowest) / lowest).rounded(.up)) + 1
    while slots.count < capacity {
      let slot = source.makeRowView()
      slot.frame = NSRect(x: 0, y: 0, width: bounds.width, height: rowHeight)
      addSubview(slot)
      slots.append(slot)
    }
    let count = shownCount
    let menuRow = menuTarget?(drawn)
    let first = min(metrics.row(at: max(0, visible.minY)) ?? count, count)
    var shown = Set<Int>()
    var row = first
    while row < count {
      let rect = self.rect(ofRow: row)
      guard rect.minY < visible.maxY else { break }
      let index = row % slots.count
      shown.insert(index)
      let slot = slots[index]
      if slot.row != row { slot.row = row }
      if slot.frame != rect { slot.frame = rect }
      source.show(row, of: drawn, in: slot, emoji: emoji)
      slot.isSelected = row == selectedRow
      slot.isMenuTarget = row == menuRow
      slot.isHidden = false
      row += 1
    }
    for (index, slot) in slots.enumerated() where !shown.contains(index) {
      slot.isHidden = true
      slot.row = nil
      slot.isSelected = false
      slot.isMenuTarget = false
      slot.pointer = nil
    }
  }

  private var shownCount: Int { min(rowCount, source.rowCount(in: drawn)) }

  func rect(ofRow row: Int) -> NSRect {
    NSRect(
      x: 0, y: metrics.top(of: row), width: bounds.width, height: metrics.height(of: row))
  }

  func row(at point: NSPoint) -> Int? {
    metrics.row(at: point.y).flatMap { $0 < shownCount ? $0 : nil }
  }

  func slot(showing row: Int) -> Source.RowView? {
    slots.first { $0.row == row && !$0.isHidden }
  }

  private func clearMultiClick() {
    multiClickControl = nil
    multiClickRow = nil
  }

  func pointerMoved(inside: Bool) {
    pointerIsInside = inside
    if !inside { clearMultiClick() }
    updatePointer()
  }

  func updatePointer() {
    guard pointerIsInside, let window, let scroll = enclosingScrollView else {
      return pointerDidLeave()
    }
    let location = window.mouseLocationOutsideOfEventStream
    guard scroll.bounds.contains(scroll.convert(location, from: nil)) else {
      return pointerDidLeave()
    }
    let point = convert(location, from: nil)
    let target = row(at: point).flatMap(slot(showing:))
    for slot in slots where slot !== target { slot.pointer = nil }
    guard let target else {
      toolTip = nil
      return
    }
    let local = convert(point, to: target)
    target.pointer = local
    let help = target.help(at: local)
    if toolTip != help { toolTip = help }
  }

  private func pointerDidLeave() {
    for slot in slots { slot.pointer = nil }
    toolTip = nil
  }

  func applyFocusRequest() {
    guard source.wantsFocus, let window else { return }
    window.makeFirstResponder(self)
    source.focusRequestDidApply()
  }

  override var acceptsFirstResponder: Bool {
    source.acceptsFocus
      && (window as? OrbeWindow)?.dispatchingEvent.map(Self.isControlClick) != true
  }

  override func becomeFirstResponder() -> Bool {
    source.focusDidChange(true)
    return true
  }

  override func resignFirstResponder() -> Bool {
    source.focusDidChange(false)
    return true
  }

  private static func isControlClick(_ event: NSEvent) -> Bool {
    event.type == .leftMouseDown && event.modifierFlags.contains(.control)
  }

  override func mouseDown(with event: NSEvent) {
    guard !Self.isControlClick(event) else { return }
    pointerIsInside = true
    if source.acceptsFocus { window?.makeFirstResponder(self) }
    let point = convert(event.locationInWindow, from: nil)
    guard let row = row(at: point) else { return clearMultiClick() }
    if let slot = slot(showing: row), let control = slot.control(at: convert(point, to: slot)) {
      multiClickRow = nil
      if event.clickCount <= 1 {
        multiClickControl = control.id
      } else if multiClickControl != control.id {
        return
      }
      if control.isEnabled { press(control, in: slot, row: row) }
      return
    }
    if event.clickCount <= 1 {
      multiClickControl = nil
      multiClickRow = row
      source.click(row, in: drawn)
    } else if multiClickControl == nil, multiClickRow == row {
      source.doubleClick(row, in: drawn)
    }
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let row = row(at: convert(event.locationInWindow, from: nil)),
      let answer = source.menu(for: row, in: drawn)
    else { return nil }
    menuMark.attach(answer.row, to: answer.menu)
    return answer.menu
  }

  var selectionAnchorRect: NSRect {
    guard let selectedRow, selectedRow < shownCount else { return .null }
    let shown = rect(ofRow: selectedRow).intersection(visibleRect)
    return shown.isEmpty ? .null : shown
  }

  private var keyIsRepeat = false

  override func keyDown(with event: NSEvent) {
    releaseAnchor()
    clearMultiClick()
    keyIsRepeat = event.isARepeat
    defer { keyIsRepeat = false }
    interpretKeyEvents([event])
  }

  override func keyUp(with event: NSEvent) {
    source.keyDidRelease()
  }

  private func perform(_ action: RowListKey.Action) {
    source.perform(RowListKey(action: action, isRepeat: keyIsRepeat), in: drawn)
  }

  override func moveUp(_ sender: Any?) { perform(.up) }
  override func moveDown(_ sender: Any?) { perform(.down) }
  override func moveUpAndModifySelection(_ sender: Any?) { perform(.up) }
  override func moveDownAndModifySelection(_ sender: Any?) { perform(.down) }
  override func moveLeft(_ sender: Any?) { perform(.left) }
  override func moveRight(_ sender: Any?) { perform(.right) }
  override func insertNewline(_ sender: Any?) { perform(.enter) }
  override func cancelOperation(_ sender: Any?) { perform(.escape) }

  override func scrollToBeginningOfDocument(_ sender: Any?) {
    scroll(NSPoint(x: 0, y: 0))
  }

  override func scrollToEndOfDocument(_ sender: Any?) {
    scroll(NSPoint(x: 0, y: max(0, bounds.height - visibleRect.height)))
  }

  override func scrollPageUp(_ sender: Any?) { page(by: -1) }
  override func scrollPageDown(_ sender: Any?) { page(by: 1) }
  override func pageUp(_ sender: Any?) { page(by: -1) }
  override func pageDown(_ sender: Any?) { page(by: 1) }

  override func accessibilityRows() -> [Any]? {
    slots.filter { $0.row != nil }.sorted { $0.row! < $1.row! }
  }

  override func accessibilityChildren() -> [Any]? { accessibilityRows() }

  override func accessibilityVisibleRows() -> [Any]? { accessibilityRows() }

  override func accessibilitySelectedRows() -> [Any]? {
    slots.filter(\.isSelected)
  }

  override func setAccessibilitySelectedRows(_ rows: [Any]?) {
    guard let row = (rows?.first as? ListRowView)?.row else { return }
    source.select(row, in: drawn)
  }

  override func accessibilityRowCount() -> Int { source.rowCount(in: drawn) }
}
