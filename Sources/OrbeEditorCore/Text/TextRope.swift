import Foundation

public struct TextRope: Sendable {
  static let maximumChunk = 1024
  static let minimumChunk = 512

  private(set) var chunks: SummaryTree<Chunk>

  public init(_ string: String = "") {
    chunks = SummaryTree(Self.chunked(ContiguousArray(string.utf16)[...]))
  }

  public var length: Int { chunks.summary.utf16 }

  public var utf8Length: Int { chunks.summary.utf8 }

  public var lineCount: Int { chunks.summary.newlines + 1 }

  public func lineStart(_ row: Int) -> Int {
    guard row > 0 else { return 0 }
    guard row < lineCount else { return length }
    let (index, before) = chunks.locate(row - 1, by: \.newlines)
    return before.utf16 + Int(chunks[index].newlines[row - 1 - before.newlines]) + 1
  }

  public func lineEnd(_ row: Int) -> Int {
    row + 1 < lineCount ? lineStart(row + 1) : length
  }

  public func contentRange(ofRow row: Int) -> NSRange {
    guard row >= 0 else { return NSRange(location: 0, length: 0) }
    guard row < lineCount else { return NSRange(location: length, length: 0) }
    let start = lineStart(row)
    var end = row + 1 < lineCount ? lineStart(row + 1) - 1 : length
    if end > start, units(in: NSRange(location: end - 1, length: 1)).first == 0x0D { end -= 1 }
    return NSRange(location: start, length: end - start)
  }

  public func row(containing offset: Int) -> Int {
    let offset = min(max(0, offset), length)
    guard let (index, before) = chunk(containing: offset) else { return 0 }
    return before.newlines + chunks[index].newlines(before: offset - before.utf16)
  }

  public func point(at offset: Int) -> TextPoint {
    let row = row(containing: offset)
    return TextPoint(row: row, column: offset - lineStart(row))
  }

  public func rows(of range: NSRange) -> ClosedRange<Int> {
    let first = row(containing: range.location)
    let last = range.length > 0 ? row(containing: NSMaxRange(range) - 1) : first
    return first...max(first, last)
  }

  public func rows(ofAscending ranges: [NSRange]) -> [ClosedRange<Int>] {
    guard let first = ranges.first else { return [] }
    var cursor = RowCursor(self, from: first.location)
    return ranges.map { range in
      let start = cursor.row(at: range.location)
      let last = range.length > 0 ? cursor.row(at: NSMaxRange(range) - 1) : start
      return start...max(start, last)
    }
  }

  private struct RowCursor {
    private var chunks: SummaryTree<Chunk>.Elements
    private var current: Chunk?
    private var chunkStart = 0
    private var newlinesBefore = 0

    init(_ rope: TextRope, from offset: Int) {
      guard let (index, before) = rope.chunk(containing: min(max(0, offset), rope.length)) else {
        chunks = rope.chunks.elements(from: 0)
        return
      }
      chunks = rope.chunks.elements(from: index)
      current = chunks.next()
      chunkStart = before.utf16
      newlinesBefore = before.newlines
    }

    mutating func row(at offset: Int) -> Int {
      guard var chunk = current else { return 0 }
      while offset >= chunkStart + chunk.units.count, let next = chunks.next() {
        newlinesBefore += chunk.summary.newlines
        chunkStart += chunk.units.count
        chunk = next
      }
      current = chunk
      let local = min(max(0, offset - chunkStart), chunk.units.count)
      return newlinesBefore + chunk.newlines(before: local)
    }
  }

  public func units(in range: NSRange) -> ContiguousArray<UInt16> {
    let start = min(max(0, range.location), length)
    let end = min(max(start, NSMaxRange(range)), length)
    var result = ContiguousArray<UInt16>()
    guard start < end, let (index, before) = chunk(containing: start) else { return result }
    result.reserveCapacity(end - start)
    var chunkStart = before.utf16
    for chunk in chunks.elements(from: index) {
      let from = max(start - chunkStart, 0)
      let to = min(end - chunkStart, chunk.units.count)
      result.append(contentsOf: chunk.units[from..<to])
      chunkStart += chunk.units.count
      if chunkStart >= end { break }
    }
    return result
  }

  public func lineStarts(_ rows: Range<Int>) -> [Int] {
    var result: [Int] = []
    result.reserveCapacity(rows.count + 1)
    var row = rows.lowerBound
    if row <= 0 {
      result.append(0)
      row = 1
    }
    var chunk: Chunk?
    var chunkStart = 0
    var newlinesBefore = 0
    while row <= rows.upperBound, row < lineCount {
      let newline = row - 1
      if chunk.map({ newline - newlinesBefore >= $0.newlines.count }) ?? true {
        let (index, before) = chunks.locate(newline, by: \.newlines)
        chunk = chunks[index]
        chunkStart = before.utf16
        newlinesBefore = before.newlines
      }
      result.append(chunkStart + Int(chunk!.newlines[newline - newlinesBefore]) + 1)
      row += 1
    }
    while row <= rows.upperBound {
      result.append(length)
      row += 1
    }
    return result
  }

  public func lineHeads(_ rows: Range<Int>, limit: Int) -> LineHeads {
    let starts = lineStarts(rows)
    var units = ContiguousArray<UInt16>()
    units.reserveCapacity(min(starts[rows.count] - starts[0], rows.count * limit))
    var bounds = [0]
    bounds.reserveCapacity(starts.count)
    var index = 0
    var chunkStart = 0
    var piece: Chunk?
    for row in 0..<rows.count {
      var from = starts[row]
      let to = min(starts[row + 1], from + limit)
      while from < to {
        if piece.map({ from >= chunkStart + $0.units.count }) ?? true {
          if let current = piece, from == chunkStart + current.units.count {
            index += 1
            chunkStart = from
          } else if let (found, before) = chunk(containing: from) {
            index = found
            chunkStart = before.utf16
          }
          piece = chunks[index]
        }
        guard let current = piece else { break }
        let end = min(to - chunkStart, current.units.count)
        units.append(contentsOf: current.units[(from - chunkStart)..<end])
        from = chunkStart + end
      }
      bounds.append(units.count)
    }
    return LineHeads(starts: starts, units: units, bounds: bounds)
  }

  public func substring(_ range: NSRange) -> String {
    let units = units(in: range)
    return units.withUnsafeBufferPointer { buffer in
      guard let base = buffer.baseAddress else { return "" }
      return String(utf16CodeUnits: base, count: buffer.count)
    }
  }

  static let chunkCapacity = maximumChunk + 1

  func copyChunk(at offset: Int, into buffer: UnsafeMutableBufferPointer<UInt16>) -> Int {
    guard offset >= 0, offset < length, let (index, before) = chunk(containing: offset) else {
      return 0
    }
    let units = chunks[index].units
    let start = offset - before.utf16
    let count = min(units.count - start, buffer.count)
    units.withUnsafeBufferPointer { source in
      _ = buffer.initialize(fromContentsOf: source[start..<(start + count)])
    }
    return count
  }

  public func contiguousUnits() -> ContiguousArray<UInt16> {
    var result = ContiguousArray<UInt16>()
    result.reserveCapacity(length)
    for chunk in chunks.elements(from: 0) { result.append(contentsOf: chunk.units) }
    return result
  }

  public func utf8Data() -> Data {
    Data(String(decoding: contiguousUnits(), as: UTF16.self).utf8)
  }

  public func hasSameContent(as other: TextRope) -> Bool {
    guard length == other.length else { return false }
    var mine = chunks.elements(from: 0)
    var theirs = other.chunks.elements(from: 0)
    var left = ArraySlice<UInt16>()
    var right = ArraySlice<UInt16>()
    var remaining = length
    while remaining > 0 {
      if left.isEmpty, let next = mine.next() { left = next.units[...] }
      if right.isEmpty, let next = theirs.next() { right = next.units[...] }
      let count = min(left.count, right.count)
      let same = left.withUnsafeBytes { lhs in
        right.withUnsafeBytes { rhs in
          memcmp(lhs.baseAddress!, rhs.baseAddress!, count * MemoryLayout<UInt16>.stride) == 0
        }
      }
      guard same else { return false }
      left = left.dropFirst(count)
      right = right.dropFirst(count)
      remaining -= count
    }
    return true
  }

  public var utf16: UTF16View { UTF16View(chunks: chunks.elements(from: 0)) }

  public struct UTF16View: Sequence, IteratorProtocol {
    fileprivate var chunks: SummaryTree<Chunk>.Elements
    private var current = ContiguousArray<UInt16>()
    private var position = 0

    fileprivate init(chunks: SummaryTree<Chunk>.Elements) {
      self.chunks = chunks
    }

    public mutating func next() -> UInt16? {
      while position == current.count {
        guard let chunk = chunks.next() else { return nil }
        current = chunk.units
        position = 0
      }
      defer { position += 1 }
      return current[position]
    }
  }

  public mutating func replace(_ range: NSRange, with replacement: String) {
    replace(range, with: ContiguousArray(replacement.utf16))
  }

  public mutating func replace(_ range: NSRange, with inserted: ContiguousArray<UInt16>) {
    let start = min(max(0, range.location), length)
    let end = min(max(start, NSMaxRange(range)), length)
    guard let (first, firstBefore) = chunk(containing: start) else {
      chunks = SummaryTree(Self.chunked(inserted[...]))
      return
    }
    let (last, lastBefore) = end > start ? chunk(containing: end - 1)! : (first, firstBefore)
    var lower = first
    var upper = last
    var units = ContiguousArray(chunks[first].units[..<(start - firstBefore.utf16)])
    units.append(contentsOf: inserted)
    units.append(contentsOf: chunks[last].units[(end - lastBefore.utf16)...])
    if units.count < Self.minimumChunk {
      if upper + 1 < chunks.count {
        upper += 1
        units.append(contentsOf: chunks[upper].units)
      } else if lower > 0 {
        lower -= 1
        units.insert(contentsOf: chunks[lower].units, at: 0)
      }
    }
    chunks.replaceSubrange(lower..<(upper + 1), with: Self.chunked(units[...]))
  }

  private func chunk(containing offset: Int) -> (Int, Summary)? {
    guard !chunks.isEmpty else { return nil }
    guard offset < length else {
      let index = chunks.count - 1
      return (index, chunks.prefix(upTo: index))
    }
    return chunks.locate(max(0, offset), by: \.utf16)
  }

  private static func chunked(_ units: ArraySlice<UInt16>) -> [Chunk] {
    guard !units.isEmpty else { return [] }
    let parts = (units.count + maximumChunk - 1) / maximumChunk
    var result: [Chunk] = []
    result.reserveCapacity(parts)
    var start = units.startIndex
    for part in 1...parts {
      var cut = units.startIndex + units.count * part / parts
      if cut < units.endIndex, UTF16.isLeadSurrogate(units[cut - 1]),
        UTF16.isTrailSurrogate(units[cut])
      {
        cut += 1
      }
      guard cut > start else { continue }
      result.append(Chunk(ContiguousArray(units[start..<cut])))
      start = cut
    }
    return result
  }
}

public struct LineHeads: Sendable {
  public let starts: [Int]
  let units: ContiguousArray<UInt16>
  let bounds: [Int]

  public var unitCount: Int { units.count }

  public func head(_ index: Int) -> ArraySlice<UInt16> {
    units[bounds[index]..<bounds[index + 1]]
  }

  public func isComplete(_ index: Int) -> Bool {
    bounds[index + 1] - bounds[index] == starts[index + 1] - starts[index]
  }
}
