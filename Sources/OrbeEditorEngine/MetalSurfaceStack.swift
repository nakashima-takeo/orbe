import AppKit
import OrbeEditorCore

@MainActor
final class MetalSurfaceStack: SurfaceStack {
  struct Section {
    let header: Header?
    let body: Body
    let band: Double
    let remembered: Double?
  }

  struct Header {
    let zone: SurfaceZone
    let height: Double
    let shadow: StackHeaderShadow
  }

  enum Body {
    case none
    case picture(ZoneEntry)
    case surface(MetalTextSurface)
    case pair(MetalTextSurface, MetalTextSurface)
    case space(Double)
  }

  let style: TextSurfaceStyle
  let overview: StackOverview
  let pasteboard: NSPasteboard
  weak var delegate: SurfaceStackDelegate?
  weak var host: (any TextSurfaceHost)?
  var sections: [Section] = []
  var sectionIDs: [StackSectionID] = []
  var layout = StackLayout()
  var indexByID: [StackSectionID: Int] = [:]
  var indexBySurface: [ObjectIdentifier: Int] = [:]
  var indexByZone: [ObjectIdentifier: Int] = [:]
  var pictureIndices: Set<Int> = []
  var unplaced: Set<Int>? = []
  var mounted: [MetalTextSurface] = []
  var listRevision = 0
  var sectionsRevision = 0
  var measured: StackGeometry?
  var measuredKey: MeasuredKey?
  var geometryVersion = 0
  var unmeasured: Set<Int>?
  var committed: CommittedSections?
  private(set) var committedLimits: LimitsUpdate?
  private(set) var flushes = 0
  var pendingPosition: PendingPosition?
  var pendingScrollDeltaY: Double = 0
  var revealed: RevealedSection?
  var pendingRevealedShift: Double = 0
  var shownScopeDepth = 0
  var scopedShown: StackShown?
  var activeGlide = false
  weak var key: MetalTextSurface?
  var headers: [Int: ZoneEntry] = [:]
  let painter = ZonePainter()
  var announced = AnnouncedSections()
  var textSelection: ZoneTextSelection?
  var textSelectionRects: [CGRect] = []
  var press: StackPress?
  var hoveredButton: StackButton?
  var dividerHighlighted = false
  var pointer: CGPoint?
  private(set) var size = CGSize.zero
  private(set) var scale: CGFloat = 2
  private(set) var space = FrameMaterial.defaultSpace
  private(set) var visible = false
  var palette: (key: PaletteKey, colors: StackPalette)?
  var isDirty = false
  var isClosed = false
  private(set) lazy var place = SurfacePlace(stack: self)

  init(style: TextSurfaceStyle, overview: StackOverview, pasteboard: NSPasteboard) {
    self.style = style
    self.overview = overview
    self.pasteboard = pasteboard
    _ = place
  }

  var documentInset: Double { overview == .document ? Double(style.topInset) : 0 }

  var view: NSView { place.view }
  var responder: NSView { place.view }

  var keySurface: (any TextSurface)? {
    get { key }
    set { makeKey(newValue as? MetalTextSurface) }
  }

  func index(of id: AnyHashable) -> Int? { indexByID[StackSectionID(id)] }

  var keySurfaceIfMounted: MetalTextSurface? {
    guard let key, indexBySurface[ObjectIdentifier(key)] != nil else { return nil }
    return key
  }

  func makeKey(_ surface: MetalTextSurface?) {
    let next = surface.flatMap { indexBySurface[ObjectIdentifier($0)] != nil ? $0 : nil }
    guard next !== key else { return }
    let previous = key
    previous?.primarySite?.editor.finishComposition(.commit)
    key = next
    place.returnPrimaryToKeySurface()
    let focused = place.isFocused
    if place.isFirstResponder {
      previous?.primarySite?.editor.focusDidLeave()
      previous?.focusDidChange(false)
      next?.focusDidChange(true)
    }
    previous?.updateFocus(false)
    next?.updateFocus(focused)
    place.viewIfLoaded?.clearCommandHoveredLink()
    place.syncInputContext()
    delegate?.stackDidChangeKeySurface(self)
  }

  func userDidInput() {
    if case .destination(let destination) = pendingPosition, destination.glide == nil {
      placePosition(shownPosition)
      clearRevealed()
    } else if !isGliding {
      clearRevealed()
    }
    delegate?.stackDidReceiveUserInput(self)
  }

  func clearRevealed() {
    revealed = nil
    pendingRevealedShift = 0
  }

  func bodyDidInteract(on surface: MetalTextSurface) {
    delegate?.stack(self, didInteractWithBodyOf: surface)
  }

  func close() {
    guard !isClosed else { return }
    pendingPosition = nil
    pendingScrollDeltaY = 0
    clearRevealed()
    activeGlide = false
    setSections([], layout: layout)
    isClosed = true
  }

  func viewStateDidChange(size: CGSize, scale: CGFloat, space: CGColorSpace, visible: Bool) {
    guard
      size != self.size || scale != self.scale || space != self.space || visible != self.visible
    else { return }
    let widened = size.width != self.size.width
    let looks = scale != self.scale || space != self.space
    if scale != self.scale {
      sectionsRevision += 1
      unmeasured = nil
    }
    (self.size, self.scale, self.space, self.visible) = (size, scale, space, visible)
    for surface in mounted { resize(surface, force: true) }
    if widened { widthDidChange() }
    if looks { appearanceDidChange() }
    invalidate()
    place.markPointerDirty()
  }

  func resize(_ surface: MetalTextSurface, force: Bool) {
    let next = CGSize(width: frame(of: surface).width, height: size.height)
    guard force || next != surface.size else { return }
    surface.viewStateDidChange(size: next, scale: scale, space: space)
  }

  func frame(of surface: MetalTextSurface) -> (x: CGFloat, width: CGFloat) {
    guard let index = indexBySurface[ObjectIdentifier(surface)],
      case .pair(_, let right) = sections[index].body
    else { return (0, size.width) }
    let split = split
    return right === surface ? (split.right, split.rightWidth) : (0, split.left)
  }

  var split: StackSplit {
    let left = min(max(0, layout.leftWidth), size.width)
    let right = min(size.width, left + layout.divider.width)
    let rest = max(0, size.width - right)
    return StackSplit(
      left: left, right: right, rightWidth: min(rest, max(0, layout.rightWidth ?? rest)))
  }

  func invalidate() {
    isDirty = true
    place.flushLater()
  }

  func didFlush(limits: LimitsUpdate, revealed next: RevealedSection?) -> (
    @Sendable (inout PlaceMaterial) -> Void
  )? {
    revealed = next
    pendingRevealedShift = 0
    commitSections()
    committedLimits = limits
    flushes += 1
    pendingPosition = nil
    pendingScrollDeltaY = 0
    guard isDirty else { return nil }
    isDirty = false
    let placed = takeUnplaced()
    let split = split
    let (size, scale, space, visible) = (size, scale, space, visible)
    let pictures = pictureMaterials()
    let headers = headerMaterials()
    let selection = textSelectionMaterial()
    let palette = resolvedPalette()
    let thumb = thumbInput
    let reduceMotion = place.reduceMotion
    let overview = overview
    let dividerStyle = layout.divider.style
    let highlighted = computeDividerHighlighted()
    dividerHighlighted = highlighted
    return { material in
      material.place(placed)
      material.split = (Double(split.left), Double(split.right))
      material.dividerStyle = dividerStyle
      material.dividerHighlighted = highlighted
      material.size = size
      material.scale = scale
      material.space = space
      material.visible = visible
      material.pictures = pictures
      material.headers = headers
      material.textSelection = selection
      material.palette = palette
      material.thumb = thumb
      material.reduceMotion = reduceMotion
      material.overview = overview
    }
  }

  private func takeUnplaced() -> PlaceSectionsChange {
    defer { unplaced = [] }
    guard let unplaced else { return .whole(sections.map(\.place)) }
    return .changed(unplaced.sorted().map { ($0, sections[$0].place) })
  }

  private func resolvedPalette() -> StackPalette {
    let appearance = place.appearance
    let key = PaletteKey(appearance: appearance.name, space: space, divider: layout.divider)
    if let palette, palette.key == key { return palette.colors }
    let colors = StackPalette(style: style, divider: layout.divider, appearance, space)
    palette = (key, colors)
    return colors
  }
}

struct StackSectionID: Hashable {
  let id: AnyHashable
  private let hash: Int

  init(_ id: AnyHashable) {
    self.id = id
    hash = id.hashValue
  }

  static func == (lhs: StackSectionID, rhs: StackSectionID) -> Bool {
    lhs.hash == rhs.hash && lhs.id == rhs.id
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(hash)
  }
}

struct PaletteKey: Equatable {
  let appearance: NSAppearance.Name
  let space: CGColorSpace
  let divider: StackLayout.Divider
}

extension MetalSurfaceStack.Section {
  var surfaces: [MetalTextSurface] {
    switch body {
    case .surface(let surface): [surface]
    case .pair(let left, let right): [left, right]
    case .none, .picture, .space: []
    }
  }

  var anchorSurface: MetalTextSurface? {
    switch body {
    case .surface(let surface): surface
    case .pair(_, let right): right
    case .none, .picture, .space: nil
    }
  }

  var holdsContent: Bool {
    switch body {
    case .picture, .surface, .pair: true
    case .none, .space: false
    }
  }

  var pairKey: StackPairKey? {
    guard case .pair(let left, let right) = body else { return nil }
    return StackPairKey(left: ObjectIdentifier(left), right: ObjectIdentifier(right))
  }
}
