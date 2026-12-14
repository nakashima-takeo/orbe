import AppKit

/// 見出しの絵に置く画像。外観に合わせた色は、テキスト面が描くときに今の外観の色へ解決する。テキスト面は同じ参照の画像を
/// 描いたものとして使い回すので、同じ見た目には同じ参照を渡す。
@MainActor
enum DiffHeaderGlyphs {
  /// テキストボタンのアイコンの 3 つの状態——通常・ホバー・無効。
  struct Set {
    let normal: NSImage
    let lit: NSImage
    let disabled: NSImage
  }

  static let back = glyphSet(EditorGlyphs.viewAsList)
  static let backOverview = glyphSet(EditorGlyphs.overview)
  static let openFile = glyphSet(EditorGlyphs.openFile)
  static let openExternal = glyphSet(EditorGlyphs.openExternal)
  /// PR の見出しの「未解決 N」の吹き出し（12×12・待ちの字の色）。
  static let unresolvedComment = EditorGlyphs.image(
    EditorGlyphs.comment, size: Theme.Layout.editorDiffHeaderUnresolvedGlyph,
    color: Theme.Color.editorWaiting)

  private static func glyphSet(_ glyph: EditorGlyphs.Glyph) -> Set {
    let size = Theme.Layout.editorTextButtonGlyph
    let ink = Theme.Color.textSecondary
    return Set(
      normal: EditorGlyphs.image(glyph, size: size, color: ink),
      lit: EditorGlyphs.image(glyph, size: size, color: Theme.Color.textPrimary),
      disabled: EditorGlyphs.image(
        glyph, size: size, color: EditorStyle.scaledAlpha(ink, Theme.Opacity.disabled)))
  }

  /// 確認済みのチェックのチェックマーク（10×10・accent の上の色）。
  static let checkSize: CGFloat = 10
  static let check = EditorGlyphs.image(
    EditorGlyphs.checkboxCheck, size: checkSize, color: Theme.Color.accentCheckStroke)

  /// 折りたたみのシェブロン（デザインの見本の `M4 5.5l3 3 3-3`。viewBox 14・線 1.4・線端と接合部は round・editor.muted）。開いていれば下向き、
  /// 畳んでいれば −90° 回して右向き。
  static let chevronOpen = chevron(collapsed: false)
  static let chevronCollapsed = chevron(collapsed: true)

  private static func chevron(collapsed: Bool) -> NSImage {
    let side = Theme.Layout.editorDiffHeaderChevron
    return NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
      let k = rect.width / 14
      let points: [(CGFloat, CGFloat)] =
        collapsed ? [(5.5, 4), (8.5, 7), (5.5, 10)] : [(4, 5.5), (7, 8.5), (10, 5.5)]
      let path = NSBezierPath()
      path.move(to: CGPoint(x: points[0].0 * k, y: points[0].1 * k))
      for point in points.dropFirst() { path.line(to: CGPoint(x: point.0 * k, y: point.1 * k)) }
      path.lineWidth = Theme.Layout.editorDiffHeaderChevronStroke * k
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      Theme.Color.editorMuted.setStroke()
      path.stroke()
      return true
    }
  }
}
