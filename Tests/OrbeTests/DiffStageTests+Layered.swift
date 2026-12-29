import Foundation
import OrbeEditorCore
import XCTest

@testable import Orbe

extension DiffStageTests {
  func testThreeWayNonOverlapBothModesWithRealMerge() throws {
    let head = TextRope("0\n1\n2\n3\n4\n5\n6\n7\n")
    let index = TextRope("0\n1\n2\n3\n4\nS5a\nS5b\n6\n7\n")
    let work = TextRope("0\nU1a\nU1b\nU1c\n2\n3\n4\nS5a\nS5b\n6\n7\n")
    let stagedHunks = DiffRows.hunks(old: head, new: index, limit: LineDiff.diff)
    let unstagedHunks = DiffRows.hunks(old: index, new: work, limit: LineDiff.diff)
    let segments = DiffLayers.merge(staged: stagedHunks, unstaged: unstagedHunks)
    let mode = DiffStage.Mode.layered(stagedValid: .unrestricted, unstagedValid: .unrestricted)
    let plan = EditorDiff.RowPlan.layered(segments: segments, newSide: DiffRows.Side(work))

    let sideRight = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: false)
    let mappedRight = DiffStage.mapRow(
      .document(7), group: DiffStageBucket.staged.rawValue, in: sideRight)
    XCTAssertEqual(mappedRight?.bucket, .staged)
    XCTAssertEqual(mappedRight?.target, .new(5), "並列右 worktree 7 → index 5")

    let head2 = TextRope("0\n1\n2\n3\n4\n5\n6\n7\n")
    let index2 = TextRope("0\nS1a\nS1b\nS1c\n2\n3\n4\n5\n6\n7\n")
    let work2 = TextRope("0\nS1a\nS1b\nS1c\n2\n3\n4\n5\n7\n")
    let segs2 = DiffLayers.merge(
      staged: DiffRows.hunks(old: head2, new: index2, limit: LineDiff.diff),
      unstaged: DiffRows.hunks(old: index2, new: work2, limit: LineDiff.diff))
    let plan2 = EditorDiff.RowPlan.layered(segments: segs2, newSide: DiffRows.Side(work2))
    let inlineLayout2 = DiffStage.Layout(plan: plan2, mode: mode, isSide: false)
    let mappedInlineDel = DiffStage.mapRow(
      .inserted(source: 0, line: 6), group: DiffStageBucket.unstaged.rawValue, in: inlineLayout2)
    XCTAssertEqual(mappedInlineDel?.bucket, .unstaged)
    XCTAssertEqual(
      mappedInlineDel?.target, .old(8), "インライン未ステージ削除 HEAD 6 → index 8")
    let builtInline2 = DiffRows.stagedLayeredInline(
      segs2, new: plan2.newSide, stage: .init(mode: mode, selection: nil))
    let stageAction = try XCTUnwrap(builtInline2.actions.first { $0.operation == .stage })
    XCTAssertEqual(stageAction.selection, LinePatch.Selection(oldLines: [8], newLines: []))
  }

  func testOverlapIndexRowsMappingSelectionAndParallelTransfer() throws {
    let head = TextRope("0\nH1\n2\n3\n4\n")
    let index = TextRope("0\nI1a\nI1b\n2\n3\n4\n")
    let work = TextRope("0\nW1\n2\n3\nW4\n")
    let segments = DiffLayers.merge(
      staged: DiffRows.hunks(old: head, new: index, limit: LineDiff.diff),
      unstaged: DiffRows.hunks(old: index, new: work, limit: LineDiff.diff))
    let mode = DiffStage.Mode.layered(stagedValid: .unrestricted, unstagedValid: .unrestricted)
    let plan = EditorDiff.RowPlan.layered(segments: segments, newSide: DiffRows.Side(work))

    let inlineLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: false)
    XCTAssertEqual(
      DiffStage.mapRow(
        .inserted(source: 1, line: 1), group: DiffStageBucket.staged.rawValue, in: inlineLayout)?
        .target,
      .new(1), "インライン上段 index 行 → staged .new(1)")
    XCTAssertEqual(
      DiffStage.mapRow(
        .inserted(source: 1, line: 2), group: DiffStageBucket.unstaged.rawValue, in: inlineLayout)?
        .target,
      .old(2), "インライン下段 index 行 → unstaged .old(2)")

    let sideRight = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: false)
    let sideLeft = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: true)
    XCTAssertEqual(
      DiffStage.mapRow(
        .inserted(source: 0, line: 2), group: DiffStageBucket.staged.rawValue, in: sideRight)?
        .target,
      .new(2), "並列上段右 index 行 → staged .new(2)")
    XCTAssertEqual(
      DiffStage.mapRow(
        .inserted(source: 0, line: 1), group: DiffStageBucket.unstaged.rawValue, in: sideLeft)?
        .target,
      .old(1), "並列下段左 index 行 → unstaged .old(1)")

    let sel = DiffLineSelection(
      key: key, bucket: .staged, oldLines: [], newLines: [2], anchor: .new(2),
      in: LineCorrespondence())
    let builtSide = DiffRows.stagedLayeredSide(
      segments, old: DiffRows.Side(head), new: DiffRows.Side(work),
      stage: .init(mode: mode, selection: sel))
    let selectedAction = try XCTUnwrap(builtSide.actions.first { $0.isSelectedLines })
    XCTAssertEqual(selectedAction.operation, .unstage)
    XCTAssertEqual(selectedAction.selection, LinePatch.Selection(oldLines: [], newLines: [2]))
    XCTAssertEqual(
      builtSide.actions.filter { !$0.isSelectedLines && $0.bucket == .unstaged }.count, 4,
      "別区分（下段 overlap＋行 4）の通常ボタン 2 組（破棄＋ステージ×2）は残る")
    let hasSelectedFill = builtSide.left.insertions.contains { insertion in
      guard case .lines(let lines) = insertion.content else { return false }
      return lines.contains {
        $0.gutterFill == DiffActionGutter.selectedFill && $0.gutterButtons != nil
      }
    }
    XCTAssertTrue(hasSelectedFill, "上段右 index 行 2 の選択が左面詰め物へ塗り＋ボタンごと転写される")
  }

  func testMultiHunkSelectionPlacesSingleAggregatedButtonAtTopmostSelectedRow() throws {
    let hunks = [
      LineHunk(old: 1..<3, new: 1..<2),
      LineHunk(old: 5..<7, new: 4..<5),
      LineHunk(old: 9..<10, new: 7..<8),
    ]
    let oldSide = DiffRows.Side(TextRope(String(repeating: "x\n", count: 12)))
    let newSide = DiffRows.Side(TextRope(String(repeating: "x\n", count: 10)))
    let selection = DiffLineSelection(
      key: key, bucket: .unstaged, oldLines: [2, 5], newLines: [],
      anchor: .old(2), in: LineCorrespondence())
    let built = DiffRows.stagedSide(
      hunks, old: oldSide, new: newSide,
      stage: .init(mode: .twoWay(bucket: .unstaged, valid: .unrestricted), selection: selection))
    let selectedButtons = built.left.spans.compactMap(\.gutterButtons).filter { btn in
      btn.trailing.map { built.actions[$0.id].isSelectedLines } ?? false
    }
    XCTAssertEqual(selectedButtons.count, 1, "2 ハンク交差でも選択用ボタンは最上段の 1 箇所のみ")
    XCTAssertNotNil(
      built.left.spans.first(where: { $0.line == 2 })?.gutterButtons, "最上段の選択行 2 に配置")
    XCTAssertNil(
      built.left.spans.first(where: { $0.line == 1 })?.gutterButtons, "交差ハンク 0 の通常ボタン非表示")
    XCTAssertNil(
      built.left.spans.first(where: { $0.line == 5 })?.gutterButtons, "交差ハンク 1 に重複ボタンなし")
    XCTAssertNotNil(
      built.left.spans.first(where: { $0.line == 9 })?.gutterButtons, "非交差ハンク 2 は通常ボタン維持")
  }

  func testParallelShiftExtendStaysWithinClickedSide() {
    let hunks = [LineHunk(old: 1..<4, new: 1..<4)]
    let side = DiffRows.Side(TextRope(String(repeating: "x\n", count: 6)))
    let mode = DiffStage.Mode.twoWay(bucket: .unstaged, valid: .unrestricted)
    let plan = EditorDiff.RowPlan.twoWay(hunks: hunks, newSide: side)
    let rightLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: false)
    let leftLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: true)
    let inlineLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: false)

    let firstRight = DiffStage.applyEvent(
      .toggle(.document(1), group: DiffStageBucket.unstaged.rawValue),
      to: nil, key: key, in: rightLayout)
    let extendedRight = DiffStage.applyEvent(
      .extend(to: .document(3), group: DiffStageBucket.unstaged.rawValue),
      to: firstRight, key: key, in: rightLayout)
    XCTAssertEqual(extendedRight?.newLines, [1, 2, 3])
    XCTAssertEqual(extendedRight?.oldLines, [], "並列右面の ⇧ クリックは左面（削除行）を巻き込まない")

    let firstLeft = DiffStage.applyEvent(
      .toggle(.document(1), group: DiffStageBucket.unstaged.rawValue),
      to: nil, key: key, in: leftLayout)
    let extendedLeft = DiffStage.applyEvent(
      .extend(to: .document(3), group: DiffStageBucket.unstaged.rawValue),
      to: firstLeft, key: key, in: leftLayout)
    XCTAssertEqual(extendedLeft?.oldLines, [1, 2, 3])
    XCTAssertEqual(extendedLeft?.newLines, [], "並列左面の ⇧ クリックは右面（追加行）を巻き込まない")

    let crossSide = DiffStage.applyEvent(
      .extend(to: .document(3), group: DiffStageBucket.unstaged.rawValue),
      to: firstLeft, key: key, in: rightLayout)
    XCTAssertEqual(crossSide?.oldLines, [1])
    XCTAssertEqual(crossSide?.newLines, [3])

    let firstInline = DiffStage.applyEvent(
      .toggle(.inserted(source: 0, line: 2), group: DiffStageBucket.unstaged.rawValue),
      to: nil, key: key, in: inlineLayout)
    let extendedInline = DiffStage.applyEvent(
      .extend(to: .document(2), group: DiffStageBucket.unstaged.rawValue),
      to: firstInline, key: key, in: inlineLayout)
    XCTAssertEqual(extendedInline?.oldLines, [2, 3])
    XCTAssertEqual(extendedInline?.newLines, [1, 2])
  }

  func testLayeredSelectableRowsExtendDragAndBucketSwitch() {
    let head = TextRope("0\nH1\n2\nH3\n4\n5\n6\n")
    let index = TextRope("0\nS1\n2\nI3a\nI3b\n4\n5\n6\n")
    let work = TextRope("0\nS1\n2\nW3\n4\nU5\n6\n")
    let segments = DiffLayers.merge(
      staged: DiffRows.hunks(old: head, new: index, limit: LineDiff.diff),
      unstaged: DiffRows.hunks(old: index, new: work, limit: LineDiff.diff))
    let mode = DiffStage.Mode.layered(stagedValid: .unrestricted, unstagedValid: .unrestricted)
    let plan = EditorDiff.RowPlan.layered(segments: segments, newSide: DiffRows.Side(work))
    let inlineLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: false)
    let leftLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: true)
    let rightLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: false)

    XCTAssertEqual(
      DiffStage.selectableRows(for: .staged, in: inlineLayout),
      [
        .old(1), .new(1),
        .old(3), .new(3), .new(4),
      ])
    XCTAssertEqual(
      DiffStage.selectableRows(for: .unstaged, in: inlineLayout),
      [
        .old(3), .old(4), .new(3),
        .old(6), .new(5),
      ])

    let firstStaged = DiffStage.applyEvent(
      .toggle(.inserted(source: 0, line: 1), group: DiffStageBucket.staged.rawValue),
      to: nil, key: key, in: inlineLayout)
    let extendedStaged = DiffStage.applyEvent(
      .extend(to: .inserted(source: 1, line: 4), group: DiffStageBucket.staged.rawValue),
      to: firstStaged, key: key, in: inlineLayout)
    XCTAssertEqual(extendedStaged?.bucket, .staged)
    XCTAssertEqual(extendedStaged?.oldLines, [1, 3])
    XCTAssertEqual(extendedStaged?.newLines, [1, 3, 4])

    let switchedToUnstaged = DiffStage.applyEvent(
      .toggle(.document(5), group: DiffStageBucket.unstaged.rawValue),
      to: extendedStaged, key: key, in: inlineLayout)
    XCTAssertEqual(switchedToUnstaged?.bucket, .unstaged)
    XCTAssertEqual(switchedToUnstaged?.oldLines, [])
    XCTAssertEqual(switchedToUnstaged?.newLines, [5])

    let switchedBack = DiffStage.applyEvent(
      .extend(to: .document(1), group: DiffStageBucket.staged.rawValue),
      to: switchedToUnstaged, key: key, in: inlineLayout)
    XCTAssertEqual(switchedBack?.bucket, .staged)
    XCTAssertEqual(switchedBack?.oldLines, [])
    XCTAssertEqual(switchedBack?.newLines, [1])

    let draggedRight = DiffStage.applyEvent(
      .drag(
        from: .document(1), to: .inserted(source: 0, line: 4),
        group: DiffStageBucket.staged.rawValue, selecting: true),
      to: nil, key: key, in: rightLayout)
    XCTAssertEqual(draggedRight?.oldLines, [], "並列右ドラッグは左面を巻き込まない")
    XCTAssertEqual(draggedRight?.newLines, [1, 3, 4])

    let draggedLeft = DiffStage.applyEvent(
      .drag(
        from: .inserted(source: 0, line: 3), to: .document(5),
        group: DiffStageBucket.unstaged.rawValue, selecting: true),
      to: draggedRight, key: key, in: leftLayout)
    XCTAssertEqual(draggedLeft?.bucket, .unstaged, "ドラッグ開始で .staged から .unstaged へ排他切替")
    XCTAssertEqual(draggedLeft?.oldLines, [3, 4, 6])
    XCTAssertEqual(draggedLeft?.newLines, [])
  }
}
