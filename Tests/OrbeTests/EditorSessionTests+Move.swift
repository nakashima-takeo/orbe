import Foundation
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 開いている文書の場所が、外で変わったとき。
///
/// 壊れると何が起きるか。名前の大文字と小文字だけを変えたファイルを開き直すと文書が 2 つになり、片方の保存がもう片方の編集を
/// 消す。フォルダを入れ替えても前の中身が見え続ける。消した worktree の場所に、保存がただのフォルダを作る。
extension EditorSessionTests {
  private func edit(_ document: EditorDocument) {
    document.surface.placeView.perform(Selector(("insertText:")), with: "x")
  }

  /// 名前の大文字と小文字だけが変わったファイルを開き直しても、文書は 1 つで、場所は新しい綴りになる。
  func testAFileRenamedOutsideOnlyInCaseStaysOneDocument() throws {
    try requireCaseInsensitiveVolume()
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let document = try session.open(try caseFile("note.txt", "a"), as: .pinned)
    let renamed = TestScratch.caseDir.appendingPathComponent("Note.txt")
    try FileManager.default.moveItem(at: document.url, to: renamed)

    XCTAssertTrue(try session.open(renamed, as: .pinned) === document)
    XCTAssertEqual(session.documents.map(\.url.lastPathComponent), ["Note.txt"])
  }

  /// フォルダごと入れ替わっても、中の文書は新しい中身になる。
  func testReplacingAFolderOutsideReloadsTheDocumentsInIt() throws {
    let root = TestScratch.caseDir
    for name in ["shown", "next"] {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(name), withIntermediateDirectories: false)
    }
    _ = try caseFile("next/a.txt", "next")
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let document = try session.open(try caseFile("shown/a.txt", "shown"), as: .pinned)

    try FileManager.default.moveItem(
      at: root.appendingPathComponent("shown"), to: root.appendingPathComponent("former"))
    try FileManager.default.moveItem(
      at: root.appendingPathComponent("next"), to: root.appendingPathComponent("shown"))
    pumpMain(until: { bodyText(document) == "next" }, "新しい中身になる")
  }

  /// 保存は、無くなった途中のフォルダを作り直す。文書の属する worktree が根ごと消えていれば、連の根の下でも作り直さずに失敗し、
  /// 未保存のまま残る。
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
