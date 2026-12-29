import Foundation

extension TextRope {
  public func utf8Length(ofRows rows: Range<Int>) -> Int {
    utf8Start(ofRow: rows.upperBound) - utf8Start(ofRow: rows.lowerBound)
  }

  public func utf8Starts(ofAscendingRows rows: [Int]) -> [Int] {
    guard !rows.isEmpty else { return [] }
    if rows.count * 4 < chunks.count {
      return utf8StartsByLocate(ofAscendingRows: rows)
    }
    var result: [Int] = []
    result.reserveCapacity(rows.count)
    var elements = chunks.elements(from: 0)
    var chunk = elements.next()
    var newlinesBefore = 0
    var utf8Before = 0
    var previous = Int.min
    for row in rows {
      precondition(previous <= row, "行の列は減らない")
      previous = row
      guard row > 0 else {
        result.append(0)
        continue
      }
      guard row < lineCount else {
        result.append(utf8Length)
        continue
      }
      let newline = row - 1
      while let current = chunk, newline - newlinesBefore >= current.newlines.count {
        newlinesBefore += current.summary.newlines
        utf8Before += current.summary.utf8
        chunk = elements.next()
      }
      result.append(utf8Before + Int(chunk!.newlinesUTF8[newline - newlinesBefore]) + 1)
    }
    return result
  }

  private func utf8StartsByLocate(ofAscendingRows rows: [Int]) -> [Int] {
    var result: [Int] = []
    result.reserveCapacity(rows.count)
    var current: Chunk?
    var newlinesBefore = 0
    var utf8Before = 0
    var previous = Int.min
    for row in rows {
      precondition(previous <= row, "行の列は減らない")
      previous = row
      guard row > 0 else {
        result.append(0)
        continue
      }
      guard row < lineCount else {
        result.append(utf8Length)
        continue
      }
      let newline = row - 1
      if let chunk = current, newline - newlinesBefore < chunk.newlines.count {
        result.append(utf8Before + Int(chunk.newlinesUTF8[newline - newlinesBefore]) + 1)
        continue
      }
      let (index, before) = chunks.locate(newline, by: \.newlines)
      let chunk = chunks[index]
      current = chunk
      newlinesBefore = before.newlines
      utf8Before = before.utf8
      result.append(utf8Before + Int(chunk.newlinesUTF8[newline - newlinesBefore]) + 1)
    }
    return result
  }

  private func utf8Start(ofRow row: Int) -> Int {
    guard row > 0 else { return 0 }
    guard row < lineCount else { return utf8Length }
    let (index, before) = chunks.locate(row - 1, by: \.newlines)
    return before.utf8 + Int(chunks[index].newlinesUTF8[row - 1 - before.newlines]) + 1
  }
}
