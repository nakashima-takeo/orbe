import AppKit
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension WindowControllerFacesTests {
  @MainActor
  func testEditorBodyOwnsThePointerThroughTheWindow() throws {
    let wc = WindowController()
    let tab = try XCTUnwrap(wc.activeTab)
    wc.handleWindowCommand(.toggleEditorFace)
    let document = try wc.faces(of: tab.group).editor.open(
      try caseFile("a.swift", "let a = 1\n"), as: .pinned)
    layout(wc)
    let pane = wc.faces(of: tab.group).view.editor
    let body = pane.convert(NSPoint(x: pane.bodyRect.midX, y: pane.bodyRect.midY), to: nil)
    let text = try XCTUnwrap(engine(document).place).view
    NSCursor.arrow.set()

    text.cursorUpdate(with: .mouse(.mouseMoved, at: body, in: wc.window))

    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "本文の上ではテキスト面がポインタを持つ")
  }
}
