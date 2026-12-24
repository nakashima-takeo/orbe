/// 1 行を割った語の列。英字などの並びは大文字と小文字の切れ目で割り、数字は並びで 1 語、空白・記号・日本語などの字は
/// 1 字で 1 語（書記素は割らない）。行末の `\r` は画面に出ない字なので数えない。
struct LineTokens {
  enum Kind {
    case space
    case letters
    case other
  }

  /// 語の番号（同じ字の語は同じ番号 → `TokenTable`）。
  private(set) var ids: [Int32] = []
  private(set) var kinds: [Kind] = []
  /// 語の始まりの桁と、最後に行の終わりの桁。
  private var starts: [Int32] = []
  /// 空白を除いた字数。
  private(set) var visibleLength = 0
  /// 行頭の空白の数。
  private(set) var indentation = 0
  /// 行の字。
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

  /// 行の字数。
  var length: Int { line.count }

  func columns(_ tokens: Range<Int>) -> Range<Int> {
    Int(starts[tokens.lowerBound])..<Int(starts[tokens.upperBound])
  }

  func length(_ tokens: Range<Int>) -> Int { columns(tokens).count }

  /// 語 `token` の字。
  func units(of token: Int) -> LineDiff.Line { units(in: columns(token..<(token + 1))) }

  /// 桁 `columns` の字。
  func units(in columns: Range<Int>) -> LineDiff.Line {
    line[(line.startIndex + columns.lowerBound)..<(line.startIndex + columns.upperBound)]
  }

  /// 空白でない字の桁（ほかの字と 1 つの書記素になる空白は、空白とみなさない）。
  var visibleColumns: [Int] {
    line.indices.map { $0 - line.startIndex }.filter {
      UnitClass(unit($0)) != .space || !graphemes.contains($0) || !graphemes.contains($0 + 1)
    }
  }

  /// 空白でない字の並び。書記素の途中の字は、書記素の始まりの字と区別する（空白の有無で書記素のまとまりが変わる 2 行は、同じ
  /// 並びにならない）。
  var visibleUnits: [Int32] {
    visibleColumns.map { Int32(unit($0)) | (graphemes.contains($0) ? 0 : 1 << 16) }
  }

  /// 語 `tokens` の、空白を除いた字数。
  func visibleLength(of tokens: Range<Int>) -> Int {
    tokens.reduce(0) { kinds[$1] == .space ? $0 : $0 + length($1..<($1 + 1)) }
  }

  /// 行の最後の、空白でない語の番号（無ければ nil）。
  var lastVisibleID: Int32? { kinds.lastIndex { $0 != .space }.map { ids[$0] } }

  /// 空白を除いた字が、並びを保って、行 `other` にすべてあるか。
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

  /// 字を足しただけの 2 語の、両側に残る字——語の頭から `prefix` 字と、終わりから `suffix` 字。
  struct Kept {
    let prefix: Int
    let suffix: Int

    var length: Int { prefix + suffix }
  }

  /// 英字の語 `token` と、行 `other` の英字の語 `otherToken` の、両側に残る字。
  /// 片方がもう片方の 1 か所に字を足しただけなら返し（書記素の途中では分けない）、そうでなければ nil。残る字が 3 字に届かず、
  /// 長い方の語の半分も越えないなら、書き換えた語に偶然残った字とみなして nil を返す——前後の語が両側で同じなら、その 1 語
  /// だけの書き換えなので、偶然とはみなさない（どちらも字下げの直後の語なら、字下げが違っても、前は同じとみなす）。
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

  /// 語 `token` の番号（行の外なら nil）。
  private func id(at token: Int) -> Int32? { ids.indices.contains(token) ? ids[token] : nil }
}

/// 語の割り方。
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
      // ラテン・ギリシャ・キリルなどの、語を空白で区切る文字。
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
      // 大文字の並びの最後の字は、続く小文字と 1 語になる。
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

  /// 行 `line` の中で 1 語になる、2 字以上の大文字の並び。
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

/// 行の中の、書記素の境の桁。結合しうる字の無い行では、どの桁も境。
private struct GraphemeBoundaries {
  /// 桁ごとに、書記素の途中か（どの桁も境なら空）。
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

/// 語に番号を振る表。1 字の語は字がそのまま番号になる。
struct TokenTable {
  /// 1 語にする大文字の並び。大文字の並びに小文字が続く所は、最後の大文字の前（`URLSession`）でも、並びの後（`URLs`）でも
  /// 割れるので、比べる行のどこかで 1 語になっている並びなら、その後で割る。
  let acronyms: Set<LineDiff.Line>
  private var numbers: [LineDiff.Line: Int32] = [:]

  /// 行 `lines` の語の表。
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
