import GhosttyVt
import OrbeTerminalCore

final class TerminalScreen {
  enum Event: Equatable {
    case reply([UInt8])
    case title(String)
    case workingDirectory(String)
    case synchronizedOutput(Bool)
  }

  struct Failure: Error {
    let result: GhosttyResult
  }

  private static let unfinishedSequenceLimit = 1024 * 1024

  let terminal: GhosttyTerminal
  var onEvent: ((Event) -> Void)?
  var onOutput: ((UnsafeRawBufferPointer) -> Void)? {
    didSet { receiving = Receiving(unfinishedSequence) }
  }
  var receiving = Receiving.text
  private(set) var size: TerminalSize
  private(set) var settings: TerminalSettings
  var versionReply: HeapString?
  private var title = TerminalTitle()

  init(
    size: TerminalSize, launchSettings: TerminalLaunchSettings, settings: TerminalSettings,
    workingDirectory: String?
  ) throws(Failure) {
    var created: GhosttyTerminal?
    let result = ghostty_terminal_new(nil, &created, size.columns, size.rows)
    guard result == GHOSTTY_SUCCESS, let created else { throw Failure(result: result) }
    terminal = created
    self.size = size
    self.settings = settings
    ghostty_terminal_set(
      terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())
    observeOutput()
    answerQueries()
    apply(launchSettings)
    apply(settings)
    set(GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_FILE, to: true)
    set(GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_SHARED_MEM, to: true)
    set(GHOSTTY_TERMINAL_OPT_PROMPT_REDRAW, to: GHOSTTY_TERMINAL_PROMPT_REDRAW_FULL)
    set(GHOSTTY_TERMINAL_OPT_PWD_LOCAL_ONLY, to: true)
    set(GHOSTTY_TERMINAL_OPT_CLIPBOARD_EXTERNAL, to: true)
    set(GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, to: Self.unfinishedSequenceLimit)
    if let url = workingDirectory.flatMap(WorkingDirectoryURL.make) {
      set(GHOSTTY_TERMINAL_OPT_PWD, toText: url)
    }
    setVisible(false)
    try resize(size)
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
    set(GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, to: GhosttyColorRgb(settings.foreground))
    set(GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, to: GhosttyColorRgb(settings.background))
    set(GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, to: settings.cursorColor.map(GhosttyColorRgb.init))
    _ = settings.palette.map(GhosttyColorRgb.init).withUnsafeBufferPointer {
      ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, $0.baseAddress)
    }
    set(
      GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_STYLE,
      to: GhosttyTerminalCursorStyle(settings.cursorStyle))
    set(GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK, to: settings.cursorBlink != .steady)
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

  func endSynchronizedOutput() {
    set(
      GHOSTTY_TERMINAL_OPT_MODE,
      to: GhosttyTerminalModeConfig(mode: ghostty_mode_new(2026, false), value: false))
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
  }

  private var workingDirectory: [UInt8] {
    WorkingDirectoryURL.path(of: bytes(GHOSTTY_TERMINAL_DATA_PWD))
  }

  private func titleChanged() {
    let shown = title.report(
      title: bytes(GHOSTTY_TERMINAL_DATA_TITLE), workingDirectory: workingDirectory)
    if let shown { onEvent?(.title(shown)) }
  }

  private func workingDirectoryChanged() {
    let path = workingDirectory
    onEvent?(.workingDirectory(String(repairing: path)))
    if let shown = title.report(workingDirectory: path) { onEvent?(.title(shown)) }
  }

  private func bytes(_ data: GhosttyTerminalData) -> [UInt8] {
    var value = GhosttyString()
    ghostty_terminal_get(terminal, data, &value)
    return Array(UnsafeBufferPointer(start: value.ptr, count: value.len))
  }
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
