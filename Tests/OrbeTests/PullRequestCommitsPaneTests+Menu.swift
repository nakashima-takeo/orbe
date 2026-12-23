import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR のコミットの行の右クリックのメニュー。
extension PullRequestCommitsPaneTests {
  /// PR のコミットは PR のリポジトリのページを開ける。手元で未 push の最新のコミットでも、取り消しは出ない。
  func testPullRequestCommitsOpenTheirPageAndAreNeverUndone() throws {
    let repo = try TempGitRepo()
    gitHub.base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let commit = try commitFile(repo, path: "f.txt", content: "f\n", message: "f")
    gitHub.head = commit
    gitHub.files = ["f.txt"]
    gitHub.commits = [.init(oid: commit, headline: "f", author: "alice")]
    let hosted = host(repo)
    showInJapanese(hosted.pane)
    let scm = hosted.pane.scm
    hosted.pane.switchScreen(.changes)
    pumpMain(until: { scm.commitState.canUndo }, "Changes の画面の読み込み")
    hosted.pane.switchScreen(.pullRequest)
    hosted.panel.onSelectTab(.commits)
    let list = hosted.pane.pullRequestCommitList.list
    pumpMain(until: { list.drawn.index[.commit(oid: commit)] != nil }, "コミットの行")
    let row = try XCTUnwrap(list.drawn.index[.commit(oid: commit)])
    XCTAssertTrue(scm.commitState.canUndo, "前提: Changes の画面では取り消せる")
    let menu = try XCTUnwrap(
      rightClick(list, at: NSPoint(x: 60, y: list.rect(ofRow: row).midY)), "メニューが出る")

    XCTAssertEqual(
      groups(menu),
      [[.editorPrOpenOnGitHub, .editorMenuCopyHash, .editorMenuCopyMessage].map(title)])
    var opened: [URL] = []
    hosted.pane.onOpenURL = { opened.append($0) }
    try choose(.editorPrOpenOnGitHub, in: menu)
    XCTAssertEqual(opened.map(\.absoluteString), ["https://github.com/me/r/commit/\(commit)"])
  }
}
