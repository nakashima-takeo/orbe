import AppKit

/// 部品を押した行を同じ高さに留める錨と、押し続けの守り。
extension RowListView {
  // MARK: - 錨

  /// 留める行の上端を、押した行の窓の中の高さへ送る。上へは原点が 0 に着くまで（列の上に空きを作らない）、下へ送りきれ
  /// なければ一時の空きを足して収める。留める行が組に無ければ、今の原点を保つ（手の下で列を跳ばさない）。合わせた後は、
  /// ポインタの下の行を今の位置で付け直す（動かさなくても、新しい行の部品が光る）。
  func holdAnchor() {
    guard let anchor, window != nil else { return }
    let visible = visibleRect
    var top = visible.minY
    if let target = anchoredRow(anchor.rows) {
      // 窓の高さが今の文書のどこに当たるか、から、見えている範囲の上端から錨までの距離を出す（送っても変わらない）。
      let offset = convert(NSPoint(x: 0, y: anchor.windowY), from: nil).y - visible.minY
      top = max(0, rect(ofRow: target).minY - offset)
    }
    bottomSpace = max(0, top + visible.height - contentHeight)
    resizeDocument()
    if visible.minY != top { scroll(NSPoint(x: 0, y: top)) }
    layoutRows()
    updatePointer()
  }

  /// 錨を外す。一時の空きを取り、原点を範囲に収める。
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

  /// 錨の留める行（押した行が組に在ればその行、無ければ後継の行。どちらも無ければ nil）。
  private func anchoredRow(_ rows: RowListAnchor<Source.Selection>) -> Int? {
    let row =
      source.row(of: rows.pressed, in: drawn)
      ?? rows.successor.flatMap { source.row(of: $0, in: drawn) }
    return row.flatMap { $0 < rowCount ? $0 : nil }
  }

  // MARK: - 部品の押下と、押し続けの守り

  /// 行 `row`（枠 `slot`）の部品 `control` を押した。源が錨を返せば、行を留めて守りを張る。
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

  /// 守りの問い——窓の押下 `event` が、留めている行の番号 `control` の部品に当たるか。列の外の view・見出し・別の行・行の
  /// 地に当たる押下と、錨が外れて留める行が無いときの押下は当たらない。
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
