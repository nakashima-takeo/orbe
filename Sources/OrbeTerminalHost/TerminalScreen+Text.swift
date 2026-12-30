import Foundation
import GhosttyVt

extension TerminalScreen {
  func text(scrollback: Bool) -> String {
    if scrollback { return text(in: nil) }
    return withUnsafePointer(to: activeArea) { text(in: $0) }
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

  private func text(in selection: UnsafePointer<GhosttySelection>?) -> String {
    var options = GhosttyFormatterTerminalOptions.sized
    options.emit = GHOSTTY_FORMATTER_FORMAT_PLAIN
    options.unwrap = true
    options.trim = false
    options.selection = selection
    return formatted(options).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
  }

  private var activeArea: GhosttySelection {
    var columns: UInt16 = 0
    var rows: UInt16 = 0
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLS, &columns)
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ROWS, &rows)
    return GhosttySelection(
      size: MemoryLayout<GhosttySelection>.size, start: activeCell(column: 0, row: 0),
      end: activeCell(column: columns - 1, row: rows - 1), rectangle: false)
  }

  private func activeCell(column: UInt16, row: UInt16) -> GhosttyGridRef {
    let point = GhosttyPoint(
      tag: GHOSTTY_POINT_TAG_ACTIVE,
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
