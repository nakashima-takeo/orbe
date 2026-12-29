import Foundation
import OrbeEditorCore

struct Highlights: Equatable, Sendable {
  var find: [NSRange] = [] {
    didSet { findRevision += 1 }
  }
  var current: [NSRange] = []
  var selection: [NSRange] = []
  var word: [NSRange] = [] {
    didSet { wordRevision += 1 }
  }
  private(set) var findRevision = 0
  private(set) var wordRevision = 0

  subscript(kind: TextHighlightKind) -> [NSRange] {
    get {
      switch kind {
      case .findMatch: find
      case .currentFindMatch: current
      case .selectionOccurrence: selection
      case .wordOccurrence: word
      }
    }
    set {
      switch kind {
      case .findMatch: find = newValue
      case .currentFindMatch: current = newValue
      case .selectionOccurrence: selection = newValue
      case .wordOccurrence: word = newValue
      }
    }
  }

  var crowded: Bool { find.count > OverviewRuler.approximateFindMatchCount }

  func touches(_ window: Range<Int>) -> Bool {
    [find, current, selection, word].contains {
      let first = Self.first($0, endingAfter: window.lowerBound)
      return first < $0.count && $0[first].location < window.upperBound
    }
  }

  static func slice(_ ranges: [NSRange], _ window: Range<Int>) -> ArraySlice<NSRange> {
    let low = first(ranges, endingAfter: window.lowerBound)
    var end = low
    while end < ranges.count, ranges[end].location < window.upperBound { end += 1 }
    return ranges[low..<end]
  }

  private static func first(_ ranges: [NSRange], endingAfter offset: Int) -> Int {
    var low = 0
    var high = ranges.count
    while low < high {
      let mid = (low + high) / 2
      if NSMaxRange(ranges[mid]) <= offset { low = mid + 1 } else { high = mid }
    }
    return low
  }
}

extension FrameBuilder {
  func drawHighlights(
    _ row: RowInFrame, _ highlights: Highlights, rowTop: Double,
    window: ClosedRange<ShownOffset>?, _ c: Context
  ) {
    let g = c.g
    let bottom = rowTop + g.lineHeight.rounded()
    let line = row.start..<max(row.end, row.start + 1)
    if !Highlights.slice(highlights.current, line).isEmpty {
      highlightShapes.append(
        ShapeInstance(
          rect: SIMD4(
            Float(g.column), Float(rowTop), Float(g.textRight - g.column), Float(bottom - rowTop)),
          color: c.palette.currentFindLine.packed, radius: 0, kind: 0))
    }
    guard let window, let carets = row.laid.carets else { return }
    let documentOffset = { (offset: ShownOffset) in
      row.start + row.map.column(at: offset.absolute(from: row.range.start))
    }
    let visible = documentOffset(window.lowerBound)..<(documentOffset(window.upperBound) + 1)
    let occurrence =
      c.focused ? c.palette.selectionOccurrence : c.palette.selectionOccurrenceInactive
    var layers: [([NSRange], FrameColor)] = [
      (highlights.selection, occurrence), (highlights.word, c.palette.wordOccurrence),
    ]
    layers.insert((highlights.find, c.palette.findMatch), at: highlights.crowded ? 0 : 2)
    layers.append((highlights.current, c.palette.currentFindMatch))
    for (ranges, ink) in layers {
      for range in Highlights.slice(ranges, visible) {
        let columns = (range.location - row.start)..<(NSMaxRange(range) - row.start)
        for part in row.map.shown(ofColumns: columns, in: row.range) {
          let y = rowTop..<(rowTop + c.g.lineHeight.rounded())
          Self.fill(part, in: (carets, y), ink, to: &highlightShapes, c)
        }
      }
    }
  }
}
