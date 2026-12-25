import Foundation
import OrbeEditorCore

struct ClipboardCopy: Equatable {
  var text: String
  var entireLine: Bool
  var range: NSRange?
  var pieces: [String]?
}

enum ClipboardText {
  static func copy(_ cursors: CursorList, _ text: TextRope, lineBreak: LineBreak) -> ClipboardCopy {
    let selections = cursors.all.map(\.selection).sorted {
      $0.location != $1.location ? $0.location < $1.location : NSMaxRange($0) < NSMaxRange($1)
    }
    var pieces: [String] = []
    var ranges: [NSRange] = []
    var previousRow: Int?
    for selection in selections {
      let row = text.row(containing: selection.location)
      defer { previousRow = row }
      guard selection.length == 0 else {
        pieces.append(text.substring(selection))
        ranges.append(selection)
        continue
      }
      guard row != previousRow else { continue }
      let range = NSRange(
        location: text.lineStart(row), length: text.lineEnd(row) - text.lineStart(row))
      let line = text.substring(range)
      pieces.append(row == text.lineCount - 1 ? line + lineBreak.string : line)
      ranges.append(range)
    }
    return ClipboardCopy(
      text: pieces.count == 1 ? pieces[0] : pieces.joined(separator: lineBreak.string),
      entireLine: selections.count == 1 && selections[0].length == 0,
      range: ranges.count == 1 ? ranges[0] : nil, pieces: pieces.count > 1 ? pieces : nil)
  }

  static func distribution(
    _ string: String, pieces: [String]?, entireLine: Bool, cursors count: Int
  ) -> [String]? {
    guard count > 1 else { return nil }
    if let pieces, pieces.count == count { return pieces }
    guard !entireLine else { return nil }
    var units = Array(string.utf16)
    if units.last == 0x0A { units.removeLast() }
    if units.last == 0x0D { units.removeLast() }
    var lines: [String] = []
    var start = 0
    var index = 0
    while index < units.count {
      let unit = units[index]
      guard unit == 0x0A || unit == 0x0D else {
        index += 1
        continue
      }
      lines.append(String(decoding: units[start..<index], as: UTF16.self))
      index += unit == 0x0D && index + 1 < units.count && units[index + 1] == 0x0A ? 2 : 1
      start = index
    }
    lines.append(String(decoding: units[start...], as: UTF16.self))
    return lines.count == count ? lines : nil
  }

  static func cutRange(_ cursor: Cursor, _ text: TextRope) -> NSRange {
    guard cursor.selection.length == 0 else { return cursor.selection }
    let row = text.row(containing: cursor.position)
    let start = text.lineStart(row)
    if row + 1 < text.lineCount {
      return NSRange(location: start, length: text.lineStart(row + 1) - start)
    }
    guard row > 0 else { return NSRange(location: start, length: text.length - start) }
    let from = NSMaxRange(text.contentRange(ofRow: row - 1))
    return NSRange(location: from, length: text.length - from)
  }

  static func pastesAboveLine(
    _ units: ContiguousArray<UInt16>, entireLine: Bool, _ cursors: CursorList
  )
    -> Bool
  {
    entireLine && cursors.all.allSatisfy { $0.selection.length == 0 }
      && units.firstIndex(of: 0x0A) == units.count - 1
  }
}
