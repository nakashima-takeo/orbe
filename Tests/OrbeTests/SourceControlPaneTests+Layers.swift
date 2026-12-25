import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SourceControlPaneTests {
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

  func testSwitchingTabDropsPendingThrottledNavigationInBothTabs() throws {
    let repo = try TempGitRepo()
    let firstOid = repo.head()
    try commitFile(repo, path: "second.txt", content: "two\n", message: "second commit")
    let secondOid = repo.head()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")

    let hosted = host(repo, showsPanel: false)
    let pane = hosted.pane
    pane.switchScreen(.changes)
    let editor = hosted.tab.group.editor
    let scm = hosted.scm
    pumpMain(
      until: { scm.changes.changes.count == 2 && scm.commitTree.commits.count == 2 },
      "前提: 変更 2 件とコミット 2 件")

    hosted.window.makeFirstResponder(pane.focusTarget)
    XCTAssertFalse(pane.focusIsInSourceControl, "前提: reclaimSidebarFocus 頼みでない")
    XCTAssertNil(pane.heldListFocus, "前提: 焦点の預かり無し")
    var fireChanges: (() -> Void)?
    scm.navigation.delay.schedule = { _, fire in fireChanges = fire }
    let changesSource = pane.scmList.list.source
    scm.select(.file(.changes, "a.txt"))
    changesSource.perform(RowListKey(action: .down, isRepeat: true), in: scm.layout)
    changesSource.keyDidRelease()
    fireChanges?()
    XCTAssertEqual(editor.diff(in: .changes)?.id.path, "b.txt", "対: タブを替えなければ遅延開きが発火する")

    changesSource.perform(RowListKey(action: .up, isRepeat: true), in: scm.layout)
    changesSource.keyDidRelease()
    XCTAssertEqual(scm.selection, .file(.changes, "a.txt"), "前提: a.txt の遅延開きを待っている")
    scm.requestListFocus()
    XCTAssertTrue(scm.wantsChangesListFocus && !pane.focusIsInSourceControl)
    scm.isFilterFocused = true

    pane.selectScmTab(.graph)
    XCTAssertFalse(scm.wantsChangesListFocus, "willChangeTab が変更列の未適用な焦点要求を消す")
    XCTAssertFalse(scm.isFilterFocused, "willChangeTab が絞り込み欄の焦点フラグを消す")
    fireChanges?()
    XCTAssertEqual(scm.tab, .graph)
    XCTAssertEqual(editor.diff(in: .changes)?.id.path, "b.txt", "隠れた変更タブの遅延開きが暴発しない")

    try assertGraphTabSwitchDropsThrottle(hosted, firstOid: firstOid, secondOid: secondOid)
  }

  private func assertGraphTabSwitchDropsThrottle(
    _ hosted: Hosted, firstOid: String, secondOid: String
  ) throws {
    let pane = hosted.pane
    let editor = hosted.tab.group.editor
    let scm = hosted.scm
    pumpMain(
      until: {
        pane.scmGraphList.list.window != nil && editor.commitOid(in: .changesCommit) == secondOid
      }, "前提: グラフタブで先頭コミット表示")
    scm.commitTree.collapse(secondOid)
    hosted.window.makeFirstResponder(pane.focusTarget)
    XCTAssertFalse(pane.focusIsInSourceControl, "前提: reclaimSidebarFocus 頼みでない")
    var fireCommit: (() -> Void)?
    scm.commitTree.navigation.delay.schedule = { _, fire in fireCommit = fire }
    let commitSource = pane.scmGraphList.list.source
    scm.commitTree.select(.commit(oid: secondOid))
    commitSource.perform(RowListKey(action: .down, isRepeat: true), in: scm.commitTree.layout)
    commitSource.keyDidRelease()
    fireCommit?()
    XCTAssertEqual(editor.commitOid(in: .changesCommit), firstOid, "対: タブを替えなければ遅延開きが発火する")

    scm.commitTree.select(.commit(oid: firstOid))
    commitSource.perform(RowListKey(action: .up, isRepeat: true), in: scm.commitTree.layout)
    commitSource.keyDidRelease()
    XCTAssertEqual(scm.commitTree.selection, .commit(oid: secondOid), "前提: 先頭コミットの遅延開きを待っている")
    scm.requestListFocus()
    XCTAssertTrue(scm.commitTree.wantsFocus && !pane.focusIsInSourceControl)

    pane.selectScmTab(.changes)
    XCTAssertFalse(scm.commitTree.wantsFocus, "willChangeTab がグラフ列の未適用な焦点要求を消す")
    fireCommit?()
    XCTAssertEqual(scm.tab, .changes)
    XCTAssertEqual(editor.commitOid(in: .changesCommit), firstOid, "隠れたグラフタブの遅延開きが暴発しない")
  }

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

  func testCommandUpInGraphListOpensCommitPopupAndEscapeReturnsToTheList() throws {
    let hosted = try layersPane()
    let pane = hosted.pane
    let upArrow = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    pane.commitPopup.close(.toggle)
    XCTAssertFalse(pane.commitPopup.isOpen, "前提: ポップアップを閉じてから始める")
    let filter = try scmFilterField(hosted)
    hosted.window.makeFirstResponder(filter)
    pumpMain(until: { hosted.scm.isFilterFocused }, "前提: 絞り込みの欄に焦点")
    XCTAssertFalse(pane.performKeyEquivalent(with: .key(upArrow)), "絞り込みの欄の ⌘↑ は扱わない")
    XCTAssertFalse(pane.commitPopup.isOpen)

    pane.selectScmTab(.graph)
    let graph = pane.scmGraphList.list
    pumpMain(
      until: { graph.window != nil && !hosted.scm.commitTree.commits.isEmpty },
      "前提: グラフの列が出る")
    hosted.window.makeFirstResponder(graph)
    pumpMain(until: { hosted.scm.commitTree.isFocused }, "前提: グラフの列に焦点")
    XCTAssertFalse(pane.commitPopup.isOpen, "前提: ポップアップは閉じている")

    XCTAssertTrue(pane.performKeyEquivalent(with: .key(upArrow)))
    XCTAssertTrue(pane.commitPopup.isOpen, "グラフの列の ⌘↑ でポップアップが開く")
    pumpMain(until: { self.messageFieldHasFocus(hosted) }, "メッセージ欄にフォーカス")

    deliverKeyDown(.key("\u{1b}", []), to: hosted.window)
    nextTurn()
    XCTAssertFalse(pane.commitPopup.isOpen, "esc で閉じる")
    pumpMain(until: { hosted.window.firstResponder === graph }, "焦点はグラフの列へ戻る")
    XCTAssertTrue(hosted.scm.commitTree.isFocused)
  }

  private func holdGraphArrow(
    _ hosted: Hosted, released: Bool, targetOid: String, up: Bool
  ) -> () -> Void {
    let graph = hosted.pane.scmGraphList.list
    let tree = hosted.scm.commitTree
    hosted.window.makeFirstResponder(graph)
    pumpMain(
      until: { tree.isFocused && graph.rowCount == tree.layout.items.count },
      "前提: グラフの列に焦点があり、列の行が今の組に揃う")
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
