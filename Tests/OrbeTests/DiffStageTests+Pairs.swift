import OrbeEditorCore
import XCTest

@testable import Orbe

/// まとまった行（対の行）の行番号選択。壊れると、まとまった行を選んでも片側しかステージされず、古い行が消えて新しい行が入らない
/// ・見えている行数と合わない件数が出る・狭い窓へ移った時に見えない側の行だけが選ばれたまま残る。
extension DiffStageTests {
  /// 古い側 1〜4 と新しい側 1〜5 の区間に、対が 3 組（2↔1・3↔2・4↔4）。
  private var lines: LineCorrespondence {
    LineCorrespondence(
      hunks: [LineHunk(old: 1..<5, new: 1..<6)],
      pairs: [LinePair(old: 2, new: 1), LinePair(old: 3, new: 2), LinePair(old: 4, new: 4)])
  }

  private func layout(isSide: Bool, isLeft: Bool = false) -> DiffStage.Layout {
    let side = DiffRows.Side(TextRope("0\n1\n2\n3\n4\n5\n6"))
    return DiffStage.Layout(
      plan: .twoWay(lines, newSide: side),
      mode: .twoWay(bucket: .unstaged, valid: .unrestricted), isSide: isSide, isLeft: isLeft)
  }

  private var group: Int { DiffStageBucket.unstaged.rawValue }

  /// まとまった行は 1 行として選べ、両側の行が選ばれる。もう一度押すと、両側とも外れる。
  func testTogglingAPairedLineSelectsBothSidesAsOneLine() {
    let inline = layout(isSide: false)
    let picked = DiffStage.applyEvent(
      .toggle(.document(2), group: group), to: nil, key: key, in: inline)
    XCTAssertEqual(picked?.oldLines, [3])
    XCTAssertEqual(picked?.newLines, [2])
    XCTAssertEqual(picked?.count, 1)
    XCTAssertEqual(picked?.anchor, .pair(old: 3, new: 2))
    XCTAssertNil(
      DiffStage.applyEvent(.toggle(.document(2), group: group), to: picked, key: key, in: inline))
  }

  /// 選べる行は、並びと同じ順（余りの削除行・まとまった行・追加の行）。⇧クリックとドラッグは、その間の行を選ぶ。
  func testRangesFollowTheOrderOfTheRows() {
    let inline = layout(isSide: false)
    XCTAssertEqual(
      DiffStage.selectableRows(for: .unstaged, in: inline),
      [
        .old(1), .pair(old: 2, new: 1), .pair(old: 3, new: 2), .new(3), .pair(old: 4, new: 4),
        .new(5),
      ])
    let anchored = DiffStage.applyEvent(
      .toggle(.document(1), group: group), to: nil, key: key, in: inline)
    let extended = DiffStage.applyEvent(
      .extend(to: .document(3), group: group), to: anchored, key: key, in: inline)
    XCTAssertEqual(extended?.oldLines, [2, 3])
    XCTAssertEqual(extended?.newLines, [1, 2, 3])
    XCTAssertEqual(extended?.count, 3)
    let dragged = DiffStage.applyEvent(
      .drag(from: .document(4), to: .document(2), group: group, selecting: false), to: extended,
      key: key, in: inline)
    XCTAssertEqual(dragged?.oldLines, [2])
    XCTAssertEqual(dragged?.newLines, [1])
  }

  /// 並列は片側ずつ選ぶ。片側だけの行も両側を選んだ対も 1 行と数え、インラインへ移ると対の両側へ広がる。
  func testASideBySideSelectionWidensToWholePairsInline() {
    let left = DiffStage.applyEvent(
      .toggle(.document(2), group: group), to: nil, key: key,
      in: layout(isSide: true, isLeft: true))
    XCTAssertEqual(left?.oldLines, [2])
    XCTAssertEqual(left?.newLines, [])
    let both = DiffStage.applyEvent(
      .extend(to: .document(2), group: group), to: left, key: key, in: layout(isSide: true))
    XCTAssertEqual(both?.oldLines, [2])
    XCTAssertEqual(both?.newLines, [2])
    XCTAssertEqual(both?.count, 2)
    let widened = both?.joiningPairs(in: lines)
    XCTAssertEqual(widened?.oldLines, [2, 3])
    XCTAssertEqual(widened?.newLines, [1, 2])
    XCTAssertEqual(widened?.count, 2)
    XCTAssertEqual(widened?.anchor, .pair(old: 3, new: 2))
  }

  /// インラインで選んだまとまった行を起点に、並列で ⇧クリックすると、押した面の側で起点の行から押した行までを選ぶ。起点に
  /// その側の行が無ければ、押した行だけを足す。
  func testAnInlineAnchorExtendsOnThePressedSide() {
    let inline = layout(isSide: false)
    let paired = DiffStage.applyEvent(
      .toggle(.document(1), group: group), to: nil, key: key, in: inline)
    XCTAssertEqual(paired?.anchor, .pair(old: 2, new: 1), "前提: 起点はまとまった行")
    let right = DiffStage.applyEvent(
      .extend(to: .document(3), group: group), to: paired, key: key, in: layout(isSide: true))
    XCTAssertEqual(right?.oldLines, [2])
    XCTAssertEqual(right?.newLines, [1, 2, 3])
    let left = DiffStage.applyEvent(
      .extend(to: .document(4), group: group), to: paired, key: key,
      in: layout(isSide: true, isLeft: true))
    XCTAssertEqual(left?.oldLines, [2, 3, 4])
    XCTAssertEqual(left?.newLines, [1])
    let added = DiffStage.applyEvent(
      .toggle(.document(3), group: group), to: nil, key: key, in: inline)
    XCTAssertEqual(added?.anchor, .new(3), "前提: 起点は追加の行")
    let other = DiffStage.applyEvent(
      .extend(to: .document(1), group: group), to: added, key: key,
      in: layout(isSide: true, isLeft: true))
    XCTAssertEqual(other?.oldLines, [1])
    XCTAssertEqual(other?.newLines, [3])
  }

  /// ハンク操作の行数は、対を 1 行と数えた行数で、見せ方に依らない。ボタンはハンクの先頭の行に出る。
  func testTheLineCountOfAHunkCountsAPairOnce() throws {
    let context = DiffStage.Context(
      mode: .twoWay(bucket: .unstaged, valid: .unrestricted), selection: nil)
    let old = DiffRows.Side(TextRope("0\n1\n2\n3\n4\n5"))
    let new = DiffRows.Side(TextRope("0\n1\n2\n3\n4\n5\n6"))
    let inline = DiffRows.stagedInline(lines, new: new, stage: context)
    let side = DiffRows.stagedSide(lines, old: old, new: new, stage: context)
    XCTAssertEqual(inline.actions.map(\.lineCount), [6, 6])
    XCTAssertEqual(side.actions.map(\.lineCount), [6, 6])
    guard case .lines(let removed)? = inline.rows.insertions.first?.content else {
      return XCTFail("余りの削除行がある")
    }
    XCTAssertNotNil(removed.first?.gutterButtons)
    XCTAssertTrue(inline.rows.spans.allSatisfy { $0.gutterButtons == nil })
  }

  /// 先頭がまとまった行のハンクは、その行にボタンが出る。選んだまとまった行は、選択の色になって選択の操作を持つ。
  func testAPairedLineCarriesTheButtonsAndTheSelectionFill() throws {
    let lines = LineCorrespondence(
      hunks: [LineHunk(old: 1..<3, new: 1..<3)],
      pairs: [LinePair(old: 1, new: 1), LinePair(old: 2, new: 2)])
    let new = DiffRows.Side(TextRope("0\n1\n2\n3"))
    let mode = DiffStage.Mode.twoWay(bucket: .unstaged, valid: .unrestricted)
    let plain = DiffRows.stagedInline(lines, new: new, stage: .init(mode: mode, selection: nil))
    XCTAssertTrue(plain.rows.insertions.isEmpty)
    let first = try XCTUnwrap(effectiveSpan(ofLine: 1, in: plain.rows.spans))
    XCTAssertEqual(first.line, 1)
    XCTAssertEqual(first.style, DiffStyle.modified)
    XCTAssertEqual(first.otherNumber, 2)
    XCTAssertNotNil(first.gutterButtons)
    XCTAssertEqual(first.numberSelectGroup, group)

    let selection = DiffLineSelection(
      key: key, bucket: .unstaged, oldLines: [2], newLines: [2], in: lines)
    let picked = DiffRows.stagedInline(
      lines, new: new, stage: .init(mode: mode, selection: selection))
    let row = try XCTUnwrap(effectiveSpan(ofLine: 2, in: picked.rows.spans))
    XCTAssertEqual(row.line, 2)
    XCTAssertEqual(row.style, DiffStyle.modified)
    XCTAssertEqual(row.otherNumber, 3)
    XCTAssertEqual(row.override, DiffStyle.selectedOverride)
    XCTAssertEqual(row.gutterFill, DiffActionGutter.selectedFill)
    let action = picked.actions[try XCTUnwrap(row.gutterButtons?.trailing?.id)]
    XCTAssertEqual(action.selection, LinePatch.Selection(oldLines: [2], newLines: [2]))
    XCTAssertEqual(action.lineCount, 1)
  }

  /// 乱数の版で、ステージできるインラインの並びは、見るだけの並びと同じ行・同じ型・同じ番号になり、選べる行は、行番号の列で選べる
  /// 行を上から写したものと一致する。
  func testRandomPairsKeepTheRowsAndTheSelectableRowsTogether() {
    var versions = PairedVersions(seed: 0x42)
    for round in 0..<100 {
      let old = versions.lines(10)
      let new = versions.edited(old)
      let lines = LineCorrespondence(from: old, to: new)
      let side = DiffRows.Side(TextRope(new.joined(separator: "\n")))
      let mode = DiffStage.Mode.twoWay(bucket: .unstaged, valid: .unrestricted)
      let layout = DiffStage.Layout(
        plan: .twoWay(lines, newSide: side), mode: mode, isSide: false)
      let plain = InlineRow.all(DiffRows.inline(lines, new: side), lines: new.count)
      let staged = InlineRow.all(
        DiffRows.stagedInline(lines, new: side, stage: .init(mode: mode, selection: nil)).rows,
        lines: new.count)
      XCTAssertEqual(plain.map(\.position), staged.map(\.position), "回 \(round)")
      XCTAssertEqual(plain.map(\.style), staged.map(\.style), "回 \(round)")
      XCTAssertEqual(plain.map(\.otherLine), staged.map(\.otherLine), "回 \(round)")
      XCTAssertEqual(
        staged.filter { $0.selectGroup != nil }.compactMap {
          DiffStage.mapRow($0.number, group: group, in: layout)?.target
        },
        DiffStage.selectableRows(for: .unstaged, in: layout), "回 \(round)")
    }
  }

  func testSelectingLinesOnlyChangesTheirGroundSideBySide() {
    var versions = PairedVersions(seed: 0x49)
    for round in 0..<100 {
      let old = versions.lines(10)
      let new = versions.edited(old)
      let lines = LineCorrespondence(from: old, to: new)
      let picked = (
        old: lines.hunks.flatMap(\.oldLines).filter { ($0 + round) % 3 == 0 },
        new: lines.hunks.flatMap(\.newLines).filter { ($0 + round) % 4 == 0 }
      )
      let selection = DiffLineSelection(
        key: key, bucket: .unstaged, oldLines: Set(picked.old), newLines: Set(picked.new), in: lines
      )
      let side = { (selection: DiffLineSelection?) in
        let built = DiffRows.stagedSide(
          lines, old: DiffRows.Side(old), new: DiffRows.Side(new),
          stage: .init(
            mode: .twoWay(bucket: .unstaged, valid: .unrestricted), selection: selection))
        return [(built.left, old), (built.right, new)].map { InlineRow.all($0, lines: $1.count) }
      }
      for (rows, selected) in zip(side(nil), side(selection)) {
        XCTAssertEqual(selected.map(\.position), rows.map(\.position), "回 \(round)")
        XCTAssertEqual(selected.map(\.line), rows.map(\.line), "回 \(round)")
        XCTAssertEqual(selected.map(\.style), rows.map(\.style), "回 \(round)")
      }
      let grounded = side(selection).map { rows in
        rows.filter { $0.override == DiffStyle.selectedOverride }.map(\.line)
      }
      XCTAssertEqual(grounded, [picked.old, picked.new], "回 \(round)")
    }
  }

  /// 乱数の 3 つの版で、右クリックのメニューが使うかたまりは、ガターのボタンの対象・行数と一致し、選べる行はどれも、ちょうど 1 つの
  /// かたまりに（対なら両側とも）入る。
  func testRandomBlocksMatchTheGutterButtonsAndHoldEverySelectableRow() {
    var versions = PairedVersions(seed: 0x17)
    for round in 0..<100 {
      let head = versions.lines(10)
      let index = versions.edited(head)
      let work = versions.edited(index)
      let side = DiffRows.Side(TextRope(work.joined(separator: "\n")))
      let lines = LineCorrespondence(from: head, to: work)
      let layers = LayeredCorrespondence(
        staged: LineComparison(from: head, to: index),
        unstaged: LineComparison(from: index, to: work), stagedIndexValidLimit: nil)
      let twoWay = DiffStage.Mode.twoWay(bucket: .unstaged, valid: .unrestricted)
      let layered = DiffStage.Mode.layered(
        stagedValid: .unrestricted, unstagedValid: .unrestricted)
      assertBlocks(
        in: DiffStage.Layout(plan: .twoWay(lines, newSide: side), mode: twoWay, isSide: false),
        match: DiffRows.stagedInline(
          lines, new: side, stage: .init(mode: twoWay, selection: nil)
        ).actions, [.unstaged], "2 層の回 \(round)")
      assertBlocks(
        in: DiffStage.Layout(plan: .layered(layers, newSide: side), mode: layered, isSide: false),
        match: DiffRows.stagedLayeredInline(
          layers, new: side, stage: .init(mode: layered, selection: nil)
        ).actions, [.staged, .unstaged], "3 層の回 \(round)")
    }
  }

  private func assertBlocks(
    in layout: DiffStage.Layout, match actions: [DiffStageAction], _ buckets: [DiffStageBucket],
    _ message: String, line: UInt = #line
  ) {
    for bucket in buckets {
      let blocks = DiffStage.blocks(for: bucket, in: layout)
      let buttons = actions.filter { $0.bucket == bucket && $0.operation != .discard }
      XCTAssertEqual(
        blocks.map { .hunk(old: $0.old, new: $0.new) }, buttons.map(\.target),
        "\(message) \(bucket)", line: line)
      XCTAssertEqual(
        blocks.map(\.lineCount), buttons.map(\.lineCount), "\(message) \(bucket)", line: line)
      for row in DiffStage.selectableRows(for: bucket, in: layout) {
        XCTAssertEqual(
          blocks.filter { $0.contains(row) }.count, 1, "\(message) \(bucket) \(row)", line: line)
      }
    }
  }
}
