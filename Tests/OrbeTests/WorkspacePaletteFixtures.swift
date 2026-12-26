import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowController {
  func requestWorkspaceCloseFromPalette(_ name: String) throws {
    let render = try XCTUnwrap(model.workspacePalette?.render)
    render.selected = try XCTUnwrap(render.rows.firstIndex { $0.label == name })
    XCTAssertTrue(render.onRight())
    let close = localization.string(.wsActionClose)
    render.selected = try XCTUnwrap(render.rows.firstIndex { $0.label == close })
    render.onActivate()
  }

  func assertCloseSelected(
    for name: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let render = try XCTUnwrap(model.workspacePalette?.render, file: file, line: line)
    XCTAssertEqual(presentedOverlay, .workspacePalette, file: file, line: line)
    XCTAssertEqual(render.breadcrumb, "‹ \(name)", file: file, line: line)
    XCTAssertFalse(render.fieldVisible, file: file, line: line)
    let close = localization.string(.wsActionClose)
    XCTAssertEqual(
      render.selected, render.rows.firstIndex { $0.label == close }, file: file, line: line)
  }

  func assertActiveWorkspaceSelected(
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let render = try XCTUnwrap(model.workspacePalette?.render, file: file, line: line)
    XCTAssertEqual(presentedOverlay, .workspacePalette, file: file, line: line)
    XCTAssertTrue(render.fieldVisible, file: file, line: line)
    XCTAssertNil(render.breadcrumb, file: file, line: line)
    XCTAssertEqual(render.query, "", file: file, line: line)
    let active = render.rows.firstIndex { $0.label == current.name }
    XCTAssertEqual(render.selected, active, file: file, line: line)
    try assertWorkspacePaletteRefocused(file: file, line: line)
  }

  func assertWorkspacePaletteRefocused(file: StaticString = #filePath, line: UInt = #line) throws {
    let render = try XCTUnwrap(model.workspacePalette?.render, file: file, line: line)
    let token = render.focusToken
    nextTurn()
    XCTAssertGreaterThan(render.focusToken, token, file: file, line: line)
  }
}
