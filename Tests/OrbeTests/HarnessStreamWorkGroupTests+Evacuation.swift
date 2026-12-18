import Foundation
import XCTest

@testable import Orbe

/// 作業グループの 2 段展開の可否（単一ステップ直出し・ボディ空の非展開）と、表示列差し替え時の
/// ストリーム焦点退避判定（`needsStreamFocusEvacuation`）を守る。
extension HarnessStreamWorkGroupTests {
  /// 複数ステップは 2 段展開、展開可能な単一ステップはまとめ行直下へ直出し、ボディ空の単一ステップは展開不可。
  func testGroupExpandabilityFollowsStepCountAndSingleStepBody() throws {
    let items = mapCommitted([
      human("a"), .tool(tool("t1", kind: "read", output: "x")),
      .tool(tool("t2", kind: "edit", diff: ("a\n", "b\n"))),
      human("b"), .tool(tool("t3", kind: "edit", diff: ("a\n", "b\n"))),
      human("c"), .tool(tool("t4", kind: "execute")),
      human("d"), .thought(text: "考察"),
    ])
    let groups = items.workGroups
    XCTAssertEqual(groups.map(\.id), ["wg-1", "wg-4", "wg-6", "wg-8"])

    XCTAssertTrue(groups[0].isExpandable)
    XCTAssertFalse(groups[0].usesSingleStepDirectBody, "複数ステップはステップ一覧を経由する 2 段展開")

    XCTAssertTrue(groups[1].isExpandable)
    XCTAssertTrue(groups[1].usesSingleStepDirectBody, "展開可能な単一ステップは 1 クリックで詳細を直出しする")

    XCTAssertFalse(groups[2].isExpandable, "出力も差分もない単一ステップは展開しない")
    XCTAssertFalse(groups[2].usesSingleStepDirectBody)
    let running = try unwrapWorkGroup(
      mapPending([.tool(tool("t5", kind: "execute", status: .inProgress))]).composedItems.first)
    XCTAssertFalse(running.isExpandable, "実行中でも出力のない単一ステップは展開しない")

    XCTAssertTrue(groups[3].usesSingleStepDirectBody, "思考 1 件は全文を直出しする")
    XCTAssertTrue(groups[3].isThoughtOnly)
  }

  /// 展開中の選択可能サブツリーが除去・置換されるときだけ退避し、ステップ追加などの非除去更新では退避しない。
  func testFocusEvacuationTriggersOnlyWhenExpandedSubtreeIsRemovedOrReplaced() throws {
    let committed = HarnessStreamEntryMapper.mapCommitted(
      [human("依頼"), .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n")))], context: context())
    let singleRunning = compose(committed, [])
    let twoRunning = compose(committed, [.tool(tool("t2", kind: "read", status: .inProgress))])
    let twoSettled = mapCommitted([
      human("依頼"), .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n"))),
      .tool(tool("t2", kind: "read", output: "x")),
    ])
    let expandedGroup: (String) -> Bool = { $0 == "wg-1" }
    let expandedGroupAndStep: (String) -> Bool = { $0 == "wg-1" || $0 == "wg-1-tool-t1" }

    XCTAssertFalse(evacuates([], twoRunning, expandedGroup), "初回表示では退避しない")
    XCTAssertFalse(
      evacuates(twoRunning, twoSettled, expandedGroupAndStep),
      "進行中ステップの確定（非除去の完了）では退避しない")
    XCTAssertTrue(
      evacuates(singleRunning, twoRunning, expandedGroup), "1 ステップ直出しから 2 段展開への切替で退避する")
    XCTAssertTrue(
      evacuates(twoRunning, singleRunning, expandedGroupAndStep), "2 段展開から 1 ステップ直出しへの切替で退避する")
    XCTAssertFalse(
      evacuates(singleRunning, twoRunning, { _ in false }), "閉じたグループの構成変化では退避しない")

    let threeRunning = compose(
      committed,
      [
        .tool(tool("t2", kind: "read", status: .inProgress, output: "途中出力")),
        .tool(tool("t3", kind: "read", status: .inProgress)),
      ])
    let withoutT2 = compose(committed, [.tool(tool("t3", kind: "read", status: .inProgress))])
    XCTAssertTrue(
      evacuates(threeRunning, withoutT2, { ["wg-1", "wg-1-tool-t2"].contains($0) }),
      "展開中ステップの消滅で退避する")
    XCTAssertFalse(
      evacuates(threeRunning, withoutT2, expandedGroupAndStep), "展開していないステップの消滅では退避しない")
  }

  /// 展開中のグループが消えたとき、直出し中の単一ステップが別のステップに差し替わったときに退避する。
  func testFocusEvacuationTriggersWhenExpandedGroupVanishesOrDirectStepIsReplaced() {
    let committed = HarnessStreamEntryMapper.mapCommitted([human("依頼")], context: context())
    let directT1 = compose(
      committed, [.tool(tool("t1", kind: "execute", status: .inProgress, output: "出力 1"))])
    let directT2 = compose(
      committed, [.tool(tool("t2", kind: "execute", status: .inProgress, output: "出力 2"))])
    let expandedGroup: (String) -> Bool = { $0 == "wg-1" }

    XCTAssertTrue(
      evacuates(directT1, committed.items, expandedGroup), "展開中の作業グループの消滅で退避する")
    XCTAssertTrue(
      evacuates(directT1, directT2, expandedGroup), "同じグループ ID のまま直出しステップが差し替わると退避する")
  }

  /// 進行中回答の消滅、単体ログの消滅で退避する。
  func testFocusEvacuationTriggersOnStreamingMessageAndStandaloneLogRemoval() {
    let committed = HarnessStreamEntryMapper.mapCommitted(
      [human("依頼"), .agentResumed(child: "s2", childKind: .codex, group: nil)],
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
      evacuates(items, Array(items.dropLast()), { $0 == handoff.id }), "展開中の境界線の消滅で退避する")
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
