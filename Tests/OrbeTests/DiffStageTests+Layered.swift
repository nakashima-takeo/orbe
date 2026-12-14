import Foundation
import OrbeEditorCore
import XCTest

@testable import Orbe

/// `DiffStage` の 3 層 `.overlap`（番号なし `index` 行含む）・両方向非重なりオフセット・複数ハンク交差集約・
/// および並列 ⇧ 範囲拡張の純関数テスト。
///
/// 壊れると何が起きるか。重なり 2 ステップ連結で番号なし index 行を選べない・誤った行番号がステージ／解除される、
/// 複数ハンクを跨いで選んだときにガターボタンが重複する、並列の ⇧ クリックで反対側の面を巻き込んで誤ステージする。
extension DiffStageTests {
  /// `DiffLayers.merge` 経由の 3 層非重なりで、並列右 `.staged` 追加行・インライン `.unstaged` 削除行も
  /// 正確な `index` 座標へ写像され、並列左面へ選択が転写される。
  func testThreeWayNonOverlapBothModesWithRealMerge() throws {
    let head = TextRope("0\n1\n2\n3\n4\n5\n6\n7\n")
    let index = TextRope("0\n1\n2\n3\n4\nS5a\nS5b\n6\n7\n")
    let work = TextRope("0\nU1a\nU1b\nU1c\n2\n3\n4\nS5a\nS5b\n6\n7\n")
    let stagedHunks = DiffRows.hunks(old: head, new: index, limit: EditorDiff.hunkLimit)
    let unstagedHunks = DiffRows.hunks(old: index, new: work, limit: EditorDiff.hunkLimit)
    let segments = DiffLayers.merge(staged: stagedHunks, unstaged: unstagedHunks)
    let mode = DiffStage.Mode.layered(stagedValid: .unrestricted, unstagedValid: .unrestricted)
    let plan = EditorDiff.RowPlan.layered(segments: segments, newSide: DiffRows.Side(work))

    // 並列右面の `.staged` 追加行（worktree 行 7, 8）→ index 行 5, 6 へ写像される
    let sideRight = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: false)
    let mappedRight = DiffStage.mapRow(
      .document(7), group: DiffStageBucket.staged.rawValue, in: sideRight)
    XCTAssertEqual(mappedRight?.bucket, .staged)
    XCTAssertEqual(mappedRight?.target, .init(side: .new, line: 5), "並列右 worktree 7 → index 5")

    // 上段にステージ済み行数増、下段に未ステージ削除があるケースのインライン削除行（HEAD 行 6 → index 行 8）
    let head2 = TextRope("0\n1\n2\n3\n4\n5\n6\n7\n")
    let index2 = TextRope("0\nS1a\nS1b\nS1c\n2\n3\n4\n5\n6\n7\n")
    let work2 = TextRope("0\nS1a\nS1b\nS1c\n2\n3\n4\n5\n7\n")
    let segs2 = DiffLayers.merge(
      staged: DiffRows.hunks(old: head2, new: index2, limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(old: index2, new: work2, limit: EditorDiff.hunkLimit))
    let plan2 = EditorDiff.RowPlan.layered(segments: segs2, newSide: DiffRows.Side(work2))
    let inlineLayout2 = DiffStage.Layout(plan: plan2, mode: mode, isSide: false)
    let mappedInlineDel = DiffStage.mapRow(
      .inserted(source: 0, line: 6), group: DiffStageBucket.unstaged.rawValue, in: inlineLayout2)
    XCTAssertEqual(mappedInlineDel?.bucket, .unstaged)
    XCTAssertEqual(
      mappedInlineDel?.target, .init(side: .old, line: 8), "インライン未ステージ削除 HEAD 6 → index 8")
    let builtInline2 = DiffRows.stagedLayeredInline(
      segs2, new: plan2.newSide, stage: .init(mode: mode, selection: nil))
    let stageAction = try XCTUnwrap(builtInline2.actions.first { $0.operation == .stage })
    XCTAssertEqual(stageAction.selection, LinePatch.Selection(oldLines: [8], newLines: []))
  }

  /// 3 層 `.overlap`（2 ステップ連結）で番号なし `index` 行を含む上段（`.staged`）・下段（`.unstaged`）の
  /// インライン／並列座標写像、選択塗りの左面転写、および別区分ハンクの通常ボタン維持を検証する。
  func testOverlapIndexRowsMappingSelectionAndParallelTransfer() throws {
    let head = TextRope("0\nH1\n2\n3\n4\n")
    let index = TextRope("0\nI1a\nI1b\n2\n3\n4\n")
    let work = TextRope("0\nW1\n2\n3\nW4\n")
    let segments = DiffLayers.merge(
      staged: DiffRows.hunks(old: head, new: index, limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(old: index, new: work, limit: EditorDiff.hunkLimit))
    let mode = DiffStage.Mode.layered(stagedValid: .unrestricted, unstagedValid: .unrestricted)
    let plan = EditorDiff.RowPlan.layered(segments: segments, newSide: DiffRows.Side(work))

    // インライン: source 1 の index 行は group 0 で上段 .new、group 1 で下段 .old へ写像される
    let inlineLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: false)
    XCTAssertEqual(
      DiffStage.mapRow(
        .inserted(source: 1, line: 1), group: DiffStageBucket.staged.rawValue, in: inlineLayout)?
        .target,
      .init(side: .new, line: 1), "インライン上段 index 行 → staged .new(1)")
    XCTAssertEqual(
      DiffStage.mapRow(
        .inserted(source: 1, line: 2), group: DiffStageBucket.unstaged.rawValue, in: inlineLayout)?
        .target,
      .init(side: .old, line: 2), "インライン下段 index 行 → unstaged .old(2)")

    // 並列: 上段右（source: 0, group: 0）→ staged .new、下段左（source: 0, group: 1）→ unstaged .old
    let sideRight = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: false)
    let sideLeft = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: true)
    XCTAssertEqual(
      DiffStage.mapRow(
        .inserted(source: 0, line: 2), group: DiffStageBucket.staged.rawValue, in: sideRight)?
        .target,
      .init(side: .new, line: 2), "並列上段右 index 行 → staged .new(2)")
    XCTAssertEqual(
      DiffStage.mapRow(
        .inserted(source: 0, line: 1), group: DiffStageBucket.unstaged.rawValue, in: sideLeft)?
        .target,
      .init(side: .old, line: 1), "並列下段左 index 行 → unstaged .old(1)")

    // 上段 index 行 2（右面差し込み）だけ選択 → 並列左面の対応詰め物へ選択塗り＆選択解除ボタンが転写され、
    // 下段（.unstaged）と別ハンク（行 4）の通常ボタンは維持される。
    let sel = DiffLineSelection(
      key: key, bucket: .staged, oldLines: [], newLines: [2], anchor: .init(side: .new, line: 2))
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

  /// 複数ハンクに跨る行選択では、交差した全ハンクの通常ボタンを隠し、最上段の選択行 1 箇所のみに
  /// 選択行全体を対象とするボタンを集約する。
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
      anchor: .init(side: .old, line: 2))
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

  /// 並列表示での ⇧ クリック（`.extend`）は押した側の面だけを範囲選択し、インライン表示では同一区分内で連続選択する。
  func testParallelShiftExtendStaysWithinClickedSide() {
    let hunks = [LineHunk(old: 1..<4, new: 1..<4)]
    let side = DiffRows.Side(TextRope(String(repeating: "x\n", count: 6)))
    let mode = DiffStage.Mode.twoWay(bucket: .unstaged, valid: .unrestricted)
    let plan = EditorDiff.RowPlan.twoWay(hunks: hunks, newSide: side)
    let rightLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: false)
    let leftLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: true)
    let inlineLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: false)

    // 並列右面の ⇧ クリックは右面のみを範囲選択し、左面を巻き込まない
    let firstRight = DiffStage.applyEvent(
      .toggle(.document(1), group: DiffStageBucket.unstaged.rawValue),
      to: nil, key: key, in: rightLayout)
    let extendedRight = DiffStage.applyEvent(
      .extend(to: .document(3), group: DiffStageBucket.unstaged.rawValue),
      to: firstRight, key: key, in: rightLayout)
    XCTAssertEqual(extendedRight?.newLines, [1, 2, 3])
    XCTAssertEqual(extendedRight?.oldLines, [], "並列右面の ⇧ クリックは左面（削除行）を巻き込まない")

    // 並列左面の ⇧ クリックは左面のみを範囲選択し、右面を巻き込まない
    let firstLeft = DiffStage.applyEvent(
      .toggle(.document(1), group: DiffStageBucket.unstaged.rawValue),
      to: nil, key: key, in: leftLayout)
    let extendedLeft = DiffStage.applyEvent(
      .extend(to: .document(3), group: DiffStageBucket.unstaged.rawValue),
      to: firstLeft, key: key, in: leftLayout)
    XCTAssertEqual(extendedLeft?.oldLines, [1, 2, 3])
    XCTAssertEqual(extendedLeft?.newLines, [], "並列左面の ⇧ クリックは右面（追加行）を巻き込まない")

    // 並列でアンカーと反対側の面を ⇧ クリックしたときは、反対側の途中行を巻き込まず押した行だけを追加する
    let crossSide = DiffStage.applyEvent(
      .extend(to: .document(3), group: DiffStageBucket.unstaged.rawValue),
      to: firstLeft, key: key, in: rightLayout)
    XCTAssertEqual(crossSide?.oldLines, [1])
    XCTAssertEqual(crossSide?.newLines, [3])

    // インライン表示の ⇧ クリックは同一区分内で削除行→追加行を連続選択できる
    let firstInline = DiffStage.applyEvent(
      .toggle(.inserted(source: 0, line: 2), group: DiffStageBucket.unstaged.rawValue),
      to: nil, key: key, in: inlineLayout)
    let extendedInline = DiffStage.applyEvent(
      .extend(to: .document(2), group: DiffStageBucket.unstaged.rawValue),
      to: firstInline, key: key, in: inlineLayout)
    XCTAssertEqual(extendedInline?.oldLines, [2, 3])
    XCTAssertEqual(extendedInline?.newLines, [1, 2])
  }
}
