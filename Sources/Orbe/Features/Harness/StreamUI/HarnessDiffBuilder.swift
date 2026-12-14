import Foundation
import OrbeEditorCore

enum HarnessDiffRow: Equatable, Sendable {
  case context(lineNumber: Int, text: String)
  case added(lineNumber: Int, text: String)
  case removed(lineNumber: Int, text: String)
  case hunkSeparator(skippedLines: Int)
}

struct HarnessDiffResult: Equatable, Sendable {
  let rows: [HarnessDiffRow]
  let addedCount: Int
  let removedCount: Int
  let truncatedRowCount: Int
  let isInputTooLarge: Bool

  init(
    rows: [HarnessDiffRow],
    addedCount: Int,
    removedCount: Int,
    truncatedRowCount: Int,
    isInputTooLarge: Bool = false
  ) {
    self.rows = rows
    self.addedCount = addedCount
    self.removedCount = removedCount
    self.truncatedRowCount = truncatedRowCount
    self.isInputTooLarge = isInputTooLarge
  }

  static let empty = HarnessDiffResult(
    rows: [], addedCount: 0, removedCount: 0, truncatedRowCount: 0)
  static let inputTooLarge = HarnessDiffResult(
    rows: [], addedCount: 0, removedCount: 0, truncatedRowCount: 0, isInputTooLarge: true)
}

struct HarnessDiffCacheKey: Hashable {
  let oldText: String?
  let newText: String

  static func == (lhs: Self, rhs: Self) -> Bool {
    let oldMatches: Bool
    switch (lhs.oldText, rhs.oldText) {
    case (nil, nil):
      oldMatches = true
    case (let lhsOld?, let rhsOld?):
      oldMatches = lhsOld.utf8.elementsEqual(rhsOld.utf8)
    default:
      oldMatches = false
    }
    return oldMatches && lhs.newText.utf8.elementsEqual(rhs.newText.utf8)
  }

  func hash(into hasher: inout Hasher) {
    if let oldText {
      hasher.combine(true)
      Self.combineUTF8(oldText, into: &hasher)
    } else {
      hasher.combine(false)
    }
    Self.combineUTF8(newText, into: &hasher)
  }

  private static func combineUTF8(_ text: String, into hasher: inout Hasher) {
    let utf8 = text.utf8
    hasher.combine(utf8.count)
    let didHash =
      utf8.withContiguousStorageIfAvailable { buffer -> Bool in
        hasher.combine(bytes: UnsafeRawBufferPointer(buffer))
        return true
      } ?? false
    if !didHash {
      Array(utf8).withUnsafeBytes { hasher.combine(bytes: $0) }
    }
  }
}

/// `OrbeEditorCore.LineDiff` からハーネスログ展開用の行差分モデルを生成する純関数。
enum HarnessDiffBuilder {
  static let defaultContextLines = 2
  static let defaultMaxDisplayRows = 400
  static let maxInputBytes = 1 * 1024 * 1024
  static let maxInputLines = 20_000
  static let maxLineScalars = 2_000
  private static let editLimit = 2_000

  private struct LinesContext {
    let oldLines: [String]
    let newLines: [String]
    let contextLines: Int
    let hasTrailingSentinel: Bool
  }

  private struct RowCollector {
    let maxRows: Int
    var rows: [HarnessDiffRow] = []
    var truncatedCount = 0

    mutating func append(_ makeRow: () -> HarnessDiffRow) {
      if rows.count < maxRows {
        rows.append(makeRow())
      } else {
        truncatedCount += 1
      }
    }
  }

  static func build(
    oldText: String?,
    newText: String,
    contextLines: Int = defaultContextLines,
    maxDisplayRows: Int = defaultMaxDisplayRows
  ) -> HarnessDiffResult {
    let safeContext = max(0, contextLines)
    let safeMaxRows = max(0, maxDisplayRows)

    if isInputTooLarge(oldText: oldText, newText: newText) {
      return .inputTooLarge
    }

    guard let old = oldText else {
      return buildNewFile(newText: newText, maxDisplayRows: safeMaxRows)
    }
    if old.utf8.elementsEqual(newText.utf8) { return .empty }

    let hunks = LineDiff.hunks(base: old, current: TextRope(newText), limit: .edits(editLimit))
    guard !hunks.isEmpty else { return .empty }

    let totalAdded = hunks.reduce(0) { $0 + $1.newCount }
    let totalRemoved = hunks.reduce(0) { $0 + $1.oldCount }
    let ctx = LinesContext(
      oldLines: splitLines(old),
      newLines: splitLines(newText),
      contextLines: safeContext,
      hasTrailingSentinel: old.utf8.last == 0x0A || newText.utf8.last == 0x0A
    )

    var collector = RowCollector(maxRows: safeMaxRows)
    assembleRows(hunks: hunks, context: ctx, into: &collector)
    return HarnessDiffResult(
      rows: collector.rows,
      addedCount: totalAdded,
      removedCount: totalRemoved,
      truncatedRowCount: collector.truncatedCount
    )
  }

  static func sanitizeDiffLine(_ raw: String, maxScalars: Int = maxLineScalars) -> String {
    guard !raw.isEmpty else { return "" }
    var output = String.UnicodeScalarView()
    output.reserveCapacity(min(raw.utf8.count, maxScalars))
    var emitted = 0
    for scalar in raw.unicodeScalars {
      if shouldEscapeDiffScalar(scalar) {
        let escaped = formatEscapedScalar(scalar)
        let length = escaped.unicodeScalars.count
        if emitted + length > maxScalars {
          output.append("…")
          break
        }
        output.append(contentsOf: escaped.unicodeScalars)
        emitted += length
      } else {
        if emitted >= maxScalars {
          output.append("…")
          break
        }
        output.append(scalar)
        emitted += 1
      }
    }
    return String(output)
  }

  static func exceedsByteLimit(oldText: String?, newText: String) -> Bool {
    (oldText?.utf8.count ?? 0) + newText.utf8.count > maxInputBytes
  }

  private static func isInputTooLarge(oldText: String?, newText: String) -> Bool {
    if exceedsByteLimit(oldText: oldText, newText: newText) { return true }
    if let oldText, exceedsLineLimit(oldText) { return true }
    return exceedsLineLimit(newText)
  }

  private static func exceedsLineLimit(_ text: String) -> Bool {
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

  private static func buildNewFile(newText: String, maxDisplayRows: Int) -> HarnessDiffResult {
    guard !newText.isEmpty else { return .empty }
    var lines = splitLines(newText)
    if newText.utf8.last == 0x0A, lines.last?.isEmpty == true {
      lines.removeLast()
    }
    let displayCount = min(lines.count, maxDisplayRows)
    var rows: [HarnessDiffRow] = []
    rows.reserveCapacity(displayCount)
    for idx in 0..<displayCount {
      rows.append(.added(lineNumber: idx + 1, text: sanitizeDiffLine(lines[idx])))
    }
    return HarnessDiffResult(
      rows: rows,
      addedCount: lines.count,
      removedCount: 0,
      truncatedRowCount: lines.count - displayCount
    )
  }

  private static func assembleRows(
    hunks: [LineHunk],
    context: LinesContext,
    into collector: inout RowCollector
  ) {
    var prevOldEnd = 0
    var prevNewEnd = 0

    for (index, hunk) in hunks.enumerated() {
      let oldRange = hunk.oldLines
      let newRange = hunk.newLines
      if index == 0 {
        let leadStart = max(0, oldRange.lowerBound - context.contextLines)
        appendContext(
          oldStart: leadStart,
          newStart: newRange.lowerBound - (oldRange.lowerBound - leadStart),
          count: oldRange.lowerBound - leadStart,
          context: context, into: &collector
        )
      } else {
        appendInterHunkContext(
          prevEnd: (prevOldEnd, prevNewEnd),
          nextStart: (oldRange.lowerBound, newRange.lowerBound),
          context: context, into: &collector
        )
      }

      for oldIdx in oldRange where context.oldLines.indices.contains(oldIdx) {
        collector.append {
          .removed(lineNumber: oldIdx + 1, text: sanitizeDiffLine(context.oldLines[oldIdx]))
        }
      }
      for newIdx in newRange where context.newLines.indices.contains(newIdx) {
        collector.append {
          .added(lineNumber: newIdx + 1, text: sanitizeDiffLine(context.newLines[newIdx]))
        }
      }
      prevOldEnd = oldRange.upperBound
      prevNewEnd = newRange.upperBound
    }

    let trailingCount = min(
      context.contextLines,
      context.oldLines.count - prevOldEnd,
      context.newLines.count - prevNewEnd
    )
    appendContext(
      oldStart: prevOldEnd, newStart: prevNewEnd, count: max(0, trailingCount),
      context: context, into: &collector
    )
  }

  private static func appendInterHunkContext(
    prevEnd: (old: Int, new: Int),
    nextStart: (old: Int, new: Int),
    context: LinesContext,
    into collector: inout RowCollector
  ) {
    let gap = nextStart.old - prevEnd.old
    guard gap > 0 else { return }
    let margin = context.contextLines
    if gap <= margin * 2 {
      appendContext(
        oldStart: prevEnd.old, newStart: prevEnd.new, count: gap,
        context: context, into: &collector)
    } else {
      appendContext(
        oldStart: prevEnd.old, newStart: prevEnd.new, count: margin,
        context: context, into: &collector)
      collector.append { .hunkSeparator(skippedLines: gap - margin * 2) }
      appendContext(
        oldStart: nextStart.old - margin, newStart: nextStart.new - margin, count: margin,
        context: context, into: &collector
      )
    }
  }

  private static func appendContext(
    oldStart: Int,
    newStart: Int,
    count: Int,
    context: LinesContext,
    into collector: inout RowCollector
  ) {
    guard count > 0 else { return }
    for offset in 0..<count {
      let oldIdx = oldStart + offset
      let newIdx = newStart + offset
      guard context.oldLines.indices.contains(oldIdx),
        context.newLines.indices.contains(newIdx)
      else { break }
      if context.hasTrailingSentinel,
        oldIdx == context.oldLines.count - 1, newIdx == context.newLines.count - 1,
        context.oldLines[oldIdx].isEmpty, context.newLines[newIdx].isEmpty
      {
        continue
      }
      collector.append {
        .context(lineNumber: newIdx + 1, text: sanitizeDiffLine(context.newLines[newIdx]))
      }
    }
  }

  private static func splitLines(_ text: String) -> [String] {
    let utf8 = text.utf8
    var lines: [String] = []
    var lineStart = utf8.startIndex
    var index = lineStart
    while index < utf8.endIndex {
      if utf8[index] == 0x0A {
        var lineEnd = index
        if lineEnd > lineStart {
          let prev = utf8.index(before: lineEnd)
          if utf8[prev] == 0x0D { lineEnd = prev }
        }
        lines.append(String(text[lineStart..<lineEnd]))
        index = utf8.index(after: index)
        lineStart = index
      } else {
        index = utf8.index(after: index)
      }
    }
    lines.append(String(text[lineStart..<utf8.endIndex]))
    return lines
  }

  private static func shouldEscapeDiffScalar(_ scalar: UnicodeScalar) -> Bool {
    if HarnessTextSanitizer.isTagScalar(scalar) { return true }
    let value = scalar.value
    if scalar == "\r" || value == 0x0085 || value == 0x2028 || value == 0x2029 {
      return true
    }
    let props = scalar.properties
    if props.isBidiControl { return true }
    if props.generalCategory == .control, scalar != "\t" { return true }
    return false
  }

  private static func formatEscapedScalar(_ scalar: UnicodeScalar) -> String {
    let hex = String(scalar.value, radix: 16, uppercase: true)
    let padded = hex.count < 4 ? String(repeating: "0", count: 4 - hex.count) + hex : hex
    return "\\u{\(padded)}"
  }
}
