import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 書き換えた行を 1 行にまとめた差分の右クリックのメニュー——まとまった行は、本文・行番号・消えた字のどこを押しても、ステージと破棄では
/// 古い側の行と新しい側の行の両方、コピーと行番号では新しい側の 1 行になる。
///
/// 壊れると何が起きるか。書き換えた行をステージすると、古い行と新しい行が index に並ぶか、行が消える。コピーした行に、本文に無い字が
/// 混ざる。エージェントに渡した行番号が、古い側の行を指す。
extension EditorDiffStageTests {
  /// 本文・行番号・消えた字のどこを押しても、メニューの項目と対象が同じ。ステージは、古い行を新しい行に置き換える。
  func testAMergedLineIsTheSameTargetWhereverItIsPressed() throws {
    try commitSource()
    try writeSource(["// NEW"] + source([3: "depth", 8: "depth"]))
    let (tab, _) = makeTab()
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "m.txt")
    let surface = try XCTUnwrap(opened.diff.newSurface as? MetalTextSurface)
    XCTAssertEqual(opened.diff.presented, .inline, "前提: インライン")
    XCTAssertEqual(surface.rows.style(ofLine: 4), DiffStyle.modified, "前提: まとまった行")

    for (label, x) in places {
      let menu = try menu(opened.list, "m.txt", .document(4), x: x)
      XCTAssertEqual(
        groups(menu),
        [
          [.menuCut, .menuCopy, .menuPaste, .editorMenuCopyPathWithLine].map(title),
          [.editorScmStage, .editorMenuOpenFile, .editorMenuEnterReferenceInTerminal].map(title),
          [title(.editorScmDiscard)],
        ], label)
      XCTAssertEqual(try copied(menu), code(3, "depth"), label)
      XCTAssertEqual(try reference(menu), "m.txt:5", "\(label): 新しい側の行番号")
      XCTAssertEqual(surface.selectedRange.length, 0, label)
    }

    try choose(
      .editorScmStage, in: try menu(opened.list, "m.txt", .document(4), x: places[2].x))
    pumpMain(until: { self.index("m.txt").contains(self.code(3, "depth")) }, "ステージされる")
    XCTAssertEqual(
      index("m.txt"), source([3: "depth"]) + [""], "古い行と入れ替わり、ほかのかたまりは入らない")
  }

  /// 消えた字の上からの破棄は、新しい行を古い行へ戻す。
  func testDiscardingFromARemovedCharacterRestoresTheOldLine() throws {
    try commitSource()
    try writeSource(source([3: "depth", 8: "depth"]))
    let (tab, _) = makeTab()
    let pane = tab.group.view.editor
    let list = try openAllChangesPane(pane, path: "m.txt").list
    try choose(.editorScmDiscard, in: try menu(list, "m.txt", .document(3), x: places[2].x))
    XCTAssertEqual(work("m.txt", 3), code(3, "depth"), "確かめるまで破棄しない")
    pane.confirm.confirm()
    pumpMain(until: { self.work("m.txt", 3) == self.code(3, "width") }, "古い行へ戻る")
    XCTAssertEqual(
      try String(contentsOf: repo.url("m.txt"), encoding: .utf8),
      source([8: "depth"]).joined(separator: "\n") + "\n", "行は増えも減りもしない")
  }

  /// 続くまとまった行のうち番号で選んだ行の、消えた字の上を押すと、選んだ行だけが対象になる。件数は、まとまった行を 1 行と数える。
  func testOnlyTheMergedLinesSelectedByNumberAreTheTarget() throws {
    try commitSource()
    try writeSource(source([3: "depth", 4: "depth", 5: "depth"]))
    let (tab, _) = makeTab()
    let opened = try openAllChangesPane(tab.group.view.editor, path: "m.txt")
    let surface = try XCTUnwrap(opened.diff.newSurface as? MetalTextSurface)
    for line in 3...4 {
      opened.diff.surface(
        surface,
        didSelectNumbers: .toggle(.document(line), group: DiffStageBucket.unstaged.rawValue))
    }

    let menu = try menu(opened.list, "m.txt", .document(3), x: places[2].x)
    let stage = L10n.format(.editorDiffStageSelectedOther, .ja, 2)
    XCTAssertEqual(
      groups(menu).dropFirst(),
      [
        [stage] + [.editorMenuOpenFile, .editorMenuEnterReferenceInTerminal].map(title),
        [L10n.format(.editorDiffDiscardSelectedOther, .ja, 2)],
      ])
    XCTAssertEqual(try copied(menu), [code(3, "depth"), code(4, "depth")].joined(separator: "\n"))
    XCTAssertEqual(try reference(menu), "m.txt:4-5")
    menu.performActionForItem(at: menu.indexOfItem(withTitle: stage))
    pumpMain(until: { self.index("m.txt").contains(self.code(4, "depth")) }, "選んだ行がステージされる")
    XCTAssertEqual(
      index("m.txt"), source([3: "depth", 4: "depth"]) + [""], "選んでいない行は、古い行のまま")
  }

  /// 本文の選択の中の、消えた字の上を押しても、選択は残り、コピーに消えた字は入らない。
  func testCopyingASelectionOverRemovedCharactersTakesOnlyTheText() throws {
    try commitSource()
    try writeSource(source([3: "depth", 4: "depth"]))
    let (tab, _) = makeTab()
    let opened = try openAllChangesPane(tab.group.view.editor, path: "m.txt")
    let surface = try XCTUnwrap(opened.diff.newSurface as? MetalTextSurface)
    let text = try XCTUnwrap(surface.currentContent?.text)
    let selection = NSRange(
      location: text.lineStart(3), length: text.lineStart(5) - 1 - text.lineStart(3))
    surface.selectedRange = selection

    let menu = try menu(opened.list, "m.txt", .document(3), x: places[2].x)
    XCTAssertEqual(surface.selectedRange, selection)
    XCTAssertEqual(try copied(menu), [code(3, "depth"), code(4, "depth")].joined(separator: "\n"))
    XCTAssertEqual(try reference(menu), "m.txt:4-5")
  }

  /// 折り返したまとまった行は、2 段目の本文と行番号の列でも、1 段目と同じ対象になる。
  func testTheSecondSegmentOfAWrappedMergedLineIsTheSameTarget() throws {
    let tail = (0..<60).map { "word\($0)" }.joined(separator: " ")
    let lines = { (name: String) in ["head", "let v = compute(\(name)) // \(tail)", "tail"] }
    try repo.write("m.txt", lines("width").joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "m.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "m"]).isSuccess)
    try writeSource(lines("depth"))
    let (tab, _) = makeTab()
    let opened = try openAllChangesPane(tab.group.view.editor, path: "m.txt")
    let surface = try XCTUnwrap(opened.diff.newSurface as? MetalTextSurface)
    XCTAssertEqual(surface.rows.style(ofLine: 1), DiffStyle.modified, "前提: まとまった行")
    XCTAssertGreaterThan(surface.rows.segments(ofLine: 1), 2, "前提: 折り返している")
    for (label, x) in places.prefix(2) {
      let menu = try menu(opened.list, "m.txt", .document(1), segment: 1, x: x)
      XCTAssertNotNil(menu.item(withTitle: title(.editorScmStage)), label)
      XCTAssertEqual(try copied(menu), lines("depth")[1], label)
      XCTAssertEqual(try reference(menu), "m.txt:2", label)
    }
  }

  // MARK: - ステージ済みと未ステージの重なり

  /// ステージした後にもう一度書き換えた行は、上段がステージ済み（HEAD → index）、下段が未ステージ（index → 作業ツリー）の対象になる。
  /// どちらも、コピーはその段の新しい側の行、行番号は今の行の番号。重なりの外のステージ済みの行も同じ。
  func testEachStepOfAnOverlapTargetsItsOwnChange() throws {
    let opened = try openOverlap(width: 900)
    XCTAssertEqual(opened.diff.presented, .inline, "前提: インライン")
    let (stage, unstage, discard) = (
      title(.editorScmStage), title(.editorScmUnstage), title(.editorScmDiscard)
    )
    for (label, x) in places {
      let upper = try menu(
        opened.list, "m.txt", .inserted(source: 0, line: 3), bucket: .staged, x: x)
      XCTAssertNotNil(upper.item(withTitle: unstage), "上段の\(label)")
      XCTAssertNil(upper.item(withTitle: stage), "上段の\(label)")
      XCTAssertNil(upper.item(withTitle: discard), "上段の\(label)")
      XCTAssertEqual(try copied(upper), code(3, "depth"), "上段の\(label): index の行")
      XCTAssertEqual(try reference(upper), "m.txt:5", "上段の\(label)")

      let lower = try menu(opened.list, "m.txt", .document(4), x: x)
      XCTAssertNotNil(lower.item(withTitle: stage), "下段の\(label)")
      XCTAssertNil(lower.item(withTitle: unstage), "下段の\(label)")
      XCTAssertNotNil(lower.item(withTitle: discard), "下段の\(label)")
      XCTAssertEqual(try copied(lower), code(3, "count"), "下段の\(label)")
      XCTAssertEqual(try reference(lower), "m.txt:5", "下段の\(label)")

      let outside = try menu(opened.list, "m.txt", .document(9), x: x)
      XCTAssertNotNil(outside.item(withTitle: unstage), "重なりの外の\(label)")
      XCTAssertEqual(try copied(outside), code(8, "depth"), "重なりの外の\(label)")
      XCTAssertEqual(try reference(outside), "m.txt:10", "重なりの外の\(label)")
    }

    let upper = try menu(
      opened.list, "m.txt", .inserted(source: 0, line: 3), bucket: .staged, x: places[2].x)
    try choose(.editorScmUnstage, in: upper)
    pumpMain(until: { self.index("m.txt").contains(self.code(3, "width")) }, "上段が解除される")
    XCTAssertEqual(
      index("m.txt"), source([8: "depth"]) + [""], "index の行が HEAD の行に戻り、ほかの行は残る")
    XCTAssertEqual(work("m.txt", 4), code(3, "count"), "作業ツリーは変わらない")
  }

  /// 番号で選んだ上段のまとまった行は、index の行 1 つとしてコピーする。
  func testTheUpperStepSelectedByNumberIsCopiedAsTheIndexLine() throws {
    let opened = try openOverlap(width: 900)
    let surface = try XCTUnwrap(opened.diff.newSurface as? MetalTextSurface)
    opened.diff.surface(
      surface,
      didSelectNumbers: .toggle(
        .inserted(source: 0, line: 3), group: DiffStageBucket.staged.rawValue))
    let menu = try menu(opened.list, "m.txt", .inserted(source: 0, line: 3), bucket: .staged)
    XCTAssertNotNil(
      menu.item(withTitle: L10n.format(.editorDiffUnstageSelectedOne, .ja, 1)), "1 行と数える")
    XCTAssertEqual(try copied(menu), code(3, "depth"))
    XCTAssertEqual(try reference(menu), "m.txt:5")
  }

  /// 左右の差分では、押した側の行をコピーする。行番号は、どちらの側でも、書き換えた今の行の番号。
  func testTheSidesOfAnOverlapCopyThePressedSide() throws {
    let opened = try openOverlap(width: 1280, waitForSide: true)
    struct Case {
      let row: NumberSelectRow
      let isLeft: Bool
      let bucket: DiffStageBucket
      let copied: String
    }
    let cases = [
      Case(row: .document(3), isLeft: true, bucket: .staged, copied: "width"),
      Case(row: .inserted(source: 0, line: 3), isLeft: false, bucket: .staged, copied: "depth"),
      Case(row: .inserted(source: 0, line: 3), isLeft: true, bucket: .unstaged, copied: "depth"),
      Case(row: .document(4), isLeft: false, bucket: .unstaged, copied: "count"),
    ]
    for sample in cases {
      let label = "\(sample.isLeft ? "左" : "右")の \(sample.bucket)"
      let menu = try menu(
        opened.list, "m.txt", sample.row, onOldSide: sample.isLeft, bucket: sample.bucket)
      let isStaged = sample.bucket == .staged
      XCTAssertEqual(menu.item(withTitle: title(.editorScmUnstage)) != nil, isStaged, label)
      XCTAssertEqual(menu.item(withTitle: title(.editorScmStage)) != nil, !isStaged, label)
      XCTAssertEqual(try copied(menu), code(3, sample.copied), label)
      XCTAssertEqual(try reference(menu), "m.txt:5", label)
    }
  }

  /// 続けて書き換えた行の先頭でない行を、左右の差分の左か重なりの上段で押しても、行番号は、その行を書き換えた今の行の番号になる。
  func testALaterMergedLineRefersToItsOwnCurrentLine() throws {
    try commitSource()
    try writeSource(["// NEW"] + source([3: "count", 4: "count"]))
    let (wide, _) = makeTab(width: 1280)
    let single = try open(key("m.txt", .workingTree), in: wide)
    pumpMain(until: { single.single?.oldSurface != nil }, "並列になる")
    let changed = try menu(single, "m.txt", .document(4), onOldSide: true)
    XCTAssertEqual(try copied(changed), code(4, "width"), "前提: 左の行を押している")
    XCTAssertEqual(try reference(changed), "m.txt:6", "未ステージの差分の左")

    try writeSource(source([3: "depth", 4: "depth"]))
    XCTAssertTrue(repo.git(["add", "m.txt"]).isSuccess)
    try writeSource(["// NEW"] + source([3: "count", 4: "count"]))
    let (side, _) = makeTab(width: 1280)
    let sides = try openAllChangesPane(side.group.view.editor, path: "m.txt", waitForSide: true)
    let left = try menu(sides.list, "m.txt", .document(4), onOldSide: true, bucket: .staged)
    XCTAssertEqual(try copied(left), code(4, "width"), "前提: 左の行を押している")
    XCTAssertEqual(try reference(left), "m.txt:6", "重なりの左")

    let (narrow, _) = makeTab()
    let inline = try openAllChangesPane(narrow.group.view.editor, path: "m.txt")
    XCTAssertEqual(inline.diff.presented, .inline, "前提: インライン")
    let upper = try menu(
      inline.list, "m.txt", .inserted(source: 0, line: 4), bucket: .staged)
    XCTAssertEqual(try copied(upper), code(4, "depth"), "前提: 上段のまとまった行を押している")
    XCTAssertEqual(try reference(upper), "m.txt:6", "重なりの上段")
  }

  // MARK: - 足場

  /// 押す所と、面の横の位置。消えた字は、`compute(` の直後に差し込まれる。
  private var places: [(label: String, x: (MetalTextSurface) -> CGFloat)] {
    [
      ("本文", { $0.surfaceLayout.column + 2 }),
      ("行番号", { $0.surfaceLayout.gutter.numbersStart + 10 }),
      (
        "消えた字",
        { surface in
          let column = CGFloat("let v3 = compute(".count) + 2.3
          return surface.surfaceLayout.column + column * surface.config.cell
        }
      ),
    ]
  }

  private func code(_ line: Int, _ name: String) -> String {
    "let v\(line) = compute(\(name), \(line))"
  }

  /// 10 行の本文。`names` の行だけ、引数の名前を替える（ほかは width）。
  private func source(_ names: [Int: String] = [:]) -> [String] {
    (0..<10).map { code($0, names[$0] ?? "width") }
  }

  private func writeSource(_ lines: [String]) throws {
    try repo.write("m.txt", lines.joined(separator: "\n") + "\n")
  }

  private func commitSource() throws {
    try writeSource(source())
    XCTAssertTrue(repo.git(["add", "m.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "m"]).isSuccess)
  }

  /// 行 3 をステージした後にもう一度書き換え、行 8 はステージだけした「すべての変更」。作業ツリーの先頭には 1 行を足す。
  private func openOverlap(width: CGFloat, waitForSide: Bool = false) throws -> OpenedAllChanges {
    try commitSource()
    try writeSource(source([3: "depth", 8: "depth"]))
    XCTAssertTrue(repo.git(["add", "m.txt"]).isSuccess)
    try writeSource(["// NEW"] + source([3: "count", 8: "depth"]))
    let (tab, _) = makeTab(width: width)
    return try openAllChangesPane(
      tab.group.view.editor, path: "m.txt", waitForSide: waitForSide)
  }
}
