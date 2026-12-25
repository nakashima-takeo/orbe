import Foundation
import OrbeEditorCore

extension RowLayout {
  func markSpot(atY y: Double, lineCount: Int) -> LeadingMarkSpot? {
    guard hasLeadingMarks else { return nil }
    switch item(atY: y) {
    case .line(let line, _):
      guard (0..<lineCount).contains(line) else { return nil }
      return spot(of: .document(line), lineCount: lineCount)
    case .block(let index):
      guard case .lines(let lines) = contents[index], !lines.isEmpty else { return nil }
      return spot(
        of: .inserted(block: index, line: inserted(atY: y, block: index).line), lineCount: lineCount
      )
    case .band:
      return nil
    }
  }

  func spot(of row: LeadingMarkRow, lineCount: Int) -> LeadingMarkSpot? {
    switch row {
    case .document(let line):
      guard (0..<lineCount).contains(line), let group = lineSpan(ofLine: line)?.markGroup else {
        return nil
      }
      return LeadingMarkSpot(row: row, line: .document(line), group: group)
    case .inserted(let block, let offset):
      guard block < contents.count, case .lines(let lines) = contents[block],
        lines.indices.contains(offset), let group = lines[offset].markGroup,
        let source = lines[offset].line
      else { return nil }
      return LeadingMarkSpot(row: row, line: .source(source), group: group)
    }
  }

  func extent(of row: LeadingMarkRow, scale: Double = 1) -> (top: Double, bottom: Double) {
    switch row {
    case .document(let line):
      return (
        y(ofLine: line, scale: scale),
        y(ofSegment: height(ofLine: line), line: line, scale: scale)
      )
    case .inserted(let block, let offset):
      let top =
        top(ofBlock: block, scale: scale)
        + Double(insertedHeight(before: offset, inBlock: block)) * lineHeight * scale
      return (top, top + Double(height(ofInserted: offset, inBlock: block)) * lineHeight * scale)
    }
  }

  func precedes(_ a: LeadingMarkRow, _ b: LeadingMarkRow) -> Bool { order(a) < order(b) }

  func contains(_ row: LeadingMarkRow, from first: LeadingMarkRow, to last: LeadingMarkRow) -> Bool
  {
    let key = order(row)
    return order(first) <= key && key <= order(last)
  }

  enum RowGroupKind {
    case leadingMark
    case numberSelect
  }

  func reach(from anchor: LeadingMarkSpot, towardY y: Double, lineCount: Int) -> LeadingMarkRow {
    reach(
      from: anchor.row, group: anchor.group, kind: .leadingMark, towardY: y, lineCount: lineCount)
  }

  func reach(
    from anchor: LeadingMarkRow, group anchorGroup: Int, kind: RowGroupKind, towardY y: Double,
    lineCount: Int
  ) -> LeadingMarkRow {
    let target = order(atY: y)
    let start = order(anchor)
    guard target != start else { return anchor }
    let down = start < target
    var piece = Piece(anchor)
    var last = anchor
    while let next = step(piece, down: down, lineCount: lineCount) {
      if down ? order(next.first) > target : order(next.last) < target { break }
      piece = next
      guard let group = group(of: next, kind: kind) else { continue }
      guard group == anchorGroup else { break }
      last = down ? next.lastRow(upTo: target) : next.firstRow(downTo: target)
    }
    return last
  }

  struct MarkOrder: Comparable {
    let line: Int
    let kind: Int
    let block: Int
    let row: Int

    static func < (a: MarkOrder, b: MarkOrder) -> Bool {
      (a.line, a.kind, a.block, a.row) < (b.line, b.kind, b.block, b.row)
    }
  }

  private func order(_ row: LeadingMarkRow) -> MarkOrder {
    switch row {
    case .document(let line): MarkOrder(line: line, kind: 1, block: 0, row: 0)
    case .inserted(let block, let offset):
      MarkOrder(line: boundaries[block], kind: 0, block: block, row: offset)
    }
  }

  private func order(atY y: Double) -> MarkOrder {
    switch item(atY: y) {
    case .line(let line, _):
      return order(.document(line))
    case .block(let index):
      return MarkOrder(
        line: boundaries[index], kind: 0, block: index, row: inserted(atY: y, block: index).line)
    case .band(let index):
      return order(.document(folds.starts[index]))
    }
  }

  private enum Piece {
    case lines(ClosedRange<Int>)
    case inserted(block: Int, line: Int)
    case block(Int)

    init(_ row: LeadingMarkRow) {
      switch row {
      case .document(let line): self = .lines(line...line)
      case .inserted(let block, let line): self = .inserted(block: block, line: line)
      }
    }

    var first: LeadingMarkRow {
      switch self {
      case .lines(let range): .document(range.lowerBound)
      case .inserted(let block, let line): .inserted(block: block, line: line)
      case .block(let block): .inserted(block: block, line: 0)
      }
    }

    var last: LeadingMarkRow {
      switch self {
      case .lines(let range): .document(range.upperBound)
      case .inserted(let block, let line): .inserted(block: block, line: line)
      case .block(let block): .inserted(block: block, line: 0)
      }
    }

    func lastRow(upTo target: MarkOrder) -> LeadingMarkRow {
      guard case .lines(let range) = self else { return last }
      let end = target.kind == 1 ? target.line : target.line - 1
      return .document(min(range.upperBound, max(range.lowerBound, end)))
    }

    func firstRow(downTo target: MarkOrder) -> LeadingMarkRow {
      guard case .lines(let range) = self else { return first }
      return .document(max(range.lowerBound, min(range.upperBound, target.line)))
    }
  }

  private func group(of piece: Piece, kind: RowGroupKind) -> Int? {
    switch (piece, kind) {
    case (.lines(let range), .leadingMark):
      lineSpan(ofLine: range.lowerBound)?.markGroup
    case (.lines(let range), .numberSelect):
      lineSpan(ofLine: range.lowerBound)?.numberSelectGroup
    case (.inserted(let block, let line), .leadingMark):
      if case .lines(let lines) = contents[block], lines[line].line != nil {
        lines[line].markGroup
      } else {
        nil
      }
    case (.inserted(let block, let line), .numberSelect):
      if case .lines(let lines) = contents[block], lines[line].line != nil {
        lines[line].numberSelectGroup
      } else {
        nil
      }
    case (.block, _):
      nil
    }
  }

  private func step(_ piece: Piece, down: Bool, lineCount: Int) -> Piece? {
    switch (piece, down) {
    case (.lines(let range), true):
      let index = blocks(above: range.upperBound)
      if index < count, boundaries[index] == range.upperBound + 1 { return head(ofBlock: index) }
      return range.upperBound + 1 < lineCount
        ? lines(from: range.upperBound + 1, down: true, lineCount) : nil
    case (.lines(let range), false):
      let index = blocks(above: range.lowerBound) - 1
      if index >= 0, boundaries[index] == range.lowerBound { return tail(ofBlock: index) }
      return range.lowerBound > 0 ? lines(from: range.lowerBound - 1, down: false, lineCount) : nil
    case (.inserted(let block, let line), true):
      if case .lines(let run) = contents[block], line + 1 < run.count {
        return .inserted(block: block, line: line + 1)
      }
      return after(block: block, lineCount)
    case (.inserted(let block, let line), false):
      if line > 0 { return .inserted(block: block, line: line - 1) }
      return before(block: block, lineCount)
    case (.block(let block), true): return after(block: block, lineCount)
    case (.block(let block), false): return before(block: block, lineCount)
    }
  }

  private func after(block: Int, _ lineCount: Int) -> Piece? {
    if block + 1 < count, boundaries[block + 1] == boundaries[block] {
      return head(ofBlock: block + 1)
    }
    let line = boundaries[block]
    return line < lineCount ? lines(from: line, down: true, lineCount) : nil
  }

  private func before(block: Int, _ lineCount: Int) -> Piece? {
    if block > 0, boundaries[block - 1] == boundaries[block] { return tail(ofBlock: block - 1) }
    let line = boundaries[block] - 1
    return line >= 0 && line < lineCount ? lines(from: line, down: false, lineCount) : nil
  }

  private func head(ofBlock block: Int) -> Piece {
    if case .lines(let run) = contents[block], !run.isEmpty {
      return .inserted(block: block, line: 0)
    }
    return .block(block)
  }

  private func tail(ofBlock block: Int) -> Piece {
    if case .lines(let run) = contents[block], !run.isEmpty {
      return .inserted(block: block, line: run.count - 1)
    }
    return .block(block)
  }

  private func lines(from line: Int, down: Bool, _ lineCount: Int) -> Piece {
    let index = span(containing: line)
    if down {
      let nextSpan =
        index.map { $0 + 1 < spans.count ? spans[$0 + 1].line : Int.max }
        ?? spans.first?.line ?? Int.max
      let nextBlock = blocks(above: line)
      let nextBoundary = nextBlock < count ? boundaries[nextBlock] : Int.max
      return .lines(line...min(lineCount - 1, nextSpan - 1, nextBoundary - 1))
    }
    let spanStart = index.map { spans[$0].line } ?? 0
    let previousBlock = blocks(above: line) - 1
    let previousBoundary = previousBlock >= 0 ? boundaries[previousBlock] : 0
    return .lines(max(0, spanStart, previousBoundary)...line)
  }
}

enum LeadingMarkRow: Equatable, Sendable {
  case document(Int)
  case inserted(block: Int, line: Int)
}

struct LeadingMarkSpot: Equatable, Sendable {
  var row: LeadingMarkRow
  var line: LeadingMarkLine
  var group: Int
}
