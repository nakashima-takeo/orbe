import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private func type(_ text: String, at location: Int, on surface: MetalTextSurface) {
    surface.selectedRange = NSRange(location: location, length: 0)
    surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: text)
  }

  private func string(_ text: TextRope?) -> String? {
    text.map { String(decoding: $0.contiguousUnits(), as: UTF16.self) }
  }

  func testTypingInAnInlineDiffEditsTheDocumentAndTheRowsFollow() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "変更が出る") { $0.boundaries == [1] }
    let document = try XCTUnwrap(diff.document)
    XCTAssertTrue(document.waitUntilCaughtUp())
    let surface = try engine(diff.newSurface)
    tab.group.view.editor.focusDiff(surface)

    type("\nADDED", at: 7, on: surface)
    XCTAssertEqual(string(document.text), "one\nTWO\nADDED\nthree\nfour\n")
    XCTAssertTrue(document.isDirty)
    XCTAssertEqual(surface.rows.style(ofLine: 2), DiffStyle.added, "変更の区間に足した行はその場で追加")
    XCTAssertEqual(removedLines(surface.rows), [1])

    type("!", at: 24, on: surface)
    waitRows(diff, "変えていない行は、裏の結果で変更の行になる") {
      $0.style(ofLine: 4) == DiffStyle.modified && self.removedLines($0) == [1]
    }
  }

  func testTheRightSideOfASideBySideDiffIsEditedAndStaysAligned() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab(width: Self.sideWidth)
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    pumpMain(until: { diff.content == .ready && diff.oldSurface != nil }, "並列")
    let document = try XCTUnwrap(diff.document)
    XCTAssertTrue(document.waitUntilCaughtUp())
    let (left, right) = (try engine(diff.oldSurface), try engine(diff.newSurface))
    let oldLines = try XCTUnwrap(diff.old).text.lineCount
    let aligned = {
      left.rows.lastUnit(lineCount: oldLines)
        == right.rows.lastUnit(lineCount: document.text.lineCount)
    }
    tab.group.view.editor.focusDiff(right)

    type("\nnew", at: 13, on: right)
    XCTAssertEqual(string(document.text), "one\nTWO\nthree\nnew\nfour\n")
    XCTAssertTrue(aligned(), "足した直後も揃う")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertEqual(right.rows.style(ofLine: 3), DiffStyle.added, "足した行は追加")
    XCTAssertTrue(aligned(), "裏の結果の後も揃う")
    right.selectedRange = NSRange(location: 13, length: 4)
    right.placed.view.deleteBackward(nil)
    XCTAssertEqual(string(document.text), "one\nTWO\nthree\nfour\n", "前提: 足した行を消した")
    XCTAssertTrue(aligned(), "消した直後も揃う")
    XCTAssertTrue(document.waitUntilCaughtUp())
    XCTAssertTrue(aligned())
  }

  func testAddingLinesToAnUntrackedFileKeepsTheSideBySideAligned() throws {
    try repo.write("new.txt", "x\ny\n")
    let (tab, window) = tab(width: Self.sideWidth)
    let diff = try tab.group.editor.openDiff(id("new.txt", .workingTree))
    pumpMain(until: { diff.content == .ready && diff.oldSurface != nil }, "並列")
    let document = try XCTUnwrap(diff.document)
    let (left, right) = (try engine(diff.oldSurface), try engine(diff.newSurface))
    let oldLines = try XCTUnwrap(diff.old).text.lineCount
    let gap = {
      left.rows.lastUnit(lineCount: oldLines)
        - right.rows.lastUnit(lineCount: document.text.lineCount)
    }
    let opened = gap()
    tab.group.view.editor.focusDiff(right)

    for added in 1...3 {
      type("\n", at: 0, on: right)
      XCTAssertEqual(gap(), opened, "\(added) 行足した後も、揃い方は開いたときのまま")
    }
  }

  func testTheCompositionContinuesWhileTheRowsChangeUnderIt() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "変更が出る") { self.removedLines($0) == [1] }
    let document = try XCTUnwrap(diff.document)
    let surface = try engine(diff.newSurface)
    tab.group.view.editor.focusDiff(surface)
    surface.selectedRange = NSRange(location: 8, length: 5)
    let client = try XCTUnwrap(surface.placeView as? NSTextInputClient)
    let whole = NSRange(location: NSNotFound, length: 0)
    client.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: whole)

    waitRows(diff, "変換中の行の元の行が削除行に出る") { self.removedLines($0) == [1, 2] }
    XCTAssertTrue(client.hasMarkedText(), "削除行が差し込まれても変換は続く")
    resize(window, width: Self.sideWidth)
    pumpMain(until: { diff.oldSurface != nil }, "並列")
    XCTAssertTrue(diff.newSurface === surface, "前提: 同じ面")
    XCTAssertTrue(client.hasMarkedText(), "見せ方を切り替えても変換は続く")
    client.setMarkedText(
      "かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: whole)
    client.insertText("仮名", replacementRange: whole)
    XCTAssertFalse(client.hasMarkedText())
    XCTAssertEqual(string(document.text), "one\nTWO\n仮名\nfour\n")
  }

  func testEditingInADiffPutsTheDocumentIntoTheOpenDocuments() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("b.txt", "b\n")
    let (tab, window) = tab()
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    let document = try XCTUnwrap(diff.document)
    XCTAssertTrue(tab.group.editor.documents.isEmpty, "前提: 列は空")
    let surface = try engine(diff.newSurface)
    tab.group.view.editor.focusDiff(surface)

    type("Z", at: 0, on: surface)
    XCTAssertEqual(tab.group.editor.documents.map(\.url), [document.url], "未保存になった文書が列に入る")
    XCTAssertNil(tab.group.editor.previewURL, "普通の文書")
    XCTAssertEqual(tab.group.editor.screen, .changes, "画面は変わらない")
    XCTAssertEqual(tab.group.editor.documents.map(\.isDirty), [true], "列の文書が未保存")

    try tab.group.editor.openDiff(id("b.txt", .workingTree))
    XCTAssertEqual(tab.group.editor.documents.map(\.url), [document.url], "別の diff へ入れ替えても文書は残る")
    XCTAssertTrue(document.isDirty)
  }

  func testADocumentEditedInADiffEntersSecond() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("c.txt", "c\n")
    try repo.write("d.txt", "d\n")
    let (tab, window) = tab()
    let c = try tab.group.editor.open(repo.url("c.txt"), as: .pinned)
    let d = try tab.group.editor.open(repo.url("d.txt"), as: .pinned)
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    let document = try XCTUnwrap(diff.document)
    let surface = try engine(diff.newSurface)
    tab.group.view.editor.focusDiff(surface)

    type("Z", at: 0, on: surface)
    XCTAssertTrue(
      tab.group.editor.documents.elementsEqual([d, document, c], by: ===), "2 番目に入る")
    XCTAssertTrue(tab.group.editor.activeDocument === d, "今の文書は替わらない")
  }

  func testSavingFromTheDiffWritesTheDocument() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    let document = try XCTUnwrap(diff.document)
    let surface = try engine(diff.newSurface)
    tab.group.view.editor.focusDiff(surface)

    type("Z", at: 0, on: surface)
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("s")))
    XCTAssertFalse(document.isDirty)
    XCTAssertEqual(tab.group.editor.documents.map(\.isDirty), [false], "未保存が消える")
    XCTAssertEqual(
      try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "Zone\nTWO\nthree\nfour\n")

    type("Y", at: 0, on: surface)
    try repo.write("a.txt", "outside\n")
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("s")))
    let sheet = try XCTUnwrap(window.attachedSheet, "上書きの確認")
    window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
    XCTAssertEqual(
      try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "YZone\nTWO\nthree\nfour\n",
      "上書きで保存する")
    XCTAssertFalse(document.isDirty)
  }

  func testEditsAfterTheFileComesBackStillShiftTheProjectSearchMatches() throws {
    try repo.write("a.txt", "one\nneedle\nthree\nfour\n")
    let (tab, window) = tab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id("a.txt", .workingTree))
    waitRows(diff, "変更が出る") { !$0.isEmpty }
    let contents = try Data(contentsOf: repo.url("a.txt"))
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    pumpMain(until: { diff.document == nil && diff.content == .ready }, "消えたファイルの diff")
    try contents.write(to: repo.url("a.txt"))
    try XCTUnwrap(diff.rootObserver).rootFiles(diff.files, filesDidChange: .scanAll)
    waitRows(diff, "戻ったファイルの文書で並びが出る") { !$0.isEmpty }
    let search = pane.projectSearch
    pane.showProjectSearch(seed: nil)
    search.setPattern("needle")
    search.search()
    pumpMain(until: { search.phase == .done }, "検索が終わる")
    tab.group.editor.selectScreen(.changes)
    waitRows(diff, "戻った diff の並びが出る") { !$0.isEmpty }

    let surface = try engine(diff.newSurface)
    tab.group.view.editor.focusDiff(surface)
    type("abc", at: 4, on: surface)
    XCTAssertEqual(
      search.results["a.txt"]?.document?.ranges, [NSRange(location: 7, length: 6)], "一致は編集でずれる")
  }
}
