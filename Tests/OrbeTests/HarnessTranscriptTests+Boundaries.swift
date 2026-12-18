import Foundation
import XCTest

@testable import Orbe

/// 自前ツール・許可要求判定、後発除外時の `toolEpoch` 厳密巻き戻し・ペイロード解放を守る。
extension HarnessTranscriptTests {
  /// 3 CLI の `isToolOfServer` は実公開ツール名の完全一致を要求し、`isPermissionOfServer` は
  /// `codex` の未相関 MCP 許可要求（`_meta.is_mcp_tool_approval` + `serverName`）を自動許可の判定でだけ追加許可する
  /// （通常のツール履歴から除外する判定では、どのツールか分からない要求を自前ツールとみなさない）。
  func testToolAndPermissionOwnershipEnforcesExposedToolsAndCodexUnmatchedApproval() throws {
    let exposed: Set<String> = ["AskParent", "AskUserQuestion"]
    let server = HarnessMCPServer.serverName

    XCTAssertTrue(
      HarnessAgentKind.claude.isToolOfServer(
        makeCall(
          id: "1",
          meta: ["claudeCode": .object(["toolName": .string("mcp__orbeharness__AskParent")])]),
        server: server, toolNames: exposed))
    XCTAssertFalse(
      HarnessAgentKind.claude.isToolOfServer(
        makeCall(
          id: "2", meta: ["claudeCode": .object(["toolName": .string("mcp__orbeharness__Skill")])]),
        server: server, toolNames: exposed))
    XCTAssertTrue(
      HarnessAgentKind.agy.isToolOfServer(
        makeCall(id: "3", name: "mcp_orbeharness_AskParent"),
        server: server, toolNames: exposed))
    XCTAssertFalse(
      HarnessAgentKind.agy.isToolOfServer(
        makeCall(id: "4", name: "mcp_orbeharness_db_query"),
        server: server, toolNames: exposed))
    XCTAssertFalse(
      HarnessAgentKind.agy.isToolOfServer(
        makeCall(id: "5", name: "mcp_orbeharness_Skill"),
        server: server, toolNames: exposed))
    XCTAssertTrue(
      HarnessAgentKind.codex.isToolOfServer(
        makeCall(
          id: "6",
          rawInput: .object(["server": .string(server), "tool": .string("AskParent")]),
          meta: ["is_mcp_tool_call": .bool(true)]),
        server: server, toolNames: exposed))
    XCTAssertFalse(
      HarnessAgentKind.codex.isToolOfServer(
        makeCall(
          id: "7",
          rawInput: .object(["server": .string(server), "tool": .string("AskParent")]),
          meta: ["is_mcp_tool_call": .bool(false)]),
        server: server, toolNames: exposed))
    XCTAssertFalse(
      HarnessAgentKind.codex.isToolOfServer(
        makeCall(
          id: "8",
          rawInput: .object(["server": .string(server), "tool": .string("Skill")]),
          meta: ["is_mcp_tool_call": .bool(true)]),
        server: server, toolNames: exposed))
    XCTAssertFalse(
      HarnessAgentKind.codex.isToolOfServer(
        makeCall(id: "9", rawInput: .object(["server": .string(server)])),
        server: server, toolNames: exposed))

    // _meta.is_mcp_tool_approval のデコードと codex 未相関許可要求の境界。
    try assertCodexUnmatchedPermissionBoundaries(server: server, exposed: exposed)
  }

  private func assertCodexUnmatchedPermissionBoundaries(
    server: String, exposed: Set<String>
  ) throws {
    let rawParams: HarnessJSONValue = .object([
      "sessionId": .string("s1"),
      "_meta": .object(["is_mcp_tool_approval": .bool(true)]),
      "toolCall": .object([
        "toolCallId": .string("p1"),
        "rawInput": .object(["serverName": .string(server)]),
      ]),
      "options": .array([]),
    ])
    let decoded = try XCTUnwrap(HarnessACPDecode.permissionRequest(rawParams))
    XCTAssertEqual(decoded.meta?["is_mcp_tool_approval"], .bool(true))
    XCTAssertTrue(
      HarnessAgentKind.codex.isPermissionOfServer(
        decoded, merged: decoded.toolCall, server: server, toolNames: exposed,
        allowUnspecifiedTool: true))
    XCTAssertFalse(
      HarnessAgentKind.codex.isPermissionOfServer(
        decoded, merged: decoded.toolCall, server: server, toolNames: exposed,
        allowUnspecifiedTool: false))
    XCTAssertFalse(
      HarnessAgentKind.claude.isPermissionOfServer(
        decoded, merged: decoded.toolCall, server: server, toolNames: exposed,
        allowUnspecifiedTool: true))
    for badRaw: HarnessJSONValue in [
      .object(["serverName": .string(server), "tool": .string("Skill")]),
      .object(["serverName": .string(server), "tool": .null]),
      .object(["serverName": .string("other")]),
    ] {
      let merged = makeCall(id: "p1", rawInput: badRaw)
      XCTAssertFalse(
        HarnessAgentKind.codex.isPermissionOfServer(
          decoded, merged: merged, server: server, toolNames: exposed, allowUnspecifiedTool: true))
    }
    for badMeta: [String: HarnessJSONValue]? in [
      nil,
      ["is_mcp_tool_approval": .bool(false)],
      ["is_mcp_tool_approval": .string("true")],
      ["is_mcp_tool_approval": .int(1)],
    ] {
      let req = HarnessACPPermissionRequest(
        sessionId: "s1", toolCall: decoded.toolCall, options: [], meta: badMeta)
      XCTAssertFalse(
        HarnessAgentKind.codex.isPermissionOfServer(
          req, merged: decoded.toolCall, server: server, toolNames: exposed,
          allowUnspecifiedTool: true))
    }
    let withExposed = makeCall(
      id: "p1", rawInput: .object(["serverName": .string(server), "tool": .string("AskParent")]))
    XCTAssertTrue(
      HarnessAgentKind.codex.isPermissionOfServer(
        decoded, merged: withExposed, server: server, toolNames: exposed, allowUnspecifiedTool: true
      ))
  }

  /// 後発自前ツール判明時の `toolEpoch` 厳密巻き戻し、`markHarnessCall` のタイトル保持、
  /// 空 `content: []` 非上書き、`resolvedToolTitle` フォールバック無害化、完了時解放と再接続初期化を守る。
  func testLateSelfToolRewindsToolEpochPreservesTitleAndReleasesMergedCalls() {
    let tools: Set<String> = ["Skill", "Agent", "AskParent", "AskUserQuestion"]
    let t = HarnessTranscript()
    t.startTurn()
    t.apply(.agentMessageChunk("前半"), kind: .agy, excludedTools: tools)
    t.apply(.toolCall(makeCall(id: "s1", status: .inProgress)), kind: .agy, excludedTools: tools)
    t.apply(.agentMessageChunk("後半"), kind: .agy, excludedTools: tools)
    t.apply(
      .toolCallUpdate(makeCall(id: "s1", name: "mcp_orbeharness_Skill")),
      kind: .agy, excludedTools: tools)
    XCTAssertEqual(t.finalMessage(), "前半後半", "単独の後発自前ツール除外で前後発言が連結される")

    // 間に非自前ツールがある場合はそれ以前の発言を復活させない。
    t.apply(
      .toolCall(makeCall(id: "ext", title: "bash", status: .inProgress)), kind: .agy,
      excludedTools: tools)
    t.apply(.agentMessageChunk("B"), kind: .agy, excludedTools: tools)
    t.apply(.toolCall(makeCall(id: "s2", status: .inProgress)), kind: .agy, excludedTools: tools)
    t.apply(.agentMessageChunk("C"), kind: .agy, excludedTools: tools)
    t.apply(
      .toolCallUpdate(makeCall(id: "s2", name: "mcp_orbeharness_Agent")),
      kind: .agy, excludedTools: tools)
    XCTAssertEqual(t.finalMessage(), "BC")

    // 前ターンから残る実行中ツールが次ターンで自前判明しても turnEpochBase 未満へ巻き戻さない。
    t.apply(.toolCall(makeCall(id: "carry", status: .inProgress)), kind: .agy, excludedTools: tools)
    t.endTurn(closeRunningTools: false)
    t.startTurn()
    t.apply(.agentMessageChunk("X"), kind: .agy, excludedTools: tools)
    t.apply(
      .toolCallUpdate(makeCall(id: "carry", name: "mcp_orbeharness_Skill")),
      kind: .agy, excludedTools: tools)
    XCTAssertEqual(t.finalMessage(), "X")

    assertNonTailToolEpochRewind(tools: tools)
    assertMarkHarnessTitleEmptyContentAndReset(transcript: t, tools: tools)
  }

  private func assertNonTailToolEpochRewind(tools: Set<String>) {
    // 非末尾ツール除外で後続の確定済み発言世代（committedSpeechEpochs）が再採番される。
    let withExternal = HarnessTranscript()
    withExternal.startTurn()
    withExternal.apply(.agentMessageChunk("A"), kind: .agy, excludedTools: tools)
    withExternal.apply(
      .toolCall(makeCall(id: "s1", status: .inProgress)), kind: .agy, excludedTools: tools)
    withExternal.apply(.agentMessageChunk("B"), kind: .agy, excludedTools: tools)
    withExternal.apply(
      .toolCall(makeCall(id: "ext", title: "bash", status: .inProgress)), kind: .agy,
      excludedTools: tools)
    withExternal.apply(.agentMessageChunk("C"), kind: .agy, excludedTools: tools)
    withExternal.apply(
      .toolCallUpdate(makeCall(id: "ext", status: .completed)), kind: .agy, excludedTools: tools)
    withExternal.apply(
      .toolCallUpdate(makeCall(id: "s1", name: "mcp_orbeharness_Skill")), kind: .agy,
      excludedTools: tools)
    XCTAssertEqual(withExternal.finalMessage(), "C", "先行自前除外後も後続非自前ツールの確定発言を保持する")

    // 並行 2 件の自前ツールが FIFO 順で判明しても後続実行中世代（runningToolEpochs）が再採番される。
    let parallelSelf = HarnessTranscript()
    parallelSelf.startTurn()
    parallelSelf.apply(.agentMessageChunk("A"), kind: .agy, excludedTools: tools)
    parallelSelf.apply(
      .toolCall(makeCall(id: "s1", status: .inProgress)), kind: .agy, excludedTools: tools)
    parallelSelf.apply(.agentMessageChunk("B"), kind: .agy, excludedTools: tools)
    parallelSelf.apply(
      .toolCall(makeCall(id: "s2", status: .inProgress)), kind: .agy, excludedTools: tools)
    parallelSelf.apply(.agentMessageChunk("C"), kind: .agy, excludedTools: tools)
    parallelSelf.apply(
      .toolCallUpdate(makeCall(id: "s1", name: "mcp_orbeharness_Skill")), kind: .agy,
      excludedTools: tools)
    parallelSelf.apply(
      .toolCallUpdate(makeCall(id: "s2", name: "mcp_orbeharness_Agent")), kind: .agy,
      excludedTools: tools)
    XCTAssertEqual(parallelSelf.finalMessage(), "ABC", "並行自前ツールの FIFO 除外で全発言が連結される")
  }

  private func assertMarkHarnessTitleEmptyContentAndReset(
    transcript t: HarnessTranscript, tools: Set<String>
  ) {
    // handlePermission 起点の markHarnessCall でタイトル保持・空 content 非上書き・完了時解放・遅延更新非復活。
    t.apply(
      .toolCall(makeCall(id: "p1", title: "Skill\n1", status: .inProgress)),
      kind: .codex, excludedTools: tools)
    let permMerged = t.mergedToolCall(for: makeCall(id: "p1"))
    let markEffect = t.markHarnessCall("p1", merged: permMerged)
    XCTAssertTrue(markEffect.pendingChanged)
    XCTAssertEqual(t.harnessCallTitles["p1"], "Skill 1")
    XCTAssertEqual(
      HarnessTranscript.resolvedToolTitle(
        merged: makeCall(id: "p1"), fallbackTitle: t.harnessCallTitles["p1"]),
      "Skill 1")
    XCTAssertEqual(
      HarnessTranscript.resolvedToolTitle(merged: makeCall(id: "id\u{202E}\n1")), "id 1")
    XCTAssertEqual(
      HarnessTranscript.resolvedToolTitle(merged: makeCall(id: " \n ")), "tool")

    t.apply(
      .toolCall(
        makeCall(
          id: "d1", title: "edit", status: .inProgress, content: [.text("keep")],
          rawInput: .object(["k": .string("v")]))),
      kind: .claude, excludedTools: tools)
    t.apply(
      .toolCallUpdate(makeCall(id: "d1", status: .inProgress, content: [])),
      kind: .claude, excludedTools: tools)
    XCTAssertEqual(t.mergedToolCall(for: makeCall(id: "d1")).content, [.text("keep")])
    if case .tool(let running)? = t.pending.first(where: {
      if case .tool(let item) = $0 { item.id == "d1" } else { false }
    }) {
      XCTAssertEqual(running.content, [.text("keep")], "進行中ツールも空 content で上書きしない")
    } else {
      XCTFail("進行中ツール d1 が pending に存在しない")
    }
    let completedEffect = t.apply(
      .toolCallUpdate(makeCall(id: "d1", status: .completed)), kind: .claude, excludedTools: tools)
    if case .tool(let finished)? = completedEffect.appended.first {
      XCTAssertEqual(finished.content, [.text("keep")], "完了確定ツールも空 content で上書きしない")
    } else {
      XCTFail("完了ツール d1 が appended に存在しない")
    }
    XCTAssertNil(t.mergedToolCall(for: makeCall(id: "d1")).rawInput, "完了時に補完ペイロード解放")
    t.apply(
      .toolCallUpdate(
        makeCall(id: "d1", content: [.text("late")], rawInput: .object(["k": .string("revived")]))),
      kind: .claude, excludedTools: tools)
    XCTAssertNil(t.mergedToolCall(for: makeCall(id: "d1")).rawInput, "遅延更新で再保持しない")

    t.resetConnectionToolTracking()
    XCTAssertFalse(t.isHarnessCall("p1"))
    XCTAssertNil(t.harnessCallTitles["p1"])
    let lateAfterReset = t.apply(
      .toolCallUpdate(makeCall(id: "d1", content: [.text("after-reset")])),
      kind: .claude, excludedTools: tools)
    XCTAssertEqual(lateAfterReset.appended.count, 1, "finishedToolTitles は再接続後も維持する")
  }
}
