import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorPaneViewTests {
  func testTheMinimapHidesWhileTheFaceIsAtMost1080Wide() throws {
    let tab = LoneTab(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.faces.view.editor
    let window = hostEditor(tab, width: 1080)
    let document = try tab.faces.editor.open(try caseFile("a.swift", "let a = 1\n"), as: .pinned)
    tab.faces.view.layoutSubtreeIfNeeded()
    let surface = try engine(document)
    XCTAssertFalse(surface.presentation.showsMinimap, "幅 1080 では出さない")
    XCTAssertEqual(surface.surfaceLayout.minimapWidth, 0)

    window.setContentSize(NSSize(width: 1081, height: 400))
    tab.faces.view.layoutSubtreeIfNeeded()
    XCTAssertTrue(surface.presentation.showsMinimap, "1080 を超えれば出す")
    XCTAssertGreaterThan(surface.surfaceLayout.minimapWidth, 0)

    pane.toggleSidebar()
    pumpMain(
      until: {
        tab.faces.view.layoutSubtreeIfNeeded()
        return pane.bodyRect.minX == 0
      }, "前提: 左の列が閉じる")
    XCTAssertTrue(surface.presentation.showsMinimap, "左の列の幅に依らない")

    tab.faces.view.show(.tab, animated: false)
    window.setContentSize(NSSize(width: 900, height: 400))
    tab.faces.view.layoutSubtreeIfNeeded()
    XCTAssertTrue(surface.presentation.showsMinimap, "隠れている間は出し入れしない")
    tab.faces.view.show(.editor, animated: false)
    tab.faces.view.layoutSubtreeIfNeeded()
    XCTAssertFalse(surface.presentation.showsMinimap, "見えたときにその幅に合わせる")
  }
}
