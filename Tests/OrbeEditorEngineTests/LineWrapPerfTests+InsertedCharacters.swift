import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension LineWrapPerfTests {
  private static let lineCount = 10_000

  private static func lines(_ word: String) -> [String] {
    (0..<lineCount).map {
      "  let \(word)\($0) = compute(offset: \($0), scale: 2.0, into: &buffer) // \(word) note"
    }
  }

  private static func inserted(renewed: Range<Int>) -> InsertedCharacters {
    var inserted = InsertedCharacters()
    for line in 0..<lineCount {
      let shift = renewed.contains(line) ? 1 : 0
      inserted.document.append(
        InsertedCharacters.Row(line: line, source: 0, sourceLine: line),
        (0..<5).map {
          InsertedCharacters.Span(
            columns: $0 * 10..<$0 * 10 + 4, text: $0 * 12 + shift..<$0 * 12 + 10 + shift, style: 0)
        })
    }
    return inserted
  }

  private static func characters(renewed: Range<Int>) -> SurfaceCharacters {
    var characters = SurfaceCharacters()
    for line in 0..<lineCount {
      let shift = renewed.contains(line) ? 1 : 0
      characters.document.append(
        SurfaceCharacters.Row(line: line),
        (0..<5).map {
          SurfaceCharacters.Span(columns: $0 * 10 + shift..<$0 * 10 + 4 + shift, style: 0)
        })
    }
    return characters
  }

  private func openScene(isInserted: Bool) throws -> Opened {
    let opened = try open(
      Self.lines("value").joined(separator: "\n"), name: "a.txt",
      size: CGSize(width: 900, height: 800))
    let source = InsertedText()
    _ = source.lines(Self.lines("previous"))
    let inserted = isInserted ? Self.inserted(renewed: 0..<0) : InsertedCharacters()
    opened.surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, characterStyles: [CharacterStyle(background: .red)]),
      rows: SurfaceRows(
        sources: [source], characters: Self.characters(renewed: 0..<0),
        insertedCharacters: inserted))
    XCTAssertNotNil(opened.surface.rows.wrapping, "前提: 折り返す")
    XCTAssertNotNil(opened.surface.snapshot(), "前提: 見えている行を描ける")
    return opened
  }

  private static func report(_ label: String, _ times: [Double]) {
    let sorted = times.sorted()
    print(
      "PERF-WRAP inserted", label, "n", times.count, "cpu-ms p50",
      String(format: "%.3f", percentile(sorted, 0.5)), "p99",
      String(format: "%.3f", percentile(sorted, 0.99)))
  }

  private static func percentile(_ sorted: [Double], _ share: Double) -> Double {
    sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))]
  }

  private static func time(_ body: () -> Void) -> Double { median(1, body) }

  func testReplacingInsertedCharacters() throws {
    let opened = try openScene(isInserted: true)
    let surface = opened.surface
    var one: [Double] = []
    var ranges: [Double] = []
    var all: [Double] = []
    for step in 0..<41 {
      let line = (step * 2_477 + 1) % Self.lineCount
      let inserted = Self.inserted(renewed: line..<line + 1)
      let characters = Self.characters(renewed: line..<line + 1)
      surface.setInsertedCharacters(Self.inserted(renewed: 0..<0))
      one.append(Self.time { surface.setInsertedCharacters(inserted) })
      ranges.append(Self.time { surface.setCharacters(characters) })
    }
    for step in 0..<11 {
      let inserted = Self.inserted(renewed: 0..<(step.isMultiple(of: 2) ? Self.lineCount : 0))
      all.append(Self.time { surface.setInsertedCharacters(inserted) })
    }
    Self.report("replace one-line", one)
    Self.report("replace one-line-ranges (参考)", ranges)
    Self.report("replace all-lines", all)
    XCTAssertLessThanOrEqual(
      Self.percentile(one.sorted(), 0.5), 1, "1 行だけが変わる置き直し 1 回の main の仕事")
  }

  func testTypingOnALineWithInsertedCharacters() throws {
    for isInserted in [false, true] {
      let opened = try openScene(isInserted: isInserted)
      let surface = opened.surface
      let caret = opened.document.text.lineStart(Self.lineCount / 3) + 24
      surface.selectedRange = NSRange(location: caret, length: 0)
      surface.reveal(NSRange(location: caret, length: 0), policy: .center)
      _ = surface.snapshot()
      surface.placed.view.insertText("x")
      var times: [Double] = []
      for character in String(repeating: "let value = compute(offset) ok ", count: 10) {
        times.append(Self.time { surface.placed.view.insertText(String(character)) })
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
      }
      let label = isInserted ? "typing" : "typing none"
      Self.report(label, times)
      XCTAssertLessThanOrEqual(
        Self.percentile(times.sorted(), 0.99), 1, "\(label): 打鍵 1 回の main の仕事の p99")
    }
  }

  func testResizingWithInsertedCharacters() throws {
    for isInserted in [false, true] {
      let opened = try openScene(isInserted: isInserted)
      let times = (0..<11).map { step in
        Self.time {
          opened.surface.placeStateDidChange(
            size: CGSize(width: 860 + (step % 2) * 40, height: 800))
        }
      }
      Self.report(isInserted ? "resize" : "resize none", Array(times.dropFirst()))
    }
  }
}
