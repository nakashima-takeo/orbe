import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR の変更ファイル↔コミットタブ往復・`v`/`c` 無効・レビューポップアップ復帰・左列閉時 ⌘P「PR の概要へ戻る」の結合検証。
extension PullRequestCommitsPaneTests {
  /// 「変更ファイル」↔「コミット」タブを往復しても双方のスクロール・折りたたみを独立に保持し、
  /// コミットタブの個別差分が変更ファイルタブの `diffPath` を汚染しない。
  func testFilesAndCommitsTabsKeepIndependentScrollCollapseAndDiffPath() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let longText = (1...80).map { "line \($0)\n" }.joined()
    try repo.write("one.txt", longText)
    try repo.write("two.txt", longText)
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "two long files"]).isSuccess)
    let c1 = repo.head()

    gitHub.base = base
    gitHub.head = c1
    gitHub.files = ["one.txt", "two.txt"]
    gitHub.commits = [.init(oid: c1, headline: "two long files", author: "me")]

    let hosted = host(repo)
    pumpMain(until: { hosted.pane.diffList?.files.count == 2 }, "前提: PR 概要一覧が出る")
    let prList = try XCTUnwrap(hosted.pane.diffList)
    let prScroll = try collapseFirstAndScroll(prList, by: 48, in: hosted.pane)

    hosted.panel.onSelectTab(.commits)
    pumpMain(
      until: {
        hosted.panel.tab == .commits
          && hosted.pane.diffList?.files.map(\.path) == ["one.txt", "two.txt"]
      }, "コミット一覧が出る")
    let commitList = try XCTUnwrap(hosted.pane.diffList)
    let commitScroll = try collapseFirstAndScroll(commitList, by: 36, in: hosted.pane)

    let fileRow = try XCTUnwrap(
      hosted.panel.commitTree.layout.index[.file(oid: c1, path: "two.txt")])
    hosted.panel.commitTree.click(fileRow, in: hosted.panel.commitTree.layout)
    XCTAssertEqual(hosted.pane.diff?.id.path, "two.txt")
    XCTAssertNil(hosted.panel.diffPath, "コミット個別差分は変更ファイル側の diffPath に書かない")

    hosted.panel.onSelectTab(.files)
    XCTAssertTrue(hosted.pane.diffList === prList)
    XCTAssertTrue(prList.isCollapsed(prList.files[0]))
    XCTAssertEqual(prList.stack.verticalPosition, prScroll, accuracy: 1)

    hosted.panel.select(.file("one.txt"))
    hosted.panel.openSelection(.browse)
    XCTAssertEqual(hosted.panel.diffPath, "one.txt")
    hosted.panel.onSelectTab(.commits)
    XCTAssertEqual(hosted.panel.diffPath, "one.txt", "コミットタブへ移っても変更ファイル側の diffPath を保つ")
    let singleKey = try XCTUnwrap(hosted.pane.diff?.id)
    try XCTUnwrap(hosted.pane.diffList?.headers[singleKey]).zone(.pressed(DiffHeaderControl.back))
    XCTAssertTrue(hosted.pane.diffList === commitList)
    XCTAssertTrue(commitList.isCollapsed(commitList.files[0]))
    XCTAssertEqual(commitList.stack.verticalPosition, commitScroll, accuracy: 1)
  }

  /// コミットタブでは `v`・`c` が無効で、コミット列から `⌘↑` でレビューポップアップを開け、
  /// 未送信コメント押下で「変更ファイル」タブの PR 概要一覧へ戻って該当スレッドへジャンプする。
  func testCommitTabDisablesVCAllowsCommandUpAndPopupRevealReturnsToOverview() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.showOwnComments()
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "前提: fixture PR が揃う")
    let pane = scene.pane
    let panel = scene.panel
    let state = try XCTUnwrap(panel.state)
    let pending = try XCTUnwrap(state.pendingComments.first { $0.isPlaceable })

    pane.selectPullRequestTab(.commits)
    pumpMain(
      until: { panel.tab == .commits && !(pane.diffList?.files.isEmpty ?? true) },
      "コミットタブで先頭コミットの一覧が出る")

    let firstKey = try XCTUnwrap(pane.diffList?.files.first)
    try XCTUnwrap(pane.diffList?.headers[firstKey]).zone(.pressed(DiffHeaderControl.path))
    let window = try XCTUnwrap(pane.window)
    window.makeFirstResponder(pane.focusTarget)
    XCTAssertFalse(pane.handleViewedKey(.key("v", [])), "コミット個別では v 無効")
    XCTAssertFalse(pane.handleCommentKey(.key("c", [])), "コミット個別では c 無効")

    window.makeFirstResponder(pane.pullRequestCommitList.list)
    pumpMain(until: { panel.commitTree.isFocused }, "コミット列に焦点が入る")
    XCTAssertFalse(pane.handleViewedKey(.key("v", [])), "コミット列でも v 無効")
    let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    XCTAssertTrue(pane.performKeyEquivalent(with: .key(up)), "コミット列から ⌘↑ でレビューポップアップを開く")
    XCTAssertTrue(pane.reviewPopup.isOpen)

    pane.reviewPopup.press(pending)
    XCTAssertEqual(panel.tab, .files, "変更ファイルタブへ戻る")
    XCTAssertEqual(pane.shownDiffList, .pullRequestOverview(state), "本体は PR 概要一覧へ戻る")
    XCTAssertEqual(panel.selection, .overview, "左列は「概要」を選択")
  }

  /// 左列閉時の今の項目（有ファイルの一覧・個別）と ⌘P「PR の概要へ戻る」＋コミット親・子ファイル行の動作を検証する。
  func testClosedSidebarCommandPWithFilesShowsBackToOverviewAndFileRows() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let normalOid = try commitFile(repo, path: "a.txt", content: "changed\n", message: "normal")
    gitHub.base = base
    gitHub.head = normalOid
    gitHub.files = ["a.txt"]
    gitHub.commits = [.init(oid: normalOid, headline: "normal", author: "me")]

    let hosted = host(repo)
    let pane = hosted.pane
    let state = try XCTUnwrap(hosted.panel.state)
    let lang = pane.localization.language
    hosted.panel.onSelectTab(.commits)
    pumpMain(until: { pane.diffList?.files.map(\.path) == ["a.txt"] }, "先頭コミットが開く")

    pane.sidebar.setOpen(false)
    let listId = DiffListID.commit(oid: normalOid, origin: .pullRequest(state))
    pumpMain(until: { pane.shell.currentItem == .list(listId) }, "今の項目がコミット一覧")
    XCTAssertTrue(pane.shell.canOpenItemList)
    pane.toggleItemList()
    let rows = try XCTUnwrap(pane.itemList.content?.rows)
    XCTAssertEqual(rows.count, 4)
    XCTAssertEqual(
      rows.row(at: 0),
      .parent(title: L10n.string(.editorPrBackToOverview, lang), count: nil, icon: .overview))
    XCTAssertEqual(pane.itemList.selection, AnyHashable(listId))

    let fileId = try XCTUnwrap(rows.id(at: 3))
    _ = pane.changedFilesList.itemListCommit(fileId)
    pane.itemList.close(.toggle)
    if case .diff(let subject)? = pane.shell.currentItem, case .commit(let c) = subject.key.kind {
      XCTAssertEqual(c.oid, normalOid)
      XCTAssertEqual(subject.key.path, "a.txt")
    } else {
      XCTFail("個別差分が今の項目になっていない")
    }
    pane.toggleItemList()
    XCTAssertEqual(pane.itemList.selection, fileId)
    pane.itemList.close(.toggle)
  }

  /// 0 件・取得不可・ブランチ切替の `.reading` 中でも左列閉時の ⌘P は「PR の概要へ戻る」1 行を開け、決定で概要一覧へ戻る。
  func testClosedSidebarCommandPWorksForEmptyFailedAndReadingCommit() throws {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "--allow-empty", "-qm", "empty"]).isSuccess)
    let emptyOid = repo.head()
    let missingOid = String(repeating: "f", count: 40)

    gitHub.base = base
    gitHub.head = emptyOid
    gitHub.files = ["a.txt"]
    gitHub.commits = [
      .init(oid: emptyOid, headline: "empty", author: "me"),
      .init(oid: missingOid, headline: "missing", author: "me"),
    ]

    let hosted = host(repo)
    let pane = hosted.pane
    let state = try XCTUnwrap(hosted.panel.state)
    let overviewId = AnyHashable(DiffListID.pullRequestOverview(state))
    hosted.panel.onSelectTab(.commits)
    pumpMain(until: { pane.commitDetails.detail(oid: emptyOid)?.files.isEmpty == true }, "空コミット確定")

    pane.sidebar.setOpen(false)
    pumpMain(until: { pane.shell.currentItem != nil }, "今の項目が出る")
    XCTAssertTrue(pane.shell.canOpenItemList, "0 件コミットでも ⌘P を開ける")
    pane.toggleItemList()
    XCTAssertEqual(pane.itemList.rowCount, 1)
    XCTAssertEqual(pane.itemList.selection, overviewId)
    pane.itemList.close(.toggle)

    pane.openCommitList(
      oid: missingOid, origin: .pullRequest(state), opening: .browse, revealsRow: true)
    pumpMain(
      until: { if case .failed? = pane.commitDetails.entries[missingOid] { true } else { false } },
      "未 fetch 失敗確定")
    XCTAssertTrue(pane.shell.canOpenItemList, "取得不可コミットでも ⌘P を開ける")
    pane.toggleItemList()
    XCTAssertEqual(pane.itemList.rowCount, 1)
    XCTAssertEqual(pane.itemList.selection, overviewId)

    gitHub.holdsLookups = true
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "other"]).isSuccess)
    pumpMain(
      until: { if case .reading = hosted.panel.pullRequest.answer { true } else { false } },
      ".reading に入る")
    _ = pane.changedFilesList.itemListCommit(overviewId)
    pane.itemList.close(.toggle)
    XCTAssertEqual(hosted.panel.tab, .files)
    XCTAssertEqual(pane.shownDiffList, .pullRequestOverview(state))
    XCTAssertTrue(hosted.window.firstResponder === pane.focusTarget)
    gitHub.holdsLookups = false
    gitHub.release()
  }

  private func collapseFirstAndScroll(
    _ list: EditorDiffList, by delta: CGFloat, in pane: EditorPaneView
  ) throws -> CGFloat {
    list.setCollapsed(true, of: list.files[0])
    pane.layoutSubtreeIfNeeded()
    pumpMain(until: { list.diff(of: list.files[1])?.content == .ready }, "2 件目の差分本文が揃う")
    pane.layoutSubtreeIfNeeded()
    list.stack.adjustScroll(by: delta)
    let scroll = list.stack.verticalPosition
    XCTAssertGreaterThan(scroll, 0)
    return scroll
  }
}
