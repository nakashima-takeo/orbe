import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// Files の文書のミニマップは、エディター面の幅が 1080 以下の間は出ず、広げれば戻る。条件は面の幅で、左の列の幅に依らない。
/// 面が隠れている間はミニマップを出し入れせず、見えたときにその幅に合わせる。
///
/// 壊れると何が起きるか: 狭い窓で本文の幅をミニマップが食う。広げてもミニマップが戻らない。左の列を閉じるとミニマップが
/// 出たり消えたりする。
extension EditorPaneViewTests {
  func testTheMinimapHidesWhileTheFaceIsAtMost1080Wide() throws {
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    let window = hostEditor(tab, width: 1080)
    let document = try tab.group.editor.open(try caseFile("a.swift", "let a = 1\n"), as: .pinned)
    tab.group.view.layoutSubtreeIfNeeded()
    let surface = try engine(document)
    XCTAssertFalse(surface.presentation.showsMinimap, "幅 1080 では出さない")
    XCTAssertEqual(surface.surfaceLayout.minimapWidth, 0)

    window.setContentSize(NSSize(width: 1081, height: 400))
    tab.group.view.layoutSubtreeIfNeeded()
    XCTAssertTrue(surface.presentation.showsMinimap, "1080 を超えれば出す")
    XCTAssertGreaterThan(surface.surfaceLayout.minimapWidth, 0)

    pane.toggleSidebar()
    pumpMain(
      until: {
        tab.group.view.layoutSubtreeIfNeeded()
        return pane.bodyRect.minX == 0
      }, "前提: 左の列が閉じる")
    XCTAssertTrue(surface.presentation.showsMinimap, "左の列の幅に依らない")

    tab.group.view.show(.terminal, animated: false)
    window.setContentSize(NSSize(width: 900, height: 400))
    tab.group.view.layoutSubtreeIfNeeded()
    XCTAssertTrue(surface.presentation.showsMinimap, "隠れている間は出し入れしない")
    tab.group.view.show(.editor, animated: false)
    tab.group.view.layoutSubtreeIfNeeded()
    XCTAssertFalse(surface.presentation.showsMinimap, "見えたときにその幅に合わせる")
  }
}
