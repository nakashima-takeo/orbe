import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class EditorDiffListRevealedTests: OrbeTestCase {
  func testWrappingAboveTheFirstChangeKeepsTheRowInBothSingleAndListViews() throws {
    let surfaces = EditorSurfaces(queriesRoot: nil)
    let key = EditorDiff.Key(root: "/work", path: "file.swift", kind: .staged)
    let prefix = String(repeating: "word ", count: 24) + "\ncontext\n"
    let texts = EditorDiff.SideTexts(old: prefix + "old\n", new: prefix + "new\n")
    for shape in [EditorDiffList.Shape.single, .files] {
      let list = try EditorDiffList(
        shape: shape, files: [key], surfaces: surfaces,
        documentStack: { _ in preconditionFailure("ステージ済みの差分は文書の面を借りない") },
        makeDiff: { EditorDiff(id: $0, source: ListPerfSource(texts), surfaces: surfaces) })
      defer { list.close() }
      let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
      let resize = { (width: CGFloat) in
        stack.viewStateDidChange(
          size: CGSize(width: width, height: 480), scale: 2, space: FrameMaterial.defaultSpace,
          visible: false)
        stack.place.flush()
      }
      resize(1400)
      list.present(.inline, widths: DiffSideSplit.Widths(left: 700, right: 700))
      pumpMain(until: { list.diff(of: key)?.placement == .placed }, "最初の変更行の位置が確定する")
      let diff = try XCTUnwrap(list.diff(of: key))
      XCTAssertEqual(diff.revisionHunks, [LineHunk(old: 2..<3, new: 2..<3)], "\(shape)")
      let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
      if shape == .files { list.reveal(.line(DiffLine(version: .new, line: 2)), in: key) }
      stack.place.flush()
      let before = surface.rows.y(ofLine: 2)
      let top = before - surface.scrollPosition.y
      resize(400)
      let after = surface.rows.y(ofLine: 2)
      XCTAssertGreaterThan(after, before, "\(shape)")
      XCTAssertEqual(after - surface.scrollPosition.y, top, accuracy: 0.001, "\(shape)")
    }
  }

  func testReplacingTheTopFileKeepsTheRevealedFileUntilUserInput() throws {
    let surfaces = EditorSurfaces(queriesRoot: nil)
    let keys = ["top.swift", "shown.swift"].map {
      EditorDiff.Key(root: "/work", path: $0, kind: .staged)
    }
    let lines = { (numbers: Range<Int>) in numbers.map { "new \($0)\n" }.joined() }
    let sources = [
      keys[0]: MutableStageSource(old: "old 1\n", new: lines(0..<40)),
      keys[1]: MutableStageSource(old: "old 1\n", new: lines(0..<3)),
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
      sources[keys[0]]?.update(old: "old \(old)\n", new: lines(new))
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
    let topLine = { list.diff(of: keys[0])?.newSurface?.viewport.top.line }
    let line = try XCTUnwrap(topLine())
    XCTAssertGreaterThan(line, 0, "前提: 上端のファイルの途中の行が先頭に見えている")
    replaceTop(3, 0..<80)
    XCTAssertEqual(topLine(), line, "操作の後は、見せたファイルに合わせて読んでいた行を動かさない（その下に 20 行増えた）")
    replaceTop(3, -20..<80)
    XCTAssertEqual(topLine(), line + 20, "上端のファイルの読んでいた行を保つ（その上に 20 行増えた）")
  }
}
