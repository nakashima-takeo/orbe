import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorCore

extension EditorPaneViewTests {
  func testADocumentShownInAHiddenEditorFaceWaitsOnlyWhenTheFaceAppears() throws {
    let tab = LoneTab(
      cwd: TestScratch.caseDir.path,
      editorSurfaces: EditorSurfaces(queriesRoot: nil))
    hostEditor(tab, width: 600)
    tab.faces.view.show(.tab, animated: false)
    tab.faces.view.layoutSubtreeIfNeeded()
    let document = try tab.faces.editor.open(try caseFile("h.swift", "let a = 1\n"), as: .pinned)
    XCTAssertTrue(tab.faces.view.editor.isHiddenOrHasHiddenAncestor, "前提: エディター面は閉じている")
    XCTAssertFalse(document.hasBeenShown, "見えていない面では待たない")

    tab.faces.view.show(.editor, animated: false)
    tab.faces.view.layoutSubtreeIfNeeded()
    XCTAssertTrue(document.hasBeenShown, "面が見えたときに待つ")
  }

  func testADocumentShownInAPaneOutsideAWindowDoesNotWait() throws {
    let tab = LoneTab(
      cwd: TestScratch.caseDir.path,
      editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let document = try tab.faces.editor.open(try caseFile("w.swift", "let a = 1\n"), as: .pinned)
    XCTAssertNil(tab.faces.view.editor.window, "前提: 窓に無い")
    XCTAssertFalse(document.hasBeenShown, "窓に無い面では待たない")
  }
}
