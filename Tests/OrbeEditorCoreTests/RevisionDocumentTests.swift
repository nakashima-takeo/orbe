import Foundation
import OrbeTestSupport
import XCTest
import os

@testable import OrbeEditorCore

@MainActor
final class RevisionDocumentTests: XCTestCase {
  private let registry = LanguageRegistry(queriesRoot: Queries.root)

  func testColorsTheTextAndNotifiesTheAttachedSurface() throws {
    let document = RevisionDocument(
      text: "let a = 1\nfunc f() {}\n", name: URL(fileURLWithPath: "/x/a.swift"),
      registry: registry)
    XCTAssertEqual(document.language, .swift)
    let surface = FakeTextSurface(text: "let a = 1\nfunc f() {}\n")
    var notified: [IndexSet] = []
    document.onRolesChange = { notified.append($0) }
    document.attach(surface)
    XCTAssertFalse(surface.isEditable, "結んだ面は読むだけ")
    waitUntil(10) { surface.texts(of: .keyword).contains("func") }
    let keywords = surface.texts(of: .keyword)
    XCTAssertTrue(keywords.contains("let") && keywords.contains("func"), "\(keywords)")
    XCTAssertFalse(surface.changedRoles.isEmpty, "結んだ面へ役割の変化を知らせる")
    XCTAssertEqual(notified, surface.changedRoles, "出どころの読み手へも同じ区間を知らせる")
    XCTAssertEqual(document.rowSourceContent.roles.length, document.text.length)
  }

  func testTheFirstShowWaitsForTheLinesMadeVisibleLast() throws {
    let lineCount = 20_000
    let text = (0..<lineCount).map { "let value\($0) = \($0)\n" }.joined()
    let document = RevisionDocument(
      text: text, name: URL(fileURLWithPath: "/x/big.swift"), registry: registry)
    let roles = { (line: Int) in
      document.roles.roles(
        in: NSRange(location: document.text.lineStart(line), length: "let".utf16.count))
    }
    waitUntil(10) { !roles(0).isEmpty }
    XCTAssertFalse(roles(0).isEmpty, "前提: 先頭の画面の色が届く")
    let far = lineCount - 100
    XCTAssertTrue(roles(far).isEmpty, "前提: 遠くの行はまだ作っていない")

    document.setVisible(lines: [far...(far + 50)])
    document.prepareToShow(until: .now() + 10)
    XCTAssertEqual(roles(far).map(\.role), [.keyword], "移した先の色が付いてから戻る")
  }

  func testDetachingReleasesTheSurface() {
    let document = RevisionDocument(
      text: "let a = 1\n", name: URL(fileURLWithPath: "/x/a.swift"), registry: registry)
    let surface = FakeTextSurface(text: "let a = 1\n")
    document.attach(surface)
    document.detach()
    XCTAssertNil(surface.delegate)
    XCTAssertNil(document.surface)
  }

  func testClosingHandsTheSyntaxWorkerToTheBackground() {
    let released = OSAllocatedUnfairLock(initialState: false)
    do {
      let document = RevisionDocument(
        text: "let a = 1\n", name: URL(fileURLWithPath: "/x/a.swift"), registry: registry)
      document.releaseParts = { parcel in
        DispatchQueue.global().async {
          let worker = parcel.withLock { $0?.syntax }
          released.withLock { $0 = worker != nil }
          parcel.withLock { $0 = nil }
        }
      }
    }
    waitUntil(5) { released.withLock { $0 } }
    XCTAssertTrue(released.withLock { $0 }, "裏の仕事が裏へ渡る")
  }
}
