import AppKit
import OrbeEditorCore
import QuartzCore

final class MetalTextView: TextSurfaceInputView {
  weak var place: SurfacePlace? {
    didSet {
      pointer.surface = surface
      overview.place = place
    }
  }
  var surface: MetalTextSurface? { place?.primarySurface }
  weak var dropSurface: MetalTextSurface?
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
  let pointer = MouseSelection()
  let overview = OverviewPointer()
  var textInputContext: NSTextInputContext? {
    get { place?.keySurface?.bodySite.inputContext }
    set { place?.keySurface?.bodySite.inputContext = newValue }
  }
  var pasteboard: NSPasteboard
  var draggedText: (surface: MetalTextSurface, range: NSRange)?
  var dropScrollTime: CFTimeInterval?
  var shownDrop: Int?
  struct HoveredLinkState: Equatable {
    var url: String
    var requiresCommand: Bool
  }
  var hoveredLink: HoveredLinkState?
  weak var lastHoveredLinkHost: (any TextSurfaceHost)?
  var hasHoveredLink: Bool { hoveredLink != nil }
  var currentModifierFlags: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
  private(set) var skipsFocuslessHit = false
  @MainActor private static var registeredServices = false

  init(pasteboard: NSPasteboard) {
    self.pasteboard = pasteboard
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
    layerContentsPlacement = .topLeft
    clipsToBounds = true
    let focuslessHits = FocuslessHitView()
    focuslessHits.autoresizingMask = [.width, .height]
    addSubview(focuslessHits)
    registerForDraggedTypes([.string, .fileURL])
    if !Self.registeredServices {
      Self.registeredServices = true
      NSApp?.registerServicesMenuSendTypes([.string], returnTypes: [.string])
    }
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  isolated deinit {
    for (center, observer) in observers { center.removeObserver(observer) }
  }

  override func makeBackingLayer() -> CALayer {
    let layer = CAMetalLayer()
    layer.device = RenderThread.device
    layer.pixelFormat = .bgra8Unorm
    layer.framebufferOnly = true
    layer.isOpaque = false
    layer.maximumDrawableCount = 2
    layer.needsDisplayOnBoundsChange = false
    return layer
  }

  var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

  func frontmostView(at windowPoint: NSPoint) -> NSView? {
    skipsFocuslessHit = true
    defer { skipsFocuslessHit = false }
    return window?.contentView?.hitTest(windowPoint)
  }

  override var isFlipped: Bool { true }
  override var isOpaque: Bool { false }
  override var acceptsFirstResponder: Bool { true }
  override var inputContext: NSTextInputContext? {
    guard let site = surface?.primarySite, site.isEditable else { return nil }
    return site.inputContext
  }
  override var composing: Bool { surface?.primarySite?.editor.isComposing ?? false }

  static let multiCursorKeys: [KeyChord: Selector] = [
    KeyChord("d", [.command]): #selector(addSelectionToNextFindMatch(_:)),
    KeyChord("l", [.command, .shift]): #selector(selectHighlights(_:)),
    KeyChord("u", [.command]): #selector(cursorUndo(_:)),
    KeyChord(.upArrow, [.command, .option]): #selector(insertCursorAbove(_:)),
    KeyChord(.downArrow, [.command, .option]): #selector(insertCursorBelow(_:)),
  ]

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
    let chord = KeyChord(event)
    if Self.submitKeys.contains(chord), let surface, let site = surface.primarySite,
      let field = site.field
    {
      userDidInput(on: surface)
      guard !event.isARepeat else { return true }
      surface.input(keystroke: event.timestamp) {
        site.editor.finishComposition(.commit)
        field.didSubmit?(field)
      }
      return true
    }
    guard let selector = Self.multiCursorKeys[chord] else {
      return super.performKeyEquivalent(with: event)
    }
    userDidInput(on: surface)
    surface?.input(keystroke: event.timestamp) { _ = perform(selector, with: nil) }
    return true
  }

  static let submitKeys: Set<KeyChord> = [
    KeyChord("\r", [.command]), KeyChord("\u{3}", [.command]),
  ]

  override func offerKeyEquivalentToInputMethod(_ event: NSEvent) -> Bool {
    guard composing, let surface else { return false }
    var used = false
    surface.input { used = super.offerKeyEquivalentToInputMethod(event) }
    if used { userDidInput(on: surface) }
    return used
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    stateDidChange()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    stateDidChange()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    for (center, observer) in observers { center.removeObserver(observer) }
    observers = []
    guard let newWindow else {
      clearHoveredLink()
      pointer.cancel()
      place?.inputScope {
        overview.cancel()
        place?.stack.cancelPress()
      }
      surface?.primarySite?.editor.finishComposition(.commit)
      return
    }
    let names: [Notification.Name] = [
      NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
      NSWindow.didResignKeyNotification,
    ]
    let changed: @Sendable (Notification) -> Void = { [weak self] notification in
      let resignedKey = notification.name == NSWindow.didResignKeyNotification
      MainActor.assumeIsolated {
        self?.stateDidChange()
        self?.focusStateDidChange()
        if resignedKey { self?.clearHoveredLink() }
      }
    }
    let local = NotificationCenter.default
    observers = names.map {
      (local, local.addObserver(forName: $0, object: newWindow, queue: nil, using: changed))
    }
    observers.append(
      (
        local,
        local.addObserver(
          forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.place?.appearanceDidChange() }
        }
      ))
    let workspace = NSWorkspace.shared.notificationCenter
    observers.append(
      (
        workspace,
        workspace.addObserver(
          forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.reduceMotionDidChange() }
        }
      ))
    observers.append(
      (
        local,
        local.addObserver(
          forName: CaretBlinking.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.place?.setCaretBlinks(CaretBlinking.systemPreference) }
        }
      ))
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { place?.attachDisplayLink() }
    reduceMotionDidChange()
    stateDidChange()
    focusStateDidChange()
  }

  func focusStateDidChange() {
    guard let window else {
      place?.updateFocus(false)
      return
    }
    place?.updateFocus(window.firstResponder === self && window.isKeyWindow)
  }

  override func viewDidHide() {
    super.viewDidHide()
    clearHoveredLink()
    stateDidChange()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    stateDidChange()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    place?.appearanceDidChange()
  }

  func stateDidChange() {
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    let space =
      window?.colorSpace?.cgColorSpace.flatMap { $0.model == .rgb ? $0 : nil }
      ?? FrameMaterial.defaultSpace
    if let metalLayer {
      metalLayer.contentsScale = scale
      metalLayer.colorspace = space
      metalLayer.drawableSize = CGSize(
        width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    }
    let visible =
      window.map { !isHiddenOrHasHiddenAncestor && $0.occlusionState.contains(.visible) } ?? false
    place?.viewStateDidChange(size: bounds.size, scale: scale, space: space, visible: visible)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let image = place?.snapshot() else { return }
    NSImage(cgImage: image, size: bounds.size).draw(
      in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
      hints: nil)
  }

  func userDidInput(on surface: MetalTextSurface?) {
    guard let surface else {
      place?.stack.userDidInput()
      return
    }
    surface.userDidInput()
  }

  override func scrollWheel(with event: NSEvent) {
    userDidInput(on: surface)
    place?.scrollWheel(event)
  }

  private func reduceMotionDidChange() {
    place?.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  override func keyDown(with event: NSEvent) {
    userDidInput(on: surface)
    guard let surface else {
      place?.inputScope {
        if !zoneTextIsPrimary { place?.stack.stopGlide() }
        interpretKeyEvents([event])
      }
      return
    }
    surface.inputScope {
      if !zoneTextIsPrimary { place?.stack.stopGlide() }
      surface.transact(keystroke: event.timestamp) { interpretKeyEvents([event]) }
    }
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result {
      place?.keySurface?.focusDidChange(true)
      focusStateDidChange()
    }
    return result
  }

  override func resignFirstResponder() -> Bool {
    surface?.primarySite?.editor.finishComposition(.commit)
    let result = super.resignFirstResponder()
    if result {
      surface?.inputScope { surface?.primarySite?.editor.focusDidLeave() }
      place?.keySurface?.focusDidChange(false)
      place?.updateFocus(false)
    }
    return result
  }
}
