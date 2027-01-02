import AppKit
import GhosttyKit
import OrbeTerminalCore

final class GhosttySurface {
  private(set) var ptr: ghostty_surface_t?
  let view: SurfaceView
  let inputs: TerminalInputQueue
  let screen: HostScreen
  private(set) var isHandlingInput = false
  private(set) var isHandlingMouseButton = false
  private(set) var isVisible = false
  private var isFocused = false
  var viewing: SurfaceViewing?
  var onEvent: ((TerminalEvent) -> Void)?
  var onSizeInWindow: ((TerminalSize) -> Void)?
  var hasRequestedClose = false

  static func from(_ userdata: UnsafeMutableRawPointer) -> GhosttySurface {
    Unmanaged<GhosttySurface>.fromOpaque(userdata).takeUnretainedValue()
  }

  init?(_ screen: HostScreen, inputs: TerminalInputQueue, in view: SurfaceView) {
    self.view = view
    self.inputs = inputs
    self.screen = screen
    var external = ghostty_surface_external_s()
    external.userdata = Unmanaged.passUnretained(screen).toOpaque()
    external.write_cb = { userdata, bytes, count in
      HostScreen.from(userdata!).write(
        Array(UnsafeRawBufferPointer(start: bytes, count: Int(count))))
    }
    external.resize_cb = { userdata, columns, rows, cellWidth, cellHeight in
      HostScreen.from(userdata!).resize(
        TerminalSize(columns: columns, rows: rows, cellWidth: cellWidth, cellHeight: cellHeight))
    }
    external.clear_cb = { HostScreen.from($0!).clear() }
    external.reset_cb = { HostScreen.from($0!).connection.reset() }
    let created: ghostty_surface_t? = withUnsafePointer(to: external) {
      var sc = configuration
      sc.external = $0
      return ghostty_surface_new(Ghostty.shared.app, &sc)
    }
    guard let created else { return nil }
    register(created)
    inputs.surface = self
  }

  deinit {
    guard let ptr else { return }
    Ghostty.shared.unregister(ptr)
    ghostty_surface_free(ptr)
  }

  var gridSize: TerminalSize {
    let size = ghostty_surface_size(ptr)
    return TerminalSize(
      columns: size.columns, rows: size.rows, cellWidth: size.cell_width_px,
      cellHeight: size.cell_height_px)
  }

  var needsConfirmQuit: Bool { ptr.map(ghostty_surface_needs_confirm_quit) ?? false }

  func setVisible(_ isVisible: Bool) {
    guard let ptr else { return }
    self.isVisible = isVisible
    ghostty_surface_set_occlusion(ptr, isVisible)
    screen.connection.setVisible(isVisible)
    if isVisible { reclaimVacantControl() }
  }

  func setFocused(_ isFocused: Bool) {
    self.isFocused = isFocused
    syncFocus()
  }

  func syncFocus() {
    if let ptr { ghostty_surface_set_focus(ptr, isFocused && !isViewOnly) }
  }

  func setSize(width: UInt32, height: UInt32, scale: Double) {
    guard let ptr else { return }
    if isViewOnly { return fitView(width: width, height: height, scale: scale) }
    ghostty_surface_set_content_scale(ptr, scale, scale)
    ghostty_surface_set_size(ptr, width, height)
    reportSize()
  }

  // ウィンドウに載っていない面は、ウィンドウの大きさが変わっても、前の大きさのまま残る。
  func reportSize() {
    if view.window != nil, !isViewOnly { onSizeInWindow?(gridSize) }
  }

  func paste(_ text: String) { inputs.accept(screen: .text(text)) }

  func send(_ input: SurfaceKeyInput, action: ghostty_input_action_e, composing: Bool) {
    inputs.accept(screen: .key(input, action, composing: composing))
  }

  func performBinding(_ action: String) { inputs.accept(screen: .binding(action)) }

  func sendAfterScreenInput(_ input: TerminalInputQueue.ControlInput) { screen.send(input) }

  func flushInput() {
    ghostty_surface_flush_input(
      ptr, { HostScreen.from($0!).endInput() }, Unmanaged.passUnretained(screen).toOpaque())
  }

  func pass(_ input: TerminalInputQueue.ScreenInput) {
    guard let ptr else { return }
    isHandlingInput = true
    defer { isHandlingInput = false }
    let mayTakeControl = isViewOnly && input.isKeystroke
    if mayTakeControl { screen.beginKeystroke() }
    defer { if mayTakeControl { screen.endKeystroke() } }
    switch input {
    case .text(let text):
      text.withCString { ghostty_surface_text(ptr, $0, UInt(text.utf8.count)) }
    case .key(let key, let action, let composing):
      withKey(key, action: action, composing: composing) { _ = ghostty_surface_key(ptr, $0) }
    case .binding(let action): perform(action)
    }
  }

  func perform(_ action: String) {
    guard let ptr else { return }
    action.withCString { _ = ghostty_surface_binding_action(ptr, $0, UInt(action.utf8.count)) }
  }

  func sendMouseButton(
    _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e,
    mods: ghostty_input_mods_e
  ) {
    guard let ptr else { return }
    isHandlingMouseButton = true
    defer { isHandlingMouseButton = false }
    _ = ghostty_surface_mouse_button(ptr, state, button, mods)
  }

  func isBinding(
    _ input: SurfaceKeyInput, action: ghostty_input_action_e, composing: Bool
  ) -> Bool {
    guard let ptr else { return false }
    var flags = ghostty_binding_flags_e(0)
    return withKey(input, action: action, composing: composing) {
      ghostty_surface_key_is_binding(ptr, $0, &flags)
    }
  }

  private func withKey<Result>(
    _ input: SurfaceKeyInput, action: ghostty_input_action_e, composing: Bool,
    _ body: (ghostty_input_key_s) -> Result
  ) -> Result {
    var key = ghostty_input_key_s()
    key.action = action
    key.mods = input.mods
    key.consumed_mods = input.consumedMods
    key.keycode = input.keycode
    key.unshifted_codepoint = input.unshiftedCodepoint
    key.composing = composing
    guard let text = input.text, SurfaceKeyInput.textCarriesToKey(text) else { return body(key) }
    return text.withCString {
      key.text = $0
      return body(key)
    }
  }

  func readText(scrollback: Bool) -> String? {
    guard let ptr else { return nil }
    let tag = scrollback ? GHOSTTY_POINT_SCREEN : GHOSTTY_POINT_ACTIVE
    let sel = ghostty_selection_s(
      top_left: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
      bottom_right: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
      rectangle: false)
    var out = ghostty_text_s()
    guard ghostty_surface_read_text(ptr, sel, &out) else { return nil }
    defer { ghostty_surface_free_text(ptr, &out) }
    guard let text = out.text, out.text_len > 0 else { return "" }
    return String(
      bytes: UnsafeRawBufferPointer(start: text, count: Int(out.text_len)), encoding: .utf8) ?? ""
  }

  private var configuration: ghostty_surface_config_s {
    var sc = ghostty_surface_config_new()
    sc.platform_tag = GHOSTTY_PLATFORM_MACOS
    sc.platform.macos.nsview = Unmanaged.passUnretained(view).toOpaque()
    sc.userdata = Unmanaged.passUnretained(self).toOpaque()
    sc.scale_factor = view.backingScale
    return sc
  }

  private func register(_ created: ghostty_surface_t) {
    ptr = created
    Ghostty.shared.register(created, as: self)
  }
}

extension HostScreen {
  fileprivate static func from(_ userdata: UnsafeMutableRawPointer) -> HostScreen {
    Unmanaged<HostScreen>.fromOpaque(userdata).takeUnretainedValue()
  }
}
