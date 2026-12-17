import Foundation
import OrbeEditorCore

/// ツール差分（`oldText` → `newText`）の入力上限と追加・削除行数を求める純関数群。
/// 表示用の行差分生成（`HarnessDiffBuilder`）と引き継ぎ文脈の抽出（`HarnessHandoffContext`）が同じ上限を共有する。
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

  /// 追加・削除行数。入力が上限を超える場合は `nil`（不正確な部分値を返さない）。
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

  /// 末尾改行の直後を空行に数えない行数（新規ファイルの追加行数）。
  static func lineCount(of text: String) -> Int {
    let utf8 = text.utf8
    guard !utf8.isEmpty else { return 0 }
    let newlines = utf8.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    return utf8.last == 0x0A ? newlines : newlines + 1
  }
}
