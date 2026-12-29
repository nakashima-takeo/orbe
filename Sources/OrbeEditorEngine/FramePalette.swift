import AppKit
import OrbeEditorCore

struct FrameColor: Equatable, Sendable {
  var packed: UInt32

  static let clear = FrameColor(packed: 0)

  init(packed: UInt32) {
    self.packed = packed
  }

  @MainActor
  init(_ color: NSColor, appearance: NSAppearance, space: CGColorSpace) {
    self.init(components: Self.components(color, appearance: appearance, space: space))
  }

  fileprivate init(components: [Float]) {
    packed = components.enumerated().reduce(UInt32(0)) {
      $0 | UInt32(($1.element * 255).rounded()) << (8 * UInt32($1.offset))
    }
  }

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

struct InkColor: Equatable, Sendable {
  var color: FrameColor
  var dilation: Int

  @MainActor
  init(_ color: NSColor, appearance: NSAppearance, space: CGColorSpace, scale: CGFloat) {
    let components = FrameColor.components(color, appearance: appearance, space: space)
    self.color = FrameColor(components: components)
    dilation = DilationProbe.level(
      red: components[0], green: components[1], blue: components[2], space: space, scale: scale)
  }
}

struct FramePalette: Equatable, Sendable {
  var text: InkColor
  var roles: [InkColor]
  var gutterText: InkColor
  var added: FrameColor
  var modified: FrameColor
  var removed: FrameColor
  var caret: FrameColor
  var selection: FrameColor
  var inactiveSelection: FrameColor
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
  var lineStyles: [LineInk]
  var lineOverrides: [OverrideInk]
  var characterStyles: [CharacterInk]
  var leadingMark: FrameColor?
  var gap: LineFill?
  var foldBand: FoldBandInk?
  var rowBands: [RowBandInk]
  var actionGutter: ActionGutterInk?
  var numberSelectHover: FrameColor?

  func ink(_ role: SyntaxRole?, characters style: Int? = nil) -> InkColor {
    guard let role else { return text }
    return (style.map { characterStyles[$0].roles } ?? roles)[role.rawValue]
  }

  func lineStyle(_ style: Int?) -> LineInk? {
    guard let style, lineStyles.indices.contains(style) else { return nil }
    return lineStyles[style]
  }

  func lineOverride(_ override: Int?) -> OverrideInk? {
    guard let override, lineOverrides.indices.contains(override) else { return nil }
    return lineOverrides[override]
  }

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

struct CharacterInk: Equatable, Sendable {
  var background: FrameColor
  var roles: [InkColor]
  var strikethrough: FrameColor?
}

struct RowBandInk: Equatable, Sendable {
  var background: FrameColor
  var topLine: FrameColor?
  var leadingBar: FrameColor?
  var title: InkColor?
  var subtitle: InkColor?
  var trailing: InkColor?
}

struct FoldBandInk: Equatable, Sendable {
  var background: FrameColor
  var hoverBackground: FrameColor
  var line: FrameColor
  var text: InkColor?
  var hoverText: InkColor?
}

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

struct OverrideInk: Equatable, Sendable {
  var background: FrameColor?
  var overlay: FrameColor?
  var numberBackground: FrameColor?
  var numberColor: InkColor?
  var mark: FrameColor?
}

enum LineFill: Equatable, Sendable {
  case color(FrameColor)
  case hatch(FrameColor, period: Int, width: Int)

  static func hatch(_ color: FrameColor, width: CGFloat, spacing: CGFloat, scale: CGFloat)
    -> LineFill
  {
    let across = scale * 2.squareRoot()
    let period = min(max(1, Int((spacing * across).rounded())), ShapeInstance.hatchPeriodLimit)
    let line = min(max(1, Int((width * across).rounded())), min(period, 255))
    return .hatch(color, period: period, width: line)
  }
}

struct LeadingBarInk: Equatable, Sendable {
  var width: CGFloat
  var color: FrameColor
}

struct LineInk: Equatable, Sendable {
  var background: LineFill?
  var underlay: FrameColor?
  var leadingBar: LeadingBarInk?
  var sign: String?
  var signInk: InkColor
}

struct OverviewPalette: Equatable, Sendable {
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
