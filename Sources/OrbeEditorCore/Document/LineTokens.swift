struct LineTokens {
  enum Kind {
    case space
    case letters
    case other
  }

  private(set) var ids: [Int32] = []
  private(set) var kinds: [Kind] = []
  private var starts: [Int32] = []
  private(set) var visibleLength = 0
  private(set) var indentation = 0
  private let line: LineDiff.Line
  private let graphemes: GraphemeBoundaries

  init(_ line: LineDiff.Line, _ table: inout TokenTable) {
    let line = line.last == 0x0D ? line.dropLast() : line
    self.line = line
    graphemes = GraphemeBoundaries(line)
    var start = line.startIndex
    while start < line.endIndex {
      var (end, kind) = Self.token(at: start, in: line, acronyms: table.acronyms)
      while !graphemes.contains(end - line.startIndex) { end += 1 }
      ids.append(table.id(of: line[start..<end]))
      kinds.append(kind)
      starts.append(Int32(start - line.startIndex))
      if kind != .space { visibleLength += end - start }
      start = end
    }
    starts.append(Int32(line.count))
    indentation = kinds.firstIndex { $0 != .space } ?? count
  }

  var count: Int { ids.count }

  var length: Int { line.count }

  func columns(_ tokens: Range<Int>) -> Range<Int> {
    Int(starts[tokens.lowerBound])..<Int(starts[tokens.upperBound])
  }

  func length(_ tokens: Range<Int>) -> Int { columns(tokens).count }

  func units(of token: Int) -> LineDiff.Line { units(in: columns(token..<(token + 1))) }

  func units(in columns: Range<Int>) -> LineDiff.Line {
    line[(line.startIndex + columns.lowerBound)..<(line.startIndex + columns.upperBound)]
  }

  var visibleColumns: [Int] {
    line.indices.map { $0 - line.startIndex }.filter {
      UnitClass(unit($0)) != .space || !graphemes.contains($0) || !graphemes.contains($0 + 1)
    }
  }

  var visibleUnits: [Int32] {
    visibleColumns.map { Int32(unit($0)) | (graphemes.contains($0) ? 0 : 1 << 16) }
  }

  func visibleLength(of tokens: Range<Int>) -> Int {
    tokens.reduce(0) { kinds[$1] == .space ? $0 : $0 + length($1..<($1 + 1)) }
  }

  var lastVisibleID: Int32? { kinds.lastIndex { $0 != .space }.map { ids[$0] } }

  func isContained(in other: LineTokens) -> Bool {
    let units = { (tokens: LineTokens) in
      tokens.ids.indices.lazy.filter { tokens.kinds[$0] != .space }
        .flatMap { tokens.units(of: $0) }
    }
    var rest = units(self).makeIterator()
    var next = rest.next()
    for unit in units(other) where unit == next { next = rest.next() }
    return next == nil
  }

  struct Kept {
    let prefix: Int
    let suffix: Int

    var length: Int { prefix + suffix }
  }

  func kept(_ token: Int, in other: LineTokens, _ otherToken: Int) -> Kept? {
    let (columns, otherColumns) = (
      columns(token..<(token + 1)), other.columns(otherToken..<(otherToken + 1))
    )
    let shorter = min(columns.count, otherColumns.count)
    let isFirst = token == indentation && otherToken == other.indentation
    guard
      shorter >= 3 || 2 * shorter > max(columns.count, otherColumns.count)
        || ((isFirst || id(at: token - 1) == other.id(at: otherToken - 1))
          && id(at: token + 1) == other.id(at: otherToken + 1))
    else { return nil }
    var prefix = 0
    while prefix < shorter,
      unit(columns.lowerBound + prefix) == other.unit(otherColumns.lowerBound + prefix)
    {
      prefix += 1
    }
    while !graphemes.contains(columns.lowerBound + prefix)
      || !other.graphemes.contains(otherColumns.lowerBound + prefix)
    {
      prefix -= 1
    }
    let suffix = shorter - prefix
    for offset in 0..<suffix
    where unit(columns.upperBound - 1 - offset) != other.unit(otherColumns.upperBound - 1 - offset)
    {
      return nil
    }
    guard graphemes.contains(columns.upperBound - suffix),
      other.graphemes.contains(otherColumns.upperBound - suffix)
    else { return nil }
    return Kept(prefix: prefix, suffix: suffix)
  }

  private func unit(_ column: Int) -> UInt16 { line[line.startIndex + column] }

  private func id(at token: Int) -> Int32? { ids.indices.contains(token) ? ids[token] : nil }
}

extension LineTokens {
  private enum UnitClass {
    case space
    case lower
    case upper
    case digit
    case single

    init(_ unit: UInt16) {
      switch unit {
      case 0x20, 0x09: self = .space
      case 0x61...0x7A: self = .lower
      case 0x41...0x5A: self = .upper
      case 0x30...0x39: self = .digit
      case 0xD7, 0xF7: self = .single
      case 0xC0...0x1FFF: self = LineWords.isCJK(unit) ? .single : .lower
      default: self = .single
      }
    }
  }

  private static func token(
    at start: Int, in line: LineDiff.Line, acronyms: Set<LineDiff.Line>
  ) -> (end: Int, kind: Kind) {
    let next = start + 1
    switch UnitClass(line[start]) {
    case .space: return (next, .space)
    case .digit: return (endOfRun(.digit, from: next, in: line), .other)
    case .lower: return (endOfRun(.lower, from: next, in: line), .letters)
    case .upper:
      let end = endOfRun(.upper, from: next, in: line)
      guard end < line.endIndex, UnitClass(line[end]) == .lower else { return (end, .letters) }
      guard end > next else { return (endOfRun(.lower, from: end, in: line), .letters) }
      return (acronyms.contains(line[start..<end]) ? end : end - 1, .letters)
    case .single: return (next, .other)
    }
  }

  private static func endOfRun(
    _ unitClass: UnitClass, from start: Int, in line: LineDiff.Line
  ) -> Int {
    var index = start
    while index < line.endIndex, UnitClass(line[index]) == unitClass { index += 1 }
    return index
  }

  static func acronyms(in line: LineDiff.Line) -> [LineDiff.Line] {
    var result: [LineDiff.Line] = []
    var start = line.startIndex
    while start < line.endIndex {
      guard UnitClass(line[start]) == .upper else {
        start += 1
        continue
      }
      let end = token(at: start, in: line, acronyms: []).end
      if end - start > 1, UnitClass(line[start + 1]) == .upper { result.append(line[start..<end]) }
      start = end
    }
    return result
  }
}

private struct GraphemeBoundaries {
  private var isInside: [Bool] = []

  init(_ line: LineDiff.Line) {
    guard line.contains(where: { $0 >= 0x300 }) else { return }
    isInside = [Bool](repeating: true, count: line.count + 1)
    var column = 0
    isInside[0] = false
    for character in String(decoding: line, as: UTF16.self) {
      column += character.utf16.count
      isInside[column] = false
    }
  }

  func contains(_ column: Int) -> Bool { isInside.isEmpty || !isInside[column] }
}

struct TokenTable {
  let acronyms: Set<LineDiff.Line>
  private var numbers: [LineDiff.Line: Int32] = [:]

  init(for lines: some Sequence<LineDiff.Line>) {
    acronyms = lines.reduce(into: []) { $0.formUnion(LineTokens.acronyms(in: $1)) }
  }

  mutating func id(of token: LineDiff.Line) -> Int32 {
    if token.count == 1 { return Int32(token[token.startIndex]) }
    if let known = numbers[token] { return known }
    let id = Int32(UInt16.max) + 1 + Int32(numbers.count)
    numbers[token] = id
    return id
  }
}
