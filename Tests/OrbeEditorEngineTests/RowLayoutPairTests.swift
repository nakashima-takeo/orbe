import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

final class RowLayoutPairTests: XCTestCase {
  private let lineHeight = 18.0

  private struct Item: Equatable {
    var segments: Int
    var height: Int
  }

  private struct Sample {
    var lines: [Int]
    var blocks: [(line: Int, segments: [Int]?)] = []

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

  func testPairingOnlyTheChangedItemsMatchesPairingAll() {
    var random = Random(state: 7)
    for round in 0..<300 {
      var samples = (random.sample(), random.sample())
      var (a, b) = (layout(samples.0), layout(samples.1))
      RowLayout.pair(&a, &b, .all)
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

  func testBlockHeightsAreTheSameOnBothSidesOfTheReadLimit() {
    let limit = RowLayout.readLimit
    var random = Random(state: 31)
    let counts = [limit - 1, limit, limit + 1, 3 * limit + 5]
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
