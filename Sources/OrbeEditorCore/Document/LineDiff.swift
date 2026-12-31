import Foundation

public struct LineHunk: Equatable, Sendable {
  public let oldStart: Int
  public let oldCount: Int
  public let newStart: Int
  public let newCount: Int

  public init(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int) {
    self.oldStart = oldStart
    self.oldCount = oldCount
    self.newStart = newStart
    self.newCount = newCount
  }

  public init(old: Range<Int>, new: Range<Int>) {
    self.init(
      oldStart: old.isEmpty ? old.lowerBound : old.lowerBound + 1, oldCount: old.count,
      newStart: new.isEmpty ? new.lowerBound : new.lowerBound + 1, newCount: new.count)
  }

  public var oldLines: Range<Int> {
    let first = oldCount > 0 ? oldStart - 1 : oldStart
    return first..<(first + oldCount)
  }

  public var newLines: Range<Int> {
    let first = newCount > 0 ? newStart - 1 : newStart
    return first..<(first + newCount)
  }
}

public enum LineDiff {
  public enum Limit: Equatable, Sendable {
    case lines(Int)
    case edits(Int)
  }

  public static let maximumComparedLines = 1_000
  public static let gutter = Limit.lines(maximumComparedLines)
  public static let diff = Limit.edits(10_000)

  public static func hunks(base: String, current: TextRope, limit: Limit = gutter) -> [LineHunk] {
    compared(base: base, current: current, limit: limit).hunks
  }

  public static func exactHunks(
    base: String, current: TextRope, limit: Limit
  ) -> [LineHunk]? {
    let result = compared(base: base, current: current, limit: limit)
    return result.exceedsLimit ? nil : result.hunks
  }

  public static func hunks(old: TextRope, new: TextRope, limit: Limit) -> [LineHunk] {
    compared(old: old, new: new, limit: limit).hunks
  }

  public static func hunks(old: String, new: String, limit: Limit = gutter) -> [LineHunk] {
    if old.isEmpty { return againstEmpty(Ends(new), isNew: true).hunks }
    if new.isEmpty { return againstEmpty(Ends(old), isNew: false).hunks }
    return compared(ContiguousArray(old.utf16), ContiguousArray(new.utf16), limit: limit).hunks
  }

  struct Compared {
    let hunks: [LineHunk]
    var lines: (old: [Line], new: [Line])?
    var exceedsLimit = false
  }

  static func compared(base: String, current: TextRope, limit: Limit) -> Compared {
    if base.isEmpty { return againstEmpty(Ends(current), isNew: true) }
    if current.length == 0 { return againstEmpty(Ends(base), isNew: false) }
    return compared(ContiguousArray(base.utf16), current.contiguousUnits(), limit: limit)
  }

  static func compared(old: TextRope, new: TextRope, limit: Limit) -> Compared {
    if old.length == 0 { return againstEmpty(Ends(new), isNew: true) }
    if new.length == 0 { return againstEmpty(Ends(old), isNew: false) }
    return compared(old.contiguousUnits(), new.contiguousUnits(), limit: limit)
  }

  private struct Ends {
    let first: UInt16
    let last: UInt16
    let lineCount: Int

    init?(_ text: TextRope) {
      guard text.length > 0 else { return nil }
      first = text.units(in: NSRange(location: 0, length: 1))[0]
      last = text.units(in: NSRange(location: text.length - 1, length: 1))[0]
      lineCount = text.lineCount
    }

    init?(_ text: String) {
      let units = text.utf16
      guard !units.isEmpty else { return nil }
      first = units[units.startIndex]
      last = units[units.index(before: units.endIndex)]
      lineCount = units.reduce(1) { $1 == LineDiff.newline ? $0 + 1 : $0 }
    }
  }

  private static let newline: UInt16 = 0x0A

  private static func againstEmpty(_ text: Ends?, isNew: Bool) -> Compared {
    guard let text else { return Compared(hunks: []) }
    let firstIsEmpty = text.first == newline
    let shared = firstIsEmpty || text.last == newline ? 1 : 0
    let start = firstIsEmpty ? 1 : 0
    let emptyRest = 1 - shared
    let textRest = text.lineCount - shared
    return Compared(hunks: [
      isNew
        ? hunk(oldStart: start, oldCount: emptyRest, newStart: start, newCount: textRest)
        : hunk(oldStart: start, oldCount: textRest, newStart: start, newCount: emptyRest)
    ])
  }

  private static func compared(
    _ baseUnits: ContiguousArray<UInt16>, _ currentUnits: ContiguousArray<UInt16>, limit: Limit
  ) -> Compared {
    let old = lines(of: baseUnits)
    let new = lines(of: currentUnits)
    let tail = baseUnits.last == newline && currentUnits.last == newline ? 1 : 0
    let (prefix, suffix) = commonEnds(old, new, tail: tail)
    let oldRest = old[prefix..<(old.count - suffix)]
    let newRest = new[prefix..<(new.count - suffix)]
    let whole = hunk(
      oldStart: prefix, oldCount: oldRest.count, newStart: prefix, newCount: newRest.count)
    let isOneSided = oldRest.isEmpty != newRest.isEmpty
    let rest =
      isOneSided ? [whole] : restHunks(oldRest, newRest, prefix: prefix, limit: limit)
    return Compared(
      hunks: alignedToBlocks(rest ?? [whole], old, new, tail: tail), lines: (old, new),
      exceedsLimit: rest == nil)
  }

  private static func restHunks(
    _ old: ArraySlice<Line>, _ new: ArraySlice<Line>, prefix: Int, limit: Limit
  ) -> [LineHunk]? {
    guard !old.isEmpty || !new.isEmpty else { return [] }
    if case .lines(let maximum) = limit, old.count + new.count > maximum { return nil }
    let (oldIDs, newIDs) = identities(old, new)
    if case .edits(let maximum) = limit, !withinEdits(oldIDs, newIDs, maximum) { return nil }
    let difference = newIDs.difference(from: oldIDs)
    var removed = [Bool](repeating: false, count: old.count)
    for case .remove(let offset, _, _) in difference.removals { removed[offset] = true }
    var inserted = [Bool](repeating: false, count: new.count)
    for case .insert(let offset, _, _) in difference.insertions { inserted[offset] = true }
    return collect(removed: removed, inserted: inserted, offset: prefix)
  }

  private static func identities(
    _ old: ArraySlice<Line>, _ new: ArraySlice<Line>
  ) -> (old: [Int], new: [Int]) {
    var table: [Line: Int] = [:]
    let id = { (line: Line) -> Int in
      if let known = table[line] { return known }
      table[line] = table.count
      return table.count - 1
    }
    return (old.map(id), new.map(id))
  }

  private static func withinEdits(_ old: [Int], _ new: [Int], _ maximum: Int) -> Bool {
    let (n, m) = (old.count, new.count)
    let bound = min(maximum, n + m)
    let offset = bound + 1
    var reach = [Int](repeating: 0, count: 2 * bound + 3)
    for d in 0...bound {
      for k in stride(from: -d, through: d, by: 2) {
        var x =
          k == -d || (k != d && reach[offset + k - 1] < reach[offset + k + 1])
          ? reach[offset + k + 1] : reach[offset + k - 1] + 1
        var y = x - k
        while x < n, y < m, old[x] == new[y] {
          x += 1
          y += 1
        }
        reach[offset + k] = x
        if x >= n, y >= m { return true }
      }
    }
    return false
  }

  private static func commonEnds(
    _ old: [Line], _ new: [Line], tail: Int
  ) -> (prefix: Int, suffix: Int) {
    var prefix = 0
    while prefix < old.count - tail, prefix < new.count - tail, old[prefix] == new[prefix] {
      prefix += 1
    }
    var suffix = tail
    while suffix < old.count - prefix, suffix < new.count - prefix,
      old[old.count - 1 - suffix] == new[new.count - 1 - suffix]
    {
      suffix += 1
    }
    return (prefix, suffix)
  }

  private static func collect(removed: [Bool], inserted: [Bool], offset: Int) -> [LineHunk] {
    var hunks: [LineHunk] = []
    var i = 0
    var j = 0
    while i < removed.count || j < inserted.count {
      let oldStart = i
      let newStart = j
      while (i < removed.count && removed[i]) || (j < inserted.count && inserted[j]) {
        while i < removed.count, removed[i] { i += 1 }
        while j < inserted.count, inserted[j] { j += 1 }
      }
      if i > oldStart || j > newStart {
        hunks.append(
          hunk(
            oldStart: offset + oldStart, oldCount: i - oldStart, newStart: offset + newStart,
            newCount: j - newStart))
      } else {
        i += 1
        j += 1
      }
    }
    return hunks
  }

  private static func hunk(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int) -> LineHunk {
    LineHunk(old: oldStart..<(oldStart + oldCount), new: newStart..<(newStart + newCount))
  }

  typealias Line = ArraySlice<UInt16>

  private static func lines(of units: ContiguousArray<UInt16>) -> [Line] {
    var result: [Line] = []
    var start = 0
    for (index, unit) in units.enumerated() where unit == newline {
      result.append(units[start..<index])
      start = index + 1
    }
    result.append(units[start...])
    return result
  }
}
