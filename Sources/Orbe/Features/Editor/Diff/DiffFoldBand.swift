import AppKit
import OrbeEditorCore

/// 畳み 1 つの帯——「未変更の N 行を表示」。面の幅いっぱいの絵の差し込みで、畳みの始まりの境に置き、帯の全体が 1 つの
/// 押せる場所。並列では左右の面に 1 枚ずつ置き、字とアイコンは左の面の帯（`labeled`）だけに出す。ホバーは左右で 1 つで、
/// どちらの面の帯に入っても両方を描き直す。diff は同じ畳み（古い側の区間が同じ）の間、この実体を使い回す——縦の並びを
/// 置き直すたびに実体を替えると、ホバーが切れ、絵を作り直すことになる。
@MainActor
final class DiffFoldBand {
  /// 畳んだ行の数。
  let count: Int
  /// 字とアイコンを出す帯（インラインの面・並列の左の面）と、地と線だけの帯（並列の右の面）。
  private(set) lazy var labeled = Face(band: self, showsLabel: true)
  private(set) lazy var plain = Face(band: self, showsLabel: false)
  /// 押された。
  var onPress: () -> Void = {}
  private let language: () -> Language
  fileprivate private(set) var hovered = false

  init(count: Int, language: @escaping () -> Language) {
    self.count = count
    self.language = language
  }

  /// 帯を置いた面（並びを置くたびに diff が置き直す。置いていない帯は nil）。
  func place(labeled labeledSurface: (any TextSurface)?, plain plainSurface: (any TextSurface)?) {
    labeled.surface = labeledSurface
    plain.surface = plainSurface
  }

  fileprivate func setHovered(_ hovered: Bool) {
    guard hovered != self.hovered else { return }
    self.hovered = hovered
    labeled.redraw()
    plain.redraw()
  }

  fileprivate var label: String {
    L10n.format(count == 1 ? .editorDiffFoldOne : .editorDiffFoldOther, language(), count)
  }

  /// 帯 1 枚——1 つの面に置く絵の差し込み。
  @MainActor
  final class Face: SurfaceZone {
    private unowned let band: DiffFoldBand
    let showsLabel: Bool
    fileprivate weak var surface: (any TextSurface)?

    fileprivate init(band: DiffFoldBand, showsLabel: Bool) {
      self.band = band
      self.showsLabel = showsLabel
    }

    var extent: ZoneExtent { .surface }

    fileprivate func redraw() { surface?.redrawZone(self) }

    func picture(width: CGFloat) -> ZonePicture {
      let height = Theme.Layout.editorDiffFold
      let line = Theme.Stroke.hairline
      let frame = CGRect(x: 0, y: 0, width: width, height: height)
      var elements: [ZoneElement] = [
        .box(
          ZoneBox(
            frame: frame,
            fill: band.hovered ? Theme.Color.editorDiffFoldHover : Theme.Color.editorDiffFoldGround)
        ),
        .box(
          ZoneBox(
            frame: CGRect(x: 0, y: 0, width: width, height: line),
            fill: Theme.Color.editorDiffFoldLine)),
        .box(
          ZoneBox(
            frame: CGRect(x: 0, y: height - line, width: width, height: line),
            fill: Theme.Color.editorDiffFoldLine)),
        .button(ZoneButton(id: Self.button, frame: frame)),
      ]
      if showsLabel {
        let glyph = Theme.Layout.editorDiffFoldGlyph
        let left = Theme.Layout.editorDiffFoldLeading
        elements.append(
          .image(
            ZoneImage(
              frame: CGRect(x: left, y: (height - glyph) / 2, width: glyph, height: glyph),
              image: band.hovered ? DiffFoldGlyph.hovered : DiffFoldGlyph.normal)))
        let font = Theme.Typography.editorDiffFold
        let baseline = ((height + font.ascender + font.descender) / 2).rounded()
        elements.append(
          .text(
            ZoneTextLine(
              origin: CGPoint(x: left + glyph + Theme.Layout.editorDiffFoldLabelInset, y: baseline),
              runs: [
                ZoneTextRun(
                  band.label, font: font,
                  color: band.hovered ? Theme.Color.textPrimary : Theme.Color.textSecondary)
              ])))
      }
      return ZonePicture(height: height, layers: [(.zero, ZoneLayer(elements: elements))])
    }

    func zone(_ event: ZoneEvent) {
      switch event {
      case .entered: band.setHovered(true)
      case .exited: band.setHovered(false)
      case .pressed: band.onPress()
      }
    }

    private static let button = "fold"
  }
}

/// 帯のアイコン——上下へ開く 2 つの山形（デザインの見本の `expand` アイコン。viewBox 16×16 の座標を描く大きさへ掛ける）。
/// 色はホバーの有無で 2 枚を持ち、外観（ライトとダーク）に合わせた色は面が描くときに解く。
@MainActor
private enum DiffFoldGlyph {
  static let normal = image(Theme.Color.textMuted)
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
