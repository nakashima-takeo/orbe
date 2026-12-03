import AppKit
import OrbeEditorCore

/// 畳みの帯の見え方——「未変更の N 行を表示」。帯は面の幅いっぱいで、帯の全体が 1 つの押せる場所。並列では左右の面の
/// 同じ添字の畳みに 1 本ずつ出て、字とアイコンは左の面の帯（`labeled`）だけに出す。ホバーは左右で 1 つ（面が持つ）。
/// 見え方は言語ごとに 1 度だけ作る（面は、文言を作る関数の同一性で、同じ表示の構成を載せ直されたと見分ける）。
@MainActor
enum DiffFoldBand {
  /// 字とアイコンを出す帯（インラインの面・並列の左の面）。
  static func labeled(_ language: Language) -> FoldBand { labeledBands[language] ?? plain }

  /// 地と線だけの帯（並列の右の面）。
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

/// 帯のアイコン——上下へ開く 2 つの山形（デザインの見本の `expand` アイコン。viewBox 16×16 の座標に、描く大きさの比を
/// 掛ける）。画像はホバーの有無で 2 枚を持ち、外観（ライトとダーク）に合わせた色は面が描くときに解く。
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
