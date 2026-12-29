import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WorkspaceCreateCaretTests: OrbeTestCase {
  private func openCreateForm() throws -> (WindowController, WorkspaceCreateModel) {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController()
    wc.showWorkspaceCreate(name: nil)
    awaitCaretAtEnd(wc, of: "~")
    nextTurn()
    return (wc, try XCTUnwrap(wc.model.workspaceCreate))
  }

  private func awaitCaretAtEnd(_ wc: WindowController, of text: String) {
    waitUntil {
      guard let editor = wc.window.firstResponder as? NSTextView else { return false }
      return editor.string == text
        && editor.selectedRange() == NSRange(location: text.utf16.count, length: 0)
    }
  }

  private func tab(_ wc: WindowController, shift: Bool = false) {
    let characters = shift ? "\u{19}" : "\t"
    guard
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: wc.window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: 48)
    else { return XCTFail("キーイベントを作れない") }
    deliverKeyDown(event, to: wc.window)
    flush(wc.window)
  }

  private func editing(
    _ wc: WindowController, file: StaticString = #filePath, line: UInt = #line
  ) throws -> (text: String, selection: NSRange) {
    let editor = try XCTUnwrap(
      wc.window.firstResponder as? NSTextView, "入力欄に focus がある", file: file, line: line)
    return (editor.string, editor.selectedRange())
  }

  private func assertCaretAtEnd(
    _ wc: WindowController, of text: String, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let state = try editing(wc, file: file, line: line)
    XCTAssertEqual(state.text, text, message, file: file, line: line)
    XCTAssertEqual(
      state.selection, NSRange(location: text.utf16.count, length: 0), message, file: file,
      line: line)
  }

  private func assertAllSelected(
    _ wc: WindowController, of text: String, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let state = try editing(wc, file: file, line: line)
    XCTAssertEqual(state.text, text, message, file: file, line: line)
    XCTAssertEqual(
      state.selection, NSRange(location: 0, length: text.utf16.count), message, file: file,
      line: line)
  }

  func testFolderFieldsCaretOnOpenAndTabCycle() throws {
    let (wc, model) = try openCreateForm()
    try assertCaretAtEnd(wc, of: "~", "開いた直後のパス欄は全選択せず末尾")

    tab(wc)
    try assertAllSelected(wc, of: model.curName, "⇥ で入った名前欄は全選択")
    tab(wc)
    try assertCaretAtEnd(wc, of: "~", "⇥ で巡って戻ったパス欄は末尾")
    tab(wc)
    tab(wc, shift: true)
    try assertCaretAtEnd(wc, of: "~", "名前欄から ⇧⇥ で戻ったパス欄は末尾")
    tab(wc, shift: true)
    try assertAllSelected(wc, of: model.curName, "パス欄から ⇧⇥ で入った名前欄は全選択")
  }

  func testAcceptingSuggestionPutsCaretAtEndOfTheNewPath() throws {
    let (wc, model) = try openCreateForm()
    model.suggestions = [FolderSuggestion(name: "tmp", fullPath: "/private/tmp", isRepo: false)]
    tab(wc)
    XCTAssertEqual(model.path, "/private/tmp", "前提: ⇥ で候補を確定した")
    awaitCaretAtEnd(wc, of: "/private/tmp")
    try assertCaretAtEnd(wc, of: "/private/tmp", "確定したパスの末尾")
  }

  func testCloneFieldsCaretOnSourceSwitchAndTabCycle() throws {
    let (wc, model) = try openCreateForm()
    model.setCloneDir("~/src")
    model.setCloneURL("https://github.com/you/repo.git")
    model.setSource(.clone)
    awaitCaretAtEnd(wc, of: "https://github.com/you/repo.git")
    try assertCaretAtEnd(wc, of: "https://github.com/you/repo.git", "切替で入った URL 欄は末尾")

    tab(wc)
    try assertCaretAtEnd(wc, of: "~/src", "⇥ で入った clone 先欄は末尾")
    tab(wc)
    try assertAllSelected(wc, of: "repo", "⇥ で入った名前欄は全選択")
    tab(wc)
    try assertCaretAtEnd(wc, of: "https://github.com/you/repo.git", "⇥ で巡って戻った URL 欄は末尾")
    tab(wc, shift: true)
    try assertAllSelected(wc, of: "repo", "⇧⇥ で入った名前欄は全選択")
    tab(wc, shift: true)
    try assertCaretAtEnd(wc, of: "~/src", "⇧⇥ で入った clone 先欄は末尾")

    model.setSource(.folder)
    awaitCaretAtEnd(wc, of: "~")
    try assertCaretAtEnd(wc, of: "~", "folder に戻したパス欄は末尾")
  }
}
