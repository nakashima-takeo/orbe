import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension EditorDockTests {
  func testReplacingTheBodyKeepsTheFocusInThePopup() throws {
    let hosted = try host()
    let owner = Owner()
    hosted.popup.toggle(owner)
    XCTAssertTrue(hosted.window.firstResponder === owner.field, "前提: 中身の欄にフォーカス")

    let next = try hosted.tab.group.editor.open(try caseFile("b.txt", "b"), as: .pinned)
    pumpMain(until: { hosted.pane.document === next }, "前提: 本体が置き換わる")
    nextTurn()
    XCTAssertTrue(hosted.window.firstResponder === owner.field, "フォーカスは中身の欄に残る")
    XCTAssertTrue(hosted.popup.isOpen)
  }

  func testThePopupContentLastsWhileOpenAndIsNewOnEachOpen() throws {
    let hosted = try host()
    let pane = hosted.pane
    let owner = Owner()
    hosted.popup.toggle(owner)
    pumpMain(until: { owner.contentStamps.count == 1 }, "前提: 中身が窓に載る")

    let calls = owner.contentCalls
    for panel in [EditorShellModel.Panel.search, .files] {
      pane.filesPanel = panel
      flush(hosted.window)
    }
    XCTAssertGreaterThan(owner.contentCalls, calls, "前提: 置き場が組み直された")
    XCTAssertEqual(owner.contentStamps.count, 1, "中身は作り直されない")
    XCTAssertTrue(hosted.window.firstResponder === owner.field, "フォーカスは中身の欄に残る")
    XCTAssertTrue(hosted.popup.isOpen)

    hosted.popup.close(.focusLeft)
    hosted.popup.open(owner)
    pumpMain(until: { owner.contentStamps.count == 2 }, "開き直した中身が窓に載る")
    XCTAssertNotEqual(owner.contentStamps[0], owner.contentStamps[1], "開き直した中身は新しい")
    nextTurn()
    XCTAssertTrue(hosted.window.firstResponder === owner.field, "開き直した中身の欄にフォーカス")
    XCTAssertTrue(hosted.popup.isOpen, "開き直したポップアップは開いたまま")
  }
}
