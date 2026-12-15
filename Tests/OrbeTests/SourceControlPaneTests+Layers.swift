import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 変更とグラフのタブ（エディター面に結んだパネル）——グラフのタブへ替えると、焦点のあった変更の列か絞り込みの欄から本文へ
/// 焦点を移してから隠す。cd で根が変わってパネルが作り直されるときも、上のバーでほかの画面へ移ってパネルが隠れるときも、
/// コミットのポップアップの欄か列に焦点があれば、同じく本文へ焦点を移す。グラフのタブで上のバーから Changes を出し直すと
/// コミットの列へ焦点が移り、タブを戻しただけでは焦点を奪わない。グラフの列の「さらに表示」で 50 件の先のコミットが出る。
extension SourceControlPaneTests {
  /// 変更 a.txt・b.txt の列と、1 コミットのグラフの行の組が出た面。
  private func layersPane() throws -> Hosted {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    let hosted = host(repo)
    let scm = hosted.scm
    pumpMain(
      until: {
        scm.changes.changes.count == 2 && hosted.pane.scmList.list.rowCount == 6
          && !scm.commitTree.commits.isEmpty
      }, "変更の列とグラフの行")
    return hosted
  }

  /// 変更の列か絞り込みの欄に焦点がある状態でグラフのタブへ替えると、列と欄が窓から外れる前に焦点が本文へ移る。選択は残り、
  /// 変更のタブへ戻した後に列を押せば列が焦点を取り直す。
  func testShowingTheGraphMovesTheFocusFromTheListOrTheFilterToTheBody() throws {
    for inList in [true, false] {
      let place = inList ? "列" : "欄"
      let hosted = try layersPane()
      let scm = hosted.scm
      let list = hosted.pane.scmList.list
      let selected = ScmRowID.file(.changes, "a.txt")
      scm.select(selected)
      if inList {
        hosted.window.makeFirstResponder(list)
      } else {
        hosted.window.makeFirstResponder(try scmFilterField(hosted))
        pumpMain(until: { scm.isFilterFocused }, "\(place): 前提: 欄に焦点")
      }
      XCTAssertTrue(scm.isListFocused || scm.isFilterFocused, "\(place): 前提")

      hosted.pane.selectScmTab(.graph)
      pumpMain(until: { list.window == nil }, "\(place): 列が窓から外れる")
      XCTAssertTrue(
        hosted.window.firstResponder === hosted.pane.focusTarget, "\(place): 焦点は本文の行き先へ")
      XCTAssertFalse(scm.isListFocused)
      XCTAssertEqual(scm.selection, selected, "\(place): 選択は残る")

      hosted.pane.selectScmTab(.changes)
      pumpMain(until: { list.window != nil }, "\(place): 列が戻る")
      XCTAssertTrue(
        hosted.window.firstResponder === hosted.pane.focusTarget, "\(place): 戻しても焦点は奪わない")
      let row = list.rect(ofRow: 4)
      list.mouseDown(
        with: .mouse(
          .leftMouseDown, at: list.convert(NSPoint(x: 60, y: row.midY), to: nil),
          in: hosted.window))
      XCTAssertTrue(hosted.window.firstResponder === list, "\(place): 押せば列が焦点を取り直す")
    }
  }

  /// コミットのポップアップの欄か変更の列に焦点がある間に cd で根が変わっても、焦点は面の焦点の行き先へ戻る（作り直される
  /// パネルと一緒に窓へ落ちない）。
  func testChangingTheRootWithTheFocusInThePanelReturnsItToTheBody() throws {
    for inList in [false, true] {
      let place = inList ? "列" : "欄"
      let hosted = try layersPane()
      let old = hosted.scm
      pumpMain(until: { self.messageFieldHasFocus(hosted) }, "\(place): 欄に焦点")
      if inList { hosted.window.makeFirstResponder(hosted.pane.scmList.list) }
      XCTAssertEqual(old.isListFocused, inList, "前提")
      hosted.tab.group.rekey(try TempGitRepo().root)
      pumpMain(until: { hosted.scm !== old }, "\(place): 新しいパネル")
      XCTAssertFalse(hosted.scm.wantsListFocus, "\(place): 新しいパネルは焦点を求めない")
      XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget, place)
    }
  }

  /// コミットのポップアップの欄か変更の列に焦点がある間に上のバーでほかの画面へ移っても、焦点は面の焦点の行き先へ戻る
  /// （隠れるポップアップ・パネルと一緒に窓へ落ちない）。
  func testHidingThePanelWithTheFocusInItReturnsItToTheBody() throws {
    for inList in [false, true] {
      let place = inList ? "列" : "欄"
      let hosted = try layersPane()
      let scm = hosted.scm
      pumpMain(until: { self.messageFieldHasFocus(hosted) }, "\(place): 欄に焦点")
      if inList { hosted.window.makeFirstResponder(hosted.pane.scmList.list) }
      XCTAssertEqual(scm.isListFocused, inList, "前提")
      hosted.pane.switchScreen(.files)
      pumpMain(
        until: { hosted.window.firstResponder === hosted.pane.focusTarget }, "\(place): 本文へ戻る")
    }
  }

  /// グラフのタブのまま上のバーで Changes を出し直すとコミットの列へ焦点が移り、変更のタブへ戻すと本文へ焦点を移す
  /// （変更の列へ焦点を奪わない）。
  func testSwitchingToChangesOnGraphTabFocusesCommitListAndSwitchingBackKeepsBodyFocus() throws {
    let hosted = try layersPane()
    let scm = hosted.scm
    let graph = hosted.pane.scmGraphList.list
    hosted.pane.selectScmTab(.graph)
    pumpMain(until: { graph.window != nil }, "グラフの列が出る")
    hosted.pane.switchScreen(.files)
    hosted.pane.switchScreen(.changes)
    pumpMain(until: { hosted.window.firstResponder === graph }, "グラフの列に焦点が入る")
    XCTAssertTrue(scm.isListFocused)

    hosted.pane.selectScmTab(.changes)
    pumpMain(until: { hosted.pane.scmList.list.window != nil }, "変更の列が戻る")
    XCTAssertFalse(scm.wantsListFocus, "戻しても焦点を求めない")
    XCTAssertFalse(scm.isListFocused, "戻しても焦点を奪わない")
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget)
  }

  /// グラフの列の「さらに表示」を押すと 50 件の先のコミットが出て、変更の列の選択はそのまま保たれる。
  func testPressingShowMoreInTheGraphLoadsOlderCommits() throws {
    let repo = try TempGitRepo()
    for n in 1...ScmPanel.graphPage {
      XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", "c\(n)"]).isSuccess)
    }
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo)
    let scm = hosted.scm
    let graph = hosted.pane.scmGraphList.list
    pumpMain(
      until: { hosted.tab.group.editor.heldDiffList(on: .changes) != nil }, "前提: 既定の一覧が出る")
    let selected = ScmRowID.file(.changes, "a.txt")
    scm.select(selected)
    hosted.pane.selectScmTab(.graph)
    pumpMain(
      until: {
        scm.commitTree.commits.count == ScmPanel.graphPage
          && graph.rowCount == scm.commitTree.layout.items.count
          && graph.window != nil
      }, "続きのあるグラフの列")

    let moreRow = try XCTUnwrap(
      scm.commitTree.layout.items.firstIndex {
        if case .more = $0 { true } else { false }
      })
    let rect = graph.rect(ofRow: moreRow)
    graph.scrollToVisible(rect)
    graph.mouseDown(
      with: .mouse(
        .leftMouseDown, at: graph.convert(NSPoint(x: 60, y: rect.midY), to: nil), in: hosted.window)
    )
    pumpMain(
      until: { scm.commitTree.commits.count == ScmPanel.graphPage + 1 },
      "さらに表示で先のコミットが出る")
    XCTAssertFalse(
      scm.commitTree.layout.items.contains {
        if case .more = $0 { true } else { false }
      }, "続きが無くなれば、さらに表示は消える")
    XCTAssertEqual(scm.selection, selected)
  }
}
