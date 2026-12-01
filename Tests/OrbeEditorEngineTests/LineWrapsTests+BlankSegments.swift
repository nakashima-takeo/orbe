import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

/// 字の無い段を持つ折り返し——行の高さは段の数と字の無い段の数の和で、どの口も、行ごとに数えた高さと同じ答えを返す。
/// 壊れると、並列の差分で、短い行の下の空きの段の数がずれる・押した所や先頭に見える行が、別の行になる。
extension LineWrapsTests {
  /// 行ごとの段の数と字の無い段の数。
  private struct Line {
    var segments: Int
    var blank = 0
  }

  /// 折り返しと、その行ごとの値に、同じ操作を乱数で当てる。
  private struct BlankEdits {
    var generator: SplitMix
    var model: [Line] = []
    var wraps = LineWraps(lines: [])

    init(seed: UInt64) {
      generator = SplitMix(seed: seed)
      model = (0..<(1 + random(60))).map { _ in Line(segments: segments()) }
      wraps = LineWraps(lines: model.map { LineWrapsTests.line($0.segments) })
    }

    mutating func random(_ bound: Int) -> Int {
      Int.random(in: 0..<max(1, bound), using: &generator)
    }

    /// 段の数——多くは 1 段。
    mutating func segments() -> Int { random(4) == 0 ? 2 + random(4) : 1 }

    /// 続いた区間を、字の無い段の数が同じ行の続き 1〜3 個に置き換える。前と違う行が在ったか（行ごとの値と、折り返しの答え）
    /// を返す。
    mutating func writeBlanks() -> (expected: Bool, found: Bool) {
      let low = random(model.count + 1)
      var runs: [BlankRun] = []
      var line = low
      var changed = false
      for _ in 0..<(1 + random(3)) where line < model.count {
        let end = min(model.count, line + 1 + random(8))
        let each = random(3) == 0 ? 0 : random(4)
        runs.append(BlankRun(lines: end - line, each: each))
        for index in line..<end {
          changed = changed || model[index].blank != each
          model[index].blank = each
        }
        line = end
      }
      return (changed, wraps.setBlankSegments(low..<line, runs))
    }

    /// 行の区間を置き換える。行の数が変われば、置き換えた行の字の無い段は 0。同じなら前の数のまま。
    mutating func replaceOne() {
      let low = random(model.count + 1)
      let high = min(model.count, low + random(5))
      let count = random(5) + (low == 0 && high == model.count ? 1 : 0)
      let lines = replacement(count, for: low..<high)
      model.replaceSubrange(low..<high, with: lines)
      wraps.replace(low..<high, with: lines.map { LineWrapsTests.line($0.segments) })
    }

    /// 離れた複数の区間をまとめて置き換える（行の数は、増えも減りもする）。
    mutating func replaceMany() {
      var edits: [(lines: Range<Int>, with: [WrappedLine?])] = []
      var next: [Line] = []
      var line = 0
      while line < model.count {
        let kept = min(model.count, line + 1 + random(6))
        next += model[line..<kept]
        line = kept
        guard line < model.count else { break }
        let high = min(model.count, line + random(3))
        let lines = replacement(random(3), for: line..<high)
        next += lines
        edits.append((line..<high, lines.map { LineWrapsTests.line($0.segments) }))
        line = high
      }
      guard !next.isEmpty else { return }
      model = next
      wraps.replace(edits)
    }

    mutating func resetHeights() {
      for index in model.indices { model[index].blank = 0 }
      wraps.resetHeights()
    }

    /// 区間 `lines` を置き換える `count` 行（行の数が同じなら、字の無い段の数は前の行のもの）。
    private mutating func replacement(_ count: Int, for lines: Range<Int>) -> [Line] {
      var result: [Line] = []
      for index in 0..<count {
        result.append(
          Line(
            segments: segments(),
            blank: count == lines.count ? model[lines.lowerBound + index].blank : 0))
      }
      return result
    }
  }

  /// 置き換え・字の無い段の数の書き込み・高さを戻す操作を乱数の順で当てても、行の数・高さ・高さから引く行・前から読む口が、
  /// 行ごとに数えた値と同じ。
  func testRandomEditsOfBlankSegmentsMatchCountingLineByLine() {
    runBlankEdits(seeds: [0x14d], steps: 400)
  }

  func testRandomEditsOfBlankSegmentsMatchCountingLineByLineAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    runBlankEdits(seeds: [0x14d, 0x2f, 0x9], steps: 2000)
  }

  private func runBlankEdits(seeds: [UInt64], steps: Int) {
    for seed in seeds {
      var edits = BlankEdits(seed: seed)
      for step in 0..<steps {
        let label = "seed \(seed) step \(step)"
        let passed = Fuzz.step(self, label) {
          switch edits.random(10) {
          case 0...3:
            let changed = edits.writeBlanks()
            XCTAssertEqual(changed.found, changed.expected, "\(label): 前と違う行が在ったか")
          case 4...7: edits.replaceOne()
          case 8: edits.replaceMany()
          default: edits.resetHeights()
          }
          assertMatches(edits.wraps, edits.model, label)
        }
        guard passed else { return }
      }
    }
  }

  /// 段の数 `segments` の行の折り返し（1 段なら nil）。
  fileprivate static func line(_ segments: Int) -> WrappedLine? {
    segments > 1 ? wrapped(segments) : nil
  }

  /// 折り返し `wraps` の口の答えが、行ごとの値 `model` から数えた値と同じ。
  private func assertMatches(_ wraps: LineWraps, _ model: [Line], _ label: String) {
    let heights = model.map { $0.segments + $0.blank }
    var before = [0]
    for height in heights { before.append(before.last! + height) }
    let total = before.last!
    XCTAssertEqual(wraps.lineCount, model.count, "\(label): 行の数")
    XCTAssertEqual(wraps.height, total, "\(label): 高さの合計")
    XCTAssertEqual(wraps.hasBlankSegments, model.contains { $0.blank != 0 }, "\(label): 字の無い段を持つか")
    XCTAssertEqual(
      model.indices.map { [wraps.segments(ofLine: $0), wraps.blankSegments(ofLine: $0)] },
      model.map { [$0.segments, $0.blank] }, "\(label): 行の段の数と字の無い段の数")
    XCTAssertEqual(model.indices.map(wraps.height(ofLine:)), heights, "\(label): 行の高さ")
    XCTAssertEqual(
      (0...model.count + 1).map(wraps.height(before:)), before + [total + 1], "\(label): 上の行の高さ")
    var found: [[Int]] = []
    var expected: [[Int]] = []
    for unit in 0..<total + 2 {
      let at = wraps.line(atHeight: unit)
      found.append([at.line, at.offset])
      let line =
        unit < total ? before.lastIndex(where: { $0 <= unit })! : model.count + unit - total
      expected.append([line, unit < total ? unit - before[line] : 0])
    }
    XCTAssertEqual(found, expected, "\(label): 高さから引く行と、行の上端からの高さ")
    for start in Set([0, model.count / 2, model.count]) {
      var reader = LineWraps.SegmentReader(wraps, from: start)
      var runs: [LineWraps.SegmentRun] = []
      reader.read(model.count - start, into: &runs)
      XCTAssertEqual(
        runs.flatMap { [Int](repeating: $0.segments, count: $0.lines) },
        model[start...].map(\.segments), "\(label): 行 \(start) から段の数を読む")
      var cursor = LineWraps.Cursor(wraps, from: start)
      var read: [[Int]] = []
      while cursor.count > 0 {
        read += [[Int]](repeating: [cursor.segments, cursor.height], count: cursor.count)
        cursor.advance(cursor.count)
      }
      XCTAssertEqual(
        read, model[start...].map { [$0.segments, $0.segments + $0.blank] },
        "\(label): 行 \(start) から段の数と高さを読む")
    }
  }
}
