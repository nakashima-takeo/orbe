import SwiftUI

enum StatusTabLayout {
  static func singletons(count: Int) -> [Range<Int>] {
    (0..<count).map { $0..<($0 + 1) }
  }

  static func isGroup(_ range: Range<Int>) -> Bool { range.count >= 2 }

  struct Accessories {
    let plusSegment: Int?
    let trailingWidth: CGFloat
  }

  static func widths(
    naturals: [CGFloat], segments: [Range<Int>], available: CGFloat, accessories: Accessories
  ) -> [CGFloat] {
    let capped = naturals.map { min(max($0, Chrome.tabMinWidth), Chrome.tabMaxWidth) }
    guard !capped.isEmpty else { return [] }
    let gaps = Chrome.tabGap * CGFloat(segments.count)
    let bars = DSSegmentBar.width * CGFloat(segments.filter(isGroup).count)
    let plus = accessories.plusSegment == nil ? 0 : DSSegmentPlus.width
    let room = available - gaps - accessories.trailingWidth - bars - plus
    if capped.reduce(0, +) <= room { return capped }

    var result = capped
    var frozen = [Bool](repeating: false, count: capped.count)
    while true {
      let flexTotal = zip(capped, frozen).filter { !$0.1 }.map(\.0).reduce(0, +)
      let frozenTotal = zip(result, frozen).filter { $0.1 }.map(\.0).reduce(0, +)
      let target = room - frozenTotal
      guard flexTotal > 0 else { break }
      let scale = target / flexTotal
      var changed = false
      for i in result.indices where !frozen[i] {
        let w = capped[i] * scale
        if w < Chrome.tabMinWidth {
          result[i] = Chrome.tabMinWidth
          frozen[i] = true
          changed = true
        } else {
          result[i] = w
        }
      }
      if !changed { break }
    }
    return result
  }

  struct CellFrame {
    let x: CGFloat
    let width: CGFloat
    var midX: CGFloat { x + width / 2 }
    var maxX: CGFloat { x + width }
  }

  struct SegmentFrame {
    let range: Range<Int>
    let x: CGFloat
    let width: CGFloat
    let cellsMaxX: CGFloat
    let isGroup: Bool
    var midX: CGFloat { x + width / 2 }
    var maxX: CGFloat { x + width }
  }

  struct Geometry {
    let cells: [CellFrame]
    let segments: [SegmentFrame]
    var rowEnd: CGFloat { segments.last?.maxX ?? 0 }
    func segment(containing i: Int) -> SegmentFrame {
      guard let seg = segments.first(where: { $0.range.contains(i) }) else {
        preconditionFailure("cell \(i) belongs to no segment")
      }
      return seg
    }
    var count: Int { cells.count }
  }

  static func geometry(widths: [CGFloat], segments: [Range<Int>], plusSegment: Int?) -> Geometry {
    var cells: [CellFrame] = []
    var segs: [SegmentFrame] = []
    var x: CGFloat = 0
    for (s, r) in segments.enumerated() {
      let group = isGroup(r)
      let x0 = x
      if group { x += DSSegmentBar.width }
      for i in r {
        let w = widths.indices.contains(i) ? widths[i] : 0
        cells.append(CellFrame(x: x, width: w))
        x += w
      }
      let cellsMaxX = x
      if s == plusSegment { x += DSSegmentPlus.width }
      segs.append(
        SegmentFrame(range: r, x: x0, width: x - x0, cellsMaxX: cellsMaxX, isGroup: group))
      x += Chrome.tabGap
    }
    return Geometry(cells: cells, segments: segs)
  }
}
