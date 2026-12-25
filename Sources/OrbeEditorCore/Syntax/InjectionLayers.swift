import Foundation
import TreeSitter

struct InjectionLayers {
  private var entries = SummaryTree<LayerEntry>([])
  private(set) var combined: [SyntaxLayer] = []

  func intersecting(_ piece: Range<Int>) -> [Placed] {
    var result: [Placed] = []
    entries.visit(
      entering: { before, span in before.offset + span.reach > piece.lowerBound },
      { _, before, entry in
        let placed = Placed(entry, before)
        guard placed.origin < piece.upperBound else { return false }
        if placed.origin + entry.extent > piece.lowerBound { result.append(placed) }
        return true
      })
    for layer in combined where layer.parts.contains(where: { $0.match.overlaps(piece) }) {
      result.append(Placed(layer: layer, origin: 0, row: 0))
    }
    return result
  }

  var all: [Placed] {
    var result: [Placed] = []
    entries.visit(
      entering: { _, _ in true },
      { _, before, entry in
        result.append(Placed(entry, before))
        return true
      })
    return result + combined.map { Placed(layer: $0, origin: 0, row: 0) }
  }

  func uncombined(atDepth depth: Int, touching piece: Range<Int>) -> [(index: Int, placed: Placed)]
  {
    var result: [(Int, Placed)] = []
    entries.visit(
      entering: { before, span in before.offset + span.reach > piece.lowerBound },
      { index, before, entry in
        let placed = Placed(entry, before)
        guard placed.origin < piece.upperBound else { return false }
        if entry.layer.depth == depth, placed.globalMatch.touches(piece) {
          result.append((index, placed))
        }
        return true
      })
    return result
  }

  mutating func insert(_ placed: Placed) {
    let (index, before) = entries.locate(placed.origin, by: \.offset)
    let entry = LayerEntry(
      gap: placed.origin - before.offset, rowGap: placed.row - before.rows,
      extent: placed.layer.extent, layer: placed.layer)
    guard index < entries.count else {
      entries.replaceSubrange(index..<index, with: [entry])
      return
    }
    var next = entries[index]
    next.gap -= entry.gap
    next.rowGap -= entry.rowGap
    entries.replaceSubrange(index..<(index + 1), with: [entry, next])
  }

  mutating func remove(at index: Int) {
    let entry = entries[index]
    guard index + 1 < entries.count else {
      entries.replaceSubrange(index..<(index + 1), with: [])
      return
    }
    var next = entries[index + 1]
    next.gap += entry.gap
    next.rowGap += entry.rowGap
    entries.replaceSubrange(index..<(index + 2), with: [next])
  }

  mutating func append(combined layer: SyntaxLayer) {
    combined.append(layer)
  }

  mutating func apply(_ record: VersionedEdit) -> IndexSet {
    let start = record.edit.range.location
    let end = NSMaxRange(record.edit.range)
    func erased(_ match: Range<Int>) -> Bool {
      start < end && start <= match.lowerBound && match.upperBound <= end
    }
    var doomed: [Placed] = []
    for layer in combined where layer.parts.allSatisfy({ erased($0.match) }) {
      doomed.append(Placed(layer: layer, origin: 0, row: 0))
    }
    entries.visit(
      entering: { before, span in before.offset + span.reach >= start },
      { _, before, entry in
        let placed = Placed(entry, before)
        guard placed.origin <= end else { return false }
        if placed.origin > start || erased(placed.globalMatch) { doomed.append(placed) }
        return true
      })
    let removed = doomed.isEmpty ? IndexSet() : drop(doomed)
    for layer in combined where start <= layer.extent {
      let count = layer.parts.count
      layer.parts.removeAll { erased($0.match) }
      if layer.parts.count < count { layer.rangesReplaced = true }
      layer.edit(TSInputEdit(record, origin: 0, row: 0))
    }
    var touched: [(index: Int, placed: Placed)] = []
    entries.visit(
      entering: { before, span in before.offset + span.reach >= start },
      { index, before, entry in
        let placed = Placed(entry, before)
        guard placed.origin <= start else { return false }
        touched.append((index, placed))
        return true
      })
    let (next, _) = entries.locate(end, by: \.offset)
    if next < entries.count {
      var entry = entries[next]
      entry.gap += record.edit.replacementLength - record.edit.range.length
      entry.rowGap += record.newEnd.row - record.oldEnd.row
      entries.replaceSubrange(next..<(next + 1), with: [entry])
    }
    for (index, placed) in touched {
      placed.layer.edit(TSInputEdit(record, origin: placed.origin, row: placed.row))
      var entry = entries[index]
      entry.extent = placed.layer.extent
      entries.replaceSubrange(index..<(index + 1), with: [entry])
    }
    return removed
  }

  mutating func drop(_ doomed: [Placed]) -> IndexSet {
    let ids = Set(doomed.map { ObjectIdentifier($0.layer) })
    var removed = IndexSet()
    var indices = IndexSet()
    for placed in doomed {
      let lower = placed.origin
      let upper = placed.origin + placed.layer.extent
      removed.formUnion(placed.whole)
      entries.visit(
        entering: { before, span in before.offset + span.reach >= lower },
        { index, before, entry in
          guard before.offset + entry.gap <= upper else { return false }
          if entry.layer.descends(from: ids) { indices.insert(index) }
          return true
        })
    }
    for index in indices.reversed() {
      entries[index].layer.detached = true
      remove(at: index)
    }
    for layer in combined where layer.descends(from: ids) { layer.detached = true }
    combined.removeAll { $0.detached }
    for placed in doomed { placed.layer.detached = true }
    return removed
  }
}

private struct LayerEntry: TreeElement {
  var gap: Int
  var rowGap: Int
  var extent: Int
  let layer: SyntaxLayer

  var summary: LayerSpan { LayerSpan(offset: gap, rows: rowGap, reach: gap + extent) }
}

private struct LayerSpan: TreeSummary {
  var offset: Int
  var rows: Int
  var reach: Int

  static let zero = LayerSpan(offset: 0, rows: 0, reach: Int.min / 4)

  static func + (lhs: LayerSpan, rhs: LayerSpan) -> LayerSpan {
    LayerSpan(
      offset: lhs.offset + rhs.offset, rows: lhs.rows + rhs.rows,
      reach: max(lhs.reach, lhs.offset + rhs.reach))
  }
}

extension Placed {
  fileprivate init(_ entry: LayerEntry, _ before: LayerSpan) {
    self.init(
      layer: entry.layer, origin: before.offset + entry.gap, row: before.rows + entry.rowGap)
  }
}
