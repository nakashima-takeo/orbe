import Foundation
import XCTest

@testable import Orbe

/// `HarnessStreamModel` の単一表示列（`displayedItems`）が、確定追記と進行中更新の 2 段通知をまたいで
/// ステップを二重に数えず、作業グループ ID・ステップ ID・手動展開を保つことを守る。
/// あわせて、進行中末尾を含むターンジャンプの基準と下端ピン追従の対象を守る。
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

  /// 実エンジンの通知順（確定追記 → 進行中変更）で並列ツールが逆順に確定しても、どの通知の時点でも
  /// 同じステップを二重に数えず、グループ ID・ステップ ID・手動展開が保たれる。
  func testParallelToolsCommittingInReverseOrderNeverDoubleCountSteps() throws {
    let transcript = HarnessTranscript(restored: [human("依頼")])
    let model = makeModel(entries: transcript.committed, pending: transcript.pending)
    for id in ["ta", "tb"] {
      drive(
        model, transcript, transcript.apply(.toolCall(call(id)), kind: .claude, excludedTools: []))
    }
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-ta", "wg-1-tool-tb"], isRunning: true)
    model.toggleLogExpanded("wg-1")

    for id in ["tb", "ta"] {
      drive(
        model, transcript,
        transcript.apply(
          .toolCallUpdate(call(id, status: .completed)), kind: .claude, excludedTools: []))
    }
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-tb", "wg-1-tool-ta"], isRunning: false)
    XCTAssertTrue(model.isLogExpanded("wg-1"), "確定をまたいでも手動展開が閉じない")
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

  /// ターンジャンプは最上可視アイテムを表示列の ID で照合し、表示列を作り直した後もそのアイテムの所属ターンを基準にする。
  func testTurnJumpResolvesTopVisibleItemByIdAcrossRebuild() throws {
    let entries: [HarnessEntry] = [
      human("1 ターン目"), .message(text: "回答 1"), human("2 ターン目"), .message(text: "回答 2"),
      human("3 ターン目"), .tool(tool("t1", kind: "read", output: "x")),
    ]
    let model = makeModel(
      entries: entries, pending: [.tool(tool("t2", kind: "read", status: .inProgress))])
    model.updateItemVisibility(itemId: "c-3", isVisible: true, in: "s1")
    model.updateItemVisibility(itemId: "c-4-0", isVisible: true, in: "s1")

    setSource(
      model, entries: entries,
      pending: [.tool(tool("t2", kind: "read", status: .inProgress)), .message(text: "途中")])
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    model.jumpTurn(.previous)

    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.targetId, "c-2-0", "2 ターン目の途中から、その先頭へ戻る")
  }

  /// 実行中ツールの後ろで回答が流れている間にツールが完了しても、作業グループの手動展開は閉じない。
  /// 既知の不具合: 完了時に回答が先に確定してグループが回答の後ろへ移り、ID が変わって展開が閉じる。
  func testExpansionSurvivesToolCompletionWhileSpeechStreamsBehindIt() throws {
    let transcript = HarnessTranscript(restored: [human("依頼")])
    let model = makeModel(entries: transcript.committed, pending: transcript.pending)
    drive(
      model, transcript, transcript.apply(.toolCall(call("t1")), kind: .claude, excludedTools: []))
    drive(
      model, transcript,
      transcript.apply(.agentMessageChunk("確認しています"), kind: .claude, excludedTools: []))
    let runningId = try XCTUnwrap(model.displayedItems.workGroups.first?.id)
    model.toggleLogExpanded(runningId)

    drive(
      model, transcript,
      transcript.apply(
        .toolCallUpdate(call("t1", status: .completed)), kind: .claude, excludedTools: []))
    let settledId = try XCTUnwrap(model.displayedItems.workGroups.first?.id)
    XCTExpectFailure("回答が先に確定してグループ ID が変わる（起票候補）") {
      XCTAssertEqual(settledId, runningId)
      XCTAssertTrue(model.isLogExpanded(settledId), "完了をまたいでも手動展開が閉じない")
    }
  }

  /// 下端ピン中の進行中更新は、確定末尾ではなく表示列の末尾（進行中回答）へ追従する。
  func testPinnedStreamFollowsRunningTailOnPendingUpdate() throws {
    let model = makeModel(
      entries: [human("依頼")], pending: [.tool(tool("t1", kind: "read", status: .inProgress))])

    setSource(
      model, entries: [human("依頼")],
      pending: [.tool(tool("t1", kind: "read", status: .inProgress)), .message(text: "途中")])
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))

    let request = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertEqual(request.targetId, "p-message-0")
    XCTAssertEqual(request.anchor, .bottom)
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

  /// 本物の `HarnessTranscript` の 1 更新を、ハブと同じ 2 段（確定追記 → 進行中変更）で通知し、
  /// どの通知の時点でもツールステップが二重に数えられていないことを確かめる。
  private func drive(
    _ model: HarnessStreamModel, _ transcript: HarnessTranscript,
    _ effect: HarnessTranscript.Effect, file: StaticString = #filePath, line: UInt = #line
  ) {
    setSource(model, entries: transcript.committed, pending: transcript.pending)
    var events: [HarnessHubEvent] = []
    if !effect.appended.isEmpty {
      events.append(.entriesAppended(sessionId: "s1", entries: effect.appended))
    }
    if effect.pendingChanged { events.append(.pendingChanged(sessionId: "s1")) }
    for event in events {
      model.handleBodyChange(.hubEvent(event))
      let stepIds = model.displayedItems.workGroups.flatMap(\.steps).map(\.id)
      XCTAssertEqual(
        stepIds.count, Set(stepIds.map { $0.split(separator: "#")[0] }).count,
        "\(event) の時点で同じツールを二重に数えない: \(stepIds)", file: file, line: line)
    }
  }

  private func call(
    _ id: String, status: HarnessACPToolStatus = .inProgress
  ) -> HarnessACPToolCallInfo {
    HarnessACPToolCallInfo(
      toolCallId: id, title: "\(id).swift", name: nil, kind: "read", status: status,
      content: nil, rawInput: nil, meta: nil)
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
