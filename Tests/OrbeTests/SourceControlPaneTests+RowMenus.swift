import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 変更の列の行・区分の見出し・ブランチ名の札の右クリックのメニュー——項目はファイルの状態で決まる。対象は右クリックした時点の
/// ファイルで、選ぶまでに変更の種類か根が変わっていれば何もしない。
///
/// 壊れると何が起きるか。追跡から外れたファイルが、確認なしにゴミ箱へ移る。競合マーカーが残ったまま、解決済みになる。右クリックの後に
/// できたファイルまでステージや破棄に入る。cd した後に選ぶと、別の worktree の同じ名前のファイルが破棄される。
extension SourceControlPaneTests {
  /// 右クリックしても、開いている差分と選択は動かない。
  func testRowMenusDependOnTheStateOfTheFile() throws {
    let repo = try TempGitRepo()
    try commitFile(repo, path: "gone.txt", content: "x\n", message: "gone")
    try repo.write("a.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try repo.write("a.txt", "edited\n")
    try repo.write("new.txt", "new\n")
    try FileManager.default.removeItem(at: repo.url("gone.txt"))
    let hosted = hostRows(repo)
    pumpMain(
      until: { hosted.scm.changes.staged.count == 1 && hosted.scm.changes.changes.count == 3 },
      "両方の区分の行")
    hosted.scm.click(try row(hosted, .changes, "a.txt"), in: hosted.scm.layout)
    pumpMain(until: { hosted.pane.diffList != nil }, "a.txt の差分")
    let shown = hosted.pane.diffList
    let copying = [.editorMenuCopyPath, .editorMenuCopyRelativePath].map(title)
    let opening = [
      .editorMenuOpenFile, .editorMenuEnterReferenceInTerminal, .editorMenuRevealInFinder,
    ].map(title)
    let (stage, discard) = (title(.editorScmStage), title(.editorScmDiscard))

    XCTAssertEqual(
      groups(try menu(hosted, .file(.staged, "a.txt"))),
      [[title(.editorScmUnstage)] + opening, copying], "ステージ済み")
    XCTAssertEqual(
      groups(try menu(hosted, .file(.changes, "a.txt"))), [[stage] + opening, copying, [discard]],
      "変更")
    XCTAssertEqual(
      groups(try menu(hosted, .file(.changes, "new.txt"))),
      [[stage] + opening, copying, [title(.editorMenuAddToGitignore), discard]], "未追跡")
    XCTAssertEqual(
      groups(try menu(hosted, .file(.changes, "gone.txt"))), [[stage], copying, [discard]], "削除")
    XCTAssertEqual(
      groups(try menu(hosted, .section(.staged))), [[title(.editorScmUnstageAll)]], "ステージ済みの見出し")
    XCTAssertEqual(
      groups(try menu(hosted, .section(.changes))),
      [[title(.editorScmStageAll)], [title(.editorScmDiscardAll)]], "変更の見出し")
    XCTAssertTrue(hosted.pane.diffList === shown, "開いている差分は動かない")
    XCTAssertEqual(hosted.scm.selection, .file(.changes, "a.txt"), "選択は動かない")
  }

  /// 「.gitignore に追加」の後は、そのファイルだけが列から消える。
  func testAddingToGitignoreHidesOnlyThatFile() throws {
    let repo = try TempGitRepo()
    for path in ["*.log", "b.log"] { try repo.write(path, "x\n") }
    let hosted = hostRows(repo)
    pumpMain(until: { hosted.scm.changes.changes.count == 2 }, "未追跡の行")
    try choose(.editorMenuAddToGitignore, in: try menu(hosted, .file(.changes, "*.log")))
    pumpMain(
      until: { hosted.scm.changes.changes.map(\.path) == [".gitignore", "b.log"] }, "列が追いつく")
  }

  // MARK: - 右クリックの後の変化

  /// 変更したファイルの破棄は確かめてから行う。右クリックの後に追跡から外れたファイルは、確認なしにゴミ箱へ移る対象に
  /// 変わっているので、拒否する。
  func testDiscardIsRefusedOnceTheFileChangesDifferently() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hosted = hostRows(repo)
    let confirm = hosted.pane.confirm
    pumpMain(until: { hosted.scm.changes.changes.count == 1 }, "変更の行")
    let menu = try menu(hosted, .file(.changes, "a.txt"))
    try choose(.editorScmDiscard, in: menu)
    XCTAssertTrue(confirm.isShown, "確かめる")
    confirm.close(.escape)
    XCTAssertTrue(hosted.scm.control.operations.isEmpty, "確かめるまで破棄しない")

    XCTAssertTrue(repo.git(["rm", "-q", "--cached", "a.txt"]).isSuccess)
    pumpMain(
      until: { hosted.scm.changes.file(in: .changes, path: "a.txt")?.badge == .untracked },
      "追跡から外れる")
    try choose(.editorScmDiscard, in: menu)
    XCTAssertFalse(confirm.isShown)
    XCTAssertTrue(hosted.scm.control.operations.isEmpty, "破棄しない")

    try choose(.editorScmDiscard, in: try self.menu(hosted, .file(.changes, "a.txt")))
    pumpMain(
      until: { !FileManager.default.fileExists(atPath: repo.url("a.txt").path) },
      "右クリックし直すとゴミ箱へ移る")
  }

  /// 未追跡のファイルは、確認なしにゴミ箱へ移る。右クリックの後に外でステージかコミットされ、中身も変わっていれば、一覧が
  /// 追いつく前に選んでも拒否する。
  func testDiscardingAFileTrackedMeanwhileIsRefusedBeforeTheListCatchesUp() throws {
    let repo = try TempGitRepo()
    let hosted = hostRows(repo)
    let scm = hosted.scm
    for (path, isCommitted) in [("staged.txt", false), ("committed.txt", true)] {
      try repo.write(path, "seen\n")
      let isUntracked = { scm.changes.file(in: .changes, path: path)?.badge == .untracked }
      pumpMain(until: isUntracked, "未追跡の行")
      let menu = try menu(hosted, .file(.changes, path))
      XCTAssertTrue(repo.git(["add", path]).isSuccess)
      if isCommitted { XCTAssertTrue(repo.git(["commit", "-qm", "c"]).isSuccess) }
      try repo.write(path, "unseen\n")
      XCTAssertTrue(isUntracked(), "前提: 一覧はまだ追いついていない")

      try choose(.editorScmDiscard, in: menu)
      pumpMain(until: { scm.control.operations.isEmpty }, "破棄が終わる")
      XCTAssertEqual(scm.control.failure?.cause, .git(.contentMismatch), path)
      XCTAssertEqual(try? String(contentsOf: repo.url(path), encoding: .utf8), "unseen\n", path)
    }
  }

  /// 右クリックの後に競合したファイルはステージしない。右クリックし直せば、解決済みにできる。
  func testStagingIsRefusedOnceTheFileConflicts() throws {
    let repo = try TempGitRepo()
    XCTAssertTrue(repo.git(["switch", "-qc", "theirs"]).isSuccess)
    try commitFile(repo, path: "a.txt", content: "theirs\n", message: "theirs")
    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    try repo.write("a.txt", "ours\n")
    let hosted = hostRows(repo)
    pumpMain(until: { hosted.scm.changes.changes.count == 1 }, "変更の行")
    let menu = try menu(hosted, .file(.changes, "a.txt"))

    XCTAssertTrue(repo.git(["commit", "-qam", "ours"]).isSuccess)
    XCTAssertFalse(repo.git(["merge", "-q", "theirs"]).isSuccess, "前提: 競合する")
    pumpMain(
      until: { hosted.scm.changes.file(in: .changes, path: "a.txt")?.isConflicted == true }, "競合")
    try choose(.editorScmStage, in: menu)
    XCTAssertTrue(hosted.scm.control.operations.isEmpty, "解決済みにしない")

    try choose(.editorScmStage, in: try self.menu(hosted, .file(.changes, "a.txt")))
    pumpMain(until: { hosted.scm.changes.staged.map(\.path) == ["a.txt"] }, "解決済みになる")
  }

  /// 「すべて…」に入るのは、右クリックした時点に在ったファイルだけ。破棄では、変更の種類が変わったファイルも除く。
  func testBulkItemsTakeOnlyTheFilesSeenAtTheRightClick() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "new\n")
    let hosted = hostRows(repo)
    let scm = hosted.scm
    pumpMain(until: { scm.changes.changes.count == 2 }, "変更の行")
    let menu = try menu(hosted, .section(.changes))

    XCTAssertTrue(repo.git(["rm", "-q", "--cached", "a.txt"]).isSuccess)
    try repo.write("later.txt", "later\n")
    pumpMain(
      until: {
        scm.changes.changes.count == 3
          && scm.changes.file(in: .changes, path: "a.txt")?.badge == .untracked
      }, "a.txt が追跡から外れ、later.txt が増える")
    try choose(.editorScmDiscardAll, in: menu)
    pumpMain(until: { scm.changes.file(in: .changes, path: "b.txt") == nil }, "b.txt が破棄される")
    pumpMain(until: { scm.control.operations.isEmpty }, "破棄が終わる")
    XCTAssertEqual(scm.changes.changes.map(\.path), ["a.txt", "later.txt"])

    try choose(.editorScmStageAll, in: menu)
    pumpMain(until: { scm.changes.changes.map(\.path) == ["later.txt"] }, "a.txt がステージされる")
    XCTAssertNil(scm.changes.file(in: .staged, path: "later.txt"), "後からできたファイルは入らない")
  }

  /// 同じ相対パスのファイルにも変更がある別の worktree に根が替わった後は、前の根で出したメニューのどの項目も、どちらの
  /// worktree にも触らない。
  func testRowMenusDoNothingOnceTheRootHasChanged() throws {
    let repo = try TempGitRepo()
    let other = repo.addWorktree("other", branch: "other")
    for root in [repo.root, other] {
      try repo.write("a.txt", "edited\n", in: root)
      try repo.write("new.txt", "new\n", in: root)
    }
    let hosted = hostRows(repo)
    let before = hosted.scm
    pumpMain(until: { before.changes.file(in: .changes, path: "new.txt") != nil }, "前の根の行")
    let edited = try menu(hosted, .file(.changes, "a.txt"))
    let new = try menu(hosted, .file(.changes, "new.txt"))
    let section = try menu(hosted, .section(.changes))

    hosted.tab.group.rekey(other)
    pumpMain(until: { hosted.scm.changes.changes.count == 2 }, "新しい根の行")
    let items: [(NSMenu, L10nKey)] = [
      (edited, .editorScmStage), (edited, .editorScmDiscard), (new, .editorScmDiscard),
      (new, .editorMenuAddToGitignore), (section, .editorScmStageAll),
      (section, .editorScmDiscardAll),
    ]
    for (menu, key) in items {
      try choose(key, in: menu)
      XCTAssertFalse(hosted.pane.confirm.isShown, title(key))
      for scm in [before, hosted.scm] {
        XCTAssertTrue(scm.control.operations.isEmpty, title(key))
      }
      for root in [repo.root, other] {
        XCTAssertFalse(FileManager.default.fileExists(atPath: root + "/.gitignore"), title(key))
      }
    }
  }

  // MARK: - ブランチ名の札

  /// 札のメニューは今のブランチの名前をコピーする。ブランチに居なければ出ない。
  func testTheBranchChipCopiesTheBranchName() throws {
    let repo = try TempGitRepo()
    XCTAssertTrue(repo.git(["switch", "-qc", "feat/menu"]).isSuccess)
    let hosted = hostRows(repo)
    let pane = hosted.pane
    pumpMain(
      until: {
        hosted.scm.branch?.name == "feat/menu" && (pane.barChipFrames[.changes]?.width ?? 0) > 0
      }, "札が出る")
    let frame = try XCTUnwrap(pane.barChipFrames[.changes])
    let point = NSPoint(x: frame.midX, y: frame.midY)
    let menu = try XCTUnwrap(rightClick(pane.barHost, at: point), "メニューが出る")
    XCTAssertEqual(groups(menu), [[title(.editorMenuCopyBranchName)]])
    try choose(.editorMenuCopyBranchName, in: menu)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), "feat/menu")

    XCTAssertTrue(repo.git(["switch", "-q", "--detach"]).isSuccess)
    pumpMain(until: { hosted.scm.branch?.name == nil }, "ブランチから離れる")
    XCTAssertNil(rightClick(pane.barHost, at: point))
  }

  // MARK: - 足場

  /// Changes の画面を出した、日本語の面。
  private func hostRows(_ repo: TempGitRepo) -> Hosted {
    let hosted = host(repo, showsPanel: false)
    showInJapanese(hosted.pane)
    hosted.pane.switchScreen(.changes)
    return hosted
  }

  /// 変更の列の行 `id` を右クリックして出るメニュー。
  private func menu(
    _ hosted: Hosted, _ id: ScmRowID, file: StaticString = #filePath, line: UInt = #line
  ) throws -> NSMenu {
    let list = hosted.pane.scmList.list
    pumpMain(
      until: {
        list.drawn.index[id] != nil && list.drawn.items.count == hosted.scm.layout.items.count
      }, "行が描かれる")
    let row = try XCTUnwrap(list.drawn.index[id], file: file, line: line)
    let point = NSPoint(x: 40, y: list.rect(ofRow: row).midY)
    return try XCTUnwrap(rightClick(list, at: point), "メニューが出る", file: file, line: line)
  }
}
