import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class EditorSessionTests: OrbeTestCase {
  private func file(_ name: String, _ text: String) throws -> URL {
    let dir = TestScratch.caseDir.appendingPathComponent(
      "files", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func notifications(_ session: EditorSession, during body: () throws -> Void) rethrows
    -> Int
  {
    var count = 0
    session.onChange = { count += 1 }
    defer { session.onChange = nil }
    try body()
    return count
  }

  func testOpenActivateCloseAndNotify() throws {
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let a = try file("a.txt", "a")
    let b = try file("b.txt", "b")

    let docA = try session.open(a, as: .pinned)
    let docB = try session.open(b, as: .pinned)
    XCTAssertTrue(session.activeDocument === docB)
    XCTAssertEqual(session.documents.count, 2)

    var reopened: EditorDocument?
    let reopenCount = try notifications(session) { reopened = try session.open(a, as: .pinned) }
    XCTAssertTrue(reopened === docA, "同じファイルは焦点を移すだけ")
    XCTAssertEqual(session.documents.count, 2)
    XCTAssertEqual(reopenCount, 1, "焦点が移ったので 1 本")

    XCTAssertEqual(notifications(session) { session.activate(docA) }, 0, "既に焦点なら通知しない")

    XCTAssertEqual(notifications(session) { session.close(docA) }, 1)
    XCTAssertTrue(session.activeDocument === docB, "焦点の文書を閉じれば隣へ")
    session.close(docB)
    XCTAssertNil(session.activeDocument)
  }

  func testDocumentsAreInMostRecentlyUsedOrder() throws {
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let docA = try session.open(try file("a.txt", "a"), as: .pinned)
    let docB = try session.open(try file("b.txt", "b"), as: .pinned)
    let docC = try session.open(try file("c.txt", "c"), as: .pinned)
    XCTAssertTrue(session.documents.elementsEqual([docC, docB, docA], by: ===), "開いた文書が先頭")

    session.activate(docA)
    XCTAssertTrue(session.documents.elementsEqual([docA, docC, docB], by: ===), "切り替えた文書が先頭")

    session.close(docA)
    XCTAssertTrue(session.activeDocument === docC, "1 つ前に使った文書が今の文書")
    XCTAssertTrue(session.documents.elementsEqual([docC, docB], by: ===))
  }

  func testWithoutASurfaceNothingOpens() throws {
    let session = EditorSession(
      surfaces: EditorSurfaces(registry: LanguageRegistry(queriesRoot: nil), make: { nil }),
      defaultScreen: .files)
    let a = try file("a.txt", "a")
    let count = try notifications(session) {
      XCTAssertThrowsError(try session.open(a, as: .pinned)) {
        XCTAssertEqual($0 as? EditorSurfaceError, .noMetalDevice)
      }
    }
    XCTAssertEqual(count, 0)
    XCTAssertTrue(session.documents.isEmpty)
    XCTAssertNil(session.activeDocument)
    let missing = TestScratch.caseDir.appendingPathComponent("missing.txt")
    XCTAssertThrowsError(try session.open(missing, as: .pinned)) {
      XCTAssertNotNil($0 as? EditorDocumentError, "読めないファイルは読めないと返る")
    }
  }

  func testUnsavedChangesAreNotified() throws {
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let url = try file("c.txt", "hello")
    let document = try session.open(url, as: .pinned)
    var changes = 0
    session.onChange = { changes += 1 }

    XCTAssertTrue(session.documentsToDiscard().isEmpty)
    document.surface.placeView.perform(Selector(("insertText:")), with: "!")
    XCTAssertTrue(document.isDirty)
    XCTAssertFalse(session.documentsToDiscard().isEmpty)
    XCTAssertEqual(changes, 1)

    try session.saveEdited()
    XCTAssertTrue(session.documentsToDiscard().isEmpty)
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "!hello")
    XCTAssertEqual(changes, 2)
  }

  func testOpenResolvesSymlinksSoSavingReachesTheTarget() throws {
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let target = try file("real.txt", "OLD")
    let link = target.deletingLastPathComponent().appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    let viaLink = try session.open(link, as: .pinned)
    let viaTarget = try session.open(target, as: .pinned)
    XCTAssertTrue(viaLink === viaTarget, "同じ実体は 1 文書")
    XCTAssertEqual(session.documents.count, 1)
    XCTAssertEqual(viaLink.url, target.resolvingSymlinksInPath())

    viaLink.surface.placeView.perform(Selector(("insertText:")), with: "NEW ")
    try session.saveEdited()
    XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "NEW OLD", "実体へ書かれる")
    let attributes = try FileManager.default.attributesOfItem(atPath: link.path)
    XCTAssertEqual(
      attributes[.type] as? FileAttributeType, .typeSymbolicLink, "リンクは通常ファイルにならない")
  }

  func testAPreviewReplacesThePreviewAtTheFront() throws {
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let a = try file("a.txt", "a")
    let b = try file("b.txt", "b")
    let c = try file("c.txt", "c")
    let docA = try session.open(a, as: .preview)
    XCTAssertTrue(session.preview === docA)
    try session.open(c, as: .pinned)

    var docB: EditorDocument?
    let count = try notifications(session) { docB = try session.open(b, as: .preview) }
    XCTAssertEqual(count, 1, "閉じる＋開くを 1 本で")
    XCTAssertEqual(
      session.documents.map(\.url.lastPathComponent), ["b.txt", "c.txt"], "前の仮が外れ、先頭に入る")
    XCTAssertTrue(session.preview === docB)
    XCTAssertTrue(session.activeDocument === docB)

    session.close(try XCTUnwrap(docB))
    XCTAssertNil(session.preview, "閉じれば仮無し")
    try session.open(a, as: .preview)
    XCTAssertEqual(session.documents.map(\.url.lastPathComponent), ["a.txt", "c.txt"], "仮が無くても先頭")
  }

  func testReopeningKeepsPinnedDocumentsAndPinsAPreview() throws {
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let pinned = try session.open(try file("a.txt", "a"), as: .pinned)
    let preview = try session.open(try file("b.txt", "b"), as: .preview)

    XCTAssertTrue(try session.open(pinned.url, as: .preview) === pinned)
    XCTAssertTrue(session.preview === preview, "普通の文書は仮に下がらず、仮の文書も残る")
    XCTAssertTrue(session.activeDocument === pinned)

    XCTAssertEqual(try notifications(session) { try session.open(preview.url, as: .pinned) }, 1)
    XCTAssertNil(session.preview, "普通に開き直すと普通になる")
    XCTAssertEqual(session.documents.count, 2)
  }

  func testPinOnlyPinsThePreview() throws {
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let pinned = try session.open(try file("a.txt", "a"), as: .pinned)
    let preview = try session.open(try file("b.txt", "b"), as: .preview)
    XCTAssertEqual(notifications(session) { session.pin(pinned) }, 0)
    XCTAssertEqual(notifications(session) { session.pin(preview) }, 1)
    XCTAssertNil(session.preview)
    try session.open(try file("c.txt", "c"), as: .preview)
    XCTAssertEqual(session.documents.count, 3, "固定した文書は入れ替わらない")
  }

  func testAPreviewIsPinnedTheMomentItIsEdited() throws {
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let saved = try session.open(try file("a.txt", "a"), as: .preview)
    try session.saveEdited()
    XCTAssertTrue(session.preview === saved, "保存では普通にならない")

    let count = notifications(session) {
      saved.surface.placeView.perform(Selector(("insertText:")), with: "!")
    }
    XCTAssertEqual(count, 1)
    XCTAssertNil(session.preview, "未保存になった瞬間に普通になる")
    try session.saveEdited()
    XCTAssertNil(session.preview, "保存しても仮に戻らない")

    try session.open(try file("b.txt", "b"), as: .preview)
    XCTAssertEqual(session.documents.count, 2, "編集した文書は入れ替わらない")
  }

  func testAPreviewThatCannotOpenKeepsThePreview() throws {
    let session = EditorSession(surfaces: EditorSurfaces(queriesRoot: nil), defaultScreen: .files)
    let preview = try session.open(try file("a.txt", "a"), as: .preview)
    let binary = try file("bin", "")
    try Data([0xff, 0xfe, 0xc3]).write(to: binary)
    let count = try notifications(session) {
      XCTAssertThrowsError(try session.open(binary, as: .preview))
    }
    XCTAssertEqual(count, 0)
    XCTAssertTrue(session.preview === preview)
    XCTAssertEqual(session.documents.count, 1)
  }
}
