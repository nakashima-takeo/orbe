import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// diff の面の畳みの帯——diff が面に載せる帯の見え方と、帯を押したときに開く区間。壊れると、並列の右の面に字が出る・
/// 帯を押しても開かない・別の区間が開く。
extension EditorDiffTests {
  /// 字とアイコンを出す帯（テストの言語）。
  static let labeledBand = DiffFoldBand.labeled(language)

  /// 見せ方の構成 `presentation` に、面の帯 `band` を添えたもの（diff が面に載せる見え方）。
  static func banded(_ presentation: SurfacePresentation, _ band: FoldBand) -> SurfacePresentation {
    var presentation = presentation
    presentation.foldBand = band
    return presentation
  }

  /// 帯を押すと、その帯の畳みの区間だけが開き、ほかの畳みは畳んだまま。
  func testPressingABandOpensOnlyItsFold() throws {
    var lines = (0..<200).map { "line \($0)" }
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    lines[100] = "changed 100"
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("long.txt", .workingTree), keeping: nil)
    waitRows(diff, "先頭と末尾を畳む") { $0.foldCount == 2 }
    let surface = try engine(diff.newSurface)
    XCTAssertEqual(surface.rows.fold(0), 0..<97, "前提")
    XCTAssertEqual(surface.rows.fold(1), 104..<201, "前提")

    diff.surface(surface, didPressFold: 1)
    XCTAssertEqual(surface.rows.foldCount, 1)
    XCTAssertEqual(surface.rows.fold(0), 0..<97, "押していない畳みは畳んだまま")
    XCTAssertTrue(shows(surface, line: 104))
  }

  /// 畳んだ行に在るキャレットのまま打つと（Files で置いたキャレットのまま diff で打つ）、その畳みだけが開き、打った行が
  /// 見える。
  func testTypingWithTheCaretInAFoldOpensItAndShowsTheCaret() throws {
    var lines = (0..<200).map { "line \($0)" }
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    lines[100] = "changed 100"
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("long.txt", .workingTree), keeping: nil)
    waitRows(diff, "先頭と末尾を畳む") { $0.foldCount == 2 }
    pumpMain(until: { diff.placement == .placed }, "位置を決める")
    let surface = try engine(diff.newSurface)
    let caretLine = 150
    XCTAssertFalse(shows(surface, line: caretLine), "前提: 末尾の畳みの中")
    surface.selectedRange = NSRange(
      location: surface.currentContent!.text.lineStart(caretLine), length: 0)

    surface.placed.view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))

    XCTAssertTrue(shows(surface, line: caretLine), "打った行が見える")
    XCTAssertEqual(
      (0..<surface.rows.foldCount).map(surface.rows.fold), [0..<97], "キャレットの無い畳みは畳んだまま")
  }
}
