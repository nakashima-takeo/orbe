import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension FramePerfTests {
  func testLongParagraphsSideBySide() throws {
    let lines = Self.paragraphs(length: 2_000, bytes: 200_000).components(separatedBy: "\n")
    let diff = Self.periodicDiff(
      lines, period: 8, change: Self.changingMiddle,
      added: { [Self.changingMiddle(lines[($0 * 8 + 6) % lines.count]), ""] })
    try scrollSideBySide("long-paragraphs diff side", diff)
  }

  func testDeletedFileSideBySide() throws {
    let text = Self.swiftSource(bytes: 1_000_000)
    let lines = TextRope(text).lineCount
    try scrollSideBySide(
      "1MB deleted file diff side",
      SideDiff(
        old: text, new: nil,
        lines: LineCorrespondence(hunks: [LineHunk(old: 0..<lines, new: 0..<0)])))
  }

  func testNewFileSideBySide() throws {
    let text = Self.swiftSource(bytes: 1_000_000)
    let lines = TextRope(text).lineCount
    try scrollSideBySide(
      "1MB new file diff side",
      SideDiff(
        old: nil, new: text,
        lines: LineCorrespondence(hunks: [LineHunk(old: 0..<0, new: 0..<lines)])))
  }

  func testGapRowsSideBySide() throws {
    let count = 3_000
    let short = (0..<count).map { "let row\($0) = \($0 * 7)" }
    let long = Self.asciiLines(count: count, length: 300)
    let diff = SideDiff(
      old: short.joined(separator: "\n") + "\n", new: long.joined(separator: "\n") + "\n",
      lines: LineCorrespondence(hunks: [LineHunk(old: 0..<count, new: 0..<count)]))
    try scrollSideBySide("gap-rows diff side", diff) { left, right in
      let segments = { (opened: Opened) in
        Self.segments(of: opened.document.text, rows: 0..<count, on: opened.surface)
      }
      XCTAssertEqual(Set(segments(left)), [1], "前提: 左の行はどれも 1 段")
      XCTAssertGreaterThanOrEqual(segments(right).min() ?? 0, 4, "前提: 右の行はどれも 4 段以上")
    }
  }

  func testAlternatingPairsAndPadsSideBySide() throws {
    try scrollSideBySide("alternating pairs and pads diff side", Self.alternatingDiff())
  }

  func testSideBySideOverTheLimit() throws {
    let lines = Self.swiftSource(bytes: 1_500_000).components(separatedBy: "\n")
    let comment = " // " + String(repeating: "a long trailing comment ", count: 20)
    let diff = Self.periodicDiff(
      lines, period: 12, change: { $0 + comment },
      added: { ["let added\($0) = \($0)", ""] })
    let total = (diff.old?.utf8.count ?? 0) + (diff.new?.utf8.count ?? 0)
    XCTAssertGreaterThan(total, Self.wrapLimit, "前提: 左右の合計が上限を超える")
    try scrollSideBySide("over-limit diff side", diff, sideways: true)
  }

  func scrollSideBySide(
    _ label: String, _ diff: SideDiff, sideways: Bool = false,
    check: (Opened, Opened) -> Void = { _, _ in }
  ) throws {
    let (left, right) = try attachSide(diff)
    right.surface.isEditable = false
    check(left, right)
    scrollSideBySide(label, left: left, right: right, sideways: sideways)
  }

  func scrollSideBySide(_ label: String, left: Opened, right: Opened, sideways: Bool = false) {
    waitUntilIdle(left.surface)
    waitUntilIdle(right.surface)
    print("PERF-FRAMES \(label) lines", right.document.text.lineCount)
    for loaded in [false, true] {
      let name = loaded ? "main-load" : "no-load"
      if loaded { startLoad() }
      for driven in [left, right] {
        reset(right.surface)
        runDrag([driven.surface], seconds: 3, speed: 2400)
        runFlick(driven.surface, peak: 6000)
        if sideways {
          let moved = runSideways(driven.surface, seconds: 1, speed: 1200)
          XCTAssertGreaterThan(moved, 0, "前提: 横にスクロールした")
        }
        waitUntilIdle(left.surface)
        waitUntilIdle(right.surface)
        let side = driven.surface === left.surface ? "driven-left" : "driven-right"
        report(label, "\(name) \(side)", totals(right.surface))
        XCTAssertEqual(left.surface.scrollPosition, right.surface.scrollPosition, "2 面は同じ位置")
      }
      load?.invalidate()
      load = nil
    }
  }

  func runSideways(_ surface: MetalTextSurface, seconds: Double, speed: Double) -> Double {
    let step = 0.0057
    var moved = 0.0
    for direction in [-1.0, 1.0] {
      var inputs = [Planned(at: 0, phase: .began)]
      for k in 1...Int(seconds / 2 / step) {
        inputs.append(Planned(at: Double(k) * step, phase: .changed, dx: direction * speed * step))
      }
      inputs.append(Planned(at: seconds / 2 + step, phase: .ended))
      feed([surface], inputs)
      if direction < 0 { moved = surface.scrollPosition.x }
    }
    return moved
  }
}
