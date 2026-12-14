import CoreGraphics
import CoreText
import OrbeEditorCore

/// 面の区画の配置（VS Code の `EditorLayoutInfo`）——左から行番号の列（頭の列・番号の列・git の印の列・記号の列）｜本文の区画｜
/// ミニマップ｜縦スクロールバー、本文の区画の下端に横スクロールバーが重なる。ミニマップの幅は VS Code の式（Core の
/// `MinimapLayout.width`）に面の実の行番号の列の幅を入れて出す。ミニマップを出さない構成では、右列は縦スクロールバー
/// だけ。当たり・自動スクロールの境・見せるところまで・見えている範囲・IME の文字の矩形・切り取りは、どれもこの 1 つの
/// 配置を使う（描いた位置と当たりが食い違わない）。座標は面の座標の pt（面の描く矩形の左上が原点、y は下向き）。
struct SurfaceLayout: Equatable, Sendable {
  let size: CGSize
  /// 行番号の列の中の配置。
  let gutter: GutterColumns
  let minimapWidth: CGFloat
  let scrollbarWidth: CGFloat
  let horizontalScrollbarHeight: CGFloat

  /// `drawsOverview` は置き場が面に俯瞰を描かせるか（描かせなければ、縦スクロールバーの列を取らない。そのときミニマップを
  /// 出す構成の面は置き場に載らない）。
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

  /// 行番号の列の幅。
  var column: CGFloat { gutter.width }

  /// 右列（ミニマップ＋縦スクロールバー）の幅。
  var rightColumnWidth: CGFloat { minimapWidth + scrollbarWidth }

  /// 本文の区画（行番号の列の右からミニマップの左まで、上から下まで）。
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

  /// 横スクロールバー（本文の区画の下端に重なる。本文の見えている高さは削らない——VS Code と同じく最終行の先まで送れる
  /// ので、下端の行も送れば見える）。
  var horizontalScrollbar: CGRect {
    let text = self.text
    return CGRect(
      x: text.minX, y: max(0, size.height - horizontalScrollbarHeight), width: text.width,
      height: min(horizontalScrollbarHeight, size.height))
  }
}

extension SurfaceConfig {
  /// 俯瞰の寸法と時間（見え方の値のうち、色でないもの）。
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

  /// 大きさ `size`・行の数 `lineCount`・縦の並び `rows`（2 列の面の左の列の番号）・配置の構成 `arrangement` の面の区画の
  /// 配置。
  func layout(
    size: CGSize, lineCount: Int, rows: RowLayout, arrangement: SurfaceArrangement
  ) -> SurfaceLayout {
    SurfaceLayout(
      size: size, gutter: gutter(lineCount: lineCount, rows: rows, arrangement: arrangement),
      cell: cell, overview: overview, showsMinimap: arrangement.showsMinimap,
      drawsOverview: arrangement.placing.drawsOverview)
  }

  /// 行番号の列の配置。番号の列はどれも、最小の幅か、列の最大の番号が右の余白を残して収まる幅の広い方（最小の幅と余白は
  /// 構成が持てば構成の、無ければ見え方の値）。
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

/// 表示の構成のうち、配置と描き方に効くもの（行の型の色は `FramePalette.lineStyles`）。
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
  /// 置き場が渡す配置（表示の構成を置き直しても変わらない）。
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
  }
}

/// 置き場が面へ渡す配置——俯瞰を描くか、上端の帯の高さ（行はその下に潜る）、左右の面の区画（`.pair`）の面か。
struct PlacingArrangement: Equatable, Sendable {
  var drawsOverview = false
  var inset: CGFloat = 0
  var isPaired = false
}

/// 帯の、配置と描き方に効くもの（pt。色は `FramePalette.foldBand`、アイコンは材料の `foldBandIcons`）。書体は不変で、Core
/// Text はスレッドをまたいだ利用を保証する。
struct FoldBandArrangement: Equatable, @unchecked Sendable {
  var height: CGFloat
  var lineWidth: CGFloat
  var label: Label?

  /// 字の置き場——アイコンの左端と一辺の長さ、アイコンと字の間、書体、文言。
  struct Label: Equatable {
    var leading: CGFloat
    var imageSize: CGFloat
    var spacing: CGFloat
    var font: CTFont
    var text: FoldBandText

    /// 字の左端と基線（帯の左上から。基線は帯の縦の中央の、画素の整数の位置）。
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

/// 行の境の飾り帯（`RowBand`）の配置と描き方に効くもの（pt。色は `FramePalette.rowBands`、アイコンは
/// `FrameMaterial.rowBandIcons`）。書体は不変で、Core Text はスレッドをまたいだ利用を保証する。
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

    /// 字の基線の y（帯の上端から、帯の縦の中央の画素の整数の位置）。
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

/// 行の頭の印の、配置と描き方に効くもの（頭の列の幅・線の幅（pt）・引いている範囲に当てる行の上書きの番号）。色は
/// `FramePalette.leadingMark`。
struct LeadingMarkArrangement: Equatable, Sendable {
  var width: CGFloat
  var lineWidth: CGFloat
  var dragOverride: Int?
}

/// 操作ガターの、配置と描き方に効く寸法（pt。色は `FramePalette.actionGutter`、アイコンは `FrameMaterial.gutterButtonIcons`）。
struct ActionGutterArrangement: Equatable, Sendable {
  var width: CGFloat
  var buttonSize: CGSize
  var buttonGap: CGFloat
  var buttonRadius: CGFloat
  var iconSize: CGSize
  var fillCount: Int
  var buttonCount: Int

  init(_ gutter: ActionGutter) {
    width = max(0, gutter.width)
    buttonSize = gutter.buttonSize
    buttonGap = gutter.buttonGap
    buttonRadius = gutter.buttonRadius
    iconSize = gutter.iconSize
    fillCount = gutter.fills.count
    buttonCount = gutter.buttons.count
  }

  /// 左右余白（pt）。`leading`・`trailing` の 2 スロットを中央寄せする。
  var padX: CGFloat { (width - (buttonSize.width * 2 + buttonGap)) / 2 }

  /// 左スロットの横範囲（ガター左端からの pt）。
  var leadingX: Range<CGFloat> {
    let x = padX
    return x..<(x + buttonSize.width)
  }

  /// 右スロットの横範囲（ガター左端からの pt）。
  var trailingX: Range<CGFloat> {
    let x = padX + buttonSize.width + buttonGap
    return x..<(x + buttonSize.width)
  }

  /// 行 1 段目の上端からボタン上端までの縦オフセット（pt）。
  func buttonOffsetY(lineHeight: CGFloat) -> CGFloat {
    floor((lineHeight - buttonSize.height) / 2)
  }

  /// ガター内ローカル座標に対する当たりボタン（該当しなければ nil）。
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

/// 行番号の列の中の配置（pt）。左から 操作ガター｜頭の列｜番号の列（2 列ならもう一方の番号・文書の行の番号）｜git の印の列｜記号の列。
/// 操作ガターと頭の列は左端から、ほかの列の位置は列の右端からの距離で持つ（行番号の数字は右寄せ）。
struct GutterColumns: Equatable, Sendable {
  /// 操作ガターの幅（単一面で `actionGutter` を持つときだけ > 0。並列 `.pair` や未設定時は 0）。
  let action: CGFloat
  /// 頭の列の幅（持たなければ 0）。
  let lead: CGFloat
  /// 文書の行の番号の列と、もう一方の番号の列（1 列なら nil）の幅。
  let own: CGFloat
  let other: CGFloat?
  /// git の印の列（持たなければ 0）と記号の列の幅。
  let marks: CGFloat
  let sign: CGFloat
  /// 番号の右端と列の右端の間。
  let trailing: CGFloat

  /// 行番号の列の幅。
  var width: CGFloat { action + lead + (other ?? 0) + own + marks + sign }

  /// 番号の列の左端（`action + lead`）。
  var numbersStart: CGFloat { action + lead }

  /// 番号の列の右端（印の列の左端）の、列の右端からの距離。
  var numbersInset: CGFloat { marks + sign }

  /// 文書の行の番号・もう一方の番号の右端の、列の右端からの距離。
  var ownInset: CGFloat { sign + marks + trailing }
  var otherInset: CGFloat { sign + marks + own + trailing }
}
