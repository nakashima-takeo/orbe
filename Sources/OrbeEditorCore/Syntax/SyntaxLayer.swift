import Foundation
import TreeSitter

final class SyntaxLayer {
  let rules: GrammarRules
  let depth: Int
  let parent: SyntaxLayer?
  let isCombined: Bool
  var parts: [InjectionPart]
  var tree: SyntaxTree?
  var needsParse = true
  var rangesReplaced = false
  var detached = false

  init(
    rules: GrammarRules, depth: Int, parent: SyntaxLayer?, isCombined: Bool,
    parts: [InjectionPart]
  ) {
    self.rules = rules
    self.depth = depth
    self.parent = parent
    self.isCombined = isCombined
    self.parts = parts
  }

  var extent: Int { parts.map(\.match.upperBound).max() ?? 0 }

  var includedRanges: [TSRange] {
    guard isCombined else {
      return parts.first?.ranges.filter { $0.end_byte > $0.start_byte } ?? []
    }
    var result: [TSRange] = []
    for range in parts.flatMap(\.ranges).sorted(by: { $0.start_byte < $1.start_byte })
    where range.end_byte > range.start_byte {
      if let last = result.last, range.start_byte <= last.end_byte {
        if range.end_byte > last.end_byte {
          result[result.count - 1].end_byte = range.end_byte
          result[result.count - 1].end_point = range.end_point
        }
      } else {
        result.append(range)
      }
    }
    return result
  }

  func edit(_ edit: TSInputEdit) {
    tree?.edit(edit)
    for index in parts.indices {
      parts[index].edit(edit)
    }
    needsParse = true
  }

  func descends(from ids: Set<ObjectIdentifier>) -> Bool {
    var layer: SyntaxLayer? = self
    while let current = layer {
      if ids.contains(ObjectIdentifier(current)) { return true }
      layer = current.parent
    }
    return false
  }
}

struct InjectionPart {
  var match: Range<Int>
  var ranges: [TSRange]

  mutating func edit(_ edit: TSInputEdit) {
    let start = Int(edit.start_byte) / 2
    let oldEnd = Int(edit.old_end_byte) / 2
    let newEnd = Int(edit.new_end_byte) / 2
    func moved(_ offset: Int) -> Int {
      offset >= oldEnd ? newEnd + offset - oldEnd : (offset > start ? start : offset)
    }
    match = moved(match.lowerBound)..<max(moved(match.lowerBound), moved(match.upperBound))
    for index in ranges.indices { ranges[index].edit(edit) }
  }

  static func same(_ lhs: [InjectionPart], _ rhs: [InjectionPart]) -> Bool {
    lhs.count == rhs.count
      && zip(lhs, rhs).allSatisfy { lhs, rhs in
        lhs.match == rhs.match && lhs.ranges.count == rhs.ranges.count
          && zip(lhs.ranges, rhs.ranges).allSatisfy {
            $0.start_byte == $1.start_byte && $0.end_byte == $1.end_byte
          }
      }
  }
}

struct Placed {
  let layer: SyntaxLayer
  let origin: Int
  let row: Int

  init(layer: SyntaxLayer, origin: Int, row: Int) {
    self.layer = layer
    self.origin = origin
    self.row = row
  }

  var globalMatch: Range<Int> {
    let match = layer.parts[0].match
    return (origin + match.lowerBound)..<(origin + match.upperBound)
  }

  var whole: IndexSet {
    guard layer.isCombined else {
      return IndexSet(integersIn: origin..<(origin + layer.extent))
    }
    var result = IndexSet()
    for range in layer.includedRanges {
      result.insert(
        integersIn: (origin + Int(range.start_byte) / 2)..<(origin + Int(range.end_byte) / 2))
    }
    return result
  }

  func bytes(of piece: Range<Int>) -> Range<Int>? {
    let lower = max(piece.lowerBound, origin) - origin
    let upper = piece.upperBound - origin
    return upper > lower ? (lower * 2)..<(upper * 2) : nil
  }

  func clip(to piece: Range<Int>) -> [Range<Int>] {
    layer.includedRanges.compactMap { range in
      let lower = max(piece.lowerBound, origin + Int(range.start_byte) / 2)
      let upper = min(piece.upperBound, origin + Int(range.end_byte) / 2)
      return lower < upper ? lower..<upper : nil
    }
  }

  func text(of node: TSNode, in text: TextRope) -> String {
    let start = Int(ts_node_start_byte(node)) / 2
    let end = Int(ts_node_end_byte(node)) / 2
    return text.substring(NSRange(location: origin + start, length: end - start))
  }
}

struct Injection {
  let rules: GrammarRules
  let parent: Placed
  let combined: Bool
  let matchStartByte: Int
  let matchStartPoint: TSPoint
  let matchEndByte: Int
  let ranges: [TSRange]

  var globalMatch: Range<Int> {
    (parent.origin + matchStartByte / 2)..<(parent.origin + matchEndByte / 2)
  }

  func placed() -> Placed {
    let originByte = matchStartByte - Int(matchStartPoint.column)
    let originRow = matchStartPoint.row
    let ranges = ranges.map { range in
      TSRange(
        start_point: TSPoint(
          row: range.start_point.row - originRow, column: range.start_point.column),
        end_point: TSPoint(row: range.end_point.row - originRow, column: range.end_point.column),
        start_byte: range.start_byte - UInt32(originByte),
        end_byte: range.end_byte - UInt32(originByte))
    }
    let part = InjectionPart(
      match: ((matchStartByte - originByte) / 2)..<((matchEndByte - originByte) / 2), ranges: ranges
    )
    let layer = SyntaxLayer(
      rules: rules, depth: parent.layer.depth + 1, parent: parent.layer, isCombined: false,
      parts: [part])
    return Placed(
      layer: layer, origin: parent.origin + originByte / 2, row: parent.row + Int(originRow))
  }

  var combinedPart: InjectionPart {
    let byte = UInt32(parent.origin * 2)
    let row = UInt32(parent.row)
    let ranges = ranges.map { range in
      TSRange(
        start_point: TSPoint(row: range.start_point.row + row, column: range.start_point.column),
        end_point: TSPoint(row: range.end_point.row + row, column: range.end_point.column),
        start_byte: range.start_byte + byte, end_byte: range.end_byte + byte)
    }
    return InjectionPart(match: globalMatch, ranges: ranges)
  }
}

extension Injection {
  static func contentRanges(
    _ nodes: [TSNode], includesChildren: Bool, within parentRanges: [TSRange]?
  ) -> [TSRange] {
    let pieces = nodes.flatMap { includesChildren ? [range(of: $0)] : excludingNamedChildren($0) }
    guard let parentRanges else { return pieces }
    return pieces.flatMap { piece in
      parentRanges.compactMap { range -> TSRange? in
        guard range.start_byte < piece.end_byte, range.end_byte > piece.start_byte else {
          return nil
        }
        var clipped = piece
        if range.start_byte > clipped.start_byte {
          (clipped.start_byte, clipped.start_point) = (range.start_byte, range.start_point)
        }
        if range.end_byte < clipped.end_byte {
          (clipped.end_byte, clipped.end_point) = (range.end_byte, range.end_point)
        }
        return clipped
      }
    }
  }

  private static func range(of node: TSNode) -> TSRange {
    TSRange(
      start_point: ts_node_start_point(node), end_point: ts_node_end_point(node),
      start_byte: ts_node_start_byte(node), end_byte: ts_node_end_byte(node))
  }

  private static func excludingNamedChildren(_ node: TSNode) -> [TSRange] {
    var result: [TSRange] = []
    var start = (byte: ts_node_start_byte(node), point: ts_node_start_point(node))
    func append(until byte: UInt32, _ point: TSPoint) {
      guard byte > start.byte else { return }
      result.append(
        TSRange(start_point: start.point, end_point: point, start_byte: start.byte, end_byte: byte))
    }
    var walker = ts_tree_cursor_new(node)
    defer { ts_tree_cursor_delete(&walker) }
    if ts_tree_cursor_goto_first_child(&walker) {
      repeat {
        let child = ts_tree_cursor_current_node(&walker)
        guard ts_node_is_named(child) else { continue }
        append(until: ts_node_start_byte(child), ts_node_start_point(child))
        if ts_node_end_byte(child) > start.byte {
          start = (ts_node_end_byte(child), ts_node_end_point(child))
        }
      } while ts_tree_cursor_goto_next_sibling(&walker)
    }
    append(until: ts_node_end_byte(node), ts_node_end_point(node))
    return result
  }
}

struct RestoreKey: Hashable {
  let grammar: Grammar
  let ranges: [Int]

  init(_ placed: Placed) {
    grammar = placed.layer.rules.grammar
    ranges = placed.layer.parts[0].ranges.flatMap {
      [placed.origin * 2 + Int($0.start_byte), placed.origin * 2 + Int($0.end_byte)]
    }
  }
}

extension Range<Int> {
  func touches(_ piece: Range<Int>) -> Bool {
    overlaps(piece) || piece.contains(lowerBound)
  }
}

extension TSInputEdit {
  init(_ record: VersionedEdit, origin: Int, row: Int) {
    let edit = record.edit
    self.init(
      start_byte: UInt32((edit.range.location - origin) * 2),
      old_end_byte: UInt32((NSMaxRange(edit.range) - origin) * 2),
      new_end_byte: UInt32((NSMaxRange(edit.newRange) - origin) * 2),
      start_point: TSPoint(record.start, row: row), old_end_point: TSPoint(record.oldEnd, row: row),
      new_end_point: TSPoint(record.newEnd, row: row))
  }
}

extension TSPoint {
  fileprivate init(_ point: TextPoint, row: Int) {
    self.init(row: UInt32(point.row - row), column: UInt32(point.column * 2))
  }

  fileprivate static func difference(_ lhs: TSPoint, _ rhs: TSPoint) -> TSPoint {
    lhs.row > rhs.row
      ? TSPoint(row: lhs.row - rhs.row, column: lhs.column)
      : TSPoint(row: 0, column: lhs.column - rhs.column)
  }

  fileprivate static func sum(_ lhs: TSPoint, _ rhs: TSPoint) -> TSPoint {
    rhs.row > 0
      ? TSPoint(row: lhs.row + rhs.row, column: rhs.column)
      : TSPoint(row: lhs.row, column: lhs.column + rhs.column)
  }
}

extension TSRange {
  fileprivate mutating func edit(_ edit: TSInputEdit) {
    func moved(_ byte: UInt32, _ point: TSPoint) -> (UInt32, TSPoint) {
      if byte >= edit.old_end_byte {
        return (
          edit.new_end_byte + (byte - edit.old_end_byte),
          .sum(edit.new_end_point, .difference(point, edit.old_end_point))
        )
      }
      return byte > edit.start_byte ? (edit.start_byte, edit.start_point) : (byte, point)
    }
    (end_byte, end_point) = moved(end_byte, end_point)
    (start_byte, start_point) = moved(start_byte, start_point)
  }
}
