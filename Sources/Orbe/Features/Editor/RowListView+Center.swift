import AppKit

/// 行を送る口（最小限の見せ・中ほどへの送り・1 画面送り）。
extension RowListView {
  /// 見えていなければ、見えるところまで最小限だけ送る（送るなら錨を外す）。
  func scrollRowToVisible(_ row: Int) {
    guard row < rowCount else { return }
    let shown = rect(ofRow: row)
    let visible = visibleRect
    guard shown.minY < visible.minY || shown.maxY > visible.maxY else { return }
    releaseAnchor()
    scrollToVisible(NSRect(x: 0, y: shown.minY, width: 1, height: shown.height))
  }

  /// 行を、見えている範囲の高さの中ほどへ送る（文書の範囲に収める。錨を外す）。
  func scrollRowToCenter(_ row: Int) {
    guard row < rowCount else { return }
    releaseAnchor()
    let visible = visibleRect
    let top = rect(ofRow: row).midY - visible.height / 2
    scroll(NSPoint(x: 0, y: min(max(0, top), max(0, bounds.height - visible.height))))
  }

  /// 1 画面ぶん送る（行 1 つ分重ねて、読んでいた行を見失わない）。`direction` は上が -1、下が 1。
  func page(by direction: CGFloat) {
    let step = max(rowHeight, visibleRect.height - rowHeight) * direction
    let top = min(
      max(0, visibleRect.minY + step), max(0, bounds.height - visibleRect.height))
    scroll(NSPoint(x: 0, y: top))
  }
}
