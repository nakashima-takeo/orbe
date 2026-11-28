import Foundation
import OrbeEditorCore

/// 対——スクロールを共にする 2 面の、上から同じ順番の項目（文書の行と差し込んだ行。絵の差し込みと空きは数えない）どうし。
/// 2 面とも折り返しているとき、対の項目の高さを、段の多い方に揃える（項目の数が違えば、短い方の数までが対を持ち、残りは
/// 高さ = 段の数）。揃えた高さは導いた値で、2 つの縦の並びの折り返しの木に書く——書くのは `pair` だけ。
extension RowLayout {
  /// 項目の数（折り返さない並びでは、対を持たないので 0）。
  var itemCount: Int { wrapping.map { $0.lines.lineCount + insertedCount } ?? 0 }

  /// 文書の行 `line`（`0...行数`）の項目の番号——その行より上の、文書の行と差し込んだ行の数。
  func itemIndex(ofLine line: Int) -> Int {
    let above = blocks(above: line)
    return line + (above < count ? insertedStarts[above] : insertedCount)
  }

  /// 差し込んだ行だけを数えた座標 `row` が指す項目の番号（行の前に差し込んだ行が無ければ、文書の行）。
  func itemIndex(of row: LineRow) -> Int {
    guard row.offset < 0 else { return itemIndex(ofLine: row.line) }
    let range = blocks(above: row.line - 1)..<blocks(above: row.line)
    let first = range.isEmpty ? insertedCount : insertedStarts[range.lowerBound]
    let end = range.upperBound < count ? insertedStarts[range.upperBound] : insertedCount
    return row.line + max(first, end + max(row.offset, first - end))
  }

  /// 項目 `index` の折り返し（1 段の項目は nil）と段の数。項目が無ければ nil。
  func segments(ofItem index: Int) -> (wrap: WrappedLine?, count: Int)? {
    guard let wrapping, index >= 0, index < itemCount else { return nil }
    let cursor = ItemCursor(self, from: index)
    let wrap =
      cursor.isInserted
      ? wrapping.inserted.wrap(ofLine: cursor.inserted) : wrapping.lines.wrap(ofLine: cursor.line)
    return (wrap, wrap?.segments ?? 1)
  }

  /// 揃え直す項目——`all` か、項目の番号の区間の列（昇順。2 つの並びに共通の番号）。
  enum PairSpan: Equatable {
    case items([Range<Int>])
    case all
  }

  /// 2 つの並び `a`・`b` の、`span` の対の項目の高さを、段の多い方に揃える。どちらかが折り返していなければ、対は無い——
  /// `span` が `all` のとき、折り返している方の項目の高さを段の数に戻す。高さを書くのは、今の高さと違う項目だけ。
  static func pair(_ a: inout RowLayout, _ b: inout RowLayout, _ span: PairSpan) {
    guard a.wrapping != nil, b.wrapping != nil else {
      guard span == .all else { return }
      a.resetItemHeights()
      b.resetItemHeights()
      return
    }
    let ranges: [Range<Int>]
    switch span {
    case .all: ranges = [0..<max(a.itemCount, b.itemCount)]
    case .items(let items):
      // 区間が多ければ（複数カーソルの打鍵）、区間ごとに木を引く代わりに、最初から最後までを 1 度辿る。
      let elements = max(a.elementCount, b.elementCount)
      let merged = items.count * 64 >= elements && items.count > 1
      ranges =
        merged
        ? [items[0].lowerBound..<(items.map(\.upperBound).max() ?? 0)] : items
    }
    for range in ranges where !range.isEmpty {
      var (inA, inB) = (
        ItemCursor(a, from: range.lowerBound), ItemCursor(b, from: range.lowerBound)
      )
      var (editsA, editsB) = (ItemHeights(), ItemHeights())
      while inA.index < range.upperBound, inA.count > 0 || inB.count > 0 {
        // 揃っているまとまり（1 段で高さ 1 の項目の続きどうし・相手の無い、高さが段の数の項目の続き）は、まとめて飛ばす。
        var run = 1
        if inA.count > 0, inB.count > 0 {
          let height = max(inA.segments, inB.segments)
          if height == 1, inA.height == 1, inB.height == 1 { run = min(inA.count, inB.count) }
          editsA.note(inA, height)
          editsB.note(inB, height)
        } else if inA.count > 0 {
          if inA.height == inA.segments { run = inA.count }
          editsA.note(inA, inA.segments)
        } else {
          if inB.height == inB.segments { run = inB.count }
          editsB.note(inB, inB.segments)
        }
        run = min(run, range.upperBound - inA.index)
        inA.advance(run)
        inB.advance(run)
      }
      a.setItemHeights(lines: editsA.lines, inserted: editsA.inserted)
      b.setItemHeights(lines: editsB.lines, inserted: editsB.inserted)
    }
  }

  /// 折り返しの木の要素の数（文書の行の木と差し込んだ行の木の和）。
  private var elementCount: Int {
    wrapping.map { $0.lines.elementCount + $0.inserted.elementCount } ?? 0
  }

  /// 書く高さ——文書の行と、差し込んだ行（どちらも昇順に積む）。
  private struct ItemHeights {
    var lines: [(line: Int, height: Int)] = []
    var inserted: [(line: Int, height: Int)] = []

    /// `cursor` の今の項目の高さが `height` でなければ、書く高さに積む。
    mutating func note(_ cursor: ItemCursor, _ height: Int) {
      guard cursor.height != height else { return }
      if cursor.isInserted {
        inserted.append((cursor.inserted, height))
      } else {
        lines.append((cursor.line, height))
      }
    }
  }

  /// 項目を上から読む口——今の項目から続く、同じ木の同じ形の項目のまとまり（1 段で高さ 1 の項目の続きは、その残りの数。
  /// ほかは 1 つずつ）。塊と木の要素の単位で進み、項目ごとには木を引かない。
  struct ItemCursor {
    private let boundaries: [Int]
    private let contents: [Content]
    private let insertedStarts: [Int]
    private let lineCount: Int
    private let insertedCount: Int
    private var lines: LineWraps.Cursor
    private var insertions: LineWraps.Cursor
    /// 次の差し込んだ行を持つ塊と、その塊の差し込んだ行の終わり（上から数えた番号）。
    private var block: Int
    private var blockEnd = 0
    /// 今の項目の番号と、次の文書の行・次の差し込んだ行（上から数えた番号）。
    private(set) var index: Int
    private(set) var line: Int
    private(set) var inserted: Int
    /// 今のまとまりが差し込んだ行か・項目の数（終わりなら 0）・段の数・高さ。
    private(set) var isInserted = false
    private(set) var count = 0
    private(set) var segments = 1
    private(set) var height = 1

    /// 折り返している並び `layout` の項目 `index`（`0...項目の数`）から読む。
    init(_ layout: RowLayout, from index: Int) {
      guard let wrapping = layout.wrapping else { preconditionFailure("項目を読むのは、折り返している並び") }
      boundaries = layout.boundaries
      contents = layout.contents
      insertedStarts = layout.insertedStarts
      lineCount = wrapping.lines.lineCount
      insertedCount = layout.insertedCount
      self.index = index
      // 項目 index より前の差し込んだ行の数——塊 i の頭の項目の番号（境 + 塊より前の差し込んだ行の数）が index 以下の、最後の塊で決まる。
      let starts = layout.insertedStarts
      let bounds = layout.boundaries
      let above = RowLayout.count(bounds.count, atOrBelow: index) { bounds[$0] + starts[$0] }
      if above == 0 {
        (line, inserted, block) = (index, 0, 0)
      } else {
        let last = above - 1
        var held = 0
        if case .lines(let run) = layout.contents[last] { held = run.count }
        let local = index - (bounds[last] + starts[last])
        inserted = starts[last] + min(local, held)
        line = index - inserted
        block = local < held ? last : above
      }
      lines = LineWraps.Cursor(wrapping.lines, from: min(line, lineCount))
      insertions = LineWraps.Cursor(wrapping.inserted, from: inserted)
      seekBlock()
      load()
    }

    /// `items` 個（今のまとまりの項目の数以下。終わりなら、番号だけ）進む。
    mutating func advance(_ items: Int) {
      index += items
      guard count > 0 else { return }
      if isInserted {
        insertions.advance(items)
        inserted += items
        if inserted == blockEnd {
          block += 1
          seekBlock()
        }
      } else {
        lines.advance(items)
        line += items
      }
      load()
    }

    /// `block` を、次の差し込んだ行を持つ塊まで進める。
    private mutating func seekBlock() {
      while block < contents.count {
        if case .lines(let run) = contents[block], insertedStarts[block] + run.count > inserted {
          blockEnd = insertedStarts[block] + run.count
          return
        }
        block += 1
      }
    }

    /// 今のまとまりを決める——次の差し込んだ行の塊の境が次の文書の行以下なら差し込んだ行、そうでなければ文書の行。
    private mutating func load() {
      if inserted < insertedCount, block < contents.count, boundaries[block] <= line {
        isInserted = true
        count = min(insertions.count, blockEnd - inserted)
        (segments, height) = (insertions.segments, insertions.height)
      } else if line < lineCount {
        isInserted = false
        let end = block < contents.count ? boundaries[block] : lineCount
        count = min(lines.count, end - line)
        (segments, height) = (lines.segments, lines.height)
      } else {
        count = 0
      }
    }
  }
}
