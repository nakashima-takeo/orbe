import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testInterruptAndShutdownRestartRecoveryIncludingAbruptCrash() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))

    let ask = try Support.toolLine(
      "AskUserQuestion",
      ["questions": [["question": "q", "header": "h", "options": [], "multiSelect": false]]]
    )
    let id = try runInterruptAndShutdownWithHeldGroup(
      registry: registry, provider: provider, askLine: ask)

    XCTAssertThrowsError(
      try Support.awaitMain {
        try await registry.openResumed(
          conversationId: id,
          options: Support.makeResumeOptions(
            launcher: Support.fakeLauncher(defaultArgs: ["--exit-code", "1"]),
            contextProvider: provider
          ))
      })
    XCTAssertNotNil(try store.loadConversation(id: id).closure, "親接続失敗で閉鎖解除しない")

    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id, options: Support.makeResumeOptions(contextProvider: provider))
    }
    XCTAssertNil(try store.loadConversation(id: id).closure)
    XCTAssertFalse(resumed.hasUnreadCompletion)
    let spawnS4 = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say s4"])
    resumed.submitHuman("!echo\n\(ask)\n\(spawnS4)")
    pumpMain(
      until: {
        resumed.inquiries.contains { $0.questionNumber == "q2" }
          && resumed.sessionSnapshot(id: "s4") != nil
      },
      timeout: Support.timeout,
      "復元後の採番が s4 / q2 として引き継がれる"
    )
    let lastBatch = try XCTUnwrap(
      Support.deliveredItems(in: resumed, sessionId: "s1").first {
        $0.contains { $0.kind == .childDone } && $0.contains { $0.kind == .notice }
      })
    XCTAssertEqual(lastBatch.map(\.kind), [.childDone, .notice, .human])
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }

    try assertAbruptCrashRecovery(store: store, registry: registry)
  }

  func testResumedConversationAllowsRemovedAgentPastChildButBlocksResumeAndSourceSwap() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }

    let provider = StubHarnessContextProvider()
    provider.skills["allowed"] = .init(name: "allowed", directory: "/s", body: "b")
    let repoWorker = HarnessAgentIdentity(name: "worker", source: .repository)
    provider.registerAgent(.init(identity: repoWorker))

    let id = try seedPastChildAndAssertStartRejects(registry: registry, provider: provider)

    provider.removeAgent(repoWorker)
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))

    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id, options: Support.makeResumeOptions(contextProvider: provider))
    }
    XCTAssertTrue(Support.messages(in: resumed, sessionId: "s2").contains("past-log"))
    let beforeResumeCount = resumed.entries(forSession: "s1").count
    resumed.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say swap"]))
    Support.waitForOutcomes(in: resumed, sessionId: "s1", atLeast: 3)
    let afterResumeEntries = resumed.entries(forSession: "s1").dropFirst(beforeResumeCount)
    XCTAssertTrue(
      afterResumeEntries.contains {
        if case .toolRejected(tool: "Agent", _, reason: .agentUnavailable) = $0 {
          true
        } else {
          false
        }
      },
      "信頼取消された repository エージェントを同名 user エージェントへすり替えて resume させない"
    )
    XCTAssertFalse(
      afterResumeEntries.contains {
        if case .agentResumed(child: "s2", _, _, _) = $0 { true } else { false }
      },
      "すり替え resume が受理されない（対: testDelegationGrandchildAutoSleepResumeAndAssignmentInheritance）"
    )
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }

    try assertWaitingChildReconnectRejectsRemovedAgent(
      conversationId: id, registry: registry, provider: provider)
  }

  private func runInterruptAndShutdownWithHeldGroup(
    registry: HarnessHubRegistry,
    provider: StubHarnessContextProvider,
    askLine: String
  ) throws -> String {
    let id = UUID().uuidString
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: id, contextProvider: provider))
    }
    hub.submitHuman("\(askLine)\n!permission gate-int")
    _ = try Support.waitForPermission(in: hub, title: "gate-int", sessionId: "s1")
    hub.submitHuman("queued-human")
    let recovered = hub.interrupt()
    XCTAssertEqual(recovered.map(\.shown), ["queued-human"])
    XCTAssertTrue(hub.inquiries.isEmpty)
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .cancelled(cause: .interrupt, let waits) = $0 {
          waits == [.user("q1")]
        } else {
          false
        }
      })

    let groupStart = [
      try Support.toolLine(
        "Agent", ["agent": "worker", "group": "g", "prompt": "!say report-body"]),
      try Support.toolLine("Agent", ["agent": "worker", "group": "g", "prompt": "!hang"]),
    ].joined(separator: "\n")
    hub.submitHuman(groupStart)
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains(
          .groupHeld(group: "g", waitingFor: .sessions(["s3"])))
      },
      timeout: Support.timeout
    )
    Support.awaitMainVoid {
      await registry.shutdown(conversationId: id, closure: .init(origin: .gesture))
    }
    return id
  }

  private func seedPastChildAndAssertStartRejects(
    registry: HarnessHubRegistry,
    provider: StubHarnessContextProvider
  ) throws -> String {
    let id = UUID().uuidString
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: id, contextProvider: provider))
    }
    let badAgentAndSkill = [
      try Support.toolLine("Agent", ["agent": "unknown", "prompt": "x"]),
      try Support.toolLine("Agent", ["agent": "worker", "skill": "forbidden", "prompt": "x"]),
      try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say past-log"]),
    ].joined(separator: "\n")
    hub.submitHuman(badAgentAndSkill)
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout
    )
    let rejects = hub.entries(forSession: "s1").compactMap { entry -> HarnessToolRejectReason? in
      if case .toolRejected(_, _, let reason) = entry { return reason }
      return nil
    }
    XCTAssertEqual(rejects, [.agentUnavailable, .skillUnavailable])
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }
    return id
  }

  private func assertWaitingChildReconnectRejectsRemovedAgent(
    conversationId id: String,
    registry: HarnessHubRegistry,
    provider: StubHarnessContextProvider
  ) throws {
    let s3PidFile = TestScratch.caseDir.appendingPathComponent("s3-wait.pid").path
    let exitable = HarnessAgentIdentity(name: "waiter", source: .user)
    provider.registerAgent(.init(identity: exitable))
    let waiterScript = try Self.makePidWrapperScript(pidFile: s3PidFile)
    let reopened = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id,
        options: Support.makeResumeOptions(
          launcher: { kind in
            kind == .codex
              ? HarnessAdapterCommand(
                executable: waiterScript, arguments: ["--cli-style", "codex"])
              : try await Support.fakeLauncher()(kind)
          },
          contextProvider: provider
        ))
    }
    let askPrompt = try Support.toolLine(
      "AskUserQuestion",
      ["questions": [["question": "q", "header": "h", "options": [], "multiSelect": false]]]
    )
    Support.prioritize(reopened, Support.fake(.codex))
    reopened.submitHuman(try Support.toolLine("Agent", ["agent": "waiter", "prompt": askPrompt]))
    pumpMain(
      until: { reopened.inquiries.contains { $0.sessionId == "s3" } }, timeout: Support.timeout)
    let qId = try XCTUnwrap(reopened.inquiries.first { $0.sessionId == "s3" }?.id)
    let s3Pid = try XCTUnwrap(HarnessTestSupport.waitForPid(atPath: s3PidFile))
    Support.waitForOutcomes(in: reopened, sessionId: "s3", atLeast: 1)
    _ = kill(s3Pid, SIGKILL)
    pumpMain(
      until: { reopened.sessionSnapshot(id: "s3")?.isConnected == false },
      timeout: Support.timeout,
      "待機中 s3 の予期せぬ終了後に waits を保ったまま解放される"
    )
    XCTAssertEqual(reopened.sessionSnapshot(id: "s3")?.state, .waitingUser)
    provider.removeAgent(exitable)
    let beforeAnswerCount = reopened.entries(forSession: "s1").count
    try reopened.answer(inquiryId: qId, with: .question(answers: ["ok"]))
    pumpMain(
      until: {
        reopened.entries(forSession: "s1").dropFirst(beforeAnswerCount).contains { entry in
          if case .delivered(let items, _) = entry {
            return items.contains { $0.kind == .childFailed }
          }
          return false
        }
      },
      timeout: Support.timeout,
      "休止中のエージェント無効化は再接続時に拒否され親へ childFailed 報告される"
    )
    XCTAssertFalse(
      reopened.entries(forSession: "s3").contains {
        if case .connected(let info) = $0 { info.resumed } else { false }
      },
      "無効化エージェントで再接続が成立しない（対: testDelegationGrandchildAutoSleepResumeAndAssignmentInheritance）"
    )
  }

  static func makePidWrapperScript(
    pidFile: String,
    named name: String = "waiter_wrapper.py"
  ) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: name,
      body: """
        import os, sys
        path = \(jsonLiteral(pidFile))
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
          f.write(str(os.getpid()))
        os.replace(tmp, path)
        os.execv(\(jsonLiteral(HarnessTestSupport.fakeACPPath)), ["orbe-fake-acp"] + sys.argv[1:])
        """
    )
  }

  private func assertAbruptCrashRecovery(
    store: HarnessConversationStore,
    registry: HarnessHubRegistry
  ) throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let id = UUID().uuidString
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id, cwd: TestScratch.caseDir.path,
          workspaceId: Support.defaultWorkspaceId,
          workspaceRootPath: TestScratch.caseDir.path, title: "abrupt",
          createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
              model: nil, agentSessionId: "a1", startSeq: 0,
              newEntries: [
                .outcome(.completed(waits: [.child("s2")], reportedTo: nil, held: false)),
                .delivered(items: [.init(kind: .human, summary: "s", shown: "hi")]),
              ]
            ),
            .init(
              id: "s2", seq: 2, kind: .claude, parentId: "s1", agent: "worker", agentSource: .user,
              model: nil, agentSessionId: "a2", startSeq: 0,
              newEntries: [.outcome(.failed(reason: "boom", waits: [.user("q9")]))]
            ),
            .init(
              id: "s3", seq: 3, kind: .claude, parentId: "s1", agent: "worker", agentSource: .user,
              model: nil, agentSessionId: "a3", startSeq: 0,
              newEntries: [
                .outcome(.completed(waits: [.parent], reportedTo: nil, held: false)),
                .undelivered(items: [
                  .init(kind: .notice, summary: "n", shown: "n", text: "n")
                ]),
              ]
            ),
          ]
        )))
    let resumed = try Support.awaitMain {
      try await registry.openResumed(conversationId: id, options: Support.makeResumeOptions())
    }
    defer { Support.awaitMainVoid { await registry.shutdown(conversationId: id) } }
    XCTAssertTrue(
      resumed.entries(forSession: "s1").contains(.cancelled(cause: .exit, waits: [])),
      "ターン途中の異常終了は前ターンの waits を誤引用せず waits: [] で補完する"
    )
    XCTAssertTrue(
      resumed.entries(forSession: "s2").contains(.cancelled(cause: .exit, waits: [.user("q9")])),
      "非空 waits の failed 境界は waits を引き継いで補完する（対: 同関数内 s3 の .undelivered 抑止）"
    )
    XCTAssertFalse(
      resumed.entries(forSession: "s3").contains {
        if case .cancelled(cause: .exit, _) = $0 { true } else { false }
      },
      "最終境界後に .undelivered がある場合は .cancelled(exit) を補完しない（対: 同関数内 s2）"
    )
  }
}
