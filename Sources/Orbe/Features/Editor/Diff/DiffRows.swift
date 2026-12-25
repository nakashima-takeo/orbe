import Foundation
import OrbeEditorCore

enum DiffRows {
  struct Side: Equatable {
    let lines: Int

    init(_ text: TextRope?) {
      lines = text?.lineCount ?? 0
    }

    var isAbsent: Bool { lines == 0 }
  }

  static func hunks(old: TextRope?, new: TextRope?, limit: LineDiff.Limit) -> [LineHunk] {
    if let old, let new { return LineDiff.hunks(old: old, new: new, limit: limit) }
    let (old, new) = (Side(old), Side(new))
    guard !old.isAbsent || !new.isAbsent else { return [] }
    return [LineHunk(old: 0..<old.lines, new: 0..<new.lines)]
  }

  static func comparison(old: TextRope?, new: TextRope?) -> LineComparison {
    guard let old, let new else {
      return LineComparison(hunks: hunks(old: old, new: new, limit: LineDiff.diff))
    }
    return LineComparison(old: old, new: new, for: .diff)
  }

  static func inline(
    _ lines: LineCorrespondence, new: Side, notes: Notes = Notes(), folds: [DiffFolds.Fold] = []
  ) -> SurfaceRows {
    let covered = notes.overrides.map { inlineLines(of: $0.range, lines) }
    let removedOverrides = resolve(notes.overrides, covered, side: .old)
    var spans = Spans(limit: new.lines)
    var runs: [Int: [InsertedLine]] = [:]
    var oldNext = 0
    var newNext = 0
    for blocks in lines.changes {
      let hunk = blocks.hunk
      if hunk.newLines.lowerBound > newNext { spans.add(newNext, otherNumber: oldNext + 1) }
      for block in blocks {
        switch block {
        case .pairs(let old, let new):
          spans.add(new.lowerBound, style: DiffStyle.modified, otherNumber: old.lowerBound + 1)
        case .remainder(let rest):
          if !rest.oldLines.isEmpty {
            runs[rest.newLines.lowerBound] = rest.oldLines.map { line in
              InsertedLine(
                line: line, style: DiffStyle.removed,
                markGroup: notes.commentable.index(of: line, .old),
                override: override(of: line, in: removedOverrides))
            }
          }
          if !rest.newLines.isEmpty { spans.add(rest.newLines.lowerBound, style: DiffStyle.added) }
        }
      }
      oldNext = hunk.oldLines.upperBound
      newNext = hunk.newLines.upperBound
    }
    if newNext < new.lines { spans.add(newNext, otherNumber: oldNext + 1) }
    var slots = Slots()
    for zone in notes.zones {
      let slot: Slot?
      switch zone.version {
      case .new: slot = zone.line < new.lines ? Slot(boundary: zone.line + 1, depth: 0) : nil
      case .old:
        switch row(ofOld: zone.line, lines.hunks(side: false)) {
        case .changed(let hunk, let k):
          slot = Slot(boundary: hunk.newLines.lowerBound, depth: k + 1)
        case .context(let line):
          slot = line < new.lines ? Slot(boundary: line + 1, depth: 0) : nil
        }
      }
      if let slot { slots.add(.zone(zone.zone), at: slot) }
    }
    return SurfaceRows(
      insertions: slots.insertions(runs: runs),
      spans: refine(
        spans.items, lines: new.lines, commentable: notes.commentable.ranges(.new),
        overrides: resolve(notes.overrides, covered, side: .new)),
      folds: folds.map(\.new))
  }

  static func side(
    _ lines: LineCorrespondence, old: Side, new: Side, notes: Notes = Notes(),
    folds: [DiffFolds.Fold] = []
  ) -> (left: SurfaceRows, right: SurfaceRows) {
    var left = (spans: Spans(limit: old.lines), runs: [Int: [InsertedLine]]())
    var right = (spans: Spans(limit: new.lines), runs: [Int: [InsertedLine]]())
    let pads = { (count: Int) in
      Array(repeating: InsertedLine(style: DiffStyle.pad), count: count)
    }
    for hunk in lines.hunks {
      let block = (old: hunk.oldLines, new: hunk.newLines)
      if !block.old.isEmpty { left.spans.add(block.old.lowerBound, style: DiffStyle.removed) }
      if !block.new.isEmpty { right.spans.add(block.new.lowerBound, style: DiffStyle.added) }
      let difference = block.new.count - block.old.count
      if difference > 0 {
        left.runs[block.old.upperBound] = pads(difference)
      } else if difference < 0 {
        right.runs[block.new.upperBound] = pads(-difference)
      }
      left.spans.add(block.old.upperBound)
      right.spans.add(block.new.upperBound)
    }
    let covered = notes.overrides.map { coveredLines(of: $0.range, lines) }
    var slots = (left: Slots(), right: Slots())
    for zone in notes.zones {
      guard let (own, other) = sideSlots(zone, lines.hunks, old: old, new: new) else { continue }
      switch zone.version {
      case .old:
        slots.left.add(.zone(zone.zone), at: own)
        slots.right.add(.gap(zone.zone), at: other)
      case .new:
        slots.right.add(.zone(zone.zone), at: own)
        slots.left.add(.gap(zone.zone), at: other)
      }
    }
    return (
      SurfaceRows(
        insertions: slots.left.insertions(runs: left.runs),
        spans: refine(
          left.spans.items, lines: old.lines, commentable: notes.commentable.ranges(.old),
          overrides: resolve(notes.overrides, covered, side: .old)),
        folds: folds.map(\.old)),
      SurfaceRows(
        insertions: slots.right.insertions(runs: right.runs),
        spans: refine(
          right.spans.items, lines: new.lines, commentable: notes.commentable.ranges(.new),
          overrides: resolve(notes.overrides, covered, side: .new)),
        folds: folds.map(\.new))
    )
  }

  static func oldLines(
    from top: LineRow, runs: [ClosedRange<Int>], count: Int, _ lines: LineCorrespondence
  ) -> [ClosedRange<Int>] {
    let count = max(0, count)
    guard !runs.isEmpty else {
      let start = anchor(at: top, lines, side: false).line
      return [start...(start + count)]
    }
    return runs.enumerated().map { index, run in
      let head = index == 0 && top.line >= run.lowerBound ? top : LineRow(line: run.lowerBound)
      let start = anchor(at: head, lines, side: false).line
      let end = anchor(at: LineRow(line: run.upperBound + 1), lines, side: false).line
      return start...max(start, min(end, start + count))
    }
  }

  struct Anchor: Equatable {
    let line: Int
    let added: Int
    var segment = 0
  }

  static func anchor(at top: LineRow, _ lines: LineCorrespondence, side: Bool) -> Anchor {
    var shift = 0
    for hunk in lines.hunks(side: side) {
      let (old, new) = (hunk.oldLines, hunk.newLines)
      if side {
        if top.line == new.upperBound, top.offset < 0, old.count > new.count {
          let pad = old.count - new.count + top.offset
          return Anchor(
            line: old.lowerBound + new.count + max(0, pad), added: 0,
            segment: pad >= 0 ? top.segment : 0)
        }
        if top.line < new.lowerBound { break }
        if top.line < new.upperBound {
          let row = top.line - new.lowerBound
          return row < old.count
            ? Anchor(line: old.lowerBound + row, added: 0, segment: top.segment)
            : Anchor(line: old.upperBound, added: row - new.count, segment: top.segment)
        }
      } else {
        if top.line < new.lowerBound { break }
        if top.line == new.lowerBound, top.offset < 0, !old.isEmpty {
          let row = old.count + top.offset
          return Anchor(
            line: old.lowerBound + max(0, row), added: 0, segment: row >= 0 ? top.segment : 0)
        }
        if top.line < new.upperBound {
          return Anchor(
            line: old.upperBound, added: top.line - new.upperBound, segment: top.segment)
        }
      }
      shift = old.upperBound - new.upperBound
    }
    let line = top.line + shift
    return Anchor(line: max(0, line), added: 0, segment: line >= 0 ? top.segment : 0)
  }

  static func lineRow(of anchor: Anchor, _ lines: LineCorrespondence, side: Bool) -> LineRow {
    let segment = anchor.segment
    var shift = 0
    for hunk in lines.hunks(side: side) {
      let (old, new) = (hunk.oldLines, hunk.newLines)
      if anchor.line < old.lowerBound { break }
      if anchor.line < old.upperBound {
        let row = anchor.line - old.lowerBound
        guard side else {
          return LineRow(line: new.lowerBound, offset: row - old.count, segment: segment)
        }
        return row < new.count
          ? LineRow(line: new.lowerBound + row, segment: segment)
          : LineRow(line: new.upperBound, offset: row - old.count, segment: segment)
      }
      if anchor.line == old.upperBound, anchor.added < 0, !new.isEmpty {
        let first = side ? new.lowerBound + min(old.count, new.count) : new.lowerBound
        let line = new.upperBound + anchor.added
        return line >= first ? LineRow(line: line, segment: segment) : LineRow(line: first)
      }
      shift = new.upperBound - old.upperBound
    }
    let line = anchor.line + shift
    return line >= 0 ? LineRow(line: line, segment: segment) : LineRow(line: 0)
  }

  struct Spans {
    let limit: Int
    private(set) var items: [LineSpan] = []

    init(limit: Int) {
      self.limit = limit
    }

    mutating func add(_ line: Int, style: Int? = nil, otherNumber: Int? = nil) {
      guard line < limit else { return }
      let span = LineSpan(line: line, style: style, otherNumber: otherNumber)
      if items.last?.line == line {
        items[items.count - 1] = span
      } else {
        items.append(span)
      }
    }
  }
}

extension LineCorrespondence {
  func hunks(side: Bool) -> [LineHunk] { side ? hunks : remainders }
}
