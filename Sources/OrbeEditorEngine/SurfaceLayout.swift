import CoreGraphics
import CoreText
import OrbeEditorCore

struct SurfaceLayout: Equatable, Sendable {
  let size: CGSize
  let gutter: GutterColumns
  let minimapWidth: CGFloat
  let scrollbarWidth: CGFloat
  let horizontalScrollbarHeight: CGFloat

  init(
    size: CGSize, gutter: GutterColumns, cell: CGFloat, overview: SurfaceConfig.Overview,
    showsMinimap: Bool, drawsOverview: Bool
  ) {
    self.size = size
    self.gutter = gutter
    let column = gutter.width
    let scrollbar = drawsOverview ? min(overview.scrollbarWidth, max(0, size.width)) : 0
    scrollbarWidth = scrollbar
    if showsMinimap {
      let minimap = MinimapLayout.width(
        remaining: size.width - column, charWidth: cell, scrollbar: overview.scrollbarWidth,
        maxWidth: overview.minimapMaxWidth)
      minimapWidth = max(
        0, min(max(0, size.width), minimap + overview.scrollbarWidth) - scrollbar)
    } else {
      minimapWidth = 0
    }
    horizontalScrollbarHeight = overview.horizontalScrollbarHeight
  }

  var column: CGFloat { gutter.width }

  var rightColumnWidth: CGFloat { minimapWidth + scrollbarWidth }

  var text: CGRect {
    CGRect(
      x: column, y: 0, width: max(0, size.width - column - rightColumnWidth), height: size.height)
  }

  var minimap: CGRect {
    CGRect(
      x: size.width - rightColumnWidth, y: 0, width: minimapWidth, height: size.height)
  }

  var verticalScrollbar: CGRect {
    CGRect(x: size.width - scrollbarWidth, y: 0, width: scrollbarWidth, height: size.height)
  }

  var horizontalScrollbar: CGRect {
    let text = self.text
    return CGRect(
      x: text.minX, y: max(0, size.height - horizontalScrollbarHeight), width: text.width,
      height: min(horizontalScrollbarHeight, size.height))
  }
}

extension SurfaceConfig {
  struct Overview: Sendable {
    var scrollbarWidth: CGFloat
    var horizontalScrollbarHeight: CGFloat
    var minimapMaxWidth: CGFloat
    var fadeIn: Double
    var fadeOut: Double
    var hideDelay: Double

    init(_ style: TextSurfaceStyle.Overview) {
      scrollbarWidth = style.scrollbar.width
      horizontalScrollbarHeight = style.scrollbar.horizontalHeight
      minimapMaxWidth = style.minimap.maxWidth
      fadeIn = style.fadeIn
      fadeOut = style.fadeOut
      hideDelay = style.hideDelay
    }
  }

  func layout(
    size: CGSize, lineCount: Int, rows: RowLayout, arrangement: SurfaceArrangement
  ) -> SurfaceLayout {
    SurfaceLayout(
      size: size, gutter: gutter(lineCount: lineCount, rows: rows, arrangement: arrangement),
      cell: cell, overview: overview, showsMinimap: arrangement.showsMinimap,
      drawsOverview: arrangement.placing.drawsOverview)
  }

  func gutter(lineCount: Int, rows: RowLayout, arrangement: SurfaceArrangement) -> GutterColumns {
    let minimum = arrangement.numberWidth ?? gutterWidth
    let trailing = arrangement.numberTrailing ?? gutterTrailingInset
    let width = { (number: Int) in
      max(minimum, ceil(self.numberWidth(max(1, number))) + trailing)
    }
    let action = arrangement.placing.isPaired ? 0 : (arrangement.actionGutter?.width ?? 0)
    return GutterColumns(
      action: action,
      lead: arrangement.leadingMark?.width ?? 0, own: width(lineCount),
      other: arrangement.numberColumns == 2
        ? width(rows.otherNumberMax(lineCount: lineCount)) : nil,
      marks: arrangement.showsMarks ? marks.gutterWidth : 0, sign: arrangement.signWidth,
      trailing: trailing)
  }
}

struct SurfaceArrangement: Equatable, Sendable {
  var showsMinimap = true
  var numberColumns = 1
  var numbersOwnLines = true
  var numberWidth: CGFloat?
  var numberTrailing: CGFloat?
  var signWidth: CGFloat = 0
  var showsMarks = true
  var leadingMark: LeadingMarkArrangement?
  var foldBand: FoldBandArrangement?
  var rowBands: [RowBandArrangement] = []
  var actionGutter: ActionGutterArrangement?
  var numberSelectDragOverride: Int?
  var linkSchemes: LinkDetector.Schemes = .all
  var placing = PlacingArrangement()

  init() {}

  init(_ presentation: SurfacePresentation) {
    showsMinimap = presentation.showsMinimap
    numberColumns = presentation.numberColumns
    numbersOwnLines = presentation.numbersOwnLines
    numberWidth = presentation.numberWidth
    numberTrailing = presentation.numberTrailing
    signWidth = presentation.signWidth
    showsMarks = presentation.showsMarks
    leadingMark = presentation.leadingMark.map {
      LeadingMarkArrangement(
        width: $0.width, lineWidth: $0.lineWidth, dragOverride: $0.dragOverride)
    }
    foldBand = presentation.foldBand.map(FoldBandArrangement.init)
    rowBands = presentation.rowBands.map(RowBandArrangement.init)
    actionGutter = presentation.actionGutter.map(ActionGutterArrangement.init)
    numberSelectDragOverride = presentation.numberSelectDragOverride
    linkSchemes = presentation.linkSchemes
  }
}

struct PlacingArrangement: Equatable, Sendable {
  var drawsOverview = false
  var inset: CGFloat = 0
  var isPaired = false
}

struct FoldBandArrangement: Equatable, @unchecked Sendable {
  var height: CGFloat
  var lineWidth: CGFloat
  var label: Label?

  struct Label: Equatable {
    var leading: CGFloat
    var imageSize: CGFloat
    var spacing: CGFloat
    var font: CTFont
    var text: FoldBandText

    func origin(height: CGFloat) -> CGPoint {
      CGPoint(
        x: leading + imageSize + spacing,
        y: ((height + CTFontGetAscent(font) - CTFontGetDescent(font)) / 2).rounded())
    }
  }

  init(_ band: FoldBand) {
    height = band.height
    lineWidth = band.lineWidth
    label = band.label.map {
      Label(
        leading: $0.leading, imageSize: $0.imageSize, spacing: $0.spacing, font: $0.font as CTFont,
        text: $0.text)
    }
  }
}

struct RowBandArrangement: Equatable, @unchecked Sendable {
  var height: CGFloat
  var topLine: TopLine?
  var leadingBarWidth: CGFloat?
  var leading: Leading?
  var trailing: Trailing?

  struct TopLine: Equatable, Sendable {
    var width: CGFloat
    var dash: RowBand.Dash?
  }

  struct Label: Equatable {
    var text: String
    var font: CTFont

    func baseline(height: CGFloat) -> CGFloat {
      ((height + CTFontGetAscent(font) - CTFontGetDescent(font)) / 2).rounded()
    }
  }

  struct Icon: Equatable, Sendable {
    var size: CGFloat
    var spacing: CGFloat
  }

  struct Subtitle: Equatable {
    var label: Label
    var spacing: CGFloat
  }

  struct Leading: Equatable {
    var inset: CGFloat
    var icon: Icon?
    var title: Label
    var subtitle: Subtitle?
  }

  struct Trailing: Equatable {
    var inset: CGFloat
    var label: Label
  }

  init(_ band: RowBand) {
    height = max(0, band.height)
    topLine = band.topLine.map { TopLine(width: $0.width, dash: $0.dash) }
    leadingBarWidth = band.leadingBar?.width
    leading = band.leading.map { lead in
      Leading(
        inset: lead.inset,
        icon: lead.icon.map { Icon(size: $0.size, spacing: $0.spacing) },
        title: Label(text: lead.title.text, font: lead.title.font as CTFont),
        subtitle: lead.subtitle.map {
          Subtitle(
            label: Label(text: $0.label.text, font: $0.label.font as CTFont), spacing: $0.spacing)
        })
    }
    trailing = band.trailing.map { trail in
      Trailing(
        inset: trail.inset, label: Label(text: trail.label.text, font: trail.label.font as CTFont))
    }
  }
}

struct LeadingMarkArrangement: Equatable, Sendable {
  var width: CGFloat
  var lineWidth: CGFloat
  var dragOverride: Int?
}

struct ActionGutterArrangement: Equatable, Sendable {
  var width: CGFloat
  var buttonSize: CGSize
  var buttonGap: CGFloat
  var buttonRadius: CGFloat

  init(_ gutter: ActionGutter) {
    width = max(0, gutter.width)
    buttonSize = gutter.buttonSize
    buttonGap = gutter.buttonGap
    buttonRadius = gutter.buttonRadius
  }

  var padX: CGFloat { (width - (buttonSize.width * 2 + buttonGap)) / 2 }

  var leadingX: Range<CGFloat> {
    let x = padX
    return x..<(x + buttonSize.width)
  }

  var trailingX: Range<CGFloat> {
    let x = padX + buttonSize.width + buttonGap
    return x..<(x + buttonSize.width)
  }

  func buttonOffsetY(lineHeight: CGFloat) -> CGFloat {
    floor((lineHeight - buttonSize.height) / 2)
  }

  func hitButton(
    in buttons: GutterButtons, localX: CGFloat, offsetFromRowTop: CGFloat, lineHeight: CGFloat
  ) -> GutterButton? {
    let topY = buttonOffsetY(lineHeight: lineHeight)
    guard offsetFromRowTop >= topY, offsetFromRowTop < topY + buttonSize.height else { return nil }
    if let leading = buttons.leading, leadingX.contains(localX) { return leading }
    if let trailing = buttons.trailing, trailingX.contains(localX) { return trailing }
    return nil
  }
}

struct GutterColumns: Equatable, Sendable {
  let action: CGFloat
  let lead: CGFloat
  let own: CGFloat
  let other: CGFloat?
  let marks: CGFloat
  let sign: CGFloat
  let trailing: CGFloat

  var width: CGFloat { action + lead + (other ?? 0) + own + marks + sign }

  var numbersStart: CGFloat { action + lead }

  var numbersInset: CGFloat { marks + sign }

  var ownInset: CGFloat { sign + marks + trailing }
  var otherInset: CGFloat { sign + marks + own + trailing }
}
