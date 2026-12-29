import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestPaneTests {
  func testTheChangedFilesListOpensThePullRequestDiffAndShowsTheViewedFiles() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    openDiff("src/a.swift", hosted)
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    state.setViewed(true, paths: ["b.swift"])
    hosted.pane.toggleSidebar()
    pumpMain(until: { hosted.pane.shell.currentItem != nil }, "左の列を閉じるとボタンが出る")

    hosted.pane.shell.toggleItemList()
    let itemList = hosted.pane.itemList
    let rows = try XCTUnwrap(itemList.content?.rows)
    let language = hosted.pane.localization.language
    XCTAssertEqual(
      rows.row(at: 0),
      .parent(
        title: L10n.string(.editorPrOverviewAllChanges, language), count: nil, icon: .overview))
    XCTAssertEqual(
      rows.row(at: 1),
      .heading(title: L10n.string(.editorPrFiles, language), count: 2, key: nil))
    func file(_ index: Int) -> EditorItemListRow.File? {
      guard case .file(let file) = itemList.content?.rows.row(at: index) else { return nil }
      return file
    }
    XCTAssertTrue(hosted.pane.pullRequest.asTree, "前提: ツリー表示")
    XCTAssertEqual(
      [2, 3].compactMap { file($0)?.directory }, ["src", ""], "ツリーの順（フォルダが先）")
    XCTAssertEqual(file(3)?.isDimmed, true, "確認済みは弱い色")
    XCTAssertEqual(file(2)?.isDimmed, false)
    XCTAssertEqual(itemList.selection, hosted.pane.diff.map { AnyHashable($0.id) })

    nextTurn()
    state.setViewed(false, paths: ["b.swift"])
    pumpMain(until: { file(3)?.isDimmed == false }, "開いたままの一覧も替わる")

    hosted.pane.sidebar.setPullRequestFilesAsTree(false)
    pumpMain(
      until: { [2, 3].compactMap { file($0)?.name } == ["b.swift", "a.swift"] },
      "リスト表示にすると、開いたままの一覧もパスの順に並び替わる")
    XCTAssertEqual(
      itemList.selection, hosted.pane.diff.map { AnyHashable($0.id) }, "選択は同じファイルに残る")

    itemList.list.list.mouseDown(
      with: itemList.list.list.mouseEvent(
        .leftMouseDown, at: NSPoint(x: 40, y: 2.5 * Theme.Layout.editorItemListRow)))
    XCTAssertEqual(hosted.pane.diff?.id.path, "b.swift")
    XCTAssertFalse(itemList.isOpen)
    XCTAssertTrue(hosted.window.firstResponder === hosted.pane.focusTarget, "本文へ")
    XCTAssertEqual(hosted.pane.pullRequest.selection, .file("b.swift"), "左の列の一覧でも選ばれる")
  }

  func testTheOverviewRowOfTheChangedFilesListBringsBackTheOverview() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    let overview = DiffListID.pullRequestOverview(state)
    hosted.pane.toggleSidebar()
    pumpMain(
      until: { hosted.pane.shell.currentItem == .list(overview) },
      "左の列を閉じると概要の一覧のボタンが出る")

    hosted.pane.shell.toggleItemList()
    let itemList = hosted.pane.itemList
    XCTAssertEqual(itemList.selection, AnyHashable(overview), "本体が概要の一覧なら親の行")
    itemList.close(.toggle)
    choose("b.swift", hosted)
    pumpMain(until: { hosted.pane.shell.currentItem != .list(overview) }, "個別のボタンに替わる")

    hosted.pane.shell.toggleItemList()
    XCTAssertEqual(itemList.selection, AnyHashable(try XCTUnwrap(hosted.pane.diff).id))
    itemList.list.list.mouseDown(
      with: itemList.list.list.mouseEvent(
        .leftMouseDown, at: NSPoint(x: 40, y: 0.5 * Theme.Layout.editorItemListRow)))
    XCTAssertEqual(hosted.pane.shownDiffList, overview, "本体は概要の一覧")
    XCTAssertFalse(itemList.isOpen)
    XCTAssertEqual(hosted.pane.pullRequest.selection, .overview, "左の列でも「概要」の行")
    XCTAssertEqual(hosted.pane.shell.currentItem, .list(overview))
  }

  func testChoosingAFileInAClosedFolderOpensTheFolderAndSelectsTheRow() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    openDiff("src/a.swift", hosted)
    let panel = hosted.pane.pullRequest
    XCTAssertTrue(panel.asTree, "前提: ツリー表示")
    hosted.pane.toggleSidebar()
    pumpMain(until: { hosted.pane.shell.currentItem != nil }, "左の列を閉じるとボタンが出る")
    choose("b.swift", hosted)
    XCTAssertEqual(panel.selection, .file("b.swift"))
    panel.toggleFolder(at: try XCTUnwrap(panel.layout.index[.folder("src")]), in: panel.layout)
    XCTAssertNil(panel.layout.index[.file("src/a.swift")], "前提: フォルダ src を閉じる")

    choose("a.swift", hosted)
    XCTAssertEqual(hosted.pane.diff?.id.path, "src/a.swift")
    XCTAssertFalse(panel.closedFolders.contains("src"), "閉じたフォルダを開く")
    XCTAssertEqual(panel.selection, .file("src/a.swift"), "左の列でもそのファイルの行を選ぶ")
  }

  func testTheChangedFilesListKeepsThePullRequestRowsWhileThePullRequestIsRead() throws {
    let root = try registeredRoot()
    let hosted = host(root)
    shownWithRows(hosted)
    openDiff("src/a.swift", hosted)
    hosted.pane.toggleSidebar()
    pumpMain(until: { hosted.pane.shell.currentItem != nil }, "左の列を閉じるとボタンが出る")
    hosted.pane.shell.toggleItemList()
    let itemList = hosted.pane.itemList
    let overview = EditorItemListRow.parent(
      title: L10n.string(.editorPrOverviewAllChanges, hosted.pane.localization.language),
      count: nil, icon: .overview)
    let firstRow = { itemList.content.flatMap { $0.rows.count > 0 ? $0.rows.row(at: 0) : nil } }
    XCTAssertEqual(firstRow(), overview, "前提: PR の行")

    gitHub.holdsLookups = true
    try GitFixtureTemplate.git(["switch", "-q", "-c", "other"], in: root)
    let files = RootFiles.shared(for: root)
    pumpMain(until: { files.status?.branch?.name == "other" }, "前提: 切り替えを知る")
    XCTAssertEqual(hosted.pane.pullRequest.pullRequest.answer, .reading, "前提: 今の PR を読み直している")
    XCTAssertTrue(itemList.isOpen)
    XCTAssertEqual(firstRow(), overview, "読み直しの間も PR の行")
    XCTAssertEqual(itemList.selection, hosted.pane.diff.map { AnyHashable($0.id) })
    gitHub.holdsLookups = false
    gitHub.release()
  }

  func testZeroChangedFilesPullRequestShowsOnlyTheOverviewRowInChangedFilesList() throws {
    gitHub.files = []
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    let overview = DiffListID.pullRequestOverview(state)
    hosted.pane.toggleSidebar()
    pumpMain(
      until: { hosted.pane.shell.currentItem == .list(overview) },
      "変更ファイル 0 件でも今の項目は概要の一覧")

    hosted.pane.shell.toggleItemList()
    let itemList = hosted.pane.itemList
    let rows = try XCTUnwrap(itemList.content?.rows)
    let language = hosted.pane.localization.language
    XCTAssertEqual(rows.count, 2, "親行と見出し「変更ファイル 0」のみ")
    XCTAssertEqual(
      rows.row(at: 0),
      .parent(
        title: L10n.string(.editorPrOverviewAllChanges, language), count: nil, icon: .overview))
    XCTAssertEqual(
      rows.row(at: 1),
      .heading(title: L10n.string(.editorPrFiles, language), count: 0, key: nil))
    XCTAssertEqual(itemList.selection, AnyHashable(overview), "親行が初期選択されている")
  }

  private func choose(_ name: String, _ hosted: Hosted) {
    hosted.pane.shell.toggleItemList()
    let itemList = hosted.pane.itemList
    guard let rows = itemList.content?.rows,
      let index = (0..<rows.count).first(where: {
        if case .file(let file) = rows.row(at: $0) { file.name == name } else { false }
      })
    else { return XCTFail("一覧に \(name) の行が無い") }
    itemList.list.list.mouseDown(
      with: itemList.list.list.mouseEvent(
        .leftMouseDown,
        at: NSPoint(x: 40, y: (CGFloat(index) + 0.5) * Theme.Layout.editorItemListRow)))
    XCTAssertEqual(hosted.pane.diff?.id.path.hasSuffix(name), true, "\(name) の diff が本体に出る")
  }
}
