import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension UnsavedGateTests {
  func testFileTabCloseSheetClosesTheDocumentItAskedAboutEvenIfTheFocusMoved() throws {
    let tab = LoneTab(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.faces.editor.selectScreen(.files)
    let window = hostEditor(tab, width: 900)
    let a = try tab.faces.editor.open(repo.url("a.txt"), as: .pinned)
    edit(a)

    tab.faces.view.editor.requestClose([a.url])
    try repo.write("b.txt", "b\n")
    let b = try tab.faces.editor.open(repo.url("b.txt"), as: .pinned)
    window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: .alertSecondButtonReturn)

    XCTAssertEqual(
      tab.faces.editor.documents.map(\.url.lastPathComponent), ["b.txt"], "確認した文書だけ閉じる")
    XCTAssertTrue(tab.faces.editor.activeDocument === b)
  }

  func testOverwriteDoesNothingWhenTheDocumentWasClosedMeanwhile() throws {
    let tab = LoneTab(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.faces.editor.selectScreen(.files)
    let window = hostEditor(tab, width: 900)
    let pane = tab.faces.view.editor
    let a = try tab.faces.editor.open(repo.url("a.txt"), as: .pinned)
    window.makeFirstResponder(a.surface.placeView)
    edit(a)
    try repo.write("a.txt", "outside\n")

    XCTAssertTrue(pane.performKeyEquivalent(with: .key("s")))
    let sheet = try XCTUnwrap(window.attachedSheet)
    tab.faces.editor.close(a)
    window.endSheet(sheet, returnCode: .alertFirstButtonReturn)

    XCTAssertEqual(try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "outside\n")
  }

  func testOverwriteThatCannotWriteKeepsTheMarks() throws {
    let tab = LoneTab(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.faces.editor.selectScreen(.files)
    let window = hostEditor(tab, width: 900)
    let pane = tab.faces.view.editor
    let a = try tab.faces.editor.open(repo.url("a.txt"), as: .pinned)
    window.makeFirstResponder(a.surface.placeView)
    edit(a)
    try repo.write("a.txt", "outside\n")
    pumpMain(until: { a.isDiskChanged }, "外部変更の印")

    XCTAssertTrue(pane.performKeyEquivalent(with: .key("s")))
    let sheet = try XCTUnwrap(window.attachedSheet)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: repo.root)
    window.endSheet(sheet, returnCode: .alertFirstButtonReturn)

    XCTAssertEqual(try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "outside\n", "触れない")
    XCTAssertTrue(a.isDirty)
    XCTAssertTrue(a.isDiskChanged, "印は立ったまま")
  }

  func testGestureCloseSheetDoesNothingWhenTheTabIsAlreadyGone() throws {
    let wc = try restore([
      TabState(cwd: repo.root, agent: nil, explicitTitle: nil),
      TabState(cwd: TestScratch.caseDir.path, agent: nil, explicitTitle: nil),
    ])
    let first = try XCTUnwrap(wc.activeTab)
    let second = wc.current.tabs[1]
    edit(try wc.faces(of: first.group).editor.open(repo.url("a.txt"), as: .pinned))

    wc.closeTab(first, origin: .gesture)
    let sheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.closeTab(first, origin: .process)
    XCTAssertEqual(wc.current.tabs.count, 1, "シェル終了で先に消える")
    wc.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)

    XCTAssertEqual(wc.current.tabs.count, 1)
    XCTAssertTrue(wc.current.tabs[0] === second, "残っているタブには触れない")
  }

  func testCloseWorkspaceSheetTargetsTheWorkspaceItAskedAboutAfterAnotherIsRemoved() throws {
    let wc = try restore([TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    wc.createWorkspace(name: "other", rootPath: repo.root)
    let other = wc.activeWorkspace
    edit(
      try wc.faces(of: XCTUnwrap(wc.activeTab).group).editor.open(repo.url("a.txt"), as: .pinned))
    wc.createWorkspace(name: "third", rootPath: repo.root)
    XCTAssertEqual(wc.regularWorkspaces.map(\.name), ["main", "other", "third"])

    wc.closeWorkspace(other, origin: .gesture)
    let sheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.closeWorkspace(0, origin: .controlAPI)
    XCTAssertEqual(wc.regularWorkspaces.map(\.name), ["other", "third"], "先頭が消えて位置がずれる")
    wc.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)

    XCTAssertEqual(wc.regularWorkspaces.map(\.name), ["third"], "確認した workspace だけが消える")
  }
}
