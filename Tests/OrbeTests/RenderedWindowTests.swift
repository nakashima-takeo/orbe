import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RenderedWindowTests: OrbeTestCase {
  override func setUpWithError() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    try bundleRenderedPage()
  }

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

  private func assertReads(
    _ name: String, _ wc: WindowController, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let view = try XCTUnwrap(wc.editorSurfaces.rendered, file: file, line: line)
    let pane = try wc.faces(of: XCTUnwrap(wc.activeTab).group).view.editor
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
    let faces = wc.current.tabs.map { wc.faces(of: $0.group) }
    let view = try XCTUnwrap(wc.editorSurfaces.rendered)
    try faces[0].openFile(file("one"))
    try assertReads("one", wc, "1 つ目を開く")

    try faces[1].editor.open(file("two"), as: .pinned)
    try assertReads("one", wc, "隠れたタブが開いても、見えている文書は替わらない")

    let place = {
      faces[0].editor.activeDocument.map { faces[0].editor.documentStack(of: $0).place }
    }
    let start = place()
    try view.run("document.scrollingElement.scrollTop = 600")
    pumpMain(until: { place() != start }, "読んでいる所が届く")

    wc.session.select(1)
    wc.toggleEditorFace()
    try assertReads("two", wc, "2 つ目のタブへ移る")
    wc.toggleEditorFace()
    pumpMain(until: { !faces[1].view.isFading }, timeout: 2, "閉じるアニメーションが終わる")
    XCTAssertFalse(view.isVisible, "前提: 閉じたエディターの面は隠れている")
    let document = try XCTUnwrap(faces[1].editor.activeDocument)
    document.surface.selectedRange = NSRange(location: 0, length: 0)
    document.surface.placeView.perform(
      #selector(NSResponder.insertText(_:)), with: "閉じている間の字\n\n")
    wc.toggleEditorFace()
    try assertReads("two", wc, "エディターを閉じて開き直す")
    try view.wait(
      until: "return document.body.innerText.includes('閉じている間の字')", "閉じている間に変わった本文が出る")

    wc.session.select(0)
    wc.toggleEditorFace()
    try assertReads("one", wc, "1 つ目のタブへ戻る")
    let top = try XCTUnwrap(
      try view.run("return document.scrollingElement.scrollTop") as? Double)
    XCTAssertEqual(top, 600, accuracy: 30, "読んでいた所へ戻る")
  }

  func testMovingBetweenDocumentsAndScreensTakesTheFocusToTheRenderedBody() throws {
    let wc = try window(["one"])
    let tab = try XCTUnwrap(wc.activeTab)
    let pane = wc.faces(of: tab.group).view.editor
    let plain = file("one", "txt")
    try "字だけ\n".write(to: plain, atomically: true, encoding: .utf8)
    try wc.faces(of: tab.group).openFile(plain)
    wc.window.contentView?.layoutSubtreeIfNeeded()
    pumpMain(until: { wc.window.firstResponder === pane.focusTarget }, "前提: コード表示に焦点")

    try wc.faces(of: tab.group).openFile(file("one"))
    try assertReads("one", wc, "コード表示の文書から移る")
    pane.switchScreen(.changes)
    pane.switchScreen(.files)
    try assertReads("one", wc, "ほかの画面から戻る")
  }
}
