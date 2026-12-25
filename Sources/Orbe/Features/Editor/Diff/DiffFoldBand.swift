import AppKit
import OrbeEditorCore

@MainActor
enum DiffFoldBand {
  static func labeled(_ language: Language) -> FoldBand { labeledBands[language] ?? plain }

  static let plain = band(label: nil)

  private static let labeledBands = Dictionary(
    uniqueKeysWithValues: Language.allCases.map { language in
      (
        language,
        band(
          label: FoldBandLabel(
            leading: Theme.Layout.editorDiffFoldLeading,
            imageSize: Theme.Layout.editorDiffFoldGlyph,
            image: DiffFoldGlyph.normal, hoverImage: DiffFoldGlyph.hovered,
            spacing: Theme.Layout.editorDiffFoldLabelInset, font: Theme.Typography.editorDiffFold,
            color: Theme.Color.textSecondary, hoverColor: Theme.Color.textPrimary,
            text: FoldBandText { count in
              L10n.format(count == 1 ? .editorDiffFoldOne : .editorDiffFoldOther, language, count)
            }))
      )
    })

  private static func band(label: FoldBandLabel?) -> FoldBand {
    FoldBand(
      height: Theme.Layout.editorDiffFold, background: Theme.Color.editorDiffFoldGround,
      hoverBackground: Theme.Color.editorDiffFoldHover, lineColor: Theme.Color.editorDiffFoldLine,
      lineWidth: Theme.Stroke.hairline, label: label)
  }
}

@MainActor
private enum DiffFoldGlyph {
  static let normal = image(Theme.Color.editorMuted)
  static let hovered = image(Theme.Color.textPrimary)

  private static func image(_ color: NSColor) -> NSImage {
    let side = Theme.Layout.editorDiffFoldGlyph
    return NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
      let scale = rect.width / 16
      let path = NSBezierPath()
      for (from, tip, to) in [((5, 6), (8, 3), (11, 6)), ((5, 10), (8, 13), (11, 10))] {
        path.move(to: CGPoint(x: CGFloat(from.0) * scale, y: CGFloat(from.1) * scale))
        path.line(to: CGPoint(x: CGFloat(tip.0) * scale, y: CGFloat(tip.1) * scale))
        path.line(to: CGPoint(x: CGFloat(to.0) * scale, y: CGFloat(to.1) * scale))
      }
      path.lineWidth = Theme.Layout.editorDiffFoldGlyphStroke * scale
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      color.setStroke()
      path.stroke()
      return true
    }
  }
}
