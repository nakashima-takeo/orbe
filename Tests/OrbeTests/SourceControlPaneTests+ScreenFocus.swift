import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SourceControlPaneTests {
  private func paneBeforeTheFirstChanges() throws -> Hosted {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    let hosted = host(repo, showsPanel: false)
    hosted.window.makeFirstResponder(hosted.pane.focusTarget)
    pumpMain(until: { hosted.scm.count == 2 }, "前提: 件数が出る")
    return hosted
  }

  private func diffIsShown(_ hosted: Hosted) -> Bool {
    hosted.pane.diffList?.keyDiff?.content == .ready && hosted.pane.focusTarget !== hosted.pane
  }

  func testTheFirstSwitchToChangesHandsTheFocusToTheListOnceItsRowsArrive() throws {
    let hosted = try paneBeforeTheFirstChanges()
    let pane = hosted.pane
    XCTAssertTrue(hosted.scm.layout.items.isEmpty, "前提: 行はまだ無い")

    pane.switchScreen(.changes)
    pumpMain(
      until: { self.diffIsShown(hosted) && hosted.window.firstResponder === pane.scmList.list },
      "行が出たら列に焦点が入り、diff が開いても列に残る")

    pane.switchScreen(.files)
    pane.toggleSidebar()
    pane.switchScreen(.changes)
    XCTAssertTrue(hosted.window.firstResponder === pane.focusTarget, "閉じていれば本体の行き先")
    XCTAssertFalse(hosted.scm.wantsListFocus, "列へ焦点を求めない")
  }

  func testPressingTheBodyOrClosingTheSidebarWhileWaitingKeepsTheListFromTakingTheFocus() throws {
    for (how, interrupt) in [
      (
        "本体を押す",
        { (pane: EditorPaneView, window: NSWindow) in
          pane.mouseDown(
            with: .mouse(
              .leftMouseDown, at: pane.convert(NSPoint(x: 600, y: 200), to: nil), in: window))
        }
      ),
      ("左の列を閉じる", { (pane: EditorPaneView, _: NSWindow) in pane.toggleSidebar() }),
    ] {
      let hosted = try paneBeforeTheFirstChanges()
      let pane = hosted.pane
      pane.switchScreen(.changes)
      interrupt(pane, hosted.window)

      pumpMain(
        until: { self.diffIsShown(hosted) && hosted.window.firstResponder === pane.focusTarget },
        "\(how): 焦点は diff の本文へ")
      XCTAssertFalse(hosted.scm.wantsListFocus, "\(how): 列へ焦点を求めない")
    }
  }

  func testSwitchingToChangesAfterTheChangesWentAwayOpensNoDiff() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo, showsPanel: false)
    let pane = hosted.pane
    pane.switchScreen(.changes)
    pumpMain(until: { hosted.window.firstResponder === pane.scmList.list }, "前提: 変更の列にフォーカス")
    pane.switchScreen(.files)

    XCTAssertTrue(repo.git(["checkout", "--", "a.txt"]).isSuccess)
    pumpMain(until: { hosted.scm.count == 0 }, "件数が 0 になる")
    XCTAssertFalse(hosted.scm.layout.items.isEmpty, "前提: 列には前の行が残っている")

    pane.switchScreen(.changes)
    pumpMain(
      until: {
        hosted.scm.layout.items.count == 5 && hosted.window.firstResponder === pane.scmList.list
          && pane.heldListFocus == nil
      }, "区分の見出しと注記の行に作り直し、焦点は列へ")
    XCTAssertNil(hosted.tab.group.editor.diffList(on: .changes), "個別の diff も diff の一覧も出さない")
  }
}
