import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SourceControlPaneTests {
  private func changedFilesHost() throws -> Hosted {
    let repo = try TempGitRepo()
    try repo.write("src/new.swift", "new\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "untracked\n")
    let hosted = host(repo)
    pumpMain(
      until: { hosted.scm.changes.staged.count == 1 && hosted.scm.changes.changes.count == 2 },
      "前提: 2 区分が揃う")
    hosted.scm.click(try row(hosted, .staged, "src/new.swift"), in: hosted.scm.layout)
    pumpMain(until: { hosted.pane.diff != nil }, "前提: 本体に個別が出る")
    return hosted
  }

  private func closeSidebar(_ hosted: Hosted) {
    hosted.pane.toggleSidebar()
    pumpMain(until: { hosted.pane.shell.currentItem != nil }, "左の列を閉じるとボタンが出る")
  }

  private func listKey(_ hosted: Hosted, _ chars: String) {
    hosted.pane.itemList.list.list.keyDown(with: .key(chars, []))
  }

  private func click(_ hosted: Hosted, row index: Int) {
    let list = hosted.pane.itemList.list.list
    let point = NSPoint(x: 40, y: (CGFloat(index) + 0.5) * Theme.Layout.editorItemListRow)
    list.mouseDown(with: list.mouseEvent(.leftMouseDown, at: point))
  }

  private func fileRow(_ hosted: Hosted, _ index: Int) -> EditorItemListRow.File? {
    guard case .file(let file) = hosted.pane.itemList.content?.rows.row(at: index) else {
      return nil
    }
    return file
  }

  func testTheButtonShowsTheBodysDiffOnlyWhileTheSidebarIsClosed() throws {
    let hosted = try changedFilesHost()
    XCTAssertNil(hosted.pane.shell.currentItem, "左の列を開いている間は出ない")

    closeSidebar(hosted)
    guard case .diff(let subject)? = hosted.pane.shell.currentItem else {
      return XCTFail("diff のボタン")
    }
    XCTAssertEqual(subject.key, hosted.pane.diff?.id)
    let header = subject.header(scm: hosted.scm)
    XCTAssertEqual(header.name, "new.swift")
    XCTAssertEqual(header.badge, .added)

    hosted.pane.toggleSidebar()
    pumpMain(until: { hosted.pane.shell.currentItem == nil }, "左の列を開くと消える")
  }

  func testTheListShowsBothSectionsAndOpensTheChosenDiff() throws {
    let hosted = try changedFilesHost()
    closeSidebar(hosted)
    hosted.pane.shell.toggleItemList()
    let itemList = hosted.pane.itemList
    XCTAssertTrue(itemList.isOpen)
    XCTAssertTrue(hosted.pane.focusIsInItemList)
    let rows = try XCTUnwrap(itemList.content?.rows)
    XCTAssertEqual(rows.count, 6)
    let language = hosted.pane.localization.language
    XCTAssertEqual(
      rows.row(at: 0), .parent(title: L10n.string(.editorScmAllChanges, language), count: 3))
    XCTAssertEqual(
      rows.row(at: 1), .parent(title: L10n.string(.editorScmStaged, language), count: 1))
    XCTAssertEqual(
      rows.row(at: 3), .parent(title: L10n.string(.editorScmChanges, language), count: 2))
    XCTAssertEqual(fileRow(hosted, 2)?.directory, "src")
    XCTAssertEqual(fileRow(hosted, 2)?.badge, .added)
    XCTAssertEqual([4, 5].compactMap { fileRow(hosted, $0)?.name }, ["a.txt", "b.txt"])
    XCTAssertEqual(
      itemList.selection, hosted.pane.diff.map { AnyHashable($0.id) }, "本体の diff の行を選ぶ")

    listKey(hosted, String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!))
    XCTAssertEqual(
      itemList.selection, AnyHashable(DiffListID.section(.changes)), "親の行に止まる")

    click(hosted, row: 5)
    let chosen = EditorDiff.Key(root: hosted.repo.root, path: "b.txt", kind: .workingTree)
    XCTAssertEqual(hosted.pane.diff?.id, chosen)
    XCTAssertFalse(itemList.isOpen)
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget, "本文へ")
    XCTAssertEqual(hosted.scm.selection, .file(.changes, "b.txt"))
    guard case .diff(let subject)? = hosted.pane.shell.currentItem else {
      return XCTFail("ボタンは残る")
    }
    XCTAssertEqual(subject.key, chosen, "ボタンも選んだファイルを示す")
  }

  func testCommandPOpensTheListAndItFollowsTheStatus() throws {
    let hosted = try changedFilesHost()
    hosted.window.makeFirstResponder(hosted.pane.focusTarget)
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("p")))
    XCTAssertFalse(hosted.pane.itemList.isOpen, "左の列を開いている間は、⌘P は働かない")

    closeSidebar(hosted)
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("p")))
    XCTAssertTrue(hosted.pane.itemList.isOpen)

    try hosted.repo.write("c.txt", "more\n")
    pumpMain(until: { hosted.pane.itemList.rowCount == 7 }, "開いたままの一覧に行が増える")
    XCTAssertTrue(hosted.pane.itemList.isOpen)

    hosted.pane.toggleSidebar()
    pumpMain(until: { !hosted.pane.itemList.isOpen }, "左の列を開くと閉じる")
    XCTAssertNil(hosted.pane.shell.currentItem)
  }

  func testAParentRowShowsItsSectionsList() throws {
    let hosted = try changedFilesHost()
    closeSidebar(hosted)
    hosted.pane.shell.toggleItemList()
    let itemList = hosted.pane.itemList

    click(hosted, row: 3)
    XCTAssertNil(hosted.pane.diff)
    XCTAssertEqual(hosted.pane.shownScmList, .section(.changes))
    XCTAssertFalse(itemList.isOpen)
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget, "本文へ")
    XCTAssertEqual(hosted.scm.selection, .section(.changes))
    XCTAssertEqual(hosted.pane.shell.currentItem, .list(.section(.changes)), "ボタンは一覧を示す")

    hosted.pane.shell.toggleItemList()
    XCTAssertEqual(itemList.selection, AnyHashable(DiffListID.section(.changes)))

    click(hosted, row: 0)
    XCTAssertNil(hosted.pane.diff)
    XCTAssertEqual(hosted.pane.shownScmList, .allChanges)
    XCTAssertFalse(itemList.isOpen)
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget, "本文へ")
    XCTAssertEqual(hosted.scm.selection, .allChanges)
    XCTAssertEqual(hosted.pane.shell.currentItem, .list(.allChanges), "ボタンは「すべての変更」を示す")

    hosted.pane.shell.toggleItemList()
    XCTAssertEqual(itemList.selection, AnyHashable(DiffListID.allChanges))
  }

  func testOpeningADiffWithDifferentReturnListKeepsChangedFilesListOpen() throws {
    let hosted = try changedFilesHost()
    let stagedHeader = try XCTUnwrap(hosted.scm.layout.index[.section(.staged)])
    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    XCTAssertEqual(hosted.pane.shownScmList, .section(.staged), "前提: ステージ済みの一覧")
    closeSidebar(hosted)
    hosted.pane.shell.toggleItemList()
    XCTAssertTrue(hosted.pane.itemList.isOpen, "前提: 変更ファイルの一覧が開いている")

    let other = EditorDiff.Key(root: hosted.repo.root, path: "a.txt", kind: .workingTree)
    try hosted.pane.openDiff(other)
    XCTAssertEqual(hosted.pane.diff?.id, other, "別戻り先の個別 diff が開く")
    XCTAssertNil(hosted.tab.group.editor.heldDiffList(on: .changes), "前の保持一覧は手放す")
    XCTAssertTrue(hosted.pane.itemList.isOpen, "旧一覧の close による不整合再入で閉じない")
    XCTAssertTrue(hosted.pane.focusIsInItemList, "焦点も一覧に残る")
  }

  func testZeroChangesDisablesItemButtonAndBlocksEmptyPopover() throws {
    let repo = try TempGitRepo()
    try repo.write("clean.txt", "base\n")
    XCTAssertTrue(repo.git(["add", "clean.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "base"]).isSuccess)
    let hosted = host(repo)
    pumpMain(until: { hosted.scm.rowsVersion > 0 && !hosted.scm.changesArePending }, "0 件が揃う")

    let stagedHeader = try XCTUnwrap(hosted.scm.layout.index[.section(.staged)])
    hosted.scm.click(stagedHeader, in: hosted.scm.layout)
    XCTAssertNil(hosted.pane.shownScmList, "0 件では空区分一覧を開けない")
    hosted.pane.toggleSidebar()
    XCTAssertNil(hosted.pane.shell.currentItem, "0 件で本体が空なら項目ボタンも出ない")
    hosted.window.makeFirstResponder(hosted.pane.focusTarget)
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("p")))
    XCTAssertFalse(hosted.pane.itemList.isOpen, "⌘P で 0 行ポップオーバーが開かない")

    let clean = EditorDiff.Key(root: repo.root, path: "clean.txt", kind: .workingTree)
    try hosted.tab.group.openDiff(clean)
    XCTAssertEqual(hosted.pane.diff?.id, clean, "open_diff 自体の表示は維持する")
    pumpMain(until: { hosted.pane.shell.currentItem != nil }, "項目ボタンが出る")
    XCTAssertFalse(hosted.pane.shell.canOpenItemList, "0 件ではボタン無効")
    hosted.pane.shell.toggleItemList()
    XCTAssertFalse(hosted.pane.itemList.isOpen, "ボタン押下で 0 行ポップオーバーが開かない")
    hosted.window.makeFirstResponder(hosted.pane.focusTarget)
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("p")))
    XCTAssertFalse(hosted.pane.itemList.isOpen, "⌘P でも 0 行ポップオーバーが開かない")

    try repo.write("new.txt", "hello\n")
    pumpMain(until: { hosted.pane.shell.canOpenItemList }, "変更が増えると開けるようになる")
    hosted.pane.shell.toggleItemList()
    XCTAssertTrue(hosted.pane.itemList.isOpen)
    XCTAssertGreaterThan(hosted.pane.itemList.rowCount, 0)
  }
}
