import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class UnsavedGateTests: OrbeTestCase {
  var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  private func session() -> EditorSession {
    EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
  }

  func edit(_ document: EditorDocument, _ text: String = "x") {
    document.surface.placeView.perform(Selector(("insertText:")), with: text)
  }

  func testProceedSavesDiscardsOrCancels() throws {
    let session = session()
    let a = try session.open(repo.url("a.txt"), as: .pinned)
    edit(a)
    XCTAssertEqual(session.documentsToDiscard().map(\.url), [a.url])

    XCTAssertFalse(UnsavedGate.proceed(.alertThirdButtonReturn, discarding: [a]), "キャンセル")
    XCTAssertTrue(a.isDirty)
    XCTAssertTrue(UnsavedGate.proceed(.alertSecondButtonReturn, discarding: [a]), "保存しない")
    XCTAssertTrue(a.isDirty, "捨てるかは呼び手が決める（文書は触らない）")
    XCTAssertTrue(UnsavedGate.proceed(.alertFirstButtonReturn, discarding: [a]), "保存")
    XCTAssertFalse(a.isDirty)
    XCTAssertEqual(try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "xone\n")
  }

  func testProceedRefusesWhenASaveFailsOnDiskChange() throws {
    let session = session()
    let a = try session.open(repo.url("a.txt"), as: .pinned)
    edit(a)
    try repo.write("a.txt", "outside\n")
    XCTAssertFalse(UnsavedGate.proceed(.alertFirstButtonReturn, discarding: [a]))
    XCTAssertTrue(a.isDirty)
    XCTAssertTrue(a.isDiskChanged, "失敗した文書には印が立つ")
    XCTAssertEqual(try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "outside\n", "触らない")
  }

  func testAlertsCarryTheCountAndTheButtons() {
    let one = UnsavedGate.alert(count: 1, language: .en)
    XCTAssertTrue(one.informativeText.hasPrefix("1 document has"))
    XCTAssertEqual(one.buttons.map(\.title), ["Save", "Don't Save", "Cancel"])
    XCTAssertEqual(one.buttons[2].keyEquivalent, "\u{1b}", "Esc はキャンセル")
    let many = UnsavedGate.alert(count: 3, language: .ja)
    XCTAssertTrue(many.informativeText.hasPrefix("3 件"))
    let overwrite = UnsavedGate.overwriteAlert(language: .en)
    XCTAssertEqual(overwrite.buttons.map(\.title), ["Overwrite", "Cancel"])
    XCTAssertEqual(overwrite.buttons[0].keyEquivalent, "", "上書きは Return で確定しない（戻せない側）")
    XCTAssertEqual(overwrite.buttons[1].keyEquivalent, "\u{1b}", "Esc はキャンセル")
    XCTAssertTrue(UnsavedGate.shouldOverwrite(.alertFirstButtonReturn))
    XCTAssertFalse(UnsavedGate.shouldOverwrite(.alertSecondButtonReturn))
  }

  func restore(_ tabs: [TabState]) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: tabs)])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(window: OrbeWindowFake())
  }

  func testGestureCloseAsksOnlyForTheLastTabOfTheGroup() throws {
    let wc = try restore([
      TabState(cwd: repo.root, agent: nil, explicitTitle: nil),
      TabState(cwd: repo.root, agent: nil, explicitTitle: nil),
      TabState(cwd: repo.root, agent: nil, explicitTitle: nil),
    ])
    let tabs = wc.current.tabs
    XCTAssertTrue(tabs[0].group === tabs[2].group, "前提: 同じ連")
    edit(try wc.faces(of: tabs[0].group).editor.open(repo.url("a.txt"), as: .pinned))

    wc.closeTab(tabs[0], origin: .gesture)
    XCTAssertNil(wc.window.attachedSheet, "連の途中は問わない")
    XCTAssertEqual(wc.current.tabs.count, 2)
    wc.closeTab(tabs[1], origin: .process)
    XCTAssertEqual(wc.current.tabs.count, 1)

    wc.closeTab(tabs[2], origin: .gesture)
    XCTAssertEqual(wc.current.tabs.count, 1, "最後のタブは未保存なら即座には閉じない")
    let sheet = try XCTUnwrap(wc.window.attachedSheet, "確認の sheet が出る")
    wc.window.endSheet(sheet, returnCode: .alertThirdButtonReturn)
    XCTAssertEqual(wc.current.tabs.count, 1, "キャンセルで残る")

    wc.closeTab(tabs[2], origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    XCTAssertEqual(wc.current.tabs.count, 0, "保存しないで閉じる")
  }

  func testProcessCloseOfTheLastTabDoesNotAsk() throws {
    let wc = try restore([TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    let tab = try XCTUnwrap(wc.activeTab)
    edit(try wc.faces(of: tab.group).editor.open(repo.url("a.txt"), as: .pinned))

    wc.closeTab(tab, origin: .process)
    XCTAssertNil(wc.window.attachedSheet, "シェル終了は確認しない")
    XCTAssertEqual(wc.current.tabs.count, 0)
  }

  func testGestureCloseStaysWhenTheSaveFails() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    let wc = try restore([TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    let tab = try XCTUnwrap(wc.activeTab)
    let document = try wc.faces(of: tab.group).editor.open(repo.url("a.txt"), as: .pinned)
    edit(document)
    try repo.write("a.txt", "outside\n")

    wc.closeTab(tab, origin: .gesture)
    nextTurn()
    XCTAssertEqual(wc.presentedOverlay, .none)
    XCTAssertTrue(wc.window.makeFirstResponder(nil))
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    nextTurn()
    XCTAssertTrue(wc.window.firstResponder === wc.window, "中止後も端末へフォーカスを移さない")
    XCTAssertEqual(wc.current.tabs.count, 1, "保存に失敗したので閉じない")
    XCTAssertTrue(document.isDiskChanged)
  }

  func testWorkspaceSaveFailureKeepsCloseSelectedForRetry() throws {
    let wc = try restore([TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    wc.createWorkspace(name: "other", rootPath: repo.root)
    let tab = try XCTUnwrap(wc.activeTab)
    let document = try wc.faces(of: tab.group).editor.open(repo.url("a.txt"), as: .pinned)
    edit(document)
    wc.showWorkspacePalette()
    nextTurn()

    try wc.requestWorkspaceCloseFromPalette("other")
    try wc.assertCloseSelected(for: "other")
    try repo.write("a.txt", "outside\n")
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertTrue(document.isDiskChanged)
    XCTAssertEqual(wc.regularWorkspaces.map(\.name), ["main", "other"])
    try wc.assertWorkspacePaletteRefocused()
    try wc.assertCloseSelected(for: "other")

    try XCTUnwrap(wc.model.workspacePalette).render.onActivate()
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    XCTAssertEqual(wc.regularWorkspaces.map(\.name), ["main"])
    try wc.assertActiveWorkspaceSelected()

    wc.dismissPalette()
    wc.createWorkspace(name: "third", rootPath: repo.root)
    edit(
      try wc.faces(of: XCTUnwrap(wc.activeTab).group).editor.open(repo.url("a.txt"), as: .pinned))
    wc.closeWorkspace(wc.activeWorkspace, origin: .controlAPI)
    XCTAssertNil(wc.window.attachedSheet)
    XCTAssertEqual(wc.regularWorkspaces.count, 1, "制御 API は黙って捨てる")
  }

  func testUnsavedDocumentsSpanAllWorkspaces() throws {
    let wc = try restore([
      TabState(cwd: repo.root, agent: nil, explicitTitle: nil),
      TabState(cwd: repo.root, agent: nil, explicitTitle: nil),
    ])
    edit(
      try wc.faces(of: XCTUnwrap(wc.activeTab).group).editor.open(repo.url("a.txt"), as: .pinned))
    wc.createWorkspace(name: "other", rootPath: repo.root)
    try repo.write("b.txt", "b\n")
    edit(
      try wc.faces(of: XCTUnwrap(wc.activeTab).group).editor.open(repo.url("b.txt"), as: .pinned))
    try repo.write("c.txt", "c\n")
    edit(
      try wc.faces(of: XCTUnwrap(wc.store.home).tab.group).editor.open(
        repo.url("c.txt"), as: .pinned))
    XCTAssertEqual(
      wc.unsavedDocuments().map(\.url.lastPathComponent).sorted(), ["a.txt", "b.txt", "c.txt"])
  }

  func testFileTabCloseAsksOnlyWhenDirty() throws {
    let tab = LoneTab(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.faces.editor.selectScreen(.files)
    let window = hostEditor(tab, width: 900)
    let pane = tab.faces.view.editor
    try repo.write("b.txt", "b\n")
    let a = try tab.faces.editor.open(repo.url("a.txt"), as: .pinned)
    let b = try tab.faces.editor.open(repo.url("b.txt"), as: .pinned)

    pane.requestClose([b.url])
    XCTAssertEqual(tab.faces.editor.documents.count, 1, "未保存でなければそのまま閉じる")
    XCTAssertNil(window.attachedSheet)

    edit(a)
    pane.requestClose([a.url])
    XCTAssertEqual(tab.faces.editor.documents.count, 1, "未保存なら確認")
    window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertTrue(tab.faces.editor.documents.isEmpty, "保存して閉じる")
    XCTAssertEqual(try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "xone\n")
  }

  func testCommandSOverwritesOnlyTheDocumentThatWasConfirmed() throws {
    let tab = LoneTab(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.faces.editor.selectScreen(.files)
    let window = hostEditor(tab, width: 900)
    let pane = tab.faces.view.editor
    let a = try tab.faces.editor.open(repo.url("a.txt"), as: .pinned)
    window.makeFirstResponder(a.surface.placeView)
    edit(a)
    try repo.write("a.txt", "outside\n")

    XCTAssertTrue(pane.performKeyEquivalent(with: .key("s")))
    let sheet = try XCTUnwrap(window.attachedSheet, "外部変更で失敗すれば上書き確認")
    window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
    XCTAssertEqual(
      try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "outside\n", "キャンセルは触らない")
    XCTAssertTrue(a.isDirty)

    XCTAssertTrue(pane.performKeyEquivalent(with: .key("s")))
    try repo.write("b.txt", "b\n")
    let b = try tab.faces.editor.open(repo.url("b.txt"), as: .pinned)
    XCTAssertTrue(tab.faces.editor.activeDocument === b)
    window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertEqual(
      try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "xone\n", "同意した文書を上書き")
    XCTAssertFalse(a.isDirty)
    XCTAssertFalse(a.isDiskChanged, "印が落ちる")
    XCTAssertEqual(try String(contentsOf: repo.url("b.txt"), encoding: .utf8), "b\n", "焦点の文書は触らない")
  }

  func testRestoreOpensReadablePathsAndPicksTheActive() throws {
    let session = session()
    try repo.write("b.txt", "b\n")
    var changes = 0
    session.onChange = { changes += 1 }
    session.restore(
      paths: [repo.url("a.txt").path, repo.root + "/missing.txt", repo.url("b.txt").path],
      active: repo.url("a.txt").path, preview: repo.url("b.txt").path)
    XCTAssertEqual(
      session.documents.map(\.url.lastPathComponent), ["a.txt", "b.txt"], "読めないパスは落ちる")
    XCTAssertEqual(session.activeDocument?.url, repo.url("a.txt"))
    XCTAssertEqual(session.preview?.url, repo.url("b.txt"), "仮の文書は仮のまま戻る")
    XCTAssertEqual(changes, 1, "通知は 1 本")

    let other = self.session()
    other.restore(
      paths: [repo.url("b.txt").path], active: repo.root + "/gone.txt",
      preview: repo.root + "/missing.txt")
    XCTAssertEqual(other.activeDocument?.url, repo.url("b.txt"), "アクティブが落ちていれば先頭")
    XCTAssertNil(other.preview, "仮の文書が落ちていれば仮無し")
  }

  func testRestoreKeepsADocumentOpenedBeforeIt() throws {
    let session = session()
    try repo.write("b.txt", "b\n")
    try repo.write("c.txt", "c\n")
    let c = try session.open(repo.url("c.txt"), as: .pinned)
    session.restore(
      paths: [repo.url("a.txt").path, repo.url("b.txt").path, repo.url("c.txt").path],
      active: repo.url("b.txt").path, preview: repo.url("c.txt").path)
    XCTAssertEqual(session.documents.map(\.url.lastPathComponent), ["c.txt", "a.txt", "b.txt"])
    XCTAssertTrue(session.activeDocument === c, "先に居た焦点を保つ")
    XCTAssertNil(session.preview, "先に普通に開いていた文書は仮に下げない")
  }
}
