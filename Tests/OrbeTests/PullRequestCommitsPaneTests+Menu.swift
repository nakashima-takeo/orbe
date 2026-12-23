import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR のコミットの行と、PR の画面の差分の右クリックのメニュー。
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

  /// 「変更ファイル」タブでも「コミット」タブでも、差分の本文では編集の項目だけが出て、ファイルの見出しでは何も出ない。
  func testDiffsInBothTabsOfferOnlyTheEditingItems() throws {
    let repo = try TempGitRepo()
    gitHub.base = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    let commit = try commitFile(repo, path: "f.txt", content: "f\n", message: "f")
    gitHub.head = commit
    gitHub.files = ["f.txt"]
    gitHub.commits = [.init(oid: commit, headline: "f", author: "alice")]
    let hosted = host(repo)
    showInJapanese(hosted.pane)

    for (tab, slot) in [(PrPanel.Tab.files, DiffSlot.pullRequest), (.commits, .pullRequestCommit)] {
      hosted.panel.onSelectTab(tab)
      pumpMain(
        until: {
          guard let list = hosted.pane.diffList, let key = list.files.first else { return false }
          return key.kind.slot == slot && list.diff(of: key)?.isCaughtUp == true
        }, "\(tab) の差分")
      let list = try XCTUnwrap(hosted.pane.diffList)
      let body = try XCTUnwrap(rightClickFirstLine(list), "\(tab) の本文")
      XCTAssertEqual(
        groups(body), [[.menuCut, .menuCopy, .menuPaste].map(title)], "\(tab) の本文")
      XCTAssertNil(try rightClickHeader(list), "\(tab) の見出し")
    }
  }

  /// 先頭のファイルの差分の、本文の 1 行目を右クリックして出るメニュー（出なければ nil）。
  private func rightClickFirstLine(_ list: EditorDiffList) throws -> NSMenu? {
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.place.view.pasteboard = AppPasteboard.current
    stack.place.flush()
    let key = try XCTUnwrap(list.files.first)
    let surface = try XCTUnwrap(list.diff(of: key)?.newSurface as? MetalTextSurface)
    let top = CGFloat(surface.rows.y(ofLine: 0) - surface.scrollPosition.y)
    let point = surface.viewRect(
      CGRect(
        x: surface.surfaceLayout.text.minX + 2,
        y: surface.topInset + top + surface.config.lineHeight / 2, width: 0, height: 0)
    ).origin
    return rightClick(stack.place.view, at: point)
  }

  /// 先頭のファイルの見出しのパスを右クリックして出るメニュー（出なければ nil）。
  private func rightClickHeader(_ list: EditorDiffList) throws -> NSMenu? {
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let header = try XCTUnwrap(list.header(of: try XCTUnwrap(list.files.first)))
    let frame = try XCTUnwrap(
      stack.buttonFrame(of: AnyHashable(DiffHeaderControl.path), in: header))
    return rightClick(stack.place.view, at: NSPoint(x: frame.midX, y: frame.midY))
  }
}
