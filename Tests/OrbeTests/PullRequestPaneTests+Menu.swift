import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR の画面の右クリックのメニュー——変更ファイルの行と、上のバーの PR の札。項目は、右クリックした時点の PR とファイルに効く。
///
/// 壊れると何が起きるか。メニューを開いている間にブランチが替わると、見ていない PR のファイルを確認済みにする。「確認済みに
/// する」が、確認済みのファイルでは確認済みを外す。手元に無いファイルに「ファイルを開く」が出る。右クリックしただけで、読んでいた差分が
/// 替わる。
extension PullRequestPaneTests {
  /// 変更ファイルの列の行 `id` を右クリックして出るメニュー（出なければ nil）。
  private func menu(_ hosted: Hosted, _ id: PrRowID) throws -> NSMenu? {
    let list = hosted.pane.pullRequestList.list
    let row = try XCTUnwrap(hosted.pane.pullRequest.layout.index[id], "行 \(id) がある")
    let rect = list.rect(ofRow: row)
    return rightClick(list, at: NSPoint(x: 60, y: rect.minY + Theme.Layout.editorRow / 2))
  }

  /// 枠の付いた行。
  private func framed(_ hosted: Hosted) -> [Int] {
    hosted.pane.pullRequestList.list.subviews.compactMap { $0 as? PrRowView }
      .filter { $0.isMenuTarget && !$0.isHidden }.compactMap(\.row)
  }

  /// `key` の項目がコピーする文字列。
  private func copied(_ key: L10nKey, from menu: NSMenu) throws -> String? {
    try choose(key, in: menu)
    return AppPasteboard.current.string(forType: .string)
  }

  /// 「ファイルを開く」は、手元に通常のファイルとして在るときだけ出る。フォルダと「概要」の行には出ない。右クリックでは、選択も
  /// 本体の差分も動かない。
  func testTheMenuOfAChangedFileActsOnThatFile() throws {
    gitHub.files = ["a.txt", "gone/b.swift", "module"]
    let root = try registeredRoot()
    try FileManager.default.createDirectory(
      atPath: root + "/module", withIntermediateDirectories: false)
    let hosted = host(root)
    showInJapanese(hosted.pane)
    shownWithRows(hosted)
    openDiff("gone/b.swift", hosted)
    var pages: [String] = []
    hosted.pane.onOpenURL = { pages.append($0.absoluteString) }
    let copying = [.editorMenuCopyPath, .editorMenuCopyRelativePath].map(title)
    let remote = [.editorPrMarkViewed, .editorPrOpenOnGitHub].map(title)

    let menu = try XCTUnwrap(menu(hosted, .file("a.txt")))
    XCTAssertEqual(
      groups(menu),
      [[.editorPrMarkViewed, .editorMenuOpenFile, .editorPrOpenOnGitHub].map(title), copying])
    let gone = try XCTUnwrap(self.menu(hosted, .file("gone/b.swift")))
    XCTAssertEqual(groups(gone), [remote, copying], "手元に無い")
    XCTAssertEqual(
      groups(try XCTUnwrap(self.menu(hosted, .file("module")))), [remote, copying],
      "手元ではフォルダ（サブモジュール）")
    XCTAssertNil(try self.menu(hosted, .folder("gone")))
    XCTAssertNil(try self.menu(hosted, .overview))
    XCTAssertEqual(hosted.pane.pullRequest.selection, .file("gone/b.swift"), "選択は動かない")
    XCTAssertEqual(hosted.pane.diff?.id.path, "gone/b.swift", "差分は動かない")

    XCTAssertEqual(try copied(.editorMenuCopyPath, from: gone), root + "/gone/b.swift")
    XCTAssertEqual(try copied(.editorMenuCopyRelativePath, from: gone), "gone/b.swift")
    try choose(.editorPrOpenOnGitHub, in: menu)
    // `#` の後は、GitHub のページがファイルの位置に付けている名前（`printf a.txt | shasum -a 256`）。
    XCTAssertEqual(
      pages,
      [
        "https://github.com/me/r/pull/9/files#diff-"
          + "18b7cb099a9ea3f50ba899b5ba81e0d377a5f3b16f8f6eeb8b3e58cd4692b993"
      ])
    try choose(.editorMenuOpenFile, in: menu)
    let session = hosted.tab.group.editor
    XCTAssertEqual(session.screen, .files)
    XCTAssertEqual(session.activeURL?.lastPathComponent, "a.txt")
    XCTAssertNil(session.previewURL, "普通の文書として開く")
  }

  /// 「確認済みにする」は切り替えではなく、メニューを開いている間に確認済みになっていれば何も変えない。
  func testMarkingAViewedFileAgainLeavesItViewed() throws {
    let hosted = host(try registeredRoot())
    showInJapanese(hosted.pane)
    shownWithRows(hosted)
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    let mark = try XCTUnwrap(menu(hosted, .file("b.swift")))
    for _ in 0..<2 {
      try choose(.editorPrMarkViewed, in: mark)
      XCTAssertTrue(state.isViewed("b.swift"))
    }

    let unmark = try XCTUnwrap(menu(hosted, .file("b.swift")))
    XCTAssertEqual(unmark.indexOfItem(withTitle: title(.editorPrMarkViewed)), -1)
    try choose(.editorPrUnmarkViewed, in: unmark)
    XCTAssertFalse(state.isViewed("b.swift"))
  }

  /// メニューを開いている間に今の PR が替わると、次の PR に同じパスの行があっても枠は付かず、項目は右クリックした PR に効く。
  func testTheMenuStaysWithThePullRequestItWasOpenedOn() throws {
    let hosted = host(try registeredRoot())
    showInJapanese(hosted.pane)
    shownWithRows(hosted)
    let panel = hosted.pane.pullRequest
    let list = hosted.pane.pullRequestList.list
    let previous = try XCTUnwrap(panel.state)
    let menu = try XCTUnwrap(menu(hosted, .file("b.swift")))
    menu.delegate?.menuWillOpen?(menu)
    XCTAssertEqual(framed(hosted), [try XCTUnwrap(panel.layout.index[.file("b.swift")])])
    let rows = list.rowCount

    gitHub.number = 10
    panel.refresh()
    pumpMain(
      until: {
        panel.state.map { $0 !== previous && $0.content != nil } ?? false
          && list.rowCount == rows && self.framed(hosted).isEmpty
      }, "次の PR の、同じ行の列に替わり、枠が外れる")
    let next = try XCTUnwrap(panel.state)
    try choose(.editorPrMarkViewed, in: menu)
    XCTAssertTrue(previous.isViewed("b.swift"))
    XCTAssertFalse(next.isViewed("b.swift"))
  }

  /// PR の札のメニューは札の上でだけ出て、右クリックした時点の PR のブランチ名と URL に効く。
  func testTheChipOffersTheMenuOfThePullRequest() throws {
    let hosted = host(try registeredRoot())
    showInJapanese(hosted.pane)
    shownWithRows(hosted)
    let bar = hosted.pane.barHost
    pumpMain(until: { hosted.pane.barChipFrames[.pullRequest] != nil }, "札の枠が測れる")
    let chip = try XCTUnwrap(hosted.pane.barChipFrames[.pullRequest])
    var pages: [String] = []
    hosted.pane.onOpenURL = { pages.append($0.absoluteString) }

    let menu = try XCTUnwrap(rightClick(bar, at: NSPoint(x: chip.midX, y: chip.midY)))
    XCTAssertEqual(
      groups(menu), [[.editorPrOpenOnGitHub, .editorMenuCopyBranchName, .linkCopy].map(title)])
    XCTAssertNil(rightClick(bar, at: NSPoint(x: chip.maxX + 10, y: chip.midY)), "札の外")

    let previous = try XCTUnwrap(hosted.pane.pullRequest.state)
    gitHub.number = 10
    hosted.pane.pullRequest.refresh()
    pumpMain(
      until: {
        hosted.pane.pullRequest.state.map { $0 !== previous && $0.content != nil } ?? false
      }, "次の PR に替わる")
    XCTAssertEqual(try copied(.editorMenuCopyBranchName, from: menu), "feat")
    XCTAssertEqual(try copied(.linkCopy, from: menu), "https://github.com/me/r/pull/9")
    try choose(.editorPrOpenOnGitHub, in: menu)
    XCTAssertEqual(pages, ["https://github.com/me/r/pull/9"])
  }
}
