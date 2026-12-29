import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func testRenamingAFileShowsItsFormerPathAsRemoved() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    document.surface.placeView.perform(Selector(("insertText:")), with: "x")
    waitRows(try tab.group.editor.openDiff(id("a.txt", .workingTree)), "変更が出る") { !$0.isEmpty }

    XCTAssertTrue(tab.group.rename(repo.url("a.txt"), to: "b.txt"))
    let diff = try XCTUnwrap(tab.group.editor.diff(on: .changes))
    waitRows(diff, "全部の行が削除") { self.removedLines($0) == [0, 1, 2, 3, 4] }
    XCTAssertEqual(diff.id, id("a.txt", .workingTree))
    XCTAssertEqual(tab.group.editor.documents.map(\.url), [repo.url("b.txt")])
    XCTAssertTrue(document.isDirty)
  }

  func testRenamingAFileLeavesItsStagedDiff() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let (tab, _) = tab()
    _ = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    let diff = try tab.group.editor.openDiff(id("a.txt", .staged))
    waitRows(diff, "ステージした変更が出る") { self.removedLines($0) == [1] }

    XCTAssertTrue(tab.group.rename(repo.url("a.txt"), to: "b.txt"))
    pumpMain(
      until: { diff.files.status?.entries["a.txt"]?.unstaged == .deleted }, "改名が status に出る")
    nextTurn()
    XCTAssertTrue(tab.group.editor.diff(on: .changes) === diff)
    XCTAssertEqual(removedLines(try engine(diff.newSurface).rows), [1])
  }

  func testRenamingOnlyTheCaseOfAFolderKeepsTheDiffsInIt() throws {
    try requireCaseInsensitiveVolume()
    try repo.write("dir/f.txt", "one\ntwo\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "dir"]).isSuccess)
    try repo.write("dir/f.txt", "one\nTWO\n")
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("dir/f.txt", .workingTree))
    waitRows(diff, "変更が出る") { self.removedLines($0) == [1] }

    XCTAssertTrue(tab.group.rename(repo.url("dir"), to: "Dir"))
    XCTAssertTrue(tab.group.editor.diff(on: .changes) === diff)
    try repo.write("Dir/f.txt", "ONE\nTWO\n")
    waitRows(diff, "書き換えが出る") { self.removedLines($0) == [0, 1] }
    XCTAssertEqual(diff.document?.url, repo.url("Dir/f.txt"))
    try FileManager.default.removeItem(at: repo.url("Dir/f.txt"))
    pumpMain(until: { diff.document == nil }, "消したファイルの差分になる")
  }
}
