import Foundation
import XCTest

@testable import Orbe

extension HarnessStreamWorkGroupTests {
  func testGroupExpandabilityFollowsStepCountAndSingleStepDirectBodyContract() throws {
    let items = mapCommitted([
      human("a"), .tool(tool("t1", kind: "read", output: "x")),
      .tool(tool("t2", kind: "edit", diff: ("a\n", "b\n"))),
      human("b"), .tool(tool("t3", kind: "edit", diff: ("a\n", "b\n"))),
      human("c"), .tool(tool("t4", kind: "execute")),
      human("d"), .thought(text: "考察"),
      human("e"), agentStarted(child: "s2", agent: "plan"),
      human("f"), agentStarted(child: "s99", agent: "gone"),
      human("g"),
      .delivered(items: [
        HarnessDeliveredItem(kind: .childDone, summary: "s2（plan）完了", shown: "")
      ]),
    ])
    let groups = items.workGroups
    XCTAssertEqual(groups.map(\.id), ["wg-1", "wg-4", "wg-6", "wg-8", "wg-10", "wg-12", "wg-14-0"])

    XCTAssertTrue(groups[0].isExpandable)
    XCTAssertFalse(groups[0].usesSingleStepDirectBody, "複数ステップはステップ一覧を経由する 2 段展開")

    XCTAssertTrue(groups[1].isExpandable)
    XCTAssertTrue(groups[1].usesSingleStepDirectBody, "展開可能な単一ツールは 1 クリックで詳細を直出しする")

    XCTAssertFalse(groups[2].isExpandable, "出力も差分も遷移先もない単一ステップは展開しない")
    XCTAssertFalse(groups[2].usesSingleStepDirectBody)

    XCTAssertTrue(groups[3].usesSingleStepDirectBody, "思考 1 件は全文を直出しする")
    XCTAssertTrue(groups[3].isThoughtOnly)

    XCTAssertTrue(groups[4].isExpandable)
    XCTAssertFalse(
      groups[4].usesSingleStepDirectBody,
      "単一の委譲はモデル名と開く › を出すためステップ行を経由する")

    XCTAssertNil(groups[5].steps.first?.log.openSessionId)
    XCTAssertNotNil(groups[5].steps.first?.log.modelPair)
    XCTAssertTrue(groups[5].isExpandable)
    XCTAssertFalse(
      groups[5].usesSingleStepDirectBody, "modelPair のみを持つ単一ステップもステップ行を経由する")

    XCTAssertEqual(groups[6].steps.first?.log.openSessionId, "s2")
    XCTAssertNil(groups[6].steps.first?.log.modelPair)
    XCTAssertFalse(groups[6].steps.first?.log.isExpandable ?? true)
    XCTAssertTrue(
      groups[6].isExpandable, "本文が空でも openSessionId があれば開く › を出すため展開可能")
    XCTAssertFalse(groups[6].usesSingleStepDirectBody)
  }

  func testRemovalTargetsOnlyTheExpandedGroupOrStepWhoseBodyDisappears() {
    let single = mapCommitted([
      human("依頼"), .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n"))),
    ])
    let two = mapCommitted([
      human("依頼"), .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n"))),
      .tool(tool("t2", kind: "read", output: "x")),
    ])
    let expandedGroup: (String) -> Bool = { $0 == "wg-1" }
    let expandedGroupAndStep: (String) -> Bool = { $0 == "wg-1" || $0 == "wg-1-tool-t1" }

    let three = mapCommitted([
      human("依頼"),
      .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n"))),
      .tool(tool("t2", kind: "read", output: "出力")),
      .tool(tool("t3", kind: "read", output: "出力 3")),
    ])
    XCTAssertEqual(removal([], two, expandedGroup), .none)
    XCTAssertEqual(removal(two, three, expandedGroupAndStep), .none)
    XCTAssertEqual(removal(single, two, expandedGroup), .expanded("wg-1"))
    XCTAssertEqual(removal(two, single, expandedGroupAndStep), .expanded("wg-1"))
    XCTAssertEqual(removal(single, two, { _ in false }), .none)

    let withoutT2 = mapCommitted([
      human("依頼"),
      .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n"))),
      .tool(tool("t3", kind: "read", output: "出力 3")),
    ])
    XCTAssertEqual(
      removal(three, withoutT2, { ["wg-1", "wg-1-tool-t2"].contains($0) }),
      .expanded("wg-1-tool-t2"))
    XCTAssertEqual(removal(three, withoutT2, expandedGroupAndStep), .none)
    XCTAssertEqual(removal(three, withoutT2, { $0 == "wg-1-tool-t2" }), .none)
  }

  func testGroupRemovalAndDirectStepReplacementHaveDifferentTargets() {
    let base = mapCommitted([human("依頼")])
    let directT1 = mapCommitted([human("依頼"), .tool(tool("t1", kind: "execute", output: "出力 1"))])
    let directT2 = mapCommitted([human("依頼"), .tool(tool("t2", kind: "execute", output: "出力 2"))])
    let expandedGroup: (String) -> Bool = { $0 == "wg-1" }

    let closed = mapCommitted([human("依頼"), .tool(tool("t1", kind: "execute"))])
    let removedGroup = HarnessStreamFocusRemoval.targets(itemIds: ["wg-1"], expandedIds: [])
    XCTAssertEqual(removal(directT1, base, expandedGroup), removedGroup)
    XCTAssertEqual(removal(directT1, base, { _ in false }), removedGroup)
    XCTAssertEqual(removal(directT1, directT2, expandedGroup), .expanded("wg-1"))
    XCTAssertEqual(removal(directT1, closed, expandedGroup), .expanded("wg-1"))
  }

  func testRemovalCollectsAllMissingAndReplacedItems() {
    let committed = HarnessStreamEntryMapper.mapCommitted(
      [human("依頼"), .toolRejected(tool: "Skill", error: "不可", reason: .skillUnavailable)],
      context: context())
    let streaming = compose(committed, [.message(text: "途中")])
    XCTAssertEqual(
      removal(streaming, committed.items, { _ in false }),
      .targets(itemIds: ["p-message-0"], expandedIds: []))
    XCTAssertEqual(removal(streaming, compose(committed, [.message(text: "途中の続き")])), .none)
    XCTAssertEqual(
      removal(committed.items, Array(committed.items.dropLast()), { _ in false }),
      .targets(itemIds: ["c-1"], expandedIds: []))
    let replaced = mapCommitted([human("依頼"), .message(text: "確定")])
    XCTAssertEqual(
      removal(streaming, replaced), .targets(itemIds: ["c-1", "p-message-0"], expandedIds: []))
    XCTAssertEqual(
      removal(replaced, []), .targets(itemIds: ["c-0-0", "c-1"], expandedIds: []))
  }

  func testParentHandoffRemovalTargetsTheItem() throws {
    let items = mapCommitted([
      human("依頼"), .tool(tool("t1", kind: "read", output: "x")),
      .parentHandoff(
        .init(
          fromKind: .claude, fromModel: nil, toKind: .codex, toModel: nil, recentTurnCount: 1,
          changedFiles: [], totalChangedFileCount: 0, resumableChildren: [],
          totalResumableChildCount: 0)),
    ])
    let handoff = try XCTUnwrap(items.last)
    guard case .parentHandoff = handoff.kind else {
      return XCTFail("親 CLI 切替は独立した境界線アイテムになる")
    }
    XCTAssertEqual(removal(items, items), .none)
    XCTAssertEqual(
      removal(items, Array(items.dropLast()), { _ in false }),
      .targets(itemIds: [handoff.id], expandedIds: []))
  }

  func testRemovalCombinesMissingItemsWithInvalidatedStepsAndBlocks() {
    let previous = mapCommitted([
      .tool(tool("t1", kind: "read", output: "本文")),
      .tool(tool("t2", kind: "read", output: "出力")),
      .tool(tool("t3", kind: "read", output: "結果")),
      .message(text: "回答"),
    ])
    let next = mapCommitted([
      .tool(tool("t1", kind: "read")),
      .tool(tool("t2", kind: "read", output: "出力")),
      .tool(tool("t3", kind: "edit", diff: ("a\n", "b\n"))),
    ])
    XCTAssertEqual(
      removal(previous, next),
      .targets(
        itemIds: ["c-3"], expandedIds: ["wg-0-tool-t1"], logParts: ["wg-0-tool-t3": [.body(0)]]))
    XCTAssertEqual(
      removal(previous, next, { $0 == "wg-0" }), .targets(itemIds: ["c-3"], expandedIds: []))
  }

  func testLogRemovalTargetsOnlyMissingOrReplacedBlocksWhileExpanded() {
    let previous = logItems([
      .prose("本文"), .code("出力"), .detailLine(.raw("詳細")),
      .sessionLink(sessionId: "s2", label: .raw("子")),
    ])
    let appended = logItems([
      .prose("段落"), .code("結果"), .detailLine(.raw("情報")),
      .sessionLink(sessionId: "s3", label: .raw("子")), .prose("追記"),
    ])
    let replaced = logItems([
      .prose("本文"), .diff(path: "a", result: .empty, source: nil), .detailLine(.raw("詳細")),
      .sessionLink(sessionId: "s2", label: .raw("子")),
    ])
    XCTAssertEqual(removal(previous, appended), .none)
    XCTAssertEqual(removal(appended, previous), removedLogParts([.body(4)]))
    XCTAssertEqual(removal(previous, replaced), removedLogParts([.body(1)]))
    XCTAssertEqual(removal(previous, logItems([])), .expanded("log"))
    XCTAssertEqual(removal(previous, replaced, { _ in false }), .none)
    XCTAssertEqual(removal(previous, logItems([]), { _ in false }), .none)
  }

  func testDiffRemovalDistinguishesSelectableRowsFromThePath() {
    let rows = HarnessDiffBuilder.build(oldText: "a\n", newText: "b\n")
    let source = HarnessDiffSource(path: "a.swift", newText: "b\n")
    func diff(
      _ result: HarnessDiffResult, path: String = "a.swift", source: HarnessDiffSource? = nil
    ) -> [HarnessStreamItem] {
      logItems([.diff(path: path, result: result, source: source)])
    }
    let oversized = HarnessDiffResult(
      rows: rows.rows, addedCount: 1, removedCount: 1, truncatedRowCount: 0, isInputTooLarge: true)
    let preview = diff(rows)
    let applied = diff(rows, source: source)
    XCTAssertEqual(removal(preview, diff(.empty)), removedLogParts([.body(0)]))
    XCTAssertEqual(removal(preview, diff(.inputTooLarge)), removedLogParts([.body(0)]))
    XCTAssertEqual(removal(preview, diff(oversized)), removedLogParts([.body(0)]))
    XCTAssertEqual(removal(diff(oversized), diff(.empty)), .none)
    XCTAssertEqual(removal(preview, applied), removedLogParts([.path(0)]))
    XCTAssertEqual(removal(preview, diff(rows, path: "")), removedLogParts([.path(0)]))
    XCTAssertEqual(removal(diff(rows, path: ""), applied), .none)
    XCTAssertEqual(removal(applied, preview), .none)
    XCTAssertEqual(removal(applied, diff(.empty, source: source)), removedLogParts([.body(0)]))
    XCTAssertEqual(removal(diff(.empty), preview), .none)
    XCTAssertEqual(removal(preview, diff(rows, path: "b.swift")), .none)
    let replacement = diff(HarnessDiffBuilder.build(oldText: "c", newText: "d"), path: "b.swift")
    XCTAssertEqual(removal(preview, replacement), removedLogParts([.body(0), .path(0)]))
  }

  func testBlocksAtTheSamePathRetainDistinctIdsAcrossPartialUpdates() {
    let first = HarnessStreamLogItem.BodyBlock.diff(
      path: "a.swift", result: HarnessDiffBuilder.build(oldText: "a", newText: "b"), source: nil)
    let second = HarnessStreamLogItem.BodyBlock.diff(
      path: "a.swift", result: HarnessDiffBuilder.build(oldText: "c", newText: "d"), source: nil)
    let previous = HarnessStreamLogItem.Body([first, second, .code("出力")])
    let next = previous.updating(with: [second, .code("出力")])
    XCTAssertEqual(next.ids, [1, 2])
    XCTAssertEqual(previous.removedFocusParts(next: next), [.body(0), .path(0)])
    let appended = next.updating(with: [first, second, .code("出力")])
    XCTAssertEqual(Set(appended.ids).count, 3)
    XCTAssertEqual(Array(appended.ids.suffix(2)), next.ids)
    XCTAssertTrue(next.removedFocusParts(next: appended).isEmpty)
  }

  func testMovedDiffKeepsBodyWhenItsPathAndPrecedingPathlessDiffDisappear() {
    let rows = HarnessDiffBuilder.build(oldText: "a", newText: "b")
    let previous = HarnessStreamLogItem.Body([
      .diff(path: "", result: .empty, source: nil),
      .diff(path: "b.swift", result: rows, source: nil),
    ])
    let next = previous.updating(with: [.diff(path: "", result: rows, source: nil)])
    XCTAssertEqual(next.ids, [1])
    XCTAssertEqual(previous.removedFocusParts(next: next), [.path(1)])
  }

  func testMovedDiffRequiresUniqueResultAmongUnmatchedBlocksOnBothSides() {
    let rows = HarnessDiffBuilder.build(oldText: "a", newText: "b")
    func diff(_ path: String) -> HarnessStreamLogItem.BodyBlock {
      .diff(path: path, result: rows, source: nil)
    }
    let previous = HarnessStreamLogItem.Body([.code("補足"), diff("a"), diff("b")])
    let ambiguous = previous.updating(with: [diff("")])
    XCTAssertEqual(
      previous.removedFocusParts(next: ambiguous),
      [
        .body(0), .body(1), .path(1), .body(2), .path(2),
      ])
    let single = HarnessStreamLogItem.Body([diff("a")])
    let duplicated = single.updating(with: [.code("補足"), diff("b"), diff("c")])
    XCTAssertEqual(single.removedFocusParts(next: duplicated), [.body(0), .path(0)])

    let exact = previous.updating(with: [diff(""), diff("a")])
    XCTAssertEqual(exact.ids, [2, 1])
    let changed = HarnessStreamLogItem.BodyBlock.diff(path: "a", result: .empty, source: nil)
    let samePath = previous.updating(with: [diff(""), changed])
    XCTAssertEqual(samePath.ids, [2, 1])
  }

  private func removedLogParts(
    _ parts: Set<HarnessStreamFocusScope.LogPart>
  ) -> HarnessStreamFocusRemoval {
    .targets(itemIds: [], expandedIds: [], logParts: ["log": parts])
  }

  private func logItems(_ blocks: [HarnessStreamLogItem.BodyBlock]) -> [HarnessStreamItem] {
    let log = HarnessStreamEntryMapper.makeLog(
      id: "log", dot: .chevron, verb: .raw("Edit"), main: .raw("a.swift"), bodyBlocks: blocks)
    return [HarnessStreamItem(id: log.id, turnIndex: nil, isTurnAnchor: false, kind: .log(log))]
  }

  private func compose(
    _ committed: HarnessStreamEntryMapper.CommittedProjection,
    _ pending: [HarnessPendingEntry]
  ) -> [HarnessStreamItem] {
    HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committed, pending: mapPending(pending)
    ).items
  }

  private func removal(
    _ previous: [HarnessStreamItem],
    _ next: [HarnessStreamItem],
    _ isExpanded: (String) -> Bool = { _ in true }
  ) -> HarnessStreamFocusRemoval {
    HarnessStreamEntryMapper.removedFocusTargets(
      previous: previous, next: next, isExpanded: isExpanded)
  }
}
