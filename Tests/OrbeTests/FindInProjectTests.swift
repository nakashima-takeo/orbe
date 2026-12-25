import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class FindInProjectTests: OrbeTestCase {
  private func windowController() -> WindowController {
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    return WindowController()
  }

  private func searchFieldIsFocused(_ pane: EditorPaneView) -> Bool {
    pane.projectSearch.focusedArea == .field && pane.focusIsInSidebar
  }

  func testFindInProjectOpensTheEditorWithTheSearchFieldFocused() throws {
    let wc = windowController()
    let tab = try XCTUnwrap(wc.activeTab)
    let pane = tab.group.view.editor

    wc.handleWindowCommand(.findInProject)
    XCTAssertTrue(tab.group.view.isEditorOpen, "閉じていれば開く")
    XCTAssertTrue(pane.showsSearchPanel)
    pumpMain(until: { searchFieldIsFocused(pane) }, "入力欄に焦点")
  }

  func testFindInProjectWithoutTabsDoesNothing() throws {
    let wc = windowController()
    wc.closeTab(try XCTUnwrap(wc.activeTab), origin: .gesture)
    XCTAssertNil(wc.activeTab, "前提: 0 タブ")

    wc.handleWindowCommand(.findInProject)
    XCTAssertNil(wc.activeTab)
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
    let document = try tab.group.editor.open(try caseFile("seed.txt", text), as: .pinned)
    wc.handleWindowCommand(.toggleEditorFace)
    wc.window.contentView?.layoutSubtreeIfNeeded()
    wc.window.makeFirstResponder(document.surface.placeView)
    tab.group.view.editor.projectSearch.restore(SearchQuery(pattern: "previous"))
    return Hosted(wc: wc, tab: tab, document: document)
  }

  func testTheSelectionInTheTextSeedsTheSearch() throws {
    let hosted = try hostWithDocument("foo.bar\nnext\n")
    let (tab, document) = (hosted.tab, hosted.document)
    let search = tab.group.view.editor.projectSearch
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
    let search = tab.group.view.editor.projectSearch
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
    let pane = tab.group.view.editor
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
    pumpMain(until: { searchFieldIsFocused(tab.group.view.editor) }, "入力欄に焦点")
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    pumpMain(until: { editor.string == "previous" }, "入力欄に前の検索語")
    editor.setSelectedRange(NSRange(location: 3, length: 0))

    hosted.findInProject()
    pumpMain(until: { tab.group.view.editor.projectSearch.focusRequest == nil }, "焦点の要求が消費される")
    XCTAssertTrue(holds(for: 0.1) { window.firstResponder === editor }, "焦点は入力欄のまま")
    XCTAssertEqual(
      editor.selectedRange(), NSRange(location: 0, length: 8), "焦点が当たった後も、検索語の全体が選ばれている")
  }

  func testNoSeedFromTheTerminalOrFromTheSearchPanel() throws {
    let hosted = try hostWithDocument("foo\n")
    let (tab, document, window) = (hosted.tab, hosted.document, hosted.window)
    let search = tab.group.view.editor.projectSearch
    document.surface.selectedRange = NSRange(location: 0, length: 3)
    hosted.wc.handleWindowCommand(.toggleEditorFace)
    XCTAssertTrue(window.firstResponder === tab.surface, "前提: 閉じて端末に焦点")
    hosted.findInProject()
    XCTAssertEqual(search.query.pattern, "previous", "端末の焦点からは種にしない")

    pumpMain(until: { searchFieldIsFocused(tab.group.view.editor) }, "入力欄に焦点")
    hosted.findInProject()
    XCTAssertEqual(search.query.pattern, "previous", "検索パネルの焦点からは種にしない")
  }
}
