import AppKit
import OrbeEditorCore
import QuartzCore
import simd

@MainActor
final class SurfacePlace {
  enum Primary {
    case keySurface
    case stackText
  }

  let id: Int
  let scroll: ScrollBox
  unowned let stack: MetalSurfaceStack
  let box = PlaceBox()
  private var loadedView: MetalTextView?
  var inputDepth = 0
  var pointerDepth = 0
  var pointerDirty = false
  var synced: PositionKey?
  var pointerSynced: PointerKey?
  var pointerTargetsHeld = false
  private(set) var scrollRevision = 0
  var pendingInputShown: StackShown?
  private(set) var isFocused = false
  private(set) var primary = Primary.keySurface
  var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
    didSet {
      guard reduceMotion != oldValue else { return }
      stack.invalidate()
    }
  }
  private var hasDisplayLink = false

  init(stack: MetalSurfaceStack) {
    id = RenderIDs.next()
    scroll = ScrollBox()
    self.stack = stack
    let box = box
    let id = id
    let scroll = scroll
    let notify: @Sendable () -> Void = { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.scrollDidAdvance() }
      }
    }
    RenderThread.shared.perform { renderer in
      renderer.attachPlace(id: id, scroll: scroll, box: box, notify: notify)
    }
  }

  isolated deinit {
    let id = id
    RenderThread.shared.perform { $0.detachPlace(id) }
  }

  var surfaces: [MetalTextSurface] { stack.mounted }

  var keySurface: MetalTextSurface? { stack.keySurfaceIfMounted }

  var primarySurface: MetalTextSurface? {
    primary == .keySurface ? keySurface : nil
  }

  func stackTextDidTakePrimary() {
    guard primary != .stackText else { return }
    if let key = keySurface {
      key.primarySite?.editor.finishComposition(.commit)
      key.primarySite?.editor.focusDidLeave()
      if key.primary == .zoneText { key.setPrimary(.body) }
      key.updateFocus(false)
    }
    primary = .stackText
    viewIfLoaded?.clearCommandHoveredLink()
    syncInputContext()
  }

  func returnPrimaryToKeySurface() {
    guard primary == .stackText else { return }
    primary = .keySurface
    stack.clearTextSelection()
    keySurface?.updateFocus(isFocused)
    syncInputContext()
  }

  func syncInputContext() {
    if isFirstResponder { _ = NSTextInputContext.current }
  }

  func surface(at point: CGPoint) -> MetalTextSurface? { stack.surface(at: point) }

  func origin(of surface: MetalTextSurface) -> CGPoint {
    CGPoint(x: stack.frame(of: surface).x, y: 0)
  }

  func press(_ surface: MetalTextSurface, _ target: SurfaceTarget) {
    switch target {
    case .body, .field, .zoneText, .zoneSpace: stack.makeKey(surface)
    case .button, .leadingMark, .foldBand, .rowBand, .gutterButton, .gutterSpace, .numberSelect:
      break
    }
  }

  var view: MetalTextView {
    if let loadedView { return loadedView }
    let view = MetalTextView(pasteboard: stack.pasteboard)
    loadedView = view
    view.place = self
    return view
  }

  var viewIfLoaded: MetalTextView? { loadedView }

  var isFirstResponder: Bool {
    guard let loadedView else { return false }
    return loadedView.window?.firstResponder === loadedView
  }

  var appearance: NSAppearance { loadedView?.effectiveAppearance ?? Self.applicationAppearance }

  static var applicationAppearance: NSAppearance {
    NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!
  }

  func viewStateDidChange(size: CGSize, scale: CGFloat, space: CGColorSpace, visible: Bool) {
    stack.viewStateDidChange(size: size, scale: scale, space: space, visible: visible)
  }

  func updateFocus(_ focused: Bool) {
    isFocused = focused
    let holder = primarySurface
    for surface in stack.mounted { surface.updateFocus(focused && surface === holder) }
    stack.textSelectionFocusDidChange()
    if !focused { viewIfLoaded?.clearCommandHoveredLink() }
  }

  func appearanceDidChange() {
    for surface in surfaces { surface.appearanceDidChange() }
    stack.appearanceDidChange()
  }

  func setCaretBlinks(_ blinks: Bool) {
    for surface in surfaces { surface.setCaretBlinks(blinks) }
  }

  func attachDisplayLink() {
    guard !hasDisplayLink, let view = loadedView, let layer = view.metalLayer else { return }
    hasDisplayLink = true
    let link = Transfer(
      value: view.displayLink(
        target: DisplayLinkTarget(id: id), selector: #selector(DisplayLinkTarget.step(_:))))
    let target = LayerTarget(layer: layer)
    let id = id
    RenderThread.shared.perform { renderer in
      renderer.bind(id, target: target, clock: DisplayLinkClock(link: link.value))
    }
  }

  var overviewSurface: MetalTextSurface? {
    stack.overview == .document ? stack.mounted.first : nil
  }

  func scrollState(
    of surface: MetalTextSurface, at t: Double, applyingPendingPlace: Bool = true
  ) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    stack.scrollState(of: surface, at: t, applyingPendingPlace: applyingPendingPlace)
  }

  func scrollWheel(_ event: NSEvent) {
    let context = loadedView?.inputContext
    if event.phase == .began { context?.textInputClientWillStartScrollingOrZooming() }
    scroll(ScrollInput(event))
    if event.phase == .ended || event.phase == .cancelled {
      context?.invalidateCharacterCoordinates()
      context?.textInputClientDidEndScrollingOrZooming()
    }
  }

  func scroll(_ input: ScrollInput) {
    inputScope {
      if stack.pendingPosition != nil || stack.pendingScrollDeltaY != 0
        || stack.pendingRevealedShift != 0 || stack.isDirty
        || surfaces.contains(where: { $0.pending.limits != nil })
      {
        flush()
      }
      guard scroll.apply(input) else { return }
      scrollRevision += 1
      stack.clearRevealed()
      wake()
      let shown = syncAfterPositionChange()
      if inputDepth == 1 { pendingInputShown = shown }
      stack.notifyGlideEndedIfNeeded()
    }
  }

  func stopGlide(at t: Double) -> Bool {
    guard scroll.stopGlide(at: t) else { return false }
    scrollRevision += 1
    return true
  }

  func resolveGlide(_ motion: ScrollMotion) -> ScrollGlide? {
    reduceMotion ? nil : motion.glide
  }

  func scrollDidAdvance() {
    inputScope {
      let now = CACurrentMediaTime()
      stack.pruneGlideTarget(at: now)
      let shown = syncAfterPositionChange()
      if inputDepth == 1 { pendingInputShown = shown }
      stack.notifyGlideEndedIfNeeded(at: now)
      for surface in surfaces {
        if let site = surface.primarySite, !site.isBody, site.editor.isComposing {
          site.inputMethodCoordinatesDidChange()
        }
      }
    }
  }

  func snapshot() -> CGImage? {
    flush()
    let id = id
    return RenderThread.shared.performAndWait {
      Transfer(value: $0.snapshot(id, at: CACurrentMediaTime()))
    }.value
  }
}

@MainActor
enum RenderIDs {
  private static var last = 0

  static func next() -> Int {
    last += 1
    return last
  }
}
