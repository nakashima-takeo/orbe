import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

extension EditorDocumentBackgroundTests {
  private var source: String { "let a = 1\n" }

  private func colors(_ document: EditorDocument) -> [SyntaxRole] {
    document.roles.roles(in: NSRange(location: 0, length: document.text.length)).map(\.role)
  }

  func testMovingToAnotherLanguageRebuildsTheColors() throws {
    let (document, surface) = try open("a.txt", source)
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(colors(document), [], "前提: 色が無い")

    document.move(to: document.url.deletingPathExtension().appendingPathExtension("swift"))
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(colors(document).first, .keyword)

    let delivered = surface.changedRoles.count
    document.move(to: document.url.deletingPathExtension().appendingPathExtension("txt"))
    XCTAssertEqual(colors(document), [])
    XCTAssertEqual(
      surface.changedRoles.dropFirst(delivered).reduce(IndexSet()) { $0.union($1) },
      IndexSet(integersIn: 0..<source.utf16.count))
  }

  func testColorsRequestedBeforeTheMoveAreDropped() throws {
    let (document, surface) = try open("a.swift", source)
    XCTAssertTrue(document.waitUntilCaughtUp())
    surface.replace(NSRange(location: 0, length: 0), with: source)
    try finishTheSyntaxRunWithoutReceiving(of: document)

    document.move(to: document.url.deletingPathExtension().appendingPathExtension("txt"))
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(colors(document), [])
  }
}
