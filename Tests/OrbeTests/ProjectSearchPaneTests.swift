import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class ProjectSearchPaneTests: OrbeTestCase {
  struct Hosted {
    let repo: TempGitRepo
    let tab: WorkspaceTab
    let pane: EditorPaneView
    let window: NSWindow
    @MainActor var search: ProjectSearch { pane.projectSearch }
  }

  func host(_ files: [String: String]) throws -> Hosted {
    let repo = try TempGitRepo(name: "orbe-search-pane")
    for (path, text) in files { try repo.write(path, text) }
    let tab = WorkspaceTab.alone(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = pane
    pane.layoutSubtreeIfNeeded()
    holdUntilTestEnds(window)
    return Hosted(repo: repo, tab: tab, pane: pane, window: window)
  }

  func searchAll(_ hosted: Hosted, _ pattern: String) {
    hosted.pane.showProjectSearch(seed: nil)
    hosted.search.setPattern(pattern)
    hosted.search.search()
    pumpMain(until: { hosted.search.phase == .done }, "検索が終わる")
  }

  func open(_ hosted: Hosted, _ path: String) throws -> EditorDocument {
    let document = try hosted.tab.group.editor.open(hosted.repo.url(path), as: .pinned)
    hosted.pane.layoutSubtreeIfNeeded()
    return document
  }

  func replace(_ document: EditorDocument, _ range: NSRange, with text: String) {
    document.surface.selectedRange = range
    if text.isEmpty {
      document.surface.placeView.deleteBackward(nil)
    } else {
      document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: text)
    }
  }

  func selectedText(_ hosted: Hosted) -> String? {
    guard let document = hosted.pane.document else { return nil }
    return document.text.substring(document.surface.selectedRange)
  }

  func selectedLine(_ hosted: Hosted) -> Int? {
    guard let document = hosted.pane.document else { return nil }
    return document.text.row(containing: document.surface.selectedRange.location)
  }

  func testStepAfterTheSelectedMatchIsEditedAwayDoesNotSkip() throws {
    let hosted = try host(["a.txt": "needle 1\nneedle 2\nneedle 3\nneedle 4\n"])
    searchAll(hosted, "needle")
    hosted.search.step(forward: true)
    hosted.search.step(forward: true)
    XCTAssertEqual(selectedLine(hosted), 1)
    let document = try XCTUnwrap(hosted.pane.document)

    replace(document, NSRange(location: 9, length: 2), with: "xx")
    XCTAssertNil(hosted.search.selection, "消えた一致の行は選ばない")
    XCTAssertEqual(hosted.pane.findGround.current, [], "現在の一致の地を別の一致へ移さない")
    hosted.search.step(forward: true)
    XCTAssertEqual(selectedLine(hosted), 2, "F4 は消えた一致の後ろの一致へ")
    XCTAssertEqual(selectedText(hosted), "needle")

    replace(document, NSRange(location: 18, length: 2), with: "xx")
    hosted.search.step(forward: false)
    XCTAssertEqual(selectedLine(hosted), 0, "⇧F4 は消えた一致の前の一致へ")
  }

  func testTheSelectionStaysOnItsMatchThroughEditsAndRefreshes() throws {
    let hosted = try host(["a.txt": "needle 1\nneedle 2\nneedle 3\n"])
    searchAll(hosted, "needle")
    for _ in 0..<3 { hosted.search.step(forward: true) }
    let document = try XCTUnwrap(hosted.pane.document)
    XCTAssertEqual(selectedLine(hosted), 2)

    replace(document, NSRange(location: 0, length: 9), with: "")
    let third = NSRange(location: 9, length: 6)
    XCTAssertEqual(hosted.search.selection, ProjectSearch.RowID(path: "a.txt", match: 1))
    XCTAssertEqual(hosted.pane.findGround.current, [third])

    pumpMain(until: { hosted.search.results["a.txt"]?.document?.version == document.version })
    XCTAssertEqual(hosted.search.selection, ProjectSearch.RowID(path: "a.txt", match: 1), "探し直しの後も")
    XCTAssertEqual(hosted.pane.findGround.current, [third])
  }

  func testOpeningADiskResultKeepsTheSameMatchSelected() throws {
    let hosted = try host(["b.txt": "x\nneedle a needle b\n"])
    searchAll(hosted, "needle")
    XCTAssertNil(hosted.search.results["b.txt"]?.document, "前提: ディスクの結果")

    hosted.search.click(ProjectSearch.RowID(path: "b.txt", match: 1))

    XCTAssertEqual(hosted.pane.document?.url, hosted.repo.url("b.txt"))
    XCTAssertNotNil(hosted.search.results["b.txt"]?.document, "開いた文書のまとまりとして扱う")
    XCTAssertEqual(hosted.search.selection, ProjectSearch.RowID(path: "b.txt", match: 1))
    XCTAssertEqual(hosted.pane.document?.surface.selectedRange, NSRange(location: 11, length: 6))
  }

  func testOpeningADiskResultRewrittenOutsideDropsTheStaleMatchesAndSearchesAgain() throws {
    let hosted = try host(["b.txt": "x\nneedle a needle b\n"])
    searchAll(hosted, "needle")
    XCTAssertNil(hosted.search.results["b.txt"]?.document, "前提: ディスクの結果")
    try hosted.repo.write("b.txt", "x\nneedle a zzzzzz b\nneedle\n")

    hosted.search.click(ProjectSearch.RowID(path: "b.txt", match: 1))

    let document = try XCTUnwrap(hosted.pane.document)
    XCTAssertEqual(document.url, hosted.repo.url("b.txt"))
    XCTAssertEqual(document.surface.selectedRange.length, 0, "字の違う一致を選ばない")
    XCTAssertNil(hosted.search.selection, "落ちた一致の行は選ばない")
    XCTAssertEqual(
      hosted.search.results["b.txt"]?.document?.ranges, [NSRange(location: 2, length: 6)],
      "字の合う一致は残る")
    XCTAssertEqual(hosted.pane.findGround.matches, [NSRange(location: 2, length: 6)])
    pumpMain(
      until: {
        hosted.search.results["b.txt"]?.document?.ranges
          == [NSRange(location: 2, length: 6), NSRange(location: 20, length: 6)]
      }, "今の本文で探し直す")
  }

  func testReopeningAnUneditedDocumentRewrittenOutsideDropsTheStaleMatches() throws {
    let hosted = try host(["a.txt": "x\nneedle a needle b\n"])
    let closed = try open(hosted, "a.txt")
    searchAll(hosted, "needle")
    XCTAssertEqual(hosted.search.results["a.txt"]?.document?.version, 0, "前提: 文書の結果")
    hosted.tab.group.editor.close(closed)
    try hosted.repo.write("a.txt", "x\nneedle a zzzzzz b\nneedle\n")

    hosted.search.click(ProjectSearch.RowID(path: "a.txt", match: 1))

    let document = try XCTUnwrap(hosted.pane.document)
    XCTAssertFalse(document === closed, "前提: 開き直した文書")
    XCTAssertEqual(document.version, 0, "前提: 版は 0 から")
    XCTAssertEqual(document.surface.selectedRange.length, 0, "字の違う一致を選ばない")
    XCTAssertEqual(
      hosted.search.results["a.txt"]?.document?.ranges, [NSRange(location: 2, length: 6)],
      "字の合う一致は残る")
    XCTAssertEqual(hosted.pane.findGround.matches, [NSRange(location: 2, length: 6)])
    pumpMain(
      until: {
        hosted.search.results["a.txt"]?.document?.ranges
          == [NSRange(location: 2, length: 6), NSRange(location: 20, length: 6)]
      }, "今の本文で探し直す")
  }

  func testEditingShiftsTheMatchesAtOnceAndSearchesAgainShortlyAfter() throws {
    let hosted = try host(["a.txt": "x needle\n", "b.txt": "needle\n"])
    let document = try open(hosted, "a.txt")
    searchAll(hosted, "needle")

    replace(document, NSRange(location: 0, length: 0), with: "abc")
    XCTAssertEqual(
      hosted.search.results["a.txt"]?.document?.ranges, [NSRange(location: 5, length: 6)])
    XCTAssertEqual(hosted.search.results["a.txt"]?.matches.first?.preview.before, "x ", "探し直すまで前の行")
    pumpMain(until: { hosted.search.results["a.txt"]?.matches.first?.preview.before == "abcx " })

    replace(document, NSRange(location: 0, length: document.text.length), with: "gone\n")
    pumpMain(until: { hosted.search.results["a.txt"] == nil }, "一致 0 のまとまりは消える")
    XCTAssertEqual(hosted.search.results.files.map(\.path), ["b.txt"])
  }

  func testAnOpenDocumentRewrittenOutsideIsSearchedAgain() throws {
    let hosted = try host(["a.txt": "needle\n", "b.txt": "needle\n"])
    _ = try open(hosted, "b.txt")
    _ = try open(hosted, "a.txt")
    searchAll(hosted, "needle")
    XCTAssertEqual(hosted.search.results["b.txt"]?.count, 1)

    try hosted.repo.write("b.txt", "needle needle needle\n")
    pumpMain(until: { hosted.search.results["b.txt"]?.count == 3 }, "外の書き換えで探し直す")
  }

  func testANewMatchInADocumentOutsideTheResultsIsNotAdded() throws {
    let hosted = try host(["a.txt": "needle\n", "c.txt": "other\n"])
    let document = try open(hosted, "c.txt")
    searchAll(hosted, "needle")

    replace(document, NSRange(location: 0, length: 0), with: "needle ")
    XCTAssertTrue(
      holds(for: ProjectSearch.refreshDelay * 2) { hosted.search.results["c.txt"] == nil })
  }
}
