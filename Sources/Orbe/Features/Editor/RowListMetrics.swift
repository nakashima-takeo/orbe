import Foundation

struct RowListMetrics {
  let count: Int
  private let uniform: CGFloat?
  private let tops: [CGFloat]
  let minHeight: CGFloat

  init(uniform height: CGFloat, count: Int) {
    self.count = count
    uniform = height
    tops = []
    minHeight = height
  }

  init(heights: [CGFloat], fallback: CGFloat) {
    count = heights.count
    uniform = nil
    var tops = [CGFloat](repeating: 0, count: heights.count + 1)
    for (row, height) in heights.enumerated() { tops[row + 1] = tops[row] + height }
    self.tops = tops
    minHeight = heights.min() ?? fallback
  }

  var total: CGFloat {
    if let uniform { return CGFloat(count) * uniform }
    return tops.last ?? 0
  }

  func top(of row: Int) -> CGFloat {
    if let uniform { return CGFloat(row) * uniform }
    return tops[row]
  }

  func height(of row: Int) -> CGFloat {
    if let uniform { return uniform }
    return tops[row + 1] - tops[row]
  }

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
