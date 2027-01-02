import AppKit
import GhosttyKit
import OrbeTerminalCore
import UniformTypeIdentifiers

final class Ghostty {
  nonisolated(unsafe) static let shared = Ghostty()

  nonisolated(unsafe) static var pasteboard: NSPasteboard = .general

  static let hostSettingsDidChange = Notification.Name("OrbeHostSettingsDidChange")

  let app: ghostty_app_t
  private(set) var config: ghostty_config_t
  private(set) var viewOnlyConfig: ghostty_config_t?

  private var appearanceObservation: NSKeyValueObservation?
  private var colorScheme = TerminalSettings.ColorScheme.light
  private var latestHostSettings: HostTerminalSettings?

  private final class WeakSurface {
    weak var surface: GhosttySurface?
    init(_ s: GhosttySurface) { surface = s }
  }
  nonisolated(unsafe) private var registry: [UnsafeMutableRawPointer: WeakSurface] = [:]

  private init() {
    if ghostty_init(UInt(min(CommandLine.argc, 1)), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
      fatalError("ghostty_init failed")
    }

    config = Config.load()

    var rt = ghostty_runtime_config_s()
    rt.userdata = nil
    rt.supports_selection_clipboard = false
    rt.wakeup_cb = { _ in
      DispatchQueue.main.async { Ghostty.shared.tick() }
    }
    rt.action_cb = { appPtr, target, action in
      Ghostty.shared.handleAction(appPtr, target, action)
    }
    rt.read_clipboard_cb = { userdata, location, state, mimes, mimesLen, list in
      guard location != GHOSTTY_CLIPBOARD_PRIMARY, let userdata,
        let surface = GhosttySurface.from(userdata).ptr
      else {
        return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
      }
      // 中クリックの貼り付けは、打鍵と違って待たせない。画面が戻る前に渡すと、複数行が 1 行ずつ実行される。
      guard GhosttySurface.from(userdata).inputs.passesScreenInput else {
        return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
      }
      let wantsText = (0..<mimesLen).contains { i in
        mimes?[i].map { strcmp($0, "text/plain") == 0 } ?? false
      }
      let text =
        if let held = HeldClipboard.current { held.text } else {
          Ghostty.pasteboard.string(forType: .string)
        }
      guard (wantsText && text != nil) || list else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
      Ghostty.completeClipboardRead(
        surface, state: state, text: wantsText ? text : nil, listsText: list && text != nil)
      return GHOSTTY_CLIPBOARD_READ_STARTED
    }
    rt.confirm_read_clipboard_cb = { userdata, confirm, state, request in
      guard let userdata, let surface = GhosttySurface.from(userdata).ptr else { return }
      guard request == GHOSTTY_CLIPBOARD_REQUEST_PASTE, let confirm else {
        ghostty_surface_deny_clipboard_request(surface, state)
        return
      }
      let c = confirm.pointee
      var payload = ghostty_clipboard_complete_s(
        contents: c.contents, contents_len: c.contents_len,
        available: c.available, available_len: c.available_len,
        confirmed: true, remember: false)
      ghostty_surface_complete_clipboard_request(surface, &payload, state)
    }
    rt.write_clipboard_cb = { _, _, contents, len, confirm in
      guard !confirm, let contents else { return }
      Ghostty.writeClipboard(
        UnsafeBufferPointer(start: contents, count: len), to: Ghostty.pasteboard)
    }
    rt.close_surface_cb = { userdata, _ in
      guard let userdata else { return }
      let surface = GhosttySurface.from(userdata)
      surface.hasRequestedClose = true
      DispatchQueue.main.async { [weak surface] in surface?.onEvent?(.closeRequested) }
    }

    guard let a = ghostty_app_new(&rt, config) else { fatalError("ghostty_app_new failed") }
    app = a
  }

  func tick() {
    ghostty_app_tick(app)
  }

  func reloadConfig() {
    let new = Config.load()
    ghostty_app_update_config(app, new)
    ghostty_config_free(config)
    config = new
    if let viewOnlyConfig { ghostty_config_free(viewOnlyConfig) }
    viewOnlyConfig = nil
    restoreViewOnlyConfig()
  }

  func updateConfig(of surface: ghostty_surface_t) {
    guard self.surface(for: surface)?.isViewOnly == true else {
      return ghostty_surface_update_config(surface, config)
    }
    let viewOnlyConfig = viewOnlyConfig ?? Config.viewOnly(config)
    self.viewOnlyConfig = viewOnlyConfig
    ghostty_surface_update_config(surface, viewOnlyConfig)
  }

  // ghostty_app_update_config は、すべての surface の設定を置き換える。
  func restoreViewOnlyConfig() {
    registry.values.forEach { $0.surface?.configDidChange() }
  }

  var configuredFontSize: Float {
    var points: Float = 0
    let key = "font-size"
    _ = ghostty_config_get(config, &points, key, UInt(key.utf8.count))
    return points
  }

  // 読み込んだままの config には、明暗のどちらの配色を使うかが入っていない。ghostty が知らせてくる設定を使う。
  var hostSettings: HostTerminalSettings {
    if appearanceObservation == nil { followSettings() }
    guard let latestHostSettings else { preconditionFailure("ghostty が設定を知らせない") }
    return latestHostSettings
  }

  func settingsDidChange(_ changed: ghostty_config_t) {
    guard appearanceObservation != nil else { return }
    let settings = HostTerminalSettings(changed, colorScheme: colorScheme)
    guard settings != latestHostSettings else { return }
    latestHostSettings = settings
    NotificationCenter.default.post(name: Self.hostSettingsDidChange, object: nil)
  }

  private func followSettings() {
    let application = NSApplication.shared
    appearanceObservation = application.observe(\.effectiveAppearance) { [weak self] observed, _ in
      self?.follow(observed.effectiveAppearance)
    }
    follow(application.effectiveAppearance)
    if latestHostSettings == nil {
      ghostty_app_update_config(app, config)
      restoreViewOnlyConfig()
    }
  }

  private func follow(_ appearance: NSAppearance) {
    let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    colorScheme = isDark ? .dark : .light
    let scheme = isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
    // アプリの明暗が変わると、各 surface は、そのときの自分の明暗を端末のプログラムへ知らせる。
    registry.keys.forEach { ghostty_surface_set_color_scheme($0, scheme) }
    ghostty_app_set_color_scheme(app, scheme)
  }

  private static func writeClipboard(
    _ contents: UnsafeBufferPointer<ghostty_clipboard_content_s>, to pasteboard: NSPasteboard
  ) {
    for content in contents {
      guard let mime = content.mime,
        let type = UTType(mimeType: String(cString: mime)),
        type.conforms(to: .plainText),
        !type.conforms(to: .utf16PlainText),
        let data = content.data,
        let text = String(
          bytes: UnsafeRawBufferPointer(start: data, count: content.len), encoding: .utf8)
      else { continue }
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
      HeldClipboard.current?.text = text
      return
    }
  }

  private static func completeClipboardRead(
    _ surface: ghostty_surface_t, state: UnsafeMutableRawPointer?, text: String?, listsText: Bool
  ) {
    shared.surface(for: surface)?.takeControlIfHandlingMouseButton()
    let mime = Array("text/plain".utf8CString)
    let data = Array((text ?? "").utf8CString)
    mime.withUnsafeBufferPointer { mime in
      data.withUnsafeBufferPointer { data in
        let contents: [ghostty_clipboard_content_s] =
          text == nil
          ? [] : [.init(mime: mime.baseAddress, data: data.baseAddress, len: data.count - 1)]
        let available: [UnsafePointer<CChar>?] = listsText ? [mime.baseAddress] : []
        contents.withUnsafeBufferPointer { contents in
          available.withUnsafeBufferPointer { available in
            var payload = ghostty_clipboard_complete_s(
              contents: contents.baseAddress, contents_len: contents.count,
              available: available.baseAddress, available_len: available.count,
              confirmed: false, remember: false)
            ghostty_surface_complete_clipboard_request(surface, &payload, state)
          }
        }
      }
    }
  }

  func register(_ ptr: ghostty_surface_t, as surface: GhosttySurface) {
    registry[ptr] = WeakSurface(surface)
  }

  func unregister(_ ptr: ghostty_surface_t) {
    registry.removeValue(forKey: ptr)
  }

  func surface(for ptr: ghostty_surface_t) -> GhosttySurface? {
    registry[ptr]?.surface
  }

  func view(for ptr: ghostty_surface_t) -> SurfaceView? {
    surface(for: ptr)?.view
  }
}
