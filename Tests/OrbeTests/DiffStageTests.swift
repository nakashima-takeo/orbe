import Foundation
import OrbeEditorCore
import XCTest

@testable import Orbe

/// 差分のステージ操作モデル（`DiffStage`・`DiffRows+Stage`）の純関数テスト。
/// 片側不在の末尾改行センチネル除外、3 層非重なり座標オフセット変換、⇧ 範囲選択・並列ドラッグ、
/// 選択交差ハンクのガターボタン配置と並列左面転写を検証する。
///
/// 壊れると何が起きるか。新規・削除ファイルで `LinePatch` が無視する末尾空行が選択可能になり破棄件数やゴミ箱判定が食い違う、
/// 3 層差分で上段の行数変化後に別行がステージ・解除される、並列で選択行のガター塗りやボタンが消える。
@MainActor
final class DiffStageTests: OrbeTestCase {
  let key = EditorDiff.Key(root: "/repo", path: "a.swift", kind: .allChanges)

  /// `RowLayout.lineSpan(ofLine:)` と同じ区間引継ぎで、行 `line` に実効適用される `LineSpan` を返す。
  func effectiveSpan(ofLine line: Int, in spans: [LineSpan]) -> LineSpan? {
    spans.last(where: { $0.line <= line })
  }

  /// 片側不在ファイルでは末尾 `\n` のセンチネル行を除外し、0 バイト空ファイル・末尾 `\n` なし・両側実在では除外しない。
  func testOneSidedTrailingNewlineSentinelExcluded() throws {
    let addedRope = TextRope("a\nb\n")
    let addedValid = DiffStage.ValidLines(old: nil, new: addedRope)
    let addedHunks = DiffRows.hunks(old: nil, new: addedRope, limit: EditorDiff.hunkLimit)
    let addedMode = DiffStage.Mode.twoWay(bucket: .unstaged, valid: addedValid)
    let addedBuilt = DiffRows.stagedInline(
      addedHunks, new: DiffRows.Side(addedRope), stage: .init(mode: addedMode, selection: nil))
    XCTAssertEqual(addedBuilt.rows.spans.first(where: { $0.line == 0 })?.numberSelectGroup, 1)
    let sentinelSpan = try XCTUnwrap(addedBuilt.rows.spans.first(where: { $0.line == 2 }))
    XCTAssertNil(sentinelSpan.numberSelectGroup, "末尾センチネル行は行番号選択の対象外")
    XCTAssertNil(sentinelSpan.gutterFill)
    XCTAssertNil(sentinelSpan.gutterButtons)
    XCTAssertEqual(addedBuilt.actions.count, 2, "未ステージハンク 1 件の破棄＋ステージ")
    XCTAssertEqual(
      addedBuilt.actions[1].selection, LinePatch.Selection(oldLines: [], newLines: [0, 1]))
    XCTAssertEqual(addedBuilt.actions[1].lineCount, 2)
    let addedLayout = DiffStage.Layout(
      plan: .twoWay(hunks: addedHunks, newSide: DiffRows.Side(addedRope)), mode: addedMode,
      isSide: false)
    XCTAssertEqual(
      DiffStage.selectableRows(for: .unstaged, in: addedLayout),
      [.init(side: .new, line: 0), .init(side: .new, line: 1)])

    let removedRope = TextRope("a\nb\n")
    let removedValid = DiffStage.ValidLines(old: removedRope, new: nil)
    let removedHunks = DiffRows.hunks(old: removedRope, new: nil, limit: EditorDiff.hunkLimit)
    let removedBuilt = DiffRows.stagedInline(
      removedHunks, new: DiffRows.Side(nil),
      stage: .init(mode: .twoWay(bucket: .unstaged, valid: removedValid), selection: nil))
    guard case .lines(let removedLines)? = removedBuilt.rows.insertions.first?.content else {
      return XCTFail("削除差し込み行がある")
    }
    XCTAssertEqual(removedLines.map(\.numberSelectGroup), [1, 1, nil])
    XCTAssertEqual(
      removedBuilt.actions[1].selection, LinePatch.Selection(oldLines: [0, 1], newLines: []))
    XCTAssertEqual(removedBuilt.actions[1].lineCount, 2)

    // 並列でも片側不在の末尾センチネル行は選択不可・ガター塗りなし（.unstaged および .staged 左詰め物）。
    let addedSide = DiffRows.stagedSide(
      addedHunks, old: DiffRows.Side(nil), new: DiffRows.Side(addedRope),
      stage: .init(mode: addedMode, selection: nil))
    XCTAssertNil(effectiveSpan(ofLine: 2, in: addedSide.right.spans)?.numberSelectGroup)
    XCTAssertEqual(
      addedSide.actions[1].selection, LinePatch.Selection(oldLines: [], newLines: [0, 1]))

    let stagedAddedMode = DiffStage.Mode.twoWay(bucket: .staged, valid: addedValid)
    let stagedAddedSide = DiffRows.stagedSide(
      addedHunks, old: DiffRows.Side(nil), new: DiffRows.Side(addedRope),
      stage: .init(mode: stagedAddedMode, selection: nil))
    XCTAssertEqual(effectiveSpan(ofLine: 0, in: stagedAddedSide.right.spans)?.numberSelectGroup, 0)
    XCTAssertNil(effectiveSpan(ofLine: 2, in: stagedAddedSide.right.spans)?.numberSelectGroup)
    guard case .lines(let stagedPads)? = stagedAddedSide.left.insertions.first?.content else {
      return XCTFail(".staged 並列左詰め物がある")
    }
    XCTAssertEqual(stagedPads.count, 3)
    XCTAssertEqual(stagedPads[0].gutterFill, DiffActionGutter.stagedFill)
    XCTAssertNotNil(stagedPads[0].gutterButtons)
    XCTAssertEqual(stagedPads[1].gutterFill, DiffActionGutter.stagedFill)
    XCTAssertNil(stagedPads[1].gutterButtons)
    XCTAssertNil(stagedPads[2].gutterFill, "末尾センチネル行の左詰め物にはガター塗りなし")
    XCTAssertNil(stagedPads[2].gutterButtons)
  }

  /// 削除ファイル（`new == nil`）の並列左面（`emitNonIntersectingSideLeftDocument`）でも、
  /// 末尾改行センチネル行の境界で分割し、センチネル行には選択グループ・ガター塗り・ボタンを付けない。
  func testDeletedFileSideLeftExcludesTrailingNewlineSentinel() throws {
    let removedRope = TextRope("a\nb\n")
    let removedValid = DiffStage.ValidLines(old: removedRope, new: nil)
    let removedHunks = DiffRows.hunks(old: removedRope, new: nil, limit: EditorDiff.hunkLimit)

    for bucket in [DiffStageBucket.staged, DiffStageBucket.unstaged] {
      let side = DiffRows.stagedSide(
        removedHunks, old: DiffRows.Side(removedRope), new: DiffRows.Side(nil),
        stage: .init(mode: .twoWay(bucket: bucket, valid: removedValid), selection: nil))
      XCTAssertEqual(side.left.spans.count, 2, "有効行開始 0 と末尾センチネル境界 2 の 2 区間のみ")
      let first = side.left.spans[0]
      XCTAssertEqual(first.line, 0)
      XCTAssertEqual(first.numberSelectGroup, bucket.rawValue)
      XCTAssertEqual(first.gutterFill, bucket == .staged ? DiffActionGutter.stagedFill : nil)
      XCTAssertNotNil(first.gutterButtons)

      let sentinel = side.left.spans[1]
      XCTAssertEqual(sentinel.line, 2)
      XCTAssertNil(sentinel.numberSelectGroup, "削除ファイル並列左面の末尾センチネルは選択不可")
      XCTAssertNil(sentinel.gutterFill, "削除ファイル並列左面の末尾センチネルはガター塗りなし")
      XCTAssertNil(sentinel.gutterButtons, "削除ファイル並列左面の末尾センチネルはボタンなし")
      let action = try XCTUnwrap(side.actions.last)
      XCTAssertEqual(action.selection, LinePatch.Selection(oldLines: [0, 1], newLines: []))
      XCTAssertEqual(action.lineCount, 2)
    }
  }

  /// 0 バイト空ファイル（追加・削除）・1 バイト改行のみ・末尾 `\n` なし・両側実在の境界を検証する。
  func testEmptyNoNewlineAndBothPresentLinesAreNotExcluded() {
    let emptyRope = TextRope("")
    let emptyAdded = DiffRows.stagedInline(
      DiffRows.hunks(old: nil, new: emptyRope, limit: EditorDiff.hunkLimit),
      new: DiffRows.Side(emptyRope),
      stage: .init(
        mode: .twoWay(bucket: .unstaged, valid: DiffStage.ValidLines(old: nil, new: emptyRope)),
        selection: nil))
    XCTAssertEqual(emptyAdded.rows.spans.first?.numberSelectGroup, 1, "0 バイト追加は行 0 対象")
    XCTAssertEqual(
      emptyAdded.actions[1].selection, LinePatch.Selection(oldLines: [], newLines: [0]))

    let emptyRemoved = DiffRows.stagedInline(
      DiffRows.hunks(old: emptyRope, new: nil, limit: EditorDiff.hunkLimit),
      new: DiffRows.Side(nil),
      stage: .init(
        mode: .twoWay(bucket: .staged, valid: DiffStage.ValidLines(old: emptyRope, new: nil)),
        selection: nil))
    XCTAssertEqual(
      emptyRemoved.actions[0].selection, LinePatch.Selection(oldLines: [0], newLines: []),
      "0 バイト削除も行 0 対象")

    // 1 バイト改行のみ "\n": 行 0 は実体行、行 1 は末尾センチネルとして除外
    let singleLF = TextRope("\n")
    let lfBuilt = DiffRows.stagedInline(
      DiffRows.hunks(old: nil, new: singleLF, limit: EditorDiff.hunkLimit),
      new: DiffRows.Side(singleLF),
      stage: .init(
        mode: .twoWay(bucket: .unstaged, valid: DiffStage.ValidLines(old: nil, new: singleLF)),
        selection: nil))
    XCTAssertEqual(lfBuilt.actions[1].selection, LinePatch.Selection(oldLines: [], newLines: [0]))
    XCTAssertNil(effectiveSpan(ofLine: 1, in: lfBuilt.rows.spans)?.numberSelectGroup)

    let noNewlineRope = TextRope("a\nb")
    let noNewlineBuilt = DiffRows.stagedInline(
      DiffRows.hunks(old: nil, new: noNewlineRope, limit: EditorDiff.hunkLimit),
      new: DiffRows.Side(noNewlineRope),
      stage: .init(
        mode: .twoWay(
          bucket: .unstaged, valid: DiffStage.ValidLines(old: nil, new: noNewlineRope)),
        selection: nil))
    XCTAssertEqual(
      noNewlineBuilt.actions[1].selection, LinePatch.Selection(oldLines: [], newLines: [0, 1]))

    let bothOld = TextRope("a")
    let bothNew = TextRope("a\n")
    let bothBuilt = DiffRows.stagedInline(
      DiffRows.hunks(old: bothOld, new: bothNew, limit: EditorDiff.hunkLimit),
      new: DiffRows.Side(bothNew),
      stage: .init(
        mode: .twoWay(bucket: .unstaged, valid: DiffStage.ValidLines(old: bothOld, new: bothNew)),
        selection: nil))
    XCTAssertEqual(bothBuilt.actions.count, 2, "両側実在では末尾空行トークンのみの変更にもボタンを出す")
    XCTAssertEqual(
      bothBuilt.actions[1].selection.newLines, [1], "両側実在では末尾空行トークンも対象に含める")

    // String 版 SideText も TextRope 版と同じ境界（空・"\n"・末尾 "\n"・末尾改行なし）を返す。
    for sample in ["", "\n", "a\nb\n", "a\nb"] {
      XCTAssertEqual(
        DiffStage.ValidLines(old: .absent, new: DiffStage.SideText(sample)),
        DiffStage.ValidLines(old: nil, new: TextRope(sample)),
        "String 版と TextRope 版の片側不在上限が一致する: \(sample.debugDescription)")
      XCTAssertEqual(
        DiffStage.ValidLines(old: DiffStage.SideText(sample), new: .absent),
        DiffStage.ValidLines(old: TextRope(sample), new: nil))
    }
  }

  /// `AM` で `splitPureAdditions` により末尾センチネル行のみの `.staged` セグメントが生じても、
  /// ガターボタン・`numberSelectGroup`・進捗比カウントから除外される。
  func testAllChangesAMSentinelOnlySegmentHasNoButtonsOrSelectGroup() throws {
    let indexRope = TextRope("a\nb\n")
    let worktreeRope = TextRope("a\nB\n")
    let stagedHunks = DiffRows.hunks(old: nil, new: indexRope, limit: EditorDiff.hunkLimit)
    let unstagedHunks = DiffRows.hunks(
      old: indexRope, new: worktreeRope, limit: EditorDiff.hunkLimit)
    let segments = DiffLayers.merge(staged: stagedHunks, unstaged: unstagedHunks)
    XCTAssertEqual(
      segments.count, 3, "seg0: 行0 staged / seg1: 行1 overlap / seg2: 行2 sentinel staged")
    let stagedValid = DiffStage.ValidLines(old: nil, new: indexRope)
    let unstagedValid = DiffStage.ValidLines(old: indexRope, new: worktreeRope)
    let mode = DiffStage.Mode.layered(stagedValid: stagedValid, unstagedValid: unstagedValid)
    let built = DiffRows.stagedLayeredInline(
      segments, new: DiffRows.Side(worktreeRope), stage: .init(mode: mode, selection: nil))
    let sentinel = try XCTUnwrap(built.rows.spans.first(where: { $0.line == 2 }))
    XCTAssertNil(sentinel.numberSelectGroup, "末尾センチネルのみのセグメントは選択不可")
    XCTAssertNil(sentinel.gutterFill)
    XCTAssertNil(sentinel.gutterButtons)
    let progress = DiffStage.stageProgress(
      segments: segments, stagedValid: stagedValid, unstagedValid: unstagedValid)
    XCTAssertEqual(progress, DiffStageProgress(staged: 2, total: 3), "空セグメントは進捗に数えない")

    // 並列側でも末尾センチネルのみのセグメントは右 span・左詰め物とも選択不可・ガター塗りなし・ボタンなし。
    let builtSide = DiffRows.stagedLayeredSide(
      segments, old: DiffRows.Side(nil), new: DiffRows.Side(worktreeRope),
      stage: .init(mode: mode, selection: nil))
    XCTAssertNil(effectiveSpan(ofLine: 2, in: builtSide.right.spans)?.numberSelectGroup)
    let sentinelLeftPad = builtSide.left.insertions.compactMap { ins -> InsertedLine? in
      guard case .lines(let lines) = ins.content else { return nil }
      return lines.last
    }.last
    XCTAssertNotNil(sentinelLeftPad)
    XCTAssertNil(sentinelLeftPad?.gutterFill, "末尾センチネル左詰め物にガター塗りなし")
    XCTAssertNil(sentinelLeftPad?.gutterButtons, "末尾センチネル左詰め物にボタンなし")
    XCTAssertEqual(
      builtSide.actions.filter { $0.bucket == .staged }.count, 2,
      "並列でも末尾センチネル専用セグメントには解除ボタンを出さない")
  }

  /// 3 層非重なりセグメントでは、上段の変更でずれた `HEAD`/`worktree` 行番号を `index` 座標へ正確に変換する。
  func testThreeWayNonOverlapCoordinateOffsetMapping() throws {
    // 上段に未ステージ 1 行 → 4 行（offset +3）、下段にステージ済み追加（HEAD 5..<5, index 5..<7, worktree 8..<10）。
    let segUnstaged = DiffLayers.Segment(
      head: 1..<2, index: 1..<2, worktree: 1..<5, kind: .unstaged)
    let segStaged = DiffLayers.Segment(
      head: 5..<5, index: 5..<7, worktree: 8..<10, kind: .staged)
    let mode = DiffStage.Mode.layered(stagedValid: .unrestricted, unstagedValid: .unrestricted)
    let plan = EditorDiff.RowPlan.layered(
      segments: [segUnstaged, segStaged],
      newSide: DiffRows.Side(TextRope(String(repeating: "x\n", count: 12))))

    let inlineLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: false)
    let mappedStaged = DiffStage.mapRow(
      .document(8), group: DiffStageBucket.staged.rawValue, in: inlineLayout)
    XCTAssertEqual(mappedStaged?.bucket, .staged)
    XCTAssertEqual(mappedStaged?.target, .init(side: .new, line: 5), "worktree 8 → index 5")

    let built = DiffRows.stagedLayeredInline(
      [segUnstaged, segStaged], new: plan.newSide, stage: .init(mode: mode, selection: nil))
    let unstageAction = try XCTUnwrap(built.actions.first(where: { $0.operation == .unstage }))
    XCTAssertEqual(unstageAction.selection, LinePatch.Selection(oldLines: [], newLines: [5, 6]))

    // 上段にステージ済み 1 行 → 4 行、下段に未ステージ削除（HEAD 5..<7, index 8..<10, worktree 8..<8）。
    let segStagedTop = DiffLayers.Segment(
      head: 1..<2, index: 1..<5, worktree: 1..<5, kind: .staged)
    let segUnstagedBot = DiffLayers.Segment(
      head: 5..<7, index: 8..<10, worktree: 8..<8, kind: .unstaged)
    let plan2 = EditorDiff.RowPlan.layered(
      segments: [segStagedTop, segUnstagedBot], newSide: plan.newSide)
    let sideLeftLayout = DiffStage.Layout(plan: plan2, mode: mode, isSide: true, isLeft: true)
    let mappedUnstaged = DiffStage.mapRow(
      .document(6), group: DiffStageBucket.unstaged.rawValue, in: sideLeftLayout)
    XCTAssertEqual(mappedUnstaged?.bucket, .unstaged)
    XCTAssertEqual(mappedUnstaged?.target, .init(side: .old, line: 9), "HEAD 6 → index 9")

    let built2 = DiffRows.stagedLayeredSide(
      [segStagedTop, segUnstagedBot], old: plan.newSide, new: plan.newSide,
      stage: .init(mode: mode, selection: nil))
    let stageAction = try XCTUnwrap(built2.actions.first(where: { $0.operation == .stage }))
    XCTAssertEqual(stageAction.selection, LinePatch.Selection(oldLines: [8, 9], newLines: []))
  }

  /// ⇧ 範囲選択は同一区分の複数ハンクを跨いで選択でき、並列ドラッグは押した面のみを更新する。
  func testShiftExtendAndParallelDragSelection() {
    let hunks = [
      LineHunk(old: 1..<3, new: 1..<3),
      LineHunk(old: 6..<7, new: 6..<8),
    ]
    let side = DiffRows.Side(TextRope(String(repeating: "x\n", count: 10)))
    let mode = DiffStage.Mode.twoWay(bucket: .unstaged, valid: .unrestricted)
    let plan = EditorDiff.RowPlan.twoWay(hunks: hunks, newSide: side)
    let inlineLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: false)

    let first = DiffStage.applyEvent(
      .toggle(.inserted(source: 0, line: 1), group: DiffStageBucket.unstaged.rawValue),
      to: nil, key: key, in: inlineLayout)
    XCTAssertEqual(first?.oldLines, [1])
    XCTAssertEqual(first?.newLines, [])

    let extended = DiffStage.applyEvent(
      .extend(to: .document(6), group: DiffStageBucket.unstaged.rawValue),
      to: first, key: key, in: inlineLayout)
    XCTAssertEqual(extended?.oldLines, [1, 2, 6], "ハンク 0〜1 の間の削除行をすべて含む")
    XCTAssertEqual(extended?.newLines, [1, 2, 6], "ハンク 0 の追加行とハンク 1 の対象行を含む")

    let rightLayout = DiffStage.Layout(plan: plan, mode: mode, isSide: true, isLeft: false)
    let dragged = DiffStage.applyEvent(
      .drag(
        from: .document(1), to: .document(7), group: DiffStageBucket.unstaged.rawValue,
        selecting: true),
      to: nil, key: key, in: rightLayout)
    XCTAssertEqual(dragged?.oldLines, [], "並列右面ドラッグは左面を巻き込まない")
    XCTAssertEqual(dragged?.newLines, [1, 2, 6, 7])

    let cleared = DiffStage.applyEvent(
      .drag(
        from: .document(1), to: .document(7), group: DiffStageBucket.unstaged.rawValue,
        selecting: false),
      to: dragged, key: key, in: rightLayout)
    XCTAssertNil(cleared, "既選択行からの解除ドラッグで空になれば nil")
  }

  /// 選択行交差ハンクは通常ボタンを隠して選択先頭行 1 箇所のみに選択用ボタンを置き、
  /// 並列では右面のみ選択の段でも左面の詰め物行へ選択塗りとボタンを転写する。
  func testSelectionGutterButtonsAndSideLeftTransfer() throws {
    let hunks = [
      LineHunk(old: 1..<2, new: 1..<4),
      LineHunk(old: 7..<8, new: 9..<10),
    ]
    let oldSide = DiffRows.Side(TextRope(String(repeating: "x\n", count: 10)))
    let newSide = DiffRows.Side(TextRope(String(repeating: "x\n", count: 12)))
    let selection = DiffLineSelection(
      key: key, bucket: .unstaged, oldLines: [], newLines: [2, 3],
      anchor: .init(side: .new, line: 2))
    let context = DiffStage.Context(
      mode: .twoWay(bucket: .unstaged, valid: .unrestricted), selection: selection)

    let built = DiffRows.stagedSide(hunks, old: oldSide, new: newSide, stage: context)
    let leftDocSpan = try XCTUnwrap(built.left.spans.first(where: { $0.line == 1 }))
    XCTAssertNil(leftDocSpan.gutterButtons, "選択行交差ハンクの先頭行には通常ボタンを出さない")
    guard case .lines(let pads)? = built.left.insertions.first(where: { $0.line == 2 })?.content
    else {
      return XCTFail("左面詰め物行がある")
    }
    XCTAssertEqual(pads.count, 2)
    XCTAssertEqual(pads[0].gutterFill, DiffActionGutter.selectedFill, "右面段 1 の選択が左面詰め物 0 へ転写")
    XCTAssertEqual(pads[1].gutterFill, DiffActionGutter.selectedFill, "右面段 2 の選択が左面詰め物 1 へ転写")
    let selButtons = try XCTUnwrap(pads[0].gutterButtons, "選択先頭行の左面詰め物 0 に選択用ボタン")
    XCTAssertNil(pads[1].gutterButtons, "2 行目の選択行には重複ボタンを出さない")
    XCTAssertEqual(selButtons.trailing?.style, DiffActionGutter.stageSelected)
    let stageAction = built.actions[try XCTUnwrap(selButtons.trailing?.id)]
    XCTAssertTrue(stageAction.isSelectedLines)
    XCTAssertEqual(stageAction.selection, LinePatch.Selection(oldLines: [], newLines: [2, 3]))

    let secondHunkSpan = try XCTUnwrap(built.left.spans.first(where: { $0.line == 7 }))
    let normalButtons = try XCTUnwrap(secondHunkSpan.gutterButtons, "非交差ハンクには通常ボタンを残す")
    XCTAssertEqual(normalButtons.trailing?.style, DiffActionGutter.stage)
    XCTAssertFalse(built.actions[try XCTUnwrap(normalButtons.trailing?.id)].isSelectedLines)

    let rightSelected = try XCTUnwrap(built.right.spans.first(where: { $0.line == 2 }))
    XCTAssertEqual(rightSelected.override, DiffStyle.selectedOverride)
    XCTAssertNil(rightSelected.gutterFill, "並列右面にはガター情報を載せない")
    XCTAssertNil(rightSelected.gutterButtons)
  }
}
