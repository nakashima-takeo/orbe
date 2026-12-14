import Foundation
import OrbeEditorCore
import XCTest

@testable import Orbe

/// `DiffStage` の両側実在片側空ファイル境界と大規模非交差ハンクの O(1) 境界畳み・遅延展開テスト。
extension DiffStageTests {
  /// 両側実在で片側が空ファイル（`""`）のとき、空側のダミー 0 行目を除外し `LinePatch.apply` と整合する。
  func testBothPresentEmptySideExcludesDummyZeroLine() throws {
    let emptyRope = TextRope("")
    let contentRope = TextRope("a\nb")

    // old = "", new = "a\nb"（両側実在）: old のダミー 0 行目は選択不可・破棄件数に含めない
    let validAdd = DiffStage.ValidLines(old: emptyRope, new: contentRope)
    XCTAssertEqual(validAdd, DiffStage.ValidLines(oldLimit: 0, newLimit: nil))
    let addHunks = DiffRows.hunks(old: emptyRope, new: contentRope, limit: EditorDiff.hunkLimit)
    let addMode = DiffStage.Mode.twoWay(bucket: .unstaged, valid: validAdd)
    let addInline = DiffRows.stagedInline(
      addHunks, new: DiffRows.Side(contentRope), stage: .init(mode: addMode, selection: nil))
    guard case .lines(let oldDummy)? = addInline.rows.insertions.first?.content else {
      return XCTFail("空側ダミー削除差し込み行がある")
    }
    XCTAssertEqual(oldDummy.map(\.numberSelectGroup), [nil], "空側ダミー 0 行目は選択不可")
    XCTAssertNil(oldDummy[0].gutterButtons, "空側ダミー 0 行目にはボタンを出さない")
    XCTAssertEqual(effectiveSpan(ofLine: 0, in: addInline.rows.spans)?.numberSelectGroup, 1)
    XCTAssertNotNil(effectiveSpan(ofLine: 0, in: addInline.rows.spans)?.gutterButtons)
    XCTAssertEqual(
      addInline.actions[1].selection, LinePatch.Selection(oldLines: [], newLines: [0, 1]))
    XCTAssertEqual(addInline.actions[1].lineCount, 2, "ダミー 0 行目を破棄・ステージ行数に数えない")

    let addSide = DiffRows.stagedSide(
      addHunks, old: DiffRows.Side(emptyRope), new: DiffRows.Side(contentRope),
      stage: .init(mode: addMode, selection: nil))
    XCTAssertNil(effectiveSpan(ofLine: 0, in: addSide.left.spans)?.numberSelectGroup)
    XCTAssertEqual(effectiveSpan(ofLine: 0, in: addSide.right.spans)?.numberSelectGroup, 1)
    XCTAssertEqual(
      addSide.actions[1].selection, LinePatch.Selection(oldLines: [], newLines: [0, 1]))

    // old = "a\nb", new = ""（両側実在）: new のダミー 0 行目は選択不可
    let validDel = DiffStage.ValidLines(old: contentRope, new: emptyRope)
    XCTAssertEqual(validDel, DiffStage.ValidLines(oldLimit: nil, newLimit: 0))
    let delHunks = DiffRows.hunks(old: contentRope, new: emptyRope, limit: EditorDiff.hunkLimit)
    let delInline = DiffRows.stagedInline(
      delHunks, new: DiffRows.Side(emptyRope),
      stage: .init(mode: .twoWay(bucket: .unstaged, valid: validDel), selection: nil))
    XCTAssertNil(effectiveSpan(ofLine: 0, in: delInline.rows.spans)?.numberSelectGroup)
    XCTAssertEqual(
      delInline.actions[1].selection, LinePatch.Selection(oldLines: [0, 1], newLines: []))
    XCTAssertEqual(delInline.actions[1].lineCount, 2)

    let delSide = DiffRows.stagedSide(
      delHunks, old: DiffRows.Side(contentRope), new: DiffRows.Side(emptyRope),
      stage: .init(mode: .twoWay(bucket: .unstaged, valid: validDel), selection: nil))
    XCTAssertEqual(effectiveSpan(ofLine: 0, in: delSide.left.spans)?.numberSelectGroup, 1)
    XCTAssertNotNil(effectiveSpan(ofLine: 0, in: delSide.left.spans)?.gutterButtons)
    XCTAssertNil(effectiveSpan(ofLine: 0, in: delSide.right.spans)?.numberSelectGroup)
    XCTAssertEqual(
      delSide.actions[1].selection, LinePatch.Selection(oldLines: [0, 1], newLines: []))

    // 3 層（String 版 index）でも両側実在の空側上限 0 が一致する
    XCTAssertEqual(
      DiffStage.ValidLines(old: DiffStage.SideText(""), new: DiffStage.SideText("a\nb")),
      DiffStage.ValidLines(oldLimit: 0, newLimit: nil))
    XCTAssertEqual(
      DiffStage.ValidLines(old: DiffStage.SideText("a\nb"), new: DiffStage.SideText("")),
      DiffStage.ValidLines(oldLimit: nil, newLimit: 0))
  }

  /// 大規模非交差ハンクでも文書行 `spans` は境界点のみに畳まれ、`DiffStageAction` は範囲を O(1) 保持して遅延展開する。
  func testLargeNonIntersectingHunkFoldsSpansAndDefersSelection() {
    let lineCount = 10_000
    let text = String(repeating: "x\n", count: lineCount)
    let rope = TextRope(text)
    let hunks = DiffRows.hunks(old: nil, new: rope, limit: EditorDiff.hunkLimit)
    let valid = DiffStage.ValidLines(old: nil, new: rope)
    let mode = DiffStage.Mode.twoWay(bucket: .unstaged, valid: valid)

    let inlineBuilt = DiffRows.stagedInline(
      hunks, new: DiffRows.Side(rope), stage: .init(mode: mode, selection: nil))
    XCTAssertEqual(inlineBuilt.rows.spans.count, 2, "先頭有効行と末尾センチネル境界の 2 件のみ")
    XCTAssertEqual(inlineBuilt.rows.spans[0].line, 0)
    XCTAssertEqual(inlineBuilt.rows.spans[0].numberSelectGroup, 1)
    XCTAssertEqual(inlineBuilt.rows.spans[1].line, lineCount)
    XCTAssertNil(inlineBuilt.rows.spans[1].numberSelectGroup)
    XCTAssertEqual(
      inlineBuilt.actions[1].target, .hunk(old: 0..<0, new: 0..<lineCount),
      "ハンク操作は範囲のまま保持する")
    XCTAssertEqual(inlineBuilt.actions[1].lineCount, lineCount)
    XCTAssertEqual(inlineBuilt.actions[1].selection.newLines.count, lineCount)

    // 大規模ハンクに対する少数選択の交差判定（小側走査）
    let smallSel = DiffLineSelection(
      key: key, bucket: .unstaged, oldLines: [], newLines: [lineCount - 1],
      anchor: .init(side: .new, line: lineCount - 1))
    XCTAssertTrue(
      DiffStage.intersects(
        selection: smallSel, bucket: .unstaged, old: 0..<0, new: 0..<(lineCount + 1), valid: valid))
    let sentinelSel = DiffLineSelection(
      key: key, bucket: .unstaged, oldLines: [], newLines: [lineCount],
      anchor: .init(side: .new, line: lineCount))
    XCTAssertFalse(
      DiffStage.intersects(
        selection: sentinelSel, bucket: .unstaged, old: 0..<0, new: 0..<(lineCount + 1),
        valid: valid))
  }

  /// 大規模非交差ハンクの並列左右（`emitNonIntersectingSideLeftDocument` / `RightDocument`）も
  /// 境界点のみに O(1) 畳みされ、削除側・追加側ともにセンチネル境界で属性が正しく切り替わる。
  func testLargeNonIntersectingSideHunkFoldsSpansAtBoundaries() {
    let lineCount = 10_000
    let rope = TextRope(String(repeating: "x\n", count: lineCount))

    let delHunks = DiffRows.hunks(old: rope, new: nil, limit: EditorDiff.hunkLimit)
    let delValid = DiffStage.ValidLines(old: rope, new: nil)
    let delSide = DiffRows.stagedSide(
      delHunks, old: DiffRows.Side(rope), new: DiffRows.Side(nil),
      stage: .init(mode: .twoWay(bucket: .staged, valid: delValid), selection: nil))
    XCTAssertEqual(delSide.left.spans.count, 2, "削除側並列左面も先頭と末尾センチネル境界の 2 件のみ")
    XCTAssertEqual(delSide.left.spans[0].line, 0)
    XCTAssertEqual(delSide.left.spans[0].numberSelectGroup, 0)
    XCTAssertEqual(delSide.left.spans[0].gutterFill, DiffActionGutter.stagedFill)
    XCTAssertNotNil(delSide.left.spans[0].gutterButtons)
    XCTAssertEqual(delSide.left.spans[1].line, lineCount)
    XCTAssertNil(delSide.left.spans[1].numberSelectGroup)
    XCTAssertNil(delSide.left.spans[1].gutterFill)
    XCTAssertNil(delSide.left.spans[1].gutterButtons)
    XCTAssertEqual(delSide.actions[0].target, .hunk(old: 0..<lineCount, new: 0..<0))
    XCTAssertEqual(delSide.actions[0].lineCount, lineCount)

    let addHunks = DiffRows.hunks(old: nil, new: rope, limit: EditorDiff.hunkLimit)
    let addValid = DiffStage.ValidLines(old: nil, new: rope)
    let addSide = DiffRows.stagedSide(
      addHunks, old: DiffRows.Side(nil), new: DiffRows.Side(rope),
      stage: .init(mode: .twoWay(bucket: .unstaged, valid: addValid), selection: nil))
    XCTAssertEqual(addSide.right.spans.count, 2, "追加側並列右面も先頭と末尾センチネル境界の 2 件のみ")
    XCTAssertEqual(addSide.right.spans[0].line, 0)
    XCTAssertEqual(addSide.right.spans[0].numberSelectGroup, 1)
    XCTAssertEqual(addSide.right.spans[1].line, lineCount)
    XCTAssertNil(addSide.right.spans[1].numberSelectGroup)
    XCTAssertEqual(addSide.actions[1].target, .hunk(old: 0..<0, new: 0..<lineCount))
  }
}
