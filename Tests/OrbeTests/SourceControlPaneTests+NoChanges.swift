import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SourceControlPaneTests {
  func testTheListKeepsTheFocusWhenTheChangesAreGone() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo)
    let scm = hosted.scm
    let list = hosted.pane.scmList.list
    pumpMain(until: { scm.changes.changes.count == 1 }, "変更の行")
    hosted.pane.popup.close(.escape)
    hosted.window.makeFirstResponder(list)
    XCTAssertTrue(hosted.window.firstResponder === list, "前提: 列にフォーカス")

    XCTAssertTrue(repo.git(["checkout", "--", "a.txt"]).isSuccess)
    pumpMain(until: { scm.count == 0 && scm.layout.items.count == 5 }, "すべての変更と両方の区分が「なし」")
    hosted.pane.layoutSubtreeIfNeeded()
    flush(hosted.window)
    nextTurn()
    XCTAssertTrue(hosted.window.firstResponder === list, "フォーカスは列に残る")
  }
}
