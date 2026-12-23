import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コミットの行（グラフの列・「未 push のコミット」）の右クリックのメニュー——「GitHub で開く」は push 済みのコミットに、「最後の
/// コミットを取り消す」は未 push の最新のコミットにだけ出る。右クリックしても、本体に出ているものと選択は動かない。
///
/// 壊れると何が起きるか。push 済みのコミットを取り消して、履歴が食い違う。右クリックの後に端末で作ったコミットを取り消す。
/// 複数の remote があるとき、そのコミットの無いリポジトリのページが開く。一覧をスクロールした後に、別のコミットのハッシュを
/// コピーする。
extension SourceControlPaneTests {
  func testCommitMenusDependOnWhetherTheCommitIsPushed() throws {
    let repo = try TempGitRepo()
    repo.addOrigin()
    let pushed = repo.head()
    try commitFile(repo, path: "u1.txt", content: "1\n", message: "u1")
    let first = repo.head()
    try commitFile(repo, path: "u2.txt", content: "2\n", message: "subject\n\nbody 1\nbody 2")
    let latest = repo.head()
    setURL("https://github.com/me/r.git", of: "origin", repo)
    let hosted = try hostGraph(repo, latest: latest)
    let copying = [.editorMenuCopyHash, .editorMenuCopyMessage].map(title)
    let tree = hosted.scm.commitTree
    pumpMain(until: { tree.selection == .commit(oid: latest) }, "最新のコミットが自動で開く")
    let shown = try XCTUnwrap(hosted.pane.diffList)

    let page = try menu(hosted, pushed)
    XCTAssertEqual(groups(page), [[title(.editorPrOpenOnGitHub)] + copying], "push 済み")
    XCTAssertEqual(groups(try menu(hosted, first)), [copying], "最新でない未 push")
    let menu = try menu(hosted, latest)
    XCTAssertEqual(groups(menu), [copying, [title(.editorScmUndo)]], "未 push の最新")
    XCTAssertTrue(hosted.pane.diffList === shown, "本体は動かない")
    XCTAssertEqual(tree.selection, .commit(oid: latest), "選択は動かない")

    var opened: [URL] = []
    hosted.pane.onOpenURL = { opened.append($0) }
    try choose(.editorPrOpenOnGitHub, in: page)
    pumpMain(until: { !opened.isEmpty }, "ページを開く")
    XCTAssertEqual(opened.map(\.absoluteString), ["https://github.com/me/r/commit/\(pushed)"])
    try choose(.editorMenuCopyHash, in: menu)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), latest)
    try choose(.editorMenuCopyMessage, in: menu)
    pumpMain(
      until: { AppPasteboard.current.string(forType: .string) == "subject\n\nbody 1\nbody 2" },
      "全文がコピーされる")

    try choose(.editorScmUndo, in: menu)
    pumpMain(until: { repo.head() == first }, "最新だけが取り消される")
    XCTAssertEqual(repo.git(["diff", "--cached", "--name-only"]).stdoutText, "u2.txt\n")
  }

  /// 右クリックの後に新しいコミットができていれば、取り消さない。
  func testUndoIsRefusedOnceANewerCommitExists() throws {
    let repo = try TempGitRepo()
    try commitFile(repo, path: "u1.txt", content: "1\n", message: "u1")
    let seen = repo.head()
    let hosted = try hostGraph(repo, latest: seen)
    let menu = try menu(hosted, seen)
    try commitFile(repo, path: "u2.txt", content: "2\n", message: "u2")
    let newer = repo.head()
    let scm = hosted.scm
    pumpMain(
      until: { scm.headPush?.commit == newer && scm.commitState.canUndo }, "新しい HEAD に追いつく")

    try choose(.editorScmUndo, in: menu)
    pumpMain(until: { scm.control.failure != nil && scm.control.operations.isEmpty }, "取り消しの失敗")
    XCTAssertEqual(repo.head(), newer)
  }

  /// remote が 2 つあれば、そのコミットを持つ remote のページを開く（どちらにもあれば origin）。
  func testACommitOpensOnTheRemoteThatHasIt() throws {
    let repo = try TempGitRepo()
    let shared = repo.head()
    repo.addOrigin()
    let fork = repo.dir.path + "-fork.git"
    try commitFile(repo, path: "f.txt", content: "f\n", message: "fork only")
    let forked = repo.head()
    for args in [
      ["init", "-q", "--bare", "-b", "main", fork], ["remote", "add", "fork", fork],
      ["push", "-q", "fork", "main"],
    ] {
      XCTAssertTrue(repo.git(args).isSuccess, "\(args)")
    }
    setURL("https://github.com/me/r.git", of: "origin", repo)
    setURL("https://github.com/you/r.git", of: "fork", repo)
    let hosted = try hostGraph(repo, latest: forked)
    pumpMain(until: { hosted.scm.gitHubRemotes.count == 2 }, "remote の読み込み")

    var opened: [URL] = []
    hosted.pane.onOpenURL = { opened.append($0) }
    for oid in [forked, shared] {
      let count = opened.count
      try choose(.editorPrOpenOnGitHub, in: try menu(hosted, oid))
      pumpMain(until: { opened.count > count }, "ページを開く")
    }
    XCTAssertEqual(
      opened.map(\.absoluteString),
      ["https://github.com/you/r/commit/\(forked)", "https://github.com/me/r/commit/\(shared)"])
  }

  /// 「未 push のコミット」をスクロールした後も、メニューの対象は押した行のコミット。
  func testUnpushedCommitMenusFollowTheScrolling() throws {
    let repo = try TempGitRepo()
    repo.addOrigin()
    var commits: [String] = []
    for index in 0..<8 {
      try commitFile(repo, path: "u\(index).txt", content: "x\n", message: "u\(index)")
      commits.insert(repo.head(), at: 0)
    }
    let hosted = host(repo, showsPanel: false)
    showInJapanese(hosted.pane)
    hosted.pane.switchScreen(.changes)
    let (scm, side) = (hosted.scm, hosted.pane.sideHost)
    pumpMain(
      until: { scm.unpushedCommits.map(\.oid) == commits && !scm.unpushedRows.viewport.isEmpty },
      "未 push のコミットの並び")
    let viewport = scm.unpushedRows.viewport
    let row = scm.unpushedRows.rowHeight
    let firstRow = NSPoint(x: viewport.midX, y: viewport.minY + row / 2)
    XCTAssertEqual(try copiedHash(rightClick(side, at: firstRow)), commits[0])

    func scrollViews(in view: NSView) -> [NSScrollView] {
      ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews(in:))
    }
    let scroll = try XCTUnwrap(
      scrollViews(in: side).first {
        $0.convert($0.bounds, to: side).contains(NSPoint(x: viewport.midX, y: viewport.midY))
      })
    scroll.contentView.scroll(to: NSPoint(x: 0, y: row * 2))
    scroll.reflectScrolledClipView(scroll.contentView)
    pumpMain(until: { scm.unpushedRows.contentTop < viewport.minY - row }, "スクロールが届く")
    XCTAssertEqual(try copiedHash(rightClick(side, at: firstRow)), commits[2])
    XCTAssertNil(hosted.pane.diffList, "押したコミットは開かない")
  }

  // MARK: - 足場

  /// remote の URL を書き換える（push し終えた後に、GitHub の remote に見せる）。
  private func setURL(_ url: String, of remote: String, _ repo: TempGitRepo) {
    XCTAssertTrue(repo.git(["remote", "set-url", remote, url]).isSuccess)
  }

  /// グラフのタブを出し、最新のコミット `latest` が取り消せるかまで分かった面。自動の fetch は止める。
  private func hostGraph(_ repo: TempGitRepo, latest: String) throws -> Hosted {
    let hosted = host(repo, showsPanel: false)
    showInJapanese(hosted.pane)
    var settings = SettingsLayer()
    settings[SettingKeys.scmAutoFetch] = false
    hosted.pane.settings = { EffectiveSettings(settings) }
    hosted.pane.switchScreen(.changes)
    hosted.pane.selectScmTab(.graph)
    let scm = hosted.scm
    pumpMain(
      until: {
        scm.tab == .graph && scm.graph?.commits.contains { $0.oid == latest } == true
          && scm.headPush?.commit == latest && !scm.headPushIsStale && !scm.isReadingGraph
          && !scm.unpushedJob.isRunning && !scm.remotesJob.isRunning
      }, "グラフと remote の読み込み")
    return hosted
  }

  /// グラフの列の、コミット `oid` の行を右クリックして出るメニュー。
  private func menu(
    _ hosted: Hosted, _ oid: String, file: StaticString = #filePath, line: UInt = #line
  ) throws -> NSMenu {
    let list = hosted.pane.scmGraphList.list
    pumpMain(until: { list.drawn.index[.commit(oid: oid)] != nil }, "行が描かれる")
    let row = try XCTUnwrap(list.drawn.index[.commit(oid: oid)], file: file, line: line)
    let point = NSPoint(x: 60, y: list.rect(ofRow: row).midY)
    return try XCTUnwrap(rightClick(list, at: point), "メニューが出る", file: file, line: line)
  }

  private func copiedHash(_ menu: NSMenu?) throws -> String? {
    try choose(.editorMenuCopyHash, in: try XCTUnwrap(menu, "メニューが出る"))
    return AppPasteboard.current.string(forType: .string)
  }
}
