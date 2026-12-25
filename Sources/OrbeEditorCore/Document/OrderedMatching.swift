/// 2 つの列の要素を、順序を保って 1 対 1 に組み合わせる。
enum OrderedMatching {
  /// 少ない側の 1 つと比べる、多い側の幅の片側（数の比で対応する位置の前後にこの数ずつ）。
  private static let reach = 25
  /// 両側の数の積がこれ以下なら、全部の組を比べる。
  private static let maximumWholeProduct = 25_000

  typealias Match = (old: Int, new: Int)

  /// 書き換え前の `old` 個と後の `new` 個の組み合わせのうち、点 `score`（0 なら組にしない）の合計が最大のもの。
  /// 比べる幅は少ない側の要素ごとに決めるので、変更を逆向きに見ても比べる組は変わらない。
  /// `score` は、少ない側の 1 つごとに続けて呼ぶ。
  static func best(_ old: Int, _ new: Int, score: (_ old: Int, _ new: Int) -> Int32) -> [Match] {
    guard old > 0, new > 0 else { return [] }
    guard old > new else {
      return matches(few: old, many: new, score: score).map { ($0.few, $0.many) }
    }
    return matches(few: new, many: old) { score($1, $0) }.map { ($0.many, $0.few) }
  }

  /// 少ない側 `few` 個と多い側 `many` 個の組。`totals` は、少ない側の要素以降と多い側の要素以降で作れる合計の最大（少ない側の
  /// 要素ごとに、比べる幅の分だけ持つ）。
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
