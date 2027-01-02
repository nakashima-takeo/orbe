import Foundation
import GhosttyVt

extension TerminalScreen {
  func text(scrollback: Bool) -> String {
    var options = GhosttyFormatterTerminalOptions.sized
    options.emit = GHOSTTY_FORMATTER_FORMAT_PLAIN
    options.unwrap = true
    options.trim = false
    return formatted(options, historyRows: scrollback ? nil : 0)
      .flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
  }

  func formatted(
    _ options: GhosttyFormatterTerminalOptions, historyRows: Int?
  ) -> [UInt8]? {
    guard let historyRows else { return formatted(options) }
    return withUnsafePointer(to: latestRows(history: historyRows)) {
      var options = options
      options.selection = $0
      return formatted(options)
    }
  }

  func formatted(_ options: GhosttyFormatterTerminalOptions) -> [UInt8]? {
    var formatter: GhosttyFormatter?
    guard ghostty_formatter_terminal_new(nil, &formatter, terminal, options) == GHOSTTY_SUCCESS
    else { return nil }
    defer { ghostty_formatter_free(formatter) }
    return allocated { ghostty_formatter_format_alloc(formatter, nil, $0, $1) }
  }

  func allocated(
    _ make: (UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, UnsafeMutablePointer<Int>)
      -> GhosttyResult
  ) -> [UInt8]? {
    var bytes: UnsafeMutablePointer<UInt8>?
    var count = 0
    guard make(&bytes, &count) == GHOSTTY_SUCCESS else { return nil }
    defer { ghostty_free(nil, bytes, count) }
    return Array(UnsafeBufferPointer(start: bytes, count: count))
  }

  var historyRows: Int {
    var rows = 0
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &rows)
    return rows
  }

  private func latestRows(history: Int) -> GhosttySelection {
    var columns: UInt16 = 0
    var total = 0
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLS, &columns)
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TOTAL_ROWS, &total)
    let historyRows = historyRows
    return GhosttySelection(
      size: MemoryLayout<GhosttySelection>.size,
      start: cell(column: 0, row: historyRows - min(max(0, history), historyRows)),
      end: cell(column: columns - 1, row: total - 1), rectangle: false)
  }

  private func cell(column: UInt16, row: Int) -> GhosttyGridRef {
    let point = GhosttyPoint(
      tag: GHOSTTY_POINT_TAG_SCREEN,
      value: GhosttyPointValue(coordinate: GhosttyPointCoordinate(x: column, y: UInt32(row))))
    var reference = GhosttyGridRef()
    reference.size = MemoryLayout<GhosttyGridRef>.size
    ghostty_terminal_grid_ref(terminal, point, &reference)
    return reference
  }
}

extension GhosttyFormatterTerminalOptions {
  static var sized: Self {
    var options = Self()
    options.size = MemoryLayout<Self>.size
    options.extra.size = MemoryLayout<GhosttyFormatterTerminalExtra>.size
    options.extra.screen.size = MemoryLayout<GhosttyFormatterScreenExtra>.size
    return options
  }
}
