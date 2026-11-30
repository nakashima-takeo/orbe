import Foundation

/// 行の並びの寸法——行の位置・高さ・全体の高さと、高さの中の位置から行を引く式。行の列が行の組を読み直したときに 1 回作り、
/// 位置・当たり・見えている範囲・送る位置・錨はどれもこの値から引く。高さが一定の列は掛け算と割り算、行ごとに高さの違う列は
/// 高さの累計と二分探索。
struct RowListMetrics {
  let count: Int
  /// 高さが一定の列の行の高さ（行ごとに違えば nil）。
  private let uniform: CGFloat?
  /// 行ごとに違う列の、行 i の上端（i = 0...count。最後は全体の高さ）。
  private let tops: [CGFloat]
  /// いちばん低い行の高さ（行が無ければ一定の高さ）。
  let minHeight: CGFloat

  /// 高さ `height` の行が `count` 行。
  init(uniform height: CGFloat, count: Int) {
    self.count = count
    uniform = height
    tops = []
    minHeight = height
  }

  /// 行ごとの高さ `heights`。行が無ければ `fallback` の一定の高さとして振る舞う。
  init(heights: [CGFloat], fallback: CGFloat) {
    count = heights.count
    uniform = nil
    var tops = [CGFloat](repeating: 0, count: heights.count + 1)
    for (row, height) in heights.enumerated() { tops[row + 1] = tops[row] + height }
    self.tops = tops
    minHeight = heights.min() ?? fallback
  }

  /// 行の高さの和。
  var total: CGFloat {
    if let uniform { return CGFloat(count) * uniform }
    return tops.last ?? 0
  }

  /// 行 `row` の上端。
  func top(of row: Int) -> CGFloat {
    if let uniform { return CGFloat(row) * uniform }
    return tops[min(max(0, row), count)]
  }

  /// 行 `row` の高さ。
  func height(of row: Int) -> CGFloat {
    if let uniform { return uniform }
    return tops[row + 1] - tops[row]
  }

  /// 高さ `y` に在る行（上端を含み下端を含まない。行の外なら nil）。
  func row(at y: CGFloat) -> Int? {
    guard y >= 0, count > 0 else { return nil }
    if let uniform {
      let row = Int(y / uniform)
      return row < count ? row : nil
    }
    guard y < total else { return nil }
    var low = 0
    var high = count - 1
    while low < high {
      let middle = (low + high + 1) / 2
      if tops[middle] <= y { low = middle } else { high = middle - 1 }
    }
    return low
  }
}
