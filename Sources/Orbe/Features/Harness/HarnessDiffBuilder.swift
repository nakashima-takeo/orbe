import Foundation
import OrbeEditorCore

enum HarnessDiffRow: Equatable, Sendable {
  case context(lineNumber: Int, text: String)
  case added(lineNumber: Int, text: String)
  case removed(lineNumber: Int, text: String)
  case hunkSeparator(skippedLines: Int)

  var lineText: String? {
    switch self {
    case .added(_, let text), .removed(_, let text), .context(_, let text): text
    case .hunkSeparator: nil
    }
  }
}

struct HarnessDiffResult: Equatable, Sendable {
  let rows: [HarnessDiffRow]
  let addedCount: Int
  let removedCount: Int
  let truncatedRowCount: Int
  let hasTruncatedLine: Bool
  let isInputTooLarge: Bool

  init(
    rows: [HarnessDiffRow],
    addedCount: Int,
    removedCount: Int,
    truncatedRowCount: Int,
    hasTruncatedLine: Bool = false,
    isInputTooLarge: Bool = false
  ) {
    self.rows = rows
    self.addedCount = addedCount
    self.removedCount = removedCount
    self.truncatedRowCount = truncatedRowCount
    self.hasTruncatedLine = hasTruncatedLine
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

enum HarnessDiffBuilder {
  static let defaultContextLines = 2
  static let defaultMaxDisplayRows = 400
  static let maxLineScalars = 2_000

  private struct LinesContext {
    let oldLines: [String]
    let newLines: [String]
    let contextLines: Int
    let hasTrailingSentinel: Bool
  }

  private struct RowCollector {
    let maxRows: Int
    var remainingBytes: Int
    private(set) var rows: [HarnessDiffRow] = []
    private(set) var truncatedCount = 0
    private(set) var hasTruncatedLine = false

    init(maxRows: Int, maxBytes: Int) {
      self.maxRows = maxRows
      remainingBytes = maxBytes
    }

    mutating func append(line: String, as makeRow: (String) -> HarnessDiffRow) {
      guard hasRoomForRow else {
        truncatedCount += 1
        return
      }
      let display = HarnessDiffBuilder.displayLine(line)
      let bytes = display.text.utf8.count
      guard bytes <= remainingBytes else {
        truncatedCount += 1
        return
      }
      remainingBytes -= bytes
      hasTruncatedLine = hasTruncatedLine || display.isTruncated
      rows.append(makeRow(display.text))
    }

    mutating func appendSeparator(skippedLines: Int) {
      guard hasRoomForRow else {
        truncatedCount += 1
        return
      }
      rows.append(.hunkSeparator(skippedLines: skippedLines))
    }

    func result(addedCount: Int, removedCount: Int) -> HarnessDiffResult {
      HarnessDiffResult(
        rows: rows, addedCount: addedCount, removedCount: removedCount,
        truncatedRowCount: truncatedCount, hasTruncatedLine: hasTruncatedLine)
    }

    private var hasRoomForRow: Bool { truncatedCount == 0 && rows.count < maxRows }
  }

  static func build(
    oldText: String?,
    newText: String,
    contextLines: Int = defaultContextLines,
    maxDisplayRows: Int = defaultMaxDisplayRows,
    maxBytes: Int = .max,
    requiresExactChanges: Bool = false
  ) -> HarnessDiffResult {
    if HarnessDiffMetrics.isInputTooLarge(oldText: oldText, newText: newText) {
      return .inputTooLarge
    }

    var collector = RowCollector(maxRows: max(0, maxDisplayRows), maxBytes: max(0, maxBytes))
    guard let old = oldText else {
      return buildNewFile(newText: newText, into: &collector)
    }
    if old.utf8.elementsEqual(newText.utf8) { return .empty }

    let current = TextRope(newText)
    let limit = LineDiff.Limit.edits(HarnessDiffMetrics.editLimit)
    guard
      let hunks = requiresExactChanges
        ? LineDiff.exactHunks(base: old, current: current, limit: limit)
        : LineDiff.hunks(base: old, current: current, limit: limit)
    else { return .inputTooLarge }
    guard !hunks.isEmpty else { return .empty }

    let totalAdded = hunks.reduce(0) { $0 + $1.newCount }
    let totalRemoved = hunks.reduce(0) { $0 + $1.oldCount }
    let ctx = LinesContext(
      oldLines: splitLines(old),
      newLines: splitLines(newText),
      contextLines: max(0, contextLines),
      hasTrailingSentinel: old.utf8.last == 0x0A || newText.utf8.last == 0x0A
    )

    assembleRows(hunks: hunks, context: ctx, into: &collector)
    return collector.result(addedCount: totalAdded, removedCount: totalRemoved)
  }

  private static func displayLine(_ raw: String) -> (text: String, isTruncated: Bool) {
    guard !raw.isEmpty else { return ("", false) }
    var output = String.UnicodeScalarView()
    output.reserveCapacity(min(raw.utf8.count, maxLineScalars))
    var emitted = 0
    for scalar in raw.unicodeScalars {
      if HarnessTextSanitizer.isHiddenOrSpoofingScalar(scalar, mode: .multilineStrict) {
        let escaped = HarnessTextSanitizer.formatEscapedScalar(scalar)
        let length = escaped.unicodeScalars.count
        if emitted + length > maxLineScalars {
          output.append("…")
          return (String(output), true)
        }
        output.append(contentsOf: escaped.unicodeScalars)
        emitted += length
      } else {
        if emitted >= maxLineScalars {
          output.append("…")
          return (String(output), true)
        }
        output.append(scalar)
        emitted += 1
      }
    }
    return (String(output), false)
  }

  private static func buildNewFile(
    newText: String, into collector: inout RowCollector
  ) -> HarnessDiffResult {
    guard !newText.isEmpty else { return .empty }
    var lines = splitLines(newText)
    if newText.utf8.last == 0x0A, lines.last?.isEmpty == true {
      lines.removeLast()
    }
    for (index, line) in lines.enumerated() {
      collector.append(line: line) { .added(lineNumber: index + 1, text: $0) }
    }
    return collector.result(addedCount: lines.count, removedCount: 0)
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
        collector.append(line: context.oldLines[oldIdx]) {
          .removed(lineNumber: oldIdx + 1, text: $0)
        }
      }
      for newIdx in newRange where context.newLines.indices.contains(newIdx) {
        collector.append(line: context.newLines[newIdx]) {
          .added(lineNumber: newIdx + 1, text: $0)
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
      collector.appendSeparator(skippedLines: gap - margin * 2)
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
      collector.append(line: context.newLines[newIdx]) {
        .context(lineNumber: newIdx + 1, text: $0)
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
}
