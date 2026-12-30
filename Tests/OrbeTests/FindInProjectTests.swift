import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class FindInProjectTests: OrbeTestCase {
  private func windowController(sidebar: EditorSidebarRecord? = nil) -> WindowController {
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja", editorSidebar: sidebar))
    return WindowController()
  }

  private func searchFieldIsFocused(_ pane: EditorPaneView) -> Bool {
    pane.projectSearch.focusedArea == .field && pane.focusIsInSidebar
  }

  func testFindInProjectFromTerminalSearchFocusesAnEmptyProjectSearchField() throws {
    let wc = windowController()
    let tab = try XCTUnwrap(wc.activeTab)
    let terminal = try XCTUnwrap(wc.surfaceView(of: tab))
    terminal.showSearch()
    let bar = try XCTUnwrap(terminal.searchBar)
    pumpMain(until: { (wc.window.firstResponder as? NSTextView)?.isDescendant(of: bar) == true })
    insertText("terminal", into: wc.window)
    XCTAssertEqual(bar.rootView.model.needle, "terminal")

    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("F", [.command, .shift])))

    let pane = wc.faces(of: tab.group).view.editor
    XCTAssertTrue(wc.activeTab === tab)
    XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen)
    XCTAssertTrue(pane.showsSearchPanel)
    XCTAssertEqual(pane.projectSearch.query.pattern, "")
    pumpMain(until: { searchFieldIsFocused(pane) }, "入力欄に焦点")
  }

  func testFindInProjectWithoutTabsOpensAShellAtTheRootAndFocusesTheEmptySearchField() throws {
    let root = try TempGitRepo().root
    let workspace = WorkspaceState(name: "main", rootPath: root, activeTab: 0, tabs: [])
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0, workspaces: [workspace]))
    let wc = windowController(sidebar: EditorSidebarRecord(isOpen: false))
    XCTAssertNil(wc.activeTab)
    XCTAssertFalse(wc.editorSidebar.isOpen)

    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("F", [.command, .shift])))

    let tab = try XCTUnwrap(wc.activeTab)
    XCTAssertEqual(wc.current.tabs.count, 1)
    let launch = try XCTUnwrap(tab.terminalBody).launch
    XCTAssertEqual(launch.cwd, root)
    XCTAssertNil(launch.command)
    XCTAssertTrue(wc.faces(of: tab.group).view.isEditorOpen)
    XCTAssertFalse(wc.faces(of: tab.group).view.isFading)
    let pane = wc.faces(of: tab.group).view.editor
    XCTAssertEqual(wc.faces(of: tab.group).editor.screen, .files)
    XCTAssertTrue(pane.showsSearchPanel)
    XCTAssertEqual(pane.projectSearch.query.pattern, "")
    XCTAssertEqual(pane.projectSearch.phase, .idle)
    pumpMain(until: { searchFieldIsFocused(pane) }, "入力欄に焦点")
    let field = try XCTUnwrap(wc.window.firstResponder as? NSTextView)
    XCTAssertEqual(field.string, "")
    XCTAssertTrue(
      holds(for: 0.1) { searchFieldIsFocused(pane) && wc.window.firstResponder === field })
  }

  func testFindInProjectDoesNotOpenATabWhileAnOverlayIsPresented() throws {
    let wc = windowController()
    wc.closeTab(try XCTUnwrap(wc.activeTab), origin: .gesture)
    XCTAssertNil(wc.activeTab)
    wc.showWorkspaceCreate(name: nil)
    XCTAssertEqual(wc.presentedOverlay, .workspaceCreate)

    _ = wc.window.performKeyEquivalent(with: .key("F", [.command, .shift]))

    XCTAssertTrue(wc.current.tabs.isEmpty)
    XCTAssertEqual(wc.presentedOverlay, .workspaceCreate)
  }

  private struct Hosted {
    let wc: WindowController
    let tab: WorkspaceTab
    let document: EditorDocument
    var window: NSWindow { wc.window }

    func findInProject() { wc.handleWindowCommand(.findInProject) }
  }

  private func hostWithDocument(_ text: String) throws -> Hosted {
    let wc = windowController()
    let tab = try XCTUnwrap(wc.activeTab)
    let document = try wc.faces(of: tab.group).editor.open(
      try caseFile("seed.txt", text), as: .pinned)
    wc.faces(of: tab.group).editor.selectScreen(.files)
    wc.handleWindowCommand(.toggleEditorFace)
    wc.window.contentView?.layoutSubtreeIfNeeded()
    wc.window.makeFirstResponder(document.surface.placeView)
    wc.faces(of: tab.group).view.editor.projectSearch.restore(SearchQuery(pattern: "previous"))
    return Hosted(wc: wc, tab: tab, document: document)
  }

  func testShowProjectSearchCommitsMarkedTextBeforeFocusMoves() throws {
    let hosted = try hostWithDocument("")
    let document = hosted.document
    XCTAssertTrue(hosted.window.firstResponder === document.surface.placeView)
    let client = try XCTUnwrap(document.surface.placeView as? NSTextInputClient)
    client.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(client.hasMarkedText())

    hosted.wc.faces(of: hosted.tab.group).view.editor.showProjectSearch(seed: nil)

    XCTAssertFalse(client.hasMarkedText())
    XCTAssertEqual(bodyText(document), "あ")
  }

  func testTheSelectionInTheTextSeedsTheSearch() throws {
    let hosted = try hostWithDocument("foo.bar\nnext\n")
    let (tab, document) = (hosted.tab, hosted.document)
    let search = hosted.wc.faces(of: tab.group).view.editor.projectSearch
    document.surface.selectedRange = NSRange(location: 0, length: 7)
    hosted.findInProject()
    XCTAssertEqual(search.query.pattern, "foo.bar")
    XCTAssertNotEqual(search.phase, .idle, "種を入れたら即時に探す")

    search.toggle(.regex)
    hosted.window.makeFirstResponder(document.surface.placeView)
    hosted.findInProject()
    XCTAssertEqual(search.query.pattern, #"foo\.bar"#)
  }

  func testACaretOrAMultiLineSelectionDoesNotSeed() throws {
    let hosted = try hostWithDocument("foo\nbar\n")
    let (tab, document, window) = (hosted.tab, hosted.document, hosted.window)
    let search = hosted.wc.faces(of: tab.group).view.editor.projectSearch
    document.surface.selectedRange = NSRange(location: 1, length: 0)
    hosted.findInProject()
    XCTAssertEqual(search.query.pattern, "previous", "キャレットの語は使わない")

    window.makeFirstResponder(document.surface.placeView)
    document.surface.selectedRange = NSRange(location: 0, length: 6)
    hosted.findInProject()
    XCTAssertEqual(search.query.pattern, "previous", "複数行は種にしない")
  }

  func testTheFindFieldsNeedleSeedsTheSearch() throws {
    let hosted = try hostWithDocument("foo\n")
    let (tab, window) = (hosted.tab, hosted.window)
    let pane = hosted.wc.faces(of: tab.group).view.editor
    pane.showSearch()
    let field = try XCTUnwrap(pane.findField.model)
    field.needle = "oo"
    field.onNeedleChange?("oo")
    pumpMain(until: { (window.firstResponder as? NSView)?.isDescendant(of: pane.barHost) == true })

    hosted.findInProject()
    XCTAssertEqual(pane.projectSearch.query.pattern, "oo")
  }

  func testFindInProjectAgainKeepsTheFieldFocusedAndSelectsTheWholePattern() throws {
    let hosted = try hostWithDocument("foo\n")
    let (tab, window) = (hosted.tab, hosted.window)
    hosted.findInProject()
    pumpMain(until: { searchFieldIsFocused(hosted.wc.faces(of: tab.group).view.editor) }, "入力欄に焦点")
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    pumpMain(until: { editor.string == "previous" }, "入力欄に前の検索語")
    editor.setSelectedRange(NSRange(location: 3, length: 0))

    hosted.findInProject()
    pumpMain(
      until: { hosted.wc.faces(of: tab.group).view.editor.projectSearch.focusRequest == nil },
      "焦点の要求が消費される")
    XCTAssertTrue(holds(for: 0.1) { window.firstResponder === editor }, "焦点は入力欄のまま")
    XCTAssertEqual(
      editor.selectedRange(), NSRange(location: 0, length: 8), "焦点が当たった後も、検索語の全体が選ばれている")
  }

  func testNoSeedFromTheTerminalOrFromTheSearchPanel() throws {
    let hosted = try hostWithDocument("foo\n")
    let (tab, document, window) = (hosted.tab, hosted.document, hosted.window)
    let search = hosted.wc.faces(of: tab.group).view.editor.projectSearch
    document.surface.selectedRange = NSRange(location: 0, length: 3)
    hosted.wc.handleWindowCommand(.toggleEditorFace)
    XCTAssertTrue(window.firstResponder === hosted.wc.surfaceView(of: tab), "前提: 閉じて端末に焦点")
    hosted.findInProject()
    XCTAssertEqual(search.query.pattern, "previous", "端末の焦点からは種にしない")

    pumpMain(until: { searchFieldIsFocused(hosted.wc.faces(of: tab.group).view.editor) }, "入力欄に焦点")
    hosted.findInProject()
    XCTAssertEqual(search.query.pattern, "previous", "検索パネルの焦点からは種にしない")
  }
}
