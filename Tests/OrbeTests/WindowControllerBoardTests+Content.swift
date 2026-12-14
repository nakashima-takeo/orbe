import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ボードと content の照合——タブを閉じる・裏のタブの cd・別の workspace で起こす・休眠のタブを起こす・新しいタブのどの経路が
/// 照合を呼んでも、ボードは外れず、見え方は選択どおり。
extension WindowControllerBoardTests {
  // MARK: - 閉じる

  /// Home の最後のタブを閉じる（⌘W）とボードが出て、空表示にならず、閉じたタブの画面も残らない。
  func testClosingTheLastHomeTabShowsTheBoard() throws {
    let wc = try homeOnBoard(tabs: 1)
    let tab = wc.current.tabs[0]
    wc.select(.tab(tab))

    wc.handleWindowCommand(.closeTab)
    XCTAssertTrue(waitUntil { wc.current.tabs.isEmpty }, "前提: ⌘W でタブが閉じる")

    XCTAssertEqual(wc.current.selection, .board)
    XCTAssertEqual(visibleContent(wc), [wc.boardView])
    XCTAssertFalse(wc.model.contentIsEmpty, "空表示にならない")
    XCTAssertFalse(contentHolds(wc, terminalOf: tab), "閉じたタブの画面は残らない")
  }

  /// ボードを選んでいる間に Home の他のタブが閉じても、ボードは出たままで、閉じたタブの画面は残らない。
  func testATabClosingBehindTheBoardLeavesNoTrace() throws {
    let wc = try homeOnBoard(tabs: 2)
    let closing = wc.current.tabs[1]

    guard case .success = wc.controlCloseTab(tabId: closing.id) else {
      return XCTFail("close_tab は success")
    }

    XCTAssertEqual(wc.current.selection, .board)
    XCTAssertEqual(visibleContent(wc), [wc.boardView])
    XCTAssertFalse(contentHolds(wc, terminalOf: closing), "閉じたタブの画面は残らない")
  }

  // MARK: - 照合を呼ぶ他の経路

  /// ボードを選んでいる間に裏のタブが cd で別の連へ移っても、ボードは出たままで、焦点もボードに残る。
  ///
  /// 裏のタブの cd で焦点が動く場合は無いので、この確かめには対のテストを置けない。cd でタブが別の連へ移る処理も、焦点に
  /// 触る処理も同期なので、`flush` の直後に確かめる。この時点で足りることは、本番で cd の後に端末へ焦点を移すように変えると、
  /// このテストが落ちることで確かめた。本番が cd の結果を届ける経路を変えたときは、確かめ直す。
  @MainActor func testACdBehindTheBoardKeepsTheBoardShownAndFocused() throws {
    let wc = try homeOnBoard(tabs: 2)
    awaitRequestField(wc)
    let moved = wc.current.tabs[1]

    moved.surface!.currentPwd = "/tmp"  // OSC 7

    XCTAssertFalse(moved.group === wc.current.tabs[0].group, "前提: 別の連へ移る")
    XCTAssertEqual(wc.current.selection, .board)
    XCTAssertEqual(visibleContent(wc), [wc.boardView])
    flush(wc.window)
    XCTAssertTrue(wc.window.firstResponder is NSTextView, "焦点はボードのまま")
  }

  /// ボードを選んでいる間に別の workspace でタブを起こしても、ボードは出たまま。
  func testATabWokenInAnotherWorkspaceLeavesTheBoardShown() throws {
    let wc = try homeOnBoard(tabs: 1)
    let other = try XCTUnwrap(wc.workspaces.indices.first { $0 != wc.activeWorkspace })

    let opened = try XCTUnwrap(wc.openTab(workspaceIndex: other, cwd: "/tmp"))

    XCTAssertEqual(wc.current.selection, .board)
    XCTAssertEqual(visibleContent(wc), [wc.boardView])
    let tab = try XCTUnwrap(wc.workspaces[other].tabs.first { $0.id == opened.tabId })
    XCTAssertNotNil(tab.surface!.surfacePtr, "そのタブは裏で起きる")
  }

  /// ボードを選んだまま再起動すると、Home の休眠のタブが裏で順に起き終わっても、ボードが出たまま。
  func testDormantTabsWakingAfterARestartOnTheBoardLeaveTheBoardShown() throws {
    let home = WorkspaceState(
      name: "Home", rootPath: HomeFolder.url.path, activeTab: 0,
      boardSelected: true,
      tabs: [
        TabState(cwd: "/tmp", agent: nil, explicitTitle: nil),
        TabState(cwd: "/", agent: nil, explicitTitle: nil),
      ])
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0, workspaces: [home],
        homeWorkspaceId: home.id))

    let wc = WindowController()
    XCTAssertTrue(waitUntil { wc.current.tabs.allSatisfy(\.activated) }, "前提: 休眠のタブが起きる")

    XCTAssertEqual(wc.current.selection, .board)
    XCTAssertEqual(visibleContent(wc), [wc.boardView])
  }

  // MARK: - 新しいタブ

  /// ボードで ⌘T を押すと（焦点が依頼の欄にあっても）、新しいタブが選ばれて見える。そのタブは、ボードを選ぶ前に選んでいた
  /// タブの cwd でなく Home の root で起きる。
  @MainActor func testNewTabFromTheBoardOpensAtHomeRootAndIsShown() throws {
    let wc = WindowController()
    let home = try XCTUnwrap(wc.store.homeIndex)
    wc.switchWorkspace(to: home)
    _ = wc.openTab(workspaceIndex: home, cwd: "/tmp")
    wc.statusModel.onSelectBoard()
    awaitRequestField(wc)

    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("t")))

    let opened = try XCTUnwrap(wc.activeTab, "新しいタブが選ばれる")
    XCTAssertEqual(opened.cwd, wc.current.rootPath, "Home の root で起きる")
    assertShows(wc, opened)
  }

  /// ボードで ⌘E を押すと（焦点が依頼の欄にあっても）、Home に root の連が無ければ、ほかの連のタブを選ばずに Home の root で
  /// 新しいタブが開き、選ばれてエディターで表示される。
  @MainActor func testCommandEFromTheBoardOpensANewTabAtHomeRootWithoutARootGroup() throws {
    let wc = WindowController()
    let home = try XCTUnwrap(wc.store.homeIndex)
    wc.switchWorkspace(to: home)
    _ = wc.openTab(workspaceIndex: home, cwd: "/tmp")
    let other = try XCTUnwrap(wc.activeTab)
    wc.statusModel.onSelectBoard()
    awaitRequestField(wc)

    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("e")))

    let opened = try XCTUnwrap(wc.activeTab, "新しいタブが選ばれる")
    XCTAssertFalse(opened === other, "ほかの連のタブではなく、新しいタブを開く")
    XCTAssertEqual(opened.cwd, wc.current.rootPath, "Home の root で開く")
    XCTAssertTrue(opened.group.view.isEditorOpen, "エディターで表示される")
    XCTAssertTrue(
      wc.window.firstResponder === opened.group.view.editor.focusTarget, "フォーカスはエディターへ移る")
  }

  /// ボードで ⌘E を押すと（焦点が依頼の欄にあっても）、Home の root の連にタブがあれば、タブを増やさずにその連の左端の
  /// タブが選ばれ、エディターで表示される。root の連でないタブも、ボードを選ぶ前に選んでいたタブも選ばない。
  @MainActor func testCommandEFromTheBoardShowsTheLeadingTabOfTheHomeRootGroupInTheEditor() throws {
    let wc = WindowController()
    let home = try XCTUnwrap(wc.store.homeIndex)
    wc.switchWorkspace(to: home)
    let root = wc.current.rootPath
    _ = wc.openTab(workspaceIndex: home, cwd: "/tmp")
    _ = wc.openTab(workspaceIndex: home, cwd: root)
    let lead = try XCTUnwrap(wc.activeTab)
    _ = wc.openTab(workspaceIndex: home, cwd: root)
    let lastSelected = try XCTUnwrap(wc.activeTab)
    XCTAssertTrue(lead.group === lastSelected.group, "前提: root の連にタブが 2 枚ある")
    let count = wc.current.tabs.count
    wc.statusModel.onSelectBoard()
    awaitRequestField(wc)

    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("e")))

    XCTAssertEqual(wc.current.tabs.count, count, "タブは増えない")
    XCTAssertTrue(wc.activeTab === lead, "root の連の左端のタブが選ばれる")
    XCTAssertTrue(lead.group.view.isEditorOpen, "エディターで表示される")
    assertShows(wc, lead)
    XCTAssertTrue(
      wc.window.firstResponder === lead.group.view.editor.focusTarget, "フォーカスはエディターへ移る")
  }

  /// 裏で起こすタブ（`select: false` の spawn——`start_task` と同じ経路）は、ボードを押しのけずに起きる。
  ///
  /// 選ばずに起こしたタブがボードを押しのける場合は無いので、この確かめには対のテストを置けない。押しのけが起きるなら、
  /// タブが起きるまでの処理の中で起きるので、タブが起きた後に確かめる。この時点で足りることは、本番の、選ばずにタブを起こす
  /// 処理を、起こした後にそのタブを選ぶように変えると、このテストが落ちることで確かめた。本番がタブを起こす経路を変えたときは、
  /// 確かめ直す。
  func testUnselectedSpawnWakesBehindTheBoard() throws {
    let wc = try homeOnBoard(tabs: 0)
    let homeId = wc.current.id

    let tabId = try wc.controlSpawn(workspaceId: homeId, cwd: nil, command: nil, selects: false)
      .get()

    let opened = try XCTUnwrap(wc.controlResolveTab(tabId))
    XCTAssertTrue(waitUntil { opened.surface!.surfacePtr != nil }, "そのタブは起きる")
    XCTAssertEqual(wc.current.selection, .board, "ボードのまま")
    XCTAssertEqual(visibleContent(wc), [wc.boardView])
  }
}
