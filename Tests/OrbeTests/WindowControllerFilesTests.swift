import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WindowControllerFilesTests: OrbeTestCase {
  private var dir: URL!

  override func setUpWithError() throws {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    dir = TestScratch.caseDir.appendingPathComponent("w", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  private var root: String { GitWorktreeRoot.root(of: dir.path) }

  private func launch(_ editors: [EditorState?] = [nil]) -> WindowController {
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: editors.enumerated().map { index, editor in
          WorkspaceState(
            name: "w\(index)", rootPath: dir.path, activeTab: 0,
            tabs: [TabState(cwd: dir.path, agent: nil, explicitTitle: nil)],
            groups: editor.map { [GroupState(root: root, editor: $0)] } ?? [])
        }))
    return WindowController()
  }

  private func editor(_ wc: WindowController, _ workspace: Int = 0) -> EditorSession {
    wc.faces(of: wc.workspaces[workspace].tabs[0].group).editor
  }

  private func url(_ path: String) -> URL {
    dir.appendingPathComponent(path).resolvingSymlinksInPath()
  }

  @discardableResult
  private func write(_ path: String) throws -> URL {
    let file = dir.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("one\n".utf8).write(to: file)
    return url(path)
  }

  private func text(_ path: String) throws -> String {
    try String(contentsOf: url(path), encoding: .utf8)
  }

  private func exists(_ path: String) -> Bool {
    FileManager.default.fileExists(atPath: dir.path + "/" + path)
  }

  private func edit(_ document: EditorDocument) {
    document.surface.placeView.perform(Selector(("insertText:")), with: "x")
  }

  private func rename(_ path: String, to name: String, in wc: WindowController) -> Bool {
    wc.rename(PathMove(renaming: dir.path + "/" + path, to: name))
  }

  func testRenamingAFolderMovesTheDocumentsOfEveryWorkspace() throws {
    let a = try write("old/a.txt")
    let b = try write("old/b.txt")
    let wc = launch([
      nil, nil,
      EditorState(documents: .init(open: [a.path, b.path], active: a.path, preview: b.path)),
    ])
    let edited = try editor(wc).open(a, as: .pinned)
    edit(edited)
    let temporary = try editor(wc).open(b, as: .preview)
    let other = try editor(wc, 1).open(a, as: .pinned)

    XCTAssertTrue(rename("old", to: "new", in: wc))
    XCTAssertTrue(editor(wc).documents.elementsEqual([temporary, edited], by: ===))
    XCTAssertTrue(editor(wc).preview === temporary)
    XCTAssertEqual(
      [temporary, edited, other].map(\.url), [url("new/b.txt"), url("new/a.txt"), url("new/a.txt")])
    try edited.save()
    XCTAssertEqual(try text("new/a.txt"), "xone\n")
    XCTAssertFalse(exists("old"))

    wc.session.flushSave()
    let saved = try XCTUnwrap(WorkspacePersistence.load()).workspaces[2].groups.first?.editor
    let (movedA, movedB) = (root + "/new/a.txt", root + "/new/b.txt")
    XCTAssertEqual(
      saved?.documents, .init(open: [movedA, movedB], active: movedA, preview: movedB))
  }

  func testRenamingNeverOverwritesButMayChangeOnlyTheCase() throws {
    let a = try write("a.txt")
    try Data("two\n".utf8).write(to: write("b.txt"))
    let wc = launch()
    let document = try editor(wc).open(a, as: .pinned)

    XCTAssertFalse(rename("a.txt", to: "b.txt", in: wc))
    XCTAssertEqual(document.url, a)
    XCTAssertEqual([try text("a.txt"), try text("b.txt")], ["one\n", "two\n"])

    XCTAssertTrue(rename("a.txt", to: "A.txt", in: wc))
    XCTAssertEqual(document.url.lastPathComponent, "A.txt")
    XCTAssertEqual(
      Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), ["A.txt", "b.txt"])
  }

  func testAnUnsavedDocumentAtTheDestinationRefusesTheRename() throws {
    let wc = launch()
    let document = try editor(wc).open(write("a.txt"), as: .pinned)
    let gone = try editor(wc).open(write("gone.txt"), as: .pinned)
    edit(gone)
    try FileManager.default.removeItem(at: gone.url)

    XCTAssertFalse(rename("a.txt", to: "gone.txt", in: wc))
    XCTAssertTrue(exists("a.txt"))
    XCTAssertEqual(document.url, url("a.txt"))

    try XCTUnwrap(gone.surface.placeView.undoManager).undo()
    pumpMain(until: { !gone.isDirty }, "未保存でなくなる")
    XCTAssertTrue(rename("a.txt", to: "gone.txt", in: wc))
    XCTAssertTrue(editor(wc).documents.elementsEqual([document], by: ===))
    XCTAssertEqual(document.url, url("gone.txt"))
  }

  func testASymbolicLinkIsMovedWithoutItsTarget() throws {
    let target = try write("target.txt")
    let link = dir.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let wc = launch()
    let document = try editor(wc).open(link, as: .pinned)

    XCTAssertTrue(rename("link.txt", to: "alias.txt", in: wc))
    let alias = dir.path + "/alias.txt"
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: alias), target.path)
    XCTAssertEqual(document.url, target)

    wc.moveToTrash(URL(fileURLWithPath: alias))
    pumpMain(
      until: { (try? FileManager.default.destinationOfSymbolicLink(atPath: alias)) == nil },
      "リンクが無くなる")
    XCTAssertTrue(exists("target.txt"))
  }

  func testMovingAFolderToTheTrashClosesOnlyTheSavedDocuments() throws {
    let wc = launch([nil, nil])
    let saved = try write("box/saved.txt")
    _ = try editor(wc).open(saved, as: .pinned)
    _ = try editor(wc, 1).open(saved, as: .pinned)
    let unsaved = try editor(wc).open(write("box/unsaved.txt"), as: .pinned)
    let late = try editor(wc).open(write("box/late.txt"), as: .pinned)
    edit(unsaved)

    wc.moveToTrash(dir.appendingPathComponent("box"))
    edit(late)
    pumpMain(until: { editor(wc, 1).documents.isEmpty }, "閉じる")
    XCTAssertTrue(editor(wc).documents.elementsEqual([late, unsaved], by: ===))
    XCTAssertFalse(exists("box"))
    let trash = try XCTUnwrap(Trash.directoryOverride)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: trash.appendingPathComponent("box/saved.txt").path))

    try unsaved.save()
    XCTAssertEqual(try text("box/unsaved.txt"), "xone\n")
  }

  func testWhatCannotBeMovedStaysWithItsDocument() throws {
    let wc = launch()
    let inside = try editor(wc).open(write("sealed/a.txt"), as: .pinned)
    let locked = try editor(wc).open(write("locked.txt"), as: .pinned)
    let goes = try editor(wc).open(write("goes.txt"), as: .pinned)
    let manager = FileManager.default
    let sealed = url("sealed").path
    addTeardownBlock {
      try manager.setAttributes([.immutable: false], ofItemAtPath: locked.url.path)
    }
    try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sealed)
    try manager.setAttributes([.immutable: true], ofItemAtPath: locked.url.path)

    for (document, path) in [(inside, "sealed/a.txt"), (locked, "locked.txt")] {
      XCTAssertFalse(rename(path, to: "b.txt", in: wc), path)
      wc.moveToTrash(document.url)
    }
    wc.moveToTrash(goes.url)
    pumpMain(
      until: { !editor(wc).documents.contains { $0 === goes } && TestIsolation.beepCount == 2 },
      "移動した文書を閉じる処理と移動失敗 2 件の警告音")
    XCTAssertTrue(editor(wc).documents.elementsEqual([locked, inside], by: ===))
    XCTAssertEqual([inside, locked].map(\.url), [url("sealed/a.txt"), url("locked.txt")])
    XCTAssertEqual([try text("sealed/a.txt"), try text("locked.txt")], ["one\n", "one\n"])
  }

  func testTheTreeReachesTheDocumentsThroughTheWindow() throws {
    let wc = launch()
    let document = try editor(wc).open(write("a.txt"), as: .pinned)
    wc.handleWindowCommand(.toggleEditorFace)
    let pane = try wc.faces(of: XCTUnwrap(wc.activeTab).group).view.editor
    pumpMain(until: { pane.tree.rows.map(\.name) == ["a.txt"] }, "行が出る")
    pane.tree.reveal(document.url)
    flush(wc.window)

    try choose(
      .editorMenuRename, in: try XCTUnwrap(rightClick(pane.sideHost, at: treeRowPoint(0))))
    let field = try inputField(pane, in: wc.window)
    field.insertText("b", replacementRange: field.selectedRange())
    field.keyDown(with: .key("\r", []))
    XCTAssertEqual(pane.tree.rows.map(\.name), ["b.txt"])
    XCTAssertEqual(document.url, url("b.txt"))

    flush(wc.window)
    try choose(
      .editorMenuMoveToTrash, in: try XCTUnwrap(rightClick(pane.sideHost, at: treeRowPoint(0))))
    pumpMain(until: { editor(wc).documents.isEmpty }, "閉じる")
    XCTAssertTrue(pane.tree.rows.isEmpty)
    XCTAssertNil(pane.tree.selection)
  }
}
