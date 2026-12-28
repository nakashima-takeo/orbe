import GhosttyVt
import OrbeTerminalCore

extension TerminalScreen {
  func encoded(as encoding: ScreenEncoding) -> [UInt8]? {
    switch encoding {
    case .snapshot: snapshot
    case .vt: vtSequences
    }
  }

  private var snapshot: [UInt8]? {
    allocated { ghostty_snapshot_encode_alloc(terminal, nil, $0, $1) }
  }

  private var vtSequences: [UInt8]? {
    guard let unfinished = unfinishedSequence else { return nil }
    var options = GhosttyFormatterTerminalOptions.sized
    options.emit = GHOSTTY_FORMATTER_FORMAT_VT
    options.unwrap = true
    options.extra.modes = true
    options.extra.scrolling_region = true
    options.extra.tabstops = true
    options.extra.keyboard = true
    options.extra.screen.cursor = true
    options.extra.screen.style = true
    options.extra.screen.hyperlink = true
    options.extra.screen.protection = true
    options.extra.screen.kitty_keyboard = true
    options.extra.screen.charsets = true
    guard let screen = formatted(options) else { return nil }
    return Array("\u{1b}c".utf8) + screen + unfinished
  }

  var unfinishedSequence: [UInt8]? {
    allocated { ghostty_terminal_continuation_alloc(terminal, nil, $0, $1) }
  }
}
