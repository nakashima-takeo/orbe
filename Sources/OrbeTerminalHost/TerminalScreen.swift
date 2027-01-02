import GhosttyVt
import OrbeTerminalCore
import OrbeTerminalWire

final class TerminalScreen {
  enum Event: Equatable {
    case reply([UInt8])
    case title(String)
    case workingDirectory(String)
    case synchronizedOutput(Bool)
    case programStatus(ProgramStatus)
    case commandEnd
  }

  struct Failure: Error {
    let result: GhosttyResult
  }

  static let unfinishedSequenceLimit = 1024 * 1024
  private static let synchronizedOutput = ghostty_mode_new(2026, false)
  private static let mouseInUTF8 = ghostty_mode_new(1005, false)
  private static let mouseInPixels = ghostty_mode_new(1016, false)
  private static let alternateScroll = ghostty_mode_new(1007, false)

  let terminal: GhosttyTerminal
  var onEvent: ((Event) -> Void)?
  var onOutput: ((UnsafeRawBufferPointer) -> Void)? {
    didSet { receiving = Receiving(unfinishedSequence) }
  }
  var receiving = Receiving.text
  private(set) var size: TerminalSize
  let launchSettings: TerminalLaunchSettings
  private(set) var settings: TerminalSettings
  var versionReply: HeapString?
  var title = TerminalTitle()

  convenience init(
    size: TerminalSize, launchSettings: TerminalLaunchSettings, settings: TerminalSettings,
    workingDirectory: String?
  ) throws(Failure) {
    var created: GhosttyTerminal?
    let result = ghostty_terminal_new(nil, &created, size.columns, size.rows)
    guard result == GHOSTTY_SUCCESS, let created else { throw Failure(result: result) }
    self.init(created, size: size, launchSettings: launchSettings, settings: settings)
    apply(launchSettings)
    applyAppearance(settings)
    set(GHOSTTY_TERMINAL_OPT_PROMPT_REDRAW, to: GHOSTTY_TERMINAL_PROMPT_REDRAW_FULL)
    set(GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, to: Self.unfinishedSequenceLimit)
    if let workingDirectory { setWorkingDirectory(workingDirectory) }
    try resize(size)
  }

  // ここで設定するのは、ghostty の snapshot に入らないものだけ。入るものまで設定し直すと、引き継いだ端末で、プログラムが変えた状態が消える。
  init(
    _ terminal: GhosttyTerminal, size: TerminalSize, launchSettings: TerminalLaunchSettings,
    settings: TerminalSettings
  ) {
    self.terminal = terminal
    self.size = size
    self.launchSettings = launchSettings
    self.settings = settings
    ghostty_terminal_set(
      terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())
    observeOutput()
    answerQueries()
    applyPermissions(settings)
    set(GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_FILE, to: true)
    set(GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_SHARED_MEM, to: true)
    set(GHOSTTY_TERMINAL_OPT_PWD_LOCAL_ONLY, to: true)
    set(GHOSTTY_TERMINAL_OPT_CLIPBOARD_EXTERNAL, to: true)
    setVisible(false)
  }

  deinit {
    ghostty_terminal_free(terminal)
  }

  func resize(_ size: TerminalSize) throws(Failure) {
    let result = ghostty_terminal_resize(
      terminal, size.columns, size.rows, size.cellWidth, size.cellHeight)
    guard result == GHOSTTY_SUCCESS else { throw Failure(result: result) }
    self.size = size
  }

  func apply(_ settings: TerminalSettings) {
    self.settings = settings
    applyAppearance(settings)
    applyPermissions(settings)
  }

  private func applyAppearance(_ settings: TerminalSettings) {
    set(GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, to: GhosttyColorRgb(settings.foreground))
    set(GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, to: GhosttyColorRgb(settings.background))
    set(GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, to: settings.cursorColor.map(GhosttyColorRgb.init))
    _ = settings.palette.map(GhosttyColorRgb.init).withUnsafeBufferPointer {
      ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, $0.baseAddress)
    }
    set(
      GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_STYLE,
      to: GhosttyTerminalCursorStyle(settings.cursorStyle))
    set(GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK, to: settings.blinksCursor)
  }

  private func applyPermissions(_ settings: TerminalSettings) {
    set(GHOSTTY_TERMINAL_OPT_CURSOR_BLINK_IGNORE_MODE, to: settings.cursorBlink != .unset)
    set(GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, to: settings.imageStorageLimit)
    set(
      GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_TEMP_FILE, toText: settings.imageTemporaryDirectory)
    set(GHOSTTY_TERMINAL_OPT_TITLE_REPORT, to: settings.reportsTitle)
    set(GHOSTTY_TERMINAL_OPT_XT_CHECKSUM_REPORT, to: settings.reportsChecksum)
    set(GHOSTTY_TERMINAL_OPT_XT_CHECKSUM_EXTENSION, to: settings.checksumExtension)
  }

  func setVisible(_ isVisible: Bool) {
    set(GHOSTTY_TERMINAL_OPT_VISIBLE, to: isVisible)
  }

  func clear() {
    ghostty_terminal_clear_screen(terminal)
  }

  func reset() {
    ghostty_terminal_reset(terminal)
  }

  var isSynchronizingOutput: Bool { isEnabled(Self.synchronizedOutput) }
  var isReportingMouseInUTF8: Bool { isEnabled(Self.mouseInUTF8) }
  var isReportingMouseInPixels: Bool { isEnabled(Self.mouseInPixels) }

  // 描画の部品が、スクロールを ↑・↓ に変えて書く条件。
  var scrollsWithArrows: Bool {
    var isReportingMouse = false
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &isReportingMouse)
    return isAlternate && !isReportingMouse && isEnabled(Self.alternateScroll)
  }

  func isEnabled(_ mode: GhosttyMode) -> Bool {
    var mode = GhosttyTerminalModeConfig(mode: mode, value: false)
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &mode)
    return mode.value
  }

  var isAlternate: Bool {
    var active = GHOSTTY_TERMINAL_SCREEN_PRIMARY
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &active)
    return active == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
  }

  var isAtPrompt: Bool {
    var isAtPrompt = false
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_AT_PROMPT, &isAtPrompt)
    return isAtPrompt
  }

  func endSynchronizedOutput() {
    set(
      GHOSTTY_TERMINAL_OPT_MODE,
      to: GhosttyTerminalModeConfig(mode: Self.synchronizedOutput, value: false))
  }

  func setWorkingDirectory(_ path: String) {
    guard let url = WorkingDirectoryURL.make(path: path) else { return }
    set(GHOSTTY_TERMINAL_OPT_PWD, toText: url)
  }

  static func from(_ userdata: UnsafeMutableRawPointer?) -> TerminalScreen {
    Unmanaged<TerminalScreen>.fromOpaque(userdata!).takeUnretainedValue()
  }

  func set<Value: BitwiseCopyable>(_ option: GhosttyTerminalOption, to value: Value?) {
    guard let value else {
      ghostty_terminal_set(terminal, option, nil)
      return
    }
    _ = withUnsafePointer(to: value) { ghostty_terminal_set(terminal, option, $0) }
  }

  func set(_ option: GhosttyTerminalOption, toText text: String) {
    var text = text
    text.withUTF8 {
      set(option, to: GhosttyString(ptr: $0.baseAddress, len: $0.count))
    }
  }

  func set<Function>(_ option: GhosttyTerminalOption, toFunction function: Function) {
    ghostty_terminal_set(terminal, option, unsafeBitCast(function, to: UnsafeRawPointer.self))
  }

  private func apply(_ settings: TerminalLaunchSettings) {
    set(GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, to: settings.scrollbackByteLimit)
    set(GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, to: settings.scrollbackLineLimit)
    set(
      GHOSTTY_TERMINAL_OPT_MODE_DEFAULT,
      to: GhosttyTerminalModeConfig(
        mode: ghostty_mode_new(2027, false), value: settings.graphemeWidth == .unicode))
  }

  private func observeOutput() {
    let write: GhosttyTerminalWritePtyFn = { _, userdata, data, count in
      TerminalScreen.from(userdata).onEvent?(
        .reply(Array(UnsafeBufferPointer(start: data, count: count))))
    }
    set(GHOSTTY_TERMINAL_OPT_WRITE_PTY, toFunction: write)
    let hold: GhosttyTerminalRenderHoldFn = { _, userdata, isHeld in
      TerminalScreen.from(userdata).onEvent?(.synchronizedOutput(isHeld))
    }
    set(GHOSTTY_TERMINAL_OPT_RENDER_HOLD, toFunction: hold)
    let title: GhosttyTerminalTitleChangedFn = { _, userdata in
      TerminalScreen.from(userdata).titleChanged()
    }
    set(GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, toFunction: title)
    let workingDirectory: GhosttyTerminalPwdChangedFn = { _, userdata in
      TerminalScreen.from(userdata).workingDirectoryChanged()
    }
    set(GHOSTTY_TERMINAL_OPT_PWD_CHANGED, toFunction: workingDirectory)
    observeProgramStatus()
  }

  private var workingDirectory: [UInt8]? {
    WorkingDirectoryURL.path(of: bytes(GHOSTTY_TERMINAL_DATA_PWD))
  }

  private func titleChanged() {
    let shown = title.report(
      title: bytes(GHOSTTY_TERMINAL_DATA_TITLE), workingDirectory: workingDirectory ?? [])
    if let shown { onEvent?(.title(shown)) }
  }

  private func workingDirectoryChanged() {
    guard let path = workingDirectory else { return }
    onEvent?(.workingDirectory(String(repairing: path)))
    if let shown = title.report(workingDirectory: path) { onEvent?(.title(shown)) }
  }

  private func bytes(_ data: GhosttyTerminalData) -> [UInt8] {
    var value = GhosttyString()
    ghostty_terminal_get(terminal, data, &value)
    return Array(UnsafeBufferPointer(start: value.ptr, count: value.len))
  }
}

extension TerminalSettings {
  var blinksCursor: Bool { cursorBlink != .steady }
}

extension GhosttyColorRgb {
  fileprivate init(_ color: TerminalSettings.Color) {
    self.init(r: color.red, g: color.green, b: color.blue)
  }
}

extension GhosttyTerminalCursorStyle {
  fileprivate init(_ style: TerminalSettings.CursorStyle) {
    self =
      switch style {
      case .bar: GHOSTTY_TERMINAL_CURSOR_STYLE_BAR
      case .block: GHOSTTY_TERMINAL_CURSOR_STYLE_BLOCK
      case .underline: GHOSTTY_TERMINAL_CURSOR_STYLE_UNDERLINE
      case .hollowBlock: GHOSTTY_TERMINAL_CURSOR_STYLE_BLOCK_HOLLOW
      }
  }
}
