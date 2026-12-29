import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SourceControlPaneTests: OrbeTestCase {
  struct Hosted {
    let repo: TempGitRepo
    let tab: WorkspaceTab
    let pane: EditorPaneView
    let window: NSWindow
    @MainActor var scm: ScmPanel { pane.scm }
  }

  func testDiscardingTrackedChangesWaitsForTheConfirmation() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("n.txt", "new\n")
    let hosted = host(repo)
    let confirm = hosted.pane.confirm
    pumpMain(until: { hosted.scm.changes.changes.count == 2 }, "変更の行")
    let untracked = repo.dir.appendingPathComponent("n.txt").path

    XCTAssertNotNil(
      hosted.scm.press(try row(hosted, .changes, "n.txt"), .discard, in: hosted.scm.layout),
      "未追跡だけなら次の行を留める")
    XCTAssertFalse(confirm.isShown, "未追跡だけなら確かめない")
    pumpMain(
      until: {
        hosted.scm.control.operations.isEmpty && !FileManager.default.fileExists(atPath: untracked)
      },
      "ゴミ箱へ")

    hosted.scm.press(try row(hosted, .changes, "a.txt"), .discard, in: hosted.scm.layout)
    XCTAssertTrue(confirm.isShown, "追跡中なら確かめる")
    let responder = try XCTUnwrap(hosted.window.firstResponder)
    responder.keyDown(with: .key("\r", []))
    XCTAssertTrue(confirm.isShown, "↵ では確定しない")
    responder.keyDown(with: .key("\u{1b}", []))
    XCTAssertFalse(confirm.isShown, "esc で閉じる")
    XCTAssertTrue(hosted.scm.control.operations.isEmpty, "キャンセルでは捨て始めない")

    hosted.scm.press(try row(hosted, .changes, "a.txt"), .discard, in: hosted.scm.layout)
    XCTAssertTrue(hosted.scm.control.operations.isEmpty, "確かめるまで捨て始めない")
    confirm.confirm()
    pumpMain(
      until: { (try? String(contentsOf: repo.url("a.txt"), encoding: .utf8)) == "one\n" },
      "破棄を押すと index の版へ戻る")
  }

  func testCommittingRightAfterDiscardingAnUntrackedRowTakesTheRest() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("n.txt", "new\n")
    let hosted = host(repo)
    let scm = hosted.scm
    pumpMain(until: { scm.changes.staged.isEmpty && scm.changes.changes.count == 2 }, "変更の行")

    scm.press(try row(hosted, .changes, "n.txt"), .discard, in: scm.layout)
    scm.control.message = "rest"
    scm.commitSnapshot().commit()
    pumpMain(until: { scm.control.operations.isEmpty }, timeout: 20, "破棄とコミット")
    XCTAssertNil(scm.control.failure)
    XCTAssertEqual(repo.git(["show", "--name-only", "--format=", "HEAD"]).stdoutText, "a.txt\n")
    XCTAssertEqual(repo.git(["status", "--porcelain"]).stdoutText, "")
  }

  func testCommandReturnInTheMessageCommitsAndPushes() throws {
    let repo = try TempGitRepo()
    repo.addOrigin()
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "unpushed"]).isSuccess)
    let origin = repo.git(["rev-parse", "origin/main"]).stdoutText
    let hosted = host(repo)
    let scm = hosted.scm
    pumpMain(until: { self.messageFieldHasFocus(hosted) }, "メッセージ欄に焦点")
    pumpMain(
      until: { scm.syncState?.action == .sync(GitStatus.Divergence(ahead: 1, behind: 0)) },
      "前提: 同期のボタンに先行 1")
    let commandReturn = NSEvent.key("\r")

    scm.control.message = "typed"
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: commandReturn))
    XCTAssertTrue(scm.control.operations.isEmpty, "同期しない")
    XCTAssertEqual(repo.git(["rev-parse", "origin/main"]).stdoutText, origin)

    try repo.write("c.txt", "c\n")
    XCTAssertTrue(repo.git(["add", "c.txt"]).isSuccess)
    pumpMain(until: { scm.commitState.canCommitAndPush }, "ステージ済みができる")
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: commandReturn))
    pumpMain(until: { scm.control.operations.isEmpty }, timeout: 20, "コミットしてプッシュ")
    XCTAssertEqual(repo.git(["log", "-1", "--format=%s"]).stdoutText, "typed\n")
    XCTAssertEqual(
      repo.git(["rev-parse", "origin/main"]).stdoutText, repo.head() + "\n", "push する")
  }

  func testReturnInTheMessageCommitsAndModifiedReturnsInsertANewline() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo)
    let scm = hosted.scm
    pumpMain(until: { scm.changes.changes.count == 1 }, "変更の行")
    let field = try type("subject", in: hosted)

    for flags in [.shift, .option, .control] as [NSEvent.ModifierFlags] {
      field.keyDown(with: .key("\r", flags))
    }
    field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(field.string, "subject\n\n\n\n")
    XCTAssertTrue(scm.control.operations.isEmpty, "改行ではコミットしない")
    field.insertText(
      "body", replacementRange: NSRange(location: field.string.utf16.count, length: 0))
    pumpMain(until: { scm.control.message == "subject\n\n\n\nbody" }, "打った文が欄の外へ届く")

    field.keyDown(with: .key("\r", []))
    XCTAssertEqual(scm.control.message, "subject\n\n\n\nbody", "↵ は改行を入れない")
    pumpMain(
      until: { scm.control.operations.isEmpty && scm.control.message.isEmpty }, timeout: 20,
      "コミット")
    XCTAssertEqual(repo.git(["log", "-1", "--format=%s"]).stdoutText, "subject\n")
    XCTAssertTrue(repo.git(["log", "-1", "--format=%b"]).stdoutText.contains("body"))

    hosted.pane.commitPopup.open()
    pumpMain(
      until: { self.messageField(in: hosted.pane).map { $0 !== field } ?? false }, "開き直した欄")
    let reopened = try XCTUnwrap(messageField(in: hosted.pane))
    reopened.keyDown(with: .key("\r", []))
    XCTAssertEqual(reopened.string, "", "押せなければ改行も入れない")
    XCTAssertTrue(scm.control.operations.isEmpty)
  }

  func testAnOutsideChangeOfTheMessageDiscardsTheFieldsUndo() throws {
    let hosted = host(try TempGitRepo())
    let text = try type("typed message", in: hosted)

    hosted.scm.control.message = ""
    pumpMain(until: { text.string.isEmpty }, "外の変化が欄に届く")
    XCTAssertEqual(text.undoManager?.canUndo, false)
    text.undoManager?.undo()
    XCTAssertEqual(text.string, "")
  }

  func testUndoInTheMessageAfterChangingTheRootLeavesThePreviousRootsMessage() throws {
    let hosted = host(try TempGitRepo())
    let old = try type("typed message", in: hosted)
    let previous = hosted.scm.control
    let other = try TempGitRepo(name: "orbe-scm-pane-other")

    hosted.tab.group.rekey(other.root)
    pumpMain(until: { hosted.scm.control !== previous }, "新しい根のパネル")
    hosted.pane.commitPopup.open()
    pumpMain(
      until: { self.messageField(in: hosted.pane).map { $0 !== old } ?? false }, "新しい根の欄")
    let new = try type("new", in: hosted)
    XCTAssertTrue(undo(in: hosted))
    XCTAssertEqual(new.string, "")
    XCTAssertEqual(hosted.scm.control.message, "")
    _ = undo(in: hosted)
    XCTAssertEqual(previous.message, "typed message", "新しい欄に戻すものが無ければ何も戻さない")
  }

  func testUndoInAReopenedMessageKeepsWhatAnotherWindowTyped() throws {
    let repo = try TempGitRepo()
    let first = host(repo)
    let second = host(repo, showsPanel: false)
    _ = try type("first", in: first)
    first.pane.switchScreen(.files)
    pumpMain(until: { self.messageField(in: first.pane) == nil }, "閉じたポップアップの欄が外れる")

    second.pane.switchScreen(.changes)
    second.pane.commitPopup.open()
    _ = try type(" more", in: second)
    first.pane.switchScreen(.changes)
    first.pane.commitPopup.open()
    pumpMain(until: { self.messageField(in: first.pane)?.string == "first more" }, "開き直した欄")
    first.window.makeFirstResponder(try XCTUnwrap(messageField(in: first.pane)))
    _ = undo(in: first)
    XCTAssertEqual(first.scm.control.message, "first more")
    XCTAssertEqual(messageField(in: first.pane)?.string, "first more")
  }

  func testTheCountFollowsTheStatusWhileThePanelIsNotShown() throws {
    let repo = try TempGitRepo()
    let hosted = host(repo, showsPanel: false)
    try repo.write("a.txt", "edited\n")
    pumpMain(until: { hosted.scm.count == 1 }, "編集で 1")
    try repo.write("n.txt", "new\n")
    pumpMain(until: { hosted.scm.count == 2 }, "未追跡を足して 2")
    XCTAssertTrue(hosted.scm.layout.items.isEmpty, "行は組まない")
    XCTAssertNil(hosted.scm.graph, "グラフは読まない")
  }

  func testAfterChangingTheRootTheListShowsAndOpensTheNewRootsRows() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let other = try TempGitRepo(name: "orbe-scm-pane-other")
    try other.write("m.txt", "new\n")
    let hosted = host(repo)
    pumpMain(until: { hosted.scm.changes.changes.map(\.path) == ["a.txt"] }, "前の根の行")

    hosted.tab.group.rekey(other.root)
    pumpMain(until: { hosted.scm.changes.changes.map(\.path) == ["m.txt"] }, "新しい根の行")
    let row = try row(hosted, .changes, "m.txt")
    pumpMain(until: { self.slot(row, in: hosted.pane) != nil }, timeout: 3, "載っている列に新しい根の行")
    let slot = try XCTUnwrap(slot(row, in: hosted.pane))
    let list = try XCTUnwrap(slot.superview)
    list.mouseDown(
      with: NSEvent.mouseEvent(
        with: .leftMouseDown, location: list.convert(NSPoint(x: 40, y: slot.frame.midY), to: nil),
        modifierFlags: [], timestamp: 0, windowNumber: hosted.window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1)!)
    XCTAssertEqual(
      hosted.tab.group.editor.diff(on: .changes)?.id,
      EditorDiff.Key(root: other.root, path: "m.txt", kind: .workingTree))
  }

  func messageField(in view: NSView) -> MessageTextView? {
    (view as? MessageTextView) ?? view.subviews.lazy.compactMap(messageField(in:)).first
  }

  func messageFieldHasFocus(_ hosted: Hosted) -> Bool {
    guard let field = messageField(in: hosted.pane) else { return false }
    return hosted.window.firstResponder === field
  }

  @discardableResult
  func type(_ text: String, in hosted: Hosted) throws -> MessageTextView {
    pumpMain(until: { self.messageField(in: hosted.pane) != nil }, "メッセージ欄")
    let field = try XCTUnwrap(messageField(in: hosted.pane))
    hosted.window.makeFirstResponder(field)
    let expected = field.string + text
    field.insertText(text, replacementRange: NSRange(location: field.string.utf16.count, length: 0))
    pumpMain(until: { hosted.scm.control.message == expected }, "打った文が欄の外へ届く")
    return field
  }

  private func undo(in hosted: Hosted) -> Bool {
    hosted.window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) ?? false
  }

  func slot(_ row: Int, in pane: EditorPaneView) -> ScmRowView? {
    func lists(in view: NSView) -> [RowListView<ScmListSource>] {
      (view as? RowListView<ScmListSource>).map { [$0] } ?? view.subviews.flatMap(lists(in:))
    }
    return lists(in: pane).first { $0.source.panel === pane.scm }?.subviews
      .compactMap { $0 as? ScmRowView }.first { $0.row == row && !$0.isHidden }
  }
}

extension SourceControlPaneTests {
  struct RootHosted {
    let tab: WorkspaceTab
    let pane: EditorPaneView
    let window: NSWindow
    @MainActor var root: String { tab.group.key }
    @MainActor var scm: ScmPanel { pane.scm }
  }

  func host(root: String, showsPanel: Bool = true, opensPopup: Bool = false) -> RootHosted {
    let tab = WorkspaceTab.alone(cwd: root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.group.editor.selectScreen(.files)
    let pane = tab.group.view.editor
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = pane
    pane.layoutSubtreeIfNeeded()
    holdUntilTestEnds(window)
    if showsPanel {
      pane.switchScreen(.changes)
      if opensPopup { pane.commitPopup.open() }
    }
    return RootHosted(tab: tab, pane: pane, window: window)
  }

  func hostPlain(opensPopup: Bool = false) throws -> RootHosted {
    let dir = TestScratch.caseDir.appendingPathComponent("plain-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return host(root: dir.path, showsPanel: true, opensPopup: opensPopup)
  }

  func host(_ repo: TempGitRepo, showsPanel: Bool = true) -> Hosted {
    let hosted = host(root: repo.root, showsPanel: showsPanel, opensPopup: showsPanel)
    return Hosted(repo: repo, tab: hosted.tab, pane: hosted.pane, window: hosted.window)
  }

  func row(_ hosted: Hosted, _ section: ScmSection, _ path: String) throws -> Int {
    try XCTUnwrap(hosted.scm.layout.index[.file(section, path)])
  }

  func scmFilterField(_ hosted: Hosted) throws -> NSView {
    func fields(in view: NSView) -> [NSView] {
      (view is EditorTextField.Field ? [view] : []) + view.subviews.flatMap(fields(in:))
    }
    let found = fields(in: hosted.pane.sideHost)
    XCTAssertEqual(found.count, 1, "前提: 左の列の入力欄は絞り込みの欄だけ")
    return try XCTUnwrap(found.first)
  }
}
