import Foundation

/// 行頭の UTF-8 の位置——塊の要約と、塊の中の改行の UTF-8 の位置から引く（塊の中を読まない）。
extension TextRope {
  /// 行の区間 `rows`（行頭から次の区間の行頭まで。行の数を越える行は本文の終わり）を UTF-8 にしたときのバイト数（数え方は
  /// `utf8Length` と同じ）。塊の要約と、塊の中の改行の UTF-8 の位置を引くので、木の深さに比例する（塊の中を読まない）。
  public func utf8Length(ofRows rows: Range<Int>) -> Int {
    utf8Start(ofRow: rows.upperBound) - utf8Start(ofRow: rows.lowerBound)
  }

  /// 減らない行の列 `rows` それぞれの、行頭より前を UTF-8 にしたときのバイト数（`utf8Length(ofRows: 0..<row)` と同じ値。
  /// 行の数を越える行は本文の全部）。行数が塊の数に比べて少なければ木から直接引き（同じ塊の続きは再探索しない）、
  /// 多ければ塊を前から 1 度だけ辿る。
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

  /// 行 `row` の行頭より前を UTF-8 にしたときのバイト数（行の数を越える行は本文の全部）。
  private func utf8Start(ofRow row: Int) -> Int {
    guard row > 0 else { return 0 }
    guard row < lineCount else { return utf8Length }
    let (index, before) = chunks.locate(row - 1, by: \.newlines)
    return before.utf8 + Int(chunks[index].newlinesUTF8[row - 1 - before.newlines]) + 1
  }
}
