import Accessibility
import AppKit
import OrbeEditorCore
import QuartzCore
import simd

@MainActor
final class MetalTextSurface: TextSurface {
  let id: Int
  let config: SurfaceConfig
  let material = MaterialBox()
  weak var partner: MetalTextSurface?
  var leadsPair = false
  var isClosed = false
  let placementBox = MinimapPlacementBox()
  let style: TextSurfaceStyle
  private(set) lazy var bodySite = EditingSite(surface: self, body: DocumentText(surface: self))
  let lineStops: LineStopsCache

  weak var stack: MetalSurfaceStack?
  var stackedLimits: LimitsUpdate?
  var place: SurfacePlace? { stack?.place }
  var resolvedAppearance: NSAppearance.Name?
  var appearance: NSAppearance { place?.appearance ?? SurfacePlace.applicationAppearance }
  var topInset: CGFloat { arrangement.placing.inset }
  weak var delegate: TextSurfaceDelegate? {
    didSet { pullContent() }
  }
  weak var host: TextSurfaceHost?
  var viewport = TextViewport.empty
  var viewportLineRuns: (key: ViewportLineRunsKey, lines: [ClosedRange<Int>])?
  var size = CGSize.zero
  private(set) var scale: CGFloat = 2
  private(set) var space = FrameMaterial.defaultSpace
  private(set) var indentation = Indentation.fallback
  private(set) var lineBreak = LineBreak.lf
  private(set) var focused = false
  private(set) var linkPointer: CGPoint?
  private(set) var caretBlinks = CaretBlinking.systemPreference
  var transaction: Transaction?
  var pending = Pending()
  private(set) var committedContent: SurfaceContent?
  private(set) var committedLineCount = 1
  private var highlights = Highlights()
  var rows: RowLayout
  var writtenRows: Int?
  private(set) lazy var asciiWidths = GlyphFonts.asciiWidths(config.font)
  var rowSources: [WeakRowSource] = []
  weak var leadingMarkTarget: (any SurfaceLeadingMarkTarget)?
  weak var foldTarget: (any SurfaceFoldTarget)?
  weak var actionGutterTarget: (any SurfaceActionGutterTarget)?
  weak var numberSelectTarget: (any SurfaceNumberSelectTarget)?
  var inserted: [InsertedSource] = []
  var characters = SurfaceCharacters()
  var leadingMarkHover: LeadingMarkSpot?
  var leadingMarkDrag: LeadingMarkDrag?
  var leadingMarkHeld = false
  var leadingMarkLook: ZoneMaterial?
  var gutterButtonHover: Int?
  var gutterButtonIcons: [ActionGutterButtonIcons] = []
  var numberSelectHover: NumberSelectSpot?
  var numberSelectDrag: NumberSelectDrag?
  var numberSelectHeld = false
  var foldBandHover: Int?
  var foldBandIcons: FoldBandIcons?
  var rowBandIcons: [ZonePixels?] = []
  var presentation = SurfacePresentation.code
  var arrangement = SurfaceArrangement()
  var zones: [ObjectIdentifier: ZoneEntry] = [:]
  let painter = ZonePainter()
  var fields: [AnyHashable: EditingSite] = [:]
  var unplacedFields: Set<AnyHashable> = []
  var nextFieldSerial = 0
  var primary = Primary.body
  var zoneSelection: ZoneTextSelection?
  var hoveredButton: HoveredButton?
  var pointerTargets = 0
  var pointerLayout: PointerLayout?
  var zoneHeightsChanged = false
  var zonesResized = false
  var zoneImagesChanged = false
  var settledZoneWidth: CGFloat?
  var revealSerial = 0
  var inputMethodPosition = SIMD2<Double>(0, 0)

  init(style: TextSurfaceStyle, omittedLabel: @escaping @Sendable (Int) -> String) {
    id = RenderIDs.next()
    self.style = style
    config = SurfaceConfig(style: style, omittedLabel: omittedLabel)
    rows = RowLayout(lineHeight: Double(style.lineHeight))
    lineStops = LineStopsCache(font: config.font)
    let id = id
    let material = material
    let placement = placementBox
    let config = config
    RenderThread.shared.perform { renderer in
      renderer.attach(
        id: id, boxes: SurfaceBoxes(material: material, placement: placement), config: config)
    }
    appearanceDidChange()
  }

  isolated deinit {
    committedContent = nil
    let id = id
    RenderThread.shared.perform { $0.detach(id) }
    partner?.partnerDidClose()
  }

  var editor: SurfaceEditor { bodySite.editor }

  var isEditable: Bool {
    get { bodySite.isEditable }
    set {
      guard newValue != bodySite.isEditable else { return }
      transact {
        bodySite.editor.finishComposition(.commit)
        bodySite.isEditable = newValue
        place?.syncInputContext()
      }
    }
  }

  func markUndoBoundary() {
    editor.markBoundary()
  }

  func commitMarkedText() {
    primarySite?.editor.finishComposition(.commit)
  }

  func replaceAll(with text: String) {
    if let view = place?.viewIfLoaded, view.draggedText?.surface === self { view.draggedText = nil }
    editor.replaceAll(with: text)
  }

  func setHighlights(_ ranges: [NSRange], for kind: TextHighlightKind) {
    guard highlights[kind] != ranges else { return }
    highlights[kind] = ranges
    write { $0.highlights[kind] = ranges }
  }

  func setIndentation(_ indentation: Indentation) {
    self.indentation = indentation
    write { $0.tabColumns = indentation.unit }
  }

  func setLineBreak(_ lineBreak: LineBreak) {
    self.lineBreak = lineBreak
  }

  func takePending() -> Pending {
    let out = pending
    pending = Pending()
    if let content = out.content {
      committedContent = content
      committedLineCount = content.text.lineCount
    }
    return out
  }

  private func pullContent(marks: LineMarks? = nil) {
    guard let delegate else { return }
    transact {
      bodySite.change?.content = delegate.surfaceContent(self)
      if let marks { transaction?.marks = marks }
    }
  }

  func rolesDidChange(_ ranges: IndexSet) {
    guard let delegate else { return }
    transact {
      let content = delegate.surfaceContent(self)
      bodySite.change?.content = content
      let text = content.text
      bodySite.change?.rowEdits += ranges.rangeView.map { range in
        let rows = text.rows(of: NSRange(range))
        return RowEdit(
          rows: rows.lowerBound..<rows.upperBound + 1, inserted: rows.count,
          version: content.version, rolesOnly: true)
      }
    }
  }

  func setLineMarks(_ marks: LineMarks) {
    pullContent(marks: marks)
  }

  func htmlStyle() -> HTMLCopy.Style {
    let appearance = appearance
    let hex = { (color: NSColor) -> String in
      let packed = FrameColor(color, appearance: appearance, space: FrameMaterial.defaultSpace)
        .packed
      return String(
        format: "#%02x%02x%02x", packed & 0xFF, (packed >> 8) & 0xFF, (packed >> 16) & 0xFF)
    }
    let family = CTFontCopyFamilyName(config.font) as String
    return HTMLCopy.Style(
      text: hex(style.textColor), background: hex(style.backgroundColor),
      roles: style.roleColors.mapValues(hex),
      fontFamily: family.hasPrefix(".") ? "ui-monospace, monospace" : "'\(family)', monospace",
      fontSize: CTFontGetSize(config.font), lineHeight: config.lineHeight)
  }

  var textColor: NSColor { style.textColor }

  func appearanceDidChange() {
    let appearance = appearance
    resolvedAppearance = appearance.name
    let palette = FramePalette(
      style: style, presentation: presentation, appearance: appearance,
      space: space, scale: scale)
    write { $0.palette = palette }
    zonesAppearanceDidChange()
    if presentation.foldBand?.label != nil || foldBandIcons != nil { paintFoldBand() }
    if presentation.rowBands.contains(where: { $0.leading?.icon != nil }) || !rowBandIcons.isEmpty {
      paintRowBands()
    }
    if presentation.actionGutter != nil || !gutterButtonIcons.isEmpty {
      paintActionGutter()
    }
    if presentation.leadingMark != nil {
      transact {
        paintLeadingMark()
        publishLeadingMark()
      }
    }
  }

  func viewStateDidChange(
    size: CGSize, scale: CGFloat, space: CGColorSpace = FrameMaterial.defaultSpace
  ) {
    transact {
      self.size = size
      write {
        $0.size = size
        $0.scale = scale
        $0.space = space
      }
      if scale != self.scale || space != self.space {
        self.scale = scale
        self.space = space
        appearanceDidChange()
      }
    }
  }

  func setLinkPointer(_ point: CGPoint?) {
    guard point != linkPointer else { return }
    linkPointer = point
    write { $0.linkPointer = point }
  }

  func updateFocus(_ focused: Bool) {
    guard focused != self.focused else { return }
    transact {
      self.focused = focused
      if !focused { setLinkPointer(nil) }
      zoneSelectionFocusDidChange()
    }
  }

  func setCaretBlinks(_ blinks: Bool) {
    guard blinks != caretBlinks else { return }
    transact {
      caretBlinks = blinks
      for site in fields.values { site.touch() }
    }
  }

  func focusDidChange(_ focused: Bool) {
    delegate?.surface(self, focusDidChange: focused)
  }

  func snapshot() -> CGImage? {
    place?.snapshot()
  }
}

enum CaretBlinking {
  @MainActor static var systemPreference: Bool {
    !AccessibilitySettings.prefersNonBlinkingTextInsertionIndicator
  }

  static var didChangeNotification: Notification.Name {
    AccessibilitySettings.prefersNonBlinkingTextInsertionIndicatorDidChangeNotification
  }
}
