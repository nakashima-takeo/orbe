import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private func bareFaces() -> GroupFaces {
    GroupFaces(group: TabGroup(key: repo.root), editorSurfaces: EditorSurfaces(queriesRoot: nil))
  }

  func testTheAbsorbedGroupsDiffIsNotCarriedAndItsGoingAwayIsSafe() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("b.txt", "b\n")
    let (dest, _) = tab()
    dest.faces.editor.show(try dest.faces.editor.open(repo.url("b.txt"), as: .pinned))
    weak var gone: GroupFaces?
    weak var released: EditorDiff?
    try {
      let from = bareFaces()
      gone = from
      let diff = try from.editor.openDiff(id("a.txt", .workingTree))
      released = diff
      waitRows(diff, "元の連で見せている") { !$0.isEmpty }
      dest.faces.absorb(from)
    }()
    XCTAssertNil(gone, "前提: 元の連は解放された")
    XCTAssertNil(released, "元の連の diff は手放される")
    XCTAssertNil(dest.faces.editor.diff(on: .changes), "行き先の Changes の diff は変わらない（Files の画面）")
    XCTAssertEqual(dest.faces.editor.documents.map(\.url), [repo.url("b.txt")])
    try repo.write("a.txt", "one\nTWO\nthree\n")
    let files = RootFiles.shared(for: repo.root)
    pumpMain(until: { files.status?.badge(of: "a.txt") == .modified }, "元の連の解放後の書き換え")
  }

  func testAbsorbDoesNotCarryTheShownDiffsLookOntoTheDestinationsFileTab() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (dest, _) = tab()
    let document = try dest.faces.editor.open(repo.url("a.txt"), as: .pinned)
    dest.faces.editor.show(document)
    let from = bareFaces()
    let diff = try from.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "元の連で見せている") { !$0.isEmpty }

    dest.faces.absorb(from)

    let surface = try engine(document.surface)
    XCTAssertEqual(surface.presentation, dest.faces.view.editor.documentLook.presentation)
    XCTAssertTrue(surface.rows.isEmpty)
  }

  func testAbsorbKeepsAFileTemporaryWhenTheDiffAlreadyHasItsDocument() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("b.txt", "b\n")
    let (dest, _) = tab()
    let diff = try dest.faces.editor.openDiff(id("a.txt", .workingTree))
    let from = bareFaces()
    _ = try from.editor.open(repo.url("a.txt"), as: .preview)

    dest.faces.absorb(from)

    XCTAssertTrue(dest.faces.editor.documents.first === diff.document)
    _ = try dest.faces.editor.open(repo.url("b.txt"), as: .preview)
    XCTAssertEqual(dest.faces.editor.documents.map(\.url), [repo.url("b.txt")])
  }

  func testAbsorbLeavesOneDocumentPerFileAcrossTheDocumentsAndTheDiff() throws {
    try repo.write("b.txt", "b\n")
    let (dest, _) = tab()
    let from = bareFaces()
    let b = try dest.faces.editor.open(repo.url("b.txt"), as: .pinned)
    b.surface.placeView.perform(Selector(("insertText:")), with: "m")
    let destDiff = try dest.faces.editor.openDiff(id("a.txt", .workingTree))
    waitRows(destDiff, "行き先で見せている") { _ in true }
    let a = try from.editor.open(repo.url("a.txt"), as: .pinned)
    a.surface.placeView.perform(Selector(("insertText:")), with: "t")

    dest.faces.absorb(from)

    XCTAssertTrue(destDiff.document === a, "行き先の diff は元の未保存の文書を使う")
    XCTAssertEqual(dest.faces.editor.documents.map(\.url), [b.url, a.url])
    let surface = try engine(a.surface)
    pumpMain(
      until: { surface.placed.view.isDescendant(of: dest.faces.view.editor) },
      "見せている diff は、勝った文書で並びを置けたらその面を出す")
    XCTAssertEqual(dest.faces.editor.documents.map(\.isDirty), [true, true], "未保存が割れない")
    XCTAssertEqual(dest.faces.unsavedDocuments().count, 2, "確認は実体ごとに 1 件")
  }
}
