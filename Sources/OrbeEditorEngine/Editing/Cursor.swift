import CoreGraphics
import Foundation
import OrbeEditorCore

enum SelectionUnit: Sendable {
  case character, word, line
}

struct Cursor: Equatable, Sendable {
  var selectionStart: NSRange
  var unit: SelectionUnit
  var position: Int
  var desiredX: CGFloat?
  var anchorDesiredX: CGFloat?
  var upstream: Bool

  init(
    selectionStart: NSRange, unit: SelectionUnit, position: Int, desiredX: CGFloat? = nil,
    anchorDesiredX: CGFloat? = nil, upstream: Bool = false
  ) {
    self.selectionStart = selectionStart
    self.unit = unit
    self.position = position
    self.desiredX = desiredX
    self.anchorDesiredX = anchorDesiredX
    self.upstream = upstream
  }

  init(_ offset: Int, desiredX: CGFloat? = nil, upstream: Bool = false) {
    self.init(
      selectionStart: NSRange(location: offset, length: 0), unit: .character, position: offset,
      desiredX: desiredX, anchorDesiredX: desiredX, upstream: upstream)
  }

  static func selecting(_ range: NSRange, reversed: Bool = false) -> Cursor {
    let anchor = reversed ? NSMaxRange(range) : range.location
    let position = reversed ? range.location : NSMaxRange(range)
    return Cursor(
      selectionStart: NSRange(location: anchor, length: 0), unit: .character, position: position)
  }

  var anchor: Int {
    selectionStart.length == 0 || position > selectionStart.location
      ? selectionStart.location : NSMaxRange(selectionStart)
  }

  var selection: NSRange {
    let anchor = anchor
    return NSRange(location: min(anchor, position), length: abs(position - anchor))
  }

  var isReversed: Bool { position < anchor }

  func upstream(at edge: Int) -> Bool {
    edge == position ? upstream : selection.length > 0 && edge == NSMaxRange(selection)
  }

  var hasSelection: Bool { selection.length > 0 || selectionStart.length > 0 }

  func moved(
    to offset: Int, extending: Bool, desiredX: CGFloat? = nil, upstream: Bool = false
  ) -> Cursor {
    guard extending else { return Cursor(offset, desiredX: desiredX, upstream: upstream) }
    var cursor = self
    cursor.position = offset
    cursor.desiredX = desiredX
    cursor.upstream = upstream
    return cursor
  }

  func clamped(to length: Int) -> Cursor {
    func clamp(_ x: Int) -> Int { min(max(0, x), length) }
    let start = clamp(selectionStart.location)
    return Cursor(
      selectionStart: NSRange(
        location: start, length: clamp(NSMaxRange(selectionStart)) - start),
      unit: unit, position: clamp(position), desiredX: desiredX, anchorDesiredX: anchorDesiredX,
      upstream: upstream)
  }

  func selects(like other: Cursor) -> Bool {
    anchor == other.anchor && position == other.position
  }
}

struct CursorList: Equatable, Sendable {
  static let limit = 10_000

  private(set) var primary: Cursor
  private(set) var others: [Cursor]

  init(_ primary: Cursor, others: [Cursor] = []) {
    self.primary = primary
    self.others = others.count < Self.limit ? others : Array(others.prefix(Self.limit - 1))
  }

  init?(_ cursors: some Collection<Cursor>) {
    guard let first = cursors.first else { return nil }
    self.init(first, others: Array(cursors.dropFirst()))
  }

  var all: [Cursor] { [primary] + others }

  var count: Int { others.count + 1 }

  var last: Cursor { others.last ?? primary }

  func map(_ transform: (Cursor) -> Cursor) -> CursorList {
    CursorList(transform(primary), others: others.map(transform))
  }

  var selections: [NSRange] { all.map(\.selection) }

  func selects(like other: CursorList) -> Bool {
    count == other.count && primary.selects(like: other.primary)
      && zip(others, other.others).allSatisfy { $0.selects(like: $1) }
  }

  mutating func normalize() {
    guard !others.isEmpty else { return }
    let cursors = all
    var alive = [Bool](repeating: true, count: cursors.count)
    var lastAdded = cursors.count - 1
    let order = cursors.indices.sorted { a, b in
      let (x, y) = (cursors[a].selection, cursors[b].selection)
      return x.location != y.location ? x.location < y.location : NSMaxRange(x) < NSMaxRange(y)
    }
    var kept: [(index: Int, cursor: Cursor)] = []
    kept.reserveCapacity(cursors.count)
    for index in order {
      let next = (index: index, cursor: cursors[index])
      guard let current = kept.last else {
        kept.append(next)
        continue
      }
      let (a, b) = (current.cursor.selection, next.cursor.selection)
      let merges =
        a.length == 0 || b.length == 0
        ? b.location <= NSMaxRange(a) : b.location < NSMaxRange(a)
      guard merges else {
        kept.append(next)
        continue
      }
      let (winner, loser) = current.index < next.index ? (current, next) : (next, current)
      var merged = winner.cursor
      if !loser.cursor.selects(like: winner.cursor) {
        let reversed: Bool
        if loser.index == lastAdded {
          reversed = loser.cursor.isReversed
          lastAdded = winner.index
        } else {
          reversed = winner.cursor.isReversed
        }
        merged = Cursor.selecting(NSUnionRange(a, b), reversed: reversed)
      } else if loser.index == lastAdded {
        lastAdded = (0..<loser.index).last { alive[$0] } ?? 0
      }
      alive[loser.index] = false
      kept[kept.count - 1] = (winner.index, merged)
    }
    kept.sort { $0.index < $1.index }
    primary = kept[0].cursor
    others = kept.dropFirst().map(\.cursor)
  }
}

struct EditState: Equatable, Sendable {
  var cursors: CursorList
  var mark: Int?
  var lastWasKill = false
  var continuation: SearchQuestion?

  init(
    cursors: CursorList, mark: Int? = nil, lastWasKill: Bool = false,
    continuation: SearchQuestion? = nil
  ) {
    self.cursors = cursors
    self.mark = mark
    self.lastWasKill = lastWasKill
    self.continuation = continuation
  }
}
