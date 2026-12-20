import Foundation
import XCTest

@testable import Orbe

/// 作業グループの 2 段展開の可否（単一ステップ直出しの条件・モデル名や `開く ›` 付きのステップ行経由・
/// ボディ空の非展開）と、表示列差し替え時のストリーム焦点退避判定（`needsStreamFocusEvacuation`）を守る。
extension HarnessStreamWorkGroupTests {
  /// 複数ステップおよびモデル名・`開く ›` を持つ単一ステップはステップ一覧を経由し、
  /// それ以外の展開可能な単一ステップは直出し、ボディも遷移先も空の単一ステップは展開不可。
  func testGroupExpandabilityFollowsStepCountAndSingleStepDirectBodyContract() throws {
    let items = mapCommitted([
      human("a"), .tool(tool("t1", kind: "read", output: "x")),
      .tool(tool("t2", kind: "edit", diff: ("a\n", "b\n"))),
      human("b"), .tool(tool("t3", kind: "edit", diff: ("a\n", "b\n"))),
      human("c"), .tool(tool("t4", kind: "execute")),
      human("d"), .thought(text: "考察"),
      human("e"), agentStarted(child: "s2", role: "plan"),
      human("f"), agentStarted(child: "s99", role: "gone"),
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

    // 単独弁別: openSessionId == nil && modelPair != nil（未知子の委譲）でも直出しせずステップ行を経由。
    XCTAssertNil(groups[5].steps.first?.log.openSessionId)
    XCTAssertNotNil(groups[5].steps.first?.log.modelPair)
    XCTAssertTrue(groups[5].isExpandable)
    XCTAssertFalse(
      groups[5].usesSingleStepDirectBody, "modelPair のみを持つ単一ステップもステップ行を経由する")

    // 単独弁別: openSessionId != nil && modelPair == nil && bodyBlocks.isEmpty（本文空の既知子報告）。
    XCTAssertEqual(groups[6].steps.first?.log.openSessionId, "s2")
    XCTAssertNil(groups[6].steps.first?.log.modelPair)
    XCTAssertFalse(groups[6].steps.first?.log.isExpandable ?? true)
    XCTAssertTrue(
      groups[6].isExpandable, "本文が空でも openSessionId があれば開く › を出すため展開可能")
    XCTAssertFalse(groups[6].usesSingleStepDirectBody)
  }

  /// 展開中の選択可能サブツリーが除去・置換されるときだけ退避し、ステップ追加などの非除去更新では退避しない。
  func testFocusEvacuationTriggersOnlyWhenExpandedSubtreeIsRemovedOrReplaced() throws {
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
    XCTAssertFalse(evacuates([], two, expandedGroup), "初回表示では退避しない")
    XCTAssertFalse(
      evacuates(two, three, expandedGroupAndStep), "2 段展開中へのステップ追加など非除去更新では退避しない")
    XCTAssertTrue(
      evacuates(single, two, expandedGroup), "1 ステップ直出しから 2 段展開への切替で退避する")
    XCTAssertTrue(
      evacuates(two, single, expandedGroupAndStep), "2 段展開から 1 ステップ直出しへの切替で退避する")
    XCTAssertFalse(
      evacuates(single, two, { _ in false }), "閉じたグループの構成変化では退避しない")

    let withoutT2 = mapCommitted([
      human("依頼"),
      .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n"))),
      .tool(tool("t3", kind: "read", output: "出力 3")),
    ])
    XCTAssertTrue(
      evacuates(three, withoutT2, { ["wg-1", "wg-1-tool-t2"].contains($0) }),
      "展開中ステップの消滅で退避する")
    XCTAssertFalse(
      evacuates(three, withoutT2, expandedGroupAndStep), "展開していないステップの消滅では退避しない")
  }

  /// 展開中のグループが消えたとき、直出し中の単一ステップが別のステップに差し替わったときに退避する。
  func testFocusEvacuationTriggersWhenExpandedGroupVanishesOrDirectStepIsReplaced() {
    let base = mapCommitted([human("依頼")])
    let directT1 = mapCommitted([human("依頼"), .tool(tool("t1", kind: "execute", output: "出力 1"))])
    let directT2 = mapCommitted([human("依頼"), .tool(tool("t2", kind: "execute", output: "出力 2"))])
    let expandedGroup: (String) -> Bool = { $0 == "wg-1" }

    XCTAssertTrue(
      evacuates(directT1, base, expandedGroup), "展開中の作業グループの消滅で退避する")
    XCTAssertTrue(
      evacuates(directT1, directT2, expandedGroup), "同じグループ ID のまま直出しステップが差し替わると退避する")
  }

  /// 進行中回答の消滅、単体ログの消滅で退避する。
  func testFocusEvacuationTriggersOnStreamingMessageAndStandaloneLogRemoval() {
    let committed = HarnessStreamEntryMapper.mapCommitted(
      [human("依頼"), .toolRejected(tool: "Skill", error: "不可", reason: .skillUnavailable)],
      context: context())
    let streaming = compose(committed, [.message(text: "途中")])
    XCTAssertTrue(
      evacuates(streaming, committed.items, { _ in false }), "進行中回答 p-message-0 の消滅で退避する")
    XCTAssertFalse(
      evacuates(streaming, compose(committed, [.message(text: "途中の続き")]), { _ in false }),
      "進行中回答の本文更新では退避しない")
    XCTAssertTrue(
      evacuates(committed.items, Array(committed.items.dropLast()), { _ in false }),
      "単体ログの消滅で退避する")
  }

  /// 親 CLI 切替の境界線は作業グループへ吸収されない独立アイテムとして残り、消滅したときだけ退避する。
  func testFocusEvacuationTriggersOnParentHandoffRemoval() throws {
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
    XCTAssertFalse(evacuates(items, items, { _ in true }), "境界線が残る更新では退避しない")
    XCTAssertTrue(
      evacuates(items, Array(items.dropLast()), { _ in false }), "境界線の消滅で退避する")
  }

  private func compose(
    _ committed: HarnessStreamEntryMapper.CommittedProjection,
    _ pending: [HarnessPendingEntry]
  ) -> [HarnessStreamItem] {
    HarnessStreamEntryMapper.composeDisplayedItems(
      committed: committed, pending: mapPending(pending)
    ).items
  }

  private func evacuates(
    _ previous: [HarnessStreamItem],
    _ next: [HarnessStreamItem],
    _ isExpanded: (String) -> Bool
  ) -> Bool {
    HarnessStreamEntryMapper.needsStreamFocusEvacuation(
      previous: previous, next: next, isExpanded: isExpanded)
  }
}
