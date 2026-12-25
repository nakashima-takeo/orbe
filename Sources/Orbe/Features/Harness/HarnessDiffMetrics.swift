import Foundation
import OrbeEditorCore

enum HarnessDiffMetrics {
  static let maxInputBytes = 1 * 1024 * 1024
  static let maxInputLines = 20_000
  static let editLimit = 2_000

  static func exceedsByteLimit(oldText: String?, newText: String) -> Bool {
    (oldText?.utf8.count ?? 0) + newText.utf8.count > maxInputBytes
  }

  static func exceedsLineLimit(_ text: String) -> Bool {
    let utf8 = text.utf8
    guard !utf8.isEmpty else { return false }
    var newlines = 0
    for byte in utf8 where byte == 0x0A {
      newlines += 1
      if newlines > maxInputLines { return true }
    }
    let lineCount = utf8.last == 0x0A ? newlines : newlines + 1
    return lineCount > maxInputLines
  }

  static func isInputTooLarge(oldText: String?, newText: String) -> Bool {
    if exceedsByteLimit(oldText: oldText, newText: newText) { return true }
    if let oldText, exceedsLineLimit(oldText) { return true }
    return exceedsLineLimit(newText)
  }

  static func lineCounts(oldText: String?, newText: String) -> (added: Int, removed: Int)? {
    guard !isInputTooLarge(oldText: oldText, newText: newText) else { return nil }
    guard let oldText else { return (lineCount(of: newText), 0) }
    if oldText.utf8.elementsEqual(newText.utf8) { return (0, 0) }
    let hunks = LineDiff.hunks(base: oldText, current: TextRope(newText), limit: .edits(editLimit))
    return (
      hunks.reduce(0) { $0 + $1.newCount },
      hunks.reduce(0) { $0 + $1.oldCount }
    )
  }

  static func lineCount(of text: String) -> Int {
    let utf8 = text.utf8
    guard !utf8.isEmpty else { return 0 }
    let newlines = utf8.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    return utf8.last == 0x0A ? newlines : newlines + 1
  }
}
