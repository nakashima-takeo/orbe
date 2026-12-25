import Foundation
import OrbeEditorCore

struct MinimapCellInstance {
  var packed: UInt32
  var role: UInt32
}

final class MinimapCells {
  static let lines = 64
  static let capacity = 64

  struct Key: Equatable {
    var columns: Int
    var heads: Int
    var tabSize: Int
    var wrapWidth: Double?
    var cell: Double = 1
  }

  struct Chunk {
    let heads: MinimapHeads
    let cells: [MinimapCellInstance]
  }

  private struct Entry {
    let chunk: Chunk
    var used: UInt64
  }

  private var entries: [Int: Entry] = [:]
  private var key = Key(columns: 0, heads: 0, tabSize: 4)
  private var clock: UInt64 = 0
  private var seen: RowLayout?

  var cached: Set<Int> { Set(entries.keys) }

  func receive(_ edits: [RowEdit], rows: RowLayout) {
    defer { seen = rows }
    guard rows.wrapping != nil else { return receiveLines(edits) }
    guard !edits.isEmpty else { return }
    let structural = edits.contains { edit in
      guard !edit.rolesOnly else { return false }
      guard edit.inserted == edit.rows.count, let seen, seen.wrapping != nil else { return true }
      return [edit.rows.lowerBound, edit.rows.upperBound].contains {
        seen.height(before: $0) != rows.height(before: $0)
      }
    }
    if structural {
      let first = edits.map(\.rows.lowerBound).min()!
      let chunk = rows.height(before: first) / Self.lines
      entries = entries.filter { $0.key < chunk }
      return
    }
    for edit in edits {
      let first = rows.height(before: edit.rows.lowerBound) / Self.lines
      let last = max(first, (rows.height(before: edit.rows.upperBound) - 1) / Self.lines)
      entries = entries.filter { $0.key < first || $0.key > last }
    }
  }

  private func receiveLines(_ edits: [RowEdit]) {
    for edit in edits {
      let first = edit.rows.lowerBound / Self.lines
      if !edit.rolesOnly, edit.inserted != edit.rows.count {
        entries = entries.filter { $0.key < first }
      } else {
        let last = (max(edit.rows.lowerBound, edit.rows.upperBound - 1)) / Self.lines
        entries = entries.filter { $0.key < first || $0.key > last }
      }
    }
  }

  func beginFrame(_ key: Key) {
    guard key != self.key else { return }
    entries.removeAll()
    self.key = key
  }

  static func count(text: TextRope, rows: RowLayout) -> Int {
    rows.wrapping?.lines.height ?? text.lineCount
  }

  func chunk(_ index: Int, text: TextRope, roles: RoleRuns, rows: RowLayout) -> Chunk {
    clock += 1
    if let entry = entries[index] {
      entries[index]?.used = clock
      return entry.chunk
    }
    let end = min((index + 1) * Self.lines, Self.count(text: text, rows: rows))
    let range = (index * Self.lines)..<end
    let heads = MinimapHeads(range, text: text, rows: rows, limit: key.heads, cell: key.cell)
    let chunk = Chunk(heads: heads, cells: Self.cells(heads, roles: roles, key: key))
    if entries.count >= Self.capacity,
      let oldest = entries.min(by: { $0.value.used < $1.value.used })?.key
    {
      entries[oldest] = nil
    }
    entries[index] = Entry(chunk: chunk, used: clock)
    return chunk
  }

  static let prefetchLimit = 6

  func prefetch(
    _ lines: Range<Int>, motion: Int, text: TextRope, roles: RoleRuns, rows: RowLayout
  ) {
    let first = max(0, lines.lowerBound + min(motion, 2 * motion))
    let end = min(Self.count(text: text, rows: rows), lines.upperBound + max(motion, 2 * motion))
    guard first < end else { return }
    let indices = Array((first / Self.lines)...((end - 1) / Self.lines))
    for index in (motion > 0 ? indices : indices.reversed()).filter({ entries[$0] == nil })
      .prefix(Self.prefetchLimit)
    {
      _ = chunk(index, text: text, roles: roles, rows: rows)
    }
  }

  static func colorIndex(_ role: SyntaxRole?) -> UInt32 {
    role.map { UInt32($0.rawValue + 1) } ?? 0
  }

  static func cells(_ heads: MinimapHeads, roles: RoleRuns, key: Key) -> [MinimapCellInstance] {
    let starts = heads.starts
    let count = starts.count - 1
    guard key.columns > 0 else { return [] }
    var cursor = roles.cursor(from: starts[0])
    var result: [MinimapCellInstance] = []
    result.reserveCapacity(heads.unitCount)
    let (tabSize, columns) = (key.tabSize, key.columns)
    var run = 0..<0
    var color: UInt32 = 0
    for row in 0..<count {
      var line = heads.head(row)
      if heads.isComplete(row) {
        if line.last == 0x0A { line = line.dropLast() }
        if line.last == 0x0D { line = line.dropLast() }
      }
      let lineStart = starts[row]
      let y = UInt32(row) << 16
      let indent = heads.indents[row]
      let fitting = columns - indent
      MinimapLine.forEachCell(line, tabSize: tabSize, columns: fitting) { local, glyph, at in
        let column = local + indent
        if !run.contains(lineStart + at) {
          let found = cursor.run(at: lineStart + at)
          run = found.range
          color = colorIndex(found.role)
        }
        result.append(
          MinimapCellInstance(packed: UInt32(column) | y | UInt32(glyph) << 24, role: color))
      }
    }
    return result
  }
}

struct MinimapHeads {
  let starts: [Int]
  let units: ContiguousArray<UInt16>
  let bounds: [Int]
  let ends: [Int]
  let indents: [Int]

  init(_ range: Range<Int>, text: TextRope, rows: RowLayout, limit: Int, cell: Double) {
    guard let wraps = rows.wrapping?.lines else {
      let heads = text.lineHeads(range, limit: limit)
      starts = heads.starts
      var units = ContiguousArray<UInt16>()
      units.reserveCapacity(heads.unitCount)
      var bounds = [0]
      for index in 0..<range.count {
        units.append(contentsOf: heads.head(index))
        bounds.append(units.count)
      }
      self.units = units
      self.bounds = bounds
      ends = Array(heads.starts.dropFirst())
      indents = [Int](repeating: 0, count: range.count)
      return
    }
    var starts: [Int] = []
    var units = ContiguousArray<UInt16>()
    var bounds = [0]
    var ends: [Int] = []
    var indents: [Int] = []
    var line = -1
    var lineStart = 0
    var lineEnd = 0
    var map = ShownMap.identity
    for index in range {
      let found = wraps.line(atHeight: index)
      if found.line != line {
        line = found.line
        lineStart = text.lineStart(line)
        lineEnd = line + 1 < text.lineCount ? text.lineStart(line + 1) : text.length
        map = rows.map(ofLine: line)
      }
      let wrap = rows.wrap(ofLine: line)
      let segment = found.offset
      let range = RowLayout.textSegment(segment, in: wrap).map { SegmentRange($0, of: wrap) }
      let start = range.map { lineStart + map.column(at: $0.start) } ?? lineEnd
      let end = range?.end.map { lineStart + map.column(at: $0) } ?? lineEnd
      starts.append(start)
      ends.append(end)
      units.append(
        contentsOf: text.units(in: NSRange(location: start, length: min(end - start, limit))))
      bounds.append(units.count)
      indents.append(
        segment > 0 && start < end ? Int((Double(wrap?.indent ?? 0) / max(cell, 1)).rounded()) : 0)
    }
    starts.append(ends.last ?? text.length)
    self.starts = starts
    self.units = units
    self.bounds = bounds
    self.ends = ends
    self.indents = indents
  }

  var unitCount: Int { units.count }

  func head(_ index: Int) -> ArraySlice<UInt16> { units[bounds[index]..<bounds[index + 1]] }

  func isComplete(_ index: Int) -> Bool {
    bounds[index + 1] - bounds[index] == ends[index] - starts[index]
  }
}
