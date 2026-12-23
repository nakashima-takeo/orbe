import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実際の窓での整形表示——アプリに 1 枚だけある面を、見えている連の文書が使い、移った先の本体に焦点が移る。
///
/// 壊れると何が起きるか。別のタブへ移ると、前のタブの文書が出るか、白いままになる。移った後のキーがどこにも届かない。
///
/// 重要: 実 NSWindow に WindowController を接続するため **libghostty ランタイムを起動する**（GhosttyKit 必須）。
@MainActor
final class RenderedWindowTests: OrbeTestCase {
  override func setUpWithError() throws {
    // 言語を選び終えた状態にし、焦点を握る初回の画面を出さない。
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    try FileManager.default.createSymbolicLink(
      at: try XCTUnwrap(BundledResources.root).appendingPathComponent("rendered-view"),
      withDestinationURL: root.appendingPathComponent("app/rendered-view", isDirectory: true))
  }

  /// フォルダ `names` ごとに、`<名前>.md` と、それを根に持つタブを 1 つずつ置いた窓。最初のタブをエディターで見せている。
  private func window(_ names: [String]) throws -> WindowController {
    let tabs = try names.map { name in
      let folder = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let text = (1...60).map { "\(name) の段落 \($0)\n" }.joined(separator: "\n")
      try text.write(
        to: folder.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
      return TabState(cwd: folder.path, agent: nil, explicitTitle: nil)
    }
    let state = WorkspaceState(
      name: "main", rootPath: TestScratch.caseDir.path, activeTab: 0, tabs: tabs)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0, workspaces: [state])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController()
    XCTAssertEqual(wc.presentedOverlay, .none, "前提: 初回の言語選択も案内も出ていない")
    wc.toggleEditorFace()
    return wc
  }

  private func file(_ name: String, _ type: String = "md") -> URL {
    TestScratch.caseDir.appendingPathComponent("\(name)/\(name).\(type)")
  }

  /// 見えている連の本体が、文書 `name` の整形表示で、焦点を持つことを確かめる。
  private func assertReads(
    _ name: String, _ wc: WindowController, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let view = try XCTUnwrap(wc.editorSurfaces.rendered, file: file, line: line)
    let pane = try XCTUnwrap(wc.activeTab).group.view.editor
    wc.window.contentView?.layoutSubtreeIfNeeded()
    view.waitShown(in: pane, file: file, line: line)
    XCTAssertTrue(view.isDescendant(of: pane), message, file: file, line: line)
    let text = try view.text()
    XCTAssertTrue(
      text.contains("\(name) の段落 1"), "\(message): \(text.prefix(40))", file: file, line: line)
    pumpMain(
      until: { wc.window.firstResponder === view.responder },
      "\(message)、焦点が本体に在る: \(String(describing: wc.window.firstResponder))",
      file: file, line: line)
  }

  func testEachTabShowsItsOwnDocumentAndTakesTheFocus() throws {
    let wc = try window(["one", "two"])
    let groups = wc.current.tabs.map(\.group)
    let view = try XCTUnwrap(wc.editorSurfaces.rendered)
    try groups[0].openFile(file("one"))
    try assertReads("one", wc, "1 つ目を開く")

    try groups[1].editor.open(file("two"), as: .pinned)
    try assertReads("one", wc, "隠れたタブが開いても、見えている文書は替わらない")

    let place = {
      groups[0].editor.activeDocument.map { groups[0].editor.documentStack(of: $0).place }
    }
    let start = place()
    try view.run("document.scrollingElement.scrollTop = 600")
    pumpMain(until: { place() != start }, "読んでいる所が届く")

    wc.select(1)
    wc.toggleEditorFace()
    try assertReads("two", wc, "2 つ目のタブへ移る")
    wc.toggleEditorFace()
    pumpMain(until: { !groups[1].view.isFading }, timeout: 2, "閉じるアニメーションが終わる")
    XCTAssertFalse(view.isVisible, "前提: 閉じたエディターの面は隠れている")
    let document = try XCTUnwrap(groups[1].editor.activeDocument)
    document.surface.selectedRange = NSRange(location: 0, length: 0)
    document.surface.placeView.perform(
      #selector(NSResponder.insertText(_:)), with: "閉じている間の字\n\n")
    wc.toggleEditorFace()
    try assertReads("two", wc, "エディターを閉じて開き直す")
    try view.wait(
      until: "return document.body.innerText.includes('閉じている間の字')", "閉じている間に変わった本文が出る")

    wc.select(0)
    wc.toggleEditorFace()
    try assertReads("one", wc, "1 つ目のタブへ戻る")
    let top = try XCTUnwrap(
      try view.run("return document.scrollingElement.scrollTop") as? Double)
    XCTAssertEqual(top, 600, accuracy: 30, "読んでいた所へ戻る")
  }

  func testMovingBetweenDocumentsAndScreensTakesTheFocusToTheRenderedBody() throws {
    let wc = try window(["one"])
    let tab = try XCTUnwrap(wc.activeTab)
    let pane = tab.group.view.editor
    let plain = file("one", "txt")
    try "字だけ\n".write(to: plain, atomically: true, encoding: .utf8)
    try tab.group.openFile(plain)
    wc.window.contentView?.layoutSubtreeIfNeeded()
    pumpMain(until: { wc.window.firstResponder === pane.focusTarget }, "前提: コード表示に焦点")

    try tab.group.openFile(file("one"))
    try assertReads("one", wc, "コード表示の文書から移る")
    pane.switchScreen(.changes)
    pane.switchScreen(.files)
    try assertReads("one", wc, "ほかの画面から戻る")
  }
}
