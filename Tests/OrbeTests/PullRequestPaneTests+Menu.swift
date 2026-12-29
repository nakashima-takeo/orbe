import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestPaneTests {
  private func menu(_ hosted: Hosted, _ id: PrRowID) throws -> NSMenu? {
    let list = hosted.pane.pullRequestList.list
    let row = try XCTUnwrap(hosted.pane.pullRequest.layout.index[id], "行 \(id) がある")
    let rect = list.rect(ofRow: row)
    return rightClick(list, at: NSPoint(x: 60, y: rect.minY + Theme.Layout.editorRow / 2))
  }

  private func framed(_ hosted: Hosted) -> [Int] {
    hosted.pane.pullRequestList.list.subviews.compactMap { $0 as? PrRowView }
      .filter { $0.isMenuTarget && !$0.isHidden }.compactMap(\.row)
  }

  private func copied(_ key: L10nKey, from menu: NSMenu) throws -> String? {
    try choose(key, in: menu)
    return AppPasteboard.current.string(forType: .string)
  }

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
