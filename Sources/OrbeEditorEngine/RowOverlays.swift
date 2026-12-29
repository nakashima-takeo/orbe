import Foundation
import OrbeEditorCore

struct RowOverlays {
  var content: NSRange?
  var selections: [NSRange]
  var carets: [Int]
  var upstream: [Int] = []
  let marked: [NSRange]
  let appearance: MarkedAppearance
  var drop: Int?

  var needsCarets: Bool {
    !selections.isEmpty || !carets.isEmpty || !marked.isEmpty || drop != nil
  }

  func segment(_ range: SegmentRange, _ map: ShownMap) -> SegmentOverlays {
    guard needsCarets else { return SegmentOverlays() }
    let columns = map.column(at: range.start)...(range.end.map(map.column) ?? .max)
    var result = SegmentOverlays()
    if let content {
      let lineColumns = { (range: NSRange) in
        let end = max(content.location, min(NSMaxRange(range), NSMaxRange(content)))
        return min(range.location, end) - content.location..<end - content.location
      }
      let tail = range.end.map { _ in content.location + columns.upperBound } ?? .max
      for selection in Highlights.slice(selections, content.location + columns.lowerBound..<tail) {
        result.selections.append(
          SegmentOverlays.Selection(
            ranges: map.shown(ofColumns: lineColumns(selection), in: range),
            extendsLineEnd: range.end == nil && NSMaxRange(selection) > NSMaxRange(content)))
      }
      result.marked = marked.map { marked in
        SegmentOverlays.Marked(
          ranges: map.shown(ofColumns: lineColumns(marked), in: range), filled: appearance.filled,
          clauses: appearance.clauses.map { clause in
            let part = NSRange(
              location: marked.location + clause.range.location, length: clause.range.length)
            return (map.shown(ofColumns: lineColumns(part), in: range), clause)
          })
      }
    }
    let raised = Self.slice(upstream, columns)
    let place = { (column: Int, upstream: Bool) -> ShownOffset? in
      let offset = map.shown(ofColumn: column, upstream: upstream)
      return range.holds(offset, upstream: upstream) ? offset.relative(to: range.start) : nil
    }
    result.carets = Self.slice(carets, columns).compactMap { place($0, Self.contains(raised, $0)) }
    result.drop = drop.flatMap { place($0, false) }
    return result
  }

  private static func slice(_ items: [Int], _ window: ClosedRange<Int>) -> ArraySlice<Int> {
    var low = 0
    var high = items.count
    while low < high {
      let mid = (low + high) / 2
      if items[mid] < window.lowerBound { low = mid + 1 } else { high = mid }
    }
    var end = low
    while end < items.count, items[end] <= window.upperBound { end += 1 }
    return items[low..<end]
  }

  private static func contains(_ items: ArraySlice<Int>, _ value: Int) -> Bool {
    var low = items.startIndex
    var high = items.endIndex
    while low < high {
      let mid = (low + high) / 2
      if items[mid] < value { low = mid + 1 } else { high = mid }
    }
    return low < items.endIndex && items[low] == value
  }
}

struct SegmentOverlays {
  struct Selection {
    var ranges: [Range<ShownOffset>]
    var extendsLineEnd: Bool
  }

  struct Marked {
    var ranges: [Range<ShownOffset>]
    var filled: Bool
    var clauses: [(ranges: [Range<ShownOffset>], clause: MarkedClause)]
  }

  var selections: [Selection] = []
  var marked: [Marked] = []
  var carets: [ShownOffset] = []
  var drop: ShownOffset?
}
