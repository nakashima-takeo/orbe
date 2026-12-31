import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessEngineTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  func testDelegationGrandchildAutoSleepResumeAndAssignmentInheritance() throws {
    let provider = Self.makeDelegationProvider()
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    let context = Support.launchContext(lastManualModels: [.codex: "fake-large"])
    hub.fallbackLaunchContextProvider = { context }

    hub.submitHuman(try Self.makeDelegationRootPrompt())
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
          && hub.sessionSnapshot(id: "s3")?.isConnected == false
      },
      timeout: Support.timeout,
      "親子・孫の委譲と自動休止が完了する"
    )
    let prevSessionId = try assertDelegationSnapshotsAndTools(hub: hub)

    hub.submitHuman(
      try Support.toolLine("Agent", ["resume": "s2", "prompt": "!session-info\n!say resumed"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 4
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout,
      "s2 の resume と再休止が完了する"
    )
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.agentSessionId, prevSessionId)
    let reverseLink =
      "（対: testResumedConversationAllowsRemovedAgentPastChildButBlocksResumeAndSourceSwap。"
      + "ここで待たずに成り立たなくなれば相手テストの否定時点も成り立たない）"
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .agentResumed(child: "s2", _, _, _) = $0 { true } else { false }
      },
      "有効エージェントの resume で .agentResumed が記録される\(reverseLink)")
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .connected(let info) = $0 { info.resumed } else { false }
      },
      "有効エージェントの再接続で .connected(resumed: true) が記録される\(reverseLink)")
  }

  func testChildHeldReportsConcatenateWhenNextTurnAlreadyQueued() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    let startLine = try Support.toolLine(
      "Agent", ["agent": "worker", "prompt": "!permission gate-s2\n!say first-part"])
    hub.submitHuman(startLine)
    let gate = try Support.waitForPermission(in: hub, title: "gate-s2", sessionId: "s2")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)

    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say second-part"]))
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains {
          if case .agentResumed(child: "s2", _, _, _) = $0 { true } else { false }
        }
      },
      timeout: Support.timeout,
      "s2 への resume 投入"
    )

    try hub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 3)

    let heldExists = hub.entries(forSession: "s2").contains {
      if case .outcome(.completed(waits: [], reportedTo: nil, held: true, meta: _)) = $0 {
        true
      } else {
        false
      }
    }
    XCTAssertTrue(heldExists, "開始待ち受信箱がある完了は held: true で保留される")
    let childDoneShown = Support.deliveredItems(in: hub, sessionId: "s1")
      .flatMap { $0 }
      .filter { $0.kind == .childDone }
      .map(\.shown)
    XCTAssertEqual(childDoneShown.count, 1, "保留報告は最終報告時に 1 回だけ配信される")
    XCTAssertTrue(
      childDoneShown[0].contains("first-part\n\nsecond-part"), "連結結果: \(childDoneShown[0])")
  }

  func testGroupHoldsUntilTurnEndFlushesAllAndHandlesReopenedChildAndErrors() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    let root1 = [
      try Support.toolLine("Agent", ["agent": "worker", "group": "g1", "prompt": "!say s2-first"]),
      try Support.toolLine(
        "Agent", ["agent": "worker", "group": "g1", "prompt": "!permission gate-s3\n!say s3-done"]),
      "!permission gate-s1",
    ].joined(separator: "\n")
    hub.submitHuman(root1)

    let gateS1 = try Support.waitForPermission(in: hub, title: "gate-s1", sessionId: "s1")
    let gateS3 = try Support.waitForPermission(in: hub, title: "gate-s3", sessionId: "s3")
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains(.groupHeld(group: "g1", waitingFor: .turnEnd))
      },
      timeout: Support.timeout,
      "親ターン終了前の s2 報告は turnEnd で保留"
    )

    try hub.answer(inquiryId: gateS1.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains(
          .groupHeld(group: "g1", waitingFor: .sessions(["s3"])))
      },
      timeout: Support.timeout,
      "親ターン終了で g1 が確定し s3 待ちになる"
    )

    let root2 = [
      try Support.toolLine("Agent", ["agent": "worker", "group": "g1", "prompt": "!say blocked"]),
      try Support.toolLine("Agent", ["resume": "s3", "group": "g2", "prompt": "!say blocked"]),
      try Support.toolLine("Agent", ["resume": "s2", "group": "g1", "prompt": "!say blocked"]),
      try Support.toolLine(
        "Agent", ["resume": "s2", "prompt": "!permission gate-s2-b\n!say s2-second"]),
    ].joined(separator: "\n")
    hub.submitHuman(root2)
    let gateS2b = try Support.waitForPermission(in: hub, title: "gate-s2-b", sessionId: "s2")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    try hub.answer(inquiryId: gateS3.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains(
          .groupHeld(group: "g1", waitingFor: .sessions(["s2"])))
      },
      timeout: Support.timeout,
      "s3 完了後も再待機中の s2 を待つ"
    )

    try hub.answer(inquiryId: gateS2b.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 3)
    try assertGroupDeliveredAndReusable(hub: hub)
  }

  func testInitialConnectFailureChildNotPersistedAndRejectsResumeAndInvalidArgs() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      .init(
        identity: .init(name: "broken", source: .user)
      )
    )
    provider.registerAgent(
      .init(identity: .init(name: "lead", source: .user)))
    provider.registerAgent(.init(identity: .init(name: "leaf", source: .user)))

    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--exit-code", "1"]])
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude, launcher: launcher, contextProvider: provider, store: store)
      )
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      try Support.toolLine("Agent", ["agent": "broken", "cli": "codex", "prompt": "!say never"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    let saved = try store.loadConversation(id: hub.conversationId)
    XCTAssertEqual(saved.sessions.map(\.id), ["s1"], "初回接続失敗子は DB に保存しない")
    XCTAssertTrue(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
        $0.kind == .childFailed
      }
    )

    let leadPrompt = try Support.toolLine("Agent", ["agent": "leaf", "prompt": "!say leaf-ok"])
    hub.submitHuman(try Support.toolLine("Agent", ["agent": "lead", "prompt": leadPrompt]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)

    let invalidCalls = [
      try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say retry"]),
      try Support.toolLine("Agent", ["agent": "lead", "resume": "s3", "prompt": "x"]),
      try Support.toolLine("Agent", ["resume": "s3", "cli": "codex", "prompt": "x"]),
      try Support.toolLine("Agent", ["resume": "s3", "skill": "any", "prompt": "x"]),
      try Support.toolLine("Agent", ["resume": "s4", "prompt": "x"]),
    ].joined(separator: "\n")
    hub.submitHuman(invalidCalls)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 5)

    let rejectedCount = hub.entries(forSession: "s1").filter {
      if case .toolRejected(tool: "Agent", _, _) = $0 { true } else { false }
    }.count
    XCTAssertEqual(rejectedCount, 5)
  }

  func testChildFailureQuiescesSubtreeAndReportsOnceWhileRootFailureKeepsWaits() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      .init(identity: .init(name: "lead", source: .user)))
    provider.registerAgent(.init(identity: .init(name: "leaf", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    let leafPrompt = "!permission gate-leaf\n!say leaf-should-stop"
    let leadPrompt = [
      try Support.toolLine("Agent", ["agent": "leaf", "cli": "codex", "prompt": leafPrompt]),
      "!permission gate-lead",
      "!stop refusal",
    ].joined(separator: "\n")
    hub.submitHuman(try Support.toolLine("Agent", ["agent": "lead", "prompt": leadPrompt]))

    let gateLead = try Support.waitForPermission(in: hub, title: "gate-lead", sessionId: "s2")
    _ = try Support.waitForPermission(in: hub, title: "gate-leaf", sessionId: "s3")
    try hub.answer(inquiryId: gateLead.id, with: .permission(optionId: "allow"))

    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.inquiries.isEmpty
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
          && hub.sessionSnapshot(id: "s3")?.isConnected == false
      },
      timeout: Support.timeout,
      "子失敗でサブツリー停止と 1 回の childFailed 報告が完了する"
    )
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.state, .failed)
    let failedReports = Support.deliveredItems(in: hub, sessionId: "s1")
      .flatMap { $0 }
      .filter { $0.kind == .childFailed }
    XCTAssertEqual(failedReports.count, 1)

    let rootFail = [
      try Support.toolLine(
        "Agent", ["agent": "leaf", "cli": "codex", "prompt": "!permission gate-s4\n!say ok"]),
      "!stop refusal",
    ].joined(separator: "\n")
    hub.submitHuman(rootFail)
    let gateS4 = try Support.waitForPermission(in: hub, title: "gate-s4", sessionId: "s4")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 3)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.waits, [.child("s4")])
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .waitingChild)
    XCTAssertFalse(hub.hasUnreadCompletion, "子待ちありの親失敗は未読完了を立てない")
    try hub.answer(inquiryId: gateS4.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)
  }
}

extension HarnessEngineTests {
  fileprivate static func makeDelegationProvider() -> StubHarnessContextProvider {
    let provider = StubHarnessContextProvider()
    provider.skills["review"] = .init(name: "review", directory: "/skills/review", body: "手順本文")
    provider.registerAgent(.init(identity: .init(name: "lead", source: .user)))
    provider.registerAgent(.init(identity: .init(name: "leaf", source: .repository)))
    return provider
  }

  fileprivate static func makeDelegationRootPrompt() throws -> String {
    let leafReply = try Support.toolLine("Agent", ["resume": "s3", "prompt": "!say leaf-done"])
    let leafPrompt = [
      "!tool-list",
      "!session-info",
      try Support.toolLine("AskParent", ["question": leafReply]),
    ].joined(separator: "\n")
    let leadPrompt = [
      try Support.toolLine("Skill", ["skill": "review", "args": "--quick"]),
      try Support.toolLine("Skill", ["skill": "missing"]),
      try Support.toolLine("Agent", ["agent": "leaf", "cli": "codex", "prompt": leafPrompt]),
    ].joined(separator: "\n")
    return [
      try Support.toolLine("AskParent", ["question": "from-root"]),
      try Support.toolLine("Agent", ["agent": "lead", "prompt": leadPrompt]),
    ].joined(separator: "\n")
  }

  fileprivate func assertDelegationSnapshotsAndTools(hub: HarnessHub) throws -> String {
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .toolRejected(tool: "AskParent", _, _) = $0 { true } else { false }
      })
    let s2Snap = try XCTUnwrap(hub.sessionSnapshot(id: "s2"))
    let s3Snap = try XCTUnwrap(hub.sessionSnapshot(id: "s3"))
    XCTAssertEqual(s2Snap.kind, .claude)
    XCTAssertEqual(s2Snap.model, "fake-small")
    XCTAssertEqual(s2Snap.state, .done)
    XCTAssertEqual(s3Snap.kind, .codex)
    XCTAssertEqual(s3Snap.model, "fake-large")
    XCTAssertEqual(s3Snap.agentSource, .repository)
    XCTAssertEqual(s3Snap.state, .done)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s2").contains("/skills/review"))
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .toolRejected(tool: "Skill", _, reason: .skillUnavailable) = $0 {
          true
        } else {
          false
        }
      })
    let leafMsg = Support.messages(in: hub, sessionId: "s3")
    XCTAssertTrue(
      leafMsg.contains("tools: Skill,Agent,ListModels,AskParent,AskUserQuestion"),
      "深さ上限未満の孫は 5 ツールすべてを持つ")
    return try XCTUnwrap(s2Snap.agentSessionId)
  }

  fileprivate func assertGroupDeliveredAndReusable(hub: HarnessHub) throws {
    let s1Entries = hub.entries(forSession: "s1")
    let rejectedErrors = s1Entries.compactMap { entry -> String? in
      if case .toolRejected(tool: "Agent", let error, _) = entry { error } else { nil }
    }
    XCTAssertEqual(
      rejectedErrors,
      [
        HarnessMessages.groupClosedError(name: "g1", pending: ["s3"]),
        HarnessMessages.childStillWaitingGroupError(childId: "s3"),
        HarnessMessages.groupClosedError(name: "g1", pending: ["s3"]),
      ])
    XCTAssertTrue(s1Entries.contains(.groupDelivered(group: "g1", children: ["s2", "s3"])))
    let batch = try XCTUnwrap(
      Support.deliveredItems(in: hub, sessionId: "s1").first { $0.count == 3 })
    XCTAssertEqual(batch.map(\.kind), [.childDone, .childDone, .childDone])
    XCTAssertTrue(batch[0].shown.contains("s2-first"))
    XCTAssertTrue(batch[1].shown.contains("s3-done"))
    XCTAssertTrue(batch[2].shown.contains("s2-second"))

    let askPrompt = try Support.toolLine("AskParent", ["question": "urgent"])
    hub.submitHuman(
      try Support.toolLine("Agent", ["agent": "worker", "group": "g1", "prompt": askPrompt]))
    pumpMain(
      until: {
        Support.deliveredItems(in: hub, sessionId: "s1")
          .flatMap { $0 }
          .contains { $0.kind == .childQuestion && $0.shown == "urgent" }
      },
      timeout: Support.timeout,
      "フラッシュ後の同名組再利用と AskParent 即時配信"
    )
  }
}
