import AppKit
import OrbeEditorCore
import OrbeEditorEngine

enum EditorStyle {
  private static let markAlpha: CGFloat = 0.85

  static let wrapLimit = 2_400_000

  static func make() -> TextSurfaceStyle {
    TextSurfaceStyle(
      font: Theme.Typography.editorCode,
      lineHeight: Theme.Typography.editorLineHeight,
      wrapLimit: wrapLimit,
      topInset: Theme.Space.tick,
      textColor: Theme.Color.editorText,
      backgroundColor: Theme.Color.bgBase,
      caretColor: Theme.Color.accentBright,
      caretSize: CGSize(width: 1.5, height: 14),
      selectionColor: Theme.Color.editorSelection,
      inactiveSelectionColor: Theme.Color.editorSelectionInactive,
      gutterFont: Theme.Typography.editorLineNumber,
      gutterTextColor: Theme.Color.editorLineNumber,
      gutterWidth: Theme.Layout.editorLineNumberGutter,
      gutterTrailingInset: Theme.Space.step,
      roleColors: Theme.Color.syntaxRoleColors,
      marks: TextSurfaceStyle.Marks(
        gutterWidth: Theme.Layout.editorMarkGutter, barWidth: 3, barInset: 2, barRadius: 1,
        triangleSize: 6, added: Theme.Color.diffAdded.withAlphaComponent(markAlpha),
        modified: Theme.Color.diffModified.withAlphaComponent(markAlpha),
        removed: Theme.Color.diffRemoved.withAlphaComponent(markAlpha)),
      decorations: TextSurfaceStyle.Decorations(
        whitespaceColor: Theme.Color.editorWhitespace, whitespaceDiameter: 2,
        linkUnderlineThickness: 1, linkUnderlineOffset: 3, strikethroughThickness: 1),
      highlights: TextSurfaceStyle.Highlights(
        findMatch: Theme.Color.editorFindMatch,
        currentFindMatch: Theme.Color.editorFindMatchCurrent,
        currentFindLine: Theme.Color.editorFindLine,
        selectionOccurrence: Theme.Color.editorSelectionOccurrence,
        selectionOccurrenceInactive: scaledAlpha(Theme.Color.editorSelectionOccurrence, 0.5),
        wordOccurrence: Theme.Color.editorWordOccurrence),
      overview: overview())
  }

  private static func overview() -> TextSurfaceStyle.Overview {
    TextSurfaceStyle.Overview(
      minimap: TextSurfaceStyle.Minimap(
        maxWidth: Theme.Layout.editorMinimapMaxWidth, slider: Theme.Color.editorMinimapSlider,
        sliderHover: Theme.Color.editorMinimapSliderHover,
        sliderActive: Theme.Color.editorMinimapSliderActive,
        selection: Theme.Color.editorSelection, findMatch: Theme.Color.editorFindMatch,
        wordOccurrence: Theme.Color.editorSelectionOccurrence, added: Theme.Color.diffAdded,
        modified: Theme.Color.diffModified, removed: Theme.Color.diffRemoved),
      scrollbar: TextSurfaceStyle.Scrollbar(
        width: Theme.Layout.editorScrollbar,
        horizontalHeight: Theme.Layout.editorHorizontalScrollbar,
        slider: Theme.Color.editorScrollbarSlider,
        sliderHover: Theme.Color.editorScrollbarSliderHover,
        sliderActive: Theme.Color.editorScrollbarSliderActive, border: hairline(0.07),
        findMatch: Theme.Color.editorRulerFind, wordOccurrence: Theme.Color.editorRulerOccurrence,
        added: Theme.Color.diffAdded.withAlphaComponent(0.6),
        modified: Theme.Color.diffModified.withAlphaComponent(0.6),
        removed: Theme.Color.diffRemoved.withAlphaComponent(0.6),
        caret: Theme.Color.accentBright.withAlphaComponent(0.7)),
      topShadow: Theme.Color.editorScrollShadow, minimapShadow: Theme.Color.editorMinimapShadow,
      fadeIn: Theme.Motion.editorSliderFadeIn, fadeOut: Theme.Motion.editorScrollbarFadeOut,
      hideDelay: Theme.Motion.editorScrollbarHideDelay)
  }

  static func fill(_ alpha: Double) -> NSColor {
    NSColor(name: nil) { appearance in
      Theme.Color.surfaceInk.withAlphaComponent(
        EditorInk.fillAlpha(alpha, dark: isDark(appearance)))
    }
  }

  static func hairline(_ alpha: Double) -> NSColor {
    NSColor(name: nil) { appearance in
      Theme.Color.borderInk.withAlphaComponent(
        isDark(appearance) ? alpha : alpha * Theme.Opacity.editorHairlineLight)
    }
  }

  static func sunk(_ alpha: Double) -> NSColor {
    NSColor(name: nil) { appearance in
      Theme.Color.sunkInk.withAlphaComponent(
        isDark(appearance) ? alpha : alpha * Theme.Opacity.editorSunkLight)
    }
  }

  static func scaledAlpha(_ color: NSColor, _ factor: CGFloat) -> NSColor {
    NSColor(name: nil) { appearance in
      var resolved = color
      appearance.performAsCurrentDrawingAppearance {
        resolved = color.usingColorSpace(.sRGB) ?? color
      }
      return resolved.withAlphaComponent(resolved.alphaComponent * factor)
    }
  }

  private static func isDark(_ appearance: NSAppearance) -> Bool {
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
  }
}

enum EditorSurfaceError: Error, Equatable {
  case noMetalDevice
}

struct EditorSurfaces {
  let registry: LanguageRegistry
  let make: @MainActor () -> (any TextSurface)?
  let makeStack: @MainActor (StackOverview) -> (any SurfaceStack)?
  let prepare: @MainActor () -> Void
  let language: @MainActor () -> Language
  let rendered: RenderedView?
  private let batch: @MainActor (() -> Void, (() -> Void)?) -> Void

  init(
    registry: LanguageRegistry, make: @escaping @MainActor () -> (any TextSurface)?,
    makeStack: @escaping @MainActor (StackOverview) -> (any SurfaceStack)? = { _ in nil },
    prepare: @escaping @MainActor () -> Void = {},
    language: @escaping @MainActor () -> Language = { .systemDefault },
    rendered: RenderedView? = nil,
    batch: @escaping @MainActor (() -> Void, (() -> Void)?) -> Void = { body, then in
      body()
      then?()
    }
  ) {
    self.registry = registry
    self.make = make
    self.makeStack = makeStack
    self.prepare = prepare
    self.language = language
    self.rendered = rendered
    self.batch = batch
  }

  func format(of url: URL) -> RenderedFormat? {
    rendered == nil ? nil : RenderedFormat(url)
  }

  @MainActor
  func transact(_ body: () -> Void, then: (() -> Void)? = nil) {
    batch(body, then)
  }

  init(
    registry: LanguageRegistry,
    language: @escaping @MainActor () -> Language = { .systemDefault },
    style: @escaping @MainActor () -> TextSurfaceStyle = EditorStyle.make,
    rendered: RenderedView? = nil
  ) {
    self.init(
      registry: registry,
      make: {
        let label = EditorStyle.OmittedLabel(language: language(), locale: .current)
        return makeMetalTextSurface(style: style(), omittedLabel: { label($0) })
      },
      makeStack: {
        makeMetalSurfaceStack(style: style(), overview: $0, pasteboard: AppPasteboard.current)
      },
      prepare: prepareMetalTextEngine, language: language, rendered: rendered,
      batch: { body, then in transactMetalTextSurfaces(body, then: then) })
  }

  init(
    queriesRoot: URL?, language: @escaping @MainActor () -> Language = { .systemDefault },
    style: @escaping @MainActor () -> TextSurfaceStyle = EditorStyle.make,
    rendered: RenderedView? = nil
  ) {
    self.init(
      registry: LanguageRegistry(queriesRoot: queriesRoot), language: language, style: style,
      rendered: rendered)
  }

  static let shared = EditorSurfaces(queriesRoot: BundledResources.root)
}

extension TextSurfaceInputView: InputMethodKeyEquivalents {}
