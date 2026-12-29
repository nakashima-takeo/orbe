enum OrderedMatching {
  private static let reach = 25
  private static let maximumWholeProduct = 25_000

  typealias Match = (old: Int, new: Int)

  static func best(_ old: Int, _ new: Int, score: (_ old: Int, _ new: Int) -> Int32) -> [Match] {
    guard old > 0, new > 0 else { return [] }
    guard old > new else {
      return matches(few: old, many: new, score: score).map { ($0.few, $0.many) }
    }
    return matches(few: new, many: old) { score($1, $0) }.map { ($0.many, $0.few) }
  }

  private static func matches(
    few: Int, many: Int, score: (_ few: Int, _ many: Int) -> Int32
  ) -> [(few: Int, many: Int)] {
    let isWhole = few * many <= maximumWholeProduct
    let windows = (0..<few).map { row -> Range<Int> in
      guard !isWhole else { return 0..<many }
      let center = row * many / few
      return max(0, center - reach)..<min(many, center + reach + 1)
    }
    var starts = [0]
    for window in windows { starts.append(starts[starts.count - 1] + window.count) }
    var scores = [Int32](repeating: 0, count: starts[few])
    var totals = scores
    let total = { (totals: [Int32], row: Int, column: Int) -> Int32 in
      guard row < windows.count, column < windows[row].upperBound else { return 0 }
      return totals[starts[row] + max(0, column - windows[row].lowerBound)]
    }
    for row in (0..<few).reversed() {
      let window = windows[row]
      for column in window.reversed() {
        let index = starts[row] + column - window.lowerBound
        let score = score(row, column)
        var best = max(total(totals, row + 1, column), total(totals, row, column + 1))
        if score > 0 { best = max(best, total(totals, row + 1, column + 1) + score) }
        scores[index] = score
        totals[index] = best
      }
    }
    var result: [(few: Int, many: Int)] = []
    var (row, column) = (0, 0)
    while row < few {
      let window = windows[row]
      column = max(column, window.lowerBound)
      guard column < window.upperBound else {
        row += 1
        continue
      }
      let index = starts[row] + column - window.lowerBound
      let score = scores[index]
      if score > 0, totals[index] == total(totals, row + 1, column + 1) + score {
        result.append((row, column))
        (row, column) = (row + 1, column + 1)
      } else if total(totals, row + 1, column) == totals[index] {
        row += 1
      } else {
        column += 1
      }
    }
    return result
  }
}
