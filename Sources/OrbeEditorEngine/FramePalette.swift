import AppKit
import OrbeEditorCore

/// 色 1 つ（面の色空間の値、α は乗算していない）。
struct FrameColor: Equatable, Sendable {
  var packed: UInt32

  /// 透明。
  static let clear = FrameColor(packed: 0)

  init(packed: UInt32) {
    self.packed = packed
  }

  /// `color` を外観 `appearance` で面の色空間 `space` に解く。
  @MainActor
  init(_ color: NSColor, appearance: NSAppearance, space: CGColorSpace) {
    self.init(components: Self.components(color, appearance: appearance, space: space))
  }

  fileprivate init(components: [Float]) {
    packed = components.enumerated().reduce(UInt32(0)) {
      $0 | UInt32(($1.element * 255).rounded()) << (8 * UInt32($1.offset))
    }
  }

  /// `color` を外観 `appearance` で面の色空間 `space` に解いた成分（RGBA、0…1）。
  @MainActor
  fileprivate static func components(
    _ color: NSColor, appearance: NSAppearance, space: CGColorSpace
  ) -> [Float] {
    var resolved = color
    appearance.performAsCurrentDrawingAppearance {
      resolved = NSColorSpace(cgColorSpace: space).flatMap { color.usingColorSpace($0) } ?? color
    }
    return [
      resolved.redComponent, resolved.greenComponent, resolved.blueComponent,
      resolved.alphaComponent,
    ].map { Float(min(max($0, 0), 1)) }
  }
}

/// 字のインクの色——色と、それで描く字の太らせの段（Core Graphics の font smoothing 相当。字の色の明るさ・色空間・
/// 倍率で決まる）。
struct InkColor: Equatable, Sendable {
  var color: FrameColor
  var dilation: Int

  /// `color` を外観 `appearance` で面の色空間 `space` に解き、倍率 `scale` で描く字の太らせの段を決める。
  @MainActor
  init(_ color: NSColor, appearance: NSAppearance, space: CGColorSpace, scale: CGFloat) {
    let components = FrameColor.components(color, appearance: appearance, space: space)
    self.color = FrameColor(components: components)
    dilation = DilationProbe.level(
      red: components[0], green: components[1], blue: components[2], space: space, scale: scale)
  }
}

/// 面の外観で解いた色の組。外観か倍率が変われば main が解き直して置く。
struct FramePalette: Equatable, Sendable {
  var text: InkColor
  /// 役割の字の色（`SyntaxRole` の番号で引く。色の無い役割は本文の色）。
  var roles: [InkColor]
  var gutterText: InkColor
  var added: FrameColor
  var modified: FrameColor
  var removed: FrameColor
  var caret: FrameColor
  var selection: FrameColor
  var inactiveSelection: FrameColor
  /// 変換中の文字の見た目（OS の文字入力の見た目で、見え方の契約には出さない）——IME が選んでいない文節の下線と、属性の
  /// 無い未確定の文字の地（NSTextView の既定の `markedTextAttributes`）。IME が選んでいる文節の下線は本文の色。
  var markedUnderline: FrameColor
  var markedBackground: FrameColor
  var whitespace: FrameColor
  var findMatch: FrameColor
  var currentFindMatch: FrameColor
  var currentFindLine: FrameColor
  var selectionOccurrence: FrameColor
  var selectionOccurrenceInactive: FrameColor
  var wordOccurrence: FrameColor
  var overview: OverviewPalette
  /// 行の型と行の上書き（表示の構成の `lineStyles`・`lineOverrides` の番号で引く）。
  var lineStyles: [LineInk]
  var lineOverrides: [OverrideInk]
  /// 字の範囲の見え方（表示の構成の `characterStyles` の番号で引く）。
  var characterStyles: [CharacterInk]
  /// 行の頭の印の線の色（構成が印を持たなければ nil）。
  var leadingMark: FrameColor?
  /// 面が行を揃えるために作る空きの地（構成が当てる行の型の地。無ければ nil）。
  var gap: LineFill?
  /// 帯の色（構成が帯を持たなければ nil）。
  var foldBand: FoldBandInk?
  /// 行の境の飾り帯の色（構成の `rowBands` の番号で引く）。
  var rowBands: [RowBandInk]
  /// 操作ガターの色（構成が操作ガターを持たなければ nil）。
  var actionGutter: ActionGutterInk?
  /// 変更行の番号列ホバー背景色（無ければ nil）。
  var numberSelectHover: FrameColor?

  /// 役割 `role` の字の色（役割が無ければ本文の色）。`style` は字の範囲の中なら、その見え方の番号。
  func ink(_ role: SyntaxRole?, characters style: Int? = nil) -> InkColor {
    guard let role else { return text }
    return (style.map { characterStyles[$0].roles } ?? roles)[role.rawValue]
  }

  /// 行の型 `style` の色（型が無いか、構成の型の外を指していれば nil）。
  func lineStyle(_ style: Int?) -> LineInk? {
    guard let style, lineStyles.indices.contains(style) else { return nil }
    return lineStyles[style]
  }

  /// 行の上書き `override` の色（上書きが無いか、構成の上書きの外を指していれば nil）。
  func lineOverride(_ override: Int?) -> OverrideInk? {
    guard let override, lineOverrides.indices.contains(override) else { return nil }
    return lineOverrides[override]
  }

  /// NSTextView の既定の未確定の地（外観で解く動的な色）。
  @MainActor private static let markedBackgroundColor =
    NSTextView().markedTextAttributes?[.backgroundColor] as? NSColor ?? .systemYellow

  @MainActor
  init(
    style: TextSurfaceStyle, presentation: SurfacePresentation, appearance: NSAppearance,
    space: CGColorSpace, scale: CGFloat
  ) {
    let resolve = { FrameColor($0, appearance: appearance, space: space) }
    let ink = { InkColor($0, appearance: appearance, space: space, scale: scale) }
    text = ink(style.textColor)
    caret = resolve(style.caretColor)
    selection = resolve(style.selectionColor)
    inactiveSelection = resolve(style.inactiveSelectionColor)
    let text = text
    roles = SyntaxRole.allCases.map { style.roleColors[$0].map(ink) ?? text }
    gutterText = ink(style.gutterTextColor)
    added = resolve(style.marks.added)
    modified = resolve(style.marks.modified)
    removed = resolve(style.marks.removed)
    markedUnderline = resolve(.tertiaryLabelColor)
    markedBackground = resolve(Self.markedBackgroundColor)
    whitespace = resolve(style.decorations.whitespaceColor)
    findMatch = resolve(style.highlights.findMatch)
    currentFindMatch = resolve(style.highlights.currentFindMatch)
    currentFindLine = resolve(style.highlights.currentFindLine)
    selectionOccurrence = resolve(style.highlights.selectionOccurrence)
    selectionOccurrenceInactive = resolve(style.highlights.selectionOccurrenceInactive)
    wordOccurrence = resolve(style.highlights.wordOccurrence)
    overview = OverviewPalette(style.overview, appearance: appearance, space: space)
    lineStyles = Self.resolveLineStyles(
      presentation.lineStyles, gutterText: gutterText, resolve: resolve, ink: ink, scale: scale)
    lineOverrides = presentation.lineOverrides.map { line in
      OverrideInk(
        background: line.background.map(resolve), overlay: line.overlay.map(resolve),
        numberBackground: line.numberBackground.map(resolve),
        numberColor: line.numberColor.map(ink), mark: line.markColor.map(resolve))
    }
    let roles = roles
    characterStyles = presentation.characterStyles.map { characters in
      CharacterInk(
        background: resolve(characters.background),
        roles: SyntaxRole.allCases.map {
          characters.roleColors[$0].map(ink) ?? roles[$0.rawValue]
        },
        strikethrough: characters.strikethrough.map(resolve))
    }
    leadingMark = presentation.leadingMark.map { resolve($0.lineColor) }
    foldBand = presentation.foldBand.map { band in
      FoldBandInk(
        background: resolve(band.background), hoverBackground: resolve(band.hoverBackground),
        line: resolve(band.lineColor), text: band.label.map { ink($0.color) },
        hoverText: band.label.map { ink($0.hoverColor) })
    }
    rowBands = Self.resolveRowBands(presentation.rowBands, resolve: resolve, ink: ink)
    actionGutter = presentation.actionGutter.map {
      Self.resolveActionGutter($0, resolve: resolve)
    }
    numberSelectHover = presentation.numberSelectHover.map(resolve)
    gap = lineStyle(presentation.gapStyle)?.background
  }

  private static func resolveLineStyles(
    _ styles: [LineStyle], gutterText: InkColor, resolve: (NSColor) -> FrameColor,
    ink: (NSColor) -> InkColor, scale: CGFloat
  ) -> [LineInk] {
    styles.map { line in
      LineInk(
        background: line.background.map { background in
          switch background {
          case .color(let color): .color(resolve(color))
          case .hatch(let color, let width, let spacing):
            LineFill.hatch(resolve(color), width: width, spacing: spacing, scale: scale)
          }
        },
        underlay: line.underlay.map(resolve),
        leadingBar: line.leadingBar.map {
          LeadingBarInk(width: $0.width, color: resolve($0.color))
        },
        sign: line.sign, signInk: line.signColor.map(ink) ?? gutterText)
    }
  }

  private static func resolveRowBands(
    _ bands: [RowBand], resolve: (NSColor) -> FrameColor, ink: (NSColor) -> InkColor
  ) -> [RowBandInk] {
    bands.map { band in
      RowBandInk(
        background: resolve(band.background), topLine: band.topLine.map { resolve($0.color) },
        leadingBar: band.leadingBar.map { resolve($0.color) },
        title: band.leading.map { ink($0.title.color) },
        subtitle: band.leading?.subtitle.map { ink($0.label.color) },
        trailing: band.trailing.map { ink($0.label.color) })
    }
  }

  private static func resolveActionGutter(
    _ gutter: ActionGutter, resolve: (NSColor) -> FrameColor
  ) -> ActionGutterInk {
    ActionGutterInk(
      line: resolve(gutter.lineColor),
      fills: gutter.fills.map {
        ActionGutterInk.Fill(background: resolve($0.background), line: resolve($0.lineColor))
      },
      buttons: gutter.buttons.map {
        ActionGutterInk.Button(
          background: $0.background.map(resolve), border: $0.border.map(resolve),
          hoverBackground: $0.hoverBackground.map(resolve),
          hoverBorder: $0.hoverBorder.map(resolve))
      })
  }
}

/// 字の範囲の見え方を外観で解いた色——範囲の地と、範囲の中の役割の字の色（`SyntaxRole` の番号で引く）と、取り消し線。
struct CharacterInk: Equatable, Sendable {
  var background: FrameColor
  var roles: [InkColor]
  var strikethrough: FrameColor?
}

/// 行の境の飾り帯を外観で解いた色。
struct RowBandInk: Equatable, Sendable {
  var background: FrameColor
  var topLine: FrameColor?
  var leadingBar: FrameColor?
  var title: InkColor?
  var subtitle: InkColor?
  var trailing: InkColor?
}

/// 帯の色を外観で解いたもの——地・ポインタが乗った帯の地・線・字（字が無ければ nil）・ポインタが乗った帯の字。
struct FoldBandInk: Equatable, Sendable {
  var background: FrameColor
  var hoverBackground: FrameColor
  var line: FrameColor
  var text: InkColor?
  var hoverText: InkColor?
}

/// 操作ガターを外観で解いた色。
struct ActionGutterInk: Equatable, Sendable {
  struct Fill: Equatable, Sendable {
    var background: FrameColor
    var line: FrameColor
  }

  struct Button: Equatable, Sendable {
    var background: FrameColor?
    var border: FrameColor?
    var hoverBackground: FrameColor?
    var hoverBorder: FrameColor?
  }

  var line: FrameColor
  var fills: [Fill]
  var buttons: [Button]
}

/// 行の上書きを外観で解いた色——行の地・重ね塗り・行番号列の背景と文字色・頭の線の色。
struct OverrideInk: Equatable, Sendable {
  var background: FrameColor?
  var overlay: FrameColor?
  var numberBackground: FrameColor?
  var numberColor: InkColor?
  var mark: FrameColor?
}

/// 行の地を外観と倍率で解いたもの——単色か、斜線の模様。
enum LineFill: Equatable, Sendable {
  case color(FrameColor)
  /// 斜線——線の色と、装置の画素の格子の上の模様（横の周期 `period` と、線の横の幅 `width`。px）。
  case hatch(FrameColor, period: Int, width: Int)

  /// 線に直角の向きに測った太さ `width` と間隔 `spacing`（pt）の斜線を、倍率 `scale` の画素の格子の上の整数の模様にする
  /// （45 度の線は、横に √2 倍の幅と周期を持つ）。整数にするのは、どの線も同じ画素の並びにするため——直角の間隔のまま
  /// 画素に載せると、横の周期が無理数になり、線ごとに太さと濃さが揃わない。
  static func hatch(_ color: FrameColor, width: CGFloat, spacing: CGFloat, scale: CGFloat)
    -> LineFill
  {
    let across = scale * 2.squareRoot()
    let period = min(max(1, Int((spacing * across).rounded())), ShapeInstance.hatchPeriodLimit)
    let line = min(max(1, Int((width * across).rounded())), min(period, 255))
    return .hatch(color, period: period, width: line)
  }
}

/// 行または帯の左端の縦バーを外観で解いた値。
struct LeadingBarInk: Equatable, Sendable {
  var width: CGFloat
  var color: FrameColor
}

/// 行の型を外観で解いた色——行の地・下地・左端の縦バー・記号の字とその色。
struct LineInk: Equatable, Sendable {
  var background: LineFill?
  var underlay: FrameColor?
  var leadingBar: LeadingBarInk?
  var sign: String?
  var signInk: InkColor
}

/// 俯瞰の色。α を半分にした色は、ミニマップの行の薄い地。
struct OverviewPalette: Equatable, Sendable {
  /// 外観が暗いか（ミニマップの字の明るさの係数）。
  var dark: Bool
  var minimapSlider: FrameColor
  var minimapSliderHover: FrameColor
  var minimapSliderActive: FrameColor
  var minimapSelection: FrameColor
  var minimapSelectionRow: FrameColor
  var minimapFind: FrameColor
  var minimapFindRow: FrameColor
  var minimapWord: FrameColor
  var minimapWordRow: FrameColor
  var minimapAdded: FrameColor
  var minimapModified: FrameColor
  var minimapRemoved: FrameColor
  var slider: FrameColor
  var sliderHover: FrameColor
  var sliderActive: FrameColor
  var border: FrameColor
  var rulerFind: FrameColor
  var rulerWord: FrameColor
  var rulerAdded: FrameColor
  var rulerModified: FrameColor
  var rulerRemoved: FrameColor
  var rulerCaret: FrameColor
  var topShadow: FrameColor
  var minimapShadow: FrameColor

  @MainActor
  init(_ style: TextSurfaceStyle.Overview, appearance: NSAppearance, space: CGColorSpace) {
    let resolve = { FrameColor($0, appearance: appearance, space: space) }
    let half = { (color: NSColor) -> FrameColor in
      var alpha: CGFloat = 1
      appearance.performAsCurrentDrawingAppearance {
        alpha = (color.usingColorSpace(.sRGB) ?? color).alphaComponent
      }
      return resolve(color.withAlphaComponent(alpha * 0.5))
    }
    dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let minimap = style.minimap
    minimapSlider = resolve(minimap.slider)
    minimapSliderHover = resolve(minimap.sliderHover)
    minimapSliderActive = resolve(minimap.sliderActive)
    minimapSelection = resolve(minimap.selection)
    minimapSelectionRow = half(minimap.selection)
    minimapFind = resolve(minimap.findMatch)
    minimapFindRow = half(minimap.findMatch)
    minimapWord = resolve(minimap.wordOccurrence)
    minimapWordRow = half(minimap.wordOccurrence)
    minimapAdded = resolve(minimap.added)
    minimapModified = resolve(minimap.modified)
    minimapRemoved = resolve(minimap.removed)
    let scrollbar = style.scrollbar
    slider = resolve(scrollbar.slider)
    sliderHover = resolve(scrollbar.sliderHover)
    sliderActive = resolve(scrollbar.sliderActive)
    border = resolve(scrollbar.border)
    rulerFind = resolve(scrollbar.findMatch)
    rulerWord = resolve(scrollbar.wordOccurrence)
    rulerAdded = resolve(scrollbar.added)
    rulerModified = resolve(scrollbar.modified)
    rulerRemoved = resolve(scrollbar.removed)
    rulerCaret = resolve(scrollbar.caret)
    topShadow = resolve(style.topShadow)
    minimapShadow = resolve(style.minimapShadow)
  }
}
