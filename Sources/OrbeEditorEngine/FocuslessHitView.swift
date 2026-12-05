import AppKit

/// 押しても焦点を取らない所（→ `MetalTextView.takesNoFocus(at:)`）の押下を受ける、面の view の子。面の view と同じ大きさで
/// 重なるが、当たるのはその所の上だけ（ほかは面の view が受ける）。焦点を取らないので、そこを押しても窓は焦点を面の view へ
/// 移さない——検索バーや左の列で打っていた続きが本文に入らない。押下とドラッグは面の view の入口へそのまま渡し、ホイールと
/// 右クリックは応答の連鎖で面の view へ流れる。描かない（層の中身を持たない）。
final class FocuslessHitView: NSView {
  override var acceptsFirstResponder: Bool { false }
  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {}

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let face = superview as? MetalTextView, face.takesNoFocus(at: point) else { return nil }
    return self
  }

  override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
  override func mouseDragged(with event: NSEvent) { superview?.mouseDragged(with: event) }
  override func mouseUp(with event: NSEvent) { superview?.mouseUp(with: event) }
}

extension MetalTextView {
  /// 点（view の座標）の押下が焦点を取らないか——俯瞰の区画、面の並びの見出し・絵だけの区画（選べる文の上を除く）・境・
  /// つまみ、畳みの帯の上。
  func takesNoFocus(at point: CGPoint) -> Bool {
    if overview.area(at: point) != nil { return true }
    let surface: MetalTextSurface?
    if let stack = place?.stack {
      switch stack.hit(at: point) {
      case .header, .picture: return stack.text(at: point) == nil
      case .divider, .thumb: return true
      case .surface(let hit): surface = hit
      case .none: return false
      }
    } else {
      surface = place?.surface
    }
    guard let surface, case .foldBand = surface.target(at: surface.local(point)) else {
      return false
    }
    return true
  }
}
