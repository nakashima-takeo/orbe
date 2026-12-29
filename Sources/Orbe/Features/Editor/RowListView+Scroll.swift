import AppKit

extension RowListView {
  func scrollRowToVisible(_ row: Int) {
    guard row < rowCount else { return }
    let shown = rect(ofRow: row)
    let visible = visibleRect
    guard shown.minY < visible.minY || shown.maxY > visible.maxY else { return }
    releaseAnchor()
    scrollToVisible(NSRect(x: 0, y: shown.minY, width: 1, height: shown.height))
  }

  func scrollRowToCenter(_ row: Int) {
    guard row < rowCount else { return }
    releaseAnchor()
    let visible = visibleRect
    let top = rect(ofRow: row).midY - visible.height / 2
    scroll(NSPoint(x: 0, y: min(max(0, top), max(0, bounds.height - visible.height))))
  }

  func page(by direction: CGFloat) {
    let step = max(rowHeight, visibleRect.height - rowHeight) * direction
    let top = min(
      max(0, visibleRect.minY + step), max(0, bounds.height - visibleRect.height))
    scroll(NSPoint(x: 0, y: top))
  }
}
