import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 未 push のコミットの読みと押下——グラフの窓に依らない読み・件数上限の「+」・押下で Changes 画面を選ぶこと。
extension SourceControlPaneTests {
  /// 未 push のコミットはグラフの窓に依らず独立に読む——upstream が先へ進み、グラフの窓（上限 2 件）が未 push の 3 件を
  /// 入れきれない状況でも、未 push の 3 件が新しい順に欠けずに出て、件数に「+」は付かない。
  func testUnpushedCommitsAreReadIndependentlyOfTheGraphWindow() throws {
    let repo = try TempGitRepo()
    repo.addOrigin()
    try repo.advanceOrigin(writing: "o1.txt", "o1\n")
    try repo.advanceOrigin(writing: "o2.txt", "o2\n")
    XCTAssertTrue(repo.git(["fetch", "-q", "origin"]).isSuccess)
    var unpushed: [String] = []
    for index in 1...3 {
      try commitFile(repo, path: "u\(index).txt", content: "\(index)\n", message: "u\(index)")
      unpushed.insert(repo.head(), at: 0)
    }

    let hosted = host(repo)
    hosted.scm.graphLimit = 2
    hosted.scm.refresh()
    pumpMain(
      until: {
        hosted.scm.graph?.commits.count == 2 && hosted.scm.graph?.hasMore == true
          && hosted.scm.unpushedCommits.map(\.oid) == unpushed
      }, "上限 2 件のグラフと、未 push の 3 件が揃う")
    let inGraph = hosted.scm.graph?.commits.filter { !$0.isPushed }.count ?? 0
    XCTAssertLessThan(inGraph, unpushed.count, "前提: グラフの窓には未 push が入りきらない")
    XCTAssertFalse(hosted.scm.unpushedCountHasMore, "未 push を全部読めていれば「+」は付かない")
    for oid in unpushed {
      XCTAssertTrue(hosted.scm.isCommitUnpushed(oid), "グラフの窓の外の未 push も未 push と判定する")
    }
  }

  /// 未 push のコミットを読む上限（`unpushedLimit`）ちょうどの件数では「+」が付かず、上限を超えると付く。
  func testUnpushedCountHasMoreReflectsTheUnpushedLimit() throws {
    let repo = try TempGitRepo()
    repo.addOrigin()
    try commitFile(repo, path: "u1.txt", content: "1\n", message: "u1")
    try commitFile(repo, path: "u2.txt", content: "2\n", message: "u2")

    let hosted = host(repo)
    hosted.scm.unpushedLimit = 2
    hosted.scm.refresh()
    pumpMain(
      until: { hosted.scm.unpushedCommits.count == 2 && !hosted.scm.isReadingGraph },
      "未 push の 2 件が揃う")
    XCTAssertFalse(hosted.scm.unpushedCountHasMore, "上限ちょうどなら「+」は付かない")

    try commitFile(repo, path: "u3.txt", content: "3\n", message: "u3")
    let u3 = repo.head()
    hosted.scm.refresh()
    pumpMain(
      until: { hosted.scm.unpushedCountHasMore && hosted.scm.unpushedCommits.first?.oid == u3 },
      "上限を超えると「+」が付く")
    XCTAssertEqual(hosted.scm.unpushedCommits.count, 2, "出すのは上限の件数まで")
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

    XCTAssertEqual(editor.chosenScreen, .changes)
  }
}
