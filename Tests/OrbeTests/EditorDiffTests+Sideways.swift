import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 横へ送っていた折り返さない文書は、個別の差分からでも一覧の差分からでも、戻ると差分へ行く前の横の位置に在る。
///
/// 壊れると何が起きるか: 長い行の右側を読んでいた文書が、差分を見て戻るたびに左端へ戻る。
extension EditorDiffTests {
  func testAnUnwrappedDocumentComesBackFromItsDiffAtItsSidewaysPosition() throws {
    let scrolled = try scrolledSideways()
    let pane = scrolled.tab.group.view.editor
    let diff = try scrolled.tab.group.editor.openDiff(id("a.txt", .workingTree), keeping: nil)
    scrolled.tab.group.editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    waitRows(diff, "変更が出る") { !$0.isEmpty }

    try assertComesBack(scrolled)
  }

  func testAnUnwrappedDocumentComesBackFromAListAtItsSidewaysPosition() throws {
    let scrolled = try scrolledSideways()
    let editor = scrolled.tab.group.editor
    editor.selectScreen(.changes)
    let list = try editor.showDiffList(
      .section(.changes), files: [id("a.txt", .workingTree)], lead: nil)
    scrolled.tab.group.view.editor.layoutSubtreeIfNeeded()
    pumpMain(
      until: { list.diff(of: self.id("a.txt", .workingTree))?.content == .ready }, "区画の差分が揃う")
    XCTAssertTrue(
      list.diff(of: id("a.txt", .workingTree))?.document === scrolled.document,
      "前提: 区画の新しい側は開いている文書")

    try assertComesBack(scrolled)
  }

  // MARK: - 足場

  /// 横へ送った文書と、その横の位置。
  private struct Scrolled {
    let tab: TerminalTab
    let document: EditorDocument
    let x: Double
  }

  /// 長い行の作業ツリーの変更 a.txt を、折り返さない見え方の Files で開いて横へ送る。
  private func scrolledSideways() throws -> Scrolled {
    let lines = (0..<60).map { "line \($0) " + String(repeating: "x", count: 300) }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    var changed = lines
    changed[30] = "CHANGED 30"
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")
    let (tab, _) = tab(style: EditorStyle.unwrapped)
    let document = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    tab.group.editor.selectScreen(.files)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    let surface = try engine(document.surface)
    // 横の範囲は描画スレッドが組んだ行で測る——撮影はその場で出してコマを組む。
    pumpMain(
      until: {
        _ = surface.snapshot()
        return surface.scrollState().limits.maximum.x > 400
      }, "長い行を測る")
    surface.scroll(toX: 400)
    surface.flush()
    XCTAssertEqual(surface.scrollPosition.x, 400, "前提: 横へ送れる")
    return Scrolled(tab: tab, document: document, x: surface.scrollPosition.x)
  }

  /// 文書を Files で見せ直すと、差分へ行く前の横の位置に在る。
  private func assertComesBack(_ scrolled: Scrolled, line: UInt = #line) throws {
    scrolled.tab.group.editor.show(scrolled.document)
    scrolled.tab.group.view.editor.layoutSubtreeIfNeeded()
    let surface = try engine(scrolled.document.surface)
    surface.flush()
    XCTAssertEqual(surface.scrollPosition.x, scrolled.x, "差分へ行く前の横の位置", line: line)
  }
}
