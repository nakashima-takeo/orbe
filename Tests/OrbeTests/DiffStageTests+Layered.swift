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

  /// 3 層（`.layered`）での `selectableRows`・`.extend`・`.drag`（インライン／並列左右）および
  /// 同一ファイル内の `.staged ↔ .unstaged` 排他切替を検証する。
  func testLayeredSelectableRowsExtendDragAndBucketSwitch() {
    // 非重なり .staged（行 1）、.overlap（行 3: s1->S1->W1）、非重なり .unstaged（行 5）が混在。
    let head = TextRope("0\nH1\n2\nH3\n4\n5\n6\n")
    let index = TextRope("0\nS1\n2\nI3a\nI3b\n4\n5\n6\n")
    let work = TextRope("0\nS1\n2\nW3\n4\nU5\n6\n")
    let segments = DiffLayers.merge(
      staged: DiffRows.hunks(old: head, new: index, limit: EditorDiff.hunkLimit),
      unstaged: DiffRows.hunks(old: index, new: work, limit: EditorDiff.hunkLimit))
    let mode = DiffStage.Mode.layered(stagedValid: .unrestricted, unstagedValid: .unrestricted)
    let plan = EditorDiff.RowPlan.layered(segments: segments, newSide: DiffRows.Side(work))
    let inlineLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: false)
    let leftLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: true)
    let rightLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: false)

    // 3 層インライン: .staged は非重なり（H1/S1）＋重なり上段（H3/I3a/I3b）を順に含む
    XCTAssertEqual(
      DiffStage.selectableRows(for: .staged, in: inlineLayout),
      [
        .init(side: .old, line: 1), .init(side: .new, line: 1),
        .init(side: .old, line: 3), .init(side: .new, line: 3), .init(side: .new, line: 4),
      ])
    // 3 層インライン: .unstaged は重なり下段（I3a/I3b/W3）＋非重なり（index 6/work 5）を順に含む
    XCTAssertEqual(
      DiffStage.selectableRows(for: .unstaged, in: inlineLayout),
      [
        .init(side: .old, line: 3), .init(side: .old, line: 4), .init(side: .new, line: 3),
        .init(side: .old, line: 6), .init(side: .new, line: 5),
      ])

    // 3 層インラインの ⇧ 拡張（非重なり .staged の H1 → 重なり上段の index 行 4）
    let firstStaged = DiffStage.applyEvent(
      .toggle(.inserted(source: 0, line: 1), group: DiffStageBucket.staged.rawValue),
      to: nil, key: key, in: inlineLayout)
    let extendedStaged = DiffStage.applyEvent(
      .extend(to: .inserted(source: 1, line: 4), group: DiffStageBucket.staged.rawValue),
      to: firstStaged, key: key, in: inlineLayout)
    XCTAssertEqual(extendedStaged?.bucket, .staged)
    XCTAssertEqual(extendedStaged?.oldLines, [1, 3])
    XCTAssertEqual(extendedStaged?.newLines, [1, 3, 4])

    // 同一ファイル内で別区分（.unstaged）をクリックすると .staged 選択が破棄され排他切替される
    let switchedToUnstaged = DiffStage.applyEvent(
      .toggle(.document(5), group: DiffStageBucket.unstaged.rawValue),
      to: extendedStaged, key: key, in: inlineLayout)
    XCTAssertEqual(switchedToUnstaged?.bucket, .unstaged)
    XCTAssertEqual(switchedToUnstaged?.oldLines, [])
    XCTAssertEqual(switchedToUnstaged?.newLines, [5])

    // 逆向き（.unstaged → .staged）も同様に排他切替される
    let switchedBack = DiffStage.applyEvent(
      .extend(to: .document(1), group: DiffStageBucket.staged.rawValue),
      to: switchedToUnstaged, key: key, in: inlineLayout)
    XCTAssertEqual(switchedBack?.bucket, .staged)
    XCTAssertEqual(switchedBack?.oldLines, [])
    XCTAssertEqual(switchedBack?.newLines, [1])

    // 3 層並列のドラッグ（右面は .new のみ、左面は .old のみを連続選択）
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
