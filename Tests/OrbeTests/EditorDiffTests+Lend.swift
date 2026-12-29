import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func testDiscardingADocumentTheDiffBorrowsLeavesItsSurfaceOnNoStack() throws {
    try repo.write("a.txt", "changed\n")
    let (tab, window) = tab()
    let editor = tab.group.editor
    let pane = tab.group.view.editor
    let document = try editor.open(repo.url("a.txt"), as: .pinned)
    editor.documentStack(of: document).responder.perform(Selector(("insertText:")), with: "Z")
    XCTAssertTrue(document.isDirty, "前提: Files で打って未保存")
    let diff = try editor.openDiff(id("a.txt", .workingTree))
    editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    let list = try XCTUnwrap(editor.diffList(on: .changes))
    let lent = try engine(document)
    pumpMain(until: { diff.document === document && lent.stack === list.stack }, "前提: 差分が面を借りる")

    pane.requestClose([document.url])
    let sheet = try XCTUnwrap(window.attachedSheet, "前提: 確認が出る")
    window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
    let reopened = try XCTUnwrap(editor.diff(on: .changes))
    XCTAssertFalse(reopened === diff, "前提: 同じ対象で開き直す")
    let next = try XCTUnwrap(reopened.document)
    let shown = try engine(next)
    let reopenedList = try XCTUnwrap(editor.diffList(on: .changes))
    pumpMain(until: { shown.stack === reopenedList.stack }, "開き直した差分は、新しい文書の面を自分の並びに載せる")
    XCTAssertNil(lent.stack, "捨てた文書の面は、どの並びにも載らない")

    next.surface.placeView.perform(Selector(("insertText:")), with: "Y")
    XCTAssertTrue(next.isDirty, "開き直した差分の面で打てる")
  }
}
