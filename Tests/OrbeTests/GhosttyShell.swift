import AppKit
import GhosttyKit
import OrbeTerminalCore
import OrbeTerminalHost
import XCTest

@testable import Orbe

/// ghostty が自分でシェルを起動する端末。端末ホストの動きを比べる基準にする。
final class GhosttyShell: ShellTerminal {
  let launch: TerminalLaunch
  private(set) var reported: [HostedTerminal.Event] = []
  private let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
  private(set) var surface: ghostty_surface_t?

  init(_ command: String, in folder: String) throws {
    let terminal = TabTerminalFake()
    TerminalTabBody(
      tabId: terminal.tabId, terminal: terminal,
      launch: TerminalLaunch(cwd: folder, command: command), openedByJob: false
    ).materialize()
    launch = try XCTUnwrap(terminal.launches.first)
    surface = try XCTUnwrap(StandaloneGhostty.shared.open(launch, in: view, for: self))
    ghostty_surface_set_content_scale(surface, 2, 2)
    ghostty_surface_set_size(surface, 1600, 1200)
  }

  deinit { close() }

  var size: TerminalSize {
    let size = ghostty_surface_size(surface)
    return TerminalSize(
      columns: size.columns, rows: size.rows, cellWidth: size.cell_width_px,
      cellHeight: size.cell_height_px)
  }

  func shellLaunch(running command: String) throws -> ShellLaunch {
    var launch = launch
    launch.command = command
    return try XCTUnwrap(launch.withGhosttyLaunch(in: Ghostty.shared.app) { ShellLaunch($0) })
  }

  func type(_ text: String) { ghostty_surface_text(surface, text, UInt(text.utf8.count)) }

  func text(scrollback: Bool) -> String {
    surface.flatMap {
      ghosttyText(of: $0, in: scrollback ? GHOSTTY_POINT_SCREEN : GHOSTTY_POINT_VIEWPORT)
    }
      ?? ""
  }

  func clear() { perform("clear_screen") }
  func reset() { perform("reset") }

  func close() {
    surface.map(ghostty_surface_free)
    surface = nil
  }

  func shrink() {
    let size = ghostty_surface_size(surface)
    ghostty_surface_set_size(surface, size.width_px / 2, size.height_px / 2)
  }

  func setVisible(_ isVisible: Bool) { ghostty_surface_set_occlusion(surface, isVisible) }

  func setColorScheme(_ scheme: TerminalSettings.ColorScheme) {
    ghostty_surface_set_color_scheme(
      surface, scheme == .dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
  }

  func reloadConfig() { StandaloneGhostty.shared.reloadConfig() }

  fileprivate func record(_ event: HostedTerminal.Event) { reported.append(event) }

  private func perform(_ action: String) {
    _ = ghostty_surface_binding_action(surface, action, UInt(action.utf8.count))
  }
}

/// 製品の `Ghostty.shared` は、外部の端末画面だけを扱い、出力によるタイトルと作業フォルダーを捨てる。
private final class StandaloneGhostty {
  nonisolated(unsafe) static let shared = StandaloneGhostty()

  private let app: ghostty_app_t

  private init() {
    var runtime = ghostty_runtime_config_s()
    runtime.wakeup_cb = { _ in
      DispatchQueue.main.async { ghostty_app_tick(StandaloneGhostty.shared.app) }
    }
    runtime.action_cb = { _, target, action in
      StandaloneGhostty.shared.handle(action, for: target)
    }
    runtime.read_clipboard_cb = { _, _, _, _, _, _ in GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
    runtime.confirm_read_clipboard_cb = { _, _, _, _ in }
    runtime.write_clipboard_cb = { _, _, _, _, _ in }
    runtime.close_surface_cb = { _, _ in }
    app = ghostty_app_new(&runtime, Ghostty.shared.config)
  }

  func reloadConfig() { ghostty_app_update_config(app, Ghostty.shared.config) }

  func open(
    _ launch: TerminalLaunch, in view: NSView, for shell: GhosttyShell
  ) -> ghostty_surface_t? {
    reloadConfig()
    var strings: [UnsafeMutablePointer<CChar>?] = []
    defer { strings.forEach { free($0) } }
    func retain(_ string: String) -> UnsafePointer<CChar>? {
      strings.append(strdup(string))
      return strings[strings.count - 1].map { UnsafePointer($0) }
    }
    var config = ghostty_surface_config_new()
    config.platform_tag = GHOSTTY_PLATFORM_MACOS
    config.platform.macos.nsview = Unmanaged.passUnretained(view).toOpaque()
    config.userdata = Unmanaged.passUnretained(shell).toOpaque()
    config.scale_factor = 2
    config.working_directory = retain(launch.cwd)
    config.command = launch.command.flatMap(retain)
    var variables = launch.env.map {
      ghostty_env_var_s(key: retain($0.key), value: retain($0.value))
    }
    return variables.withUnsafeMutableBufferPointer {
      config.env_vars = $0.baseAddress
      config.env_var_count = $0.count
      return ghostty_surface_new(app, &config)
    }
  }

  private func handle(_ action: ghostty_action_s, for target: ghostty_target_s) -> Bool {
    guard target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface
    else { return false }
    switch action.tag {
    case GHOSTTY_ACTION_SET_TITLE:
      guard let title = action.action.set_title.title else { return true }
      shell(of: surface)?.record(.title(String(cString: title)))
    case GHOSTTY_ACTION_PWD:
      guard let folder = action.action.pwd.pwd else { return true }
      shell(of: surface)?.record(.workingDirectory(String(cString: folder)))
    case GHOSTTY_ACTION_RELOAD_CONFIG:
      ghostty_surface_update_config(surface, Ghostty.shared.config)
    default: return false
    }
    return true
  }

  // surface の解放は GhosttyShell の deinit の中で終わりを待つので、描画のスレッドから呼ぶと、解放中のものを取り出す。
  private func shell(of surface: ghostty_surface_t) -> GhosttyShell? {
    dispatchPrecondition(condition: .onQueue(.main))
    return ghostty_surface_userdata(surface).map {
      Unmanaged<GhosttyShell>.fromOpaque($0).takeUnretainedValue()
    }
  }
}

func ghosttyText(of surface: ghostty_surface_t, in tag: ghostty_point_tag_e) -> String? {
  let selection = ghostty_selection_s(
    top_left: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
    bottom_right: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
    rectangle: false)
  var text = ghostty_text_s()
  guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
  defer { ghostty_surface_free_text(surface, &text) }
  return String(
    bytes: UnsafeRawBufferPointer(start: text.text, count: Int(text.text_len)), encoding: .utf8)
}
