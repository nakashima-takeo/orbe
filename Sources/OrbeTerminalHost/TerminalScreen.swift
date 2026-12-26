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

  let terminal: GhosttyTerminal
  var onEvent: ((Event) -> Void)?

  init(
    size: TerminalSize, launchSettings: TerminalLaunchSettings, settings: TerminalSettings,
    workingDirectory: String?
  ) throws(Failure) {
    var created: GhosttyTerminal?
    let result = ghostty_terminal_new(nil, &created, size.columns, size.rows)
    guard result == GHOSTTY_SUCCESS, let created else { throw Failure(result: result) }
    terminal = created
    ghostty_terminal_set(
      terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())
    observeOutput()
    setVisible(false)
    resize(size)
  }

  deinit {
    ghostty_terminal_free(terminal)
  }

  func process(_ output: UnsafeRawBufferPointer) {
    ghostty_terminal_vt_write(
      terminal, output.bindMemory(to: UInt8.self).baseAddress, output.count)
  }

  func resize(_ size: TerminalSize) {
    ghostty_terminal_resize(
      terminal, size.columns, size.rows, size.cellWidth, size.cellHeight)
  }

  func apply(_ settings: TerminalSettings) {
    fatalError("未実装")
  }

  func setVisible(_ isVisible: Bool) {
    var isVisible = isVisible
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_VISIBLE, &isVisible)
  }

  func clear() {
    ghostty_terminal_clear_screen(terminal)
  }

  func reset() {
    ghostty_terminal_reset(terminal)
  }

  func endSynchronizedOutput() {
    var mode = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2026, false), value: false)
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE, &mode)
  }

  func text(scrollback: Bool) -> String {
    fatalError("未実装")
  }

  private func observeOutput() {
    let write: GhosttyTerminalWritePtyFn = { _, userdata, data, count in
      TerminalScreen.from(userdata).onEvent?(
        .reply(Array(UnsafeBufferPointer(start: data, count: count))))
    }
    ghostty_terminal_set(
      terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(write, to: UnsafeRawPointer.self))
    let hold: GhosttyTerminalRenderHoldFn = { _, userdata, isHeld in
      TerminalScreen.from(userdata).onEvent?(.synchronizedOutput(isHeld))
    }
    ghostty_terminal_set(
      terminal, GHOSTTY_TERMINAL_OPT_RENDER_HOLD, unsafeBitCast(hold, to: UnsafeRawPointer.self))
  }

  private static func from(_ userdata: UnsafeMutableRawPointer?) -> TerminalScreen {
    Unmanaged<TerminalScreen>.fromOpaque(userdata!).takeUnretainedValue()
  }
}
