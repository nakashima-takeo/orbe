import AppKit
import GhosttyKit
import OrbeTerminalCore

final class GhosttySurface {
  enum InputHandling {
    case hold
    case pass
    case discard
  }

  private enum Input {
    case text(String)
    case key(SurfaceKeyInput, ghostty_input_action_e, composing: Bool)
    case binding(String)
  }

  private struct HeldInput {
    let input: Input
    let clipboard: HeldClipboard?
  }

  private(set) var ptr: ghostty_surface_t?
  let view: SurfaceView
  private let screen: HostScreen
  private(set) var isHandlingInput = false
  private(set) var isVisible = false
  private var heldInputs: [HeldInput] = []
  var inputHandling = InputHandling.pass {
    didSet { if inputHandling != .hold { releaseHeldInputs() } }
  }
  var onEvent: ((TerminalEvent) -> Void)?
  var hasRequestedClose = false

  static func from(_ userdata: UnsafeMutableRawPointer) -> GhosttySurface {
    Unmanaged<GhosttySurface>.fromOpaque(userdata).takeUnretainedValue()
  }

  init?(_ screen: HostScreen, in view: SurfaceView) {
    self.view = view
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
    external.clear_cb = { HostScreen.from($0!).connection.clear() }
    external.reset_cb = { HostScreen.from($0!).connection.reset() }
    let created: ghostty_surface_t? = withUnsafePointer(to: external) {
      var sc = configuration
      sc.external = $0
      return ghostty_surface_new(Ghostty.shared.app, &sc)
    }
    guard let created else { return nil }
    register(created)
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
  }

  func paste(_ text: String) { accept(.text(text)) }

  func press(_ input: SurfaceKeyInput) {
    for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
      send(input, action: action, composing: false)
    }
  }

  func send(_ input: SurfaceKeyInput, action: ghostty_input_action_e, composing: Bool) {
    accept(.key(input, action, composing: composing))
  }

  func performBinding(_ action: String) { accept(.binding(action)) }

  func discardHeldInputs() { heldInputs = [] }

  func flushInput() {
    ghostty_surface_flush_input(
      ptr, { HostScreen.from($0!).endInput() }, Unmanaged.passUnretained(screen).toOpaque())
  }

  // 打鍵と貼り付けの変換は端末の状態で変わるので、画面が戻るまでは変換する前の形で待たせる。
  private func accept(_ input: Input) {
    switch inputHandling {
    case .hold: heldInputs.append(HeldInput(input: input, clipboard: clipboardToHold(for: input)))
    case .pass: pass(input)
    case .discard: break
    }
  }

  // どの操作になるかは、渡すまで分からない。クリップボードを読むことがあるのは、キー割り当てに当たるキーと、
  // その後のキー。キー割り当ては、後に続くキーの割り当ても変える。
  private func clipboardToHold(for input: Input) -> HeldClipboard? {
    let last = heldInputs.last?.clipboard
    guard case .key(let key, let action, let composing) = input, action != GHOSTTY_ACTION_RELEASE,
      last != nil || isBinding(key, action: action, composing: composing)
    else { return last }
    if let last, last.isUpToDate { return last }
    return HeldClipboard()
  }

  // シェルが終わった surface は、キーを受けると閉じるよう求める。待たせている間に終わったら捨てる。
  private func releaseHeldInputs() {
    let held = heldInputs
    heldInputs = []
    guard inputHandling == .pass, !screen.connection.hasShellEnded else { return }
    defer { HeldClipboard.current = nil }
    for held in held {
      HeldClipboard.current = held.clipboard
      pass(held.input)
    }
  }

  private func pass(_ input: Input) {
    guard let ptr else { return }
    isHandlingInput = true
    defer { isHandlingInput = false }
    switch input {
    case .text(let text):
      text.withCString { ghostty_surface_text(ptr, $0, UInt(text.utf8.count)) }
    case .key(let key, let action, let composing):
      withKey(key, action: action, composing: composing) { _ = ghostty_surface_key(ptr, $0) }
    case .binding(let action):
      action.withCString { _ = ghostty_surface_binding_action(ptr, $0, UInt(action.utf8.count)) }
    }
  }

  private func isBinding(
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
    let tag = scrollback ? GHOSTTY_POINT_SCREEN : GHOSTTY_POINT_VIEWPORT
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
