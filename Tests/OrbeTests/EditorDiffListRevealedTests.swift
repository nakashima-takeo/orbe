import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 一覧で見せたファイルより上に、見えている上端のファイルがあり、その本文が替わるとき——見せたファイルを画面の同じ所に保ち、
/// 利用者が操作した後は、上端のファイルの読んでいた行を保つ。
///
/// 壊れると何が起きるか: 上端のファイルの差分が読み直されると、見せたファイルが画面の下へ押し出される。スクロールして読み
/// 始めた後に、読んでいるファイルの上の方が書き換わると、読んでいた行が動く。
@MainActor
final class EditorDiffListRevealedTests: OrbeTestCase {
  func testReplacingTheTopFileKeepsTheRevealedFileUntilUserInput() throws {
    let surfaces = EditorSurfaces(queriesRoot: nil)
    let keys = ["top.swift", "shown.swift"].map {
      EditorDiff.Key(root: "/work", path: $0, kind: .staged)
    }
    let sources = [
      keys[0]: ReplacedSides(old: 1, new: 0..<40), keys[1]: ReplacedSides(old: 1, new: 0..<3),
    ]
    let list = try EditorDiffList(
      shape: .files, files: keys, surfaces: surfaces,
      documentStack: { _ in preconditionFailure("ステージ済みの差分は文書の面を借りない") },
      makeDiff: { EditorDiff(id: $0, source: sources[$0]!, surfaces: surfaces) })
    defer { list.close() }
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    list.present(.inline, widths: DiffSideSplit.Widths(left: 400, right: 400))
    pumpMain(
      until: { keys.allSatisfy { list.diff(of: $0)?.placement == .placed } }, "前提: 両方の区画を用意する")
    try XCTUnwrap(list.diff(of: keys[1])?.newSurface).reveal(
      from: RowPosition(line: 0), to: RowPosition(line: 2), policy: .minimal, motion: .instant)
    stack.place.flush()
    XCTAssertEqual(stack.visibleSections.first, AnyHashable(keys[0]), "前提: 見せたファイルは上端に来ない")

    let shownTop = { () throws -> Double in
      let index = try XCTUnwrap(stack.index(of: AnyHashable(keys[1])))
      return stack.geometry.top(index) - stack.shownPosition.y
    }
    let replaceTop = { (old: Int, new: Range<Int>) in
      sources[keys[0]]?.old = old
      sources[keys[0]]?.new = new
      sources[keys[0]]?.onChange?(.material)
      pumpMain(
        until: {
          let diff = list.diff(of: keys[0])
          return diff?.newRevision?.text.lineCount == new.count + 1 && diff?.placement == .placed
            && diff?.carried == nil
        }, "前提: 上端のファイルの新しい本文が載る")
      stack.place.flush()
    }
    let before = try shownTop()
    replaceTop(2, 0..<60)
    XCTAssertEqual(try shownTop(), before, accuracy: 0.001, "見せたファイルは動かない")

    stack.userDidInput()
    let line = try XCTUnwrap(list.diff(of: keys[0])?.newSurface?.viewport.top.line)
    XCTAssertGreaterThan(line, 0, "前提: 上端のファイルの途中の行が先頭に見えている")
    replaceTop(2, -20..<60)
    XCTAssertEqual(
      list.diff(of: keys[0])?.newSurface?.viewport.top.line, line + 20,
      "操作の後は、上端のファイルの読んでいた行を保つ（その上に 20 行増えた）")
  }
}

/// 両側を丸ごと置き換える差分を返す出どころ（その場で中身が決まる。git を読まない）。古い側は 1 行、新しい側は番号 `new` の行。
@MainActor
private final class ReplacedSides: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  var old: Int
  var new: Range<Int>

  init(old: Int, new: Range<Int>) {
    self.old = old
    self.new = new
  }

  func resolve() -> EditorDiff.Resolution {
    .revisionsReplacing(
      EditorDiff.SideTexts(old: "old \(old)\n", new: new.map { "new \($0)\n" }.joined()))
  }

  var isCaughtUp: Bool { true }
}
