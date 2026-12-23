import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 左の列の境の当たり——ダブルクリックで標準の幅に戻り、ポインタが載っている間とドラッグ中は境を強調する。
///
/// 壊れると何が起きるか。境のダブルクリックで標準の幅に戻らない。ダブルクリックの 2 回目の押下で掴み、戻した幅がすぐ動く。
/// ポインタが離れても、ドラッグを終えても境の強調が残る。境を右クリックすると、本文のメニューが出る。
extension EditorPaneViewTests {
  /// 境のダブルクリックで標準の幅 264 に戻り、2 回目の押下では掴みを始めない（続くドラッグで幅が動かない）。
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

  /// 左の列の境の当たりは、ポインタが載っている間と掴んでから離すまでの間だけ境を強調する（掴んだまま
  /// ポインタが外へ出ても強調は残り、離すと消える）。当たりが隠れれば強調も消える。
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

  /// 境の当たりの右クリックは、下に重なる左の列と本体へ届かない。
  func testARightClickOnTheHandleDoesNotReachWhatIsBehindIt() throws {
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    let window = hostEditor(tab, width: 900)
    placeOffscreen(window)
    let behind = try countRightClicks(behind: pane.sidebarHandle)

    try deliverRightClick(at: panePoint(pane, 264), in: window)
    XCTAssertEqual(behind.count, 0)
    try deliverRightClick(at: panePoint(pane, 300), in: window)
    XCTAssertEqual(behind.count, 1, "当たりの外の右クリックは届く")
  }
}
