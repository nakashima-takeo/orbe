import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class EditorPaneSurfaceTests: OrbeTestCase {
  private var surfaces: EditorSurfaces { EditorSurfaces(queriesRoot: nil) }

  private func lines(_ count: Int) -> String {
    (0..<count).map { "let value\($0) = \($0)" }.joined(separator: "\n") + "\n"
  }

  func testWheelNotchMatchesNSScrollView() throws {
    let tab = WorkspaceTab.alone(cwd: TestScratch.caseDir.path, editorSurfaces: surfaces)
    let window = hostEditor(tab, width: 900, height: 500)
    defer { window.contentView = nil }
    let document = try tab.group.editor.open(try caseFile("a.swift", lines(400)), as: .pinned)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    let surface = try engine(document)
    let lineScroll = NSScrollView().verticalLineScroll
    for notches: Int32 in [1, 3] {
      surface.scroll(toFirstLine: 0)
      let event = try XCTUnwrap(
        CGEvent(
          scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1,
          wheel1: -notches, wheel2: 0,
          wheel3: 0))
      surface.placeView.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
      XCTAssertEqual(
        surface.scrollPosition.y, Double(lineScroll) * Double(notches), accuracy: 1e-6,
        "\(notches) 目盛り")
    }
  }

  func testSearchMatchesFollowTheBatchesOfTheSurface() throws {
    let tab = WorkspaceTab.alone(cwd: TestScratch.caseDir.path, editorSurfaces: surfaces)
    let window = hostEditor(tab, width: 900, height: 500)
    defer { window.contentView = nil }
    let document = try tab.group.editor.open(try caseFile("a.swift", lines(30)), as: .pinned)
    let pane = tab.group.view.editor
    pane.layoutSubtreeIfNeeded()
    pane.showSearch()
    pane.search.setNeedle("value")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(pane.search.matches.count, 30, "前提")
    pane.search.refreshDelay.schedule = { _, _ in }
    let responder = document.surface.placeView
    responder.selectAll(nil)
    responder.insertTab(nil)
    let text = { document.text.substring(NSRange(location: 0, length: document.text.length)) }
    let surface = try engine(document)
    let ground = {
      surface.flush()
      return surface.material.read().highlights[.findMatch]
    }
    XCTAssertTrue(text().hasPrefix("    let value0"), "前提: 各行を字下げした")
    XCTAssertEqual(pane.search.matches, occurrences(of: "value", in: text()))
    XCTAssertEqual(ground(), pane.search.matches, "字下げの後の一致の地")
    try XCTUnwrap(responder.undoManager).undo()
    XCTAssertEqual(text(), lines(30), "前提: 戻した")
    XCTAssertEqual(pane.search.matches, occurrences(of: "value", in: text()))
    XCTAssertEqual(ground(), pane.search.matches, "戻した後の一致の地")
  }

  private func occurrences(of needle: String, in text: String) -> [NSRange] {
    let text = text as NSString
    var found: [NSRange] = []
    var from = 0
    while case let range = text.range(
      of: needle, range: NSRange(location: from, length: text.length - from)),
      range.location != NSNotFound
    {
      found.append(range)
      from = NSMaxRange(range)
    }
    return found
  }
}
