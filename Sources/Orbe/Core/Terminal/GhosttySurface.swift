import AppKit
import GhosttyKit
import OrbeTerminalCore

final class GhosttySurface {
  private(set) var ptr: ghostty_surface_t?
  let view: SurfaceView
  private let screen: HostScreen?
  private(set) var isHandlingInput = false
  var onEvent: ((TerminalEvent) -> Void)?

  static func from(_ userdata: UnsafeMutableRawPointer) -> GhosttySurface {
    Unmanaged<GhosttySurface>.fromOpaque(userdata).takeUnretainedValue()
  }

  init?(_ launch: TerminalLaunch, in view: SurfaceView) {
    self.view = view
    screen = nil
    var sc = configuration

    var owned: [UnsafeMutablePointer<CChar>] = []
    defer { owned.forEach { free($0) } }
    func retain(_ s: String) -> UnsafePointer<CChar> {
      let p = strdup(s)!
      owned.append(p)
      return UnsafePointer(p)
    }
    sc.working_directory = retain(launch.cwd)
    if let command = launch.command { sc.command = retain(command) }
    var envs = launch.env.map { ghostty_env_var_s(key: retain($0.key), value: retain($0.value)) }
    let created: ghostty_surface_t? = envs.withUnsafeMutableBufferPointer { buf in
      if let base = buf.baseAddress, buf.count > 0 {
        sc.env_vars = base
        sc.env_var_count = buf.count
      }
      return ghostty_surface_new(Ghostty.shared.app, &sc)
    }
    guard let created else { return nil }
    register(created)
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

  func reportFromOutput(_ event: TerminalEvent) {
    // 端末ホストにつないだ端末では、同じ出力を読んだ端末ホストが伝える。
    if screen == nil { onEvent?(event) }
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
    ghostty_surface_set_occlusion(ptr, isVisible)
    screen?.connection.setVisible(isVisible)
  }

  func paste(_ text: String) {
    guard let ptr else { return }
    text.withCString { ghostty_surface_text(ptr, $0, UInt(text.utf8.count)) }
  }

  func press(_ input: SurfaceKeyInput) {
    for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
      send(input, action: action, composing: false)
    }
  }

  func send(_ input: SurfaceKeyInput, action: ghostty_input_action_e, composing: Bool) {
    guard let ptr else { return }
    isHandlingInput = true
    defer { isHandlingInput = false }
    var key = ghostty_input_key_s()
    key.action = action
    key.mods = input.mods
    key.consumed_mods = input.consumedMods
    key.keycode = input.keycode
    key.unshifted_codepoint = input.unshiftedCodepoint
    key.composing = composing
    if let text = input.text, SurfaceKeyInput.textCarriesToKey(text) {
      text.withCString { tptr in
        key.text = tptr
        _ = ghostty_surface_key(ptr, key)
      }
    } else {
      key.text = nil
      _ = ghostty_surface_key(ptr, key)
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

  func performBinding(_ action: String) {
    guard let ptr else { return }
    isHandlingInput = true
    defer { isHandlingInput = false }
    action.withCString { _ = ghostty_surface_binding_action(ptr, $0, UInt(action.utf8.count)) }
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
