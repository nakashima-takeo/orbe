import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// グラフタブの本体に出ているコミットの閉じ方——ページング窓から押し出されただけの実在コミットは閉じず、履歴から消えたと
/// 確定したコミットだけ閉じる。グラフの窓の外の未 push コミットを開ける。読めない根で自動表示が再入しない。
///
/// 壊れると何が起きるか。自動 fetch や新しいコミットで閲覧中のコミットが勝手に閉じて先頭へ飛ぶ。amend で消えたコミットの
/// 差分が残り続ける。窓の外の未 push コミットを押しても題の無い概要が出る。`.git` が消えた根でグラフタブへ移ると、詳細の
/// 読み込み失敗が本体の整合を呼び戻して同期再帰でクラッシュする。
extension SourceControlPaneTests {
  /// グラフの窓（上限 2 件・続きあり）の 2 件目を表示中に新しいコミットを積んで窓の外へ押し出しても、本体は閉じずに閲覧を
  /// 保ち、左列の選択だけが外れる。同じ続きありの状態で表示中のコミットを amend で履歴から消すと、閉じて新しい先頭が開く。
  func testPushedOutCommitStaysOpenAndRemovedCommitCloses() throws {
    let repo = try TempGitRepo()
    try commitFile(repo, path: "c1.txt", content: "1\n", message: "c1")
    let c1 = repo.head()
    try commitFile(repo, path: "c2.txt", content: "2\n", message: "c2")

    let hosted = host(repo, showsPanel: false)
    let pane = hosted.pane
    pane.switchScreen(.changes)
    let scm = hosted.scm
    let editor = hosted.tab.group.editor
    scm.graphLimit = 2
    scm.refresh()
    scm.onSelectTab(.graph)
    pumpMain(
      until: { scm.graph?.commits.count == 2 && scm.graph?.hasMore == true },
      "前提: 上限 2 件・続きありのグラフ")
    pane.openCommitList(oid: c1, origin: .changes, opening: .browse, revealsRow: true)
    pumpMain(
      until: { pane.diffList?.files.map(\.path) == ["c1.txt"] }, "前提: 2 件目の c1 を表示")

    // 新しいコミットで c1 が窓の外へ押し出されても閉じない。
    try commitFile(repo, path: "c3.txt", content: "3\n", message: "c3")
    let c3 = repo.head()
    scm.refresh()
    pumpMain(until: { scm.graph?.commits.first?.oid == c3 }, "c3 を積んだグラフが届く")
    XCTAssertFalse(scm.graph?.commits.contains { $0.oid == c1 } ?? true, "前提: c1 は窓の外")
    try waitForGraphScopeChecks(scm, c1)
    XCTAssertEqual(editor.commitOid(in: .changesCommit), c1, "押し出されただけのコミットは閉じない")
    XCTAssertEqual(pane.diffList?.files.map(\.path), ["c1.txt"])
    XCTAssertNil(scm.commitTree.selection, "左列の選択だけが外れる")

    // 表示中の先頭コミットを amend で消すと、続きありのままでも閉じて新しい先頭が開く。
    pane.openCommitList(oid: c3, origin: .changes, opening: .browse, revealsRow: true)
    pumpMain(until: { pane.diffList?.files.map(\.path) == ["c3.txt"] }, "前提: c3 を表示")
    try repo.write("c3b.txt", "3b\n")
    XCTAssertTrue(repo.git(["add", "c3b.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "--amend", "-qm", "c3 amended"]).isSuccess)
    let amended = repo.head()
    scm.refresh()
    pumpMain(
      until: {
        scm.graph?.hasMore == true && editor.commitOid(in: .changesCommit) == amended
          && pane.diffList?.files.map(\.path) == ["c3.txt", "c3b.txt"]
      }, "履歴から消えた c3 を閉じて、新しい先頭が開く")
  }

  /// グラフの窓の外にある未 push のコミットを押すと、本体にその一覧が開き、概要の題は未 push の一覧から引く。左列の選択は外れて焦点は本体へ
  /// 移り、窓の外にあることで閉じられない。
  func testUnpushedCommitOutsideTheGraphWindowOpensWithItsSubject() throws {
    let repo = try TempGitRepo()
    repo.addOrigin()
    try commitFile(repo, path: "u1.txt", content: "1\n", message: "unpushed 1")
    let u1 = repo.head()
    try commitFile(repo, path: "u2.txt", content: "2\n", message: "unpushed 2")

    let hosted = host(repo, showsPanel: false)
    let pane = hosted.pane
    pane.switchScreen(.changes)
    let scm = hosted.scm
    let editor = hosted.tab.group.editor
    scm.graphLimit = 1
    scm.refresh()
    pumpMain(
      until: {
        scm.graph?.commits.count == 1 && scm.graph?.hasMore == true
          && scm.unpushedCommits.map(\.oid).contains(u1)
      }, "前提: 上限 1 件のグラフと、窓の外の未 push u1")

    scm.onSelectUnpushedCommit(u1)
    pumpMain(
      until: { scm.tab == .graph && pane.diffList?.files.map(\.path) == ["u1.txt"] },
      "窓の外の未 push コミットが本体に開く")
    XCTAssertEqual(editor.commitOid(in: .changesCommit), u1)
    XCTAssertNil(scm.commitTree.selection, "左列に行が無いので選択は外れる")
    XCTAssertNil(pane.diffAwaitingRow, "行を待ち続けない")
    XCTAssertTrue(hosted.window.firstResponder === pane.focusTarget, "焦点は本体へ移る")
    let zone = try XCTUnwrap(pane.diffList?.lead as? CommitOverviewZone)
    XCTAssertEqual(zone.summary.subject, "unpushed 1", "概要の題は未 push の一覧から引く")
    XCTAssertTrue(zone.summary.isUnpushed)

    try waitForGraphScopeChecks(scm, u1)
    XCTAssertEqual(editor.commitOid(in: .changesCommit), u1, "窓の外にあるだけでは閉じない")
  }

  /// 面を隠している間に `.git` が消え、根が git 管理外と分かった後でも、古いグラフを持ったままグラフタブへ切り替えて
  /// 本体の整合が走っても、自動表示は詳細の読み込みを始めず、同期再帰も読み直しの繰り返しも起きない。
  func testGraphTabOnUnmanagedRootDoesNotReenterAutoOpen() throws {
    let repo = try TempGitRepo()
    let head = repo.head()
    let hosted = host(repo, showsPanel: false)
    let pane = hosted.pane
    pane.switchScreen(.changes)
    let scm = hosted.scm
    let editor = hosted.tab.group.editor
    pumpMain(until: { scm.graph?.commits.first?.oid == head }, "前提: 変更タブのままグラフを読む")
    XCTAssertNil(pane.commitDetails.entries[head], "前提: 先頭コミットの詳細はまだ読んでいない")

    pane.isHidden = true
    let gitDir = repo.dir.appendingPathComponent(".git")
    try FileManager.default.moveItem(at: gitDir, to: repo.dir.appendingPathComponent(".git-moved"))
    pane.isHidden = false
    pumpMain(until: { scm.isManaged == false }, "前提: 根が git 管理外と分かる")
    XCTAssertNotNil(scm.graph, "前提: 古いグラフが残っている")

    scm.onSelectTab(.graph)
    nextTurn()
    XCTAssertEqual(editor.diffMode(on: .changes), .commits)
    XCTAssertNil(editor.diffList(in: .changesCommit), "git 管理外の根では一覧を自動で出さない")
    XCTAssertNil(pane.commitDetails.entries[head], "詳細の読み込みを始めない")
  }

  // MARK: - 補助

  /// pane が始めたグラフの範囲の確認より後に、同じ確認を 2 回続けて問い、その答えが届くまで待つ（pane の答えが先に届く）。
  private func waitForGraphScopeChecks(_ scm: ScmPanel, _ oid: String) throws {
    var answers: [Bool?] = []
    scm.checkCommitInGraphScope(oid) { first in
      answers.append(first)
      scm.checkCommitInGraphScope(oid) { answers.append($0) }
    }
    pumpMain(until: { answers.count == 2 }, "グラフの範囲の確認が済む")
    XCTAssertEqual(answers, [true, true], "前提: コミットは HEAD から届く")
    nextTurn()
  }
}
