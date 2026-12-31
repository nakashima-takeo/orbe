import Observation
import XCTest

@testable import Orbe

extension HarnessStreamWorkGroupTests {
  func testCommittedGroupKeepsIdsAndExpansionAcrossCommitsAndLateToolContent() throws {
    let model = makeModel(
      entries: [human("依頼")],
      pending: [.tool(tool("t1", kind: "edit", status: .inProgress))])
    XCTAssertEqual(model.displayedItems.map(\.id), ["c-0-0"], "進行中ツールだけでは作業グループを出さない")

    advance(
      model, entries: [human("依頼"), .tool(tool("t1", kind: "edit"))],
      pending: [.tool(tool("t2", kind: "execute", status: .inProgress))])
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-t1"])
    model.toggleLogExpanded("wg-1")

    advance(
      model,
      entries: [
        human("依頼"), .tool(tool("t1", kind: "edit")), .autoApproved(title: "Bash swift build"),
      ],
      pending: [.tool(tool("t2", kind: "execute", status: .inProgress))])
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-t1", "wg-1-c-2"])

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
      model, id: "wg-1", stepIds: ["wg-1-tool-t1", "wg-1-c-2", "wg-1-tool-t2"])
    XCTAssertEqual(
      settled.totalDiffStats, HarnessDiffStats(added: 1, removed: 1), "遅延差分が同じステップへ統合される")
    XCTAssertTrue(model.isLogExpanded("wg-1"), "確定をまたいでも手動展開が閉じない")
  }

  func testParallelToolsCommittingInReverseOrderNeverDoubleCountSteps() throws {
    let transcript = HarnessTranscript(restored: [human("依頼")])
    let model = makeModel(entries: transcript.committed, pending: transcript.pending)
    for id in ["ta", "tb"] {
      drive(
        model, transcript, transcript.apply(.toolCall(call(id)), kind: .claude, excludedTools: []))
    }
    XCTAssertTrue(model.displayedItems.workGroups.isEmpty, "実行中ツールは作業グループへ出さない")

    drive(
      model, transcript,
      transcript.apply(
        .toolCallUpdate(call("tb", status: .completed)), kind: .claude, excludedTools: []))
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-tb"])
    model.toggleLogExpanded("wg-1")

    drive(
      model, transcript,
      transcript.apply(
        .toolCallUpdate(call("ta", status: .completed)), kind: .claude, excludedTools: []))
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-tb", "wg-1-tool-ta"])
    XCTAssertTrue(model.isLogExpanded("wg-1"), "後続ツールの確定をまたいでも手動展開が閉じない")
  }

  func testParallelToolCompletionAndPolicySwitchPreserveExpansionAndSingleSpeech() throws {
    let transcript = HarnessTranscript(restored: [human("依頼")])
    let model = makeModel(entries: transcript.committed, pending: transcript.pending)
    drive(
      model, transcript,
      transcript.apply(.toolCall(call("t1", status: .completed)), kind: .claude, excludedTools: []))
    try assertGroup(model, id: "wg-1", stepIds: ["wg-1-tool-t1"])
    model.toggleLogExpanded("wg-1")

    drive(
      model, transcript,
      transcript.apply(.toolCall(call("t2", status: .inProgress)), kind: .claude, excludedTools: [])
    )
    drive(
      model, transcript,
      transcript.apply(.agentMessageChunk("前半、"), kind: .claude, excludedTools: []))
    XCTAssertEqual(model.displayedItems.map(\.id), ["c-0-0", "wg-1", "p-message-0"])

    drive(
      model, transcript,
      transcript.apply(
        .toolCallUpdate(call("t2", status: .completed)), kind: .claude, excludedTools: []))
    XCTAssertEqual(model.displayedItems.map(\.id), ["c-0-0", "wg-1", "p-message-0"])
    XCTAssertEqual(
      try unwrapWorkGroup(model.displayedItems[1]).steps.map(\.id),
      ["wg-1-tool-t1", "wg-1-tool-t2"])
    XCTAssertTrue(model.isLogExpanded("wg-1"), "回答生成中の並行ツール完了でも手動展開が閉じない")

    drive(
      model, transcript,
      transcript.add(
        .approvalPolicy(
          .init(
            result: .switched, policy: .never, requestedMode: "bypassPermissions",
            appliedMode: "bypassPermissions", error: nil))))
    drive(
      model, transcript,
      transcript.apply(.agentMessageChunk("後半。"), kind: .claude, excludedTools: []))
    drive(model, transcript, transcript.endTurn(closeRunningTools: false))

    XCTAssertEqual(model.displayedItems.map(\.id), ["c-0-0", "wg-1", "c-3", "c-4"])
    XCTAssertTrue(model.isLogExpanded("wg-1"))
    guard case .assistantMessage(_, let copySource) = model.displayedItems.last?.kind else {
      return XCTFail("末尾が 1 本の確定回答ではない")
    }
    XCTAssertEqual(copySource, "前半、後半。")

    try assertSingleToolAndForcedClosePreserveWorkGroupBeforeSpeech()
  }

  private func assertSingleToolAndForcedClosePreserveWorkGroupBeforeSpeech() throws {
    let fresh = HarnessTranscript(restored: [human("依頼")])
    let freshModel = makeModel(entries: fresh.committed, pending: fresh.pending)
    drive(
      freshModel, fresh,
      fresh.apply(.toolCall(call("solo", status: .inProgress)), kind: .claude, excludedTools: []))
    drive(
      freshModel, fresh,
      fresh.apply(.agentMessageChunk("A"), kind: .claude, excludedTools: []))
    drive(
      freshModel, fresh,
      fresh.apply(
        .toolCallUpdate(call("solo", status: .completed)), kind: .claude, excludedTools: []))
    drive(
      freshModel, fresh,
      fresh.apply(.agentMessageChunk("B"), kind: .claude, excludedTools: []))
    drive(freshModel, fresh, fresh.endTurn(closeRunningTools: false))
    XCTAssertEqual(freshModel.displayedItems.map(\.id), ["c-0-0", "wg-1", "c-2"])

    let forced = HarnessTranscript(restored: [human("依頼")])
    let forcedModel = makeModel(entries: forced.committed, pending: forced.pending)
    drive(
      forcedModel, forced,
      forced.apply(.toolCall(call("t1", status: .completed)), kind: .claude, excludedTools: []))
    try assertGroup(forcedModel, id: "wg-1", stepIds: ["wg-1-tool-t1"])
    forcedModel.toggleLogExpanded("wg-1")
    drive(
      forcedModel, forced,
      forced.apply(.toolCall(call("t2", status: .inProgress)), kind: .claude, excludedTools: []))
    drive(
      forcedModel, forced,
      forced.apply(.agentMessageChunk("途中回答"), kind: .claude, excludedTools: []))
    drive(forcedModel, forced, forced.endTurn(closeRunningTools: true))

    XCTAssertEqual(forcedModel.displayedItems.map(\.id), ["c-0-0", "wg-1", "c-3"])
    XCTAssertEqual(
      try unwrapWorkGroup(forcedModel.displayedItems[1]).steps.map(\.id),
      ["wg-1-tool-t1", "wg-1-tool-t2"])
    XCTAssertTrue(forcedModel.isLogExpanded("wg-1"), "強制クローズ時も作業グループの手動展開が閉じない")
    guard case .assistantMessage(_, let forcedCopy) = forcedModel.displayedItems.last?.kind else {
      return XCTFail("強制クローズ後も末尾が確定回答ではない")
    }
    XCTAssertEqual(forcedCopy, "途中回答")
  }

  func testPendingEmptyFlipSyncsTurnSpineWithoutRebuildingDisplayedItems() {
    let idleSession = HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
      model: "claude-opus-4-6", state: .idle)
    let entries: [HarnessEntry] = [
      human("1 ターン目"), .message(text: "回答"), human("2 ターン目"),
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [idleSession],
      entriesBySession: ["s1": entries], pendingBySession: [:])
    model.sessionStates["s1"]?.scrollRequest = nil
    XCTAssertEqual(model.turnSpine.items.last?.status, .normal, "前提: pending 空かつ idle なら通常状態")

    let itemsChanged = LockedBox(false)
    let statesChanged = LockedBox(false)
    withObservationTracking {
      _ = model.displayedItems
    } onChange: {
      itemsChanged.set(true)
    }
    withObservationTracking {
      _ = model.sessionStates
    } onChange: {
      statesChanged.set(true)
    }

    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [idleSession],
      entriesBySession: ["s1": entries],
      pendingBySession: ["s1": [.tool(tool("t-live", kind: "read", status: .inProgress))]],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))

    XCTAssertFalse(itemsChanged.get(), "進行中ツール出現だけでは displayedItems を再構築しない")
    XCTAssertFalse(statesChanged.get(), "進行中ツール出現だけではスクロール要求を出さない")
    XCTAssertEqual(
      model.turnSpine.items.last?.status, .running(.running),
      "生の pending 空→非空の反転で発言ジャンプバーの最終ターンが稼働中へ同期する")

    model.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/orbe", sessions: [idleSession],
      entriesBySession: ["s1": entries], pendingBySession: [:],
      activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    XCTAssertEqual(
      model.turnSpine.items.last?.status, .normal,
      "生の pending 非空→空の反転で発言ジャンプバーの最終ターンが通常へ戻る")
  }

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

  func testPinnedStreamFollowsBottomAnchorOnStreamingMessageUpdate() throws {
    let model = makeModel(
      entries: [human("依頼")], pending: [.tool(tool("t1", kind: "read", status: .inProgress))])
    model.updateNearBottom(true, in: "s1")

    setSource(
      model, entries: [human("依頼")],
      pending: [.tool(tool("t1", kind: "read", status: .inProgress)), .message(text: "途中")])
    model.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))

    let request = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertEqual(request.targetId, HarnessSessionStreamView.bottomAnchorId)
    XCTAssertEqual(request.anchor, .bottom)
    XCTAssertFalse(request.animated)
  }

  private func makeModel(
    entries: [HarnessEntry], pending: [HarnessPendingEntry]
  ) -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [session()],
      entriesBySession: ["s1": entries], pendingBySession: ["s1": pending])
  }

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
      id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
      model: "claude-opus-4-6", state: .working)
  }

  @discardableResult
  private func assertGroup(
    _ model: HarnessStreamModel, id: String, stepIds: [String],
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> HarnessWorkGroup {
    XCTAssertEqual(
      model.displayedItems.workGroups.map(\.id), [id], "作業グループは 1 本のまま", file: file, line: line)
    let group = try unwrapWorkGroup(model.displayedItems.last, file: file, line: line)
    XCTAssertEqual(group.id, id, file: file, line: line)
    XCTAssertEqual(group.steps.map(\.id), stepIds, file: file, line: line)
    return group
  }
}
