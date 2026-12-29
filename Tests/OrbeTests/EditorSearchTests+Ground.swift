import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorSearchTests {
  func testEveryMatchGetsAGroundAndTextWithoutAMatchDoesNot() throws {
    let hosted = try host("x a b y\nx a b y\nx c d y\n")
    let pane = hosted.pane
    pane.showSearch()
    catchUp(pane)
    pane.search.setNeedle("a b")
    catchUp(pane)
    XCTAssertEqual(hosted.document.surface.selectedRange, NSRange(location: 2, length: 3))
    let other = cellCenter(hosted, line: 2, column: 3)
    let unmatched = cellCenter(hosted, line: 3, column: 3)
    let ground = try PaneProbe(pane).rgb(other.x, y: cellCenter(hosted, line: 6, column: 3).y)
    let drawn = try probe(pane) { try !PaneProbe.same($0.rgb(other.x, y: other.y), ground) }
    XCTAssertTrue(
      PaneProbe.same(try drawn.rgb(unmatched.x, y: unmatched.y), ground), "一致の無い行は地のまま")

    pane.search.setNeedle("c d")
    catchUp(pane)
    let moved = try probe(pane) { try !PaneProbe.same($0.rgb(unmatched.x, y: unmatched.y), ground) }
    XCTAssertTrue(PaneProbe.same(try moved.rgb(other.x, y: other.y), ground), "前の needle の地は残らない")
  }

  func testTheCurrentMatchStandsOutUntilTheSelectionLeavesIt() throws {
    let hosted = try host("x a b y\nx a b y\n")
    let pane = hosted.pane
    pane.showSearch()
    catchUp(pane)
    pane.search.setNeedle("a b")
    catchUp(pane)
    XCTAssertEqual(
      hosted.document.surface.selectedRange, NSRange(location: 2, length: 3), "前提: 1 行目の一致が現在")
    let pairs = [
      (cellCenter(hosted, line: 1, column: 3), cellCenter(hosted, line: 2, column: 3)),
      (cellCenter(hosted, line: 1, column: 12), cellCenter(hosted, line: 2, column: 12)),
    ]
    func alike(_ probe: PaneProbe) throws -> [Bool] {
      try pairs.map {
        try PaneProbe.same(probe.rgb($0.0.x, y: $0.0.y), probe.rgb($0.1.x, y: $0.1.y))
      }
    }
    let lit = try alike(probe(pane) { try alike($0) == [false, false] })
    XCTAssertEqual(lit, [false, false], "現在の一致は他の一致と違う地で、その行には行全体の地")

    hosted.document.surface.selectedRange = NSRange(location: 0, length: 0)
    XCTAssertNil(pane.search.current)
    let left = try alike(probe(pane) { try alike($0) == [true, true] })
    XCTAssertEqual(left, [true, true], "外れた一致は他の一致と同じ地に戻り、行の地も消える")
  }

  func testTheGroundStaysOnItsMatchWhileTheTextScrolls() throws {
    var source = Array(repeating: "", count: 60)
    source[5] = "x a b y"
    source[29] = "x a b y"
    let hosted = try host(source.joined(separator: "\n") + "\n")
    let pane = hosted.pane
    pane.showSearch()
    catchUp(pane)
    pane.search.setNeedle("a b")
    catchUp(pane)
    XCTAssertEqual(
      hosted.document.text.row(containing: hosted.document.surface.selectedRange.location), 5)
    let scrolled = cellCenter(hosted, line: 10, column: 3)
    let ground = try PaneProbe(pane).rgb(scrolled.x, y: cellCenter(hosted, line: 12, column: 3).y)
    XCTAssertTrue(PaneProbe.same(try PaneProbe(pane).rgb(scrolled.x, y: scrolled.y), ground))

    try engine(hosted.document).scroll(toFirstLine: 20)
    _ = try probe(pane) { try !PaneProbe.same($0.rgb(scrolled.x, y: scrolled.y), ground) }
  }

  func testTheCountPositionFollowsTheSelection() throws {
    let hosted = try host("foo bar\nfoo baz\nFOO\n")
    let pane = hosted.pane
    let seen = counts(pane)
    pane.showSearch()
    catchUp(pane)
    XCTAssertEqual(pane.search.needle, "foo", "前提: キャレットの語が種")
    XCTAssertNil(seen().last?.0, "キャレットは一致ではない")
    pane.search.next()
    XCTAssertEqual(seen().last?.0, 1)

    hosted.document.surface.selectedRange = NSRange(location: 12, length: 0)
    XCTAssertNil(seen().last?.0, "選択が一致から外れれば位置は無い")
    XCTAssertEqual(seen().last?.1, 3)
    XCTAssertNil(pane.search.current, "現在の一致も無い")
    XCTAssertEqual(pane.search.matches.count, 3, "一致は取り直さない")

    pane.search.next()
    XCTAssertEqual(seen().last?.0, 3, "Enter はキャレットの先の一致へ")
    XCTAssertEqual(hosted.document.surface.selectedRange, NSRange(location: 16, length: 3))
  }

  func testNoMatchShowsInTheFieldInDangerAndClearsWhenAMatchReturns() throws {
    let hosted = try host("foo bar\n")
    let pane = hosted.pane
    pane.showSearch()
    catchUp(pane)
    let bar = try XCTUnwrap(pane.findField.model)
    func type(_ needle: String) {
      bar.needle = needle
      bar.onNeedleChange?(needle)
      catchUp(pane)
    }
    pumpMain(until: { self.findFieldView(pane) != nil }, "欄が上のバーに出る")
    let input = try XCTUnwrap(findFieldView(pane))
    let inputFrame = pane.convert(input.bounds, from: input)
    let lead =
      Theme.Layout.editorFieldPadLeading + Theme.Layout.editorFieldGlyph
      + Theme.Layout.editorFieldGap
    func barHasRed(_ probe: PaneProbe) throws -> Bool {
      let frame = CGRect(
        x: inputFrame.minX, y: pane.barHost.frame.minY,
        width: Theme.Layout.editorBarFindWidth - lead, height: pane.barHost.frame.height
      ).insetBy(dx: 0, dy: 4)
      return try stride(from: frame.minX, to: frame.maxX, by: 0.5).contains { x in
        try stride(from: frame.minY, to: frame.maxY, by: 0.5).contains { y in
          let c = try probe.rgb(x, y: y)
          return c[0] > c[1] + 50 && c[0] > c[2] + 50
        }
      }
    }

    type("zzz")
    _ = try probe(pane) { try barHasRed($0) }
    type("foo")
    _ = try probe(pane) { try !barHasRed($0) }
  }

  func testReopeningAfterClosingSearchesTheSameDocumentAgain() throws {
    let hosted = try host("one two one\n")
    let pane = hosted.pane
    pane.showSearch()
    catchUp(pane)
    pane.search.setNeedle("one")
    catchUp(pane)
    try XCTUnwrap(pane.findField.model).onClose?()

    XCTAssertTrue(pane.performKeyEquivalent(with: .key("f")))
    catchUp(pane)
    let bar = try XCTUnwrap(pane.findField.model)
    XCTAssertEqual(bar.needle, "one", "選択（閉じる前の一致）が種になる")
    XCTAssertEqual(pane.search.matches.count, 2)
    bar.onNeedleChange?("two")
    catchUp(pane)
    XCTAssertEqual(pane.search.matches.map(\.location), [4])
    XCTAssertEqual(hosted.document.surface.selectedRange, NSRange(location: 4, length: 3))
  }

  func testSearchingDoesNotDirtyTheDocumentOrEnterTheUndoHistory() throws {
    let text = "foo bar\nfoo baz\n"
    let hosted = try host(text)
    let pane = hosted.pane
    let document = hosted.document
    pane.showSearch()
    catchUp(pane)
    pane.search.setNeedle("foo")
    catchUp(pane)
    pane.search.next()
    pane.closeSearch()

    XCTAssertEqual(bodyText(document), text)
    XCTAssertFalse(document.isDirty)
    XCTAssertTrue(hosted.tab.group.editor.documentsToDiscard().isEmpty)
    XCTAssertEqual(document.surface.placeView.undoManager?.canUndo, false)
  }
}
