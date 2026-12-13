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

  static let empty = HarnessDiffResult(
    rows: [], addedCount: 0, removedCount: 0, truncatedRowCount: 0)
}

/// `OrbeEditorCore.LineDiff` からハーネスログ展開用の行差分モデルを生成する純関数。
enum HarnessDiffBuilder {
  static let defaultContextLines = 2
  static let defaultMaxDisplayRows = 400
  private static let editLimit = 2_000

  private struct LinesContext {
    let oldLines: [String]
    let newLines: [String]
    let contextLines: Int
    let hasTrailingSentinel: Bool
  }

  static func build(
    oldText: String?,
    newText: String,
    contextLines: Int = defaultContextLines,
    maxDisplayRows: Int = defaultMaxDisplayRows
  ) -> HarnessDiffResult {
    let safeContext = max(0, contextLines)
    let safeMaxRows = max(0, maxDisplayRows)

    guard let old = oldText else {
      return buildNewFile(newText: newText, maxDisplayRows: safeMaxRows)
    }
    if old == newText { return .empty }

    let hunks = LineDiff.hunks(base: old, current: TextRope(newText), limit: .edits(editLimit))
    guard !hunks.isEmpty else { return .empty }

    let totalAdded = hunks.reduce(0) { $0 + $1.newCount }
    let totalRemoved = hunks.reduce(0) { $0 + $1.oldCount }
    let ctx = LinesContext(
      oldLines: splitLines(old),
      newLines: splitLines(newText),
      contextLines: safeContext,
      hasTrailingSentinel: old.hasSuffix("\n") || newText.hasSuffix("\n")
    )

    let rows = assembleRows(hunks: hunks, context: ctx)
    return finalize(
      rows: rows,
      addedCount: totalAdded,
      removedCount: totalRemoved,
      maxDisplayRows: safeMaxRows
    )
  }

  private static func buildNewFile(newText: String, maxDisplayRows: Int) -> HarnessDiffResult {
    guard !newText.isEmpty else { return .empty }
    var lines = splitLines(newText)
    if newText.hasSuffix("\n"), lines.last?.isEmpty == true {
      lines.removeLast()
    }
    let rows = lines.enumerated().map { idx, text in
      HarnessDiffRow.added(lineNumber: idx + 1, text: text)
    }
    return finalize(
      rows: rows,
      addedCount: rows.count,
      removedCount: 0,
      maxDisplayRows: maxDisplayRows
    )
  }

  private static func assembleRows(
    hunks: [LineHunk],
    context: LinesContext
  ) -> [HarnessDiffRow] {
    var rows: [HarnessDiffRow] = []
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
          context: context, into: &rows
        )
      } else {
        appendInterHunkContext(
          prevEnd: (prevOldEnd, prevNewEnd),
          nextStart: (oldRange.lowerBound, newRange.lowerBound),
          context: context, into: &rows
        )
      }

      for oldIdx in oldRange where context.oldLines.indices.contains(oldIdx) {
        rows.append(.removed(lineNumber: oldIdx + 1, text: context.oldLines[oldIdx]))
      }
      for newIdx in newRange where context.newLines.indices.contains(newIdx) {
        rows.append(.added(lineNumber: newIdx + 1, text: context.newLines[newIdx]))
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
      context: context, into: &rows
    )
    return rows
  }

  private static func appendInterHunkContext(
    prevEnd: (old: Int, new: Int),
    nextStart: (old: Int, new: Int),
    context: LinesContext,
    into rows: inout [HarnessDiffRow]
  ) {
    let gap = nextStart.old - prevEnd.old
    guard gap > 0 else { return }
    let margin = context.contextLines
    if gap <= margin * 2 {
      appendContext(
        oldStart: prevEnd.old, newStart: prevEnd.new, count: gap, context: context, into: &rows)
    } else {
      appendContext(
        oldStart: prevEnd.old, newStart: prevEnd.new, count: margin, context: context, into: &rows)
      rows.append(.hunkSeparator(skippedLines: gap - margin * 2))
      appendContext(
        oldStart: nextStart.old - margin, newStart: nextStart.new - margin, count: margin,
        context: context, into: &rows
      )
    }
  }

  private static func appendContext(
    oldStart: Int,
    newStart: Int,
    count: Int,
    context: LinesContext,
    into rows: inout [HarnessDiffRow]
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
      rows.append(.context(lineNumber: newIdx + 1, text: context.newLines[newIdx]))
    }
  }

  private static func finalize(
    rows: [HarnessDiffRow],
    addedCount: Int,
    removedCount: Int,
    maxDisplayRows: Int
  ) -> HarnessDiffResult {
    if rows.count <= maxDisplayRows {
      return HarnessDiffResult(
        rows: rows, addedCount: addedCount, removedCount: removedCount, truncatedRowCount: 0)
    }
    return HarnessDiffResult(
      rows: Array(rows.prefix(maxDisplayRows)),
      addedCount: addedCount,
      removedCount: removedCount,
      truncatedRowCount: rows.count - maxDisplayRows
    )
  }

  private static func splitLines(_ text: String) -> [String] {
    text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  }
}
