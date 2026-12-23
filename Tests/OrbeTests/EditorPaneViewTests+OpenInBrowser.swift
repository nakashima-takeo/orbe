import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// HTML の文書を既定のブラウザで開くボタン——未保存なら保存してから開き、保存しなかったときは開かない。
///
/// 壊れると何が起きるか。ブラウザに編集前の内容が出る。上書きを取り消したのにブラウザが前に出る。上書きの確認の間に別の文書が
/// 本体に出ると、そちらのファイルが開く。ツリーで名前を変えた後に押すと、前のパスを探して何も開かない。
@MainActor
final class EditorPaneViewOpenInBrowserTests: OrbeTestCase {
  /// `url` を開いて 1 字打った面。タブは戻り値が持つ。
  private func hostUnsaved(_ url: URL) throws -> (tab: WorkspaceTab, page: EditorDocument) {
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    hostEditor(tab, width: 900)
    tab.group.editor.selectScreen(.files)
    let page = try tab.group.editor.open(url, as: .pinned)
    page.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "x")
    return (tab, page)
  }

  /// 確認のシートに応答する。
  private func answer(_ response: NSApplication.ModalResponse, in tab: WorkspaceTab) throws {
    let window = try XCTUnwrap(tab.group.view.window)
    window.endSheet(try XCTUnwrap(window.attachedSheet, "上書きの確認"), returnCode: response)
  }

  func testAnUnsavedPageIsSavedBeforeItOpens() throws {
    var opened: [String] = []
    DefaultBrowser.current = { file, _ in
      opened.append((try? String(contentsOf: file, encoding: .utf8)) ?? "読めない")
    }
    let (tab, page) = try hostUnsaved(try caseFile("a.html", "<p>本文</p>\n"))
    let pane = tab.group.view.editor
    XCTAssertEqual(pane.fileAction, .openInBrowser(saves: true), "保存することを示す")

    try pane.pressFileAction()
    XCTAssertEqual(opened, ["x<p>本文</p>\n"], "開くときには、打った字がファイルに在る")
    XCTAssertFalse(page.isDirty)
    XCTAssertEqual(pane.fileAction, .openInBrowser(saves: false))
  }

  /// 開くのは押したときの文書。確認の間に、エージェントの `open_file` が本体を別の文書に替えても変わらない。
  func testNothingOpensUnlessTheOverwriteIsChosen() throws {
    let url = try caseFile("a.html", "<p>本文</p>\n")
    let (tab, page) = try hostUnsaved(url)
    let pane = tab.group.view.editor
    try Data("<p>外の変更</p>\n".utf8).write(to: url)

    try pane.pressFileAction()
    try answer(.alertSecondButtonReturn, in: tab)
    XCTAssertEqual(TestIsolation.openedInBrowser, [], "取り消せば開かない")

    try pane.pressFileAction()
    try tab.group.editor.open(try caseFile("b.html", "<p>別の文書</p>\n"), as: .pinned)
    XCTAssertEqual(TestIsolation.openedInBrowser, [], "答えるまで開かない")
    try answer(.alertFirstButtonReturn, in: tab)
    XCTAssertEqual(TestIsolation.openedInBrowser, [page.url], "上書きすれば、押したときの文書が開く")
  }

  /// ツリーで名前を変えた後は、新しいパスのファイルが開く。上書きの確認を出した後に場所が替わっても、答えた時点のパスを開く。
  func testARenamedPageOpensAtItsNewPath() throws {
    let (tab, page) = try hostUnsaved(try caseFile("a.html", "<p>本文</p>\n"))
    let pane = tab.group.view.editor
    XCTAssertTrue(tab.group.rename(page.url, to: "b.html"))
    try pane.pressFileAction()
    XCTAssertEqual(TestIsolation.openedInBrowser.map(\.lastPathComponent), ["b.html"])

    page.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "y")
    try Data("<p>外の変更</p>\n".utf8).write(to: page.url)
    try pane.pressFileAction()
    XCTAssertTrue(tab.group.rename(page.url, to: "c.html"))
    try answer(.alertFirstButtonReturn, in: tab)
    XCTAssertEqual(TestIsolation.openedInBrowser.map(\.lastPathComponent), ["b.html", "c.html"])
    XCTAssertEqual(try String(contentsOf: page.url, encoding: .utf8), "xy<p>本文</p>\n")
  }

  func testAPageThatCannotBeSavedDoesNotOpen() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let (tab, page) = try hostUnsaved(try caseFile("folder/a.html", "<p>本文</p>\n"))
    let pane = tab.group.view.editor
    func allowWriting(_ isAllowed: Bool) throws {
      try FileManager.default.setAttributes(
        [.posixPermissions: isAllowed ? 0o755 : 0o555], ofItemAtPath: folder.path)
    }

    try allowWriting(false)
    try pane.pressFileAction()
    XCTAssertEqual(TestIsolation.openedInBrowser, [], "書けないフォルダのファイルは開かない")
    try allowWriting(true)
    try pane.pressFileAction()
    XCTAssertEqual(TestIsolation.openedInBrowser, [page.url], "書けるようになれば、保存して開く")
  }
}
