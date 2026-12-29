import AppKit
import GhosttyKit

struct SurfaceOcclusionGate {
  private(set) var lastSent: Bool?

  static func derive(inWindow: Bool, wantsRendering: Bool, windowVisible: Bool) -> Bool {
    inWindow && wantsRendering && windowVisible
  }

  mutating func shouldSend(_ desired: Bool) -> Bool {
    guard desired != lastSent else { return false }
    lastSent = desired
    return true
  }
}

final class SurfaceView: NSView {
  private var surface: ghostty_surface_t?
  private var occlusionGate = SurfaceOcclusionGate()
  var wantsRendering = false {
    didSet {
      if wantsRendering != oldValue {
        if !wantsRendering { clearHoveredLink() }
        syncOcclusion()
      }
    }
  }
  private var windowObservers: [NSObjectProtocol] = []
  weak var tab: WorkspaceTab?
  var suppressTitleNotification = false
  var title: String = "" {
    didSet {
      if !suppressTitleNotification, title != oldValue { tab?.titleChanged() }
    }
  }
  var currentPwd: String? {
    didSet {
      if currentPwd != oldValue { notifyPwdChanged(from: oldValue) }
    }
  }
  let initialCwd: String
  var initialCommand: String?
  var initialEnv: [String: String] = [:]

  var surfacePtr: ghostty_surface_t? { surface }

  var scrollbar: ScrollbarState?
  var cellSize: CGSize = .zero
  var onScrollbarUpdate: (() -> Void)?

  var pendingScrollX: Double = 0
  var pendingScrollY: Double = 0
  var pendingScrollMods = ghostty_input_scroll_mods_t()
  var scrollFlushScheduled = false

  func scrollToRow(_ row: Int) {
    clearHoveredLink()
    surfaceBinding("scroll_to_row:\(row)")
  }

  static func from(_ userdata: UnsafeMutableRawPointer) -> SurfaceView {
    Unmanaged<SurfaceView>.fromOpaque(userdata).takeUnretainedValue()
  }

  init(frame: NSRect, cwd: String) {
    initialCwd = cwd
    super.init(frame: frame)
    registerForDraggedTypes([.fileURL])
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  override var acceptsFirstResponder: Bool { true }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { clearHoveredLink(detaching: true) }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    rewireWindowObservers()
    guard let win = window else {
      teardownLinkHover()
      syncOcclusion()
      syncFocus()
      return
    }
    guard surface == nil else {
      updateSize()
      syncOcclusion()
      syncFocus()
      return
    }
    createSurface(in: win)
  }

  private func rewireWindowObservers() {
    windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    windowObservers = []
    guard let win = window else { return }
    let center = NotificationCenter.default
    windowObservers = [
      center.addObserver(
        forName: NSWindow.didChangeOcclusionStateNotification, object: win, queue: .main
      ) { [weak self] _ in self?.syncOcclusion() },
      center.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: win, queue: .main
      ) { [weak self] _ in self?.syncFocus() },
      center.addObserver(
        forName: NSWindow.didResignKeyNotification, object: win, queue: .main
      ) { [weak self] _ in
        self?.syncFocus()
        self?.clearHoveredLink()
      },
      center.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in self?.clearHoveredLink() },
    ]
  }

  private func createSurface(in win: NSWindow) {
    var sc = ghostty_surface_config_new()
    sc.platform_tag = GHOSTTY_PLATFORM_MACOS
    sc.platform.macos.nsview = Unmanaged.passUnretained(self).toOpaque()
    sc.userdata = Unmanaged.passUnretained(self).toOpaque()
    sc.scale_factor = win.backingScaleFactor

    var owned: [UnsafeMutablePointer<CChar>] = []
    defer { owned.forEach { free($0) } }
    func retain(_ s: String) -> UnsafePointer<CChar> {
      let p = strdup(s)!
      owned.append(p)
      return UnsafePointer(p)
    }
    sc.working_directory = retain(initialCwd)
    if let command = initialCommand { sc.command = retain(command) }
    var envs = initialEnv.map { ghostty_env_var_s(key: retain($0.key), value: retain($0.value)) }
    let surf: ghostty_surface_t? = envs.withUnsafeMutableBufferPointer { buf in
      if let base = buf.baseAddress, buf.count > 0 {
        sc.env_vars = base
        sc.env_var_count = buf.count
      }
      return ghostty_surface_new(Ghostty.shared.app, &sc)
    }
    guard let surf else { return }
    surface = surf
    syncColorScheme()
    syncFocus()
    Ghostty.shared.register(surf, view: self)
    updateSize()
    syncOcclusion()
    Ghostty.shared.tick()
  }

  private func syncOcclusion() {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let surface else { return }
    let desired = SurfaceOcclusionGate.derive(
      inWindow: window != nil,
      wantsRendering: wantsRendering,
      windowVisible: window?.occlusionState.contains(.visible) ?? false)
    guard occlusionGate.shouldSend(desired) else { return }
    ghostty_surface_set_occlusion(surface, desired)
    if desired { updateSize() }
  }

  private func syncColorScheme() {
    guard let surface else { return }
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    ghostty_surface_set_color_scheme(
      surface, dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    syncColorScheme()
  }

  deinit {
    windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    if let surface {
      Ghostty.shared.unregister(surface)
      ghostty_surface_free(surface)
    }
  }

  static func surfacePixels(bounds: CGSize, scale: CGFloat) -> (width: UInt32, height: UInt32)? {
    guard scale > 0, bounds.width > 0, bounds.height > 0 else { return nil }
    let w = (bounds.width * scale).rounded(.down)
    let h = (bounds.height * scale).rounded(.down)
    guard w.isFinite, h.isFinite, w >= 1, h >= 1 else { return nil }
    return (UInt32(w), UInt32(h))
  }

  var backingScale: CGFloat { window?.backingScaleFactor ?? 2 }

  private func updateSize() {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let surface else { return }
    let scale = backingScale
    guard let px = Self.surfacePixels(bounds: bounds.size, scale: scale) else { return }
    ghostty_surface_set_content_scale(surface, scale, scale)
    ghostty_surface_set_size(surface, px.width, px.height)
  }

  override func viewDidHide() {
    super.viewDidHide()
    clearHoveredLink()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    updateSize()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    if let window {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer?.contentsScale = window.backingScaleFactor
      CATransaction.commit()
    }
    updateSize()
  }

  private func setSurfaceFocus(_ focused: Bool) {
    if let surface { ghostty_surface_set_focus(surface, focused) }
  }

  private func syncFocus() {
    setSurfaceFocus(window?.isKeyWindow == true && window?.firstResponder === self)
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result { syncFocus() }
    return result
  }
  override func resignFirstResponder() -> Bool {
    setSurfaceFocus(false)
    clearHoveredLink()
    return super.resignFirstResponder()
  }

  func ghosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    var m: UInt32 = 0
    if flags.contains(.shift) { m |= GHOSTTY_MODS_SHIFT.rawValue }
    if flags.contains(.control) { m |= GHOSTTY_MODS_CTRL.rawValue }
    if flags.contains(.option) { m |= GHOSTTY_MODS_ALT.rawValue }
    if flags.contains(.command) { m |= GHOSTTY_MODS_SUPER.rawValue }
    if flags.contains(.capsLock) { m |= GHOSTTY_MODS_CAPS.rawValue }
    return ghostty_input_mods_e(rawValue: m)
  }

  func surfaceBinding(_ cmd: String) {
    guard let surface else { return }
    cmd.withCString { _ = ghostty_surface_binding_action(surface, $0, UInt(cmd.utf8.count)) }
  }

  var chromeTranslucency: ChromeTranslucency? {
    (window?.delegate as? WindowController)?.chromeTranslucency
  }

  var localization: LocalizationStore? {
    (window?.delegate as? WindowController)?.localization
  }

  var searchBar: SearchBar?
  var searchSelected: Int?
  var searchTotal: Int?

  var linkHover: LinkHoverOverlay?
  var hoverLinkGeneration: UInt64 = 0
  var mouseShape: ghostty_action_mouse_shape_e = GHOSTTY_MOUSE_SHAPE_TEXT
  var nonLinkMouseShape: ghostty_action_mouse_shape_e = GHOSTTY_MOUSE_SHAPE_TEXT

  var completion: CompletionController?
  var completionCard: SurfaceFrontView<CompletionSideCard>?
  var completionRequestSeq = 0
  var completionAppliedSeq = 0
  var completionDebounce: DispatchWorkItem?

  var completionSuppressed: (buffer: String, cursor: Int)?

  var markedText = NSMutableAttributedString()
  var keyTextAccumulator: [String]?
  var offeringKeyEquivalent = false
  var commandArrivedWhileOffering = false
  lazy var textInputContext: NSTextInputContext? = NSTextInputContext(client: self)
  override var inputContext: NSTextInputContext? { textInputContext }
}
