import Foundation
import OrbeEditorCore

/// 行 1 つに重ねるもの。選択と未確定の範囲は本文のオフセット、キャレットと落とす位置は文書の列。
struct RowOverlays {
  /// 行の中身の区間（改行と行末の `\r` を除く）。選択か変換中の文字が掛かる行だけ。
  var content: NSRange?
  var selections: [NSRange]
  var carets: [Int]
  /// キャレットのうち付きのあるもの（昇順）。
  var upstream: [Int] = []
  /// 行に掛かる未確定の範囲と、その見た目（文節の範囲は未確定の先頭から）。
  let marked: [NSRange]
  let appearance: MarkedAppearance
  var drop: Int?

  /// 位置と x の対応（組版の `CaretMap`）が要るか。
  var needsCarets: Bool {
    !selections.isEmpty || !carets.isEmpty || !marked.isEmpty || drop != nil
  }

  /// 段 `range` に重ねるもの（`map` は行の対応）。選択は段に掛かるものだけに切り（最後の段は改行を含む選択も）、キャレットは
  /// 段の区間に掛かるものだけを引く——1 行に多くの選択とキャレットがあっても、段ごとに行の全部を走査しない。
  func segment(_ range: SegmentRange, _ map: ShownMap) -> SegmentOverlays {
    guard needsCarets else { return SegmentOverlays() }
    let columns = map.column(at: range.start)...(range.end.map(map.column) ?? .max)
    var result = SegmentOverlays()
    if let content {
      let lineColumns = { (range: NSRange) in
        let end = max(content.location, min(NSMaxRange(range), NSMaxRange(content)))
        return min(range.location, end) - content.location..<end - content.location
      }
      let tail = range.end.map { _ in content.location + columns.upperBound } ?? .max
      for selection in Highlights.slice(selections, content.location + columns.lowerBound..<tail) {
        result.selections.append(
          SegmentOverlays.Selection(
            ranges: map.shown(ofColumns: lineColumns(selection), in: range),
            extendsLineEnd: range.end == nil && NSMaxRange(selection) > NSMaxRange(content)))
      }
      result.marked = marked.map { marked in
        SegmentOverlays.Marked(
          ranges: map.shown(ofColumns: lineColumns(marked), in: range), filled: appearance.filled,
          clauses: appearance.clauses.map { clause in
            let part = NSRange(
              location: marked.location + clause.range.location, length: clause.range.length)
            return (map.shown(ofColumns: lineColumns(part), in: range), clause)
          })
      }
    }
    let raised = Self.slice(upstream, columns)
    let place = { (column: Int, upstream: Bool) -> ShownOffset? in
      let offset = map.shown(ofColumn: column, upstream: upstream)
      return range.holds(offset, upstream: upstream) ? offset.relative(to: range.start) : nil
    }
    result.carets = Self.slice(carets, columns).compactMap { place($0, Self.contains(raised, $0)) }
    result.drop = drop.flatMap { place($0, false) }
    return result
  }

  /// 昇順の列 `items` のうち、`window` の中の値（二分探索）。
  private static func slice(_ items: [Int], _ window: ClosedRange<Int>) -> ArraySlice<Int> {
    var low = 0
    var high = items.count
    while low < high {
      let mid = (low + high) / 2
      if items[mid] < window.lowerBound { low = mid + 1 } else { high = mid }
    }
    var end = low
    while end < items.count, items[end] <= window.upperBound { end += 1 }
    return items[low..<end]
  }

  /// 昇順の列 `items` が `value` を持つか（二分探索）。
  private static func contains(_ items: ArraySlice<Int>, _ value: Int) -> Bool {
    var low = items.startIndex
    var high = items.endIndex
    while low < high {
      let mid = (low + high) / 2
      if items[mid] < value { low = mid + 1 } else { high = mid }
    }
    return low < items.endIndex && items[low] == value
  }
}

/// 段 1 つに重ねるもの。位置はどれも段の頭から数えた描く位置。
struct SegmentOverlays {
  struct Selection {
    var ranges: [Range<ShownOffset>]
    /// 改行を含む選択を行の右端から伸ばす（行の最後の段だけ）。
    var extendsLineEnd: Bool
  }

  /// 未確定の範囲 1 つ——既定の地で塗るかと、文節ごとの区間。
  struct Marked {
    var ranges: [Range<ShownOffset>]
    var filled: Bool
    var clauses: [(ranges: [Range<ShownOffset>], clause: MarkedClause)]
  }

  var selections: [Selection] = []
  var marked: [Marked] = []
  var carets: [ShownOffset] = []
  var drop: ShownOffset?
}
