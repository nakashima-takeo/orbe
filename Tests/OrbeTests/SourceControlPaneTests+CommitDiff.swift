import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// Changes の変更タブとグラフタブの 2 スロット独立保持・複数コミット同時展開・再クリック折りたたみ・
/// 一覧↔個別往復・制御 API による変更タブ復帰・コミット見出し「開く」の削除ファイル無効化を検証する。
extension SourceControlPaneTests {
  /// 変更タブとグラフタブを往復してもスクロール位置と区画折りたたみ状態が独立に保たれ、
  /// 裏で増えた変更ファイルは復帰時に追従し、変更が 0 件になってもグラフタブのコミットは閉じない。
  func testChangesAndGraphTabsKeepIndependentSlotsScrollAndCollapseAcrossRoundTrip() throws {
    let repo = try TempGitRepo()
    try commitFile(repo, path: "a.txt", content: numberedLines(80), message: "long base")
    let headOid = repo.head()
    try repo.write("a.txt", numberedLines(80, prefix: "edited"))
    try repo.write("b.txt", numberedLines(40, prefix: "new"))

    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { hosted.pane.diffList?.files.count == 2 }, "前提: すべての変更に 2 ファイル")
    let changesList = try XCTUnwrap(hosted.pane.diffList)
    let firstFile = changesList.files[0]
    let secondFile = changesList.files[1]
    changesList.setCollapsed(true, of: firstFile)
    hosted.pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { changesList.diff(of: secondFile)?.content == .ready },
      "2 件目の差分本文が揃いスクロール可能になる")
    hosted.pane.layoutSubtreeIfNeeded()
    changesList.stack.adjustScroll(by: 48)
    let savedScroll = changesList.stack.verticalPosition
    XCTAssertGreaterThan(savedScroll, 0, "変更タブ一覧をスクロール済みにする")

    hosted.scm.onSelectTab(.graph)
    pumpMain(
      until: {
        hosted.scm.tab == .graph
          && editor.heldDiffList(in: .changesCommit)?.id == .commit(oid: headOid, origin: .changes)
          && hosted.pane.diffList?.files.map(\.path) == ["a.txt"]
      }, "グラフタブへ移り先頭コミットが自動展開・表示される")
    let commitList = try XCTUnwrap(hosted.pane.diffList)
    XCTAssertTrue(hosted.scm.commitTree.expanded.contains(headOid))
    XCTAssertEqual(hosted.scm.commitTree.selection, .commit(oid: headOid))

    // グラフタブ滞在中に裏で作業ツリーの変更を増やす（グラフタブの本体は替わらない）。
    try repo.write("c.txt", "extra\n")
    pumpMain(until: { hosted.scm.changes.all.count == 3 }, "裏で変更が 3 件へ増える")
    XCTAssertTrue(hosted.pane.diffList === commitList, "グラフタブのコミット一覧は維持")

    // 変更タブへ戻ると同一一覧・折りたたみ・スクロール位置を保ったまま追加ファイルに追従する。
    hosted.scm.onSelectTab(.changes)
    XCTAssertEqual(hosted.scm.tab, .changes)
    XCTAssertTrue(hosted.pane.diffList === changesList, "変更タブの保持一覧を再利用")
    XCTAssertTrue(changesList.isCollapsed(firstFile), "折りたたみ状態を保持")
    XCTAssertEqual(changesList.stack.verticalPosition, savedScroll, accuracy: 1, "スクロール位置を保持")
    XCTAssertEqual(changesList.files.map(\.path), ["a.txt", "b.txt", "c.txt"], "裏の追加に追従")

    // グラフタブへ戻った状態で作業ツリーの変更を 0 件にしても、グラフタブのコミット一覧は閉じない。
    hosted.scm.onSelectTab(.graph)
    XCTAssertTrue(hosted.pane.diffList === commitList, "グラフタブの保持一覧を再利用")
    XCTAssertTrue(repo.git(["reset", "-q", "--hard"]).isSuccess)
    XCTAssertTrue(repo.git(["clean", "-fdq"]).isSuccess)
    pumpMain(until: { hosted.scm.count == 0 }, "変更件数が 0 になる")
    XCTAssertNil(editor.heldDiffList(in: .changes), "変更タブのスロットだけ閉じる")
    XCTAssertTrue(hosted.pane.diffList === commitList, "グラフタブのコミット一覧は閉じない")
  }

  /// 複数コミットの同時展開・表示中コミット再クリックの折りたたみ（本体と選択は維持）・
  /// 一覧見出しパス押下→個別＆左列展開子選択→戻り押下→同一一覧復帰の往復を検証する。
  func testMultipleCommitsExpandCollapseAndRoundTripBetweenListAndSingle() throws {
    let repo = try TempGitRepo()
    let c1 = repo.head()
    try repo.write("a.txt", "updated\n")
    try repo.write("b.txt", "added\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "second commit"]).isSuccess)
    let c2 = repo.head()

    let hosted = host(repo)
    hosted.scm.onSelectTab(.graph)
    pumpMain(
      until: {
        hosted.pane.diffList?.files.map(\.path) == ["a.txt", "b.txt"]
          && hosted.scm.commitTree.layout.index[.commit(oid: c1)] != nil
      }, "グラフタブで先頭コミット c2 が展開・表示される")

    // c1 をクリックしても c2 の展開は畳まれない（複数同時展開）。
    let c1Row = try XCTUnwrap(hosted.scm.commitTree.layout.index[.commit(oid: c1)])
    hosted.scm.commitTree.click(c1Row, in: hosted.scm.commitTree.layout)
    pumpMain(until: { hosted.pane.diffList?.files.map(\.path) == ["a.txt"] }, "c1 の一覧が出る")
    XCTAssertEqual(hosted.scm.commitTree.expanded, [c1, c2], "2 コミットが同時に展開される")

    // 表示中の c1 を再クリックすると子行だけ畳み、本体の一覧と左列の選択は維持する。
    let c1List = try XCTUnwrap(hosted.pane.diffList)
    let c1RowNow = try XCTUnwrap(hosted.scm.commitTree.layout.index[.commit(oid: c1)])
    hosted.scm.commitTree.click(c1RowNow, in: hosted.scm.commitTree.layout)
    XCTAssertFalse(hosted.scm.commitTree.expanded.contains(c1), "再クリックで c1 を畳む")
    XCTAssertTrue(hosted.scm.commitTree.expanded.contains(c2), "他コミットの展開は維持")
    XCTAssertTrue(hosted.pane.diffList === c1List, "本体の一覧は維持")
    XCTAssertEqual(hosted.scm.commitTree.selection, .commit(oid: c1), "選択は維持")

    // c2 を開き、区画を折りたたんだ状態で b.txt の見出しパスから個別差分へ入り、戻り押下で復帰する。
    let c2Row = try XCTUnwrap(hosted.scm.commitTree.layout.index[.commit(oid: c2)])
    hosted.scm.commitTree.click(c2Row, in: hosted.scm.commitTree.layout)
    let c2List = try XCTUnwrap(hosted.pane.diffList)
    let aKey = c2List.files[0]
    let bKey = c2List.files[1]
    c2List.setCollapsed(true, of: aKey)
    hosted.scm.commitTree.collapse(c2)
    XCTAssertFalse(hosted.scm.commitTree.expanded.contains(c2), "前提: 親を畳んだ状態からパス押下")

    try XCTUnwrap(c2List.header(of: bKey)).zone(.pressed(DiffHeaderControl.path))
    XCTAssertEqual(hosted.pane.diff?.id, bKey, "個別差分へ移る")
    XCTAssertTrue(hosted.scm.commitTree.expanded.contains(c2), "親コミットを展開する")
    XCTAssertEqual(hosted.scm.commitTree.selection, .file(oid: c2, path: "b.txt"))
    let single = try XCTUnwrap(hosted.pane.diffList)
    XCTAssertEqual(
      single.headerValue(bKey)?.navigation, .back(.commit(String(c2.prefix(7)))),
      "個別見出しに戻りナビゲーションが出る")

    try XCTUnwrap(single.header(of: bKey)).zone(.pressed(DiffHeaderControl.back))
    XCTAssertNil(hosted.pane.diff, "個別を閉じる")
    XCTAssertTrue(hosted.pane.diffList === c2List, "保持していた一覧へ復帰する")
    XCTAssertTrue(c2List.isCollapsed(aKey), "復帰後も折りたたみ状態を保持")
    XCTAssertEqual(hosted.scm.commitTree.selection, .commit(oid: c2), "左列は親コミット選択へ戻る")
  }

  /// コミット見出し「開く」は削除ファイルでは無効化され、通常ファイルは Files 画面で開く。
  /// グラフタブ滞在中に制御 API 経路 `openDiff` で作業ツリー差分を開くと変更タブへ自動切替する。
  func testControlOpenDiffSwitchesFromGraphToChangesTabAndCommitOpenFileDisablesDeleted() throws {
    let repo = try TempGitRepo()
    try commitFile(repo, path: "gone.txt", content: "remove me\n", message: "add gone")
    try repo.write("a.txt", "changed\n")
    XCTAssertTrue(repo.git(["rm", "-q", "gone.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "modify and delete"]).isSuccess)
    try repo.write("a.txt", "working change\n")

    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    hosted.scm.onSelectTab(.graph)
    pumpMain(
      until: { hosted.pane.diffList?.files.map(\.path) == ["a.txt", "gone.txt"] },
      "変更・削除ファイルを含むコミット一覧が出る")
    let commitList = try XCTUnwrap(hosted.pane.diffList)
    let keepKey = commitList.files[0]
    let goneKey = commitList.files[1]

    // 削除ファイルの見出しは canOpenFile == false で、描画ボタンに .openFile を含まない。
    let goneHeader = try XCTUnwrap(commitList.headerValue(goneKey))
    XCTAssertFalse(goneHeader.header.canOpenFile)
    let gonePicture = DiffHeaderPicture.compose(goneHeader, hovered: nil, width: 640)
    let goneControls = buttonControls(in: gonePicture)
    XCTAssertFalse(goneControls.contains(.openFile), "削除ファイルは開くボタンを置かない")

    // 通常ファイルの見出しは canOpenFile == true で、押下すると Files 画面で開く。
    let keepHeader = try XCTUnwrap(commitList.headerValue(keepKey))
    XCTAssertTrue(keepHeader.header.canOpenFile)
    try XCTUnwrap(commitList.header(of: keepKey)).zone(.pressed(DiffHeaderControl.openFile))
    XCTAssertEqual(editor.screen, .files)
    XCTAssertEqual(editor.activeURL?.lastPathComponent, "a.txt")

    // Changes へ戻るとグラフタブが保たれており、制御 API `openDiff` で変更タブへ自動復帰する。
    hosted.pane.switchScreen(.changes)
    XCTAssertEqual(hosted.scm.tab, .graph)
    let workingKey = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    try hosted.tab.group.openDiff(workingKey)
    XCTAssertEqual(editor.diffMode(on: .changes), .primary)
    XCTAssertEqual(hosted.scm.tab, .changes)
    XCTAssertEqual(hosted.pane.diff?.id, workingKey)
  }

  /// 複数コミット展開中に別コミットの子ファイル行をクリックすると、その子ファイルの親コミットの個別差分が開き、
  /// 見出しの戻りボタンで子ファイルの親コミット一覧へ切り替わる。
  func testCrossCommitChildFileClickAndBackSwitchesToChildCommitList() throws {
    let repo = try TempGitRepo()
    let firstOid = repo.head()
    try commitFile(repo, path: "b.txt", content: "added\n", message: "second commit")
    let secondOid = repo.head()

    let hosted = host(repo)
    let tree = hosted.scm.commitTree
    hosted.scm.onSelectTab(.graph)
    pumpMain(
      until: {
        hosted.pane.diffList?.files.map(\.path) == ["b.txt"]
          && tree.layout.index[.commit(oid: firstOid)] != nil
      }, "先頭コミットが展開・表示される")

    // 1 つ目のコミットも展開した上で先頭コミットの一覧を表示中にしておく。
    tree.expand(firstOid)
    pumpMain(
      until: { tree.layout.index[.file(oid: firstOid, path: "a.txt")] != nil }, "古いコミットの子行が出る")
    XCTAssertEqual(hosted.tab.group.editor.commitOid(in: .changesCommit), secondOid)

    // 先頭コミット一覧を表示中に古いコミットの子ファイル a.txt をクリックする。
    let firstFileRow = try XCTUnwrap(tree.layout.index[.file(oid: firstOid, path: "a.txt")])
    tree.click(firstFileRow, in: tree.layout)
    let single = try XCTUnwrap(hosted.pane.diffList)
    let singleKey = try XCTUnwrap(hosted.pane.diff?.id)
    XCTAssertEqual(singleKey.path, "a.txt")
    XCTAssertEqual(hosted.tab.group.editor.commitOid(in: .changesCommit), firstOid)
    XCTAssertEqual(
      single.headerValue(singleKey)?.navigation, .back(.commit(String(firstOid.prefix(7)))),
      "別コミットの子ファイルを開いた見出しの戻り先は子ファイルの親コミット")

    // 戻りボタンを押すと子ファイルの親コミット一覧へ切り替わり、左列の選択も親コミットへ戻る。
    try XCTUnwrap(single.header(of: singleKey)).zone(.pressed(DiffHeaderControl.back))
    XCTAssertNil(hosted.pane.diff)
    XCTAssertEqual(hosted.pane.diffList?.files.map(\.path), ["a.txt"])
    XCTAssertEqual(hosted.tab.group.editor.commitOid(in: .changesCommit), firstOid)
    XCTAssertEqual(tree.selection, .commit(oid: firstOid))
  }

  /// グラフ更新で表示中コミットが履歴から消えると `.changesCommit` だけを閉じ（`.changes` は維持）、
  /// 新先頭があれば自動展開し、0 コミットになれば空状態へ戻る。
  func testGraphUpdateClosingRemovedCommitAutoOpensNewHeadOrShowsEmpty() throws {
    let repo = try TempGitRepo()
    let oldHead = repo.head()
    try repo.write("working.txt", "dirty\n")

    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { hosted.pane.diffList?.files.map(\.path) == ["working.txt"] }, "前提: 変更一覧")
    let changesList = try XCTUnwrap(hosted.pane.diffList)

    hosted.scm.onSelectTab(.graph)
    pumpMain(
      until: {
        editor.commitOid(in: .changesCommit) == oldHead
          && hosted.pane.diffList?.files.map(\.path) == ["a.txt"]
      }, "前提: グラフタブで oldHead を表示")

    // HEAD を amend で差し替えてグラフを更新すると、消えた oldHead を閉じて新 HEAD が自動展開される。
    try repo.write("amended.txt", "amended\n")
    XCTAssertTrue(repo.git(["add", "amended.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "--amend", "-qm", "amended head"]).isSuccess)
    let newHead = repo.head()
    XCTAssertNotEqual(newHead, oldHead)
    hosted.scm.refresh()

    pumpMain(
      until: {
        editor.commitOid(in: .changesCommit) == newHead
          && hosted.pane.diffList?.files.map(\.path) == ["a.txt", "amended.txt"]
      }, "消えた oldHead を閉じて新先頭 newHead が自動展開・表示される")
    XCTAssertTrue(editor.heldDiffList(in: .changes)?.list === changesList, "変更タブのスロットは壊れない")
    XCTAssertFalse(hosted.scm.commitTree.expanded.contains(oldHead), "消えた OID の展開状態は掃除される")

    // ブランチ ref を消して 0 コミットにすると `.changesCommit` が閉じ、グラフタブは空表示へ戻る。
    XCTAssertTrue(repo.git(["update-ref", "-d", "refs/heads/main"]).isSuccess)
    hosted.scm.refresh()
    pumpMain(
      until: {
        hosted.scm.graph == GitCommitGraph(commits: [], hasMore: false)
          && hosted.pane.diffList == nil
          && !hosted.scm.isReadingGraph
      }, "0 コミット化でコミット一覧が閉じる")
    XCTAssertEqual(hosted.scm.listState, .none)
    XCTAssertFalse(hosted.pane.faceHost.isHidden)
    XCTAssertTrue(editor.heldDiffList(in: .changes)?.list === changesList, "0 コミット化でも変更スロットは残る")
  }

  // MARK: - 補助

  func commitFile(
    _ repo: TempGitRepo, path: String, content: String, message: String
  ) throws {
    try repo.write(path, content)
    XCTAssertTrue(repo.git(["add", path]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", message]).isSuccess)
  }

  private func numberedLines(_ count: Int, prefix: String = "line") -> String {
    (1...count).map { "\(prefix) \($0)\n" }.joined()
  }

  private func buttonControls(in picture: ZonePicture) -> [DiffHeaderControl] {
    picture.layers.flatMap { $0.layer.elements }.compactMap { element in
      guard case .button(let button) = element else { return nil }
      return button.id.base as? DiffHeaderControl
    }
  }
}
