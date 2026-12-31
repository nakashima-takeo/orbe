import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessTranscriptTests: OrbeTestCase {
  private static let excludedTools: Set<String> = [
    "Skill", "Agent", "AskParent", "AskUserQuestion",
  ]

  private static let nonAdvancingEntries: [HarnessEntry] = [
    .autoApproved(title: "Skill"),
    .groupHeld(group: "g", waitingFor: .turnEnd),
    .groupDelivered(group: "g", children: ["s2"]),
    .model(.init(result: .listed, requested: nil, current: nil, options: [], error: nil)),
    .approvalPolicy(
      .init(
        result: .switched, policy: .never, requestedMode: "bypassPermissions",
        appliedMode: "bypassPermissions", error: nil)),
    .approvalPolicy(
      .init(
        result: .fallback, policy: .auto, requestedMode: "auto", appliedMode: "acceptEdits",
        error: "fallback")),
    .approvalPolicy(
      .init(
        result: .rejected, policy: .ask, requestedMode: "default", appliedMode: nil,
        error: "rejected")),
    .userAnswered(question: "q1", answers: ["yes"]),
    .deadlock(waitingChildren: ["s2"]),
  ]

  func testToolEpochAndFinalMessageBoundaries() {
    let transcript = HarnessTranscript()
    transcript.startTurn()
    transcript.apply(.agentMessageChunk("前段発言"), kind: .claude, excludedTools: Self.excludedTools)
    transcript.apply(
      .toolCall(makeCall(id: "t1", title: "build", status: .inProgress)),
      kind: .claude,
      excludedTools: Self.excludedTools
    )
    XCTAssertEqual(transcript.finalMessage(), "", "非自前ツール開始で世代が進む")

    transcript.apply(
      .agentMessageChunk("  前半 "), kind: .claude, excludedTools: Self.excludedTools)
    transcript.apply(.agentThoughtChunk("思考"), kind: .claude, excludedTools: Self.excludedTools)
    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", status: .completed)),
      kind: .claude,
      excludedTools: Self.excludedTools
    )
    for nonAdvancing in Self.nonAdvancingEntries {
      transcript.add(nonAdvancing)
    }
    transcript.apply(.agentMessageChunk("後半"), kind: .claude, excludedTools: Self.excludedTools)

    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", content: [.text("delayed")])),
      kind: .claude,
      excludedTools: Self.excludedTools
    )
    XCTAssertEqual(transcript.pending, [.message(text: "後半")])
    XCTAssertEqual(transcript.finalMessage(), "前半 後半")

    let advancing: [HarnessEntry] = [
      .skillAccepted(skill: "s", args: nil),
      .agentStarted(
        .init(
          child: "s2", childKind: .claude, agent: "w", agentSource: .user,
          skill: nil, group: nil, model: nil, assigned: false
        )),
      .agentResumed(child: "s2", childKind: .claude, group: nil),
      .askParentAccepted(question: "q"),
      .askUserAccepted(question: "q1", questions: []),
      .toolRejected(tool: "Agent", error: "err", reason: nil),
      .delivered(items: [.init(kind: .human, summary: "割り込み", shown: "割り込み")]),
    ]
    for entry in advancing {
      transcript.apply(.agentMessageChunk("旧"), kind: .claude, excludedTools: Self.excludedTools)
      transcript.add(entry)
      XCTAssertEqual(transcript.finalMessage(), "", "\(entry.entryType) は世代を進める")
    }
    transcript.apply(
      .agentMessageChunk("  最終\n"), kind: .claude, excludedTools: Self.excludedTools)
    transcript.endTurn(closeRunningTools: false)
    XCTAssertEqual(transcript.finalMessage(), "最終")
  }

  func testDelayedToolContentAppendsAndApplyToolContentsMergesLastWriteWins() {
    let initial = HarnessToolEntry(
      id: "t1", title: "edit", kind: "edit", status: .completed,
      content: [.diff(path: "a.swift", oldText: nil, newText: "v1")], output: ""
    )
    let transcript = HarnessTranscript(restored: [.tool(initial)])

    let emptyEffect = transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", content: [])),
      kind: .claude,
      excludedTools: Self.excludedTools
    )
    XCTAssertTrue(emptyEffect.appended.isEmpty, "空 content の遅延更新は無視する")

    let d1 = HarnessACPToolContent.diff(path: "a.swift", oldText: "v0", newText: "v1")
    let d2 = HarnessACPToolContent.diff(path: "a.swift", oldText: "v0", newText: "v2")
    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", content: [d1])),
      kind: .claude,
      excludedTools: Self.excludedTools
    )
    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", content: [d2])),
      kind: .claude,
      excludedTools: Self.excludedTools
    )
    transcript.add(.toolContent(id: "orphan", title: "missing", content: [.text("keep")]))

    if case .tool(let original) = transcript.committed[0] {
      XCTAssertEqual(original.content, initial.content)
    } else {
      return XCTFail("先頭が .tool ではない")
    }

    let merged = HarnessTranscript.applyToolContents(transcript.committed)
    XCTAssertEqual(merged.count, 2)
    if case .tool(let updated) = merged[0] {
      XCTAssertEqual(updated.content, [d2])
    } else {
      return XCTFail("統合後先頭が .tool ではない")
    }
    XCTAssertEqual(
      merged[1], .toolContent(id: "orphan", title: "missing", content: [.text("keep")]))
  }

  private struct LateSelfToolCase {
    let kind: HarnessAgentKind
    let first: HarnessACPToolCallInfo
    let second: HarnessACPToolCallInfo
  }

  func testThreeCliToolMergeLateSelfToolRemovalAndCodexExtraOutput() {
    let cases: [LateSelfToolCase] = [
      .init(
        kind: .claude,
        first: makeCall(
          id: "c1", status: .inProgress, meta: ["claudeCode": .object(["other": .bool(true)])]),
        second: makeCall(
          id: "c1", meta: ["claudeCode": .object(["toolName": .string("mcp__orbeharness__Skill")])])
      ),
      .init(
        kind: .codex,
        first: makeCall(id: "c2", status: .pending),
        second: makeCall(
          id: "c2",
          rawInput: .object(["server": .string("orbeharness"), "tool": .string("Skill")])
        )
      ),
      .init(
        kind: .agy,
        first: makeCall(id: "c3", status: .pending),
        second: makeCall(id: "c3", name: "mcp_orbeharness_Agent")
      ),
    ]
    for item in cases {
      let transcript = HarnessTranscript()
      transcript.apply(.toolCall(item.first), kind: item.kind, excludedTools: Self.excludedTools)
      XCTAssertEqual(transcript.pending.count, 1, "\(item.kind): 初回は実行中へ入る")
      let effect = transcript.apply(
        .toolCallUpdate(item.second), kind: item.kind, excludedTools: Self.excludedTools)
      XCTAssertTrue(effect.pendingChanged, "\(item.kind): 除外時に pendingChanged を通知する")
      XCTAssertTrue(transcript.pending.isEmpty, "\(item.kind): 自前ツール判明後に実行中から除去する")
      XCTAssertTrue(transcript.isHarnessCall(item.first.toolCallId))
    }

    let codex = HarnessTranscript()
    codex.apply(
      .toolCall(
        makeCall(
          id: "run1", title: "test", status: .inProgress,
          meta: ["terminal_output_delta": .object(["data": .string("\u{1B}[32mok\u{1B}[0m\r\n")])]
        )),
      kind: .codex,
      excludedTools: Self.excludedTools
    )
    codex.apply(
      .toolCallUpdate(
        makeCall(
          id: "run1",
          meta: ["terminal_output_delta": .object(["data": .string("prog\rdone")])]
        )),
      kind: .codex,
      excludedTools: Self.excludedTools
    )
    codex.closeRunning()
    guard case .tool(let closed)? = codex.committed.last else {
      return XCTFail("closeRunning で .tool が確定していない")
    }
    XCTAssertEqual(closed.status, .unknown)
    XCTAssertEqual(closed.output, "ok\nprogdone")
  }

  func testTextSanitizerStripsControlsBidiAndAnsiWhileKeepingDiffRaw() {
    let dirtyTitle = "a\u{202E}b\n\r\t\u{2028}\u{2029}c\u{0007}\u{E0041}d"
    XCTAssertEqual(HarnessTextSanitizer.sanitizeTitle(dirtyTitle), "ab cd")
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeTitle(
        "\u{1B}[1;31mred\u{1B}[0m \u{1B}]0;title\u{07}\u{1B}]8;;u\u{1B}\\ok\u{E0041}"),
      "red ok",
      "sanitizeTitle は ANSI/OSC パラメータと Unicode Tag 文字を残さず除去する")
    XCTAssertEqual(HarnessTextSanitizer.sanitizeTitle("abcdef", limit: 4), "abcd")
    XCTAssertEqual(HarnessTextSanitizer.sanitizeTitle("   \n\tabcd", limit: 4), "abcd")
    XCTAssertEqual(
      HarnessTextSanitizer.sanitizeTitle(String(repeating: " ", count: 32) + "x", limit: 4), "")
    XCTAssertNil(HarnessTextSanitizer.sanitizeOptionalTitle(" \u{202E}\u{E0041}\u{0000}\n "))

    let dirtyOutput =
      "\u{1B}[1;31merr\u{1B}[0m\u{1B}]0;title\u{07}\u{1B}]8;;u\u{1B}\\x\u{1B}Pdcs\u{1B}\\"
      + "\r\n\t\u{202E}\u{E0041}y\rz"
    XCTAssertEqual(HarnessTextSanitizer.sanitizeOutput(dirtyOutput), "errx\n\tyz")

    let rawCode = "\u{1B}[31mraw\u{202E}\r\n"
    let transcript = HarnessTranscript()
    transcript.apply(
      .agentMessageChunk(rawCode), kind: .claude, excludedTools: Self.excludedTools)
    transcript.apply(
      .toolCall(
        makeCall(
          id: "d1", title: "edit\n\u{202E}file", status: .completed,
          content: [.diff(path: "a.swift", oldText: rawCode, newText: rawCode)]
        )),
      kind: .claude,
      excludedTools: Self.excludedTools
    )
    XCTAssertEqual(transcript.committed[0], .message(text: rawCode))
    if case .tool(let tool) = transcript.committed[1] {
      XCTAssertEqual(tool.title, "edit file")
      XCTAssertEqual(tool.content, [.diff(path: "a.swift", oldText: rawCode, newText: rawCode)])
    } else {
      XCTFail("diff ツールが記録されていない")
    }
  }

  func testInquiryQueueValidatesBeforeRemovalAndHandlesPreCancelledPermission() throws {
    let queue = HarnessInquiryQueue()
    let permOption = HarnessACPPermissionOption(optionId: "allow", name: "Allow", kind: .allowOnce)
    var outcome: HarnessACPPermissionOutcome?
    var p1Notified = false
    let permTask = Task { @MainActor in
      outcome = await queue.enqueuePermission(
        sessionId: "s1",
        inquiry: .init(toolCallId: "t1", title: "run", kind: nil, options: [permOption]),
        onChanged: { p1Notified = true }
      )
    }
    pumpMain(until: { queue.items.count == 1 }, timeout: 2)
    XCTAssertTrue(
      p1Notified,
      "通常許可登録では onChanged が同期発火する（対: 本テスト後半の事前キャンセル登録）")
    let qId = queue.enqueueQuestion(
      sessionId: "s1",
      questions: [.init(question: "q", header: "h", options: [], multiSelect: false)],
      onAnswer: { _ in }
    )

    XCTAssertThrowsError(try queue.answer(id: "missing", with: .permission(optionId: "allow"))) {
      XCTAssertEqual($0 as? HarnessHubError, .inquiryNotFound("missing"))
    }
    XCTAssertThrowsError(try queue.answer(id: "p1", with: .question(answers: ["x"]))) {
      XCTAssertEqual($0 as? HarnessHubError, .inquiryAnswerTypeMismatch(inquiryId: "p1"))
    }
    XCTAssertThrowsError(try queue.answer(id: "p1", with: .permission(optionId: "nope"))) {
      XCTAssertEqual(
        $0 as? HarnessHubError, .invalidPermissionOption(inquiryId: "p1", optionId: "nope"))
    }
    XCTAssertThrowsError(try queue.answer(id: qId, with: .question(answers: []))) {
      XCTAssertEqual(
        $0 as? HarnessHubError,
        .invalidQuestionAnswerCount(inquiryId: qId, expected: 1, actual: 0)
      )
    }
    XCTAssertEqual(queue.items.map(\.id), ["p1", qId], "不正回答でキューから除去しない")

    try queue.answer(id: "p1", with: .permission(optionId: "allow"))
    pumpMain(until: { outcome == .selected(optionId: "allow") }, timeout: 2)
    permTask.cancel()
    queue.closeAll()

    var cancelledOutcome: HarnessACPPermissionOutcome?
    var notified = false
    let gate = AsyncGate()
    let preCancelled = Task { @MainActor in
      _ = await gate.wait(resumeOnCancel: true)
      cancelledOutcome = await queue.enqueuePermission(
        sessionId: "s1",
        inquiry: .init(toolCallId: "t2", title: "run", kind: nil, options: [permOption]),
        onChanged: { notified = true }
      )
    }
    pumpMain(until: { gate.hasEntered }, timeout: 2)
    preCancelled.cancel()
    pumpMain(until: { cancelledOutcome == .cancelled }, timeout: 2)
    XCTAssertTrue(queue.isEmpty)
    XCTAssertFalse(notified, "事前キャンセル時は登録通知を出さない（対: 本テスト前半の p1 登録）")
  }

  func makeCall(
    id: String,
    title: String? = nil,
    name: String? = nil,
    kind: String? = nil,
    status: HarnessACPToolStatus? = nil,
    content: [HarnessACPToolContent]? = nil,
    rawInput: HarnessJSONValue? = nil,
    meta: [String: HarnessJSONValue]? = nil
  ) -> HarnessACPToolCallInfo {
    HarnessACPToolCallInfo(
      toolCallId: id,
      title: title,
      name: name,
      kind: kind,
      status: status,
      content: content,
      rawInput: rawInput,
      meta: meta
    )
  }
}
