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

  /// グラフタブで ↓ を押し続けている間（または離して窓が閉じる前）に変更タブへ切り替えると、
  /// `willChangeTab()` が待っていたコミット開きを捨て、隠れたグラフタブで遅延開きが暴発しない。
  /// 逆（変更タブで ↓ を押し続けている間にグラフタブへ切替）でも変更タブの遅延開きは暴発しない。
  func testSwitchingTabDropsPendingThrottledNavigationInBothTabs() throws {
    let repo = try TempGitRepo()
    let firstOid = repo.head()
    try commitFile(repo, path: "second.txt", content: "two\n", message: "second commit")
    let secondOid = repo.head()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")

    let hosted = host(repo, showsPanel: false)
    hosted.pane.switchScreen(.changes)
    let editor = hosted.tab.group.editor
    let scm = hosted.scm
    pumpMain(
      until: { scm.changes.changes.count == 2 && scm.commitTree.commits.count == 2 },
      "前提: 変更 2 件とコミット 2 件")

    // 対照の陽性確認: タブを替えずに ↓ リピートを離して窓を閉じると 2 件目のコミットが開く。
    hosted.pane.selectScmTab(.graph)
    pumpMain(
      until: {
        hosted.pane.scmGraphList.list.window != nil
          && editor.commitOid(in: .changesCommit) == secondOid
      }, "前提: グラフタブで先頭コミット表示")
    scm.commitTree.collapse(secondOid)
    let firePositive = holdGraphArrow(hosted, released: true, targetOid: firstOid, up: false)
    firePositive()
    XCTAssertEqual(editor.commitOid(in: .changesCommit), firstOid, "陽性対照: 離して窓が閉じると開く")

    // グラフタブで ↑ 待機中かつ焦点要求が残った状態で変更タブへ切り替えると、
    // willChangeTab() が間引きと焦点要求を捨て、古い窓が閉じても .changesCommit が変わらない。
    let fireGraph = holdGraphArrow(hosted, released: true, targetOid: secondOid, up: true)
    scm.requestListFocus()
    XCTAssertTrue(scm.commitTree.wantsFocus, "前提: グラフ列の焦点要求が立っている")
    hosted.pane.selectScmTab(.changes)
    XCTAssertFalse(scm.commitTree.wantsFocus, "タブ切替でグラフ列の未適用な焦点要求を消す")
    pumpMain(until: { hosted.pane.scmList.list.window != nil }, "変更タブへ切り替わる")
    fireGraph()
    XCTAssertEqual(scm.tab, .changes)
    XCTAssertEqual(editor.commitOid(in: .changesCommit), firstOid, "隠れたグラフタブの遅延開きは発火しない")

    // 変更タブで ↓ 待機中かつ焦点要求が残った状態でグラフタブへ切り替えると、
    // willChangeTab() が間引きと焦点要求を捨て、古い窓が閉じても .changes スロットが開かない。
    let changesList = hosted.pane.scmList.list
    hosted.window.makeFirstResponder(changesList)
    var changesWindow: (() -> Void)?
    scm.navigation.delay.schedule = { _, fire in changesWindow = fire }
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
    scm.select(.file(.changes, "a.txt"))
    changesList.keyDown(with: .key(down, [], isRepeat: true))
    XCTAssertEqual(scm.selection, .file(.changes, "b.txt"), "前提: b.txt の遅延開きを待っている")
    changesList.keyUp(with: .keyRelease(down))
    scm.requestListFocus()
    XCTAssertTrue(scm.wantsListFocus, "前提: 変更列の焦点要求が立っている")

    hosted.pane.selectScmTab(.graph)
    XCTAssertFalse(scm.wantsChangesListFocus, "タブ切替で変更列の未適用な焦点要求を消す")
    pumpMain(until: { hosted.pane.scmGraphList.list.window != nil }, "グラフタブへ切り替わる")
    changesWindow?()
    XCTAssertEqual(scm.tab, .graph)
    XCTAssertNil(editor.diff(in: .changes), "隠れた変更タブの遅延開きは発火しない")
  }

  /// グラフのコミット列で ↓ を押し続けている間（および離した直後）に列の外（左列の境のハンドル）を押すと、
  /// 列に焦点が残る押下であっても `pressWillArrive` が待っていたコミット開きを捨て、窓が閉じても元のコミットから入れ替わらない。
  func testPressingOutsideGraphListDropsPendingCommitOpen() throws {
    for released in [false, true] {
      let repo = try TempGitRepo()
      let firstOid = repo.head()
      try commitFile(repo, path: "second.txt", content: "two\n", message: "second commit")
      let secondOid = repo.head()

      let hosted = host(repo, showsPanel: false)
      hosted.pane.switchScreen(.changes)
      let editor = hosted.tab.group.editor
      hosted.pane.selectScmTab(.graph)
      pumpMain(
        until: {
          hosted.pane.scmGraphList.list.window != nil
            && editor.commitOid(in: .changesCommit) == secondOid
            && hosted.scm.commitTree.commits.count == 2
        }, "前提: グラフタブで先頭コミット表示")
      hosted.scm.commitTree.collapse(secondOid)

      let closeWindow = holdGraphArrow(hosted, released: released, targetOid: firstOid, up: false)
      placeOffscreen(hosted.window)
      let handle = hosted.pane.sidebarHandle
      XCTAssertFalse(handle.isHidden, "前提: 左列の境のハンドルが見えている")
      try click(handle, at: NSPoint(x: handle.bounds.midX, y: handle.bounds.midY))
      XCTAssertTrue(
        hosted.scm.commitTree.isFocused,
        "前提: 押下後も焦点はコミット列に残る（focusDidChange ではなく pressWillArrive で間引きを捨てる）")

      closeWindow()
      hosted.scm.commitTree.navigation.keyDidRelease()
      closeWindow()
      XCTAssertEqual(
        editor.commitOid(in: .changesCommit), secondOid,
        released ? "離した直後の列外押下で遅延開きを捨てる" : "押しっぱなしの列外押下で遅延開きを捨てる")
    }
  }

  /// グラフタブのコミット列に焦点があるときの ⌘↑ はコミットのポップアップを開かない（仕様上 ⌘↑ は変更の列限定）。
  func testCommandUpInGraphListDoesNotOpenCommitPopup() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo, showsPanel: false)
    let pane = hosted.pane
    pane.switchScreen(.changes)
    pane.selectScmTab(.graph)
    let graph = pane.scmGraphList.list
    pumpMain(
      until: { graph.window != nil && !hosted.scm.commitTree.commits.isEmpty },
      "前提: グラフの列が出る")
    hosted.window.makeFirstResponder(graph)
    pumpMain(until: { hosted.scm.commitTree.isFocused }, "前提: グラフの列に焦点")
    XCTAssertFalse(pane.commitPopup.isOpen, "前提: ポップアップは閉じている")

    let upArrow = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    XCTExpectFailure(
      "仕様では ⌘↑ は変更の列限定だが、handleSourceControlKey がタブを確認せず ScmPanel.isListFocused を見ているためグラフ列でも開く"
    ) {
      XCTAssertFalse(pane.performKeyEquivalent(with: .key(upArrow)))
      XCTAssertFalse(pane.commitPopup.isOpen)
    }
  }

  private func holdGraphArrow(
    _ hosted: Hosted, released: Bool, targetOid: String, up: Bool
  ) -> () -> Void {
    let graph = hosted.pane.scmGraphList.list
    hosted.window.makeFirstResponder(graph)
    pumpMain(until: { hosted.scm.commitTree.isFocused }, "前提: グラフの列に焦点")
    var window: (() -> Void)?
    hosted.scm.commitTree.navigation.delay.schedule = { _, fire in window = fire }
    let key = String(
      UnicodeScalar((up ? NSEvent.SpecialKey.upArrow : NSEvent.SpecialKey.downArrow).rawValue)!)
    graph.keyDown(with: .key(key, [], isRepeat: true))
    XCTAssertEqual(hosted.scm.commitTree.selection, .commit(oid: targetOid))
    if released { graph.keyUp(with: .keyRelease(key)) }
    hosted.pane.layoutSubtreeIfNeeded()
    return { window?() }
  }
}
