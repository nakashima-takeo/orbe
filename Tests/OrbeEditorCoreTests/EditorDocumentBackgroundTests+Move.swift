import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

/// 文書の場所を替える（ファイルの改名）——名前で決まる言語が変われば、色を新しい言語のものに作り直す。
///
/// 壊れると何が起きるか。`.txt` を `.swift` に変えても、開いている間は色が付かない。色を持たない名前に変えた後に、前の言語の
/// 色が付いたまま残る。
extension EditorDocumentBackgroundTests {
  private var source: String { "let a = 1\n" }

  private func colors(_ document: EditorDocument) -> [SyntaxRole] {
    document.roles.roles(in: NSRange(location: 0, length: document.text.length)).map(\.role)
  }

  /// 色の無い名前から Swift の名前へ移せば色が付き、戻せば消える。面には、消えた範囲を知らせる。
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

  /// 移す前に頼んだ色が、移した後に届いても載らない。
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
