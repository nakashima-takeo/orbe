import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コミット差分の状態遷移と周辺 UI の結合検証——マージ／空／浅いクローン取得不可→再読込復帰、
/// 初回コミット前 0 件、未 push 押下遷移・0 件非表示・push 後札自動消去、左列閉時の ⌘P と今の項目。
extension SourceControlPaneTests {
  /// マージコミットは 1 つ目の親との差分注記＋ファイル一覧を出し、空コミットは空状態カードを出す。
  func testMergeAndEmptyCommitRenderExpectedOverviewStates() throws {
    let repo = try TempGitRepo()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try commitFile(repo, path: "feat.txt", content: "feature\n", message: "feat change")
    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    try commitFile(repo, path: "main.txt", content: "main\n", message: "main change")
    let mainParent = repo.head()
    XCTAssertTrue(repo.git(["merge", "--no-ff", "-qm", "merge feat", "feat"]).isSuccess)
    let mergeOid = repo.head()
    XCTAssertTrue(repo.git(["commit", "--allow-empty", "-qm", "empty commit"]).isSuccess)
    let emptyOid = repo.head()

    let hosted = host(repo)
    let lang = hosted.pane.localization.language
    hosted.scm.onSelectTab(.graph)
    pumpMain(
      until: { hosted.pane.commitDetails.detail(oid: emptyOid)?.files.isEmpty == true },
      "先頭の空コミット詳細が確定する")

    let emptyZone = try XCTUnwrap(hosted.pane.diffList?.lead as? CommitOverviewZone)
    let emptyTexts = allTexts(in: emptyZone.picture(width: 640))
    XCTAssertTrue(
      emptyTexts.contains(L10n.string(.editorCommitEmptyTitle, lang)),
      "空コミットは空状態カードを出す")
    XCTAssertEqual(hosted.pane.diffList?.files, [])

    let mergeRow = try XCTUnwrap(hosted.scm.commitTree.layout.index[.commit(oid: mergeOid)])
    hosted.scm.commitTree.click(mergeRow, in: hosted.scm.commitTree.layout)
    pumpMain(
      until: { hosted.pane.diffList?.files.map(\.path) == ["feat.txt"] },
      "マージコミットの差分ファイルが出る")
    let mergeZone = try XCTUnwrap(hosted.pane.diffList?.lead as? CommitOverviewZone)
    let mergeTexts = allTexts(in: mergeZone.picture(width: 640)).joined(separator: " ")
    XCTAssertTrue(
      mergeTexts.contains(String(mainParent.prefix(7))),
      "マージ注記に 1 つ目の親の短縮 SHA を含む")
  }

  /// 浅いクローン境界コミットは取得不可理由と再読込ボタンを出し、unshallow 後の再読込でファイル一覧へ復帰する。
  func testShallowCommitShowsUnavailableStateAndRecoversOnReloadAfterUnshallow() throws {
    let origin = try TempGitRepo()
    let bare = origin.addOrigin()
    try commitFile(origin, path: "second.txt", content: "s1\ns2\n", message: "second")
    XCTAssertTrue(origin.git(["push", "-q", "origin", "main"]).isSuccess)
    let headOid = origin.head()

    let shallowDir = TestScratch.caseDir.appendingPathComponent(
      "pane-shallow-\(UUID().uuidString)")
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["clone", "-q", "--depth=1", "file://" + bare, shallowDir.path], cwd: origin.dir.path
      ).isSuccess)

    let hosted = host(root: shallowDir.path)
    let lang = hosted.pane.localization.language
    hosted.scm.onSelectTab(.graph)
    pumpMain(
      until: { hosted.pane.commitDetails.entries[headOid] == .failed(.shallowParentMissing) },
      "浅いクローン境界コミットが取得不可で確定する")

    let zone = try XCTUnwrap(hosted.pane.diffList?.lead as? CommitOverviewZone)
    let failedPicture = zone.picture(width: 900)
    let failedTexts = allTexts(in: failedPicture)
    XCTAssertTrue(failedTexts.contains(L10n.string(.editorCommitUnavailableTitle, lang)))
    let normalizedFailed = failedTexts.joined().replacingOccurrences(of: " ", with: "")
    let normalizedExpected = L10n.string(.editorCommitFailureShallowParent, lang)
      .replacingOccurrences(of: " ", with: "")
    XCTAssertTrue(normalizedFailed.contains(normalizedExpected))
    XCTAssertTrue(overviewControls(in: failedPicture).contains(.reload), "再読込ボタンが出る")

    XCTAssertTrue(
      GitRunner.shared.runSync(["fetch", "-q", "--unshallow"], cwd: shallowDir.path).isSuccess)
    zone.zone(.pressed(CommitOverviewControl.reload))
    pumpMain(
      until: { hosted.pane.diffList?.files.map(\.path) == ["second.txt"] },
      "再読込でファイル一覧へ復帰する")
    let recoveredPicture = zone.picture(width: 640)
    XCTAssertFalse(overviewControls(in: recoveredPicture).contains(.reload), "復帰後は再読込ボタンが消える")
  }

  /// 初回コミット前（0 コミット）のリポジトリでグラフタブを開くと、列状態は `.none`・本体は空で「コミットはありません」表示条件を満たす。
  func testInitialRepositoryBeforeFirstCommitShowsNoCommitsEmptyState() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("pane-empty-git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    XCTAssertTrue(
      GitRunner.shared.runSync(["init", "-q", "-b", "main"], cwd: dir.path).isSuccess)

    let hosted = host(root: dir.path)
    hosted.scm.onSelectTab(.graph)
    pumpMain(
      until: {
        hosted.scm.isManaged == true
          && hosted.scm.graph == GitCommitGraph(commits: [], hasMore: false)
          && !hosted.scm.isReadingGraph
      }, "初回コミット前リポジトリの 0 件グラフが確定する")

    XCTAssertEqual(hosted.scm.listState, .none)
    XCTAssertNil(hosted.pane.diffList, "本体にコミット一覧は出ない")
    XCTAssertFalse(hosted.pane.faceHost.isHidden, "空表示の器が出ている")
    XCTAssertEqual(hosted.pane.faceHost.rootView.screen, .changes)
  }

  /// 未 push フッター押下で該当コミットだけ展開・表示してグラフタブへ移り、全 push 後は未 push 0 件かつ概要の「未 push」札が自動消去される。
  func testUnpushedFooterOpensTargetCommitHidesWhenZeroAndClearsBadgeAfterPush() throws {
    let repo = try TempGitRepo()
    repo.addOrigin()
    try commitFile(repo, path: "u1.txt", content: "one\n", message: "unpushed 1")
    let u1 = repo.head()
    try commitFile(repo, path: "u2.txt", content: "two\n", message: "unpushed 2")
    let u2 = repo.head()

    let hosted = host(repo)
    let lang = hosted.pane.localization.language
    pumpMain(
      until: { hosted.scm.unpushedCommits.map(\.oid) == [u2, u1] },
      "変更タブで未 push のコミット 2 件が揃う")

    hosted.scm.onSelectUnpushedCommit(u1)
    pumpMain(
      until: {
        hosted.scm.tab == .graph
          && hosted.pane.diffList?.files.map(\.path) == ["u1.txt"]
      }, "押した未 push コミット u1 がグラフタブで開く")
    XCTAssertEqual(hosted.scm.commitTree.expanded, [u1], "先頭コミットを勝手に展開せず対象だけ展開する")
    XCTAssertEqual(hosted.scm.commitTree.selection, .commit(oid: u1))
    pumpMain(
      until: { hosted.window.firstResponder === hosted.pane.scmGraphList.list },
      "未 push 押下後は左列のコミット一覧へ焦点を渡す")

    let zone = try XCTUnwrap(hosted.pane.diffList?.lead as? CommitOverviewZone)
    let unpushedLabel = L10n.string(.editorCommitUnpushed, lang)
    XCTAssertTrue(
      allTexts(in: zone.picture(width: 640)).contains(unpushedLabel),
      "push 前は概要に未 push 札が出る")

    var redrewAfterPush = false
    let originalRedraw = zone.redraw
    zone.redraw = {
      redrewAfterPush = true
      originalRedraw()
    }
    XCTAssertTrue(repo.git(["push", "-q", "origin", "main"]).isSuccess)
    pumpMain(
      until: { hosted.scm.unpushedCommits.isEmpty && !hosted.scm.isCommitUnpushed(u1) },
      "push 後に未 push 一覧が空になり判定も更新される")
    pumpMain(until: { redrewAfterPush }, "push に追従して概要が自動再描画される")
    XCTAssertFalse(
      allTexts(in: zone.picture(width: 640)).contains(unpushedLabel),
      "push 後は概要の未 push 札が消える")
  }

  /// 左列閉時の今の項目と ⌘P（一覧↔個別往復、空コミットでは開かない）を検証する。
  func testClosedSidebarCurrentItemAndCommandPPickerForCommitAndEmptyCommit() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "changed\n")
    try repo.write("b.txt", "added\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "two files"]).isSuccess)
    let twoFilesOid = repo.head()
    XCTAssertTrue(repo.git(["commit", "--allow-empty", "-qm", "empty"]).isSuccess)
    let emptyOid = repo.head()

    let hosted = host(repo)
    let pane = hosted.pane
    hosted.scm.onSelectTab(.graph)
    pumpMain(
      until: { pane.commitDetails.detail(oid: emptyOid)?.files.isEmpty == true },
      "前提: 先頭の空コミット詳細が確定")

    // 左列を閉じると空コミットが今の項目に出るが、変更ファイル 0 件のため ⌘P は開かない。
    pane.sidebar.setOpen(false)
    pumpMain(
      until: { pane.shell.currentItem == .list(.commit(oid: emptyOid, origin: .changes)) },
      "左列閉時に空コミット一覧が今の項目に出る")
    XCTAssertFalse(pane.shell.canOpenItemList, "空コミットは ⌘P を開けない")
    pane.toggleItemList()
    XCTAssertFalse(pane.itemList.isOpen)

    // 変更ファイルありのコミットへ切り替えると ⌘P で親行＋見出し＋子ファイル行が開き往復できる。
    pane.openCommitList(oid: twoFilesOid, origin: .changes, opening: .browse, revealsRow: true)
    pumpMain(until: { pane.shell.canOpenItemList }, "変更ファイルありで ⌘P が開ける")
    XCTAssertEqual(pane.shell.currentItem, .list(.commit(oid: twoFilesOid, origin: .changes)))

    pane.toggleItemList()
    XCTAssertTrue(pane.itemList.isOpen)
    XCTAssertEqual(pane.itemList.rowCount, 4, "親行＋見出し＋2 ファイル")
    XCTAssertEqual(
      pane.itemList.selection, AnyHashable(DiffListID.commit(oid: twoFilesOid, origin: .changes)))
    let bKey = try XCTUnwrap(pane.itemList.content?.rows.id(at: 3)?.base as? EditorDiff.Key)
    XCTAssertEqual(bKey.path, "b.txt")

    _ = pane.changedFilesList.itemListCommit(AnyHashable(bKey))
    pane.itemList.close(.toggle)
    XCTAssertEqual(pane.diff?.id, bKey, "ファイル行決定で個別差分が開く")
    XCTAssertEqual(hosted.scm.commitTree.selection, .file(oid: twoFilesOid, path: "b.txt"))
    if case .diff(let subject)? = pane.shell.currentItem {
      XCTAssertEqual(subject.key, bKey)
    } else {
      XCTFail("今の項目が個別差分になっていない")
    }

    pane.toggleItemList()
    XCTAssertEqual(pane.itemList.selection, AnyHashable(bKey), "個別表示中は該当ファイルが初期選択")
    let parentId = DiffListID.commit(oid: twoFilesOid, origin: .changes)
    _ = pane.changedFilesList.itemListCommit(AnyHashable(parentId))
    pane.itemList.close(.toggle)
    XCTAssertNil(pane.diff, "親行決定で一覧へ復帰する")
    XCTAssertEqual(pane.shell.currentItem, .list(parentId))
    XCTAssertEqual(hosted.scm.commitTree.selection, .commit(oid: twoFilesOid))
  }

  /// 変更タブへ退避した裏の取得不可コミットが unshallow 後の `scm.refresh()` で再読込され、
  /// グラフタブへ戻した瞬間の `showDiff` 同期でファイル一覧と ⌘P 可否が復帰する。
  func testBackgroundFailedCommitReloadsOnRefreshAndSyncsOnTabReturn() throws {
    let origin = try TempGitRepo()
    let bare = origin.addOrigin()
    try commitFile(origin, path: "second.txt", content: "s1\ns2\n", message: "second")
    XCTAssertTrue(origin.git(["push", "-q", "origin", "main"]).isSuccess)
    let headOid = origin.head()

    let shallowDir = TestScratch.caseDir.appendingPathComponent(
      "pane-shallow-bg-\(UUID().uuidString)")
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["clone", "-q", "--depth=1", "file://" + bare, shallowDir.path], cwd: origin.dir.path
      ).isSuccess)

    let hosted = host(root: shallowDir.path)
    let pane = hosted.pane
    let editor = hosted.tab.group.editor
    hosted.scm.onSelectTab(.graph)
    pumpMain(
      until: { pane.commitDetails.entries[headOid] == .failed(.shallowParentMissing) },
      "前提: 浅いクローン境界コミットが取得不可で確定")
    let heldCommitList = try XCTUnwrap(editor.heldDiffList(in: .changesCommit)?.list)
    XCTAssertEqual(heldCommitList.files, [])

    // 失敗コミット中は左列を閉じても ⌘P を開けない。
    pane.sidebar.setOpen(false)
    pumpMain(
      until: { pane.shell.currentItem == .list(.commit(oid: headOid, origin: .changes)) },
      "左列閉時に失敗コミットが今の項目に出る")
    XCTAssertFalse(pane.shell.canOpenItemList, "取得不可コミットでは ⌘P を開けない")
    pane.sidebar.setOpen(true)

    // 変更タブへ移った裏で unshallow して scm.refresh() を走らせる。
    hosted.scm.onSelectTab(.changes)
    XCTAssertEqual(hosted.scm.tab, .changes)
    XCTAssertTrue(
      GitRunner.shared.runSync(["fetch", "-q", "--unshallow"], cwd: shallowDir.path).isSuccess)
    hosted.scm.refresh()
    pumpMain(
      until: { pane.commitDetails.detail(oid: headOid)?.files.map(\.path) == ["second.txt"] },
      "変更タブ滞在中でも refresh() の reloadIncomplete で裏の詳細が回復する")
    XCTAssertEqual(hosted.scm.tab, .changes, "裏の回復で勝手にグラフタブへ切り替わらない")
    XCTAssertEqual(heldCommitList.files, [], "隠れている一覧は復帰直前まで同期を遅延する")

    // グラフタブへ戻した瞬間の showDiff 同期でファイル一覧が揃い、⌘P も開けるようになる。
    hosted.scm.onSelectTab(.graph)
    XCTAssertTrue(pane.diffList === heldCommitList)
    XCTAssertEqual(pane.diffList?.files.map(\.path), ["second.txt"], "タブ復帰直前にファイル列が同期される")
    pane.sidebar.setOpen(false)
    pumpMain(until: { pane.shell.canOpenItemList }, "復帰後は ⌘P が開ける")
  }

  /// 取得済みグラフの全件が未 push かつ続きがある間は `unpushedCountHasMore` が true になり、push 済みを含むと false になる。
  func testUnpushedCountHasMoreReflectsTruncatedUnpushedGraph() throws {
    let repo = try TempGitRepo()
    repo.addOrigin()
    try commitFile(repo, path: "u1.txt", content: "1\n", message: "u1")
    try commitFile(repo, path: "u2.txt", content: "2\n", message: "u2")

    let hosted = host(repo)
    hosted.scm.graphLimit = 2
    hosted.scm.refresh()
    pumpMain(
      until: { hosted.scm.graph?.commits.count == 2 && hosted.scm.graph?.hasMore == true },
      "上限 2 件のグラフが未 push 2 件＋続きありで揃う")
    XCTAssertEqual(hosted.scm.unpushedCommits.count, 2)
    XCTAssertTrue(hosted.scm.unpushedCountHasMore, "取得済み全件が未 push かつ hasMore なら true")

    hosted.scm.showMoreCommits()
    pumpMain(
      until: { hosted.scm.graph?.commits.count == 3 && hosted.scm.graph?.hasMore == false },
      "さらに表示で push 済みコミットまで揃う")
    XCTAssertEqual(hosted.scm.unpushedCommits.count, 2)
    XCTAssertFalse(hosted.scm.unpushedCountHasMore, "続きが無くなれば false")
  }

  /// 既定画面が Changes のまま画面を明示選択していない状態でも、未 push コミットを押せば Changes 画面の選択として記録される。
  func testOpeningUnpushedCommitSelectsChangesScreen() throws {
    let repo = try TempGitRepo()
    repo.addOrigin()
    try commitFile(repo, path: "u1.txt", content: "one\n", message: "unpushed 1")
    let u1 = repo.head()

    let tab = WorkspaceTab.alone(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = pane
    pane.layoutSubtreeIfNeeded()
    holdUntilTestEnds(window)

    let editor = tab.group.editor
    XCTAssertEqual(editor.screen, .changes, "前提: git リポジトリの既定画面は Changes")
    XCTAssertNil(editor.chosenScreen, "前提: まだ明示選択していない")
    pumpMain(until: { pane.scm.unpushedCommits.map(\.oid) == [u1] }, "前提: 未 push が揃う")

    pane.scm.onSelectUnpushedCommit(u1)
    pumpMain(
      until: { pane.scm.tab == .graph && pane.diffList?.files.map(\.path) == ["u1.txt"] },
      "未 push コミットがグラフタブで開く")

    XCTExpectFailure(
      "一覧行から開いた操作は画面選択として記録する仕様だが、openUnpushedCommit が selectScreen(.changes) を呼んでいない"
    ) {
      XCTAssertEqual(editor.chosenScreen, .changes)
    }
  }

  // MARK: - 補助

  private struct RootHosted {
    let tab: WorkspaceTab
    let pane: EditorPaneView
    let window: NSWindow
    @MainActor var scm: ScmPanel { pane.scm }
  }

  private func host(root: String) -> RootHosted {
    let tab = WorkspaceTab.alone(cwd: root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.group.editor.selectScreen(.files)
    let pane = tab.group.view.editor
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = pane
    pane.layoutSubtreeIfNeeded()
    holdUntilTestEnds(window)
    pane.switchScreen(.changes)
    return RootHosted(tab: tab, pane: pane, window: window)
  }

  private func allTexts(in picture: ZonePicture) -> [String] {
    var result: [String] = []
    for (_, layer) in picture.layers {
      for element in layer.elements {
        if case .text(let line) = element {
          result.append(line.runs.map(\.string).joined())
        }
      }
    }
    return result
  }

  private func overviewControls(in picture: ZonePicture) -> [CommitOverviewControl] {
    picture.layers.flatMap { $0.layer.elements }.compactMap { element in
      guard case .button(let button) = element else { return nil }
      return button.id.base as? CommitOverviewControl
    }
  }
}
