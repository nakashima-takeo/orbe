import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension EditorPaneViewTests {
  func testDoubleClickingTheHandleResetsTheWidth() throws {
    let state = EditorSidebarState(width: 400)
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.group.view.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: state)
    let pane = tab.group.view.editor
    let window = hostEditor(tab, width: 900)
    let handle = pane.sidebarHandle

    handle.mouseDown(with: .mouse(.leftMouseDown, at: panePoint(pane, 400), in: window))
    handle.mouseUp(with: .mouse(.leftMouseUp, at: panePoint(pane, 400), in: window))
    handle.mouseDown(
      with: .mouse(.leftMouseDown, at: panePoint(pane, 400), in: window, clickCount: 2))
    XCTAssertEqual(state.width, 264, "標準の幅に戻る")
    handle.mouseDragged(with: .mouse(.leftMouseDragged, at: panePoint(pane, 450), in: window))
    XCTAssertEqual(state.width, 264, "2 回目の押下は掴まない")
    handle.mouseUp(with: .mouse(.leftMouseUp, at: panePoint(pane, 450), in: window))
    pumpMain(
      until: {
        tab.group.view.layoutSubtreeIfNeeded()
        return pane.bodyRect.minX == 264 + 1
      }, "面も標準の幅で置き直す")
  }

  func testTheHandleHighlightsWhileHoveredOrGrabbed() throws {
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    let window = hostEditor(tab, width: 900)
    let handle = pane.sidebarHandle
    let at = panePoint(pane, 264)

    XCTAssertFalse(handle.isHighlighted)
    handle.mouseEntered(with: .mouse(.mouseMoved, at: at, in: window))
    XCTAssertTrue(handle.isHighlighted, "ポインタが載っている間")
    handle.mouseExited(with: .mouse(.mouseMoved, at: at, in: window))
    XCTAssertFalse(handle.isHighlighted, "ポインタが離れれば消える")

    handle.mouseEntered(with: .mouse(.mouseMoved, at: at, in: window))
    handle.mouseDown(with: .mouse(.leftMouseDown, at: at, in: window))
    handle.mouseExited(with: .mouse(.leftMouseDragged, at: panePoint(pane, 300), in: window))
    XCTAssertTrue(handle.isHighlighted, "掴んでいる間は、ポインタが外へ出ても残る")
    handle.mouseUp(with: .mouse(.leftMouseUp, at: panePoint(pane, 300), in: window))
    XCTAssertFalse(handle.isHighlighted, "離すと消える")

    handle.mouseEntered(with: .mouse(.mouseMoved, at: at, in: window))
    func settled(hidden: Bool, _ message: String) {
      pumpMain(
        until: {
          tab.group.view.layoutSubtreeIfNeeded()
          return handle.isHidden == hidden
        }, message)
    }
    pane.toggleSidebar()
    settled(hidden: true, "前提: 左の列を閉じれば当たりは隠れる")
    pane.toggleSidebar()
    settled(hidden: false, "前提: 開けば当たりが戻る")
    XCTAssertFalse(handle.isHighlighted, "隠れたら強調も消える")
  }

  func testARightClickOnTheHandleDoesNotReachWhatIsBehindIt() throws {
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    let window = hostEditor(tab, width: 900)
    placeOffscreen(window)
    let behind = try countRightClicks(behind: pane.sidebarHandle)

    deliverRightClick(at: panePoint(pane, 264), in: window)
    XCTAssertEqual(behind.count, 0)
    deliverRightClick(at: panePoint(pane, 300), in: window)
    XCTAssertEqual(behind.count, 1, "当たりの外の右クリックは届く")
  }
}
