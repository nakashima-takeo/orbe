import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// エディターからの、ファイルとフォルダの改名とゴミ箱への移動。開いている文書は全 workspace の全連に在りうるので、どの連の文書も
/// 新しい場所に付いていき、未保存の編集を失わない。拒否したときと失敗したときは、ファイルも文書も元のまま。
///
/// 壊れると何が起きるか。改名した後の ⌘S が、前の名前のファイルを作り直す。ほかの workspace で開いている同じファイルが前の
/// 場所を指したまま残る。再起動すると、改名したファイルが開いた文書に戻らない。ゴミ箱に入れると、打ちかけの編集が黙って
/// 消える。シンボリックリンクを消したつもりで、リンク先が消える。
///
/// 重要: 実 NSWindow に WindowController を接続するため **libghostty ランタイムを起動する**（GhosttyKit 必須）。
@MainActor
final class WindowControllerFilesTests: OrbeTestCase {
  /// 根。
  private var dir: URL!

  override func setUpWithError() throws {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    dir = TestScratch.caseDir.appendingPathComponent("w", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  private var root: String { GitWorktreeRoot.root(of: dir.path) }

  /// 根を同じくするタブを 1 つずつ持つ workspace を、`editors`（連の保存された状態。nil なら無し）の数だけ持つウィンドウ。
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
    wc.workspaces[workspace].tabs[0].group.editor
  }

  /// 根の下のファイルの実体の URL（文書の場所と同じ綴り）。
  private func url(_ path: String) -> URL {
    dir.appendingPathComponent(path).resolvingSymlinksInPath()
  }

  /// 根の下に、中身が `one\n` のファイルを作る。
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

  // MARK: - 改名

  /// フォルダを改名すると、どの workspace の文書も新しい場所に移る——未保存の編集も仮の状態も残り、保存は新しい場所へ書く。
  /// まだ復元していない連の文書も、次の起動では新しい場所で開く。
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

    wc.flushSave()
    let saved = try XCTUnwrap(WorkspacePersistence.load()).workspaces[2].groups.first?.editor
    let (movedA, movedB) = (root + "/new/a.txt", root + "/new/b.txt")
    XCTAssertEqual(
      saved?.documents, .init(open: [movedA, movedB], active: movedA, preview: movedB))
  }

  /// 同じ名前の項目があれば、上書きせずに失敗する。大文字と小文字だけの変更は、同じ項目なので通る。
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

  /// 行き先に、外で消えたファイルの未保存の文書が開いていれば、改名しない——改名すると 1 つのファイルに文書が 2 つできる。未保存で
  /// なければ、その文書を閉じて改名する。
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

  /// シンボリックリンクは、改名もゴミ箱もリンクだけが対象。リンク先は、ファイルも開いている文書も動かない。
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

  // MARK: - ゴミ箱

  /// フォルダをゴミ箱に入れると、中の文書はどの workspace でも閉じる。未保存の文書は、移している間に編集したものも残り、保存すれば
  /// 元の場所に戻る。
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

  /// 書き込めないフォルダの中とロックされたファイルは、改名もゴミ箱も失敗し、ファイルも文書も元のまま残る。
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
    pumpMain(until: { !editor(wc).documents.contains { $0 === goes } }, "移せたものは閉じる")
    XCTAssertTrue(editor(wc).documents.elementsEqual([locked, inside], by: ===))
    XCTAssertEqual([inside, locked].map(\.url), [url("sealed/a.txt"), url("locked.txt")])
    XCTAssertEqual([try text("sealed/a.txt"), try text("locked.txt")], ["one\n", "one\n"])
  }

  // MARK: - ツリーから

  /// ツリーのメニューの「名前を変更」と「ゴミ箱に入れる」は、ウィンドウに届く——開いている文書が付いていき、閉じる。
  func testTheTreeReachesTheDocumentsThroughTheWindow() throws {
    let wc = launch()
    let document = try editor(wc).open(write("a.txt"), as: .pinned)
    wc.handleWindowCommand(.toggleEditorFace)
    let pane = try XCTUnwrap(wc.activeTab).group.view.editor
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
