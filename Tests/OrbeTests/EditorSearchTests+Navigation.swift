import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension EditorSearchTests {
  func testCommandFWhileTheFieldIsShownReseedsAndSelectsTheField() throws {
    let hosted = try host("alpha beta\ngamma\nalpha\n")
    let pane = hosted.pane
    let document = hosted.document
    document.surface.selectedRange = NSRange(location: 1, length: 0)
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("f")))
    catchUp(pane)
    let bar = try XCTUnwrap(pane.findField.model)
    func field() -> NSTextView? {
      (hosted.window.firstResponder as? NSTextView).flatMap {
        $0.isDescendant(of: pane.barHost) ? $0 : nil
      }
    }
    pumpMain(until: { field() != nil }, "入力欄に焦点")
    XCTAssertEqual(field()?.selectedRange(), NSRange(location: 0, length: 5), "出た欄の種も全選択")

    hosted.window.makeFirstResponder(document.surface.placeView)
    document.surface.selectedRange = NSRange(location: 12, length: 0)
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("f")))
    catchUp(pane)
    XCTAssertEqual(pane.search.needle, "gamma", "キャレットの語で取り直す")
    pumpMain(
      until: {
        bar.needle == "gamma" && field()?.string == "gamma"
          && field()?.selectedRange() == NSRange(location: 0, length: 5)
      },
      "欄へ写り、全選択")
    XCTAssertEqual(document.surface.selectedRange, NSRange(location: 12, length: 0), "選択は動かない")

    document.surface.selectedRange = NSRange(location: 2, length: 12)
    try XCTUnwrap(field()).setSelectedRange(NSRange(location: 5, length: 0))
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("f")))
    catchUp(pane)
    XCTAssertEqual(pane.search.needle, "gamma", "種が無ければ前の needle")
    pumpMain(
      until: { field()?.selectedRange() == NSRange(location: 0, length: 5) }, "焦点のある入力欄も全選択")
  }

  func testEnterStartsFromTheSelectionEndAndShiftEnterFromItsStart() throws {
    let hosted = try host("foo foo foo\n")
    let pane = hosted.pane
    let document = hosted.document
    document.surface.selectedRange = NSRange(location: 5, length: 0)
    pane.showSearch()
    catchUp(pane)
    XCTAssertEqual(pane.search.needle, "foo")
    pane.search.previous()
    XCTAssertEqual(document.surface.selectedRange, NSRange(location: 0, length: 3), "中の一致を飛ばして前へ")

    document.surface.selectedRange = NSRange(location: 0, length: 6)
    pane.search.next()
    XCTAssertEqual(document.surface.selectedRange, NSRange(location: 8, length: 3), "選択の終わりから次へ")
  }

  func testRetypingTheNeedleSearchesFromTheCaretBeforeTheSearchMovedIt() throws {
    let hosted = try host("- a ab a\n")
    let pane = hosted.pane
    let document = hosted.document
    document.surface.selectedRange = NSRange(location: 0, length: 0)
    pane.showSearch()
    catchUp(pane)
    XCTAssertEqual(pane.search.needle, "", "前提: 種が無い")
    pane.search.setNeedle("a")
    catchUp(pane)
    XCTAssertEqual(document.surface.selectedRange, NSRange(location: 2, length: 1))
    pane.search.setNeedle("ab")
    catchUp(pane)
    XCTAssertEqual(document.surface.selectedRange, NSRange(location: 4, length: 2))
    pane.search.setNeedle("a")
    catchUp(pane)
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: 2, length: 1), "開いたときのキャレットから")

    document.surface.selectedRange = NSRange(location: 5, length: 0)
    pane.search.setNeedle("ab")
    catchUp(pane)
    pane.search.setNeedle("a")
    catchUp(pane)
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: 7, length: 1), "本文で動かしたキャレットから")
  }

  func testEscapeInTheTextClosesTheFieldBeforeCollapsingCursors() throws {
    let hosted = try host("one one one\n")
    let pane = hosted.pane
    let surface = hosted.document.surface
    surface.selectedRange = NSRange(location: 0, length: 3)
    pane.showSearch()
    catchUp(pane)
    hosted.window.makeFirstResponder(surface.placeView)
    surface.placeView.perform(NSSelectorFromString("selectHighlights:"), with: nil)
    XCTAssertEqual(surface.cursorSelections.count, 3, "前提")
    let escape = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: hosted.window.windowNumber, context: nil, characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    hosted.window.sendEvent(escape)
    XCTAssertNil(pane.findField.model, "まず欄を閉じる")
    XCTAssertTrue(hosted.window.firstResponder === surface.placeView, "焦点は本文のまま")
    XCTAssertEqual(surface.cursorSelections.count, 3, "カーソルはそのまま")
    hosted.window.sendEvent(escape)
    XCTAssertEqual(surface.cursorSelections, [NSRange(location: 0, length: 3)], "主の 1 本")
    hosted.window.sendEvent(escape)
    XCTAssertEqual(surface.cursorSelections, [NSRange(location: 3, length: 0)], "選択を解く")
  }

  func testEnterRightAfterRetypingSelectsTheFirstMatchThenStepsFromIt() throws {
    let hosted = try host(" a x ab ab\n")
    let pane = hosted.pane
    let document = hosted.document
    pane.showSearch()
    catchUp(pane)
    pane.search.setNeedle("a")
    catchUp(pane)
    XCTAssertEqual(document.surface.selectedRange, NSRange(location: 1, length: 1), "前提")

    pane.search.setNeedle("ab")
    XCTAssertEqual(pane.search.matches.map(\.location), [1, 5, 8], "届くまでは前の一致を出したまま")
    pane.search.next()
    XCTAssertEqual(document.surface.selectedRange, NSRange(location: 1, length: 1), "届く前は動かない")
    catchUp(pane)
    XCTAssertEqual(pane.search.matches.map(\.location), [5, 8])
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: 8, length: 2),
      "最初の一致（5）の次の一致へ（前の選択 1 から進む 5 ではない）")
  }

  func testOnlyTheLastStepPressedWhileWaitingIsApplied() throws {
    let hosted = try host("x ab ab ab\n")
    let pane = hosted.pane
    let document = hosted.document
    pane.showSearch()
    catchUp(pane)
    pane.search.setNeedle("b")
    catchUp(pane)
    XCTAssertEqual(document.surface.selectedRange, NSRange(location: 3, length: 1), "前提")

    pane.search.setNeedle("ab")
    pane.search.next()
    pane.search.previous()
    catchUp(pane)
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: 8, length: 2),
      "最初の一致（2）の前へ循環（Enter も当てれば 2 に戻り、先に押した Enter だけなら 5）")
  }

  func testEnterWhileRefreshingAfterAnEditStepsAtOnceOverTheShiftedMatches() throws {
    let hosted = try host("ab ab ab\n")
    let pane = hosted.pane
    let document = hosted.document
    pane.showSearch()
    catchUp(pane)
    pane.search.setNeedle("ab")
    catchUp(pane)
    hosted.window.makeFirstResponder(document.surface.placeView)
    document.surface.selectedRange = NSRange(location: 0, length: 0)
    var refresh: (() -> Void)?
    pane.search.refreshDelay.schedule = { _, fire in refresh = fire }
    document.surface.placeView.keyDown(with: .key("z", []))
    XCTAssertEqual(bodyText(document), "zab ab ab\n", "前提")
    try XCTUnwrap(refresh)()

    pane.search.next()
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: 1, length: 2), "取り直しの結果を待たずに、ずらした一致へ")
  }

  func testMovingTheSelectionWhileWaitingCancelsTheDeferredSelection() throws {
    let hosted = try host("x ab ab\n")
    let pane = hosted.pane
    let document = hosted.document
    pane.showSearch()
    catchUp(pane)
    pane.search.setNeedle("ab")
    pane.search.next()
    document.surface.selectedRange = NSRange(location: 1, length: 0)
    catchUp(pane)
    XCTAssertEqual(pane.search.matches.map(\.location), [2, 5], "一致は届く")
    XCTAssertEqual(document.surface.selectedRange, NSRange(location: 1, length: 0), "人の選択はそのまま")
  }

  func testSwitchingDocumentsKeepsTheCountUntilTheNewMatchesArrive() throws {
    let hosted = try host("one two one\n")
    let pane = hosted.pane
    pane.showSearch()
    catchUp(pane)
    pane.search.setNeedle("one")
    catchUp(pane)
    let seen = counts(pane)
    let other = try hosted.tab.group.editor.open(try caseFile("t.txt", "one\n"), as: .pinned)
    XCTAssertFalse(seen().contains { $0.1 == 0 }, "届く前に一致なしを出さない: \(seen())")
    other.surface.selectedRange = NSRange(location: 2, length: 0)
    XCTAssertFalse(seen().contains { $0.1 == 0 }, "届く前に選択が動いても一致なしを出さない: \(seen())")
    catchUp(pane)
    XCTAssertEqual(seen().last?.1, 1, "新しい文書の件数")
  }

  func testMatchesAnsweredAfterClosingDoNotShow() throws {
    let hosted = try host(" ab ab\n")
    let pane = hosted.pane
    pane.showSearch()
    catchUp(pane)
    XCTAssertEqual(pane.search.needle, "", "前提: 種が無い")
    pane.search.setNeedle("ab")
    pane.closeSearch()
    catchUp(pane)
    XCTAssertEqual(pane.search.matches, [], "閉じた検索の一致は戻らない")
  }
}
