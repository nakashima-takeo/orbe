import Foundation
import XCTest

@testable import Orbe

/// `HarnessStreamModel` の単一表示列（`displayedItems`）が、確定追記と進行中更新の 2 段通知をまたいで
/// 作業グループ ID・ステップ ID・手動展開を保ち、進行中更新では確定投影を作り直さないことを守る。
/// あわせて `⌃O` の全段一括開閉と、進行中末尾を含むターンジャンプの基準を守る。
extension HarnessStreamWorkGroupTests {
  /// 1 ステップ目進行中 → 確定＋2 ステップ目進行中 → 自動許可の割り込み → 遅延差分の統合をまたいでも、
  /// グループ ID とステップ ID・手動展開が維持され、2 段通知の後段は短絡する。
  func testRunningGroupKeepsIdsAndExpansionAcrossCommitAndLateToolContent() throws {
    let model = makeModel(
      entries: [human("依頼")],
      pending: [.tool(tool("t1", kind: "edit", status: .inProgress))])
    XCTAssertEqual(model.displayedItems.map(\.id), ["c-0-0", "wg-1"])
    model.toggleLogExpanded("wg-1")

    advance(
      model, entries: [human("依頼"), .tool(tool("t1", kind: "edit"))],
      pending: [.tool(tool("t2", kind: "execute", status: .inProgress))])
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-t1", "wg-1-tool-t2"], isRunning: true)

    advance(
      model,
      entries: [
        human("依頼"), .tool(tool("t1", kind: "edit")), .autoApproved(title: "Bash swift build"),
      ],
      pending: [.tool(tool("t2", kind: "execute", status: .inProgress))])
    try assertGroup(
      model, id: "wg-1", stepIds: ["wg-1-tool-t1", "wg-1-c-2", "wg-1-tool-t2"], isRunning: true)

    advance(
      model,
      entries: [
        human("依頼"), .tool(tool("t1", kind: "edit")), .autoApproved(title: "Bash swift build"),
        .tool(tool("t2", kind: "execute", output: "ok")),
        .toolContent(
          id: "t1", title: "t1.swift",
          content: [.diff(path: "Sources/t1.swift", oldText: "a\n", newText: "b\n")]),
      ],
      pending: [])
    let settled = try assertGroup(
      model, id: "wg-1", stepIds: ["wg-1-tool-t1", "wg-1-c-2", "wg-1-tool-t2"], isRunning: false)
    XCTAssertEqual(
      settled.totalDiffStats, HarnessDiffStats(added: 1, removed: 1), "遅延差分が同じステップへ統合される")
    XCTAssertTrue(model.isLogExpanded("wg-1"), "確定をまたいでも手動展開が閉じない")
  }

  /// 並列ツールが逆順に確定しても、進行中回答 ID `p-message-0` と残存ステップ ID が変わらない。
  func testParallelToolsCommittingOutOfOrderKeepStreamingMessageAndStepIds() throws {
    let model = makeModel(
      entries: [human("依頼")],
      pending: [
        .tool(tool("ta", kind: "read", status: .inProgress)),
        .tool(tool("tb", kind: "read", status: .inProgress)), .message(text: "調べています"),
      ])
    XCTAssertEqual(model.displayedItems.map(\.id), ["c-0-0", "wg-1", "p-message-0"])
    XCTAssertEqual(model.streamingMessageItemId, "p-message-0")

    advance(
      model, entries: [human("依頼"), .tool(tool("tb", kind: "read", output: "b"))],
      pending: [.tool(tool("ta", kind: "read", status: .inProgress)), .message(text: "調べています")])
    XCTAssertEqual(model.displayedItems.map(\.id), ["c-0-0", "wg-1", "p-message-0"])
    let group = try unwrapWorkGroup(model.displayedItems[1])
    XCTAssertEqual(Set(group.steps.map(\.id)), ["wg-1-tool-ta", "wg-1-tool-tb"])
    XCTAssertEqual(group.steps.count, 2, "2 段通知の途中で同じステップを二重に数えない")
  }

  /// 進行中だけの更新は確定投影を作り直さず、同一の進行中配列での再通知は表示列の再合成を短絡する。
  func testPendingOnlyUpdatesNeverRemapCommittedProjection() throws {
    let model = makeModel(
      entries: [human("依頼"), .tool(tool("t1", kind: "edit", diff: ("a\n", "b\n")))],
      pending: [.tool(tool("t2", kind: "execute", status: .inProgress))])
    let committedBefore = model.committedProjection.items
    let committedStepLog = try unwrapWorkGroup(committedBefore.last).steps[0].log

    for chunk in 1...20 {
      setSource(
        model, entries: [human("差し替え（進行中更新では未参照）")],
        pending: [
          .tool(tool("t2", kind: "execute", status: .inProgress, output: "line \(chunk)"))
        ])
      model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    }
    XCTAssertEqual(model.committedProjection.items, committedBefore, "進行中更新で確定投影を作り直さない")
    let merged = try unwrapWorkGroup(model.displayedItems.last)
    XCTAssertEqual(merged.steps[0].log, committedStepLog, "確定側ステップの写像結果をそのまま流用する")
    XCTAssertEqual(merged.steps.map(\.id), ["wg-1-tool-t1", "wg-1-tool-t2"])
    XCTAssertFalse(model.rebuildPendingForDisplayedSession(), "同一の進行中配列では再投影しない")
  }

  /// `⌃O` は作業グループとステップを全段まとめて開閉し、個別の開閉上書きをリセットする。
  func testExpandAllTogglesGroupsAndStepsAndResetsOverrides() throws {
    let model = makeModel(
      entries: [
        human("依頼"), .tool(tool("t1", kind: "read", output: "x")),
        .tool(tool("t2", kind: "edit", diff: ("a\n", "b\n"))),
      ],
      pending: [])
    model.toggleLogExpanded("wg-1")
    model.toggleLogExpanded("wg-1-tool-t2")
    XCTAssertTrue(model.isLogExpanded("wg-1-tool-t2"))
    XCTAssertFalse(model.isLogExpanded("wg-1-tool-t1"))

    model.performKeyAction(.toggleExpandAllLogs)
    for id in ["wg-1", "wg-1-tool-t1", "wg-1-tool-t2"] {
      XCTAssertTrue(model.isLogExpanded(id), "\(id) が一括展開される")
    }
    model.toggleLogExpanded("wg-1-tool-t1")
    XCTAssertFalse(model.isLogExpanded("wg-1-tool-t1"), "一括展開中も個別に閉じられる")

    model.performKeyAction(.toggleExpandAllLogs)
    for id in ["wg-1", "wg-1-tool-t1", "wg-1-tool-t2"] {
      XCTAssertFalse(model.isLogExpanded(id), "\(id) が一括で閉じ、個別上書きも残らない")
    }
  }

  /// 進行中の末尾アイテムが可視でも、ターンジャンプは確定最終ターンの先頭を基準に移動する。
  func testTurnJumpFromRunningTailTargetsCurrentTurnStart() throws {
    let model = makeModel(
      entries: [
        human("1 ターン目"), .message(text: "回答"), human("2 ターン目"),
        .tool(tool("t1", kind: "read", output: "x")),
      ],
      pending: [.tool(tool("t2", kind: "read", status: .inProgress)), .message(text: "途中")])
    XCTAssertEqual(model.displayedTurnAnchorIDs, ["c-0-0", "c-2-0"])
    XCTAssertEqual(
      model.displayedItems.map(\.id), ["c-0-0", "c-1", "c-2-0", "wg-3", "p-message-0"])
    XCTAssertEqual(model.displayedItems.suffix(2).map(\.turnIndex), [1, 1])

    model.updateItemVisibility(itemId: "p-message-0", isVisible: true, in: "s1")
    model.jumpTurn(.previous)
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, "c-2-0", "進行中末尾から現在ターンの先頭へ戻る")
    model.jumpTurn(.previous)
    XCTAssertEqual(model.sessionStates["s1"]?.scrollRequest?.targetId, "c-0-0")
  }

  private func makeModel(
    entries: [HarnessEntry], pending: [HarnessPendingEntry]
  ) -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [session()],
      entriesBySession: ["s1": entries], pendingBySession: ["s1": pending])
  }

  /// 実エンジンと同じ順序（確定追記 → 進行中変更）で 2 段通知する。
  private func advance(
    _ model: HarnessStreamModel, entries: [HarnessEntry], pending: [HarnessPendingEntry]
  ) {
    setSource(model, entries: entries, pending: pending)
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    let itemsAfterAppend = model.displayedItems
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    XCTAssertEqual(
      model.displayedItems, itemsAfterAppend, "確定追記の時点で進行中も同期済みで、後段の通知では変わらない")
  }

  private func setSource(
    _ model: HarnessStreamModel, entries: [HarnessEntry], pending: [HarnessPendingEntry]
  ) {
    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [session()],
      entriesBySession: ["s1": entries], pendingBySession: ["s1": pending],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
  }

  private func session() -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
      model: "claude-opus-4-6", state: .working, isConnected: true)
  }

  @discardableResult
  private func assertGroup(
    _ model: HarnessStreamModel, id: String, stepIds: [String], isRunning: Bool,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> HarnessWorkGroup {
    XCTAssertEqual(
      model.displayedItems.workGroups.map(\.id), [id], "作業グループは 1 本のまま", file: file, line: line)
    let group = try unwrapWorkGroup(model.displayedItems.last, file: file, line: line)
    XCTAssertEqual(group.id, id, file: file, line: line)
    XCTAssertEqual(group.steps.map(\.id), stepIds, file: file, line: line)
    XCTAssertEqual(group.isRunning, isRunning, file: file, line: line)
    return group
  }
}
