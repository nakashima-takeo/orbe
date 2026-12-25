import AppKit

@MainActor
enum DiffHeaderGlyphs {
  struct Set {
    let normal: NSImage
    let lit: NSImage
    let disabled: NSImage
  }

  static let back = glyphSet(EditorGlyphs.viewAsList)
  static let backOverview = glyphSet(EditorGlyphs.overview)
  static let openExternal = glyphSet(EditorGlyphs.openExternal)
  static let unresolvedComment = EditorGlyphs.image(
    EditorGlyphs.comment, size: Theme.Layout.editorDiffHeaderUnresolvedGlyph,
    color: Theme.Color.editorWaiting)

  static let headerStagePlus = iconImage(EditorGlyphs.stagePlus, color: Theme.Color.textPrimary)
  static let headerStagePlusLit = iconImage(EditorGlyphs.stagePlus, color: Theme.Color.accentBright)
  static let headerStageMinus = iconSet(EditorGlyphs.stageMinus)
  static let headerStagedCheck = iconImage(EditorGlyphs.stageCheck, color: Theme.Color.onAccent)
  static let headerStagedMinusLit = iconImage(
    EditorGlyphs.stageMinus, color: Theme.Color.accentBright)
  static let headerDiscard = iconImage(
    EditorGlyphs.stageDiscard, color: Theme.Color.editorDiffHeaderDiscardIcon)
  static let headerDiscardLit = iconImage(EditorGlyphs.stageDiscard, color: Theme.Color.danger)
  static let headerOpenExternal = iconSet(EditorGlyphs.stageOpenExternal)

  private static var progressRings: [Int: NSImage] = [:]

  static func progressRingBucket(for progress: DiffStageProgress) -> Int? {
    guard progress.total > 0, progress.staged > 0, progress.staged < progress.total else {
      return nil
    }
    return max(1, min(59, Int((Double(progress.staged) / Double(progress.total) * 60).rounded())))
  }

  static func progressRing(for progress: DiffStageProgress) -> NSImage? {
    guard let bucket = progressRingBucket(for: progress) else { return nil }
    if let cached = progressRings[bucket] { return cached }
    let image = makeProgressRing(fraction: Double(bucket) / 60)
    progressRings[bucket] = image
    return image
  }

  private static func makeProgressRing(fraction: Double) -> NSImage {
    let side = Theme.Layout.editorDiffHeaderProgressSize
    let radius = Theme.Layout.editorDiffHeaderProgressRadius
    let trackStroke = Theme.Layout.editorDiffHeaderProgressTrackStroke
    let fillStroke = Theme.Layout.editorDiffHeaderProgressFillStroke
    return NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
      let center = CGPoint(x: rect.midX, y: rect.midY)
      let track = NSBezierPath()
      track.appendArc(
        withCenter: center, radius: radius, startAngle: 0, endAngle: 360, clockwise: false)
      track.lineWidth = trackStroke
      Theme.Color.editorDiffHeaderProgressTrack.setStroke()
      track.stroke()
      let arc = NSBezierPath()
      arc.appendArc(
        withCenter: center, radius: radius, startAngle: -90,
        endAngle: -90 + CGFloat(360 * fraction), clockwise: false)
      arc.lineWidth = fillStroke
      arc.lineCapStyle = .round
      Theme.Color.accentPrimary.setStroke()
      arc.stroke()
      return true
    }
  }

  private static func iconImage(_ glyph: EditorGlyphs.Glyph, color: NSColor) -> NSImage {
    EditorGlyphs.image(glyph, size: Theme.Layout.editorDiffHeaderIconGlyph, color: color)
  }

  private static func iconSet(_ glyph: EditorGlyphs.Glyph) -> Set {
    let ink = Theme.Color.textSecondary
    return Set(
      normal: iconImage(glyph, color: ink),
      lit: iconImage(glyph, color: Theme.Color.textPrimary),
      disabled: iconImage(glyph, color: EditorStyle.scaledAlpha(ink, Theme.Opacity.disabled)))
  }

  private static func glyphSet(_ glyph: EditorGlyphs.Glyph) -> Set {
    let size = Theme.Layout.editorTextButtonGlyph
    let ink = Theme.Color.textSecondary
    return Set(
      normal: EditorGlyphs.image(glyph, size: size, color: ink),
      lit: EditorGlyphs.image(glyph, size: size, color: Theme.Color.textPrimary),
      disabled: EditorGlyphs.image(
        glyph, size: size, color: EditorStyle.scaledAlpha(ink, Theme.Opacity.disabled)))
  }

  static let checkSize: CGFloat = 10
  static let check = EditorGlyphs.image(
    EditorGlyphs.checkboxCheck, size: checkSize, color: Theme.Color.accentCheckStroke)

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
