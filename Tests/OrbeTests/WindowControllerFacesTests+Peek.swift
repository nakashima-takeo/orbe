import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerFacesTests {
  private func peekable(window: OrbeWindowFake = OrbeWindowFake()) throws -> (
    WindowController, OptionHoldDriver
  ) {
    let wc = WindowController(window: window)
    let tab = try XCTUnwrap(wc.activeTab)
    let option = OptionHoldDriver(wc)
    window.isKey = true
    wc.toggleEditorFace()
    pumpMain(until: { !tab.group.view.isFading }, timeout: 2, "開く動きが終わる")
    return (wc, option)
  }

  private func mode(_ wc: WindowController) -> GroupFacesView.Mode? {
    wc.activeTab?.group.view.mode
  }

  func testHoldingOptionPeeksAndReleasingReturnsToTheEditor() throws {
    let (wc, option) = try peekable()
    let file = TestScratch.caseDir.appendingPathComponent("a.txt")
    try Data("x".utf8).write(to: file)
    let group = try XCTUnwrap(wc.activeTab).group
    try group.openFile(file)
    let pane = group.view.editor
    wc.handleWindowCommand(.findInProject)
    pumpMain(until: { pane.focusIsInSidebar }, "前提: 本文ではなく検索パネルの入力欄にフォーカス")
    let focus = wc.window.firstResponder
    wc.refreshChrome()
    wc.flushChrome()
    let location = wc.statusModel.location

    option.hold()
    XCTAssertEqual(mode(wc), .peek)
    XCTAssertTrue(wc.window.firstResponder === focus, "フォーカスは動かない")
    wc.refreshChrome()
    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.location, location, "現在地はエディターのまま")

    option.send([])
    XCTAssertEqual(mode(wc), .editor)
    XCTAssertTrue(wc.window.firstResponder === focus)
  }

  func testPeekIsAllowedOnlyInTheFrontWindowWithoutAnOverlay() throws {
    let window = OrbeWindowFake()
    let wc = WindowController(window: window)
    wc.toggleEditorFace()
    XCTAssertFalse(wc.optionHold.windowAllows(), "前面でない窓")

    window.isKey = true
    XCTAssertTrue(wc.optionHold.windowAllows())

    wc.showHelp()
    XCTAssertFalse(wc.optionHold.windowAllows(), "ヘルプの後ろ")
  }

  func testClosingTheEditorWhilePeekingEndsThePeekUntilTheModifiersAreReleased() throws {
    let (wc, option) = try peekable()
    let tab = try XCTUnwrap(wc.activeTab)
    option.hold()
    XCTAssertEqual(mode(wc), .peek, "前提")

    wc.select(0)
    XCTAssertEqual(mode(wc), .tab, "タブ行のクリックで端末")
    wc.showInEditor(tab)

    XCTAssertEqual(mode(wc), .editor, "⌥ を押したままの open_file でもエディター")
  }

  func testResigningKeyEndsThePeek() throws {
    let window = OrbeWindowFake()
    let (wc, option) = try peekable(window: window)
    option.hold()
    XCTAssertEqual(mode(wc), .peek, "前提")

    window.isKey = false

    XCTAssertEqual(mode(wc), .editor)
  }
}
