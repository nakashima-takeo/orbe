import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class LineWrapPerfTests: EngineTestCase {
  private let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) as CTFont

  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["ORBE_EDITOR_PERF"] == "1", "ORBE_EDITOR_PERF=1 で走る")
  }

  private func metrics(_ font: CTFont, width: CGFloat = 900) -> LineWrap.Metrics {
    let cell = LineShaper.shape(" ", font: font).width
    return LineWrap.Metrics(font: font, width: width, tabWidth: 4 * cell) { _ in 8 * cell }
  }

  func testWrappingTheWholeDocument() throws {
    let metrics = metrics(font)
    let markdown = try FramePerfTests.copies(of: "docs/spec/editor/code.md", bytes: 12_000_000)
    for (label, source) in [
      ("ascii-swift", FramePerfTests.swiftSource(bytes: 4_000_000)),
      ("japanese-markdown", markdown),
    ] {
      for units in [500_000, 1_000_000, 2_000_000, 3_000_000] {
        let text = TextRope(String((source as NSString).substring(to: units)))
        _ = LineWrap.wrap(rows: 0..<text.lineCount, in: text, metrics)
        let ms = Self.median(5) { _ = LineWrap.wrap(rows: 0..<text.lineCount, in: text, metrics) }
        print(
          "PERF-WRAP whole", label, "units", units, "lines", text.lineCount, "cpu-ms p50",
          String(format: "%.2f", ms))
      }
    }
  }

  func testWrappingALongLine() {
    let metrics = metrics(font)
    for (label, line) in [
      ("ascii", String(repeating: "word ", count: 2_000)),
      ("japanese", String(repeating: "日本語の文と English の語。", count: 500)),
    ] {
      let text = TextRope(line)
      _ = LineWrap.wrap(rows: 0..<1, in: text, metrics)
      let ms = Self.median(41) { _ = LineWrap.wrap(rows: 0..<1, in: text, metrics) }
      print(
        "PERF-WRAP long-line", label, "units", text.length, "cpu-ms p50", String(format: "%.3f", ms)
      )
      XCTAssertLessThanOrEqual(ms, 0.2, "\(label): 1 万字の行 1 本の折り返し")
    }
  }

  func testWrappingWithAnEmptyTable() throws {
    let fresh = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular) as CTFont
    let text = TextRope(try FramePerfTests.copies(of: "docs/spec/editor/code.md", bytes: 200_000))
    let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    _ = LineWrap.wrap(rows: 0..<text.lineCount, in: text, metrics(fresh))
    let ms = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
    let kinds = Set(text.substring(NSRange(location: 0, length: text.length))).count
    print("PERF-WRAP empty-table kinds", kinds, "cpu-ms", String(format: "%.2f", ms))
    XCTAssertLessThanOrEqual(ms, 50, "表が空のときの全部の行の折り返し")
  }

  func testResizingDocumentsAroundTheLimit() throws {
    let limit = Self.wrapLimit
    let scenes = [
      (
        "japanese-markdown",
        try FramePerfTests.copies(of: "docs/spec/editor/code.md", bytes: limit * 2)
      ),
      ("ascii-swift", FramePerfTests.swiftSource(bytes: limit * 2)),
      (
        "format-characters",
        String(
          repeating: String(repeating: "ab\u{200E}", count: 30) + "\n", count: limit * 2 / 150)
      ),
    ]
    for (label, source) in scenes {
      for bytes in [limit / 2, limit - 1_000, limit + 1_000] {
        let text = Self.prefix(source, bytes: bytes)
        let opened = try open(text, name: "a.txt", size: CGSize(width: 1200, height: 800))
        let surface = opened.surface
        XCTAssertEqual(surface.rows.wrapping != nil, bytes <= limit, "前提: 上限までの文書だけ折り返す")
        var times: [Double] = []
        for step in 0..<11 {
          let width = CGFloat(1200 - (step % 2) * 40)
          let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
          surface.placeStateDidChange(
            size: CGSize(width: width, height: 800), scale: 2, visible: false)
          times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
        }
        let median = times.dropFirst().sorted()[times.count / 2 - 1]
        print(
          "PERF-WRAP resize", label, "bytes", text.utf8.count, "units", text.utf16.count,
          "wraps", surface.rows.wrapping != nil, "cpu-ms p50", String(format: "%.2f", median),
          "max",
          String(format: "%.2f", times.dropFirst().max() ?? 0))
        XCTAssertLessThanOrEqual(
          median, label == "format-characters" ? 33 : 16,
          "\(label) \(bytes) バイト: 幅を変えた 1 回の main の仕事")
      }
    }
  }

  func testResizingInlineDiffsAroundTheLimit() throws {
    let limit = Self.wrapLimit
    let sources = [
      (
        "japanese-markdown",
        try FramePerfTests.copies(of: "docs/spec/editor/code.md", bytes: limit * 2)
      ),
      ("ascii-swift", FramePerfTests.swiftSource(bytes: limit * 2)),
    ]
    for (label, source) in sources {
      let changed = source.replacingOccurrences(of: "e", with: "E")
      for (shape, removedShare) in [("interleaved", 0.5), ("deleted-file", 1.0)] {
        for bytes in [limit / 2, limit - 1_000, limit + 1_000] {
          let removed = Int(Double(bytes) * removedShare)
          let old = try open(Self.prefix(changed, bytes: removed), name: "old.txt")
          let body = Self.prefix(source, bytes: bytes - removed)
          let opened = try open(body, name: "a.txt", size: CGSize(width: 1200, height: 800))
          let surface = opened.surface
          let rowSource = DocumentRowSource(old.document)
          surface.setPresentation(
            FramePerfTests.diffPresentation(columns: 2),
            rows:
              Self.interleavedRows(
                bodyLines: opened.document.text.lineCount, source: rowSource,
                deletedFile: removedShare == 1))
          var times: [Double] = []
          for step in 0..<11 {
            let width = CGFloat(1200 - (step % 2) * 40)
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            surface.placeStateDidChange(
              size: CGSize(width: width, height: 800), scale: 2, visible: false)
            times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
          }
          let median = times.dropFirst().sorted()[times.count / 2 - 1]
          let total = opened.document.text.utf8Length + old.document.text.utf8Length
          XCTAssertEqual(
            surface.rows.wrapping != nil, total <= limit, "前提: 合計が上限以下の diff だけ折り返す")
          print(
            "PERF-WRAP resize diff", label, shape, "bytes", total, "wraps",
            surface.rows.wrapping != nil, "cpu-ms p50", String(format: "%.2f", median), "max",
            String(format: "%.2f", times.dropFirst().max() ?? 0))
          XCTAssertLessThanOrEqual(
            median, 16, "\(label) \(shape) \(bytes) バイト: 幅を変えた 1 回の main の仕事")
        }
      }
    }
  }

  func testResizingSideBySideDiffsAroundTheLimit() throws {
    let limit = Self.wrapLimit
    let sources = [
      (
        "japanese-markdown",
        try FramePerfTests.copies(of: "docs/spec/editor/code.md", bytes: limit)
          .components(separatedBy: "\n")
      ),
      ("ascii-swift", FramePerfTests.swiftSource(bytes: limit).components(separatedBy: "\n")),
    ]
    for (bytes, over) in [(limit - 1_000, false), (limit + 1_000, true)] {
      var scenes = sources.map { label, lines in
        (
          label,
          FramePerfTests.periodicDiff(
            lines, period: 8, bytes: bytes, overshoot: over, change: { $0 + " changed" },
            added: { ["added line \($0)", ""] })
        )
      }
      let count = bytes / 128 + (over ? 1 : 0)
      scenes.append(
        (
          "one-and-two-segments",
          FramePerfTests.SideDiff(
            old: FramePerfTests.asciiLines(count: count, length: 30).joined(separator: "\n"),
            new: FramePerfTests.asciiLines(count: count, length: 96).joined(separator: "\n"),
            lines: LineCorrespondence(hunks: [LineHunk(old: 0..<count, new: 0..<count)]))
        ))
      for (label, diff) in scenes {
        try measureSideResize(label, diff, over: over)
      }
    }
  }

  private func measureSideResize(_ label: String, _ diff: FramePerfTests.SideDiff, over: Bool)
    throws
  {
    let sides = try sideSurfaces(diff, paired: true)
    let (left, right) = (sides.left, sides.right)
    let total = left.document.text.utf8Length + right.document.text.utf8Length
    XCTAssertEqual(total > Self.wrapLimit, over, "前提: \(label): 左右の合計と上限")
    for opened in [left, right] {
      XCTAssertEqual(
        opened.surface.rows.wrapping != nil, !over, "\(label) \(total) バイト: 合計が上限以下の 2 面だけ折り返す")
    }
    guard !over else { return }
    let alone = try sideSurfaces(diff, paired: false)
    for opened in [alone.left, alone.right] {
      XCTAssertNotNil(opened.surface.rows.wrapping, "前提: \(label): 相手どうしでない 2 面も折り返す")
    }
    if label == "one-and-two-segments" {
      for (opened, expected) in [(left, 1), (right, 2)] {
        let text = opened.document.text
        XCTAssertEqual(
          Set(FramePerfTests.segments(of: text, rows: 0..<text.lineCount, on: opened.surface)),
          [expected], "前提: \(label): 片側の行はどれも \(expected) 段")
      }
    }
    var together: [Double] = []
    var separate: [Double] = []
    for step in 0..<11 {
      together.append(Self.resize([left, right], on: sides.pair, step: step))
      separate.append(Self.resize([alone.left, alone.right], on: nil, step: step))
    }
    for opened in [left, right] {
      XCTAssertEqual(
        opened.surface.size.width, FramePerfTests.sideSize.width,
        "前提: \(label): 相手どうしの 2 面とも、最後の 1 回で変えた片側の幅になっている")
    }
    let median = { (times: [Double]) in times.dropFirst().sorted()[times.count / 2 - 1] }
    let extra = median(zip(together, separate).map { $0 - $1 })
    print(
      "PERF-WRAP resize diff side", label, "bytes", total, "wraps",
      left.surface.rows.wrapping != nil, right.surface.rows.wrapping != nil, "cpu-ms p50",
      String(format: "%.2f", median(together)), "max",
      String(format: "%.2f", together.dropFirst().max() ?? 0), "unpaired p50",
      String(format: "%.2f", median(separate)), "extra p50", String(format: "%.2f", extra))
    if label != "one-and-two-segments" {
      XCTAssertLessThanOrEqual(
        median(together), 16, "\(label) \(total) バイト: 幅を変えた 1 回の main の仕事")
    }
    XCTAssertLessThanOrEqual(
      extra, 1, "\(label) \(total) バイト: 幅を変えた 1 回の main の仕事の、相手どうしでない 2 面との差")
  }

  private func sideSurfaces(_ diff: FramePerfTests.SideDiff, paired: Bool) throws -> Sides {
    let size = FramePerfTests.sideSize
    let left = try open(diff.old ?? "", name: "old.txt", size: size)
    let right = try open(diff.new ?? "", name: "new.txt", size: size)
    let rows = FramePerfTests.sideRows(
      diff.lines, old: left.document.text.lineCount, new: right.document.text.lineCount)
    left.surface.setPresentation(FramePerfTests.sidePresentation(), rows: rows.left)
    right.surface.setPresentation(FramePerfTests.sidePresentation(), rows: rows.right)
    let pair = paired ? stackPair(left.surface, right.surface, size: size) : nil
    return Sides(left: left, right: right, pair: pair)
  }

  private struct Sides {
    let left: Opened
    let right: Opened
    let pair: MetalSurfaceStack?
  }

  private static func resize(_ surfaces: [Opened], on pair: MetalSurfaceStack?, step: Int) -> Double
  {
    let size = FramePerfTests.sideSize
    let width = size.width - CGFloat(step % 2) * 20
    let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    transactMetalTextSurfaces {
      if let pair {
        pair.viewStateDidChange(
          size: CGSize(width: width * 2 + 1, height: size.height), scale: 2,
          space: FrameMaterial.defaultSpace, visible: false)
        pair.updateSections([], layout: StackLayout(leftWidth: width))
      } else {
        for opened in surfaces {
          opened.surface.placeStateDidChange(
            size: CGSize(width: width, height: size.height), scale: 2, visible: false)
        }
      }
    }
    return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
  }

  private static func interleavedRows(
    bodyLines: Int, source: DocumentRowSource, deletedFile: Bool
  ) -> SurfaceRows {
    let count = source.rowSourceContent.text.lineCount
    guard !deletedFile else { return FramePerfTests.deletedFileRows(source: source) }
    var insertions = (0..<min(count, bodyLines)).map {
      RowInsertion(line: $0, content: .lines([InsertedLine(line: $0, style: 1)]))
    }
    if count > bodyLines {
      insertions.append(
        RowInsertion(
          line: bodyLines,
          content: .lines((bodyLines..<count).map { InsertedLine(line: $0, style: 1) })))
    }
    return SurfaceRows(insertions: insertions, sources: [source])
  }

  private static func prefix(_ text: String, bytes: Int) -> String {
    var end = text.utf8.index(text.utf8.startIndex, offsetBy: min(bytes, text.utf8.count))
    while end.samePosition(in: text.unicodeScalars) == nil { end = text.utf8.index(before: end) }
    return String(text[..<end])
  }

  static func median(_ count: Int, _ body: () -> Void) -> Double {
    var samples: [Double] = []
    for _ in 0..<count {
      let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      body()
      samples.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
    }
    return samples.sorted()[count / 2]
  }
}
