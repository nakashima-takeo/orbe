import Foundation
import XCTest

@testable import Orbe

extension HarnessTranscriptTests {
  func testAddPreservesOrFlushesActiveSpeechByEntryBoundary() {
    for entry in nonFlushingSpeechSamples() {
      assertEntryPreservesActiveSpeech(entry)
    }
    for entry in flushingSpeechSamples() {
      assertEntryFlushesActiveSpeech(entry)
    }
  }

  func testParallelToolCompletionAndInterruptingRecordsKeepSingleSpeech() {
    let excluded: Set<String> = ["Skill", "Agent", "AskParent", "AskUserQuestion"]
    let transcript = HarnessTranscript()
    transcript.startTurn()
    transcript.apply(
      .toolCall(makeCall(id: "t1", title: "build", kind: "execute", status: .inProgress)),
      kind: .claude, excludedTools: excluded)
    transcript.apply(
      .toolCall(makeCall(id: "t1f", title: "lint", kind: "execute", status: .inProgress)),
      kind: .claude, excludedTools: excluded)
    transcript.apply(.agentMessageChunk("前半、"), kind: .claude, excludedTools: excluded)
    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", status: .completed)),
      kind: .claude, excludedTools: excluded)
    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1f", status: .failed)),
      kind: .claude, excludedTools: excluded)
    transcript.apply(
      .toolCallUpdate(makeCall(id: "t1", content: [.text("late diff")])),
      kind: .claude, excludedTools: excluded)
    transcript.add(
      .approvalPolicy(
        .init(
          result: .switched, policy: .never, requestedMode: "bypassPermissions",
          appliedMode: "bypassPermissions", error: nil)))
    transcript.add(.groupHeld(group: "g1", waitingFor: .turnEnd))
    transcript.add(.userAnswered(question: "q1", answers: ["yes"]))
    transcript.apply(.agentMessageChunk("後半。"), kind: .claude, excludedTools: excluded)
    transcript.endTurn(closeRunningTools: false)

    let messages = transcript.committed.compactMap { entry -> String? in
      if case .message(let text) = entry { return text }
      return nil
    }
    XCTAssertEqual(messages, ["前半、後半。"])
    XCTAssertEqual(transcript.committed.last, .message(text: "前半、後半。"))
    XCTAssertEqual(transcript.finalMessage(), "前半、後半。")

    transcript.apply(.agentMessageChunk("前段"), kind: .claude, excludedTools: excluded)
    transcript.apply(
      .toolCall(makeCall(id: "t2", title: "read", kind: "read", status: .inProgress)),
      kind: .claude, excludedTools: excluded)
    transcript.apply(.agentMessageChunk("中段"), kind: .claude, excludedTools: excluded)
    transcript.apply(.agentThoughtChunk("思考"), kind: .claude, excludedTools: excluded)
    transcript.apply(.agentMessageChunk("後段"), kind: .claude, excludedTools: excluded)
    transcript.endTurn(closeRunningTools: false)

    let splitMessages = transcript.committed.compactMap { entry -> String? in
      if case .message(let text) = entry { return text }
      return nil
    }
    XCTAssertEqual(splitMessages, ["前半、後半。", "前段", "中段", "後段"])
    XCTAssertEqual(transcript.finalMessage(), "中段後段")
  }

  func testForcedCloseCommitsRunningToolsBeforeActiveSpeech() {
    let excluded: Set<String> = []
    for useEndTurn in [true, false] {
      let transcript = HarnessTranscript()
      transcript.startTurn()
      transcript.apply(
        .toolCall(makeCall(id: "t1", title: "run", kind: "execute", status: .inProgress)),
        kind: .claude, excludedTools: excluded)
      transcript.apply(.agentMessageChunk("途中回答"), kind: .claude, excludedTools: excluded)

      if useEndTurn {
        transcript.endTurn(closeRunningTools: true)
      } else {
        transcript.closeRunning()
      }

      XCTAssertEqual(transcript.committed.count, 2)
      guard case .tool(let closed) = transcript.committed[0] else {
        XCTFail("強制クローズ時は実行中ツールを進行中発話より先に確定する")
        continue
      }
      XCTAssertEqual(closed.id, "t1")
      XCTAssertEqual(closed.status, .unknown)
      XCTAssertEqual(transcript.committed[1], .message(text: "途中回答"))
      XCTAssertEqual(transcript.finalMessage(), "途中回答")
    }
  }

  func testPreparePermissionFlushesOnlyForUntrackedOrNewlyExcludedTools() {
    let excluded: Set<String> = ["Skill", "Agent", "AskParent", "AskUserQuestion"]

    let untracked = HarnessTranscript()
    untracked.startTurn()
    untracked.apply(.agentMessageChunk("前段"), kind: .codex, excludedTools: excluded)
    let untrackedEffect = untracked.preparePermission(
      forToolCallId: "mcp-1", merged: makeCall(id: "mcp-1", title: "tool"),
      isExcludedSelfTool: false)
    XCTAssertEqual(untrackedEffect.appended, [.message(text: "前段")])

    let trackedRunning = HarnessTranscript()
    trackedRunning.startTurn()
    trackedRunning.apply(
      .toolCall(makeCall(id: "t1", title: "bash", status: .inProgress)),
      kind: .claude, excludedTools: excluded)
    trackedRunning.apply(.agentMessageChunk("回答中"), kind: .claude, excludedTools: excluded)
    let runningEffect = trackedRunning.preparePermission(
      forToolCallId: "t1", merged: makeCall(id: "t1", title: "bash"),
      isExcludedSelfTool: false)
    XCTAssertTrue(runningEffect.appended.isEmpty, "追跡中の実行中ツール許可では発話を閉じない")
    trackedRunning.add(.autoApproved(title: "bash"))
    trackedRunning.apply(
      .toolCallUpdate(makeCall(id: "t1", status: .completed)),
      kind: .claude, excludedTools: excluded)
    let finishedEffect = trackedRunning.preparePermission(
      forToolCallId: "t1", merged: makeCall(id: "t1", title: "bash"),
      isExcludedSelfTool: false)
    XCTAssertTrue(finishedEffect.appended.isEmpty, "完了済みツール ID の許可では発話を閉じない")
    trackedRunning.apply(.agentMessageChunk("続き"), kind: .claude, excludedTools: excluded)
    trackedRunning.endTurn(closeRunningTools: false)
    XCTAssertEqual(
      trackedRunning.committed.map(\.entryType), ["auto-approved", "tool", "message"])
    XCTAssertEqual(trackedRunning.committed.last, .message(text: "回答中続き"))

    assertExcludedSelfToolPreparePermission(excluded: excluded)
  }

  private func assertExcludedSelfToolPreparePermission(excluded: Set<String>) {
    let preExcluded = HarnessTranscript()
    preExcluded.startTurn()
    preExcluded.apply(.agentMessageChunk("案内"), kind: .claude, excludedTools: excluded)
    preExcluded.apply(
      .toolCall(
        makeCall(
          id: "s1", status: .inProgress,
          meta: ["claudeCode": .object(["toolName": .string("mcp__orbeharness__Skill")])])),
      kind: .claude, excludedTools: excluded)
    XCTAssertEqual(preExcluded.pending, [.message(text: "案内")])
    let preEffect = preExcluded.preparePermission(
      forToolCallId: "s1", merged: makeCall(id: "s1", title: "Skill"),
      isExcludedSelfTool: true)
    XCTAssertEqual(preEffect.appended, [.message(text: "案内")])

    let lateExcluded = HarnessTranscript()
    lateExcluded.startTurn()
    lateExcluded.apply(.agentMessageChunk("前段"), kind: .agy, excludedTools: excluded)
    lateExcluded.apply(
      .toolCall(makeCall(id: "s2", status: .inProgress)), kind: .agy, excludedTools: excluded)
    lateExcluded.apply(.agentMessageChunk("補足"), kind: .agy, excludedTools: excluded)
    let lateEffect = lateExcluded.preparePermission(
      forToolCallId: "s2", merged: makeCall(id: "s2", name: "mcp_orbeharness_Skill"),
      isExcludedSelfTool: true)
    XCTAssertEqual(lateEffect.appended, [.message(text: "補足")])
    XCTAssertTrue(lateEffect.pendingChanged)
    XCTAssertTrue(lateExcluded.isHarnessCall("s2"))
    XCTAssertEqual(lateExcluded.finalMessage(), "前段補足")
  }

  private func assertEntryPreservesActiveSpeech(_ entry: HarnessEntry) {
    let msgTranscript = HarnessTranscript()
    msgTranscript.startTurn()
    msgTranscript.apply(.agentMessageChunk("前半"), kind: .claude, excludedTools: [])
    msgTranscript.add(entry)
    XCTAssertEqual(msgTranscript.pending, [.message(text: "前半")], "\(entry.entryType)")
    msgTranscript.apply(.agentMessageChunk("後半"), kind: .claude, excludedTools: [])
    msgTranscript.endTurn(closeRunningTools: false)
    XCTAssertEqual(msgTranscript.committed, [entry, .message(text: "前半後半")], "\(entry.entryType)")
    XCTAssertEqual(msgTranscript.finalMessage(), "前半後半", "\(entry.entryType)")

    let thoughtTranscript = HarnessTranscript()
    thoughtTranscript.startTurn()
    thoughtTranscript.apply(.agentThoughtChunk("思考1"), kind: .claude, excludedTools: [])
    thoughtTranscript.add(entry)
    XCTAssertEqual(thoughtTranscript.pending, [.thought(text: "思考1")], "\(entry.entryType)")
    thoughtTranscript.apply(.agentThoughtChunk("思考2"), kind: .claude, excludedTools: [])
    thoughtTranscript.endTurn(closeRunningTools: false)
    XCTAssertEqual(
      thoughtTranscript.committed, [entry, .thought(text: "思考1思考2")], "\(entry.entryType)")
  }

  private func assertEntryFlushesActiveSpeech(_ entry: HarnessEntry) {
    let transcript = HarnessTranscript()
    transcript.startTurn()
    transcript.apply(.agentMessageChunk("先行"), kind: .claude, excludedTools: [])
    transcript.add(entry)
    XCTAssertEqual(transcript.committed, [.message(text: "先行"), entry], "\(entry.entryType)")
    XCTAssertTrue(transcript.pending.isEmpty, "\(entry.entryType)")
  }

  private func nonFlushingSpeechSamples() -> [HarnessEntry] {
    [
      .toolContent(id: "t0", title: "edit", content: [.text("diff")]),
      .autoApproved(title: "Bash"),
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
      .groupHeld(group: "g1", waitingFor: .turnEnd),
      .groupDelivered(group: "g1", children: ["s2"]),
      .model(.init(result: .listed, requested: nil, current: nil, options: [], error: nil)),
      .model(
        .init(result: .rejected, requested: "x", current: "m", options: [], error: "rejected")),
    ]
  }

  private func flushingSpeechSamples() -> [HarnessEntry] {
    let handoff = HarnessParentHandoffEntry(
      fromKind: .claude, fromModel: "m1", toKind: .codex, toModel: "m2", recentTurnCount: 1,
      changedFiles: [], totalChangedFileCount: 0, resumableChildren: [],
      totalResumableChildCount: 0)
    let connected = HarnessConnectedEntry(
      resumed: false, acpAgent: "fake", version: "1", agent: nil, agentSource: nil,
      systemPromptDelivery: .standard, tools: [], model: "m1")
    let tool = HarnessToolEntry(
      id: "t9", title: "run", kind: "execute", status: .completed, content: [], output: "")
    let delivery = HarnessDelivery(kind: .human, summary: "s", shown: "s", text: "s")
    return [
      .skillAccepted(skill: "ship", args: nil),
      .agentStarted(
        .init(
          child: "s2", childKind: .claude, agent: "worker", agentSource: .user, skill: nil,
          group: nil, model: nil, assigned: false)),
      .agentResumed(child: "s2", childKind: .claude, group: nil),
      .askParentAccepted(question: "q"),
      .askUserAccepted(question: "q", questions: []),
      .toolRejected(tool: "Skill", error: "err", reason: .skillUnavailable),
      .model(.init(result: .switched, requested: "m2", current: "m2", options: [], error: nil)),
      .model(.init(result: .fallback, requested: "m2", current: "m1", options: [], error: "fb")),
      .parentHandoff(handoff),
      .fallbackExhausted(
        .init(mode: .waitingRecovery, detail: .init(earliestRecoveryAtMs: nil, candidates: []))),
      .fallbackExhausted(
        .init(mode: .stopped, detail: .init(earliestRecoveryAtMs: nil, candidates: []))),
      .message(text: "direct"),
      .thought(text: "direct"),
      .tool(tool),
      .connected(connected),
      .released(exited: false),
      .delivered(items: [.init(kind: .human, summary: "u", shown: "u")]),
      .undelivered(items: [delivery]),
      .deadlock(waitingChildren: ["s2"]),
      .outcome(.completed(waits: [], reportedTo: nil, held: false)),
      .cancelled(cause: .interrupt, waits: []),
    ]
  }
}
