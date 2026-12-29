import Foundation
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension EditorSessionTests {
  private func edit(_ document: EditorDocument) {
    document.surface.placeView.perform(Selector(("insertText:")), with: "x")
  }

  func testAFileRenamedOutsideOnlyInCaseStaysOneDocument() throws {
    try requireCaseInsensitiveVolume()
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let document = try session.open(try caseFile("note.txt", "a"), as: .pinned)
    let renamed = TestScratch.caseDir.appendingPathComponent("Note.txt")
    try FileManager.default.moveItem(at: document.url, to: renamed)

    XCTAssertTrue(try session.open(renamed, as: .pinned) === document)
    XCTAssertEqual(session.documents.map(\.url.lastPathComponent), ["Note.txt"])
  }

  func testReplacingAFolderOutsideReloadsTheDocumentsInIt() throws {
    let repo = try TempGitRepo()
    try repo.write("shown/a.txt", "shown")
    try repo.write("next/a.txt", "next")
    let session = EditorSession(
      surfaces: EditorSurfaces(queriesRoot: nil), root: repo.root, defaultScreen: .files)
    let document = try session.open(repo.url("shown/a.txt"), as: .pinned)
    try repo.write("shown/a.txt", "changed")
    pumpMain(until: { bodyText(document) == "changed" }, "書き換えが届く")

    try FileManager.default.moveItem(at: repo.url("shown"), to: repo.url("former"))
    try FileManager.default.moveItem(at: repo.url("next"), to: repo.url("shown"))
    pumpMain(until: { bodyText(document) == "next" }, "新しい中身になる")
  }

  func testSavingRebuildsAFolderButNotARemovedWorktree() throws {
    let repo = try TempGitRepo()
    let worktree = repo.addWorktree("linked", branch: "linked")
    try repo.write("sub/a.txt", "a\n", in: worktree)
    let session = EditorSession(
      surfaces: EditorSurfaces(queriesRoot: nil), root: repo.root, defaultScreen: .files)
    let document = try session.open(repo.url("linked/sub/a.txt"), as: .pinned)
    pumpMain(until: { RootFiles.shared(for: worktree).repo != nil }, "worktree の根が分かる")

    edit(document)
    try FileManager.default.removeItem(atPath: worktree + "/sub")
    try session.saveEdited()
    XCTAssertEqual(try String(contentsOf: document.url, encoding: .utf8), "xa\n")

    edit(document)
    XCTAssertTrue(repo.git(["worktree", "remove", "--force", worktree]).isSuccess)
    XCTAssertThrowsError(try session.saveEdited())
    XCTAssertFalse(FileManager.default.fileExists(atPath: worktree))
    XCTAssertTrue(document.isDirty)
  }
}
