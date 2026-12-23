import Foundation
import OrbeEditorCore

/// 対——相手どうしの 2 面の、上から同じ順番の項目（文書の行と差し込んだ行。絵の差し込みと空きは数えない）どうし。
/// 2 面とも折り返しているとき、対の項目の高さを、段の多い方に揃える（項目の数が違えば、短い方の数までが対を持ち、残りは
/// 高さ = 段の数）。揃えた高さは導いた値で、2 つの縦の並びの折り返しの木に書く——書くのは `pair` だけ。
extension RowLayout {
  /// 字の無い段（項目の高さのうち、段の数を超える分）を持つ項目が在る。
  var hasBlankSegments: Bool {
    wrapping.map { $0.lines.hasBlankSegments || $0.inserted.hasBlankSegments } ?? false
  }

  /// 文書の行 `line` の、字の無い段の数。
  func blankSegments(ofLine line: Int) -> Int { wrapping?.lines.blankSegments(ofLine: line) ?? 0 }

  /// 折り返し `wrap`（1 段の項目は nil）の項目の、上端から `offset` 段下の所が字の段なら、その段の番号。字の無い段
  /// （項目の段の数以上）なら nil——字の無い段の番号で、段の始まりを引かない。
  static func textSegment(_ offset: Int, in wrap: WrappedLine?) -> Int? {
    offset < (wrap?.segments ?? 1) ? offset : nil
  }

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

  /// 上から `index` 番目の差し込んだ行（塊をまたいで数える）の項目の番号。
  func itemIndex(ofInserted index: Int) -> Int { (boundary(ofInserted: index) ?? 0) + index }

  /// 項目 `index` の折り返し（1 段の項目は nil）と、列と描く位置の対応。項目が無ければ nil。
  func wrapAndMap(ofItem index: Int) -> (wrap: WrappedLine?, map: ShownMap)? {
    guard let wrapping, index >= 0, index < itemCount else { return nil }
    let at = place(ofItem: index)
    guard let block = insertedBlock(from: at), block.boundary <= at.line,
      case .lines(let lines) = contents[block.block]
    else { return (wrapping.lines.wrap(ofLine: at.line), map(ofLine: at.line)) }
    return (
      wrapping.inserted.wrap(ofLine: at.inserted),
      map(ofInserted: lines[at.inserted - insertedStarts[block.block]])
    )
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
      let (inA, inB) = (a.items(range), b.items(range))
      var (outA, outB) = (BlankWriter(inA.stretches), BlankWriter(inB.stretches))
      var (nextA, nextB) = (inA.runs.makeIterator(), inB.runs.makeIterator())
      var (runA, runB) = (nextA.next(), nextB.next())
      // 段の数の続きどうしは、短い方の数だけ、まとめて揃える。
      while let own = runA, let other = runB {
        let count = min(own.lines, other.lines)
        let height = max(own.segments, other.segments)
        outA.write(count, height - own.segments)
        outB.write(count, height - other.segments)
        runA =
          own.lines > count
          ? LineWraps.SegmentRun(lines: own.lines - count, segments: own.segments) : nextA.next()
        runB =
          other.lines > count
          ? LineWraps.SegmentRun(lines: other.lines - count, segments: other.segments)
          : nextB.next()
      }
      // 相手の無い項目は、高さを段の数にする。
      let (blankA, blankB) = (outA.finish(), outB.finish())
      a.setBlankSegments(
        lines: inA.lines, blankA.lines, inserted: inA.inserted, blankA.inserted)
      b.setBlankSegments(
        lines: inB.lines, blankB.lines, inserted: inB.inserted, blankB.inserted)
    }
  }

  /// 折り返しの木の要素の数（文書の行の木と差し込んだ行の木の和）。
  private var elementCount: Int {
    wrapping.map { $0.lines.elementCount + $0.inserted.elementCount } ?? 0
  }

  /// 項目の列の、同じ木（文書の行か、差し込んだ行）の項目の続き。
  private struct Stretch {
    let isInserted: Bool
    let count: Int
  }

  /// 項目の区間の中身——その区間の文書の行と、差し込んだ行（塊をまたいで上から数えた番号。どちらも続いた 1 区間）と、
  /// 項目の順に並べた、同じ木の続きと、段の数の続き。
  private struct ItemRuns {
    var lines: Range<Int>
    var inserted: Range<Int>
    var stretches: [Stretch] = []
    var runs: [LineWraps.SegmentRun] = []
  }

  /// 項目の所——その項目より上の文書の行と差し込んだ行の数と、その項目から下の差し込んだ行を探し始める塊。
  private struct ItemPlace {
    var line: Int
    var inserted: Int
    var block: Int
  }

  /// 差し込んだ行を持つ塊——塊の番号・境・その塊の差し込んだ行の終わり（塊をまたいで上から数えた番号）。
  private struct InsertedBlock {
    let block: Int
    let boundary: Int
    let end: Int
  }

  /// 項目 `index`（`0...項目の数`）の所。
  private func place(ofItem index: Int) -> ItemPlace {
    // 項目 index より前の差し込んだ行の数——塊 i の頭の項目の番号（境 + 塊より前の差し込んだ行の数）が index 以下の、
    // 最後の塊で決まる。
    let above = Self.count(boundaries.count, atOrBelow: index) {
      boundaries[$0] + insertedStarts[$0]
    }
    guard above > 0 else { return ItemPlace(line: index, inserted: 0, block: 0) }
    let last = above - 1
    var held = 0
    if case .lines(let run) = contents[last] { held = run.count }
    let local = index - (boundaries[last] + insertedStarts[last])
    let inserted = insertedStarts[last] + min(local, held)
    return ItemPlace(line: index - inserted, inserted: inserted, block: local < held ? last : above)
  }

  /// `place` から下の、次の差し込んだ行を持つ塊（無ければ nil）。
  private func insertedBlock(from place: ItemPlace) -> InsertedBlock? {
    var block = place.block
    while block < contents.count {
      if case .lines(let run) = contents[block],
        insertedStarts[block] + run.count > place.inserted
      {
        return InsertedBlock(
          block: block, boundary: boundaries[block], end: insertedStarts[block] + run.count)
      }
      block += 1
    }
    return nil
  }

  /// 項目 `range`（項目の数で止める）を、上から読む——塊と木の要素の単位で進み、項目ごとには木を引かない。
  private func items(_ range: Range<Int>) -> ItemRuns {
    guard let wrapping else { preconditionFailure("項目を読むのは、折り返している並び") }
    let lineCount = wrapping.lines.lineCount
    let end = min(range.upperBound, lineCount + insertedCount)
    var item = min(range.lowerBound, end)
    var at = place(ofItem: item)
    var result = ItemRuns(lines: at.line..<at.line, inserted: at.inserted..<at.inserted)
    var lines = LineWraps.SegmentReader(wrapping.lines, from: at.line)
    var inserted = LineWraps.SegmentReader(wrapping.inserted, from: at.inserted)
    while item < end {
      // 次の差し込んだ行の塊の境が、次の文書の行以下なら差し込んだ行、そうでなければ、その境までの文書の行。
      let next = insertedBlock(from: at)
      let count: Int
      if let next, next.boundary <= at.line {
        count = min(next.end - at.inserted, end - item)
        inserted.read(count, into: &result.runs)
        result.stretches.append(Stretch(isInserted: true, count: count))
        at.inserted += count
      } else {
        count = min((next?.boundary ?? lineCount) - at.line, end - item)
        lines.read(count, into: &result.runs)
        result.stretches.append(Stretch(isInserted: false, count: count))
        at.line += count
      }
      at.block = next?.block ?? contents.count
      item += count
    }
    result.lines = result.lines.lowerBound..<at.line
    result.inserted = result.inserted.lowerBound..<at.inserted
    return result
  }

  /// 項目の順に受けた字の無い段の数を、文書の行と差し込んだ行の、続きの列に分けて積む。同じ木の、同じ数の続きは、
  /// 手元で伸ばし、数が変わるたびに列へ積む（項目ごとに列を書き換えない）。
  private struct BlankWriter {
    private let stretches: [Stretch]
    private var index = 0
    private var left: Int
    private var lines: [BlankRun] = []
    private var inserted: [BlankRun] = []
    /// まだ列に積んでいない、末尾の続き（木ごと）。
    private var lastLine = (count: 0, blank: 0)
    private var lastInserted = (count: 0, blank: 0)

    init(_ stretches: [Stretch]) {
      self.stretches = stretches
      left = stretches.first?.count ?? 0
    }

    /// 続く `count` 個の項目（残りの項目の数以下）に、字の無い段の数 `blank` を置く。
    mutating func write(_ count: Int, _ blank: Int) {
      var count = count
      while count > 0, index < stretches.count {
        let taken = min(count, left)
        if stretches[index].isInserted {
          Self.extend(&lastInserted, taken, blank, into: &inserted)
        } else {
          Self.extend(&lastLine, taken, blank, into: &lines)
        }
        count -= taken
        left -= taken
        if left == 0 {
          index += 1
          left = index < stretches.count ? stretches[index].count : 0
        }
      }
    }

    /// 残りの項目の字の無い段の数を 0 にして、積んだ続きの列を返す。
    mutating func finish() -> (lines: [BlankRun], inserted: [BlankRun]) {
      while index < stretches.count { write(left, 0) }
      if lastLine.count > 0 { lines.append(BlankRun(lines: lastLine.count, each: lastLine.blank)) }
      if lastInserted.count > 0 {
        inserted.append(BlankRun(lines: lastInserted.count, each: lastInserted.blank))
      }
      (lastLine, lastInserted) = ((0, 0), (0, 0))
      return (lines, inserted)
    }

    private static func extend(
      _ last: inout (count: Int, blank: Int), _ count: Int, _ blank: Int,
      into runs: inout [BlankRun]
    ) {
      if last.blank == blank {
        last.count += count
      } else {
        if last.count > 0 { runs.append(BlankRun(lines: last.count, each: last.blank)) }
        last = (count, blank)
      }
    }
  }
}
