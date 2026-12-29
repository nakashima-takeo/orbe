import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceFoldsTests: EngineTestCase {
  let size = CGSize(width: 600, height: 400)

  static func banded() -> SurfacePresentation {
    SurfacePresentation(
      showsMinimap: false,
      foldBand: FoldBand(
        height: 22, background: .blue, hoverBackground: .red, lineColor: .green, lineWidth: 1,
        label: nil))
  }

  func folded(_ folds: [Range<Int>], target: (any SurfaceFoldTarget)? = nil) -> SurfaceRows {
    SurfaceRows(folds: folds, foldTarget: target)
  }

  func hostedRows(_ count: Int = 200, wraps: Bool = false, width: Int = 10) throws -> Opened {
    let opened = try open(rows(count, width: width), size: size, wraps: wraps)
    opened.surface.setPresentation(Self.banded(), rows: SurfaceRows())
    _ = host(opened, size: size)
    return opened
  }

  private func line(of surface: MetalTextSurface) -> Int {
    surface.currentContent!.text.row(containing: surface.selectedRange.location)
  }

  private func caret(_ surface: MetalTextSurface, atLine line: Int, column: Int = 0) {
    surface.selectedRange = NSRange(
      location: surface.currentContent!.text.lineStart(line) + column, length: 0)
  }

  func testFoldedLinesTakeNoHeightAndTheBandSitsAtTheFoldStart() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    surface.setRows(folded([10..<50, 60..<150]))
    let rows = surface.rows
    let lineHeight = Double(surface.config.lineHeight)
    XCTAssertEqual(rows.y(ofLine: 9), 9 * lineHeight)
    XCTAssertEqual(rows.top(ofBand: 0), 10 * lineHeight)
    XCTAssertEqual(rows.y(ofLine: 50), 10 * lineHeight + 22)
    XCTAssertEqual(rows.y(ofLine: 150), 20 * lineHeight + 44)
    XCTAssertEqual(rows.totalHeight(lineCount: 201), 71 * lineHeight + 44)
    for line in [0, 9, 50, 59, 150, 200] {
      guard case .line(let found, _) = rows.item(atY: rows.y(ofLine: line) + 5) else {
        return XCTFail("行 \(line) の y が塊に当たった")
      }
      XCTAssertEqual(found, line)
    }
    guard case .band(0) = rows.item(atY: 10 * lineHeight + 5) else {
      return XCTFail("帯に当たらない")
    }
    XCTAssertEqual(rows.visibleRuns(in: 0...200), [0...9, 50...59, 150...200])

    surface.setRows(folded([0..<10, 190..<201]))
    XCTAssertEqual(surface.rows.y(ofLine: 10), 22, "先頭の畳みの帯の下")
    XCTAssertEqual(
      surface.rows.lastTop(lineCount: 201), 22 + 180 * lineHeight + 22 - lineHeight,
      "末尾が畳まれていれば、末尾の帯の下端の 1 行が最上段に来る所まで")
  }

  func testFoldedWrappedLinesTakeNoHeight() throws {
    let opened = try hostedRows(wraps: true, width: 150)
    let surface = opened.surface
    let per = surface.rows.height(ofLine: 0)
    XCTAssertGreaterThan(per, 1, "前提: 行が折り返す")
    surface.setRows(folded([10..<50, 60..<150]))
    let rows = surface.rows
    let lineHeight = Double(surface.config.lineHeight)
    XCTAssertEqual(rows.y(ofLine: 50), Double(10 * per) * lineHeight + 22)
    XCTAssertEqual(rows.y(ofLine: 150), Double(20 * per) * lineHeight + 44)
    for line in [9, 50, 150] {
      guard
        case .line(let found, let segment) = rows.item(atY: rows.y(ofLine: line) + lineHeight + 5)
      else { return XCTFail("行 \(line) の y が塊に当たった") }
      XCTAssertEqual(found, line)
      XCTAssertEqual(segment, 1)
    }
  }

  func testTheViewportListsTheVisibleRunsAroundFolds() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    surface.setRows(folded([5..<100]))
    surface.flush()
    let lines = surface.viewport.lines
    XCTAssertEqual(lines.count, 2)
    XCTAssertEqual(lines.first?.lowerBound, 0)
    XCTAssertEqual(lines.first?.upperBound, 4)
    XCTAssertEqual(lines.last?.lowerBound, 100)
  }

  func testFoldsFollowEditsOutsideThem() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    surface.setRows(folded([10..<50, 60..<150]))
    caret(surface, atLine: 55)
    surface.placed.view.insertText(
      "NEW\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    surface.flush()
    XCTAssertEqual(surface.rows.fold(0), 10..<50)
    XCTAssertEqual(surface.rows.fold(1), 61..<151)
    caret(surface, atLine: 56)
    surface.placed.view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    surface.flush()
    XCTAssertEqual(surface.rows.fold(1), 60..<150)
  }

  func testKeyMovesLandOnVisibleLines() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    surface.setRows(folded([10..<50, 190..<201]))
    caret(surface, atLine: 9)
    surface.placed.view.doCommand(by: #selector(NSResponder.moveDown(_:)))
    XCTAssertEqual(line(of: surface), 50)
    surface.placed.view.doCommand(by: #selector(NSResponder.moveUp(_:)))
    XCTAssertEqual(line(of: surface), 9)
    surface.selectedRange = NSRange(
      location: surface.currentContent!.text.lineStart(10) - 1, length: 0)
    surface.placed.view.doCommand(by: #selector(NSResponder.moveRight(_:)))
    XCTAssertEqual(surface.selectedRange.location, surface.currentContent!.text.lineStart(50))
    surface.placed.view.doCommand(by: #selector(NSResponder.moveToEndOfDocument(_:)))
    XCTAssertEqual(line(of: surface), 189)
    surface.placed.view.doCommand(by: #selector(NSResponder.moveDownAndModifySelection(_:)))
    XCTAssertEqual(line(of: surface), 189, "進む先に見えている行が無ければ手前で止まる")
  }

  func testAddingACursorNextToABandEntersTheFold() throws {
    struct Case {
      let folds: [Range<Int>]
      let from: [[Int]]
      let below: Bool
      let expected: [[Int]]
    }
    for sample in [
      Case(
        folds: [10..<50], from: [[9, 0], [9, 0]], below: true, expected: [[9, 9], [10, 10]]),
      Case(
        folds: [10..<50], from: [[50, 0], [50, 0]], below: false, expected: [[50, 50], [49, 49]]),
      Case(
        folds: [10..<60], from: [[9, 0], [9, 0]], below: true, expected: [[9, 9], [10, 10]]),
      Case(folds: [10..<50], from: [[8, 2], [9, 4]], below: true, expected: [[8, 10]]),
    ] {
      let opened = try hostedRows(59)
      let surface = opened.surface
      let target = FoldRecorder()
      surface.setRows(folded(sample.folds, target: target))
      surface.flush()
      let text = try XCTUnwrap(surface.currentContent?.text)
      let ends = sample.from.map { text.lineStart($0[0]) + $0[1] }
      surface.selectedRange = NSRange(location: ends[0], length: ends[1] - ends[0])
      surface.editor.perform(.insertCursor(below: sample.below))
      surface.flush()
      let selections = surface.editor.state.cursors.all.map(\.selection)
      XCTAssertEqual(
        selections.map { [$0.location, NSMaxRange($0)].map(text.row(containing:)) },
        sample.expected, "\(sample)")
      XCTAssertEqual(target.entered, [IndexSet(integer: 0)], "\(sample)")
    }
  }

  func testACaretInsideAFoldAsksTheTargetToOpenIt() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let target = FoldRecorder()
    caret(surface, atLine: 30)
    surface.setRows(folded([10..<50, 60..<150], target: target))
    surface.flush()
    XCTAssertEqual(target.entered, [], "並びを置いただけでは呼ばない")

    target.onEnter = { folds in
      XCTAssertEqual(folds, IndexSet(integer: 0))
      surface.setRows(self.folded([60..<150], target: target))
    }
    surface.placed.view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
    surface.flush()
    XCTAssertEqual(target.entered, [IndexSet(integer: 0)])
    XCTAssertEqual(surface.rows.foldCount, 1, "受け手が置き直した並び")
    XCTAssertEqual(surface.rows.fold(0), 60..<150)

    target.onEnter = nil
    surface.placed.view.doCommand(by: #selector(NSResponder.selectAll(_:)))
    surface.flush()
    XCTAssertEqual(target.entered.count, 1, "範囲の選択では呼ばない")
  }

  func testRevealingARangeInsideAFoldAsksTheTargetToOpenIt() throws {
    let text =
      (0..<200).map { [5, 30].contains($0) ? "needle \($0)" : "row \($0)" }
      .joined(separator: "\n") + "\n"
    let opened = try open(text, size: size)
    opened.surface.setPresentation(Self.banded(), rows: SurfaceRows())
    _ = host(opened, size: size)
    let surface = opened.surface
    let target = FoldRecorder()
    surface.setRows(folded([10..<50], target: target))
    caret(surface, atLine: 5, column: 1)
    surface.flush()
    target.onEnter = { _ in surface.setRows(self.folded([], target: target)) }
    let next = #selector(MetalTextView.addSelectionToNextFindMatch(_:))
    surface.placed.view.doCommand(by: next)
    surface.flush()
    XCTAssertEqual(target.entered, [], "見えている行の語を選ぶだけでは呼ばない")
    surface.placed.view.doCommand(by: next)
    surface.flush()
    XCTAssertEqual(target.entered, [IndexSet(integer: 0)], "足した一致の畳みの添字を渡す")
    XCTAssertEqual(surface.rows.foldCount, 0, "受け手が置き直した並び")
    XCTAssertEqual(surface.cursorSelections.count, 2, "一致を足す")
    XCTAssertTrue(
      surface.viewport.lines.contains { $0.contains(30) }, "足した一致の行を、置き直した並びで見せる")
  }

  func testFoldsInAPairKeepBothSidesAligned() throws {
    let left = try open(rows(200, width: 150), size: size)
    let right = try open(
      (0..<200).map { "row \($0) " + String(repeating: "y", count: $0 % 3 == 0 ? 30 : 200) }
        .joined(separator: "\n") + "\n", size: size)
    for opened in [left, right] {
      opened.surface.setPresentation(Self.banded(), rows: SurfaceRows())
    }
    stackPair(left.surface, right.surface, size: size)
    left.surface.setRows(folded([10..<50, 60..<150]))
    right.surface.setRows(folded([10..<50, 60..<150]))
    left.surface.flush()
    right.surface.flush()
    for line in [0, 9, 50, 59, 150, 199] {
      XCTAssertEqual(
        left.surface.rows.y(ofLine: line), right.surface.rows.y(ofLine: line), "行 \(line)")
    }
    caret(right.surface, atLine: 55)
    right.surface.placed.view.insertText(
      String(repeating: "z", count: 400), replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    right.surface.flush()
    left.surface.flush()
    for line in [50, 56, 150, 199] {
      XCTAssertEqual(
        left.surface.rows.y(ofLine: line), right.surface.rows.y(ofLine: line), "打った後の行 \(line)")
    }
  }
}

@MainActor
final class FoldRecorder: SurfaceFoldTarget {
  var entered: [IndexSet] = []
  var pressed: [Int] = []
  var onEnter: ((IndexSet) -> Void)?

  func surface(_ surface: any TextSurface, didEnterFolds folds: IndexSet) {
    entered.append(folds)
    onEnter?(folds)
  }

  func surface(_ surface: any TextSurface, didPressFold fold: Int) {
    pressed.append(fold)
  }
}
