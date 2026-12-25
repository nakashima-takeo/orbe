import AppKit

/// 押しても焦点を取らない所（→ `MetalTextView.takesNoFocus(at:)`）の押下を受ける、並びの view の子。並びの view と同じ
/// 大きさで重なるが、当たるのはその所の上だけ（ほかは並びの view が受ける）。焦点を取らないので、そこを押しても窓は焦点を
/// 並びの view へ移さない——検索バーや左の列で打っていた続きが本文に入らない。押下とドラッグは並びの view の入口へそのまま
/// 渡し、ホイールは応答の連鎖で並びの view へ流れる。メニューは並びの view に問う（AppKit は、右クリックなら親にも
/// 問うが、⌃クリックなら当たった view にしか問わない）。開く直前の知らせは、メニューを返した view にしか届かないので、並びの
/// view へ渡す。描かない（層の中身を持たない）。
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
  /// 点（view の座標）の押下が焦点を取らないか——俯瞰の区画、面の並びの見出し・絵だけの区画（選べる文の上を除く）・
  /// 境・並列中央の畳み帯/操作ガター/飾り帯・つまみ、畳みの帯・飾り帯・単一面操作ガター・変更行の番号列の上。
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
