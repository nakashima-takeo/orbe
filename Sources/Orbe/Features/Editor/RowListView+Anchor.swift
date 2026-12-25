import AppKit

extension RowListView {

  func holdAnchor() {
    guard let anchor, window != nil else { return }
    let visible = visibleRect
    var top = visible.minY
    if let target = anchoredRow(anchor.rows) {
      let offset = convert(NSPoint(x: 0, y: anchor.windowY), from: nil).y - visible.minY
      top = max(0, rect(ofRow: target).minY - offset)
    }
    bottomSpace = max(0, top + visible.height - contentHeight)
    resizeDocument()
    if visible.minY != top { scroll(NSPoint(x: 0, y: top)) }
    layoutRows()
    updatePointer()
  }

  func releaseAnchor() {
    guard anchor != nil else { return }
    anchor = nil
    guard bottomSpace != 0 else { return }
    let top = visibleRect.minY
    bottomSpace = 0
    resizeDocument()
    scroll(NSPoint(x: 0, y: min(top, max(0, bounds.height - visibleRect.height))))
    layoutRows()
  }

  private func anchoredRow(_ rows: RowListAnchor<Source.Selection>) -> Int? {
    let row =
      source.row(of: rows.pressed, in: drawn)
      ?? rows.successor.flatMap { source.row(of: $0, in: drawn) }
    return row.flatMap { $0 < rowCount ? $0 : nil }
  }

  func press(_ control: ListRowControl, in slot: Source.RowView, row: Int) {
    let windowY = convert(NSPoint(x: 0, y: slot.frame.minY), to: nil).y
    endPressGuard()
    guard let rows = source.press(row, control: control.id, in: drawn) else {
      return releaseAnchor()
    }
    anchor = (rows, windowY)
    guard let window else { return }
    pressGuard = RowListPressGuard(
      window: window, frame: slot.convert(control.frame, to: nil)
    ) { [weak self] event in self?.admits(event, control: control.id) ?? false }
  }

  private func admits(_ event: NSEvent, control: Int) -> Bool {
    guard let anchor, let target = anchoredRow(anchor.rows),
      window?.contentView?.hitTest(event.locationInWindow) === self
    else { return false }
    let point = convert(event.locationInWindow, from: nil)
    guard row(at: point) == target, let slot = slot(showing: target) else { return false }
    return slot.control(at: convert(point, to: slot))?.id == control
  }

  func endPressGuard() {
    pressGuard?.end()
    pressGuard = nil
  }
}
