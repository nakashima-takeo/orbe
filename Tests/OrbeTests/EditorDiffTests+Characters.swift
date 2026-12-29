import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private struct Marked: Equatable {
    var document: [String] = []
    var inserted: [String] = []
  }

  private func marked(_ surface: (any TextSurface)?) -> Marked? {
    guard let surface = surface as? MetalTextSurface, let content = surface.bodySite.sourceContent
    else { return nil }
    return Marked(
      document: lines(surface.characters.document, in: content.text),
      inserted: zip(surface.characters.sources, surface.inserted).flatMap {
        lines($0, in: $1.content.text)
      })
  }

  private func lines(_ rows: SurfaceCharacters.Rows, in text: TextRope) -> [String] {
    let texts = String(decoding: text.contiguousUnits(), as: UTF16.self)
      .components(separatedBy: "\n")
    return rows.entries.map { entry in
      var line = Array(texts[entry.row.line].utf16)
      for span in rows.spans[entry.spans].reversed() {
        let isAdded = span.style == DiffStyle.addedCharacters
        let columns = span.columns.clamped(to: 0..<line.count)
        line.insert(contentsOf: (isAdded ? "+}" : "-]").utf16, at: columns.upperBound)
        line.insert(contentsOf: (isAdded ? "{+" : "[-").utf16, at: columns.lowerBound)
      }
      return String(decoding: line, as: UTF16.self)
    }
  }

  private func waitMarked(
    _ diff: EditorDiff, left: Marked, right: Marked, _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { marked(diff.oldSurface) == left && marked(diff.newSurface) == right }, message,
      file: file, line: line)
    XCTAssertEqual(marked(diff.oldSurface), left, message, file: file, line: line)
    XCTAssertEqual(marked(diff.newSurface), right, message, file: file, line: line)
  }

  func testTheLeftMarksRemovedAndTheRightMarksAddedCharacters() throws {
    let kinds: [(path: String, kind: EditorDiff.Kind)] = [
      ("work.txt", .workingTree), ("index.txt", .staged),
    ]
    for (path, _) in kinds { try repo.write(path, "let limit = 4096\n") }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "limit"]).isSuccess)
    for (path, _) in kinds { try repo.write(path, "let limit = 64\n") }
    XCTAssertTrue(repo.git(["add", "index.txt"]).isSuccess)
    let (tab, _) = tab(width: Self.sideWidth)
    for (path, kind) in kinds {
      let diff = try tab.group.editor.openDiff(id(path, kind))
      waitMarked(
        diff, left: Marked(document: ["let limit = [-4096-]"]),
        right: Marked(document: ["let limit = {+64+}"]), path)
    }
  }

  func testTheMarksFollowTheResultsAndThePresentation() throws {
    try repo.write("n.txt", "let area = measure(width, height, 64)\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "area"]).isSuccess)
    try repo.write("n.txt", "let area = measure(width, height, 256)\n")
    let (tab, window) = tab(width: Self.sideWidth)
    let document = try tab.group.editor.open(repo.url("n.txt"), as: .pinned)
    pumpMain(
      until: { document.hunksAreCurrent && !document.hunks.isEmpty }, "前提: ガターの行差分が届いている")
    let diff = try tab.group.editor.openDiff(id("n.txt", .workingTree))
    waitMarked(
      diff, left: Marked(document: ["let area = measure(width, height, [-64-])"]),
      right: Marked(document: ["let area = measure(width, height, {+256+})"]), "開いた後")
    pumpMain(until: { diff.isCaughtUp }, "前提: 開いた後の取り直しが済んでいる")

    document.surface.replaceAll(with: "let area = measure(depth, height, 256)\n")
    let left = Marked(document: ["let area = measure([-width-], height, [-64-])"])
    let right = Marked(document: ["let area = measure({+depth+}, height, {+256+})"])
    XCTAssertTrue(document.waitUntilCaughtUp(), "前提: 打った後の裏の結果を受け取っている")
    XCTAssertEqual(marked(diff.oldSurface), left, "行の中だけを書き換えた結果が届いた直後の左")
    XCTAssertEqual(marked(diff.newSurface), right, "行の中だけを書き換えた結果が届いた直後の右")

    resize(window, width: 900)
    pumpMain(until: { diff.presented == .inline }, "インライン")
    XCTAssertEqual(
      try changes(diff, ofLine: 0), [["width", "64"], ["depth", "256"]], "インラインの消えた字と増えた字")
    resize(window, width: Self.sideWidth)
    waitMarked(diff, left: left, right: right, "並列に戻した後")
    let surface = try engine(document.surface)
    XCTAssertTrue(surface.rows.insertedCharacters.characters.isEmpty, "並列の面には、差し込みが残らない")

    resize(window, width: 900)
    pumpMain(until: { diff.presented == .inline }, "もう一度インライン")
    XCTAssertFalse(surface.rows.insertedCharacters.characters.isEmpty, "前提: 差し込みがある")
    tab.group.editor.show(document)
    XCTAssertEqual(marked(surface), Marked(), "コードの見え方の面には、範囲が残らない")
    XCTAssertTrue(surface.rows.insertedCharacters.characters.isEmpty, "コードの見え方の面には、差し込みが残らない")
  }

  func testAllChangesMarksEachStepAgainstItsOwnVersion() throws {
    let text = { (lines: [String]) in lines.joined(separator: "\n") + "\n" }
    let work = text([
      "// A", "// 手元", "// B", "// 追加", "let first = 2", "// C", "let second = 3", "// D",
      "let third = 3",
    ])
    try repo.write(
      "n.txt",
      text(["// A", "// B", "let first = 1", "// C", "let second = 1", "// D", "let third = 1"]))
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "head"]).isSuccess)
    try repo.write(
      "n.txt",
      text([
        "// A", "// B", "// 追加", "let first = 2", "// C", "let second = 1", "// D",
        "let third = 2",
      ]))
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    try repo.write("n.txt", work)
    let (tab, _) = tab(width: Self.sideWidth)
    let diff = try tab.group.editor.openDiff(id("n.txt", .allChanges))
    let left = Marked(
      document: ["let first = [-1-]", "let second = [-1-]", "let third = [-1-]"],
      inserted: ["let third = [-2-]"])
    let right = Marked(
      document: ["let first = {+2+}", "let second = {+3+}", "let third = {+3+}"],
      inserted: ["let third = {+2+}"])
    waitMarked(diff, left: left, right: right, "開いた後")

    let document = try XCTUnwrap(diff.document)
    document.surface.replaceAll(with: "\n" + work)
    XCTAssertFalse(document.hunksAreCurrent, "前提: 裏の結果が届く前")
    XCTAssertEqual(marked(diff.oldSurface), left, "改行の直後")
    XCTAssertEqual(marked(diff.newSurface), right, "改行の直後")
    pumpMain(until: { document.hunksAreCurrent }, "裏の結果")
    waitMarked(diff, left: left, right: right, "裏の結果が届いた後")
  }
}
