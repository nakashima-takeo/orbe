import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 対の項目の高さを揃える純関数（`RowLayout.pair`）——2 つの縦の並びの、上から同じ順番の項目（文書の行と差し込んだ行）の
/// 高さが、段の多い方に揃い、変わった範囲だけを揃えた結果は、全部を揃えた結果と同じ。壊れると、並列の差分で左右の行の
/// 上端がずれる・詰め物が相手の行より低い・打つたびに下の行の高さが食い違っていく。
final class RowLayoutPairTests: XCTestCase {
  private let lineHeight = 18.0

  /// 項目 1 つの段の数と高さ。
  private struct Item: Equatable {
    var segments: Int
    var height: Int
  }

  /// 並びの見本——文書の行ごとの段の数と、塊（境と、差し込んだ行ごとの段の数。段の数が nil の塊は絵の差し込み）。
  private struct Sample {
    var lines: [Int]
    var blocks: [(line: Int, segments: [Int]?)] = []

    /// 項目の段の数（上から）。
    var segments: [Int] {
      var result: [Int] = []
      var block = 0
      for line in 0...lines.count {
        while block < blocks.count, blocks[block].line == line {
          result += blocks[block].segments ?? []
          block += 1
        }
        if line < lines.count { result.append(lines[line]) }
      }
      return result
    }
  }

  private static func wrapped(_ segments: Int) -> WrappedLine? {
    segments == 1
      ? nil
      : WrappedLine(
        starts: (1..<segments).map { ShownOffset($0 * 10) }, indent: 0,
        ends: (1..<segments).map { ShownOffset($0 * 10) })
  }

  private func layout(_ sample: Sample) -> RowLayout {
    var rows = RowLayout(lineHeight: lineHeight)
    let inserted = sample.blocks.flatMap { $0.segments ?? [] }
    rows.replace(
      sample.blocks.map { block in
        block.segments.map {
          RowLayout.Block(
            line: block.line,
            content: .lines([InsertedLine](repeating: InsertedLine(), count: $0.count)))
        }
          ?? RowLayout.Block(
            line: block.line, content: .zone(ObjectIdentifier(NSObject())), height: 30)
      }, spans: [],
      wrapping: RowLayout.Wrapping(
        width: 100, tabWidth: 28, version: 0,
        lines: LineWraps(lines: sample.lines.map(Self.wrapped)),
        inserted: LineWraps(lines: inserted.map(Self.wrapped))))
    return rows
  }

  /// 並び `rows` の項目（上から）の段の数と高さを、項目ごとに引く。
  private func items(_ rows: RowLayout, lineCount: Int) -> [Item] {
    var result: [Item] = []
    var block = 0
    for line in 0...lineCount {
      while block < rows.count, rows.boundaries[block] == line {
        if case .lines(let run) = rows.contents[block] {
          for offset in run.indices {
            result.append(
              Item(
                segments: rows.segments(ofInserted: offset, inBlock: block),
                height: rows.height(ofInserted: offset, inBlock: block)))
          }
        }
        block += 1
      }
      if line < lineCount {
        result.append(
          Item(segments: rows.segments(ofLine: line), height: rows.height(ofLine: line)))
      }
    }
    return result
  }

  /// 揃えた 2 つの並びが、決まりのとおりか——対の高さは段の多い方、対の無い項目は段の数。縦の式も高さの合計に合う。
  private func assertPaired(
    _ a: RowLayout, _ b: RowLayout, _ samples: (Sample, Sample), _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let (segmentsA, segmentsB) = (samples.0.segments, samples.1.segments)
    let paired = min(segmentsA.count, segmentsB.count)
    for (rows, sample, own, other) in [
      (a, samples.0, segmentsA, segmentsB), (b, samples.1, segmentsB, segmentsA),
    ] {
      let expected = own.enumerated().map { index, segments in
        Item(segments: segments, height: index < paired ? max(segments, other[index]) : segments)
      }
      let found = items(rows, lineCount: sample.lines.count)
      let text = { (items: [Item]) in
        items.map { "\($0.segments)/\($0.height)" }.joined(separator: " ")
      }
      XCTAssertEqual(text(found), text(expected), message, file: file, line: line)
      let zones = sample.blocks.filter { $0.segments == nil }.count
      XCTAssertEqual(
        rows.totalHeight(lineCount: sample.lines.count),
        Double(expected.reduce(0) { $0 + $1.height }) * lineHeight + Double(zones) * 30, message,
        file: file, line: line)
    }
  }

  private struct Random {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }

    /// 段の数——多くは 1 段。
    mutating func segments() -> Int { next(4) == 0 ? 2 + next(4) : 1 }

    mutating func sample() -> Sample {
      var sample = Sample(lines: (0..<(1 + next(40))).map { _ in segments() })
      var line = 0
      while line <= sample.lines.count {
        if next(5) == 0 {
          let kind = next(4)
          sample.blocks.append((line, kind == 0 ? nil : (0..<next(6)).map { _ in segments() }))
        }
        if next(3) > 0 { line += 1 + next(4) }
      }
      return sample
    }
  }

  /// 対の高さは段の多い方。項目の数が違えば、短い方の数までが対で、残りは段の数のまま。絵の差し込みは対に数えない。
  func testPairsTakeTheTallerItemsHeight() {
    let left = Sample(lines: [1, 3, 1, 1], blocks: [(1, [2, 1]), (1, nil), (4, [1])])
    let right = Sample(lines: [2, 1, 1, 4, 1, 1, 1, 5], blocks: [(0, nil)])
    var (a, b) = (layout(left), layout(right))
    RowLayout.pair(&a, &b, .all)
    assertPaired(a, b, (left, right), "全部を揃える")
    XCTAssertEqual(
      items(a, lineCount: 4).map(\.height), [2, 2, 1, 4, 1, 1, 1], "左: 行・差し込んだ行 2 つ・行 3 つ・差し込んだ行")
    XCTAssertEqual(items(b, lineCount: 8).map(\.height), [2, 2, 1, 4, 1, 1, 1, 5])
  }

  /// 乱数の並びの組を全部揃えた結果は、項目ごとに数えた決まりのとおり。
  func testRandomLayoutsPairLikeTheReference() {
    var random = Random(state: 20_261_129)
    for round in 0..<300 {
      let samples = (random.sample(), random.sample())
      var (a, b) = (layout(samples.0), layout(samples.1))
      RowLayout.pair(&a, &b, .all)
      assertPaired(a, b, samples, "round \(round)")
    }
  }

  /// 揃えた後に項目の段の数を変え、変わった項目の区間だけを揃え直した結果は、全部を揃え直した結果と同じ。
  func testPairingOnlyTheChangedItemsMatchesPairingAll() {
    var random = Random(state: 7)
    for round in 0..<300 {
      var samples = (random.sample(), random.sample())
      var (a, b) = (layout(samples.0), layout(samples.1))
      RowLayout.pair(&a, &b, .all)
      // 左の文書の行をいくつか折り返し直す（その行の高さは段の数に戻り、ほかの項目の高さは残る）。
      var ranges: [Range<Int>] = []
      var changed = Set<Int>()
      var line = random.next(4)
      while line < samples.0.lines.count {
        samples.0.lines[line] = random.segments()
        changed.insert(line)
        let item = a.itemIndex(ofLine: line)
        ranges.append(item..<item + 1)
        line += 1 + random.next(12)
      }
      a = rewrapped(a, to: samples.0, changed: changed)
      var (fullA, fullB) = (a, b)
      RowLayout.pair(&fullA, &fullB, .all)
      RowLayout.pair(&a, &b, .items(ranges))
      assertPaired(fullA, fullB, samples, "round \(round): 全部")
      assertPaired(a, b, samples, "round \(round): 変わった項目だけ")
    }
  }

  /// 並び `rows` の文書の行 `changed` を、見本 `sample` の段の数に折り返し直した並び（ほかの項目の高さは引き継ぐ）。
  private func rewrapped(_ rows: RowLayout, to sample: Sample, changed: Set<Int>) -> RowLayout {
    var result = layout(sample)
    let lines = sample.lines.indices.map { line in
      BlankRun(
        lines: 1, each: changed.contains(line) ? 0 : rows.height(ofLine: line) - sample.lines[line])
    }
    var inserted: [BlankRun] = []
    for block in 0..<rows.count {
      guard case .lines(let run) = rows.contents[block] else { continue }
      for offset in run.indices {
        inserted.append(
          BlankRun(
            lines: 1,
            each: rows.height(ofInserted: offset, inBlock: block)
              - rows.segments(ofInserted: offset, inBlock: block)))
      }
    }
    result.setBlankSegments(
      lines: 0..<lines.count, lines, inserted: 0..<inserted.count, inserted)
    return result
  }

  /// 差し込んだ行の塊の高さは、塊の項目の高さの和 × 行高——これは、行の数が `readLimit` 以下の塊（行を先頭から走査して出す）でも、
  /// 超える塊（高さの合計を木から引いた差で出す）でも、並びを置いたときにも対を揃えたときにも成り立つ。壊れると、詰め物の行だけの
  /// 長い塊（新しいファイルの並列の左）より下で、行の上端が相手の面の行とずれる。
  func testBlockHeightsAreTheSameOnBothSidesOfTheReadLimit() {
    let limit = RowLayout.readLimit
    var random = Random(state: 31)
    let counts = [limit - 1, limit, limit + 1, 3 * limit + 5]
    // 左は、行の数が `readLimit` の前後の、差し込んだ行の塊を並べる。右は、同じ順番の項目に段の数のばらばらな行を並べる
    // （揃えると、左の差し込んだ行が、行ごとに違う数の字の無い段を持つ）。
    let left = Sample(
      lines: [1, 2, 1, 1, 3],
      blocks: counts.enumerated().map { index, count in
        (index + 1, (0..<count).map { _ in random.segments() })
      })
    let right = Sample(
      lines: (0..<(left.segments.count + 4)).map { _ in random.next(3) == 0 ? 1 : 1 + random.next(5)
      })
    var (a, b) = (layout(left), layout(right))
    assertBlockHeights(a, "置いたとき")
    RowLayout.pair(&a, &b, .all)
    assertPaired(a, b, (left, right), "揃えたとき")
    assertBlockHeights(a, "揃えたとき")
  }

  /// 並び `rows` の差し込んだ行の塊の高さが、塊の項目の高さの和 × 行高。
  private func assertBlockHeights(
    _ rows: RowLayout, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    for block in 0..<rows.count {
      guard case .lines(let run) = rows.contents[block] else { continue }
      let sum = run.indices.reduce(0) { $0 + rows.height(ofInserted: $1, inBlock: block) }
      XCTAssertEqual(
        rows.heights[block], Double(sum) * lineHeight, "\(message): 塊 \(block)（\(run.count) 行）",
        file: file, line: line)
    }
  }

  /// 揃っている対を揃え直しても、並びは変わらない（版を進めない——進めると、打鍵のたびに、変わっていない並びを
  /// 描画スレッドへ渡し直し、見えている先頭の行を保つ仕事が走る）。
  func testRealigningAlignedPairsLeavesTheLayoutsUnchanged() {
    let left = Sample(lines: [1, 3, 1, 2, 1], blocks: [(2, [1, 1]), (4, nil)])
    let right = Sample(lines: [2, 1, 4, 1, 1, 3, 1], blocks: [(1, [2])])
    var (a, b) = (layout(left), layout(right))
    RowLayout.pair(&a, &b, .all)
    let versions = (a.version, b.version)
    RowLayout.pair(&a, &b, .all)
    RowLayout.pair(&a, &b, .items([1..<4]))
    XCTAssertEqual(a.version, versions.0)
    XCTAssertEqual(b.version, versions.1)
  }

  /// どちらかが折り返していなければ対は無く、折り返している方の高さは段の数に戻る。
  func testALayoutWithoutWrappingHasNoPairs() {
    let left = Sample(lines: [1, 3, 1])
    let right = Sample(lines: [2, 1, 4])
    var (a, b) = (layout(left), layout(right))
    RowLayout.pair(&a, &b, .all)
    XCTAssertEqual(items(a, lineCount: 3).map(\.height), [2, 3, 4])
    b.setWrapping(nil)
    RowLayout.pair(&a, &b, .all)
    XCTAssertEqual(items(a, lineCount: 3).map(\.height), [1, 3, 1])
  }
}
