import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 差分を隠している間に版の本文が替わっても、見せ直した差分は、隠す前に読んでいた所に在る。
///
/// 壊れると何が起きるか: ステージ済みの差分を読んでいる途中で Files へ移り、その間に `git add` すると、Changes へ戻った
/// ときに差分が先頭へ戻る。
extension EditorDiffTests {
  func testAStagedDiffHiddenWhileTheIndexChangesComesBackAtTheRowBeingRead() throws {
    let lines = (0..<300).map { "line \($0)" }
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    var index = Array(lines[100..<150] + lines[250...])
    let stage = { (text: [String]) in
      try self.repo.write("long.txt", text.joined(separator: "\n") + "\n")
      XCTAssertTrue(self.repo.git(["add", "long.txt"]).isSuccess)
    }
    try stage(index)
    let (tab, _) = tab()
    let editor = tab.group.editor
    let pane = tab.group.view.editor
    let diff = try editor.openDiff(id("long.txt", .staged), keeping: nil)
    editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    pumpMain(until: { diff.placement == .placed && diff.newSurface != nil }, "最初の変更区間へ送る")
    let before = try engine(diff.newSurface)
    let top = RowPosition(line: 50, offset: -40)
    before.scroll(to: top)
    before.flush()
    XCTAssertEqual(before.viewport.top, top, "前提: 削除行の塊の途中を読む")

    editor.selectScreen(.files)
    pane.layoutSubtreeIfNeeded()
    XCTAssertNil(diff.presented, "前提: 差分を隠した")
    index.insert(contentsOf: ["x", "y", "z"], at: 10)
    try stage(index)
    editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    pumpMain(until: { diff.newSurface !== before && diff.carried == nil }, "見せ直すと面が作り直される")
    let after = try engine(diff.newSurface)
    after.flush()
    XCTAssertEqual(
      after.viewport.top, RowPosition(line: 53, offset: -40), "隠す前に読んでいた HEAD の行が上端に在る")
  }
}
