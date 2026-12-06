import Foundation
import XCTest

@testable import Orbe

/// 自前ツール・許可要求判定（`#3`/`#73`）、後発除外時の `toolEpoch` 厳密巻き戻し・ペイロード解放（`#80-#83`/`B5`）、
/// 承認プレビュー整形・折半（`#109`）、配信ヘッダ無害化・ノンス境界フレーミング（`#74`）を守る。
extension HarnessTranscriptTests {
  /// 3 CLI の `isToolOfServer` は実公開ツール名の完全一致を要求し、`isPermissionOfServer` は
  /// `codex` の未相関 MCP 承認要求（`_meta.is_mcp_tool_approval` + `serverName`）のみを追加許可する。
  func testToolAndPermissionOwnershipEnforcesExposedToolsAndCodexUnmatchedApproval() throws {
    let exposed: Set<String> = ["AskParent", "AskUserQuestion"]
    let server = HarnessMCPServer.serverName

    XCTAssertTrue(
      HarnessAgentKind.claude.isToolOfServer(
        makeCall(
          id: "1",
          meta: ["claudeCode": .object(["toolName": .string("mcp__orbeharness__AskParent")])]),
        server: server, exposedTools: exposed))
    XCTAssertFalse(
      HarnessAgentKind.claude.isToolOfServer(
        makeCall(
          id: "2", meta: ["claudeCode": .object(["toolName": .string("mcp__orbeharness__Skill")])]),
        server: server, exposedTools: exposed))
    XCTAssertTrue(
      HarnessAgentKind.agy.isToolOfServer(
        makeCall(id: "3", name: "mcp_orbeharness_AskParent"),
        server: server, exposedTools: exposed))
    XCTAssertFalse(
      HarnessAgentKind.agy.isToolOfServer(
        makeCall(id: "4", name: "mcp_orbeharness_db_query"),
        server: server, exposedTools: exposed))
    XCTAssertFalse(
      HarnessAgentKind.agy.isToolOfServer(
        makeCall(id: "5", name: "mcp_orbeharness_Skill"),
        server: server, exposedTools: exposed))
    XCTAssertTrue(
      HarnessAgentKind.codex.isToolOfServer(
        makeCall(
          id: "6",
          rawInput: .object(["server": .string(server), "tool": .string("AskParent")]),
          meta: ["is_mcp_tool_call": .bool(true)]),
        server: server, exposedTools: exposed))
    XCTAssertFalse(
      HarnessAgentKind.codex.isToolOfServer(
        makeCall(
          id: "7",
          rawInput: .object(["server": .string(server), "tool": .string("AskParent")]),
          meta: ["is_mcp_tool_call": .bool(false)]),
        server: server, exposedTools: exposed))
    XCTAssertFalse(
      HarnessAgentKind.codex.isToolOfServer(
        makeCall(id: "8", rawInput: .object(["server": .string(server)])),
        server: server, exposedTools: exposed))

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
        decoded, merged: decoded.toolCall, server: server, exposedTools: exposed))
    XCTAssertFalse(
      HarnessAgentKind.claude.isPermissionOfServer(
        decoded, merged: decoded.toolCall, server: server, exposedTools: exposed))
    for badRaw: HarnessJSONValue in [
      .object(["serverName": .string(server), "tool": .string("Skill")]),
      .object(["serverName": .string(server), "tool": .null]),
      .object(["serverName": .string("other")]),
    ] {
      let merged = makeCall(id: "p1", rawInput: badRaw)
      XCTAssertFalse(
        HarnessAgentKind.codex.isPermissionOfServer(
          decoded, merged: merged, server: server, exposedTools: exposed))
    }
    let withExposed = makeCall(
      id: "p1", rawInput: .object(["serverName": .string(server), "tool": .string("AskParent")]))
    XCTAssertTrue(
      HarnessAgentKind.codex.isPermissionOfServer(
        decoded, merged: withExposed, server: server, exposedTools: exposed))
  }

  /// 後発自前ツール判明時の `toolEpoch` 厳密巻き戻し、`markHarnessCall` のタイトル保持、
  /// 空 `content: []` 非上書き、`resolvedToolTitle` フォールバック無害化、完了時解放と再接続初期化を守る。
  func testLateSelfToolRewindsToolEpochPreservesTitleAndReleasesMergedCalls() {
    let tools: Set<String> = ["Skill", "Agent", "AskParent", "AskUserQuestion"]
    let t = HarnessTranscript()
    t.startTurn()
    t.apply(.agentMessageChunk("前半"), kind: .agy, exposedTools: tools)
    t.apply(.toolCall(makeCall(id: "s1", status: .inProgress)), kind: .agy, exposedTools: tools)
    t.apply(.agentMessageChunk("後半"), kind: .agy, exposedTools: tools)
    t.apply(
      .toolCallUpdate(makeCall(id: "s1", name: "mcp_orbeharness_Skill")),
      kind: .agy, exposedTools: tools)
    XCTAssertEqual(t.finalMessage(), "前半後半", "単独の後発自前ツール除外で前後発言が連結される")

    // 間に非自前ツールがある場合はそれ以前の発言を復活させない。
    t.apply(
      .toolCall(makeCall(id: "ext", title: "bash", status: .inProgress)), kind: .agy,
      exposedTools: tools)
    t.apply(.agentMessageChunk("B"), kind: .agy, exposedTools: tools)
    t.apply(.toolCall(makeCall(id: "s2", status: .inProgress)), kind: .agy, exposedTools: tools)
    t.apply(.agentMessageChunk("C"), kind: .agy, exposedTools: tools)
    t.apply(
      .toolCallUpdate(makeCall(id: "s2", name: "mcp_orbeharness_Agent")),
      kind: .agy, exposedTools: tools)
    XCTAssertEqual(t.finalMessage(), "BC")

    // 前ターンから残る実行中ツールが次ターンで自前判明しても turnEpochBase 未満へ巻き戻さない。
    t.apply(.toolCall(makeCall(id: "carry", status: .inProgress)), kind: .agy, exposedTools: tools)
    t.endTurn(closeRunningTools: false)
    t.startTurn()
    t.apply(.agentMessageChunk("X"), kind: .agy, exposedTools: tools)
    t.apply(
      .toolCallUpdate(makeCall(id: "carry", name: "mcp_orbeharness_Skill")),
      kind: .agy, exposedTools: tools)
    XCTAssertEqual(t.finalMessage(), "X")

    assertMarkHarnessTitleEmptyContentAndReset(transcript: t, tools: tools)
  }

  private func assertMarkHarnessTitleEmptyContentAndReset(
    transcript t: HarnessTranscript, tools: Set<String>
  ) {
    // handlePermission 起点の markHarnessCall でタイトル保持・空 content 非上書き・完了時解放・遅延更新非復活。
    t.apply(
      .toolCall(makeCall(id: "p1", title: "Skill\n1", status: .inProgress)),
      kind: .codex, exposedTools: tools)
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
      kind: .claude, exposedTools: tools)
    t.apply(
      .toolCallUpdate(makeCall(id: "d1", status: .inProgress, content: [])),
      kind: .claude, exposedTools: tools)
    XCTAssertEqual(t.mergedToolCall(for: makeCall(id: "d1")).content, [.text("keep")])
    t.apply(
      .toolCallUpdate(makeCall(id: "d1", status: .completed)), kind: .claude, exposedTools: tools)
    XCTAssertNil(t.mergedToolCall(for: makeCall(id: "d1")).rawInput, "完了時に補完ペイロード解放")
    t.apply(
      .toolCallUpdate(
        makeCall(id: "d1", content: [.text("late")], rawInput: .object(["k": .string("revived")]))),
      kind: .claude, exposedTools: tools)
    XCTAssertNil(t.mergedToolCall(for: makeCall(id: "d1")).rawInput, "遅延更新で再保持しない")

    t.resetConnectionToolTracking()
    XCTAssertFalse(t.isHarnessCall("p1"))
    XCTAssertNil(t.harnessCallTitles["p1"])
    let lateAfterReset = t.apply(
      .toolCallUpdate(makeCall(id: "d1", content: [.text("after-reset")])),
      kind: .claude, exposedTools: tools)
    XCTAssertEqual(lateAfterReset.appended.count, 1, "finishedToolTitles は再接続後も維持する")
  }

  /// 承認プレビューは件数・バイト上限・`diff` の前後折半と余剰融通・残予算不足時の空要素非追加・
  /// `rawInput` のキー昇順整形と制御文字/Bidi エスケープ・上限打ち切りを満たす。
  func testPermissionPreviewSanitizesSplitsDiffAndCapsRawInput() {
    let empty = HarnessTextSanitizer.sanitizePermissionContent(nil)
    XCTAssertTrue(empty.items.isEmpty && !empty.truncated)

    let seventeen = (0..<17).map { HarnessACPToolContent.text("item-\($0)") }
    let cappedCount = HarnessTextSanitizer.sanitizePermissionContent(seventeen)
    XCTAssertEqual(cappedCount.items.count, HarnessTextSanitizer.maxPermissionContentItems)
    XCTAssertTrue(cappedCount.truncated)

    let maxBytes = HarnessTextSanitizer.maxPermissionContentBytes
    // 両側超過 diff は折半され、newText が空になり全削除と誤認されない。
    let bigOld = String(repeating: "o", count: maxBytes)
    let bigNew = String(repeating: "n", count: maxBytes)
    let split = HarnessTextSanitizer.sanitizePermissionContent([
      .diff(path: "a\u{202E}\nb.swift", oldText: bigOld, newText: bigNew)
    ])
    XCTAssertTrue(split.truncated)
    guard case .diff(let path, let oldOut?, let newOut)? = split.items.first else {
      return XCTFail("diff が返っていない")
    }
    XCTAssertEqual(path, "a b.swift")
    XCTAssertEqual(oldOut.utf8.count, maxBytes / 2)
    XCTAssertEqual(newOut.utf8.count, maxBytes - maxBytes / 2)

    // 片側が短い diff は余剰予算を他方へ融通する。
    let flex = HarnessTextSanitizer.sanitizePermissionContent([
      .diff(path: "f.swift", oldText: "short", newText: bigNew)
    ])
    XCTAssertTrue(flex.truncated)
    if case .diff(_, let flexOld?, let flexNew)? = flex.items.first {
      XCTAssertEqual(flexOld, "short")
      XCTAssertEqual(flexNew.utf8.count, maxBytes - 5)
    } else {
      XCTFail("余剰融通 diff が返っていない")
    }

    // 残予算 1 バイトでは前後非空 diff の空要素を足さずに打ち切る。
    let almostFull = String(repeating: "a", count: maxBytes - 1)
    let dropEmpty = HarnessTextSanitizer.sanitizePermissionContent([
      .text(almostFull), .diff(path: "x", oldText: "old", newText: "new"),
    ])
    XCTAssertEqual(dropEmpty.items.count, 1)
    XCTAssertTrue(dropEmpty.truncated)

    // 改行正規化と制御文字/Bidi 除去。
    let clean = HarnessTextSanitizer.sanitizePermissionContent([
      .text("l1\r\nl2\rl3\t\u{202E}\u{0007}ok")
    ])
    XCTAssertEqual(clean.items, [.text("l1\nl2\nl3\tok")])
    XCTAssertFalse(clean.truncated)

    XCTAssertNil(HarnessTextSanitizer.formatPermissionRawInput(nil).text)
    let formatted = HarnessTextSanitizer.formatPermissionRawInput(
      .object([
        "z": .double(.nan),
        "a": .string("hi\u{202E}\u{0007}\u{2028}\n"),
      ]))
    XCTAssertFalse(formatted.truncated)
    XCTAssertEqual(
      formatted.text,
      "{\n  \"a\": \"hi\\u202E\\u0007\\u2028\\n\",\n  \"z\": null\n}")

    let huge = HarnessTextSanitizer.formatPermissionRawInput(
      .object(["k": .string(String(repeating: "あ", count: 10_000))]))
    XCTAssertTrue(huge.truncated)
    XCTAssertLessThanOrEqual(
      huge.text?.utf8.count ?? Int.max, HarnessTextSanitizer.maxPermissionRawInputBytes)
  }

  /// 配信メッセージはヘッダ補間値を単一行無害化し、`childFailed` は理由を独立ブロックへ分離する。
  /// `formatTurnPrompt` は単独 `.human`/`.skill`/`.fromParent` のみ素通しし、他は本文非出現ノンス付きタグで囲む。
  func testMessagesSanitizeHeadersSeparateFailureReasonAndFrameDeliveries() {
    let done = HarnessMessages.childDone(
      childId: "s2", role: "rev\n\u{202E}iew", body: "body", group: "g\n1")
    XCTAssertTrue(done.text.hasPrefix("[Orbe] 子セッション s2（役割: rev iew / グループ: g 1）が完了しました。"))

    let failed = HarnessMessages.childFailed(
      childId: "s2", role: "w\nk", reason: "\u{1B}[31mline1\r\n\t\u{202E}line2\u{1B}[0m",
      lastMessage: "last", group: nil)
    XCTAssertTrue(failed.text.contains("（役割: w k）が失敗しました。\n理由:\nline1\n\tline2\n\n最終発言:\nlast"))
    XCTAssertEqual(failed.shown, "line1\n\tline2\n\nlast")

    let answered = HarnessMessages.userAnswer(
      questionId: "q1",
      questions: [.init(question: "q", header: "h\n\u{202E}1", options: [], multiSelect: false)],
      answers: ["yes"])
    XCTAssertEqual(answered.shown, "- h 1: yes")

    for kind: HarnessDeliveryKind in [.human, .skill, .fromParent] {
      let d = HarnessDelivery(kind: kind, summary: "s", shown: "x", text: "plain-body")
      XCTAssertEqual(HarnessMessages.formatTurnPrompt([d]), "plain-body")
    }

    let colliding = HarnessDelivery(
      kind: .childDone, summary: "s", shown: "x", text: "contains deadbeef inside")
    var candidates = ["deadbeef", "cafebabe"]
    let framed = HarnessMessages.formatTurnPrompt([colliding]) { candidates.removeFirst() }
    XCTAssertEqual(
      framed,
      "<<<ORBE_DELIVERY kind=\"childDone\" boundary=\"cafebabe\">>>\n"
        + "contains deadbeef inside\n"
        + "<<<END_ORBE_DELIVERY boundary=\"cafebabe\">>>")

    let twoHumans = [
      HarnessDelivery(kind: .human, summary: "s1", shown: "1", text: "one"),
      HarnessDelivery(kind: .human, summary: "s2", shown: "2", text: "two"),
    ]
    let multi = HarnessMessages.formatTurnPrompt(twoHumans) { "0123" }
    XCTAssertTrue(multi.contains("kind=\"human\" boundary=\"0123\">>>\none\n<<<END_ORBE_DELIVERY"))
    XCTAssertTrue(multi.contains("kind=\"human\" boundary=\"0123\">>>\ntwo\n<<<END_ORBE_DELIVERY"))

    let nonce = HarnessMessages.defaultBoundary()
    XCTAssertEqual(nonce.count, 32)
    XCTAssertTrue(nonce.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) })
  }
}
